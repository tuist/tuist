defmodule Tuist.Sandboxes.Gemini.PollerTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Sandboxes.Gemini.Client
  alias Tuist.Sandboxes.Gemini.Poller
  alias Tuist.Sandboxes.Gemini.Router
  alias Tuist.Sandboxes.Gemini.Supervisor, as: GeminiSupervisor

  setup :set_mimic_global

  setup do
    start_supervised!({Task.Supervisor, name: GeminiSupervisor.task_supervisor()})
    :ok
  end

  defp queue_lease_responses(responses) do
    {:ok, queue} = Agent.start_link(fn -> responses end)

    stub(Client, :lease_interactions, fn _environment_id, _key, _worker_id, _opts ->
      Agent.get_and_update(queue, fn
        [] -> {{:ok, %{leases: [], poll_backoff_ms: 50}}, []}
        [response | rest] -> {response, rest}
      end)
    end)
  end

  test "polls LeaseInteractions and dispatches each claimed lease to Gemini.Router" do
    agent_environment =
      agent_environment_fixture(
        kind: :gemini_managed_agents,
        anthropic_environment_id: "gem-env-1",
        environment_key: "ek_poll"
      )

    test_pid = self()

    lease = %{
      "interaction_id" => "int_1",
      "environment_id" => "gem-env-1",
      "lease_token" => "lt_v1_1"
    }

    queue_lease_responses([{:ok, %{leases: [lease], poll_backoff_ms: 50}}])

    expect(Router, :dispatch, fn %{id: id}, dispatched, opts ->
      send(test_pid, {:dispatched, id, dispatched, opts[:worker_id]})
      :ok
    end)

    start_supervised!({Poller, agent_environment_id: agent_environment.id, poll_interval_ms: 20, worker_id: "tuist-test"})

    assert_receive {:dispatched, env_id, ^lease, "tuist-test"}, 2_000
    assert env_id == agent_environment.id
    assert Poller.whereis(agent_environment.id)
  end

  test "keeps polling through transient errors" do
    agent_environment =
      agent_environment_fixture(
        kind: :gemini_managed_agents,
        anthropic_environment_id: "gem-env-err",
        environment_key: "ek_err"
      )

    test_pid = self()
    lease = %{"interaction_id" => "int_after_err", "environment_id" => "gem-env-err", "lease_token" => "lt_v1_2"}
    queue_lease_responses([{:error, :rate_limited}, {:ok, %{leases: [lease], poll_backoff_ms: 50}}])

    expect(Router, :dispatch, fn _env, ^lease, _opts ->
      send(test_pid, :dispatched)
      :ok
    end)

    pid = start_supervised!({Poller, agent_environment_id: agent_environment.id, poll_interval_ms: 20})

    assert_receive :dispatched, 5_000
    assert Process.alive?(pid)
  end

  test "ignores disabled or non-gemini environments and stops when deleted" do
    disabled = agent_environment_fixture(kind: :gemini_managed_agents, enabled: false)
    assert :ignore = Poller.start_link(agent_environment_id: disabled.id)

    anthropic = agent_environment_fixture(kind: :managed_agents)
    assert :ignore = Poller.start_link(agent_environment_id: anthropic.id)

    agent_environment =
      agent_environment_fixture(
        kind: :gemini_managed_agents,
        anthropic_environment_id: "gem-env-gone",
        environment_key: "ek_gone"
      )

    queue_lease_responses([])

    pid =
      start_supervised!({Poller, agent_environment_id: agent_environment.id, poll_interval_ms: 20, refresh_interval: 50})

    ref = Process.monitor(pid)
    Tuist.Repo.delete!(agent_environment)

    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 2_000
  end

  test "skips polling while the persistent sandbox has an active residency" do
    account = account_fixture()

    agent_environment =
      agent_environment_fixture(
        account: account,
        kind: :gemini_managed_agents,
        anthropic_environment_id: "gem-env-busy",
        environment_key: "ek_busy"
      )

    sandbox_fixture(
      account: account,
      agent_environment_id: agent_environment.id,
      anthropic_session_id: "gem-env-busy",
      state: :running,
      residency_work_id: "int_active"
    )

    test_pid = self()

    stub(Client, :lease_interactions, fn _environment_id, _key, _worker_id, _opts ->
      send(test_pid, :polled_while_busy)
      {:ok, %{leases: [], poll_backoff_ms: 50}}
    end)

    start_supervised!({Poller, agent_environment_id: agent_environment.id, poll_interval_ms: 20})

    refute_receive :polled_while_busy, 120
  end
end
