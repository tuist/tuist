defmodule Tuist.Sandboxes.SandboxEgressEvent do
  @moduledoc """
  One node's count of a restricted sandbox's lookups of a name or new
  connections to an address, with their verdict (`Tuist.Sandboxes.EgressLog`).
  """
  use Ecto.Schema
  use Tuist.Ingestion.Bufferable

  @primary_key false
  schema "sandbox_egress_events" do
    field :account_id, Ch, type: "Int64"
    field :sandbox_id, Ch, type: "UUID"
    field :kind, Ch, type: "LowCardinality(String)"
    field :host, Ch, type: "String"
    field :addr, Ch, type: "String"
    field :port, Ch, type: "UInt16"
    field :protocol, Ch, type: "LowCardinality(String)"
    field :verdict, Ch, type: "LowCardinality(String)"
    field :count, Ch, type: "UInt64"
    field :first_seen, Ch, type: "DateTime64(3, 'UTC')"
    field :last_seen, Ch, type: "DateTime64(3, 'UTC')"
    field :inserted_at, Ch, type: "DateTime64(6, 'UTC')"
  end
end
