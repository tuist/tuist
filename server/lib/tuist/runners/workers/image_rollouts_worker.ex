defmodule Tuist.Runners.Workers.ImageRolloutsWorker do
  @moduledoc """
  Advances the active runner image rollout one tick
  (`Tuist.Runners.ImageRollouts.sync/0`), every minute, as
  `Tuist.Kura.Reconciler` does for Kura rollouts.
  """
  use Oban.Worker, queue: :default, max_attempts: 1, unique: [period: 50, states: [:available, :scheduled, :executing]]

  alias Tuist.Runners.ImageRollouts

  @impl Oban.Worker
  def perform(_job), do: ImageRollouts.sync()
end
