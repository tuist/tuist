defmodule Tuist.Pulse.Workers.SyncSymptomsWorker do
  @moduledoc """
  Pulls the symptoms evaluator's log into the mirror every minute
  (`Tuist.Pulse.Symptoms.sync/1`) for the account Pulse is configured for. A
  run that fails or overlaps another only delays the mirror: revisions apply
  if newer, and the cursor moves in the same transaction as what it covers.

  A failure right after a completed run is cancelled, not errored, so a single
  evaluator blip (a restart, a slow TokenReview) is not reported; the next run
  retries it a minute later. A failure that follows another failure is
  returned as an error, so an outage is reported from its second minute.
  """
  use Oban.Worker, queue: :pulse_symptoms, max_attempts: 1, unique: [period: 50]

  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Environment
  alias Tuist.Pulse.Symptoms
  alias Tuist.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    with id when is_integer(id) and id > 0 <- Keyword.get(Environment.pulse_config(), :account_id),
         {:ok, account} <- Accounts.get_account_by_id(id) do
      case Symptoms.sync(account) do
        {:ok, _summary} -> :ok
        {:error, :not_configured} -> :ok
        {:error, reason} -> if previous_run_failed?(), do: {:error, reason}, else: {:cancel, reason}
      end
    else
      _ -> :ok
    end
  end

  defp previous_run_failed? do
    state =
      Repo.one(
        from(j in Oban.Job,
          where: j.worker == ^inspect(__MODULE__) and j.state in ["completed", "cancelled", "discarded"],
          order_by: [desc: j.id],
          limit: 1,
          select: j.state
        )
      )

    state in ["cancelled", "discarded"]
  end
end
