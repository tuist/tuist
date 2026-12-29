defmodule Tuist.Billing.PublicPricing do
  @moduledoc "Standard hosted pricing for a hypothetical month, independent of any account."

  alias Tuist.Billing
  alias Tuist.Billing.UsagePricing
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.CacheVolumeBilling
  alias Tuist.Runners.Catalog
  alias Tuist.Runners.Prepaid
  alias Tuist.Sandboxes.Pricing

  @features ~w(cache test_insights runner_cache_volumes runners remote_execution sandboxes simulators)
  def features, do: @features

  def pricing(feature) do
    rates = Enum.filter(rates(), &(is_nil(feature) or &1.feature == feature))

    %{
      currency: "USD",
      plans: Enum.map(Billing.get_plans(), &Map.take(&1, [:id, :name, :price, :description])),
      terms:
        "Estimates use standard Pro monthly rates before tax, credits, trials and discounts. Pro shares baseline minutes per platform, runners first, then remote execution, then sandboxes and devices. Air combines both platforms into one limit. Inactive meters cost nothing today. Tuist Runner cache traffic counts at half and tests on Tuist Runners are excluded.",
      rates: Enum.map(rates, &Map.delete(&1, :conversion)),
      linux_free_minutes: Allowance.free_monthly_minutes(:linux),
      macos_free_minutes: Allowance.free_monthly_minutes(:macos)
    }
  end

  def estimate(usage) do
    rates = rates()
    inputs = Map.new(usage, &{&1["meter"], &1})
    selected = Enum.filter(rates, &Map.has_key?(inputs, &1.meter))

    cond do
      map_size(inputs) != length(usage) -> {:error, "Supply a single monthly total per meter."}
      length(selected) != length(usage) -> {:error, "Unknown meter. Use the meter names from get_pricing."}
      error = Enum.find_value(selected, &input_error(&1, inputs[&1.meter])) -> {:error, error}
      true -> quote_usage(selected, inputs)
    end
  end

  defp input_error(rate, %{"quantity" => quantity} = input) do
    cond do
      Map.has_key?(input, "runner_quantity") and (rate.feature != "cache" or input["runner_quantity"] > quantity) ->
        "runner_quantity must be a subset of cache usage."

      is_nil(rate.platform) and trunc(quantity) != quantity ->
        "Use whole units for cache, tests and runner cache volumes."

      true ->
        nil
    end
  end

  defp quote_usage(rates, inputs) do
    {lines, _} =
      Enum.map_reduce(rates, %{linux: 0, macos: 0}, fn rate, totals ->
        input = Map.fetch!(inputs, rate.meter)
        quantity = input["quantity"]
        runner = Map.get(input, "runner_quantity", 0)

        units = if rate.feature == "cache", do: UsagePricing.metered(trunc(quantity), trunc(runner)), else: quantity
        {cents, totals} = charge(rate, max(units - rate.included, 0), totals)

        line = %{
          feature: rate.feature,
          meter: rate.meter,
          quantity: quantity,
          metered: units,
          active: rate.active,
          cost_cents: cents
        }

        {line, totals}
      end)

    features =
      for {feature, items} <- Enum.group_by(lines, & &1.feature) do
        %{feature: feature, cost_cents: Enum.sum_by(items, & &1.cost_cents)}
      end

    {:ok,
     %{
       currency: "USD",
       plan: "Pro",
       lines: lines,
       features: features,
       total_cents: Enum.sum_by(features, & &1.cost_cents)
     }}
  end

  defp charge(%{active: false}, _, totals), do: {0, totals}
  defp charge(%{platform: nil} = rate, units, totals), do: {div(trunc(units) * rate.cents, rate.per_units), totals}

  # Subtract cumulative charges so neither the free tier nor sub-cent rounding
  # restarts when the same platform serves another feature or machine.
  defp charge(%{platform: platform, conversion: convert}, units, totals) do
    before_ms = Map.fetch!(totals, platform)
    after_ms = before_ms + convert.(units)
    cents = Allowance.billed_cost(platform, after_ms).amount - Allowance.billed_cost(platform, before_ms).amount
    {cents, Map.put(totals, platform, after_ms)}
  end

  defp rates do
    meters =
      for price <- UsagePricing.meter_prices() ++ [CacheVolumeBilling.meter_price()] do
        feature =
          case price.event_name do
            "passing_test_cases" -> "test_insights"
            "cache_" <> _ -> "cache"
            _ -> "runner_cache_volumes"
          end

        %{
          feature: feature,
          meter: price.event_name,
          included: price.included,
          cents: price.cents,
          per_units: price.per_units,
          platform: nil,
          active: true
        }
      end

    machines =
      for {feature, platform} <- [{"runners", :linux}, {"runners", :macos}, {"remote_execution", :linux}],
          %{vcpus: cpu, memory_gb: gb} <- Catalog.shapes(platform) do
        multiplier = Catalog.billing_multiplier(platform, cpu, gb)
        convert = fn minutes -> div(round(minutes * 60_000) * multiplier, Catalog.compute_unit_basis_points()) end
        cents = Float.round(Prepaid.on_demand_dollars(platform, convert.(1)) * 100, 8)

        %{
          feature: feature,
          meter: "#{feature}_#{platform}_#{cpu}vcpu_#{gb}gb_minutes",
          included: 0,
          cents: cents,
          per_units: 1,
          platform: platform,
          active: true,
          conversion: convert
        }
      end

    meters ++ machines ++ sandbox_rates()
  end

  defp sandbox_rates do
    sandbox = Pricing.billing_started?()
    devices = Pricing.simulators_billing_started?()
    hour = 3_600_000

    for {meter, platform, field, duration, cents, included, active} <- [
          {"macos_sandbox_minutes", :macos, :macos_ms, 60_000, Pricing.cents_per_macos_minute(), 0, sandbox},
          {"linux_sandbox_vcpu_hours", :linux, :linux_vcpu_ms, hour, Pricing.cents_per_vcpu_hour(), 0, sandbox},
          {"linux_sandbox_gib_hours", :linux, :linux_gib_ms, hour, Pricing.cents_per_gib_hour(), 0, sandbox},
          {"archive_gib_months", :linux, :linux_storage_gib_ms, hour * Pricing.hours_per_month(),
           Pricing.cents_per_gib_month(), Pricing.free_storage_gib(), sandbox},
          {"ios_simulator_minutes", :macos, :simulator_ms, 60_000, Pricing.cents_per_simulator_minute(), 0, devices},
          {"android_emulator_minutes", :linux, :emulator_ms, 60_000, Pricing.cents_per_simulator_minute(), 0, devices}
        ] do
      feature = if field in [:simulator_ms, :emulator_ms], do: "simulators", else: "sandboxes"
      convert = fn quantity -> Map.get(Pricing.units([%{field => round(duration * quantity)}]), platform, 0) end

      %{
        feature: feature,
        meter: meter,
        included: included,
        cents: cents,
        per_units: 1,
        platform: platform,
        active: active,
        conversion: convert
      }
    end
  end
end
