defmodule Tuist.Sandboxes.Workers.RetentionWorker do
  @moduledoc """
  Deletes sandboxes that have been paused, or errored, for longer than
  the retention window. Either holds its memory image, rootfs and
  workspace on the node's disk, and its reservation against the node's
  disk budget, indefinitely otherwise; a session that comes back after
  its sandbox is gone gets a fresh one with the repository staged again.
  Linux Amp Orbs are excluded: Amp owns their lifecycle, they retain their
  disks until an explicit delete (or deletion of the owning account), and
  the archive tier moves paused ones off their nodes. macOS Orbs have no
  archive tier and share the Mac hosts' disks with CI, so they are deleted
  after seven days paused or errored. Amp's contract allows it: the thread's
  next message spawns a fresh Orb and Amp sets the repository up again.
  Persistent sandboxes are kept while paused or archived, however long,
  unless their creator set a retention (`retention_days`), after which many
  days asleep they are deleted: the archive tier moves them off their
  nodes, and their archive is billed as storage
  (`Tuist.Sandboxes.meter_storage/0`).
  """
  use Oban.Worker, queue: :default, max_attempts: 1

  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AmpFreeAllowances

  require Logger

  # Longer than most of a month, so a free account refused a resume once its
  # monthly minutes are spent (`Tuist.Runners.Allowance`) usually still finds
  # its files when they reset.
  @retention_days 30
  @macos_orb_retention_days 7

  def retention_days, do: @retention_days

  @impl Oban.Worker
  def perform(_job) do
    now = DateTime.utc_now()
    AmpFreeAllowances.prune()

    Enum.each(
      Sandboxes.list_sandboxes_idle_before(DateTime.add(now, -@retention_days, :day)) ++
        Sandboxes.list_sandboxes_idle_before(DateTime.add(now, -@macos_orb_retention_days, :day), :macos) ++
        Sandboxes.list_persistent_past_retention(now),
      fn sandbox ->
        case Sandboxes.delete(sandbox) do
          {:ok, _deleted} ->
            Logger.info("sandboxes: deleted a sandbox idle past retention",
              sandbox_id: sandbox.id,
              node: sandbox.node_name,
              state: sandbox.state,
              paused_at: sandbox.paused_at
            )

          {:error, reason} ->
            Logger.warning("sandboxes: failed to delete a sandbox idle past retention",
              sandbox_id: sandbox.id,
              node: sandbox.node_name,
              reason: inspect(reason)
            )
        end
      end
    )

    :ok
  end
end
