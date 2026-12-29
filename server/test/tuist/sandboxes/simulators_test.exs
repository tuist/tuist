defmodule Tuist.Sandboxes.SimulatorsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.ClickHouseRepo
  alias Tuist.Repo
  alias Tuist.Runners.Allowance
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.Concurrency
  alias Tuist.Sandboxes.DeviceActions
  alias Tuist.Sandboxes.Devices
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Pricing
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxEvent
  alias Tuist.Sandboxes.Simulator
  alias Tuist.Sandboxes.SimulatorArtifacts
  alias Tuist.Sandboxes.SimulatorCreate
  alias Tuist.Sandboxes.SimulatorDevices
  alias Tuist.Sandboxes.SimulatorHelper
  alias Tuist.Sandboxes.SimulatorRestore
  alias Tuist.Sandboxes.Simulators
  alias Tuist.Sandboxes.SimulatorWarmFloor
  alias Tuist.Sandboxes.Tasks
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AppBuildsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    # Every Mac `create_sandbox/3` boots is a fixture of the caller's account.
    stub(Sandboxes, :create_sandbox, fn account, attrs, opts ->
      # Pinned to the tested image, not the sandbox default.
      assert %{platform: :darwin, vcpus: 8, memory_mb: 24_576, xcode_version: "27.2", os_version: "macos-27"} = attrs
      # Billed only once simulators are (`Pricing.simulators_billing_started?/0`).
      assert opts[:simulator_host]
      boot_mac(account, opts)
    end)

    # The create script answers the clone's UDID, whether it got a resident
    # helper (0: an image without one), then the session's devices.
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

          {:ok, %{exit_code: 0, stdout: udid <> "\n0\n" <> JSON.encode!(devices), stderr: ""}}

        _delete ->
          {:ok, %{exit_code: 0, stdout: "", stderr: ""}}
      end
    end)

    stub(Sandboxes, :delete, fn sandbox -> Repo.delete(sandbox) end)
    stub(Sandboxes, :hold_host_residency, fn _host, "simulators" -> :ok end)
    :ok
  end

  test "a booted simulator holds its Mac on its host, so the host does not save the VM away once idle" do
    account = AccountsFixtures.account_fixture()
    test = self()

    expect(Sandboxes, :hold_host_residency, fn host, "simulators" ->
      send(test, {:held, host.id})
      :ok
    end)

    {:ok, simulator} = Simulators.create(account, "iPhone 18 Pro")

    assert_received {:held, host_id}
    assert host_id == simulator.sandbox_id
  end

  test "packs an account's simulators four to a Mac, never onto another account's, up to its simulator limit" do
    account = AccountsFixtures.account_fixture()
    other = AccountsFixtures.account_fixture()

    simulators = for _ <- 1..4, do: elem(Simulators.create(account, "iPhone 18 Pro"), 1)
    {:ok, others} = Simulators.create(other, "iPhone 18 Pro")

    assert [mac] = simulators |> Enum.map(& &1.sandbox_id) |> Enum.uniq()
    assert Enum.all?(simulators, &(&1.state == :ready and is_binary(&1.device_id)))
    refute others.sandbox_id == mac
    assert Repo.get!(Sandbox, others.sandbox_id).account_id == other.id

    # Four simulators by default: the fifth answers at once and says what to do.
    ref = TuistTestSupport.TelemetryCapture.attach_event_handlers([[:tuist, :sandboxes, :simulators, :create]])
    assert {:error, {:simulator_limit, 4} = refused} = Simulators.create(account, "iPhone 18 Pro")

    assert_received {[:tuist, :sandboxes, :simulators, :create], ^ref, _measurements,
                     %{boot_source: "", outcome: "refused", code: "simulator_limit"}}

    assert %{status: :too_many_requests, code: "simulator_limit", message: message} = Query.error(refused)
    assert message =~ "running the 4 iOS simulators its simulator limit allows. Delete a simulator"
    assert "simulator_limit" in Query.error_codes()
    assert Repo.aggregate(from(s in Simulator, where: s.account_id == ^account.id), :count) == 4

    # Recorded as demand for the limit to grow by.
    assert Repo.aggregate(
             from(r in "sandbox_limit_refusals", where: r.account_id == ^account.id and r.platform == "simulators"),
             :count
           ) == 1

    # A failed simulator holds no room.
    Repo.update_all(from(s in Simulator, where: s.id == ^hd(simulators).id), set: [state: :failed])
    assert {:ok, _} = Simulators.create(account, "iPhone 18 Pro")

    # A larger limit gives the account another Mac.
    {:ok, account} = Concurrency.update_limits(account, %{simulator_concurrency_limit: 8})
    assert {:ok, sixth} = Simulators.create(account, "iPhone 18 Pro")
    refute sixth.sandbox_id == mac
  end

  test "parallel creates pack onto the account's Mac while it boots, as one Mac of the fleet" do
    # The fleet has room for one Mac: a create that booted another would
    # answer fleet_busy (load test, 2026-12-22: 3 of 4 parallel creates did).
    stub(Tuist.Environment, :simulators_mac_cap, fn -> 1 end)
    account = AccountsFixtures.account_fixture()
    test_pid = self()

    stub(Sandboxes, :create_sandbox, fn account, _attrs, opts ->
      with {:ok, mac} <- boot_mac(account, opts, :creating) do
        send(test_pid, {:booting, self(), mac.id})
        receive do: (:booted -> :ok)
        {:ok, Repo.update!(Ecto.Changeset.change(mac, state: :running))}
      end
    end)

    creates = for _ <- 1..4, do: Task.async(fn -> Simulators.create(account, "iPhone 18 Pro") end)
    assert_receive {:booting, booter, mac_id}, 5_000

    # The other three take the booting Mac's slots instead of booting Macs.
    wait_until(fn -> Repo.aggregate(from(s in Simulator, where: s.sandbox_id == ^mac_id), :count) == 4 end)
    refute_received {:booting, _, _}
    # Each holds its own helper port on it.
    ports = Repo.all(from(s in Simulator, where: s.sandbox_id == ^mac_id, select: s.helper_port))
    assert ports |> Enum.uniq() |> length() == 4
    send(booter, :booted)

    results = Enum.map(creates, &Task.await(&1, 10_000))
    assert Enum.all?(results, &match?({:ok, %Simulator{state: :ready, sandbox_id: ^mac_id}}, &1))
    refute_received {:booting, _, _}
  end

  test "creates packed onto a Mac whose boot failed place themselves again" do
    account = AccountsFixtures.account_fixture()
    test_pid = self()

    stub(Sandboxes, :create_sandbox, fn account, _attrs, opts ->
      with {:ok, mac} <- boot_mac(account, opts, :creating) do
        send(test_pid, {:booting, self(), mac.id})

        receive do
          :fail ->
            Repo.update!(Ecto.Changeset.change(mac, state: :error))
            {:error, :no_capacity}

          :booted ->
            {:ok, Repo.update!(Ecto.Changeset.change(mac, state: :running))}
        end
      end
    end)

    first = Task.async(fn -> Simulators.create(account, "iPhone 18 Pro") end)
    assert_receive {:booting, failing, failed_mac}, 5_000
    second = Task.async(fn -> Simulators.create(account, "iPhone 18 Pro") end)
    wait_until(fn -> Repo.aggregate(from(s in Simulator, where: s.sandbox_id == ^failed_mac), :count) == 2 end)

    send(failing, :fail)
    # The packed create boots a Mac of its own, and the failed Mac goes.
    assert_receive {:booting, booter, mac}, 5_000
    send(booter, :booted)

    assert Task.await(first, 10_000) == {:error, :no_capacity}
    assert {:ok, %Simulator{state: :ready, sandbox_id: ^mac}} = Task.await(second, 10_000)
    refute Repo.get(Sandbox, failed_mac)
  end

  test "creates of one account racing for its last simulators never run more than its limit" do
    account = AccountsFixtures.account_fixture()

    results =
      1..7
      |> Enum.map(fn _ -> Task.async(fn -> Simulators.create(account, "iPhone 18 Pro") end) end)
      |> Enum.map(&Task.await(&1, 10_000))

    assert Enum.count(results, &match?({:ok, _}, &1)) == 4
    assert Enum.count(results, &(&1 == {:error, {:simulator_limit, 4}})) == 3
    assert Simulators.in_use(account.id) == 4
  end

  test "creates of many accounts racing for the last Macs under the cap boot no more than it" do
    stub(Tuist.Environment, :simulators_mac_cap, fn -> 2 end)
    accounts = for _ <- 1..6, do: AccountsFixtures.account_fixture()

    results =
      accounts
      |> Enum.map(&Task.async(fn -> Simulators.create(&1, "iPhone 18 Pro") end))
      |> Enum.map(&Task.await(&1, 10_000))

    assert Enum.count(results, &match?({:ok, _}, &1)) == 2
    assert Enum.count(results, &(&1 == {:error, :no_capacity})) == 4
    assert Repo.aggregate(from(s in Sandbox, where: s.simulator_host and s.platform == :darwin), :count) == 2
  end

  test "an account out of free minutes can't add a simulator to its running Mac" do
    account = AccountsFixtures.account_fixture()
    {:ok, first} = Simulators.create(account, "iPhone 18 Pro")

    stub(Pricing, :simulators_billing_started?, fn -> true end)
    stub(Allowance, :exhausted?, fn ^account -> true end)

    assert Simulators.create(account, "iPhone 18 Pro") == {:error, :allowance_exhausted}
    assert Repo.aggregate(from(s in Simulator, where: s.sandbox_id == ^first.sandbox_id), :count) == 1
  end

  test "records who created a simulator: a user, or an account token that names nobody" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    account = user.account

    {:ok, by_user} = Query.run(:create_simulator, account, %{"device" => "iPhone 18 Pro"}, user)
    assert Simulators.creator(Repo.get!(Simulator, by_user.id)) == %{name: account.name, kind: :user}

    {:ok, {token, _}} =
      Tuist.Accounts.create_account_token(%{account: account, scopes: ["account:sandboxes:write"], name: "ci-bot"})

    subject = %AuthenticatedAccount{account: account, scopes: token.scopes, token_id: token.id}
    {:ok, by_token} = Query.run(:create_simulator, account, %{"device" => "iPhone 18 Pro"}, subject)
    assert Simulators.creator(Repo.get!(Simulator, by_token.id)) == %{name: "ci-bot", kind: :token}

    {:ok, unknown} = Simulators.create(account, "iPhone 18 Pro")
    assert Simulators.creator(unknown) == %{name: nil, kind: :unknown}
  end

  test "a simulator deleted again while its Mac's delete is in flight deletes the Mac once" do
    {:ok, simulator} = Simulators.create(AccountsFixtures.account_fixture(), "iPhone 18 Pro")

    # The user's delete meets the idle reaper's. A second delete of the Mac
    # would take its row first, and this one would raise.
    expect(Sandboxes, :delete, fn mac ->
      {:ok, _} = Simulators.delete(simulator)
      Repo.delete(mac)
    end)

    assert {:ok, _} = Simulators.delete(simulator)
    refute Repo.get(Sandbox, simulator.sandbox_id)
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

    # Each simulator is billed from its boot to its delete, on its Mac.
    SandboxEvent.Buffer.flush()

    assert ClickHouseRepo.all(
             from(e in SandboxEvent,
               where: e.sandbox_id == ^first.sandbox_id and e.event in ["simulator_started", "simulator_stopped"],
               order_by: e.inserted_at,
               select: e.event
             )
           ) == ["simulator_started", "simulator_started", "simulator_stopped", "simulator_stopped"]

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

  test "a create that outlasts its wait answers creating and finishes, or fails, on its own" do
    account = AccountsFixtures.account_fixture()
    test_pid = self()

    stub(Sandboxes, :create_sandbox, fn account, _attrs, opts ->
      send(test_pid, {:placing, self()})

      receive do
        :room -> boot_mac(account, opts)
        :no_room -> {:error, :no_capacity}
      end
    end)

    assert {:ok, %Simulator{state: :creating, sandbox_id: nil} = pending} =
             Simulators.create(account, "iPhone 18 Pro", wait_ms: 0)

    assert {:error, {:invalid_state, :creating}} = Simulators.delete(pending)
    assert_receive {:placing, placer}, 5_000
    send(placer, :room)
    ready = await_state(pending.id, :ready)
    assert ready.sandbox_id && ready.device_id

    # An account without a Mac has to place one.
    other = AccountsFixtures.account_fixture()
    assert {:ok, %Simulator{state: :creating} = refused} = Simulators.create(other, "iPhone 18 Pro", wait_ms: 0)
    assert_receive {:placing, placer}, 5_000
    send(placer, :no_room)

    assert %{state: :failed, sandbox_id: nil, error_code: "fleet_busy", error_message: "Every sandbox host is busy" <> _} =
             await_state(refused.id, :failed)
  end

  defp await_state(id, state, tries \\ 250) do
    case Repo.get!(Simulator, id) do
      %Simulator{state: ^state} = simulator ->
        simulator

      _ when tries > 0 ->
        Process.sleep(20)
        await_state(id, state, tries - 1)
    end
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
           ) == [{simulator.sandbox_id, "simulator"}]
  end

  test "logs and crash reports are read from the simulator's own device, whatever device the caller names" do
    account = AccountsFixtures.account_fixture()
    {:ok, simulator} = Simulators.create(account, "iPhone 18 Pro")
    args = %{"simulator_id" => simulator.id, "device" => "booted", "session" => "other", "app_id" => "dev.tuist.App"}
    test_pid = self()

    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      send(test_pid, {:env, opts[:env]})

      stdout =
        case opts[:env] do
          %{"TUIST_SINCE" => _} ->
            "1\n12:00:01.000 Df App[42:1] newest line\n"

          _crashes ->
            ~s(App-2026-12-14-120000.ips\t{"app_name":"App","bundleID":"dev.tuist.App","timestamp":"2026-12-14 12:00:00.00 +0000","bug_type":"309"}\nOld-2026-12-13.ips\tnot json\n)
        end

      {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}
    end)

    assert {:ok, %{truncated: true, since_seconds: 60, logs: "12:00:01.000 Df App[42:1] newest line\n"}} =
             Query.run({:simulator, :logs}, account, args)

    assert_received {:env, %{"TUIST_DEVICE" => device, "TUIST_SESSION" => session, "TUIST_APP_ID" => "dev.tuist.App"}}
    assert {device, session} == {simulator.device_id, simulator.id}

    assert {:error, {:invalid_input, _}} = Query.run({:simulator, :logs}, account, Map.delete(args, "app_id"))
    assert {:error, {:invalid_input, _}} = Query.run({:simulator, :logs}, account, Map.put(args, "since_seconds", 601))

    assert {:ok, %{crashes: [first, second]}} = Query.run({:simulator, :crashes}, account, args)

    assert first == %{
             name: "App-2026-12-14-120000.ips",
             app_name: "App",
             bundle_id: "dev.tuist.App",
             timestamp: "2026-12-14 12:00:00.00 +0000",
             bug_type: "309"
           }

    assert %{name: "Old-2026-12-13.ips", app_name: nil} = second

    expect(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 12, stdout: "", stderr: ""}} end)
    assert {:error, :crash_not_found} = Query.run({:simulator, :crash}, account, Map.put(args, "name", "../x.ips"))
  end

  test "network capture reads the simulator's own capture, keeps each request's last line, and counts a first look once" do
    account = AccountsFixtures.account_fixture()
    {:ok, simulator} = Simulators.create(account, "iPhone 18 Pro")
    args = %{"simulator_id" => simulator.id, "device" => "booted", "session" => "other"}
    test_pid = self()

    # `b` started before `a` and ended after it: the list keeps first-seen
    # order and each request's newest line, while `a` is still running.
    events = [
      %{"t" => "s", "id" => "b", "method" => "GET", "url" => "https://b.test/", "started_at" => 1_766_400_000_000},
      %{"t" => "s", "id" => "a", "method" => "POST", "url" => "https://a.test/", "started_at" => 1_766_400_000_100},
      %{
        "t" => "e",
        "id" => "b",
        "method" => "GET",
        "url" => "https://b.test/",
        "started_at" => 1_766_400_000_000,
        "status" => 0,
        "error" => "The request timed out.",
        "duration_ms" => 60_000
      }
    ]

    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      send(test_pid, {:env, opts[:env]})

      case opts[:env] do
        %{"TUIST_NETWORK_OP" => "list"} ->
          stdout = JSON.encode!(%{paused: false, full: true, cursor: "7:420", reset: true, more: false, events: events})
          {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}

        %{"TUIST_NETWORK_OP" => "show"} ->
          {:ok, %{exit_code: 17, stdout: "", stderr: ""}}

        %{"TUIST_NETWORK_OP" => "set"} ->
          {:ok, %{exit_code: 0, stdout: ~s({"paused": true, "full": false}), stderr: ""}}
      end
    end)

    assert {:ok, %{requests: [b, a], cursor: "7:420", reset: true, headers_and_bodies: true}} =
             Query.run({:simulator, :network_requests}, account, args)

    assert %{id: "b", state: "failed", status: nil, error: "The request timed out.", duration_ms: 60_000} = b
    assert %{id: "a", method: "POST", state: "pending", duration_ms: nil} = a
    # The capture is the simulator's session's, whatever session the caller names.
    assert_received {:env, %{"TUIST_SESSION" => session, "TUIST_CURSOR" => ""}}
    assert session == simulator.id

    assert {:ok, _} = Query.run({:simulator, :network_requests}, account, Map.put(args, "cursor", "7:420"))
    assert_received {:env, %{"TUIST_CURSOR" => "7:420"}}

    assert {:error, :request_not_found} =
             Query.run({:simulator, :network_request}, account, Map.put(args, "request_id", "gone"))

    assert {:error, {:invalid_input, _}} =
             Query.run({:simulator, :network_settings}, account, Map.put(args, "paused", "maybe"))

    assert {:ok, %{paused: true, headers_and_bodies: false}} =
             Query.run({:simulator, :network_settings}, account, Map.put(args, "paused", true))

    assert_received {:env, %{"TUIST_NETWORK_OP" => "set", "TUIST_PAUSED" => "true", "TUIST_FULL" => ""}}

    # A device created before the host had the library has no capture.
    expect(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 16, stdout: "", stderr: ""}} end)
    assert {:error, :network_unavailable} = Query.run({:simulator, :network_clear}, account, args)

    assert {:error, :network_unavailable} = Simulators.network_requests(%Simulator{platform: :android}, %{})

    SandboxEvent.Buffer.flush()

    assert ClickHouseRepo.all(
             from(e in SandboxEvent,
               where: e.account_id == ^account.id and e.event == "simulator_network_viewed",
               select: e.sandbox_id
             )
           ) == [simulator.sandbox_id]
  end

  @tag :tmp_dir
  test "a first network read reaches the newest 1,000 requests recorded with headers, and the HAR has all of them", %{
    tmp_dir: home
  } do
    account = AccountsFixtures.account_fixture()
    {:ok, simulator} = Simulators.create(account, "iPhone 18 Pro")
    args = %{"simulator_id" => simulator.id}

    # Runs the real script, as the Mac would, against a capture in `home`.
    bin = Path.join(home, "bin")
    File.mkdir_p!(bin)
    File.write!(Path.join(bin, "uname"), "#!/bin/sh\necho Darwin\n")
    # The script's `-T <file>` is the HAR it uploads.
    File.write!(
      Path.join(bin, "curl"),
      ~s(#!/bin/sh\nwhile [ "$1" != -T ]; do shift; done\ncp "$2" "$HOME/uploaded.har"\n)
    )

    for command <- ["uname", "curl"], do: File.chmod!(Path.join(bin, command), 0o755)

    stub(Sandboxes, :exec, fn _sandbox, ["/bin/bash", "-c", script], opts ->
      env = Map.merge(opts[:env], %{"HOME" => home, "PATH" => bin <> ":" <> System.get_env("PATH")})
      {stdout, code} = System.cmd("/bin/bash", ["-c", script], env: env)
      # What an exec's reply holds.
      assert byte_size(stdout) < 1024 * 1024
      {:ok, %{exit_code: code, stdout: stdout, stderr: ""}}
    end)

    line = fn i, type ->
      record = %{
        "t" => type,
        "id" => "r#{i}",
        "method" => "GET",
        "url" => "https://api.test/items/#{i}",
        "started_at" => 1_766_400_000_000 + i
      }

      ended = %{"status" => 200, "duration_ms" => 5, "response_headers" => [["X-Trace", String.duplicate("x", 4000)]]}
      JSON.encode!(if(type == "e", do: Map.merge(record, ended), else: record)) <> "\n"
    end

    capture = Path.join([home, ".tuist", "network", simulator.id])
    File.mkdir_p!(capture)
    log = Path.join(capture, "requests.jsonl")
    File.write!(log, for(i <- 1..1200, type <- ["s", "e"], do: line.(i, type)))

    assert {:ok, %{requests: requests, reset: true, more: false, cursor: cursor}} =
             Query.run({:simulator, :network_requests}, account, args)

    assert Enum.map(requests, & &1.id) == for(i <- 201..1200, do: "r#{i}")
    assert Enum.all?(requests, &(&1.state == "complete"))

    # A line the library is still writing waits for the next read.
    File.write!(log, [line.(1201, "s"), ~s({"t": "e", "id": "r12)], [:append])

    assert {:ok, %{requests: [%{id: "r1201", state: "pending"}], reset: false, more: false}} =
             Query.run({:simulator, :network_requests}, account, Map.put(args, "cursor", cursor))

    assert {:ok, %{size_bytes: size}} = Query.run({:simulator, :network_har}, account, args)
    har = File.read!(Path.join(home, "uploaded.har"))
    assert byte_size(har) == size
    assert %{"log" => %{"entries" => entries}} = JSON.decode!(har)
    assert Enum.map(entries, & &1["request"]["url"]) == for(i <- 1..1200, do: "https://api.test/items/#{i}")

    # Older recorders kept credentials and omitted the capture mode on pending requests.
    url = "https://user:secret@example.com:8443/@me?q=*"
    clean = "https://example.com:8443/@me?q=*"
    request = %{"method" => "GET", "url" => url, "started_at" => 1_766_400_000_000}

    File.write!(log, [
      JSON.encode!(Map.merge(request, %{"t" => "s", "id" => "pending"})),
      "\n",
      JSON.encode!(Map.merge(request, %{"t" => "e", "id" => "metadata", "full" => false})),
      "\n",
      JSON.encode!(Map.merge(request, %{"t" => "e", "id" => "full", "full" => true})),
      "\n"
    ])

    assert {:ok, %{requests: records}} = Query.run({:simulator, :network_requests}, account, args)
    assert Enum.map(records, & &1.url) == [clean, clean, url]

    assert {:ok, %{url: ^clean}} =
             Query.run({:simulator, :network_request}, account, Map.put(args, "request_id", "metadata"))

    assert {:ok, _} = Query.run({:simulator, :network_har}, account, args)
    entries = JSON.decode!(File.read!(Path.join(home, "uploaded.har")))["log"]["entries"]
    assert Enum.map(entries, & &1["request"]["url"]) == [clean, url]
  end

  test "the simulated world and settings reach only the simulator's own device, with checked values as environment" do
    account = AccountsFixtures.account_fixture()
    {:ok, simulator} = Simulators.create(account, "iPhone 18 Pro")
    args = %{"simulator_id" => simulator.id, "device" => "booted", "session" => "other"}
    test_pid = self()

    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      send(test_pid, {:env, opts[:env]})

      stdout =
        case opts[:env] do
          %{"TUIST_APPEARANCE" => _} -> "dark\nenabled\naccessibility-large\n"
          %{"TUIST_TEXT" => _} -> ""
          %{"TUIST_LOCATION" => _} -> ""
          %{"TUIST_PRIVACY" => _} -> ""
          _other -> ""
        end

      {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}
    end)

    own = fn env ->
      assert {env["TUIST_DEVICE"], env["TUIST_SESSION"]} == {simulator.device_id, simulator.id}
      env
    end

    # A route's points go one per line, '.' decimals and ',' between, whatever their type.
    assert {:ok, %{mode: "route", device: device}} =
             Query.run(
               {:simulator, :set_location},
               account,
               Map.merge(args, %{
                 "route" => [%{latitude: 52, longitude: 13.4049999}, %{"latitude" => -33.8688, "longitude" => 151.2093}],
                 "speed_mps" => 1.5
               })
             )

    assert device == simulator.device_id
    assert_received {:env, env}

    assert %{"TUIST_LOCATION" => "route", "TUIST_POINTS" => "52.0,13.4049999\n-33.8688,151.2093", "TUIST_SPEED" => "1.5"} =
             own.(env)

    for bad <- [
          %{"latitude" => 91, "longitude" => 0},
          %{"latitude" => 1},
          %{"latitude" => 1, "longitude" => 2, "clear" => true},
          %{"route" => [%{"latitude" => 1, "longitude" => 2}]},
          %{"scenario" => "City Run"},
          %{}
        ] do
      assert {:error, {:invalid_input, _}} = Query.run({:simulator, :set_location}, account, Map.merge(args, bad))
    end

    assert {:ok, %{mode: "scenario"}} =
             Query.run({:simulator, :set_location}, account, Map.put(args, "scenario", "city_run"))

    assert_received {:env, %{"TUIST_SCENARIO" => "City Run"}}

    # Every setting the device reports comes back, whatever this call changed.
    assert {:ok, %{appearance: "dark", increase_contrast: true, content_size: "accessibility-large"}} =
             Query.run(
               {:simulator, :settings},
               account,
               Map.merge(args, %{"appearance" => "dark", "increase_contrast" => false})
             )

    assert_received {:env, env}
    assert %{"TUIST_APPEARANCE" => "dark", "TUIST_CONTRAST" => "disabled"} = own.(env)
    refute Map.has_key?(env, "TUIST_CONTENT_SIZE")

    assert {:error, {:invalid_input, _}} =
             Query.run({:simulator, :settings}, account, Map.put(args, "content_size", "huge"))

    # An empty operator name is an override (it hides the carrier), not a missing one.
    assert {:ok, %{cleared: false}} =
             Query.run(
               {:simulator, :status_bar},
               account,
               Map.merge(args, %{"time" => "9:41", "operator_name" => "", "battery_level" => 100})
             )

    assert_received {:env, env}
    assert %{"TUIST_TIME" => "9:41", "TUIST_OPERATOR_NAME" => "", "TUIST_BATTERY_LEVEL" => "100"} = own.(env)

    assert {:error, {:invalid_input, _}} = Query.run({:simulator, :status_bar}, account, args)

    assert {:error, {:invalid_input, _}} =
             Query.run({:simulator, :status_bar}, account, Map.merge(args, %{"clear" => true, "time" => "9:41"}))

    assert {:error, {:invalid_input, _}} =
             Query.run(
               {:simulator, :push},
               account,
               Map.merge(args, %{"app_id" => "dev.tuist.App", "payload" => %{"alert" => "x"}})
             )

    big = %{"aps" => %{"alert" => String.duplicate("a", 4096)}}

    assert {:error, {:invalid_input, message}} =
             Query.run({:simulator, :push}, account, Map.merge(args, %{"app_id" => "dev.tuist.App", "payload" => big}))

    assert message =~ "4096"

    assert {:error, {:invalid_input, _}} =
             Query.run({:simulator, :privacy}, account, Map.merge(args, %{"action" => "grant", "service" => "photos"}))

    assert {:error, {:invalid_input, _}} =
             Query.run(
               {:simulator, :privacy},
               account,
               Map.merge(args, %{"action" => "grant", "service" => "camera", "app_id" => "a"})
             )

    assert {:ok, %{app_id: nil}} =
             Query.run({:simulator, :privacy}, account, Map.merge(args, %{"action" => "reset", "service" => "all"}))

    assert_received {:env, %{"TUIST_PRIVACY" => "reset", "TUIST_SERVICE" => "all", "TUIST_APP_ID" => ""}}

    # Push and privacy name an installed app, so their miss says which one, not how to install a build.
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 6, stdout: "", stderr: ""}} end)

    for {verb, params} <- [
          push: %{"app_id" => "dev.tuist.Missing", "payload" => %{"aps" => %{"alert" => "x"}}},
          privacy: %{"action" => "grant", "service" => "photos", "app_id" => "dev.tuist.Missing"}
        ] do
      assert {:error, reason} = Query.run({:simulator, verb}, account, Map.merge(args, params))
      assert %{status: :not_found, code: "app_not_found", message: message} = Query.error(reason)
      assert message =~ "dev.tuist.Missing"
      assert message =~ "list_simulator_apps"
      refute message =~ "app_path"
    end

    # Without a UTF-8 locale, pbcopy stores "é" as MacRoman "√©".
    expect(Sandboxes, :exec, fn _sandbox, cmd, opts ->
      send(test_pid, {:set_clipboard, cmd, opts[:env]})
      {:ok, %{exit_code: 0, stdout: "", stderr: ""}}
    end)

    assert {:ok, _} = Query.run({:simulator, :set_clipboard}, account, Map.put(args, "text", "h\u00E9llo"))
    assert_received {:set_clipboard, cmd, %{"TUIST_TEXT" => "h\u00E9llo"}}
    assert inspect(cmd) =~ "export LANG=en_US.UTF-8"

    # The pasteboard holds more than a response carries, cut inside "é".
    expect(Sandboxes, :exec, fn _sandbox, _cmd, _opts ->
      {:ok, %{exit_code: 0, stdout: "1\nh\u00E9llo \xC3", stderr: ""}}
    end)

    assert {:ok, %{text: "h\u00E9llo ", truncated: true}} = Query.run({:simulator, :clipboard}, account, args)

    apps_stdout =
      ~s(dev.tuist.App\tTuist\t1.2\t[{"CFBundleURLSchemes":["tuist","tuist-dev"]},{"CFBundleURLName":"x"}]\n) <>
        "dev.tuist.Bare\t\t\t[]\n"

    expect(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: apps_stdout, stderr: ""}} end)

    assert {:ok,
            %{
              apps: [%{app_id: "dev.tuist.App", name: "Tuist", version: "1.2", url_schemes: ["tuist", "tuist-dev"]}, bare]
            }} =
             Query.run({:simulator, :apps}, account, args)

    assert bare == %{app_id: "dev.tuist.Bare", name: nil, version: nil, url_schemes: []}

    # Rejected inputs never reached the Mac.
    refute_received {:env, %{"TUIST_LOCATION" => "set"}}
  end

  test "a stopped recording goes to the account's storage, and stopping without one is not_recording" do
    account = AccountsFixtures.account_fixture()
    {:ok, simulator} = Simulators.create(account, "iPhone 18 Pro")
    args = %{"simulator_id" => simulator.id}
    test_pid = self()

    expect(Commands, :start, fn _sandbox, params ->
      send(test_pid, {:start_env, params.env})
      {:ok, %{id: Ecto.UUID.generate()}}
    end)

    assert {:ok, %{recording: true, max_seconds: 300}} = Query.run({:simulator, :record_start}, account, args)
    assert_received {:start_env, %{"TUIST_DEVICE" => device, "TUIST_SESSION" => session}}
    assert {device, session} == {simulator.device_id, simulator.id}

    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      send(test_pid, {:upload_url, opts[:env]["TUIST_UPLOAD_URL"]})
      {:ok, %{exit_code: 0, stdout: "3577509\n", stderr: ""}}
    end)

    assert {:ok, %{size_bytes: 3_577_509, mime_type: "video/mp4", url: url}} =
             Query.run({:simulator, :record_stop}, account, args)

    assert_received {:upload_url, upload_url}
    assert is_binary(upload_url) and upload_url != url
    # Kept as the simulator's artifact, outliving the simulator.
    assert url =~ SimulatorArtifacts.object_prefix(account.id)

    assert [%{kind: :recording, size_bytes: 3_577_509, device_type: "iPhone 18 Pro"} = recording] =
             SimulatorArtifacts.list(account, simulator.id)

    assert upload_url =~ SimulatorArtifacts.key(recording)

    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 11, stdout: "", stderr: ""}} end)
    assert {:error, :not_recording} = Query.run({:simulator, :record_stop}, account, args)
    # A failed stop keeps nothing.
    assert [_recording] = SimulatorArtifacts.list(account, simulator.id)

    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "", stderr: ""}} end)
    assert {:ok, _} = Simulators.delete(Repo.get!(Simulator, simulator.id))
    assert [%{id: id}] = SimulatorArtifacts.list(account, simulator.id)
    assert id == recording.id
  end

  test "a simulator's screenshot is kept in the account's storage, and a storage failure still answers the capture" do
    account = AccountsFixtures.account_fixture()
    other = AccountsFixtures.account_fixture()
    {:ok, simulator} = Simulators.create(account, "iPhone 18 Pro")
    args = %{"simulator_id" => simulator.id}
    test_pid = self()
    jpeg = <<0xFF, 0xD8, 0xFF, 0xE0>> <> :crypto.strong_rand_bytes(64)

    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts ->
      {:ok, %{exit_code: 0, stdout: "1206 2622\n" <> Base.encode64(jpeg), stderr: ""}}
    end)

    expect(Tuist.Storage, :put_object, fn key, content, actor ->
      send(test_pid, {:put, key, content, actor.id})
      :ok
    end)

    assert {:ok, %{data: data, width: 1206, height: 2622, target: "device"}} =
             Query.run({:simulator, :screenshot}, account, args)

    assert Base.decode64!(data) == jpeg

    assert [%{kind: :screenshot, width: 1206, height: 2622, content_type: "image/jpeg"} = shot] =
             SimulatorArtifacts.list(account, simulator.id)

    assert shot.size_bytes == byte_size(jpeg)
    assert_received {:put, key, ^jpeg, account_id}
    assert {key, account_id} == {SimulatorArtifacts.key(shot), account.id}
    assert String.starts_with?(key, SimulatorArtifacts.object_prefix(account.id) <> simulator.id <> "/")
    # Another account sees none of them.
    assert SimulatorArtifacts.list(other, simulator.id) == []
    assert {:error, :artifact_not_found} = SimulatorArtifacts.get(other, shot.id)

    # Agents also capture a simulator through the sandbox device tool, naming
    # its host and session; a session that is no simulator keeps nothing.
    stub(Tuist.Storage, :put_object, fn _key, _content, _actor -> :ok end)
    device_args = %{"sandbox_id" => simulator.sandbox_id, "session" => simulator.id, "device" => simulator.device_id}
    assert {:ok, %{width: 1206}} = Query.run(:screenshot, account, device_args)
    assert [_, _] = SimulatorArtifacts.list(account, simulator.id)
    assert {:ok, _} = Query.run(:screenshot, account, %{device_args | "session" => Ecto.UUID.generate()})
    assert [_, _] = SimulatorArtifacts.list(account, simulator.id)

    expect(Tuist.Storage, :put_object, fn _key, _content, _actor -> {:error, :unavailable} end)
    assert {:ok, %{width: 1206}} = Query.run({:simulator, :screenshot}, account, args)
    assert [_, _] = SimulatorArtifacts.list(account, simulator.id)
  end

  test "artifacts past their retention are deleted with their objects, and kept when storage refuses" do
    account = AccountsFixtures.account_fixture()
    {:ok, simulator} = Simulators.create(account, "iPhone 18 Pro")
    now = DateTime.utc_now(:second)
    days = SimulatorArtifacts.retention_days()

    insert = fn age_days ->
      Repo.insert!(%Tuist.Sandboxes.SimulatorArtifact{
        id: Ecto.UUID.generate(),
        account_id: account.id,
        simulator_id: simulator.id,
        platform: :ios,
        device_type: "iPhone 18 Pro",
        kind: :screenshot,
        content_type: "image/jpeg",
        size_bytes: 10,
        inserted_at: DateTime.add(now, -age_days, :day)
      })
    end

    expired = insert.(days + 1)
    kept = insert.(days - 1)
    test_pid = self()

    expect(Tuist.Storage, :delete_objects, fn _keys, _actor -> {:error, :unavailable} end)
    assert :ok = SimulatorArtifacts.delete_expired(now)
    assert length(SimulatorArtifacts.list(account, simulator.id)) == 2

    expect(Tuist.Storage, :delete_objects, fn keys, _actor ->
      send(test_pid, {:deleted, keys})
      :ok
    end)

    assert :ok = SimulatorArtifacts.delete_expired(now)
    assert_received {:deleted, [key]}
    assert key == SimulatorArtifacts.key(expired)
    assert [%{id: id}] = SimulatorArtifacts.list(account, simulator.id)
    assert id == kept.id
  end

  test "each Android emulator gets its own android Linux host, apart from the account's Macs, and installs APK Previews" do
    account = AccountsFixtures.account_fixture()
    test_pid = self()

    stub(Sandboxes, :create_sandbox, fn
      account, %{platform: :darwin}, opts ->
        boot_mac(account, opts)

      account, attrs, opts ->
        assert %{platform: :linux, template: "android", vcpus: 4, memory_mb: 8192, workspace_gb: 16} = attrs
        assert opts[:simulator_host]
        boot_host(account, opts, platform: :linux, template: "android")
    end)

    # The emulator runs as a command that holds the host awake.
    stub(Commands, :start, fn _sandbox, params ->
      send(test_pid, {:emulator, params.env})
      {:ok, %{id: Ecto.UUID.generate()}}
    end)

    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      send(test_pid, {:exec, opts[:env]})

      stdout =
        case opts[:env] do
          %{"TUIST_APP_URL" => _} ->
            "dev.tuist.android"

          %{"TUIST_UPLOAD_URL" => _} ->
            "4096\n"

          %{"TUIST_DEVICE" => "iPhone" <> _ = type} ->
            udid = String.upcase(Ecto.UUID.generate())
            device = %{"name" => type, "udid" => udid, "state" => "Booted", "isAvailable" => true}
            udid <> "\n0\n" <> JSON.encode!(%{"devices" => %{"iOS-27-2" => [device]}})

          %{"TUIST_DEVICE" => "pixel" <> _ = type} ->
            device = %{"name" => type, "udid" => "emulator-5554", "state" => "Booted", "isAvailable" => true}
            "emulator-5554\n" <> JSON.encode!(%{"devices" => %{"Android-14" => [device]}})

          _ ->
            ""
        end

      {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}
    end)

    {:ok, mac_simulator} = Simulators.create(account, "iPhone 18 Pro")

    # Closed until the account's flag opens it, before any host boots.
    stub(Tuist.FeatureFlags, :cloud_simulators_enabled?, fn ^account -> false end)
    assert {:error, {:platform_not_enabled, :android}} = Simulators.create(account, nil, platform: :android)
    assert {:error, {:platform_not_enabled, :ios}} = Simulators.create(account, "iPhone 18 Pro")
    refute_received {:emulator, _}

    stub(Tuist.FeatureFlags, :cloud_simulators_enabled?, fn ^account -> true end)
    emulators = for _ <- 1..2, do: elem(Simulators.create(account, nil, platform: :android), 1)

    assert emulators |> Enum.map(& &1.sandbox_id) |> Enum.uniq() |> length() == 2
    refute mac_simulator.sandbox_id in Enum.map(emulators, & &1.sandbox_id)

    assert Enum.all?(
             emulators,
             &match?(%{platform: :android, device_type: "pixel_7", device_id: "emulator-5554", state: :ready}, &1)
           )

    [emulator | _] = emulators
    assert_received {:emulator, %{"TUIST_DEVICE" => "pixel_7", "TUIST_SESSION" => session}}
    assert session == hd(emulators).id

    project = ProjectsFixtures.project_fixture(account_id: account.id)

    subject = %AuthenticatedAccount{
      account: account,
      scopes: ["project:previews:read"],
      all_projects: true
    }

    apk_preview = AppBuildsFixtures.preview_fixture(project: project)

    AppBuildsFixtures.app_build_fixture(
      preview: apk_preview,
      supported_platforms: [:ios_simulator]
    )

    apk =
      AppBuildsFixtures.app_build_fixture(
        preview: apk_preview,
        type: :apk,
        supported_platforms: [:android]
      )

    ios_preview = AppBuildsFixtures.preview_fixture(project: project)

    AppBuildsFixtures.app_build_fixture(
      preview: ios_preview,
      supported_platforms: [:ios_simulator]
    )

    assert {:ok, %{app_id: "dev.tuist.android", device: "emulator-5554"}} =
             Simulators.install(emulator, {:preview, apk_preview.id}, subject: subject)

    assert_received {:exec, %{"TUIST_APP_URL" => url, "TUIST_SESSION" => session}}
    assert session == emulator.id
    assert url =~ "/previews/#{apk.id}.apk"

    assert {:error, :preview_not_runnable} = Simulators.install(emulator, {:preview, ios_preview.id}, subject: subject)

    # The emulator records itself: the start is a script, not a command of
    # its own, and the stop hands back an MP4 as a Mac does.
    args = %{"simulator_id" => emulator.id}
    assert_received {:emulator, _second_emulator}
    assert {:ok, %{recording: true, max_seconds: 300}} = Query.run({:simulator, :record_start}, account, args)
    refute_received {:emulator, _}

    assert {:ok, %{size_bytes: 4096, mime_type: "video/mp4"}} = Query.run({:simulator, :record_stop}, account, args)
    assert_received {:exec, %{"TUIST_UPLOAD_URL" => _, "TUIST_SESSION" => ^session}}

    expect(Sandboxes, :exec, fn _sandbox, cmd, _opts ->
      assert inspect(cmd) =~ "pm list packages -3"
      {:ok, %{exit_code: 0, stdout: "dev.tuist.android\t\t2.4.0\t[]\n", stderr: ""}}
    end)

    assert {:ok,
            %{
              device: "emulator-5554",
              apps: [%{app_id: "dev.tuist.android", name: nil, version: "2.4.0", url_schemes: []}]
            }} = Query.run({:simulator, :apps}, account, args)
  end

  test "Android creates claim the warm pool's unowned emulators with their hosts, within their own limits" do
    account = AccountsFixtures.account_fixture()
    user = AccountsFixtures.user_fixture()
    test_pid = self()
    stub(Tuist.Environment, :simulators_android_warm, fn -> 1 end)

    # A warm host boots for no account, and its emulator's command with it.
    stub(Sandboxes, :create_unowned_sandbox, fn attrs, _opts ->
      assert %{platform: :linux, template: "android", vcpus: 4, memory_mb: 8192, workspace_gb: 16} = attrs
      send(test_pid, :warm_host_booted)
      host = sandbox_fixture(platform: :linux, template: "android", vcpus: 4, memory_mb: 8192, simulator_host: true)
      Repo.update_all(from(s in Sandbox, where: s.id == ^host.id), set: [account_id: nil])
      {:ok, %{host | account_id: nil}}
    end)

    stub(Sandboxes, :create_sandbox, fn account, attrs, opts ->
      assert %{platform: :linux, template: "android"} = attrs
      send(test_pid, {:host_booted, account.id})
      boot_host(account, opts, platform: :linux, template: "android", vcpus: 4, memory_mb: 8192)
    end)

    stub(Commands, :start, fn sandbox, _params ->
      now = DateTime.utc_now()

      Repo.insert_all("sandbox_commands", [
        %{
          id: Ecto.UUID.dump!(Ecto.UUID.generate()),
          sandbox_id: Ecto.UUID.dump!(sandbox.id),
          account_id: sandbox.account_id,
          command: "emulator",
          deadline_at: DateTime.add(now, 6, :hour),
          inserted_at: now,
          updated_at: now
        }
      ])

      {:ok, %{id: Ecto.UUID.generate()}}
    end)

    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      stdout =
        case opts[:env] do
          %{"TUIST_DEVICE" => "pixel" <> _ = type} ->
            device = %{"name" => type, "udid" => "emulator-5554", "state" => "Booted"}
            "emulator-5554\n" <> JSON.encode!(%{"devices" => %{"Android-14" => [device]}})

          _ ->
            ""
        end

      {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}
    end)

    # The pool boots up to its size, owned by nobody, so no account lists it.
    assert :ok = Simulators.refill_warm()
    warm = await_warm()
    assert_received :warm_host_booted
    assert Repo.get!(Sandbox, warm.sandbox_id).account_id == nil
    assert Simulators.list(account) == []
    assert :ok = Simulators.refill_warm()
    refute_received :warm_host_booted

    # An account whose limits refuse the host boots its own, cold.
    {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 1, sandbox_memory_gb_limit: 4})
    assert {:ok, cold} = Simulators.create(account, nil, platform: :android)
    assert cold.id != warm.id
    assert_received {:host_booted, account_id}
    assert account_id == account.id
    assert Repo.get!(Simulator, warm.id).account_id == nil
    Simulators.delete(cold)

    # Within them, the create takes the warm emulator, its host and its
    # command, booting none, and its billed session starts at the claim.
    {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 64, sandbox_memory_gb_limit: 256})
    assert {:ok, claimed} = Simulators.create(account, nil, platform: :android, created_by_user_id: user.id)
    refute_received {:host_booted, _}

    assert %{id: id, account_id: account_id, state: :ready, device_id: "emulator-5554", created_by_user_id: user_id} =
             claimed

    assert {id, account_id, user_id} == {warm.id, account.id, user.id}
    host = Repo.get!(Sandbox, warm.sandbox_id)
    assert {host.account_id, host.created_by_user_id} == {account.id, user.id}

    assert Repo.all(
             from(c in "sandbox_commands", where: c.sandbox_id == type(^host.id, :binary_id), select: c.account_id)
           ) ==
             [account.id]

    SandboxEvent.Buffer.flush()

    assert ClickHouseRepo.all(
             from(e in SandboxEvent,
               where: e.sandbox_id == ^host.id,
               order_by: e.event,
               select: {e.account_id, e.event, e.boot_source}
             )
           ) == [{account.id, "created", ""}, {account.id, "simulator_started", ""}, {account.id, "started", "warm"}]

    # Demand grows the pool past its minimum, and it shrinks back after.
    pool = from(s in Simulator, where: is_nil(s.account_id) and s.state == :ready)
    stub(SimulatorWarmFloor, :for_platform, fn :android -> {:ok, 3} end)
    assert :ok = Simulators.refill_warm()
    wait_until(fn -> Repo.aggregate(pool, :count) == 3 end)
    stub(SimulatorWarmFloor, :for_platform, fn :android -> {:ok, 0} end)
    assert :ok = Simulators.refill_warm()
    assert Repo.aggregate(pool, :count) == 1

    # The pool refills, and its emulators outlive the idle timeout until they
    # are an hour old.
    assert :ok = Simulators.refill_warm()
    next = await_warm()
    hour_ago = DateTime.add(DateTime.utc_now(:second), -3601, :second)
    Repo.update_all(from(s in Simulator, where: s.id == ^next.id), set: [last_active_at: hour_ago])
    Simulators.reap()
    assert Repo.get(Simulator, next.id)

    Repo.update_all(from(s in Simulator, where: s.id == ^next.id), set: [inserted_at: hour_ago])
    Simulators.reap()
    refute Repo.get(Simulator, next.id)
    refute Repo.get(Sandbox, next.sandbox_id)
    assert Repo.get!(Simulator, claimed.id).account_id == account.id
  end

  test "iOS creates fill the account's Mac first, then claim a warm Mac, which stays the account's" do
    account = AccountsFixtures.account_fixture()
    test_pid = self()
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 1 end)

    stub(Sandboxes, :create_unowned_sandbox, fn attrs, opts ->
      assert %{platform: :darwin, vcpus: 8, memory_mb: 24_576, xcode_version: "27.2"} = attrs
      boot_mac(nil, opts)
    end)

    stub(Sandboxes, :create_sandbox, fn account, _attrs, opts ->
      with {:ok, _mac} = booted <- boot_mac(account, opts) do
        send(test_pid, :mac_booted)
        booted
      end
    end)

    # The pool's Mac boots for no account, with an iPhone booted on it.
    assert :ok = Simulators.refill_warm()
    warm = await_warm()
    assert %{platform: :ios, device_type: "iPhone 18 Pro", state: :ready} = warm
    assert Repo.get!(Sandbox, warm.sandbox_id).account_id == nil

    # Without a Mac of its own, the account claims the warm one.
    assert {:ok, %{id: id, sandbox_id: mac_id}} = Simulators.create(account, "iPhone 18 Pro")
    assert {id, mac_id} == {warm.id, warm.sandbox_id}
    assert Repo.get!(Sandbox, mac_id).account_id == account.id
    refute_received :mac_booted

    # The claimed Mac takes its next three even with a warm Mac waiting, and
    # the fifth claims that one. Watched, it boots no spare meanwhile.
    watch(id)
    assert :ok = Simulators.refill_warm()
    next = await_warm()
    packed = for _ <- 1..3, do: elem(Simulators.create(account, "iPhone 18 Pro"), 1)
    assert Enum.all?(packed, &(&1.sandbox_id == mac_id))
    assert Repo.get!(Simulator, next.id).account_id == nil

    # A claimed simulator counts toward the account's limit, so at the
    # default of four the fifth claims none, and the warm Mac stays in the
    # pool.
    assert {:error, {:simulator_limit, 4}} = Simulators.create(account, "iPhone 18 Pro")
    assert Repo.get!(Simulator, next.id).account_id == nil

    {:ok, account} = Concurrency.update_limits(account, %{simulator_concurrency_limit: 8})
    assert {:ok, %{id: fifth}} = Simulators.create(account, "iPhone 18 Pro")
    assert fifth == next.id
    refute_received :mac_booted

    # The refused fifth is recorded too, before it placed anything.
    SimulatorCreate.Buffer.flush()

    assert ClickHouseRepo.all(
             from(c in SimulatorCreate,
               where: c.account_id == ^account.id,
               order_by: c.inserted_at,
               select: c.boot_source
             )
           ) == ["warm", "packed", "packed", "packed", "", "warm"]
  end

  test "a warm Mac fills with spare iPhones that its account's next creates take, unbilled and uncounted until then" do
    account = AccountsFixtures.account_fixture()
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 1 end)
    stub(Sandboxes, :create_unowned_sandbox, fn _attrs, opts -> boot_mac(nil, opts) end)
    reject(Sandboxes, :create_sandbox, 3)

    assert :ok = Simulators.refill_warm()
    mac_id = await_warm().sandbox_id
    assert :ok = Simulators.refill_warm()
    await_ready(mac_id, 4)
    # Four on the Mac are one warm Mac: no fifth device and no surplus.
    assert :ok = Simulators.refill_warm()
    assert devices_on(mac_id) == ["iPhone 17", "iPhone 17 Pro", "iPhone 18 Pro", "iPhone 18 Pro"]

    assert {:ok, %{sandbox_id: ^mac_id} = first} = Simulators.create(account, "iPhone 18 Pro")
    assert [%{id: first_id}] = Simulators.list(account)
    assert first_id == first.id
    assert Simulators.in_use(account.id) == 1
    assert %{hosts: 1, simulators: 1} = Enum.find(Simulators.packing(), &(&1.pool == :account))

    # Another device type boots in the place of the spare wanted least; the
    # second default one and the iPhone 17 are there already.
    assert {:ok, %{sandbox_id: ^mac_id}} = Simulators.create(account, "iPhone Air")
    assert length(on_mac(mac_id)) == 4
    assert {:ok, %{sandbox_id: ^mac_id}} = Simulators.create(account, "iPhone 18 Pro")
    assert {:ok, %{sandbox_id: ^mac_id}} = Simulators.create(account, "iPhone 17")

    SimulatorCreate.Buffer.flush()
    SandboxEvent.Buffer.flush()

    assert ClickHouseRepo.all(
             from(c in SimulatorCreate,
               where: c.account_id == ^account.id,
               order_by: c.inserted_at,
               select: {c.boot_source, c.host_simulators}
             )
           ) == [{"warm", 1}, {"packed", 2}, {"spare", 3}, {"spare", 4}]

    assert 4 ==
             ClickHouseRepo.aggregate(
               from(e in SandboxEvent, where: e.sandbox_id == ^mac_id and e.event == "simulator_started"),
               :count
             )
  end

  test "an account's Mac fills with the devices the account uses, the most used one replacing a spare it lacks" do
    account = AccountsFixtures.account_fixture()
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 1 end)
    stub(Tuist.Environment, :simulators_mac_cap, fn -> 1 end)
    stub(Sandboxes, :create_unowned_sandbox, fn _attrs, opts -> boot_mac(nil, opts) end)
    stub(SimulatorDevices, :for_account, fn _account_id, _devices -> {:ok, ["iPhone Air", "iPhone 18 Pro"]} end)
    assert :ok = Simulators.refill_warm()
    mac_id = await_warm().sandbox_id
    assert :ok = Simulators.refill_warm()
    await_ready(mac_id, 4)
    {:ok, %{sandbox_id: ^mac_id} = simulator} = Simulators.create(account, "iPhone 18 Pro")

    # A swap boots a device too, so it waits while someone watches.
    watch(simulator.id)
    assert :ok = Simulators.refill_warm()
    assert spares_on(mac_id) == ["iPhone 17", "iPhone 17 Pro", "iPhone 18 Pro"]

    # The iPhone 18 Pro is the account's second device, so it stays, and with the
    # first one there nothing else makes way.
    Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id), set: [view_port: nil])
    assert :ok = Simulators.refill_warm()
    await_ready(mac_id, 4)
    assert [other, "iPhone 18 Pro", "iPhone Air"] = spares = spares_on(mac_id)
    assert other in ["iPhone 17", "iPhone 17 Pro"]
    assert :ok = Simulators.refill_warm()
    assert spares_on(mac_id) == spares

    # A taken spare leaves its slot to the account's simulator; a freed one
    # boots the account's device again.
    assert {:ok, %{sandbox_id: ^mac_id}} = Simulators.create(account, "iPhone Air")
    Simulators.delete(simulator)
    assert :ok = Simulators.refill_warm()
    await_ready(mac_id, 4)
    assert spares_on(mac_id) == spares

    # Another refill fills the Mac while this one looks up the account.
    {:ok, _} = Simulators.create(account, other)

    stub(SimulatorDevices, :for_account, fn _account_id, _devices ->
      for device <- ["iPhone Air", "iPhone 18 Pro"] do
        Repo.insert!(%Simulator{
          platform: :ios,
          device_type: device,
          sandbox_id: mac_id,
          state: :ready,
          last_active_at: DateTime.utc_now(:second)
        })
      end

      {:ok, ["iPhone Air", "iPhone 18 Pro"]}
    end)

    Repo.delete_all(from(s in Simulator, where: s.sandbox_id == ^mac_id and is_nil(s.account_id)))
    [first | _] = Simulators.list(account)

    Repo.insert!(%Simulator{
      platform: :ios,
      device_type: "iPhone Air",
      sandbox_id: mac_id,
      state: :ready,
      last_active_at: DateTime.utc_now(:second)
    })

    Simulators.delete(first)
    assert :ok = Simulators.refill_warm()
    assert spares_on(mac_id) == ["iPhone 18 Pro", "iPhone Air", "iPhone Air"]
  end

  test "an account's Mac fills with the warm mix while its devices cannot be read" do
    account = AccountsFixtures.account_fixture()
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 1 end)
    stub(Tuist.Environment, :simulators_mac_cap, fn -> 1 end)
    stub(SimulatorDevices, :for_account, fn _account_id, _devices -> {:error, :timeout} end)
    {:ok, %{sandbox_id: mac_id}} = Simulators.create(account, "iPhone Air")
    ExUnit.CaptureLog.capture_log(fn -> assert :ok = Simulators.refill_warm() end)
    await_ready(mac_id, 2)
    assert spares_on(mac_id) == ["iPhone 18 Pro"]
  end

  test "an account's Mac boots a new spare once nobody watches a live view, and never keeps the Mac for it" do
    account = AccountsFixtures.account_fixture()
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 1 end)
    stub(Tuist.Environment, :simulators_mac_cap, fn -> 1 end)
    {:ok, %{sandbox_id: mac_id} = simulator} = Simulators.create(account, "iPhone Air")

    # Someone watches it, so a boot would stall their live view.
    watch(simulator.id)
    assert :ok = Simulators.refill_warm()
    assert [_] = on_mac(mac_id)

    # The gateway stopped checking the view a minute ago.
    Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id),
      set: [last_active_at: DateTime.add(DateTime.utc_now(:second), -61, :second)]
    )

    assert :ok = Simulators.refill_warm()
    await_ready(mac_id, 2)

    # The spare outlives the warm pool's hour, and is not billed when it goes.
    hour_ago = DateTime.add(DateTime.utc_now(:second), -3601, :second)

    Repo.update_all(from(s in Simulator, where: s.sandbox_id == ^mac_id and is_nil(s.account_id)),
      set: [inserted_at: hour_ago, last_active_at: hour_ago]
    )

    Simulators.reap()
    assert length(on_mac(mac_id)) == 2

    Simulators.delete(simulator)
    assert on_mac(mac_id) == []
    refute Repo.get(Sandbox, mac_id)

    SandboxEvent.Buffer.flush()

    assert ["simulator_started", "simulator_stopped"] ==
             ClickHouseRepo.all(
               from(e in SandboxEvent,
                 where: e.sandbox_id == ^mac_id and like(e.event, "simulator_%"),
                 order_by: e.event,
                 select: e.event
               )
             )
  end

  test "the account's fourth simulator takes the spare's place, and a spare past the account's limit stays unclaimed" do
    account = AccountsFixtures.account_fixture()
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 1 end)
    stub(Tuist.Environment, :simulators_mac_cap, fn -> 1 end)
    [%{sandbox_id: mac_id} | _] = for _ <- 1..3, do: elem(Simulators.create(account, "iPhone Air"), 1)
    # In use, but nobody watches.
    assert :ok = Simulators.refill_warm()
    await_ready(mac_id, 4)

    {:ok, account} = Concurrency.update_limits(account, %{simulator_concurrency_limit: 3})
    assert {:error, {:simulator_limit, 3}} = Simulators.create(account, "iPhone 18 Pro")
    assert length(on_mac(mac_id)) == 4

    {:ok, account} = Concurrency.update_limits(account, %{simulator_concurrency_limit: 4})
    assert {:ok, %{sandbox_id: ^mac_id}} = Simulators.create(account, "iPhone Air")
    held = on_mac(mac_id)
    assert length(held) == 4
    assert Enum.all?(held, &(&1.account_id == account.id))
  end

  test "a create that loses a warm Mac to another account takes the next Mac, and to its own account a spare on it" do
    [first, second] = for _ <- 1..2, do: AccountsFixtures.account_fixture()
    stub(Sandboxes, :create_unowned_sandbox, fn _attrs, opts -> boot_mac(nil, opts) end)
    reject(Sandboxes, :create_sandbox, 3)
    ready = fn count -> wait_until(fn -> Repo.aggregate(where(Simulator, state: :ready), :count) == count end) end

    # `racer` creates between the other create's look at the pool and its claim.
    race = fn account, racer ->
      stub(Sandboxes, :adopt, &call_original(Sandboxes, :adopt, [&1, &2, &3, &4]))

      expect(Sandboxes, :adopt, fn account, host, creator, also ->
        assert {:ok, %{sandbox_id: mac_id}} = Simulators.create(racer, "iPhone 18 Pro")
        assert mac_id == host.id
        call_original(Sandboxes, :adopt, [account, host, creator, also])
      end)

      assert {:ok, simulator} = Simulators.create(account, "iPhone 18 Pro")
      simulator
    end

    # One Mac's four are all older than the other's.
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 1 end)
    assert :ok = Simulators.refill_warm()
    ready.(1)
    assert :ok = Simulators.refill_warm()
    ready.(4)
    Repo.update_all(Simulator, set: [inserted_at: DateTime.add(DateTime.utc_now(:second), -60, :second)])
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 2 end)
    assert :ok = Simulators.refill_warm()
    ready.(5)
    assert :ok = Simulators.refill_warm()
    ready.(8)

    assert %{sandbox_id: second_mac} = race.(second, first)
    assert [%{sandbox_id: first_mac}] = Simulators.list(first)
    assert first_mac != second_mac

    assert :ok = Simulators.refill_warm()
    ready.(10)
    assert :ok = Simulators.refill_warm()
    ready.(16)

    third = AccountsFixtures.account_fixture()
    race.(third, third)
    assert [%{sandbox_id: mac_id}, %{sandbox_id: mac_id}] = Simulators.list(third)
  end

  test "a first create of another device boots it on a warm Mac, and takes over the Mac's iPhones as spares" do
    account = AccountsFixtures.account_fixture()
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 1 end)
    stub(Sandboxes, :create_unowned_sandbox, fn _attrs, opts -> boot_mac(nil, opts) end)
    assert :ok = Simulators.refill_warm()
    mac_id = await_warm().sandbox_id
    assert :ok = Simulators.refill_warm()
    await_ready(mac_id, 4)
    Repo.update_all(Simulator, set: [inserted_at: DateTime.add(DateTime.utc_now(:second), -60, :second)])

    # It leaves the last warm Mac to a create of a device that is booted there.
    late = AccountsFixtures.account_fixture()
    assert {:ok, %{sandbox_id: late_mac}} = Simulators.create(late, "iPhone Air")
    assert late_mac != mac_id
    assert Repo.get!(Sandbox, mac_id).account_id == nil

    # A Mac still booting its first iPhone is none to leave.
    boot_mac(nil,
      after_insert: fn host ->
        Repo.insert!(%Simulator{
          platform: :ios,
          device_type: "iPhone 18 Pro",
          sandbox_id: host.id,
          state: :creating,
          last_active_at: DateTime.utc_now(:second)
        })

        :ok
      end
    )

    later = AccountsFixtures.account_fixture()
    assert {:ok, %{sandbox_id: later_mac}} = Simulators.create(later, "iPhone Air")
    assert later_mac != mac_id
    Repo.update_all(from(s in Simulator, where: s.state == :creating), set: [state: :ready])

    # Tuist's probe asks for one to test a cold boot.
    prober = AccountsFixtures.account_fixture()
    assert {:ok, %{sandbox_id: cold_mac}} = Simulators.create(prober, "iPhone Air", probe: true)
    assert cold_mac != mac_id
    assert Repo.get!(Sandbox, mac_id).account_id == nil

    # An account at its limit takes no Mac from the pool.
    full = AccountsFixtures.account_fixture()
    {:ok, full} = Concurrency.update_limits(full, %{simulator_concurrency_limit: 1})

    Repo.insert!(%Simulator{
      account_id: full.id,
      platform: :ios,
      device_type: "iPhone Air",
      last_active_at: DateTime.utc_now(:second)
    })

    assert {:error, {:simulator_limit, 1}} = Simulators.create(full, "iPhone Air")
    assert Repo.get!(Sandbox, mac_id).account_id == nil

    assert {:ok, %{sandbox_id: ^mac_id, device_type: "iPhone Air", state: :ready}} =
             Simulators.create(account, "iPhone Air")

    assert Repo.get!(Sandbox, mac_id).account_id == account.id
    # A spare made way for it, and the account's next create takes another.
    assert length(on_mac(mac_id)) == 4
    assert [%{device_type: "iPhone Air"}] = Simulators.list(account)
    assert {:ok, %{sandbox_id: ^mac_id}} = Simulators.create(account, "iPhone 18 Pro")

    SimulatorCreate.Buffer.flush()
    sources = from(c in SimulatorCreate, order_by: c.inserted_at, select: c.boot_source)
    assert ClickHouseRepo.all(where(sources, [c], c.account_id == ^account.id)) == ["warm_mac", "spare"]
    assert ClickHouseRepo.all(where(sources, [c], c.account_id == ^prober.id)) == ["cold"]
  end

  test "parallel first creates of an account take one warm Mac between them" do
    account = AccountsFixtures.account_fixture()
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 2 end)
    stub(Sandboxes, :create_unowned_sandbox, fn _attrs, opts -> boot_mac(nil, opts) end)
    assert :ok = Simulators.refill_warm()
    # A Mac whose boot ends before the refill looks for spares gets some, so
    # count the Macs, not their iPhones.
    warm_macs = from(s in Simulator, where: s.state == :ready, select: count(s.sandbox_id, :distinct))
    wait_until(fn -> Repo.one(warm_macs) == 2 end)

    # The other create claims a Mac after this one saw the account had none,
    # and this one turns to the Mac that is left.
    stub(Sandboxes, :adopt, fn account, host, creator, also ->
      call_original(Sandboxes, :adopt, [account, host, creator, also])
    end)

    expect(Sandboxes, :adopt, fn ^account, host, creator, also ->
      assert {:ok, _} = Simulators.create(account, "iPhone 18 Pro")
      call_original(Sandboxes, :adopt, [account, host, creator, also])
    end)

    assert {:ok, %{sandbox_id: mac_id}} = Simulators.create(account, "iPhone Air")
    assert [%{sandbox_id: ^mac_id}, %{sandbox_id: ^mac_id}] = Simulators.list(account)
  end

  test "a device that fails to boot on a warm Mac leaves neither the simulator nor the Mac" do
    account = AccountsFixtures.account_fixture()
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 2 end)
    stub(Sandboxes, :create_unowned_sandbox, fn _attrs, opts -> boot_mac(nil, opts) end)
    assert :ok = Simulators.refill_warm()
    # One row per Mac, whether or not it got spares.
    warm = from(s in Simulator, where: is_nil(s.account_id) and s.state == :ready, distinct: true, select: s.sandbox_id)
    wait_until(fn -> length(Repo.all(warm)) == 2 end)

    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:error, :timeout} end)
    macs = Repo.all(warm)
    assert {:error, _reason} = Simulators.create(account, "iPhone Air")
    assert [mac_id] = macs -- Repo.all(warm)
    assert Simulators.list(account) == []
    assert on_mac(mac_id) == []
    refute Repo.get(Sandbox, mac_id)
  end

  test "the warm pool holds the Macs recent demand needed at once, never under its minimum" do
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 1 end)
    stub(Sandboxes, :create_unowned_sandbox, fn _attrs, opts -> boot_mac(nil, opts) end)
    pool = fn -> Repo.one(from(h in Sandbox, where: is_nil(h.account_id), select: count(h.id))) end

    settle = fn count ->
      wait_until(fn -> pool.() == count and not Repo.exists?(from(s in Simulator, where: s.state == :creating)) end)
    end

    stub(SimulatorWarmFloor, :for_platform, fn :ios -> {:ok, 3} end)
    assert :ok = Simulators.refill_warm()
    settle.(3)

    # An outage keeps the size.
    stub(SimulatorWarmFloor, :for_platform, fn :ios -> {:error, :down} end)
    assert :ok = Simulators.refill_warm()
    settle.(3)

    stub(SimulatorWarmFloor, :for_platform, fn :ios -> {:ok, 0} end)
    assert :ok = Simulators.refill_warm()
    settle.(1)

    # A minimum of 0 keeps no pool whatever the demand.
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 0 end)
    stub(SimulatorWarmFloor, :for_platform, fn :ios -> {:ok, 3} end)
    assert :ok = Simulators.refill_warm()
    settle.(0)
  end

  test "a warm Mac past its hour is replaced whole, with its spares" do
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 1 end)
    stub(Sandboxes, :create_unowned_sandbox, fn _attrs, opts -> boot_mac(nil, opts) end)
    assert :ok = Simulators.refill_warm()
    warm = await_warm()
    assert :ok = Simulators.refill_warm()
    await_ready(warm.sandbox_id, 4)

    hour_ago = DateTime.add(DateTime.utc_now(:second), -3601, :second)
    Repo.update_all(from(s in Simulator, where: s.id == ^warm.id), set: [inserted_at: hour_ago])
    Simulators.reap()
    assert on_mac(warm.sandbox_id) == []
    refute Repo.get(Sandbox, warm.sandbox_id)
  end

  defp on_mac(mac_id), do: Repo.all(from(s in Simulator, where: s.sandbox_id == ^mac_id))

  defp devices_on(mac_id), do: mac_id |> on_mac() |> Enum.map(& &1.device_type) |> Enum.sort()

  defp spares_on(mac_id),
    do:
      (
        for_result = for(%{account_id: nil, device_type: device} <- on_mac(mac_id), do: device)
        Enum.sort(for_result)
      )

  defp watch(id), do: Repo.update_all(from(s in Simulator, where: s.id == ^id), set: [view_port: 3300])

  defp await_ready(mac_id, count), do: wait_until(fn -> Enum.count(on_mac(mac_id), &(&1.state == :ready)) == count end)

  test "a create that names a runtime gets that runtime, claiming only a warm simulator on it" do
    account = AccountsFixtures.account_fixture()
    test_pid = self()
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 1 end)

    stub(Sandboxes, :create_unowned_sandbox, fn _attrs, opts -> boot_mac(nil, opts) end)

    stub(Sandboxes, :create_sandbox, fn account, _attrs, opts ->
      send(test_pid, :mac_booted)
      boot_mac(account, opts)
    end)

    # The Mac answers the device on the runtime the create named.
    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      case opts[:env] do
        %{"TUIST_DEVICE" => "iPhone" <> _ = type} = env ->
          send(test_pid, {:runtime, env["TUIST_RUNTIME"]})
          udid = String.upcase(Ecto.UUID.generate())
          runtime = String.replace(env["TUIST_RUNTIME"] || "iOS 27.3", ~r/[ .]/, "-")

          devices = %{
            "devices" => %{
              "com.apple.CoreSimulator.SimRuntime.#{runtime}" => [%{"name" => type, "udid" => udid, "state" => "Booted"}]
            }
          }

          {:ok, %{exit_code: 0, stdout: udid <> "\n0\n" <> JSON.encode!(devices), stderr: ""}}

        _delete ->
          {:ok, %{exit_code: 0, stdout: "", stderr: ""}}
      end
    end)

    # The warm Mac's iPhone runs the newest runtime.
    assert :ok = Simulators.refill_warm()
    warm = await_warm()
    assert_received {:runtime, nil}
    assert warm.runtime == "iOS 27.3"

    # An older runtime boots its own device, and leaves the last warm Mac.
    assert {:ok, older} = Simulators.create(account, "iPhone 18 Pro", runtime: "iOS 27.0")
    assert_received {:runtime, "iOS 27.0"}
    assert_received :mac_booted
    assert older.runtime == "iOS 27.0"
    assert older.sandbox_id != warm.sandbox_id
    assert Repo.get!(Simulator, warm.id).account_id == nil

    # Another account, without a Mac, naming the warm one's runtime claims it.
    other = AccountsFixtures.account_fixture()
    assert {:ok, claimed} = Simulators.create(other, "iPhone 18 Pro", runtime: "iOS 27.3")
    assert claimed.id == warm.id
  end

  test "only an iOS simulator takes a runtime, named as Xcode names it" do
    account = AccountsFixtures.account_fixture()

    assert {:error, {:invalid_input, _}} = Simulators.create(account, "pixel_7", platform: :android, runtime: "iOS 27.2")
    assert {:error, {:invalid_input, _}} = Simulators.create(account, "iPhone 18 Pro", runtime: "27.2; rm -rf /")
    assert Repo.aggregate(Simulator, :count) == 0
  end

  test "simulator Macs, warm ones included, stop at the Mac cap and answer fleet_busy past it" do
    account = AccountsFixtures.account_fixture()
    other = AccountsFixtures.account_fixture()
    stub(Tuist.Environment, :simulators_mac_cap, fn -> 1 end)
    stub(Tuist.Environment, :simulators_ios_warm, fn -> 1 end)
    reject(&Sandboxes.create_unowned_sandbox/2)

    assert {:ok, first} = Simulators.create(account, "iPhone 18 Pro")
    # Its Mac still has room for the account's next.
    assert {:ok, %{sandbox_id: same}} = Simulators.create(account, "iPhone 18 Pro")
    assert same == first.sandbox_id

    assert {:error, :no_capacity} = Simulators.create(other, "iPhone 18 Pro")
    assert %{code: "fleet_busy"} = Query.error(:no_capacity)
    watch(first.id)
    assert :ok = Simulators.refill_warm()
    refute Repo.one(from(s in Simulator, where: is_nil(s.account_id)))
  end

  test "records every create's outcome with its boot source, time to ready, host packing or error code" do
    account = AccountsFixtures.account_fixture()
    other = AccountsFixtures.account_fixture()
    stub(Tuist.Environment, :simulators_mac_cap, fn -> 1 end)
    ref = TuistTestSupport.TelemetryCapture.attach_event_handlers([[:tuist, :sandboxes, :simulators, :create]])

    # A new Mac takes a while to boot, which the time to ready includes.
    stub(Sandboxes, :create_sandbox, fn account, _attrs, opts ->
      Process.sleep(50)
      boot_mac(account, opts)
    end)

    {:ok, _cold} = Simulators.create(account, "iPhone 18 Pro")
    # The probe's creates are marked, for the time-to-ready target to leave out.
    {:ok, _packed} = Simulators.create(account, "iPhone 18", probe: true)
    assert %{platform: :ios, pool: :account, hosts: 1, simulators: 2} in Simulators.packing()

    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 5, stdout: "", stderr: ""}} end)
    assert {:error, {:device_not_found, _}} = Simulators.create(account, "iPhone 1")

    # The Mac cap leaves no Mac for another account.
    assert {:error, :no_capacity} = Simulators.create(other, "iPhone 18 Pro")

    stub(Pricing, :simulators_billing_started?, fn -> true end)
    stub(Allowance, :exhausted?, fn _account -> true end)
    assert {:error, :allowance_exhausted} = Simulators.create(other, "iPhone 18 Pro")

    # A create whose task went with a server restart is counted when reaped.
    Repo.insert!(%Simulator{
      account_id: other.id,
      platform: :android,
      device_type: "pixel_7",
      last_active_at: DateTime.add(DateTime.utc_now(:second), -600, :second),
      inserted_at: DateTime.add(DateTime.utc_now(:second), -600, :second)
    })

    Simulators.reap()

    SimulatorCreate.Buffer.flush()

    rows =
      ClickHouseRepo.all(
        from(c in SimulatorCreate,
          where: c.account_id in [^account.id, ^other.id],
          order_by: c.inserted_at,
          select: %{
            account_id: c.account_id,
            platform: c.platform,
            outcome: c.outcome,
            boot_source: c.boot_source,
            error_code: c.error_code,
            host_simulators: c.host_simulators,
            probe: c.probe,
            duration_ms: c.duration_ms
          }
        )
      )

    assert Enum.map(rows, &Map.delete(&1, :duration_ms)) == [
             %{
               account_id: account.id,
               platform: "ios",
               outcome: "ready",
               boot_source: "cold",
               error_code: "",
               probe: false,
               host_simulators: 1
             },
             %{
               account_id: account.id,
               platform: "ios",
               outcome: "ready",
               boot_source: "packed",
               error_code: "",
               probe: true,
               host_simulators: 2
             },
             %{
               account_id: account.id,
               platform: "ios",
               outcome: "failed",
               boot_source: "packed",
               error_code: "device_not_found",
               probe: false,
               host_simulators: 0
             },
             %{
               account_id: other.id,
               platform: "ios",
               outcome: "refused",
               boot_source: "cold",
               error_code: "fleet_busy",
               probe: false,
               host_simulators: 0
             },
             %{
               account_id: other.id,
               platform: "ios",
               outcome: "refused",
               boot_source: "",
               error_code: "allowance_exhausted",
               probe: false,
               host_simulators: 0
             },
             %{
               account_id: other.id,
               platform: "android",
               outcome: "failed",
               boot_source: "",
               error_code: "internal_error",
               probe: false,
               host_simulators: 0
             }
           ]

    [cold, _packed, _failed, _busy, _allowance, lost] = rows
    assert cold.duration_ms >= 50
    assert lost.duration_ms >= 600_000

    assert_received {[:tuist, :sandboxes, :simulators, :create], ^ref, %{duration: _},
                     %{platform: :ios, boot_source: "", outcome: "refused", code: "allowance_exhausted"}}
  end

  # As `Sandboxes.create_sandbox/3` and `create_unowned_sandbox/2` do, a Mac
  # is inserted in the transaction its `before_insert:` check and
  # `after_insert:` run in, `state` until its boot ends. A warm one (no
  # account) belongs to nobody.
  defp boot_mac(account, opts, state \\ :running),
    do: boot_host(account, opts, platform: :darwin, template: "macos", state: state)

  defp boot_host(account, opts, attrs) do
    Repo.transaction(fn ->
      with :ok <- Keyword.get(opts, :before_insert, fn -> :ok end).(),
           owner = account || AccountsFixtures.account_fixture(),
           host = sandbox_fixture([account: owner, simulator_host: true] ++ attrs),
           host = if(account, do: host, else: unowned(host)),
           :ok <- Keyword.get(opts, :after_insert, fn _host -> :ok end).(host) do
        host
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp restores(account) do
    SimulatorRestore.Buffer.flush()
    ClickHouseRepo.all(from(r in SimulatorRestore, where: r.account_id == ^account.id, order_by: r.inserted_at))
  end

  defp wait_until(check, attempts \\ 250) do
    cond do
      check.() -> :ok
      attempts > 0 -> Process.sleep(20) && wait_until(check, attempts - 1)
      true -> flunk("timed out")
    end
  end

  defp unowned(host) do
    Repo.update_all(from(s in Sandbox, where: s.id == ^host.id), set: [account_id: nil])
    %{host | account_id: nil}
  end

  defp await_warm(attempts \\ 100) do
    case Repo.one(from(s in Simulator, where: is_nil(s.account_id) and s.state == :ready)) do
      nil when attempts > 0 ->
        Process.sleep(20)
        await_warm(attempts - 1)

      simulator ->
        simulator
    end
  end

  test "device actions on a Linux sandbox that is not an android host are unsupported" do
    account = AccountsFixtures.account_fixture()
    sandbox = sandbox_fixture(account: account, platform: :linux)
    reject(Sandboxes, :exec, 3)

    assert {:error, :devices_unsupported} = Query.run(:devices, account, %{"sandbox_id" => sandbox.id})
  end

  test "each simulator's live view serves on its own port of the Mac, and watching it keeps the simulator" do
    stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
    stub(Tuist.Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    user = AccountsFixtures.user_fixture(preload: [:account])
    account = user.account
    {:ok, first} = Simulators.create(account, "iPhone 18 Pro")
    {:ok, second} = Simulators.create(account, "iPhone 18")
    {:ok, third} = Simulators.create(account, "iPhone 18")
    test_pid = self()

    stub(Commands, :start, fn sandbox, params ->
      send(test_pid, {:serve, sandbox.id, params.env})
      {:ok, %{id: Ecto.UUID.generate()}}
    end)

    assert {:ok, view} = Query.run({:simulator, :view}, account, %{"simulator_id" => first.id}, user)
    assert_received {:serve, host_id, %{"TUIST_VIEW_PORT" => "3300", "SIMSTREAM_TOKEN" => token} = env}

    assert {host_id, token, env["TUIST_DEVICE"], env["TUIST_SESSION"]} ==
             {first.sandbox_id, view.stream_token, first.device_id, first.id}

    # Simulators nobody watches encode nothing, so the first view on a Mac
    # holding three encodes at full size.
    assert {env["TUIST_VIEW_SCALE"], env["TUIST_VIEW_BITRATE"]} == {"1", "12"}
    assert view.websocket_url =~ ~r{^wss://[0-9a-f-]+\.ports\.example\.net/$}
    assert view.dashboard_url == Tuist.Environment.app_url(path: "/#{account.name}/simulators/#{first.id}")

    assert {:ok, second_view} = Query.run({:simulator, :view}, account, %{"simulator_id" => second.id}, user)
    assert_received {:serve, _, %{"TUIST_VIEW_PORT" => "3301", "TUIST_VIEW_SCALE" => "1"}}
    refute second_view.stream_token == view.stream_token
    refute second_view.url == view.url

    # With two views watched, a third shares the encoder at half size.
    assert {:ok, _} = Query.run({:simulator, :view}, account, %{"simulator_id" => third.id}, user)
    assert_received {:serve, _, %{"TUIST_VIEW_PORT" => "3302", "TUIST_VIEW_SCALE" => "0.5", "TUIST_VIEW_BITRATE" => "6"}}

    # Reopening a serving view keeps its port, URL and stream token.
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
    reject(&Commands.start/2)
    assert {:ok, ^view} = Query.run({:simulator, :view}, account, %{"simulator_id" => first.id}, user)

    # The gateway's checks of a viewer count as activity on that simulator only.
    long_ago = DateTime.add(DateTime.utc_now(:second), -Simulators.idle_seconds() - 60, :second)
    Repo.update_all(from(s in Simulator), set: [last_active_at: long_ago])
    exposure_id = view.url |> URI.parse() |> Map.fetch!(:host) |> String.split(".") |> hd()
    assert {:ok, _} = Ports.validate_access(exposure_id, view.access_token)
    assert DateTime.after?(Repo.get!(Simulator, first.id).last_active_at, long_ago)
    assert Repo.get!(Simulator, second.id).last_active_at == long_ago

    # Deleting the simulator, even through a copy loaded before its view
    # opened, revokes the view's URL.
    {:ok, _} = Simulators.delete(first)
    assert {:error, :unauthorized} = Ports.validate_access(exposure_id, view.access_token)

    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 13, stdout: "", stderr: ""}} end)
    assert {:error, :view_unavailable} = Query.run({:simulator, :view}, account, %{"simulator_id" => second.id}, user)
  end

  test "an Android emulator's live view is emuview on its host, through the same path" do
    stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
    stub(Tuist.Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    user = AccountsFixtures.user_fixture(preload: [:account])
    account = user.account
    test_pid = self()
    android_host = sandbox_fixture(account: account, platform: :linux, template: "android")

    emulator =
      Repo.insert!(%Simulator{
        account_id: account.id,
        sandbox_id: android_host.id,
        platform: :android,
        device_type: "pixel_7",
        device_id: "emulator-5554",
        state: :ready,
        last_active_at: DateTime.utc_now(:second)
      })

    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "stopped\n", stderr: ""}} end)

    stub(Commands, :start, fn sandbox, params ->
      send(test_pid, {:serve, sandbox.id, params})
      {:ok, %{id: Ecto.UUID.generate()}}
    end)

    assert {:ok, emulator_view} =
             Query.run({:simulator, :view}, account, %{"simulator_id" => emulator.id, "frame" => true}, user)

    assert_received {:serve, host_id, %{args: ["-c", script], env: env}}
    assert host_id == android_host.id
    assert script =~ "emuview serve"
    assert %{"TUIST_SESSION" => session, "SIMSTREAM_TOKEN" => token} = env
    assert {session, token} == {emulator.id, emulator_view.stream_token}
    assert emulator_view.websocket_url =~ ~r{^wss://[0-9a-f-]+\.ports\.example\.net/$}

    # The CLI's window draws a Pixel 7's frame from the view: its bezels,
    # punch hole and power key above the volume rocker on the right.
    assert %{
             kind: "pixel",
             screen_width: 1080,
             screen_height: 2400,
             bezel_x: 0.026,
             radius: 0.05,
             home_button: false,
             cutout: %{kind: "hole"},
             buttons: [%{side: "right", start: 25}, %{side: "right", start: 35}]
           } = emulator_view.frame

    # Released CLIs reject a view with keys they don't know.
    assert {:ok, plain_view} = Query.run({:simulator, :view}, account, %{"simulator_id" => emulator.id}, user)
    refute Map.has_key?(plain_view, :frame)
  end

  test "a live view is never public: its URL admits only viewers the gateway rechecks" do
    stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
    stub(Tuist.Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    user = AccountsFixtures.user_fixture(preload: [:account])
    account = user.account
    {:ok, simulator} = Simulators.create(account, "iPhone 18 Pro")
    stub(Commands, :start, fn _sandbox, _params -> {:ok, %{id: Ecto.UUID.generate()}} end)
    assert {:ok, view} = Query.run({:simulator, :view}, account, %{"simulator_id" => simulator.id}, user)
    exposure_id = view.url |> URI.parse() |> Map.fetch!(:host) |> String.split(".") |> hd()

    # A view port made public before simulator hosts refused exposures admits
    # no one without a token, and no anonymous request keeps the simulator from
    # being reaped.
    Repo.update_all(from(p in Tuist.Sandboxes.ExposedPort, where: p.id == ^exposure_id), set: [visibility: "public"])
    long_ago = DateTime.add(DateTime.utc_now(:second), -Simulators.idle_seconds() - 60, :second)
    Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id), set: [last_active_at: long_ago])
    assert {:error, :unauthorized} = Ports.validate_access(exposure_id, nil)
    assert Repo.get!(Simulator, simulator.id).last_active_at == long_ago

    # The view's own token still admits its viewer.
    assert {:ok, _} = Ports.validate_access(exposure_id, view.access_token)
  end

  test "device actions on a simulator's session keep it; reaping pauses idle simulators and deletes stuck ones" do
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

    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      stdout = if opts[:env]["TUIST_UPLOAD_URL"], do: "1024\n", else: ~s({"devices":{}})
      {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}
    end)

    {:ok, _} =
      Query.run(:devices, account, %{"sandbox_id" => active.sandbox_id, "session" => active.id})

    Simulators.reap()

    assert %{state: :ready} = Repo.get!(Simulator, active.id)
    assert %{state: :paused} = Repo.get!(Simulator, idle.id)
    refute Repo.get(Simulator, stuck.id)
  end

  describe "pausing idle iOS simulators" do
    setup do
      account = AccountsFixtures.account_fixture()
      test_pid = self()
      {:ok, simulator} = Simulators.create(account, "iPhone 18 Pro")
      long_ago = DateTime.add(DateTime.utc_now(:second), -Simulators.idle_seconds() - 60, :second)
      Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id), set: [last_active_at: long_ago])

      stub(Tuist.Storage, :generate_upload_url, fn key, actor, _opts ->
        send(test_pid, {:upload_url, key, actor.id})
        "https://storage.example/put/" <> key
      end)

      stub(Tuist.Storage, :generate_download_url, fn key, actor, _opts ->
        send(test_pid, {:download_url, key, actor.id})
        "https://storage.example/get/" <> key
      end)

      stub(Tuist.Storage, :delete_object, fn key, actor ->
        send(test_pid, {:deleted_object, key, actor.id})
        :ok
      end)

      # The save script answers the saved copy's size; the restore script, as
      # a create does, the device's UDID, its helper, then the set's devices.
      stub(Sandboxes, :exec, fn sandbox, _cmd, opts ->
        env = opts[:env]
        send(test_pid, {:exec, sandbox.id, env})

        cond do
          env["TUIST_UPLOAD_URL"] ->
            {:ok, %{exit_code: 0, stdout: "353693030\n", stderr: ""}}

          env["TUIST_DOWNLOAD_URL"] ->
            udid = env["TUIST_DEVICE"]
            device = %{"name" => "iPhone 18 Pro", "udid" => udid, "state" => "Booted", "isAvailable" => true}
            devices = JSON.encode!(%{"devices" => %{"com.apple.CoreSimulator.SimRuntime.iOS-27-2" => [device]}})
            {:ok, %{exit_code: 0, stdout: udid <> "\n0\n" <> devices, stderr: ""}}

          # A create, which names the device type.
          match?("iPhone" <> _, env["TUIST_DEVICE"]) ->
            udid = String.upcase(Ecto.UUID.generate())
            device = %{"name" => env["TUIST_DEVICE"], "udid" => udid, "state" => "Booted", "isAvailable" => true}
            devices = JSON.encode!(%{"devices" => %{"com.apple.CoreSimulator.SimRuntime.iOS-27-2" => [device]}})
            {:ok, %{exit_code: 0, stdout: udid <> "\n0\n" <> devices, stderr: ""}}

          true ->
            {:ok, %{exit_code: 0, stdout: ~s({"devices":{}}), stderr: ""}}
        end
      end)

      %{account: account, simulator: simulator, key: "simulator-saves/#{account.id}/#{simulator.id}.tar.zst"}
    end

    test "saves the device to the account's storage, frees its Mac and stops its billing; an action restores it under the same ID",
         %{account: account, simulator: simulator, key: key} do
      host_id = simulator.sandbox_id
      account_id = account.id

      Simulators.reap()

      # Saved under the account's own prefix, by the Mac it ran on.
      assert_received {:upload_url, ^key, ^account_id}
      assert_received {:exec, ^host_id, %{"TUIST_UPLOAD_URL" => "https://storage.example/put/" <> ^key} = env}
      assert env["TUIST_DEVICE"] == simulator.device_id
      assert env["TUIST_SESSION"] == simulator.id

      paused = Repo.get!(Simulator, simulator.id)
      assert %{state: :paused, sandbox_id: nil, saved_bytes: 353_693_030} = paused
      assert paused.paused_at
      # The Mac went with its last simulator.
      refute Repo.get(Sandbox, host_id)

      SandboxEvent.Buffer.flush()

      assert ClickHouseRepo.all(
               from(e in SandboxEvent,
                 where: e.sandbox_id == ^host_id and e.event in ["simulator_started", "simulator_stopped"],
                 order_by: e.inserted_at,
                 select: e.event
               )
             ) == ["simulator_started", "simulator_stopped"]

      # A paused simulator lists as such, with no Mac.
      assert {:ok, %{simulators: [%{id: id, state: :paused, sandbox_id: nil}]}} = Query.run(:simulators, account, %{})
      assert id == simulator.id

      # Any action restores it first, on a new Mac, from the same saved copy.
      assert {:ok, _apps} = Query.run({:simulator, :apps}, account, %{"simulator_id" => simulator.id})

      restored = Repo.get!(Simulator, simulator.id)
      assert %{state: :ready, paused_at: nil, saved_bytes: nil} = restored
      assert restored.device_id == simulator.device_id
      refute restored.sandbox_id in [nil, host_id]
      new_host = restored.sandbox_id

      assert_received {:download_url, ^key, ^account_id}
      assert_received {:exec, ^new_host, %{"TUIST_DOWNLOAD_URL" => "https://storage.example/get/" <> ^key} = env}
      assert env["TUIST_SESSION"] == simulator.id
      assert env["TUIST_DEVICE"] == simulator.device_id
      # The copy goes once the device runs again.
      assert_received {:deleted_object, ^key, ^account_id}

      SandboxEvent.Buffer.flush()

      assert ClickHouseRepo.all(
               from(e in SandboxEvent,
                 where: e.sandbox_id == ^new_host and e.event in ["simulator_started", "simulator_stopped"],
                 select: e.event
               )
             ) == ["simulator_started"]
    end

    test "a Mac boots no spare beside a simulator being saved or restored", %{simulator: simulator} do
      stub(Tuist.Environment, :simulators_ios_warm, fn -> 1 end)
      stub(Tuist.Environment, :simulators_mac_cap, fn -> 1 end)

      for state <- [:pausing, :resuming] do
        Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id), set: [state: state])
        Simulators.refill_warm()
        assert [%{id: id}] = on_mac(simulator.sandbox_id)
        assert id == simulator.id
      end
    end

    test "without the account's pausing flag, idle and expired simulators are deleted, while paused ones still restore",
         %{account: account, simulator: simulator} do
      Simulators.reap()
      assert %{state: :paused} = Repo.get!(Simulator, simulator.id)

      stub(Tuist.FeatureFlags, :simulator_pausing_enabled?, fn %{id: id} -> id != account.id end)
      assert {:ok, %{state: :ready} = restored} = Simulators.wake(simulator)

      long_ago = DateTime.add(DateTime.utc_now(:second), -Simulators.idle_seconds() - 60, :second)
      Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id), set: [last_active_at: long_ago])
      Simulators.reap()
      refute Repo.get(Simulator, simulator.id)
      refute Repo.get(Sandbox, restored.sandbox_id)

      {:ok, in_use} = Simulators.create(account, "iPhone 18 Pro")
      yesterday = DateTime.add(DateTime.utc_now(:second), -1, :minute)
      Repo.update_all(from(s in Sandbox, where: s.id == ^in_use.sandbox_id), set: [expires_at: yesterday])
      Sandboxes.expire_sandboxes()
      refute Repo.get(Simulator, in_use.id)
      refute Repo.get(Sandbox, in_use.sandbox_id)
    end

    test "pausing one in use on demand saves it, tells open pages first, and records who did it",
         %{account: account, simulator: simulator} do
      Simulators.touch(Repo.get!(Sandbox, simulator.sandbox_id), simulator.id)
      Simulators.subscribe_activity(simulator)
      user = AccountsFixtures.user_fixture()

      assert {:ok, task} = Simulators.pause(simulator, source: :dashboard, user_id: user.id)
      assert_received :simulator_pausing
      Task.await(task)

      assert %{state: :paused, sandbox_id: nil} = Repo.get!(Simulator, simulator.id)
      refute Repo.get(Sandbox, simulator.sandbox_id)
      assert [%{action: "paused", error_code: nil, user_id: user_id}] = Simulators.activity(simulator)
      assert user_id == user.id

      assert {:error, :stale} = Simulators.pause(simulator, source: :dashboard, user_id: user.id)

      # The next action restores it, as it does one paused while idle.
      assert {:ok, _apps} = Query.run({:simulator, :apps}, account, %{"simulator_id" => simulator.id})
      assert_received :simulator_resuming
    end

    test "pausing one on demand whose save fails leaves it running and says so on its timeline",
         %{simulator: simulator} do
      stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
        if opts[:env]["TUIST_UPLOAD_URL"],
          do: {:ok, %{exit_code: 1, stdout: "", stderr: "curl: (22)"}},
          else: {:ok, %{exit_code: 0, stdout: ~s({"devices":{}}), stderr: ""}}
      end)

      assert {:ok, task} = Simulators.pause(simulator, source: :dashboard, user_id: nil)
      Task.await(task)

      assert %{state: :ready, sandbox_id: host_id} = Repo.get!(Simulator, simulator.id)
      assert host_id == simulator.sandbox_id
      assert [%{action: "paused", error_code: "internal_error"}] = Simulators.activity(simulator)
    end

    test "a simulator used since it went idle is not paused", %{simulator: simulator} do
      Simulators.touch(Repo.get!(Sandbox, simulator.sandbox_id), simulator.id)

      Simulators.reap()

      assert %{state: :ready} = Repo.get!(Simulator, simulator.id)
      refute_received {:upload_url, _key, _account_id}
    end

    test "a free account that spent its minutes has its simulators paused in use, saying why, and they stay paused until it has minutes",
         %{account: account, simulator: simulator} do
      Simulators.touch(Repo.get!(Sandbox, simulator.sandbox_id), simulator.id)
      other = AccountsFixtures.account_fixture()
      {:ok, other_simulator} = Simulators.create(other, "iPhone 18 Pro")
      Simulators.subscribe_activity(simulator)
      stub(Pricing, :simulators_billing_started?, fn -> true end)
      stub(Allowance, :exhausted?, fn %{id: id} -> id == account.id end)

      Simulators.reap()

      # An open page is told before its stream goes.
      assert_received :simulator_pausing

      assert %{state: :paused, sandbox_id: nil, error_code: "allowance_exhausted", error_message: message} =
               Repo.get!(Simulator, simulator.id)

      assert message =~ "used this month's free minutes"
      # Another account's simulator, and whatever runs on its Mac, is not.
      assert %{state: :ready, error_code: nil} = Repo.get!(Simulator, other_simulator.id)

      # An action is refused while the minutes are spent, and it stays paused saying why.
      assert {:error, :allowance_exhausted} = Query.run({:simulator, :apps}, account, %{"simulator_id" => simulator.id})

      assert %{state: :paused, error_code: "allowance_exhausted"} = Repo.get!(Simulator, simulator.id)

      # With minutes again (a new month or a paid plan), the next action restores it.
      stub(Allowance, :exhausted?, fn _account -> false end)
      assert {:ok, _apps} = Query.run({:simulator, :apps}, account, %{"simulator_id" => simulator.id})
      assert %{state: :ready, error_code: nil, error_message: nil} = Repo.get!(Simulator, simulator.id)
    end

    test "a spent account's simulators that can't be paused keep running", %{simulator: simulator} do
      Simulators.touch(Repo.get!(Sandbox, simulator.sandbox_id), simulator.id)
      stub(Pricing, :simulators_billing_started?, fn -> true end)
      stub(Allowance, :exhausted?, fn _account -> true end)
      stub(Tuist.FeatureFlags, :simulator_pausing_enabled?, fn _account -> false end)

      Simulators.reap()

      assert %{state: :ready} = Repo.get!(Simulator, simulator.id)
      refute_received {:upload_url, _key, _account_id}
    end

    test "a Mac's unclaimed spare neither keeps the Mac once its simulators pause or it expires, nor is saved or billed",
         %{account: account, simulator: simulator} do
      spare = fn host_id ->
        Repo.insert!(%Simulator{
          sandbox_id: host_id,
          platform: :ios,
          device_type: "iPhone 18 Pro",
          device_id: String.upcase(Ecto.UUID.generate()),
          state: :ready,
          last_active_at: DateTime.utc_now(:second)
        })
      end

      stopped = fn host_id ->
        SandboxEvent.Buffer.flush()

        ClickHouseRepo.aggregate(
          from(e in SandboxEvent, where: e.sandbox_id == ^host_id and e.event == "simulator_stopped"),
          :count
        )
      end

      # Idle: the pause takes the Mac, and the spare with it.
      first = simulator.sandbox_id
      idle_spare = spare.(first)
      Simulators.reap()

      assert %{state: :paused} = Repo.get!(Simulator, simulator.id)
      refute Repo.get(Simulator, idle_spare.id)
      refute Repo.get(Sandbox, first)
      assert stopped.(first) == 1

      # Restored, then its new Mac's day ends.
      assert {:ok, _apps} = Query.run({:simulator, :apps}, account, %{"simulator_id" => simulator.id})
      second = Repo.get!(Simulator, simulator.id).sandbox_id
      expired_spare = spare.(second)

      Sandbox
      |> Repo.get!(second)
      |> Ecto.Changeset.change(expires_at: DateTime.add(DateTime.utc_now(:second), -10, :second))
      |> Repo.update!()

      Sandboxes.expire_sandboxes()

      assert %{state: :paused} = Repo.get!(Simulator, simulator.id)
      refute Repo.get(Simulator, expired_spare.id)
      refute Repo.get(Sandbox, second)
      assert stopped.(second) == 1
    end

    test "a failed save keeps the simulator on its Mac, booted, until it is idle again", %{simulator: simulator} do
      test_pid = self()

      stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
        send(test_pid, {:exec, opts[:env]})

        if opts[:env]["TUIST_UPLOAD_URL"],
          do: {:ok, %{exit_code: 1, stdout: "", stderr: "Uploading the saved device failed."}},
          else: {:ok, %{exit_code: 0, stdout: ~s({"devices":{}}), stderr: ""}}
      end)

      Simulators.reap()

      kept = Repo.get!(Simulator, simulator.id)
      assert %{state: :ready, paused_at: nil} = kept
      assert kept.sandbox_id == simulator.sandbox_id
      assert Repo.get(Sandbox, simulator.sandbox_id)
      assert DateTime.diff(DateTime.utc_now(), kept.last_active_at) < 60
      # The device is booted again, never left shut down under a `ready` row.
      assert_received {:exec, %{"TUIST_UPLOAD_URL" => _}}
      assert_received {:exec, %{"TUIST_DEVICE" => device} = env} when not is_map_key(env, "TUIST_UPLOAD_URL")
      assert device == simulator.device_id

      # The next reap finds it used just now and leaves it.
      Simulators.reap()
      refute_received {:exec, %{"TUIST_UPLOAD_URL" => _}}
    end

    test "a paused simulator holds none of the account's simulator limit, and a restore past it stays paused",
         %{account: account, simulator: paused} do
      Simulators.reap()
      assert %{state: :paused} = Repo.get!(Simulator, paused.id)

      Repo.update_all(from(a in Tuist.Accounts.Account, where: a.id == ^account.id),
        set: [simulator_concurrency_limit: 1]
      )

      assert {:ok, _running} = Simulators.create(account, "iPhone 18 Pro")

      # Refused at once, like a create, and each refusal is demand the limit
      # can grow for, however often the same simulator is tried.
      for refusals <- 1..2 do
        assert {:error, {:simulator_limit, 1}} =
                 Query.run({:simulator, :apps}, account, %{"simulator_id" => paused.id})

        assert %{state: :paused, sandbox_id: nil} = Repo.get!(Simulator, paused.id)

        assert Repo.one!(
                 from(r in "sandbox_limit_refusals",
                   where: r.account_id == ^account.id and r.request_key == ^"simulator:#{paused.id}",
                   select: r.refusals
                 )
               ) == refusals
      end
    end

    test "paused simulators restored at once pack onto the Mac the first one boots, as one Mac of the fleet",
         %{account: account, simulator: first} do
      {:ok, second} = Simulators.create(account, "iPhone 18 Pro")
      long_ago = DateTime.add(DateTime.utc_now(:second), -Simulators.idle_seconds() - 60, :second)
      Repo.update_all(from(s in Simulator, where: s.id == ^second.id), set: [last_active_at: long_ago])
      Simulators.reap()
      assert [:paused, :paused] = Enum.map([first, second], &Repo.get!(Simulator, &1.id).state)

      stub(Tuist.Environment, :simulators_mac_cap, fn -> 1 end)
      test_pid = self()

      stub(Sandboxes, :create_sandbox, fn account, _attrs, opts ->
        with {:ok, mac} <- boot_mac(account, opts, :creating) do
          send(test_pid, {:booting, self(), mac.id})
          receive do: (:booted -> :ok)
          {:ok, Repo.update!(Ecto.Changeset.change(mac, state: :running))}
        end
      end)

      restores =
        for simulator <- [first, second],
            do: Task.async(fn -> Query.run({:simulator, :apps}, account, %{"simulator_id" => simulator.id}) end)

      assert_receive {:booting, booter, mac_id}, 5_000
      wait_until(fn -> Repo.aggregate(from(s in Simulator, where: s.sandbox_id == ^mac_id), :count) == 2 end)
      refute_received {:booting, _, _}
      # Neither unpacks its device on the Mac until the Mac runs.
      refute_receive {:exec, ^mac_id, %{"TUIST_DOWNLOAD_URL" => _}}, 500
      send(booter, :booted)

      assert Enum.all?(restores, &match?({:ok, _apps}, Task.await(&1, 10_000)))

      assert [%{state: :ready, sandbox_id: ^mac_id}, %{state: :ready, sandbox_id: ^mac_id}] =
               Enum.map([first, second], &Repo.get!(Simulator, &1.id))
    end

    test "a restore with no Mac to run on leaves the simulator paused with its saved copy",
         %{account: account, simulator: simulator, key: key} do
      Simulators.reap()
      # A copy an earlier pause left is cleared before each save.
      assert_received {:deleted_object, ^key, _account_id}
      assert %{state: :paused} = Repo.get!(Simulator, simulator.id)

      stub(Sandboxes, :create_sandbox, fn _account, _attrs, _opts -> {:error, :no_capacity} end)

      assert {:error, :no_capacity} = Query.run({:simulator, :apps}, account, %{"simulator_id" => simulator.id})

      assert %{state: :paused, sandbox_id: nil, error_code: "fleet_busy", error_message: nil} =
               Repo.get!(Simulator, simulator.id)

      refute_received {:deleted_object, ^key, _account_id}
      assert [%{outcome: "refused", error_code: "fleet_busy"}] = restores(account)
    end

    test "a restore every Mac refuses places itself again until one has room", %{account: account, simulator: simulator} do
      Simulators.reap()
      assert %{state: :paused, paused_at: %DateTime{}} = Repo.get!(Simulator, simulator.id)
      attempts = :counters.new(1, [])

      # A refused Mac's row stays, in `error`, and the simulator points at it.
      stub(Sandboxes, :create_sandbox, fn account, _attrs, opts ->
        :counters.add(attempts, 1, 1)

        if :counters.get(attempts, 1) < 3 do
          {:ok, _mac} = boot_mac(account, opts, :error)
          {:error, :no_capacity}
        else
          boot_mac(account, opts)
        end
      end)

      assert {:ok, %{state: :ready, sandbox_id: host_id, error_code: nil}} = Simulators.wake(simulator)
      assert %{state: :running} = Repo.get!(Sandbox, host_id)
      assert :counters.get(attempts, 1) == 3
      assert [%{outcome: "ready", error_code: "", sandbox_id: ^host_id}] = restores(account)
      refute Repo.exists?(from(h in Sandbox, where: h.simulator_host and h.state == :error))
    end

    test "every caller waiting on a restore that fails learns why, instead of starting another one",
         %{account: account, simulator: simulator} do
      Simulators.reap()
      test_pid = self()

      stub(Sandboxes, :create_sandbox, fn _account, _attrs, _opts ->
        send(test_pid, {:placing, self()})
        receive do: (reason -> {:error, reason})
      end)

      for {reason, answer} <- [
            {:allowance_exhausted, :allowance_exhausted},
            {:node_timeout, {:simulator_restore_failed, Query.error(:node_timeout).code}}
          ] do
        {:ok, _task} = simulator.id |> then(&Repo.get!(Simulator, &1)) |> Simulators.resume()
        assert_receive {:placing, placer}, 5_000
        waiting = Task.async(fn -> Simulators.wake(simulator) end)
        # The waiter has seen the restore under way before it fails.
        Process.sleep(200)
        send(placer, reason)

        assert Task.await(waiting, 10_000) == {:error, answer}
        refute_received {:placing, _}
        assert %{code: code} = Query.error(answer)
        assert %{state: :paused, error_code: ^code} = Repo.get!(Simulator, simulator.id)
      end

      assert [{"refused", "allowance_exhausted"}, {"failed", _}] =
               Enum.map(restores(account), &{&1.outcome, &1.error_code})
    end

    test "a paused simulator and its saved copy are kept until someone deletes it, and still restore",
         %{account: account, simulator: simulator, key: key} do
      Simulators.reap()
      account_id = account.id
      assert_received {:deleted_object, ^key, ^account_id}

      year_ago = DateTime.add(DateTime.utc_now(:second), -365, :day)

      Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id),
        set: [paused_at: year_ago, last_active_at: year_ago, updated_at: year_ago, inserted_at: year_ago]
      )

      Simulators.reap()
      assert %{state: :paused} = Repo.get(Simulator, simulator.id)
      refute_received {:deleted_object, ^key, _}

      assert {:ok, %{state: :ready}} = Simulators.wake(simulator)
    end

    test "a paused simulator whose iOS version the Macs no longer have stays paused and says so",
         %{account: account, simulator: simulator, key: key} do
      Simulators.reap()
      assert_received {:deleted_object, ^key, _account_id}

      stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
        if opts[:env]["TUIST_DOWNLOAD_URL"],
          do: {:ok, %{exit_code: 15, stdout: "", stderr: ""}},
          else: {:ok, %{exit_code: 0, stdout: ~s({"devices":{}}), stderr: ""}}
      end)

      assert {:error, {:invalid_input, message}} =
               Query.run({:simulator, :apps}, account, %{"simulator_id" => simulator.id})

      assert message =~ "iOS 27.2"
      assert %{state: :paused, sandbox_id: nil, error_message: ^message} = Repo.get!(Simulator, simulator.id)
      refute_received {:deleted_object, ^key, _account_id}
    end

    test "deleting a paused simulator deletes its saved copy", %{account: account, simulator: simulator, key: key} do
      Simulators.reap()
      account_id = account.id

      assert {:ok, %{deleted: true}} = Query.run(:delete_simulator, account, %{"simulator_id" => simulator.id})

      refute Repo.get(Simulator, simulator.id)
      assert_received {:deleted_object, ^key, ^account_id}
    end

    test "a Mac whose lifetime ends pauses its simulators, in use or not, and goes once they are saved",
         %{account: account, simulator: idle, key: key} do
      {:ok, in_use} = Simulators.create(account, "iPhone 18")
      host = Repo.get!(Sandbox, idle.sandbox_id)
      assert in_use.sandbox_id == host.id
      Simulators.touch(host, in_use.id)

      host |> Ecto.Changeset.change(expires_at: DateTime.add(DateTime.utc_now(:second), -10, :second)) |> Repo.update!()

      Sandboxes.expire_sandboxes()

      for simulator <- [idle, in_use],
          do: assert(%{state: :paused, sandbox_id: nil} = Repo.get!(Simulator, simulator.id))

      assert_received {:upload_url, ^key, _account_id}
      refute Repo.get(Sandbox, host.id)

      # Its next action restores it on another Mac.
      assert {:ok, _apps} = Query.run({:simulator, :apps}, account, %{"simulator_id" => idle.id})
      assert %{state: :ready, sandbox_id: new_host} = Repo.get!(Simulator, idle.id)
      refute new_host in [nil, host.id]
    end

    test "a Mac whose lifetime ends keeps a simulator its save failed on until the grace period ends",
         %{simulator: simulator} do
      stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
        if opts[:env]["TUIST_UPLOAD_URL"],
          do: {:ok, %{exit_code: 1, stdout: "", stderr: "Uploading the saved device failed."}},
          else: {:ok, %{exit_code: 0, stdout: ~s({"devices":{}}), stderr: ""}}
      end)

      host = Repo.get!(Sandbox, simulator.sandbox_id)

      expire = fn seconds_ago ->
        host
        |> Ecto.Changeset.change(expires_at: DateTime.add(DateTime.utc_now(:second), -seconds_ago, :second))
        |> Repo.update!()

        Sandboxes.expire_sandboxes()
      end

      expire.(10)
      assert %{state: :ready} = Repo.get!(Simulator, simulator.id)
      assert %Sandbox{delete_requested_at: %DateTime{}} = Repo.get!(Sandbox, host.id)

      expire.(16 * 60)
      refute Repo.get(Sandbox, host.id)
    end

    test "an expired Mac past its grace period leaves a simulator whose save finished paused",
         %{simulator: simulator, key: key} do
      stub(Tuist.Storage, :object_exists?, fn ^key, _account -> true end)
      host = Repo.get!(Sandbox, simulator.sandbox_id)

      # The save's task was lost once the copy was in storage.
      Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id), set: [state: :pausing])

      host
      |> Ecto.Changeset.change(expires_at: DateTime.add(DateTime.utc_now(:second), -16 * 60, :second))
      |> Repo.update!()

      Sandboxes.expire_sandboxes()

      assert %{state: :paused, sandbox_id: nil} = Repo.get!(Simulator, simulator.id)
      refute Repo.get(Sandbox, host.id)
      refute_received {:deleted_object, ^key, _account_id}
    end

    test "an expiring Mac that crashed leaves a simulator being restored on it paused when its delete is retried",
         %{simulator: simulator, key: key} do
      host = Repo.get!(Sandbox, simulator.sandbox_id)
      Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id), set: [state: :resuming])

      host
      |> Ecto.Changeset.change(state: :error, delete_requested_at: DateTime.utc_now(:second))
      |> Repo.update!()

      Sandboxes.reconcile_node_report(host.node_name, %{
        "generation" => host.node_uid,
        "sandboxes" => [%{"id" => host.id, "state" => "running"}]
      })

      wait_until(fn -> is_nil(Repo.get(Sandbox, host.id)) end)
      assert %{state: :paused, sandbox_id: nil} = Repo.get!(Simulator, simulator.id)
      refute_received {:deleted_object, ^key, _account_id}
    end

    test "a restore whose server stopped is taken over on its Mac and finishes; one still alive is left alone",
         %{account: account, simulator: simulator, key: key} do
      host_id = simulator.sandbox_id
      old_restore = Ecto.UUID.generate()
      row = from(s in Simulator, where: s.id == ^simulator.id)
      ago = &DateTime.add(DateTime.utc_now(:second), -&1, :second)

      Repo.update_all(row,
        set: [state: :resuming, restore_id: old_restore, updated_at: ago.(20), last_active_at: ago.(200)]
      )

      Simulators.reap()
      assert %{state: :resuming, restore_id: ^old_restore} = Repo.get!(Simulator, simulator.id)

      # A server that predates the heartbeat restores without one, for minutes.
      Repo.update_all(row, set: [restore_id: nil, updated_at: ago.(200)])
      Simulators.reap()
      assert %{state: :resuming, restore_id: nil} = Repo.get!(Simulator, simulator.id)
      refute_received {:download_url, _key, _account_id}

      Repo.update_all(row, set: [restore_id: old_restore, updated_at: ago.(40)])
      Simulators.reap()

      # A caller waiting on the first restore gets the simulator.
      assert {:ok, %{state: :ready, sandbox_id: ^host_id, restore_id: nil}} = Simulators.wake(simulator)
      assert_received {:download_url, ^key, account_id}
      assert account_id == account.id
      wait_until(fn -> Task.Supervisor.children(Tasks) == [] end)
    end

    test "a restore interrupted while its Mac booted is finished on another Mac",
         %{simulator: simulator} do
      host = Repo.get!(Sandbox, simulator.sandbox_id)
      host |> Ecto.Changeset.change(state: :creating) |> Repo.update!()
      silent = DateTime.add(DateTime.utc_now(:second), -40, :second)

      Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id),
        set: [state: :resuming, restore_id: Ecto.UUID.generate(), updated_at: silent, last_active_at: silent]
      )

      Simulators.reap()

      assert {:ok, %{state: :ready, sandbox_id: new_host}} = Simulators.wake(simulator)
      refute new_host == host.id
      refute Repo.get(Sandbox, host.id)
      wait_until(fn -> Task.Supervisor.children(Tasks) == [] end)
    end

    test "a restore that keeps being interrupted goes back to paused with its saved copy",
         %{simulator: simulator, key: key} do
      long_ago = DateTime.add(DateTime.utc_now(:second), -16 * 60, :second)
      silent = DateTime.add(DateTime.utc_now(:second), -40, :second)

      Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id),
        set: [state: :resuming, restore_id: Ecto.UUID.generate(), updated_at: silent, last_active_at: long_ago]
      )

      Simulators.reap()

      assert %{state: :paused, sandbox_id: nil, restore_id: nil} = Repo.get!(Simulator, simulator.id)
      refute_received {:deleted_object, ^key, _account_id}
    end

    test "a restore that was taken over neither finishes nor undoes the one that replaced it",
         %{simulator: simulator, key: key} do
      Simulators.reap()
      test_pid = self()
      row = from(s in Simulator, where: s.id == ^simulator.id)

      for {exit_code, stdout} <- [{0, simulator.device_id <> "\n0\n{\"devices\":{}}"}, {1, ""}] do
        Repo.update_all(row, set: [state: :paused, sandbox_id: nil])

        stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
          if opts[:env]["TUIST_DOWNLOAD_URL"] do
            send(test_pid, {:restoring, self()})
            receive do: (:answer -> :ok)
          end

          {:ok, %{exit_code: exit_code, stdout: stdout, stderr: "failed"}}
        end)

        {:ok, task} = Simulators.resume(Repo.get!(Simulator, simulator.id))
        assert_receive {:restoring, pid}, 5_000
        newer = Ecto.UUID.generate()
        Repo.update_all(row, set: [restore_id: newer])
        send(pid, :answer)
        Task.yield(task, 5000)

        assert %{state: :resuming, restore_id: ^newer, sandbox_id: host_id} = Repo.get!(Simulator, simulator.id)
        assert Repo.get(Sandbox, host_id)
      end

      flush = fn flush, seen ->
        receive do
          {:deleted_object, ^key, _account_id} -> flush.(flush, seen + 1)
        after
          0 -> seen
        end
      end

      # Only the pause's own cleanup before its upload.
      assert flush.(flush, 0) == 1
    end

    test "a restore whose Mac's connection dropped is sent again and finishes", %{simulator: simulator} do
      Simulators.reap()
      test_pid = self()
      drops = :counters.new(1, [])

      stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
        udid = opts[:env]["TUIST_DEVICE"]

        if opts[:env]["TUIST_DOWNLOAD_URL"] do
          send(test_pid, :restore_sent)
          :counters.add(drops, 1, 1)
        end

        if :counters.get(drops, 1) == 1 do
          {:error, :node_disconnected}
        else
          device = %{"name" => "iPhone 18 Pro", "udid" => udid, "state" => "Booted", "isAvailable" => true}
          devices = JSON.encode!(%{"devices" => %{"com.apple.CoreSimulator.SimRuntime.iOS-27-2" => [device]}})
          {:ok, %{exit_code: 0, stdout: udid <> "\n0\n" <> devices, stderr: ""}}
        end
      end)

      assert {:ok, %{state: :ready}} = Simulators.wake(simulator)
      assert_received :restore_sent
      assert_received :restore_sent
      refute_received :restore_sent
    end

    test "a pause whose Mac vanished after the save finished keeps the saved copy and the simulator",
         %{account: account, simulator: simulator, key: key} do
      stub(Tuist.Storage, :object_exists?, fn ^key, _account -> true end)
      long_ago = DateTime.add(DateTime.utc_now(:second), -16 * 60, :second)
      host = Repo.get!(Sandbox, simulator.sandbox_id)

      # The task was lost mid-pause, and the Mac crashed since.
      Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id), set: [state: :pausing, updated_at: long_ago])
      host |> Ecto.Changeset.change(state: :error) |> Repo.update!()

      Simulators.reap()

      assert %{state: :paused, sandbox_id: nil} = Repo.get!(Simulator, simulator.id)
      refute_received {:deleted_object, ^key, _account_id}

      assert {:ok, _apps} = Query.run({:simulator, :apps}, account, %{"simulator_id" => simulator.id})
      assert %{state: :ready} = Repo.get!(Simulator, simulator.id)
    end

    test "every state but failed leads on, and every one is reachable from creating" do
      transitions = Simulator.transitions()
      states = Ecto.Enum.values(Simulator, :state)
      assert Enum.sort(Map.keys(transitions)) == Enum.sort(states)

      reachable =
        [:creating]
        |> Stream.iterate(fn seen -> Enum.uniq(seen ++ Enum.flat_map(seen, &transitions[&1])) end)
        |> Enum.at(length(states))

      assert Enum.sort(reachable) == Enum.sort(states)
      assert for({state, []} <- transitions, do: state) == [:failed]
      refute Simulator.transition?(:paused, :ready)
      refute Simulator.transition?(:ready, :paused)
    end

    test "an idle Android emulator is still deleted, not paused", %{account: account} do
      android_host = sandbox_fixture(account: account, platform: :linux, template: "android")
      long_ago = DateTime.add(DateTime.utc_now(:second), -Simulators.idle_seconds() - 60, :second)

      emulator =
        Repo.insert!(%Simulator{
          account_id: account.id,
          sandbox_id: android_host.id,
          platform: :android,
          device_type: "pixel_7",
          device_id: "emulator-5554",
          state: :ready,
          last_active_at: long_ago
        })

      Simulators.reap()

      refute Repo.get(Simulator, emulator.id)
    end
  end

  test "the simulator's resident helper runs input primitives through the relay while the server finds elements, and the script runs without it" do
    account = AccountsFixtures.account_fixture()
    test_pid = self()

    # The create script reports the helper it installed on the Mac.
    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      env = opts[:env]
      send(test_pid, {:exec, env})
      udid = "6F1C9A4E-0000-4000-8000-000000000001"
      device = %{"name" => "iPhone 18 Pro", "udid" => udid, "state" => "Booted", "isAvailable" => true}

      stdout =
        cond do
          env["TUIST_HELPER_PORT"] -> udid <> "\n1\n" <> JSON.encode!(%{"devices" => %{"iOS-27-2" => [device]}})
          env["TUIST_OPS"] -> JSON.encode!(%{"device" => udid, "results" => [%{"ok" => true}], "failed" => nil})
          true -> ""
        end

      {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}
    end)

    {:ok, simulator} = Simulators.create(account, "iPhone 18 Pro")
    assert simulator.helper_port in 3400..3499
    assert_received {:exec, %{"TUIST_HELPER_PORT" => port, "TUIST_HELPER_TOKEN" => token}}
    assert port == to_string(simulator.helper_port)
    assert token == SimulatorHelper.token(simulator)

    button = %{
      "type" => "Button",
      "AXLabel" => "Sign in",
      "enabled" => true,
      "frame" => %{"x" => 100, "y" => 400, "width" => 200, "height" => 44},
      "children" => []
    }

    field = %{
      "type" => "TextField",
      "AXValue" => "Search",
      "enabled" => true,
      "frame" => %{"x" => 20, "y" => 800, "width" => 362, "height" => 44},
      "children" => []
    }

    screen = fn children ->
      [
        %{
          "type" => "Application",
          "frame" => %{"x" => 0, "y" => 0, "width" => 402, "height" => 874},
          "children" => children
        }
      ]
    end

    ok = fn results -> %{ok: true, device: "UDID-FROM-HELPER", results: results} end
    unsupported = %{ok: false, results: [], error: %{code: "unsupported", message: "x", index: 0}}

    # The helper's answers, one per batch, in order.
    answers = [
      # A tap by label: the server reads the tree, then the helper taps the button's center.
      ok.([%{elements: screen.([button])}]),
      ok.([%{op: "tap"}]),
      # A label that isn't on screen, with no wait.
      ok.([%{elements: screen.([])}]),
      # A tap at a point that reports the settled screen: the tree before, the
      # tap, then settle and the tree after.
      ok.([%{elements: screen.([])}]),
      ok.([%{op: "tap"}]),
      ok.([%{settled: true, ms: 420}, %{elements: screen.([button])}]),
      # A fill at the point `screen` offers a field with no label or id: the
      # server finds the field there, the helper taps its center and the
      # script replaces its text.
      ok.([%{elements: screen.([button, field])}]),
      ok.([%{op: "tap"}]),
      # A helper that can't read the tree: the script runs the whole action.
      unsupported
    ]

    # A relay that checks the ticket and the token, then answers each batch.
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, relay_port} = :inet.port(listen)
    relay = spawn_link(fn -> fake_helper(listen, token, test_pid, answers) end)
    :gen_tcp.controlling_process(listen, relay)

    stub(Sandboxes, :open_port, fn _host, port ->
      assert port == simulator.helper_port
      {:ok, %{relay_host: "127.0.0.1", relay_port: relay_port, ticket: "t1", expires_at: nil, session: nil}}
    end)

    stub(Sandboxes, :port_closed, fn _host -> :ok end)

    params = %{"simulator_id" => simulator.id, "input" => "tap", "label" => "Sign in"}

    assert {:ok, %{input: "tap", device: "UDID-FROM-HELPER", element: %{"label" => "Sign in"}}} =
             Query.run({:simulator, :device_input}, account, params)

    assert_received {:batch, %{"ops" => [%{"op" => "describe_ui"}]}}
    assert_received {:batch, %{"ops" => [%{"op" => "tap", "x" => 200.0, "y" => 422.0}]}}
    refute_received {:exec, %{"TUIST_OPS" => _}}

    assert {:error, {:element_not_found, _message, []}} =
             Query.run({:simulator, :device_input}, account, Map.put(params, "wait_seconds", 0))

    point = %{"simulator_id" => simulator.id, "input" => "tap", "x" => 10, "y" => 20, "then_describe" => true}

    assert {:ok, %{screen: %{changed: true, settled: true, settle_ms: 420, affordances: [%{label: "Sign in"} | _]}}} =
             Query.run({:simulator, :device_input}, account, point)

    assert_received {:batch, %{"ops" => [%{"op" => "settle"}, %{"op" => "describe_ui"}]}}

    [%{input: fill}] = DeviceActions.screen(screen.([field])).affordances
    assert %{"input" => "fill", "x" => 201.0, "y" => 822.0} = fill
    fill = Map.merge(fill, %{"simulator_id" => simulator.id, "text" => "wifi"})

    assert {:ok, %{input: "fill", element: %{"type" => "TextField"}}} =
             Query.run({:simulator, :device_input}, account, fill)

    assert_received {:batch, %{"ops" => [%{"op" => "describe_ui"}]}}
    assert_received {:batch, %{"ops" => [%{"op" => "tap", "x" => 201.0, "y" => 822.0}]}}
    assert_received {:exec, %{"TUIST_OPS" => replace}}
    assert %{"ops" => [%{"op" => "replace_text", "text" => "wifi", "clear" => true}]} = JSON.decode!(replace)

    assert {:ok, %{input: "tap"}} = Query.run({:simulator, :device_input}, account, params)
    assert_received {:exec, %{"TUIST_OPS" => ops}}
    assert %{"ops" => [%{"op" => "tap", "label" => "Sign in"}]} = JSON.decode!(ops)

    # The session keeps its connection for the next batch; stop it while this
    # test still owns what its idle close records.
    session = :global.whereis_name(SimulatorHelper.name(simulator.id))
    Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), session)
    Mimic.allow(Sandboxes, self(), session)
    GenServer.stop(session)

    # Pinch and rotate, which the helper does not send, run the script even with one.
    pinch = %{"simulator_id" => simulator.id, "input" => "pinch", "scale" => 2}
    assert {:ok, %{input: "pinch"}} = Query.run({:simulator, :device_input}, account, pinch)
    assert_received {:exec, %{"TUIST_OPS" => pinch_ops}}
    assert %{"ops" => [%{"op" => "pinch", "scale" => 2}]} = JSON.decode!(pinch_ops)

    # Without a helper, the script runs as before.
    Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id), set: [helper_port: nil])
    assert {:ok, %{input: "tap"}} = Query.run({:simulator, :device_input}, account, params)
    assert_received {:exec, %{"TUIST_OPS" => ops}}
    assert %{"ops" => [%{"op" => "tap", "label" => "Sign in"}]} = JSON.decode!(ops)
  end

  # Answers each batch with the next answer, on one connection, as `simstream agent` does.
  defp fake_helper(listen, token, test_pid, answers) do
    {:ok, socket} = :gen_tcp.accept(listen)
    {:ok, request} = recv_until(socket, "", "\r\n\r\n")
    assert request =~ "tuist-port-ticket t1\n"
    assert request =~ "Sec-WebSocket-Protocol: token.#{token}\r\n"
    :ok = :gen_tcp.send(socket, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n")

    for answer <- answers do
      {:ok, <<1::1, 0::3, 1::4, 1::1, short::7>>} = :gen_tcp.recv(socket, 2)

      len =
        if short == 126 do
          {:ok, <<len::16>>} = :gen_tcp.recv(socket, 2)
          len
        else
          short
        end

      {:ok, mask} = :gen_tcp.recv(socket, 4)
      {:ok, masked} = :gen_tcp.recv(socket, len)
      batch = JSON.decode!(:crypto.exor(masked, mask |> :binary.copy(div(len, 4) + 1) |> binary_part(0, len)))
      send(test_pid, {:batch, batch})

      body = answer |> Map.put(:id, batch["id"]) |> JSON.encode!()
      size = byte_size(body)
      header = if size < 126, do: <<1::1, 0::3, 1::4, 0::1, size::7>>, else: <<1::1, 0::3, 1::4, 0::1, 126::7, size::16>>
      :ok = :gen_tcp.send(socket, header <> body)
    end

    Process.sleep(:infinity)
  end

  defp recv_until(socket, acc, marker) do
    if String.contains?(acc, marker) do
      {:ok, acc}
    else
      with {:ok, data} <- :gen_tcp.recv(socket, 0, 5_000), do: recv_until(socket, acc <> data, marker)
    end
  end

  test "an install reports its download, and only its own errors when it fails" do
    test_pid = self()

    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      assert opts[:env]["TUIST_PROGRESS"] == "1"
      # Two lines in one chunk, and one the transport cut.
      opts[:on_output].({:stderr, "@progress 10 400\n@progress 90 400\n"})
      opts[:on_output].({:stderr, "@progress 200 4"})
      opts[:on_output].({:stdout, "@progress 1 2\n"})
      opts[:on_output].({:stderr, "@progress 400 400\n"})
      {:ok, %{exit_code: 1, stdout: "", stderr: "@progress 90 400\n@progress 400 400\nThe app is damaged.\n"}}
    end)

    assert {:error, {:simulator_failed, "The app is damaged.\n"}} =
             Devices.install(%Sandbox{platform: :darwin}, "https://example.com/app.zip",
               on_progress: fn bytes, total -> send(test_pid, {bytes, total}) end
             )

    assert_received {90, 400}
    assert_received {400, 400}
    refute_received {_bytes, _total}
  end

  test "the install picker narrows the account's runnable previews by project and search" do
    account = AccountsFixtures.organization_fixture().account
    app = ProjectsFixtures.project_fixture(account_id: account.id, name: "app")
    widgets = ProjectsFixtures.project_fixture(account_id: account.id, name: "widgets")
    foreign = ProjectsFixtures.project_fixture(name: "foreign")

    preview = fn project, name, attrs ->
      AppBuildsFixtures.preview_fixture(
        Keyword.merge([project: project, display_name: name, supported_platforms: [:ios_simulator]], attrs)
      )
    end

    preview.(app, "Shop", git_branch: "main")
    preview.(app, "Shop", git_branch: "feature/100%_off")
    preview.(widgets, "Weather", git_branch: "main")
    preview.(widgets, "DeviceOnly", supported_platforms: [:ios])
    preview.(foreign, "Shop", git_branch: "main")

    simulator = %Simulator{account_id: account.id, platform: :ios}
    names = fn previews -> previews |> Enum.map(&{&1.project.name, &1.display_name, &1.git_branch}) |> Enum.sort() end

    assert [{"app", "Shop", _}, {"app", "Shop", _}, {"widgets", "Weather", "main"}] =
             names.(Simulators.installable_previews(simulator))

    assert [{"widgets", "Weather", "main"}] = names.(Simulators.installable_previews(simulator, project_id: widgets.id))
    assert [{"widgets", "Weather", "main"}] = names.(Simulators.installable_previews(simulator, search: " weath "))
    # % and _ are matched literally, not as wildcards.
    assert [{"app", "Shop", "feature/100%_off"}] = names.(Simulators.installable_previews(simulator, search: "100%_"))
    assert [] = Simulators.installable_previews(simulator, project_id: widgets.id, search: "shop")
    assert ["app", "widgets"] = simulator |> Simulators.installable_projects() |> Enum.map(& &1.name)
  end
end
