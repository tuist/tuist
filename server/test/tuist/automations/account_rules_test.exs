defmodule Tuist.Automations.AccountRulesTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Automations
  alias Tuist.Automations.AccountRules
  alias Tuist.Automations.Alerts.Alert
  alias Tuist.Automations.Regressions.State
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Webhooks
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @attrs %{
    "name" => "Detect flakes",
    "monitor_type" => "flaky_run_count",
    "trigger_config" => %{"threshold" => 3, "window_type" => "last_days", "window" => "30d"},
    "trigger_actions" => [%{"type" => "add_label", "label" => "flaky"}]
  }

  test "selection changes preserve retained bindings, advance their baseline on condition change and remove deselected bindings" do
    first = ProjectsFixtures.project_fixture()
    second = ProjectsFixtures.project_fixture(account: first.account)
    third = ProjectsFixtures.project_fixture(account: first.account)
    assert {:ok, rule} = AccountRules.create(first.account_id, [first.id, second.id], @attrs)
    assert [removed, retained] = rule.alerts
    refute rule.all_projects
    assert [] = AccountRules.singletons(first.account_id)
    assert [] = Automations.list_alerts(third.id)

    attrs = put_in(@attrs, ["trigger_config", "threshold"], 4)
    assert {:ok, updated} = AccountRules.update(rule, [second.id, third.id], attrs, source: "dashboard")
    assert [existing, added] = updated.alerts
    assert existing.id == retained.id
    assert existing.baseline_generation == 1
    assert added.project_id == third.id
    assert {:error, :not_found} = Automations.get_alert(removed.id)
    assert [%{source: "dashboard", event: "updated"}, %{event: "created"}] = Automations.list_alert_revisions(existing.id)
    assert {:error, :conflict} = AccountRules.delete(rule)
    assert {:ok, _} = AccountRules.delete(updated)
    assert [] = AccountRules.list(first.account_id)
    assert [] = Automations.list_alerts(second.id)
    assert [] = Automations.list_alerts(third.id)
  end

  test "a stale toggle cannot undo another administrator's project selection" do
    first = ProjectsFixtures.project_fixture()
    second = ProjectsFixtures.project_fixture(account: first.account)
    assert {:ok, rule} = AccountRules.create(first.account_id, [first.id], @attrs)
    assert {:ok, _} = AccountRules.update(rule, [first.id, second.id], %{})
    assert {:error, :conflict} = AccountRules.update(rule, [first.id], %{enabled: false})
    assert [%{enabled: true}] = Automations.list_alerts(second.id)
  end

  test "a promotion preserves original history and state and rejects stale standalone edits and deletes" do
    project = ProjectsFixtures.project_fixture()
    other = ProjectsFixtures.project_fixture(account: project.account)
    now = DateTime.utc_now(:second)
    attrs = Map.merge(@attrs, %{"project_id" => project.id, "baseline_established_at" => now})

    assert {:ok, alert} =
             AccountRules.with_project(project.account_id, project.id, fn -> Automations.create_alert(attrs) end)

    state = Repo.insert!(%State{alert_id: alert.id, last_triggered_at: now})
    assert [^alert] = AccountRules.singletons(project.account_id)
    assert [] = AccountRules.list(project.account_id)
    assert {:error, :invalid_targets} = AccountRules.promote(project.account_id, alert, [other.id], %{})
    assert {:ok, rule} = AccountRules.promote(project.account_id, alert, :all, %{})
    assert [original, new] = rule.alerts
    assert original.id == alert.id
    assert original.baseline_established_at == now
    assert original.baseline_generation == alert.baseline_generation
    assert Repo.get!(State, original.id) == state
    assert [%{event: "created"}] = Automations.list_alert_revisions(original.id)
    assert new.project_id == other.id
    assert is_nil(new.baseline_established_at)
    assert [] = AccountRules.singletons(project.account_id)
    assert {:error, :account_managed} = Automations.update_alert(alert, %{"enabled" => false})
    assert {:error, :account_managed} = Automations.delete_alert(alert)
    assert {:error, :not_found} = AccountRules.promote(project.account_id, alert, :all, %{})
  end

  test "all projects enroll through both creation paths without replaying a one-time opt-in" do
    project = ProjectsFixtures.project_fixture()
    attrs = put_in(@attrs, ["trigger_config", "apply_actions_to_existing_matches"], true)
    assert {:ok, rule} = AccountRules.create(project.account_id, :all, attrs)
    assert [current] = rule.alerts
    assert Alert.apply_actions_to_existing_matches?(current)
    refute rule.trigger_config["apply_actions_to_existing_matches"]
    assert {:ok, second} = Projects.create_project(%{name: "second", account: project.account})
    third = Projects.create_project!(%{name: "third", account: project.account})

    for target <- [second, third] do
      alerts = Automations.list_alerts(target.id)
      assert length(alerts) == 2
      binding = Enum.find(alerts, &(&1.account_rule_id == rule.id))
      assert binding.trigger_config == rule.trigger_config
      assert [%{source: "system", event: "created", snapshot: snapshot}] = Automations.list_alert_revisions(binding.id)
      assert snapshot["trigger_actions"] == rule.trigger_actions
    end

    assert [%{all_projects: true, alerts: alerts}] = AccountRules.list(project.account_id)
    assert length(alerts) == 3
    assert {:ok, _} = AccountRules.update(rule, [project.id], %{})
    assert [%{account_rule_id: nil}] = Automations.list_alerts(second.id)
    assert [] = Automations.list_alerts(ProjectsFixtures.project_fixture(account: project.account).id)
  end

  test "transfers replace shared bindings, leave standalone alerts on the project and enforce ownership on stale writes" do
    project = ProjectsFixtures.project_fixture()
    destination = AccountsFixtures.account_fixture()
    {:ok, standalone} = Automations.create_alert(Map.put(@attrs, "project_id", project.id))
    {:ok, source} = AccountRules.create(project.account_id, :all, @attrs)
    {:ok, target} = AccountRules.create(destination.id, :all, @attrs)
    assert target.alerts == []
    project |> Ecto.Changeset.change(account_id: destination.id) |> Repo.update!()

    assert [%{alerts: []}] = AccountRules.list(project.account_id)
    assert [] = AccountRules.singletons(project.account_id)
    assert [^standalone] = AccountRules.singletons(destination.id)
    assert [%{alerts: [binding]}] = AccountRules.list(destination.id)
    assert binding.project_id == project.id
    assert binding.account_rule_id == target.id
    assert {:error, :not_found} = AccountRules.with_project(project.account_id, project.id, fn -> flunk() end)
    assert {:error, :not_found} = AccountRules.promote(project.account_id, standalone, :all, %{})
    assert {:error, :invalid_targets} = AccountRules.update(source, [project.id], %{})
    assert {:error, :not_found} = AccountRules.delete(%{target | account_id: project.account_id})
  end

  test "all-project definitions validate webhook ownership before the first project exists" do
    owner = AccountsFixtures.account_fixture()
    other = AccountsFixtures.account_fixture()

    {:ok, endpoint, _} =
      Webhooks.create_endpoint(owner.id, %{
        "name" => "Alerts",
        "url" => "https://example.com/alerts",
        "event_types" => ["automation.triggered"]
      })

    attrs = Map.put(@attrs, "trigger_actions", [%{"type" => "send_webhook", "webhook_endpoint_id" => endpoint.id}])
    assert {:error, %Ecto.Changeset{}} = AccountRules.create(other.id, :all, attrs)
    assert {:ok, %{alerts: []}} = AccountRules.create(owner.id, :all, attrs)
  end

  test "a webhook toggle batches writes and validates the destination once across projects" do
    first = ProjectsFixtures.project_fixture()
    for _ <- 2..25, do: ProjectsFixtures.project_fixture(account: first.account)

    {:ok, endpoint, _} =
      Webhooks.create_endpoint(first.account_id, %{
        "name" => "Alerts",
        "url" => "https://example.com/alerts",
        "event_types" => ["automation.triggered"]
      })

    attrs = Map.put(@attrs, "trigger_actions", [%{"type" => "send_webhook", "webhook_endpoint_id" => endpoint.id}])
    {:ok, rule} = AccountRules.create(first.account_id, :all, attrs)
    owner = self()
    counter = :counters.new(1, [])
    handler = make_ref()

    :telemetry.attach(
      handler,
      [:tuist, :repo, :query],
      fn _, _, _, _ ->
        if self() == owner, do: :counters.add(counter, 1, 1)
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)
    assert {:ok, updated} = AccountRules.update(rule, :all, %{enabled: false})
    assert :counters.get(counter, 1) < 15
    assert length(updated.alerts) == 25
    assert Enum.all?(updated.alerts, &(not &1.enabled))
    assert [%{event: "updated"}, %{event: "created"}] = Automations.list_alert_revisions(hd(updated.alerts).id)
  end

  test "foreign projects, invalid definitions and failed revisions cannot leave a partial rule" do
    project = ProjectsFixtures.project_fixture()
    other = ProjectsFixtures.project_fixture()
    assert {:error, :invalid_targets} = AccountRules.create(project.account_id, [project.id, other.id], @attrs)
    assert {:error, :invalid_targets} = AccountRules.create(project.account_id, [], @attrs)
    assert {:error, %Ecto.Changeset{}} = AccountRules.create(project.account_id, :all, %{})
    assert {:error, :revision} = AccountRules.create(project.account_id, :all, @attrs, actor_id: -1)
    assert [] = AccountRules.list(project.account_id)
    assert [] = Automations.list_alerts(project.id)
  end
end
