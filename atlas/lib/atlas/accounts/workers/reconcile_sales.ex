defmodule Atlas.Accounts.Workers.ReconcileSales do
  @moduledoc "Reconcile new captures immediately and sweep all groups for imports and elapsed deadlines."
  use Oban.Worker,
    queue: :sales,
    max_attempts: 4,
    unique: [period: :infinity, states: [:available, :scheduled, :retryable]]

  import Ecto.Query

  alias Atlas.Accounts.Agents.SalesAgent
  alias Atlas.Accounts.SalesReview
  alias Atlas.Accounts.SalesReviewCheckpoint
  alias Atlas.Repo

  @impl true
  def perform(%Oban.Job{args: %{"account_id" => id}} = job) do
    case SalesReview.reconcile(id, &SalesAgent.extract/1, job.attempt >= job.max_attempts) do
      :ok -> :ok
      {:error, :llm_not_configured} -> {:cancel, :llm_not_configured}
      {:error, :evidence_changed} -> {:snooze, 5}
      {:error, _} -> {:error, :sales_review_failed}
    end
  end

  def perform(%Oban.Job{}) do
    Repo.delete_all(from c in SalesReviewCheckpoint, where: c.saved_at < ago(24, "hour"))

    for id <- Map.keys(SalesReview.groups()) do
      Oban.insert!(new(%{account_id: id}))
    end

    :ok
  end
end
