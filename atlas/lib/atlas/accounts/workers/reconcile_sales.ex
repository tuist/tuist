defmodule Atlas.Accounts.Workers.ReconcileSales do
  @moduledoc "Reconcile new captures immediately and sweep all groups for imports and elapsed deadlines."
  use Oban.Worker,
    queue: :sales,
    max_attempts: 4,
    unique: [period: :infinity, states: [:available, :scheduled, :retryable]]

  alias Atlas.Accounts.Agents.SalesAgent
  alias Atlas.Accounts.SalesReview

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
    for id <- Map.keys(SalesReview.groups()) do
      Oban.insert!(new(%{account_id: id}))
    end

    :ok
  end
end
