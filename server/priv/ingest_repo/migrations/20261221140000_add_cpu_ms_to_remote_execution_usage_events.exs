defmodule Tuist.IngestRepo.Migrations.AddCpuMsToRemoteExecutionUsageEvents do
  @moduledoc """
  `cpu_ms` on `remote_execution_usage_events`: the CPU time the VM's vCPUs ran
  on the host while the executor ran, as the node measured it. Remote
  execution bills it instead of the VM's guaranteed vCPUs. Null for rows
  from nodes that did not report it, which stay billed by shape.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(
      "ALTER TABLE remote_execution_usage_events ADD COLUMN IF NOT EXISTS cpu_ms Nullable(UInt32) DEFAULT NULL"
    )
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE remote_execution_usage_events DROP COLUMN IF EXISTS cpu_ms")
  end
end
