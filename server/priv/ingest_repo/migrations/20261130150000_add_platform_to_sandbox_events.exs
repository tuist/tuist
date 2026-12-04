defmodule Tuist.IngestRepo.Migrations.AddPlatformToSandboxEvents do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # The sandbox's platform (`linux` or `darwin`), which prices its usage:
  # a Mac by the minute, a Linux sandbox by its CPU and memory. Rows before
  # it hold '' and are told apart by their shape (`Tuist.Sandboxes.Analytics`).
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    ALTER TABLE sandbox_events
    ADD COLUMN IF NOT EXISTS platform LowCardinality(String) DEFAULT ''
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE sandbox_events DROP COLUMN IF EXISTS platform")
  end
end
