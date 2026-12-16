defmodule Tuist.IngestRepo.Migrations.AddCoveragePaths do
  @moduledoc """
  `paths` on `coverage_runs` and `test_impact_runs`: the coverage scope the
  project configured for the run (`Tuist.Tests.Coverage.Scope`),
  repository-relative globs where a `!` pattern excludes. A run's coverage
  and evidence outside it were never stored, and selection left the changed
  files outside it out of the decision. Empty means the whole repository, as
  for rows written before.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE coverage_runs ADD COLUMN IF NOT EXISTS paths Array(String) DEFAULT []")

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(
      "ALTER TABLE test_impact_runs ADD COLUMN IF NOT EXISTS paths Array(String) DEFAULT []"
    )
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE test_impact_runs DROP COLUMN IF EXISTS paths")

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE coverage_runs DROP COLUMN IF EXISTS paths")
  end
end
