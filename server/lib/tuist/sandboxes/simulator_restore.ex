defmodule Tuist.Sandboxes.SimulatorRestore do
  @moduledoc """
  The outcome of restoring a paused cloud simulator on a Mac, stored in
  ClickHouse (`Tuist.Sandboxes.Simulators`): `ready`, `failed` or `refused`.
  """
  use Ecto.Schema
  use Tuist.Ingestion.Bufferable

  @primary_key false
  schema "simulator_restores" do
    field :id, Ch, type: "UUID"
    field :account_id, Ch, type: "Int64"
    field :simulator_id, Ch, type: "UUID"
    field :sandbox_id, Ch, type: "UUID"
    field :outcome, Ch, type: "LowCardinality(String)"
    field :error_code, Ch, type: "LowCardinality(String)"
    field :error_message, Ch, type: "String"
    field :duration_ms, Ch, type: "UInt32"
    field :inserted_at, Ch, type: "DateTime64(6)"
  end
end
