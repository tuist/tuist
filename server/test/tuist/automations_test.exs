defmodule Tuist.AutomationsTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  import Ecto.Query

  alias Tuist.Automations
  alias Tuist.Automations.ActionExecutor
  alias Tuist.Automations.Alerts.Alert
  alias Tuist.Automations.Alerts.Revision
  alias Tuist.Automations.Workers.AlertEvaluationWorker
  alias Tuist.Repo
  alias Tuist.Tests
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AutomationsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures

  describe "list_alerts/1" do
    test "returns automations for the given project ordered by insertion time" do
      project = ProjectsFixtures.project_fixture()
      other_project = ProjectsFixtures.project_fixture()
      inserted_at = DateTime.truncate(DateTime.utc_now(), :second)

      first =
        [project: project, name: "first"]
        |> AutomationsFixtures.automation_alert_fixture()
        |> Ecto.Changeset.change(inserted_at: inserted_at)
        |> Repo.update!()

      _other = AutomationsFixtures.automation_alert_fixture(project: other_project)

      second =
        [project: project, name: "second"]
        |> AutomationsFixtures.automation_alert_fixture()
        |> Ecto.Changeset.change(inserted_at: DateTime.add(inserted_at, 1, :second))
        |> Repo.update!()

      # `inserted_at` is second-precision and the UUIDv7 that breaks the tie is
      # random within a millisecond, so the two have to sit on separate seconds
      # for insertion order to be what decides the result.
      Repo.update_all(
        from(a in Alert, where: a.id == ^first.id),
        set: [inserted_at: DateTime.add(second.inserted_at, -1, :second)]
      )

      ids = project.id |> Automations.list_alerts() |> Enum.map(& &1.id)
      assert ids == [first.id, second.id]
    end

    test "returns an empty list when project has no automations" do
      project = ProjectsFixtures.project_fixture()
      assert Automations.list_alerts(project.id) == []
    end

    test "returns the seeded default alert when the fixture keeps it" do
      project = ProjectsFixtures.project_fixture(with_default_alert: true)
      assert [%{name: "Flaky test detection"}] = Automations.list_alerts(project.id)
    end
  end

  describe "get_alert/1" do
    test "returns the automation when found" do
      automation = AutomationsFixtures.automation_alert_fixture()
      assert {:ok, fetched} = Automations.get_alert(automation.id)
      assert fetched.id == automation.id
    end

    test "returns :not_found when missing" do
      assert {:error, :not_found} = Automations.get_alert(UUIDv7.generate())
    end
  end

  describe "create_alert/1" do
    test "inserts a valid automation" do
      project = ProjectsFixtures.project_fixture()

      attrs = %{
        "project_id" => project.id,
        "name" => "Quarantine flaky tests",
        "monitor_type" => "flakiness_rate",
        "trigger_config" => %{"threshold" => 5, "window_type" => "last_days", "window" => "30d"},
        "trigger_actions" => [%{"type" => "change_state", "state" => "muted"}]
      }

      assert {:ok, %Alert{} = automation} = Automations.create_alert(attrs)
      assert automation.name == "Quarantine flaky tests"
      assert automation.enabled == true
    end

    test "returns a changeset error for invalid attrs" do
      assert {:error, %Ecto.Changeset{}} = Automations.create_alert(%{})
    end
  end

  describe "update_alert/2" do
    test "opting in resets an existing baseline and records the option in history" do
      automation = AutomationsFixtures.automation_alert_fixture()
      config = Map.put(automation.trigger_config, "apply_actions_to_existing_matches", true)

      assert {:ok, updated} = Automations.update_alert(automation, %{trigger_config: config})
      assert updated.baseline_established_at == nil
      assert updated.baseline_generation == automation.baseline_generation + 1

      assert hd(Automations.list_alert_revisions(automation.id)).snapshot["trigger_config"][
               "apply_actions_to_existing_matches"
             ]
    end

    test "action changes do not inherit an earlier request and unrelated saves preserve pending work" do
      automation =
        AutomationsFixtures.automation_alert_fixture(
          trigger_config: %{
            "threshold" => 10,
            "window_type" => "last_days",
            "window" => "30d",
            "apply_actions_to_existing_matches" => true
          }
        )

      assert {:ok, renamed} = Automations.update_alert(automation, %{name: "Renamed"})
      assert renamed.baseline_established_at == automation.baseline_established_at
      assert renamed.trigger_config["apply_actions_to_existing_matches"]

      assert {:ok, unchanged} =
               Automations.update_alert(renamed, %{
                 trigger_config: Map.delete(renamed.trigger_config, "apply_actions_to_existing_matches"),
                 trigger_actions: renamed.trigger_actions
               })

      assert unchanged.baseline_generation == automation.baseline_generation

      assert {:ok, updated} =
               Automations.update_alert(unchanged, %{trigger_actions: [%{"type" => "change_state", "state" => "enabled"}]})

      assert updated.baseline_established_at == nil
      assert updated.baseline_generation == automation.baseline_generation + 1
      refute updated.trigger_config["apply_actions_to_existing_matches"]
    end

    test "each explicit request starts a fresh generation even with unchanged settings" do
      automation = AutomationsFixtures.automation_alert_fixture()
      config = Map.put(automation.trigger_config, "apply_actions_to_existing_matches", true)
      assert {:ok, first} = Automations.update_alert(automation, %{trigger_config: config})
      assert {:ok, second} = Automations.update_alert(first, %{trigger_config: config})
      assert second.baseline_generation == first.baseline_generation + 1
    end

    test "updates the given automation" do
      automation = AutomationsFixtures.automation_alert_fixture()
      assert {:ok, updated} = Automations.update_alert(automation, %{"enabled" => false})
      refute updated.enabled
    end

    test "resets the baseline when the monitor definition changes" do
      automation = AutomationsFixtures.automation_alert_fixture()

      assert {:ok, updated} =
               Automations.update_alert(automation, %{
                 "trigger_config" => %{"threshold" => 20, "window_type" => "last_days", "window" => "30d"}
               })

      assert updated.baseline_established_at == nil
      assert updated.baseline_generation == automation.baseline_generation + 1
    end

    test "keeps the baseline when only enabled changes" do
      automation = AutomationsFixtures.automation_alert_fixture()

      assert {:ok, updated} = Automations.update_alert(automation, %{"enabled" => false})

      assert updated.baseline_established_at == automation.baseline_established_at
      assert updated.baseline_generation == automation.baseline_generation
    end
  end

  describe "alert revisions" do
    test "records creation and configuration edits with the actor and source" do
      project = ProjectsFixtures.project_fixture()
      actor = AccountsFixtures.user_fixture()

      attrs = %{
        project_id: project.id,
        name: "Quarantine flaky tests",
        monitor_type: "flakiness_rate",
        trigger_config: %{"threshold" => 10, "window_type" => "rolling", "rolling_window_size" => 50},
        trigger_actions: [%{"type" => "change_state", "state" => "muted"}]
      }

      assert {:ok, automation} =
               Automations.create_alert(attrs, actor: actor, source: "dashboard")

      assert {:ok, _updated} =
               Automations.update_alert(
                 automation,
                 %{
                   name: "Auto-quarantine flaky tests",
                   trigger_actions: [
                     %{"type" => "change_state", "state" => "muted"},
                     %{
                       "type" => "send_slack",
                       "channel" => "test-infra",
                       "message" => "A test was quarantined",
                       "webhook_url_encrypted" => "secret"
                     }
                   ]
                 },
                 actor: actor,
                 source: "dashboard"
               )

      # Both revisions land in the same second, and the UUIDv7 that breaks the
      # tie is random within a millisecond, so the creation is pushed back for
      # "newest first" to mean the update.
      update_inserted_at =
        automation.id
        |> Automations.list_alert_revisions()
        |> Enum.find(&(&1.event == "updated"))
        |> Map.fetch!(:inserted_at)

      Repo.update_all(
        from(r in Revision, where: r.automation_alert_id == ^automation.id and r.event == "created"),
        set: [inserted_at: DateTime.add(update_inserted_at, -1, :second)]
      )

      assert [updated_revision, created_revision] = Automations.list_alert_revisions(automation.id)
      assert updated_revision.event == "updated"
      assert updated_revision.actor.id == actor.id
      assert updated_revision.source == "dashboard"

      assert updated_revision.changes["name"] == %{
               "from" => "Quarantine flaky tests",
               "to" => "Auto-quarantine flaky tests"
             }

      refute get_in(updated_revision.snapshot, ["trigger_actions", Access.at(1), "webhook_url_encrypted"])
      assert created_revision.event == "created"

      assert [newest_revision] = Automations.list_alert_revisions(automation.id, limit: 1)
      assert newest_revision.id == updated_revision.id

      assert [oldest_revision] =
               Automations.list_alert_revisions(automation.id, limit: 1, before: newest_revision)

      assert oldest_revision.id == created_revision.id
    end

    test "does not record a revision when configuration is unchanged" do
      automation = AutomationsFixtures.automation_alert_fixture()
      revisions_before = Automations.list_alert_revisions(automation.id)

      assert {:ok, _automation} = Automations.update_alert(automation, %{name: automation.name})

      assert Automations.list_alert_revisions(automation.id) == revisions_before
    end

    test "records redacted webhook updates" do
      automation =
        AutomationsFixtures.automation_alert_fixture(
          trigger_actions: [
            %{
              "type" => "send_slack",
              "channel" => "test-infra",
              "message" => "A test was quarantined",
              "webhook_url_encrypted" => "old-webhook"
            }
          ]
        )

      assert {:ok, _updated} =
               Automations.update_alert(automation, %{
                 trigger_actions: [
                   %{
                     "type" => "send_slack",
                     "channel" => "test-infra",
                     "message" => "A test was quarantined",
                     "webhook_url_encrypted" => "new-webhook"
                   }
                 ]
               })

      # The creation revision shares a second with the update, and the UUIDv7
      # that breaks the tie is random within a millisecond, so the update is
      # picked by its event rather than by position.
      updated_revision =
        automation.id |> Automations.list_alert_revisions() |> Enum.find(&(&1.event == "updated"))

      assert %{"trigger_actions" => %{"from" => [before_action], "to" => [after_action]}} = updated_revision.changes
      refute Map.has_key?(before_action, "webhook_url_encrypted")
      refute Map.has_key?(after_action, "webhook_url_encrypted")
      assert before_action["webhook_url_digest"] != after_action["webhook_url_digest"]
    end

    test "returns a revision error when the actor no longer exists" do
      project = ProjectsFixtures.project_fixture()

      assert {:error, :revision} =
               Automations.create_alert(
                 %{
                   project_id: project.id,
                   name: "Quarantine flaky tests",
                   monitor_type: "flakiness_rate",
                   trigger_config: %{"threshold" => 10, "window_type" => "last_days", "window" => "30d"},
                   trigger_actions: [%{"type" => "change_state", "state" => "muted"}]
                 },
                 actor_id: -1
               )

      assert [] = Automations.list_alerts(project.id)
    end

    test "rolls back an update when the actor no longer exists" do
      automation = AutomationsFixtures.automation_alert_fixture()

      assert {:error, :revision} = Automations.update_alert(automation, %{enabled: false}, actor_id: -1)

      assert {:ok, unchanged} = Automations.get_alert(automation.id)
      assert unchanged.enabled
    end
  end

  describe "delete_alert/1" do
    test "deletes the automation" do
      automation = AutomationsFixtures.automation_alert_fixture()
      assert {:ok, _} = Automations.delete_alert(automation)
      assert {:error, :not_found} = Automations.get_alert(automation.id)
    end
  end

  describe "alert events" do
    test "create_alert_event and list_active_alert_events roundtrip" do
      alert = AutomationsFixtures.automation_alert_fixture()
      test_case_id = Ecto.UUID.generate()

      assert :ok =
               Automations.create_alert_event(%{
                 alert_id: alert.id,
                 test_case_id: test_case_id,
                 status: "triggered",
                 triggered_at: NaiveDateTime.utc_now()
               })

      events = Automations.list_active_alert_events(alert.id)
      assert Enum.any?(events, &(&1.test_case_id == test_case_id))
    end

    test "a recovered event is no longer listed as active" do
      alert = AutomationsFixtures.automation_alert_fixture()
      test_case_id = Ecto.UUID.generate()
      now = NaiveDateTime.utc_now()

      :ok =
        Automations.create_alert_event(%{
          alert_id: alert.id,
          test_case_id: test_case_id,
          status: "triggered",
          triggered_at: now
        })

      :ok =
        Automations.create_alert_event(%{
          alert_id: alert.id,
          test_case_id: test_case_id,
          status: "recovered",
          triggered_at: now,
          recovered_at: now
        })

      events = Automations.list_active_alert_events(alert.id)
      refute Enum.any?(events, &(&1.test_case_id == test_case_id))
    end

    test "scopes a large active event read within ClickHouse request limits" do
      alert = AutomationsFixtures.automation_alert_fixture()
      test_case_ids = Enum.map(1..4001, fn _ -> Ecto.UUID.generate() end)
      event_test_case_ids = Enum.take_every(test_case_ids, 2000)
      triggered_at = NaiveDateTime.utc_now()

      Enum.each(event_test_case_ids, fn test_case_id ->
        assert :ok =
                 Automations.create_alert_event(%{
                   alert_id: alert.id,
                   test_case_id: test_case_id,
                   status: "triggered",
                   triggered_at: triggered_at
                 })
      end)

      active_test_case_ids =
        alert
        |> Automations.list_active_alert_events(test_case_ids)
        |> MapSet.new(& &1.test_case_id)

      assert active_test_case_ids == MapSet.new(event_test_case_ids)
    end
  end

  describe "enqueue_flaky_alert_evaluations/2" do
    test "enqueues one debounced scoped evaluation per project and cadence" do
      project = ProjectsFixtures.project_fixture()
      other_project = ProjectsFixtures.project_fixture()

      _flakiness_alert =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          monitor_type: "flakiness_rate",
          trigger_config: %{"threshold" => 10, "window_type" => "rolling", "rolling_window_size" => 75}
        )

      _count_alert =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          monitor_type: "flaky_run_count",
          trigger_config: %{"threshold" => 1, "window_type" => "last_days", "window" => "30d"}
        )

      _reliability_alert =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          monitor_type: "reliability_rate",
          trigger_config: %{"threshold" => 90, "comparison" => "lt", "window_type" => "last_days", "window" => "30d"}
        )

      _disabled =
        AutomationsFixtures.automation_alert_fixture(project: project, monitor_type: "flaky_run_count", enabled: false)

      _event_driven =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          monitor_type: "test_updated",
          trigger_config: %{"events" => ["marked_flaky"]}
        )

      _other_project =
        AutomationsFixtures.automation_alert_fixture(project: other_project, monitor_type: "flakiness_rate")

      test_case_ids = [Ecto.UUID.generate(), Ecto.UUID.generate()]

      assert :ok = Automations.enqueue_flaky_alert_evaluations(project.id, test_case_ids ++ [hd(test_case_ids), nil])

      assert [
               %{
                 args: %{
                   "project_id" => project_id,
                   "cadence_seconds" => 300,
                   "evaluate_recent_test_case_runs" => true
                 }
               }
             ] = all_enqueued(worker: AlertEvaluationWorker)

      assert project_id == project.id
    end

    test "leaves calendar-window alerts and rolling baselines to the scheduler" do
      project = ProjectsFixtures.project_fixture()

      _calendar_window_alert =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          monitor_type: "flakiness_rate"
        )

      _rolling_baseline_alert =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          baseline_established_at: nil,
          monitor_type: "flaky_run_count",
          trigger_config: %{"threshold" => 1, "window_type" => "rolling", "rolling_window_size" => 75}
        )

      assert :ok = Automations.enqueue_flaky_alert_evaluations(project.id, [Ecto.UUID.generate()])

      assert [] = all_enqueued(worker: AlertEvaluationWorker)
    end

    test "merges repeated enqueue calls into one scoped evaluation job per project and cadence" do
      project = ProjectsFixtures.project_fixture()

      _alert =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          monitor_type: "flakiness_rate",
          trigger_config: %{"threshold" => 10, "window_type" => "rolling", "rolling_window_size" => 75}
        )

      [first_id, second_id, third_id] = Enum.map(1..3, fn _ -> Ecto.UUID.generate() end)

      assert :ok = Automations.enqueue_flaky_alert_evaluations(project.id, [first_id, second_id])
      assert :ok = Automations.enqueue_flaky_alert_evaluations(project.id, [second_id, third_id])

      assert [
               %{
                 args: %{
                   "project_id" => project_id,
                   "cadence_seconds" => 300,
                   "evaluate_recent_test_case_runs" => true
                 }
               }
             ] =
               all_enqueued(worker: AlertEvaluationWorker)

      assert project_id == project.id
    end

    test "keeps different alert cadences in separate evaluation jobs" do
      project = ProjectsFixtures.project_fixture()

      _five_minute_alert =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          monitor_type: "flakiness_rate",
          cadence: "5m",
          trigger_config: %{"threshold" => 10, "window_type" => "rolling", "rolling_window_size" => 75}
        )

      _one_minute_alert =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          monitor_type: "reliability_rate",
          cadence: "1m",
          trigger_config: %{
            "threshold" => 90,
            "comparison" => "lt",
            "window_type" => "rolling",
            "rolling_window_size" => 75
          }
        )

      assert :ok = Automations.enqueue_flaky_alert_evaluations(project.id, [Ecto.UUID.generate()])

      assert [60, 300] ==
               [worker: AlertEvaluationWorker]
               |> all_enqueued()
               |> Enum.map(& &1.args["cadence_seconds"])
               |> Enum.sort()
    end

    test "schedules scoped evaluations at the alert cadence" do
      project = ProjectsFixtures.project_fixture()

      alert =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          monitor_type: "flakiness_rate",
          cadence: "30s"
        )

      enqueued_at = DateTime.utc_now(:second)

      assert :ok = Automations.enqueue_scoped_alert_evaluation(alert)

      assert [%{scheduled_at: scheduled_at}] = all_enqueued(worker: AlertEvaluationWorker)
      assert DateTime.diff(scheduled_at, enqueued_at, :second) in 30..31
    end

    test "does not enqueue a second scoped evaluation while the existing job is active" do
      project = ProjectsFixtures.project_fixture()

      alert =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          monitor_type: "flakiness_rate",
          cadence: "5m",
          trigger_config: %{
            "threshold" => 10,
            "window_type" => "rolling",
            "rolling_window_size" => 75
          }
        )

      assert :ok = Automations.enqueue_scoped_alert_evaluation(alert)

      job_query =
        from(job in Oban.Job,
          where: job.worker == ^inspect(AlertEvaluationWorker)
        )

      job = Repo.one!(job_query)

      for state <- ["executing", "retryable"] do
        Repo.update!(Ecto.Changeset.change(job, state: state))

        assert :ok = Automations.enqueue_scoped_alert_evaluation(alert)
        assert [%{id: job_id, state: ^state}] = Repo.all(job_query)
        assert job_id == job.id
      end
    end
  end

  describe "recent_test_case_run_changes_for_alert/1" do
    test "returns distinct recently inserted test case ids for the alert project" do
      project = ProjectsFixtures.project_fixture()
      other_project = ProjectsFixtures.project_fixture()
      alert = AutomationsFixtures.automation_alert_fixture(project: project)
      {:ok, alert} = Automations.update_alert_scoped_evaluation_cursor(alert, ~U[2026-06-09 10:00:50Z])

      first_id = Ecto.UUID.generate()
      second_id = Ecto.UUID.generate()
      corrected_id = Ecto.UUID.generate()
      outside_window_id = Ecto.UUID.generate()

      RunsFixtures.test_case_run_fixture(
        project_id: project.id,
        test_case_id: Ecto.UUID.generate(),
        inserted_at: ~N[2026-06-09 09:00:00.000000]
      )

      RunsFixtures.test_case_run_fixture(
        project_id: project.id,
        test_case_id: first_id,
        inserted_at: ~N[2026-06-09 10:00:45.000000]
      )

      RunsFixtures.test_case_run_fixture(
        project_id: project.id,
        test_case_id: first_id,
        inserted_at: ~N[2026-06-09 10:00:48.000000]
      )

      RunsFixtures.test_case_run_fixture(
        project_id: project.id,
        test_case_id: second_id,
        inserted_at: ~N[2026-06-09 10:00:46.000000]
      )

      RunsFixtures.test_case_run_fixture(
        project_id: project.id,
        test_case_id: corrected_id,
        ran_at: ~N[2025-01-01 00:00:00.000000],
        inserted_at: ~N[2026-06-09 10:10:00.000000]
      )

      RunsFixtures.test_case_run_fixture(
        project_id: project.id,
        test_case_id: outside_window_id,
        inserted_at: ~N[2026-06-09 10:15:50.000000]
      )

      RunsFixtures.test_case_run_fixture(
        project_id: project.id,
        test_case_id: nil,
        inserted_at: ~N[2026-06-09 10:00:49.000000]
      )

      RunsFixtures.test_case_run_fixture(
        project_id: other_project.id,
        test_case_id: Ecto.UUID.generate(),
        inserted_at: ~N[2026-06-09 10:00:49.000000]
      )

      assert %{test_case_ids: test_case_ids, cursor: cursor, more?: true} =
               Automations.recent_test_case_run_changes_for_alert(alert)

      assert MapSet.new(test_case_ids) == MapSet.new([first_id, second_id, corrected_id])
      assert cursor == ~U[2026-06-09 10:15:50Z]
    end
  end

  describe "scoped_evaluation_ranges/1" do
    test "keeps ordered identifiers in several bounded ranges" do
      identifiers = Enum.to_list(1..8001)

      ranges = Automations.scoped_evaluation_ranges(identifiers)

      assert Enum.map(ranges, &length/1) == [2000, 2000, 2000, 2000, 1]
      assert List.flatten(ranges) == identifiers
    end

    test "splits smaller sets into at least four ranges" do
      identifiers = Enum.to_list(1..4000)

      assert [1000, 1000, 1000, 1000] ==
               identifiers
               |> Automations.scoped_evaluation_ranges()
               |> Enum.map(&length/1)
    end
  end

  describe "dispatch_test_case_event/2" do
    defp test_updated_alert(project, opts \\ []) do
      AutomationsFixtures.automation_alert_fixture(
        Keyword.merge(
          [
            project: project,
            monitor_type: "test_updated",
            trigger_config: %{"events" => ["marked_flaky"]},
            trigger_actions: [%{"type" => "change_state", "state" => "muted"}]
          ],
          opts
        )
      )
    end

    test "runs trigger actions for an alert subscribed to :marked_flaky" do
      project = ProjectsFixtures.project_fixture()
      test_case = %{id: Ecto.UUID.generate(), project_id: project.id}
      alert = test_updated_alert(project)

      expected_entity = %{type: :test_case, id: test_case.id, event: "marked_flaky"}

      expect(ActionExecutor, :execute_actions, fn actions, ^alert, ^expected_entity, :triggered ->
        assert actions == alert.trigger_actions
        :ok
      end)

      assert :ok = Automations.dispatch_test_case_event(:marked_flaky, test_case)

      events = Automations.list_active_alert_events(alert.id)
      assert Enum.any?(events, &(&1.test_case_id == test_case.id))
    end

    test "skips disabled alerts" do
      project = ProjectsFixtures.project_fixture()
      test_case = %{id: Ecto.UUID.generate(), project_id: project.id}
      test_updated_alert(project, enabled: false)

      reject(&ActionExecutor.execute_actions/4)

      assert :ok = Automations.dispatch_test_case_event(:marked_flaky, test_case)
    end

    test "skips alerts from other projects" do
      project = ProjectsFixtures.project_fixture()
      other_project = ProjectsFixtures.project_fixture()
      test_case = %{id: Ecto.UUID.generate(), project_id: project.id}
      test_updated_alert(other_project)

      reject(&ActionExecutor.execute_actions/4)

      assert :ok = Automations.dispatch_test_case_event(:marked_flaky, test_case)
    end

    test "skips alerts whose monitor_type isn't test_updated" do
      project = ProjectsFixtures.project_fixture()
      test_case = %{id: Ecto.UUID.generate(), project_id: project.id}

      AutomationsFixtures.automation_alert_fixture(
        project: project,
        monitor_type: "flaky_run_count",
        trigger_config: %{"threshold" => 3, "window_type" => "last_days", "window" => "30d"}
      )

      reject(&ActionExecutor.execute_actions/4)

      assert :ok = Automations.dispatch_test_case_event(:marked_flaky, test_case)
    end

    test "skips alerts not subscribed to the firing event" do
      project = ProjectsFixtures.project_fixture()
      test_case = %{id: Ecto.UUID.generate(), project_id: project.id}
      # Subscribed only to unmarked_flaky.
      test_updated_alert(project, trigger_config: %{"events" => ["unmarked_flaky"]})

      reject(&ActionExecutor.execute_actions/4)

      assert :ok = Automations.dispatch_test_case_event(:marked_flaky, test_case)
    end

    test "skips alerts whose trigger state filter does not match the test case" do
      project = ProjectsFixtures.project_fixture()
      test_case = %{id: Ecto.UUID.generate(), project_id: project.id}
      alert = test_updated_alert(project, trigger_config: %{"events" => ["marked_flaky"], "states" => ["skipped"]})
      project_id = project.id
      test_case_id = test_case.id

      expect(Tests, :get_test_case_states, fn ^project_id, [^test_case_id] ->
        %{test_case_id => %{state: "muted", is_flaky: false}}
      end)

      reject(&ActionExecutor.execute_actions/4)

      assert :ok = Automations.dispatch_test_case_event(:marked_flaky, test_case)
      assert Automations.list_active_alert_events(alert.id) == []
    end

    test ":unmarked_flaky fires an alert subscribed to unmarked_flaky" do
      project = ProjectsFixtures.project_fixture()
      test_case = %{id: Ecto.UUID.generate(), project_id: project.id}
      alert = test_updated_alert(project, trigger_config: %{"events" => ["unmarked_flaky"]})

      expect(ActionExecutor, :execute_actions, fn _actions, ^alert, _entity, _phase -> :ok end)

      assert :ok = Automations.dispatch_test_case_event(:unmarked_flaky, test_case)
    end

    test "an alert can subscribe to multiple events and fires on each" do
      project = ProjectsFixtures.project_fixture()
      test_case = %{id: Ecto.UUID.generate(), project_id: project.id}

      alert =
        test_updated_alert(project,
          trigger_config: %{
            "events" => ["marked_flaky", "state_changed_to_muted", "state_changed_to_enabled"]
          }
        )

      # Three matching firings: :marked_flaky, :muted, :unmuted.
      expect(ActionExecutor, :execute_actions, 3, fn _actions, ^alert, _entity, _phase -> :ok end)

      assert :ok = Automations.dispatch_test_case_event(:marked_flaky, test_case)
      assert :ok = Automations.dispatch_test_case_event(:muted, test_case)
      # :unmuted maps to state_changed_to_enabled (subscribed).
      assert :ok = Automations.dispatch_test_case_event(:unmuted, test_case)
      # :skipped is NOT in the subscription, so this is a no-op.
      assert :ok = Automations.dispatch_test_case_event(:skipped, test_case)
    end

    test ":unmuted and :unskipped both map to state_changed_to_enabled" do
      project = ProjectsFixtures.project_fixture()
      test_case = %{id: Ecto.UUID.generate(), project_id: project.id}
      alert = test_updated_alert(project, trigger_config: %{"events" => ["state_changed_to_enabled"]})

      expect(ActionExecutor, :execute_actions, 2, fn _actions, ^alert, _entity, _phase -> :ok end)

      assert :ok = Automations.dispatch_test_case_event(:unmuted, test_case)
      assert :ok = Automations.dispatch_test_case_event(:unskipped, test_case)
    end

    test "does not record an alert event when actions fail" do
      project = ProjectsFixtures.project_fixture()
      test_case = %{id: Ecto.UUID.generate(), project_id: project.id}
      alert = test_updated_alert(project)

      expect(ActionExecutor, :execute_actions, fn _actions, _alert, _entity, _phase ->
        {:error, :boom}
      end)

      assert :ok = Automations.dispatch_test_case_event(:marked_flaky, test_case)
      assert Automations.list_active_alert_events(alert.id) == []
    end

    test "depth guard caps recursion when an action re-fires the same event" do
      project = ProjectsFixtures.project_fixture()
      test_case = %{id: Ecto.UUID.generate(), project_id: project.id}
      _alert = test_updated_alert(project)

      # Simulate an automation whose action re-emits the same test case
      # event (the canonical cycle: a `state_changed_to_muted` alert that
      # mutes the test on fire). Without a guard this would loop forever.
      counter = :counters.new(1, [])

      stub(ActionExecutor, :execute_actions, fn _actions, _alert, _entity, _phase ->
        :counters.add(counter, 1, 1)
        Automations.dispatch_test_case_event(:marked_flaky, test_case)
        :ok
      end)

      assert :ok = Automations.dispatch_test_case_event(:marked_flaky, test_case)

      # The dispatcher allows depths 0..9 to run, so we expect exactly 10
      # executor invocations before the guard trips on the 11th level.
      assert :counters.get(counter, 1) == 10
    end
  end
end
