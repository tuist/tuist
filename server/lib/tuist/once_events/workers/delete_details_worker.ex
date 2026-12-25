defmodule Tuist.OnceEvents.Workers.DeleteDetailsWorker do
  @moduledoc """
  Enqueued in the deletion transaction. Cascading through once_runs waits for
  in-flight writes before the job becomes visible, including rows
  that never passed replica confirmation.
  """
  use Oban.Worker, queue: :storage_retention

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.IngestRepo
  alias Tuist.Projects.Project
  alias Tuist.Repo

  def for_account(account_id) do
    # Block new project foreign-key checks until the account cascade commits.
    Repo.one!(from a in Account, where: a.id == ^account_id, select: a.id, lock: "FOR UPDATE")
    ids = Repo.all(from p in Project, where: p.account_id == ^account_id, select: p.id, lock: "FOR UPDATE")
    new(%{"project_ids" => ids})
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_ids" => ids}}) do
    for chunk <- Enum.chunk_every(ids, 5_000), table <- ~w(once_actions once_cache_events once_system_samples) do
      IngestRepo.query!(
        "ALTER TABLE #{table} DELETE WHERE project_id IN ({ids:Array(Int64)}) SETTINGS mutations_sync = 2",
        %{ids: chunk}
      )
    end

    :ok
  end
end
