defmodule Tuist.Checks.LogChunk do
  @moduledoc """
  A piece of what a check job's target printed, in ClickHouse. See
  `Tuist.Checks.Logs`.
  """
  use Ecto.Schema
  use Tuist.Ingestion.Bufferable

  @primary_key false
  schema "check_logs" do
    field :job_id, Ch, type: "UUID"
    field :account_id, Ch, type: "Int64"
    field :token_id, Ch, type: "UUID"
    field :target_id, Ch, type: "String"
    field :struo_run_id, Ch, type: "String"
    field :seq, Ch, type: "UInt64"
    field :epoch_ms, Ch, type: "Int64"
    field :stream, Ch, type: "UInt8"
    field :bytes, Ch, type: "String"
    field :inserted_at, Ch, type: "DateTime64(6, 'UTC')"
  end
end
