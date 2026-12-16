defmodule Tuist.IngestRepo.Migrations.AddAvoidedDurationByToTestRunSelections do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # The estimated time, in milliseconds, of the tests each run's selection
  # avoided, per reason like `avoided_by`: each avoided test's average
  # duration in the baseline it was skipped against
  # (`Tuist.Tests.Selections.skipped_durations/1`). Only runs whose impact run
  # found a baseline have one; earlier rows hold an empty map until
  # `Tuist.Release.backfill_test_run_selections/1` records them again.
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    ALTER TABLE test_run_selections
    ADD COLUMN IF NOT EXISTS avoided_duration_by Map(LowCardinality(String), UInt64) DEFAULT map()
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE test_run_selections DROP COLUMN IF EXISTS avoided_duration_by")
  end
end
