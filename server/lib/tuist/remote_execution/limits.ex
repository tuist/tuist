defmodule Tuist.RemoteExecution.Limits do
  @moduledoc """
  An account's remote execution limits by plan, and their growth.

  The account row holds the limits every account has (16 vCPUs and 32 GB by
  default). `effective/1` is what the account executes with: an Air account
  without a runner trial is capped at 8 vCPUs and 16 GB whatever its row
  holds, so a downgrade takes effect without a write and an upgrade restores
  the row's limits. A trial runs on the row's limits and never grows.

  Pro and Enterprise accounts grow, following
  `Tuist.Sandboxes.ConcurrencySizing`'s rules. When the account's scheduler
  holds actions back for the limit, it asks for sizing (`request/2`) with
  what those actions need; 15 seconds later the account grows to what its VMs
  charge now plus that, rounded up to whole steps and at most to the
  ceiling, so a burst is admitted at once rather than one step at a time.
  Automatic growth waits an hour after the last one; any other change (the
  ops UI, SQL) holds it for a day, read from `remote_execution_limit_history`,
  which a trigger on `accounts` writes. Limits are never lowered, including
  ones above the ceiling. Every replica shares a budget of five automatic
  changes an hour.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Billing
  alias Tuist.FeatureFlags
  alias Tuist.KeyValueStore
  alias Tuist.RemoteExecution.LimitSizingWorker
  alias Tuist.RemoteExecution.Scheduler
  alias Tuist.Repo
  alias Tuist.Runners.Trials
  alias Tuist.Sandboxes.Sandbox

  require Logger

  @air %{vcpus: 8, memory_gb: 16}
  # Four 2-vCPU, 4 GB VMs per step.
  @quantum %{vcpus: 8, memory_gb: 16}
  # About a fifth of the Linux remote execution hosts' usable room; raise it
  # with the fleet.
  @ceiling %{vcpus: 64, memory_gb: 128}
  @hourly_budget 5
  # A VM freeing within a boot does not grow the limit.
  @blocked_after_seconds 15

  def air, do: @air
  def ceiling, do: @ceiling

  @doc """
  The vCPUs and memory the account executes with: its row's limits, capped
  at `air/0` for an Air account that is not on a runner trial.
  """
  def effective(%Account{} = account) do
    limits = limits(account)

    if Billing.effective_plan(account) == :air and not Trials.on_trial?(account),
      do: Map.new(limits, fn {resource, value} -> {resource, min(value, Map.fetch!(@air, resource))} end),
      else: limits
  end

  @doc """
  Schedules sizing after the account's scheduler held actions back for the
  limit. `waiting` is what those actions need, `%{vcpus:, memory_gb:}`. The
  scheduler marks its waits several times a second, so each node enqueues at
  most once per interval, and Oban keeps one pending job per account.
  """
  def request(account_id, %{vcpus: vcpus, memory_gb: memory_gb}) when is_integer(account_id) do
    KeyValueStore.get_or_update(
      [__MODULE__, :requested, account_id],
      [ttl: to_timeout(second: @blocked_after_seconds)],
      fn ->
        %{"account_id" => account_id, "vcpus" => vcpus, "memory_gb" => memory_gb}
        |> LimitSizingWorker.new(schedule_in: @blocked_after_seconds)
        |> Oban.insert()
        |> case do
          {:ok, _job} ->
            :ok

          {:error, reason} ->
            Logger.warning("remote execution: could not schedule limit sizing",
              account_id: account_id,
              reason: inspect(reason)
            )

            :error
        end
      end
    )

    :ok
  end

  @doc """
  Grows an eligible account's limits to hold what its VMs charge now plus
  `waiting`. Returns `{:ok, :unchanged}` or `{:ok, limits}`. Eligibility, the
  limits and their recent changes are read again under the account row's
  lock, the one `VMs.reserve/3` takes.
  """
  def grow(account_id, waiting, now \\ DateTime.utc_now()) do
    result =
      Repo.transaction(fn ->
        %{rows: [[locked?]]} =
          Repo.query!("SELECT pg_try_advisory_xact_lock(hashtext('remote_execution_limit_growth'))")

        account = locked? && Repo.one(from(a in Account, where: a.id == ^account_id, lock: "FOR UPDATE"))

        with %Account{} <- account,
             true <- eligible?(account),
             current = limits(account),
             true <- may_grow?(account_id, now),
             true <- budget_available?(now),
             grown = bounded_target(current, demand(account_id, waiting)),
             true <- grown != current do
          apply_growth(account_id, current, grown)
          grown
        else
          _ -> :unchanged
        end
      end)

    with {:ok, %{} = grown} <- result do
      Scheduler.reload(account_id)
      {:ok, grown}
    end
  end

  defp limits(account),
    do: %{vcpus: account.remote_execution_vcpus_limit, memory_gb: account.remote_execution_memory_gb_limit}

  defp eligible?(account) do
    Billing.effective_plan(account) in [:pro, :enterprise] and FeatureFlags.bazel_remote_execution_enabled?(account)
  end

  # What the account's VMs charge, as `VMs.reserve/3` counts it, plus what waits.
  defp demand(account_id, waiting) do
    %{cpu_milli: cpu_milli, memory_mb: memory_mb} =
      Repo.one(
        from(s in Sandbox,
          where: s.account_id == ^account_id and s.purpose == :remote_execution,
          select: %{
            cpu_milli: coalesce(sum(coalesce(s.guaranteed_cpu_milli, s.vcpus * 1000)), 0),
            memory_mb: coalesce(sum(s.memory_mb), 0)
          }
        )
      )

    %{
      vcpus: ceil(cpu_milli / 1000) + waiting.vcpus,
      memory_gb: ceil(memory_mb / 1024) + waiting.memory_gb
    }
  end

  # Any change other than ours holds growth for a day, so an operator's
  # reduction is not undone at once; ours waits an hour.
  defp may_grow?(account_id, now) do
    not Repo.exists?(
      from(h in "remote_execution_limit_history",
        where:
          h.account_id == ^account_id and
            ((h.source != "automatic" and h.recorded_at > ^DateTime.add(now, -1, :day)) or
               (h.source == "automatic" and h.recorded_at > ^DateTime.add(now, -3600, :second)))
      )
    )
  end

  defp budget_available?(now) do
    from(h in "remote_execution_limit_history",
      where: h.source == "automatic" and h.recorded_at > ^DateTime.add(now, -3600, :second)
    )
    |> Repo.aggregate(:count)
    |> Kernel.<(@hourly_budget)
  end

  # Whole steps, never past the ceiling, never below the current limit.
  defp bounded_target(current, target) do
    Map.new(current, fn {resource, existing} ->
      quantum = Map.fetch!(@quantum, resource)
      rounded = div(Map.fetch!(target, resource) + quantum - 1, quantum) * quantum
      {resource, max(existing, min(rounded, Map.fetch!(@ceiling, resource)))}
    end)
  end

  defp apply_growth(account_id, current, grown) do
    reason = "queue: #{describe(current)} -> #{describe(grown)}"

    # The trigger reads these for the history row; scoped to this update even
    # when a caller's transaction surrounds it.
    Repo.query!(
      "SELECT set_config('tuist.remote_execution_limit_source', 'automatic', true), set_config('tuist.remote_execution_limit_reason', $1, true)",
      [reason]
    )

    Repo.update_all(from(a in Account, where: a.id == ^account_id),
      set: [remote_execution_vcpus_limit: grown.vcpus, remote_execution_memory_gb_limit: grown.memory_gb]
    )

    Repo.query!(
      "SELECT set_config('tuist.remote_execution_limit_source', '', true), set_config('tuist.remote_execution_limit_reason', '', true)"
    )

    Logger.info("remote execution: grew the account's limits (#{reason})", account_id: account_id)
  end

  defp describe(%{vcpus: vcpus, memory_gb: memory_gb}), do: "#{vcpus} vCPU/#{memory_gb} GB"
end
