defmodule Tuist.Repo.Migrations.CreateSandboxEgressChanges do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # Who changed what an account's sandboxes may reach, with the state before
  # and after (`Tuist.Sandboxes.EgressChange`). The policy and sandbox IDs have
  # no foreign key: a row outlives the policy or sandbox it names.
  def change do
    create table(:sandbox_egress_changes) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :action, :string, null: false
      add :actor, :text
      add :policy_id, :uuid
      add :sandbox_id, :uuid
      add :before, :map
      add :after, :map
      timestamps(type: :timestamptz, updated_at: false)
    end

    create index(:sandbox_egress_changes, [:account_id, :inserted_at], concurrently: true)
    # Finds the rows past their year (`PruneEgressChangesWorker`).
    create index(:sandbox_egress_changes, [:inserted_at], concurrently: true)
  end
end
