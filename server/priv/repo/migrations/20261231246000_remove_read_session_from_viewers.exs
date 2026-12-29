# Updates one small row per organization, in milliseconds, and changes no schema.
# excellent_migrations:safety-assured-for-this-file raw_sql_executed
defmodule Tuist.Repo.Migrations.RemoveReadSessionFromViewers do
  @moduledoc """
  Viewers no longer download the session archives of runs, whose logs can hold
  credentials. The role rows stored each organization's permissions when it was
  created, so changing the default alone leaves them with the permission.
  """
  use Ecto.Migration

  def up do
    execute("""
    UPDATE organization_roles
    SET permissions = array_remove(permissions, 'project:runs:read_session'),
        agent_permissions = array_remove(agent_permissions, 'project:runs:read_session'),
        updated_at = now()
    WHERE preset = 'viewer'
      AND 'project:runs:read_session' = ANY(permissions || agent_permissions)
    """)
  end

  # Granting the permission again is a decision, not a rollback.
  def down, do: :ok
end
