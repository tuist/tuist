defmodule Tuist.Repo.Migrations.CreateRunnerRemoteBuilds do
  use Ecto.Migration

  def change do
    create table(:runner_remote_builds, primary_key: false) do
      add :workflow_job_id,
          references(:runner_api_jobs,
            column: :workflow_job_id,
            type: :bigint,
            on_delete: :delete_all
          ),
          primary_key: true

      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :action, :string, null: false
      add :scheme, :string, null: false
      add :repository_id, :bigint
      add :source_id, :uuid
      add :token_id, references(:account_tokens, type: :uuid, on_delete: :nilify_all)
      add :preview_id, :uuid
      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:runner_remote_builds, [:project_id])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:runner_remote_builds, [:account_id])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:runner_remote_builds, [:token_id])
  end
end
