defmodule Tuist.Sandboxes.Workers.KeepRestoreImagesWorker do
  @moduledoc """
  Tells the connected macOS hosts which images to keep cached for archive
  restores (`Tuist.Sandboxes.Archives.keep_restore_images/0`).
  """
  use Oban.Worker, queue: :default, max_attempts: 1, unique: [period: 300]

  alias Tuist.Sandboxes.Archives

  @impl Oban.Worker
  def perform(_job), do: Archives.keep_restore_images()
end
