defmodule Tuist.Accounts.Workers.DeleteAccountRunArtifactsWorker do
  @moduledoc """
  Deletes the run artifacts a deleted account left in the instance's bucket.
  Their keys start with the account's handle, which is free again once the
  account is gone, so its next owner could otherwise download them by run ID.

  The next owner's artifacts share the prefix and may arrive while this job
  runs or retries, so it only deletes objects written before the deletion.
  A bucket the account brought itself is left alone: no later account reads it.

  Keys keep the case the handle had when they were written, and a reservation
  records one spelling per handle. A spelling lost to a later rename is left to
  the run-artifact retention sweep, like uploads that complete after the deletion.
  """
  # Its own queue: servers on the release before it never claim a job they have
  # no worker for, and the daily sweeps in `storage_retention` can't hold it up.
  use Oban.Worker, queue: :account_run_artifacts

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Storage.RunArtifactRetention

  require Logger

  @doc """
  One job for each handle the account held. Call it in the deletion transaction
  with the account's row locked, while its handles are still reserved.
  """
  def new_cleanups(%Account{id: account_id, name: name}) do
    reserved = Repo.all(from(r in "account_handle_reservations", where: r.account_id == ^account_id, select: r.name))
    # Whole seconds, like the coarsest object timestamps.
    deleted_at = DateTime.utc_now(:second)

    [name | reserved]
    |> Enum.flat_map(&[&1, String.downcase(&1)])
    |> Enum.uniq()
    |> Enum.map(&new(%{account_id: account_id, handle: &1, deleted_at: deleted_at}))
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"handle" => handle, "deleted_at" => deleted_at} = args} = job) do
    {:ok, deleted_at, _offset} = DateTime.from_iso8601(deleted_at)

    case RunArtifactRetention.delete_written_before(handle, deleted_at, continuation_token: args["continuation_token"]) do
      {:ok, nil} ->
        :ok

      {:ok, continuation_token} ->
        {:ok, _job} = Oban.update_job(job, %{args: Map.put(args, "continuation_token", continuation_token)})
        {:snooze, 0}

      # Snoozing keeps the attempts through an outage. Starting over is safe and
      # recovers from a store that no longer accepts the continuation token.
      {:error, reason} ->
        Logger.warning("failed to delete run artifacts of deleted account #{args["account_id"]}: #{inspect(reason)}")
        {:ok, _job} = Oban.update_job(job, %{args: Map.delete(args, "continuation_token")})
        {:snooze, 300}

      :ok ->
        :ok
    end
  end
end
