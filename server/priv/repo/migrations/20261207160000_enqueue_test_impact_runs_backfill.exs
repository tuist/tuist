defmodule Tuist.Repo.Migrations.EnqueueTestImpactRunsBackfill do
  @moduledoc """
  Queues the copy of the impact runs only ClickHouse holds into PostgreSQL
  (`Tuist.TestImpactAnalysis.Workers.RunsBackfillWorker`, on its own
  `test_impact_backfill` queue), for the release that stops reading them
  from ClickHouse. Only on a server that has projects.
  """
  use Ecto.Migration

  import Ecto.Query

  def up do
    if repo().exists?(from(p in "projects", select: 1)) do
      now = NaiveDateTime.utc_now()

      repo().insert_all("oban_jobs", [
        %{
          state: "available",
          queue: "test_impact_backfill",
          worker: "Tuist.TestImpactAnalysis.Workers.RunsBackfillWorker",
          args: %{},
          max_attempts: 20,
          inserted_at: now,
          scheduled_at: now
        }
      ])
    end
  end

  def down, do: :ok
end
