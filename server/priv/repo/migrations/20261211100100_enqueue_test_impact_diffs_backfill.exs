defmodule Tuist.Repo.Migrations.EnqueueTestImpactDiffsBackfill do
  @moduledoc """
  Queues the copy of ClickHouse's diffs into PostgreSQL
  (`Tuist.TestImpactAnalysis.Workers.DiffsBackfillWorker`, on its own
  `test_impact_backfill` queue, which servers on the previous release don't
  run): once now, and again 15 and 60 minutes later for the diffs servers
  still on the previous release write to ClickHouse during the rollout.
  Only on a server that has projects.
  """
  use Ecto.Migration

  import Ecto.Query

  def up do
    if repo().exists?(from(p in "projects", select: 1)) do
      now = NaiveDateTime.utc_now()

      repo().insert_all(
        "oban_jobs",
        for minutes <- [0, 15, 60] do
          %{
            state: if(minutes == 0, do: "available", else: "scheduled"),
            queue: "test_impact_backfill",
            worker: "Tuist.TestImpactAnalysis.Workers.DiffsBackfillWorker",
            args: %{},
            max_attempts: 20,
            inserted_at: now,
            scheduled_at: NaiveDateTime.add(now, minutes * 60, :second)
          }
        end
      )
    end
  end

  def down, do: :ok
end
