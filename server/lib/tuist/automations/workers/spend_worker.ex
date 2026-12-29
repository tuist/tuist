defmodule Tuist.Automations.Workers.SpendWorker do
  @moduledoc false
  use Oban.Worker, queue: :default, max_attempts: 5

  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Automations.AccountRules
  alias Tuist.Automations.ActionExecutor
  alias Tuist.Billing
  alias Tuist.Billing.Spend
  alias Tuist.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"account_id" => id}}) do
    with {:ok, account} <- Accounts.get_account_by_id(id),
         true <- Billing.effective_plan(account) in [:pro, :enterprise],
         {_, _} = period <- Billing.current_billing_period(account) do
      evaluate(account, period)
    else
      nil -> {:error, :billing_period_unavailable}
      false -> :ok
      {:error, :not_found} -> :ok
    end
  end

  def perform(%Oban.Job{}) do
    from(r in enabled_rules(), distinct: true, select: r.account_id)
    |> Repo.all()
    |> Enum.each(fn id ->
      {:ok, _} = Oban.insert(new(%{account_id: id}, unique: [period: 3600, states: [:available, :scheduled, :retryable]]))
    end)
  end

  defp enabled_rules, do: from(r in AccountRules, where: r.enabled and r.monitor_type == "spend")

  # Keep the observed Stripe boundaries: shifting back a month is ambiguous
  # after a short month. Only carry forward an adjacent, unnotified cycle.
  defp evaluate(account, {start, finish} = period) do
    rules = from r in enabled_rules(), where: r.account_id == ^account.id

    rollover =
      from r in rules,
        where: is_nil(r.spend_period_start) or r.spend_period_start < ^start,
        update: [
          set: [
            spend_period_start: ^start,
            spend_period_end: ^finish,
            pending_spend_period_start:
              fragment(
                "CASE WHEN ? = ? AND ? IS DISTINCT FROM ? THEN ? END",
                r.spend_period_end,
                type(^start, :utc_datetime),
                r.last_spend_period_start,
                r.spend_period_start,
                r.spend_period_start
              )
          ]
        ]

    Repo.update_all(rollover, [])
    current = Repo.all(from r in rules, where: r.spend_period_start == ^start)

    with :ok <- close_previous(account, current, start) do
      evaluate_rules(account, current, period, :current)
    end
  end

  # Allow a day for late usage without applying new rules to past cycles.
  defp close_previous(account, rules, start) do
    if DateTime.diff(DateTime.utc_now(), start, :hour) < 24 do
      rules
      |> Enum.filter(
        &(&1.pending_spend_period_start && &1.trigger_config["measure"] == "actual" &&
            DateTime.before?(&1.updated_at, start))
      )
      |> Enum.group_by(& &1.pending_spend_period_start)
      |> Enum.reduce_while(:ok, fn {previous, pending}, :ok ->
        case evaluate_rules(account, pending, {previous, start}, :previous) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    else
      :ok
    end
  end

  defp evaluate_rules(_, [], _, _), do: :ok

  defp evaluate_rules(account, rules, {start, finish} = period, cycle) do
    snapshot = Spend.snapshot(account, period)

    Enum.reduce_while(rules, :ok, fn rule, :ok ->
      config = rule.trigger_config
      spend = Map.fetch!(snapshot, config["product"])
      amount = if config["measure"] == "actual", do: spend.actual, else: spend.projected

      if is_integer(amount) and amount > config["threshold_cents"] do
        data =
          Map.merge(config, %{
            "account_name" => account.name,
            "currency" => "USD",
            "amount_cents" => amount,
            "period_start" => DateTime.to_iso8601(start),
            "period_end" => DateTime.to_iso8601(finish)
          })

        case notify(rule, start, data, cycle) do
          {:ok, _} -> {:cont, :ok}
          {:error, :skipped} -> {:cont, :ok}
          {:error, _} = error -> {:halt, error}
        end
      else
        {:cont, :ok}
      end
    end)
  end

  # Claim and enqueue together so a failed action leaves the cycle retryable.
  defp notify(rule, start, data, cycle) do
    claim =
      from r in enabled_rules(),
        where: r.id == ^rule.id and r.trigger_config == ^rule.trigger_config,
        where: r.spend_period_start == ^rule.spend_period_start,
        select: r

    claim =
      case cycle do
        :current ->
          from r in claim,
            where: is_nil(r.last_spend_period_start) or r.last_spend_period_start < ^start,
            update: [set: [last_spend_period_start: ^start]]

        :previous ->
          from r in claim,
            where: r.pending_spend_period_start == ^start and r.updated_at == ^rule.updated_at,
            update: [
              set: [
                pending_spend_period_start: nil,
                last_spend_period_start:
                  fragment("GREATEST(?, ?)", r.last_spend_period_start, r.pending_spend_period_start)
              ]
            ]
      end

    Repo.transact(fn ->
      case Repo.update_all(claim, []) do
        {0, _} ->
          {:ok, :skipped}

        {1, [current]} ->
          enqueue_notifications(current, data)
      end
    end)
  end

  defp enqueue_notifications(rule, data) do
    entity = %{type: :spend, id: rule.account_id, data: data}

    case ActionExecutor.execute_actions(rule.trigger_actions, rule, entity) do
      :ok -> {:ok, :triggered}
      {:ok, :skipped} -> {:error, :skipped}
      {:error, _} = error -> error
    end
  end
end
