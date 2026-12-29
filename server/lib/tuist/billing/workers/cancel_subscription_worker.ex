defmodule Tuist.Billing.Workers.CancelSubscriptionWorker do
  @moduledoc """
  Stops the Stripe subscription of a deleted account from renewing. Enqueued in
  the deletion transaction (`Tuist.Billing.cancellation_jobs/1`), since the
  local row that names the subscription goes with the account.
  """
  use Oban.Worker, queue: :default, max_attempts: 20

  alias Tuist.Billing

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"subscription_id" => subscription_id}}) do
    Billing.stop_renewal(subscription_id)
  end
end
