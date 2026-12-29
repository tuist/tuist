defmodule Tuist.Repo.Migrations.AddRecordedAtToTestImpactBaselines do
  @moduledoc """
  `recorded_at`: when the newest of a baseline's runs that recorded
  test-level evidence ran, which the run policy's recording-age check reads.
  A baseline's `ran_at` is its newest run's, which may be a later run of the
  same commit that didn't record. Null on baselines that didn't record and on
  those written before it, which the policy reads at their `ran_at`.
  """
  use Ecto.Migration

  def change do
    alter table(:test_impact_baselines) do
      add :recorded_at, :timestamptz
    end
  end
end
