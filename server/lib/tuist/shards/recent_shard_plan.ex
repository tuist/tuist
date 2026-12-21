defmodule Tuist.Shards.RecentShardPlan do
  @moduledoc """
  A shard plan created in the last day, with every field of its ClickHouse row. Upload and shard
  requests read it instead of the ClickHouse plan row, which replicas may not have yet. Rows
  written before the plan fields were added carry only the plan ID, reference and storage target.
  """

  use Ecto.Schema

  @primary_key {:plan_id, Ecto.UUID, autogenerate: false}
  schema "recent_shard_plans" do
    field :project_id, :integer
    field :reference, :string
    field :storage_target, :string, default: ""
    field :inserted_at, :utc_datetime_usec
    field :shard_count, :integer
    field :granularity, :string
    field :assignments, :string
    field :reporting_version, :integer
    field :build_run_id, Ecto.UUID
    field :gradle_build_id, Ecto.UUID
    field :test_impact_run_id, Ecto.UUID
  end
end
