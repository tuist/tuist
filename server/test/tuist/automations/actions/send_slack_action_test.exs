defmodule Tuist.Automations.Actions.SendSlackActionTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Automations.Actions.SendSlackAction
  alias Tuist.Automations.SlackDigestEntry
  alias Tuist.Automations.Workers.SlackDigestWorker
  alias Tuist.Automations.Workers.SlackNotificationWorker
  alias Tuist.Projects
  alias Tuist.Slack
  alias Tuist.Slack.Client
  alias Tuist.Tests
  alias TuistTestSupport.Fixtures.AutomationsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  test "persists an interpolated message without performing Slack HTTP" do
    alert = AutomationsFixtures.automation_alert_fixture(name: "Quarantine")
    id = Ecto.UUID.generate()
    {:ok, encrypted} = Slack.encrypt_webhook_url("https://hooks.slack.com/services/test")

    action = %{
      "type" => "send_slack",
      "channel" => "C123",
      "webhook_url_encrypted" => encrypted,
      "message" => "Test {{test_case.name}} in {{test_case.module_name}} matched {{automation.name}}"
    }

    expect(Tests, :get_test_case_by_id, fn ^id ->
      {:ok, %{id: id, name: "test<&>", module_name: "Module", suite_name: "Suite", project_id: alert.project_id}}
    end)

    reject(&Client.post_to_webhook/2)
    reject(&Client.deliver_once/2)
    assert :ok = SendSlackAction.execute(alert, %{type: :test_case, id: id}, action)
    assert [job] = all_enqueued(worker: SlackNotificationWorker)
    assert job.args["alert_id"] == alert.id
    assert job.args["action"] == action
    assert Enum.any?(job.args["blocks"], &(get_in(&1, ["text", "text"]) == ":robot_face: Quarantine"))

    assert Enum.any?(
             job.args["blocks"],
             &(get_in(&1, ["text", "text"]) == "Test test&lt;&amp;&gt; in Module matched Quarantine")
           )

    refute JSON.encode!(job.args) =~ "https://hooks.slack.com"
  end

  test "grouped actions store the test case and send the group five minutes after the first match" do
    alert = AutomationsFixtures.automation_alert_fixture()
    id = Ecto.UUID.generate()
    action = %{"type" => "send_slack", "channel" => "C123", "message" => "unused", "delivery" => "grouped"}

    expect(Tests, :get_test_case_by_id, fn ^id ->
      {:ok, %{id: id, name: "testPay", module_name: "WalletTests", suite_name: "PaySuite", project_id: alert.project_id}}
    end)

    before = DateTime.utc_now()
    assert :ok = SendSlackAction.execute(alert, %{type: :test_case, id: id}, action, :recovered)
    assert all_enqueued(worker: SlackNotificationWorker) == []

    assert [send] = all_enqueued(worker: SlackDigestWorker)
    assert send.args == %{"alert_id" => alert.id, "channel" => "C123", "delivery" => "grouped"}
    assert DateTime.diff(send.scheduled_at, before, :second) in 299..301

    assert [entry] = Repo.all(SlackDigestEntry)
    assert entry.event == "recovered"

    assert %{
             alert_id: alert_id,
             channel: "C123",
             phase: "recovered",
             test_case_id: ^id,
             test_case_name: "testPay",
             module_name: "WalletTests",
             suite_name: "PaySuite"
           } = entry

    assert alert_id == alert.id
  end

  test "daily actions send the group at the next 09:00 in the project's report time zone, or UTC without one" do
    action = %{"type" => "send_slack", "channel" => "C123", "message" => "unused", "delivery" => "daily"}

    for {timezone, local_zone} <- [{"America/Sao_Paulo", "America/Sao_Paulo"}, {nil, "Etc/UTC"}] do
      project = ProjectsFixtures.project_fixture() |> Ecto.Changeset.change(report_timezone: timezone) |> Repo.update!()
      alert = AutomationsFixtures.automation_alert_fixture(project: project)
      id = Ecto.UUID.generate()

      expect(Tests, :get_test_case_by_id, fn ^id ->
        {:ok, %{id: id, name: "testPay", module_name: "WalletTests", suite_name: "PaySuite", project_id: project.id}}
      end)

      before = DateTime.utc_now()
      assert :ok = SendSlackAction.execute(alert, %{type: :test_case, id: id}, action)

      assert [send] = all_enqueued(worker: SlackDigestWorker, args: %{alert_id: alert.id})
      assert send.args == %{"alert_id" => alert.id, "channel" => "C123", "delivery" => "daily"}
      local = DateTime.shift_zone!(send.scheduled_at, local_zone, Tzdata.TimeZoneDatabase)
      assert {local.hour, local.minute, local.second} == {9, 0, 0}
      assert DateTime.diff(send.scheduled_at, before, :second) in 0..86_400
      assert Enum.count(Repo.all(SlackDigestEntry), &(&1.alert_id == alert.id)) == 1
    end
  end

  test "grouped and daily actions on one channel each get their own send" do
    alert = AutomationsFixtures.automation_alert_fixture()
    id = Ecto.UUID.generate()
    action = %{"type" => "send_slack", "channel" => "C123", "message" => "unused"}

    expect(Tests, :get_test_case_by_id, 2, fn ^id ->
      {:ok, %{id: id, name: "testPay", module_name: "WalletTests", suite_name: "PaySuite", project_id: alert.project_id}}
    end)

    assert :ok = SendSlackAction.execute(alert, %{type: :test_case, id: id}, Map.put(action, "delivery", "daily"))

    assert :ok =
             SendSlackAction.execute(
               alert,
               %{type: :test_case, id: id},
               Map.put(action, "delivery", "grouped"),
               :recovered
             )

    sends = all_enqueued(worker: SlackDigestWorker)
    assert sends |> Enum.map(& &1.args["delivery"]) |> Enum.sort() == ["daily", "grouped"]
    grouped = Enum.find(sends, &(&1.args["delivery"] == "grouped"))
    assert DateTime.diff(grouped.scheduled_at, DateTime.utc_now(), :second) in 290..300
  end

  test "grouped entries record the event-driven trigger that fired, sharing one pending send" do
    alert = AutomationsFixtures.automation_alert_fixture()
    id = Ecto.UUID.generate()
    action = %{"type" => "send_slack", "channel" => "C123", "message" => "unused", "delivery" => "grouped"}

    expect(Tests, :get_test_case_by_id, 2, fn ^id ->
      {:ok, %{id: id, name: "testPay", module_name: "WalletTests", suite_name: "PaySuite", project_id: alert.project_id}}
    end)

    assert :ok = SendSlackAction.execute(alert, %{type: :test_case, id: id, event: "state_changed_to_muted"}, action)
    assert :ok = SendSlackAction.execute(alert, %{type: :test_case, id: id}, action)

    assert ["state_changed_to_muted", "triggered"] =
             SlackDigestEntry |> Repo.all() |> Enum.map(& &1.event) |> Enum.sort()

    assert [_one_send] = all_enqueued(worker: SlackDigestWorker)
  end

  test "does not enqueue when the test case is missing" do
    alert = AutomationsFixtures.automation_alert_fixture()
    expect(Tests, :get_test_case_by_id, fn _ -> {:error, :not_found} end)
    assert :ok = SendSlackAction.execute(alert, %{type: :test_case, id: Ecto.UUID.generate()}, %{})
    assert all_enqueued(worker: SlackNotificationWorker) == []
  end

  test "does not enqueue when the project is missing" do
    alert = AutomationsFixtures.automation_alert_fixture()
    expect(Tests, :get_test_case_by_id, fn _ -> {:ok, %{}} end)
    expect(Projects, :get_project_by_id, fn _ -> nil end)
    assert :ok = SendSlackAction.execute(alert, %{type: :test_case, id: Ecto.UUID.generate()}, %{})
    assert all_enqueued(worker: SlackNotificationWorker) == []
  end
end
