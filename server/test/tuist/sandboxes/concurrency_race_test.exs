defmodule Tuist.Sandboxes.ConcurrencyRaceTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Ecto.Adapters.SQL.Sandbox, as: SQLSandbox
  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.Concurrency
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Sandbox

  setup do
    :ok = SQLSandbox.checkout(Repo, sandbox: false)
    user = user_fixture(preload: [:account])

    on_exit(fn ->
      SQLSandbox.checkout(Repo, sandbox: false)
      Repo.delete!(user.account)
      Repo.delete!(user)
      SQLSandbox.checkin(Repo)
    end)

    {:ok, account: user.account}
  end

  test "uncommitted creation excludes a simultaneous resume on another node", %{account: account} do
    {:ok, account} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 2, sandbox_memory_gb_limit: 4})
    paused = sandbox_fixture(account: account, state: :paused)
    parent = self()

    task =
      Task.async(fn ->
        :ok = SQLSandbox.checkout(Repo, sandbox: false)

        try do
          Concurrency.admit(account.id, %{vcpus: 2, memory_mb: 4096}, fn ->
            created = sandbox_fixture(account: account, state: :creating)
            send(parent, :reservation_held)

            receive do
              :commit -> {:ok, created}
            after
              5_000 -> raise "test did not release admission transaction"
            end
          end)
        after
          SQLSandbox.checkin(Repo)
        end
      end)

    try do
      assert_receive :reservation_held, 5_000
      reserve_resume = fn -> paused |> Sandbox.update_changeset(%{state: :resuming}) |> Repo.update() end
      assert {:error, :sandbox_account_busy} = Concurrency.admit(account.id, paused, reserve_resume)
      send(task.pid, :commit)
      assert {:ok, _} = Task.await(task)
      assert {:error, :sandbox_concurrency_limit} = Concurrency.admit(account.id, paused, reserve_resume)
      assert Repo.reload!(paused).state == :paused
      assert Concurrency.usage(account.id, :linux) == %{vcpus: 1.0, memory_mb: 4096}
    after
      send(task.pid, :commit)
      Task.shutdown(task)
    end
  end

  test "an admission waits out another transaction briefly holding the account row", %{account: account} do
    paused = sandbox_fixture(account: account, state: :paused)
    parent = self()

    task =
      Task.async(fn ->
        :ok = SQLSandbox.checkout(Repo, sandbox: false)

        try do
          Repo.transaction(fn ->
            Repo.one!(from a in Account, where: a.id == ^account.id, lock: "FOR UPDATE")
            send(parent, :row_held)
            Process.sleep(50)
          end)
        after
          SQLSandbox.checkin(Repo)
        end
      end)

    assert_receive :row_held, 5_000
    reserve_resume = fn -> paused |> Sandbox.update_changeset(%{state: :resuming}) |> Repo.update() end
    assert {:ok, %Sandbox{state: :resuming}} = Concurrency.admit(account.id, paused, reserve_resume)
    Task.await(task)
  end

  # A resume claims the account row under its node's lock, so it must wait
  # outside that transaction rather than answer `account_busy` at once.
  test "a resume waits out another transaction briefly holding the account row", %{account: account} do
    template = "t#{TuistTestSupport.Utilities.unique_integer()}"
    node = "node-#{TuistTestSupport.Utilities.unique_integer()}"

    :ok =
      Nodes.track(node, %{
        capacity: %{memory_bytes: 20 * 1024 * 1024 * 1024, cpus: 16},
        memory: %{},
        disk: %{},
        templates: [%{name: template, tag: "sha-1", ready: true}],
        sandboxes: [],
        daemon_version: "test",
        firecracker_version: "test"
      })

    {:ok, _pid, _info} = Nodes.await_lookup(node)
    paused = sandbox_fixture(account: account, template: template, state: :paused, node_name: node)
    parent = self()

    task =
      Task.async(fn ->
        :ok = SQLSandbox.checkout(Repo, sandbox: false)

        try do
          Repo.transaction(fn ->
            Repo.one!(from a in Account, where: a.id == ^account.id, lock: "FOR UPDATE")
            send(parent, :row_held)
            Process.sleep(100)
          end)
        after
          SQLSandbox.checkin(Repo)
        end
      end)

    assert_receive :row_held, 5_000
    assert {:ok, %Sandbox{state: :resuming}} = Capacity.admit(paused)
    Task.await(task)
  end
end
