defmodule Tuist.Webhooks.DispatcherTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.IngestRepo
  alias Tuist.Tests.TestCase
  alias Tuist.Webhooks
  alias Tuist.Webhooks.Dispatcher
  alias Tuist.Webhooks.Workers.DeliveryWorker
  alias TuistTestSupport.Fixtures.AppBuildsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistWeb.API.Spec, as: ApiSpec

  defp insert_test_case(project, attrs \\ []) do
    test_case = RunsFixtures.test_case_fixture([project_id: project.id] ++ attrs)
    IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])
    test_case
  end

  # Pulls the named schema out of the resolved API spec and casts the
  # payload against it. Using the resolved spec (not the bare module's
  # `.schema/0`) means nested `$ref`s to component schemas — e.g. the
  # event envelopes reference `WebhookTestCase` / `WebhookPreview` —
  # resolve against `components.schemas` instead of failing the cast.
  defp assert_payload_matches_schema!(payload, schema_title) do
    spec = ApiSpec.spec()
    schema = Map.fetch!(spec.components.schemas, schema_title)

    case OpenApiSpex.cast_value(payload, schema, spec) do
      {:ok, _} ->
        :ok

      {:error, errors} ->
        flunk("""
        Dispatcher payload doesn't conform to #{schema_title}:

        #{errors |> List.wrap() |> Enum.map_join("\n", &OpenApiSpex.Cast.Error.message/1)}

        Payload: #{inspect(payload, pretty: true, limit: :infinity)}
        """)
    end
  end

  describe "dispatch_test_case_event/3" do
    test "enqueues a DeliveryWorker job per matching endpoint" do
      project = ProjectsFixtures.project_fixture()

      {:ok, subscribed, _} =
        Webhooks.create_endpoint(project.account_id, %{
          "name" => "Jira",
          "url" => "https://example.com/hook",
          "event_types" => ["test_case.updated"]
        })

      test_case = insert_test_case(project, is_flaky: true, state: "muted")

      assert :ok = Dispatcher.dispatch_test_case_event(test_case, [:marked_flaky, :muted])

      [job] = Tuist.Repo.all(Oban.Job)
      assert job.worker == inspect(DeliveryWorker)
      assert job.args["webhook_endpoint_id"] == subscribed.id
      assert job.args["event_type"] == "test_case.updated"

      payload = job.meta["payload"]
      assert payload["type"] == "test_case.updated"
      assert payload["events"] == ["marked_flaky", "muted"]
      assert payload["object"]["id"] == test_case.id
      assert payload["object"]["is_flaky"] == true
      assert payload["object"]["state"] == "muted"
      assert payload["object"]["project_handle"] == project.name

      assert payload["object"]["url"] ==
               "#{Tuist.Environment.app_url()}/#{payload["object"]["account_handle"]}/#{project.name}/tests/test-cases/#{test_case.id}"

      refute Map.has_key?(payload, "account")
      refute Map.has_key?(payload, "endpoint")
    end

    test "skips endpoints in other accounts" do
      project = ProjectsFixtures.project_fixture()
      other_project = ProjectsFixtures.project_fixture()

      {:ok, _other_endpoint, _} =
        Webhooks.create_endpoint(other_project.account_id, %{
          "name" => "Other",
          "url" => "https://example.com/other",
          "event_types" => ["test_case.updated"]
        })

      test_case = insert_test_case(project)

      assert :ok = Dispatcher.dispatch_test_case_event(test_case, [:marked_flaky])
      assert Tuist.Repo.aggregate(Oban.Job, :count) == 0
    end

    test "no-ops when no endpoints are subscribed" do
      project = ProjectsFixtures.project_fixture()
      test_case = insert_test_case(project)

      assert :ok = Dispatcher.dispatch_test_case_event(test_case, [:marked_flaky])
      assert Tuist.Repo.aggregate(Oban.Job, :count) == 0
    end

    test "manual edits without an account retain the verified person in the webhook" do
      project = ProjectsFixtures.project_fixture()
      automation_endpoint(project.account_id, ["test_case.updated"])
      test_case = insert_test_case(project, is_flaky: false)
      assert {:ok, _} = Tuist.Tests.update_test_case(test_case.id, %{is_flaky: true}, actor_user_id: 42)
      [job] = all_enqueued(worker: DeliveryWorker)
      assert %{"actor_id" => nil, "actor_user_id" => 42, "alert_id" => nil} = job.meta["payload"]
      assert_payload_matches_schema!(job.meta["payload"], "WebhookTestCaseUpdatedEvent")
    end

    test "forwards actor_id and alert_id when supplied" do
      project = ProjectsFixtures.project_fixture()

      {:ok, _endpoint, _} =
        Webhooks.create_endpoint(project.account_id, %{
          "name" => "Hook",
          "url" => "https://example.com/hook",
          "event_types" => ["test_case.updated"]
        })

      test_case = insert_test_case(project)
      alert_id = Ecto.UUID.generate()

      assert :ok =
               Dispatcher.dispatch_test_case_event(test_case, [:muted],
                 actor_id: 42,
                 alert_id: alert_id
               )

      [job] = Tuist.Repo.all(Oban.Job)
      assert job.meta["payload"]["actor_id"] == 42
      assert job.meta["payload"]["alert_id"] == alert_id
    end
  end

  describe "project events" do
    test "only credentialed build and test failures reach subscribed account endpoints" do
      project = ProjectsFixtures.project_fixture()
      events = ["build.failed", "test_run.failed"]
      endpoint = automation_endpoint(project.account_id, events)
      automation_endpoint(ProjectsFixtures.project_fixture().account_id, events)
      automation_endpoint(project.account_id, ["preview.published"])

      for {status, auth} <- [{"success", ""}, {"failure", "network_trusted"}] do
        opts = [project_id: project.id, status: status, submission_auth: auth]
        assert {:ok, _} = RunsFixtures.build_fixture(opts)
        assert {:ok, _} = RunsFixtures.test_fixture([test_modules: []] ++ opts)
      end

      {:ok, build} = RunsFixtures.build_fixture(project_id: project.id, status: "failure", git_branch: "main")
      {:ok, run} = RunsFixtures.test_fixture(project_id: project.id, status: "failure", test_modules: [], is_ci: true)

      jobs = Oban.Job |> Tuist.Repo.all() |> Enum.filter(&(&1.worker == inspect(DeliveryWorker)))
      assert length(jobs) == 2
      assert Enum.all?(jobs, &(&1.args["webhook_endpoint_id"] == endpoint.id))
      payloads = Map.new(jobs, &{&1.args["event_type"], &1.meta["payload"]})
      assert payloads["build.failed"]["object"]["build_id"] == build.id
      assert payloads["build.failed"]["object"]["git_branch"] == "main"
      assert payloads["test_run.failed"]["object"]["test_run_id"] == run.id
      assert payloads["test_run.failed"]["object"]["is_ci"]
      assert_payload_matches_schema!(payloads["build.failed"], "WebhookBuildFailedEvent")
      assert_payload_matches_schema!(payloads["test_run.failed"], "WebhookTestRunFailedEvent")
    end

    test "a replay of the same batch does not enqueue another delivery per source and endpoint" do
      project = ProjectsFixtures.project_fixture()
      endpoints = for _ <- 1..2, do: automation_endpoint(project.account_id, ["preview.published"])
      ids = [Ecto.UUID.generate(), Ecto.UUID.generate()]
      entries = Enum.map(ids, &{%{"preview_id" => &1, "project_id" => project.id}, &1})

      for _ <- 1..2 do
        assert :ok = Dispatcher.dispatch_project_events("preview.published", project.id, entries)
      end

      deliveries =
        for job <- Tuist.Repo.all(Oban.Job) do
          payload = job.meta["payload"]
          assert_payload_matches_schema!(payload, "WebhookPreviewPublishedEvent")
          {job.args["webhook_endpoint_id"], payload["object"]["preview_id"]}
        end

      expected = for endpoint <- endpoints, id <- ids, do: {endpoint.id, id}
      assert Enum.sort(deliveries) == Enum.sort(expected)
    end

    test "spend notifications conform to the triggered webhook without a project" do
      account = TuistTestSupport.Fixtures.AccountsFixtures.account_fixture()
      rule = %{id: Ecto.UUID.generate(), account_id: account.id, name: "Budget", monitor_type: "spend"}
      endpoint = automation_endpoint(account.id, ["automation.triggered"])

      data = %{
        "account_name" => account.name,
        "product" => "all",
        "measure" => "actual",
        "amount_cents" => 1550,
        "threshold_cents" => 1500,
        "currency" => "USD",
        "period_start" => "2026-01-01T00:00:00Z",
        "period_end" => "2026-02-01T00:00:00Z"
      }

      assert :ok = Dispatcher.dispatch_spend_automation_event(rule, data, endpoint.id)
      assert [job] = Tuist.Repo.all(Oban.Job)
      assert_payload_matches_schema!(job.meta["payload"], "WebhookAutomationTriggeredEvent")
    end

    test "project automations target only the selected endpoint and subscribed phase" do
      project = ProjectsFixtures.project_fixture()
      alert = %{automation_alert(project) | monitor_type: "build_run_duration"}
      target = automation_endpoint(project.account_id, ["automation.triggered", "automation.recovered"])
      foreign = automation_endpoint(ProjectsFixtures.project_fixture().account_id, ["automation.triggered"])
      recovery = automation_endpoint(project.account_id, ["automation.recovered"])
      data = %{"category" => alert.monitor_type, "current" => 10, "previous" => 8, "deviation" => 25.0}

      for endpoint <- [foreign, recovery] do
        assert {:ok, :skipped} = Dispatcher.dispatch_project_automation_event(alert, data, endpoint.id, :triggered)
      end

      for phase <- [:triggered, :recovered] do
        assert :ok = Dispatcher.dispatch_project_automation_event(alert, data, target.id, phase)
      end

      jobs = Tuist.Repo.all(Oban.Job)
      assert length(jobs) == 2

      for {phase, schema} <- [
            {"automation.triggered", "WebhookAutomationTriggeredEvent"},
            {"automation.recovered", "WebhookAutomationRecoveredEvent"}
          ] do
        job = Enum.find(jobs, &(&1.args["event_type"] == phase))
        assert job.args["webhook_endpoint_id"] == target.id
        payload = job.meta["payload"]
        assert payload["automation"]["id"] == alert.id
        assert payload["object"] == Map.put(data, "project_id", project.id)
        assert_payload_matches_schema!(payload, schema)
      end
    end
  end

  describe "dispatch_automation_event/4" do
    defp automation_alert(project) do
      %Tuist.Automations.Alerts.Alert{
        id: Ecto.UUID.generate(),
        project_id: project.id,
        name: "Flaky test detection",
        monitor_type: "flaky_run_count"
      }
    end

    defp automation_endpoint(account_id, event_types) do
      {:ok, endpoint, _} =
        Webhooks.create_endpoint(account_id, %{
          "name" => "Amp",
          "url" => "https://example.com/amp",
          "event_types" => event_types
        })

      endpoint
    end

    test "delivers the phase's event only to the targeted endpoint, matching the documented schema" do
      project = ProjectsFixtures.project_fixture()
      alert = automation_alert(project)
      targeted = automation_endpoint(project.account_id, ["automation.triggered", "automation.recovered"])
      _other = automation_endpoint(project.account_id, ["automation.triggered", "automation.recovered"])
      test_case = insert_test_case(project, is_flaky: true)

      assert :ok = Dispatcher.dispatch_automation_event(alert, test_case, targeted.id, :recovered)

      [job] = Tuist.Repo.all(Oban.Job)
      assert job.args["webhook_endpoint_id"] == targeted.id
      payload = job.meta["payload"]
      assert payload["type"] == "automation.recovered"
      assert payload["object"]["id"] == test_case.id
      assert payload["automation"] == %{"id" => alert.id, "name" => alert.name, "monitor_type" => "flaky_run_count"}
      assert_payload_matches_schema!(payload, "WebhookAutomationRecoveredEvent")
    end

    test "skips an endpoint of another account or one not subscribed to the phase" do
      project = ProjectsFixtures.project_fixture()
      alert = automation_alert(project)
      foreign = automation_endpoint(ProjectsFixtures.project_fixture().account_id, ["automation.triggered"])
      recovery_only = automation_endpoint(project.account_id, ["automation.recovered"])
      test_case = insert_test_case(project)

      assert {:ok, :skipped} = Dispatcher.dispatch_automation_event(alert, test_case, foreign.id, :triggered)
      assert {:ok, :skipped} = Dispatcher.dispatch_automation_event(alert, test_case, recovery_only.id, :triggered)
      assert Tuist.Repo.aggregate(Oban.Job, :count) == 0
    end
  end

  describe "dispatch_test_case_created/2" do
    test "delivers every case-endpoint pair when their product exceeds one PostgreSQL statement" do
      project = ProjectsFixtures.project_fixture()

      endpoints =
        for index <- 1..2 do
          {:ok, endpoint, _} =
            Webhooks.create_endpoint(project.account_id, %{
              "name" => "Hook #{index}",
              "url" => "https://example.com/hook-#{index}",
              "event_types" => ["test_case.created"]
            })

          endpoint
        end

      test_cases =
        for index <- 1..4_001 do
          %TestCase{
            id: UUIDv7.generate(),
            name: "test#{index}",
            module_name: "Tests",
            suite_name: "Suite",
            project_id: project.id,
            is_flaky: false,
            state: "active",
            last_status: "success"
          }
        end

      assert :ok = Dispatcher.dispatch_test_case_created(project.id, test_cases)

      jobs = Tuist.Repo.all(Oban.Job)
      assert length(jobs) == length(test_cases) * length(endpoints)

      assert MapSet.new(jobs, &{&1.args["webhook_endpoint_id"], &1.meta["payload"]["object"]["id"]}) ==
               MapSet.new(for endpoint <- endpoints, test_case <- test_cases, do: {endpoint.id, test_case.id})
    end

    test "enqueues one delivery per (endpoint, new test case) pair" do
      project = ProjectsFixtures.project_fixture()

      {:ok, _endpoint, _} =
        Webhooks.create_endpoint(project.account_id, %{
          "name" => "Hook",
          "url" => "https://example.com/hook",
          "event_types" => ["test_case.created"]
        })

      a = RunsFixtures.test_case_fixture(project_id: project.id)
      b = RunsFixtures.test_case_fixture(project_id: project.id)

      assert :ok = Dispatcher.dispatch_test_case_created(project.id, [a, b])

      jobs = Tuist.Repo.all(Oban.Job)
      assert length(jobs) == 2
      assert Enum.all?(jobs, &(&1.args["event_type"] == "test_case.created"))
      ids = jobs |> Enum.map(& &1.meta["payload"]["object"]["id"]) |> Enum.sort()
      assert ids == Enum.sort([a.id, b.id])
    end

    test "no-ops when the new-test-case list is empty" do
      project = ProjectsFixtures.project_fixture()
      assert :ok = Dispatcher.dispatch_test_case_created(project.id, [])
      assert Tuist.Repo.aggregate(Oban.Job, :count) == 0
    end
  end

  describe "dispatch_preview_deleted/1" do
    test "enqueues a preview.deleted delivery for each subscribed endpoint" do
      project = ProjectsFixtures.project_fixture()
      preview = AppBuildsFixtures.preview_fixture(project: project)

      {:ok, _endpoint, _} =
        Webhooks.create_endpoint(project.account_id, %{
          "name" => "Hook",
          "url" => "https://example.com/hook",
          "event_types" => ["preview.deleted"]
        })

      assert :ok = Dispatcher.dispatch_preview_deleted(preview)

      [job] = Tuist.Repo.all(Oban.Job)
      assert job.args["event_type"] == "preview.deleted"
      assert job.meta["payload"]["object"]["id"] == preview.id
    end
  end

  describe "dispatch_preview_created/1" do
    test "enqueues a preview.created delivery for each subscribed endpoint" do
      project = ProjectsFixtures.project_fixture()
      preview = AppBuildsFixtures.preview_fixture(project: project)

      {:ok, subscribed, _} =
        Webhooks.create_endpoint(project.account_id, %{
          "name" => "Jira",
          "url" => "https://example.com/hook",
          "event_types" => ["preview.created"]
        })

      assert :ok = Dispatcher.dispatch_preview_created(preview)

      [job] = Tuist.Repo.all(Oban.Job)
      assert job.args["webhook_endpoint_id"] == subscribed.id
      assert job.args["event_type"] == "preview.created"

      payload = job.meta["payload"]
      assert payload["type"] == "preview.created"
      assert payload["object"]["id"] == preview.id
      assert payload["object"]["project_id"] == project.id
    end

    test "no-ops when no endpoints subscribe to preview.created" do
      project = ProjectsFixtures.project_fixture()
      preview = AppBuildsFixtures.preview_fixture(project: project)

      # A `test_case.updated` subscriber must be skipped here.
      {:ok, _other, _} =
        Webhooks.create_endpoint(project.account_id, %{
          "name" => "Other",
          "url" => "https://example.com/hook",
          "event_types" => ["test_case.updated"]
        })

      assert :ok = Dispatcher.dispatch_preview_created(preview)
      assert Tuist.Repo.aggregate(Oban.Job, :count) == 0
    end
  end

  # Cross-checks: every event the dispatcher emits in production must
  # conform to the matching `WebhookXxxEvent` schema documented on
  # `/api/docs`. Drift here (snapshot fields renamed, types changed,
  # required fields dropped) fails CI instead of confusing customers
  # who decode against the schema.
  describe "payload conformance with the documented OpenAPI schemas" do
    test "test_case.created" do
      project = ProjectsFixtures.project_fixture()

      {:ok, _, _} =
        Webhooks.create_endpoint(project.account_id, %{
          "name" => "Hook",
          "url" => "https://example.com/hook",
          "event_types" => ["test_case.created"]
        })

      test_case = RunsFixtures.test_case_fixture(project_id: project.id)
      assert :ok = Dispatcher.dispatch_test_case_created(project.id, [test_case])

      [job] = Tuist.Repo.all(Oban.Job)
      assert_payload_matches_schema!(job.meta["payload"], "WebhookTestCaseCreatedEvent")
    end

    test "test_case.updated" do
      project = ProjectsFixtures.project_fixture()

      {:ok, _, _} =
        Webhooks.create_endpoint(project.account_id, %{
          "name" => "Hook",
          "url" => "https://example.com/hook",
          "event_types" => ["test_case.updated"]
        })

      test_case = insert_test_case(project, is_flaky: true, state: "muted")

      assert :ok =
               Dispatcher.dispatch_test_case_event(test_case, [:marked_flaky, :muted],
                 actor_id: 42,
                 alert_id: Ecto.UUID.generate()
               )

      [job] = Tuist.Repo.all(Oban.Job)
      assert_payload_matches_schema!(job.meta["payload"], "WebhookTestCaseUpdatedEvent")
    end

    # `last_status` is `Enum8('success' = 0, 'failure' = 1, 'skipped' = 2)`
    # in `Tuist.Tests.TestCase` — the dispatcher forwards whatever's on
    # the row, so the webhook schema needs to admit all three. Pins
    # `"skipped"` here so a future enum narrowing fails CI.
    test "test_case.updated with last_status=skipped" do
      project = ProjectsFixtures.project_fixture()

      {:ok, _, _} =
        Webhooks.create_endpoint(project.account_id, %{
          "name" => "Hook",
          "url" => "https://example.com/hook",
          "event_types" => ["test_case.updated"]
        })

      test_case = insert_test_case(project, last_status: "skipped", state: "skipped")

      assert :ok = Dispatcher.dispatch_test_case_event(test_case, [:skipped])

      [job] = Tuist.Repo.all(Oban.Job)
      assert job.meta["payload"]["object"]["last_status"] == "skipped"
      assert_payload_matches_schema!(job.meta["payload"], "WebhookTestCaseUpdatedEvent")
    end

    test "snapshot.changed" do
      project = [preload: [:account]] |> ProjectsFixtures.project_fixture() |> Tuist.Repo.preload(:account)

      {:ok, _, _} =
        Webhooks.create_endpoint(project.account_id, %{
          "name" => "Hook",
          "url" => "https://example.com/hook",
          "event_types" => ["snapshot.changed"]
        })

      build =
        Tuist.Repo.insert!(%Tuist.Snapshots.Build{
          project_id: project.id,
          set_name: "phone",
          git_commit_sha: "abc123",
          git_branch: "main",
          state: "processed"
        })

      # A removed image has no content of its own.
      Tuist.Repo.insert!(%Tuist.Snapshots.Image{
        build_id: build.id,
        name: "button.png",
        status: "removed",
        baseline_content_hash: "old"
      })

      commit = Tuist.Snapshots.refresh_commit(project, "abc123")
      object = Tuist.Snapshots.webhook_object(project, commit, nil)
      assert :ok = Dispatcher.dispatch_snapshot_changed(project.account_id, object)

      [job] = all_enqueued(worker: DeliveryWorker)
      assert [%{"content_hash" => nil}] = job.meta["payload"]["object"]["images"]
      assert_payload_matches_schema!(job.meta["payload"], "WebhookSnapshotChangedEvent")
    end

    test "preview.created" do
      project = ProjectsFixtures.project_fixture()
      preview = AppBuildsFixtures.preview_fixture(project: project)

      {:ok, _, _} =
        Webhooks.create_endpoint(project.account_id, %{
          "name" => "Hook",
          "url" => "https://example.com/hook",
          "event_types" => ["preview.created"]
        })

      assert :ok = Dispatcher.dispatch_preview_created(preview)

      [job] = Tuist.Repo.all(Oban.Job)
      assert_payload_matches_schema!(job.meta["payload"], "WebhookPreviewCreatedEvent")
    end

    test "preview.deleted" do
      project = ProjectsFixtures.project_fixture()
      preview = AppBuildsFixtures.preview_fixture(project: project)

      {:ok, _, _} =
        Webhooks.create_endpoint(project.account_id, %{
          "name" => "Hook",
          "url" => "https://example.com/hook",
          "event_types" => ["preview.deleted"]
        })

      assert :ok = Dispatcher.dispatch_preview_deleted(preview)

      [job] = Tuist.Repo.all(Oban.Job)
      assert_payload_matches_schema!(job.meta["payload"], "WebhookPreviewDeletedEvent")
    end
  end
end
