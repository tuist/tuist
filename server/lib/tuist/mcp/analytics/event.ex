defmodule Tuist.MCP.Analytics.Event do
  @moduledoc false
  use Ecto.Schema
  use Tuist.Ingestion.Bufferable

  @primary_key false
  schema "mcp_events" do
    field :timestamp, Ch, type: "DateTime64(6, 'UTC')"
    field :kind, Ch, type: "LowCardinality(String)"
    field :tool, Ch, type: "LowCardinality(String)"
    field :client, Ch, type: "LowCardinality(String)"
    field :outcome, Ch, type: "LowCardinality(String)"
    field :duration_us, Ch, type: "UInt64"
    field :input_bytes, Ch, type: "UInt64"
    field :output_bytes, Ch, type: "UInt64"
    field :empty_result, Ch, type: "UInt8"
    field :catalog_size, Ch, type: "UInt32"
    field :catalog, Ch, type: "Array(String)"
    field :session, Ch, type: "String"
    field :input_tag, Ch, type: "String"
  end
end
