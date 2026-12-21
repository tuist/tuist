defmodule Tuist.Repo.Migrations.AddPlanFieldsToRecentShardPlans do
  use Ecto.Migration

  # Shards read their assignments seconds after the plan is created, before every ClickHouse
  # replica has it. Rows written before this migration leave these columns null and are read
  # from ClickHouse as before.
  def change do
    alter table(:recent_shard_plans) do
      add :shard_count, :integer
      add :granularity, :string
      add :assignments, :text
      add :reporting_version, :smallint
      add :build_run_id, :uuid
      add :gradle_build_id, :uuid
      add :test_impact_run_id, :uuid
    end
  end
end
