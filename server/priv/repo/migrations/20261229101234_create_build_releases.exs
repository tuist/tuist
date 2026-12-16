defmodule Tuist.Repo.Migrations.CreateBuildReleases do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create table(:build_releases) do
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :build_system, :string, null: false
      add :build_id, :string, null: false
      add :version, :string, null: false
      add :channel, :string, null: false
      add :released_at, :timestamptz, null: false
      timestamps(type: :timestamptz, updated_at: false)
    end

    create unique_index(:build_releases, [:project_id, :build_system, :build_id, :channel],
             name: :build_release_identity,
             concurrently: true
           )

    create index(:build_releases, [:project_id, :released_at, :id], concurrently: true)
  end
end
