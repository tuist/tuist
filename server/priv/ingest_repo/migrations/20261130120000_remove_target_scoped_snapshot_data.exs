defmodule Tuist.IngestRepo.Migrations.RemoveTargetScopedSnapshotData do
  @moduledoc """
  Removes what the test maps stored for target-scoped evidence, which
  nothing writes or reads since that evidence was removed:
  `test_impact_snapshot_files.target_tests` and the `target` rows of
  `test_impact_snapshot_lines`.

  The rows are deleted by one asynchronous mutation (`mutations_sync = 0`),
  so the deploy doesn't wait for it; the table holds only the test maps of
  the last 31 days. The line sets only those rows pointed to are left to
  their own time-to-live: a set is shared by hash, so a map written
  meanwhile may point to it. The `scope` enum keeps its `target` value,
  because ClickHouse refuses to narrow an enum in a sorting key.

  Rolling back adds the column back, empty. Deleted rows don't come back.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE test_impact_snapshot_files DROP COLUMN IF EXISTS target_tests")

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(
      "ALTER TABLE test_impact_snapshot_lines DELETE WHERE scope = 'target' SETTINGS mutations_sync = 0"
    )
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    ALTER TABLE test_impact_snapshot_files
    ADD COLUMN IF NOT EXISTS target_tests AggregateFunction(groupBitmap, UInt32) AFTER suite_tests
    """)
  end
end
