defmodule Tuist.Automations.ProjectSignalsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Automations
  alias Tuist.Automations.ProjectSignals
  alias Tuist.Automations.Workers.SlackNotificationWorker
  alias TuistTestSupport.Fixtures.AutomationsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @slack %{"type" => "send_slack", "message" => "{{automation.name}} {{event}}", "channel" => "C123"}

  setup do
    project = ProjectsFixtures.project_fixture()

    alert =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        name: "CI <failures>",
        monitor_type: "build_failed",
        trigger_config: %{},
        trigger_actions: [@slack]
      )

    %{project: project, alert: alert}
  end

  test "routes a failure only to matching rules and deduplicates single and batch reports", %{
    project: project,
    alert: alert
  } do
    AutomationsFixtures.automation_alert_fixture(
      monitor_type: "build_failed",
      trigger_config: %{},
      trigger_actions: [@slack]
    )

    data = %{"project_id" => project.id, "build_system" => "xcode", "build_id" => "a123"}
    assert :ok = ProjectSignals.dispatch("build.failed", project.id, data)
    assert :ok = ProjectSignals.dispatch_batch("build.failed", project.id, [{data, "xcode:a123"}])
    assert [job] = all_enqueued(worker: ProjectSignals)
    assert job.args["alert_id"] == alert.id
    assert {:ok, :ok} = ProjectSignals.perform(job)
    assert [slack] = all_enqueued(worker: SlackNotificationWorker)
    message = List.last(slack.args["blocks"])["text"]["text"]
    assert message =~ "CI &lt;failures&gt; triggered"
    assert message =~ "/builds/build-runs/a123"
  end

  test "disabling an automation cancels a queued project event", %{project: project, alert: alert} do
    data = %{"project_id" => project.id, "build_system" => "bazel", "build_id" => "b456"}
    assert :ok = ProjectSignals.dispatch("build.failed", project.id, data)
    assert [job] = all_enqueued(worker: ProjectSignals)
    assert {:ok, _} = Automations.update_alert(alert, %{enabled: false})
    assert {:ok, _} = ProjectSignals.perform(job)
    assert [] = all_enqueued(worker: SlackNotificationWorker)
  end

  test "project events reject test actions and recovery even outside the editor", %{alert: alert} do
    for attrs <- [
          %{trigger_actions: [%{"type" => "change_state", "state" => "muted"}]},
          %{trigger_actions: [Map.put(@slack, "delivery", "grouped")]},
          %{trigger_config: %{"states" => ["skipped"]}},
          %{recovery_enabled: true},
          %{recovery_actions: [@slack]}
        ] do
      assert {:error, %Ecto.Changeset{}} = Automations.update_alert(alert, attrs)
    end
  end
end
