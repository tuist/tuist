defmodule Tuist.IngestRepo.Migrations.DropTestImpactRunCopies do
  @moduledoc """
  Drops ClickHouse's `test_impact_runs` and `test_impact_run_selected`, the
  impact runs and selected tests written before they moved to PostgreSQL
  (`Tuist.TestImpactAnalysis.RunRecord`). The previous release stopped
  writing and reading them once it had copied them over, so its pods, which
  keep serving while this runs, don't notice.
  """
  use Ecto.Migration

  alias Tuist.IngestRepo

  @disable_ddl_transaction true
  @disable_migration_lock true

  # `SYNC` because on a `Replicated` database a plain DROP is queued.
  def up do
    for table <- ["test_impact_runs", "test_impact_run_selected"] do
      # excellent_migrations:safety-assured-for-next-line raw_sql_executed
      # excellent_migrations:safety-assured-for-next-line table_dropped
      IngestRepo.query!("DROP TABLE IF EXISTS #{table} SYNC", [], timeout: :infinity)
    end
  end

  def down, do: :ok
end
