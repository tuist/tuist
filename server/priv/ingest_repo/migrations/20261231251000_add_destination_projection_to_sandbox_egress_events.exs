defmodule Tuist.IngestRepo.Migrations.AddDestinationProjectionToSandboxEgressEvents do
  @moduledoc """
  Adds `proj_by_account_destination` to `sandbox_egress_events` for
  `Tuist.Sandboxes.EgressLog.first_reached/2`, which asks when an account
  first reached a list of names, then a list of bare addresses:

      SELECT host, min(first_seen), argMin(sandbox_id, first_seen)
      FROM sandbox_egress_events
      WHERE account_id = ? AND kind = 'dns' AND host IN ?
      GROUP BY host

  The table is ordered by `(account_id, sandbox_id, last_seen)`, so without the
  projection those queries read all of the account's rows. ClickHouse picks
  the projection for each query alone, but not for an `or` of the two. A
  projection lives in the table's parts, so it follows the table's 30-day TTL.
  Parts written before this migration aren't materialized: ClickHouse reads
  them without the projection, and they are gone within those 30 days.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    ALTER TABLE sandbox_egress_events
    ADD PROJECTION IF NOT EXISTS proj_by_account_destination (
      SELECT account_id, kind, host, addr, sandbox_id, first_seen
      ORDER BY account_id, host, addr
    )
    SETTINGS alter_sync = 2
    """
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "ALTER TABLE sandbox_egress_events DROP PROJECTION IF EXISTS proj_by_account_destination SETTINGS alter_sync = 2"
  end
end
