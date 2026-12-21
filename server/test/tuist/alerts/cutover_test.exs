defmodule Tuist.Alerts.CutoverTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Alerts
  alias Tuist.Alerts.Cutover
  alias Tuist.Alerts.Workers.AlertWorker
  alias Tuist.Automations
  alias Tuist.Automations.ActionExecutor
  alias Tuist.Automations.Regressions
  alias Tuist.Automations.Regressions.State
  alias Tuist.Repo
  alias Tuist.Slack
  alias TuistTestSupport.Fixtures.AlertsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.SlackFixtures

  setup do
    %{project: ProjectsFixtures.project_fixture()}
  end

  test "shadow and handoff reject a condition whose filters change on conversion", %{project: project} do
    rule = AlertsFixtures.alert_rule_fixture(project: project)
    rule = Repo.update!(Ecto.Changeset.change(rule, scheme: " App "))

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:mismatch, :invalid_condition} = Cutover.shadow(rule, nil, DateTime.utc_now(), :no_data, :no_data)
      end)

    assert log =~ "legacy=no_data migrated=invalid_condition"
    assert {:error, :invalid_condition} = Cutover.migrate(rule.id, legacy_workers_drained: true)
    assert {:ok, _} = Alerts.get_alert_rule(rule.id)
    assert Repo.all(State) == []
  end

  test "bounded batches advance past failures and restart without duplicating completed rules", %{project: project} do
    [first, second, third] =
      Enum.sort_by(for(_ <- 1..3, do: AlertsFixtures.alert_rule_fixture(project: project)), & &1.id)

    Repo.update!(Ecto.Changeset.change(first, slack_webhook_url: nil))
    assert {:error, :legacy_workers_not_drained} = Cutover.migrate_batch()
    assert {:error, :invalid_limit} = Cutover.migrate_batch(legacy_workers_drained: true, limit: 101)
    assert {:error, :invalid_cursor} = Cutover.migrate_batch(legacy_workers_drained: true, after: "bad")
    assert {:ok, page} = Cutover.migrate_batch(legacy_workers_drained: true, limit: 2)
    assert [{_, {:error, :slack_unavailable}}, {_, {:ok, id}}] = page.results
    assert page.next_cursor == second.id
    assert Alerts.migrated_automation_ids(project) == %{second.id => id}

    assert {:ok, %{next_cursor: nil, results: [{_, {:ok, other_id}}]}} =
             Cutover.migrate_batch(legacy_workers_drained: true, after: page.next_cursor)

    SlackFixtures.slack_installation_fixture(account_id: project.account_id)
    assert {:ok, %{results: [{_, {:ok, bot_id}}]}} = Cutover.migrate_batch(legacy_workers_drained: true)
    assert Alerts.migrated_automation_ids(project) == %{first.id => bot_id, second.id => id, third.id => other_id}
    assert {:ok, %{results: [], next_cursor: nil}} = Cutover.migrate_batch(legacy_workers_drained: true)
    assert Repo.aggregate(State, :count) == 3
  end

  test "an executing legacy job prevents handoff even after operator confirmation", %{project: project} do
    rule = AlertsFixtures.alert_rule_fixture(project: project)
    job = Repo.insert!(AlertWorker.new(%{alert_rule_id: rule.id}))
    Repo.update!(Ecto.Changeset.change(job, state: "executing"))
    assert {:error, :legacy_workers_not_drained} = Cutover.migrate(rule.id, legacy_workers_drained: true)
    assert {:ok, _} = Alerts.get_alert_rule(rule.id)
    assert Alerts.migrated_automation_ids(project) == %{}
  end

  test "explicit cutover keeps history and cooldown, encrypts the destination and fences stale work", %{project: project} do
    rule = AlertsFixtures.alert_rule_fixture(project: project, scheme: "App", environment: :ci)
    latest = AlertsFixtures.alert_fixture(alert_rule: rule, inserted_at: DateTime.utc_now(:second))
    assert {:error, :legacy_workers_not_drained} = Cutover.migrate(rule.id)
    assert [original] = Alerts.get_project_alert_rules(project)
    assert {:ok, id} = Cutover.migrate(rule.id, legacy_workers_drained: true)
    assert {:ok, ^id} = Cutover.migrate(rule.id, legacy_workers_drained: true)
    assert Alerts.migrated_automation_ids(project) == %{rule.id => id}
    assert Alerts.get_project_alert_rules(project) == []
    assert Alerts.get_all_alert_rules() == []
    assert {:error, _} = Alerts.update_alert_rule(original, %{name: "Stale"})
    assert {:error, _} = Alerts.delete_alert_rule(original)
    assert :ok = AlertWorker.perform(%Oban.Job{args: %{"alert_rule_id" => rule.id}})
    assert {:ok, alert} = Automations.get_alert(id)
    assert alert.cadence == "10m"
    assert %{"scheme" => "App", "environment" => "ci", "metric" => "p90"} = alert.trigger_config
    assert [action] = alert.trigger_actions
    assert action["message"] == "*{{automation.name}}* triggered."
    assert Slack.decrypt_webhook_url(action["webhook_url_encrypted"]) == {:ok, rule.slack_webhook_url}
    refute JSON.encode!(action) =~ rule.slack_webhook_url
    expect(Alerts, :measure, fn _ -> {:triggered, %{current: 120, previous: 100, deviation: 20.0}} end)
    reject(ActionExecutor, :execute_actions, 4)
    assert :ok = Regressions.evaluate(alert)
    assert Alerts.get_latest_alert(rule.id).id == latest.id
  end

  test "migrated rules repeat after 24 hours without recovery", %{project: project} do
    rule = AlertsFixtures.alert_rule_fixture(project: project)
    {:ok, id} = Cutover.migrate(rule.id, legacy_workers_drained: true)
    {:ok, alert} = Automations.get_alert(id)
    stub(Alerts, :measure, fn _ -> {:triggered, %{current: 120, previous: 100, deviation: 20.0}} end)
    expect(ActionExecutor, :execute_actions, 2, fn _, _, _, :triggered -> :ok end)
    assert :ok = Regressions.evaluate(alert)
    assert :ok = Regressions.evaluate(alert)
    assert %{sequence: 1} = state = Repo.get!(State, id)
    Repo.update!(Ecto.Changeset.change(state, last_triggered_at: DateTime.add(state.last_triggered_at, -24, :hour)))
    assert :ok = Regressions.evaluate(alert)
    assert %{sequence: 2} = Repo.get!(State, id)
  end

  test "reverting a bot destination resumes legacy checks with the new cooldown", %{project: project} do
    rule = AlertsFixtures.alert_rule_fixture(project: project, slack_webhook_url: nil)
    disconnected = Repo.preload(rule, project: [account: :slack_installation])

    assert {:match, :slack_unavailable} =
             Cutover.shadow(disconnected, nil, DateTime.utc_now(), :slack_unavailable, :skipped)

    installation = SlackFixtures.slack_installation_fixture(account_id: project.account_id)
    connected = Repo.preload(rule, project: [account: :slack_installation])
    assert {:match, :no_data} = Cutover.shadow(connected, nil, DateTime.utc_now(), :no_data, :no_data)
    assert {:ok, id} = Cutover.migrate(rule.id, legacy_workers_drained: true)
    {:ok, alert} = Automations.get_alert(id)
    assert [action] = alert.trigger_actions
    assert action["channel"] == rule.slack_channel_id
    refute Map.has_key?(action, "webhook_url_encrypted")
    Repo.delete!(installation)
    expect(Alerts, :measure, 2, fn _ -> {:triggered, %{current: 120, previous: 100, deviation: 20.0}} end)
    assert :ok = Regressions.evaluate(alert)
    refute Alerts.get_latest_alert(rule.id)
    assert %{sequence: 0} = Repo.get!(State, id)
    SlackFixtures.slack_installation_fixture(account_id: project.account_id)
    expect(ActionExecutor, :execute_actions, fn _, _, _, :triggered -> :ok end)
    assert :ok = Regressions.evaluate(alert)
    assert {:error, :automation_deliveries_not_drained} = Cutover.rollback(rule.id)
    assert {:ok, _} = Cutover.rollback(rule.id, automation_deliveries_drained: true)
    assert {:ok, %{enabled: false}} = Automations.get_alert(id)
    assert {:ok, restored} = Alerts.get_alert_rule(rule.id)
    refute Alerts.cooldown_elapsed?(restored)
    assert Alerts.migrated_automation_ids(project) == %{}
  end

  test "rollback detaches only the original project after promotion", %{project: project} do
    other = ProjectsFixtures.project_fixture(account: project.account)
    rule = AlertsFixtures.alert_rule_fixture(project: project)
    {:ok, id} = Cutover.migrate(rule.id, legacy_workers_drained: true)
    {:ok, alert} = Automations.get_alert(id)
    {:ok, shared} = Automations.AccountRules.promote(project.account_id, alert, :all, %{})
    [sibling] = Automations.list_alerts(other.id)

    assert {:ok, _} = Cutover.rollback(rule.id, automation_deliveries_drained: true)
    assert {:ok, %{enabled: false, account_rule_id: nil}} = Automations.get_alert(id)
    assert {:ok, _} = Alerts.get_alert_rule(rule.id)
    assert [%{all_projects: false, alerts: [^sibling]}] = Automations.AccountRules.list(project.account_id)
    assert {:error, :conflict} = Automations.AccountRules.update(shared, :all, %{})
  end

  test "deleting the automation never resurrects the old sender", %{project: project} do
    rule = AlertsFixtures.alert_rule_fixture(project: project)
    {:ok, id} = Cutover.migrate(rule.id, legacy_workers_drained: true)
    {:ok, alert} = Automations.get_alert(id)
    {:ok, _} = Automations.delete_alert(alert)
    assert Alerts.get_project_alert_rules(project) == []
    assert Alerts.migrated_automation_ids(project) == %{}
    assert Repo.get!(Alerts.AlertRule, rule.id).migrated_automation_id == id
  end
end
