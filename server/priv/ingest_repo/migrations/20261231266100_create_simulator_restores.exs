defmodule Tuist.IngestRepo.Migrations.CreateSimulatorRestores do
  @moduledoc """
  One row per restore of a paused cloud simulator (`Tuist.Sandboxes.Simulators`):
  `ready`, `failed` with its error code, or `refused` (`fleet_busy`, the
  allowance). The `simulators` row keeps only its last error, until the next
  restore.
  """
  use Ecto.Migration

  alias Tuist.IngestRepo.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TABLE IF NOT EXISTS simulator_restores (
      id UUID,
      account_id Int64,
      simulator_id UUID,
      sandbox_id UUID,
      outcome LowCardinality(String),
      error_code LowCardinality(String),
      error_message String,
      duration_ms UInt32,
      inserted_at DateTime64(6)
    ) ENGINE = #{Migration.engine("MergeTree")}
    PARTITION BY toYYYYMM(inserted_at)
    ORDER BY (inserted_at, account_id)
    TTL toDateTime(inserted_at) + INTERVAL 730 DAY
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TABLE IF EXISTS simulator_restores")
  end
end
