defmodule Tuist.Repo.Migrations.CreateSandboxEgressPolicies do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # Named egress policies (`Tuist.Sandboxes.EgressPolicies`): an account's
  # reusable allowlists, one of which can be the default its new Linux
  # sandboxes get. A sandbox or snapshot copies the rules it was created with
  # (`egress`) and records the policy they came from (`egress_policy_id`), so
  # editing or deleting a policy changes only sandboxes created afterwards.
  # The ID has no foreign key: a deleted policy leaves its sandboxes' copies
  # alone, and the `sandboxes` table is too busy for a constraint.
  def change do
    create table(:sandbox_egress_policies, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :egress, :map, null: false
      add :default, :boolean, null: false, default: false
      add :created_by_user_id, references(:users, on_delete: :nilify_all)
      timestamps(type: :timestamptz)
    end

    create unique_index(:sandbox_egress_policies, [:account_id, :name], concurrently: true)

    create unique_index(:sandbox_egress_policies, [:account_id],
             where: "\"default\"",
             name: :sandbox_egress_policies_account_default_index,
             concurrently: true
           )

    alter table(:sandboxes) do
      add :egress_policy_id, :uuid
    end

    alter table(:sandbox_disk_snapshots) do
      add :egress_policy_id, :uuid
    end
  end
end
