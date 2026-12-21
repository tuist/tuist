defmodule Tuist.Repo.Migrations.EnqueueCoverageLedgerRunsBackfill do
  @moduledoc """
  Queues `Tuist.Tests.Coverage.Workers.ReportsBackfillWorker` on its
  `coverage_ledger_runs` queue, which only this release runs: it copies what
  ClickHouse's `coverage_runs` still holds into the `coverage_reports` ledger,
  and fills the ledger rows' run fields from `test_runs`. It leaves
  `coverage_runs` in place, unread, for a server rolled back to the release
  before. An instance that never folded a commit has nothing to copy; its
  `coverage_runs`, if any, stays empty and unread.
  """
  use Ecto.Migration

  import Ecto.Query

  def up do
    if repo().exists?(from(c in "coverage_commits")) do
      now = NaiveDateTime.utc_now()

      repo().insert_all("oban_jobs", [
        %{
          state: "available",
          queue: "coverage_ledger_runs",
          worker: "Tuist.Tests.Coverage.Workers.ReportsBackfillWorker",
          args: %{pass: 1},
          max_attempts: 20,
          inserted_at: now,
          scheduled_at: now
        }
      ])
    end
  end

  def down, do: :ok
end
