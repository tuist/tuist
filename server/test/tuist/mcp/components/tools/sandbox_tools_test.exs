defmodule Tuist.MCP.Components.Tools.SandboxToolsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import ExUnit.CaptureLog
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.FeatureFlags
  alias Tuist.MCP.Components.Tools.ArchiveSandbox
  alias Tuist.MCP.Components.Tools.BootSandboxDevice
  alias Tuist.MCP.Components.Tools.CancelSandboxCommand
  alias Tuist.MCP.Components.Tools.CreateSandbox
  alias Tuist.MCP.Components.Tools.CreateSandboxDevice
  alias Tuist.MCP.Components.Tools.CreateSandboxEgressPolicy
  alias Tuist.MCP.Components.Tools.CreateSandboxSnapshot
  alias Tuist.MCP.Components.Tools.CreateSimulator
  alias Tuist.MCP.Components.Tools.DeleteSandbox
  alias Tuist.MCP.Components.Tools.DeleteSandboxDevice
  alias Tuist.MCP.Components.Tools.DeleteSandboxSnapshot
  alias Tuist.MCP.Components.Tools.ExposeSandboxPort
  alias Tuist.MCP.Components.Tools.GetPrebuild
  alias Tuist.MCP.Components.Tools.GetSandbox
  alias Tuist.MCP.Components.Tools.GetSandboxAnalytics
  alias Tuist.MCP.Components.Tools.GetSandboxDeviceUI
  alias Tuist.MCP.Components.Tools.GetSandboxEgressLog
  alias Tuist.MCP.Components.Tools.GetSandboxScreenshot
  alias Tuist.MCP.Components.Tools.GetSandboxSettings
  alias Tuist.MCP.Components.Tools.GetSandboxSnapshot
  alias Tuist.MCP.Components.Tools.GetSandboxUsage
  alias Tuist.MCP.Components.Tools.LaunchSandboxApp
  alias Tuist.MCP.Components.Tools.ListPrebuilds
  alias Tuist.MCP.Components.Tools.ListSandboxDevices
  alias Tuist.MCP.Components.Tools.ListSandboxEgressPolicies
  alias Tuist.MCP.Components.Tools.ListSandboxes
  alias Tuist.MCP.Components.Tools.ListSandboxPorts
  alias Tuist.MCP.Components.Tools.ListSandboxSnapshots
  alias Tuist.MCP.Components.Tools.ListSimulatorCrashes
  alias Tuist.MCP.Components.Tools.OpenSandboxURL
  alias Tuist.MCP.Components.Tools.OpenSandboxView
  alias Tuist.MCP.Components.Tools.OpenSimulatorView
  alias Tuist.MCP.Components.Tools.ReadSandboxCommand
  alias Tuist.MCP.Components.Tools.RunSandboxCommand
  alias Tuist.MCP.Components.Tools.SandboxTools
  alias Tuist.MCP.Components.Tools.SendSandboxDeviceInput
  alias Tuist.MCP.Components.Tools.StartSandboxCommand
  alias Tuist.MCP.Components.Tools.UnexposeSandboxPort
  alias Tuist.MCP.Components.Tools.UpdateSandboxEgress
  alias Tuist.MCP.Components.Tools.UpdateSandboxSettings
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.Devices
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxCommand
  alias Tuist.Sandboxes.Simulator
  alias Tuist.Sandboxes.Simulators
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup do
    account = AccountsFixtures.account_fixture()
    stub(FeatureFlags, :sandboxes_enabled?, fn _account -> true end)
    %{account: account, conn: %Plug.Conn{assigns: %{current_subject: :subject}}}
  end

  test "read tools return the shared contract", %{account: account, conn: conn} do
    sandbox = sandbox_fixture(account: account, state: :paused, paused_at: DateTime.utc_now())
    sandbox_fixture(state: :paused)
    stub(Tuist.Authorization, :authorize, fn _action, :subject, %{id: id} when id == account.id -> :ok end)

    assert %{
             "structuredContent" => %{
               "sandboxes" => [%{"id" => id, "status" => "paused"}],
               "pagination_metadata" => %{"total_count" => 1}
             }
           } = ListSandboxes.call(conn, %{"account_handle" => account.name})

    assert id == sandbox.id

    assert %{"structuredContent" => %{"id" => ^id, "state" => "paused"}} =
             GetSandbox.call(conn, %{"account_handle" => account.name, "sandbox_id" => id})

    assert %{"structuredContent" => %{"bucket" => "day", "concurrency" => %{"limits" => %{"vcpus" => 32}}}} =
             GetSandboxAnalytics.call(conn, %{"account_handle" => account.name})

    assert %{"structuredContent" => %{"currency" => "USD", "macos" => %{"cents_per_minute" => 5}}} =
             GetSandboxUsage.call(conn, %{"account_handle" => account.name})
  end

  test "members read the sandbox settings; only admins change them", %{account: account, conn: conn} do
    args = %{"account_handle" => account.name, "member_limit_enabled" => true, "running_sandboxes_per_member" => 2}

    stub(Tuist.Authorization, :authorize, fn
      :sandboxes_write, :subject, %{id: id} when id == account.id -> :ok
      _action, :subject, _account -> {:error, :forbidden}
    end)

    assert %{"structuredContent" => %{"member_limit_enabled" => false}} =
             GetSandboxSettings.call(conn, %{"account_handle" => account.name})

    assert %{"isError" => true} = UpdateSandboxSettings.call(conn, args)
    refute Repo.reload!(account).sandbox_member_limit_enabled

    stub(Tuist.Authorization, :authorize, fn _action, :subject, %{id: id} when id == account.id -> :ok end)

    assert %{"structuredContent" => %{"member_limit_enabled" => true, "running_sandboxes_per_member" => 2}} =
             UpdateSandboxSettings.call(conn, args)

    assert %{"isError" => true, "content" => [%{"text" => text}]} =
             UpdateSandboxSettings.call(conn, %{"account_handle" => account.name, "running_sandboxes_per_member" => nil})

    assert text =~ "code: invalid_input"
  end

  test "members list egress policies; only admins create them", %{account: account} do
    # A real caller: creating a policy logs who created it.
    user = AccountsFixtures.user_fixture()
    conn = %Plug.Conn{assigns: %{current_subject: user}}
    args = %{"account_handle" => account.name, "name" => "ci", "egress" => %{"domains" => ["github.com"]}}

    stub(Tuist.Authorization, :authorize, fn
      :sandboxes_write, ^user, %{id: id} when id == account.id -> :ok
      _action, ^user, _account -> {:error, :forbidden}
    end)

    assert %{"isError" => true, "content" => [%{"text" => "Changing the account's egress policies requires" <> _}]} =
             CreateSandboxEgressPolicy.call(conn, args)

    assert %{"structuredContent" => %{"egress_policies" => []}} =
             ListSandboxEgressPolicies.call(conn, %{"account_handle" => account.name})

    stub(Tuist.Authorization, :authorize, fn _action, ^user, %{id: id} when id == account.id -> :ok end)

    assert %{"structuredContent" => %{"name" => "ci", "default" => false, "egress" => %{"domains" => ["github.com"]}}} =
             CreateSandboxEgressPolicy.call(conn, args)

    assert %{"structuredContent" => %{"egress_policies" => [%{"name" => "ci"}]}} =
             ListSandboxEgressPolicies.call(conn, %{"account_handle" => account.name})
  end

  test "prebuild tools return retained metadata and output with account authorization", %{
    account: account,
    conn: conn
  } do
    environment = agent_environment_fixture(account: account)
    {:ok, build} = Tuist.Sandboxes.DiskSnapshots.start_build(environment, "acme/app", "hash")
    Tuist.Sandboxes.RepositorySnapshotBuild.finish(build.id, "failed", stderr: "setup error", logs_available: true)

    stub(Tuist.Authorization, :authorize, fn action, :subject, %{id: id}
                                             when id == account.id and
                                                    action in [:sandboxes_write, :account_sandbox_settings_update] ->
      :ok
    end)

    assert %{"structuredContent" => %{"prebuilds" => [%{"id" => id, "state" => "failed"}]}} =
             ListPrebuilds.call(conn, %{"account_handle" => account.name})

    assert id == build.id

    assert %{"structuredContent" => %{"stderr" => "setup error"}} =
             GetPrebuild.call(conn, %{"account_handle" => account.name, "prebuild_id" => id})

    stub(Tuist.Authorization, :authorize, fn
      :sandboxes_write, _, _ -> :ok
      _, _, _ -> {:error, :forbidden}
    end)

    assert %{"isError" => true} = ListPrebuilds.call(conn, %{"account_handle" => account.name})
  end

  test "create_simulator logs who created it", %{account: account} do
    user = AccountsFixtures.user_fixture()
    udid = "563C8786-FC3A-4E75-85F0-523B7874D00E"

    devices = %{
      "devices" => %{
        "com.apple.CoreSimulator.SimRuntime.iOS-27-2" => [
          %{"name" => "iPhone 18 Pro", "udid" => udid, "state" => "Booted"}
        ]
      }
    }

    stub(Tuist.Authorization, :authorize, fn :sandboxes_write, ^user, %{id: id} when id == account.id -> :ok end)

    stub(Sandboxes, :create_sandbox, fn ^account, _attrs, opts -> simulator_host_fixture(account, opts) end)

    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts ->
      {:ok, %{exit_code: 0, stdout: udid <> "\n0\n" <> JSON.encode!(devices), stderr: ""}}
    end)

    Logger.put_module_level(Sandboxes, :info)

    {result, log} =
      with_log([level: :info], fn ->
        CreateSimulator.call(%Plug.Conn{assigns: %{current_user: user}}, %{
          "account_handle" => account.name,
          "device" => "iPhone 18 Pro"
        })
      end)

    assert %{"structuredContent" => %{"id" => id, "sandbox_id" => sandbox_id}} = result

    assert log =~
             "sandboxes: simulator #{id} (iPhone 18 Pro) created on #{sandbox_id} of account #{account.id} by user #{user.id}"
  end

  describe "an account member who isn't an administrator" do
    setup do
      admin = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
      member = AccountsFixtures.user_fixture()
      :ok = Tuist.Accounts.add_user_to_organization(member, organization, role: :user)
      viewer = AccountsFixtures.user_fixture()
      :ok = Tuist.Accounts.add_user_to_organization(viewer, organization, role: :viewer)

      %{
        account: organization.account,
        conn: %Plug.Conn{assigns: %{current_user: member}},
        viewer_conn: %Plug.Conn{assigns: %{current_user: viewer}}
      }
    end

    test "lists, gets and deletes sandboxes", %{account: account, conn: conn} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      id = sandbox.id

      assert %{"structuredContent" => %{"sandboxes" => [%{"id" => ^id}]}} =
               ListSandboxes.call(conn, %{"account_handle" => account.name})

      assert %{"structuredContent" => %{"id" => ^id}} =
               GetSandbox.call(conn, %{"account_handle" => account.name, "sandbox_id" => id})

      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)

      assert %{"structuredContent" => %{"id" => ^id, "deleted" => true}} =
               DeleteSandbox.call(conn, %{"account_handle" => account.name, "sandbox_id" => id})
    end

    test "reaches an agent's sandbox, analytics and archiving", %{account: account, conn: conn} do
      environment = agent_environment_fixture(account: account)

      sandbox =
        sandbox_fixture(
          account: account,
          state: :paused,
          paused_at: DateTime.utc_now(),
          agent_environment_id: environment.id
        )

      id = sandbox.id
      reject(&Nodes.call/4)

      assert %{"structuredContent" => %{"id" => ^id}} =
               GetSandbox.call(conn, %{"account_handle" => account.name, "sandbox_id" => id})

      assert %{"structuredContent" => %{"id" => ^id, "state" => "paused"}} =
               ArchiveSandbox.call(conn, %{"account_handle" => account.name, "sandbox_id" => id})

      assert %{"structuredContent" => %{"bucket" => "day"}} =
               GetSandboxAnalytics.call(conn, %{"account_handle" => account.name})
    end

    test "snapshots a sandbox and creates sandboxes from the snapshot", %{account: account, conn: conn} do
      stub(Tuist.Environment, :sandbox_archive_after_hours, fn -> 24 end)

      stub(Nodes, :connected_nodes, fn -> [%{name: "node-a", disk: %{}, templates: [%{name: "default", ready: true}]}] end)

      stub(Nodes, :await_lookup, fn "node-a" -> {:ok, self(), %{}} end)
      source = sandbox_fixture(account: account, state: :paused, paused_at: DateTime.utc_now(), node_name: "node-a")
      expect(Nodes, :call, fn "node-a", "status", _args, _opts -> {:ok, %{"state" => "paused"}} end)
      expect(Nodes, :call, fn "node-a", "save_disks", %{sandbox_id: id}, _opts when id == source.id -> {:ok, %{}} end)
      handle = %{"account_handle" => account.name}

      assert %{"structuredContent" => %{"id" => snapshot_id, "status" => "saving", "sandbox_id" => source_id}} =
               CreateSandboxSnapshot.call(conn, Map.merge(handle, %{"sandbox_id" => source.id, "name" => "seeded"}))

      assert source_id == source.id

      assert %{"structuredContent" => %{"snapshots" => [%{"id" => ^snapshot_id, "name" => "seeded"}]}} =
               ListSandboxSnapshots.call(conn, handle)

      assert %{"structuredContent" => %{"id" => ^snapshot_id}} =
               GetSandboxSnapshot.call(conn, Map.put(handle, "snapshot_id", snapshot_id))

      stub(Capacity, :place_on_node, fn _sandbox, ["node-a"] -> {:ok, "node-a"} end)

      expect(Nodes, :call, fn "node-a", "create", %{from_disk_snapshot: ^snapshot_id}, _opts ->
        {:ok, %{"template_tag" => "sha-abc"}}
      end)

      assert %{"structuredContent" => %{"state" => "running"}} =
               CreateSandbox.call(conn, Map.put(handle, "snapshot_id", snapshot_id))

      expect(Nodes, :call, fn "node-a", "delete_disks", %{snapshot_id: ^snapshot_id}, _opts -> {:ok, %{}} end)

      assert %{"structuredContent" => %{"id" => ^snapshot_id, "deleted" => true}} =
               DeleteSandboxSnapshot.call(conn, Map.put(handle, "snapshot_id", snapshot_id))
    end

    test "a viewer can't use sandboxes", %{account: account, viewer_conn: conn} do
      sandbox_fixture(account: account)

      assert %{"isError" => true, "content" => [%{"text" => text}]} =
               ListSandboxes.call(conn, %{"account_handle" => account.name})

      assert text =~ "do not have access"
    end
  end

  test "create boots a sandbox of either platform with that platform's defaults", %{account: account, conn: conn} do
    stub(Tuist.Authorization, :authorize, fn _action, :subject, _account -> :ok end)

    expect(Capacity, :place, 2, fn sandbox ->
      node = if sandbox.platform == :darwin, do: "mac-1", else: "linux-1"
      sandbox |> Ecto.Changeset.change(node_name: node) |> Repo.update!()
      {:ok, node}
    end)

    expect(Nodes, :call, 2, fn
      "mac-1", "create", args, _opts ->
        assert %{template: "macos", vcpus: 8, memory_mb: 24_576, workspace_gb: 20} = args
        {:ok, %{"template_tag" => "macos-tag"}}

      "linux-1", "create", args, _opts ->
        # A Linux sandbox bursts to 16 vCPUs and is guaranteed a quarter per GiB.
        assert %{template: "default", vcpus: 16, memory_mb: 16_384, memory_request_mb: 4096, cpu_guarantee_milli: 1000} =
                 args

        {:ok, %{"template_tag" => "linux-tag"}}
    end)

    assert %{
             "structuredContent" => %{
               "platform" => "darwin",
               "state" => "running",
               "memory_mb" => 24_576,
               "lifetime_seconds" => 600,
               "expires_at" => mac_expires_at
             }
           } =
             CreateSandbox.call(conn, %{
               "account_handle" => account.name,
               "platform" => "darwin",
               "vcpus" => 8,
               "memory_mb" => 24_576,
               "workspace_gb" => 20,
               "lifetime_seconds" => 600
             })

    assert_in_delta seconds_from_now(mac_expires_at), 600, 5

    # Without one, a sandbox gets the default two hours.
    assert %{
             "structuredContent" => %{
               "platform" => "linux",
               "vcpus" => 16,
               "guaranteed_vcpus" => 1,
               "lifetime_seconds" => 7200,
               "expires_at" => expires_at
             }
           } =
             CreateSandbox.call(conn, %{"account_handle" => account.name})

    assert_in_delta seconds_from_now(expires_at), 7200, 5
  end

  defp seconds_from_now(iso) do
    {:ok, at, 0} = DateTime.from_iso8601(iso)
    DateTime.diff(at, DateTime.utc_now())
  end

  test "create refuses a shape the platform does not offer", %{account: account, conn: conn} do
    stub(Tuist.Authorization, :authorize, fn _action, :subject, _account -> :ok end)
    reject(&Capacity.place/1)
    reject(&Nodes.call/4)

    assert %{"isError" => true, "content" => [%{"text" => text}]} =
             CreateSandbox.call(conn, %{
               "account_handle" => account.name,
               "platform" => "darwin",
               "vcpus" => 4,
               "memory_mb" => 8192
             })

    assert text =~ "8x24576"
    refute Repo.exists?(Sandbox)
  end

  test "refuses a user who cannot use the account's sandboxes", %{account: account, conn: conn} do
    sandbox = sandbox_fixture(account: account)
    stub(Tuist.Authorization, :authorize, fn _action, _subject, _account -> {:error, :forbidden} end)
    reject(&Nodes.call/4)

    assert %{"isError" => true} =
             DeleteSandbox.call(conn, %{"account_handle" => account.name, "sandbox_id" => sandbox.id})

    assert Repo.get(Sandbox, sandbox.id)
  end

  test "does not reach another account's sandbox", %{account: account, conn: conn} do
    foreign = sandbox_fixture()
    stub(Tuist.Authorization, :authorize, fn _action, :subject, _account -> :ok end)
    reject(&Nodes.call/4)

    assert %{"isError" => true, "content" => [%{"text" => "code: not_found\nSandbox not found."}]} =
             DeleteSandbox.call(conn, %{"account_handle" => account.name, "sandbox_id" => foreign.id})

    assert Repo.get(Sandbox, foreign.id)
  end

  test "reports a disabled account", %{account: account, conn: conn} do
    stub(Tuist.Authorization, :authorize, fn _action, :subject, _account -> :ok end)
    stub(FeatureFlags, :sandboxes_enabled?, fn _account -> false end)

    assert %{"isError" => true, "content" => [%{"text" => text}]} =
             ListSandboxes.call(conn, %{"account_handle" => account.name})

    assert text =~ "not enabled"
  end

  test "opens only the simulator tools, and the device tools on a simulator's Mac, to the cloud simulators flag",
       %{account: account} do
    conn = %Plug.Conn{assigns: %{current_user: AccountsFixtures.user_fixture()}}
    stub(Tuist.Authorization, :authorize, fn _action, %User{}, _account -> :ok end)
    stub(FeatureFlags, :sandboxes_enabled?, fn _account -> false end)
    stub(FeatureFlags, :simulators_available?, fn _account -> true end)
    host = sandbox_fixture(account: account, platform: :darwin, simulator_host: true)
    sandbox = sandbox_fixture(account: account, platform: :darwin)
    stub(Sandboxes, :exec, fn _sandbox, _command, _opts -> {:error, :not_connected} end)
    args = &%{"account_handle" => account.name, "sandbox_id" => &1.id}

    assert {:ok, _simulators} = SandboxTools.execute(:simulators, conn, %{"account_handle" => account.name})
    assert {:error, "code: " <> _ = on_host} = SandboxTools.execute(:device_ui, conn, args.(host))
    refute on_host =~ "not enabled"
    assert {:error, "Agent sandboxes are not enabled" <> _} = SandboxTools.execute(:device_ui, conn, args.(sandbox))
    assert {:error, "Agent sandboxes are not enabled" <> _} = SandboxTools.execute(:exec, conn, args.(host))
  end

  # Simulators bill per simulator, not their Mac, so a command there would
  # be a whole Mac at a simulator's price.
  test "a simulator's Mac refuses commands, ports, its view, snapshots and devices of its own, and still runs the device tools",
       %{account: account} do
    conn = %Plug.Conn{assigns: %{current_user: AccountsFixtures.user_fixture()}}
    stub(Tuist.Authorization, :authorize, fn _action, %User{}, _account -> :ok end)
    stub(FeatureFlags, :sandboxes_enabled?, fn _account -> true end)
    host = sandbox_fixture(account: account, platform: :darwin, state: :running, simulator_host: true)
    args = %{"account_handle" => account.name, "sandbox_id" => host.id}
    reject(&Nodes.call/4)

    for {action, extra} <- [
          start_command: %{"command" => "uname"},
          run_command: %{"command" => "uname"},
          list_commands: %{},
          expose_port: %{"port" => 3400},
          list_ports: %{},
          open_sandbox_view: %{},
          create_snapshot: %{},
          create_device: %{"device" => "iPhone 18 Pro", "session" => "free"},
          boot_device: %{"device" => "iPhone Air"},
          delete_device: %{"device" => "7D2C1E40-5A3B-4C6D-8E9F-0A1B2C3D4E5F"}
        ] do
      assert {:error, "code: forbidden\n" <> message} = SandboxTools.execute(action, conn, Map.merge(args, extra)),
             "#{action}"

      assert message =~ "hosts cloud simulators"
    end

    expect(Sandboxes, :exec, fn %Sandbox{id: id}, _command, _opts when id == host.id -> {:error, :not_connected} end)
    assert {:error, "code: " <> refusal} = SandboxTools.execute(:device_ui, conn, args)
    refute refusal =~ "hosts cloud simulators"
  end

  describe "simulator tools" do
    setup %{account: account} do
      user = AccountsFixtures.user_fixture()
      stub(Tuist.Authorization, :authorize, fn _action, %User{}, _account -> :ok end)
      sandbox = sandbox_fixture(account: account, platform: :darwin, template: "macos")

      %{
        conn: %Plug.Conn{assigns: %{current_user: user}},
        user: user,
        args: %{"account_handle" => account.name, "sandbox_id" => sandbox.id},
        sandbox_id: sandbox.id
      }
    end

    test "a screenshot comes back as an image with its size", %{conn: conn, args: args, sandbox_id: id} do
      jpeg = Base.encode64(<<0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3>>)

      expect(Sandboxes, :exec, fn %Sandbox{id: ^id}, ["/bin/bash", "-c", script], opts ->
        assert script == Devices.screenshot_script()
        assert opts[:env] == %{"TUIST_TARGET" => "device", "TUIST_DEVICE" => "iPhone 18 Pro"}

        {:ok,
         %{
           exit_code: 0,
           stdout: "1206 2622\n" <> String.slice(jpeg, 0, 4) <> "\n" <> String.slice(jpeg, 4..-1//1),
           stderr: ""
         }}
      end)

      assert %{
               "content" => [%{"type" => "image", "mimeType" => "image/jpeg", "data" => ^jpeg}, %{"type" => "text"}],
               "structuredContent" => %{
                 "target" => "device",
                 "device" => "iPhone 18 Pro",
                 "width" => 1206,
                 "height" => 2622,
                 "mime_type" => "image/jpeg"
               }
             } = GetSandboxScreenshot.call(conn, Map.put(args, "device", "iPhone 18 Pro"))
    end

    test "failures the agent can act on have their own codes", %{conn: conn, args: args} do
      stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
        exit_code = if opts[:env]["TUIST_TARGET"] == "screen", do: 3, else: 4
        {:ok, %{exit_code: exit_code, stdout: "", stderr: ""}}
      end)

      assert %{"isError" => true, "content" => [%{"text" => "code: device_not_booted\nNo device is booted" <> _}]} =
               GetSandboxScreenshot.call(conn, args)

      assert %{"isError" => true, "content" => [%{"text" => "code: devices_unsupported\n" <> _}]} =
               GetSandboxScreenshot.call(conn, Map.put(args, "target", "screen"))

      stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 5, stdout: "", stderr: ""}} end)

      assert %{"isError" => true, "content" => [%{"text" => "code: device_not_found\n" <> text}]} =
               BootSandboxDevice.call(conn, Map.put(args, "device", "iPhone 1"))

      assert text =~ "iPhone 1"
    end

    test "input reaches the fixed script only through its environment", %{conn: conn, args: args, sandbox_id: id} do
      udid = "563C8786-FC3A-4E75-85F0-523B7874D00E"
      text = "x\"; rm -rf ~; echo \""

      expect(Sandboxes, :exec, 3, fn %Sandbox{id: ^id}, ["/bin/bash", "-c", script], opts ->
        assert script == Devices.batch_script()
        refute script =~ "rm -rf"
        %{"ops" => ops} = JSON.decode!(opts[:env]["TUIST_OPS"])
        send(self(), {:batch, opts[:env]["TUIST_DEVICE"], ops})
        results = Enum.map(ops, fn _op -> %{"ok" => true} end)
        {:ok, %{exit_code: 0, stdout: JSON.encode!(%{device: udid, results: results, failed: nil}), stderr: ""}}
      end)

      assert %{"structuredContent" => %{"input" => "type", "device" => ^udid}} =
               SendSandboxDeviceInput.call(conn, Map.merge(args, %{"input" => "type", "text" => text}))

      assert_received {:batch, "booted", [%{"op" => "type", "text" => ^text}]}

      SendSandboxDeviceInput.call(
        conn,
        Map.merge(args, %{
          "input" => "swipe",
          "x" => 200,
          "y" => 600.5,
          "end_x" => 200,
          "end_y" => 0,
          "device" => "iPhone 17 Pro"
        })
      )

      assert_received {:batch, "iPhone 17 Pro",
                       [%{"op" => "swipe", "x" => 200, "y" => 600.5, "end_x" => 200, "end_y" => 0}]}

      # An element wins over coordinates, and waits 5 seconds unless told otherwise.
      SendSandboxDeviceInput.call(conn, Map.merge(args, %{"input" => "tap", "label" => "General", "x" => 1, "y" => 2}))
      assert_received {:batch, _device, [%{"op" => "tap", "label" => "General", "wait_ms" => 5000} = op]}
      refute Map.has_key?(op, "x")
    end

    test "then_describe answers the settled screen with ready inputs", %{conn: conn, args: args} do
      field = fn label, value ->
        %{"type" => "TextField", "AXLabel" => label, "AXValue" => value, "enabled" => true, "frame" => frame(20, 200)}
      end

      before_tree = [%{"type" => "Application", "AXLabel" => "App", "frame" => frame(0, 0, 402, 874), "children" => []}]

      after_tree = [
        %{
          "type" => "Application",
          "AXLabel" => "App",
          "frame" => frame(0, 0, 402, 874),
          "children" => [
            %{"type" => "StaticText", "AXLabel" => "Sign in", "frame" => frame(20, 80)},
            field.("Email", nil),
            %{
              "type" => "Button",
              "AXLabel" => "Continue",
              "AXUniqueId" => "continue",
              "enabled" => false,
              "frame" => frame(20, 400),
              "children" => [%{"type" => "StaticText", "AXLabel" => "Continue", "frame" => frame(20, 400)}]
            }
          ]
        }
      ]

      expect(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
        assert [
                 %{"op" => "describeUI"},
                 %{"op" => "tap", "id" => "sign-in"},
                 %{"op" => "settle"},
                 %{"op" => "describeUI"}
               ] =
                 JSON.decode!(opts[:env]["TUIST_OPS"])["ops"]

        results = [
          %{"ok" => true, "tree" => before_tree},
          %{"ok" => true, "element" => %{"type" => "Button", "id" => "sign-in"}},
          %{"ok" => true, "settled" => true, "waited_ms" => 640},
          %{"ok" => true, "tree" => after_tree}
        ]

        {:ok, %{exit_code: 0, stdout: JSON.encode!(%{device: "UDID", results: results, failed: nil}), stderr: ""}}
      end)

      assert %{
               "structuredContent" => %{
                 "element" => %{"id" => "sign-in"},
                 "screen" => %{
                   "changed" => true,
                   "settled" => true,
                   "settle_ms" => 640,
                   "affordances" => [%{"type" => "TextField", "input" => %{"input" => "fill", "label" => "Email"}}],
                   "disabled" => [%{"type" => "Button", "id" => "continue"}],
                   "text" => ["Sign in"]
                 }
               }
             } =
               SendSandboxDeviceInput.call(
                 conn,
                 Map.merge(args, %{"input" => "tap", "id" => "sign-in", "then_describe" => true})
               )
    end

    test "an ambiguous label sends nothing and names every match", %{conn: conn, args: args} do
      matches = [
        %{"type" => "Button", "label" => "Next", "id" => "next-top", "frame" => frame(0, 100, 100, 40)},
        %{"type" => "Button", "label" => "Next", "frame" => frame(0, 700, 100, 40)}
      ]

      stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts ->
        result = %{"ok" => false, "error" => "element_ambiguous", "message" => "2 elements match.", "matches" => matches}
        {:ok, %{exit_code: 0, stdout: JSON.encode!(%{device: "UDID", results: [result], failed: 0}), stderr: ""}}
      end)

      assert %{"isError" => true, "content" => [%{"text" => "code: element_ambiguous\n" <> text}]} =
               SendSandboxDeviceInput.call(conn, Map.merge(args, %{"input" => "tap", "label" => "Next"}))

      assert text =~ ~s|a Button "Next" (id "next-top") at (50, 120)|
      assert text =~ ~s|a Button "Next" at (50, 720)|
    end

    test "an incomplete input fails before anything runs in the sandbox", %{conn: conn, args: args} do
      reject(Sandboxes, :exec, 3)

      for input <- [
            %{"input" => "tap", "x" => 10},
            %{"input" => "swipe", "x" => 1, "y" => 1, "end_x" => 1},
            %{"input" => "type"}
          ] do
        assert %{"isError" => true, "content" => [%{"text" => "code: invalid_input\n" <> _}]} =
                 SendSandboxDeviceInput.call(conn, Map.merge(args, input))
      end
    end

    test "a missing element and an image without AXe have their own codes", %{conn: conn, args: args} do
      stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
        if opts[:env]["TUIST_OPS"] do
          result = %{"ok" => false, "error" => "element_not_found", "message" => "No element on screen has it."}
          {:ok, %{exit_code: 0, stdout: JSON.encode!(%{device: "U", results: [result], failed: 0}), stderr: ""}}
        else
          {:ok, %{exit_code: 7, stdout: "", stderr: ""}}
        end
      end)

      assert %{"isError" => true, "content" => [%{"text" => "code: element_not_found\n" <> _}]} =
               SendSandboxDeviceInput.call(conn, Map.merge(args, %{"input" => "tap", "label" => "Nope"}))

      assert %{"isError" => true, "content" => [%{"text" => "code: input_unavailable\n" <> _}]} =
               GetSandboxDeviceUI.call(conn, args)
    end

    test "the accessibility tree comes back with the device it was read from", %{conn: conn, args: args} do
      udid = "14E64967-F42A-4222-BF04-BD8EBDD5B1FC"

      tree = [
        %{
          "AXLabel" => "Settings",
          "frame" => %{"x" => 0, "y" => 0, "width" => 402, "height" => 874},
          "children" => [%{"AXLabel" => "General", "AXUniqueId" => "com.apple.settings.general", "children" => []}]
        }
      ]

      expect(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
        assert opts[:env] == %{"TUIST_DEVICE" => "booted"}
        {:ok, %{exit_code: 0, stdout: udid <> "\n" <> JSON.encode!(tree), stderr: ""}}
      end)

      assert %{"structuredContent" => %{"device" => ^udid, "elements" => [%{"AXLabel" => "Settings", "children" => [_]}]}} =
               GetSandboxDeviceUI.call(conn, args)
    end

    test "the log names the kind of input, never its text", %{conn: conn, args: args} do
      Logger.put_module_level(Sandboxes, :info)

      stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts ->
        {:ok, %{exit_code: 0, stdout: JSON.encode!(%{device: "U", results: [%{"ok" => true}], failed: nil}), stderr: ""}}
      end)

      log =
        capture_log([level: :info], fn ->
          SendSandboxDeviceInput.call(conn, Map.merge(args, %{"input" => "type", "text" => "hunter2-password"}))
        end)

      assert log =~ "mcp device_input type"
      refute log =~ "hunter2-password"
    end

    test "a session's devices are created, driven and deleted in its own set", %{conn: conn, args: args} do
      udid = "7D2C1E40-5A3B-4C6D-8E9F-0A1B2C3D4E5F"
      args = Map.put(args, "session", "T-0192abc")

      devices = %{
        "devices" => %{
          "com.apple.CoreSimulator.SimRuntime.iOS-27-2" => [
            %{"name" => "iPhone 18 Pro", "udid" => udid, "state" => "Booted", "isAvailable" => true}
          ]
        }
      }

      expect(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
        assert opts[:env] == %{"TUIST_DEVICE" => "iPhone 18 Pro", "TUIST_SESSION" => "T-0192abc"}
        {:ok, %{exit_code: 0, stdout: udid <> "\n0\n" <> JSON.encode!(devices), stderr: ""}}
      end)

      assert %{"structuredContent" => %{"id" => ^udid, "name" => "iPhone 18 Pro", "state" => "Booted"}} =
               CreateSandboxDevice.call(conn, Map.put(args, "device", "iPhone 18 Pro"))

      # Every device tool carries the session to its script.
      expect(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
        assert opts[:env]["TUIST_SESSION"] == "T-0192abc"
        {:ok, %{exit_code: 0, stdout: udid, stderr: ""}}
      end)

      SendSandboxDeviceInput.call(conn, Map.merge(args, %{"input" => "key", "key" => 40}))

      expect(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "", stderr: ""}} end)

      assert %{"structuredContent" => %{"id" => ^udid, "deleted" => true}} =
               DeleteSandboxDevice.call(conn, Map.put(args, "device", udid))

      # A device the image brought is not deleted.
      expect(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 9, stdout: "", stderr: ""}} end)

      assert %{"isError" => true, "content" => [%{"text" => "code: device_not_deletable\n" <> _}]} =
               DeleteSandboxDevice.call(conn, Map.delete(Map.put(args, "device", udid), "session"))
    end

    test "device tools on a cloud simulator's session land on its timeline as MCP, without text or URL paths",
         %{conn: conn, user: user, account: account, args: args, sandbox_id: sandbox_id} do
      udid = "7D2C1E40-5A3B-4C6D-8E9F-0A1B2C3D4E5F"

      simulator =
        Repo.insert!(%Simulator{
          account_id: account.id,
          sandbox_id: sandbox_id,
          device_type: "iPhone 18 Pro",
          device_id: udid,
          state: :ready,
          last_active_at: DateTime.utc_now(:second)
        })

      stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: udid, stderr: ""}} end)
      on_simulator = Map.merge(args, %{"session" => simulator.id, "device" => udid})

      SendSandboxDeviceInput.call(
        conn,
        Map.merge(on_simulator, %{"input" => "fill", "label" => "Email", "text" => "me@example.com"})
      )

      OpenSandboxURL.call(conn, Map.put(on_simulator, "url", "myapp://reset/password?token=s3cret"))
      # Another session on the same Mac is not the simulator.
      SendSandboxDeviceInput.call(conn, Map.merge(args, %{"session" => "T-0192abc", "input" => "key", "key" => 40}))

      assert [opened, fill] = Simulators.activity(simulator)
      assert {opened.action, opened.source, opened.details} == {"opened_url", :mcp, %{"url" => "myapp://reset"}}
      assert {fill.action, fill.source, fill.details} == {"fill", :mcp, %{"label" => "Email"}}
      assert {fill.user_id, fill.actor.kind} == {user.id, :user}
    end

    test "a device tool still naming the Mac a simulator had before its pause drives it on the Mac it was restored on",
         %{conn: conn, account: account, args: args, sandbox_id: sandbox_id} do
      udid = "7D2C1E40-5A3B-4C6D-8E9F-0A1B2C3D4E5F"

      simulator =
        Repo.insert!(%Simulator{
          account_id: account.id,
          device_type: "iPhone 18 Pro",
          device_id: udid,
          state: :paused,
          last_active_at: DateTime.utc_now(:second)
        })

      before_pause = Map.merge(args, %{"sandbox_id" => Ecto.UUID.generate(), "session" => simulator.id, "device" => udid})

      expect(Simulators, :wake, fn %{id: id} ->
        assert id == simulator.id
        {:error, :simulator_resuming}
      end)

      assert %{"isError" => true, "content" => [%{"text" => "code: simulator_resuming\n" <> hint}]} =
               GetSandboxDeviceUI.call(conn, before_pause)

      assert hint =~ "about 2 minutes"

      expect(Simulators, :wake, fn found -> {:ok, %{found | state: :ready, sandbox_id: sandbox_id}} end)

      expect(Sandboxes, :exec, fn %{id: id}, _cmd, _opts ->
        assert id == sandbox_id
        {:ok, %{exit_code: 0, stdout: udid <> "\n[]", stderr: ""}}
      end)

      assert %{"structuredContent" => %{"device" => ^udid}} = GetSandboxDeviceUI.call(conn, before_pause)
    end

    test "a session that could name a path is refused before anything runs", %{conn: conn, args: args} do
      reject(Sandboxes, :exec, 3)

      for session <- ["..", "../runner", "a/b", ".hidden", "x y", String.duplicate("a", 65)] do
        assert %{"isError" => true} = ListSandboxDevices.call(conn, Map.put(args, "session", session))
      end
    end

    test "a Linux sandbox answers devices_unsupported without running anything", %{conn: conn, account: account} do
      linux = sandbox_fixture(account: account, platform: :linux)
      reject(Sandboxes, :exec, 3)

      assert %{"isError" => true, "content" => [%{"text" => "code: devices_unsupported\n" <> _}]} =
               ListSandboxDevices.call(conn, %{"account_handle" => account.name, "sandbox_id" => linux.id})
    end

    test "a Linux sandbox on a Mac lists its Cuttlefish emulator", %{conn: conn, account: account} do
      linux = sandbox_fixture(account: account, platform: :darwin, template: "linux-arm64")
      list = JSON.encode!(%{devices: %{"Android-17" => [%{udid: "127.0.0.1:6520", name: "phone", state: "Booted"}]}})

      expect(Sandboxes, :exec, fn _sandbox, ["/bin/bash", "-c", script], _opts ->
        assert script =~ "/opt/cuttlefish"
        {:ok, %{exit_code: 0, stdout: list, stderr: ""}}
      end)

      args = %{"account_handle" => account.name, "sandbox_id" => linux.id}

      assert %{"structuredContent" => %{"devices" => [%{"id" => "127.0.0.1:6520", "platform" => "android"}]}} =
               ListSandboxDevices.call(conn, args)

      expect(Sandboxes, :exec, fn _sandbox, ["/bin/bash", "-c", _script], opts ->
        assert opts[:env]["TUIST_DEVICE"] == "127.0.0.1:6520"
        {:ok, %{exit_code: 0, stdout: "", stderr: ""}}
      end)

      assert %{"structuredContent" => %{"id" => "127.0.0.1:6520", "deleted" => true}} =
               DeleteSandboxDevice.call(conn, Map.put(args, "device", "127.0.0.1:6520"))
    end

    test "only admins reach the devices of a sandbox that serves an integration", %{conn: conn, account: account} do
      stub(Tuist.Authorization, :authorize, fn
        :account_sandbox_guests_access, _subject, _account -> {:error, :forbidden}
        _action, _subject, _account -> :ok
      end)

      orb = sandbox_fixture(account: account, platform: :darwin, template: "macos", amp_orb_id: "orb-1")
      reject(Sandboxes, :exec, 3)

      assert %{"isError" => true, "content" => [%{"text" => "code: forbidden\n" <> _}]} =
               GetSandboxScreenshot.call(conn, %{"account_handle" => account.name, "sandbox_id" => orb.id})
    end

    test "the log names who launched, opened or captured what kind of thing in which sandbox, and nothing else", %{
      conn: conn,
      user: user,
      account: account,
      args: args,
      sandbox_id: id
    } do
      Logger.put_module_level(Sandboxes, :info)
      stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "dev.tuist.App", stderr: ""}} end)
      app_path = "/Users/runner/secret-checkout/App.app"
      url = "myapp://callback?token=url-secret-1"

      log =
        capture_log([level: :info], fn ->
          LaunchSandboxApp.call(conn, Map.merge(args, %{"app_path" => app_path, "app_id" => "dev.tuist.Private"}))
          OpenSandboxURL.call(conn, Map.put(args, "url", url))
          GetSandboxScreenshot.call(conn, Map.put(args, "target", "screen"))
        end)

      for kind <- ["mcp launch_app", "mcp open_url", "mcp screenshot of the screen"] do
        assert log =~ "sandboxes: #{kind} in #{id} of account #{account.id} by user #{user.id}"
      end

      refute log =~ "secret-checkout"
      refute log =~ "dev.tuist.Private"
      refute log =~ "url-secret-1"
      refute log =~ "myapp://"
    end

    test "the log names the OAuth client and issuer of the token, never the token", %{account: account, args: args} do
      Logger.put_module_level(Sandboxes, :info)
      issuer = AccountsFixtures.user_fixture()
      client_id = Ecto.UUID.generate()
      {:ok, bearer, _claims} = Tuist.Guardian.encode_and_sign(issuer, %{"client_id" => client_id})

      subject = %AuthenticatedAccount{
        account: account,
        scopes: ["mcp"],
        all_projects: true,
        issued_by: issuer
      }

      conn = %Plug.Conn{
        assigns: %{current_subject: subject},
        req_headers: [{"authorization", "Bearer " <> bearer}]
      }

      stub(Tuist.Authorization, :authorize, fn _action, %AuthenticatedAccount{}, _account -> :ok end)
      stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "", stderr: ""}} end)

      log = capture_log([level: :info], fn -> OpenSandboxURL.call(conn, Map.put(args, "url", "https://tuist.dev")) end)

      assert log =~
               "sandboxes: mcp open_url in #{args["sandbox_id"]} of account #{account.id} by account token (exchanged) of account #{account.id} issued by user #{issuer.id} through OAuth client #{client_id}"

      refute log =~ bearer
    end

    test "lists the devices simctl reports and launches a built app", %{conn: conn, args: args} do
      devices = %{
        "devices" => %{
          "com.apple.CoreSimulator.SimRuntime.iOS-27-2" => [
            %{"name" => "iPhone 18 Pro", "udid" => "B0A2F104", "state" => "Booted", "isAvailable" => true}
          ]
        }
      }

      expect(Sandboxes, :exec, fn _sandbox, _cmd, _opts ->
        {:ok, %{exit_code: 0, stdout: JSON.encode!(devices), stderr: ""}}
      end)

      assert %{
               "structuredContent" => %{
                 "devices" => [
                   %{
                     "id" => "B0A2F104",
                     "name" => "iPhone 18 Pro",
                     "platform" => "ios",
                     "runtime" => "iOS 27.2",
                     "state" => "Booted"
                   }
                 ]
               }
             } = ListSandboxDevices.call(conn, args)

      # The path reaches the fixed script only as an environment variable.
      app_path = "build/dd/Build/Products/Debug-iphonesimulator/App.app; rm -rf ~"

      expect(Sandboxes, :exec, fn _sandbox, ["/bin/bash", "-c", script], opts ->
        refute script =~ "rm -rf"
        assert opts[:env] == %{"TUIST_DEVICE" => "booted", "TUIST_APP_ID" => "", "TUIST_APP_PATH" => app_path}
        {:ok, %{exit_code: 0, stdout: "dev.tuist.App", stderr: ""}}
      end)

      assert %{"structuredContent" => %{"app_id" => "dev.tuist.App", "device" => "booted"}} =
               LaunchSandboxApp.call(conn, Map.put(args, "app_path", app_path))
    end
  end

  test "a member reaches inside a sandbox only with cache access that covers its grant, as through the API" do
    organization = AccountsFixtures.organization_fixture()
    # Members may only read this account's cache.
    {:ok, account} = Tuist.Accounts.update_account(organization.account, %{cache_write_policy: :tokens_only})
    member = AccountsFixtures.user_fixture()
    Tuist.Accounts.add_user_to_organization(member, organization, role: :user)

    # A repository Mac: its boot signs a CI session in, on every project.
    mac =
      [account: account, platform: :darwin, template: "macos"]
      |> sandbox_fixture()
      |> Ecto.Changeset.change(guest_grant: %{"all_projects" => true, "scopes" => ["ci"]})
      |> Repo.update!()

    # How an OAuth client's call arrives: an `mcp` token and the user who granted it.
    conn = %Plug.Conn{
      assigns: %{
        current_subject: %AuthenticatedAccount{account: account, scopes: ["mcp"], all_projects: true},
        current_user: member
      }
    }

    args = %{"account_handle" => account.name, "sandbox_id" => mac.id}
    reject(Commands, :start, 2)
    reject(Commands, :read, 3)

    for {tool, extra} <- [
          {StartSandboxCommand, %{"command" => "cat ~/.config/tuist/credentials"}},
          {RunSandboxCommand, %{"command" => "cat ~/.config/tuist/credentials"}},
          {ReadSandboxCommand, %{"command_id" => Ecto.UUID.generate()}}
        ] do
      assert %{"isError" => true, "content" => [%{"text" => "code: forbidden\n" <> _}]} =
               tool.call(conn, Map.merge(args, extra))
    end

    # A saved copy of such a Mac's disks holds what the Mac did.
    snapshot =
      disk_snapshot_fixture(
        account: account,
        node_name: "node-a",
        expires_at: DateTime.add(DateTime.utc_now(), 3600),
        guest_grant: %{"all_projects" => true, "scopes" => ["ci"]}
      )

    reject(Nodes, :call, 4)

    assert %{"isError" => true, "content" => [%{"text" => "code: forbidden\n" <> _}]} =
             CreateSandbox.call(conn, %{"account_handle" => account.name, "snapshot_id" => snapshot.id})
  end

  test "a sandbox created through MCP without a repository holds no cache access, though its user writes the cache" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    account = user.account

    stub(Capacity, :place, fn sandbox ->
      sandbox |> Ecto.Changeset.change(node_name: "node-a") |> Repo.update!()
      {:ok, "node-a"}
    end)

    stub(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

    conn = %Plug.Conn{
      assigns: %{
        current_subject: %AuthenticatedAccount{account: account, scopes: ["mcp"], all_projects: true, issued_by: user},
        current_user: user
      }
    }

    assert %{"structuredContent" => %{"id" => id}} = CreateSandbox.call(conn, %{"account_handle" => account.name})
    # So every member reaches it, whatever cache access they hold.
    assert %{"scopes" => []} = Sandboxes.get_sandbox_by_id(id).guest_grant
  end

  test "a Mac's live view, ports and devices reach only members whose cache access covers its grant" do
    stub(Tuist.Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    # simstream already serves, so opening the view runs one status check.
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
    admin = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
    account = organization.account
    member = AccountsFixtures.user_fixture()
    :ok = Tuist.Accounts.add_user_to_organization(member, organization, role: :user)

    # A repository Mac: its boot signs a CI session in, on every project.
    mac =
      [account: account, platform: :darwin, template: "macos"]
      |> sandbox_fixture()
      |> Ecto.Changeset.change(guest_grant: %{"all_projects" => true, "scopes" => ["ci"]})
      |> Repo.update!()

    args = %{"account_handle" => account.name, "sandbox_id" => mac.id}
    # How an OAuth client's call arrives: an `mcp` token and the user who granted it.
    mcp_conn = fn user ->
      %Plug.Conn{
        assigns: %{
          current_subject: %AuthenticatedAccount{account: account, scopes: ["mcp"], all_projects: true, issued_by: user},
          current_user: user
        }
      }
    end

    # Members write the cache by default, so they reach the Mac.
    assert %{"structuredContent" => view} = OpenSandboxView.call(mcp_conn.(member), args)

    assert %{"structuredContent" => %{"id" => app_id, "access_token" => app_token}} =
             ExposeSandboxPort.call(mcp_conn.(member), Map.put(args, "port", 3000))

    view_port = Enum.find(Ports.list(mac), &(&1.port == 3290))
    # A token MCP issued before it named the plain user.
    issued_before = Ports.access_token(view_port, {:mcp_user, member})

    for {id, token} <- [{view_port.id, view["access_token"]}, {view_port.id, issued_before}, {app_id, app_token}],
        do: assert({:ok, _} = Ports.validate_access(id, token))

    # Once only tokens write the cache, the CI session exceeds the member's own access.
    {:ok, _account} = Tuist.Accounts.update_account(account, %{cache_write_policy: :tokens_only})

    for {tool, extra} <- [
          {OpenSandboxView, %{}},
          {ExposeSandboxPort, %{"port" => 8080, "visibility" => "public"}},
          {ListSandboxPorts, %{}},
          {UnexposeSandboxPort, %{"port" => 3000}},
          # A simulator opens the Mac's files by URL, and a screenshot shows them.
          {OpenSandboxURL, %{"url" => "file:///Users/runner/.config/tuist/credentials/tuist.dev.json"}},
          {GetSandboxScreenshot, %{}},
          {ListSandboxDevices, %{}}
        ] do
      assert %{"isError" => true, "content" => [%{"text" => "code: forbidden\n" <> text}]} =
               tool.call(mcp_conn.(member), Map.merge(args, extra))

      assert text =~ "cache access this credential lacks"
    end

    assert mac |> Ports.list() |> Enum.map(& &1.port) == [3000, 3290]

    for {id, token} <- [{view_port.id, view["access_token"]}, {view_port.id, issued_before}, {app_id, app_token}],
        do: assert({:error, :unauthorized} = Ports.validate_access(id, token))

    # Administrators keep working.
    assert %{"structuredContent" => %{"access_token" => token}} = OpenSandboxView.call(mcp_conn.(admin), args)
    assert {:ok, _} = Ports.validate_access(view_port.id, token)
  end

  test "a simulator's live view is logged like its other tools, on its Mac" do
    stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
    stub(Tuist.Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    account = AccountsFixtures.organization_fixture(preload: [:account]).account
    host = sandbox_fixture(account: account, platform: :darwin, template: "macos", simulator_host: true)

    simulator =
      Repo.insert!(%Simulator{
        account_id: account.id,
        sandbox_id: host.id,
        platform: :ios,
        device_type: "iPhone 18 Pro",
        device_id: "563C8786-FC3A-4E75-85F0-523B7874D00E",
        state: :ready,
        last_active_at: DateTime.utc_now(:second)
      })

    # An account token that uses sandboxes and holds no cache access.
    token_conn = %Plug.Conn{
      assigns: %{
        current_subject: %AuthenticatedAccount{account: account, scopes: ["account:sandboxes:write"], all_projects: true}
      }
    }

    args = %{"account_handle" => account.name, "simulator_id" => simulator.id}
    test_pid = self()

    # The view already serves, so opening it only checks the daemon.
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts ->
      send(test_pid, :guest_reached)
      {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}}
    end)

    Logger.put_module_level(Sandboxes, :info)

    # Every member reaches a simulator's Mac, but each reach is logged, the view included.
    for {tool, kind} <- [{ListSimulatorCrashes, "mcp simulator_crashes"}, {OpenSimulatorView, "mcp open_simulator_view"}] do
      {result, log} = with_log([level: :info], fn -> tool.call(token_conn, args) end)
      refute result["isError"]
      assert_received :guest_reached
      assert log =~ "sandboxes: #{kind} in #{host.id} of account #{account.id} by "
    end
  end

  test "with creator-only access, the command and device tools reach inside only the creator's sandbox" do
    admin = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
    account = organization.account |> Ecto.Changeset.change(sandbox_creator_only_access: true) |> Repo.update!()
    creator = AccountsFixtures.user_fixture()
    :ok = Tuist.Accounts.add_user_to_organization(creator, organization, role: :user)

    mac =
      sandbox_fixture(account: account, platform: :darwin, template: "macos", created_by_user_id: creator.id)

    args = %{"account_handle" => account.name, "sandbox_id" => mac.id}
    # How an OAuth client's call arrives: an `mcp` token and the user who granted it.
    mcp_conn = fn user ->
      %Plug.Conn{
        assigns: %{
          current_subject: %AuthenticatedAccount{account: account, scopes: ["mcp"], all_projects: true, issued_by: user},
          current_user: user
        }
      }
    end

    test_pid = self()

    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts ->
      send(test_pid, :guest_reached)
      {:ok, %{exit_code: 0, stdout: "", stderr: ""}}
    end)

    reject(Commands, :start, 2)

    for {tool, extra} <- [
          {ListSandboxDevices, %{}},
          {GetSandboxScreenshot, %{}},
          {StartSandboxCommand, %{"command" => "env"}},
          {UpdateSandboxEgress, %{"egress" => nil}},
          {GetSandboxEgressLog, %{}}
        ] do
      assert %{"isError" => true, "content" => [%{"text" => "code: forbidden\n" <> text}]} =
               tool.call(mcp_conn.(admin), Map.merge(args, extra))

      assert text =~ "limits sandboxes to their creator"
    end

    refute_received :guest_reached

    refute match?(
             %{"content" => [%{"text" => "code: forbidden" <> _}]},
             ListSandboxDevices.call(mcp_conn.(creator), args)
           )

    assert_received :guest_reached
  end

  describe "command tools" do
    setup %{account: account} do
      user = AccountsFixtures.user_fixture()
      stub(Tuist.Authorization, :authorize, fn _action, %User{}, _account -> :ok end)
      sandbox = sandbox_fixture(account: account, platform: :darwin, template: "macos")

      %{
        conn: %Plug.Conn{assigns: %{current_user: user}},
        user: user,
        args: %{"account_handle" => account.name, "sandbox_id" => sandbox.id},
        sandbox: sandbox
      }
    end

    test "a start runs the caller's command detached, credentialed as them, and logs it without the command", %{
      conn: conn,
      user: user,
      account: account,
      args: args,
      sandbox: %Sandbox{id: id}
    } do
      Logger.put_module_level(Sandboxes, :info)
      command_id = Ecto.UUID.generate()
      now = DateTime.utc_now(:second)

      expect(Commands, :start, fn %Sandbox{id: ^id}, params ->
        assert params == %{
                 command: "xcodebuild -secret-flag build",
                 cwd: "/Users/runner/work/tuist",
                 id: command_id,
                 timeout_ms: 5_400_000,
                 started_by: user
               }

        {:ok,
         %{
           id: command_id,
           command: params.command,
           cwd: params.cwd,
           stdin: false,
           status: "running",
           exit_code: nil,
           started_at: now,
           deadline_at: DateTime.add(now, 5400),
           finished_at: nil
         }}
      end)

      log =
        capture_log([level: :info], fn ->
          assert %{"structuredContent" => %{"id" => ^command_id, "status" => "running"}} =
                   StartSandboxCommand.call(
                     conn,
                     Map.merge(args, %{
                       "command" => "xcodebuild -secret-flag build",
                       "cwd" => "/Users/runner/work/tuist",
                       "command_id" => command_id,
                       "timeout_seconds" => 5400
                     })
                   )
        end)

      assert log =~ "sandboxes: mcp start_command in #{id} of account #{account.id} by user #{user.id}"
      refute log =~ "secret-flag"
    end

    test "reads continue from the offsets the previous read returned", %{
      conn: conn,
      account: account,
      args: args,
      sandbox: sandbox
    } do
      command =
        Repo.insert!(%SandboxCommand{
          id: Ecto.UUID.generate(),
          sandbox_id: sandbox.id,
          account_id: account.id,
          command: "make",
          deadline_at: DateTime.add(DateTime.utc_now(:second), 3600)
        })

      expect(Sandboxes, :exec, fn %Sandbox{}, ["/bin/bash", "-c", _script], opts ->
        assert opts[:env]["TUIST_STDOUT_OFFSET"] == "10"
        assert opts[:env]["TUIST_STDERR_OFFSET"] == "4"
        assert opts[:env]["TUIST_WAIT"] == "25"
        {:ok, %{exit_code: 0, stdout: "exited 0 15 4 - -\nhello", stderr: ""}}
      end)

      assert %{
               "structuredContent" => %{
                 "status" => "exited",
                 "exit_code" => 0,
                 "stdout" => "hello",
                 "stderr" => "",
                 "stdout_offset" => 15,
                 "stderr_offset" => 4,
                 "complete" => true
               }
             } =
               ReadSandboxCommand.call(
                 conn,
                 Map.merge(args, %{"command_id" => command.id, "stdout_offset" => 10, "stderr_offset" => 4})
               )

      assert %{"isError" => true, "content" => [%{"text" => "code: not_found\nCommand not found."}]} =
               CancelSandboxCommand.call(conn, Map.put(args, "command_id", Ecto.UUID.generate()))
    end

    test "a run that outlives its timeout is cancelled, then the tail of its output is read", %{
      conn: conn,
      args: args,
      sandbox: %Sandbox{id: id}
    } do
      test = self()
      command_id = Ecto.UUID.generate()
      size = 100 * 1024
      sizes = %{status: "running", stdout_size: size, stderr_size: 10}

      expect(Commands, :start, fn %Sandbox{id: ^id}, params ->
        # The command's own deadline is only a backstop behind the cancel.
        assert params.timeout_ms == 35_000
        refute Map.has_key?(params, :id)
        {:ok, %{id: command_id}}
      end)

      expect(Commands, :read, 3, fn %Sandbox{id: ^id}, ^command_id, opts ->
        cond do
          opts[:wait_seconds] == 5 ->
            send(test, :wait)
            {:ok, sizes}

          opts[:wait_seconds] == 0 ->
            send(test, :sizes)
            {:ok, %{sizes | status: "cancelled"}}

          true ->
            send(test, :tail)
            # The tail: the last 64 KiB of stdout, all of the short stderr.
            assert opts[:stdout_offset] == size - 64 * 1024
            assert opts[:stderr_offset] == 0
            # The cut landed inside a character; a real one later stays.
            {:ok, %{status: "cancelled", exit_code: nil, stdout: "\uFFFD\uFFFDtail \uFFFD", stderr: "warning"}}
        end
      end)

      expect(Commands, :cancel, fn %Sandbox{id: ^id}, ^command_id ->
        send(test, :cancel)
        {:ok, %{}}
      end)

      assert %{
               "structuredContent" => %{
                 "id" => ^command_id,
                 "status" => "cancelled",
                 "exit_code" => nil,
                 "stdout" => "tail \uFFFD",
                 "stderr" => "warning",
                 "stdout_truncated" => true,
                 "stderr_truncated" => false,
                 "timed_out" => true
               }
             } = RunSandboxCommand.call(conn, Map.merge(args, %{"command" => "sleep 600", "timeout_seconds" => 5}))

      calls = for _ <- 1..4, do: receive(do: (call -> call), after: (0 -> nil))
      assert calls == [:wait, :cancel, :sizes, :tail]
    end

    test "a run that ends while it is being cancelled did not time out", %{conn: conn, args: args} do
      command_id = Ecto.UUID.generate()
      stub(Commands, :start, fn _sandbox, _params -> {:ok, %{id: command_id}} end)
      stub(Commands, :cancel, fn _sandbox, _id -> {:ok, %{}} end)

      stub(Commands, :read, fn _sandbox, _id, opts ->
        status = if opts[:wait_seconds] == 5, do: "running", else: "exited"
        {:ok, %{status: status, exit_code: 0, stdout_size: 3, stderr_size: 0, stdout: "ok\n", stderr: ""}}
      end)

      assert %{"structuredContent" => %{"status" => "exited", "exit_code" => 0, "timed_out" => false}} =
               RunSandboxCommand.call(conn, Map.merge(args, %{"command" => "true", "timeout_seconds" => 5}))
    end

    test "a run that fails after its command started cancels the command", %{conn: conn, args: args} do
      command_id = Ecto.UUID.generate()
      stub(Commands, :start, fn _sandbox, _params -> {:ok, %{id: command_id}} end)
      stub(Commands, :read, fn _sandbox, _id, _opts -> {:error, :node_disconnected} end)
      expect(Commands, :cancel, fn _sandbox, ^command_id -> {:error, :node_disconnected} end)

      assert %{"isError" => true} = RunSandboxCommand.call(conn, Map.put(args, "command", "make"))
    end

    test "only admins run commands in a sandbox that serves an integration", %{conn: conn, account: account} do
      stub(Tuist.Authorization, :authorize, fn
        :account_sandbox_guests_access, _subject, _account -> {:error, :forbidden}
        _action, _subject, _account -> :ok
      end)

      orb = sandbox_fixture(account: account, platform: :darwin, template: "macos", amp_orb_id: "orb-2")
      reject(Commands, :start, 2)

      assert %{"isError" => true, "content" => [%{"text" => "code: forbidden\n" <> _}]} =
               StartSandboxCommand.call(conn, %{
                 "account_handle" => account.name,
                 "sandbox_id" => orb.id,
                 "command" => "cat ~/.claude/work-order"
               })
    end
  end

  defp frame(x, y, width \\ 200, height \\ 44), do: %{"x" => x, "y" => y, "width" => width, "height" => height}
end
