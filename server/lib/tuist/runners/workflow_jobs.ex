defmodule Tuist.Runners.WorkflowJobs do
  @moduledoc """
  Postgres lifecycle store for workflow_jobs — one `runner_workflow_jobs`
  row per `workflow_job_id`, mutated in place through guarded
  compare-and-set transitions.

      queued → claimed → running → completed | cancelled
                  ↑          ↓
                  └── claim release / recovery

  Every transition is an `UPDATE … WHERE status = <expected>` (or an
  upsert whose `ON CONFLICT DO UPDATE` carries the guard), so webhook
  redeliveries and claim races cannot regress a row: a late `queued`
  cannot resurrect a terminal job, a stale `claimed → running` cannot
  overwrite a re-queued one. A transition whose guard doesn't match is
  a `:noop`, not an error — a miss means another path already won (a
  completion raced a claim, a release raced a completion) and the row
  is already where it should be.

  Callers and their transitions:

    * `Tuist.Runners.Jobs.enqueue/1` (webhook `queued`/`waiting`, under
      the per-job ordering lock) → `upsert_queued/1`
    * `Tuist.Runners.Claims.attempt/5` (same transaction as the claim
      insert) → `transition_claimed/3`
    * `Tuist.Runners.Claims.mark_running/3` → `transition_running/3`
    * `Tuist.Runners.Claims.record_execution/3` (webhook `in_progress`,
      same transaction as the claim detach) → `transition_executing/3`,
      `take_over_executing/4` and `hand_over/3`
    * `Tuist.Runners.Claims.release/2` and `release_pod_missing/2`
      (same transaction as the claim delete) → `requeue_by_handle/2`
    * `Tuist.Runners.Workers.UnstartedExecutionsWorker` (backstop sweep)
      → `start_executing_queued/1`
    * `Tuist.Runners.Buildkite` reservation expiry → `requeue/1`
    * `Tuist.Runners.Jobs` completion choke point (webhook `completed`
      plus the recovery workers' force-completes) → `record_completed/3`

  Each applied transition also inserts a
  `Tuist.Runners.WorkflowJobTransitionEvent` row in the same
  transaction, carrying the ClickHouse `runner_jobs` insert shape for
  the batch flusher to replay.
  """

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Runners.Claim
  alias Tuist.Runners.Concurrency
  alias Tuist.Runners.JobCompletion
  alias Tuist.Runners.JobReports
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.Profile
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.Telemetry
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Runners.WorkflowJobTransitionEvent

  require Logger

  @terminal_statuses ~w(completed cancelled)
  @live_statuses ~w(queued claimed running)

  @doc """
  Terminal completion timestamps for `workflow_job_ids`, as
  `%{workflow_job_id => completed_at}`.

  A job appears only when its status is terminal **and** `completed_at`
  is set. Both matter to the caller,
  `Tuist.Runners.Workers.PodReconciliationWorker`: `completed_at` is when
  the runner's work actually finished, which is the honest close for a
  session whose Pod-stopped report was lost, and the status check stops a
  stale completion from closing a session belonging to a live re-claim —
  a retry inserts a new `runner_sessions` row per claim while this table
  is keyed on `workflow_job_id` alone.

  `cancelled` counts. It is a first-class status here where ClickHouse
  models it as `completed` with a `cancelled` conclusion, and a cancelled
  workflow tears its Pod down abruptly — exactly the shape that loses the
  pod-stopped report — so excluding it would push that whole class back
  to the billing clamp.
  """
  def terminal_completions([]), do: %{}

  def terminal_completions(workflow_job_ids) when is_list(workflow_job_ids) do
    from(j in WorkflowJob,
      where:
        j.workflow_job_id in ^workflow_job_ids and j.status in ^@terminal_statuses and
          not is_nil(j.completed_at),
      select: {j.workflow_job_id, j.completed_at}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  The jobs among `workflow_job_ids` whose lane reports its own finish
  from inside the VM (`Tuist.Runners.JobReports.reported_providers/0`).
  Their completion is the job's word rather than proof the VM stopped.
  """
  def reported_lane_ids([]), do: MapSet.new()

  def reported_lane_ids(workflow_job_ids) when is_list(workflow_job_ids) do
    from(j in WorkflowJob,
      where: j.workflow_job_id in ^workflow_job_ids and j.provider in ^JobReports.reported_providers(),
      select: j.workflow_job_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  Inserts a `queued` row for the workflow_job when none exists.
  `ON CONFLICT DO NOTHING` on the primary key plus the
  `runner_job_completions` guard make redeliveries safe: an existing
  row — whatever its status — is left alone, and a job whose
  completion is already recorded is never resurrected (mirroring
  `Tuist.Runners.Jobs.enqueue_if_missing/1`).
  """
  def upsert_queued(attrs) when is_map(attrs) do
    workflow_job_id = Map.fetch!(attrs, :workflow_job_id)

    if completion_recorded?(workflow_job_id) do
      :ok
    else
      now = DateTime.utc_now()

      insert_queued_rows([queued_row(attrs, now)])
    end
  end

  @doc """
  Inserts `queued` rows for a whole batch in a fixed number of round
  trips rather than one set per job.

  A poll can reserve up to a hundred jobs at once, and the per-job path
  costs an advisory lock, two existence queries, a transaction and two
  inserts each. This collapses that to one completion lookup, one insert
  and one transition-event insert for the batch.

  It drops the per-job advisory lock the single path takes. That lock
  stops a `completed` delivery from being overtaken by a late `queued`
  one, which is a GitHub redelivery shape: a Buildkite job reaches a
  completion only after it was dispatched, which needs the lifecycle row
  this function writes, so a completion cannot race the first insert.
  The completion lookup below still refuses anything already settled,
  and `on_conflict: :nothing` still refuses anything already present.
  """
  def enqueue_many_if_missing([]), do: :ok

  def enqueue_many_if_missing(attrs_list) when is_list(attrs_list) do
    now = DateTime.utc_now()
    settled = completed_ids(Enum.map(attrs_list, &Map.fetch!(&1, :workflow_job_id)))

    attrs_list
    |> Enum.reject(&MapSet.member?(settled, Map.fetch!(&1, :workflow_job_id)))
    |> Enum.map(&queued_row(&1, now))
    |> insert_queued_rows()
  end

  defp queued_row(attrs, now) do
    attrs
    |> base_row()
    |> Map.merge(%{
      status: "queued",
      enqueued_at: Map.get(attrs, :enqueued_at) || now,
      inserted_at: DateTime.truncate(now, :second),
      updated_at: DateTime.truncate(now, :second)
    })
  end

  defp insert_queued_rows([]), do: :ok

  defp insert_queued_rows(rows) do
    {:ok, _} =
      Repo.transaction(fn ->
        {_count, inserted} = Repo.insert_all(WorkflowJob, rows, on_conflict: :nothing, returning: true)

        emit_transition_events(inserted)
      end)

    :ok
  end

  defp completed_ids([]), do: MapSet.new()

  defp completed_ids(workflow_job_ids) do
    JobCompletion
    |> where([completion], completion.workflow_job_id in ^workflow_job_ids)
    |> select([completion], completion.workflow_job_id)
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  CAS `queued → claimed`. Runs inside `Tuist.Runners.Claims.attempt/5`'s
  transaction so claim insert and lifecycle transition commit or roll
  back together. Returns `:ok` when applied, `:noop` when the row is
  missing or not `queued` (a completion raced the claim, or the row
  predates this table).
  """
  def transition_claimed(workflow_job_id, pod_name, %DateTime{} = claimed_at, site \\ nil)
      when is_integer(workflow_job_id) and is_binary(pod_name) do
    case transition(workflow_job_id, ["queued"], "claimed", pod_name: pod_name, site: site, claimed_at: claimed_at) do
      {:applied, _row} -> :ok
      :noop -> :noop
    end
  end

  @doc """
  CAS `claimed → running`, stamping the mint-chosen `runner_name`.

  `claimed_at` binds the transition to the caller's own claim
  generation. Without it a late mint, from a Pod whose claim was
  reaped and whose job another Pod has since re-claimed, would stamp
  the losing runner's name on the winner's row — and since
  `record_execution/3` resolves rows by `runner_name`, the next
  `in_progress` webhook would attribute the execution to the wrong
  job.
  """
  def transition_running(workflow_job_id, runner_name, %DateTime{} = claimed_at)
      when is_integer(workflow_job_id) and is_binary(runner_name) do
    case transition(workflow_job_id, ["claimed"], "running", [runner_name: runner_name, started_at: DateTime.utc_now()],
           claimed_at: claimed_at
         ) do
      {:applied, _row} -> :ok
      :noop -> :noop
    end
  end

  @doc """
  CAS `queued → running` for a job the `in_progress` webhook proves is
  executing on a runner it never claimed — the other half of the runner
  shuffle.

  GitHub binds a JIT runner to a label set, not to a job, so it
  routinely places job B on the Pod we minted for job A.
  `Tuist.Runners.Claims.record_execution/3` already hands A back to the
  queue; this moves B, whose own row nothing else touches.
  `transition_running/3` cannot: it CASes the Pod's own
  `claimed → running` under the `claimed_at` handle, and B was never
  claimed by this Pod. Left alone B reads `queued` until its
  `completed` webhook flips it terminal — for its entire runtime the
  dashboard says Queued, and the queue depth and age gauges (and the
  autoscaler reading them) count a job that is already burning CPU.

  Guarded on `queued` alone, so it cannot resurrect a terminal row or
  overwrite a generation another Pod holds: a row already `claimed` or
  `running` belongs to whichever claim moved it there, and stamping
  this Pod over it would misattribute the next execution.

  The Pod's identity rides along. `pod_name` is what
  `list_running_for_pod/1` reads, so B is recoverable when the Pod it
  is actually on goes away, and `claimed_at` gives the row a release
  handle of its own — a `running` row without one crashes the recovery
  sweeps, and a distinct handle is what stops a stale claim naming B
  from re-queueing it mid-flight (see
  `Tuist.Runners.Claims.release/2`). Both are the execution's own
  moment rather than the minting claim's: B waited in the queue until
  GitHub placed it here, not until the Pod that took it was reserved.

  `guards: [account_id: id]` confines the move to that account's row. The
  executed job's id comes from a webhook body, which a GitHub Enterprise
  Server sender writes itself, so it may name another account's job.
  """
  def transition_executing(workflow_job_id, runner_name, pod_name, site \\ nil, guards \\ [])
      when is_integer(workflow_job_id) and is_binary(runner_name) and runner_name != "" and is_binary(pod_name) and
             pod_name != "" do
    now = DateTime.utc_now()

    workflow_job_id
    |> transition(
      ["queued"],
      "running",
      [
        runner_name: runner_name,
        pod_name: pod_name,
        site: site,
        claimed_at: now,
        started_at: now,
        executed_workflow_job_id: workflow_job_id
      ],
      guards
    )
    |> finish_executing()
  end

  defp finish_executing({:applied, row}) do
    Tuist.PubSub.broadcast(%{status: "running"}, Jobs.topic(row.account_id), :runner_jobs_status_changed)
    :ok
  end

  defp finish_executing(:noop), do: :noop

  @doc """
  `transition_executing/3` for a row a stale claim holds: CAS
  `claimed | running → running` onto the executing Pod, guarded on the
  stale claim's `claimed_at`.

  Dispatch can hand out a job GitHub already started elsewhere until the
  `in_progress` webhook proving it arrives. Moving the row off the stale
  claim's handle keeps that claim's later detach from re-queueing a job
  that is running, and the handle guard confines the takeover to the
  claim the caller found naming the job.
  """
  def take_over_executing(
        workflow_job_id,
        runner_name,
        pod_name,
        %DateTime{} = stale_claimed_at,
        site \\ nil,
        guards \\ []
      )
      when is_integer(workflow_job_id) and is_binary(runner_name) and runner_name != "" and is_binary(pod_name) and
             pod_name != "" do
    now = DateTime.utc_now()

    workflow_job_id
    |> transition(
      ["claimed", "running"],
      "running",
      [
        runner_name: runner_name,
        pod_name: pod_name,
        site: site,
        claimed_at: now,
        started_at: now,
        executed_workflow_job_id: workflow_job_id
      ],
      Keyword.put(guards, :claimed_at, stale_claimed_at)
    )
    |> finish_executing()
  end

  @doc """
  Moves a displaced job's row from the claim it was minted under to
  `claim`, whose minted runner is idle and now reserved for it. CAS
  `claimed | running → running` guarded on the minting claim's
  `claimed_at`, stamping `claim`'s Pod, runner and handle so the next
  `in_progress` webhook resolves the row to the runner that runs it.
  `started_at` restarts too: the orphan sweep reads it as the moment the
  row's runner was promised the job, and asks GitHub after five minutes.
  Returns `:ok` when applied, `:noop` when the row moved on.
  """
  def hand_over(workflow_job_id, %DateTime{} = from_claimed_at, %Claim{
        pod_name: pod_name,
        site: site,
        runner_name: runner_name,
        claimed_at: claimed_at
      })
      when is_integer(workflow_job_id) do
    case transition(
           workflow_job_id,
           ["claimed", "running"],
           "running",
           [
             pod_name: pod_name,
             site: site,
             runner_name: runner_name,
             claimed_at: claimed_at,
             started_at: DateTime.utc_now(),
             executed_workflow_job_id: nil
           ],
           claimed_at: from_claimed_at
         ) do
      {:applied, _row} -> :ok
      :noop -> :noop
    end
  end

  @doc """
  Batch `queued → running` for every row a live claim already records as
  the job its runner is executing, up to `limit`, oldest arrival first.
  Returns the rows it started.

  The backstop arm of `transition_executing/3`, for rows the webhook
  path left behind. `Tuist.Runners.Claims.record_execution/3` starts the
  executed job in the transaction that moves the claim, but that CAS can
  miss — the row was `claimed` by another Pod at the time, or the
  `queued` webhook had not arrived yet and there was no row to move —
  and rows stranded before that transition existed have nothing coming
  at all.

  The claim is the whole evidence. `executed_workflow_job_id` is written
  only from a delivery where GitHub named this runner running that job,
  scoped to the account, and the claim is deleted on completion, so a
  live one still naming the job proves the job is still running. The
  row's own `runner_name` is *not* required to agree: it is stamped by a
  separate write that a re-queue clears and that never ran at all when
  the row arrived after the execution did, so requiring it would exclude
  exactly the rows this sweep is for.

  One statement rather than one transaction per row: the values come
  from the claim, so Postgres joins to it and copies them across, and
  the outbox events for the whole batch insert together. The guards are
  re-applied in the write, so a row that moved between the candidate
  read and the update is left alone.
  """
  def start_executing_queued(limit) when is_integer(limit) and limit > 0 do
    now = DateTime.utc_now()

    {:ok, started} =
      Repo.transaction(fn ->
        case Repo.all(executing_queued_candidates(limit)) do
          [] ->
            []

          workflow_job_ids ->
            {_count, rows} = Repo.update_all(start_executing_query(workflow_job_ids, now), [])
            rows = rows || []

            emit_transition_events(rows)
            broadcast_running(rows)

            rows
        end
      end)

    started
  end

  # Bounded and ordered here because `update_all` takes neither.
  defp executing_queued_candidates(limit) do
    from(c in Claim,
      join: j in WorkflowJob,
      on: j.workflow_job_id == c.executed_workflow_job_id and j.account_id == c.account_id,
      where: c.lifecycle_state == "running" and c.runner_name != "" and j.status == "queued",
      order_by: [asc: j.enqueued_at, asc: j.workflow_job_id],
      limit: ^limit,
      select: j.workflow_job_id
    )
  end

  defp start_executing_query(workflow_job_ids, %DateTime{} = now) do
    from(j in WorkflowJob,
      join: c in Claim,
      on: c.executed_workflow_job_id == j.workflow_job_id and c.account_id == j.account_id,
      where:
        j.workflow_job_id in ^workflow_job_ids and j.status == "queued" and c.lifecycle_state == "running" and
          c.runner_name != "",
      select: j,
      update: [
        set: [
          status: "running",
          runner_name: c.runner_name,
          pod_name: c.pod_name,
          site: c.site,
          executed_workflow_job_id: j.workflow_job_id,
          claimed_at: ^now,
          started_at: ^now,
          updated_at: ^DateTime.truncate(now, :second)
        ]
      ]
    )
  end

  defp broadcast_running(rows) do
    rows
    |> Enum.map(& &1.account_id)
    |> Enum.uniq()
    |> Enum.each(&Tuist.PubSub.broadcast(%{status: "running"}, Jobs.topic(&1), :runner_jobs_status_changed))
  end

  @doc """
  CAS `claimed | running → queued` — the claim-release transition.
  Clears the claim/runner binding so the row is a clean dispatch
  candidate again. Terminal rows never match the guard, so a release
  racing a completion leaves the completed state alone.

  An applied requeue emits the requeued telemetry event and the
  account's lifecycle broadcast — this is the only place the
  transition happens (`Tuist.Runners.Claims.release/2` and
  `release_pod_missing/2` both funnel here inside their claim-delete
  transactions).
  """
  def requeue(workflow_job_id, reason \\ "unspecified") when is_integer(workflow_job_id) do
    workflow_job_id
    |> transition(["claimed", "running"], "queued", requeue_fields())
    |> finish_requeue(reason)
  end

  @doc """
  Like `requeue/1`, but guarded on the `claimed_at` handle as well as
  the status — the lifecycle-row half of `Tuist.Runners.Claims.release/2`,
  for callers whose claim is already gone.

  `Claims.release_by_pod_name/1` deletes a stopped Pod's claim without
  re-queueing the row, because whether the job should run again is
  GitHub's call (it may be executing on a sibling runner).
  `OrphanedRunnersWorker` makes that call and lands here to finish the
  release: the row still carries the stopped Pod's `claimed_at` only
  if nothing else has touched it since, so a job that was re-claimed
  (newer handle) or completed (terminal status) misses the guard and
  is left alone. Returns `:ok` when applied, `:noop` otherwise.
  """
  def requeue_by_handle(workflow_job_id, %DateTime{} = claimed_at, reason \\ "unspecified")
      when is_integer(workflow_job_id) do
    workflow_job_id
    |> transition(["claimed", "running"], "queued", requeue_fields(), claimed_at: claimed_at)
    |> finish_requeue(reason)
  end

  defp requeue_fields do
    [
      conclusion: nil,
      pod_name: nil,
      site: nil,
      runner_name: nil,
      claimed_at: nil,
      started_at: nil,
      completed_at: nil,
      executed_workflow_job_id: nil
    ]
  end

  # `reason` names the path that handed the job back, so the requeue counter
  # and this log line say where requeues come from (2026-12-11: about 230 in
  # 45 minutes, only 30 of them logged anywhere).
  defp finish_requeue({:applied, row}, reason) do
    Logger.info("runners: re-queued job",
      workflow_job_id: row.workflow_job_id,
      fleet: row.fleet_name,
      reason: reason
    )

    :telemetry.execute(Telemetry.event_name_job_requeued(), %{count: 1}, %{fleet: row.fleet_name, reason: reason})
    Tuist.PubSub.broadcast(%{status: "queued"}, Jobs.topic(row.account_id), :runner_jobs_status_changed)
    :ok
  end

  defp finish_requeue(:noop, _reason), do: :noop

  @doc """
  The terminal status a conclusion maps to: `"cancelled"` for a
  cancelled conclusion, `"completed"` for everything else.
  """
  def terminal_status("cancelled"), do: "cancelled"
  def terminal_status(_conclusion), do: "completed"

  @doc """
  Whether a lifecycle row exists for `workflow_job_id`, whatever its
  status. The webhook enqueue path checks it under the per-job
  ordering lock so a late `queued`/`waiting` redelivery is a no-op
  instead of re-emitting enqueue telemetry.
  """
  def exists?(workflow_job_id) when is_integer(workflow_job_id) do
    Repo.exists?(from(j in WorkflowJob, where: j.workflow_job_id == ^workflow_job_id))
  end

  @doc """
  `account_id`'s lifecycle row for `workflow_job_id`, or `nil` when the
  account has no such row.
  """
  def get_for_account(account_id, workflow_job_id) when is_integer(account_id) and is_integer(workflow_job_id) do
    Repo.one(from(j in WorkflowJob, where: j.workflow_job_id == ^workflow_job_id and j.account_id == ^account_id))
  end

  @doc """
  The ClickHouse `runner_jobs` row the outbox replays for `row`'s
  current state, versioned at the row's own `updated_at`.
  """
  def replica_row(%WorkflowJob{} = row), do: ch_row(row, row.updated_at)

  @doc """
  Brings ClickHouse `runner_jobs` rows (`%Tuist.Runners.Job{}`) of jobs
  that predate this table into it, so every job has a lifecycle row:

    * A job with no row gets one in its terminal state. No outbox event
      is emitted, since ClickHouse already holds the job. Jobs ClickHouse
      has not seen finish and jobs of deleted accounts are skipped.
    * A row whose `log_archived_at` is `NULL` takes the ClickHouse
      marker, which archives stamped before the column existed carry
      only there. Skipped while the job has unflushed outbox events,
      since ClickHouse is behind for it then.

  Returns how many rows were inserted and markers copied.
  """
  def backfill_from_replica(jobs) when is_list(jobs) do
    ids = Enum.map(jobs, & &1.workflow_job_id)

    tracked =
      from(j in WorkflowJob, where: j.workflow_job_id in ^ids, select: {j.workflow_job_id, j.log_archived_at})
      |> Repo.all()
      |> Map.new()

    {untracked, tracked_jobs} = Enum.split_with(jobs, &(not Map.has_key?(tracked, &1.workflow_job_id)))

    %{
      inserted: insert_untracked(untracked),
      archive_markers: copy_archive_markers(tracked_jobs, tracked)
    }
  end

  defp insert_untracked(jobs) do
    account_ids =
      from(a in Account, where: a.id in ^Enum.map(jobs, & &1.account_id), select: a.id)
      |> Repo.all()
      |> MapSet.new()

    rows =
      jobs
      |> Enum.filter(&(&1.status == "completed" and MapSet.member?(account_ids, &1.account_id)))
      |> Enum.map(&lifecycle_row/1)

    {inserted, _} = Repo.insert_all(WorkflowJob, rows, on_conflict: :nothing, conflict_target: :workflow_job_id)
    inserted
  end

  defp copy_archive_markers(jobs, tracked) do
    pending =
      from(e in WorkflowJobTransitionEvent,
        where: e.workflow_job_id in ^Enum.map(jobs, & &1.workflow_job_id),
        distinct: true,
        select: e.workflow_job_id
      )
      |> Repo.all()
      |> MapSet.new()

    jobs
    |> Enum.filter(fn job ->
      not is_nil(job.log_archived_at) and is_nil(Map.fetch!(tracked, job.workflow_job_id)) and
        not MapSet.member?(pending, job.workflow_job_id)
    end)
    |> Enum.reduce(0, fn job, copied ->
      {count, _} =
        Repo.update_all(
          from(j in WorkflowJob, where: j.workflow_job_id == ^job.workflow_job_id and is_nil(j.log_archived_at)),
          set: [log_archived_at: job.log_archived_at]
        )

      copied + count
    end)
  end

  defp lifecycle_row(job) do
    %{
      workflow_job_id: job.workflow_job_id,
      account_id: job.account_id,
      fleet_name: job.fleet_name,
      status: terminal_status(job.conclusion),
      conclusion: blank_to_nil(job.conclusion),
      platform: job.platform,
      vcpus: job.vcpus,
      memory_gb: job.memory_gb,
      repository: job.repository,
      workflow_run_id: job.workflow_run_id,
      workflow_name: job.workflow_name,
      run_attempt: job.run_attempt,
      job_name: job.job_name,
      head_branch: job.head_branch,
      head_sha: job.head_sha,
      requested_dispatch_label: job.requested_dispatch_label,
      enqueued_at: job.enqueued_at,
      github_created_at: job.github_created_at,
      claimed_at: job.claimed_at,
      started_at: job.started_at,
      completed_at: job.completed_at,
      pod_name: blank_to_nil(job.pod_name),
      runner_name: blank_to_nil(job.runner_name),
      executor_claimed_at: job.executor_claimed_at,
      log_archived_at: job.log_archived_at,
      inserted_at: DateTime.truncate(job.enqueued_at, :second),
      updated_at: DateTime.truncate(job.updated_at, :second)
    }
  end

  @doc """
  Terminal upsert for the completion choke point. Existing rows CAS
  from any non-terminal status; a missing row (completed delivered
  before queued, or the job predates this table) is inserted terminal
  so late `queued` redeliveries hit the `ON CONFLICT DO NOTHING`
  guard in `upsert_queued/1`. Already-terminal rows are left alone,
  so redeliveries cannot flip `completed ↔ cancelled` or re-emit
  outbox events.

  A `"cancelled"` conclusion maps to status `"cancelled"`; everything
  else lands as `"completed"` with the conclusion recorded alongside.
  """
  def record_completed(attrs, conclusion, %DateTime{} = completed_at) when is_map(attrs) and is_binary(conclusion) do
    now = DateTime.utc_now()
    truncated_now = DateTime.truncate(now, :second)
    status = terminal_status(conclusion)

    row =
      attrs
      |> base_row()
      |> Map.merge(%{
        status: status,
        conclusion: conclusion,
        enqueued_at: Map.get(attrs, :enqueued_at) || completed_at,
        claimed_at: Map.get(attrs, :claimed_at),
        started_at: Map.get(attrs, :started_at),
        pod_name: blank_to_nil(Map.get(attrs, :pod_name)),
        runner_name: blank_to_nil(Map.get(attrs, :runner_name)),
        completed_at: completed_at,
        inserted_at: truncated_now,
        updated_at: truncated_now
      })

    on_conflict =
      from(j in WorkflowJob,
        where: j.status not in ^@terminal_statuses,
        update: [
          set: [status: ^status, conclusion: ^conclusion, completed_at: ^completed_at, updated_at: ^truncated_now]
        ]
      )

    {:ok, _} =
      Repo.transaction(fn ->
        {count, rows} =
          Repo.insert_all(WorkflowJob, [row],
            on_conflict: on_conflict,
            conflict_target: [:workflow_job_id],
            returning: true
          )

        case {count, rows} do
          {1, [applied]} -> emit_transition_events([applied])
          {0, _} -> :ok
        end
      end)

    :ok
  end

  @doc """
  Records the runner→job binding learned from the
  `workflow_job.in_progress` webhook: stamps `runner_name` on the
  executed job's own row, and `executed_workflow_job_id` on the
  row(s) whose claim minted that runner (matched by `runner_name`,
  mirroring `Tuist.Runners.Claims.record_execution/3`). Not a status
  transition. Scoped to the webhook's account, and idempotent under
  redelivery.

  It also stamps `executor_claimed_at`, the claim time of that runner's
  session, on the executed job's row, and emits the outbox event that
  carries it to ClickHouse when the value changes. Queue time is measured
  to it: `claimed_at` moves with the job as the runner shuffle hands it
  between claims, so it reports when a job last changed hands rather than
  when a runner was there for it.
  """
  def record_execution(runner_name, executed_workflow_job_id, account_id)
      when is_binary(runner_name) and runner_name != "" and is_integer(executed_workflow_job_id) and
             is_integer(account_id) do
    Repo.update_all(
      from(j in WorkflowJob, where: j.workflow_job_id == ^executed_workflow_job_id and j.account_id == ^account_id),
      set: [runner_name: runner_name]
    )

    record_executor_claimed_at(runner_name, executed_workflow_job_id, account_id)

    # Restricted to live rows: a runner name is unique per account only
    # by 32 bits of randomness, and a terminal row has nothing left to
    # attribute, so bounding the update keeps a collision from rewriting
    # finished history.
    Repo.update_all(
      from(j in WorkflowJob,
        where: j.runner_name == ^runner_name and j.account_id == ^account_id and j.status in ^@live_statuses
      ),
      set: [executed_workflow_job_id: executed_workflow_job_id]
    )

    :ok
  end

  def record_execution(_runner_name, _executed_workflow_job_id, _account_id), do: :ok

  # A session opens with its claim's timestamp and outlives the claim, so it
  # still answers for a runner whose claim was released before GitHub named
  # it. A runner name is unique per account only probabilistically, so the
  # newest session carrying it is the one that can be running a job now.
  defp record_executor_claimed_at(runner_name, executed_workflow_job_id, account_id) do
    executor_claimed_at =
      Repo.one(
        from(s in RunnerSession,
          where: s.runner_name == ^runner_name and s.account_id == ^account_id,
          order_by: [desc: s.started_at],
          limit: 1,
          select: s.started_at
        )
      )

    if executor_claimed_at do
      job =
        from(j in WorkflowJob,
          where: j.workflow_job_id == ^executed_workflow_job_id and j.account_id == ^account_id
        )

      {:ok, first_stamped} =
        Repo.transaction(fn ->
          first_stamped =
            stamp_executor_claimed_at(from(j in job, where: is_nil(j.executor_claimed_at)), executor_claimed_at)

          restamped =
            stamp_executor_claimed_at(
              from(j in job,
                where: not is_nil(j.executor_claimed_at) and j.executor_claimed_at != ^executor_claimed_at
              ),
              executor_claimed_at
            )

          :ok = emit_transition_events(first_stamped ++ restamped)
          first_stamped
        end)

      Enum.each(first_stamped, &emit_executed/1)
    end

    :ok
  end

  defp stamp_executor_claimed_at(query, executor_claimed_at) do
    {_count, rows} =
      Repo.update_all(from(j in query, select: j),
        set: [executor_claimed_at: executor_claimed_at, updated_at: DateTime.truncate(DateTime.utc_now(), :second)]
      )

    rows
  end

  # Observes each job's queue time once, when GitHub first names the runner
  # it ran on. `limit_held` sets apart the jobs that waited for their own
  # account's concurrency limit at any point from enqueue to 15 s before
  # the claim, about one runner boot earlier, when a runner would have had
  # to start for it.
  defp emit_executed(%WorkflowJob{enqueued_at: %DateTime{} = enqueued_at, executor_claimed_at: claimed_at} = row) do
    boot_before_claim = DateTime.add(claimed_at, -15, :second)

    limit_held =
      case row.platform do
        platform when platform in ["linux", "macos"] ->
          Concurrency.limit_held?(
            row.account_id,
            String.to_existing_atom(platform),
            %{vcpus: row.vcpus, memory_gb: row.memory_gb},
            Enum.min([enqueued_at, boot_before_claim], DateTime),
            Enum.max([enqueued_at, boot_before_claim], DateTime)
          )

        _ ->
          false
      end

    :telemetry.execute(
      Telemetry.event_name_job_executed(),
      %{queue_time_ms: max(DateTime.diff(claimed_at, enqueued_at, :millisecond), 0)},
      %{fleet: row.fleet_name || "", platform: row.platform, limit_held: to_string(limit_held)}
    )
  end

  defp emit_executed(_row), do: :ok

  @doc """
  Postgres twin of `Tuist.Runners.Jobs.pick_queued_top_k/5`, returning
  the same candidate map shape in the same deterministic
  `(enqueued_at ASC, workflow_job_id ASC)` order. `enqueued_floor`
  mirrors the ClickHouse read's lookback bound so a flag flip cannot
  resurface jobs the CH path had already aged out of view. `fleet_names` may
  be one pool or several (`Catalog.claimable_fleet_names/1`), with the claiming
  pool first. Only profile-routed jobs may fall back to another pool.
  """
  def pick_queued_top_k(
        fleet_names,
        ineligible_account_ids,
        excluded_repositories,
        excluded_workflow_job_ids,
        k,
        %DateTime{} = enqueued_floor,
        opts \\ []
      )
      when (is_binary(fleet_names) or is_list(fleet_names)) and is_integer(k) and k > 0 do
    fleet_names = List.wrap(fleet_names)
    own_fleet = List.first(fleet_names)
    profile_labels = Profile.prefix() <> "%"

    from(j in WorkflowJob,
      where: j.fleet_name in ^fleet_names and j.status == "queued" and j.enqueued_at > ^enqueued_floor,
      # Explicit pool labels (including candidate image probes) must not run
      # on a different image just because the line has an idle runner.
      where: j.fleet_name == ^own_fleet or like(j.requested_dispatch_label, ^profile_labels),
      where: ^not_held(),
      order_by: [asc: j.enqueued_at, asc: j.workflow_job_id],
      limit: ^k,
      select: %{
        workflow_job_id: j.workflow_job_id,
        provider: j.provider,
        account_id: j.account_id,
        fleet_name: j.fleet_name,
        platform: j.platform,
        vcpus: j.vcpus,
        memory_gb: j.memory_gb,
        repository: j.repository,
        workflow_run_id: j.workflow_run_id,
        workflow_name: j.workflow_name,
        run_attempt: j.run_attempt,
        job_name: j.job_name,
        head_branch: j.head_branch,
        head_sha: j.head_sha,
        enqueued_at: j.enqueued_at,
        inserted_at: j.inserted_at,
        requested_dispatch_label: j.requested_dispatch_label,
        runner_image: j.runner_image
      }
    )
    |> exclude_accounts(ineligible_account_ids)
    |> exclude_repositories(excluded_repositories)
    |> exclude_workflow_jobs(excluded_workflow_job_ids)
    |> only_runner_image(Keyword.get(opts, :runner_image, :any))
    |> Repo.all()
    |> case do
      [] -> {:error, :empty}
      candidates -> {:ok, candidates}
    end
  end

  # A runner Pod of an `-images` pool runs one image, so it takes only jobs
  # of that image. One whose image could not be read takes nothing.
  defp only_runner_image(query, :any), do: query
  defp only_runner_image(query, image) when is_binary(image), do: where(query, [j], j.runner_image == ^image)
  defp only_runner_image(query, nil), do: where(query, false)

  @doc """
  The dispatchable `queued` jobs of `fleet_name` as `{account_id,
  runner_image}`, oldest first and at most `limit`, for an `-images` pool's
  per-image demand.
  """
  def queued_images(fleet_name, %DateTime{} = enqueued_floor, limit) when is_binary(fleet_name) do
    Repo.all(
      from(j in WorkflowJob,
        where: j.fleet_name == ^fleet_name and j.status == "queued" and j.enqueued_at > ^enqueued_floor,
        where: not is_nil(j.runner_image),
        where: ^not_held(),
        order_by: [asc: j.enqueued_at, asc: j.workflow_job_id],
        limit: ^limit,
        select: {j.account_id, j.runner_image}
      )
    )
  end

  @doc """
  Up to `limit` distinct job identities recently served by this fleet, newest
  first, for speculative warm-spare cache placement. Return at most 100 jobs
  from the bounded lookback before deduplicating and taking the identity limit.
  Queued, skipped and cancelled jobs are not evidence of served demand.
  """
  def recent_volume_candidates(fleet_name, %DateTime{} = since, limit) do
    from(j in WorkflowJob,
      where: j.fleet_name == ^fleet_name and j.enqueued_at > ^since,
      where: j.status in ["claimed", "running", "completed"],
      where: is_nil(j.conclusion) or j.conclusion not in ["skipped", "cancelled"],
      order_by: [desc: j.enqueued_at, desc: j.workflow_job_id],
      limit: 100,
      select: %{
        account_id: j.account_id,
        repository: j.repository,
        workflow_name: j.workflow_name,
        job_name: j.job_name
      }
    )
    |> Repo.all()
    |> Enum.uniq()
    |> Enum.take(limit)
  end

  @doc """
  Up to `limit` distinct digest-pinned job images that jobs of `fleet_names`
  were served on since `since`, the most jobs first and then the most recent,
  for the hosts of those fleets to keep pulled. Queued, skipped and cancelled
  jobs are not evidence of served demand.
  """
  def recent_images(fleet_names, %DateTime{} = since, limit) when is_list(fleet_names) do
    Repo.all(
      from(j in WorkflowJob,
        where: j.fleet_name in ^fleet_names and j.enqueued_at > ^since,
        where: like(j.runner_image, "%@sha256:%"),
        where: j.status in ["claimed", "running", "completed"],
        where: is_nil(j.conclusion) or j.conclusion not in ["skipped", "cancelled"],
        group_by: j.runner_image,
        order_by: [desc: count(), desc: max(j.enqueued_at)],
        limit: ^limit,
        select: j.runner_image
      )
    )
  end

  @doc """
  Parks a `queued` job until `until`: dispatch, the autoscaler's queue counts
  and the queue gauges skip it until then. For a job whose runner credential
  cannot be minted until the customer acts (an uninstalled App, a missing
  repository runner endpoint), which would otherwise be claimed, fail
  and re-queue on every retry, and keep its pool scaled for work no runner
  can take. A row that is no longer `queued` is left alone. Returns `:ok`
  when the row was parked, `:noop` otherwise.
  """
  def hold_dispatch(workflow_job_id, %DateTime{} = until) when is_integer(workflow_job_id) do
    case Repo.update_all(
           from(j in WorkflowJob, where: j.workflow_job_id == ^workflow_job_id and j.status == "queued"),
           set: [dispatch_held_until: until]
         ) do
      {1, _} -> :ok
      {0, _} -> :noop
    end
  end

  @doc """
  Ends every dispatch hold on `account_id`'s jobs, for when the account fixed
  what the holds were waiting on (it accepted the GitHub App's new
  permissions). Returns the number of jobs released.
  """
  def release_dispatch_holds(account_id) when is_integer(account_id) do
    {count, _} =
      Repo.update_all(
        from(j in WorkflowJob, where: j.account_id == ^account_id and not is_nil(j.dispatch_held_until)),
        set: [dispatch_held_until: nil]
      )

    count
  end

  @doc """
  The condition that keeps a parked job (`hold_dispatch/2`) out of every read
  of dispatchable queued work.
  """
  def not_held do
    now = DateTime.utc_now()
    dynamic([j], is_nil(j.dispatch_held_until) or j.dispatch_held_until <= ^now)
  end

  @doc """
  Postgres twin of `Tuist.Runners.Jobs.queued_count_by_fleet/1`.
  """
  def queued_count_by_fleet(fleet_name, %DateTime{} = enqueued_floor) when is_binary(fleet_name) do
    Repo.aggregate(
      from(j in WorkflowJob,
        where: j.fleet_name == ^fleet_name and j.status == "queued" and j.enqueued_at > ^enqueued_floor,
        where: ^not_held()
      ),
      :count
    )
  end

  @doc """
  Postgres twin of `Tuist.Runners.Jobs.queue_stats_by_fleet/0`: the same
  rows `queued_count_by_fleet/2` totals for one fleet, but for every
  fleet at once and carrying the oldest `enqueued_at` alongside the
  count. Both values come from one scan so the depth and the age the
  gauges report are always the same queue.

  Returns
  `%{fleet_name => %{count: n, oldest_enqueued_at: dt, by_account: %{account_id => dt}}}`.
  A fleet with nothing queued is absent, not zero — the caller unions
  this against the live RunnerPool set to decide what to drain.

  `by_account` carries each account's own oldest arrival because
  concurrency headroom is per account: the gauge for the oldest
  *dispatchable* arrival has to skip the accounts that have none, and
  computing that from a second scan would let it describe a different
  queue than the depth and age beside it.
  """
  def queue_stats_by_fleet(%DateTime{} = enqueued_floor) do
    from(j in WorkflowJob,
      where: j.status == "queued" and j.enqueued_at > ^enqueued_floor,
      where: ^not_held(),
      group_by: [j.fleet_name, j.account_id],
      select: {j.fleet_name, j.account_id, count(j.workflow_job_id), min(j.enqueued_at)}
    )
    |> Repo.all()
    |> Enum.group_by(fn {fleet_name, _account_id, _count, _oldest} -> fleet_name || "" end)
    |> Map.new(fn {fleet_name, rows} ->
      by_account = Map.new(rows, fn {_fleet, account_id, _count, oldest} -> {account_id, oldest} end)

      {fleet_name,
       %{
         count: Enum.sum_by(rows, fn {_fleet, _account_id, count, _oldest} -> count end),
         oldest_enqueued_at: by_account |> Map.values() |> Enum.min(DateTime),
         by_account: by_account
       }}
    end)
  end

  @doc """
  Postgres twin of `Tuist.Runners.Jobs.queued_count_by_fleet_and_account/1`.
  """
  def queued_count_by_fleet_and_account(fleet_name, %DateTime{} = enqueued_floor) when is_binary(fleet_name) do
    from(j in WorkflowJob,
      where: j.fleet_name == ^fleet_name and j.status == "queued" and j.enqueued_at > ^enqueued_floor,
      where: ^not_held(),
      group_by: j.account_id,
      select: {j.account_id, count()}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  How many of `fleet_name`'s queued jobs name a pool label rather than a
  profile, so no other pool's runner may take them (`pick_queued_top_k/7`),
  such as a line probe on a candidate pool.
  """
  def queued_pinned_count(fleet_name, %DateTime{} = enqueued_floor) when is_binary(fleet_name) do
    profile_labels = Profile.prefix() <> "%"

    Repo.one(
      from(j in WorkflowJob,
        where: j.fleet_name == ^fleet_name and j.status == "queued" and j.enqueued_at > ^enqueued_floor,
        where: not like(j.requested_dispatch_label, ^profile_labels),
        where: ^not_held(),
        select: count()
      )
    )
  end

  @doc """
  The complement of `queued_pinned_count/2`, by account: `fleet_name`'s queued
  jobs routed through a profile, which another pool's runners may take
  (`pick_queued_top_k/7`), such as customer jobs a rollout routes to a
  candidate pool. Returns `%{account_id => count}`.
  """
  def queued_routed_count_by_account(fleet_name, %DateTime{} = enqueued_floor) when is_binary(fleet_name) do
    profile_labels = Profile.prefix() <> "%"

    from(j in WorkflowJob,
      where: j.fleet_name == ^fleet_name and j.status == "queued" and j.enqueued_at > ^enqueued_floor,
      where: like(j.requested_dispatch_label, ^profile_labels),
      where: ^not_held(),
      group_by: j.account_id,
      select: {j.account_id, count()}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Postgres twin of `Tuist.Runners.Jobs.list_orphaned_running/1`,
  feeding `OrphanedRunnersWorker`'s candidate scan: `running` rows
  whose `started_at` is older than `threshold`, in the same map shape
  (`claimed_at` is the claim-release handle — written from the same
  `DateTime` as the claim row's, in the same transaction, so the
  handle matches regardless of which store served the scan).
  """
  def list_orphaned_running(%DateTime{} = threshold) do
    Repo.all(
      from(j in WorkflowJob,
        where: j.status == "running" and j.started_at < ^threshold,
        select: map(j, ^orphan_fields())
      )
    )
  end

  @doc """
  Postgres twin of `Tuist.Runners.Jobs.get_orphaned_running/1`: the
  same recovery shape for one workflow_job, or `nil` unless the row's
  current status is `running`. Feeds `OrphanedRunnersWorker`'s
  targeted mode, where the caller already holds evidence the Pod is
  gone and needs no age gate.
  """
  def get_orphaned_running(workflow_job_id) when is_integer(workflow_job_id) do
    Repo.one(
      from(j in WorkflowJob,
        where: j.workflow_job_id == ^workflow_job_id and j.status == "running",
        select: map(j, ^orphan_fields())
      )
    )
  end

  @doc """
  Postgres twin of `Tuist.Runners.Jobs.list_running_for_pod/1`: every
  `running` row bound to `pod_name`, in the recovery shape.

  Keyed on the lifecycle row rather than the claim because the two
  answer different questions. The claim is the account's capacity
  reservation and is released by whichever event frees the Pod's slot
  first — most often the `completed` webhook of the *sibling* job the
  runner actually executed (`Claims.release_by_executor/2`). The
  lifecycle row is what dispatch reads, and it stays at `running` until
  something moves it. So a stopped Pod routinely has no claim left to
  release while the job it was minted for is still stuck.
  """
  def list_running_for_pod(pod_name) when is_binary(pod_name) and pod_name != "" do
    Repo.all(
      from(j in WorkflowJob,
        where: j.status == "running" and j.pod_name == ^pod_name,
        select: map(j, ^orphan_fields())
      )
    )
  end

  def list_running_for_pod(_pod_name), do: []

  @doc """
  Postgres twin of `Tuist.Runners.Jobs.list_running_since/1`: the
  complement of `list_orphaned_running/1` — `running` rows too young
  for the staleness floor, which the caller filters by an evidence
  signal of its own rather than by age.
  """
  def list_running_since(%DateTime{} = threshold) do
    Repo.all(
      from(j in WorkflowJob,
        where: j.status == "running" and j.started_at >= ^threshold,
        select: map(j, ^orphan_fields())
      )
    )
  end

  @orphan_fields [
    :workflow_job_id,
    :account_id,
    :repository,
    :workflow_run_id,
    :enqueued_at,
    :claimed_at,
    :started_at,
    :pod_name,
    :fleet_name,
    :provider
  ]

  defp orphan_fields, do: @orphan_fields

  @doc """
  Postgres twin of `Tuist.Runners.Jobs.list_stale_queued/2`, feeding
  `StaleQueuedJobsWorker`'s candidate scan: `queued` rows whose
  `enqueued_at` falls in `(enqueued_after, enqueued_before)`, in the
  same map shape.

  Only GitHub rows: the worker verifies candidates against GitHub's
  Actions API, and GitLab and Buildkite settle their own queued jobs.
  """
  def list_stale_queued(%DateTime{} = enqueued_after, %DateTime{} = enqueued_before) do
    Repo.all(
      from(j in WorkflowJob,
        where:
          j.provider == "github" and j.status == "queued" and j.enqueued_at > ^enqueued_after and
            j.enqueued_at < ^enqueued_before,
        select: %{
          workflow_job_id: j.workflow_job_id,
          account_id: j.account_id,
          repository: j.repository,
          workflow_run_id: j.workflow_run_id,
          enqueued_at: j.enqueued_at
        }
      )
    )
  end

  @doc """
  The GitHub workflow runs with a job enqueued after `enqueued_after`, one
  `%{account_id, repository, workflow_run_id}` per run, feeding
  `LostQueuedJobsWorker`. Rows enqueued before the run id was recorded
  carry `0` and address no run.
  """
  def list_recent_github_runs(%DateTime{} = enqueued_after) do
    Repo.all(
      from(j in WorkflowJob,
        where:
          j.provider == "github" and j.enqueued_at > ^enqueued_after and j.workflow_run_id > 0 and
            j.repository != "",
        distinct: true,
        select: %{account_id: j.account_id, repository: j.repository, workflow_run_id: j.workflow_run_id}
      )
    )
  end

  @doc """
  Decodes a transition event's JSONB payload back into the ClickHouse
  `runner_jobs` insert row: string keys to atoms, ISO-8601 datetimes
  to `DateTime` promoted to microsecond precision for
  `DateTime64(6)` binding.
  """
  def decode_transition_payload(payload) when is_map(payload) do
    %{
      workflow_job_id: payload["workflow_job_id"],
      account_id: payload["account_id"],
      fleet_name: payload["fleet_name"],
      repository: payload["repository"],
      platform: payload["platform"],
      vcpus: payload["vcpus"],
      memory_gb: payload["memory_gb"],
      workflow_run_id: payload["workflow_run_id"],
      workflow_name: payload["workflow_name"],
      run_attempt: payload["run_attempt"],
      job_name: payload["job_name"],
      head_branch: payload["head_branch"],
      head_sha: payload["head_sha"],
      status: payload["status"],
      conclusion: payload["conclusion"],
      enqueued_at: parse_datetime(payload["enqueued_at"]),
      github_created_at: parse_datetime(payload["github_created_at"]),
      claimed_at: parse_datetime(payload["claimed_at"]),
      started_at: parse_datetime(payload["started_at"]),
      completed_at: parse_datetime(payload["completed_at"]),
      pod_name: payload["pod_name"],
      runner_name: payload["runner_name"],
      requested_dispatch_label: payload["requested_dispatch_label"],
      log_archived_at: parse_datetime(payload["log_archived_at"]),
      executor_claimed_at: parse_datetime(payload["executor_claimed_at"]),
      updated_at: parse_datetime(payload["updated_at"])
    }
  end

  @doc """
  Stamps `log_archived_at` and emits the transition event carrying it.

  Not a status transition: the write is unguarded on status because an
  archive lands after the job is already terminal, and it preserves
  whatever status the row holds. Routing it through the outbox is what
  keeps ClickHouse single-writer, so nothing can re-assert a stale
  lifecycle state under a newer `updated_at`.

  Returns `:ok` when applied, `:noop` when no lifecycle row exists.
  """
  def record_log_archived_at(workflow_job_id, archived_at)
      when is_integer(workflow_job_id) and (is_nil(archived_at) or is_struct(archived_at, DateTime)) do
    now = DateTime.utc_now()

    {:ok, outcome} =
      Repo.transaction(fn ->
        {count, rows} =
          Repo.update_all(from(j in WorkflowJob, where: j.workflow_job_id == ^workflow_job_id, select: j),
            set: [log_archived_at: archived_at, updated_at: DateTime.truncate(now, :second)]
          )

        case {count, rows} do
          {1, [row]} ->
            emit_transition_events([row])
            :ok

          {0, _} ->
            :noop
        end
      end)

    outcome
  end

  # ----- internal -----

  defp transition(workflow_job_id, expected_statuses, new_status, set_fields, guards \\ []) do
    now = DateTime.utc_now()
    set_fields = Keyword.merge(set_fields, status: new_status, updated_at: DateTime.truncate(now, :second))

    {:ok, outcome} =
      Repo.transaction(fn ->
        {count, rows} =
          from(j in WorkflowJob,
            where: j.workflow_job_id == ^workflow_job_id and j.status in ^expected_statuses,
            select: j
          )
          |> apply_guards(guards)
          |> Repo.update_all(set: set_fields)

        case {count, rows} do
          {1, [row]} ->
            emit_transition_events([row])
            {:applied, row}

          {0, _} ->
            :noop
        end
      end)

    outcome
  end

  defp apply_guards(query, guards) do
    Enum.reduce(guards, query, fn
      {:claimed_at, %DateTime{} = claimed_at}, q -> where(q, [j], j.claimed_at == ^claimed_at)
      {:account_id, account_id}, q when is_integer(account_id) -> where(q, [j], j.account_id == ^account_id)
    end)
  end

  # One statement for the batch: emitting these per row was what still
  # made a large poll scale with the number of jobs after the inserts
  # themselves were batched.
  #
  # Must run inside the transaction that wrote `rows`, after the write:
  # the replica version is read from the database clock at that point.
  # The write holds the rows' locks until commit, so any later writer to
  # the same job waits for that commit and reads a later clock. A clock
  # read before the write would not be: a completion that read its clock
  # and then waited on a claim's row lock would commit after the claim
  # with the older version, and the replica would keep the claim forever.
  defp emit_transition_events([]), do: :ok

  defp emit_transition_events(rows) do
    transition_at = replica_version()
    inserted_at = DateTime.truncate(transition_at, :second)

    Repo.insert_all(
      WorkflowJobTransitionEvent,
      Enum.map(rows, fn row ->
        %{
          workflow_job_id: row.workflow_job_id,
          account_id: row.account_id,
          payload: ch_row(row, transition_at),
          inserted_at: inserted_at
        }
      end)
    )

    :ok
  end

  defp replica_version do
    %{rows: [[%DateTime{} = now]]} = Repo.query!("SELECT clock_timestamp()")
    now
  end

  # The ClickHouse `runner_jobs` insert shape for this row's current
  # state. `updated_at` is the transition timestamp at microsecond
  # precision (the RMT version column is DateTime64(6); the row's own
  # `updated_at` is second-truncated). Status
  # `cancelled` maps back to CH's `completed` + conclusion convention.
  defp ch_row(%WorkflowJob{} = row, %DateTime{} = transition_at) do
    %{
      workflow_job_id: row.workflow_job_id,
      account_id: row.account_id,
      fleet_name: row.fleet_name,
      repository: row.repository,
      platform: row.platform,
      vcpus: row.vcpus,
      memory_gb: row.memory_gb,
      workflow_run_id: row.workflow_run_id,
      workflow_name: row.workflow_name,
      run_attempt: row.run_attempt,
      job_name: row.job_name,
      head_branch: row.head_branch,
      head_sha: row.head_sha,
      status: ch_status(row.status),
      conclusion: row.conclusion || "",
      enqueued_at: row.enqueued_at,
      github_created_at: row.github_created_at,
      claimed_at: row.claimed_at,
      started_at: row.started_at,
      completed_at: row.completed_at,
      pod_name: row.pod_name || "",
      runner_name: row.runner_name || "",
      requested_dispatch_label: row.requested_dispatch_label,
      log_archived_at: row.log_archived_at,
      executor_claimed_at: row.executor_claimed_at,
      updated_at: transition_at
    }
  end

  defp ch_status("cancelled"), do: "completed"
  defp ch_status(status), do: status

  defp parse_datetime(nil), do: nil
  defp parse_datetime(%DateTime{} = datetime), do: datetime

  defp parse_datetime(value) when is_binary(value) do
    {:ok, %DateTime{microsecond: {us, _}} = datetime, _offset} = DateTime.from_iso8601(value)
    %{datetime | microsecond: {us, 6}}
  end

  @candidate_defaults [
    provider: "github",
    platform: "",
    vcpus: 0,
    memory_gb: 0,
    repository: "",
    workflow_run_id: 0,
    workflow_name: "",
    run_attempt: 1,
    job_name: "",
    head_branch: "",
    head_sha: "",
    requested_dispatch_label: "",
    runner_image: nil,
    github_created_at: nil
  ]

  defp base_row(attrs) do
    base = %{
      workflow_job_id: Map.fetch!(attrs, :workflow_job_id),
      account_id: Map.fetch!(attrs, :account_id),
      fleet_name: Map.fetch!(attrs, :fleet_name)
    }

    Enum.reduce(@candidate_defaults, base, fn {key, default}, acc ->
      Map.put(acc, key, Map.get(attrs, key) || default)
    end)
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp exclude_accounts(query, []), do: query

  defp exclude_accounts(query, account_ids) when is_list(account_ids) do
    where(query, [j], j.account_id not in ^account_ids)
  end

  defp exclude_repositories(query, []), do: query

  defp exclude_repositories(query, repositories) when is_list(repositories) do
    where(query, [j], j.repository not in ^repositories)
  end

  defp exclude_workflow_jobs(query, []), do: query

  defp exclude_workflow_jobs(query, workflow_job_ids) when is_list(workflow_job_ids) do
    where(query, [j], j.workflow_job_id not in ^workflow_job_ids)
  end

  defp completion_recorded?(workflow_job_id) do
    Repo.exists?(from(completion in JobCompletion, where: completion.workflow_job_id == ^workflow_job_id))
  end
end
