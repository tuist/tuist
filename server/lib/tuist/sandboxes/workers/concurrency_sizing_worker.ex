defmodule Tuist.Sandboxes.Workers.ConcurrencySizingWorker do
  @moduledoc """
  Grows opted-in paid accounts' sandbox limits from recent refusals (every
  five minutes) and from recurring daily peaks (hourly), through
  `Tuist.Sandboxes.ConcurrencySizing`.
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [fields: [:worker, :args], period: :infinity, states: :incomplete]

  alias Tuist.Sandboxes.ConcurrencySizing

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"mode" => "daily"}}), do: ConcurrencySizing.sweep(:daily)
  def perform(%Oban.Job{}), do: ConcurrencySizing.sweep(:refused)
end
