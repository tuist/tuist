defmodule Tuist.Billing.PaymentFailedNotifications do
  @moduledoc """
  Queues the emails telling an account's admins that a subscription payment
  failed, and that the account lost its plan once Stripe stopped retrying.
  """

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserNotifier
  alias Tuist.Authorization.Access
  alias Tuist.Billing
  alias Tuist.Billing.AirUsageNotifications
  alias Tuist.Billing.Workers.PaymentFailedNotificationWorker
  alias Tuist.Billing.Workers.SubscriptionUnpaidNotificationWorker

  @doc """
  Queues one email per admin for the first failed charge of an automatically
  charged subscription invoice.

  Stripe reports every retry as its own failure. The email is about the
  failure rather than each attempt, so later attempts, and a redelivery of
  the same one, queue nothing new.
  """
  def enqueue(
        %{attempt_count: 1, collection_method: "charge_automatically", billing_reason: "subscription" <> _} = invoice
      ) do
    with {:ok, account} <- Accounts.get_account_from_customer_id(invoice.customer) do
      enqueue_admins(account, PaymentFailedNotificationWorker, %{invoice_id: invoice.id})
    end

    :ok
  end

  def enqueue(_invoice), do: :ok

  @doc """
  Queues one email per admin telling them the account lost its plan: Stripe
  stopped retrying the payment and marked the subscription `unpaid`.
  """
  def enqueue_subscription_unpaid(%Account{} = account) do
    enqueue_admins(account, SubscriptionUnpaidNotificationWorker, %{})
  end

  defp enqueue_admins(account, worker, args) do
    account
    |> AirUsageNotifications.recipients()
    |> Enum.uniq_by(& &1.id)
    |> Enum.each(fn user ->
      args |> Map.merge(%{account_id: account.id, user_id: user.id}) |> worker.new() |> Oban.insert!()
    end)
  end

  # Stripe leaves an unpaid invoice open after retries stop. At that point
  # only the plan-loss notice is still accurate, not the first-charge email.
  def deliver(%{"account_id" => account_id, "user_id" => user_id}, notice) do
    with {:ok, account} <- Accounts.get_account_by_id(account_id),
         %User{active: true} = user <- Accounts.get_user_by_id(user_id),
         true <- Access.manage_billing?(Access.for(user, account)) do
      case delivery_state(notice, Billing.payment_failed?(account)) do
        :obsolete -> :ok
        :retry -> {:error, :invoice_lookup_failed}
        :retrying_payment -> with {:ok, _} <- UserNotifier.deliver_payment_failed_notification(user, account), do: :ok
        :unpaid -> with {:ok, _} <- UserNotifier.deliver_subscription_unpaid_notification(user, account), do: :ok
      end
    else
      _ -> :ok
    end
  end

  defp delivery_state(:unpaid, true), do: :unpaid

  defp delivery_state({:first_failure, invoice_id}, false) do
    case Stripe.Invoice.retrieve(invoice_id) do
      {:ok, %{status: "open"}} -> :retrying_payment
      {:ok, _} -> :obsolete
      {:error, _} -> :retry
    end
  end

  defp delivery_state(_, _), do: :obsolete
end
