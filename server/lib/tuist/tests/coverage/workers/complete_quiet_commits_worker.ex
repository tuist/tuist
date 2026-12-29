defmodule Tuist.Tests.Coverage.Workers.CompleteQuietCommitsWorker do
  @moduledoc """
  Completes the commits whose pipeline never signalled their coverage finished,
  once no run reported for two hours
  (`Tuist.Tests.Coverage.Commits.complete_quiet/1`). Each run takes a bounded
  batch, so a backlog is worked off over several.
  """
  use Oban.Worker,
    queue: :coverage_completions,
    max_attempts: 1,
    unique: [states: [:available, :scheduled, :executing], period: 3_600]

  alias Tuist.Tests.Coverage.Commits

  require Logger

  @impl Oban.Worker
  def perform(_job) do
    count = Commits.complete_quiet()
    if count > 0, do: Logger.info("Completed the coverage of #{count} commits no run reported to for two hours")
    :ok
  end
end
