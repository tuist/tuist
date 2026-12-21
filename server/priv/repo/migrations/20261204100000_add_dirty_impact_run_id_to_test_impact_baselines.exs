defmodule Tuist.Repo.Migrations.AddDirtyImpactRunIdToTestImpactBaselines do
  @moduledoc """
  `dirty_impact_run_id` on `test_impact_baselines`: for a baseline whose runs
  came from a checkout with uncommitted changes, the impact run that recorded
  them, which selection lays over the diff from the baseline's commit. Null
  for a clean baseline, so selecting against one reads nothing more.
  """
  use Ecto.Migration

  def change do
    alter table(:test_impact_baselines) do
      add :dirty_impact_run_id, :uuid
    end
  end
end
