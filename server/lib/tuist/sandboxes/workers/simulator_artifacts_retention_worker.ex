defmodule Tuist.Sandboxes.Workers.SimulatorArtifactsRetentionWorker do
  @moduledoc """
  Deletes cloud simulator screenshots and recordings past their retention
  (`Tuist.Sandboxes.SimulatorArtifacts.delete_expired/0`). Daily.
  """
  use Oban.Worker, queue: :default, max_attempts: 1

  alias Tuist.Sandboxes.SimulatorArtifacts

  @impl Oban.Worker
  def perform(_job), do: SimulatorArtifacts.delete_expired()
end
