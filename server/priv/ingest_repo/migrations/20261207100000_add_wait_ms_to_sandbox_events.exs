defmodule Tuist.IngestRepo.Migrations.AddWaitMsToSandboxEvents do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # How many ms of a `started` row's `duration_ms` passed before the create
  # that booted the VM was sent to its node: waits for room, placement and
  # failed attempts before a fallback. Rows before it hold 0.
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    ALTER TABLE sandbox_events
    ADD COLUMN IF NOT EXISTS wait_ms UInt32 DEFAULT 0
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE sandbox_events DROP COLUMN IF EXISTS wait_ms")
  end
end
