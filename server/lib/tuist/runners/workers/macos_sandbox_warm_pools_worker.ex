defmodule Tuist.Runners.Workers.MacosSandboxWarmPoolsWorker do
  @moduledoc """
  Keeps the warm macOS sandbox pools of repositories in use
  (`Tuist.Runners.MacosSandboxWarmPools.sync/0`), every minute.
  """
  use Oban.Worker, queue: :default, max_attempts: 1, unique: [period: 50, states: [:available, :scheduled, :executing]]

  alias Tuist.Runners.MacosSandboxWarmPools

  @impl Oban.Worker
  def perform(_job), do: MacosSandboxWarmPools.sync()
end
