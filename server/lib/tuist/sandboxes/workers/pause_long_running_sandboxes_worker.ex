defmodule Tuist.Sandboxes.Workers.PauseLongRunningSandboxesWorker do
  @moduledoc """
  Pauses Amp Orbs and agent-environment sandboxes that have run too long
  (`Tuist.Sandboxes.pause_long_running/0`): 12 hours idle, 24 hours at all.
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 1,
    unique: [states: [:available, :scheduled, :executing], period: :infinity]

  alias Tuist.Sandboxes

  @impl Oban.Worker
  def perform(_job) do
    Sandboxes.pause_long_running()
    :ok
  end
end
