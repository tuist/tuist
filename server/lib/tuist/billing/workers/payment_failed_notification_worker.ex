defmodule Tuist.Billing.Workers.PaymentFailedNotificationWorker do
  @moduledoc """
  Delivers one admin's failed-payment email, so a failed delivery retries
  without resending it to the admins who already got theirs.
  """
  use Oban.Worker, queue: :default, max_attempts: 5, unique: [keys: [:invoice_id, :user_id], period: :infinity]

  alias Tuist.Billing.PaymentFailedNotifications

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"invoice_id" => invoice_id} = args}) do
    PaymentFailedNotifications.deliver(args, {:first_failure, invoice_id})
  end
end
