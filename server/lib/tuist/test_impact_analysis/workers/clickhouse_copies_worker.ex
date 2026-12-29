defmodule Tuist.TestImpactAnalysis.Workers.ClickHouseCopiesWorker do
  @moduledoc """
  Copies the impact runs, decisions and selection diffs only ClickHouse
  still holds into PostgreSQL (`Tuist.TestImpactAnalysis.ClickHouseCopies`),
  for a server upgraded straight past the releases that moved them. The
  PostgreSQL migration of the release that brought it back queues three
  passes: now, and 15 and 60 minutes later for what servers on the release
  before the move write to ClickHouse during the rollout. The last pass
  drops the tables once every row is copied.
  """
  # Its own queue, which servers on earlier releases don't run, so they
  # never claim a job they have no worker for.
  use Oban.Worker, queue: :test_impact_copies, max_attempts: 20

  alias Tuist.TestImpactAnalysis.ClickHouseCopies

  require Logger

  @last_pass 3

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    %{runs: runs, diffs: diffs} = ClickHouseCopies.copy()

    if runs + diffs > 0,
      do: Logger.info("Impact runs: copied #{runs} runs and #{diffs} diffs from ClickHouse to PostgreSQL")

    if Map.get(args, "pass", @last_pass) >= @last_pass do
      for table <- ClickHouseCopies.drop_copied(), do: Logger.info("Impact runs: dropped ClickHouse's #{table}")
    end

    :ok
  end
end
