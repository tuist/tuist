defmodule Tuist.Repo.Migrations.AddNameAndLabelsToSandboxes do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # A name and labels the creator chooses, so clients find their sandbox again
  # without storing its id (one per LangGraph thread, ComputeSDK's `name`).
  # A name is unique among the account's sandboxes that are not deleted:
  # deleted rows stay in the table, and a delete frees the name.
  def up do
    alter table(:sandboxes) do
      add :name, :text
      add :labels, :map
    end

    create unique_index(:sandboxes, [:account_id, :name],
             name: :sandboxes_account_id_name_index,
             where: "name IS NOT NULL AND state <> 'deleted'",
             concurrently: true
           )
  end

  def down do
    drop index(:sandboxes, [:account_id, :name],
           name: :sandboxes_account_id_name_index,
           concurrently: true
         )

    alter table(:sandboxes) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :name
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :labels
    end
  end
end
