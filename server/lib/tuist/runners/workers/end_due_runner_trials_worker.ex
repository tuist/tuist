defmodule Tuist.Runners.Workers.EndDueRunnerTrialsWorker do
  @moduledoc """
  Ends runner trials whose scheduled end has passed. See
  `Tuist.Runners.Trials.end_due/1`.
  """
  use Oban.Worker, queue: :default, max_attempts: 3, unique: [period: 300]

  alias Tuist.Runners.Trials

  @impl Oban.Worker
  def perform(_job) do
    Trials.end_due()
    :ok
  end
end
