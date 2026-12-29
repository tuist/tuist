defmodule Atlas.MCP.Tools.GetAcquisitionCollectionStatus do
  @moduledoc false
  use Atlas.MCP.Tool,
    name: "get_acquisition_collection_status",
    schema: %{"type" => "object", "additionalProperties" => false, "properties" => %{}},
    output_schema: %{
      "type" => "object",
      "required" => [
        "ingestion",
        "ads_configured",
        "tuist_configured",
        "mappings",
        "delivery",
        "payment_histories",
        "fresh_payment_histories"
      ],
      "properties" => %{
        "ingestion" => %{"type" => "string"},
        "ads_configured" => %{"type" => "boolean"},
        "tuist_configured" => %{"type" => "boolean"},
        "refresh_interval_hours" => %{"type" => "integer"},
        "ad_reread_days" => %{"type" => "integer"},
        "payment_freshness_hours" => %{"type" => "integer"},
        "reporting_timezone" => %{"type" => "string"},
        "mappings" => %{"type" => "array", "items" => %{"type" => "object"}},
        "delivery" => %{"type" => "array", "items" => %{"type" => "object"}},
        "payment_histories" => %{"type" => "integer"},
        "fresh_payment_histories" => %{"type" => "integer"}
      }
    }

  alias Atlas.GTM.AcquisitionPerformance
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description do
    "Inspect acquisition collection without calling providers: configured sources, explicit account-scoped UTM mappings, " <>
      "stored platform/account/currency date ranges and freshness, and fresh versus total payment-history snapshots. " <>
      "Configured does not verify API access. Mapping IDs are optional until verified against the platform. " <>
      "Use get_tuist_acquisition_funnel for delivery, costs and paid-upgrade metrics; sync_acquisition_data queues a refresh or backfill."
  end

  def execute(conn, args) do
    with :ok <- Tool.authorize_authenticated(conn),
         :ok <- ExJsonSchema.Validator.validate(ExJsonSchema.Schema.resolve(input_schema()), args) do
      {:ok, AcquisitionPerformance.collection_status()}
    else
      {:error, reason} when is_binary(reason) -> {:error, reason}
      _ -> {:error, "This tool takes no arguments."}
    end
  end
end
