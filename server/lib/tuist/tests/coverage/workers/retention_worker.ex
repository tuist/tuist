defmodule Tuist.Tests.Coverage.Workers.RetentionWorker do
  @moduledoc """
  The daily PostgreSQL retention of coverage and of the Git history it is
  measured against (the ClickHouse tables expire by time-to-live): drops the
  commits' coverage past its retention (`Tuist.Tests.Coverage.Commits.prune/1`)
  and the runs' coverage ledger past the run totals'
  (`Tuist.Tests.Coverage.prune_reports/1`),
  the impact runs and their diffs past theirs (`Tuist.TestImpactAnalysis.Storage.prune/1`,
  `prune_diffs/1`),
  the records of ClickHouse inserts no write waits for (`Tuist.ClickHouse.Inserts.prune/0`)
  and each repository's commits past its history window
  (`Tuist.GitHistory.prune/2`). It then deletes the Git file changes that
  expired and the staged uploads past their retention
  (`Tuist.GitHistory.FileChanges.delete_expired/0`), compacts the rest
  (`Tuist.GitHistory.FileChanges.compact/0`) and queues the
  file-change writes that were lost
  (`Tuist.GitHistory.FileChanges.enqueue_unwritten/0`).

  The window is a project setting while the graph belongs to a repository,
  which any project of the repository's account can report runs against. A
  repository therefore keeps the widest window among its account's projects,
  or the default one when the account has none, so no project loses history
  its settings keep.
  """
  use Oban.Worker, queue: :storage_retention, max_attempts: 1

  import Ecto.Query

  alias Tuist.ClickHouse.Inserts
  alias Tuist.GitHistory
  alias Tuist.GitHistory.FileChanges
  alias Tuist.GitHistory.Repository
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.Storage
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.Coverage.Receipts

  require Logger

  @impl Oban.Worker
  def perform(_job) do
    coverage_commits = Commits.prune()
    coverage_reports = Coverage.prune_reports()
    impact_runs = Storage.prune()
    impact_diffs = Storage.prune_diffs()
    Inserts.prune()
    Receipts.prune()
    default_window = GitHistory.settings(nil).window_days

    git_commits =
      default_window
      |> repository_windows()
      |> Enum.reduce(0, fn {repository_id, window_days}, total ->
        {:ok, count} = GitHistory.prune(repository_id, window_days)
        total + count
      end)

    Logger.info(
      "Coverage retention dropped #{coverage_commits} coverage commits, #{coverage_reports} coverage reports, #{impact_runs} impact runs, #{impact_diffs} impact diffs and #{git_commits} Git commits"
    )

    file_changes = FileChanges.delete_expired()
    # After the pruning: a ref's floor follows its lowest commit the graph keeps.
    compacted = FileChanges.compact()

    Logger.info("Coverage retention deleted #{file_changes} expired Git file changes and compacted away #{compacted}")

    # After the pruning, which may drop the detached refs some commits sat on.
    FileChanges.enqueue_unwritten()
    :ok
  end

  defp repository_windows(default_window) do
    Repo.all(
      from(r in Repository,
        left_join: p in Project,
        on: p.account_id == r.account_id,
        group_by: r.id,
        select: {r.id, coalesce(max(coalesce(p.git_history_window_days, ^default_window)), ^default_window)}
      )
    )
  end
end
