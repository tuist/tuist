defmodule Tuist.Repo.Migrations.AddAccountImageVersions do
  use Ecto.Migration

  # An image's update builds its new source as a candidate row
  # (`replaces_id`), which replaces the image's source and artifact once it
  # converts. `account_image_versions` records every source an image ran, so
  # its usage (jobs by `runner_workflow_jobs.runner_image`, sandboxes by
  # `sandboxes.template`) survives updates.
  def up do
    alter table(:account_images) do
      add :replaces_id, references(:account_images, type: :uuid, on_delete: :delete_all)
    end

    create table(:account_image_versions, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :image_id, references(:account_images, type: :uuid, on_delete: :delete_all), null: false
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :source, :text, null: false
      add :sandbox_template, :string
      add :build_id, :uuid, null: false
      add :inserted_at, :timestamptz, null: false
    end

    # The table is new and empty, so its indexes build without blocking anything.
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:account_image_versions, [:image_id, :inserted_at])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:account_image_versions, [:build_id])

    # Every image that converted ran its current source; an expired one no
    # longer knows its artifact, so only its runner jobs count.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    INSERT INTO account_image_versions (id, image_id, account_id, source, sandbox_template, build_id, inserted_at)
    SELECT gen_random_uuid(), id, account_id, source,
           CASE WHEN artifact ? 'sha256' THEN 'img-' || (artifact->>'sha256') END,
           build_id, COALESCE(build_requested_at, updated_at)
    FROM account_images
    WHERE state IN ('converted', 'expired') AND build_id IS NOT NULL
    """
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line table_dropped
    drop table(:account_image_versions)

    alter table(:account_images) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :replaces_id
    end
  end
end
