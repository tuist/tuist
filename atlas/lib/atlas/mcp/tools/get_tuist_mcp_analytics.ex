defmodule Atlas.MCP.Tools.GetTuistMCPAnalytics do
  @moduledoc "Reads the same aggregate Tuist MCP report as Atlas's Tuist MCP dashboard."

  use Atlas.MCP.Tool,
    name: "get_tuist_mcp_analytics",
    schema: %{
      "type" => "object",
      "properties" => %{
        "days" => %{"type" => "integer", "minimum" => 1, "maximum" => 365, "default" => 30},
        "end_date" => %{
          "type" => "string",
          "format" => "date",
          "description" => "Inclusive UTC date, defaults to today."
        },
        "tool" => %{"type" => "string", "description" => "Exact Tuist tool name or unknown."}
      },
      "additionalProperties" => false
    },
    output_schema: Atlas.TuistMCPAnalytics.Schema.report()

  alias Atlas.MCP.Tool
  alias Atlas.TuistMCPAnalytics

  @impl EMCP.Tool
  def description do
    "Read Tuist MCP usage (not Atlas calls): daily calls, errors, active tools, previous period, latency, clients, " <>
      "payload sizes, estimated tokens (4 bytes/token) and empty results. Filter by tool for details. Discovery stays global. " <>
      "Unfiltered reports estimate retries, recovery and sequences for linked calls in the last 30 days. " <>
      "Requires tuist_data:read."
  end

  def execute(conn, args) do
    today = Date.utc_today()

    with :ok <- Tool.authorize_scope(conn, "tuist_data:read", "Tuist MCP analytics"),
         :ok <- ExJsonSchema.Validator.validate(ExJsonSchema.Schema.resolve(input_schema()), args),
         days when is_integer(days) <- Map.get(args, "days", 30),
         tool = args["tool"],
         true <- TuistMCPAnalytics.valid_tool?(tool),
         {:ok, last} <- Date.from_iso8601(Map.get(args, "end_date", Date.to_iso8601(today))),
         true <- Date.diff(today, last) in 0..(365 - days) do
      case TuistMCPAnalytics.report(days, tool, last) do
        {:error, :unavailable} -> {:error, "Tuist MCP analytics are unavailable."}
        result -> result
      end
    else
      {:error, message} when is_binary(message) -> {:error, message}
      _ -> {:error, "Use a Tuist tool name and a period within the last 365 UTC days."}
    end
  end
end
