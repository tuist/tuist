defmodule Tuist.MCP.Components.Tools.GetPricing do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_pricing",
    title: "Get Tuist Pricing",
    read_only_hint: true,
    untrusted_output: false,
    schema: %{
      "type" => "object",
      "properties" => %{"feature" => %{"type" => "string", "enum" => Tuist.Billing.PublicPricing.features()}},
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "currency" => %{"type" => "string"},
        "plans" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "id" => %{"type" => "string"},
              "name" => %{"type" => "string"},
              "price" => %{"type" => "string"},
              "description" => %{"type" => "string"}
            },
            "required" => ~w(id name price description),
            "additionalProperties" => false
          }
        },
        "terms" => %{"type" => "string"},
        "linux_free_minutes" => %{"type" => "integer"},
        "macos_free_minutes" => %{"type" => "integer"},
        "rates" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "feature" => %{"type" => "string"},
              "meter" => %{"type" => "string"},
              "included" => %{"type" => "integer"},
              "cents" => %{"type" => "number"},
              "per_units" => %{"type" => "integer"},
              "platform" => %{"type" => ["string", "null"]},
              "active" => %{"type" => "boolean"}
            },
            "required" => ~w(feature meter included cents per_units platform active),
            "additionalProperties" => false
          }
        }
      },
      "required" => ~w(currency plans terms linux_free_minutes macos_free_minutes rates),
      "additionalProperties" => false
    }

  alias Tuist.Billing.PublicPricing

  @impl EMCP.Tool
  def description do
    "Get hosted Tuist plans and monthly rates for one feature or all metered features. After the included units, each group of `per_units` costs `cents`, prorated. Compute features share free platform minutes. Use the returned meter names with estimate_cost."
  end

  def execute(_conn, args), do: {:ok, PublicPricing.pricing(args["feature"])}
end
