# The table is new, so its constraint, indexes and backfill lock nothing in use,
# and `down` drops only the table `up` created.
# excellent_migrations:safety-assured-for-this-file check_constraint_added raw_sql_executed table_dropped index_not_concurrently
defmodule Tuist.Repo.Migrations.CreateOrganizationRoles do
  @moduledoc """
  What each organization role grants, as permission keys, for members and for
  agents acting for them. Every organization gets one row per preset role
  (admin, user, viewer), seeded with what that role grants by default, so
  authorization reads permissions from data instead of code.
  """
  use Ecto.Migration

  alias Tuist.Authorization.Permissions

  @never_agent ~w(account:roles:write account:organization:delete)

  def up do
    create table(:organization_roles, primary_key: false) do
      add :id, :uuid, primary_key: true, null: false
      add :organization_id, references(:organizations, on_delete: :delete_all), null: false
      add :preset, :string
      add :name, :citext, null: false
      add :description, :text, null: false, default: ""
      add :permissions, {:array, :text}, null: false, default: []
      add :agent_permissions, {:array, :text}, null: false, default: []

      timestamps(type: :timestamptz)
    end

    create constraint(:organization_roles, :organization_roles_preset_check,
             check: "preset IS NULL OR preset IN ('admin', 'user', 'viewer')"
           )

    create unique_index(:organization_roles, [:organization_id, :name])

    create unique_index(:organization_roles, [:organization_id, :preset],
             where: "preset IS NOT NULL"
           )

    flush()

    for {preset, name, description} <- [
          {:admin, "Admin", "Full access to the organization."},
          {:user, "User", "Works on the organization's projects."},
          {:viewer, "Viewer", "Reads the organization's projects."}
        ] do
      permissions = preset |> Permissions.for_preset() |> Enum.sort()
      agent_permissions = permissions -- @never_agent

      execute(fn ->
        repo().query!(
          """
          INSERT INTO organization_roles
            (id, organization_id, preset, name, description, permissions, agent_permissions, inserted_at, updated_at)
          SELECT gen_random_uuid(), o.id, $1, $2, $3, $4, $5, now(), now()
          FROM organizations o
          ON CONFLICT DO NOTHING
          """,
          [Atom.to_string(preset), name, description, permissions, agent_permissions]
        )
      end)
    end
  end

  def down do
    drop table(:organization_roles)
  end
end
