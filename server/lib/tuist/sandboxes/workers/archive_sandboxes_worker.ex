defmodule Tuist.Sandboxes.Workers.ArchiveSandboxesWorker do
  @moduledoc """
  Moves Amp Orbs paused longer than the archive threshold off their nodes
  into object storage, and cleans up
  archives of restored Orbs and uploads or restores whose caller died
  (`Tuist.Sandboxes.Archives.run/0`). A job with `node_names` instead
  archives the least
  recently paused idle Orb on those nodes, whose disk refused a new
  sandbox (`Archives.make_node_room/1`) or exceeded the high-water mark
  (`disk_pressure: true`, rechecked before uploading), or the least recently
  paused sandbox of any source on a node CI is reclaiming (`ci: true`,
  `Archives.move_off_node/1`, rechecked before uploading), and one with a
  `sandbox_id` archives that sandbox, which someone asked for
  (`Archives.request/1`) or whose node refused its resume (`Archives.move_off/1`),
  or drops its jail when it is cached; with `cache: true` too, it uploads the
  sandbox's archive in the background and keeps its jail as a cache (queued on
  `sandbox_archives` at a lower priority by `Archives.run/0`). An
  archive can take minutes, so at
  most one run of each kind waits behind the one executing; the sandbox lock
  and the upload marker keep two runs off the same Orb.
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 1,
    unique: [states: [:available, :scheduled], period: :infinity]

  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Archives
  alias Tuist.Sandboxes.Sandbox

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"sandbox_id" => sandbox_id} = args}) do
    # A sandbox resumed meanwhile is skipped by `archive/2`, a deleted one never loads.
    with %Sandbox{} = sandbox <- Sandboxes.get_sandbox_by_id(sandbox_id) do
      Archives.archive(sandbox, cache: args["cache"] == true)
    end

    :ok
  end

  def perform(%Oban.Job{args: %{"node_names" => node_names} = args}) do
    Archives.archive_oldest_on(node_names, disk_pressure: args["disk_pressure"] == true, ci: args["ci"] == true)
    :ok
  end

  def perform(_job) do
    Archives.run()
    :ok
  end
end
