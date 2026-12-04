defmodule Tuist.Repo.Migrations.CreateRepositorySnapshotBuilds do
  use Ecto.Migration

  def change do
    create table(:sandbox_repository_snapshot_builds, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :agent_environment_id, references(:sandbox_agent_environments, on_delete: :nilify_all)
      add :environment_name, :text
      add :repository, :text, null: false
      add :setup_sha256, :text, null: false
      add :platform, :text, null: false
      add :template, :text, null: false
      add :template_tag, :text
      add :vcpus, :integer, null: false
      add :state, :text, null: false, default: "building"
      add :snapshot_id, :uuid
      add :started_at, :timestamptz
      add :finished_at, :timestamptz
      add :error_message, :text
      add :stdout, :text, null: false, default: ""
      add :stderr, :text, null: false, default: ""
      add :logs_truncated, :boolean, null: false, default: false
      add :logs_available, :boolean, null: false, default: false
      add :logs_complete, :boolean, null: false, default: false
      timestamps(type: :timestamptz)
    end

    # The table is new and empty, so a plain index build locks nothing in use.
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:sandbox_repository_snapshot_builds, [:account_id, :inserted_at, :id])
  end
end
