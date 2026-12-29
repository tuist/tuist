defmodule Tuist.Sandboxes.Workers.BuildRepositorySnapshotWorker do
  @moduledoc """
  Follows one Claude Code repository snapshot build
  (`Tuist.Sandboxes.ClaudeCodeSnapshots.advance/1`) until it is saved or
  fails. Snoozes between checks; snoozing does not use up attempts. A build
  this worker gives up on is cleaned up by
  `Tuist.Sandboxes.DiskSnapshots.delete_expired/0`.

  While a step runs, the job touches its build's `updated_at` every
  `heartbeat_interval/0`. A step whose pod went away (a deploy, an eviction)
  stops beating, and `Tuist.Sandboxes.Workers.RecoverStalledSnapshotBuildsWorker`
  requeues it within minutes instead of Oban's 30-minute Lifeline, while
  every Mac for the repository boots without a snapshot.
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 5,
    unique: [keys: [:disk_snapshot_id], states: [:available, :scheduled], period: :infinity]

  alias Tuist.Repo
  alias Tuist.Sandboxes.ClaudeCodeSnapshots
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.DiskSnapshots

  def heartbeat_interval, do: to_timeout(second: 30)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"disk_snapshot_id" => id}}) do
    case Repo.get(DiskSnapshot, id) do
      %DiskSnapshot{} = build ->
        heartbeat = start_heartbeat(id)

        try do
          ClaudeCodeSnapshots.advance(build)
        after
          send(heartbeat, :stop)
        end

      nil ->
        :ok
    end
  end

  # Unlinked, so a failed beat never fails the step, and monitoring the
  # job's process, so the beats stop with it however it ends.
  defp start_heartbeat(id) do
    parent = self()

    # The heartbeat monitors the job and stops with it.
    # credo:disable-for-lines:3 Credo.Checks.DisallowUnsupervisedProcesses
    {:ok, pid} =
      Task.start(fn ->
        ref = Process.monitor(parent)
        beat(id, ref)
      end)

    pid
  end

  defp beat(id, ref) do
    DiskSnapshots.beat_build(id)

    receive do
      :stop -> :ok
      {:DOWN, ^ref, :process, _, _} -> :ok
    after
      heartbeat_interval() -> beat(id, ref)
    end
  end
end
