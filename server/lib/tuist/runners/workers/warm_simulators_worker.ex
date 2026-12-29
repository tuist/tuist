defmodule Tuist.Runners.Workers.WarmSimulatorsWorker do
  @moduledoc """
  Refreshes the simulators each macOS runner bundle warms from CI usage
  (`Tuist.Runners.WarmSimulators.sync/0`), daily. A Layer 1 bundle build
  reads them when it runs.
  """
  use Oban.Worker, queue: :default, max_attempts: 3, unique: [period: 3_600]

  alias Tuist.Runners.WarmSimulators

  @impl Oban.Worker
  def perform(_job), do: WarmSimulators.sync()
end
