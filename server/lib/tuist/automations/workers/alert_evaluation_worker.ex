defmodule Tuist.Automations.Workers.AlertEvaluationWorker do
  @moduledoc false
  use Oban.Worker, max_attempts: 3, queue: :alert_evaluations

  import Ecto.Query

  alias Tuist.Automations
  alias Tuist.Automations.ActionExecutor
  alias Tuist.Automations.Alerts.Alert
  alias Tuist.Automations.Monitors.FlakyTestsMonitor
  alias Tuist.Automations.Monitors.TestDurationMonitor
  alias Tuist.Automations.Regressions
  alias Tuist.Automations.Workers.AlertEvaluationBatchWorker
  alias Tuist.ClickHouseRepo
  alias Tuist.Projects
  alias Tuist.Signals
  alias Tuist.Tests.TestCaseRun

  require Logger

  # Recovery candidates are counted in ClickHouse in batches of this size so the
  # `Array(UUID)` parameter and the run scan stay within the engine's request
  # limits no matter how many tests an alert has quarantined.
  @recovery_candidate_batch_size 500
  @attempts_per_window 3

  @impl Oban.Worker
  def timeout(_job), do: to_timeout(minute: 4)

  @impl Oban.Worker
  def perform(
        %Oban.Job{
          args: %{
            "project_id" => project_id,
            "cadence_seconds" => cadence_seconds,
            "evaluate_recent_test_case_runs" => true
          }
        } = job
      ) do
    alerts =
      project_id
      |> Automations.list_alerts()
      |> Enum.filter(fn alert ->
        alert.enabled and Alert.scoped_evaluation?(alert) and
          Alert.cadence_seconds(alert.cadence) == cadence_seconds and
          trigger_window_supported?(alert)
      end)

    evaluate_recent_test_case_runs_and_execute(alerts, job)
  end

  def perform(%Oban.Job{args: %{"alert_id" => alert_id} = args} = job) do
    case Automations.get_alert(alert_id) do
      {:ok, alert} ->
        cond do
          not alert.enabled or Signals.project_event?(alert.monitor_type) ->
            :ok

          Signals.regression?(alert.monitor_type) ->
            Regressions.evaluate(alert)

          not trigger_window_supported?(alert) ->
            :ok

          evaluate_recent_test_case_runs?(args) ->
            evaluate_recent_test_case_runs_and_execute(alert, job)

          true ->
            evaluate_and_execute(alert, scoped_test_case_ids(args))
        end

      {:error, :not_found} ->
        :ok
    end
  end

  defp trigger_window_supported?(alert) do
    if Alert.trigger_window_supported?(alert) do
      true
    else
      Logger.warning(
        "Skipping automation alert #{alert.id}, including recovery: rolling trigger windows must be between 1 and #{Alert.max_rolling_trigger_window_size()}"
      )

      false
    end
  end

  defp evaluate_recent_test_case_runs_and_execute(%Alert{} = alert, job) do
    if alert.baseline_established_at == nil do
      evaluate_and_execute(alert, nil)
    else
      %{test_case_ids: test_case_ids, cursor: cursor, more?: more?} =
        Automations.recent_test_case_run_changes_for_alert(alert)

      ranges = Automations.scoped_evaluation_ranges(test_case_ids)
      active_events = preread_active_alert_events([alert], ranges, test_case_ids)

      Enum.each(ranges, &evaluate_and_execute(alert, &1, Map.get(active_events, alert.id)))

      {:ok, updated_alert} = Automations.update_alert_scoped_evaluation_cursor(alert, cursor)
      continue_scoped_evaluation(updated_alert, job, more?)
    end
  end

  defp evaluate_recent_test_case_runs_and_execute([], _job), do: :ok

  defp evaluate_recent_test_case_runs_and_execute(alerts, job) when is_list(alerts) do
    {established_alerts, pending_baseline_alerts} =
      Enum.split_with(alerts, &(&1.baseline_established_at != nil))

    Enum.each(pending_baseline_alerts, &evaluate_and_execute(&1, nil))

    if established_alerts == [] do
      :ok
    else
      %{test_case_ids: test_case_ids, cursor: cursor, more?: more?} =
        Automations.recent_test_case_run_changes_for_alerts(established_alerts)

      ranges = Automations.scoped_evaluation_ranges(test_case_ids)
      active_events = preread_active_alert_events(established_alerts, ranges, test_case_ids)

      Enum.each(ranges, &evaluate_alert_group(established_alerts, &1, active_events))

      {:ok, _updated_count} = Automations.advance_alert_scoped_evaluation_cursors(established_alerts, cursor)
      continue_scoped_evaluation(hd(established_alerts), job, more?)
    end
  end

  defp continue_scoped_evaluation(_alert, _job, false), do: :ok

  defp continue_scoped_evaluation(_alert, %Oban.Job{id: nil}, true), do: {:snooze, 0}

  # A snooze hands the next run this attempt again, so the next window runs
  # attempts `attempt` through `max_attempts`, three of them.
  defp continue_scoped_evaluation(_alert, %Oban.Job{} = job, true) do
    max_attempts = job.attempt + @attempts_per_window - 1

    case Oban.update_job(job, %{max_attempts: max_attempts}) do
      {:ok, _job} -> {:snooze, 0}
      error -> error
    end
  end

  defp evaluate_recent_test_case_runs?(%{"evaluate_recent_test_case_runs" => true}), do: true
  defp evaluate_recent_test_case_runs?(_args), do: false

  # Each range re-read the same alert's active events, scoped to that range.
  # Reading the union once and letting `reject_unevaluated_this_tick/2` narrow
  # it per range yields the same set for a quarter of the round trips, since
  # `scoped_evaluation_ranges/1` splits into at least four. Ranges are disjoint,
  # so an event a range writes is never one another range reads back.
  defp preread_active_alert_events(_alerts, ranges, _test_case_ids) when length(ranges) < 2, do: %{}

  defp preread_active_alert_events(alerts, _ranges, test_case_ids) do
    Map.new(alerts, &{&1.id, Automations.list_active_alert_events(&1, test_case_ids)})
  end

  defp evaluate_and_execute(alert, test_case_ids, active_events \\ nil) do
    if alert.baseline_established_at == nil do
      establish_baseline(alert)
    else
      %{triggered: triggered_ids} = evaluate_monitor(alert, test_case_ids)
      execute_evaluation(alert, triggered_ids, test_case_ids, active_events)
    end

    :ok
  end

  defp evaluate_alert_group(alerts, test_case_ids, active_events_by_alert_id) do
    alerts
    |> Enum.group_by(&FlakyTestsMonitor.rolling_group_key/1)
    |> Enum.each(fn
      {nil, alerts} ->
        Enum.each(alerts, &evaluate_and_execute(&1, test_case_ids, Map.get(active_events_by_alert_id, &1.id)))

      {_rolling_group_key, [alert]} ->
        evaluate_and_execute(alert, test_case_ids, Map.get(active_events_by_alert_id, alert.id))

      {_rolling_group_key, alerts} ->
        triggered_by_alert_id = FlakyTestsMonitor.evaluate_rolling_alerts(alerts, test_case_ids)

        Enum.each(alerts, fn alert ->
          execute_evaluation(
            alert,
            Map.fetch!(triggered_by_alert_id, alert.id),
            test_case_ids,
            Map.get(active_events_by_alert_id, alert.id)
          )
        end)
    end)
  end

  defp execute_evaluation(alert, triggered_ids, test_case_ids, active_events) do
    AlertEvaluationBatchWorker.enqueue(alert, triggered_ids, test_case_ids, active_events)
  end

  @doc false
  def evaluate_batch(alert, test_case_ids, job_id) do
    %{triggered: triggered_ids} = evaluate_monitor(alert, test_case_ids)
    apply_evaluation(alert, triggered_ids, test_case_ids, nil, job_id)
  end

  @doc false
  def apply_evaluation(alert, triggered_ids, test_case_ids, active_events, job_id \\ nil) do
    triggered_ids = reject_unvalidated_test_cases(alert, triggered_ids)
    run_transitions(alert, triggered_ids, test_case_ids, active_events, job_id)
  end

  # A test case that has never had a successful, non-flaky run on the project's
  # default branch has not been validated on the trusted branch yet. Examples:
  # a brand-new test still living on its pull-request branch, or a test that
  # merged broken and only ever fails on the default branch. Auto-quarantining
  # such a test would silence it before it was ever proven, so we drop it from
  # the triggered set. It re-enters evaluation naturally once it lands and
  # accrues a passing default-branch run. The check is all-time (not the
  # trigger window) so an established test that passed long ago stays eligible.
  #
  # Recovery is intentionally not filtered: unmuting is always safe.
  defp reject_unvalidated_test_cases(_alert, []), do: []

  defp reject_unvalidated_test_cases(alert, triggered_ids) do
    %{default_branch: default_branch} = Projects.get_project_by_id(alert.project_id)

    Automations.validated_test_case_ids(triggered_ids, alert.project_id, default_branch)
  end

  # The default baseline is silent. Opted-in rules also act on current matches,
  # with durable publication progress so the existing backlog is processed once.
  defp establish_baseline(alert) do
    default_branch = Projects.get_project_by_id(alert.project_id).default_branch
    evaluate_batch = &Automations.matching_test_case_ids(alert, &1, default_branch)

    if Alert.apply_actions_to_existing_matches?(alert) do
      Automations.establish_alert_baseline(alert, evaluate_batch, &apply_baseline_match/2)
    else
      Automations.establish_alert_baseline(alert, evaluate_batch)
    end
  end

  defp apply_baseline_match(alert, test_case_id) do
    ActionExecutor.execute_actions(alert.trigger_actions, alert, %{type: :test_case, id: test_case_id}, :triggered)
  end

  defp run_transitions(alert, triggered_ids, scoped_test_case_ids, preread_active_events, job_id) do
    active_events = active_alert_events(alert, scoped_test_case_ids, preread_active_events)
    already_triggered_ids = MapSet.new(active_events, & &1.test_case_id)

    newly_triggered =
      triggered_ids
      |> Enum.reject(&MapSet.member?(already_triggered_ids, &1))
      |> reject_without_evidence_since_recovery(alert)
      |> filter_by_current_state(alert, alert.trigger_config)

    trigger_results =
      Enum.map(newly_triggered, fn test_case_id ->
        entity = %{type: :test_case, id: test_case_id}

        case ActionExecutor.execute_actions(alert.trigger_actions, alert, entity, :triggered) do
          :ok ->
            Automations.create_alert_event(%{
              job_id: job_id,
              alert: alert,
              alert_id: alert.id,
              baseline_generation: Alert.event_generation(alert),
              test_case_id: test_case_id,
              status: "triggered",
              triggered_at: NaiveDateTime.utc_now()
            })

          {:error, reason} ->
            Logger.error("Alert #{alert.id} trigger actions failed for test_case #{test_case_id}: #{inspect(reason)}")
            {:error, reason}
        end
      end)

    # Only metric monitors use this worker's scheduled triggered/recovered
    # ledger. Event-driven (`test_updated`) monitors keep their own ledger via
    # `Automations.dispatch_test_case_event/2` — discrete one-shots with no
    # dwell or recovery — and unknown/legacy monitor types have no evaluator
    # here, so neither participates in recovery. Gating positively also stops a
    # monitor-type change from running recovery over stale `triggered` events.
    recovery_results =
      if Alert.recovery_ledger?(alert) do
        handle_recovery(alert, triggered_ids, active_events, scoped_test_case_ids, job_id)
      else
        []
      end

    if Enum.any?(trigger_results ++ recovery_results, &match?({:error, _}, &1)), do: {:error, :actions_failed}, else: :ok
  end

  defp active_alert_events(_alert, _scoped_test_case_ids, preread_active_events) when is_list(preread_active_events),
    do: preread_active_events

  defp active_alert_events(alert, nil, _preread), do: Automations.list_active_alert_events(alert)

  defp active_alert_events(alert, scoped_test_case_ids, _preread),
    do: Automations.list_active_alert_events(alert, scoped_test_case_ids)

  # `no_new_matches` recovery can fire while the trigger condition still holds,
  # e.g. while older flakes remain in the trigger window. Those same flakes
  # would re-trigger the test on the next tick, so after such a recovery only a
  # matching run newer than it can trigger the test again.
  defp reject_without_evidence_since_recovery([], _alert), do: []

  defp reject_without_evidence_since_recovery(test_case_ids, alert) do
    if Alert.no_new_matches_recovery?(alert) do
      recoveries = Automations.latest_alert_recoveries(alert, test_case_ids)
      re_proven = FlakyTestsMonitor.latest_matching_run_at(alert, recoveries)

      Enum.filter(test_case_ids, &(not Map.has_key?(recoveries, &1) or Map.has_key?(re_proven, &1)))
    else
      test_case_ids
    end
  end

  defp handle_recovery(alert, currently_triggered_ids, active_events, scoped_test_case_ids, job_id) do
    candidates =
      active_events
      |> reject_still_triggered(currently_triggered_ids, alert)
      |> reject_unevaluated_this_tick(scoped_test_case_ids)
      |> reject_unmeasurable_test_cases(alert)

    # Re-arming (appending the "recovered" event so the next rising edge can
    # fire again) happens for every alert once its condition clears past the
    # dwell window — without it, an alert latches in `triggered` forever and
    # silently stops acting. When recovery is enabled the user's dwell gates
    # re-arming and the undo actions run on top; when it's disabled we re-arm
    # the moment the condition clears (no dwell, no undo) and leave any effect
    # in place until a human clears it. The persisted recovery_config is
    # intentionally ignored on the disabled path because `Alert.changeset`
    # only validates it when recovery is on.
    #
    # The recovery STATE filter only gates whether the undo actions run — it
    # must not gate re-arming. A test whose state was manually changed away
    # from the recovery filter (e.g. someone muted a test the automation had
    # skipped) should be left untouched by recovery, but the alert still has
    # to re-arm once the dwell elapses, or it latches and can never trigger
    # again for that test. So we re-arm every dwell-elapsed candidate and run
    # the actions only on the subset that still matches the filter.
    {to_rearm, actionable_ids} =
      if alert.recovery_enabled do
        elapsed = filter_recovered_candidates(alert, candidates, alert.recovery_config || %{})
        actionable = filter_by_current_state(elapsed, alert, alert.recovery_config)
        {elapsed, MapSet.new(actionable, & &1.test_case_id)}
      else
        {candidates, MapSet.new([])}
      end

    Enum.map(to_rearm, fn event ->
      entity = %{type: :test_case, id: event.test_case_id}

      actions =
        if MapSet.member?(actionable_ids, event.test_case_id),
          do: alert.recovery_actions,
          else: []

      # Apply state changes and enqueue notifications before recording recovery.
      # An enqueue/state failure must remain retryable; Slack delivery itself
      # is handled independently by the notification worker.
      case ActionExecutor.execute_actions(actions, alert, entity, :recovered) do
        :ok ->
          now = NaiveDateTime.utc_now()

          Automations.create_alert_event(%{
            job_id: job_id,
            alert: alert,
            alert_id: alert.id,
            baseline_generation: Alert.event_generation(alert),
            test_case_id: event.test_case_id,
            status: "recovered",
            triggered_at: now,
            recovered_at: now
          })

        {:error, reason} ->
          Logger.error(
            "Alert #{alert.id} recovery actions failed for test_case #{event.test_case_id}: #{inspect(reason)}"
          )

          {:error, reason}
      end
    end)
  end

  # Recovery normally means the trigger condition cleared, so a test still in
  # the triggered set is not a candidate. `no_new_matches` recovery is proven
  # by a quiet period instead, independently of the condition.
  defp reject_still_triggered(active_events, currently_triggered_ids, alert) do
    if Alert.no_new_matches_recovery?(alert) do
      active_events
    else
      currently_triggered_set = MapSet.new(currently_triggered_ids)
      Enum.reject(active_events, &MapSet.member?(currently_triggered_set, &1.test_case_id))
    end
  end

  # A scoped evaluation only re-checked `scoped_test_case_ids`, so a triggered
  # test case outside that set wasn't measured this tick — leave its event
  # alone rather than treating "absent from the triggered set" as "cleared." A
  # full evaluation (nil) re-checks every test case, so every active event is
  # fair game.
  defp reject_unevaluated_this_tick(candidates, nil), do: candidates

  defp reject_unevaluated_this_tick(candidates, scoped_test_case_ids) do
    evaluated = MapSet.new(scoped_test_case_ids)
    Enum.filter(candidates, &MapSet.member?(evaluated, &1.test_case_id))
  end

  # `reject_unevaluated_this_tick/2` answers "was this test case in the batch we
  # looked at"; this answers "was there anything to look at". They are different
  # questions under default-branch scoping, where a test case can be in the batch
  # and still have no default-branch runs to measure — a quarantined test whose
  # work has moved onto pull-request branches, for instance. Absent from the
  # triggered set for that reason is not the condition clearing, and recovering on
  # it would un-quarantine a test nothing has re-proven.
  defp reject_unmeasurable_test_cases([], _alert), do: []

  defp reject_unmeasurable_test_cases(candidates, alert) do
    measurable =
      candidates
      |> Enum.map(& &1.test_case_id)
      |> Enum.chunk_every(@recovery_candidate_batch_size)
      |> Enum.flat_map(&measurable_test_case_ids(alert, &1))
      |> MapSet.new()

    Enum.filter(candidates, &MapSet.member?(measurable, &1.test_case_id))
  end

  defp measurable_test_case_ids(%{monitor_type: "test_duration"} = alert, test_case_ids),
    do: TestDurationMonitor.measurable_test_case_ids(alert, test_case_ids)

  defp measurable_test_case_ids(alert, test_case_ids),
    do: FlakyTestsMonitor.measurable_test_case_ids(alert, test_case_ids)

  # A state filter makes an action conditional on the test case's current
  # control-plane state. It lets a skipped-test recovery leave a test alone
  # after someone manually changes it to muted. Omitting the filter preserves
  # the behavior of automations created before this option existed.
  defp filter_by_current_state(items, alert, config) do
    Automations.filter_test_case_states(items, alert.project_id, config)
  end

  # In `last_days` mode the recovery cooldown is "wait this long without a
  # re-trigger." In `rolling` mode it's "wait for at least this many new runs
  # of the test case without a re-trigger" — measured against the test_case's
  # own run cadence rather than wall-clock time, which matches what the user
  # picks in the trigger window.
  defp filter_recovered_candidates(_alert, [], _recovery_config), do: []

  # `no_new_matches` measures the window from the trigger or the candidate's
  # latest matching run after it, whichever is later, so every new flaky (or,
  # for reliability, failing) run restarts the quiet period. Runs are read over
  # the alert's own branch scope.
  defp filter_recovered_candidates(alert, candidates, %{"condition" => "no_new_matches"} = recovery_config) do
    candidates
    |> Enum.chunk_every(@recovery_candidate_batch_size)
    |> Enum.flat_map(fn batch ->
      triggered_at = Map.new(batch, &{&1.test_case_id, &1.triggered_at})
      quiet_since = Map.merge(triggered_at, FlakyTestsMonitor.latest_matching_run_at(alert, triggered_at))
      quiet_ids = quiet_test_case_ids(alert, quiet_since, recovery_config)

      Enum.filter(batch, &MapSet.member?(quiet_ids, &1.test_case_id))
    end)
  end

  defp filter_recovered_candidates(alert, candidates, %{"window_type" => "rolling"} = recovery_config) do
    size = parse_rolling_size(recovery_config["rolling_window_size"])
    counts = batch_runs_since_trigger(alert.project_id, candidates)

    Enum.filter(candidates, fn event ->
      Map.get(counts, event.test_case_id, 0) >= size
    end)
  end

  defp filter_recovered_candidates(_alert, candidates, recovery_config) do
    seconds = parse_window(recovery_config["window"] || "14d")
    cutoff = NaiveDateTime.add(NaiveDateTime.utc_now(), -seconds, :second)

    Enum.filter(candidates, fn event ->
      NaiveDateTime.before?(event.triggered_at, cutoff)
    end)
  end

  defp quiet_test_case_ids(alert, quiet_since, %{"window_type" => "rolling"} = recovery_config) do
    size = parse_rolling_size(recovery_config["rolling_window_size"])

    alert
    |> FlakyTestsMonitor.run_counts_since(quiet_since)
    |> Enum.filter(fn {_test_case_id, count} -> count >= size end)
    |> MapSet.new(&elem(&1, 0))
  end

  defp quiet_test_case_ids(_alert, quiet_since, recovery_config) do
    cutoff = NaiveDateTime.add(NaiveDateTime.utc_now(), -parse_window(recovery_config["window"] || "14d"), :second)

    quiet_since
    |> Enum.filter(fn {_test_case_id, since} -> NaiveDateTime.before?(since, cutoff) end)
    |> MapSet.new(&elem(&1, 0))
  end

  # Counts, per candidate, the runs that followed its own `triggered_at`. The
  # count is aggregated inside ClickHouse (one row per candidate) rather than
  # streaming every run back to be tallied in Elixir — a long-muted,
  # high-frequency test would otherwise return millions of rows. Candidates are
  # processed in batches because a bare `test_case_id in ^ids` over a large
  # quarantined set overflows ClickHouse's request limits (the same reason
  # `Tests.test_case_ids_with_successful_default_branch_run` batches with an
  # `Array(UUID)` parameter); each batch bounds the parameter and the scan.
  #
  # We don't use `FINAL` here for the same reason as in the rolling-window
  # monitor: `test_case_runs` is a ReplacingMergeTree on a hot table where
  # `is_flaky` updates re-insert rows, and `FINAL` multiplies the read by
  # the duplicate factor. A re-inserted run can shift the recovery count by
  # at most one, which is well within the threshold's natural slop.
  defp batch_runs_since_trigger(project_id, candidates) do
    candidates
    |> Enum.chunk_every(@recovery_candidate_batch_size)
    |> Enum.reduce(%{}, fn batch, acc ->
      Map.merge(acc, batch_run_counts(project_id, batch))
    end)
  end

  # `cutoffs` is positionally aligned with `test_case_ids`, so for each run row
  # `arrayElement(cutoffs, indexOf(test_case_ids, test_case_id))` resolves the
  # candidate's own `triggered_at` (in microseconds) and the count only includes
  # runs strictly after it. The `ran_at > min_triggered_at` clause narrows the
  # primary-key scan to runs after the earliest trigger in the batch.
  defp batch_run_counts(project_id, batch) do
    test_case_ids = Enum.map(batch, & &1.test_case_id)
    cutoffs = Enum.map(batch, &triggered_at_micros(&1.triggered_at))
    min_triggered_at = batch |> Enum.map(& &1.triggered_at) |> Enum.min(NaiveDateTime)

    from(r in TestCaseRun,
      where: r.project_id == ^project_id,
      where: r.submission_auth != "network_trusted",
      where: r.is_flakiness_excluded == false,
      where: fragment("? IN (?)", r.test_case_id, type(^test_case_ids, {:array, Ecto.UUID})),
      where: r.ran_at > ^min_triggered_at,
      where:
        fragment(
          "toUnixTimestamp64Micro(?) > arrayElement(?, indexOf(?, ?))",
          r.ran_at,
          type(^cutoffs, {:array, :integer}),
          type(^test_case_ids, {:array, Ecto.UUID}),
          r.test_case_id
        ),
      group_by: r.test_case_id,
      select: {r.test_case_id, fragment("count(*)")}
    )
    |> ClickHouseRepo.all(multipart: true)
    |> Map.new()
  end

  defp triggered_at_micros(%NaiveDateTime{} = triggered_at) do
    triggered_at
    |> DateTime.from_naive!("Etc/UTC")
    |> DateTime.to_unix(:microsecond)
  end

  defp parse_rolling_size(size) when is_integer(size) and size > 0, do: min(size, Alert.max_rolling_window_size())
  defp parse_rolling_size(_), do: 100

  defp parse_window(window) when is_binary(window) do
    case Integer.parse(window) do
      {value, "d"} -> value * 86_400
      {value, "h"} -> value * 3600
      {value, "m"} -> value * 60
      {value, ""} -> value * 86_400
      _ -> 14 * 86_400
    end
  end

  defp parse_window(_), do: 14 * 86_400

  defp evaluate_monitor(%{monitor_type: "flakiness_rate"} = alert, nil) do
    FlakyTestsMonitor.evaluate(alert)
  end

  defp evaluate_monitor(%{monitor_type: "flakiness_rate"} = alert, test_case_ids) do
    FlakyTestsMonitor.evaluate(alert, test_case_ids)
  end

  defp evaluate_monitor(%{monitor_type: "flaky_run_count"} = alert, nil) do
    FlakyTestsMonitor.evaluate_by_run_count(alert)
  end

  defp evaluate_monitor(%{monitor_type: "flaky_run_count"} = alert, test_case_ids) do
    FlakyTestsMonitor.evaluate_by_run_count(alert, test_case_ids)
  end

  defp evaluate_monitor(%{monitor_type: "reliability_rate"} = alert, nil) do
    FlakyTestsMonitor.evaluate_by_reliability_rate(alert)
  end

  defp evaluate_monitor(%{monitor_type: "reliability_rate"} = alert, test_case_ids) do
    FlakyTestsMonitor.evaluate_by_reliability_rate(alert, test_case_ids)
  end

  defp evaluate_monitor(%{monitor_type: "test_duration"} = alert, test_case_ids) do
    TestDurationMonitor.evaluate(alert, test_case_ids)
  end

  # Event-driven monitors are dispatched directly from the originating event
  # (see `Tuist.Automations.dispatch_test_case_event/2`), so the scheduled
  # evaluator has nothing to do for them.
  defp evaluate_monitor(%{monitor_type: "test_updated"}, _test_case_ids) do
    %{triggered: []}
  end

  defp evaluate_monitor(alert, _test_case_ids) do
    Logger.warning("Unknown monitor type: #{alert.monitor_type}")
    %{triggered: []}
  end

  defp scoped_test_case_ids(%{"test_case_ids" => test_case_ids}) when is_list(test_case_ids) do
    test_case_ids
    |> Enum.filter(&match?({:ok, _}, Ecto.UUID.cast(&1)))
    |> Enum.uniq()
  end

  defp scoped_test_case_ids(_args), do: nil
end
