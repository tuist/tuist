defmodule Tuist.MCP.Components.Tools.EstimateCost do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "estimate_cost",
    title: "Estimate Tuist Cost",
    read_only_hint: true,
    untrusted_output: false,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{
          "type" => "string",
          "minLength" => 1,
          "description" => "Organization handle instead of hypothetical usage. Requires billing read access."
        },
        "usage" => %{
          "type" => "array",
          "minItems" => 1,
          "maxItems" => 100,
          "items" => %{
            "type" => "object",
            "properties" => %{
              "meter" => %{
                "type" => "string",
                "maxLength" => 100,
                "description" => "Exact meter from get_pricing, once per month."
              },
              "quantity" => %{
                "type" => "number",
                "minimum" => 0,
                "maximum" => 1_000_000_000_000,
                "description" =>
                  "Monthly total in the meter's units. Use whole MB, requests, passing tests outside Tuist Runners or MB-months. Compute accepts fractional quantities. Supply both Linux sandbox CPU and memory usage. Archive storage assumes a constant size all month."
              },
              "runner_quantity" => %{
                "type" => "integer",
                "minimum" => 0,
                "description" => "Cache only: part of quantity served to Tuist Runners, before the half-rate adjustment."
              }
            },
            "required" => ~w(meter quantity),
            "additionalProperties" => false
          }
        }
      },
      "minProperties" => 1,
      "maxProperties" => 1,
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "currency" => %{"type" => "string"},
        "plan" => %{"type" => "string"},
        "account_handle" => %{"type" => "string"},
        "period_start" => %{"type" => "string"},
        "period_end" => %{"type" => "string"},
        "projected_cents" => %{"type" => ["integer", "null"]},
        "total_cents" => %{"type" => "integer"},
        "features" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "feature" => %{"type" => "string"},
              "cost_cents" => %{"type" => "integer"},
              "projected_cents" => %{"type" => ["integer", "null"]}
            },
            "required" => ~w(feature cost_cents),
            "additionalProperties" => false
          }
        },
        "lines" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "feature" => %{"type" => "string"},
              "meter" => %{"type" => "string"},
              "quantity" => %{"type" => "number"},
              "metered" => %{"type" => "number"},
              "active" => %{"type" => "boolean"},
              "cost_cents" => %{"type" => "integer"}
            },
            "required" => ~w(feature meter quantity metered active cost_cents),
            "additionalProperties" => false
          }
        }
      },
      "required" => ~w(currency plan total_cents features),
      "additionalProperties" => false
    }

  alias Tuist.Billing
  alias Tuist.Billing.PublicPricing
  alias Tuist.Billing.Spend
  alias Tuist.MCP.Tool

  @impl EMCP.Tool
  def description do
    "Pass account_handle alone for an organization's current billing period: total_cents is spend to date and projected_cents forecasts the full period (null when unavailable). Sandboxes include devices. Or pass usage alone for a hypothetical Pro month before trials, combining features to share free compute minutes. Both use published USD rates in cents before taxes, negotiated discounts and prepaid credits."
  end

  def execute(_conn, %{"usage" => usage}), do: PublicPricing.estimate(usage)

  def execute(conn, args) do
    with {:ok, account} <- Tool.resolve_and_authorize_account(args, conn.assigns, :read, :billing),
         false <- is_nil(account.organization_id) do
      [{start, finish} = period] = Billing.recent_billing_periods(account, 1)
      {total, services} = Map.pop!(Spend.snapshot(account, period), "all")
      names = %{"tests" => "test_insights", "storage" => "runner_cache_volumes"}

      features =
        for {service, charge} <- services do
          %{feature: Map.get(names, service, service), cost_cents: charge.actual, projected_cents: charge.projected}
        end

      {:ok,
       %{
         account_handle: account.name,
         plan: account |> Billing.effective_plan() |> to_string() |> String.capitalize(),
         currency: "USD",
         period_start: DateTime.to_iso8601(start),
         period_end: DateTime.to_iso8601(finish),
         total_cents: total.actual,
         projected_cents: total.projected,
         features: features
       }}
    else
      _ -> {:error, "Organization billing information unavailable."}
    end
  end
end
