defmodule Tuist.Sandboxes.Workers.ReapSimulatorsWorker do
  @moduledoc """
  Deletes idle cloud simulators and the Macs they leave empty
  (`Tuist.Sandboxes.Simulators.reap/0`), then refills the warm Android pool
  (`Tuist.Sandboxes.Simulators.refill_warm/0`).
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 1,
    unique: [states: [:available, :scheduled, :executing], period: :infinity]

  alias Tuist.Sandboxes.Simulators

  @impl Oban.Worker
  def perform(_job) do
    Simulators.reap()
    Simulators.refill_warm()
  end
end
