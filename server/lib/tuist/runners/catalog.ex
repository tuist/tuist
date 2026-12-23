defmodule Tuist.Runners.Catalog do
  @moduledoc """
  The set of `(vcpus, memory_gb)` shapes and (on macOS) Xcode versions
  the runner fleets expose. Read from application config:

    * `:runner_linux_shapes` — Linux shape catalog.
    * `:runner_linux_os_versions` — Ubuntu releases runnable on the
      Linux fleet.
    * `:runner_linux_pools` — operator-defined Linux pools.
    * `:runner_macos_shapes` — macOS shape catalog.
    * `:runner_macos_xcode_versions` — Xcode versions runnable on the
      macOS fleet.

  **Single source of truth: the Helm `runnersFleetLinux.shapes`,
  `runnersFleetLinux.pools`, `runnersFleet.shapes`, and
  `runnersFleet.xcodeVersions` lists.** Helm both renders the
  corresponding `RunnerPool` CRs *and* injects the same lists into the
  server as `TUIST_RUNNER_LINUX_SHAPES`, `TUIST_RUNNER_LINUX_POOLS`,
  `TUIST_RUNNER_MACOS_SHAPES`, and
  `TUIST_RUNNER_MACOS_XCODE_VERSIONS` (JSON), which
  `config/runtime.exs` parses into the matching config keys. So in a
  managed deploy the pools and the server's view of them can't drift —
  they come from one place. `config/config.exs` carries defaults for
  local dev, tests, and CI, where there's no cluster and the env vars
  are unset.

  Config rather than a live K8s LIST: dispatch stays a pure, fast hot
  path (no apiserver dependency to decide where a job goes), the
  catalog is available with no cluster, and pool names resolve
  deterministically via `pool_name/1`.

  Backs both `Tuist.Runners.Profile`'s validation and the resources
  / Xcode dropdowns in the Profiles LiveView.
  """

  @platforms [:linux, :macos]

  # The macOS release whose images and pools carry no OS suffix; see
  # `macos_os_versions/0`.
  @macos_unsuffixed_os_version "macos-26"
  @macos_release_names %{26 => "Tahoe", 27 => "Golden Gate"}

  @doc """
  True when `platform` is a known runner platform and `vcpus`/`memory_gb`
  are positive integers. Shared by the billing and session-tracking paths
  so a machine spec accepted when a session opens is exactly the spec that
  billing later meters.
  """
  defguard valid_machine_resources(platform, vcpus, memory_gb)
           when platform in @platforms and is_integer(vcpus) and vcpus > 0 and
                  is_integer(memory_gb) and memory_gb > 0

  # Each platform is metered against its own baseline machine, and one
  # compute unit is one minute on that baseline:
  #
  #   Linux  2 vCPU /  8 GB = one Linux compute unit
  #   macOS  8 vCPU / 24 GB = one macOS compute unit
  #
  # Within a platform, shapes are weighted by resources. On a cloud bill
  # roughly two thirds of a machine's cost is CPU and one third memory, so
  #
  #   resource units = 2/3 * (vcpus / baseline_vcpus)
  #                  + 1/3 * (memory_gb / baseline_memory_gb)
  #
  # which reduces to `(8 * vcpus + memory_gb) / baseline_units`, exact at
  # each platform's baseline and integral in basis points for shapes that
  # double from it.
  #
  # Metering per platform rather than against one global unit keeps the
  # platform premium in the Stripe Price, where the rest of the rate card
  # already lives. A single global unit would force one Price to fix both
  # platforms' rates at a hardcoded ratio, and would prevent scoping a
  # credit grant, discount, or contract to one platform.
  # Suffix of a shape's shared account-image pool (`image_pool?/1`).
  @image_pool_suffix "-images"
  @compute_unit_bp 10_000
  @vcpu_weight 8
  @platform_baseline_units %{linux: 8 * 2 + 8, macos: 8 * 8 + 24}

  @doc """
  Billing multiplier for a machine, in basis points, relative to its own
  platform's baseline (10_000 = one compute unit per elapsed millisecond).

  Usage is metered as normalized compute units, one Stripe meter per
  platform, rather than one meter per exact `(platform, vcpus, memory_gb)`
  shape. A meter per shape would make every shape a permanent subscription
  item against Stripe's 20-item classic limit, and adding a shape would
  mean a new Meter, Price, config key, and a backfill across existing
  subscriptions. Weighting elapsed time by an immutable machine factor is
  still metering: Stripe keeps ownership of the currency amount, tiers,
  discounts, taxes, and credits.

  Because each platform is normalized to its own baseline, its Stripe
  Price is quoted directly per baseline machine-minute, and the two
  platforms' rates move independently. Adding a shape to an existing
  platform still needs no Stripe work.

  The value is persisted on the runner session when it opens (see
  `Tuist.Runners.RunnerSessions.open/1`), so changing this function cannot
  reprice usage that already happened.
  """
  def billing_multiplier(platform, vcpus, memory_gb) when valid_machine_resources(platform, vcpus, memory_gb) do
    div(@compute_unit_bp * (@vcpu_weight * vcpus + memory_gb), Map.fetch!(@platform_baseline_units, platform))
  end

  @doc """
  Basis points that make up one compute unit. Callers convert weighted
  milliseconds into compute-unit milliseconds by dividing by this.
  """
  def compute_unit_basis_points, do: @compute_unit_bp

  @doc """
  All shapes for `platform`, deduped and sorted by
  `(vcpus, memory_gb)`. Returns `[]` when the corresponding config
  key is unset (both keys ship with a default in `config/config.exs`).
  """
  def shapes(platform) when platform in @platforms do
    raw =
      case Application.get_env(:tuist, shapes_config_key(platform), []) do
        list when is_list(list) -> list
        _ -> []
      end

    raw
    |> Enum.map(&normalize_shape/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(fn s -> {s.vcpus, s.memory_gb} end)
    |> Enum.sort_by(fn s -> {s.vcpus, s.memory_gb} end)
  end

  @doc """
  Look up a shape on `platform` by `(vcpus, memory_gb)`. Returns
  `nil` when the shape isn't in the catalog (e.g., a profile points
  at a shape that has since been removed from config).
  """
  def find_shape(platform, vcpus, memory_gb)
      when platform in @platforms and is_integer(vcpus) and is_integer(memory_gb) do
    Enum.find(shapes(platform), fn shape ->
      shape.vcpus == vcpus and shape.memory_gb == memory_gb
    end)
  end

  @doc """
  The shape tagged `default: true` for `platform` — the one the
  "new profile" form preselects and the legacy alias resolves to.
  Returns `nil` when no default is tagged.
  """
  def default_shape(platform) when platform in @platforms do
    Enum.find(shapes(platform), & &1.default?)
  end

  @doc """
  Operator-defined Linux pools. CPU and memory are stored in the same
  units used by the RunnerPool pod specification.
  """
  def linux_pools do
    raw =
      case Application.get_env(:tuist, :runner_linux_pools, []) do
        list when is_list(list) -> list
        _ -> []
      end

    raw
    |> Enum.map(&normalize_linux_pool/1)
    |> Enum.reject(&is_nil/1)
  end

  @doc """
  Whether `fleet_name` is a shape's shared account-image pool: its runner
  Pods each run one queued job's account image (`runner_workflow_jobs.runner_image`)
  instead of a Tuist runner image, so a Pod takes only jobs of its image.
  """
  def image_pool?(fleet_name) when is_binary(fleet_name) do
    String.starts_with?(fleet_name, Tuist.Environment.runners_linux_pool_name_prefix() <> "-") and
      String.ends_with?(fleet_name, @image_pool_suffix)
  end

  def image_pool?(_fleet_name), do: false

  @doc """
  Exact Linux fleet names and their configured whole-vCPU and GiB
  resources. Partial units round up so admission never understates a
  runner's reservation.
  """
  def linux_fleet_resources do
    shape_resources =
      for shape <- shapes(:linux), os_version <- linux_os_versions_for_pools() do
        %{
          fleet_name:
            pool_name(%{platform: :linux, vcpus: shape.vcpus, memory_gb: shape.memory_gb, os_version: os_version}),
          platform: :linux,
          vcpus: shape.vcpus,
          memory_gb: shape.memory_gb
        }
      end

    pool_resources =
      Enum.map(linux_pools(), fn pool ->
        %{
          fleet_name: "#{Tuist.Environment.runners_linux_pool_name_prefix()}-#{pool.name}",
          platform: :linux,
          vcpus: div(pool.cpu_milli + 999, 1000),
          memory_gb: div(pool.memory_mb + 1023, 1024)
        }
      end)

    image_pool_resources =
      if Tuist.Environment.runner_linux_image_pools?() do
        for shape <- shapes(:linux) do
          %{
            fleet_name:
              pool_name(%{platform: :linux, vcpus: shape.vcpus, memory_gb: shape.memory_gb, account_image_id: true}),
            platform: :linux,
            vcpus: shape.vcpus,
            memory_gb: shape.memory_gb
          }
        end
      else
        []
      end

    shape_resources ++ pool_resources ++ image_pool_resources
  end

  @doc """
  All Xcode versions supported on the macOS fleet, deduped and
  sorted descending (newest first — the default preselect renders
  at the top of the form dropdown). Versions compare numerically
  (`26.10` above `26.9`), a stable release lists ahead of its
  prerelease channels (`27.0` above `27.0-beta`), and entries that
  don't parse as a version sort last. Xcode is macOS-only, so this
  function takes no platform argument.
  """
  def xcode_versions do
    raw =
      case Tuist.Environment.runner_macos_xcode_versions() do
        list when is_list(list) -> list
        _ -> []
      end

    raw
    |> Enum.map(&normalize_xcode_version/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.xcode_version)
    |> Enum.sort_by(&xcode_version_sort_key(&1.xcode_version), :desc)
  end

  @doc """
  Look up an Xcode version in the macOS catalog. Returns `nil` if
  absent.
  """
  def find_xcode_version(version) when is_binary(version) do
    Enum.find(xcode_versions(), fn x -> x.xcode_version == version end)
  end

  @doc """
  The Xcode version tagged `default: true` in the macOS catalog —
  what the "new profile" form preselects. Returns `nil` if none.
  """
  def default_xcode_version do
    Enum.find(xcode_versions(), & &1.default?)
  end

  @doc """
  The macOS releases macOS profiles can run on, newest first, from
  `:runner_macos_os_versions`. Each entry carries the `os_version`
  profiles store (`macos-27`), the display `label`, the release's name
  (`Golden Gate`), its `version_label` (`macOS 27.2` from the entry's
  `product_version`, the point release its images run, else `macOS 27`), the `xcode_versions` built for it (`nil` for every Xcode in
  the catalog), and `default?`, which is the release new profiles get.

  Every Xcode image is built once per macOS release, and a profile
  picks both. `macos-26` (Tahoe) is the release every image ran on
  before profiles could pick one: its pools and images carry no OS
  suffix, and a profile without an OS (every row written before the
  choice existed) runs on it, whichever release is the default. Every
  other release suffixes them with its `os_version`
  (`tuist-runner-pool-macos-27-2-macos-27`, image `macos-27-2-macos-27-<semver>`).
  """
  def macos_os_versions do
    raw =
      case Application.get_env(:tuist, :runner_macos_os_versions, []) do
        list when is_list(list) -> list
        _ -> []
      end

    raw
    |> Enum.map(&normalize_macos_os_version/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.os_version)
    |> Enum.sort_by(& &1.release, :desc)
  end

  @doc """
  Look up a macOS release in the catalog. `nil` resolves to the
  release unsuffixed images run (`macos-26`). Returns `nil` if absent.
  """
  def find_macos_os_version(nil), do: find_macos_os_version(@macos_unsuffixed_os_version)

  def find_macos_os_version(os_version) when is_binary(os_version) do
    Enum.find(macos_os_versions(), &(&1.os_version == os_version))
  end

  def find_macos_os_version(_), do: nil

  @doc """
  The macOS release tagged `default: true`: what new macOS profiles
  get. Returns `nil` if none.
  """
  def default_macos_os_version do
    Enum.find(macos_os_versions(), & &1.default?)
  end

  @doc """
  The Xcode catalog entries built for a macOS release (`nil` is
  Tahoe), in `xcode_versions/0` order. `[]` for a release the catalog
  does not list.
  """
  def xcode_versions_for_macos(os_version) do
    case find_macos_os_version(os_version) do
      nil -> []
      %{xcode_versions: nil} -> xcode_versions()
      %{xcode_versions: built} -> Enum.filter(xcode_versions(), &(&1.xcode_version in built))
    end
  end

  @doc """
  The Ubuntu releases Linux profiles can run on, newest first, from
  `:runner_linux_os_versions`. Each entry carries the `os_version`
  profiles store (`ubuntu-24.04`), the `tag` that suffixes its pool
  names and image tags (`ubuntu-24-04`), and a display `label`.
  """
  def os_versions do
    raw =
      case Application.get_env(:tuist, :runner_linux_os_versions, []) do
        list when is_list(list) -> list
        _ -> []
      end

    raw
    |> Enum.map(&normalize_os_version/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.os_version)
    |> Enum.sort_by(& &1.release, :desc)
  end

  @doc """
  Look up a Linux OS version in the catalog. Returns `nil` if absent.
  """
  def find_os_version(os_version) when is_binary(os_version) do
    Enum.find(os_versions(), &(&1.os_version == os_version))
  end

  def find_os_version(_), do: nil

  @doc """
  The Linux OS version tagged `default: true`: what new Linux profiles
  get, and the one whose pools carry no OS suffix. Returns `nil` if none.
  """
  def default_os_version do
    Enum.find(os_versions(), & &1.default?)
  end

  @doc """
  Name of the `RunnerPool` CR a profile dispatches to.

    * `:linux` — `<linux-prefix>-<vcpus>vcpu-<memory_gb>gb` for the
      catalog's default OS version (e.g.
      `tuist-runner-pool-linux-4vcpu-16gb`), with `-<os-tag>` appended
      for any other OS version (e.g.
      `tuist-runner-pool-linux-4vcpu-16gb-ubuntu-22-04`). Prefix
      injected via `TUIST_RUNNERS_LINUX_POOL_NAME_PREFIX`.
    * `:macos` — `<macos-prefix>-<xcode-version-dashes>` for the
      catalog's default shape (e.g. `tuist-runner-pool-macos-26-5`),
      with `-<vcpus>vcpu-<memory_gb>gb` appended for any other shape
      (e.g. `tuist-runner-pool-macos-26-5-16vcpu-48gb`). Prefix
      injected via `TUIST_RUNNERS_MACOS_POOL_NAME_PREFIX`.

  Accepts any map with the relevant fields — `%Profile{}` works, as
  does a plain `%{platform: ..., vcpus: ..., memory_gb: ...}`.
  """
  def pool_name(%{platform: :linux, vcpus: vcpus, memory_gb: memory_gb} = profile)
      when is_integer(vcpus) and is_integer(memory_gb) do
    base = "#{Tuist.Environment.runners_linux_pool_name_prefix()}-#{vcpus}vcpu-#{memory_gb}gb"

    # An account image runs on the shape's shared image pool, whatever the
    # profile's OS: the image is the OS.
    if is_nil(Map.get(profile, :account_image_id)) do
      case linux_os_suffix(Map.get(profile, :os_version)) do
        nil -> base
        suffix -> "#{base}-#{suffix}"
      end
    else
      base <> @image_pool_suffix
    end
  end

  def pool_name(%{platform: :macos, xcode_version: xcode_version} = profile)
      when is_binary(xcode_version) and xcode_version != "" do
    base =
      case macos_os_suffix(Map.get(profile, :os_version)) do
        "" ->
          "#{Tuist.Environment.runners_macos_pool_name_prefix()}-#{xcode_version_tag(xcode_version)}"

        os_suffix ->
          "#{Tuist.Environment.runners_macos_pool_name_prefix()}-#{macos_release_xcode_tag(xcode_version)}#{os_suffix}"
      end

    case macos_shape_suffix(profile) do
      nil -> base
      suffix -> "#{base}-#{suffix}"
    end
  end

  # The default shape's pools carry no shape suffix, so every name that
  # existed before the catalog gained a second macOS shape still resolves
  # to the same pool. Renaming them would strand `queued` rows whose
  # `fleet_name` points at the old pool (a runner only claims work for
  # its own pool) and split the fleet's analytics history at the deploy.
  #
  # Non-default shapes therefore carry `-<vcpus>vcpu-<memory_gb>gb`.
  # `templates/runner-pool.yaml` renders pool names by the same rule, so
  # the two stay in step.
  defp macos_shape_suffix(%{vcpus: vcpus, memory_gb: memory_gb}) when is_integer(vcpus) and is_integer(memory_gb) do
    case default_shape(:macos) do
      nil -> nil
      %{vcpus: ^vcpus, memory_gb: ^memory_gb} -> nil
      _ -> "#{vcpus}vcpu-#{memory_gb}gb"
    end
  end

  defp macos_shape_suffix(_), do: nil

  # The OS comes between the Xcode and the shape, so the shape suffix
  # stays last, which `resources_for_fleet/1` matches on. Tahoe keeps the
  # names every macOS pool had before profiles could pick an OS
  # (`macos_os_versions/0`), and `templates/runner-pool.yaml` renders
  # pool names by the same rule.
  defp macos_os_suffix(os_version) when is_binary(os_version) and os_version != @macos_unsuffixed_os_version,
    do: "-#{os_version}"

  defp macos_os_suffix(_), do: ""

  # A beta channel's tag shortens to `-b` in front of a macOS release
  # (`27-3-b-macos-27`): with the site and the largest shape,
  # `tuist-tuist-runner-pool-macos-ber1-27-3-beta-macos-27-16vcpu-48gb` is
  # 65 characters, over the 63 a Kubernetes label value takes, so Helm
  # could not create the pool. Tahoe pools keep `-beta`, the names queued
  # rows already carry. `tuist.macosPoolTag` in the chart applies the same
  # rule. A bundle shortens `bundle-` to `b` the same way (`b27-macos-27`).
  defp macos_release_xcode_tag(version) do
    version |> xcode_version_tag() |> String.replace(~r/-beta$/, "-b") |> String.replace(~r/^bundle-/, "b")
  end

  # Same rule for the Linux OS dimension: the default OS version's pools
  # keep the shape-only names every Linux pool had before profiles could
  # pick an OS, and `templates/runner-pool.yaml` suffixes every other OS
  # version's pools with its tag. A profile without an OS version (a row
  # written by a replica that predates the column) runs on the default.
  defp linux_os_suffix(os_version) when is_binary(os_version) do
    case default_os_version() do
      %{os_version: ^os_version} -> nil
      _ -> os_version_tag(os_version)
    end
  end

  defp linux_os_suffix(_), do: nil

  defp linux_os_versions_for_pools do
    case os_versions() do
      [] -> [nil]
      os_versions -> Enum.map(os_versions, & &1.os_version)
    end
  end

  @doc """
  The pool a Linux profile's jobs run on. A shape whose catalog entry names
  `runsOn` (`runnersFleetLinux.shapes[].runsOn`) runs on that shape's pool, so
  shapes that both take a whole host share one warm pool. The job keeps its
  own shape, which billing and account concurrency read. Account-image
  profiles keep their own shape's image pool, which holds no warm runners.
  """
  def dispatch_pool_name(%{platform: :linux, vcpus: vcpus, memory_gb: memory_gb} = profile)
      when is_integer(vcpus) and is_integer(memory_gb) do
    runs_on =
      if is_nil(Map.get(profile, :account_image_id)) do
        Enum.find_value(__MODULE__.shapes(:linux), fn shape ->
          shape.vcpus == vcpus and shape.memory_gb == memory_gb and Map.get(shape, :runs_on)
        end)
      end

    pool_name(Map.merge(profile, runs_on || %{}))
  end

  def dispatch_pool_name(profile), do: pool_name(profile)

  @doc """
  The Xcode bundle (`Tuist.Environment.runner_macos_bundles/0`) holding a macOS
  profile's Xcode on the profile's macOS release, as
  `%{name:, os_version:}` (`bundle-27` on `macos-26`, `bundle-27-macos-27` on
  `macos-27`), or `nil`.
  """
  def macos_bundle(%{platform: :macos, xcode_version: xcode_version} = profile) when is_binary(xcode_version) do
    os_version = Map.get(profile, :os_version) || @macos_unsuffixed_os_version

    Enum.find(Tuist.Environment.runner_macos_bundles(), fn bundle ->
      bundle.os_version == os_version and xcode_version in bundle.xcode_versions
    end)
  end

  def macos_bundle(_profile), do: nil

  @doc """
  Name of the rack `RunnerPool` of a macOS profile's bundle
  (`macos_bundle/1`), or `nil` when the rack runs none: the bundle stands in
  for the Xcode in `site_pool_name/1`. A bundle of a release other than Tahoe
  is keyed `<bundle>-<release>`, and its pools are named like that release's
  images (`…-b27-macos-27`, `macos_release_xcode_tag/1`).
  """
  def bundle_site_pool_name(%{platform: :macos} = profile) do
    case macos_bundle(profile) do
      %{name: name, os_version: os_version} ->
        site_pool_name(%{profile | xcode_version: String.replace_suffix(name, "-" <> os_version, "")})

      nil ->
        nil
    end
  end

  @doc """
  Name of the rack `RunnerPool` that runs a macOS profile: the pool
  `pool_name/1` names, racked on the rack, which `templates/runner-pool.yaml`
  renders as `<macos-prefix>-<site>-<xcode-version-dashes>[-<shape>]` (e.g.
  `tuist-runner-pool-macos-ber1-26-6`), named after the rack's home site. The
  site comes before the Xcode so the shape suffix stays last, which
  `resources_for_fleet/1` matches on. The pool spans every site whose runners
  are on, so a job queued on it is bound to its Xcode and shape, and the Node of
  the runner that claims it decides the site (`Tuist.Runners.Sites`).

  Only pools the environment declares on the rack (`TUIST_RUNNERS_SITE_POOLS`)
  count, so a profile whose Xcode or shape the rack does not run answers `nil`,
  and so does a Linux profile. With several listed, the first by name wins.
  """
  def site_pool_name(%{platform: :macos} = profile) do
    site_pools = Tuist.Environment.runners_site_pools()
    prefix = Tuist.Environment.runners_macos_pool_name_prefix() <> "-"
    name = pool_name(profile)

    if String.starts_with?(name, prefix) do
      rest = String.replace_prefix(name, prefix, "")

      site_pools
      |> Map.values()
      |> Enum.map(& &1.site)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.map(&"#{prefix}#{&1}-#{rest}")
      |> Enum.find(&match?(%{platform: :macos}, Map.get(site_pools, &1)))
    end
  end

  def site_pool_name(_profile), do: nil

  @doc """
  The candidate rack pool of `pool`, `<pool>-candidate`, when one exists, else
  `nil`. A runner image rollout opens it for a line whose next image is in
  rollout (`Tuist.Runners.ImageRollouts.open_candidate_pool?/1`); the chart
  still renders one for `runnersFleet.runnerImageCandidateDigests` and
  declares it in `TUIST_RUNNERS_SITE_POOLS`.
  """
  def candidate_pool_name(pool) when is_binary(pool) do
    candidate = pool <> "-candidate"

    if Map.has_key?(Tuist.Environment.runners_site_pools(), candidate) or
         Tuist.Runners.ImageRollouts.open_candidate_pool?(candidate),
       do: candidate
  end

  def candidate_pool_name(_pool), do: nil

  @doc """
  The pools whose queued jobs a runner of `fleet_name` takes: its own, and,
  for a line's own pool, its candidate pool's. Jobs routed to a candidate then
  run on whichever image has a runner free first, so trying a release never
  makes a job wait for a candidate runner while its line has a warm one.
  Explicit `shape-macos-…` pool labels stay pinned to their requested pool;
  the queue query excludes them when claiming another pool's jobs.
  """
  def claimable_fleet_names(fleet_name) when is_binary(fleet_name) do
    [fleet_name | List.wrap(candidate_pool_name(fleet_name))]
  end

  @doc """
  The `-images` pool whose jobs the warm runners of `fleet_name` take by
  switching image, or `nil`. Only a Linux shape's default pool has one, and
  only while `runnersFleetLinux.accountImagePools.switchWarmRunners` is on. The
  jobs then count as the shape pool's demand and the image pool creates nothing.
  """
  def switch_image_pool(fleet_name) when is_binary(fleet_name) do
    if Tuist.Environment.runner_linux_image_switch?() and
         Enum.any?(shapes(:linux), &(pool_name(Map.put(&1, :platform, :linux)) == fleet_name)),
       do: fleet_name <> @image_pool_suffix
  end

  @doc """
  `fleet_name` prefixes that identify `platform` jobs in
  `runner_jobs.fleet_name`. Used by the platform filter + the
  per-platform analytics grouping so profile-dispatched jobs surface
  alongside the legacy ones, not under the catch-all "Other" bucket.

  `:linux` accepts:

    * `"linux-…"` — legacy pre-catalog single per-env Linux pool.
    * `"<linux-prefix>-…"` — shape-catalog pool names that profile
      / legacy-alias dispatch produces (e.g.
      `tuist-runner-pool-linux-4vcpu-16gb`).

  `:macos` accepts:

    * `"macos-…"` — legacy pre-profile single per-env macOS pool.
    * `"<macos-prefix>-…"` — profile-dispatched macOS pool names
      (e.g. `tuist-runner-pool-macos-26-5`).
  """
  def fleet_name_prefixes(:linux) do
    ["linux-", Tuist.Environment.runners_linux_pool_name_prefix() <> "-"]
  end

  def fleet_name_prefixes(:macos) do
    ["macos-", Tuist.Environment.runners_macos_pool_name_prefix() <> "-"]
  end

  @doc """
  Platform a fleet name belongs to: a site pool's declared platform
  (`fleet_site/1`), else by the same prefixes `fleet_name_prefixes/1`
  documents. `nil` for unrecognized names.
  """
  def fleet_platform(fleet_name) when is_binary(fleet_name) do
    case Map.fetch(Tuist.Environment.runners_site_pools(), fleet_name) do
      {:ok, %{platform: platform}} ->
        platform

      :error ->
        Enum.find(@platforms, fn platform ->
          Enum.any?(fleet_name_prefixes(platform), &String.starts_with?(fleet_name, &1))
        end)
    end
  end

  def fleet_platform(_), do: nil

  @doc """
  The site a fleet is racked at (`TUIST_RUNNERS_SITE_POOLS`), or `nil` for a
  fleet that is not on the rack. A rack pool spans every site whose runners are
  on and is named after this one, so it is the site a claim falls back to for a
  Node without a site label (`Tuist.Runners.Sites.claim_site/2`).
  """
  def fleet_site(fleet_name) when is_binary(fleet_name) do
    site_pools = Tuist.Environment.runners_site_pools()

    # A candidate pool a rollout opened is racked where its line is.
    case Map.fetch(site_pools, fleet_name) do
      {:ok, %{site: site}} ->
        site

      :error ->
        case Map.fetch(site_pools, String.replace_suffix(fleet_name, "-candidate", "")) do
          {:ok, %{site: site}} -> site
          :error -> nil
        end
    end
  end

  def fleet_site(_), do: nil

  @doc """
  Resolves the resources represented by a fleet name.

  New lifecycle rows persist resources at webhook enqueue time, so
  this is primarily a rollout fallback for queued rows created before
  resource columns existed. Linux profile and operator-defined pools
  are matched against their configured resources; macOS pools are
  matched on the shape suffix `pool_name/1` appends, falling back to
  the catalog default shape, which is what the unsuffixed pools run.
  Legacy `linux-…` names use the Linux default, while an unconfigured
  catalog pool is rejected.
  """
  def resources_for_fleet(fleet_name) when is_binary(fleet_name) do
    case fleet_platform(fleet_name) do
      :linux -> linux_resources_for_fleet(fleet_name)
      :macos -> macos_resources_for_fleet(fleet_name)
      nil -> {:error, :invalid_resources}
    end
  end

  @doc """
  The shape a fleet's demand signals measure account headroom in: its own,
  or, when another Linux shape runs on it (`runsOn`), the smallest of them.
  A 16 vCPU / 32 GB job on the 16 vCPU / 64 GB pool needs half the memory
  headroom, and counted in the pool's shape a memory-bound account's burst
  read as half held back, so the pool asked for Pods for only half of it.
  Claims still check each job's own shape.
  """
  def demand_resources_for_fleet(fleet_name) when is_binary(fleet_name) do
    with {:ok, %{platform: :linux} = own} <- resources_for_fleet(fleet_name) do
      :linux
      |> __MODULE__.shapes()
      |> Enum.filter(&(Map.get(&1, :runs_on) == %{vcpus: own.vcpus, memory_gb: own.memory_gb}))
      |> Enum.reduce(own, fn shape, acc ->
        %{acc | vcpus: min(acc.vcpus, shape.vcpus), memory_gb: min(acc.memory_gb, shape.memory_gb)}
      end)
      |> then(&{:ok, &1})
    end
  end

  defp macos_resources_for_fleet(fleet_name) do
    shape =
      Enum.find(shapes(:macos), fn shape ->
        not shape.default? and String.ends_with?(fleet_name, "-" <> shape.key)
      end)

    case shape do
      nil -> default_resources(:macos)
      shape -> {:ok, %{platform: :macos, vcpus: shape.vcpus, memory_gb: shape.memory_gb}}
    end
  end

  # A Linux runner image rollout's candidate pool runs its line's shape.
  defp linux_resources_for_fleet(fleet_name) do
    line_pool = String.replace_suffix(fleet_name, "-candidate", "")
    resources = Enum.find(__MODULE__.linux_fleet_resources(), &(&1.fleet_name == line_pool))

    case resources do
      nil -> legacy_linux_resources(fleet_name)
      resources -> {:ok, Map.take(resources, [:platform, :vcpus, :memory_gb])}
    end
  end

  defp legacy_linux_resources("linux-" <> _fleet_name), do: default_resources(:linux)
  defp legacy_linux_resources(_fleet_name), do: {:error, :invalid_resources}

  defp default_resources(platform) do
    case default_shape(platform) do
      nil -> {:error, :invalid_resources}
      shape -> {:ok, %{platform: platform, vcpus: shape.vcpus, memory_gb: shape.memory_gb}}
    end
  end

  @doc """
  Whether jobs on this fleet can reach the private (in-cluster) Kura
  runner-cache endpoint dispatch would hand them.

  This is a runtime-networking property, not a platform policy, and
  what "reach" means depends on the region's data plane:

    * Cluster-DNS regions publish `*.svc.cluster.local` URLs. Linux
      pools run as kata Pods on the CNI, so they always qualify.
    * Node-port regions publish `http://<node private address>:<port>`
      URLs. macOS fleets qualify once the environment's Mac minis
      share that private network and the host firewall/NAT carve-out
      is in place (the macos-host-bootstrap `vmCachePrivateNetwork`
      wiring).

  The per-environment fact is declared via
  `TUIST_RUNNERS_CLUSTER_NETWORK_PLATFORMS` (see
  `Tuist.Environment.runners_cluster_network_platforms/0`), so
  flipping an environment on is a values change, not a code change —
  enable a platform only when the matching region AND its physical
  path exist in that environment. Unrecognized fleets answer `false`:
  handing an unreachable hard override to an unknown runtime breaks
  caching outright, while withholding it merely falls back to default
  cache resolution.
  """
  def fleet_on_cluster_network?(fleet_name) do
    case fleet_platform(fleet_name) do
      nil -> false
      platform -> platform in Tuist.Environment.runners_cluster_network_platforms()
    end
  end

  @doc """
  Decode the JSON wire form of the shape catalog into the
  `:runner_*_shapes` config shape (atom keys, `memoryGb` →
  `:memory_gb`). The inverse of how Helm serialises the chart's
  `shapes` lists with `toJson`: a JSON array of objects with
  `vcpus`, `memoryGb`, and an optional `default`; unknown keys are
  ignored.

  Returns the shapes list, or `:error` for anything that isn't a
  JSON array of objects.
  """
  def parse_shapes_json(json) when is_binary(json) do
    case JSON.decode(json) do
      {:ok, list} when is_list(list) ->
        Enum.map(list, fn shape ->
          base = %{vcpus: shape["vcpus"], memory_gb: shape["memoryGb"]}
          base = if shape["default"] == true, do: Map.put(base, :default, true), else: base

          case shape["runsOn"] do
            %{"vcpus" => vcpus, "memoryGb" => memory_gb} -> Map.put(base, :runs_on, %{vcpus: vcpus, memory_gb: memory_gb})
            _ -> base
          end
        end)

      _ ->
        :error
    end
  end

  def parse_shapes_json(_), do: :error

  @doc """
  Decode the operator-defined Linux pool resources Helm injects.
  Pool names are suffixes; `linux_fleet_resources/0` combines them
  with the deployment's component prefix.
  """
  def parse_linux_pools_json(json) when is_binary(json) do
    case JSON.decode(json) do
      {:ok, pools} when is_list(pools) ->
        pools
        |> Enum.reduce_while([], fn pool, parsed ->
          case parse_linux_pool(pool) do
            {:ok, pool} -> {:cont, [pool | parsed]}
            :error -> {:halt, :error}
          end
        end)
        |> case do
          :error -> :error
          parsed -> Enum.reverse(parsed)
        end

      _ ->
        :error
    end
  end

  def parse_linux_pools_json(_), do: :error

  defp parse_linux_pool(%{"name" => name, "cpuMilli" => cpu_milli, "memoryMB" => memory_mb})
       when is_binary(name) and name != "" and is_integer(cpu_milli) and cpu_milli > 0 and is_integer(memory_mb) and
              memory_mb > 0 do
    {:ok, %{name: name, cpu_milli: cpu_milli, memory_mb: memory_mb}}
  end

  defp parse_linux_pool(_), do: :error

  @doc """
  Decode the JSON wire form of the macOS Xcode catalog into the
  `:runner_macos_xcode_versions` config shape (atom keys,
  `xcodeVersion` → `:xcode_version`). Mirrors `parse_shapes_json/1`
  for the macOS-side `xcodeVersions` Helm list.
  """
  def parse_xcode_versions_json(json) when is_binary(json) do
    case JSON.decode(json) do
      {:ok, list} when is_list(list) ->
        Enum.map(list, fn entry ->
          base = %{xcode_version: entry["xcodeVersion"]}
          if entry["default"] == true, do: Map.put(base, :default, true), else: base
        end)

      _ ->
        :error
    end
  end

  def parse_xcode_versions_json(_), do: :error

  @doc """
  Decode the JSON wire form of the Linux OS catalog into the
  `:runner_linux_os_versions` config shape (`osVersion` →
  `:os_version`). Mirrors `parse_xcode_versions_json/1` for the
  `runnersFleetLinux.osVersions` Helm list.
  """
  def parse_os_versions_json(json) when is_binary(json) do
    case JSON.decode(json) do
      {:ok, list} when is_list(list) ->
        Enum.map(list, fn entry ->
          base = %{os_version: entry["osVersion"]}
          if entry["default"] == true, do: Map.put(base, :default, true), else: base
        end)

      _ ->
        :error
    end
  end

  def parse_os_versions_json(_), do: :error

  @doc """
  Decode the JSON wire form of the macOS OS catalog into the
  `:runner_macos_os_versions` config shape (`osVersion` →
  `:os_version`, `xcodeVersions` → `:xcode_versions`), which Helm
  renders from `runnersFleet.macosVersions`.
  """
  def parse_macos_os_versions_json(json) when is_binary(json) do
    case JSON.decode(json) do
      {:ok, list} when is_list(list) ->
        Enum.map(list, fn entry ->
          base = %{os_version: entry["osVersion"]}
          base = if entry["default"] == true, do: Map.put(base, :default, true), else: base

          base =
            case entry["productVersion"] do
              version when is_binary(version) and version != "" -> Map.put(base, :product_version, version)
              _ -> base
            end

          case entry["xcodeVersions"] do
            versions when is_list(versions) -> Map.put(base, :xcode_versions, versions)
            _ -> base
          end
        end)

      _ ->
        :error
    end
  end

  def parse_macos_os_versions_json(_), do: :error

  defp shapes_config_key(:linux), do: :runner_linux_shapes
  defp shapes_config_key(:macos), do: :runner_macos_shapes

  defp normalize_shape(%{vcpus: vcpus, memory_gb: memory_gb} = shape) when is_integer(vcpus) and is_integer(memory_gb) do
    %{
      vcpus: vcpus,
      memory_gb: memory_gb,
      key: "#{vcpus}vcpu-#{memory_gb}gb",
      default?: Map.get(shape, :default, false),
      runs_on: normalize_runs_on(Map.get(shape, :runs_on))
    }
  end

  defp normalize_shape(_), do: nil

  defp normalize_runs_on(%{vcpus: vcpus, memory_gb: memory_gb}) when is_integer(vcpus) and is_integer(memory_gb),
    do: %{vcpus: vcpus, memory_gb: memory_gb}

  defp normalize_runs_on(_), do: nil

  defp normalize_linux_pool(%{name: name, cpu_milli: cpu_milli, memory_mb: memory_mb})
       when is_binary(name) and name != "" and is_integer(cpu_milli) and cpu_milli > 0 and is_integer(memory_mb) and
              memory_mb > 0 do
    %{name: name, cpu_milli: cpu_milli, memory_mb: memory_mb}
  end

  defp normalize_linux_pool(_), do: nil

  defp normalize_xcode_version(%{xcode_version: version} = entry) when is_binary(version) and version != "" do
    %{
      xcode_version: version,
      tag: xcode_version_tag(version),
      default?: Map.get(entry, :default, false)
    }
  end

  defp normalize_xcode_version(_), do: nil

  # Only Ubuntu releases (`ubuntu-<yy>.<mm>`) are runnable: the runner
  # image is built on Ubuntu, and the release decides the image tag.
  defp normalize_os_version(%{os_version: os_version} = entry) when is_binary(os_version) do
    case Regex.run(~r/^ubuntu-(\d{2})\.(\d{2})$/, os_version) do
      [_, year, month] ->
        %{
          os_version: os_version,
          tag: os_version_tag(os_version),
          label: "Ubuntu #{year}.#{month}",
          release: {String.to_integer(year), String.to_integer(month)},
          default?: Map.get(entry, :default, false)
        }

      nil ->
        nil
    end
  end

  defp normalize_os_version(_), do: nil

  defp normalize_macos_os_version(%{os_version: os_version} = entry) when is_binary(os_version) do
    case Regex.run(~r/^macos-(\d+)$/, os_version) do
      [_, major] ->
        release = String.to_integer(major)

        %{
          os_version: os_version,
          label: Map.get(@macos_release_names, release, "macOS #{release}"),
          version_label: "macOS #{Map.get(entry, :product_version) || release}",
          release: release,
          xcode_versions: Map.get(entry, :xcode_versions),
          default?: Map.get(entry, :default, false)
        }

      nil ->
        nil
    end
  end

  defp normalize_macos_os_version(_), do: nil

  # `ubuntu-22.04` → `ubuntu-22-04`, the suffix on its pool names and on
  # the `ghcr.io/tuist/tuist-linux-runner:<semver>-<tag>` image tags.
  defp os_version_tag(os_version), do: String.replace(os_version, ".", "-")

  # `26.5` → `26-5`, `26.4.1` → `26-4-1`. Matches the
  # `ghcr.io/tuist/tuist-runner:macos-<version-tag>` tag scheme the
  # runner-image release publishes.
  defp xcode_version_tag(version) when is_binary(version) do
    String.replace(version, ".", "-")
  end

  # `{parseable, [major, minor, patch], stable, prerelease segments}`,
  # compared descending: `26.10` above `26.9`, `27.0` above `27.0-beta`,
  # `27.0-beta-10` above `27.0-beta-6`, and unparseable versions last.
  defp xcode_version_sort_key(version) do
    case Regex.run(~r/^(\d+(?:\.\d+)*)(?:-(.+))?$/, version) do
      [_, release] -> {1, release_segments(release), 1, []}
      [_, release, prerelease] -> {1, release_segments(release), 0, prerelease_segments(prerelease)}
      nil -> {0, [], 0, [version]}
    end
  end

  defp release_segments(release) do
    segments = release |> String.split(".") |> Enum.map(&String.to_integer/1)
    segments ++ List.duplicate(0, max(3 - length(segments), 0))
  end

  defp prerelease_segments(prerelease) do
    prerelease
    |> String.split([".", "-"])
    |> Enum.map(fn segment ->
      case Integer.parse(segment) do
        {integer, ""} -> integer
        _ -> segment
      end
    end)
  end
end
