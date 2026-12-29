defmodule Tuist.IngestRepo.Migrations.AddEarlierRunIdsToCoverageCommitCarry do
  use Ecto.Migration

  # The runs of a pull request's earlier pushes that files no run at the commit
  # compiled are read from. Rows written before, and by servers on the previous
  # release, read an empty array: they read no file from such runs.
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(
      "ALTER TABLE coverage_commit_carry ADD COLUMN IF NOT EXISTS earlier_run_ids Array(String)"
    )
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE coverage_commit_carry DROP COLUMN IF EXISTS earlier_run_ids")
  end
end
