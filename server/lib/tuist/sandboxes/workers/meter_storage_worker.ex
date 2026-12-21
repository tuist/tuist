defmodule Tuist.Sandboxes.Workers.MeterStorageWorker do
  @moduledoc """
  Bills the archives of sleeping persistent sandboxes as storage, from each
  one's last reading to now (`Tuist.Sandboxes.meter_storage/0`).
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 1,
    unique: [states: [:available, :scheduled, :executing], period: :infinity]

  alias Tuist.Sandboxes

  @impl Oban.Worker
  def perform(_job) do
    Sandboxes.meter_storage()
    :ok
  end
end
