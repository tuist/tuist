defmodule Tuist.Repo.Migrations.EnqueueTestImpactClickHouseCopies do
  @moduledoc """
  Queues the copy of the impact runs, decisions and selection diffs a server
  upgraded straight past the releases that moved them still holds only in
  ClickHouse (`Tuist.TestImpactAnalysis.Workers.ClickHouseCopiesWorker`, on
  its own `test_impact_copies` queue): now, and 15 and 60 minutes later for
  what servers on the release before the move write meanwhile. A server
  whose tables are already gone runs three passes that find nothing.

  It also removes the copy jobs an earlier release queued for workers that
  no longer exist (`RunsBackfillWorker`, `DiffsBackfillWorker`), which would
  otherwise fail until they run out of attempts. Only on a server that has
  projects.
  """
  use Ecto.Migration

  import Ecto.Query

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    DELETE FROM oban_jobs
    WHERE worker IN ('Tuist.TestImpactAnalysis.Workers.RunsBackfillWorker',
                     'Tuist.TestImpactAnalysis.Workers.DiffsBackfillWorker')
      AND state IN ('available', 'scheduled', 'retryable')
    """)

    flush()

    if repo().exists?(from(p in "projects", select: 1)) do
      now = NaiveDateTime.utc_now()

      repo().insert_all(
        "oban_jobs",
        for {minutes, pass} <- [{0, 1}, {15, 2}, {60, 3}] do
          %{
            state: if(minutes == 0, do: "available", else: "scheduled"),
            queue: "test_impact_copies",
            worker: "Tuist.TestImpactAnalysis.Workers.ClickHouseCopiesWorker",
            args: %{pass: pass},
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
