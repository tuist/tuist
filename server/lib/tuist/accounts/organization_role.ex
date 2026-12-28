defmodule Tuist.Accounts.OrganizationRole do
  @moduledoc """
  What a role grants in one organization: the permission keys its members hold
  (`permissions`) and the ones an agent acting for them may use
  (`agent_permissions`, always a subset).

  Every organization has one row per preset role (`admin`, `user`, `viewer`),
  seeded from `Tuist.Authorization.Permissions`. A membership finds its row by
  `(organization_id, preset = roles.name)`. Only `Tuist.Authorization.Access`
  turns rows into decisions.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Organization
  alias Tuist.Authorization.Permissions

  @presets [:admin, :user, :viewer]

  # Keys an agent never holds, whatever its role grants members.
  @never_agent ~w(account:roles:write account:organization:delete)

  # Keys the User role never holds, because they hand out more than the role:
  # sign-on's SCIM tokens can make anyone an admin, workload identities' trust
  # policies grant account-wide CI access, and agent integrations' workspaces
  # also get sandboxes and remote builds. Images and Luft workspaces stay with
  # admins, who alone could manage them before roles held permissions.
  @never_user ~w(account:roles:write account:authentication:write account:workload_identities:write account:agent_integrations:write account:images:write account:luft:write)

  @defaults [
    admin: {"Admin", "Full access to the organization."},
    user: {"User", "Works on the organization's projects."},
    viewer: {"Viewer", "Reads the organization's projects."}
  ]

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "organization_roles" do
    field :preset, Ecto.Enum, values: @presets
    field :name, :string
    field :description, :string, default: ""
    field :permissions, {:array, :string}, default: []
    field :agent_permissions, {:array, :string}, default: []

    belongs_to :organization, Organization

    timestamps(type: :utc_datetime)
  end

  @doc "The three preset rows for a new organization, as `Repo.insert_all/3` entries."
  def preset_entries(organization_id) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    Enum.map(@defaults, fn {preset, {name, description}} ->
      permissions = preset |> Permissions.for_preset() |> Enum.sort()

      %{
        id: UUIDv7.generate(),
        organization_id: organization_id,
        preset: preset,
        name: name,
        description: description,
        permissions: permissions,
        agent_permissions: permissions -- @never_agent,
        inserted_at: now,
        updated_at: now
      }
    end)
  end

  @doc """
  Changes what a preset role grants. Admin always holds every key, so nobody can
  lock the organization out; User holds any key but `#{inspect(@never_user)}`;
  Viewer only reads it holds by default. Agents only hold keys the role grants
  members, and never the keys in `#{inspect(@never_agent)}`.
  """
  def update_changeset(%__MODULE__{} = role, attrs) do
    role
    |> cast(attrs, [:name, :description, :permissions, :agent_permissions])
    |> sort_keys(:permissions)
    |> sort_keys(:agent_permissions)
    |> validate_required([:name])
    |> validate_length(:name, max: 64)
    |> validate_subset(:permissions, Permissions.keys())
    |> validate_preset_permissions()
    |> validate_agent_permissions()
    |> unique_constraint([:organization_id, :name])
  end

  # Stored sorted and without duplicates, so a row that holds its preset's
  # defaults compares equal to them (see `Tuist.Accounts.put_organization_roles/1`).
  defp sort_keys(changeset, field) do
    case fetch_change(changeset, field) do
      {:ok, keys} -> put_change(changeset, field, keys |> Enum.uniq() |> Enum.sort())
      :error -> changeset
    end
  end

  defp validate_preset_permissions(changeset) do
    permissions = get_field(changeset, :permissions)

    case get_field(changeset, :preset) do
      :admin ->
        if MapSet.new(permissions) == MapSet.new(Permissions.keys()),
          do: changeset,
          else: add_error(changeset, :permissions, "must include every permission for the admin role")

      :user ->
        case Enum.filter(permissions, &(&1 in @never_user)) do
          [] -> changeset
          keys -> add_error(changeset, :permissions, "can't include #{Enum.join(keys, ", ")} for the user role")
        end

      :viewer ->
        validate_subset(changeset, :permissions, Enum.to_list(Permissions.for_preset(:viewer)),
          message: "can only include the viewer role's default read permissions"
        )

      nil ->
        changeset
    end
  end

  defp validate_agent_permissions(changeset) do
    permissions = get_field(changeset, :permissions)
    agent_permissions = get_field(changeset, :agent_permissions)

    cond do
      Enum.any?(agent_permissions, &(&1 in @never_agent)) ->
        add_error(changeset, :agent_permissions, "can't include permissions agents never hold")

      not MapSet.subset?(MapSet.new(agent_permissions), MapSet.new(permissions)) ->
        add_error(changeset, :agent_permissions, "must be a subset of the role's permissions")

      true ->
        changeset
    end
  end
end
