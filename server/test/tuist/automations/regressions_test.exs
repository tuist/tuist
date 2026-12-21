defmodule Tuist.Automations.RegressionsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Alerts
  alias Tuist.Automations
  alias Tuist.Automations.ActionExecutor
  alias Tuist.Automations.Alerts.Alert
  alias Tuist.Automations.Regressions
  alias Tuist.Automations.Regressions.State
  alias Tuist.Cache.Analytics
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @action %{"type" => "send_slack", "channel" => "C1", "message" => "Metric changed"}
  @config %{"metric" => "average", "deviation_percentage" => 20, "rolling_window_size" => 10}
  @triggered {:triggered, %{current: 120, previous: 100, deviation: 20.0}}
  @healthy {:healthy, %{current: 99, previous: 100, deviation: -1.0}}

  setup do
    project = ProjectsFixtures.project_fixture()

    attrs = %{
      project_id: project.id,
      name: "Duration",
      monitor_type: "test_run_duration",
      trigger_config: @config,
      trigger_actions: [@action],
      recovery_enabled: true,
      recovery_actions: [@action]
    }

    %{attrs: attrs}
  end

  test "uses category-specific metrics, windows and branch requirements", %{attrs: attrs} do
    for type <- ~w(build_run_duration test_run_duration cache_hit_rate) do
      assert Alert.changeset(%{attrs | monitor_type: type}).valid?

      for {field, value} <- [
            {"metric", "install_size"},
            {"deviation_percentage", 0},
            {"rolling_window_size", -1},
            {"environment", "unsupported"},
            {"states", []},
            {"apply_actions_to_existing_matches", true},
            {"bundle_name", "App"}
          ] do
        changeset = Alert.changeset(%{attrs | monitor_type: type, trigger_config: Map.put(@config, field, value)})
        assert changeset.errors[:trigger_config]
      end
    end

    config = %{"metric" => "download_size", "deviation_percentage" => 10}
    bundle = %{attrs | monitor_type: "bundle_size", trigger_config: config}
    refute Alert.changeset(bundle).valid?
    assert Alert.changeset(%{bundle | trigger_config: Map.put(config, "git_branch", "main")}).valid?
  end

  test "missing cache samples and a zero baseline differ from a healthy comparison", %{attrs: attrs} do
    rule = %Alerts.AlertRule{
      project_id: attrs.project_id,
      category: :cache_hit_rate,
      rolling_window_size: 10,
      metric: :average,
      deviation_percentage: 20
    }

    for pair <- [{nil, 90}, {90, nil}, {90, 0.0}] do
      expect(Analytics, :cache_hit_rate_metric_window_comparison, fn _, _, _, _ -> pair end)
      assert :no_data = Alerts.measure(rule)
    end

    expect(Analytics, :cache_hit_rate_metric_window_comparison, fn _, _, _, _ -> {95, 90} end)
    assert {:healthy, %{deviation: -5.6}} = Alerts.measure(rule)
  end

  test "only a measured recovery re-arms a new regression, even after a day", %{attrs: attrs} do
    {:ok, alert} = Automations.create_alert(attrs)

    expect(ActionExecutor, :execute_actions, fn _, _, %{data: data}, :triggered ->
      assert %{"current" => 120, "previous" => 100, "deviation" => 20.0, "metric" => "average"} = data
      :ok
    end)

    expect(ActionExecutor, :execute_actions, fn _, _, _, :recovered -> :ok end)

    for result <- [@triggered, @triggered, :no_data] do
      expect(Alerts, :measure, fn %{category: :test_run_duration} -> result end)
      assert :ok = Regressions.evaluate(alert)
      assert %{active: true, sequence: 1} = Repo.get!(State, alert.id)
    end

    state = Repo.get!(State, alert.id)
    Repo.update!(Ecto.Changeset.change(state, last_triggered_at: DateTime.add(state.last_triggered_at, -24, :hour)))
    expect(Alerts, :measure, fn _ -> @triggered end)
    assert :ok = Regressions.evaluate(alert)
    assert %{active: true, sequence: 1} = Repo.get!(State, alert.id)

    for result <- [@healthy, @healthy] do
      expect(Alerts, :measure, fn _ -> result end)
      assert :ok = Regressions.evaluate(alert)
      assert %{active: false, sequence: 2} = Repo.get!(State, alert.id)
    end

    expect(ActionExecutor, :execute_actions, fn _, _, _, :triggered -> :ok end)
    expect(Alerts, :measure, fn _ -> @triggered end)
    assert :ok = Regressions.evaluate(alert)
    assert %{active: true, sequence: 3} = Repo.get!(State, alert.id)
  end

  test "recovery publishes even without recovery actions", %{attrs: attrs} do
    {:ok, alert} = Automations.create_alert(%{attrs | recovery_enabled: false, recovery_actions: []})
    expect(Alerts, :measure, fn _ -> @triggered end)
    expect(Alerts, :measure, fn _ -> @healthy end)
    expect(ActionExecutor, :execute_actions, fn _, _, _, :triggered -> :ok end)
    expect(ActionExecutor, :execute_actions, fn [], _, _, :recovered -> :ok end)
    assert :ok = Regressions.evaluate(alert)
    assert :ok = Regressions.evaluate(alert)
    assert %{active: false, sequence: 2} = Repo.get!(State, alert.id)
  end

  test "a failed delivery rolls back state, and a disabled automation rejects stale work", %{attrs: attrs} do
    {:ok, alert} = Automations.create_alert(attrs)
    stub(Alerts, :measure, fn _ -> @triggered end)
    expect(ActionExecutor, :execute_actions, fn _, _, _, _ -> {:error, :retry} end)
    assert {:error, :retry} = Regressions.evaluate(alert)
    refute Repo.get(State, alert.id)
    {:ok, _} = Automations.update_alert(alert, %{enabled: false})
    assert :ok = Regressions.evaluate(alert)
    refute Repo.get(State, alert.id)
  end

  test "a healthy sample begun before a concurrent trigger cannot recover it", %{attrs: attrs} do
    {:ok, alert} = Automations.create_alert(attrs)

    expect(Alerts, :measure, fn _ ->
      assert :ok = Regressions.evaluate(alert)
      @healthy
    end)

    expect(Alerts, :measure, fn _ -> @triggered end)
    expect(ActionExecutor, :execute_actions, fn _, _, _, :triggered -> :ok end)
    assert :ok = Regressions.evaluate(alert)
    assert %{active: true, sequence: 1} = Repo.get!(State, alert.id)
  end
end
