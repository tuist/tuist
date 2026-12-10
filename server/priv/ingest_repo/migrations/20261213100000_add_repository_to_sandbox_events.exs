defmodule Tuist.IngestRepo.Migrations.AddRepositoryToSandboxEvents do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # The GitHub `owner/name` a macOS repository sandbox was created for, on
  # its `started` rows, which sizes that repository's warm VM pool
  # (`Tuist.Runners.MacosSandboxWarmPools`). Other rows hold "".
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    ALTER TABLE sandbox_events
    ADD COLUMN IF NOT EXISTS repository LowCardinality(String) DEFAULT ''
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE sandbox_events DROP COLUMN IF EXISTS repository")
  end
end
