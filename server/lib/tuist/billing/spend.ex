defmodule Tuist.Billing.Spend do
  @moduledoc """
  Usage-page charges in USD cents after allowances, before prepaid credit.
  These are estimates at the published rates, not Stripe invoices: the local
  subscription does not describe negotiated prices or individual meter items.
  """

  alias Tuist.Billing
  alias Tuist.Billing.UsagePricing
  alias Tuist.RemoteExecution.Usage, as: RemoteExecutionUsage
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.CacheVolumeBilling
  alias Tuist.Runners.Trials
  alias Tuist.Sandboxes.Pricing, as: SandboxPricing

  @doc """
  Returns spend by service and in total for a billing period. A missing
  forecast makes the total forecast unavailable too. Storage outside the
  retained history contributes no known charge and has no projection.
  """
  def snapshot(account, {period_start, period_end} = period) do
    if Billing.effective_plan(account) in [:pro, :enterprise] do
      now = DateTime.utc_now()
      usage = UsagePricing.period_breakdown(account, period)
      storage = CacheVolumeBilling.period_breakdown(account, period)
      runners = Allowance.period_breakdown(account, period)
      remote = RemoteExecutionUsage.period_breakdown(account, period)
      sandboxes = SandboxPricing.period_breakdown(account, period)
      project = &UsagePricing.project(&1, period_start, period_end, now)
      prices = Map.new(UsagePricing.meter_prices(), &{&1.event_name, &1})

      # Remote execution has no separate trial-covered quantity, so we
      # cannot project the shared tier across a change in trial status.
      trial_end = account.runner_trial_ended_at
      trial? = Trials.on_trial?(account) or (not is_nil(trial_end) and DateTime.after?(trial_end, period_start))

      compute =
        if trial? or is_nil(project.(0)),
          do: %{runners: nil, remote: nil, sandboxes: nil},
          else: compute_projection(runners, remote, sandboxes, project)

      services = %{
        "runners" => charge(runners, compute.runners),
        "remote_execution" => charge(remote, compute.remote),
        "sandboxes" => charge(sandboxes, compute.sandboxes),
        "cache" => charge(usage.cache, cache_projection(usage.cache, prices, project)),
        "tests" => charge(usage.tests, cost(usage.tests.projected, prices["passing_test_cases"])),
        "storage" => charge(storage, storage_projection(storage, account))
      }

      rows = Map.values(services)
      projected = if Enum.all?(rows, & &1.projected), do: Enum.sum_by(rows, & &1.projected)
      Map.put(services, "all", %{actual: Enum.sum_by(rows, & &1.actual), projected: projected})
    else
      Map.new(~w(all runners cache tests sandboxes remote_execution storage), &{&1, %{actual: 0, projected: nil}})
    end
  end

  defp charge(%{billed: %Money{amount: amount, currency: :USD}}, projected), do: %{actual: amount, projected: projected}

  defp charge(%{billed: nil}, _), do: %{actual: 0, projected: nil}
  defp charge(%{history_complete: false}, _), do: %{actual: 0, projected: nil}

  # Project metered quantities, not the chart's gross traffic or the
  # post-allowance charge, which can still be zero halfway through a cycle.
  defp cache_projection(cache, prices, project) do
    with bytes when is_integer(bytes) <- project.(cache.egress.metered),
         requests when is_integer(requests) <- project.(cache.requests.metered) do
      cost(div(bytes, 1_000_000), prices["cache_egress_megabytes"]) + cost(requests, prices["cache_requests"])
    end
  end

  defp cost(nil, _), do: nil
  defp cost(quantity, price), do: div(max(quantity - price.included, 0) * price.cents, price.per_units)

  defp storage_projection(%{projected: bytes} = storage, account) when is_integer(bytes) do
    if !Trials.on_trial?(account) do
      price = CacheVolumeBilling.meter_price()
      cost(div(bytes - storage.trial_covered, 1_000_000), %{price | included: div(storage.included, 1_000_000)})
    end
  end

  defp storage_projection(_, _), do: nil

  # Project cumulative meter readings before applying the free tier or
  # rounding to cents. Each service adds the difference between charges.
  defp compute_projection(runners, remote, sandboxes, project) do
    sandbox_rows = Map.new(sandboxes.platforms, &{&1.platform, &1})

    Enum.reduce(runners.platforms, %{runners: 0, remote: 0, sandboxes: 0}, fn runner, totals ->
      platform = runner.platform
      sandbox = Map.fetch!(sandbox_rows, platform)
      with_remote = runner.compute_unit_ms + if(platform == :linux, do: remote.compute_unit_ms, else: 0)
      runner_cost = Allowance.billed_cost(platform, project.(runner.compute_unit_ms)).amount
      remote_cost = Allowance.billed_cost(platform, project.(with_remote)).amount
      sandbox_cost = Allowance.billed_cost(platform, project.(with_remote + sandbox.compute_unit_ms)).amount

      %{
        runners: totals.runners + runner_cost,
        remote: totals.remote + (remote_cost - runner_cost),
        sandboxes: totals.sandboxes + (sandbox_cost - remote_cost)
      }
    end)
  end
end
