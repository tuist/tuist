defmodule Tuist.Billing.Workers.SubscriptionUnpaidNotificationWorker do
  @moduledoc """
  Delivers one admin's email saying the account moved to Air because Stripe
  stopped retrying its subscription payment, so a failed delivery retries
  without resending it to the admins who already got theirs.
  """
  use Oban.Worker, queue: :default, max_attempts: 5

  alias Tuist.Billing.PaymentFailedNotifications

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}), do: PaymentFailedNotifications.deliver(args, :unpaid)
end
