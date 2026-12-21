defmodule Tuist.OnceEvents do
  @moduledoc """
  Context for the projected state of `once.events.v1` events.

  Writers are the gRPC projector (`Tuist.OnceEvents.Projector`); readers are
  the LiveViews (`TuistWeb.OnceRunsLive`, `TuistWeb.OnceRunLive`) and any
  future API surface.

  PubSub topics:

  * `"once:project:<project_id>"` — a new run or run-state change under this
    project.
  * `"once:run:<project_id>:<run_id>"` — an action was ingested for this run,
    or the run finalized. Payload is `{:run_updated, run_id}` or
    `{:action_ingested, run_id}`. Scoped by project because the run id is
    chosen by the client.
  """
  import Ecto.Query

  alias Phoenix.PubSub
  alias Tuist.BuildEntities
  alias Tuist.ClickHouseRepo
  alias Tuist.OnceEvents.Action
  alias Tuist.OnceEvents.CacheEvent
  alias Tuist.OnceEvents.Details
  alias Tuist.OnceEvents.Run
  alias Tuist.OnceEvents.SystemSample
  alias Tuist.OnceEvents.TargetExecution
  alias Tuist.OnceEvents.TargetInstance
  alias Tuist.OnceEvents.TestCaseRun
  alias Tuist.OnceEvents.TestSuiteRun
  alias Tuist.Repo

  @pubsub Tuist.PubSub

  # ---- Writes -----------------------------------------------------------

  @doc """
  Record that a run is still alive.
  """
  def touch_heartbeat(%Run{} = run) do
    at = DateTime.utc_now()

    Run
    |> where([r], r.id == ^run.id and (is_nil(r.heartbeat_at) or r.heartbeat_at < ^at))
    |> Repo.update_all(set: [heartbeat_at: at])

    :ok
  end

  @doc """
  Mark runs that stopped reporting as `lost`.

  A cancelled CI job or a killed `once` process never sends `RunCompleted`,
  and nothing else wrote `lost`, so those runs showed as Running forever.
  A run counts as abandoned once nothing has been heard from it for
  `stale_after_seconds`, which is far longer than the client's heartbeat
  interval and the finalization grace the server advertises.

  Returns the number of runs transitioned.
  """
  def expire_stale_runs(stale_after_seconds \\ 3_600) do
    cutoff = DateTime.add(DateTime.utc_now(), -stale_after_seconds, :second)
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)

    {count, expired} =
      Run
      |> where([r], r.finalization in ["active", "finalizing", "finalization_pending"])
      |> where([r], coalesce(r.heartbeat_at, r.started_at) < ^cutoff)
      |> select([r], %{project_id: r.project_id, run_id: r.run_id})
      |> Repo.update_all(set: [finalization: "lost", finalized_at: now, updated_at: now])

    # Without this an open run page keeps showing the run as in progress,
    # because an expired run sends nothing else that would refresh it.
    for run <- expired do
      broadcast_project(run.project_id, {:run_updated, run.run_id})
      broadcast_run(run, {:run_updated, run.run_id})
    end

    {:ok, count}
  end

  @doc """
  Read the highest contiguous sequence durably projected for a run, or 0
  when the run has not been seen. Persisted on the run row rather than held
  in node memory: a client reconnecting onto another pod, or after a deploy,
  must not be told the server has nothing, because it treats a regressing
  `expected_next_seq` as a protocol violation and abandons the run.
  """
  def acked_seq(project_id, run_id) when is_binary(run_id) do
    Run
    |> where([r], r.project_id == ^project_id and r.run_id == ^run_id)
    |> select([r], r.acked_seq)
    |> Repo.one()
    |> Kernel.||(0)
  end

  def admit_batch(project_id, run_id) do
    query =
      from r in Run, where: r.project_id == ^project_id and r.run_id == ^run_id, select: {r.acked_seq, r.inserted_at}

    case Repo.one(query) do
      nil -> {0, false}
      {seq, inserted_at} -> {seq, not DateTime.after?(inserted_at, Details.cutoff())}
    end
  end

  @doc """
  Record that events up to `acked_seq` are durable for a run.

  Monotonic in SQL rather than read-then-write, so two pods projecting
  batches for the same run cannot walk the high-water mark backwards.
  """
  def observe_acked_seq(project_id, run_id, acked_seq) when is_binary(run_id) and is_integer(acked_seq) do
    Run
    |> where([r], r.project_id == ^project_id and r.run_id == ^run_id and r.acked_seq < ^acked_seq)
    |> Repo.update_all(set: [acked_seq: acked_seq])

    # The committed value, not the one we asked for. The update matches no
    # row when the run does not exist yet, and acking a mark the database
    # never stored is the same bug as before: `GetRunAck` would answer lower
    # afterwards and the client treats that regression as fatal.
    {:ok, acked_seq(project_id, run_id)}
  end

  @doc """
  Claim the right to publish `run`'s results to the shared test store,
  returning `:ok` to exactly one caller and `:already_published` to the rest.

  The claim is a conditional update rather than a read followed by a write:
  two projectors handling the same replayed `RunCompleted` would both pass a
  read check and then append a second copy of every module, suite and case,
  since `Tuist.Tests.create_test/1` generates fresh ids for those children.
  """
  def claim_test_report_publication(%Run{} = run) do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)

    {claimed, _} =
      Run
      |> where([r], r.id == ^run.id and is_nil(r.test_report_published_at))
      |> Repo.update_all(set: [test_report_published_at: now, updated_at: now])

    if claimed == 1, do: :ok, else: :already_published
  end

  @doc """
  Release a claim taken by `claim_test_report_publication/1` when publishing
  failed, so the run can be retried on the next `RunCompleted` replay rather
  than being permanently skipped.
  """
  def release_test_report_publication(%Run{} = run) do
    Run
    |> where([r], r.id == ^run.id)
    |> Repo.update_all(set: [test_report_published_at: nil])

    :ok
  end

  @doc """
  Every test case staged for `run`, oldest first. This is what
  `Tuist.OnceEvents.TestReportIngestor` assembles the shared report from,
  since `RunCompleted` carries only per-result counts.
  """
  def list_test_case_runs(%Run{} = run) do
    TestCaseRun
    |> where([c], c.once_run_id == ^run.id)
    |> order_by([c], asc: c.finished_at, asc: c.id)
    |> Repo.all()
  end

  @doc """
  Upsert a run when its RunStarted event lands. Idempotent on
  `(project_id, run_id)`.
  """
  def upsert_run(attrs) do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)
    attrs = truncate_datetimes(attrs, [:started_at, :finalized_at, :heartbeat_at])

    on_conflict =
      [
        set: [
          once_version: Map.get(attrs, :once_version),
          protocol_version: Map.get(attrs, :protocol_version),
          host_class: Map.get(attrs, :host_class),
          is_ci: Map.get(attrs, :is_ci, false),
          git_rev: Map.get(attrs, :git_rev),
          git_branch: Map.get(attrs, :git_branch) || "",
          git_dirty: Map.get(attrs, :git_dirty, false),
          argv_normalized: Map.get(attrs, :argv_normalized, %{}),
          argv_hash_key_id: Map.get(attrs, :argv_hash_key_id),
          safe_literal_allowlist_version: Map.get(attrs, :safe_literal_allowlist_version),
          cwd_relative: Map.get(attrs, :cwd_relative),
          env_fingerprint: Map.get(attrs, :env_fingerprint),
          root_graph_digest: Map.get(attrs, :root_graph_digest, %{}),
          effective_limits: Map.get(attrs, :effective_limits, %{}),
          command_display: Map.get(attrs, :command_display),
          kind: Map.get(attrs, :kind, "build"),
          heartbeat_at: now,
          updated_at: now
        ]
      ]

    attrs = attrs |> Map.put_new(:started_at, now) |> Map.put(:legacy_detail_totals, %{})

    result =
      %Run{}
      |> Ecto.Changeset.change(attrs)
      |> Repo.insert(
        on_conflict: on_conflict,
        conflict_target: [:project_id, :run_id],
        returning: true
      )

    with {:ok, run} <- result do
      broadcast_project(run.project_id, {:run_updated, run.run_id})
      broadcast_run(run, {:run_updated, run.run_id})
      {:ok, run}
    end
  end

  def ingest_actions(%Run{} = run, actions) do
    now = DateTime.utc_now()

    rows =
      Enum.map(actions, fn attrs ->
        action = struct!(Action, attrs)
        key = {run.id, action.target_execution_id, action.capability, action.action_index}

        %{
          action
          | id: uuid_from_seed(:erlang.term_to_binary(key)),
            once_run_id: run.id,
            project_id: run.project_id,
            run_id: run.run_id,
            inserted_at: now,
            updated_at: now
        }
      end)

    Details.write!(run, Action, rows)
    broadcast_run(run, {:action_ingested, run.run_id})
    {:ok, hd(rows)}
  end

  def ingest_action(%Run{} = run, attrs), do: ingest_actions(run, [attrs])

  @doc """
  Mark a run finalized. Idempotent; a late `RunCompleted` after
  `FINALIZATION_PENDING` still transitions to `finalized` within the dedup
  window.
  """
  def finalize_run(%Run{} = run, attrs) do
    with {:ok, updated} <- Repo.transaction(fn -> finalize_locked(run.id, attrs) end) do
      broadcast_project(updated.project_id, {:run_updated, updated.run_id})
      broadcast_run(updated, {:run_updated, updated.run_id})
      {:ok, updated}
    end
  end

  defp finalize_locked(id, attrs) do
    run = Repo.one!(from r in Run, where: r.id == ^id, lock: "FOR UPDATE")
    state = Map.get(attrs, :finalization, "finalized")
    terminal? = run.finalization in ["finalized", "lost"]

    if terminal? and state != "finalized" do
      run
    else
      # A late completion can correct a lost run, but never restart retention.
      finalized_at = (terminal? && run.finalized_at) || attrs[:finalized_at] || DateTime.utc_now()

      run
      |> Ecto.Changeset.change(
        finalization: state,
        exit_status: attrs[:exit_status],
        cancellation_reason: attrs[:cancellation_reason],
        wall_ms: attrs[:wall_ms],
        finalized_at: DateTime.truncate(finalized_at, :microsecond)
      )
      |> Repo.update!()
    end
  end

  @doc """
  Publish a terminal run once. A shared row lock serializes finalization and
  recovery across replicas. Mark publication only after ClickHouse acknowledges
  the synchronous batch; failures leave it retryable. A crash between the two
  databases can still replay, so deterministic observation IDs remain required.
  """
  def publish_build_entities(%Run{id: id, project_id: project_id}) do
    if BuildEntities.enabled?(project_id) do
      Repo.transaction(
        fn ->
          from(r in Run, where: r.id == ^id and r.project_id == ^project_id, lock: "FOR UPDATE")
          |> Repo.one()
          |> publish_locked_build_entities()
        end,
        timeout: 60_000
      )
    else
      {:ok, false}
    end
  end

  defp publish_locked_build_entities(%Run{finalization: state, build_entities_published_at: nil} = run)
       when state in ["finalized", "lost"] do
    if BuildEntities.enabled?(run.project_id) do
      case BuildEntities.Producers.once_run(run, list_action_slots(run), sync: true) do
        :ok ->
          Repo.update_all(from(r in Run, where: r.id == ^run.id), set: [build_entities_published_at: DateTime.utc_now()])
          true

        :disabled ->
          false
      end
    else
      false
    end
  end

  defp publish_locked_build_entities(_run), do: false

  @doc """
  Index unpublished completed actions of recently terminal runs, including
  abandoned runs that never sent `RunCompleted`. Successful publications are
  not re-emitted by subsequent sweeps.

  The cutoff is fixed for the sweep and runs are read in 100-row keyset batches
  through the terminal-time index. This is bounded recovery, not a backfill.
  """
  def publish_recent_build_entities(within_seconds \\ 7_200) do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)
    cutoff = DateTime.add(now, -within_seconds, :second)

    query =
      from(r in Run,
        where:
          r.finalization in ["finalized", "lost"] and is_nil(r.build_entities_published_at) and
            r.finalized_at >= ^cutoff and r.finalized_at <= ^now,
        order_by: [asc: r.finalized_at, asc: r.id],
        limit: 100
      )

    {:ok, publish_build_entity_batches(query, nil, 0)}
  end

  defp publish_build_entity_batches(query, cursor, count) do
    page =
      case cursor do
        nil -> query
        {at, id} -> where(query, [r], fragment("(?, ?) > (?, ?)", r.finalized_at, r.id, ^at, type(^id, :binary_id)))
      end

    case Repo.all(page) do
      [] ->
        count

      runs ->
        published =
          Enum.count(runs, fn run ->
            {:ok, published?} = publish_build_entities(run)
            published?
          end)

        last = List.last(runs)

        publish_build_entity_batches(query, {last.finalized_at, last.id}, count + published)
    end
  end

  @doc """
  Insert one cache event and roll it up into the parent run's cache
  counters. See `ingest_cache_events/2`.
  """
  def ingest_cache_event(%Run{} = run, attrs), do: ingest_cache_events(run, [attrs])

  @doc """
  Replace the run's cache totals from confirmed ClickHouse rows.
  """
  def ingest_cache_events(%Run{}, []), do: :ok

  def ingest_cache_events(%Run{} = run, attrs_list) do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)

    # Use the same identity for a replay whether it arrives alone or
    # alongside new transfers in a later batch.
    rows =
      attrs_list
      |> Enum.map(fn attrs ->
        attrs
        |> Map.put(:once_run_id, run.id)
        |> Map.put(:run_id, run.run_id)
        |> Map.put(:project_id, run.project_id)
        |> truncate_datetimes([:observed_at])
        |> Map.put_new(:observed_at, now)
        |> Map.put(:inserted_at, now)
        |> Map.put(:updated_at, now)
      end)
      |> Enum.map(fn row -> Map.put_new_lazy(row, :id, fn -> cache_event_id(row) end) end)

    Details.write!(run, CacheEvent, Enum.map(rows, &struct!(CacheEvent, &1)))
    broadcast_run(run, {:cache_event_ingested, run.run_id})
    :ok
  end

  @doc """
  Store consecutive SystemSampled events together, keyed by run and sample time.
  """
  def ingest_system_samples(%Run{} = run, samples) do
    rows =
      Enum.map(samples, fn attrs ->
        Map.merge(attrs, %{
          id: attrs[:id] || uuid_from_seed("#{run.id}:#{attrs.at_ms}"),
          once_run_id: run.id,
          run_id: run.run_id,
          project_id: run.project_id
        })
      end)

    Details.write!(run, SystemSample, rows)

    broadcast_run(run, {:system_sampled, run.run_id})
    :ok
  end

  @doc """
  Record which stable `target_id` a run-local target instance resolves to.
  Idempotent on `(once_run_id, target_instance_id)`.
  """
  def ingest_target_instance(%Run{} = run, attrs) do
    row = %{
      id: UUIDv7.generate(),
      once_run_id: run.id,
      target_instance_id: attrs.target_instance_id,
      target_id: attrs.target_id,
      configuration_digest: Map.get(attrs, :configuration_digest),
      inserted_at: DateTime.truncate(DateTime.utc_now(), :second)
    }

    {_count, _} =
      Repo.insert_all(TargetInstance, [row],
        on_conflict: :nothing,
        conflict_target: [:once_run_id, :target_instance_id]
      )

    :ok
  end

  @doc """
  Record which target instance a run-local target execution runs. Idempotent
  on `(once_run_id, target_execution_id)`.
  """
  def ingest_target_execution(%Run{} = run, attrs) do
    row = %{
      id: UUIDv7.generate(),
      once_run_id: run.id,
      target_execution_id: attrs.target_execution_id,
      target_instance_id: attrs.target_instance_id,
      attempt: Map.get(attrs, :attempt, 0),
      inserted_at: DateTime.truncate(DateTime.utc_now(), :second)
    }

    {_count, _} =
      Repo.insert_all(TargetExecution, [row],
        on_conflict: :nothing,
        conflict_target: [:once_run_id, :target_execution_id]
      )

    :ok
  end

  @doc """
  A run's actions with the stable `target_id` of their target execution, or
  `nil` when the client never reported the target mapping.
  """
  def list_action_slots(%Run{} = run) do
    targets =
      from(e in TargetExecution,
        join: i in TargetInstance,
        on: i.once_run_id == e.once_run_id and i.target_instance_id == e.target_instance_id,
        where: e.once_run_id == ^run.id,
        select: {e.target_execution_id, i.target_id}
      )
      |> Repo.all()
      |> Map.new()

    Action
    |> Details.query(run)
    |> ClickHouseRepo.all()
    |> Enum.map(fn action -> Map.put(action, :target_id, targets[action.target_execution_id]) end)
  end

  @doc """
  Upsert one suite's row and (on completion) refresh its per-case
  counters + finished_at. Suite rows are created on start and
  updated on completion so the Tests page can display a live "N of
  M cases" progress while the suite is still running.
  """
  def ingest_test_suite_run(%Run{} = run, attrs) do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)
    target = safe_string_or_nil(Map.get(attrs, :target_execution_id))
    suite = safe_string_or_nil(Map.get(attrs, :suite_id)) || target || ""

    row =
      %{
        id: UUIDv7.generate(),
        once_run_id: run.id,
        run_id: run.run_id,
        project_id: run.project_id,
        target_execution_id: target,
        suite_id: suite,
        planned_case_count: Map.get(attrs, :planned_case_count),
        total_cases: Map.get(attrs, :total_cases, 0),
        passed_cases: Map.get(attrs, :passed_cases, 0),
        failed_cases: Map.get(attrs, :failed_cases, 0),
        skipped_cases: Map.get(attrs, :skipped_cases, 0),
        errored_cases: Map.get(attrs, :errored_cases, 0),
        timed_out_cases: Map.get(attrs, :timed_out_cases, 0),
        cancelled_cases: Map.get(attrs, :cancelled_cases, 0),
        duration_ms: Map.get(attrs, :duration_ms, 0),
        started_at: maybe_truncate(Map.get(attrs, :started_at)) || now,
        finished_at: maybe_truncate(Map.get(attrs, :finished_at)),
        inserted_at: now,
        updated_at: now
      }

    # A start-only row must not clobber a completion row's totals,
    # so `on_conflict` cherry-picks the fields the current message
    # actually carried. `finished_at` only advances forward.
    update_fields =
      maybe_replace_totals(
        [
          set: [
            planned_case_count: dynamic_coalesce(:planned_case_count, row.planned_case_count),
            finished_at: dynamic_coalesce(:finished_at, row.finished_at)
          ]
        ],
        row
      )

    Repo.insert_all(TestSuiteRun, [row],
      on_conflict: update_fields,
      conflict_target: [:once_run_id, :target_execution_id, :suite_id]
    )

    # Counted from the suite rows rather than incremented. An upsert
    # cannot tell an insert from an update through `returning` here
    # (`update_fields` deliberately leaves `updated_at` alone so a
    # start-only event does not clobber a completion), so a replayed
    # `TestSuiteStarted` would otherwise look fresh and inflate the
    # count on every retry.
    suite_count_query =
      from(s in TestSuiteRun, where: s.once_run_id == ^run.id, select: count(s.id))

    Repo.update_all(
      from(r in Run, where: r.id == ^run.id),
      set: [test_suite_count: Repo.one(suite_count_query), heartbeat_at: now]
    )

    broadcast_run(run, {:test_suite_ingested, run.run_id})
    :ok
  end

  @doc """
  Insert one test-case attempt row and bump the parent run's test
  roll-ups in one transaction so the Overview counters stay in sync.
  Rows are unique per `(once_run_id, case_id, attempt)`, so a retry
  produces a new row and the passed/failed rollup counts each
  attempt independently.
  """
  def ingest_test_case_run(%Run{} = run, attrs) do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)
    row = test_case_row(run, attrs, now)

    {:ok, _} =
      Repo.transaction(fn ->
        {count, _} =
          Repo.insert_all(TestCaseRun, [row],
            on_conflict: :nothing,
            conflict_target: [:once_run_id, :case_id, :attempt]
          )

        if count == 1, do: roll_up_test_case(run, row, now, previous_attempt_result(run, row))
      end)

    broadcast_run(run, {:test_case_ingested, run.run_id})
    :ok
  end

  # Helpers -------------------------------------------------------------

  defp test_case_row(%Run{} = run, attrs, now) do
    %{
      id: UUIDv7.generate(),
      once_run_id: run.id,
      run_id: run.run_id,
      project_id: run.project_id,
      target_execution_id: safe_string_or_nil(Map.get(attrs, :target_execution_id)),
      suite_id: safe_string_or_nil(Map.get(attrs, :suite_id)),
      case_id: safe_string(Map.get(attrs, :case_id, "")),
      name: safe_string(Map.get(attrs, :name, "")),
      class_name: safe_string_or_nil(Map.get(attrs, :class_name)),
      module: safe_string_or_nil(Map.get(attrs, :module)),
      attempt: Map.get(attrs, :attempt, 1),
      result: safe_string(Map.get(attrs, :result, "unknown")),
      duration_ms: Map.get(attrs, :duration_ms, 0),
      failure_message: safe_string_or_nil(Map.get(attrs, :failure_message)),
      started_at: maybe_truncate(Map.get(attrs, :started_at)),
      finished_at: maybe_truncate(Map.get(attrs, :finished_at)) || now,
      inserted_at: now,
      updated_at: now
    }
  end

  defp roll_up_test_case(%Run{} = run, row, now, previous_result) do
    Repo.update_all(
      from(r in Run, where: r.id == ^run.id),
      inc: run_test_case_inc(row.result, previous_result),
      set: [heartbeat_at: now]
    )

    # A completion also advances the parent suite's per-result counters if
    # a suite row exists. One write per case keeps suite totals live for
    # the Tests page.
    Repo.update_all(
      from(s in TestSuiteRun,
        where: s.once_run_id == ^run.id and s.suite_id == ^(row.suite_id || "")
      ),
      inc: suite_case_inc(row.result),
      set: [updated_at: now]
    )

    :ok
  end

  # The run counters describe cases, not attempts. Once retries a case in
  # place and reports each attempt as its own event, and its pytest normalizer
  # reports setup, call and teardown as three attempts of one case, so
  # counting every row made one test look like three and a single failure look
  # like two passes and a failure.
  #
  # A first attempt adds a case. A later attempt moves that case between
  # result counters instead, so a retry that finally passes stops being
  # counted as a failure.
  defp run_test_case_inc(result, nil) do
    [
      test_case_count: 1,
      passed_test_cases: result_delta(result, "passed"),
      failed_test_cases: result_delta(result, "failed"),
      skipped_test_cases: result_delta(result, "skipped")
    ]
  end

  defp run_test_case_inc(result, previous_result) do
    [
      test_case_count: 0,
      passed_test_cases: result_delta(result, "passed") - result_delta(previous_result, "passed"),
      failed_test_cases: result_delta(result, "failed") - result_delta(previous_result, "failed"),
      skipped_test_cases: result_delta(result, "skipped") - result_delta(previous_result, "skipped")
    ]
  end

  defp result_delta(result, result), do: 1
  defp result_delta(_result, _counter), do: 0

  # The result of the newest earlier attempt of the same case, or nil when
  # this is the first attempt the server has seen.
  defp previous_attempt_result(%Run{} = run, row) do
    TestCaseRun
    |> where([c], c.once_run_id == ^run.id and c.case_id == ^row.case_id and c.attempt != ^row.attempt)
    |> order_by([c], desc: c.attempt)
    |> limit(1)
    |> select([c], c.result)
    |> Repo.one()
  end

  @suite_case_counters %{
    "passed" => :passed_cases,
    "failed" => :failed_cases,
    "skipped" => :skipped_cases,
    "errored" => :errored_cases,
    "timed_out" => :timed_out_cases,
    "cancelled" => :cancelled_cases
  }

  defp suite_case_inc(result) do
    case Map.fetch(@suite_case_counters, result) do
      {:ok, counter} -> [{:total_cases, 1}, {counter, 1}]
      :error -> [total_cases: 1]
    end
  end

  # A cache event has no id of its own on the wire, so one is derived
  # from the fields that identify it within a run. Two events that agree
  # on all of them are the same observation replayed, not two transfers:
  # a genuine second transfer of the same object differs in at least
  # `observed_at`, which the producer stamps per event.
  defp cache_event_id(attrs) do
    [
      attrs[:once_run_id],
      attrs[:kind],
      attrs[:category],
      attrs[:target_execution_id],
      attrs[:content_hash],
      attrs[:cache_decision_id],
      attrs[:outcome],
      attrs[:observed_at] && DateTime.to_iso8601(attrs[:observed_at]),
      attrs[:bytes_transferred],
      attrs[:content_size_bytes]
    ]
    |> Enum.map_join("\0", &to_string/1)
    |> uuid_from_seed()
  end

  @doc """
  Formats the first 16 bytes of a SHA-256 digest as a UUID so the value fits
  a `uuid` column. The version and variant nibbles are stamped to keep it a
  well-formed v5-style name-based UUID, so the same seed always yields the
  same id and a replay stays idempotent.
  """
  def uuid_from_seed(seed) do
    <<a::32, b::16, _::4, c::12, _::2, d::14, e::48, _rest::binary>> =
      :crypto.hash(:sha256, seed)

    <<a::32, b::16, 5::4, c::12, 2::2, d::14, e::48>>
    |> Base.encode16(case: :lower)
    |> then(fn <<p1::binary-8, p2::binary-4, p3::binary-4, p4::binary-4, p5::binary-12>> ->
      "#{p1}-#{p2}-#{p3}-#{p4}-#{p5}"
    end)
  end

  defp maybe_truncate(nil), do: nil

  defp maybe_truncate(%DateTime{} = dt), do: DateTime.truncate(dt, :microsecond)

  defp safe_string_or_nil(nil), do: nil
  defp safe_string_or_nil(""), do: nil
  defp safe_string_or_nil(str) when is_binary(str), do: str

  defp safe_string(nil), do: ""
  defp safe_string(""), do: ""
  defp safe_string(str) when is_binary(str), do: str
  defp safe_string(_), do: ""

  # Only overwrite the totals when the incoming attrs actually carry
  # them (i.e. a suite-completion event). A suite-start event leaves
  # every count at its default 0, so we skip the SET clause to avoid
  # zeroing an already-populated row.
  defp maybe_replace_totals(update_fields, row) do
    if row.total_cases > 0 or row.finished_at != nil do
      totals = [
        total_cases: row.total_cases,
        passed_cases: row.passed_cases,
        failed_cases: row.failed_cases,
        skipped_cases: row.skipped_cases,
        errored_cases: row.errored_cases,
        timed_out_cases: row.timed_out_cases,
        cancelled_cases: row.cancelled_cases,
        duration_ms: row.duration_ms
      ]

      Keyword.update!(update_fields, :set, &(&1 ++ totals))
    else
      update_fields
    end
  end

  defp dynamic_coalesce(field, incoming), do: dynamic([r], fragment("coalesce(?, ?)", ^incoming, field(r, ^field)))

  @doc """
  List every SystemSampled sample for a run in wall-clock order.
  """
  def list_system_samples(%Run{} = run) do
    SystemSample |> Details.query(run) |> order_by([s], asc: s.at_ms) |> ClickHouseRepo.all()
  end

  # ---- Reads ------------------------------------------------------------

  @doc """
  List runs for a project, most-recent first, paginated at the DB level.
  Filters by kind so the Builds and Tests pages ask distinct questions.
  """
  def list_runs(project_id, opts \\ []) do
    limit = Keyword.get(opts, :limit, 20)
    offset = Keyword.get(opts, :offset, 0)
    kind = Keyword.get(opts, :kind)

    Run
    |> where([r], r.project_id == ^project_id)
    |> maybe_filter_kind(kind)
    |> order_by([r], desc: r.started_at)
    |> limit(^limit)
    |> offset(^offset)
    |> Repo.all()
  end

  @doc """
  Count runs for a project. Filter by kind for the Builds/Tests pages.
  """
  def count_runs(project_id, opts \\ []) do
    kind = Keyword.get(opts, :kind)

    Run
    |> where([r], r.project_id == ^project_id)
    |> maybe_filter_kind(kind)
    |> Repo.aggregate(:count, :id)
  end

  @doc """
  Fetch one run scoped to a project. `nil` when not found.
  """
  def get_run(project_id, run_id) do
    Run
    |> where([r], r.project_id == ^project_id and r.run_id == ^run_id)
    |> Repo.one()
  end

  @doc """
  List actions under a run, applying search and filters before sorting and pagination.
  """
  def list_actions(%Run{} = run, opts \\ []) do
    sort_field =
      Map.get(
        %{
          "action" => :identifier,
          "status" => :result,
          "cache" => :was_cached,
          "duration" => :duration_ms,
          "finished" => :finished_at
        },
        Keyword.get(opts, :sort_by),
        :target_execution_id
      )

    direction = if Keyword.get(opts, :sort_order) == "desc", do: :desc_nulls_last, else: :asc_nulls_last

    sort_value =
      if sort_field == :identifier,
        do: dynamic([a], coalesce(fragment("NULLIF(?, '')", a.display_name), a.identifier)),
        else: dynamic([a], field(a, ^sort_field))

    run
    |> actions_query(opts)
    |> order_by(^[{direction, sort_value}])
    |> order_by([a],
      asc: a.target_execution_id,
      asc: a.capability,
      asc: a.action_index,
      asc: a.id
    )
    |> limit(^Keyword.get(opts, :limit, 50))
    |> offset(^Keyword.get(opts, :offset, 0))
    |> ClickHouseRepo.all()
  end

  def count_actions(%Run{} = run, opts \\ []) do
    run |> actions_query(opts) |> ClickHouseRepo.aggregate(:count)
  end

  defp actions_query(run, opts) do
    search = opts |> Keyword.get(:search, "") |> String.trim()
    query = Action |> Details.query(run) |> maybe_filter_action_search(search)

    Enum.reduce(Keyword.get(opts, :filters, []), query, &filter_actions/2)
  end

  defp filter_actions(%{field: :result, op: op, value: value}, query)
       when op in [:==, :!=] and
              value in ["succeeded", "failed", "skipped", "cancelled", "timed_out", "infrastructure_error", "unknown"] do
    if op == :==, do: where(query, [a], a.result == ^value), else: where(query, [a], a.result != ^value)
  end

  defp filter_actions(%{field: :cache, op: op, value: value}, query) when op in [:==, :!=] and value in ["hit", "miss"] do
    cached = value == "hit" == (op == :==)
    where(query, [a], a.was_cached == ^cached)
  end

  defp filter_actions(_, query), do: query

  @doc """
  Roll-up numbers for the Once Builds page: total finalized runs of
  `kind`, share that finalized with a zero exit code, count of runs
  that failed, and average wall-clock duration in milliseconds.
  Matches the shape the Bazel Invocations analytics widgets consume
  so the two pages can share layout without extra mapping.
  """
  def builds_analytics_summary(project_id, opts \\ []) do
    kind = Keyword.get(opts, :kind, "build")

    row =
      Run
      |> where([r], r.project_id == ^project_id and r.finalization == "finalized")
      |> maybe_filter_kind(kind)
      |> select([r], %{
        total: count(r.id),
        failed: sum(fragment("(case when coalesce(?, 0) <> 0 then 1 else 0 end)", r.exit_status)),
        duration_sum: coalesce(sum(r.wall_ms), 0)
      })
      |> Repo.one()

    total = (row && row.total) || 0
    failed = to_integer(row && row.failed)
    duration_sum = to_integer(row && row.duration_sum)
    passed = max(total - failed, 0)

    %{
      total: total,
      failed: failed,
      passed: passed,
      success_rate: if(total > 0, do: passed / total * 100.0),
      avg_duration_ms: if(total > 0, do: div(duration_sum, total), else: 0)
    }
  end

  defp to_integer(nil), do: 0
  defp to_integer(%Decimal{} = d), do: Decimal.to_integer(d)
  defp to_integer(n) when is_integer(n), do: n

  @doc """
  Cache hit ratio for a project across the last `window` runs. Returns a
  float in [0.0, 1.0] or `nil` when no actions have been recorded.
  """
  def cache_hit_ratio(project_id, window \\ 200) do
    subquery =
      from r in Run,
        where: r.project_id == ^project_id,
        order_by: [desc: r.started_at],
        limit: ^window,
        select: %{total: r.total_actions, hits: r.cached_actions}

    result =
      Repo.one(
        from(r in subquery(subquery),
          select: %{total: sum(r.total), hits: sum(r.hits)}
        )
      )

    case result do
      %{total: total, hits: hits} when is_integer(total) and total > 0 ->
        Decimal.to_float(Decimal.div(Decimal.new(hits || 0), Decimal.new(total)))

      _ ->
        nil
    end
  end

  @doc """
  Cache summary for one run. Feeds the Cache Summary tiles on the
  Cache tab. Derived rather than stored so a resend of the same
  event stream still reflects the truth on the actions and
  cache_events tables.
  """
  def cache_summary(%Run{} = run) do
    hits = run.cached_actions || 0
    misses = run.executed_actions || 0
    total = hits + misses

    %{
      hits: hits,
      misses: misses,
      total_lookups: total,
      hit_rate: if(total > 0, do: hits / total * 100.0),
      content_download_bytes: run.cache_bytes_downloaded || 0,
      content_upload_bytes: run.cache_bytes_uploaded || 0,
      content_saved_bytes: run.cache_bytes_saved || 0
    }
  end

  @doc """
  Cache probes and transfers from the run roll-ups. They remain available
  after the individual actions and content objects expire.
  """
  def cache_detail_metrics(%Run{} = run) do
    %{
      action_read_count: run.cached_actions,
      action_read_latency_ms: safe_avg(run.cached_action_ms_total, run.cached_actions),
      action_write_count: run.executed_actions,
      action_write_latency_ms: safe_avg(run.executed_action_ms_total, run.executed_actions),
      content_download_count: run.cache_action_read_count,
      content_upload_count: run.cache_action_write_count,
      content_download_throughput_bytes_per_second: throughput(run.cache_bytes_downloaded, run.cached_action_ms_total),
      content_upload_throughput_bytes_per_second: throughput(run.cache_bytes_uploaded, run.executed_action_ms_total)
    }
  end

  @doc """
  List cache events under a run for the Cache tab.

  Cacheable Actions view: every `once_actions` row is one cache
  probe for its action — hit if `was_cached`, otherwise miss — so we
  synthesize the row set directly from `once_actions`. This gives
  each Once run a populated Cache tab without needing the client to
  emit a separate per-probe event stream. Synthetic `_phase` and
  filesystem-plumbing (`materialize_*`) rows are excluded so the
  view stays scoped to real action cache traffic.

  Content Objects view: still reads `once_cache_events` (only Bazel-
  ingested runs populate that path today; Once runs surface as
  empty).
  """
  def list_cache_events(%Run{} = run, opts \\ []) do
    view = Keyword.get(opts, :view, "actions")

    if view == "content-objects" do
      list_content_object_events(run, opts)
    else
      list_action_cache_probes(run, opts)
    end
  end

  defp list_action_cache_probes(%Run{} = run, opts) do
    limit = Keyword.get(opts, :limit, 50)
    offset = Keyword.get(opts, :offset, 0)
    search = opts |> Keyword.get(:search, "") |> String.trim()
    outcome = Keyword.get(opts, :outcome)
    sort_by = Keyword.get(opts, :sort_by, "observed")
    sort_order = Keyword.get(opts, :sort_order, "desc")

    Action
    |> Details.query(run)
    |> exclude_synthetic_rows()
    |> maybe_filter_action_search(search)
    |> maybe_filter_action_outcome(outcome)
    |> apply_action_cache_sort(sort_by, sort_order)
    |> limit(^limit)
    |> offset(^offset)
    |> ClickHouseRepo.all()
    |> Enum.map(&action_to_cache_probe/1)
  end

  defp list_content_object_events(%Run{} = run, opts) do
    limit = Keyword.get(opts, :limit, 50)
    offset = Keyword.get(opts, :offset, 0)
    search = opts |> Keyword.get(:search, "") |> String.trim()
    outcome = Keyword.get(opts, :outcome)
    sort_by = Keyword.get(opts, :sort_by, "observed")
    sort_order = Keyword.get(opts, :sort_order, "desc")

    # A target owns many actions, so joining on `target_execution_id` alone
    # multiplied every cache event by the number of actions sharing its
    # target. `count_cache_events/2` counts unjoined events, so the count
    # and the page disagreed: rows appeared several times and the events
    # past the first page became unreachable. The identifier is display
    # only, so it comes from one deterministic action per event instead.
    identifier_query =
      from a in Details.query(Action, run),
        select: %{
          target: a.target_execution_id,
          identifier: a.identifier,
          position: over(row_number(), partition_by: a.target_execution_id, order_by: [a.capability, a.action_index])
        }

    query =
      from e in Details.query(CacheEvent, run),
        left_join: a in subquery(identifier_query),
        on: e.target_execution_id == a.target and a.position == 1,
        select: %{event: e, action_identifier: a.identifier}

    query
    |> where([e], e.kind in ["upload", "download"] and not is_nil(e.content_hash))
    |> maybe_filter_search(search)
    |> maybe_filter_outcome(outcome)
    |> apply_cache_sort(sort_by, sort_order)
    |> limit(^limit)
    |> offset(^offset)
    |> ClickHouseRepo.all()
    |> Enum.map(fn %{event: event, action_identifier: identifier} ->
      Map.put(event, :action_identifier, identifier)
    end)
  end

  # Skip rows that don't represent real cache activity: `_phase` is
  # our synthetic per-target span (analysis, materialize_outputs),
  # not a probe of the action cache. `materialize_%` filesystem
  # actions stay in — for cache-hit-heavy Once runs they *are* the
  # majority of the cache traffic (extract cached blobs into the
  # workspace) so hiding them makes the Cache tab look empty.
  defp exclude_synthetic_rows(query) do
    where(query, [a], a.capability != "_phase")
  end

  defp maybe_filter_action_search(query, ""), do: query

  defp maybe_filter_action_search(query, search) do
    pattern = "%" <> String.replace(search, ~r/[\\%_]/, fn char -> "\\" <> char end) <> "%"

    files =
      dynamic([a], fragment("arrayExists(path -> path ILIKE ?, ?)", ^pattern, a.source_files))

    where(
      query,
      [a],
      ^dynamic(
        [a],
        ilike(a.target_execution_id, ^pattern) or ilike(a.identifier, ^pattern) or ilike(a.display_name, ^pattern) or
          ^files
      )
    )
  end

  # An action is either a cache hit or a miss. "stored" and "reused" describe
  # cache events, not actions, so they cannot narrow this list: offering them
  # on this view left it unfiltered while every row looked like a match.
  defp maybe_filter_action_outcome(query, "hit"), do: where(query, [a], a.was_cached == true)
  defp maybe_filter_action_outcome(query, "miss"), do: where(query, [a], a.was_cached == false)
  defp maybe_filter_action_outcome(query, _), do: query

  defp apply_action_cache_sort(query, sort_by, sort_order) do
    direction = if sort_order == "asc", do: :asc_nulls_last, else: :desc_nulls_last

    case sort_by do
      "action" ->
        order_by(query, [a], [
          {^direction, coalesce(fragment("NULLIF(?, '')", a.display_name), a.identifier)},
          {:asc, a.id}
        ])

      "outcome" ->
        order_by(query, [a], [{^direction, a.was_cached}, {:asc, a.id}])

      "target" ->
        order_by(query, [a], [{^direction, a.target_execution_id}, {:asc, a.id}])

      "latency" ->
        order_by(query, [a], [{^direction, a.duration_ms}, {:asc, a.id}])

      _ ->
        order_by(query, [a], [{^direction, a.finished_at}, {:asc, a.id}])
    end
  end

  defp cache_key_or_nil(nil), do: nil
  defp cache_key_or_nil(""), do: nil
  defp cache_key_or_nil(hex) when is_binary(hex), do: hex

  # Shape a synthesized action-cache-probe row so it renders in the
  # same LiveView table as native CacheEvent rows.
  defp action_to_cache_probe(%Action{} = action) do
    %{
      id: action.id,
      target_execution_id: action.target_execution_id,
      action_identifier: action.identifier,
      action_display_name: action.display_name,
      source_files: action.source_files,
      outcome: if(action.was_cached, do: "hit", else: "miss"),
      duration_ms: action.duration_ms || 0,
      observed_at: action.finished_at || action.started_at,
      # `cache_key` is the Bazel-style action digest the client
      # probed against the CAS. Expose it via `content_hash` so the
      # LiveView column mapping stays uniform between synthesized
      # action rows and rows projected from CacheDownload/CacheUpload.
      content_hash: cache_key_or_nil(action.cache_key),
      content_size_bytes: 0
    }
  end

  # Sort keys mirror the Bazel Cache table headers: action/outcome/
  # target/cache_key/size/latency/observed. `action` sorts by the
  # joined once_actions.identifier so the mnemonic groups cluster.
  # `cache_key` sorts by content_hash, `size` by content_size_bytes,
  # `latency` by duration_ms.
  defp apply_cache_sort(query, sort_by, sort_order) do
    direction = if sort_order == "asc", do: :asc_nulls_last, else: :desc_nulls_last

    case sort_by do
      "action" -> order_by(query, [_e, a], [{^direction, a.identifier}, {:asc, _e.id}])
      "outcome" -> order_by(query, [e], [{^direction, e.outcome}, {:asc, e.id}])
      "target" -> order_by(query, [e], [{^direction, e.target_execution_id}, {:asc, e.id}])
      "cache_key" -> order_by(query, [e], [{^direction, e.content_hash}, {:asc, e.id}])
      "size" -> order_by(query, [e], [{^direction, e.content_size_bytes}, {:asc, e.id}])
      "latency" -> order_by(query, [e], [{^direction, e.duration_ms}, {:asc, e.id}])
      _ -> order_by(query, [e], [{^direction, e.observed_at}, {:asc, e.id}])
    end
  end

  def count_cache_events(%Run{} = run, opts \\ []) do
    view = Keyword.get(opts, :view, "actions")
    search = opts |> Keyword.get(:search, "") |> String.trim()
    outcome = Keyword.get(opts, :outcome)

    if view == "content-objects" do
      CacheEvent
      |> Details.query(run)
      |> where([e], e.kind in ["upload", "download"] and not is_nil(e.content_hash))
      |> maybe_filter_search(search)
      |> maybe_filter_outcome(outcome)
      |> ClickHouseRepo.aggregate(:count, :id)
    else
      Action
      |> Details.query(run)
      |> exclude_synthetic_rows()
      |> maybe_filter_action_search(search)
      |> maybe_filter_action_outcome(outcome)
      |> ClickHouseRepo.aggregate(:count, :id)
    end
  end

  defp maybe_filter_search(query, ""), do: query

  defp maybe_filter_search(query, search) do
    pattern = "%" <> String.replace(search, ~r/[\\%_]/, fn char -> "\\" <> char end) <> "%"

    where(query, [e], ilike(e.target_execution_id, ^pattern) or ilike(e.content_hash, ^pattern))
  end

  defp maybe_filter_outcome(query, outcome) when outcome in ["hit", "miss", "stored", "reused"],
    do: where(query, [e], e.outcome == ^outcome)

  defp maybe_filter_outcome(query, _), do: query

  defp safe_avg(_ms, 0), do: 0
  defp safe_avg(ms, count) when count > 0, do: div(ms, count)

  defp throughput(_bytes, 0), do: 0
  defp throughput(bytes, ms) when ms > 0, do: div(bytes * 1000, ms)

  # ---- Pub/Sub ----------------------------------------------------------

  def subscribe_project(project_id) do
    PubSub.subscribe(@pubsub, project_topic(project_id))
  end

  def subscribe_run(project_id, run_id) do
    PubSub.subscribe(@pubsub, run_topic(project_id, run_id))
  end

  def notify_inventory_updated(project_id, run_id) do
    PubSub.broadcast(@pubsub, run_topic(project_id, run_id), {:dependency_inventory_updated, run_id})
  end

  defp broadcast_project(project_id, message) do
    PubSub.broadcast(@pubsub, project_topic(project_id), message)
  end

  defp broadcast_run(%{project_id: project_id, run_id: run_id}, message) do
    PubSub.broadcast(@pubsub, run_topic(project_id, run_id), message)
  end

  defp project_topic(project_id), do: "once:project:#{project_id}"

  # The run id is chosen by the client, so it is scoped by project to keep
  # two projects that happen to pick the same one off each other's topic.
  defp run_topic(project_id, run_id), do: "once:run:#{project_id}:#{run_id}"

  defp maybe_filter_kind(query, nil), do: query
  defp maybe_filter_kind(query, kind), do: where(query, [r], r.kind == ^kind)

  # Preserve millisecond precision at the write boundary so 1000
  # actions completing in the same second don't collapse to the same
  # timestamp. Once's transport carries `at_epoch_ms`, so the finest
  # granularity we can honestly recover is milliseconds.
  defp truncate_datetimes(attrs, keys) do
    Enum.reduce(keys, attrs, fn key, acc ->
      case Map.get(acc, key) do
        %DateTime{} = dt -> Map.put(acc, key, DateTime.truncate(dt, :microsecond))
        _ -> acc
      end
    end)
  end
end
