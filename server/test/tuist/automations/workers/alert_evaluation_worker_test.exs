defmodule Tuist.Automations.Workers.AlertEvaluationWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  alias Tuist.Automations
  alias Tuist.Automations.ActionExecutor
  alias Tuist.Automations.Monitors.FlakyTestsMonitor
  alias Tuist.Automations.Workers.AlertEvaluationBatchWorker
  alias Tuist.Automations.Workers.AlertEvaluationWorker
  alias Tuist.ClickHouseRepo
  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.Tests
  alias Tuist.Tests.TestCaseRun
  alias TuistTestSupport.Fixtures.AutomationsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures

  setup do
    # Keep the existing monitor/transition assertions synchronous. The batch
    # worker suite covers persisted dispatch and re-evaluation on retry.
    stub(AlertEvaluationBatchWorker, :enqueue, &AlertEvaluationWorker.apply_evaluation/4)
    # By default, treat every triggered test case as validated on the default
    # branch so the existing transition/recovery assertions are unaffected.
    # Tests exercising the new-test exclusion override this stub.
    stub(Tests, :test_case_ids_with_successful_default_branch_run, fn _project_id, ids, _branch -> ids end)
    :ok
  end

  defp run(alert_id) do
    AlertEvaluationWorker.perform(%Oban.Job{args: %{"alert_id" => alert_id}})
  end

  defp run_scoped(alert_id, test_case_ids) do
    AlertEvaluationWorker.perform(%Oban.Job{args: %{"alert_id" => alert_id, "test_case_ids" => test_case_ids}})
  end

  defp run_recent_test_case_runs(alert_id) do
    AlertEvaluationWorker.perform(%Oban.Job{args: %{"alert_id" => alert_id, "evaluate_recent_test_case_runs" => true}})
  end

  defp run_recent_test_case_runs_for_project(project_id, cadence_seconds \\ 300) do
    AlertEvaluationWorker.perform(%Oban.Job{
      args: %{
        "project_id" => project_id,
        "cadence_seconds" => cadence_seconds,
        "evaluate_recent_test_case_runs" => true
      }
    })
  end

  test "a test duration automation triggers on a slow test case and recovers once it is fast again" do
    project = ProjectsFixtures.project_fixture()

    report = fn duration ->
      {:ok, _run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "M",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "slow", status: "success", duration: duration},
                %{name: "fast", status: "success", duration: 100}
              ]
            }
          ]
        )
    end

    for _ <- 1..5, do: report.(20_000)
    {test_cases, _meta} = Tests.list_test_cases(project.id, %{})
    ids = Map.new(test_cases, &{&1.name, &1.id})

    automation =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        monitor_type: "test_duration",
        trigger_config: %{
          "statistic" => "p50",
          "threshold" => 10_000,
          "comparison" => "gte",
          "window_type" => "last_days",
          "window" => "30d"
        },
        trigger_actions: [%{"type" => "change_state", "state" => "muted"}],
        recovery_enabled: true,
        recovery_config: %{"window_type" => "rolling", "rolling_window_size" => 1},
        recovery_actions: [%{"type" => "change_state", "state" => "enabled"}]
      )

    assert :ok = run(automation.id)
    assert [%{test_case_id: triggered_id}] = Automations.list_active_alert_events(automation)
    assert triggered_id == ids["slow"]
    assert {:ok, %{state: "muted"}} = Tests.get_test_case_by_id(ids["slow"])

    # Six fast runs move the median under the threshold.
    for _ <- 1..6, do: report.(100)

    assert :ok = run(automation.id)
    assert Automations.list_active_alert_events(automation) == []
    assert {:ok, %{state: "enabled"}} = Tests.get_test_case_by_id(ids["slow"])
  end

  test "no-op when automation is missing" do
    reject(&FlakyTestsMonitor.evaluate/1)
    assert :ok = run(UUIDv7.generate())
  end

  test "no-op when automation is disabled" do
    automation = AutomationsFixtures.automation_alert_fixture(enabled: false)
    reject(&FlakyTestsMonitor.evaluate/1)
    assert :ok = run(automation.id)
  end

  test "skips an unsupported rolling trigger without failing the job" do
    automation =
      AutomationsFixtures.automation_alert_fixture(
        trigger_config: %{
          "threshold" => 10,
          "window_type" => "rolling",
          "rolling_window_size" => 75
        }
      )

    automation
    |> Ecto.Changeset.change(
      trigger_config: %{
        "threshold" => 10,
        "window_type" => "rolling",
        "rolling_window_size" => 1001
      }
    )
    |> Repo.update!()

    reject(&FlakyTestsMonitor.evaluate/1)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert :ok = run(automation.id)
      end)

    assert log =~ "Skipping automation alert #{automation.id}"
    assert log =~ "rolling trigger windows must be between 1 and 1000"
  end

  test "executes trigger actions for newly triggered test cases and creates alert" do
    automation =
      AutomationsFixtures.automation_alert_fixture(trigger_actions: [%{"type" => "change_state", "state" => "muted"}])

    triggered_id = Ecto.UUID.generate()

    expect(FlakyTestsMonitor, :evaluate, fn _automation ->
      %{triggered: [triggered_id], all: [triggered_id]}
    end)

    expect(Automations, :list_active_alert_events, fn _id -> [] end)

    expected_entity = %{type: :test_case, id: triggered_id}

    expect(ActionExecutor, :execute_actions, fn actions, ^automation, ^expected_entity, _phase ->
      assert actions == automation.trigger_actions
      :ok
    end)

    expect(Automations, :create_alert_event, fn %{alert_id: id, test_case_id: tc, status: "triggered"} ->
      assert id == automation.id
      assert tc == triggered_id
      :ok
    end)

    assert :ok = run(automation.id)
  end

  test "scoped jobs evaluate and diff only the affected test cases" do
    automation =
      AutomationsFixtures.automation_alert_fixture(trigger_actions: [%{"type" => "change_state", "state" => "muted"}])

    affected_id = Ecto.UUID.generate()

    reject(&FlakyTestsMonitor.evaluate/1)

    expect(FlakyTestsMonitor, :evaluate, fn ^automation, [^affected_id] ->
      %{triggered: [affected_id], all: [affected_id]}
    end)

    expect(Automations, :list_active_alert_events, fn alert, [^affected_id] ->
      assert alert.id == automation.id
      []
    end)

    expected_entity = %{type: :test_case, id: affected_id}

    expect(ActionExecutor, :execute_actions, fn actions, ^automation, ^expected_entity, _phase ->
      assert actions == automation.trigger_actions
      :ok
    end)

    expect(Automations, :create_alert_event, fn %{alert_id: id, test_case_id: tc, status: "triggered"} ->
      assert id == automation.id
      assert tc == affected_id
      :ok
    end)

    assert :ok = run_scoped(automation.id, [affected_id, "not-a-uuid", affected_id])
  end

  test "ingestion-driven job evaluates recently inserted test case ids and advances the cursor" do
    automation =
      AutomationsFixtures.automation_alert_fixture(trigger_actions: [%{"type" => "change_state", "state" => "muted"}])

    {:ok, automation} =
      Automations.update_alert_scoped_evaluation_cursor(automation, ~U[2026-06-09 09:00:02Z])

    [first_id, second_id] = Enum.map(1..2, fn _ -> Ecto.UUID.generate() end)
    test_pid = self()

    expect(ClickHouseRepo, :all, fn _query ->
      [first_id, second_id]
    end)

    reject(&FlakyTestsMonitor.evaluate/1)

    expect(FlakyTestsMonitor, :evaluate, 2, fn ^automation, [test_case_id] = test_case_ids ->
      send(test_pid, {:evaluated_test_case_id, test_case_id})
      %{triggered: [], all: test_case_ids}
    end)

    expect(Automations, :list_active_alert_events, fn alert, test_case_ids ->
      assert alert.id == automation.id
      send(test_pid, {:checked_active_test_case_ids, test_case_ids})
      []
    end)

    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    assert {:snooze, 0} = run_recent_test_case_runs(automation.id)

    assert_receive {:evaluated_test_case_id, ^first_id}
    assert_receive {:evaluated_test_case_id, ^second_id}
    assert_receive {:checked_active_test_case_ids, [^first_id, ^second_id]}

    assert {:ok, updated} = Automations.get_alert(automation.id)
    assert updated.last_scoped_evaluation_inserted_at == ~U[2026-06-09 09:15:02Z]
  end

  test "ingestion-driven job keeps the cursor when evaluation fails" do
    automation = AutomationsFixtures.automation_alert_fixture()

    {:ok, automation} =
      Automations.update_alert_scoped_evaluation_cursor(automation, ~U[2026-06-09 09:00:00Z])

    test_case_id = Ecto.UUID.generate()

    expect(ClickHouseRepo, :all, fn _query -> [test_case_id] end)

    expect(FlakyTestsMonitor, :evaluate, fn ^automation, [^test_case_id] ->
      raise "evaluation failed"
    end)

    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    assert_raise RuntimeError, "evaluation failed", fn ->
      run_recent_test_case_runs(automation.id)
    end

    assert {:ok, unchanged} = Automations.get_alert(automation.id)
    assert unchanged.last_scoped_evaluation_inserted_at == ~U[2026-06-09 09:00:00Z]
    assert all_enqueued(worker: AlertEvaluationWorker) == []
  end

  test "ingestion-driven job advances and continues across an empty backlog window" do
    automation = AutomationsFixtures.automation_alert_fixture()

    {:ok, automation} =
      Automations.update_alert_scoped_evaluation_cursor(automation, ~U[2026-06-09 09:00:00Z])

    expect(ClickHouseRepo, :all, fn _query -> [] end)
    reject(&FlakyTestsMonitor.evaluate/2)
    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    assert {:snooze, 0} = run_recent_test_case_runs(automation.id)

    assert {:ok, updated} = Automations.get_alert(automation.id)
    assert updated.last_scoped_evaluation_inserted_at == ~U[2026-06-09 09:15:00Z]

    assert all_enqueued(worker: AlertEvaluationWorker) == []
  end

  test "project-scoped backlog continuation snoozes the current job" do
    project = ProjectsFixtures.project_fixture()

    automation =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        trigger_config: %{
          "threshold" => 10,
          "window_type" => "rolling",
          "rolling_window_size" => 75
        }
      )

    {:ok, automation} =
      Automations.update_alert_scoped_evaluation_cursor(automation, ~U[2026-06-09 09:00:00Z])

    args = %{
      project_id: project.id,
      cadence_seconds: 300,
      evaluate_recent_test_case_runs: true
    }

    assert {:ok, current_job} = args |> AlertEvaluationWorker.new() |> Oban.insert()
    current_job = Repo.get!(Oban.Job, current_job.id)

    expect(ClickHouseRepo, :all, fn _query -> [] end)
    reject(&FlakyTestsMonitor.evaluate/2)
    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    assert {:snooze, 0} =
             AlertEvaluationWorker.perform(%{current_job | state: "executing", attempt: 3})

    assert [continued_job] = all_enqueued(worker: AlertEvaluationWorker)
    assert continued_job.id == current_job.id
    assert continued_job.max_attempts == 5

    assert {:ok, updated} = Automations.get_alert(automation.id)
    assert updated.last_scoped_evaluation_inserted_at == ~U[2026-06-09 09:15:00Z]
  end

  test "project-scoped job shares rolling measurements across compatible alerts" do
    project = ProjectsFixtures.project_fixture()

    first_alert =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        monitor_type: "flakiness_rate",
        trigger_config: %{
          "threshold" => 5,
          "comparison" => "gte",
          "window_type" => "rolling",
          "rolling_window_size" => 75
        }
      )

    second_alert =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        monitor_type: "flakiness_rate",
        trigger_config: %{
          "threshold" => 20,
          "comparison" => "gte",
          "window_type" => "rolling",
          "rolling_window_size" => 75
        }
      )

    {:ok, first_alert} =
      Automations.update_alert_scoped_evaluation_cursor(first_alert, ~U[2026-06-09 10:00:10Z])

    {:ok, second_alert} =
      Automations.update_alert_scoped_evaluation_cursor(second_alert, ~U[2026-06-09 10:00:00Z])

    test_case_id = Ecto.UUID.generate()

    expect(ClickHouseRepo, :all, fn _query ->
      [test_case_id]
    end)

    reject(&FlakyTestsMonitor.evaluate/1)
    reject(&FlakyTestsMonitor.evaluate/2)

    expect(FlakyTestsMonitor, :evaluate_rolling_alerts, fn alerts, [^test_case_id] ->
      assert MapSet.new(alerts, & &1.id) == MapSet.new([first_alert.id, second_alert.id])
      %{first_alert.id => [], second_alert.id => []}
    end)

    expect(Automations, :list_active_alert_events, 2, fn _alert_id, [^test_case_id] -> [] end)
    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    assert {:snooze, 0} = run_recent_test_case_runs_for_project(project.id)

    assert {:ok, updated_first_alert} = Automations.get_alert(first_alert.id)
    assert {:ok, updated_second_alert} = Automations.get_alert(second_alert.id)
    assert updated_first_alert.last_scoped_evaluation_inserted_at == ~U[2026-06-09 10:15:00Z]
    assert updated_second_alert.last_scoped_evaluation_inserted_at == ~U[2026-06-09 10:15:00Z]
  end

  test "project-scoped job isolates an unsupported alert from valid alerts" do
    project = ProjectsFixtures.project_fixture()

    valid_alert =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        monitor_type: "flakiness_rate",
        trigger_config: %{
          "threshold" => 5,
          "comparison" => "gte",
          "window_type" => "rolling",
          "rolling_window_size" => 75
        }
      )

    second_valid_alert =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        monitor_type: "flakiness_rate",
        trigger_config: %{
          "threshold" => 15,
          "comparison" => "gte",
          "window_type" => "rolling",
          "rolling_window_size" => 75
        }
      )

    unsupported_alert =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        monitor_type: "flakiness_rate",
        trigger_config: %{
          "threshold" => 20,
          "comparison" => "gte",
          "window_type" => "rolling",
          "rolling_window_size" => 75
        }
      )

    unsupported_alert
    |> Ecto.Changeset.change(
      trigger_config: %{
        "threshold" => 20,
        "comparison" => "gte",
        "window_type" => "rolling",
        "rolling_window_size" => 1001
      }
    )
    |> Repo.update!()

    test_case_id = Ecto.UUID.generate()

    expect(ClickHouseRepo, :all, fn _query ->
      [test_case_id]
    end)

    reject(&FlakyTestsMonitor.evaluate/2)

    expect(FlakyTestsMonitor, :evaluate_rolling_alerts, fn alerts, [^test_case_id] ->
      assert MapSet.new(alerts, & &1.id) == MapSet.new([valid_alert.id, second_valid_alert.id])
      %{valid_alert.id => [], second_valid_alert.id => []}
    end)

    expect(Automations, :list_active_alert_events, 2, fn alert, [^test_case_id] ->
      assert alert.id in [valid_alert.id, second_valid_alert.id]
      []
    end)

    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert :ok = run_recent_test_case_runs_for_project(project.id)
      end)

    assert log =~ "Skipping automation alert #{unsupported_alert.id}"

    assert {:ok, updated_valid_alert} = Automations.get_alert(valid_alert.id)
    assert {:ok, updated_second_valid_alert} = Automations.get_alert(second_valid_alert.id)
    assert {:ok, updated_unsupported_alert} = Automations.get_alert(unsupported_alert.id)
    assert updated_valid_alert.last_scoped_evaluation_inserted_at

    assert updated_second_valid_alert.last_scoped_evaluation_inserted_at ==
             updated_valid_alert.last_scoped_evaluation_inserted_at

    assert updated_unsupported_alert.last_scoped_evaluation_inserted_at == nil
  end

  test "ingestion-driven job chunks large affected sets" do
    automation = AutomationsFixtures.automation_alert_fixture()
    {:ok, automation} = Automations.update_alert_scoped_evaluation_cursor(automation, ~U[2026-06-09 09:00:00Z])
    test_case_ids = Enum.map(1..4001, fn _ -> Ecto.UUID.generate() end)
    test_pid = self()

    expect(ClickHouseRepo, :all, fn _query ->
      test_case_ids
    end)

    expect(FlakyTestsMonitor, :evaluate, 5, fn ^automation, chunk ->
      send(test_pid, {:monitor_chunk_size, length(chunk)})
      %{triggered: [], all: chunk}
    end)

    expect(Automations, :list_active_alert_events, fn alert, ids ->
      assert alert.id == automation.id
      send(test_pid, {:active_events_size, length(ids)})
      []
    end)

    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    assert {:snooze, 0} = run_recent_test_case_runs(automation.id)

    assert_receive {:monitor_chunk_size, 1000}
    assert_receive {:monitor_chunk_size, 1000}
    assert_receive {:monitor_chunk_size, 1000}
    assert_receive {:monitor_chunk_size, 1000}
    assert_receive {:monitor_chunk_size, 1}
    # The monitor still reads a range at a time so ClickHouse can prune between
    # ranges, but the ledger is read once for their union rather than per range.
    assert_receive {:active_events_size, 4001}

    assert {:ok, updated} = Automations.get_alert(automation.id)
    assert updated.last_scoped_evaluation_inserted_at == ~U[2026-06-09 09:15:00Z]
  end

  test "ingestion-driven job no-ops when the alert is disabled" do
    automation = AutomationsFixtures.automation_alert_fixture()

    assert {:ok, disabled} = Automations.update_alert(automation, %{enabled: false})

    reject(&ClickHouseRepo.all/1)
    reject(&FlakyTestsMonitor.evaluate/1)
    reject(&FlakyTestsMonitor.evaluate/2)
    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    assert :ok = run_recent_test_case_runs(disabled.id)
  end

  test "skips test cases that already have an active alert" do
    automation = AutomationsFixtures.automation_alert_fixture()
    already = Ecto.UUID.generate()

    expect(FlakyTestsMonitor, :evaluate, fn _automation ->
      %{triggered: [already], all: [already]}
    end)

    expect(Automations, :list_active_alert_events, fn _id ->
      [%{test_case_id: already, triggered_at: NaiveDateTime.utc_now()}]
    end)

    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    assert :ok = run(automation.id)
  end

  test "executes recovery actions and resolves alert when condition clears" do
    automation =
      AutomationsFixtures.automation_alert_fixture(
        recovery_enabled: true,
        recovery_config: %{"window_type" => "last_days", "window" => "1d"},
        recovery_actions: [%{"type" => "change_state", "state" => "enabled"}]
      )

    recovered_id = Ecto.UUID.generate()

    expect(FlakyTestsMonitor, :evaluate, fn _automation ->
      %{triggered: [], all: [recovered_id]}
    end)

    triggered_long_ago = NaiveDateTime.add(NaiveDateTime.utc_now(), -3, :day)

    expect(Automations, :list_active_alert_events, fn _id ->
      [%{test_case_id: recovered_id, triggered_at: triggered_long_ago}]
    end)

    expected_entity = %{type: :test_case, id: recovered_id}

    expect(ActionExecutor, :execute_actions, fn actions, ^automation, ^expected_entity, :recovered ->
      assert actions == automation.recovery_actions
      :ok
    end)

    expect(Automations, :create_alert_event, fn %{
                                                  alert_id: id,
                                                  test_case_id: ^recovered_id,
                                                  status: "recovered"
                                                } ->
      assert id == automation.id
      :ok
    end)

    assert :ok = run(automation.id)
  end

  test "re-arms without running recovery actions when the state no longer matches the filter" do
    # A test the automation skipped was manually moved to muted, so it no
    # longer matches the recovery filter ("skipped"). Recovery must leave it
    # alone, but the alert still re-arms once the dwell elapses — otherwise it
    # latches and can never trigger again for that test.
    automation =
      AutomationsFixtures.automation_alert_fixture(
        recovery_enabled: true,
        recovery_config: %{"window_type" => "last_days", "window" => "1d", "states" => ["skipped"]},
        recovery_actions: [%{"type" => "change_state", "state" => "enabled"}]
      )

    recovered_id = Ecto.UUID.generate()

    expect(FlakyTestsMonitor, :evaluate, fn _automation ->
      %{triggered: [], all: [recovered_id]}
    end)

    expect(Automations, :list_active_alert_events, fn _id ->
      [%{test_case_id: recovered_id, triggered_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3, :day)}]
    end)

    expect(Tests, :get_test_case_states, fn project_id, [^recovered_id] ->
      assert project_id == automation.project_id
      %{recovered_id => %{state: "muted", is_flaky: true}}
    end)

    # No recovery actions run (the test was manually moved out of the filter),
    # but the alert re-arms so it can fire again later.
    expect(ActionExecutor, :execute_actions, fn actions, ^automation, %{type: :test_case, id: ^recovered_id}, _phase ->
      assert actions == []
      :ok
    end)

    expect(Automations, :create_alert_event, fn %{test_case_id: ^recovered_id, status: "recovered"} -> :ok end)

    assert :ok = run(automation.id)
  end

  test "does not run recovery actions when window has not elapsed" do
    automation =
      AutomationsFixtures.automation_alert_fixture(
        recovery_enabled: true,
        recovery_config: %{"window_type" => "last_days", "window" => "14d"}
      )

    recovered_id = Ecto.UUID.generate()

    expect(FlakyTestsMonitor, :evaluate, fn _automation ->
      %{triggered: [], all: [recovered_id]}
    end)

    triggered_recently = NaiveDateTime.add(NaiveDateTime.utc_now(), -1, :day)

    expect(Automations, :list_active_alert_events, fn _id ->
      [%{test_case_id: recovered_id, triggered_at: triggered_recently}]
    end)

    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    assert :ok = run(automation.id)
  end

  test "rolling recovery fires when enough new runs have followed the trigger" do
    automation =
      AutomationsFixtures.automation_alert_fixture(
        recovery_enabled: true,
        recovery_config: %{"window_type" => "rolling", "rolling_window_size" => 5},
        recovery_actions: [%{"type" => "change_state", "state" => "enabled"}]
      )

    recovered_id = Ecto.UUID.generate()

    expect(FlakyTestsMonitor, :evaluate, fn _automation ->
      %{triggered: [], all: [recovered_id]}
    end)

    expect(Automations, :list_active_alert_events, fn _id ->
      [%{test_case_id: recovered_id, triggered_at: NaiveDateTime.utc_now()}]
    end)

    # 7 runs have happened since the trigger, exceeds the rolling window of 5.
    expect(ClickHouseRepo, :all, fn _query, _opts -> [{recovered_id, 7}] end)

    expected_entity = %{type: :test_case, id: recovered_id}
    expect(ActionExecutor, :execute_actions, fn _actions, ^automation, ^expected_entity, _phase -> :ok end)

    expect(Automations, :create_alert_event, fn %{
                                                  alert_id: id,
                                                  test_case_id: ^recovered_id,
                                                  status: "recovered"
                                                } ->
      assert id == automation.id
      :ok
    end)

    assert :ok = run(automation.id)
  end

  test "rolling recovery holds off until enough runs have followed the trigger" do
    automation =
      AutomationsFixtures.automation_alert_fixture(
        recovery_enabled: true,
        recovery_config: %{"window_type" => "rolling", "rolling_window_size" => 5}
      )

    recovered_id = Ecto.UUID.generate()

    expect(FlakyTestsMonitor, :evaluate, fn _automation ->
      %{triggered: [], all: [recovered_id]}
    end)

    expect(Automations, :list_active_alert_events, fn _id ->
      [%{test_case_id: recovered_id, triggered_at: NaiveDateTime.utc_now()}]
    end)

    # Only 2 runs since the trigger — below the rolling window of 5, so recovery
    # should not fire.
    expect(ClickHouseRepo, :all, fn _query, _opts -> [{recovered_id, 2}] end)

    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    assert :ok = run(automation.id)
  end

  test "rolling recovery issues a single batched query for many active events" do
    automation =
      AutomationsFixtures.automation_alert_fixture(
        recovery_enabled: true,
        recovery_config: %{"window_type" => "rolling", "rolling_window_size" => 5}
      )

    ids = Enum.map(1..3, fn _ -> Ecto.UUID.generate() end)

    expect(FlakyTestsMonitor, :evaluate, fn _automation ->
      %{triggered: [], all: ids}
    end)

    expect(Automations, :list_active_alert_events, fn _id ->
      Enum.map(ids, fn id -> %{test_case_id: id, triggered_at: NaiveDateTime.utc_now()} end)
    end)

    # A single batched query regardless of candidate count — no N+1.
    expect(ClickHouseRepo, :all, 1, fn _query, _opts -> [] end)

    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    assert :ok = run(automation.id)
  end

  test "rolling recovery fires only for candidates with enough runs since their own trigger" do
    automation =
      AutomationsFixtures.automation_alert_fixture(
        recovery_enabled: true,
        recovery_config: %{"window_type" => "rolling", "rolling_window_size" => 5},
        recovery_actions: [%{"type" => "change_state", "state" => "enabled"}]
      )

    [ready_id, not_ready_id] = Enum.map(1..2, fn _ -> Ecto.UUID.generate() end)

    expect(FlakyTestsMonitor, :evaluate, fn _automation ->
      %{triggered: [], all: [ready_id, not_ready_id]}
    end)

    expect(Automations, :list_active_alert_events, fn _id ->
      now = NaiveDateTime.utc_now()

      [
        %{test_case_id: ready_id, triggered_at: now},
        %{test_case_id: not_ready_id, triggered_at: now}
      ]
    end)

    # The aggregated query returns a per-candidate count: ready_id cleared the
    # rolling window of 5, not_ready_id did not.
    expect(ClickHouseRepo, :all, fn _query, _opts -> [{ready_id, 6}, {not_ready_id, 3}] end)

    expected_entity = %{type: :test_case, id: ready_id}
    expect(ActionExecutor, :execute_actions, fn _actions, ^automation, ^expected_entity, _phase -> :ok end)

    expect(Automations, :create_alert_event, fn %{test_case_id: ^ready_id, status: "recovered"} -> :ok end)

    assert :ok = run(automation.id)
  end

  test "rolling recovery counts only runs after each candidate's own trigger (real ClickHouse)" do
    project = ProjectsFixtures.project_fixture()

    automation =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        recovery_enabled: true,
        recovery_config: %{"window_type" => "rolling", "rolling_window_size" => 3},
        recovery_actions: [%{"type" => "change_state", "state" => "enabled"}]
      )

    ready_id = UUIDv7.generate()
    not_ready_id = UUIDv7.generate()
    base = NaiveDateTime.utc_now()
    ready_triggered_at = base
    not_ready_triggered_at = NaiveDateTime.add(base, 10, :second)

    insert_test_case_runs([
      # ready_id: a pre-trigger run that must be ignored, then 4 post-trigger
      # runs that clear the rolling window of 3.
      run_attrs(project.id, ready_id, NaiveDateTime.add(base, -5, :second)),
      run_attrs(project.id, ready_id, NaiveDateTime.add(base, 1, :second)),
      run_attrs(project.id, ready_id, NaiveDateTime.add(base, 2, :second)),
      run_attrs(project.id, ready_id, NaiveDateTime.add(base, 3, :second)),
      run_attrs(project.id, ready_id, NaiveDateTime.add(base, 4, :second)),
      # not_ready_id: 3 runs after the batch's earliest trigger but before this
      # candidate's own trigger, and only 1 run after its own trigger.
      run_attrs(project.id, not_ready_id, NaiveDateTime.add(base, 5, :second)),
      run_attrs(project.id, not_ready_id, NaiveDateTime.add(base, 6, :second)),
      run_attrs(project.id, not_ready_id, NaiveDateTime.add(base, 7, :second)),
      run_attrs(project.id, not_ready_id, NaiveDateTime.add(base, 11, :second))
    ])

    expect(FlakyTestsMonitor, :evaluate, fn _automation -> %{triggered: []} end)

    expect(Automations, :list_active_alert_events, fn _id ->
      [
        %{test_case_id: ready_id, triggered_at: ready_triggered_at},
        %{test_case_id: not_ready_id, triggered_at: not_ready_triggered_at}
      ]
    end)

    expected_entity = %{type: :test_case, id: ready_id}
    expect(ActionExecutor, :execute_actions, fn _actions, ^automation, ^expected_entity, _phase -> :ok end)
    expect(Automations, :create_alert_event, fn %{test_case_id: ^ready_id, status: "recovered"} -> :ok end)

    assert :ok = run(automation.id)
  end

  test "rolling recovery ignores correlated runner crashes (real ClickHouse)" do
    project = ProjectsFixtures.project_fixture()

    automation =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        recovery_enabled: true,
        recovery_config: %{"window_type" => "rolling", "rolling_window_size" => 3},
        recovery_actions: [%{"type" => "change_state", "state" => "enabled"}]
      )

    test_case_id = UUIDv7.generate()
    base = NaiveDateTime.utc_now()

    insert_test_case_runs([
      run_attrs(project.id, test_case_id, NaiveDateTime.add(base, 1, :second)),
      run_attrs(project.id, test_case_id, NaiveDateTime.add(base, 2, :second)),
      run_attrs(project.id, test_case_id, NaiveDateTime.add(base, 3, :second),
        is_flakiness_excluded: true,
        status: "failure"
      )
    ])

    expect(FlakyTestsMonitor, :evaluate, fn _ -> %{triggered: []} end)

    expect(Automations, :list_active_alert_events, fn _ ->
      [%{test_case_id: test_case_id, triggered_at: base}]
    end)

    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)
    assert :ok = run(automation.id)
  end

  test "rolling recovery counts raw runs without clamping (real ClickHouse)" do
    project = ProjectsFixtures.project_fixture()

    automation =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        recovery_enabled: true,
        recovery_config: %{"window_type" => "rolling", "rolling_window_size" => 76},
        recovery_actions: [%{"type" => "change_state", "state" => "enabled"}]
      )

    ready_id = UUIDv7.generate()
    not_ready_id = UUIDv7.generate()
    base = NaiveDateTime.utc_now()
    corrected_run_id = UUIDv7.generate()

    ready_distinct_runs =
      Enum.map(1..76, fn offset ->
        overrides = if offset == 76, do: [id: corrected_run_id], else: []
        run_attrs(project.id, ready_id, NaiveDateTime.add(base, offset, :second), overrides)
      end)

    correction_rows =
      Enum.map(1..50, fn _correction ->
        run_attrs(
          project.id,
          ready_id,
          NaiveDateTime.add(base, 76, :second),
          id: corrected_run_id,
          is_flaky: true
        )
      end)

    not_ready_runs =
      Enum.map(1..75, fn offset ->
        run_attrs(project.id, not_ready_id, NaiveDateTime.add(base, offset, :second))
      end)

    insert_test_case_runs(ready_distinct_runs ++ correction_rows ++ not_ready_runs)

    expect(FlakyTestsMonitor, :evaluate, fn _automation -> %{triggered: []} end)

    expect(Automations, :list_active_alert_events, fn _id ->
      [
        %{test_case_id: ready_id, triggered_at: base},
        %{test_case_id: not_ready_id, triggered_at: base}
      ]
    end)

    expected_entity = %{type: :test_case, id: ready_id}
    expect(ActionExecutor, :execute_actions, fn _actions, ^automation, ^expected_entity, _phase -> :ok end)
    expect(Automations, :create_alert_event, fn %{test_case_id: ^ready_id, status: "recovered"} -> :ok end)

    assert :ok = run(automation.id)
  end

  test "no-new-matches recovery unmutes after a quiet period while older flakes are still in the trigger window (real ClickHouse)" do
    # The Pinterest trap: experiment-branch flakes mute a test, and the 30-day
    # trigger window keeps matching long after they stop, so recovery that
    # waits for the condition to clear never fires. This condition recovers
    # once the recovery window passes without a new flake, and after that only
    # a new flake mutes the test again.
    project = ProjectsFixtures.project_fixture()
    test_pid = self()

    automation =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        monitor_type: "flaky_run_count",
        trigger_config: %{"threshold" => 1, "window_type" => "last_days", "window" => "30d"},
        trigger_actions: [%{"type" => "change_state", "state" => "muted"}],
        recovery_enabled: true,
        recovery_config: %{"window_type" => "rolling", "rolling_window_size" => 3, "condition" => "no_new_matches"},
        recovery_actions: [%{"type" => "change_state", "state" => "enabled"}]
      )

    stub(ActionExecutor, :execute_actions, fn actions, _alert, %{id: id}, _phase ->
      if actions != [], do: send(test_pid, {:actions, id, actions})
      :ok
    end)

    test_case_id = UUIDv7.generate()
    passing = fn ran_at -> run_attrs(project.id, test_case_id, ran_at) end
    flaky = fn ran_at -> run_attrs(project.id, test_case_id, ran_at, git_branch: "experiment", is_flaky: true) end

    # Every read of the clock advances it, so each run is dated after the
    # trigger or recovery stamped before it was reported and before the next.
    clock = start_supervised!({Agent, fn -> NaiveDateTime.utc_now() end})

    stub(NaiveDateTime, :utc_now, fn ->
      Agent.get_and_update(clock, fn now ->
        next = NaiveDateTime.add(now, 1, :millisecond)
        {next, next}
      end)
    end)

    report = fn runs -> runs |> Enum.map(& &1.(NaiveDateTime.utc_now())) |> insert_test_case_runs() end

    report.([passing, passing, flaky])

    assert :ok = run(automation.id)
    assert_received {:actions, ^test_case_id, [%{"state" => "muted"}]}

    # Three runs since the mute, but a flake among them restarts the quiet
    # period, leaving only two after it.
    report.([passing, flaky, passing, passing])

    assert :ok = run(automation.id)
    refute_received {:actions, _, _}

    report.([passing])

    assert :ok = run(automation.id)
    assert_received {:actions, ^test_case_id, [%{"state" => "enabled"}]}

    # Both flakes are still inside the 30-day trigger window, but they predate
    # the recovery, so they must not mute the test again.
    assert :ok = run(automation.id)
    refute_received {:actions, _, _}

    report.([flaky])

    assert :ok = run(automation.id)
    assert_received {:actions, ^test_case_id, [%{"state" => "muted"}]}
  end

  test "no-new-matches recovery over days restarts on failures in the alert's own branch scope (real ClickHouse)" do
    project = ProjectsFixtures.project_fixture()

    automation =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        monitor_type: "reliability_rate",
        trigger_config: %{"threshold" => 90, "window_type" => "last_days", "window" => "30d"},
        recovery_enabled: true,
        recovery_config: %{"window_type" => "last_days", "window" => "1d", "condition" => "no_new_matches"},
        recovery_actions: [%{"type" => "change_state", "state" => "enabled"}]
      )

    now = NaiveDateTime.utc_now()
    failed_on_pull_request_id = UUIDv7.generate()
    failed_recently_id = UUIDv7.generate()
    failed_earlier_id = UUIDv7.generate()
    ids = [failed_on_pull_request_id, failed_recently_id, failed_earlier_id]

    insert_test_case_runs([
      # Reliability measures the default branch, so a pull-request failure is
      # not a new matching run.
      run_attrs(project.id, failed_on_pull_request_id, NaiveDateTime.add(now, -12, :hour),
        git_branch: "feature",
        status: 1
      ),
      run_attrs(project.id, failed_recently_id, NaiveDateTime.add(now, -12, :hour), is_default_branch: true, status: 1),
      run_attrs(project.id, failed_earlier_id, NaiveDateTime.add(now, -2, :day), is_default_branch: true, status: 1)
    ])

    # All three still match the trigger; the condition need not clear.
    expect(FlakyTestsMonitor, :evaluate_by_reliability_rate, fn _automation -> %{triggered: ids} end)
    stub(FlakyTestsMonitor, :measurable_test_case_ids, fn _automation, candidate_ids -> candidate_ids end)

    expect(Automations, :list_active_alert_events, fn _id ->
      Enum.map(ids, &%{test_case_id: &1, triggered_at: NaiveDateTime.add(now, -3, :day)})
    end)

    test_pid = self()

    stub(ActionExecutor, :execute_actions, fn _actions, _alert, %{id: id}, _phase ->
      send(test_pid, {:recovered, id})
      :ok
    end)

    stub(Automations, :create_alert_event, fn _attrs -> :ok end)

    assert :ok = run(automation.id)

    assert_received {:recovered, ^failed_on_pull_request_id}
    assert_received {:recovered, ^failed_earlier_id}
    refute_received {:recovered, ^failed_recently_id}
  end

  test "re-arms a cleared test case immediately, without recovery actions, when recovery is disabled" do
    automation =
      AutomationsFixtures.automation_alert_fixture(
        recovery_enabled: false,
        recovery_actions: [%{"type" => "change_state", "state" => "enabled"}]
      )

    recovered_id = Ecto.UUID.generate()

    expect(FlakyTestsMonitor, :evaluate, fn _automation ->
      %{triggered: []}
    end)

    # Just triggered — with recovery off there is no dwell, so it re-arms as
    # soon as the condition clears, no matter how recent the trigger is.
    triggered_just_now = NaiveDateTime.utc_now()

    expect(Automations, :list_active_alert_events, fn _id ->
      [%{test_case_id: recovered_id, triggered_at: triggered_just_now}]
    end)

    # The opt-in undo actions are withheld (empty list) even though the alert
    # defines recovery_actions, because recovery is disabled.
    expect(ActionExecutor, :execute_actions, fn actions, ^automation, %{type: :test_case, id: ^recovered_id}, _phase ->
      assert actions == []
      :ok
    end)

    # Re-arm bookkeeping happens so the alert can fire again later.
    expect(Automations, :create_alert_event, fn %{
                                                  alert_id: id,
                                                  test_case_id: ^recovered_id,
                                                  status: "recovered"
                                                } ->
      assert id == automation.id
      :ok
    end)

    assert :ok = run(automation.id)
  end

  test "never consults a persisted recovery_config when recovery is disabled" do
    # `Alert.changeset` only validates recovery_config when recovery is enabled,
    # so a disabled alert can carry a stale rolling window. The disabled path
    # re-arms directly and must never reach filter_recovered_candidates, so the
    # rolling runs-since-trigger query is never issued.
    automation =
      AutomationsFixtures.automation_alert_fixture(
        recovery_enabled: false,
        recovery_config: %{"window_type" => "rolling", "rolling_window_size" => 1000, "states" => ["skipped"]}
      )

    recovered_id = Ecto.UUID.generate()

    expect(FlakyTestsMonitor, :evaluate, fn _automation ->
      %{triggered: []}
    end)

    expect(Automations, :list_active_alert_events, fn _id ->
      [%{test_case_id: recovered_id, triggered_at: NaiveDateTime.utc_now()}]
    end)

    # No dwell evaluation at all on the disabled path → no runs-since-trigger
    # query or state lookup, proving the stale recovery config is ignored.
    reject(&ClickHouseRepo.all/1)
    reject(&Tests.get_test_case_states/2)

    expect(ActionExecutor, :execute_actions, fn actions, ^automation, %{type: :test_case, id: ^recovered_id}, _phase ->
      assert actions == []
      :ok
    end)

    expect(Automations, :create_alert_event, fn %{test_case_id: ^recovered_id, status: "recovered"} -> :ok end)

    assert :ok = run(automation.id)
  end

  test "test_updated alerts skip recovery bookkeeping even with stale active triggered events" do
    # A monitor-type change to test_updated can leave `triggered` events behind.
    # Event-driven monitors have no recovery semantics, so those must never get
    # a `recovered` event appended.
    automation =
      AutomationsFixtures.automation_alert_fixture(
        monitor_type: "test_updated",
        trigger_config: %{"events" => ["marked_flaky"]}
      )

    stale_id = Ecto.UUID.generate()

    expect(Automations, :list_active_alert_events, fn _id ->
      [%{test_case_id: stale_id, triggered_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -30, :day)}]
    end)

    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    assert :ok = run(automation.id)
  end

  test "no-ops for event-driven test_updated alerts without invoking the monitor" do
    automation =
      AutomationsFixtures.automation_alert_fixture(
        monitor_type: "test_updated",
        trigger_config: %{"events" => ["marked_flaky"]}
      )

    reject(&FlakyTestsMonitor.evaluate/1)
    reject(&FlakyTestsMonitor.evaluate_by_run_count/1)
    reject(&FlakyTestsMonitor.evaluate_by_reliability_rate/1)
    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    expect(Automations, :list_active_alert_events, fn _id -> [] end)

    assert :ok = run(automation.id)
  end

  describe "baseline establishment" do
    test "a failed backlog action does not prevent recovery from an earlier generation" do
      automation =
        AutomationsFixtures.automation_alert_fixture(
          recovery_enabled: true,
          recovery_config: %{"window_type" => "last_days", "window" => "1d"},
          recovery_actions: [%{"type" => "change_state", "state" => "enabled"}],
          trigger_actions: [%{"type" => "send_slack", "channel" => "archived-channel", "message" => "Matching test"}]
        )

      recovering = IngestRepo.insert!(RunsFixtures.test_case_fixture(project_id: automation.project_id, state: "muted"))

      matching =
        Enum.map(1..2, fn _ ->
          IngestRepo.insert!(RunsFixtures.test_case_fixture(project_id: automation.project_id))
        end)

      [failing_id, successful_id] = Enum.sort(Enum.map(matching, & &1.id))
      old_time = NaiveDateTime.add(NaiveDateTime.utc_now(), -3, :day)

      Automations.create_alert_event(%{
        alert_id: automation.id,
        test_case_id: recovering.id,
        baseline_generation: automation.baseline_generation,
        status: "triggered",
        triggered_at: old_time,
        inserted_at: old_time
      })

      {:ok, requested} =
        Automations.update_alert(automation, %{
          trigger_config: Map.put(automation.trigger_config, "apply_actions_to_existing_matches", true)
        })

      stub(FlakyTestsMonitor, :evaluate, fn _, ids ->
        %{triggered: Enum.filter(ids, &(&1 in [failing_id, successful_id]))}
      end)

      stub(FlakyTestsMonitor, :evaluate, fn _ -> %{triggered: [failing_id, successful_id]} end)
      stub(FlakyTestsMonitor, :measurable_test_case_ids, fn _, ids -> ids end)
      test_pid = self()

      stub(ActionExecutor, :execute_actions, fn actions, _, %{id: id}, _phase ->
        send(test_pid, {:action, id, actions})
        if id == failing_id, do: {:error, :channel_not_found}, else: :ok
      end)

      assert :ok = run(requested.id)
      assert Repo.reload!(requested).baseline_established_at
      assert_received {:action, ^failing_id, _}
      assert_received {:action, ^successful_id, _}
      assert Enum.any?(Automations.list_active_alert_events(requested.id), &(&1.test_case_id == recovering.id))

      assert :ok = run(requested.id)
      recovering_id = recovering.id
      recovery_actions = requested.recovery_actions
      assert_received {:action, ^recovering_id, ^recovery_actions}
      refute Enum.any?(Automations.list_active_alert_events(requested.id), &(&1.test_case_id == recovering.id))
      assert [%{test_case_id: ^successful_id}] = Automations.list_active_alert_events(requested.id)
    end

    test "Slack actions require a fresh opt-in after condition or action edits" do
      config = %{"threshold" => 10, "window_type" => "last_days", "window" => "30d"}
      actions = [%{"type" => "send_slack", "channel" => "test-channel", "message" => "Matching test"}]

      automation =
        AutomationsFixtures.automation_alert_fixture(
          baseline_established_at: nil,
          trigger_config: Map.put(config, "apply_actions_to_existing_matches", true),
          trigger_actions: actions
        )

      test_case = RunsFixtures.test_case_fixture(project_id: automation.project_id)
      IngestRepo.insert!(test_case)
      id = test_case.id
      stub(FlakyTestsMonitor, :evaluate, fn _alert, _ids -> %{triggered: [id]} end)
      stub(FlakyTestsMonitor, :evaluate, fn _alert -> %{triggered: [id]} end)
      test_pid = self()

      stub(ActionExecutor, :execute_actions, fn actions, _alert, %{id: ^id}, _phase ->
        send(test_pid, {:executed, actions})
        :ok
      end)

      assert :ok = run(automation.id)
      assert_received {:executed, ^actions}
      refute Repo.reload!(automation).trigger_config["apply_actions_to_existing_matches"]

      {:ok, edited} = Automations.update_alert(automation, %{trigger_config: Map.put(config, "threshold", 20)})
      assert :ok = run(edited.id)
      refute_received {:executed, _}

      edited_actions = [%{"type" => "send_slack", "channel" => "test-channel", "message" => "Updated message"}]
      {:ok, edited} = Automations.update_alert(edited, %{trigger_actions: edited_actions})
      assert :ok = run(edited.id)
      refute_received {:executed, _}

      {:ok, requested} =
        Automations.update_alert(edited, %{
          trigger_config: Map.put(edited.trigger_config, "apply_actions_to_existing_matches", true)
        })

      assert :ok = run(requested.id)
      assert_received {:executed, ^edited_actions}
      assert :ok = run(requested.id)
      refute_received {:executed, _}
    end

    test "opting in recovers the backlog from a silent baseline without repeating actions" do
      automation =
        AutomationsFixtures.automation_alert_fixture(
          baseline_established_at: nil,
          monitor_type: "reliability_rate",
          trigger_config: %{
            "threshold" => 100,
            "comparison" => "gte",
            "window_type" => "rolling",
            "rolling_window_size" => 500,
            "states" => ["muted"]
          },
          trigger_actions: [
            %{"type" => "change_state", "state" => "enabled"},
            %{"type" => "remove_label", "label" => "flaky"}
          ]
        )

      test_case = RunsFixtures.test_case_fixture(project_id: automation.project_id, state: "muted", is_flaky: true)
      IngestRepo.insert!(test_case)
      id = test_case.id
      stub(FlakyTestsMonitor, :evaluate_by_reliability_rate, fn _alert, _ids -> %{triggered: [id]} end)
      stub(FlakyTestsMonitor, :evaluate_by_reliability_rate, fn _alert -> %{triggered: [id]} end)

      assert :ok = run(automation.id)
      assert [%{test_case_id: ^id}] = Automations.list_active_alert_events(automation.id)
      assert %{^id => %{state: "muted", is_flaky: true}} = Tests.get_test_case_states(automation.project_id, [id])

      {:ok, opted_in} =
        Automations.update_alert(automation, %{
          trigger_config: Map.put(automation.trigger_config, "apply_actions_to_existing_matches", true)
        })

      assert :ok = run(automation.id)
      completed = Repo.reload!(opted_in)
      assert completed.baseline_established_at
      refute completed.trigger_config["apply_actions_to_existing_matches"]
      assert [%{test_case_id: ^id}] = Automations.list_active_alert_events(automation.id)
      assert %{^id => %{state: "enabled", is_flaky: false}} = Tests.get_test_case_states(automation.project_id, [id])

      reject(&ActionExecutor.execute_actions/4)
      assert :ok = run(automation.id)
    end

    test "opted-in baselines apply trigger actions to qualifying current matches" do
      automation =
        AutomationsFixtures.automation_alert_fixture(
          baseline_established_at: nil,
          trigger_config: %{
            "threshold" => 100,
            "window_type" => "rolling",
            "rolling_window_size" => 500,
            "states" => ["muted"],
            "apply_actions_to_existing_matches" => true
          },
          monitor_type: "reliability_rate",
          trigger_actions: [
            %{"type" => "change_state", "state" => "enabled"},
            %{"type" => "remove_label", "label" => "flaky"}
          ]
        )

      [muted, skipped] = [Ecto.UUID.generate(), Ecto.UUID.generate()]

      expect(FlakyTestsMonitor, :evaluate_by_reliability_rate, fn ^automation, [^muted, ^skipped] ->
        %{triggered: [muted, skipped]}
      end)

      expect(Tests, :get_test_case_states, fn _project_id, [^muted, ^skipped] ->
        %{muted => %{state: "muted"}, skipped => %{state: "skipped"}}
      end)

      expect(Automations, :establish_alert_baseline, fn ^automation, evaluate_batch, apply_match ->
        assert evaluate_batch.([muted, skipped]) == [muted]
        assert :ok = apply_match.(automation, muted)
        :ok
      end)

      expect(ActionExecutor, :execute_actions, fn actions, ^automation, %{type: :test_case, id: ^muted}, _phase ->
        assert actions == automation.trigger_actions
        :ok
      end)

      assert :ok = run(automation.id)
    end

    test "first evaluation records the matching set silently and stamps baseline_established_at" do
      automation = AutomationsFixtures.automation_alert_fixture(baseline_established_at: nil)

      [tc1, tc2] = [Ecto.UUID.generate(), Ecto.UUID.generate()]

      expect(FlakyTestsMonitor, :evaluate, fn _automation, [^tc1, ^tc2] ->
        %{triggered: [tc1, tc2], all: [tc1, tc2]}
      end)

      # No trigger actions on the baseline path.
      reject(&ActionExecutor.execute_actions/4)

      expect(Automations, :establish_alert_baseline, fn ^automation, evaluate_batch ->
        assert evaluate_batch.([tc1, tc2]) == [tc1, tc2]
        :ok
      end)

      assert :ok = run(automation.id)
    end

    test "subsequent evaluations after the baseline fire on transitions only" do
      automation = AutomationsFixtures.automation_alert_fixture()
      newcomer = Ecto.UUID.generate()
      already = Ecto.UUID.generate()

      expect(FlakyTestsMonitor, :evaluate, fn _automation ->
        %{triggered: [already, newcomer], all: [already, newcomer]}
      end)

      expect(Automations, :list_active_alert_events, fn _id ->
        [%{test_case_id: already, triggered_at: NaiveDateTime.utc_now()}]
      end)

      expected_entity = %{type: :test_case, id: newcomer}

      expect(ActionExecutor, :execute_actions, fn _actions, ^automation, ^expected_entity, _phase -> :ok end)

      expect(Automations, :create_alert_event, fn %{
                                                    alert_id: id,
                                                    test_case_id: ^newcomer,
                                                    status: "triggered"
                                                  } ->
        assert id == automation.id
        :ok
      end)

      reject(&Automations.update_alert/2)

      assert :ok = run(automation.id)
    end
  end

  describe "default-branch validation gate" do
    test "skips trigger actions for a test case with no successful default-branch run" do
      automation =
        AutomationsFixtures.automation_alert_fixture(trigger_actions: [%{"type" => "change_state", "state" => "muted"}])

      new_test_id = Ecto.UUID.generate()

      expect(FlakyTestsMonitor, :evaluate, fn _automation ->
        %{triggered: [new_test_id], all: [new_test_id]}
      end)

      expect(Tests, :test_case_ids_with_successful_default_branch_run, fn _project_id, [^new_test_id], _branch ->
        []
      end)

      expect(Automations, :list_active_alert_events, fn _id -> [] end)

      reject(&ActionExecutor.execute_actions/4)
      reject(&Automations.create_alert_event/1)

      assert :ok = run(automation.id)
    end

    test "fires only for validated test cases when the triggered set mixes new and validated tests" do
      automation =
        AutomationsFixtures.automation_alert_fixture(trigger_actions: [%{"type" => "change_state", "state" => "muted"}])

      validated_id = Ecto.UUID.generate()
      new_test_id = Ecto.UUID.generate()

      expect(FlakyTestsMonitor, :evaluate, fn _automation ->
        %{triggered: [validated_id, new_test_id], all: [validated_id, new_test_id]}
      end)

      expect(Tests, :test_case_ids_with_successful_default_branch_run, fn _project_id, ids, _branch ->
        assert validated_id in ids
        assert new_test_id in ids
        [validated_id]
      end)

      expect(Automations, :list_active_alert_events, fn _id -> [] end)

      expected_entity = %{type: :test_case, id: validated_id}
      expect(ActionExecutor, :execute_actions, fn _actions, ^automation, ^expected_entity, _phase -> :ok end)

      expect(Automations, :create_alert_event, fn %{test_case_id: ^validated_id, status: "triggered"} -> :ok end)

      assert :ok = run(automation.id)
    end

    test "baseline establishment excludes test cases not validated on the default branch" do
      automation = AutomationsFixtures.automation_alert_fixture(baseline_established_at: nil)

      validated_id = Ecto.UUID.generate()
      new_test_id = Ecto.UUID.generate()

      expect(FlakyTestsMonitor, :evaluate, fn _automation, [^validated_id, ^new_test_id] ->
        %{triggered: [validated_id, new_test_id], all: [validated_id, new_test_id]}
      end)

      expect(Tests, :test_case_ids_with_successful_default_branch_run, fn _project_id, _ids, _branch ->
        [validated_id]
      end)

      expect(Automations, :establish_alert_baseline, fn ^automation, evaluate_batch ->
        assert evaluate_batch.([validated_id, new_test_id]) == [validated_id]
        :ok
      end)

      reject(&ActionExecutor.execute_actions/4)

      assert :ok = run(automation.id)
    end
  end

  test "dispatches lt-comparison alerts to the metric's evaluator" do
    automation =
      AutomationsFixtures.automation_alert_fixture(
        monitor_type: "flaky_run_count",
        trigger_config: %{"threshold" => 1, "window_type" => "last_days", "window" => "30d", "comparison" => "lt"},
        trigger_actions: [%{"type" => "remove_label", "label" => "flaky"}]
      )

    cleanup_id = Ecto.UUID.generate()

    reject(&FlakyTestsMonitor.evaluate/1)

    expect(FlakyTestsMonitor, :evaluate_by_run_count, fn ^automation ->
      %{triggered: [cleanup_id], all: [cleanup_id]}
    end)

    expect(Automations, :list_active_alert_events, fn _id -> [] end)

    expected_entity = %{type: :test_case, id: cleanup_id}

    expect(ActionExecutor, :execute_actions, fn actions, ^automation, ^expected_entity, _phase ->
      assert actions == automation.trigger_actions
      :ok
    end)

    expect(Automations, :create_alert_event, fn %{
                                                  alert_id: id,
                                                  test_case_id: ^cleanup_id,
                                                  status: "triggered"
                                                } ->
      assert id == automation.id
      :ok
    end)

    assert :ok = run(automation.id)
  end

  test "dispatches reliability-rate alerts to the reliability evaluator" do
    automation =
      AutomationsFixtures.automation_alert_fixture(
        monitor_type: "reliability_rate",
        trigger_config: %{"threshold" => 90, "window_type" => "last_days", "window" => "30d", "comparison" => "lt"},
        trigger_actions: [%{"type" => "change_state", "state" => "muted"}]
      )

    unreliable_id = Ecto.UUID.generate()

    reject(&FlakyTestsMonitor.evaluate/1)
    reject(&FlakyTestsMonitor.evaluate_by_run_count/1)

    expect(FlakyTestsMonitor, :evaluate_by_reliability_rate, fn ^automation ->
      %{triggered: [unreliable_id], all: [unreliable_id]}
    end)

    expect(Automations, :list_active_alert_events, fn _id -> [] end)

    expected_entity = %{type: :test_case, id: unreliable_id}

    expect(ActionExecutor, :execute_actions, fn actions, ^automation, ^expected_entity, _phase ->
      assert actions == automation.trigger_actions
      :ok
    end)

    expect(Automations, :create_alert_event, fn %{
                                                  alert_id: id,
                                                  test_case_id: ^unreliable_id,
                                                  status: "triggered"
                                                } ->
      assert id == automation.id
      :ok
    end)

    assert :ok = run(automation.id)
  end

  defp insert_test_case_runs(rows), do: IngestRepo.insert_all(TestCaseRun, rows)

  defp run_attrs(project_id, test_case_id, ran_at, overrides \\ []) do
    Map.merge(
      %{
        id: UUIDv7.generate(),
        test_run_id: UUIDv7.generate(),
        test_module_run_id: UUIDv7.generate(),
        test_case_id: test_case_id,
        project_id: project_id,
        is_ci: false,
        scheme: "",
        git_branch: "main",
        git_commit_sha: "",
        module_name: "MyTests",
        suite_name: "TestSuite",
        name: "testExample",
        status: 0,
        is_flaky: false,
        is_new: false,
        is_quarantined: false,
        duration: 100,
        ran_at: ran_at,
        inserted_at: ran_at
      },
      Map.new(overrides)
    )
  end

  test "a default-branch-scoped alert does not recover a test case it cannot measure" do
    # The classic shape this guards: a quarantined test whose work moved onto
    # pull-request branches. It has no default-branch runs left, so a scoped
    # alert cannot measure it and it falls out of the triggered set. That is
    # missing data, not the condition clearing, and recovering on it would
    # un-quarantine a test nothing has re-proven.
    automation =
      AutomationsFixtures.automation_alert_fixture(
        monitor_type: "reliability_rate",
        trigger_config: %{"threshold" => 90, "window_type" => "last_days", "window" => "30d"},
        recovery_enabled: true,
        recovery_config: %{"window_type" => "last_days", "window" => "1d"},
        recovery_actions: [%{"type" => "change_state", "state" => "enabled"}]
      )

    unmeasurable_id = Ecto.UUID.generate()

    expect(FlakyTestsMonitor, :evaluate_by_reliability_rate, fn _automation -> %{triggered: []} end)

    expect(FlakyTestsMonitor, :measurable_test_case_ids, fn _automation, [^unmeasurable_id] -> [] end)

    expect(Automations, :list_active_alert_events, fn _id ->
      [
        %{
          test_case_id: unmeasurable_id,
          triggered_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3, :day)
        }
      ]
    end)

    reject(&ActionExecutor.execute_actions/4)
    reject(&Automations.create_alert_event/1)

    assert :ok = run(automation.id)
  end

  test "a default-branch-scoped alert still recovers a test case it can measure" do
    automation =
      AutomationsFixtures.automation_alert_fixture(
        monitor_type: "reliability_rate",
        trigger_config: %{"threshold" => 90, "window_type" => "last_days", "window" => "30d"},
        recovery_enabled: true,
        recovery_config: %{"window_type" => "last_days", "window" => "1d"},
        recovery_actions: [%{"type" => "change_state", "state" => "enabled"}]
      )

    recovered_id = Ecto.UUID.generate()

    expect(FlakyTestsMonitor, :evaluate_by_reliability_rate, fn _automation -> %{triggered: []} end)

    expect(FlakyTestsMonitor, :measurable_test_case_ids, fn _automation, [^recovered_id] -> [recovered_id] end)

    expect(Automations, :list_active_alert_events, fn _id ->
      [
        %{
          test_case_id: recovered_id,
          triggered_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3, :day)
        }
      ]
    end)

    expected_entity = %{type: :test_case, id: recovered_id}

    expect(ActionExecutor, :execute_actions, fn actions, ^automation, ^expected_entity, _phase ->
      assert actions == automation.recovery_actions
      :ok
    end)

    expect(Automations, :create_alert_event, fn %{test_case_id: ^recovered_id, status: "recovered"} -> :ok end)

    assert :ok = run(automation.id)
  end
end
