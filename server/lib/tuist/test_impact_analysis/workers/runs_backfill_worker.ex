defmodule Tuist.TestImpactAnalysis.Workers.RunsBackfillWorker do
  @moduledoc """
  Copies the impact runs only ClickHouse holds into PostgreSQL
  (`Tuist.TestImpactAnalysis.RunsBackfill`), queued once by the PostgreSQL
  migration of the release that stops reading them from ClickHouse. Servers
  on the release before it already write every new run to PostgreSQL, so
  one pass copies them all.
  """
  # Its own queue, which servers on the release before it don't run, so
  # they never claim a job they have no worker for.
  use Oban.Worker, queue: :test_impact_backfill, max_attempts: 20

  alias Tuist.TestImpactAnalysis.RunsBackfill

  require Logger

  @impl Oban.Worker
  def perform(_job) do
    Logger.info("Impact runs: copied #{RunsBackfill.run()} runs from ClickHouse to PostgreSQL")
    :ok
  end
end
