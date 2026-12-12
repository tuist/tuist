defmodule Tuist.Runners.Workers.DeleteRemoteBuildSourceWorker do
  @moduledoc """
  Deletes a remote build's uploaded working-tree patch, customer source,
  from the account's storage (`Tuist.Runners.RemoteBuilds`).

  Deleting a patch that is already gone is a no-op, so the completion, project
  deletion and retention jobs for one patch can all run. An account deleted in
  the meantime has no storage to resolve; its deletion purges the patches.
  The upload reservation's job (`unless_used`) leaves a patch a build applies
  to that build's own jobs.
  """
  use Oban.Worker, queue: :default, max_attempts: 5

  alias Tuist.Accounts
  alias Tuist.Runners.RemoteBuilds
  alias Tuist.Storage

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"account_id" => account_id, "source_id" => source_id} = args}) do
    with false <- args["unless_used"] == true and RemoteBuilds.source_used?(source_id),
         {:ok, account} <- Accounts.get_account_by_id(account_id) do
      Storage.delete_object(RemoteBuilds.source_key(account_id, source_id), account)
    else
      _ -> :ok
    end
  end
end
