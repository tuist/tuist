# excellent_migrations:safety-assured-for-this-file index_not_concurrently
defmodule Tuist.Repo.Migrations.CreateCheckRuns do
  use Ecto.Migration

  def change do
    create table(:check_runs, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :repository, :string, null: false
      # What makes a redelivered webhook or a retried request the same run.
      add :idempotency_key, :string, null: false
      add :event, :string, null: false
      add :ref, :string, null: false
      add :revision, :string, null: false
      add :base, :string
      add :definition_revision, :string, null: false
      add :pull_request_number, :integer
      add :trusted, :boolean, null: false, default: false
      add :status, :string, null: false, default: "planning"
      add :error, :text
      add :plan, :map
      add :plan_workflow_job_id, :bigint
      add :github_check_run_id, :bigint
      add :created_by_user_id, references(:users, on_delete: :nilify_all)
      add :finished_at, :timestamptz
      timestamps(type: :timestamptz)
    end

    create unique_index(:check_runs, [:account_id, :repository, :idempotency_key])
    create unique_index(:check_runs, [:plan_workflow_job_id])
    create index(:check_runs, [:account_id, :id])
    create index(:check_runs, [:account_id, :inserted_at])
    create index(:check_runs, [:created_by_user_id])

    create table(:check_jobs, primary_key: false) do
      add :id, :uuid, primary_key: true

      add :run_id, references(:check_runs, type: :uuid, on_delete: :delete_all), null: false

      add :trigger, :string, null: false
      add :position, :integer, null: false
      add :verb, :string, null: false
      # Null when the job runs the tests the change affects.
      add :target, :text
      add :configuration, :map, null: false
      add :status, :string, null: false, default: "queued"
      add :error, :text
      add :workflow_job_id, :bigint
      # Not a reference: it outlives the token, to tell the logs of the claims
      # of a job apart.
      add :token_id, :uuid
      add :started_at, :timestamptz
      add :finished_at, :timestamptz
      timestamps(type: :timestamptz)
    end

    create unique_index(:check_jobs, [:run_id, :position])
    create unique_index(:check_jobs, [:workflow_job_id])
    create index(:check_jobs, [:token_id])

    # The graph of targets a job runs, as Struo reports it.
    create table(:check_targets, primary_key: false) do
      add :job_id, references(:check_jobs, type: :uuid, on_delete: :delete_all),
        primary_key: true,
        null: false

      add :target_id, :text, primary_key: true, null: false
      add :kind, :string
      add :deps, {:array, :text}, null: false, default: []
      add :generated_by, :text
      add :status, :smallint, null: false, default: 0
      add :started_at, :timestamptz
      add :finished_at, :timestamptz
      add :log_bytes, :bigint, null: false, default: 0
    end
  end
end
