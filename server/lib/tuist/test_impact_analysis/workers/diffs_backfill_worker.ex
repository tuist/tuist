defmodule Tuist.TestImpactAnalysis.Workers.DiffsBackfillWorker do
  @moduledoc """
  Copies the diffs only ClickHouse holds into PostgreSQL
  (`Tuist.TestImpactAnalysis.DiffsBackfill`), queued by the PostgreSQL
  migration of the release that moves diffs there: once at once, and again
  15 and 60 minutes later for what servers still on the release before
  wrote to ClickHouse during the rollout.
  """
  # Its own queue, which servers on the release before don't run, so they
  # never claim a job they have no worker for.
  use Oban.Worker, queue: :test_impact_backfill, max_attempts: 20

  alias Tuist.TestImpactAnalysis.DiffsBackfill

  require Logger

  @impl Oban.Worker
  def perform(_job) do
    Logger.info("Impact diffs: copied #{DiffsBackfill.run()} diffs from ClickHouse to PostgreSQL")
    :ok
  end
end
