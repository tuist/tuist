defmodule Tuist.Repo.Migrations.EnqueueCoverageDeltaMarkersBackfill do
  @moduledoc """
  Queues the copy of where each commit's coverage deltas were written, from
  the ClickHouse targets that marked it before, into `coverage_commits`
  (`Tuist.Tests.Coverage.Workers.DeltaMarkersBackfillWorker`). The job lands
  on the `coverage_delta_markers` queue, which only this release runs, and
  names the worker by string. An instance with no complete commit has no
  deltas to mark.
  """
  use Ecto.Migration

  import Ecto.Query

  def up do
    if repo().exists?(from(c in "coverage_commits", where: c.complete)) do
      now = NaiveDateTime.utc_now()

      repo().insert_all("oban_jobs", [
        %{
          state: "available",
          queue: "coverage_delta_markers",
          worker: "Tuist.Tests.Coverage.Workers.DeltaMarkersBackfillWorker",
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
