defmodule Tuist.Sandboxes.ConcurrencySizing do
  @moduledoc """
  Growth-only sandbox limits for paid accounts that opt in
  (`FeatureFlags.sandbox_concurrency_growth_enabled?/1`), one budget per
  platform as `Tuist.Sandboxes.Concurrency` admits them, and the iOS
  simulator limit (`:simulators`, which `Tuist.Sandboxes.Simulators`
  admits). It follows `Tuist.Runners.ConcurrencySizing`'s rules.

  The daily mode grows a limit to the second-highest daily peak of fourteen
  completed UTC days (`Analytics.daily_peaks/3`, the dashboard's concurrency
  replay), plus 25% or one unit of headroom, whichever is more. The refused
  mode grows it to what the account runs now plus every request refused at
  the limit in the last 15 minutes and not admitted since
  (`sandbox_limit_refusals`, which `Concurrency.recorded/3` writes).

  Below the platform's fast-growth threshold a limit grows straight to that
  demand, at most once an hour. Above it, it grows at most once a day and by
  at most 50%, up to the safety ceiling. Any other change (the ops UI,
  billing, SQL) holds growth for a day, read from `sandbox_concurrency_history`,
  which a trigger on `accounts` writes. Limits are never lowered, including
  ones above the ceiling. Every replica shares a budget of five automatic
  changes an hour.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Billing
  alias Tuist.Repo
  alias Tuist.Sandboxes.Analytics
  alias Tuist.Sandboxes.Concurrency
  alias Tuist.Sandboxes.Simulators

  require Logger

  @columns %{
    linux: %{vcpus: :sandbox_vcpus_limit, memory_gb: :sandbox_memory_gb_limit},
    darwin: %{vcpus: :sandbox_macos_vcpus_limit},
    simulators: %{simulators: :simulator_concurrency_limit}
  }
  @platforms Map.keys(@columns)
  # One unit: the smallest Linux shape, half a Mac host, and a simulator Mac.
  @quanta %{linux: %{vcpus: 4, memory_gb: 8}, darwin: %{vcpus: 8}, simulators: %{simulators: 4}}
  @fast_growth %{linux: %{vcpus: 128, memory_gb: 256}, darwin: %{vcpus: 64}, simulators: %{simulators: 16}}
  # The Mac fleet bounds the macOS ceiling: raise it after adding hosts. The
  # simulator ceiling is half of Helm `sandboxes.simulatorsMacCap`'s 8 Macs
  # (32 simulators): raise it with that cap.
  @ceilings %{linux: %{vcpus: 256, memory_gb: 512}, darwin: %{vcpus: 96}, simulators: %{simulators: 16}}
  @hourly_budget 5
  @refusal_window_seconds 15 * 60
  @refusal_retention_days 7

  @doc """
  Sizes every eligible account with recent sandboxes (`:daily`) or recent
  refusals (`:refused`). The daily mode also deletes refusals older than
  #{@refusal_retention_days} days.
  """
  def sweep(mode, now \\ DateTime.utc_now()) when mode in [:daily, :refused] do
    if mode == :daily do
      Repo.delete_all(
        from(r in "sandbox_limit_refusals", where: r.refused_at < ^DateTime.add(now, -@refusal_retention_days, :day))
      )
    end

    ids = active_account_ids(mode, now)

    Account
    |> where([a], a.id in ^ids)
    |> order_by([a], a.id)
    |> Repo.all()
    |> Enum.filter(&eligible?/1)
    |> Enum.each(fn account ->
      for platform <- @platforms, do: grow(account, platform, mode, now)
    end)

    :ok
  end

  @doc """
  Sizes one account's limit for `platform`, returning `{:ok, :unchanged}` or
  `{:ok, limits}` with the new limits. Eligibility, the limit and its recent
  changes are read again under the account row's lock, the one admission
  takes, so growth never overwrites a newer operator edit.
  """
  def grow(%Account{} = account, platform, mode, now \\ DateTime.utc_now())
      when platform in @platforms and mode in [:daily, :refused] do
    # The ClickHouse replay runs outside the lock; it is demand evidence,
    # not a limit to write over a newer one.
    demand = if mode == :daily, do: recurring_demand(account.id, platform, now)
    Repo.transaction(fn -> grow_locked(account.id, platform, mode, demand, now) end)
  end

  defp grow_locked(account_id, platform, mode, demand, now) do
    %{rows: [[locked?]]} = Repo.query!("SELECT pg_try_advisory_xact_lock(hashtext('sandbox_concurrency_growth'))")
    account = locked? && Repo.one(from(a in Account, where: a.id == ^account_id, lock: "FOR UPDATE"))

    with %Account{} <- account,
         true <- eligible?(account),
         current = limits(account, platform),
         %{} = target <- if(mode == :daily, do: demand, else: refused_demand(account_id, platform, now)),
         true <- may_grow?(account_id, platform, current, now),
         true <- budget_available?(now),
         grown = bounded_target(platform, current, target),
         true <- grown != current do
      apply_growth(account, platform, current, grown, mode)
      grown
    else
      _ -> :unchanged
    end
  end

  defp eligible?(account) do
    Billing.effective_plan(account) in [:pro, :enterprise] and
      Tuist.FeatureFlags.sandbox_concurrency_growth_enabled?(account)
  end

  defp active_account_ids(:refused, now) do
    Repo.all(
      from(r in "sandbox_limit_refusals",
        where: r.refused_at >= ^DateTime.add(now, -@refusal_window_seconds, :second),
        distinct: true,
        select: r.account_id
      )
    )
  end

  defp active_account_ids(:daily, now) do
    Repo.all(
      from(s in Tuist.Sandboxes.Sandbox,
        where: s.purpose == :agent and s.updated_at >= ^DateTime.add(now, -15, :day),
        distinct: true,
        select: s.account_id
      )
    )
  end

  defp limits(account, platform),
    do: Map.new(@columns[platform], fn {resource, column} -> {resource, Map.fetch!(account, column)} end)

  # A refused simulator create is not retried for the caller, so a client
  # retrying in a loop leaves a refusal per attempt: what runs now plus at
  # most one more Mac's worth.
  defp refused_demand(account_id, :simulators, now) do
    refused =
      Repo.aggregate(
        from(r in "sandbox_limit_refusals",
          where:
            r.account_id == ^account_id and r.platform == "simulators" and
              r.refused_at >= ^DateTime.add(now, -@refusal_window_seconds, :second)
        ),
        :count
      )

    if refused > 0, do: %{simulators: Simulators.in_use(account_id) + min(refused, @quanta.simulators.simulators)}
  end

  # What runs now plus every request still waiting. A target at or under the
  # limit (something paused since) grows nothing.
  defp refused_demand(account_id, platform, now) do
    waiting =
      Repo.all(
        from(r in "sandbox_limit_refusals",
          where:
            r.account_id == ^account_id and r.platform == ^Atom.to_string(platform) and
              r.refused_at >= ^DateTime.add(now, -@refusal_window_seconds, :second) and
              (is_nil(r.admitted_at) or r.admitted_at < r.refused_at),
          select: %{cpu_milli: r.cpu_milli, memory_mb: r.memory_mb}
        )
      )

    if waiting != [] do
      used = Concurrency.usage(account_id, platform)
      cpu_milli = round(used.vcpus * 1000) + Enum.sum_by(waiting, & &1.cpu_milli)

      case platform do
        :darwin ->
          %{vcpus: ceil(cpu_milli / 1000)}

        :linux ->
          %{
            vcpus: ceil(cpu_milli / 1000),
            memory_gb: ceil((used.memory_mb + Enum.sum_by(waiting, & &1.memory_mb)) / 1024)
          }
      end
    end
  end

  # The second-highest of fourteen completed days' peaks, so one unusual day
  # does not set the limit, plus headroom.
  defp recurring_demand(account_id, platform, now) do
    today = DateTime.to_date(now)
    peaks = Analytics.daily_peaks(account_id, Date.add(today, -14), Date.add(today, -1))

    series =
      case platform do
        :linux -> %{vcpus: peaks.vcpus, memory_gb: peaks.memory_gb}
        :darwin -> %{vcpus: peaks.macos_vcpus}
        :simulators -> %{simulators: peaks.simulators}
      end

    demand =
      Map.new(series, fn {resource, values} ->
        peak = values |> Enum.sort(:desc) |> Enum.at(1, 0)
        {resource, if(peak > 0, do: max(ceil(peak * 1.25), ceil(peak + get_in(@quanta, [platform, resource]))), else: 0)}
      end)

    if Enum.all?(Map.values(demand), &(&1 > 0)), do: demand
  end

  # A change other than ours always holds growth for a day, so an operator's
  # reduction is not undone at once; our own growth waits an hour below the
  # fast-growth threshold and a day above it.
  defp may_grow?(account_id, platform, current, now) do
    manual_since = DateTime.add(now, -1, :day)
    automatic_since = if fast_growth?(platform, current), do: DateTime.add(now, -3600, :second), else: manual_since

    not Repo.exists?(
      from(h in "sandbox_concurrency_history",
        where:
          h.account_id == ^account_id and h.platform == ^Atom.to_string(platform) and
            ((h.source != "automatic" and h.recorded_at > ^manual_since) or
               (h.source == "automatic" and h.recorded_at > ^automatic_since))
      )
    )
  end

  defp fast_growth?(platform, current) do
    Enum.any?(current, fn {resource, value} -> value < get_in(@fast_growth, [platform, resource]) end)
  end

  defp budget_available?(now) do
    from(h in "sandbox_concurrency_history",
      where: h.source == "automatic" and h.recorded_at > ^DateTime.add(now, -3600, :second)
    )
    |> Repo.aggregate(:count)
    |> Kernel.<(@hourly_budget)
  end

  # Up to the fast-growth threshold a limit goes straight to demand; past
  # it, one step adds at most 50%, and never past the ceiling. Rounded to
  # whole units, never below the current limit.
  defp bounded_target(platform, current, target) do
    Map.new(current, fn {resource, existing} ->
      quantum = get_in(@quanta, [platform, resource])

      ceiling =
        @ceilings
        |> get_in([platform, resource])
        |> min(max(div(existing * 3, 2), get_in(@fast_growth, [platform, resource])))
        |> then(&(div(&1, quantum) * quantum))

      rounded = div(Map.fetch!(target, resource) + quantum - 1, quantum) * quantum
      {resource, max(existing, min(rounded, ceiling))}
    end)
  end

  defp apply_growth(account, platform, current, grown, mode) do
    reason = "#{mode}: #{describe(current)} -> #{describe(grown)}"

    # The trigger reads these for the history row; scoped to this update even
    # when a caller's transaction surrounds it.
    Repo.query!(
      "SELECT set_config('tuist.sandbox_concurrency_source', 'automatic', true), set_config('tuist.sandbox_concurrency_reason', $1, true)",
      [reason]
    )

    Repo.update_all(
      from(a in Account, where: a.id == ^account.id),
      set: Enum.map(grown, fn {resource, value} -> {get_in(@columns, [platform, resource]), value} end)
    )

    Repo.query!(
      "SELECT set_config('tuist.sandbox_concurrency_source', '', true), set_config('tuist.sandbox_concurrency_reason', '', true)"
    )

    Logger.info("sandboxes: grew the #{platform} limit (#{reason})", account_id: account.id)
  end

  defp describe(%{vcpus: vcpus, memory_gb: memory_gb}), do: "#{vcpus} vCPU/#{memory_gb} GB"
  defp describe(%{vcpus: vcpus}), do: "#{vcpus} vCPU"
  defp describe(%{simulators: simulators}), do: "#{simulators} simulators"
end
