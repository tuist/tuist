defmodule Tuist.Repo.Migrations.DeleteCarriedTestImpactCheckpoints do
  @moduledoc """
  Deletes the checkpoints a selective run wrote with copies of the targets
  selective testing skipped by hash (`carried_targets`), and the overlays
  written against them. Coverage no longer carries tests by their target's
  hash, and no checkpoint has been written that way since carried
  checkpoints were switched off, but the copies left behind still read as
  evidence until they expire. Deleting a snapshot's row is what its expiry
  does: every reader skips a snapshot without one, and its ClickHouse rows
  expire with their time-to-live. A few dozen rows.

  The `carried_targets` and `evidence_measured_at` columns stay until no
  release reads them. Rolling back restores nothing.
  """
  use Ecto.Migration

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(delete_statement())
  end

  def down, do: :ok

  def delete_statement do
    """
    DELETE FROM test_impact_snapshots
    WHERE id IN (SELECT id FROM test_impact_snapshots WHERE kind = 'checkpoint' AND carried_targets <> '{}')
       OR checkpoint_id IN (SELECT id FROM test_impact_snapshots WHERE kind = 'checkpoint' AND carried_targets <> '{}')
    """
  end
end
