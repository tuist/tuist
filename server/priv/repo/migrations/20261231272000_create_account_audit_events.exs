defmodule Tuist.Repo.Migrations.CreateAccountAuditEvents do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    # No foreign key: the audit outlives account deletion, like feature_flag_changes.
    create table(:account_audit_events) do
      add :account_id, :bigint, null: false
      add :action, :string, null: false
      add :resource_type, :string, null: false
      add :resource_id, :string, null: false
      add :actor, :map, null: false
      add :metadata, :map, null: false, default: %{}
      timestamps(type: :timestamptz, updated_at: false)
    end

    create index(:account_audit_events, [:account_id, :id], concurrently: true)
  end
end
