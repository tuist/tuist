defmodule Tuist.Repo.Migrations.AddAccountImageToRunnerProfiles do
  use Ecto.Migration

  # The concurrent index cannot be built inside a transaction.
  @disable_ddl_transaction true
  @disable_migration_lock true

  # A Linux runner profile may run an account image instead of a Tuist runner
  # image (`Tuist.Runners.Profile`). NO ACTION rather than RESTRICT: deleting an
  # account cascades to both tables in one statement, which NO ACTION checks
  # only at its end. `Tuist.Images.delete/2` refuses an image a profile uses.
  def up do
    alter table(:runner_profiles) do
      # Every existing row is NULL, so there is nothing for validation to scan;
      # new rows are still checked.
      add :account_image_id,
          references(:account_images, type: :uuid, on_delete: :nothing, validate: false)
    end

    flush()

    create index(:runner_profiles, [:account_image_id],
             where: "account_image_id IS NOT NULL",
             concurrently: true
           )
  end

  def down do
    drop_if_exists index(:runner_profiles, [:account_image_id], concurrently: true)

    alter table(:runner_profiles) do
      # Rollback only, after the application that reads the column.
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :account_image_id
    end
  end
end
