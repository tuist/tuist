defmodule Tuist.Tests.CoverageReceipt do
  @moduledoc """
  The ClickHouse rows one writer stored for a commit's fold
  (`Tuist.Tests.Coverage.Receipts`): a shard's coverage report (`kind`
  `report`, keyed `test_run_id/shard`), a test report accepted to be written
  later (`accepted`, keyed by the report's id) or a command event (`event`,
  keyed by its id). `receipts` maps each table to the `inserted_at` (Unix
  microseconds, `at`) and count (`rows`) of what was written; `totals` holds
  a report's shard totals once it stored coverage files. `written_at` is set
  once the writer finished, and `replicated_at` once every replica holds
  every receipt's rows. This is a PostgreSQL entity.
  """
  use Ecto.Schema

  @primary_key false
  schema "coverage_receipts" do
    field :project_id, :integer, primary_key: true
    field :key, :string, primary_key: true
    field :kind, :string
    field :test_run_id, Ecto.UUID
    field :shard_index, :integer
    field :git_commit_sha, :string
    field :receipts, :map, default: %{}
    field :totals, :map
    field :written_at, :utc_datetime_usec
    field :replicated_at, :utc_datetime_usec
    field :inserted_at, :utc_datetime_usec
  end
end
