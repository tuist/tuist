defmodule Atlas.TuistMCPAnalytics.Schema do
  @moduledoc false

  def report do
    counts = ~w(calls errors active_tools)
    rate = %{"error_rate_pct" => %{"type" => ["number", "null"]}}

    object(
      ["days" | counts],
      Map.merge(rate, %{
        "previous" => object(counts, rate) |> Map.put("type", ["object", "null"]),
        "daily" => rows(counts, Map.put(rate, "date", %{"type" => "string"})),
        "tools" => rows(~w(calls errors), %{"tool" => %{"type" => "string"}}),
        "metrics" => metrics()
      })
    )
  end

  defp metrics do
    breakdown = rows(~w(count), %{"name" => %{"type" => "string"}})
    measurement = %{"type" => ["number", "null"]}

    object(~w(input_bytes output_bytes estimated_tokens empty_results unknown_calls discoveries), %{
      "p50_ms" => measurement,
      "p95_ms" => measurement,
      "p99_ms" => measurement,
      "tokens_per_call" => measurement,
      "empty_rate_pct" => measurement,
      "avg_catalog_tools" => measurement,
      "avg_catalog_tokens" => measurement,
      "unused_tools" => %{"type" => "array", "items" => %{"type" => "string"}},
      "clients" => breakdown,
      "error_categories" => breakdown,
      "tools" =>
        rows(~w(calls errors estimated_tokens empty_results), %{
          "tool" => %{"type" => "string"},
          "p95_ms" => measurement
        }),
      "behavior" =>
        object(
          ~w(sessions calls repeats changed_inputs retries recovered abandoned repeat_searches narrower_responses),
          %{
            "calls_per_session" => measurement,
            "retry_rate_pct" => measurement,
            "recovery_rate_pct" => measurement,
            "sequences" => rows(~w(count), %{"first" => %{"type" => "string"}, "second" => %{"type" => "string"}})
          }
        )
        |> Map.put("type", ["object", "null"])
    })
  end

  defp rows(counts, properties), do: %{"type" => "array", "items" => object(counts, properties)}

  defp object(counts, properties) do
    fields = Map.merge(properties, Map.new(counts, &{&1, %{"type" => "integer"}}))
    %{"type" => "object", "properties" => fields, "required" => Map.keys(fields), "additionalProperties" => false}
  end
end
