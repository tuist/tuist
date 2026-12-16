defmodule Tuist.Snapshots.Workers.StoreThumbnailsWorker do
  @moduledoc """
  Renders the library thumbnails of a processed default-branch build
  (`Tuist.Snapshots.store_thumbnails/1`). `ProcessBuildWorker` enqueues it
  with the verdict, so a first baseline of thousands of images no longer
  keeps the CLI waiting while every image is decoded and downscaled.

  Shares the processor pods' `:process_snapshots` queue, since decoding
  full-resolution images is the same heavy work, at a lower priority so
  waiting comparisons start first. Thumbnails are content-addressed, so a
  retried or repeated job only rewrites the same objects.
  """
  use Oban.Worker,
    queue: :process_snapshots,
    priority: 1,
    max_attempts: 3,
    unique: [keys: [:build_id], states: [:available, :scheduled, :executing]]

  alias Tuist.Repo
  alias Tuist.Snapshots
  alias Tuist.Snapshots.Build

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id}}) do
    case Repo.get(Build, build_id) do
      %Build{state: "processed"} = build -> Snapshots.store_thumbnails(build)
      _ -> :ok
    end

    :ok
  end
end
