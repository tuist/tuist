defmodule Tuist.IngestRepo.Migrations.AddStoredBytesToSandboxUsageEvents do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # A sleeping persistent sandbox's archive, billed as storage: its size
  # times the interval it was held, in MiB-milliseconds, on rows with source
  # `storage` (`Tuist.Sandboxes.meter_storage/0`).
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    ALTER TABLE sandbox_usage_events
    ADD COLUMN IF NOT EXISTS stored_mib_ms UInt64 DEFAULT 0
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    ALTER TABLE sandbox_usage_events
    DROP COLUMN IF EXISTS stored_mib_ms
    """)
  end
end
