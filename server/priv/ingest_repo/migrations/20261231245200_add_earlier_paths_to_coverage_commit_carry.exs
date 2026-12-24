defmodule Tuist.IngestRepo.Migrations.AddEarlierPathsToCoverageCommitCarry do
  use Ecto.Migration

  # The files `earlier_run_ids` were read for. Rows written before, and by
  # servers on the previous release, read an empty array: they read no file
  # that is unchanged since the basis runs from an earlier push.
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(
      "ALTER TABLE coverage_commit_carry ADD COLUMN IF NOT EXISTS earlier_paths Array(String)"
    )
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE coverage_commit_carry DROP COLUMN IF EXISTS earlier_paths")
  end
end
