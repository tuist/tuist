defmodule Tuist.Repo.Migrations.RemoveCarriedTargetsFromTestImpactSnapshots do
  @moduledoc """
  Removes `carried_targets` and `evidence_measured_at` from
  `test_impact_snapshots`. They described the checkpoints a selective run
  wrote with copies of the targets selective testing skipped by hash, which
  are no longer written, and whose rows
  `20261202120000_delete_carried_test_impact_checkpoints` deleted. The
  release before this one stopped reading them. Rolling back restores the
  columns empty.
  """
  use Ecto.Migration

  def up do
    alter table(:test_impact_snapshots) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :carried_targets
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :evidence_measured_at
    end
  end

  def down do
    alter table(:test_impact_snapshots) do
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :carried_targets, {:array, :text}, null: false, default: []
      add :evidence_measured_at, :timestamptz
    end
  end
end
