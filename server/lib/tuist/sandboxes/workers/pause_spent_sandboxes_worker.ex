defmodule Tuist.Sandboxes.Workers.PauseSpentSandboxesWorker do
  @moduledoc "Pauses running sandboxes when their free compute is spent."
  use Oban.Worker,
    queue: :default,
    max_attempts: 1,
    unique: [states: [:available, :scheduled, :executing], period: :infinity]

  @impl Oban.Worker
  def perform(_job) do
    Tuist.Sandboxes.pause_spent_sandboxes()
    :ok
  end
end
