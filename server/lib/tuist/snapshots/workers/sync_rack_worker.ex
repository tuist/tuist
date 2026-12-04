defmodule Tuist.Snapshots.Workers.SyncRackWorker do
  @moduledoc """
  Copies a processed build's new images and diffs from the rack to the
  account's storage, and warms a default-branch build's images in the rack
  (`Tuist.Snapshots.sync_rack/1`). `ProcessBuildWorker` enqueues it with the
  verdict for an account enrolled in the rack store, so the CLI never waits
  for the copy. Every copy checks the destination first, so a retried job
  only finishes what the last attempt left.

  Shares the processor pods' `:process_snapshots` queue, which reaches the
  rack store in-cluster, below comparisons and thumbnails.
  """
  use Oban.Worker,
    queue: :process_snapshots,
    priority: 2,
    max_attempts: 5,
    unique: [keys: [:build_id], states: [:available, :scheduled, :executing]]

  alias Tuist.Repo
  alias Tuist.Snapshots
  alias Tuist.Snapshots.Build

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id}}) do
    case Repo.get(Build, build_id) do
      %Build{state: "processed"} = build -> Snapshots.sync_rack(build)
      _ -> :ok
    end
  end
end
