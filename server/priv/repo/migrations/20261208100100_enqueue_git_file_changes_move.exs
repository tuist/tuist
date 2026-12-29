defmodule Tuist.Repo.Migrations.EnqueueGitFileChangesMove do
  @moduledoc """
  Queues the move of every repository's file changes from ClickHouse to
  PostgreSQL (`Tuist.GitHistory.Workers.FileChangesBackfillWorker`, on its
  own `git_history_backfill` queue). Scheduled a quarter of an hour out, so
  the servers of the release before, which still write ClickHouse's
  `git_file_changes` for every repository, have stopped by then. Only on a
  server that has Git repositories.
  """
  use Ecto.Migration

  import Ecto.Query

  def up do
    if repo().exists?(from(r in "git_repositories", select: 1)) do
      now = NaiveDateTime.utc_now()

      repo().insert_all("oban_jobs", [
        %{
          state: "scheduled",
          queue: "git_history_backfill",
          worker: "Tuist.GitHistory.Workers.FileChangesBackfillWorker",
          args: %{},
          max_attempts: 10,
          inserted_at: now,
          scheduled_at: NaiveDateTime.add(now, 15, :minute)
        }
      ])
    end
  end

  def down, do: :ok
end
