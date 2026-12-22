defmodule Tuist.IngestRepo.Migrations.CreateSimulatorCreates do
  @moduledoc """
  One row per cloud simulator create outcome (`Tuist.Sandboxes.Simulators`):
  `ready`, `failed` with its error code, or `refused` (`fleet_busy`, the
  allowance, a limit). The `simulators` row of a failed create is deleted
  minutes later, so this is what keeps the failure, the time to ready per
  platform and boot source, and how many simulators the host held.
  """
  use Ecto.Migration

  alias Tuist.IngestRepo.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TABLE IF NOT EXISTS simulator_creates (
      id UUID,
      account_id Int64,
      simulator_id UUID,
      sandbox_id UUID,
      platform LowCardinality(String),
      boot_source LowCardinality(String),
      outcome LowCardinality(String),
      error_code LowCardinality(String),
      error_message String,
      device_type LowCardinality(String),
      runtime LowCardinality(String),
      duration_ms UInt32,
      host_simulators UInt8,
      inserted_at DateTime64(6)
    ) ENGINE = #{Migration.engine("MergeTree")}
    PARTITION BY toYYYYMM(inserted_at)
    ORDER BY (platform, inserted_at, account_id)
    TTL toDateTime(inserted_at) + INTERVAL 730 DAY
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TABLE IF EXISTS simulator_creates")
  end
end
