defmodule Tuist.Sandboxes.ConcurrencyTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.Concurrency
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.ProviderEnvironment
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.Sandbox

  test "CPU and RAM independently reject starts before placement and do not insert failed rows" do
    # CPU counts guarantees: a quarter vCPU per GiB of a Linux sandbox's
    # memory, whatever its vCPUs.
    for {limits, running} <- [
          {%{sandbox_vcpus_limit: 1, sandbox_memory_gb_limit: 64}, List.duplicate([vcpus: 16], 4)},
          # A picked guarantee counts in full.
          {%{sandbox_vcpus_limit: 4, sandbox_memory_gb_limit: 64}, [[vcpus: 16, guaranteed_cpu_milli: 4000]]},
          {%{sandbox_vcpus_limit: 32, sandbox_memory_gb_limit: 4}, [[]]}
        ] do
      account = account_fixture()
      {:ok, _} = Concurrency.update_limits(account, limits)
      for attrs <- running, do: sandbox_fixture([account: account] ++ attrs)
      reject(Capacity, :place, 1)
      assert {:error, :sandbox_concurrency_limit} = Sandboxes.create_sandbox(account)
      assert length(Sandboxes.list_sandboxes(account)) == length(running)
    end
  end

  test "Linux and macOS draw on separate budgets" do
    account = account_fixture()

    {:ok, _} =
      Concurrency.update_limits(account, %{
        sandbox_vcpus_limit: 64,
        sandbox_memory_gb_limit: 8,
        sandbox_macos_vcpus_limit: 16
      })

    linux = %Sandbox{platform: :linux, vcpus: 2, memory_mb: 4096}
    mac = %Sandbox{platform: :darwin, vcpus: 8, memory_mb: 8192}

    # Linux memory is full: another Linux sandbox is refused, a Mac is not.
    for _ <- 1..2, do: sandbox_fixture(account: account, vcpus: 2, memory_mb: 4096)
    assert {:error, :sandbox_concurrency_limit} = Concurrency.check(account.id, linux)
    assert :ok = Concurrency.check(account.id, mac)

    # Both Mac slots are taken: another Mac is refused, and Linux still
    # answers only for its own budget.
    for _ <- 1..2, do: sandbox_fixture(account: account, platform: :darwin, vcpus: 8, memory_mb: 8192)
    assert {:error, :sandbox_macos_concurrency_limit} = Concurrency.check(account.id, mac)
    assert {:error, :sandbox_macos_concurrency_limit} = Sandboxes.create_sandbox(account, %{platform: :darwin})
    assert Concurrency.usage(account.id, :linux) == %{vcpus: 2.0, memory_mb: 8192}
    assert Concurrency.usage(account.id, :darwin) == %{vcpus: 16}
  end

  test "cloud simulators' Macs use the simulator limit, not the macOS budget, and paid plans raise both" do
    account = account_fixture()
    {:ok, _} = Concurrency.update_limits(account, %{sandbox_macos_vcpus_limit: 8})

    for _ <- 1..2,
        do: sandbox_fixture(account: account, platform: :darwin, vcpus: 8, memory_mb: 8192, simulator_host: true)

    assert Concurrency.usage(account.id, :darwin) == %{vcpus: 0}
    assert :ok = Concurrency.check(account.id, %Sandbox{platform: :darwin, vcpus: 8, simulator_host: true})
    assert :ok = Concurrency.check(account.id, %Sandbox{platform: :darwin, vcpus: 8})

    # An Android emulator's host still uses the Linux budget.
    {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 1})
    sandbox_fixture(account: account, vcpus: 4, memory_mb: 8192, simulator_host: true)

    assert {:error, :sandbox_concurrency_limit} =
             Concurrency.check(account.id, %Sandbox{platform: :linux, vcpus: 4, memory_mb: 8192, simulator_host: true})

    assert Repo.reload!(account).simulator_concurrency_limit == 4
    Concurrency.raise_to_plan_defaults(account, :pro)
    assert %{simulator_concurrency_limit: 8, sandbox_macos_vcpus_limit: 48} = Repo.reload!(account)
  end

  test "each Mac counts its vCPUs but at least half a host, and paused Macs count nothing" do
    account = account_fixture()
    # The paid default: six half-host Macs.
    {:ok, _} = Concurrency.update_limits(account, %{sandbox_macos_vcpus_limit: 48})
    small = sandbox_fixture(account: account, platform: :darwin, vcpus: 4, memory_mb: 8192)
    sandbox_fixture(account: account, platform: :darwin, vcpus: 16, memory_mb: 16_384)
    assert Concurrency.usage(account.id, :darwin) == %{vcpus: 8 + 16}

    for _ <- 1..3, do: sandbox_fixture(account: account, platform: :darwin, vcpus: 8, memory_mb: 8192)
    # 48 used: a 4-vCPU Mac still needs half a host.
    assert {:error, :sandbox_macos_concurrency_limit} =
             Concurrency.check(account.id, %Sandbox{platform: :darwin, vcpus: 4, memory_mb: 8192})

    Repo.update!(Sandbox.update_changeset(small, %{state: :paused}))
    assert Concurrency.usage(account.id, :darwin) == %{vcpus: 40}
    assert :ok = Concurrency.check(account.id, %Sandbox{platform: :darwin, vcpus: 8, memory_mb: 8192})
  end

  test "a create with a wait is admitted once a sandbox pauses during it, and without one is refused at once" do
    account = account_fixture()
    {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 1, sandbox_memory_gb_limit: 4})
    running = sandbox_fixture(account: account)
    assert {:error, :sandbox_concurrency_limit} = Sandboxes.create_sandbox(account)

    # Refused for the whole wait: still no row.
    assert {:error, :sandbox_concurrency_limit} = Sandboxes.create_sandbox(account, %{}, capacity_wait_ms: 50)
    assert [_running] = Sandboxes.list_sandboxes(account)

    pause = Task.async(fn -> Process.sleep(50) && Repo.update!(Sandbox.update_changeset(running, %{state: :paused})) end)
    expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
    expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

    assert {:ok, %Sandbox{state: :running}} = Sandboxes.create_sandbox(account, %{}, capacity_wait_ms: 5_000)
    Task.await(pause)
  end

  test "an API resume at the limit waits for a sandbox to pause" do
    account = account_fixture()
    {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 1, sandbox_memory_gb_limit: 4})
    running = sandbox_fixture(account: account)
    paused = sandbox_fixture(account: account, state: :paused, node_name: "node-a")
    stub(Nodes, :await_lookup, fn _ -> {:ok, self(), %{}} end)
    stub(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)

    # The test configures Query's wait to 100 ms.
    assert {:error, :sandbox_concurrency_limit} = Query.run(:resume, account, %{"sandbox_id" => paused.id})

    pause = Task.async(fn -> Process.sleep(30) && Repo.update!(Sandbox.update_changeset(running, %{state: :paused})) end)
    assert {:ok, %{state: :running}} = Query.run(:resume, account, %{"sandbox_id" => paused.id})
    Task.await(pause)
  end

  test "execution VMs count against the account's execution concurrency, not its sandbox limits" do
    stub(Nodes, :connected_nodes, fn -> [] end)
    account = account_fixture()
    agent = sandbox_fixture(account: account, state: :running, workspace_gb: 10, memory_mb: 4096)

    account
    |> then(&sandbox_fixture(account: &1, state: :running, workspace_gb: 10, memory_mb: 4096))
    |> Ecto.Changeset.change(purpose: :remote_execution)
    |> Repo.update!()

    assert agent.vcpus == 2
    assert Concurrency.usage(account.id, :linux) == %{vcpus: 1.0, memory_mb: 4096}
  end

  test "Tuist threads' sandboxes, hidden from the account, do not use its limits" do
    account = account_fixture()
    sandbox_fixture(account: account, state: :running, vcpus: 2, memory_mb: 4096)
    other = Repo.insert!(%ProviderEnvironment{account_id: account.id, external_key: "orb-environment"})
    sandbox_fixture(account: account, state: :running, vcpus: 4, memory_mb: 8192, provider_environment_id: other.id)

    for _ <- 1..2 do
      thread = Repo.insert!(%ProviderEnvironment{account_id: account.id, external_key: "threads/#{Ecto.UUID.generate()}"})
      sandbox_fixture(account: account, state: :running, vcpus: 8, memory_mb: 16_384, provider_environment_id: thread.id)
    end

    # Guaranteed vCPUs: a quarter vCPU per GiB of the two account sandboxes.
    assert Concurrency.usage(account.id, :linux) == %{vcpus: 1.0 + 2.0, memory_mb: 4096 + 8192}
  end

  test "in-flight starts reserve quota on different nodes; paused and failed starts release it" do
    account = account_fixture()
    {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 4, sandbox_memory_gb_limit: 8})
    creating = sandbox_fixture(account: account, state: :creating)
    resuming = sandbox_fixture(account: account, state: :resuming)
    assert {:error, :sandbox_concurrency_limit} = Sandboxes.create_sandbox(account)
    Repo.update!(Sandbox.update_changeset(creating, %{state: :paused}))
    assert Concurrency.usage(account.id, :linux) == %{vcpus: 1.0, memory_mb: 4096}

    expect(Capacity, :place, fn sandbox ->
      assert Concurrency.usage(account.id, :linux) == %{vcpus: 2.0, memory_mb: 8192}
      assert sandbox.state == :creating
      {:error, :no_capacity}
    end)

    assert {:error, :no_capacity} = Sandboxes.create_sandbox(account)
    assert Concurrency.usage(account.id, :linux) == %{vcpus: 1.0, memory_mb: 4096}
    Repo.update!(Sandbox.update_changeset(resuming, %{state: :running}))
    assert Concurrency.usage(account.id, :linux) == %{vcpus: 1.0, memory_mb: 4096}
  end

  test "resume checks quota and reserves it before issuing a node command" do
    account = account_fixture()
    {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 2, sandbox_memory_gb_limit: 4})
    running = sandbox_fixture(account: account)
    paused = sandbox_fixture(account: account, state: :paused)
    stub(Nodes, :await_lookup, fn _ -> {:ok, self(), %{}} end)
    assert {:error, :sandbox_concurrency_limit} = Capacity.admit(paused)
    assert Repo.reload!(paused).state == :paused
    Repo.update!(Sandbox.update_changeset(running, %{state: :paused}))
    assert {:ok, %{state: :resuming}} = Capacity.admit(paused)
    assert Concurrency.usage(account.id, :linux) == %{vcpus: 1.0, memory_mb: 4096}
  end

  test "limits are independent of other accounts and cannot be changed in account settings" do
    account = account_fixture()
    sandbox_fixture(account: account_fixture(), vcpus: 8, memory_mb: 16_384)
    assert Concurrency.usage(account.id, :linux) == %{vcpus: 0.0, memory_mb: 0}

    changeset =
      Account.update_changeset(account, %{
        sandbox_vcpus_limit: 999,
        sandbox_memory_gb_limit: 999,
        sandbox_macos_vcpus_limit: 999
      })

    refute Map.has_key?(changeset.changes, :sandbox_vcpus_limit)
    refute Map.has_key?(changeset.changes, :sandbox_memory_gb_limit)
    refute Map.has_key?(changeset.changes, :sandbox_macos_vcpus_limit)
  end

  test "poller leaves new and paused work queued when the account has no compute budget" do
    account = account_fixture()
    {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 2, sandbox_memory_gb_limit: 4})
    environment = agent_environment_fixture(account: account)
    sandbox_fixture(account: account)

    sandbox_fixture(
      account: account,
      agent_environment_id: environment.id,
      anthropic_session_id: "paused-session",
      state: :paused
    )

    refute Capacity.admissible?(environment, "new-session")
    refute Capacity.admissible?(environment, "paused-session")
  end

  test "lowering limits does not interrupt running work and blocks new work" do
    account = account_fixture()
    running = sandbox_fixture(account: account, vcpus: 8, memory_mb: 16_384)
    {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 2, sandbox_memory_gb_limit: 4})
    assert Repo.reload!(running).state == :running
    assert {:error, :sandbox_concurrency_limit} = Sandboxes.create_sandbox(account)
  end

  describe "per-member limits" do
    defp limit_members(account, limit),
      do:
        Concurrency.update_member_limits(
          account,
          %{sandbox_member_limit_enabled: true, sandbox_member_running_limit: limit},
          user_fixture()
        )

    test "a member runs at most the limit, Linux and macOS together; others and unattributed sandboxes don't count" do
      account = account_fixture()
      alice = user_fixture()
      bob = user_fixture()
      {:ok, _} = limit_members(account, 2)

      sandbox_fixture(account: account, created_by_user_id: alice.id)
      sandbox_fixture(account: account, created_by_user_id: bob.id)
      sandbox_fixture(account: account)
      sandbox_fixture(account: account)
      # Paused sandboxes hold no slot.
      sandbox_fixture(account: account, state: :paused, created_by_user_id: alice.id)

      linux = %Sandbox{platform: :linux, vcpus: 2, memory_mb: 4096}
      mac = %Sandbox{platform: :darwin, vcpus: 8, memory_mb: 8192}

      # Alice's second sandbox fits, on either platform.
      assert :ok = Concurrency.check(account.id, %{linux | created_by_user_id: alice.id})
      assert :ok = Concurrency.check(account.id, %{mac | created_by_user_id: alice.id})

      sandbox_fixture(account: account, platform: :darwin, vcpus: 8, memory_mb: 8192, created_by_user_id: alice.id)

      # Her running Mac fills it for Linux too.
      assert {:error, :sandbox_member_concurrency_limit} =
               Concurrency.check(account.id, %{linux | created_by_user_id: alice.id})

      assert :ok = Concurrency.check(account.id, %{linux | created_by_user_id: bob.id})
      # Nobody to name: only the account's limits apply.
      assert :ok = Concurrency.check(account.id, linux)

      reject(Capacity, :place, 1)

      assert {:error, :sandbox_member_concurrency_limit} =
               Sandboxes.create_sandbox(account, %{created_by_user_id: alice.id})
    end

    test "turned off, the number is kept but nothing is refused" do
      account = account_fixture()
      alice = user_fixture()
      {:ok, account} = limit_members(account, 1)
      sandbox_fixture(account: account, created_by_user_id: alice.id)
      request = %Sandbox{platform: :linux, vcpus: 2, memory_mb: 4096, created_by_user_id: alice.id}
      assert {:error, :sandbox_member_concurrency_limit} = Concurrency.check(account.id, request)

      {:ok, account} = Concurrency.update_member_limits(account, %{sandbox_member_limit_enabled: false}, user_fixture())
      assert account.sandbox_member_running_limit == 1
      assert :ok = Concurrency.check(account.id, request)
    end

    test "the account limit still refuses first" do
      account = account_fixture()
      alice = user_fixture()
      {:ok, account} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 1, sandbox_memory_gb_limit: 4})
      {:ok, _} = limit_members(account, 1)
      sandbox_fixture(account: account, created_by_user_id: alice.id)
      request = %Sandbox{platform: :linux, vcpus: 2, memory_mb: 4096, created_by_user_id: alice.id}
      assert {:error, :sandbox_concurrency_limit} = Concurrency.check(account.id, request)
    end

    test "a resume counts against the sandbox's creator" do
      account = account_fixture()
      alice = user_fixture()
      {:ok, _} = limit_members(account, 1)
      running = sandbox_fixture(account: account, created_by_user_id: alice.id)
      paused = sandbox_fixture(account: account, state: :paused, created_by_user_id: alice.id)
      stub(Nodes, :await_lookup, fn _ -> {:ok, self(), %{}} end)

      assert {:error, :sandbox_member_concurrency_limit} = Capacity.admit(paused)
      assert Repo.reload!(paused).state == :paused

      Repo.update!(Sandbox.update_changeset(running, %{state: :paused}))
      assert {:ok, %{state: :resuming}} = Capacity.admit(paused)
    end

    test "Amp Orbs whose creator is not captured yet share one member's limit" do
      account = account_fixture()
      alice = user_fixture()
      {:ok, account} = limit_members(account, 2)
      orb = fn -> %Sandbox{platform: :linux, vcpus: 2, memory_mb: 4096, amp_orb_id: "amp-#{UUIDv7.generate()}"} end

      sandbox_fixture(account: account, amp_orb_id: "amp-#{UUIDv7.generate()}")
      # A captured creator moves the Orb out of the shared group, whether or not
      # the creator is a member; so do sandboxes that are no Orb.
      sandbox_fixture(account: account, amp_orb_id: "amp-#{UUIDv7.generate()}", created_by_user_id: alice.id)

      [account: account, amp_orb_id: "amp-#{UUIDv7.generate()}"]
      |> sandbox_fixture()
      |> Ecto.Changeset.change(amp_creator_user_id: "amp-user-outside")
      |> Repo.update!()

      sandbox_fixture(account: account)
      sandbox_fixture(account: account, amp_orb_id: "amp-#{UUIDv7.generate()}", state: :paused)

      assert :ok = Concurrency.check(account.id, orb.())

      second = sandbox_fixture(account: account, amp_orb_id: "amp-#{UUIDv7.generate()}")
      assert {:error, :sandbox_member_concurrency_limit} = Concurrency.check(account.id, orb.())
      # Other sandboxes nobody can be named for are not held back by the Orbs.
      assert :ok = Concurrency.check(account.id, %Sandbox{platform: :linux, vcpus: 2, memory_mb: 4096})

      # A resume of an unattributed Orb waits for the same room.
      paused = sandbox_fixture(account: account, amp_orb_id: "amp-#{UUIDv7.generate()}", state: :paused)
      stub(Nodes, :await_lookup, fn _ -> {:ok, self(), %{}} end)
      assert {:error, :sandbox_member_concurrency_limit} = Capacity.admit(paused)

      # Capturing the creator frees the place.
      Repo.update!(Ecto.Changeset.change(second, amp_creator_user_id: "amp-user-alice", created_by_user_id: alice.id))
      assert :ok = Concurrency.check(account.id, orb.())

      {:ok, account} = Concurrency.update_member_limits(account, %{sandbox_member_limit_enabled: false}, user_fixture())
      sandbox_fixture(account: account, amp_orb_id: "amp-#{UUIDv7.generate()}")
      sandbox_fixture(account: account, amp_orb_id: "amp-#{UUIDv7.generate()}")
      assert :ok = Concurrency.check(account.id, orb.())
    end

    test "member refusals are not recorded as demand that grows the account's limits" do
      account = account_fixture()
      alice = user_fixture()
      {:ok, _} = limit_members(account, 1)
      sandbox_fixture(account: account, created_by_user_id: alice.id)
      reject(Capacity, :place, 1)

      assert {:error, :sandbox_member_concurrency_limit} =
               Sandboxes.create_sandbox(account, %{created_by_user_id: alice.id})

      assert Repo.aggregate(from(r in "sandbox_limit_refusals", where: r.account_id == ^account.id), :count) == 0
    end

    test "the number must be positive, and set while the limit is on" do
      account = account_fixture()
      assert {:error, changeset} = limit_members(account, 0)
      assert %{sandbox_member_running_limit: [_]} = errors_on(changeset)

      assert {:error, changeset} =
               Concurrency.update_member_limits(account, %{sandbox_member_limit_enabled: true}, user_fixture())

      assert %{sandbox_member_running_limit: ["is required while the limit is on"]} = errors_on(changeset)

      {:ok, account} = limit_members(account, 3)

      assert {:error, _} =
               Concurrency.update_member_limits(account, %{"sandbox_member_running_limit" => ""}, user_fixture())

      {:ok, account} =
        Concurrency.update_member_limits(
          account,
          %{"sandbox_member_limit_enabled" => "false", "sandbox_member_running_limit" => ""},
          user_fixture()
        )

      assert {account.sandbox_member_limit_enabled, account.sandbox_member_running_limit} == {false, nil}
    end

    test "API creates count against the signed-in user or the user who authorized the token, never a parameter" do
      account = account_fixture()
      alice = user_fixture()
      bob = user_fixture()
      test_pid = self()

      stub(Capacity, :place, fn sandbox ->
        send(test_pid, {:placing, sandbox.created_by_user_id})
        {:error, :no_capacity}
      end)

      created_by = fn subject, params ->
        Query.run(:create, account, params, subject)

        # A create waiting for room places the same sandbox several times.
        drain = fn drain, seen ->
          receive do
            {:placing, user_id} -> drain.(drain, [user_id | seen])
          after
            0 -> seen
          end
        end

        assert [user_id | _] = placed = drain.(drain, [])
        assert Enum.uniq(placed) == [user_id]
        user_id
      end

      assert created_by.(alice, %{"created_by_user_id" => bob.id}) == alice.id
      assert created_by.({:mcp_user, alice}, %{}) == alice.id
      assert created_by.(%AuthenticatedAccount{account: account, scopes: [], issued_by: bob}, %{}) == bob.id
      assert created_by.(%AuthenticatedAccount{account: account, scopes: []}, %{}) == nil
    end
  end
end
