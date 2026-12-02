defmodule Tuist.Snapshots.Workers.EvictRackWorker do
  @moduledoc """
  Daily, deletes the rack's snapshot objects no current baseline uses once
  the account's storage holds them (`Tuist.Snapshots.evict_rack/1`). It also
  copies out what a failed `SyncRackWorker` left behind before deleting it.
  """
  use Oban.Worker, queue: :process_snapshots, priority: 3, max_attempts: 3

  alias Tuist.Snapshots

  @impl Oban.Worker
  def perform(_job) do
    Snapshots.evict_rack()
    :ok
  end
end
