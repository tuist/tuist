defmodule Tuist.IngestRepo.Migrations.AddExternalCoverageEvidence do
  @moduledoc """
  Adds `external` to `test_case_runs.coverage_evidence`: the client observed
  the test with every repository target it can reach instrumented, and it
  executed no file in the repository (only dependencies' code, or nothing),
  so its evidence is an empty file set rather than missing. Appending a
  value to an `Enum8` changes only the table's metadata, whatever its size.

  `reported_test_case_runs` selects the column with `SELECT *`, so it reads
  the new type without being replaced.

  Rolling back fails while rows hold `external`; roll the writers back first
  and rewrite those rows to `none`.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    ALTER TABLE test_case_runs
    MODIFY COLUMN coverage_evidence Enum8('none' = 0, 'own' = 1, 'overlapped' = 2, 'external' = 3) DEFAULT 'none' CODEC(ZSTD(1))
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    ALTER TABLE test_case_runs
    MODIFY COLUMN coverage_evidence Enum8('none' = 0, 'own' = 1, 'overlapped' = 2) DEFAULT 'none' CODEC(ZSTD(1))
    """)
  end
end
