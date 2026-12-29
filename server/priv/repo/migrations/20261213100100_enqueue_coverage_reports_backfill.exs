defmodule Tuist.Repo.Migrations.EnqueueCoverageReportsBackfill do
  @moduledoc """
  Queues the copy of the run totals published before the `coverage_reports`
  ledger (`Tuist.Tests.Coverage.Workers.ReportsBackfillWorker`), so readers
  find every run's coverage there. The job lands on the
  `coverage_reports_backfill` queue, which only this release runs, and names
  the worker by string. An instance that never folded a commit has no
  coverage to copy.
  """
  use Ecto.Migration

  import Ecto.Query

  def up do
    if repo().exists?(from(c in "coverage_commits")) do
      now = NaiveDateTime.utc_now()

      repo().insert_all("oban_jobs", [
        %{
          state: "available",
          queue: "coverage_reports_backfill",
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
