defmodule Tuist.Repo.Migrations.RemoveTestImpactDiffsBackfillJobs do
  @moduledoc """
  Removes the queued copies of ClickHouse's selection diffs into PostgreSQL
  (`Tuist.TestImpactAnalysis.Workers.DiffsBackfillWorker`), whose worker and
  `test_impact_backfill` queue no longer exist. On a server that ran the
  previous release for its first hour they already finished; on one
  upgraded straight past it, the diffs ClickHouse held aren't copied, so
  runs recorded before the upgrade show no Changed files and carry nothing,
  as once their diffs are past retention.
  """
  use Ecto.Migration

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    DELETE FROM oban_jobs
    WHERE worker = 'Tuist.TestImpactAnalysis.Workers.DiffsBackfillWorker'
      AND state IN ('available', 'scheduled', 'retryable')
    """)
  end

  def down, do: :ok
end
