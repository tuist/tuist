defmodule Tuist.IngestRepo.Migrations.AddGithubCreatedAtToRunnerJobs do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # When GitHub created the job, from the `workflow_job` webhook that first
  # enqueued it. The job page's queue time starts here. NULL for other
  # providers and on rows written before this column.
  def up do
    # ClickHouse adds a defaulted column without rewriting existing parts.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    ALTER TABLE runner_jobs
      ADD COLUMN IF NOT EXISTS github_created_at Nullable(DateTime64(6, 'UTC')) DEFAULT NULL
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE runner_jobs DROP COLUMN IF EXISTS github_created_at")
  end
end
