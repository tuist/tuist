defmodule Tuist.Sandboxes.SimulatorsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.ClickHouseRepo
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxEvent
  alias Tuist.Sandboxes.Simulator
  alias Tuist.Sandboxes.Simulators
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup do
    # Every Mac `create_sandbox/3` boots is a fixture of the caller's account.
    stub(Sandboxes, :create_sandbox, fn account, attrs, _opts ->
      # Pinned to the tested image, not the sandbox default.
      assert %{platform: :darwin, vcpus: 8, memory_mb: 24_576, xcode_version: "27.2", os_version: "macos-26"} = attrs
      {:ok, sandbox_fixture(account: account, platform: :darwin, template: "macos")}
    end)

    # The create script answers the clone's UDID, then the session's devices.
    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      case opts[:env] do
        %{"TUIST_DEVICE" => "iPhone" <> _ = type} ->
          udid = String.upcase(Ecto.UUID.generate())

          devices = %{
            "devices" => %{
              "com.apple.CoreSimulator.SimRuntime.iOS-27-2" => [
                %{"name" => type, "udid" => udid, "state" => "Booted", "isAvailable" => true}
              ]
            }
          }

          {:ok, %{exit_code: 0, stdout: udid <> "\n" <> JSON.encode!(devices), stderr: ""}}

        _delete ->
          {:ok, %{exit_code: 0, stdout: "", stderr: ""}}
      end
    end)

    stub(Sandboxes, :delete, fn sandbox -> Repo.delete(sandbox) end)
    :ok
  end

  test "packs an account's simulators onto its Macs, six to a Mac, and never onto another account's" do
    account = AccountsFixtures.account_fixture()
    other = AccountsFixtures.account_fixture()

    simulators = for _ <- 1..7, do: elem(Simulators.create(account, "iPhone 18 Pro"), 1)
    {:ok, others} = Simulators.create(other, "iPhone 18 Pro")

    hosts = simulators |> Enum.frequencies_by(& &1.sandbox_id) |> Map.values() |> Enum.sort()
    assert hosts == [1, 6]
    assert Enum.all?(simulators, &(&1.state == :ready and is_binary(&1.device_id)))
    refute others.sandbox_id in Enum.map(simulators, & &1.sandbox_id)
    assert Repo.get!(Sandbox, others.sandbox_id).account_id == other.id
  end

  test "a Mac goes with its last simulator" do
    account = AccountsFixtures.account_fixture()
    {:ok, first} = Simulators.create(account, "iPhone 18 Pro")
    {:ok, second} = Simulators.create(account, "iPhone 18")
    assert first.sandbox_id == second.sandbox_id

    {:ok, _} = Simulators.delete(first)
    assert Repo.get(Sandbox, first.sandbox_id)

    {:ok, _} = Simulators.delete(second)
    refute Repo.get(Sandbox, first.sandbox_id)

    # The next create boots a new Mac.
    {:ok, third} = Simulators.create(account, "iPhone 18 Pro")
    refute third.sandbox_id == first.sandbox_id
  end

  test "a failed device create leaves neither its row nor an empty Mac" do
    account = AccountsFixtures.account_fixture()
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 5, stdout: "", stderr: ""}} end)

    assert {:error, {:device_not_found, "iPhone 1"}} = Simulators.create(account, "iPhone 1")
    assert Simulators.list(account) == []
    refute Repo.exists?(from(s in Sandbox, where: s.account_id == ^account.id))
  end

  test "only a completed launch in the registered cloud simulator counts as activation" do
    account = AccountsFixtures.account_fixture()
    {:ok, simulator} = Simulators.create(account, "iPhone 18 Pro")
    other_mac = sandbox_fixture(account: account, platform: :darwin, template: "macos")

    args = %{
      "sandbox_id" => simulator.sandbox_id,
      "session" => simulator.id,
      "device" => simulator.device_id,
      "app_id" => "dev.tuist.App"
    }

    expect(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 6, stdout: "", stderr: ""}} end)
    assert {:error, :app_not_found} = Query.run(:launch_app, account, args)

    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "dev.tuist.App", stderr: ""}} end)
    assert {:ok, _} = Query.run(:launch_app, account, Map.delete(args, "session"))
    assert {:ok, _} = Query.run(:launch_app, account, %{args | "sandbox_id" => other_mac.id})
    assert {:ok, %{app_id: "dev.tuist.App"}} = Query.run(:launch_app, account, args)

    SandboxEvent.Buffer.flush()

    assert ClickHouseRepo.all(
             from(e in SandboxEvent,
               where: e.account_id == ^account.id and e.event == "simulator_app_launched",
               select: {e.sandbox_id, e.source}
             )
           ) == [{simulator.sandbox_id, "api"}]
  end

  test "device actions on a simulator's session keep it; reaping deletes idle and stuck simulators" do
    account = AccountsFixtures.account_fixture()
    {:ok, active} = Simulators.create(account, "iPhone 18 Pro")
    {:ok, idle} = Simulators.create(account, "iPhone 18 Pro")
    long_ago = DateTime.add(DateTime.utc_now(:second), -Simulators.idle_seconds() - 60, :second)
    Repo.update_all(from(s in Simulator), set: [last_active_at: long_ago])

    stuck =
      Repo.insert!(%Simulator{
        account_id: account.id,
        sandbox_id: active.sandbox_id,
        device_type: "iPhone 18 Pro",
        last_active_at: long_ago,
        inserted_at: long_ago
      })

    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: ~s({"devices":{}}), stderr: ""}} end)

    {:ok, _} =
      Query.run(:devices, account, %{"sandbox_id" => active.sandbox_id, "session" => active.id})

    Simulators.reap()

    assert [%{id: id}] = Simulators.list(account)
    assert id == active.id
    refute Repo.get(Simulator, idle.id)
    refute Repo.get(Simulator, stuck.id)
  end
end
