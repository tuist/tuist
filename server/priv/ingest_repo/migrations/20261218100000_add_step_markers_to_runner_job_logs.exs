defmodule Tuist.IngestRepo.Migrations.AddStepMarkersToRunnerJobLogs do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # Where a Buildkite or GitLab job's steps start and end, as the log
  # parser saw them at ingest: `start:<step name>` for a Buildkite group
  # header, a GitLab section or a GitLab script command, and `end` for a
  # GitLab section end. GitLab's section markers are stripped from the
  # stored message, so this column is the only place they survive.
  # `Tuist.Runners.JobSteps.record_from_log/3` folds them into
  # `runner_job_steps` once the log is whole. Empty for GitHub logs and
  # for rows written before this column.
  def up do
    # ClickHouse adds a defaulted column without rewriting existing parts.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    ALTER TABLE runner_job_logs
      ADD COLUMN IF NOT EXISTS step_markers Array(String) DEFAULT []
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE runner_job_logs DROP COLUMN IF EXISTS step_markers")
  end
end
