defmodule Tuist.IngestRepo.Migrations.AddProbeToSimulatorCreates do
  @moduledoc """
  Marks the cloud simulators probe's creates (`.github/workflows/simulators-probe.yml`),
  which the time-to-ready target leaves out. Earlier rows read `false`.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(
      "ALTER TABLE simulator_creates ADD COLUMN IF NOT EXISTS probe Bool DEFAULT false AFTER host_simulators"
    )
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE simulator_creates DROP COLUMN IF EXISTS probe")
  end
end
