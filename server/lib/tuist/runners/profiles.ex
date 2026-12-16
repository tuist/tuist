defmodule Tuist.Runners.Profiles do
  @moduledoc """
  CRUD + dispatch lookup for account-scoped Runner Profiles.

  A profile is a per-account alias for one entry in the shape
  catalog (see `Tuist.Runners.Catalog`). Customers reference it in
  `runs-on:` as `<Profile.prefix()><name>` (env-specific prefix); the
  dispatch path resolves `(account, requested-label)` through
  `match_for_dispatch/2` to the profile, then through the catalog to
  the K8s shape pool.

  All operations are pure Postgres — there is no K8s round-trip
  on profile mutation. The shape pools the profiles point at are
  pre-rendered by Helm (`runnersFleetLinux.shapes`), so a profile
  create / update never needs to materialise a new pool.

  ## Name immutability

  Profile name is the identity in `runs-on:`. Renaming would break
  every workflow that references the old name silently (the next
  dispatch would return `:no_matching_profile`), so `update/2`
  refuses to change `name`. Customers wanting a new name create a
  new profile, update workflows, then delete the old one.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Images
  alias Tuist.Repo
  alias Tuist.Runners.CacheVolumes
  alias Tuist.Runners.Catalog
  alias Tuist.Runners.Profile

  @max_per_account 10

  @resource_fields ~w(vcpus memory_gb xcode_version os_version account_image_id)

  @doc """
  Cap on profiles per account. Surfaced so the LiveView can disable
  the "New profile" CTA when reached.
  """
  def max_per_account, do: @max_per_account

  @doc """
  Profiles for the given account, ordered by name for stable UI
  rendering.
  """
  def list_for_account(%{id: account_id}) do
    Profile
    |> where([p], p.account_id == ^account_id)
    |> order_by([p], asc: p.name)
    |> Repo.all()
  end

  @doc """
  Fetch one profile by `(account, name)`. Returns `nil` when not
  found.
  """
  def get_by_name(%{id: account_id}, name) when is_binary(name) do
    Repo.get_by(Profile, account_id: account_id, name: name)
  end

  @doc """
  Create a profile under `account`. The catalog data passed into the
  schema validation is keyed off the profile's `platform`:

    * Linux profiles validate against `Catalog.shapes(:linux)`.
    * macOS profiles validate against `Catalog.shapes(:macos)` plus
      `Catalog.xcode_versions/0`.

  Per-account cap applies across platforms.
  """
  def create(%{id: account_id}, attrs) do
    attrs = Map.put(stringify_keys(attrs), "account_id", account_id)
    attrs = put_default_os_version(attrs, parse_platform(attrs))

    if count_for_account(account_id) >= @max_per_account do
      {:error, :max_profiles_reached}
    else
      %Profile{}
      |> Profile.changeset(attrs, catalog_opts_for(parse_platform(attrs)))
      |> validate_account_image(account_id)
      |> Repo.insert()
    end
  end

  @doc """
  The auto-bootstrapped Linux profile name. Surfaced so callers can
  reason about which row is "the default" without re-encoding the
  string.
  """
  def default_linux_name, do: "linux"

  @doc """
  The auto-bootstrapped macOS profile name. Parallel to
  `default_linux_name/0`.
  """
  def default_macos_name, do: "macos"

  @doc """
  Insert the per-account protected `linux` profile, matching the
  catalog default shape so `runs-on: <prefix>linux` always lands on
  the warm pool. Idempotent — a no-op when a row with the same name
  already exists, since `name` is the unique key per account.

  Called from `Accounts.create_user` / `Accounts.create_organization`
  inside the same Multi as the Account insert; failing here aborts
  the whole transaction so no account ever lands without its default
  profile. The per-account `@max_per_account` cap is intentionally
  bypassed — the customer didn't create this row.
  """
  def create_default_for_account(%{id: account_id}) do
    case Catalog.default_shape(:linux) do
      nil ->
        {:error, :no_catalog_default}

      default ->
        attrs = %{
          "account_id" => account_id,
          "name" => default_linux_name(),
          "platform" => "linux",
          "vcpus" => default.vcpus,
          "memory_gb" => default.memory_gb,
          "protected" => true
        }

        attrs = put_default_os_version(attrs, :linux)

        %Profile{}
        |> Profile.changeset(attrs, catalog_opts_for(:linux))
        |> Repo.insert(on_conflict: :nothing, conflict_target: [:account_id, :name])
    end
  end

  @doc """
  Same as `create_default_for_account/1`, for macOS. Inserts the
  protected `macos` profile carrying the catalog default shape +
  Xcode version so `runs-on: <prefix>macos` always lands on the warm
  macOS pool. Idempotent — a no-op when a `macos` row already exists
  for the account.

  Called alongside `create_default_for_account/1` from
  `Accounts.create_user` / `Accounts.create_organization` inside the
  same Multi. Failing here aborts the whole account-creation
  transaction — every account always has both a Linux and a macOS
  protected profile so the env's default `tuist-…-linux` /
  `tuist-…-macos` labels always resolve.
  """
  def create_default_macos_for_account(%{id: account_id}) do
    with default_shape when not is_nil(default_shape) <- Catalog.default_shape(:macos),
         default_xcode when not is_nil(default_xcode) <- Catalog.default_xcode_version() do
      attrs = %{
        "account_id" => account_id,
        "name" => default_macos_name(),
        "platform" => "macos",
        "vcpus" => default_shape.vcpus,
        "memory_gb" => default_shape.memory_gb,
        "xcode_version" => default_xcode.xcode_version,
        "protected" => true
      }

      attrs = put_default_os_version(attrs, :macos)

      %Profile{}
      |> Profile.changeset(attrs, catalog_opts_for(:macos))
      |> Repo.insert(on_conflict: :nothing, conflict_target: [:account_id, :name])
    else
      # Self-hosted servers without a macOS runner catalog (no fleet,
      # tests without the macos stubs) skip the macOS protected
      # profile rather than aborting the account-creation Multi. The
      # account just won't have a default macOS dispatch target;
      # `tuist-…-macos` labels will return RunnerNotFound until an
      # operator wires the catalog.
      _ -> {:ok, :no_macos_capable}
    end
  end

  @doc """
  Update a profile's resources and cache writer policy. Omitted fields keep
  their value. `name` and `platform` cannot change post-create (see module
  docs). Passing either is silently ignored. The shape and Xcode version are
  validated against the catalog only when `attrs` set `vcpus`, `memory_gb`, or
  `xcode_version`, so a profile whose shape left the catalog can still change
  which branches save its cache volumes. Narrowing the cache writer policy
  revokes pending saves it no longer allows.
  """
  def update(%Profile{platform: platform} = profile, attrs) do
    attrs =
      attrs
      |> stringify_keys()
      |> Map.drop(["name", "account_id", "platform"])

    changeset =
      if Enum.any?(@resource_fields, &Map.has_key?(attrs, &1)) do
        # A Linux row an older replica wrote without an OS runs on the
        # default; a resource edit records that rather than failing.
        attrs =
          if platform == :linux and is_nil(profile.os_version), do: put_default_os_version(attrs, :linux), else: attrs

        profile
        |> Profile.changeset(attrs, catalog_opts_for(platform))
        |> validate_account_image(profile.account_id)
      else
        Profile.cache_settings_changeset(profile, attrs)
      end

    update_revoking_writers(changeset)
  end

  # Only the account's own image, and only one that passed the guest
  # contract, can be selected. Another account's image ID reads as absent.
  defp validate_account_image(changeset, account_id) do
    Ecto.Changeset.validate_change(changeset, :account_image_id, fn :account_image_id, id ->
      cond do
        not Environment.runner_linux_image_pools?() ->
          [account_image_id: "account images are not available on runners yet"]

        not FeatureFlags.account_images_enabled?(%Account{id: account_id}) ->
          [account_image_id: "account images are not enabled for this account"]

        match?({:ok, _}, Images.runner_image(%{id: account_id}, id)) ->
          []

        true ->
          [account_image_id: "must be one of this account's converted images"]
      end
    end)
  end

  defp update_revoking_writers(changeset) do
    if Enum.any?(
         [:cache_writer_all_branches, :cache_writer_default_branch, :cache_writer_branches],
         &Map.has_key?(changeset.changes, &1)
       ) do
      Repo.transaction(fn ->
        with {:ok, profile} <- Repo.update(changeset),
             :ok <- CacheVolumes.revoke_profile_writers(profile) do
          profile
        else
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)
    else
      Repo.update(changeset)
    end
  end

  @doc """
  Delete a profile. Workflows still referencing it will hit
  `:no_matching_profile` on their next dispatch; in-flight Pods
  already claimed against the corresponding shape pool finish
  normally (the shape pool isn't going anywhere).

  Protected profiles (the per-account `linux` default) refuse
  deletion — every account always has a Linux profile so the
  `<prefix>linux` label always resolves.
  """
  def delete(%Profile{protected: true}), do: {:error, :protected}

  def delete(%Profile{} = profile) do
    Repo.transaction(fn ->
      with {:ok, deleted} <- Repo.delete(profile),
           :ok <- CacheVolumes.revoke_profile_writers({:deleted, deleted}) do
        deleted
      else
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  @doc """
  The runner catalog: the shapes, Xcode versions, Linux OS versions and macOS releases a profile can use, for API
  and agent clients. A macOS release lists the Xcode versions built for it.
  """
  def catalog do
    %{
      shapes:
        for platform <- Profile.platforms(), shape <- Catalog.shapes(platform) do
          %{platform: to_string(platform), vcpus: shape.vcpus, memory_gb: shape.memory_gb, default: shape.default?}
        end,
      xcode_versions: Enum.map(Catalog.xcode_versions(), &%{xcode_version: &1.xcode_version, default: &1.default?}),
      os_versions: Enum.map(Catalog.os_versions(), &%{os_version: &1.os_version, label: &1.label, default: &1.default?}),
      macos_os_versions:
        Enum.map(
          Catalog.macos_os_versions(),
          &%{
            os_version: &1.os_version,
            label: &1.label,
            default: &1.default?,
            xcode_versions: Enum.map(Catalog.xcode_versions_for_macos(&1.os_version), fn x -> x.xcode_version end)
          }
        )
    }
  end

  @doc """
  Describes a failed profile mutation in one message for API and agent
  clients. An unavailable shape or Xcode version lists the catalog's options.
  """
  def error_message(:max_profiles_reached),
    do:
      "The account already has the maximum of #{@max_per_account} runner profiles. Delete a profile before creating another."

  def error_message(:protected), do: "This profile is a default and can't be deleted."

  def error_message(%Ecto.Changeset{errors: errors} = changeset) do
    platform = Ecto.Changeset.get_field(changeset, :platform)

    os_version = Ecto.Changeset.get_field(changeset, :os_version)

    errors
    |> Enum.map(&describe_error(&1, platform, os_version))
    |> Enum.uniq()
    |> Enum.join(" ")
  end

  defp describe_error({field, {message, opts}}, platform, os_version) do
    cond do
      opts[:validation] == :shape ->
        shapes = Enum.map_join(Catalog.shapes(platform), ", ", &"#{&1.vcpus} vCPU / #{&1.memory_gb} GB")
        "vcpus and memory_gb must match an available #{platform} shape: #{shapes}."

      opts[:validation] == :os_version ->
        os_versions = if platform == :macos, do: Catalog.macos_os_versions(), else: Catalog.os_versions()
        "os_version must be one of: #{Enum.map_join(os_versions, ", ", & &1.os_version)}."

      opts[:validation] == :xcode_version_for_os ->
        xcodes = os_version |> Catalog.xcode_versions_for_macos() |> Enum.map_join(", ", & &1.xcode_version)
        "xcode_version must be one of the versions built for #{os_version}: #{xcodes}."

      opts[:validation] == :xcode_version ->
        "xcode_version must be one of: #{Enum.map_join(Catalog.xcode_versions(), ", ", & &1.xcode_version)}."

      opts[:constraint] == :unique ->
        "#{String.capitalize(message)}."

      true ->
        message =
          Regex.replace(~r/%{(\w+)}/, message, fn _, key ->
            opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
          end)

        "#{field} #{message}."
    end
  end

  @doc """
  Locks the profile a job was dispatched to, for reading its cache writer
  policy inside a transaction. Returns `nil` for labels that resolved to a
  legacy pool or a profile that no longer exists.
  """
  def lock_for_dispatch_label(account_id, label) do
    with %Ecto.Query{} = query <- dispatch_label_query(account_id, label), do: Repo.one(lock(query, "FOR SHARE"))
  end

  @doc """
  The profile a job was dispatched to, or `nil` like `lock_for_dispatch_label/2`.
  """
  def get_for_dispatch_label(account_id, label) do
    with %Ecto.Query{} = query <- dispatch_label_query(account_id, label), do: Repo.one(query)
  end

  defp dispatch_label_query(account_id, label) when is_binary(label) do
    prefix = Profile.prefix()

    case label do
      ^prefix <> name -> from(p in Profile, where: p.account_id == ^account_id and p.name == ^name)
      _ -> nil
    end
  end

  defp dispatch_label_query(_account_id, _label), do: nil

  @doc """
  Resolve `(account, requested_labels)` → profile, mirroring the
  case-insensitive label matching the dispatch layer used pre-
  profiles. Returns `{:ok, profile}` or `{:error,
  :no_matching_profile}`.
  """
  def match_for_dispatch(%{id: account_id}, requested_labels) when is_list(requested_labels) do
    needles =
      requested_labels
      |> Enum.filter(&is_binary/1)
      |> MapSet.new(&String.downcase/1)

    Profile
    |> where([p], p.account_id == ^account_id)
    |> Repo.all()
    |> Enum.find(fn profile ->
      MapSet.member?(needles, String.downcase(Profile.dispatch_label(profile)))
    end)
    |> case do
      nil -> {:error, :no_matching_profile}
      %Profile{account_image_id: nil} = profile -> {:ok, profile}
      profile -> {:ok, Repo.preload(profile, :account_image)}
    end
  end

  defp count_for_account(account_id) do
    Profile
    |> where([p], p.account_id == ^account_id)
    |> Repo.aggregate(:count, :id)
  end

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn
      {k, v} when is_atom(k) -> {Atom.to_string(k), v}
      {k, v} -> {k, v}
    end)
  end

  defp parse_platform(%{"platform" => "linux"}), do: :linux
  defp parse_platform(%{"platform" => "macos"}), do: :macos
  defp parse_platform(%{"platform" => :linux}), do: :linux
  defp parse_platform(%{"platform" => :macos}), do: :macos
  # Mirror the schema default: an unset platform attr means Linux.
  defp parse_platform(_), do: :linux

  defp catalog_opts_for(:linux), do: [shapes: Catalog.shapes(:linux), os_versions: Catalog.os_versions()]

  defp catalog_opts_for(:macos),
    do: [
      shapes: Catalog.shapes(:macos),
      xcode_versions: Catalog.xcode_versions(),
      os_versions: Catalog.macos_os_versions()
    ]

  # A new profile that names no OS gets its platform's catalog default.
  defp put_default_os_version(attrs, platform) do
    default = if platform == :macos, do: Catalog.default_macos_os_version(), else: Catalog.default_os_version()

    case {Map.get(attrs, "os_version"), default} do
      {os_version, _} when is_binary(os_version) and os_version != "" -> attrs
      {_, nil} -> attrs
      {_, default} -> Map.put(attrs, "os_version", default.os_version)
    end
  end
end
