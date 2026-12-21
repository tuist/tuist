defmodule Tuist.Sandboxes.Xcode do
  @moduledoc """
  The Xcodes macOS sandboxes serve, and the template each one boots.

  Each Xcode is a template of its own, `macos-xcode-<xcode-dashes>`, which
  the macOS hosts clone from that Xcode's CI runner image
  (`infra/tart-kubelet/macos-sandboxes.md`). `macos` boots the default
  Xcode, the first of `versions/0`. A sandbox keeps its template for life, so
  a sandbox that names its Xcode keeps it when the default moves.

  Callers pick the Xcode with an exact `xcode_version`, as runner profiles
  do; Tuist does not read a repository's `.xcode-version`. A version the
  hosts do not serve is refused with the served list.

  Sandboxes serve the images runners run, with the same defaults: the chart
  renders both lists from the runner catalog (`tuist.macosSandboxDefault` and
  the helpers after it), and the default Xcode is the catalog's.

  An Xcode can run on more than one macOS release: `os_version` (`macos-27`,
  the values runner profiles take) picks the release next to the Xcode
  (`template_for/3`). The `macos` template runs the runner catalog's default
  release (`default_os_version/0`), each Xcode's own `macos-xcode-*` image
  `macos-26`, and a bundle's image the release its bundle names. Without an
  `os_version` a create runs on the default release when that serves its
  Xcode, as a runner profile without one does, and else on the Xcode's own.

  An Xcode that a served bundle holds has no image of its own: a create of its
  template boots the bundle's (`macos-<bundle>-xcode-<xcode-dashes>`,
  `bundle_template_for/2`), as CI jobs run on the bundle's pools, and the
  claim selects the Xcode in the guest. Its `macos-xcode-*` name stays the
  one callers and Amp Orb types use.
  """
  import Ecto.Changeset

  alias Tuist.Runners.Catalog
  alias Tuist.Sandboxes.MacosCapacity

  @default_template "macos"
  # The release each Xcode's own image runs: only a bundle's image runs
  # another one (`tuist.macosSandboxImageKey` in the chart).
  @unbundled_os_version "macos-26"

  @doc """
  The macOS release the `macos` template runs: the runner catalog's default
  (`Catalog.default_macos_os_version/0`), as the chart picks the image the
  template boots from it, else `macos-26`.
  """
  def default_os_version do
    case Catalog.default_macos_os_version() do
      %{os_version: os_version} -> os_version
      nil -> @unbundled_os_version
    end
  end

  @doc """
  The bundle whose image the `macos` template boots, as the chart's
  `tuist.macosSandboxDefault` picks it: the default release's bundle holding
  the default Xcode. `nil` when the default Xcode boots its own image.
  """
  def default_bundle do
    with [default | _] <- Tuist.Environment.macos_sandbox_xcode_versions(),
         os_version = default_os_version(),
         %{name: name} <-
           Enum.find(
             Tuist.Environment.macos_sandbox_bundles(),
             &(bundle_os_version(&1) == os_version and default in &1.xcode_versions)
           ) do
      name
    else
      _ -> nil
    end
  end

  @doc """
  The served Xcodes, the default first, then the Xcodes the served bundles
  hold. Empty when this server serves only the `macos` template.
  """
  def versions do
    case Tuist.Environment.macos_sandbox_xcode_versions() do
      [] ->
        []

      versions ->
        bundled = Enum.flat_map(Tuist.Environment.macos_sandbox_bundles(), & &1.xcode_versions)
        Enum.uniq(versions ++ bundled)
    end
  end

  @doc "The template a macOS sandbox boots for `version`; `nil` is the default Xcode's `macos`."
  def template(nil), do: @default_template
  def template(version) when is_binary(version), do: "macos-xcode-" <> String.replace(version, ".", "-")

  @doc """
  The served Xcode a template boots: the version whose `template/1` it is, or
  the default for `macos`. `nil` for any other template, or when this server
  serves only the `macos` template and so knows no version.
  """
  def version(template) do
    case {versions(), template} do
      {[default | _], @default_template} -> default
      {served, _} -> Enum.find(served, &(template(&1) == template)) || bundle_version(template)
    end
  end

  @doc "The template that boots `version` from the image of `bundle` (`bundle-27`)."
  def bundle_template(bundle, version), do: "macos-#{bundle}-xcode-" <> String.replace(version, ".", "-")

  @doc """
  The template a create of `template` boots: the served bundle holding its
  Xcode, once a connected host has that bundle's template ready; otherwise
  `template`. The default `macos` keeps its warm VMs and is never moved.
  """
  def bundle_template_for(_account, template) when is_binary(template) and template != @default_template do
    with version when is_binary(version) <- Enum.find(versions(), &(template(&1) == template)),
         %{name: bundle} <- Enum.find(Tuist.Environment.macos_sandbox_bundles(), &(version in &1.xcode_versions)),
         bundle_template = bundle_template(bundle, version),
         true <- MacosCapacity.template_ready?(bundle_template) do
      bundle_template
    else
      _ -> template
    end
  end

  def bundle_template_for(_account, template), do: template

  @doc """
  The template a host restores an archive of `template` under. An Xcode's own
  `macos-xcode-*` template that a served bundle now holds is no longer on any
  host, so its archives restore under that bundle's template of the Xcode, as
  its creates boot (`bundle_template_for/2`). The host only checks that the
  archive's image is in the template's repository and clones that image by
  digest, so the archived disks boot unchanged. Production stranded every
  archived `macos-xcode-*` sandbox this way when its Xcodes moved into
  bundles on 2026-12-02.
  """
  def restore_template(template), do: bundle_template_for(nil, template)

  @doc """
  The macOS releases the served Xcodes run on, as
  `[%{os_version:, xcode_versions:}]`, the default release first. Empty when
  this server serves only the `macos` template.
  """
  def os_versions do
    case Tuist.Environment.macos_sandbox_xcode_versions() do
      [] ->
        []

      [default | own] ->
        releases =
          [{default_os_version(), [default]}, {@unbundled_os_version, own}] ++
            Enum.map(Tuist.Environment.macos_sandbox_bundles(), &{bundle_os_version(&1), &1.xcode_versions})

        for os_version <- releases |> Enum.map(&elem(&1, 0)) |> Enum.uniq(),
            xcodes = for({^os_version, xcodes} <- releases, xcode <- xcodes, do: xcode),
            xcodes != [] do
          %{os_version: os_version, xcode_versions: Enum.uniq(xcodes)}
        end
    end
  end

  @doc """
  The template a create of `template` boots on the macOS release
  `os_version`: `{:ok, template}`, or
  `{:error, {:unserved_macos_version, xcode_version, os_version}}` when no
  image holds the template's Xcode on that release.

  Without an `os_version` it runs on the default release
  (`default_os_version/0`) when that serves the template's Xcode, and
  otherwise is `bundle_template_for/2`, the Xcode's Tahoe template. With one,
  the default `macos` stays on the default release, where its warm VMs are;
  any other pair boots the template of a bundle of that release holding the
  Xcode, a ready one first, else the Xcode's own image on the release it runs.
  A bundle no host has ready yet is still the answer when nothing else serves
  the pair: placement then waits for a host to prepare it.
  """
  def template_for(account, template, nil) do
    os_version = default_os_version()
    version = requested_version(template)

    if os_version != @unbundled_os_version and
         Enum.any?(os_versions(), &(&1.os_version == os_version and version in &1.xcode_versions)),
       do: template_for(account, template, os_version),
       else: {:ok, bundle_template_for(account, template)}
  end

  def template_for(_account, template, os_version) when is_binary(template) and is_binary(os_version) do
    # Already the template of a bundle of that release, as a repository's
    # source resolved it (`ClaudeCodeSnapshots.mac_source/3`).
    if bundle_os_version(template) == os_version,
      do: {:ok, template},
      else: served_template(template, requested_version(template), os_version)
  end

  defp served_template(_template, nil, os_version), do: {:error, {:unserved_macos_version, nil, os_version}}

  defp served_template(template, version, os_version) do
    own? = os_version == @unbundled_os_version and version in Tuist.Environment.macos_sandbox_xcode_versions()
    bundled = bundle_templates(version, os_version)

    cond do
      template == @default_template and os_version == default_os_version() -> {:ok, template}
      ready = Enum.find(bundled, &MacosCapacity.template_ready?/1) -> {:ok, ready}
      own? -> {:ok, template(version)}
      bundled != [] -> {:ok, hd(bundled)}
      true -> {:error, {:unserved_macos_version, version, os_version}}
    end
  end

  # The templates of the bundles of `os_version` that hold `version`.
  defp bundle_templates(version, os_version) do
    Tuist.Environment.macos_sandbox_bundles()
    |> Enum.filter(&(bundle_os_version(&1) == os_version and version in &1.xcode_versions))
    |> Enum.map(&bundle_template(&1.name, version))
  end

  # The served Xcode a create of `template` asked for: the default's for
  # `macos`, else the one whose `macos-xcode-*` name it is.
  defp requested_version(@default_template), do: List.first(versions())
  defp requested_version(template), do: Enum.find(versions(), &(template(&1) == template))

  # The macOS release a bundle's image runs, or the one of the bundle whose
  # template `template` is.
  defp bundle_os_version(%{} = bundle), do: Map.get(bundle, :os_version, @unbundled_os_version)

  defp bundle_os_version(template) when is_binary(template) do
    Enum.find_value(Tuist.Environment.macos_sandbox_bundles(), fn bundle ->
      if Enum.any?(bundle.xcode_versions, &(bundle_template(bundle.name, &1) == template)),
        do: bundle_os_version(bundle)
    end)
  end

  defp bundle_version(template) do
    Enum.find_value(Tuist.Environment.macos_sandbox_bundles(), fn bundle ->
      Enum.find(bundle.xcode_versions, &(bundle_template(bundle.name, &1) == template))
    end)
  end

  @doc """
  Validates `:xcode_version`: only a macOS platform takes one, and it must be
  served. An `:os_version` is macOS only too; `template_for/3` checks that it
  is served.
  """
  def validate(changeset) do
    changeset |> validate_xcode_version() |> validate_os_version()
  end

  defp validate_os_version(changeset) do
    if Map.has_key?(changeset.types, :os_version) and get_field(changeset, :os_version) != nil and
         get_field(changeset, :platform) != :darwin,
       do: add_error(changeset, :os_version, "is only supported on macOS (platform darwin)"),
       else: changeset
  end

  defp validate_xcode_version(changeset) do
    case get_field(changeset, :xcode_version) do
      nil ->
        changeset

      version ->
        cond do
          get_field(changeset, :platform) != :darwin ->
            add_error(changeset, :xcode_version, "is only supported on macOS (platform darwin)")

          version in versions() ->
            changeset

          versions() == [] ->
            add_error(changeset, :xcode_version, "is not available: this server's macOS sandboxes serve one Xcode")

          true ->
            add_error(changeset, :xcode_version, "must be one of: %{versions}", versions: Enum.join(versions(), ", "))
        end
    end
  end

  @doc "`:ok` when a macOS sandbox can boot `version`, otherwise `{:error, {:unserved_xcode_version, version}}`."
  def served(nil), do: :ok
  def served(version), do: if(version in versions(), do: :ok, else: {:error, {:unserved_xcode_version, version}})
end
