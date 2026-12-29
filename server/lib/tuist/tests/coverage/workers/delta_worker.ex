defmodule Tuist.Tests.Coverage.Workers.DeltaWorker do
  @moduledoc """
  Writes a complete commit's coverage file deltas and targets
  (`Tuist.Tests.Coverage.Deltas.write/3`), queued when its coverage is
  published complete, when a refold changes it, when its place on the
  first-parent tree moves, and when the rows below it change.

  One pending job per commit: a request while one waits is folded into it.
  A request while one runs gets a job of its own, since what the running
  one read may predate it; uniqueness never reaches executing jobs, which is
  how `CommitWorker` once lost reports. A project's writes take turns through
  the project's lease (`Deltas.with_project_lock/3`): a write that finds it
  held snoozes rather than wait holding a connection. They run on a queue
  of their own so a burst for one
  project (a rebuild of its refs) holds none of the `:default` queue's slots.
  A write whose chain still has a write pending below it comes back after
  that one, and one whose inserts the ClickHouse replicas didn't confirm in
  time comes back to compute them again.
  """
  use Oban.Worker,
    queue: :coverage_deltas,
    max_attempts: 5,
    unique: [keys: [:project_id, :git_commit_sha], states: [:available, :scheduled], period: :infinity]

  alias Tuist.Oban.Run
  alias Tuist.Projects
  alias Tuist.Tests.Coverage.Deltas

  require Logger

  @delay_seconds 10
  @unavailable_runs 3
  @busy_snooze_seconds 5
  @unconfirmed_runs 20
  @unconfirmed_snooze_seconds 30

  def enqueue(project_id, sha) do
    %{project_id: project_id, git_commit_sha: sha}
    |> new(schedule_in: @delay_seconds)
    |> Oban.insert()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_id" => project_id, "git_commit_sha" => sha}} = job) do
    case Projects.get_project_by_id(project_id) do
      nil ->
        :ok

      project ->
        project_id
        |> Deltas.with_project_lock(fn -> Deltas.write(project, sha) end)
        |> handle(project_id, sha, Run.number(job))
    end
  end

  # `run` counts this job's runs, snoozes included (`Tuist.Oban.Run`).
  defp handle(outcome, project_id, sha, run) do
    case outcome do
      # Another write of the project holds its lease; this one comes
      # back rather than wait holding a connection.
      :busy ->
        {:snooze, @busy_snooze_seconds}

      # Another write below goes first; this one comes back after it.
      :deferred ->
        enqueue(project_id, sha)
        :ok

      # The runs' rows may not have reached this replica yet, or a run
      # landed after the published fold, whose refold queues the commit
      # again. Past a few tries they are gone.
      :unavailable when run < @unavailable_runs ->
        {:snooze, 30}

      :unavailable ->
        Logger.info("Coverage deltas of #{sha} not written: its runs' rows do not add up to its totals")
        :ok

      # The replicas didn't confirm a write in time; nothing marks it, so
      # readers keep reading the runs' rows. It's computed again later,
      # for about ten minutes, as long as `TotalsWorker` waits for one.
      :unconfirmed when run < @unconfirmed_runs ->
        {:snooze, @unconfirmed_snooze_seconds}

      :unconfirmed ->
        Logger.warning("Coverage deltas of #{sha} not written: the ClickHouse replicas didn't confirm them")
        :ok

      _written ->
        :ok
    end
  end
end
