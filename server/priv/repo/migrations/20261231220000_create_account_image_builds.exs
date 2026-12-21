defmodule Tuist.Repo.Migrations.CreateAccountImageBuilds do
  use Ecto.Migration

  # Every build of an account image, first builds and updates alike, with the
  # source or Dockerfile it ran, how it ended and the tail of its Dockerfile
  # build's output. `Tuist.Images.Builds` keeps an image's 20 latest.
  def up do
    create table(:account_image_builds, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :build_id, :uuid, null: false
      add :image_id, references(:account_images, type: :uuid, on_delete: :delete_all), null: false
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :kind, :string, null: false
      add :source, :text
      add :dockerfile, :text
      add :state, :string, null: false
      add :build_error, :string
      add :build_message, :text
      add :log, :text
      add :requested_at, :timestamptz, null: false
      add :finished_at, :timestamptz

      timestamps(type: :timestamptz)
    end

    # The table is new and empty, so its indexes build without blocking anything.
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:account_image_builds, [:build_id])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:account_image_builds, [:image_id, :requested_at])

    # Each image's and pending update's current build starts the history.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    INSERT INTO account_image_builds
      (id, build_id, image_id, account_id, kind, source, dockerfile, state, build_error, build_message,
       requested_at, finished_at, inserted_at, updated_at)
    SELECT gen_random_uuid(), build_id, COALESCE(replaces_id, id), account_id,
           CASE WHEN replaces_id IS NULL THEN 'build' ELSE 'update' END,
           source, dockerfile,
           CASE
             WHEN state = 'expired' THEN 'converted'
             WHEN state = 'building' AND dockerfile IS NOT NULL AND source IS NULL THEN 'building'
             WHEN state = 'building' THEN 'converting'
             ELSE state
           END,
           build_error, build_message,
           COALESCE(build_requested_at, inserted_at),
           CASE WHEN state IN ('converted', 'expired', 'failed') THEN updated_at END,
           now(), now()
    FROM account_images
    WHERE build_id IS NOT NULL AND state <> 'registered'
    """
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line table_dropped
    drop table(:account_image_builds)
  end
end
