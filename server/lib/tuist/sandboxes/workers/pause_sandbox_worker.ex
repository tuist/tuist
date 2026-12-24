defmodule Tuist.Sandboxes.Workers.PauseSandboxWorker do
  @moduledoc """
  Pauses a sandbox once its worker has been gone for the grace period.

  Scheduled by `Tuist.Sandboxes.end_residency/1` with the residency
  epoch current at that moment; `Tuist.Sandboxes.pause_idle/2` checks it
  against the row under the sandbox's lock. A new residency bumps the epoch, so a
  job enqueued for an earlier exit finds a mismatch and does nothing;
  the newer exit schedules its own job. Uniqueness is keyed on the
  sandbox so at most one pause is pending per sandbox, with the newest
  exit replacing the args and schedule of a pending one.
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [keys: [:sandbox_id], states: [:available, :scheduled], period: :infinity]

  alias Tuist.Sandboxes

  require Logger

  @disks_loading_snooze_seconds 60
  @busy_snooze_seconds 15
  @node_snooze_seconds 60
  @node_wait_seconds 30 * 60

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"sandbox_id" => sandbox_id, "residency_epoch" => epoch}} = job) do
    case Sandboxes.pause_idle(sandbox_id, residency_epoch: epoch) do
      {:ok, _paused_or_skipped} ->
        :ok

      {:error, :not_found} ->
        :ok

      # The node paused the sandbox, but new work took it while the snapshot
      # ran: a command's shared residency or a turn bumps the epoch without
      # the sandbox's lock, so the pause cannot be recorded. That work owns
      # the sandbox now; its exec adopts the node's pause and resumes
      # (`Tuist.Sandboxes.await_pause/1`), and a retry would only skip.
      {:error, :not_running} ->
        Logger.info("sandboxes: scheduled pause overtaken by new work", sandbox_id: sandbox_id)
        :ok

      # A warm restore streams its disks from the archive for minutes after
      # the guest runs, past the retries, and the node refuses a pause until
      # they are whole. `memory_loaded` schedules the pause again once they
      # are; the snooze still pauses the sandbox if that event is lost, and a
      # newer residency's epoch turns it into a no-op.
      {:error, "sandbox disks are still loading from its archive" <> _id} ->
        Logger.info("sandboxes: scheduled pause waits for a restore's disks", sandbox_id: sandbox_id)
        {:snooze, @disks_loading_snooze_seconds}

      # The node refuses to pause while an exec is in flight. An exec takes no
      # residency, and its caller can give up before the node does (an Amp
      # Orb's bootstrap timing out ends the turn and pauses at once on a shared
      # node while the node still runs the exec), so retrying soon pauses it.
      # Failing instead spent the job's three attempts and could leave the
      # sandbox running with nothing left to pause it. A macOS host also
      # refuses while a port forward or `-R` listener is open, which keeps the
      # sandbox awake for as long as it is: a forward's close schedules the
      # pause again, but not when its web pod died first (a deploy). On Linux
      # an open terminal or port connection (an `ssh -L` forward, an exposed
      # port's client) holds the sandbox the same way, and its close reaches
      # no one, so this retry is what pauses the sandbox after it: a longer
      # backoff would bill the idle time in between.
      {:error, "sandbox has a worker or exec running" <> _id} ->
        Logger.info("sandboxes: scheduled pause waits for an exec or connection to end", sandbox_id: sandbox_id)
        {:snooze, @busy_snooze_seconds}

      {:error, "sandbox has active work"} ->
        Logger.info("sandboxes: scheduled pause waits for guest work to end", sandbox_id: sandbox_id)
        {:snooze, @busy_snooze_seconds}

      {:error, :not_connected} ->
        wait_for_node(job, sandbox_id)

      {:error, reason} ->
        retry_or_fail(sandbox_id, reason)
    end
  end

  # No daemon holds the node's connection: a daemon Pod being replaced (a
  # deploy, a restart) is away for a minute or more, longer than the three
  # attempts' backoff. On 2026-12-11 a deploy replaced xnmp9's daemon during a
  # restore's pause, and the job spent its attempts within two minutes while
  # the row stayed `running`. The node's next report, or this job once it is
  # back, settles the row. A node away for longer is an outage worth failing
  # the job for.
  defp wait_for_node(%Oban.Job{inserted_at: inserted_at}, sandbox_id) do
    if DateTime.diff(DateTime.utc_now(), inserted_at, :second) < @node_wait_seconds do
      Logger.info("sandboxes: scheduled pause waits for its node to reconnect", sandbox_id: sandbox_id)
      {:snooze, @node_snooze_seconds}
    else
      retry_or_fail(sandbox_id, :not_connected)
    end
  end

  # A server rollout closes every node socket while pauses are in flight, and
  # the node finishes a pause without its caller. The next attempt pauses once
  # the node reconnects, or finds the pause done; a node that stays away
  # answers `:not_connected` (`wait_for_node/2`).
  defp retry_or_fail(sandbox_id, :node_disconnected) do
    Logger.info("sandboxes: scheduled pause lost its node connection", sandbox_id: sandbox_id)
    {:snooze, @busy_snooze_seconds}
  end

  defp retry_or_fail(sandbox_id, reason) do
    # The node already paused it, as when an earlier attempt's answer was
    # lost; its next report records the pause.
    if is_binary(reason) and Sandboxes.interrupted_by_pause?(reason) do
      Logger.info("sandboxes: scheduled pause found the node paused it", sandbox_id: sandbox_id)
      :ok
    else
      Logger.warning("sandboxes: scheduled pause failed", sandbox_id: sandbox_id, reason: inspect(reason))
      {:error, reason}
    end
  end
end
