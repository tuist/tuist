defmodule Tuist.Runners.Profile do
  @moduledoc """
  Account-scoped Runner Profile. Customers reference the profile in
  GitHub Actions workflows as `runs-on: <prefix><name>` — see
  `prefix/0` — and the dispatch path resolves
  `(account, requested-label)` through the profile to the matching
  pool.

  Profiles are platform-specific. The dimensions that vary by
  platform:

    * `:linux` — `(vcpus, memory_gb)` plus an `os_version`, picked from
      `Tuist.Runners.Catalog.shapes(:linux)` and `Catalog.os_versions/0`.
      The pool is keyed on both, like macOS's Xcode version.
    * `:macos` — `(vcpus, memory_gb)` plus an `xcode_version` and an
      `os_version`, picked from `Catalog.shapes(:macos)`,
      `Catalog.xcode_versions/0` and `Catalog.macos_os_versions/0`. The
      pool is keyed on all three, so a profile resolves to the pool
      running that shape with that Xcode on that macOS.
      The Xcode version pins the runner image's
      `:macos-<dashes>-<semver>` tag.

  The cache writer policy decides which GitHub jobs running on the
  profile save custom cache volumes: jobs on the repository's default
  branch, unless turned off, and jobs on additional branches. See
  `Tuist.Runners.CacheVolumes`.

  Cached checkouts, on by default, let macOS and Linux jobs start with
  their repository already checked out.

  Backed by [priv/repo/migrations/20260527130000_create_runner_profiles.exs](priv/repo/migrations/20260527130000_create_runner_profiles.exs)
  and [priv/repo/migrations/20260602144624_add_platform_and_xcode_to_runner_profiles.exs](priv/repo/migrations/20260602144624_add_platform_and_xcode_to_runner_profiles.exs).
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.Images.Image

  @name_format ~r/^[a-z][a-z0-9-]{0,31}$/

  # `runner` / `runners` / `tuist` keep the dispatch-label
  # prefix namespace clean (e.g. `runs-on: tuist-tuist`).
  @reserved_names ~w(runner runners tuist)

  @platforms [:linux, :macos]

  @max_cache_writer_branches 20

  schema "runner_profiles" do
    field :name, :string
    # Default `:linux` matches the migration's column default and
    # keeps Linux-only callers (the LiveView form, tests, the per-
    # account bootstrap) working without threading platform through
    # every attrs map. macOS callers must set it explicitly.
    field :platform, Ecto.Enum, values: @platforms, default: :linux
    field :vcpus, :integer
    field :memory_gb, :integer
    field :xcode_version, :string
    # The OS release the profile's pool runs: an Ubuntu release from
    # `Catalog.os_versions/0` (`ubuntu-24.04`) on Linux, a macOS release
    # from `Catalog.macos_os_versions/0` (`macos-27`) on macOS. NULL on
    # Linux rows written before the column existed, which run on the
    # default, and on macOS rows written before macOS profiles could pick
    # one, which run on Tahoe (`macos-26`).
    field :os_version, :string
    field :protected, :boolean, default: false
    # Every branch of the repository saves, a merge queue's included. Forks, also
    # in a merge queue, and pull_request_target never have a writer branch, so
    # they never do. When false, only the default branch, if enabled, and the
    # branches below save.
    field :cache_writer_all_branches, :boolean, default: true
    field :cache_writer_default_branch, :boolean, default: true
    # Branches that save besides the default branch. nil when there are none.
    field :cache_writer_branches, {:array, :string}
    field :cached_checkouts, :boolean, default: true
    field :docker_cache, :boolean, default: true

    belongs_to :account, Account
    # A Linux profile's jobs run this account image (`Tuist.Images`) instead
    # of the OS release's Tuist runner image, on a pool of its own
    # (`Catalog.pool_name/1`). NULL runs `os_version`.
    belongs_to :account_image, Image, type: UUIDv7

    timestamps(type: :utc_datetime)
  end

  @doc """
  All supported platforms.
  """
  def platforms, do: @platforms

  def max_cache_writer_branches, do: @max_cache_writer_branches

  @doc """
  Changeset for create / update.

  `opts` carries the catalog data the schema validates against. The
  schema doesn't touch `Tuist.Runners.Catalog` directly so tests can
  drive validation with a fixed catalog without mocking module-level
  Application config:

    * `:shapes` — the `(vcpus, memory_gb)` list for *this profile's
      platform*. Required.
    * `:xcode_versions` — list of supported Xcode versions. Only
      consulted for macOS profiles; ignored for Linux.
    * `:os_versions` — the platform's OS catalog: Ubuntu releases
      (`Catalog.os_versions/0`) for Linux, macOS releases
      (`Catalog.macos_os_versions/0`) for macOS.
  """
  def changeset(profile, attrs, opts \\ []) when is_list(opts) do
    shapes = Keyword.get(opts, :shapes, [])
    xcode_versions = Keyword.get(opts, :xcode_versions, [])
    os_versions = Keyword.get(opts, :os_versions, [])

    changeset =
      profile
      |> cast(attrs, [
        :account_id,
        :name,
        :platform,
        :vcpus,
        :memory_gb,
        :xcode_version,
        :os_version,
        :protected,
        :cache_writer_all_branches,
        :cache_writer_default_branch,
        :cache_writer_branches,
        :cached_checkouts,
        :docker_cache,
        :account_image_id
      ])
      |> validate_required([
        :account_id,
        :name,
        :platform,
        :vcpus,
        :memory_gb,
        :cache_writer_all_branches,
        :cache_writer_default_branch
      ])
      |> update_change(:name, &normalize_name/1)
      |> validate_format(:name, @name_format,
        message: "must start with a letter and contain only lowercase letters, digits, and hyphens"
      )
      |> validate_length(:name, max: 32)
      |> validate_exclusion(:name, @reserved_names)
      |> unique_constraint([:account_id, :name],
        message: "a profile with this name already exists in this account"
      )
      |> foreign_key_constraint(:account_id)
      |> foreign_key_constraint(:account_image_id)
      |> validate_cache_writer_branches()

    case get_field(changeset, :platform) do
      :linux ->
        changeset
        |> put_change(:xcode_version, nil)
        |> validate_required([:os_version])
        |> validate_shape(shapes)
        |> validate_os_version(os_versions)

      :macos ->
        changeset
        |> validate_change(:account_image_id, fn
          :account_image_id, nil -> []
          :account_image_id, _ -> [account_image_id: "is only available for Linux profiles"]
        end)
        |> validate_required([:xcode_version])
        |> validate_shape(shapes)
        |> validate_xcode_version(xcode_versions)
        |> validate_macos_os_version(os_versions)

      _ ->
        changeset
    end
  end

  @doc """
  Changeset for the cache settings alone: the writer policy, cached
  checkouts and the Docker cache. Unlike `changeset/3` it does not validate the profile's shape
  against the current catalog.
  """
  def cache_settings_changeset(profile, attrs) do
    profile
    |> cast(attrs, [
      :cache_writer_all_branches,
      :cache_writer_default_branch,
      :cache_writer_branches,
      :cached_checkouts,
      :docker_cache
    ])
    |> validate_required([:cache_writer_all_branches, :cache_writer_default_branch, :cached_checkouts, :docker_cache])
    |> validate_cache_writer_branches()
  end

  defp validate_cache_writer_branches(changeset) do
    changeset
    |> update_change(:cache_writer_branches, &normalize_cache_writer_branches/1)
    |> validate_length(:cache_writer_branches, max: @max_cache_writer_branches)
    |> validate_change(:cache_writer_branches, &validate_cache_writer_branches/2)
  end

  defp normalize_name(nil), do: nil
  defp normalize_name(name) when is_binary(name), do: name |> String.trim() |> String.downcase()

  defp normalize_cache_writer_branches(nil), do: nil

  defp normalize_cache_writer_branches(branches) do
    case branches |> Enum.map(&String.trim/1) |> Enum.uniq() do
      [] -> nil
      branches -> branches
    end
  end

  defp validate_cache_writer_branches(field, branches) do
    if Enum.all?(branches, &valid_cache_writer_branch?/1),
      do: [],
      else: [{field, "must be branch names, optionally with * wildcards"}]
  end

  @doc """
  Whether `branch` is a valid cache writer branch name or `*` pattern.
  """
  def valid_cache_writer_branch?(branch) when is_binary(branch) do
    byte_size(branch) in 1..200 and Regex.match?(~r/\A[a-zA-Z0-9*][a-zA-Z0-9_.\/*-]*\z/, branch) and
      not String.contains?(branch, ["..", "//"]) and not String.ends_with?(branch, ["/", ".", ".lock"])
  end

  def valid_cache_writer_branch?(_branch), do: false

  @doc """
  Whether the profile's policy lets a job save under its writer `branch`, nil
  for a job that only reads.
  """
  def cache_writer?(%__MODULE__{} = profile, branch) do
    (profile.cache_writer_all_branches and is_binary(branch)) or
      cache_writer_branch?(profile.cache_writer_branches, branch)
  end

  @doc """
  Whether `branch` matches one of the cache writer patterns. `*` matches any
  sequence of characters, including `/`. A merge queue's branch only matches a
  pattern that names the queue, such as `gh-readonly-queue/*`: its changes have
  not merged and may never, so a broader pattern such as `*` does not cover it.
  """
  def cache_writer_branch?(patterns, branch) when is_list(patterns) and is_binary(branch) do
    Enum.any?(patterns, fn pattern ->
      source = pattern |> String.split("*") |> Enum.map_join(".*", &Regex.escape/1)

      Regex.match?(Regex.compile!("\\A" <> source <> "\\z"), branch) and
        (String.starts_with?(pattern, "gh-readonly-queue") or not merge_queue_branch?(branch))
    end)
  end

  def cache_writer_branch?(_patterns, _branch), do: false

  @doc """
  Whether `branch` is one GitHub creates for a merge queue entry.
  """
  def merge_queue_branch?(branch), do: is_binary(branch) and String.starts_with?(branch, "gh-readonly-queue/")

  defp validate_shape(changeset, catalog) do
    vcpus = get_field(changeset, :vcpus)
    memory_gb = get_field(changeset, :memory_gb)

    cond do
      is_nil(vcpus) or is_nil(memory_gb) ->
        changeset

      Enum.any?(catalog, fn shape -> shape.vcpus == vcpus and shape.memory_gb == memory_gb end) ->
        changeset

      true ->
        add_error(changeset, :vcpus, "must match one of the available resource configurations", validation: :shape)
    end
  end

  defp validate_xcode_version(changeset, catalog) do
    xcode_version = get_field(changeset, :xcode_version)

    cond do
      is_nil(xcode_version) ->
        changeset

      Enum.any?(catalog, fn xcode -> xcode.xcode_version == xcode_version end) ->
        changeset

      true ->
        add_error(changeset, :xcode_version, "must match one of the available Xcode versions", validation: :xcode_version)
    end
  end

  # A macOS row without an OS runs on Tahoe (`Catalog.macos_os_versions/0`).
  # A release that lists the Xcodes built for it only takes those.
  defp validate_macos_os_version(changeset, catalog) do
    os_version = get_field(changeset, :os_version)
    xcode_version = get_field(changeset, :xcode_version)

    case is_nil(os_version) or Enum.find(catalog, &(&1.os_version == os_version)) do
      true ->
        changeset

      nil ->
        add_error(changeset, :os_version, "must match one of the available operating systems", validation: :os_version)

      %{xcode_versions: built} when is_list(built) and is_binary(xcode_version) ->
        if xcode_version in built,
          do: changeset,
          else:
            add_error(changeset, :xcode_version, "is not available on this operating system",
              validation: :xcode_version_for_os
            )

      _ ->
        changeset
    end
  end

  defp validate_os_version(changeset, catalog) do
    os_version = get_field(changeset, :os_version)

    cond do
      is_nil(os_version) ->
        changeset

      Enum.any?(catalog, &(&1.os_version == os_version)) ->
        changeset

      true ->
        add_error(changeset, :os_version, "must match one of the available operating systems", validation: :os_version)
    end
  end

  @doc """
  The `runs-on:` prefix every profile-routed label carries on this
  deployment. Production stays plain `tuist-` for the simplest
  customer-visible form; non-production envs add the env name so
  the shared GitHub App installation cannot cross-route between
  envs (staging's `tuist-staging-foo` and production's `tuist-foo`
  occupy disjoint label namespaces).
  """
  def prefix do
    case Environment.env() do
      :stag -> "tuist-staging-"
      :can -> "tuist-canary-"
      _ -> "tuist-"
    end
  end

  @doc """
  The customer-facing label this profile resolves from in
  `runs-on:`. Stable for a profile's lifetime since `name` is
  immutable post-create (see `Profiles.update/2`).
  """
  def dispatch_label(%__MODULE__{name: name}) when is_binary(name) and name != "" do
    prefix() <> name
  end
end
