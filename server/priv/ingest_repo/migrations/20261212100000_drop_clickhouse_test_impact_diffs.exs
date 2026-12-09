defmodule Tuist.IngestRepo.Migrations.DropClickHouseTestImpactDiffs do
  @moduledoc """
  Drops ClickHouse's `test_impact_diffs`, the selection diffs written before
  they moved to PostgreSQL (`Tuist.TestImpactAnalysis.DiffRecord`). The
  previous release reads them from PostgreSQL, where its backfill copied
  every row, and only writes a best-effort copy here, so its pods, which keep
  serving while this runs, log a warning and carry on.
  """
  use Ecto.Migration

  alias Tuist.IngestRepo

  @disable_ddl_transaction true
  @disable_migration_lock true

  # `SYNC` because on a `Replicated` database a plain DROP is queued.
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    # excellent_migrations:safety-assured-for-next-line table_dropped
    IngestRepo.query!("DROP TABLE IF EXISTS test_impact_diffs SYNC", [], timeout: :infinity)
  end

  def down, do: :ok
end
