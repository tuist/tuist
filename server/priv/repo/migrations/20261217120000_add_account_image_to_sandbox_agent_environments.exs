defmodule Tuist.Repo.Migrations.AddAccountImageToSandboxAgentEnvironments do
  use Ecto.Migration

  # The concurrent index cannot be built inside a transaction.
  @disable_ddl_transaction true
  @disable_migration_lock true

  # A Linux agent environment may boot its sessions from an account image
  # (`Tuist.Sandboxes.AgentEnvironment`). NO ACTION rather than RESTRICT:
  # deleting an account cascades to both tables in one statement, which NO
  # ACTION checks only at its end. `Tuist.Images.delete/2` refuses an image an
  # environment uses.
  def up do
    alter table(:sandbox_agent_environments) do
      # Every existing row is NULL, so there is nothing for validation to scan;
      # new rows are still checked.
      add :account_image_id,
          references(:account_images, type: :uuid, on_delete: :nothing, validate: false)
    end

    flush()

    create index(:sandbox_agent_environments, [:account_image_id],
             where: "account_image_id IS NOT NULL",
             concurrently: true
           )
  end

  def down do
    drop_if_exists index(:sandbox_agent_environments, [:account_image_id], concurrently: true)

    alter table(:sandbox_agent_environments) do
      # Rollback only, after the application that reads the column.
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :account_image_id
    end
  end
end
