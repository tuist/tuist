defmodule Tuist.GitHistory.Workers.FileChangesBackfillWorker do
  @moduledoc """
  Moves repositories' file changes from ClickHouse to PostgreSQL
  (`Tuist.GitHistory.FileChanges.backfill/1`). Queued once, without a
  repository, by the PostgreSQL migration of the release that adds the
  PostgreSQL tables: that job queues one per repository still in
  ClickHouse, so each repository is copied, and retried, on its own.
  """
  # Its own queue, which servers on the release before it don't run, so
  # they never claim a job they have no worker for.
  use Oban.Worker,
    queue: :git_history_backfill,
    max_attempts: 10,
    unique: [keys: [:repository_id], states: [:available, :scheduled, :executing, :retryable], period: :infinity]

  import Ecto.Query

  alias Tuist.GitHistory.FileChanges
  alias Tuist.GitHistory.Repository
  alias Tuist.Repo

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"repository_id" => repository_id}}) do
    case FileChanges.backfill(repository_id) do
      :moved -> :ok
      copied -> Logger.info("Git file changes: moved #{copied} rows of repository #{repository_id} to PostgreSQL")
    end

    :ok
  end

  def perform(%Oban.Job{}) do
    from(r in Repository, where: is_nil(r.file_changes_store), order_by: r.id, select: r.id)
    |> Repo.all()
    |> Enum.each(&(%{repository_id: &1} |> new() |> Oban.insert!()))

    :ok
  end
end
