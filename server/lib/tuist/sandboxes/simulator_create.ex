defmodule Tuist.Sandboxes.SimulatorCreate do
  @moduledoc """
  A cloud simulator create's outcome stored in ClickHouse
  (`Tuist.Sandboxes.Simulators`): `ready`, `failed` or `refused`.
  """
  use Ecto.Schema
  use Tuist.Ingestion.Bufferable

  @primary_key false
  schema "simulator_creates" do
    field :id, Ch, type: "UUID"
    field :account_id, Ch, type: "Int64"
    field :simulator_id, Ch, type: "UUID"
    field :sandbox_id, Ch, type: "UUID"
    field :platform, Ch, type: "LowCardinality(String)"
    field :boot_source, Ch, type: "LowCardinality(String)"
    field :outcome, Ch, type: "LowCardinality(String)"
    field :error_code, Ch, type: "LowCardinality(String)"
    field :error_message, Ch, type: "String"
    field :device_type, Ch, type: "LowCardinality(String)"
    field :runtime, Ch, type: "LowCardinality(String)"
    field :duration_ms, Ch, type: "UInt32"
    field :host_simulators, Ch, type: "UInt8"
    field :probe, Ch, type: "Bool"
    field :inserted_at, Ch, type: "DateTime64(6)"
  end
end
