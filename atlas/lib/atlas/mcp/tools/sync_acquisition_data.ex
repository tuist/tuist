defmodule Atlas.MCP.Tools.SyncAcquisitionData do
  @moduledoc false
  use Atlas.MCP.Tool,
    name: "sync_acquisition_data",
    schema: %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ["kind"],
      "properties" => %{
        "kind" => %{"type" => "string", "enum" => ["ad_delivery", "paid_history"]},
        "start_date" => %{
          "type" => "string",
          "format" => "date",
          "description" => "Required for ad_delivery; first UTC day, YYYY-MM-DD."
        },
        "end_date" => %{
          "type" => "string",
          "format" => "date",
          "description" =>
            "Required for ad_delivery; last UTC day inclusive. Maximum 366 days. Omit both dates for paid_history."
        }
      }
    },
    output_schema: %{
      "type" => "object",
      "required" => ["job_id", "kind", "state"],
      "properties" => %{
        "job_id" => %{"type" => "integer"},
        "kind" => %{"type" => "string"},
        "state" => %{"type" => "string"}
      }
    }

  alias Atlas.GTM.AcquisitionPerformance
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description do
    "Queue acquisition collection into Atlas; requires admin:write. ad_delivery rereads 1–366 inclusive UTC days " <>
      "from OpenAI's read-only Ads API with idempotent upserts. paid_history queues complete invoice-history refreshes " <>
      "for acquisition-linked Tuist Stripe customers; omit dates. Returns a queued job, not completed ingestion. " <>
      "Never changes campaigns, budgets or billing. Provider failures preserve prior observations. " <>
      "Use get_acquisition_collection_status to inspect configuration and freshness, then get_tuist_acquisition_funnel for results."
  end

  def execute(conn, args) do
    with :ok <- Tool.authorize_scope(conn, "admin:write", "Acquisition collection"),
         :ok <- validate(args),
         {:ok, range} <- range(args),
         {:ok, job} <-
           AcquisitionPerformance.request_sync(args["kind"], range,
             actor: Tool.current_user(conn),
             interface: Tool.audit_interface(conn)
           ) do
      {:ok, %{job_id: job.id, kind: args["kind"], state: job.state}}
    else
      {:error, reason} when is_binary(reason) -> {:error, reason}
      _ -> {:error, "Could not queue acquisition collection."}
    end
  end

  defp validate(args) do
    case ExJsonSchema.Validator.validate(ExJsonSchema.Schema.resolve(input_schema()), args) do
      :ok -> :ok
      _ -> {:error, "Use kind ad_delivery with start_date/end_date, or paid_history without dates."}
    end
  end

  defp range(%{"kind" => "paid_history"} = args) when map_size(args) == 1, do: {:ok, nil}

  defp range(%{"kind" => "ad_delivery", "start_date" => first, "end_date" => last}) do
    with {:ok, first} <- Date.from_iso8601(first),
         {:ok, last} <- Date.from_iso8601(last) do
      {:ok, {first, last}}
    else
      _ -> {:error, "start_date and end_date must be YYYY-MM-DD UTC dates."}
    end
  end

  defp range(_args), do: {:error, "Use ad_delivery with start_date/end_date, or paid_history without dates."}
end
