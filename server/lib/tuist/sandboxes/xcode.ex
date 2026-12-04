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

  An Xcode that a served bundle holds has no image of its own: a create of its
  template boots the bundle's (`macos-<bundle>-xcode-<xcode-dashes>`,
  `bundle_template_for/2`), as CI jobs run on the bundle's pools, and the
  claim selects the Xcode in the guest. Its `macos-xcode-*` name stays the
  one callers and Amp Orb types use.
  """
  import Ecto.Changeset

  alias Tuist.Sandboxes.MacosCapacity

  @default_template "macos"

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

  defp bundle_version(template) do
    Enum.find_value(Tuist.Environment.macos_sandbox_bundles(), fn bundle ->
      Enum.find(bundle.xcode_versions, &(bundle_template(bundle.name, &1) == template))
    end)
  end

  @doc """
  Validates `:xcode_version`: only a macOS platform takes one, and it must be
  served.
  """
  def validate(changeset) do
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
