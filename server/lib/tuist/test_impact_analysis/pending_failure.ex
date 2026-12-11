defmodule Tuist.TestImpactAnalysis.PendingFailure do
  @moduledoc """
  A run's failed tests whose `failed` evidence confirmations not every
  ClickHouse replica holds yet (`Tuist.TestImpactAnalysis.TestEvidence`):
  decisions in its scope select them until `confirmed_at` is set. This is a
  PostgreSQL entity, pruned a day after insertion.
  """
  use Ecto.Schema

  @primary_key false
  schema "test_evidence_pending" do
    field :project_id, :integer, primary_key: true
    field :test_run_id, Ecto.UUID, primary_key: true
    # The UInt64 scope key, which doesn't fit a bigint.
    field :scope, :decimal
    field :failed_test_case_ids, {:array, Ecto.UUID}, default: []
    field :recorded_at, :utc_datetime_usec
    field :confirmed_at, :utc_datetime_usec
    field :inserted_at, :utc_datetime_usec
  end
end
