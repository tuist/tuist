defmodule Tuist.Runners.Trials do
  @moduledoc """
  Runner trials: an account that uses runners without being billed for
  them, until someone deliberately ends it or the end date set for it
  passes.

  ## What a trial is

  A trial is the absence of a runner item on the account's Stripe
  subscription. Usage is still metered and still reported gross, exactly
  as it is for everyone else, but with no subscription item carrying a
  runner Price there is nothing for Stripe to invoice it against. That
  is the same guarantee the whole runner rollout has been resting on
  since the meters went in, made explicit and per-account.

  Deliberately *not* a credit grant. A grant is a finite pot of money
  that runs out, so it can neither run open-ended until cancelled nor
  promise that nothing runner-related is billed. And deliberately not a
  suppression of meter reporting either: reporting stays identical for
  every account, trial or not, which is the invariant that lets the
  metering path stay ignorant of commercial arrangements.

  ## Ending one

  A trial runs until `cancel/2`, or until its `runner_trial_ends_at` when
  one is set (`start/2` or `schedule_end/2`). `end_due/1`, run hourly,
  cancels a trial whose end has passed as of that instant, so the billing
  split below falls on the scheduled time rather than on when the job ran.

  Ending a trial adds the runner items to the account's live
  subscription, which is what makes its usage billable from then on.
  An account with no subscription simply has the trial cleared; it will
  pick the items up whenever it next gets one.

  Usage the account ran during the trial stays free, including usage
  already recorded in the billing period the trial ends in. The items
  are added with `proration_behavior: "none"`, so Stripe does not settle
  the amount accrued before they existed. Without it the default
  proration can invoice exactly the minutes the trial was covering.

  That holds for whole days, and the day the trial ends needs one thing
  more. Usage is reported as one meter event per UTC day, stamped at the
  day's end, which postdates the item a mid-day cancellation adds — so
  an unsplit day is invoiced entire. `Billing.usage_windows/3` therefore
  treats `runner_trial_ended_at` as a service-period boundary and cuts
  that day in two, leaving the trial's own minutes in an event stamped
  before the item existed.

  On `billing_mode=classic` this is belt and braces, since adding a
  meter-priced item mid-cycle already bills only from the date it was
  added. On `flexible`, where Stripe otherwise prices usage at whatever
  price was in effect when it happened, it is what makes the guarantee
  hold.

  https://docs.stripe.com/billing/subscriptions/usage-based/manage-billing-setup
  """

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Billing
  alias Tuist.Repo
  alias Tuist.Runners.RunnerSession

  @doc """
  True when `account` is on a runner trial, and so must not carry a
  runner subscription item.
  """
  def on_trial?(%Account{runner_trial_started_at: nil}), do: false
  def on_trial?(%Account{runner_trial_ended_at: nil}), do: true
  def on_trial?(_account), do: false

  @doc """
  Puts `account` on a runner trial, open-ended until `cancel/2` unless
  `ends_at` schedules its end.

  Restarting a trial for an account whose previous one was cancelled is
  allowed: the new start replaces the timestamps, so the account reads
  as on trial again.
  """
  def start(%Account{} = account, ends_at \\ nil) do
    transition(account, %{
      runner_trial_started_at: DateTime.utc_now(),
      runner_trial_ended_at: nil,
      runner_trial_ends_at: ends_at
    })
  end

  @doc """
  Sets when `account`'s running trial ends, or with `nil` makes it
  open-ended again. Stripe is not touched until the trial actually ends.

  Returns `{:error, :not_on_trial}` when the account is not on a trial.
  """
  def schedule_end(%Account{} = account, ends_at) do
    if on_trial?(account) do
      account |> Account.runner_trial_changeset(%{runner_trial_ends_at: ends_at}) |> Repo.update()
    else
      {:error, :not_on_trial}
    end
  end

  @doc """
  Cancels every running trial whose scheduled end is at or before `now`,
  each as of its scheduled end, and returns how many it ended.

  A trial whose cancellation fails, for example because Stripe refused the
  runner items, stays running and is retried on the next run.
  """
  def end_due(%DateTime{} = now \\ DateTime.utc_now()) do
    from(a in Account,
      where: not is_nil(a.runner_trial_started_at) and is_nil(a.runner_trial_ended_at),
      where: a.runner_trial_ends_at <= ^now,
      select: a.id
    )
    |> Repo.all()
    |> Enum.count(fn account_id ->
      Repo.transaction(fn ->
        # Re-read under a lock: an operator may have cancelled or rescheduled
        # the trial since the query above.
        account = Repo.one!(from(a in Account, where: a.id == ^account_id, lock: "FOR UPDATE"))

        with true <- on_trial?(account) and not is_nil(account.runner_trial_ends_at),
             false <- DateTime.after?(account.runner_trial_ends_at, now),
             {:ok, _account} <- cancel(account, account.runner_trial_ends_at) do
          true
        else
          _ -> false
        end
      end) == {:ok, true}
    end)
  end

  @doc """
  Ends `account`'s runner trial, making its runner usage billable.

  Returns `{:ok, account}` having stamped the end, or `{:error, reason}`
  if the account was not on a trial.
  """
  def cancel(%Account{} = account, ended_at \\ DateTime.utc_now()) do
    if on_trial?(account) do
      transition(account, %{runner_trial_ended_at: ended_at, runner_trial_ends_at: nil})
    else
      {:error, :not_on_trial}
    end
  end

  @doc """
  Makes the runner usage of `account`, which is not on a trial, billable
  from now by adding the runner items its subscription lacks, such as a
  subscription that predates runner Prices on an account never put on a
  trial.

  Stamps `runner_trial_ended_at` as `cancel/1` does, because that instant
  is where `Billing.usage_windows/3` splits the day: without it, the day's
  usage from before the items existed would be invoiced too.

  Changes nothing and returns `{:error, :runner_items_present}` when the
  subscription already carries every runner item, or
  `{:error, :no_subscription}` when the account has none.
  """
  def start_billing(%Account{} = account) do
    if on_trial?(account) do
      {:error, :on_trial}
    else
      Repo.transaction(fn ->
        account =
          account
          |> Account.runner_trial_changeset(%{runner_trial_ended_at: DateTime.utc_now()})
          |> Repo.update!()

        case Billing.sync_runner_subscription_items(account) do
          {:ok, :unchanged} -> Repo.rollback(:runner_items_present)
          {:ok, :no_subscription} -> Repo.rollback(:no_subscription)
          {:ok, _subscription} -> account
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end
  end

  # Stripe is reconciled inside the transaction that records the
  # transition, and a failure rolls the row back. Committing first would
  # strand the account in the one state from which it cannot recover: off
  # trial in the database, so `cancel/1` refuses to run again, while the
  # subscription still carries no runner item. The inverse is worse, an
  # account reading as on trial while Stripe still bills it.
  #
  # Rolling back is safe because a failed sync has not changed Stripe,
  # so the caller can simply retry.
  defp transition(%Account{} = account, attrs) do
    result =
      Repo.transaction(fn ->
        with {:ok, account} <- account |> Account.runner_trial_changeset(attrs) |> Repo.update(),
             {:ok, _} <- Billing.sync_runner_subscription_items(account) do
          account
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    case result do
      {:ok, account} -> {:ok, account}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Puts every account that has run a runner job onto a trial, and reports
  how many it started.

  A migration does this once when runner trials ship, but the runner
  Price is wired up later and separately. Any account that gains access
  in between would otherwise miss the trial, so this is re-runnable: run
  it immediately before wiring a Price in an environment.

  Idempotent. It only touches accounts with no trial recorded at all,
  so it can never restart one that was deliberately cancelled.

  Does not reconcile subscriptions, because an account it touches has no
  runner item to remove: it is on trial precisely because nothing has
  made its usage billable yet.
  """
  def backfill_runner_trials do
    ran_a_job = from(s in RunnerSession, select: s.account_id, distinct: true)

    {count, _} =
      Repo.update_all(
        from(a in Account,
          where: is_nil(a.runner_trial_started_at) and is_nil(a.runner_trial_ended_at),
          where: a.id in subquery(ran_a_job)
        ),
        set: [runner_trial_started_at: DateTime.utc_now()]
      )

    count
  end

  @doc """
  Accounts currently on a runner trial.
  """
  def list_accounts_on_trial do
    Repo.all(
      from(a in Account,
        where: not is_nil(a.runner_trial_started_at) and is_nil(a.runner_trial_ended_at)
      )
    )
  end
end
