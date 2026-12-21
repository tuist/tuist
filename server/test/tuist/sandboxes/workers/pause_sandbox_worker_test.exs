defmodule Tuist.Sandboxes.Workers.PauseSandboxWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Repo
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Workers.PauseSandboxWorker

  test "pauses a running sandbox with no residency when the epoch matches" do
    sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 3)
    sandbox_id = sandbox.id

    expect(Nodes, :call, fn "node-a", "pause", %{sandbox_id: ^sandbox_id, sync_disks: true}, _opts -> {:ok, %{}} end)

    assert :ok = perform_job(PauseSandboxWorker, %{sandbox_id: sandbox.id, residency_epoch: 3})
    assert %Sandbox{state: :paused} = Repo.reload!(sandbox)
  end

  test "does nothing when a newer residency bumped the epoch" do
    sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 4)
    reject(&Nodes.call/4)

    assert :ok = perform_job(PauseSandboxWorker, %{sandbox_id: sandbox.id, residency_epoch: 3})
    assert %Sandbox{state: :running} = Repo.reload!(sandbox)
  end

  test "does nothing while a worker is resident" do
    sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 3, residency_work_id: "work_1")
    reject(&Nodes.call/4)

    assert :ok = perform_job(PauseSandboxWorker, %{sandbox_id: sandbox.id, residency_epoch: 3})
    assert %Sandbox{state: :running} = Repo.reload!(sandbox)
  end

  test "does nothing when the sandbox is no longer running or is gone" do
    sandbox = sandbox_fixture(state: :paused, node_name: "node-a", residency_epoch: 3)
    reject(&Nodes.call/4)

    assert :ok = perform_job(PauseSandboxWorker, %{sandbox_id: sandbox.id, residency_epoch: 3})
    assert :ok = perform_job(PauseSandboxWorker, %{sandbox_id: Ecto.UUID.generate(), residency_epoch: 3})
  end

  test "succeeds when new work takes the sandbox while the node pauses it" do
    sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 3)

    expect(Nodes, :call, fn "node-a", "pause", _args, _opts ->
      # A command's residency starts outside the sandbox's lock mid-snapshot.
      Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id),
        set: [residency_work_id: "commands"],
        inc: [residency_epoch: 1]
      )

      {:ok, %{}}
    end)

    assert :ok = perform_job(PauseSandboxWorker, %{sandbox_id: sandbox.id, residency_epoch: 3})
    assert %Sandbox{state: :running, residency_work_id: "commands"} = Repo.reload!(sandbox)
  end

  test "returns the node error so the job retries" do
    sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 1)
    expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:error, "snapshot failed"} end)

    assert {:error, "snapshot failed"} = perform_job(PauseSandboxWorker, %{sandbox_id: sandbox.id, residency_epoch: 1})
    assert %Sandbox{state: :running} = Repo.reload!(sandbox)
  end

  test "snoozes while the node still runs an exec, then pauses once it ended" do
    sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 5)
    args = %{sandbox_id: sandbox.id, residency_epoch: 5}

    expect(Nodes, :call, fn "node-a", "pause", _args, _opts ->
      {:error, "sandbox has a worker or exec running: #{sandbox.id}"}
    end)

    assert {:snooze, 15} = perform_job(PauseSandboxWorker, args)
    assert %Sandbox{state: :running} = Repo.reload!(sandbox)

    expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:ok, %{}} end)

    assert :ok = perform_job(PauseSandboxWorker, args)
    assert %Sandbox{state: :paused} = Repo.reload!(sandbox)
  end

  test "snoozes while a macOS host keeps a port forward open, then pauses once it closed" do
    sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 6)
    args = %{sandbox_id: sandbox.id, residency_epoch: 6}

    expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:error, "sandbox has active work"} end)

    assert {:snooze, 15} = perform_job(PauseSandboxWorker, args)
    assert %Sandbox{state: :running} = Repo.reload!(sandbox)

    expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:ok, %{}} end)

    assert :ok = perform_job(PauseSandboxWorker, args)
    assert %Sandbox{state: :paused} = Repo.reload!(sandbox)
  end

  test "snoozes when the node's connection drops mid-pause, then settles when the node already paused it" do
    sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 7)
    args = %{sandbox_id: sandbox.id, residency_epoch: 7}

    expect(Nodes, :await_reconnect, fn "node-a", _gone, _wait_ms -> {:error, :not_connected} end)
    expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:error, :node_disconnected} end)
    assert {:snooze, 15} = perform_job(PauseSandboxWorker, args)

    expect(Nodes, :call, fn "node-a", "pause", _args, _opts ->
      {:error, "sandbox is not running: #{sandbox.id} is paused"}
    end)

    assert :ok = perform_job(PauseSandboxWorker, args)
  end

  test "snoozes while its node is away, then pauses once the node is back" do
    sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 8)
    args = %{sandbox_id: sandbox.id, residency_epoch: 8}

    expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:error, :not_connected} end)
    assert {:snooze, 60} = perform_job(PauseSandboxWorker, args)
    assert %Sandbox{state: :running} = Repo.reload!(sandbox)

    expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:ok, %{}} end)
    assert :ok = perform_job(PauseSandboxWorker, args)
    assert %Sandbox{state: :paused} = Repo.reload!(sandbox)
  end

  test "fails once its node has been away for half an hour" do
    sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 8)
    inserted_at = DateTime.add(DateTime.utc_now(), -31, :minute)

    expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:error, :not_connected} end)

    assert {:error, :not_connected} =
             perform_job(PauseSandboxWorker, %{sandbox_id: sandbox.id, residency_epoch: 8}, inserted_at: inserted_at)
  end

  test "snoozes while a restore's disks still load, then pauses once they are whole" do
    sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 2)
    args = %{sandbox_id: sandbox.id, residency_epoch: 2}

    expect(Nodes, :call, fn "node-a", "pause", _args, _opts ->
      {:error, "sandbox disks are still loading from its archive: #{sandbox.id}"}
    end)

    assert {:snooze, 60} = perform_job(PauseSandboxWorker, args)
    assert %Sandbox{state: :running} = Repo.reload!(sandbox)

    expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:ok, %{}} end)

    assert :ok = perform_job(PauseSandboxWorker, args)
    assert %Sandbox{state: :paused} = Repo.reload!(sandbox)
  end
end
