defmodule Tuist.Repo.Migrations.CreateOrganizationRoleEvents do
  @moduledoc """
  Append-only audit entries for organization role changes: a member added,
  their role changed, or their membership removed, with who did it and through
  which surface.
  """
  use Ecto.Migration

  def change do
    create table(:organization_role_events, primary_key: false) do
      add :id, :uuid, primary_key: true, null: false
      add :organization_id, references(:organizations, on_delete: :delete_all), null: false
      add :event_type, :string, null: false
      add :source, :string, null: false
      add :actor_user_id, references(:users, on_delete: :nilify_all)
      add :member_user_id, references(:users, on_delete: :nilify_all)
      add :previous_role, :string
      add :role, :string
      add :inserted_at, :timestamptz, null: false, default: fragment("now()")
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:organization_role_events, [:organization_id, :inserted_at])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:organization_role_events, [:actor_user_id])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:organization_role_events, [:member_user_id])
  end
end
