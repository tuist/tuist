defmodule Tuist.Sandboxes.Workers.RetentionWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Repo
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Workers.RetentionWorker
  alias Tuist.Storage

  defp days_ago(days), do: DateTime.add(DateTime.utc_now(), -days, :day)

  test "keeps old paused and errored Amp Orbs until an explicit delete" do
    for state <- [:paused, :error] do
      sandbox = sandbox_fixture(state: state, amp_orb_id: "amp-#{state}", paused_at: days_ago(365))
      Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id), set: [updated_at: days_ago(365)])
      reject(&Nodes.call/4)

      assert :ok = perform_job(RetentionWorker, %{})
      assert Repo.reload!(sandbox).state == state
    end
  end

  test "keeps persistent sandboxes asleep however long, and deletes an errored one past the window" do
    old = days_ago(RetentionWorker.retention_days() + 30)
    paused = sandbox_fixture(state: :paused, persistent: true, node_name: "node-a", paused_at: old)
    archived = sandbox_fixture(state: :archived, persistent: true, node_name: nil, paused_at: old, archive_key: "k")
    errored = sandbox_fixture(state: :error, persistent: true, node_name: "node-b")
    Repo.update_all(from(s in Sandbox, where: s.id == ^errored.id), set: [updated_at: old])
    errored_id = errored.id

    expect(Nodes, :call, fn "node-b", "delete", %{sandbox_id: ^errored_id}, _opts -> {:ok, %{}} end)

    assert :ok = perform_job(RetentionWorker, %{})
    assert %Sandbox{state: :paused} = Repo.reload!(paused)
    assert %Sandbox{state: :archived} = Repo.reload!(archived)
    refute Repo.get(Sandbox, errored.id)
  end

  test "deletes a persistent sandbox asleep longer than the retention its creator set" do
    slept = days_ago(8)
    expired = sandbox_fixture(state: :paused, persistent: true, retention_days: 7, node_name: "node-a", paused_at: slept)
    kept = sandbox_fixture(state: :paused, persistent: true, retention_days: 10, node_name: "node-b", paused_at: slept)
    expired_id = expired.id

    expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: ^expired_id}, _opts -> {:ok, %{}} end)

    assert :ok = perform_job(RetentionWorker, %{})
    refute Repo.get(Sandbox, expired.id)
    assert %Sandbox{state: :paused} = Repo.reload!(kept)
  end

  test "deletes macOS Orbs a week after their pause, which have no archive tier" do
    expired =
      sandbox_fixture(
        state: :paused,
        amp_orb_id: "amp-old",
        platform: :darwin,
        node_name: "mac-a",
        paused_at: days_ago(8)
      )

    fresh = sandbox_fixture(state: :paused, amp_orb_id: "amp-new", platform: :darwin, paused_at: days_ago(6))
    linux = sandbox_fixture(state: :paused, amp_orb_id: "amp-linux", paused_at: days_ago(8))
    expired_id = expired.id

    expect(Nodes, :call, fn "mac-a", "delete", %{sandbox_id: ^expired_id}, _opts -> {:ok, %{}} end)

    assert :ok = perform_job(RetentionWorker, %{})
    refute Repo.get(Sandbox, expired.id)
    assert Repo.reload!(fresh).state == :paused
    assert Repo.reload!(linux).state == :paused
  end

  test "deletes sandboxes paused for longer than the retention window and keeps the rest" do
    expired =
      sandbox_fixture(
        state: :paused,
        node_name: "node-a",
        paused_at: days_ago(RetentionWorker.retention_days() + 1)
      )

    fresh = sandbox_fixture(state: :paused, node_name: "node-a", paused_at: days_ago(1))
    running = sandbox_fixture(state: :running, node_name: "node-a", last_active_at: days_ago(40))
    expired_id = expired.id

    expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: ^expired_id}, _opts -> {:ok, %{}} end)

    assert :ok = perform_job(RetentionWorker, %{})
    assert Repo.get(Sandbox, expired.id) == nil
    assert %Sandbox{state: :paused} = Repo.reload!(fresh)
    assert %Sandbox{state: :running} = Repo.reload!(running)
  end

  test "deletes a sandbox archived off its node once its pause is past the window, with its archive" do
    archived =
      sandbox_fixture(
        state: :archived,
        node_name: nil,
        paused_at: days_ago(RetentionWorker.retention_days() + 1),
        archived_at: days_ago(1),
        archive_key: "sandbox-archives/1/x/y.sbxa"
      )

    fresh = sandbox_fixture(state: :archived, node_name: nil, paused_at: days_ago(1), archive_key: "k")
    orb = sandbox_fixture(state: :archived, node_name: nil, amp_orb_id: "amp", paused_at: days_ago(365))
    reject(&Nodes.call/4)
    expect(Storage, :delete_object, fn "sandbox-archives/1/x/y.sbxa", _actor -> :ok end)

    assert :ok = perform_job(RetentionWorker, %{})
    assert Repo.get(Sandbox, archived.id) == nil
    assert %Sandbox{state: :archived} = Repo.reload!(fresh)
    assert %Sandbox{state: :archived} = Repo.reload!(orb)
  end

  test "falls back to the row's last update when the node paused the sandbox without the server" do
    sandbox = sandbox_fixture(state: :paused, node_name: "node-b", paused_at: nil)

    Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id),
      set: [updated_at: days_ago(RetentionWorker.retention_days() + 1)]
    )

    sandbox_id = sandbox.id

    expect(Nodes, :call, fn "node-b", "delete", %{sandbox_id: ^sandbox_id}, _opts -> {:ok, %{}} end)

    assert :ok = perform_job(RetentionWorker, %{})
    assert Repo.get(Sandbox, sandbox.id) == nil
  end

  test "removes the row even when the node is away, leaving the jail to the orphan sweep" do
    sandbox =
      sandbox_fixture(state: :paused, node_name: "node-gone", paused_at: days_ago(RetentionWorker.retention_days() + 1))

    expect(Nodes, :call, fn "node-gone", "delete", _args, _opts -> {:error, :not_connected} end)

    assert :ok = perform_job(RetentionWorker, %{})
    assert Repo.get(Sandbox, sandbox.id) == nil
  end

  test "deletes sandboxes errored for longer than the retention window, whose jails still hold disk" do
    sandbox = sandbox_fixture(state: :error, node_name: "node-c", error_message: "sandbox died")

    Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id),
      set: [updated_at: days_ago(RetentionWorker.retention_days() + 1)]
    )

    fresh = sandbox_fixture(state: :error, node_name: "node-c", error_message: "sandbox died")
    sandbox_id = sandbox.id

    expect(Nodes, :call, fn "node-c", "delete", %{sandbox_id: ^sandbox_id}, _opts -> {:ok, %{}} end)

    assert :ok = perform_job(RetentionWorker, %{})
    assert Repo.get(Sandbox, sandbox.id) == nil
    assert %Sandbox{state: :error} = Repo.reload!(fresh)
  end
end
