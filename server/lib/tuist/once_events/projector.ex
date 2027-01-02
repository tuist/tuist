defmodule Tuist.OnceEvents.Projector do
  @moduledoc """
  Translates `once.events.v1` proto events into `Tuist.OnceEvents` writes.

  One projector call per event, in the sequence the bidi stream delivered
  them. Each write is idempotent so a resend after a stream break replays
  cleanly.
  """
  alias Once.Events.V1.ActionCompleted
  alias Once.Events.V1.CacheDownload
  alias Once.Events.V1.CacheStoreReused
  alias Once.Events.V1.CacheUpload
  alias Once.Events.V1.RunCompleted
  alias Once.Events.V1.RunEvent
  alias Once.Events.V1.RunStarted
  alias Once.Events.V1.SystemSampled
  alias Once.Events.V1.TargetInstance
  alias Once.Events.V1.TargetQueued
  alias Once.Events.V1.TargetResult
  alias Once.Events.V1.TestCaseCompleted
  alias Once.Events.V1.TestCaseResult
  alias Once.Events.V1.TestSuiteCompleted
  alias Once.Events.V1.TestSuiteStarted
  alias Tuist.BuildEntities
  alias Tuist.OnceEvents
  alias Tuist.OnceEvents.DependencyInventory
  alias Tuist.OnceEvents.TestReportIngestor

  # Column limits of `once_target_instances` and `once_target_executions`.
  @mapping_id_max_length 512
  @target_id_max_length 1024
  @configuration_digest_max_length 256
  @max_int32 2_147_483_647
  @test_context_id_max_bytes 512
  @max_uint32 4_294_967_295

  @doc """
  Project one `RunEvent` under the resolved project. Returns `:ok` on any
  outcome (including a benign skip); the transport signals REJECTED_INVALID
  when it cannot even parse the frame.
  """
  def project(%RunEvent{payload: {:run_started, %RunStarted{}}} = event, project_id, run_id),
    do: project(event, project_id, run_id, nil)

  def project(%RunEvent{payload: {:action_completed, %ActionCompleted{} = action}} = ev, project_id, run_id) do
    with %{} = run <- OnceEvents.get_run(project_id, run_id) do
      OnceEvents.ingest_action(run, action_attrs(action, ev))
    end

    :ok
  end

  def project(%RunEvent{payload: {:run_completed, %RunCompleted{} = completed}}, project_id, run_id) do
    with %{} = run <- OnceEvents.get_run(project_id, run_id),
         {:ok, finalized} <-
           OnceEvents.finalize_run(run, %{
             finalization: "finalized",
             exit_status: run_result_exit(completed.result),
             cancellation_reason: cancellation_reason(completed),
             wall_ms: completed.wall_ms,
             finalized_at: DateTime.utc_now()
           }) do
      # The staged `once_test_*` rows are ingestion state; this is where a
      # finished run becomes a row in the shared test store. A failure here
      # must not reject the event, or the client would retry a run that did
      # finalize, so it is logged and left for the run to be republished.
      TestReportIngestor.publish(finalized)
      {:ok, _published?} = OnceEvents.publish_build_entities(finalized)
    end

    :ok
  end

  # Persisted so a finished run can attribute actions, which only name a
  # run-local `target_execution_id`, to the stable `target_id`.
  #
  # These events were ignored before, so a mapping the tables cannot hold must
  # never fail the event. Values are stored exactly or not at all: an empty,
  # oversized or non-storable identity field, or an attempt outside the column
  # range, skips the mapping (its actions stay unattributed) instead of being
  # truncated, hashed or defaulted. An unstorable configuration digest is
  # optional metadata and is left out.
  def project(%RunEvent{payload: {:target_instance, %TargetInstance{} = instance}}, project_id, run_id) do
    with true <- BuildEntities.enabled?(project_id),
         %{} = run <- OnceEvents.get_run(project_id, run_id),
         {:ok, target_instance_id} <- mapping_value(instance.target_instance_id, @mapping_id_max_length),
         {:ok, target_id} <- mapping_value(instance.target_id, @target_id_max_length) do
      configuration_digest =
        case mapping_value(content_ref_hash(instance.configuration_digest), @configuration_digest_max_length) do
          {:ok, digest} -> digest
          :skip -> nil
        end

      OnceEvents.ingest_target_instance(run, %{
        target_instance_id: target_instance_id,
        target_id: target_id,
        configuration_digest: configuration_digest
      })
    end

    :ok
  end

  def project(%RunEvent{payload: {:target_queued, %TargetQueued{} = queued}}, project_id, run_id) do
    with true <- BuildEntities.enabled?(project_id),
         %{} = run <- OnceEvents.get_run(project_id, run_id),
         {:ok, target_execution_id} <- mapping_value(queued.target_execution_id, @mapping_id_max_length),
         {:ok, target_instance_id} <- mapping_value(queued.target_instance_id, @mapping_id_max_length),
         attempt when is_integer(attempt) and attempt >= 0 and attempt <= @max_int32 <- queued.attempt do
      OnceEvents.ingest_target_execution(run, %{
        target_execution_id: target_execution_id,
        target_instance_id: target_instance_id,
        attempt: attempt
      })
    end

    :ok
  end

  # The client sends `RunHeartbeat` every few seconds while a run is alive.
  # Dropping it left `heartbeat_at` frozen at the last ingested event, so a
  # run doing slow work looked as stale as an abandoned one.
  def project(%RunEvent{payload: {:run_heartbeat, _}}, project_id, run_id) do
    with %{} = run <- OnceEvents.get_run(project_id, run_id) do
      OnceEvents.touch_heartbeat(run)
    end

    :ok
  end

  def project(%RunEvent{payload: {:run_finalizing, _}}, project_id, run_id) do
    with %{} = run <- OnceEvents.get_run(project_id, run_id) do
      OnceEvents.finalize_run(run, %{finalization: "finalizing"})
    end

    :ok
  end

  def project(%RunEvent{payload: {kind, _}} = ev, project_id, run_id)
      when kind in [:cache_upload, :cache_download, :cache_store_reused] do
    project_cache_events([ev], project_id, run_id)
  end

  def project(%RunEvent{payload: {:test_suite_started, %TestSuiteStarted{} = started}} = ev, project_id, run_id) do
    with %{} = run <- OnceEvents.get_run(project_id, run_id) do
      OnceEvents.ingest_test_suite_run(run, %{
        target_execution_id: safe_string(started.target_execution_id),
        suite_id: nil_if_empty(started.suite_id) || safe_string(started.target_execution_id),
        planned_case_count: started.planned_case_count,
        started_at: from_epoch_ms(ev.epoch_ms) || DateTime.utc_now()
      })
    end

    :ok
  end

  def project(%RunEvent{payload: {:test_suite_completed, %TestSuiteCompleted{} = completed}} = ev, project_id, run_id) do
    with %{} = run <- OnceEvents.get_run(project_id, run_id) do
      totals = completed.totals || %{}

      OnceEvents.ingest_test_suite_run(run, %{
        target_execution_id: safe_string(completed.target_execution_id),
        suite_id: nil_if_empty(completed.suite_id) || safe_string(completed.target_execution_id),
        total_cases:
          Map.get(totals, :passed, 0) + Map.get(totals, :failed, 0) +
            Map.get(totals, :skipped, 0) + Map.get(totals, :errored, 0) +
            Map.get(totals, :timed_out, 0) + Map.get(totals, :cancelled, 0),
        passed_cases: Map.get(totals, :passed, 0),
        failed_cases: Map.get(totals, :failed, 0),
        skipped_cases: Map.get(totals, :skipped, 0),
        errored_cases: Map.get(totals, :errored, 0),
        timed_out_cases: Map.get(totals, :timed_out, 0),
        cancelled_cases: Map.get(totals, :cancelled, 0),
        finished_at: from_epoch_ms(ev.epoch_ms) || DateTime.utc_now()
      })
    end

    :ok
  end

  def project(%RunEvent{payload: {:test_case_completed, %TestCaseCompleted{} = completed}} = ev, project_id, run_id) do
    with %{} = run <- OnceEvents.get_run(project_id, run_id) do
      OnceEvents.ingest_test_case_run(run, test_case_attrs(completed, ev))
    end

    :ok
  end

  def project(%RunEvent{payload: {:system_sampled, %SystemSampled{}}} = ev, project_id, run_id) do
    project_samples([ev], project_id, run_id)
  end

  def project(_other, _project_id, _run_id), do: :ok

  def project(%RunEvent{payload: {:run_started, %RunStarted{} = started}} = ev, project_id, run_id, actor) do
    {account_id, user_id} = actor || {nil, nil}

    OnceEvents.upsert_run(%{
      run_id: run_id,
      project_id: project_id,
      account_id: account_id,
      actor_user_id: user_id,
      once_version: started.once_version,
      protocol_version: started.protocol_version,
      host_class: started.host_class,
      is_ci: started.is_ci,
      git_rev: started.git_rev,
      git_branch: started.git_branch,
      git_dirty: started.git_dirty,
      argv_normalized: argv_to_map(started.argv_normalized),
      argv_hash_key_id: started.argv_hash_key_id,
      safe_literal_allowlist_version: started.safe_literal_allowlist_version,
      cwd_relative: started.cwd_relative,
      env_fingerprint: started.env_fingerprint,
      command_display: render_argv(started.argv_normalized),
      test_context: test_context_to_map(Map.get(started, :test_context)),
      kind: infer_kind(started),
      started_at: from_epoch_ms(ev.epoch_ms) || DateTime.utc_now()
    })

    :ok
  end

  def project(event, project_id, run_id, _account_id), do: project(event, project_id, run_id)

  @doc """
  Keep lifecycle boundaries in order, but collect interleaved details by table
  so a batch doesn't pay a replica round trip for every action or transfer.
  """
  def project_all(events, project_id, run_id, account_id) do
    events
    |> Enum.chunk_by(&lifecycle?/1)
    |> Enum.flat_map(fn segment -> Enum.sort_by(segment, &detail_order/1) end)
    |> Enum.chunk_by(&event_group/1)
    |> Enum.each(fn [first | _] = chunk ->
      case event_group(first) do
        :actions -> project_actions(chunk, project_id, run_id)
        :samples -> project_samples(chunk, project_id, run_id)
        :cache -> project_cache_events(chunk, project_id, run_id)
        :inventory -> DependencyInventory.ingest(project_id, run_id, chunk)
        :other -> Enum.each(chunk, &project(&1, project_id, run_id, account_id))
      end
    end)
  end

  defp lifecycle?(%RunEvent{payload: {kind, _}}), do: kind in [:run_started, :run_finalizing, :run_completed]
  defp lifecycle?(_), do: false

  # Stable sorting preserves first observations within each table and the
  # relative order of all non-detail events, including inventory chunks.
  defp detail_order(event) do
    case event_group(event) do
      :actions -> 1
      :cache -> 2
      :samples -> 3
      _ -> 0
    end
  end

  defp cache_event?(%RunEvent{payload: {kind, _}}), do: kind in [:cache_upload, :cache_download, :cache_store_reused]
  defp cache_event?(_event), do: false

  def inventory_event?(%RunEvent{payload: {kind, _}}),
    do: kind in [:dependency_inventory_chunk, :dependency_inventory_completed]

  def inventory_event?(_event), do: false

  defp event_group(%RunEvent{payload: {:action_completed, %ActionCompleted{}}}), do: :actions
  defp event_group(%RunEvent{payload: {:system_sampled, %SystemSampled{}}}), do: :samples

  defp event_group(event) do
    cond do
      cache_event?(event) -> :cache
      inventory_event?(event) -> :inventory
      true -> :other
    end
  end

  defp project_actions(events, project_id, run_id) do
    with %{} = run <- OnceEvents.get_run(project_id, run_id),
         [_ | _] = events <- pending_details(events, run) do
      actions = Enum.map(events, fn %RunEvent{payload: {_, action}} = event -> action_attrs(action, event) end)
      OnceEvents.ingest_actions(run, actions)
    end
  end

  defp project_samples(events, project_id, run_id) do
    with %{} = run <- OnceEvents.get_run(project_id, run_id),
         [_ | _] = events <- pending_details(events, run) do
      rows =
        Enum.map(events, fn %RunEvent{payload: {_, sample}} = event ->
          attrs = system_sample_attrs(sample, event)
          if sample.at_epoch_ms > 0, do: attrs, else: with_replay_key(attrs, event, run)
        end)

      OnceEvents.ingest_system_samples(run, rows)
    end

    :ok
  end

  # The frozen PostgreSQL totals already include the acknowledged prefix.
  defp pending_details(events, run) do
    Enum.reject(events, &(&1.seq > 0 and &1.seq <= run.acked_seq))
  end

  defp project_cache_events(events, project_id, run_id) do
    with %{} = run <- OnceEvents.get_run(project_id, run_id),
         [_ | _] = events <- pending_details(events, run) do
      rows = Enum.map(events, fn event -> with_replay_key(cache_event_attrs(event), event, run) end)
      OnceEvents.ingest_cache_events(run, rows)
    end

    :ok
  end

  # For unstamped events the observation time is server-generated and changes
  # on every retry. The envelope sequence is stable within the run.
  defp with_replay_key(attrs, %{epoch_ms: ms, seq: seq}, run) when ms <= 0 and seq > 0 do
    Map.put(attrs, :id, OnceEvents.uuid_from_seed("#{run.id}:seq:#{seq}"))
  end

  defp with_replay_key(attrs, _, _), do: attrs

  defp cache_event_attrs(%RunEvent{payload: {:cache_upload, %CacheUpload{} = up}} = ev) do
    %{
      kind: "upload",
      target_execution_id: safe_string(up.target_execution_id),
      cache_decision_id: nil_if_empty(up.cache_decision_id),
      tier: nil_if_empty(up.tier),
      category: nil_if_empty(up.kind),
      content_hash: content_ref_hash(up.content),
      content_size_bytes: content_ref_size(up.content),
      bytes_transferred: up.bytes_transferred || 0,
      duration_ms: up.duration_ms || 0,
      outcome: "stored",
      observed_at: from_epoch_ms(ev.epoch_ms) || DateTime.utc_now()
    }
  end

  defp cache_event_attrs(%RunEvent{payload: {:cache_download, %CacheDownload{} = down}} = ev) do
    %{
      kind: "download",
      target_execution_id: safe_string(down.target_execution_id),
      cache_decision_id: nil_if_empty(down.cache_decision_id),
      tier: nil_if_empty(down.tier),
      category: nil_if_empty(down.kind),
      content_hash: content_ref_hash(down.content),
      content_size_bytes: content_ref_size(down.content),
      bytes_transferred: down.bytes_transferred || 0,
      duration_ms: down.duration_ms || 0,
      outcome: "hit",
      observed_at: from_epoch_ms(ev.epoch_ms) || DateTime.utc_now()
    }
  end

  defp cache_event_attrs(%RunEvent{payload: {:cache_store_reused, %CacheStoreReused{} = reused}} = ev) do
    %{
      kind: "reused",
      target_execution_id: safe_string(reused.target_execution_id),
      cache_decision_id: nil_if_empty(reused.cache_decision_id),
      tier: nil_if_empty(reused.tier),
      category: nil_if_empty(reused.kind),
      content_hash: content_ref_hash(reused.content),
      content_size_bytes: content_ref_size(reused.content),
      bytes_transferred: 0,
      duration_ms: 0,
      outcome: "reused",
      observed_at: from_epoch_ms(ev.epoch_ms) || DateTime.utc_now()
    }
  end

  # Only these bounded diagnostic fields belong in the run. They are not in
  # upsert_run's conflict updates, so even an empty first context is immutable.
  defp test_context_to_map(context) when is_map(context) do
    partition_index =
      case Map.get(context, :partition_index) do
        index when is_integer(index) and index >= 0 and index <= @max_uint32 -> index
        _ -> 0
      end

    %{
      "external_group_id" => test_context_id(Map.get(context, :external_group_id)),
      "partition_index" => partition_index,
      "plan_id" => test_context_id(Map.get(context, :plan_id)),
      "batch_id" => test_context_id(Map.get(context, :batch_id))
    }
  end

  defp test_context_to_map(_context), do: %{}

  # Byte-bound before scanning UTF-8, including unbounded combining sequences.
  # Replacing invalid/NUL bytes keeps JSONB storable and nonempty group IDs
  # nonempty, so sanitization cannot accidentally enable native publication.
  defp test_context_id(value) when is_binary(value) do
    value
    |> binary_part(0, min(byte_size(value), @test_context_id_max_bytes))
    |> String.replace_invalid("?")
    |> String.replace(<<0>>, "?")
  end

  defp test_context_id(_value), do: ""

  defp action_attrs(%ActionCompleted{} = action, %RunEvent{} = ev) do
    %{
      target_execution_id: safe_string(action.target_execution_id),
      capability: safe_string(action.capability, "build"),
      action_index: action.action_index || 0,
      identifier: nil_if_empty(action.identifier),
      display_name: nil_if_empty(action.display_name),
      source_files: action.source_files || [],
      result: target_result(action.result),
      was_cached: action.was_cached,
      exit_code: action.exit_code || 0,
      duration_ms: action.duration_ms || 0,
      worker_id: safe_string(action.worker_id),
      prepare_ms: action.prepare_ms || 0,
      execute_ms: action.execute_ms || 0,
      cache_key: safe_string(action.cache_key),
      started_at: from_epoch_ms(action_start_ms(action, ev)),
      finished_at: from_epoch_ms(ev.epoch_ms) || DateTime.utc_now()
    }
  end

  # The client sends `start_at_epoch_ms` under the RFC 0008.v2 extension.
  # Falls back to `envelope.epoch_ms - duration_ms` for older clients,
  # which collapses many actions into the same millisecond bucket but
  # keeps the run projectable.
  defp action_start_ms(%ActionCompleted{start_at_epoch_ms: start_ms}, _ev) when is_integer(start_ms) and start_ms > 0,
    do: start_ms

  defp action_start_ms(%ActionCompleted{} = action, %RunEvent{} = ev), do: ev.epoch_ms - (action.duration_ms || 0)

  defp test_case_attrs(%TestCaseCompleted{} = completed, %RunEvent{} = ev) do
    # `TestCaseCompleted` carries its own identity so a retrospective
    # report never needs a matching `TestCaseStarted`. The legacy
    # `test_case_execution_id` (target#case#attempt) is still there for
    # older clients, so we split it as the fallback path.
    {composite_target, composite_case_id, composite_attempt} =
      completed.test_case_execution_id |> safe_string() |> split_execution_id()

    case_id = nil_if_empty(completed.case_id) || composite_case_id || ""
    suite_id = nil_if_empty(completed.suite_id) || composite_target
    target_execution_id = nil_if_empty(composite_target) || safe_string(suite_id)

    duration_ms = observed_or_declared_duration(completed)
    finished_at = from_epoch_ms(ev.epoch_ms) || DateTime.utc_now()

    %{
      target_execution_id: safe_string(target_execution_id),
      suite_id: safe_string(suite_id),
      case_id: case_id,
      name: completed.name |> safe_string() |> non_empty_or(case_id),
      attempt: attempt(completed.attempt, composite_attempt),
      result: test_case_result(completed.result),
      duration_ms: duration_ms,
      failure_message: extract_failure_message(completed.failure),
      started_at: started_at(finished_at, duration_ms),
      finished_at: finished_at
    }
  end

  defp started_at(finished_at, duration_ms) when duration_ms > 0,
    do: DateTime.add(finished_at, -duration_ms, :millisecond)

  defp started_at(_finished_at, _duration_ms), do: nil

  defp system_sample_attrs(%SystemSampled{} = sample, %RunEvent{} = ev) do
    at_ms = sample_at_ms(sample.at_epoch_ms, ev.epoch_ms)

    %{
      at_ms: at_ms,
      cpu_percent: safe_float(sample.cpu_percent),
      memory_bytes: sample.memory_bytes || 0,
      network_in_bytes: sample.network_in_bytes_per_second || 0,
      network_out_bytes: sample.network_out_bytes_per_second || 0,
      observed_at: from_epoch_ms(at_ms) || DateTime.utc_now()
    }
  end

  # The sampler stamps its own instant; the envelope's is the fallback for
  # clients that do not, and the clock is the last resort.
  defp sample_at_ms(at_epoch_ms, _envelope_ms) when is_integer(at_epoch_ms) and at_epoch_ms > 0, do: at_epoch_ms
  defp sample_at_ms(_at_epoch_ms, envelope_ms) when is_integer(envelope_ms) and envelope_ms > 0, do: envelope_ms
  defp sample_at_ms(_at_epoch_ms, _envelope_ms), do: System.system_time(:millisecond)

  defp split_execution_id(id) when is_binary(id) do
    case String.split(id, "#", parts: 3) do
      [target, case_id, attempt] -> {target, case_id, parse_attempt(attempt)}
      [target, case_id] -> {target, case_id, nil}
      _ -> {"", nil, nil}
    end
  end

  defp parse_attempt(value) do
    case Integer.parse(value) do
      {attempt, ""} when attempt > 0 -> attempt
      _ -> nil
    end
  end

  # `attempt` is part of the row's uniqueness, so losing it collapses a
  # retried case onto its first run. Clients that predate the explicit
  # field only carry it inside `target#case#attempt`, hence the fallback.
  defp attempt(declared, composite) do
    cond do
      is_integer(declared) and declared > 0 -> declared
      is_integer(composite) and composite > 0 -> composite
      true -> 1
    end
  end

  defp observed_or_declared_duration(%TestCaseCompleted{} = completed) do
    case completed.observed_duration_ms do
      value when is_integer(value) and value > 0 -> value
      _ -> completed.duration_ms || 0
    end
  end

  defp safe_float(nil), do: 0.0
  defp safe_float(n) when is_number(n), do: n / 1

  # ---- Helpers ----------------------------------------------------------

  @target_result_succeeded TargetResult.value(:TARGET_RESULT_SUCCEEDED)
  @target_result_failed TargetResult.value(:TARGET_RESULT_FAILED)
  @target_result_skipped TargetResult.value(:TARGET_RESULT_SKIPPED)
  @target_result_cancelled TargetResult.value(:TARGET_RESULT_CANCELLED)
  @target_result_timed_out TargetResult.value(:TARGET_RESULT_TIMED_OUT)
  @target_result_infra_error TargetResult.value(:TARGET_RESULT_INFRASTRUCTURE_ERROR)

  defp target_result(@target_result_succeeded), do: "succeeded"
  defp target_result(@target_result_failed), do: "failed"
  defp target_result(@target_result_skipped), do: "skipped"
  defp target_result(@target_result_cancelled), do: "cancelled"
  defp target_result(@target_result_timed_out), do: "timed_out"
  defp target_result(@target_result_infra_error), do: "infrastructure_error"
  defp target_result(:TARGET_RESULT_SUCCEEDED), do: "succeeded"
  defp target_result(:TARGET_RESULT_FAILED), do: "failed"
  defp target_result(:TARGET_RESULT_SKIPPED), do: "skipped"
  defp target_result(:TARGET_RESULT_CANCELLED), do: "cancelled"
  defp target_result(:TARGET_RESULT_TIMED_OUT), do: "timed_out"
  defp target_result(:TARGET_RESULT_INFRASTRUCTURE_ERROR), do: "infrastructure_error"
  defp target_result(_), do: "succeeded"

  defp run_result_exit(result) when result in [1, :RUN_RESULT_SUCCEEDED], do: 0
  defp run_result_exit(_), do: 1

  # `exit_status` collapses every unsuccessful result to 1, so the reason is
  # what tells a cancelled run apart from a failed one. A client that cancels
  # without naming why still gets one.
  defp cancellation_reason(%RunCompleted{result: result, cancellation_reason: reason})
       when result in [3, :RUN_RESULT_CANCELLED] do
    nil_if_empty(reason) || "cancelled"
  end

  defp cancellation_reason(%RunCompleted{}), do: nil

  defp from_epoch_ms(ms) when is_integer(ms) and ms > 0 do
    case DateTime.from_unix(ms, :millisecond) do
      # `from_unix(:millisecond)` gives `{value, 3}` precision.
      # Bump to 6 so `:utc_datetime_usec` fields accept it — the
      # underlying microseconds are what we ultimately want to
      # store (millisecond value × 1000 microseconds).
      # `DateTime.from_unix/2` at :millisecond precision already stores
      # the sub-second value in *microseconds* (e.g. 178 ms → 178_000 μs)
      # tagged as precision 3. All we need is to relabel it as
      # precision 6 so the :utc_datetime_usec schema accepts it —
      # multiplying by 1000 blew past the 999_999 μs cap.
      {:ok, dt} -> %{dt | microsecond: {elem(dt.microsecond, 0), 6}}
      _ -> nil
    end
  end

  defp from_epoch_ms(_), do: nil

  # A value Postgres can store verbatim in a `varchar(max_length)` column:
  # non-empty valid UTF-8 without NUL, and at most `max_length` characters
  # (code points, which is what `varchar` counts, not graphemes).
  defp mapping_value(value, max_length) when is_binary(value) and value != "" do
    if String.valid?(value) and not String.contains?(value, <<0>>) and
         (byte_size(value) <= max_length or length(String.codepoints(value)) <= max_length) do
      {:ok, value}
    else
      :skip
    end
  end

  defp mapping_value(_value, _max_length), do: :skip

  defp safe_string(nil), do: ""
  defp safe_string(""), do: ""
  defp safe_string(binary) when is_binary(binary), do: String.slice(binary, 0, 512)
  defp safe_string(_), do: ""

  defp nil_if_empty(nil), do: nil
  defp nil_if_empty(""), do: nil
  defp nil_if_empty(binary) when is_binary(binary), do: binary
  defp nil_if_empty(_), do: nil

  defp non_empty_or("", fallback), do: fallback || ""
  defp non_empty_or(binary, _), do: binary

  @test_case_passed TestCaseResult.value(:TEST_CASE_RESULT_PASSED)
  @test_case_failed TestCaseResult.value(:TEST_CASE_RESULT_FAILED)
  @test_case_skipped TestCaseResult.value(:TEST_CASE_RESULT_SKIPPED)
  @test_case_errored TestCaseResult.value(:TEST_CASE_RESULT_ERRORED)
  @test_case_timed_out TestCaseResult.value(:TEST_CASE_RESULT_TIMED_OUT)
  @test_case_cancelled TestCaseResult.value(:TEST_CASE_RESULT_CANCELLED)

  defp test_case_result(@test_case_passed), do: "passed"
  defp test_case_result(@test_case_failed), do: "failed"
  defp test_case_result(@test_case_skipped), do: "skipped"
  defp test_case_result(@test_case_errored), do: "errored"
  defp test_case_result(@test_case_timed_out), do: "timed_out"
  defp test_case_result(@test_case_cancelled), do: "cancelled"
  defp test_case_result(:TEST_CASE_RESULT_PASSED), do: "passed"
  defp test_case_result(:TEST_CASE_RESULT_FAILED), do: "failed"
  defp test_case_result(:TEST_CASE_RESULT_SKIPPED), do: "skipped"
  defp test_case_result(:TEST_CASE_RESULT_ERRORED), do: "errored"
  defp test_case_result(:TEST_CASE_RESULT_TIMED_OUT), do: "timed_out"
  defp test_case_result(:TEST_CASE_RESULT_CANCELLED), do: "cancelled"
  # Never invent a pass. `TEST_CASE_RESULT_UNKNOWN`, the unspecified zero
  # value and anything a newer client sends all mean the case reached no
  # verdict, and the shared test store maps that to skipped rather than
  # success. Defaulting to "passed" recorded them as green.
  defp test_case_result(_), do: "unknown"

  defp extract_failure_message(nil), do: nil

  defp extract_failure_message(%{message: msg}) when is_binary(msg) and msg != "", do: String.slice(msg, 0, 4000)

  defp extract_failure_message(_), do: nil

  defp safe_string(v, default) do
    case safe_string(v) do
      "" -> default
      s -> s
    end
  end

  # Serialize the argv tokens into a JSON-friendly shape so the dashboard
  # can render them without proto knowledge.
  defp argv_to_map(tokens) when is_list(tokens) do
    %{
      "tokens" =>
        Enum.map(tokens, fn token ->
          case token.token do
            {:safe_literal, value} ->
              %{"kind" => "safe_literal", "value" => value}

            {:flag_key, key} ->
              %{"kind" => "flag_key", "key" => key}

            {:named_value, %{key: key, value_shape_hash: hash}} ->
              %{"kind" => "named_value", "key" => key, "value_shape_hash" => hash}

            {:opaque_value_hash, hash} ->
              %{"kind" => "opaque", "value_shape_hash" => hash}

            _ ->
              %{"kind" => "unknown"}
          end
        end)
    }
  end

  defp argv_to_map(_), do: %{"tokens" => []}

  # Render a display-only command line from safe literals; opaque tokens
  # collapse to ⟨opaque⟩. Never surface raw hash bytes on the UI.
  defp render_argv(tokens) when is_list(tokens) do
    tokens
    |> Enum.map(fn
      %{token: {:safe_literal, value}} -> value
      %{token: {:flag_key, key}} -> key
      %{token: {:named_value, %{key: key}}} -> "#{key}=⟨opaque⟩"
      %{token: {:opaque_value_hash, _}} -> "⟨opaque⟩"
      _ -> ""
    end)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" ")
  end

  defp render_argv(_), do: ""

  # Infer the kind of run from the safe-literal subcommand in argv, so the
  # dashboard's Builds vs Tests split works without asking the client.
  # `once build …` and `cargo build …` alike land as "build"; `test` alike
  # as "test"; anything else as "generic".
  defp infer_kind(%RunStarted{argv_normalized: tokens}) when is_list(tokens) do
    literals =
      tokens
      |> Enum.flat_map(fn
        %{token: {:safe_literal, value}} -> [String.downcase(value)]
        _ -> []
      end)
      |> MapSet.new()

    cond do
      MapSet.member?(literals, "test") -> "test"
      MapSet.member?(literals, "build") -> "build"
      true -> "generic"
    end
  end

  defp infer_kind(_), do: "generic"

  # ContentRef carries a hash and optional size. Missing fields
  # collapse to safe defaults so the projector never blows up on a
  # partial event.
  defp content_ref_hash(%{hash: hash}) when is_binary(hash), do: nil_if_empty(hash)

  # `ContentRef.digest` is `bytes` on the wire and the client fills it with the
  # raw digest, not hexadecimal text. Stored as-is, Postgres rejects the
  # varchar write with `22021 invalid byte sequence for encoding "UTF8"`, the
  # batch is acked NEEDS_RESYNC, and the client resends it forever: the first
  # cache hit of a build blocks every event after it, `RunCompleted` included.
  defp content_ref_hash(%{digest: digest}) when is_binary(digest) do
    digest
    |> hex_digest()
    |> nil_if_empty()
  end

  defp content_ref_hash(_), do: nil

  # A client that already sends printable text keeps its own representation,
  # so existing rows and tests are unaffected.
  defp hex_digest(digest) do
    if String.valid?(digest) and String.printable?(digest) do
      digest
    else
      Base.encode16(digest, case: :lower)
    end
  end

  defp content_ref_size(%{size_bytes: size}) when is_integer(size), do: size
  defp content_ref_size(%{size: size}) when is_integer(size), do: size
  defp content_ref_size(_), do: 0
end
