defmodule Tuist.Sandboxes.Gemini.ManagerTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  import ExUnit.CaptureLog
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Sandboxes.Gemini.Client
  alias Tuist.Sandboxes.Gemini.Manager
  alias Tuist.Sandboxes.Gemini.Poller
  alias Tuist.Sandboxes.Gemini.Supervisor, as: GeminiSupervisor

  setup :set_mimic_global

  setup do
    start_supervised!({Task.Supervisor, name: GeminiSupervisor.task_supervisor()})
    start_supervised!({DynamicSupervisor, name: GeminiSupervisor.poller_supervisor(), strategy: :one_for_one})

    stub(Client, :lease_interactions, fn _environment_id, _key, _worker_id, _opts ->
      {:ok, %{leases: [], poll_backoff_ms: 5_000}}
    end)

    :ok
  end

  defp poller_elsewhere(agent_environment_id) do
    {:ok, pid} = Agent.start_link(fn -> agent_environment_id end, name: Poller.name(agent_environment_id))
    pid
  end

  test "starts a poller per enabled gemini environment and stops removed or disabled ones" do
    enabled = agent_environment_fixture(kind: :gemini_managed_agents)
    disabled = agent_environment_fixture(kind: :gemini_managed_agents, enabled: false)
    _anthropic = agent_environment_fixture(kind: :managed_agents)
    stale = poller_elsewhere(disabled.id)
    orphan = poller_elsewhere(0)
    manager = start_supervised!({Manager, interval: to_timeout(hour: 1)})

    assert :ok = Manager.reconcile(manager)

    assert pid = Poller.whereis(enabled.id)
    assert Process.alive?(pid)
    assert %{active: 1} = DynamicSupervisor.count_children(GeminiSupervisor.poller_supervisor())
    refute Process.alive?(stale)
    refute Process.alive?(orphan)
  end

  test "treats a poller already registered elsewhere as running" do
    agent_environment = agent_environment_fixture(kind: :gemini_managed_agents)
    elsewhere = poller_elsewhere(agent_environment.id)
    manager = start_supervised!({Manager, interval: to_timeout(hour: 1)})

    log = capture_log(fn -> assert :ok = Manager.reconcile(manager) end)

    refute log =~ "failed to start gemini poller"
    assert Poller.whereis(agent_environment.id) == elsewhere
    assert Process.alive?(elsewhere)
    assert %{active: 0} = DynamicSupervisor.count_children(GeminiSupervisor.poller_supervisor())
  end
end
