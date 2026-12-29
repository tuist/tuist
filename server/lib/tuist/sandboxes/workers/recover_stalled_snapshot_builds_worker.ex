defmodule Tuist.Sandboxes.Workers.RecoverStalledSnapshotBuildsWorker do
  @moduledoc """
  Every minute, requeues repository snapshot builds whose step stopped
  beating while Oban still records it as executing
  (`Tuist.Sandboxes.DiskSnapshots.recover_stalled_builds/1`).
  """
  use Oban.Worker, queue: :default, max_attempts: 1

  alias Tuist.Sandboxes.DiskSnapshots

  @impl Oban.Worker
  def perform(_job) do
    DiskSnapshots.recover_stalled_builds()
    :ok
  end
end
