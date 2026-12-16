defmodule Tuist.IngestRepo.Migrations.DropClickHouseTestImpactDiffs do
  @moduledoc """
  Drops ClickHouse's `test_impact_diffs`, the selection diffs written before
  they moved to PostgreSQL (`Tuist.TestImpactAnalysis.DiffRecord`). The
  previous release reads them from PostgreSQL, where its backfill copied
  every row, and only writes a best-effort copy here, so its pods, which keep
  serving while this runs, log a warning and carry on.

  A server upgraded straight past that release never copied them, so a
  table that still holds rows is kept: once the server is up,
  `Tuist.TestImpactAnalysis.Workers.ClickHouseCopiesWorker` copies them and
  drops it.
  """
  use Ecto.Migration

  alias Tuist.IngestRepo

  @disable_ddl_transaction true
  @disable_migration_lock true

  # `SYNC` because on a `Replicated` database a plain DROP is queued.
  def up do
    if not has_rows?("test_impact_diffs") do
      # excellent_migrations:safety-assured-for-next-line raw_sql_executed
      # excellent_migrations:safety-assured-for-next-line table_dropped
      IngestRepo.query!("DROP TABLE IF EXISTS test_impact_diffs SYNC", [], timeout: :infinity)
    end
  end

  def down, do: :ok

  defp has_rows?(table) do
    %{rows: [[exists]]} =
      IngestRepo.query!(
        "SELECT count() FROM system.tables WHERE database = currentDatabase() AND name = '#{table}'"
      )

    exists > 0 and
      match?(%{rows: [[n]]} when n > 0, IngestRepo.query!("SELECT count() FROM #{table}"))
  end
end
