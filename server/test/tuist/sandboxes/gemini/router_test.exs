defmodule Tuist.Sandboxes.Gemini.RouterTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Environment
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.Gemini.Client
  alias Tuist.Sandboxes.Gemini.Router
  alias Tuist.Sandboxes.Sandbox

  setup do
    stub(Environment, :gemini_api_url_override, fn -> nil end)
    stub(Capacity, :admission, fn _env, _session_id -> :ok end)
    :ok
  end

  test "creates a persistent sandbox per environment, passes only the lease token, and reuses it on later interactions" do
    account = account_fixture()

    agent_environment =
      agent_environment_fixture(
        account: account,
        kind: :gemini_managed_agents,
        anthropic_environment_id: "2d08f6d4-env",
        environment_key: "ek_live_never_in_guest"
      )

    sandbox =
      sandbox_fixture(
        account: account,
        agent_environment_id: agent_environment.id,
        anthropic_session_id: "2d08f6d4-env",
        state: :paused
      )

    expect(Sandboxes, :prepare_residency, fn %Sandbox{id: id}, "int_1", [created: false] ->
      assert id == sandbox.id
      {:ok, %{sandbox | state: :running, residency_work_id: "int_1"}}
    end)

    expect(Sandboxes, :start_worker, fn %Sandbox{id: id}, env ->
      assert id == sandbox.id
      assert env["ANTHROPIC_WORK_ID"] == "int_1"
      assert env["SBX_GEMINI_INTERACTION_ID"] == "int_1"
      assert env["SBX_GEMINI_LEASE_TOKEN"] == "lt_v1_short_lived"
      assert env["SBX_GEMINI_ENVIRONMENT_ID"] == "2d08f6d4-env"
      refute Map.has_key?(env, "GEMINI_ENVIRONMENT_KEY")
      refute Map.has_key?(env, "GEMINI_API_KEY")
      refute "ek_live_never_in_guest" in Map.values(env)
      {:ok, %{}}
    end)

    lease = %{
      "interaction_id" => "int_1",
      "environment_id" => "2d08f6d4-env",
      "lease_token" => "lt_v1_short_lived"
    }

    assert :ok = Router.dispatch(agent_environment, lease, heartbeat_interval_ms: 0)
  end

  test "sets SBX_WORKDIR and ANTHROPIC_WORK_ID on macOS sandboxes" do
    account = account_fixture()

    agent_environment =
      agent_environment_fixture(
        account: account,
        kind: :gemini_managed_agents,
        anthropic_environment_id: "mac-env-1",
        environment_key: "ek_mac",
        platform: :darwin,
        template: "macos",
        vcpus: 8,
        memory_mb: 8192,
        workspace_gb: 30
      )

    lease = %{
      "interaction_id" => "int_mac",
      "environment_id" => "mac-env-1",
      "lease_token" => "lt_v1_mac"
    }

    mac_sandbox =
      sandbox_fixture(
        account: account,
        agent_environment_id: agent_environment.id,
        anthropic_session_id: "mac-env-1",
        platform: :darwin,
        state: :paused
      )

    expect(Sandboxes, :prepare_residency, fn %Sandbox{id: id}, "int_mac", [created: false] ->
      assert id == mac_sandbox.id
      {:ok, %{mac_sandbox | state: :running, residency_work_id: "int_mac"}}
    end)

    expect(Sandboxes, :start_worker, fn %Sandbox{id: id}, env ->
      assert id == mac_sandbox.id
      assert env["ANTHROPIC_WORK_ID"] == "int_mac"
      assert env["SBX_WORKDIR"] == Sandboxes.workspace(mac_sandbox)
      {:ok, %{}}
    end)

    assert :ok = Router.dispatch(agent_environment, lease, heartbeat_interval_ms: 0)
  end

  test "releases only its own residency when start_worker fails" do
    account = account_fixture()

    agent_environment =
      agent_environment_fixture(
        account: account,
        kind: :gemini_managed_agents,
        anthropic_environment_id: "err-env-1",
        environment_key: "ek_err"
      )

    sandbox =
      sandbox_fixture(
        account: account,
        agent_environment_id: agent_environment.id,
        anthropic_session_id: "err-env-1",
        state: :running
      )

    expect(Sandboxes, :prepare_residency, fn %Sandbox{id: id}, "int_fail", [created: false] ->
      assert id == sandbox.id
      {:ok, %{sandbox | residency_work_id: "int_fail"}}
    end)

    expect(Sandboxes, :start_worker, fn %Sandbox{}, _env ->
      {:error, :worker_running}
    end)

    expect(Sandboxes, :end_residency, fn sandbox_id, "int_fail" ->
      assert sandbox_id == sandbox.id
      :ok
    end)

    lease = %{
      "interaction_id" => "int_fail",
      "environment_id" => "err-env-1",
      "lease_token" => "lt_v1_fail"
    }

    assert {:error, :worker_running} = Router.dispatch(agent_environment, lease, heartbeat_interval_ms: 0)
  end

  test "retries admission while heartbeating the lease and stops when the lease is cancelled" do
    agent_environment =
      agent_environment_fixture(
        kind: :gemini_managed_agents,
        anthropic_environment_id: "busy-env",
        environment_key: "ek_busy"
      )

    stub(Capacity, :admission, fn _env, "busy-env" -> {:error, :no_room} end)

    expect(Client, :heartbeat, fn "busy-env", "ek_busy", "tuist-test", "int_busy", "lt_v1_busy" ->
      {:ok, :cancelled}
    end)

    lease = %{
      "interaction_id" => "int_busy",
      "environment_id" => "busy-env",
      "lease_token" => "lt_v1_busy"
    }

    assert {:error, :lease_cancelled} =
             Router.dispatch(agent_environment, lease,
               worker_id: "tuist-test",
               heartbeat_interval_ms: 10,
               admission_retry_ms: 30,
               handoff_timeout_ms: 500
             )
  end
end
