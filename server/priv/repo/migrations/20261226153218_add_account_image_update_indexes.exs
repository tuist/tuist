defmodule Tuist.Repo.Migrations.AddAccountImageUpdateIndexes do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # Names stay unique among an account's images, not their update candidates,
  # which carry their image's name; an image has at most one candidate. The
  # partial indexes on jobs and sandboxes serve an image's usage over time and
  # cover only rows that ran an account image.
  def up do
    create unique_index(:account_images, [:account_id, :name],
             name: :account_images_account_id_name_current_index,
             where: "replaces_id IS NULL",
             concurrently: true
           )

    drop_if_exists index(:account_images, [:account_id, :name], concurrently: true)

    create unique_index(:account_images, [:replaces_id],
             where: "replaces_id IS NOT NULL",
             concurrently: true
           )

    create index(:runner_workflow_jobs, [:account_id, :runner_image, :inserted_at],
             name: :runner_workflow_jobs_account_image_usage_index,
             where: "runner_image IS NOT NULL",
             concurrently: true
           )

    create index(:sandboxes, [:account_id, :template, :inserted_at],
             name: :sandboxes_account_image_usage_index,
             where: "template LIKE 'img-%'",
             concurrently: true
           )
  end

  def down do
    drop_if_exists index(:sandboxes, [:account_id, :template, :inserted_at],
                     name: :sandboxes_account_image_usage_index,
                     concurrently: true
                   )

    drop_if_exists index(:runner_workflow_jobs, [:account_id, :runner_image, :inserted_at],
                     name: :runner_workflow_jobs_account_image_usage_index,
                     concurrently: true
                   )

    drop_if_exists index(:account_images, [:replaces_id], concurrently: true)

    # Pending updates share their image's name; the full index cannot hold them.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DELETE FROM account_images WHERE replaces_id IS NOT NULL"

    create unique_index(:account_images, [:account_id, :name], concurrently: true)

    drop_if_exists index(:account_images, [:account_id, :name],
                     name: :account_images_account_id_name_current_index,
                     concurrently: true
                   )
  end
end
