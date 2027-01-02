defmodule Atlas.MCP.Tools.GetSalesNudge do
  @moduledoc false
  use Atlas.MCP.Tool,
    name: "get_sales_nudge",
    schema: %{
      "type" => "object",
      "required" => ["date"],
      "properties" => %{"date" => %{"type" => "string", "format" => "date"}},
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "required" => ~w(accounts data_gaps),
      "properties" => %{
        "accounts" => %{"type" => "array", "items" => %{"type" => "object"}},
        "data_gaps" => %{"type" => "array", "items" => %{"type" => "object"}}
      }
    }

  alias Atlas.Accounts.ShadowObligation

  @impl EMCP.Tool
  def description do
    "Read the sales checks Atlas raised on one weekday that are still open, by account. On Mondays it adds accounts whose contract data is missing or contradictory, or whose sales review has an open question or failed. Each step is an internal check, not approval to contact anyone."
  end

  def execute(_conn, %{"date" => date}) do
    case Date.from_iso8601(date) do
      {:ok, date} -> {:ok, ShadowObligation.nudged(date)}
      _ -> {:error, "date must be YYYY-MM-DD"}
    end
  end
end
