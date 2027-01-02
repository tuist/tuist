defmodule TuistWeb.API.SandboxesControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import Ecto.Query
  import ExUnit.CaptureLog
  import OpenApiSpex.TestAssertions, only: [assert_schema: 3]
  import TuistTestSupport.Fixtures.ProjectsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.ClickHouseRepo
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.MCP.Components.Tools.CreateSandbox
  alias Tuist.MCP.Components.Tools.SandboxTools
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.ClaudeCodeSnapshots
  alias Tuist.Sandboxes.CommandCredentials
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.Concurrency
  alias Tuist.Sandboxes.Devices
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.DiskSnapshots
  alias Tuist.Sandboxes.EgressChange
  alias Tuist.Sandboxes.EgressPolicies
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxCommand
  alias Tuist.Sandboxes.SandboxEvent
  alias Tuist.Sandboxes.Workers.ArchiveSandboxesWorker
  alias Tuist.Sandboxes.Workers.DeleteUploadWorker
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AppBuildsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.API.Spec
  alias TuistWeb.Authentication
  alias TuistWeb.BodyDiskLimiter
  alias TuistWeb.SandboxNodeWebSock

  setup %{conn: conn} do
    stub(Environment, :tuist_hosted?, fn -> true end)
    user = AccountsFixtures.user_fixture(preload: [:account])

    conn =
      conn
      |> Authentication.put_current_user(user)
      |> put_req_header("content-type", "application/json")

    %{conn: conn, user: user, account: user.account}
  end

  defp edit_user_role(account, edit) do
    {:ok, organization} = Tuist.Accounts.get_organization_by_id(account.organization_id)
    role = organization |> Tuist.Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
    attrs = %{permissions: edit.(role.permissions), agent_permissions: edit.(role.agent_permissions)}
    {:ok, _} = Tuist.Accounts.update_organization_role(role, attrs)
  end

  defp token_conn(account, scopes) do
    build_conn()
    |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: scopes})
    |> put_req_header("content-type", "application/json")
  end

  defp activation_events(sandbox_id) do
    SandboxEvent.Buffer.flush()

    ClickHouseRepo.all(
      from(e in SandboxEvent,
        where: e.sandbox_id == ^sandbox_id and e.event == "api_command_succeeded",
        select: {e.account_id, e.source}
      )
    )
  end

  test "snapshot history is paginated, excludes logs from lists and scopes detail to its account", %{
    conn: conn,
    account: account
  } do
    environment = agent_environment_fixture(account: account)
    {:ok, build} = DiskSnapshots.start_build(environment, "acme/app", "hash")
    Tuist.Sandboxes.RepositorySnapshotBuild.finish(build.id, "failed", stdout: "setup failed", logs_available: true)
    {:ok, _second} = DiskSnapshots.start_build(environment, "acme/web", "hash")

    response = conn |> get(~p"/api/accounts/#{account.name}/sandboxes/prebuilds?page_size=1") |> json_response(:ok)
    assert length(response["prebuilds"]) == 1
    assert response["pagination_metadata"]["total_count"] == 2
    refute Map.has_key?(hd(response["prebuilds"]), "stdout")
    detail = conn |> get(~p"/api/accounts/#{account.name}/sandboxes/prebuilds/#{build.id}") |> json_response(:ok)
    assert detail["state"] == "failed"
    assert detail["stdout"] == "setup failed"

    foreign_environment = agent_environment_fixture()
    {:ok, foreign} = DiskSnapshots.start_build(foreign_environment, "other/private", "hash")
    conn |> get(~p"/api/accounts/#{account.name}/sandboxes/prebuilds/#{foreign.id}") |> json_response(:not_found)
    conn |> get(~p"/api/accounts/#{account.name}/sandboxes/prebuilds?page_size=101") |> json_response(:bad_request)

    account
    |> token_conn([:sandboxes_write])
    |> get(~p"/api/accounts/#{account.name}/sandboxes/prebuilds")
    |> json_response(:forbidden)
  end

  test "a sandboxes token creates, lists and deletes cloud simulators", %{account: account} do
    udid = "563C8786-FC3A-4E75-85F0-523B7874D00E"

    devices = %{
      "devices" => %{
        "com.apple.CoreSimulator.SimRuntime.iOS-27-2" => [
          %{"name" => "iPhone 18 Pro", "udid" => udid, "state" => "Booted"}
        ]
      }
    }

    stub(Sandboxes, :create_sandbox, fn ^account, _attrs, opts -> simulator_host_fixture(account, opts) end)

    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts ->
      {:ok, %{exit_code: 0, stdout: udid <> "\n0\n" <> JSON.encode!(devices), stderr: ""}}
    end)

    stub(Sandboxes, :delete, fn sandbox -> Repo.delete(sandbox) end)
    ci = token_conn(account, ["account:sandboxes:write"])
    Logger.put_module_level(Sandboxes, :info)

    {response, log} =
      with_log([level: :info], fn ->
        ci
        |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators", %{device: "iPhone 18 Pro"})
        |> json_response(:created)
      end)

    assert %{"id" => id, "session" => id, "device_id" => ^udid, "state" => "ready", "sandbox_id" => sandbox_id} =
             response

    assert log =~
             "sandboxes: simulator #{id} (iPhone 18 Pro) created on #{sandbox_id} of account #{account.id} by account token (exchanged) of account #{account.id}"

    # Released CLIs reject keys they don't know, so a ready simulator keeps
    # the shape they were generated from.
    refute Map.has_key?(response, "error_code") or Map.has_key?(response, "error_message")

    failed =
      Repo.insert!(%Tuist.Sandboxes.Simulator{
        account_id: account.id,
        device_type: "iPhone 18 Pro",
        state: :failed,
        error_code: "fleet_busy",
        error_message: "No Mac had room.",
        last_active_at: DateTime.utc_now(:second)
      })

    failed_id = failed.id

    assert %{"simulators" => listed} =
             ci |> get(~p"/api/accounts/#{account.name}/sandboxes/simulators") |> json_response(:ok)

    assert [ready] = Enum.filter(listed, &(&1["id"] == id))
    refute Map.has_key?(ready, "error_code")

    assert [%{"state" => "failed", "error_code" => "fleet_busy", "error_message" => "No Mac had room."}] =
             Enum.filter(listed, &(&1["id"] == failed_id))

    Repo.delete!(failed)

    # The account shares its Macs, so a member whose cache access is wider
    # than this token's using the Mac first leaves it usable: the token gets
    # past the guest check to the install's own answer.
    Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox_id),
      set: [guest_grant: %{"scopes" => ["account:cache:read"], "all_projects" => true}]
    )

    assert %{"code" => "preview_not_found"} =
             ci
             |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/install", %{
               preview_id: Ecto.UUID.generate()
             })
             |> json_response(:not_found)

    log =
      capture_log([level: :info], fn ->
        assert ci |> delete(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}") |> response(:no_content)
      end)

    assert log =~ "sandboxes: simulator #{id} deleted of account #{account.id} by account token (exchanged)"
    refute Repo.get(Sandbox, sandbox_id)

    assert %{"code" => "not_found"} =
             ci |> delete(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}") |> json_response(:not_found)
  end

  test "a cloud simulator's timeline records who did what from where, never what they typed", %{
    conn: conn,
    user: user,
    account: account
  } do
    udid = "563C8786-FC3A-4E75-85F0-523B7874D00E"
    devices = %{"devices" => %{"iOS-27-2" => [%{"name" => "iPhone 18 Pro", "udid" => udid, "state" => "Booted"}]}}

    stub(Sandboxes, :create_sandbox, fn ^account, _attrs, opts -> simulator_host_fixture(account, opts) end)

    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      env = opts[:env]

      stdout =
        cond do
          env["TUIST_OPS"] -> JSON.encode!(%{device: udid, results: [%{"ok" => true}], failed: nil})
          env["TUIST_TARGET"] -> "390 844\n" <> Base.encode64("jpeg")
          env["TUIST_SINCE"] -> "0\n"
          env["TUIST_HELPER_PORT"] -> udid <> "\n0\n" <> JSON.encode!(devices)
          true -> udid <> "\n" <> JSON.encode!(devices)
        end

      {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}
    end)

    cli = put_req_header(conn, "x-tuist-cli-version", "4.200.0")

    %{"id" => id} =
      cli
      |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators", %{device: "iPhone 18 Pro"})
      |> json_response(:created)

    input = ~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/input"
    conn |> post(input, %{input: "tap", label: "Sign in"}) |> json_response(:ok)
    conn |> post(input, %{input: "type", text: "hunter2"}) |> json_response(:ok)
    conn |> get(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/screenshot") |> json_response(:ok)
    # Reads leave no trace.
    get(conn, ~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/logs?app_id=dev.tuist.App")
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 1, stdout: "", stderr: "boom"}} end)
    cli |> post(input, %{input: "tap", x: 120.4, y: 300.6}) |> json_response(:unprocessable_entity)

    # Another account's caller reaches no simulator, so nothing is recorded for it.
    other = AccountsFixtures.user_fixture(preload: [:account]).account

    other
    |> token_conn(["account:sandboxes:write"])
    |> post(~p"/api/accounts/#{other.name}/sandboxes/simulators/#{id}/input", %{input: "tap", label: "Settings"})

    activity =
      Repo.all(
        from(a in Tuist.Sandboxes.SimulatorActivity,
          where: a.simulator_id == ^id,
          order_by: [asc: a.inserted_at],
          select: {a.action, a.source, a.user_id, a.details, a.error_code}
        )
      )

    assert [
             {"created", :cli, user.id, %{"device_type" => "iPhone 18 Pro", "platform" => "ios"}, nil},
             {"tap", :api, user.id, %{"label" => "Sign in"}, nil},
             {"type", :api, user.id, %{}, nil},
             {"screenshot", :api, user.id, %{}, nil},
             {"tap", :cli, user.id, %{"x" => 120, "y" => 301}, "simulator_failed"}
           ] == activity
  end

  test "a cloud simulator's device actions reach only its own Mac, session and device", %{account: account} do
    # Creator-only access leaves simulators' Macs, which no one creates, to the whole account.
    account = account |> Ecto.Changeset.change(sandbox_creator_only_access: true) |> Repo.update!()
    udid = "563C8786-FC3A-4E75-85F0-523B7874D00E"
    devices = %{"devices" => %{"iOS-27-2" => [%{"name" => "iPhone 18 Pro", "udid" => udid, "state" => "Booted"}]}}
    image = Base.encode64("jpeg")
    test_pid = self()

    stub(Sandboxes, :create_sandbox, fn ^account, _attrs, opts -> simulator_host_fixture(account, opts) end)

    stub(Sandboxes, :exec, fn sandbox, _cmd, opts ->
      env = opts[:env]
      send(test_pid, {:exec, sandbox.id, env})

      stdout =
        cond do
          env["TUIST_OPS"] -> JSON.encode!(%{device: udid, results: [%{"ok" => true}], failed: nil})
          env["TUIST_TARGET"] -> "390 844\n" <> image
          env["TUIST_SINCE"] -> "0\nApp[42:1] launched\n"
          env["TUIST_CRASH"] -> ~s({"app_name":"App"})
          env["TUIST_NETWORK_OP"] == "set" -> ~s({"paused": true, "full": false})
          env["TUIST_NETWORK_OP"] -> network_list_stdout()
          env["TUIST_HELPER_PORT"] -> udid <> "\n0\n" <> JSON.encode!(devices)
          true -> udid <> "\n" <> JSON.encode!(devices)
        end

      {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}
    end)

    ci = token_conn(account, ["account:sandboxes:write"])

    %{"id" => id, "sandbox_id" => sandbox_id} =
      ci
      |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators", %{device: "iPhone 18 Pro"})
      |> json_response(:created)

    assert_received {:exec, ^sandbox_id, %{"TUIST_DEVICE" => "iPhone 18 Pro"}}

    assert %{"input" => "tap", "device" => ^udid} =
             ci
             |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/input", %{
               input: "tap",
               label: "Settings"
             })
             |> json_response(:ok)

    assert_received {:exec, ^sandbox_id, %{"TUIST_SESSION" => ^id, "TUIST_DEVICE" => ^udid, "TUIST_OPS" => ops}}

    assert %{"ops" => [%{"op" => "tap", "label" => "Settings"}]} = JSON.decode!(ops)

    assert %{"device" => ^udid, "data" => ^image, "width" => 390, "height" => 844} =
             ci |> get(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/screenshot") |> json_response(:ok)

    assert_received {:exec, ^sandbox_id, %{"TUIST_SESSION" => ^id, "TUIST_TARGET" => "device"}}

    assert %{"logs" => "App[42:1] launched\n", "truncated" => false, "since_seconds" => 30} =
             ci
             |> get(
               ~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/logs?app_id=dev.tuist.App&since_seconds=30"
             )
             |> json_response(:ok)

    assert_received {:exec, ^sandbox_id,
                     %{
                       "TUIST_SESSION" => ^id,
                       "TUIST_DEVICE" => ^udid,
                       "TUIST_APP_ID" => "dev.tuist.App",
                       "TUIST_SINCE" => "30"
                     }}

    assert %{"name" => "App-2026-12-14-120000.ips", "report" => ~s({"app_name":"App"})} =
             ci
             |> get(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/crashes/App-2026-12-14-120000.ips")
             |> json_response(:ok)

    assert_received {:exec, ^sandbox_id, %{"TUIST_DEVICE" => ^udid, "TUIST_CRASH" => "App-2026-12-14-120000.ips"}}

    assert %{
             "requests" => [
               %{
                 "id" => "r1",
                 "state" => "complete",
                 "status" => 200,
                 "started_at" => "2025-12-22T10:40:00Z",
                 "started_at_ms" => 1_766_400_000_000
               }
             ],
             "cursor" => "3:90",
             "paused" => false
           } =
             ci
             |> get(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/network/requests?cursor=3:40")
             |> json_response(:ok)

    assert_received {:exec, ^sandbox_id,
                     %{"TUIST_SESSION" => ^id, "TUIST_NETWORK_OP" => "list", "TUIST_CURSOR" => "3:40"}}

    assert %{"paused" => true, "headers_and_bodies" => false} =
             ci
             |> patch(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/network", %{paused: true})
             |> json_response(:ok)

    assert_received {:exec, ^sandbox_id, %{"TUIST_SESSION" => ^id, "TUIST_NETWORK_OP" => "set", "TUIST_PAUSED" => "true"}}

    # The body cannot point the action at another session or Mac.
    ci
    |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/input", %{
      input: "tap",
      label: "Settings",
      session: "other",
      sandbox_id: Ecto.UUID.generate()
    })
    |> json_response(:bad_request)

    other = AccountsFixtures.user_fixture(preload: [:account]).account

    other
    |> token_conn(["account:sandboxes:write"])
    |> post(~p"/api/accounts/#{other.name}/sandboxes/simulators/#{id}/input", %{input: "tap", label: "Settings"})
    |> json_response(:not_found)

    refute_received {:exec, _, _}

    # A 502's body never gets past Cloudflare, so a simctl failure keeps its own status and says why.
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts ->
      {:ok, %{exit_code: 1, stdout: "", stderr: "An error was encountered processing the command (code=165)."}}
    end)

    assert %{"code" => "simulator_failed", "message" => message} =
             ci |> get(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/screenshot") |> json_response(422)

    assert message =~ "code=165"
  end

  test "a cloud simulator's world, settings and apps change through the API, with nested values intact", %{
    account: account
  } do
    udid = "563C8786-FC3A-4E75-85F0-523B7874D00E"
    devices = %{"devices" => %{"iOS-27-2" => [%{"name" => "iPhone 18 Pro", "udid" => udid, "state" => "Booted"}]}}
    test_pid = self()

    stub(Sandboxes, :create_sandbox, fn ^account, _attrs, opts -> simulator_host_fixture(account, opts) end)

    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      env = opts[:env]
      send(test_pid, {:exec, env})

      stdout =
        cond do
          env["TUIST_DEVICE"] == "iPhone 18 Pro" -> udid <> "\n0\n" <> JSON.encode!(devices)
          Map.has_key?(env, "TUIST_APPEARANCE") -> "light\ndisabled\nlarge\n"
          Map.has_key?(env, "TUIST_OPS") -> JSON.encode!(%{"device" => udid, "results" => [%{"ok" => true}]})
          true -> ~s(dev.tuist.App\tApp\t1.0\t[{"CFBundleURLSchemes":["tuist"]}]\n)
        end

      {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}
    end)

    ci = token_conn(account, ["account:sandboxes:write"])
    base = "/api/accounts/#{account.name}/sandboxes/simulators"
    %{"id" => id} = ci |> post(base, %{device: "iPhone 18 Pro"}) |> json_response(:created)
    assert_received {:exec, _}

    assert %{"mode" => "route", "device" => ^udid} =
             ci
             |> put("#{base}/#{id}/location", %{
               route: [%{latitude: 52.52, longitude: 13.405}, %{latitude: 52.53, longitude: 13.41}],
               speed_mps: 3
             })
             |> json_response(:ok)

    assert_received {:exec, %{"TUIST_LOCATION" => "route", "TUIST_POINTS" => "52.52,13.405\n52.53,13.41"}}

    # The payload's nested keys reach the device as the JSON the caller sent.
    assert %{"app_id" => "dev.tuist.App"} =
             ci
             |> post("#{base}/#{id}/push", %{app_id: "dev.tuist.App", payload: %{aps: %{alert: %{title: "Hi"}}}})
             |> json_response(:ok)

    assert_received {:exec, %{"TUIST_PAYLOAD" => payload}}
    assert JSON.decode!(payload) == %{"aps" => %{"alert" => %{"title" => "Hi"}}}

    assert %{"appearance" => "light", "increase_contrast" => false, "content_size" => "large"} =
             ci |> patch("#{base}/#{id}/settings", %{appearance: "dark"}) |> json_response(:ok)

    assert_received {:exec, %{"TUIST_APPEARANCE" => "dark"}}

    assert %{"input" => "pinch"} =
             ci |> post("#{base}/#{id}/input", %{input: "pinch", scale: 2}) |> json_response(:ok)

    assert_received {:exec, %{"TUIST_OPS" => ops}}
    assert %{"ops" => [%{"op" => "pinch", "scale" => 2.0}]} = JSON.decode!(ops)

    assert %{"apps" => [%{"app_id" => "dev.tuist.App", "url_schemes" => ["tuist"]}]} =
             ci |> get("#{base}/#{id}/apps") |> json_response(:ok)

    assert %{"code" => "invalid_input"} =
             ci |> put("#{base}/#{id}/status-bar", %{clear: true, time: "9:41"}) |> json_response(:bad_request)
  end

  test "a cloud simulator installs only simulator builds of its account's Previews, or its own uploads", %{
    account: account
  } do
    udid = "563C8786-FC3A-4E75-85F0-523B7874D00E"
    devices = %{"devices" => %{"iOS-27-2" => [%{"name" => "iPhone 18 Pro", "udid" => udid, "state" => "Booted"}]}}
    test_pid = self()

    stub(Sandboxes, :create_sandbox, fn ^account, _attrs, opts -> simulator_host_fixture(account, opts) end)

    stub(Sandboxes, :exec, fn sandbox, _cmd, opts ->
      env = opts[:env]
      send(test_pid, {:exec, sandbox.id, env})
      stdout = if env["TUIST_APP_URL"], do: "dev.tuist.app", else: udid <> "\n0\n" <> JSON.encode!(devices)
      {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}
    end)

    stub(Tuist.Storage, :generate_download_url, fn key, _account, _opts -> "https://storage.test/" <> key end)

    project = project_fixture(account: account)
    preview = AppBuildsFixtures.preview_fixture(project: project)

    build =
      AppBuildsFixtures.app_build_fixture(
        preview: preview,
        supported_platforms: [:ios_simulator]
      )

    device_only = AppBuildsFixtures.preview_fixture(project: project)
    AppBuildsFixtures.app_build_fixture(preview: device_only, supported_platforms: [:ios])

    others = AppBuildsFixtures.preview_fixture()
    AppBuildsFixtures.app_build_fixture(preview: others, supported_platforms: [:ios_simulator])

    ci =
      build_conn()
      |> assign(:current_subject, %AuthenticatedAccount{
        account: account,
        scopes: ["account:sandboxes:write", "project:previews:read"],
        all_projects: true
      })
      |> put_req_header("content-type", "application/json")

    %{"id" => id, "sandbox_id" => sandbox_id} =
      ci
      |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators", %{device: "iPhone 18 Pro"})
      |> json_response(:created)

    assert_received {:exec, ^sandbox_id, _create_env}

    assert %{"app_id" => "dev.tuist.app", "device" => ^udid, "launched" => true} =
             ci
             |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/install", %{
               preview_id: preview.id,
               launch: true
             })
             |> json_response(:ok)

    build_key = "previews/#{build.id}.zip"

    assert_received {:exec, ^sandbox_id,
                     %{"TUIST_SESSION" => ^id, "TUIST_DEVICE" => ^udid, "TUIST_LAUNCH" => "1", "TUIST_APP_URL" => url}}

    assert String.ends_with?(url, build_key)

    assert %{"code" => "preview_not_runnable"} =
             ci
             |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/install", %{preview_id: device_only.id})
             |> json_response(:unprocessable_entity)

    # Another account's Preview is not found, whatever the token could read there.
    assert %{"code" => "preview_not_found"} =
             ci
             |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/install", %{preview_id: others.id})
             |> json_response(:not_found)

    # Without preview read access, the account's own Preview is not found either.
    assert %{"code" => "preview_not_found"} =
             account
             |> token_conn(["account:sandboxes:write"])
             |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/install", %{preview_id: preview.id})
             |> json_response(:not_found)

    %{"id" => upload_id, "upload_url" => _} =
      ci |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/uploads") |> json_response(:ok)

    assert %{"launched" => false} =
             ci
             |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/install", %{upload_id: upload_id})
             |> json_response(:ok)

    assert_received {:exec, ^sandbox_id, %{"TUIST_APP_URL" => upload_url, "TUIST_LAUNCH" => ""}}
    assert String.ends_with?(upload_url, "#{sandbox_id}/#{upload_id}")

    assert %{"code" => "invalid_input"} =
             ci
             |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/install", %{
               preview_id: preview.id,
               upload_id: upload_id
             })
             |> json_response(:bad_request)

    # Launch no longer takes a path on the Mac.
    ci
    |> post(~p"/api/accounts/#{account.name}/sandboxes/simulators/#{id}/launch", %{app_path: "/tmp/Evil.app"})
    |> json_response(:bad_request)

    refute_received {:exec, _, _}
  end

  test "a CI token builds the snapshot of a repository whose tuist.toml names a prebuild", %{account: account} do
    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])
    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/plain"])
    stub(Nodes, :connected_nodes, fn -> [] end)

    installation = %{installation_id: "123", account_id: account.id}
    stub(Tuist.VCS, :get_github_app_installation_for_account, fn _account_id -> {:ok, installation} end)
    stub(Tuist.GitHub.App, :get_installation_token, fn ^installation -> {:ok, %{token: "ghs_read"}} end)

    stub(Tuist.GitHub.Client, :get_repository_content, fn
      %{repository_full_handle: "acme/app"}, _opts ->
        {:ok, %{path: "tuist.toml", content: "[sandbox.macos]\nprebuild = \"bin/prebuild\"\n"}}

      _repository, _opts ->
        {:error, :not_found}
    end)

    ci = token_conn(account, ["account:sandboxes:write"])
    Logger.put_module_level(Sandboxes, :info)

    {response, log} =
      with_log([level: :info], fn ->
        ci
        |> post(~p"/api/accounts/#{account.name}/sandboxes/prebuilds", %{repository: "acme/app"})
        |> json_response(:created)
      end)

    assert %{"id" => id, "repository" => "acme/app", "platform" => "darwin", "state" => "building"} = response

    assert log =~
             "sandboxes: prebuild #{id} of acme/app on darwin of account #{account.id} by account token (exchanged) of account #{account.id}"

    assert %{"code" => "prebuild_in_progress"} =
             ci
             |> post(~p"/api/accounts/#{account.name}/sandboxes/prebuilds", %{repository: "acme/app"})
             |> json_response(:conflict)

    assert %{"code" => "no_repository_setup"} =
             ci
             |> post(~p"/api/accounts/#{account.name}/sandboxes/prebuilds", %{
               repository: "acme/plain",
               platform: "darwin"
             })
             |> json_response(:unprocessable_entity)
  end

  describe "account flag" do
    test "answers 404 in production for an account without the sandboxes flag", %{conn: conn, account: account} do
      stub(Environment, :env, fn -> :prod end)
      stub(FunWithFlags, :enabled?, fn _sandbox_flag, [for: _account] -> false end)
      reject(&Capacity.place/1)

      response =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes", %{})
        |> json_response(:not_found)

      assert response["message"] =~ "not enabled"

      conn
      |> get(~p"/api/accounts/#{account.name}/sandboxes/agent-sessions")
      |> json_response(:not_found)
    end

    test "opens only the simulator endpoints in production to an account with just the cloud simulators flag",
         %{conn: conn, account: account} do
      stub(Environment, :env, fn -> :prod end)
      stub(FunWithFlags, :enabled?, fn flag, [for: _account] -> flag == :cloud_simulators end)

      assert %{"simulators" => []} =
               conn |> get(~p"/api/accounts/#{account.name}/sandboxes/simulators") |> json_response(:ok)

      conn |> get(~p"/api/accounts/#{account.name}/sandboxes") |> json_response(:not_found)

      stub(FunWithFlags, :enabled?, fn _flag, [for: _account] -> false end)
      conn |> get(~p"/api/accounts/#{account.name}/sandboxes/simulators") |> json_response(:not_found)
    end

    test "refuses macOS with its own code in production while only Linux is open", %{conn: conn, account: account} do
      stub(Environment, :env, fn -> :prod end)
      stub(FunWithFlags, :enabled?, fn flag, [for: _account] -> flag == :linux_sandboxes end)
      reject(&Capacity.place/1)

      response =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes", %{platform: "darwin"})
        |> json_response(:forbidden)

      assert response["code"] == "platform_not_enabled"
      assert response["message"] =~ "macOS sandboxes are not enabled"
    end
  end

  test "native API accepts the 24 GiB shape", %{conn: conn, account: account} do
    body = %{platform: "darwin", memory_mb: 24_576}

    expect(Capacity, :place, fn sandbox ->
      sandbox |> Ecto.Changeset.change(node_name: "mac-1", node_uid: "node-uid", resident: true) |> Repo.update!()
      {:ok, "mac-1"}
    end)

    expect(Nodes, :call, fn "mac-1", "create", args, _opts ->
      assert %{vcpus: 8, memory_mb: 24_576, template: "macos", node_uid: "node-uid"} = args
      {:ok, %{"template_tag" => "versioned-image"}}
    end)

    response = conn |> post(~p"/api/accounts/#{account.name}/sandboxes", body) |> json_response(:created)
    assert response["platform"] == "darwin"
    assert response["resident"] == true
    assert response["memory_mb"] == 24_576
  end

  test "an xcode_version boots that Xcode's macOS template and an unserved one is refused with the served list",
       %{conn: conn, account: account} do
    stub(Environment, :macos_sandbox_xcode_versions, fn -> ["26.6", "26.1.1"] end)

    expect(Capacity, :place, fn %Sandbox{platform: :darwin, template: "macos-xcode-26-1-1", vcpus: 8} = sandbox ->
      sandbox |> Ecto.Changeset.change(node_name: "mac-1", node_uid: "node-uid") |> Repo.update!()
      {:ok, "mac-1"}
    end)

    expect(Nodes, :call, fn "mac-1", "create", %{template: "macos-xcode-26-1-1"}, _opts -> {:ok, %{}} end)

    response =
      conn |> post(~p"/api/accounts/#{account.name}/sandboxes", %{xcode_version: "26.1.1"}) |> json_response(:created)

    assert %{"platform" => "darwin", "template" => "macos-xcode-26-1-1"} = response

    assert %{"message" => "xcode_version must be one of: 26.6, 26.1.1"} =
             conn |> post(~p"/api/accounts/#{account.name}/sandboxes", %{xcode_version: "26.1"}) |> json_response(400)

    assert %{"message" => "xcode_version is only supported on macOS (platform darwin)"} =
             conn
             |> post(~p"/api/accounts/#{account.name}/sandboxes", %{platform: "linux", xcode_version: "26.6"})
             |> json_response(400)
  end

  test "an os_version picks the image of that macOS release for its Xcode, and an unserved pair is refused",
       %{conn: conn, account: account} do
    stub(Environment, :macos_sandbox_xcode_versions, fn -> ["26.6"] end)

    stub(Environment, :macos_sandbox_bundles, fn ->
      [
        %{name: "bundle-27", os_version: "macos-26", xcode_versions: ["27.2"]},
        %{name: "bundle-27-macos-27", os_version: "macos-27", xcode_versions: ["27.2"]}
      ]
    end)

    template = "macos-bundle-27-macos-27-xcode-27-2"

    expect(Capacity, :place, fn %Sandbox{platform: :darwin, template: ^template} = sandbox ->
      sandbox |> Ecto.Changeset.change(node_name: "mac-1", node_uid: "node-uid") |> Repo.update!()
      {:ok, "mac-1"}
    end)

    # The guest selects the Xcode the caller asked for inside the bundle's image.
    expect(Nodes, :call, fn "mac-1", "create", %{template: ^template, xcode_version: "27.2"}, _opts -> {:ok, %{}} end)

    # No platform: a macOS release means a Mac.
    response =
      conn
      |> post(~p"/api/accounts/#{account.name}/sandboxes", %{xcode_version: "27.2", os_version: "macos-27"})
      |> json_response(:created)

    assert %{"platform" => "darwin", "template" => ^template} = response

    assert %{
             "code" => "invalid_request",
             "message" =>
               "Xcode 26.6 is not served on macos-27. Served: macos-26 with Xcode 26.6, 27.2; macos-27 with Xcode 27.2."
           } =
             conn |> post(~p"/api/accounts/#{account.name}/sandboxes", %{os_version: "macos-27"}) |> json_response(400)

    assert %{"code" => "invalid_request", "message" => "Xcode 26.1 is not served. Choose one of: 26.6, 27.2."} =
             conn
             |> post(~p"/api/accounts/#{account.name}/sandboxes", %{xcode_version: "26.1", os_version: "macos-26"})
             |> json_response(400)

    assert %{"message" => "os_version is only supported on macOS (platform darwin)"} =
             conn
             |> post(~p"/api/accounts/#{account.name}/sandboxes", %{platform: "linux", os_version: "macos-27"})
             |> json_response(400)
  end

  describe "Amp Orb dispatch" do
    test "marks only admission refusals as retryable", %{conn: conn, account: account} do
      for {reason, status, hint} <- [
            {:no_capacity, 503, ["admission"]},
            {{:host_busy, :ci}, 503, ["admission"]},
            {:not_connected, 503, ["admission"]},
            {:sandbox_concurrency_limit, 429, ["admission"]},
            {:sandbox_account_busy, 409, ["admission"]},
            {:locked, 409, ["admission"]},
            {:orb_bootstrap_failed, 502, []},
            {:node_disconnected, 503, []}
          ] do
        expect(Sandboxes, :dispatch_amp_orb, fn _, _, _ -> {:error, reason} end)

        result =
          post(conn, ~p"/api/accounts/#{account.name}/sandboxes/amp-orbs/amp-thread", %{
            operation: "spawn",
            orb_token: "orb-fixture"
          })

        assert response(result, status)
        assert get_resp_header(result, "x-tuist-orb-retry") == hint
      end
    end

    test "requires a spawn token and validates the operation", %{conn: conn, account: account} do
      for params <- [
            %{operation: "spawn"},
            %{operation: "unknown"},
            %{operation: "spawn", orb_token: ""},
            %{operation: "spawn", orb_token: "token", amp_url: "http://amp.example.com"}
          ] do
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/amp-orbs/amp-thread", params)
        |> json_response(:bad_request)
      end
    end

    test "pause and delete of missing Orbs succeed without credentials", %{conn: conn, account: account} do
      for operation <- ["pause", "delete"] do
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/amp-orbs/amp-thread", %{operation: operation})
        |> response(:no_content)
      end
    end

    test "spawns through the account API and never returns the token", %{conn: conn, account: account} do
      stub(Capacity, :admit_turn, fn _sandbox, fun -> fun.() end)
      expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

      expect(Nodes, :call, fn "node-a", "exec", %{env: env}, _opts ->
        assert env["ORB_TOKEN"] == "orb-secret"
        {:ok, %{"exit_code" => 0}}
      end)

      assert "" ==
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/amp-orbs/amp-thread", %{
                 operation: "spawn",
                 orb_token: "orb-secret"
               })
               |> response(:no_content)

      assert %{account_id: account_id, amp_orb_id: "amp-thread"} = Repo.get_by!(Sandbox, amp_orb_id: "amp-thread")
      assert account_id == account.id
    end

    test "requires the account feature flag", %{conn: conn, account: account} do
      stub(Environment, :env, fn -> :prod end)
      stub(FunWithFlags, :enabled?, fn _sandbox_flag, [for: _account] -> false end)

      conn
      |> post(~p"/api/accounts/#{account.name}/sandboxes/amp-orbs/amp-thread", %{operation: "pause"})
      |> json_response(:not_found)
    end

    test "cannot dispatch into another account", %{conn: conn} do
      other = AccountsFixtures.account_fixture()

      conn
      |> post(~p"/api/accounts/#{other.name}/sandboxes/amp-orbs/amp-thread", %{operation: "pause"})
      |> json_response(:forbidden)
    end
  end

  describe "agent environments" do
    test "creates, lists and deletes an agent environment without ever returning the key", %{
      conn: conn,
      account: account
    } do
      response =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/agent-environments", %{
          anthropic_environment_id: "env_abc",
          environment_key: "sk-ant-secret",
          name: "prod",
          vcpus: 4,
          memory_mb: 8192
        })
        |> json_response(:created)

      assert %{"anthropic_environment_id" => "env_abc", "name" => "prod", "vcpus" => 4, "memory_mb" => 8192} = response
      refute Map.has_key?(response, "environment_key")
      refute inspect(response) =~ "sk-ant-secret"

      listed =
        conn
        |> get(~p"/api/accounts/#{account.name}/sandboxes/agent-environments")
        |> json_response(:ok)

      assert [%{"id" => id, "anthropic_environment_id" => "env_abc", "enabled" => true}] = listed["agent_environments"]
      refute inspect(listed) =~ "sk-ant-secret"

      conn
      |> delete(~p"/api/accounts/#{account.name}/sandboxes/agent-environments/#{id}")
      |> response(:no_content)

      assert %{"agent_environments" => []} =
               conn |> get(~p"/api/accounts/#{account.name}/sandboxes/agent-environments") |> json_response(:ok)
    end

    test "connects a Claude Code environment, which keeps idle sessions for half an hour and starts its orchestrator",
         %{conn: conn, account: account} do
      response =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/agent-environments", %{
          kind: "claude_code",
          anthropic_environment_id: "ccpool_01mac",
          environment_key: "sk-ant-cc-secret",
          platform: "darwin"
        })
        |> json_response(:created)

      assert %{"kind" => "claude_code", "platform" => "darwin", "template" => "macos", "max_idle_seconds" => 1800} =
               response

      stub(Environment, :macos_sandbox_xcode_versions, fn -> ["26.6", "26.1.1"] end)

      assert %{"id" => id, "platform" => "darwin", "template" => "macos-xcode-26-1-1", "xcode_version" => "26.1.1"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/agent-environments", %{
                 kind: "claude_code",
                 anthropic_environment_id: "ccpool_01mac_xcode",
                 environment_key: "sk-ant-cc-secret",
                 xcode_version: "26.1.1"
               })
               |> json_response(:created)

      assert %{"template" => "macos", "xcode_version" => nil} =
               conn
               |> patch(~p"/api/accounts/#{account.name}/sandboxes/agent-environments/#{id}", %{xcode_version: nil})
               |> json_response(:ok)

      assert_enqueued(worker: Tuist.Sandboxes.ClaudeCodeReconciler)

      response =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/agent-environments", %{
          kind: "claude_code",
          anthropic_environment_id: "env_01managed",
          environment_key: "sk-ant-secret"
        })
        |> json_response(:bad_request)

      assert response["message"] =~ "does not name a claude_code environment"
    end

    test "sets the egress policy of a Claude Code environment", %{conn: conn, account: account} do
      {:ok, policy} = EgressPolicies.create(account.id, %{name: "strict", egress: %{}})
      path = ~p"/api/accounts/#{account.name}/sandboxes/agent-environments"

      assert %{"id" => id, "egress_policy_id" => nil} =
               conn
               |> post(path, %{kind: "claude_code", anthropic_environment_id: "ccpool_01policy", environment_key: "s"})
               |> json_response(:created)

      update = &(conn |> patch("#{path}/#{id}", %{egress_policy_id: &1}) |> json_response(&2))
      assert update.(policy.id, :ok)["egress_policy_id"] == policy.id
      assert update.(Ecto.UUID.generate(), :bad_request)["message"] =~ "egress policies"
      assert update.("", :ok)["egress_policy_id"] == nil
    end

    test "connects a Gemini Managed Agents environment with environment_id and rejects invalid ids", %{
      conn: conn,
      account: account
    } do
      response =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/agent-environments", %{
          kind: "gemini_managed_agents",
          environment_id: "2d08f6d4-gemini-env",
          environment_key: "ek_live_gemini_secret",
          name: "Gemini Linux",
          platform: "linux"
        })
        |> json_response(:created)

      assert %{
               "kind" => "gemini_managed_agents",
               "environment_id" => "2d08f6d4-gemini-env",
               "anthropic_environment_id" => "2d08f6d4-gemini-env",
               "platform" => "linux",
               "enabled" => true
             } = response

      refute Map.has_key?(response, "environment_key")
      refute inspect(response) =~ "ek_live_gemini_secret"

      invalid =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/agent-environments", %{
          kind: "gemini_managed_agents",
          environment_id: "environments/2d08f6d4",
          environment_key: "ek_live_gemini_secret"
        })
        |> json_response(:bad_request)

      assert invalid["message"] =~ "does not name a gemini_managed_agents environment"
    end

    test "provisions a Gemini Managed Agents environment in one step using a one-time gemini_api_key", %{
      conn: conn,
      account: account
    } do
      expect(Tuist.Sandboxes.Gemini.Client, :create_environment, fn "AIza_one_time" ->
        {:ok, %{environment_id: "gem-auto-1", environment_key: "ek_auto_secret"}}
      end)

      body =
        conn
        |> post("/api/accounts/#{account.name}/sandboxes/agent-environments", %{
          kind: "gemini_managed_agents",
          gemini_api_key: "AIza_one_time",
          name: "Gemini One Step"
        })
        |> json_response(:created)

      assert body["kind"] == "gemini_managed_agents"
      assert body["environment_id"] == "gem-auto-1"
      assert body["name"] == "Gemini One Step"
      refute Map.has_key?(body, "environment_key")
      refute Map.has_key?(body, "gemini_api_key")
    end

    test "does not call Google when local attributes are invalid alongside gemini_api_key", %{
      conn: conn,
      account: account
    } do
      reject(Tuist.Sandboxes.Gemini.Client, :create_environment, 1)

      conn
      |> post("/api/accounts/#{account.name}/sandboxes/agent-environments", %{
        kind: "gemini_managed_agents",
        gemini_api_key: "AIza_never_called",
        setup_script: "echo nope"
      })
      |> json_response(:bad_request)
    end

    test "returns a generic 502 message without leaking upstream details on Gemini provisioning failure", %{
      conn: conn,
      account: account
    } do
      expect(Tuist.Sandboxes.Gemini.Client, :create_environment, fn "AIza_boom" ->
        {:error, {:http, 500, "internal upstream stack trace"}}
      end)

      body =
        conn
        |> post("/api/accounts/#{account.name}/sandboxes/agent-environments", %{
          kind: "gemini_managed_agents",
          gemini_api_key: "AIza_boom"
        })
        |> json_response(:bad_gateway)

      assert body["message"] == "Failed to create a Gemini self-hosted environment. Try again."
      refute body["message"] =~ "stack trace"
    end

    test "a Claude Code environment selects and clears an account image", %{conn: conn, account: account} do
      sha256 = String.duplicate("d4", 32)

      {:ok, image} =
        Tuist.Images.register(account, %{name: "ubuntu", source: "docker.io/library/ubuntu@sha256:#{sha256}"})

      image =
        image
        |> Ecto.Changeset.change(state: "converted", build_id: Ecto.UUID.generate(), artifact: %{"sha256" => sha256})
        |> Repo.update!()

      assert %{"id" => id, "account_image_id" => image_id, "template" => template} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/agent-environments", %{
                 kind: "claude_code",
                 anthropic_environment_id: "ccpool_01image",
                 environment_key: "sk-ant-cc-secret",
                 account_image_id: image.id
               })
               |> json_response(:created)

      assert image_id == image.id
      assert template == "img-" <> sha256

      assert %{"account_image_id" => nil, "template" => "default"} =
               conn
               |> patch(~p"/api/accounts/#{account.name}/sandboxes/agent-environments/#{id}", %{account_image_id: nil})
               |> json_response(:ok)

      # The CLI's generated encoder can't send null, so an empty string clears the image too.
      conn
      |> patch(~p"/api/accounts/#{account.name}/sandboxes/agent-environments/#{id}", %{account_image_id: image.id})
      |> json_response(:ok)

      assert %{"account_image_id" => nil, "template" => "default"} =
               conn
               |> patch(~p"/api/accounts/#{account.name}/sandboxes/agent-environments/#{id}", %{account_image_id: ""})
               |> json_response(:ok)
    end

    test "rejects invalid params", %{conn: conn, account: account} do
      response =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/agent-environments", %{
          anthropic_environment_id: "env_abc",
          environment_key: "sk-ant-secret",
          vcpus: 0
        })
        |> json_response(:bad_request)

      assert response["message"] =~ "enum"

      agent_environment_fixture(anthropic_environment_id: "env_taken")

      response =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/agent-environments", %{
          anthropic_environment_id: "env_taken",
          environment_key: "sk-ant-secret"
        })
        |> json_response(:bad_request)

      assert response["message"] =~ "anthropic_environment_id has already been taken"
    end

    test "answers 404 for another account's agent environment", %{conn: conn, account: account} do
      other = agent_environment_fixture()

      conn
      |> delete(~p"/api/accounts/#{account.name}/sandboxes/agent-environments/#{other.id}")
      |> json_response(:not_found)

      conn
      |> patch(~p"/api/accounts/#{account.name}/sandboxes/agent-environments/#{other.id}", %{agent_model: "claude-opus-5"})
      |> json_response(:not_found)
    end

    test "stores the federation ids all or none and returns the account's issuer", %{conn: conn, account: account} do
      federation_ids = %{
        anthropic_organization_id: "00000000-0000-4000-8000-000000000001",
        anthropic_workspace_id: "wrkspc_01Abc",
        anthropic_service_account_id: "svac_01Abc",
        anthropic_federation_rule_id: "fdrl_01Abc"
      }

      created =
        conn
        |> post(
          ~p"/api/accounts/#{account.name}/sandboxes/agent-environments",
          Map.merge(federation_ids, %{anthropic_environment_id: "env_federated", environment_key: "sk-ant-secret"})
        )
        |> json_response(:created)

      assert %{
               "has_api_key" => false,
               "anthropic_organization_id" => "00000000-0000-4000-8000-000000000001",
               "anthropic_workspace_id" => "wrkspc_01Abc",
               "anthropic_service_account_id" => "svac_01Abc",
               "anthropic_federation_rule_id" => "fdrl_01Abc",
               "federation_issuer_url" => issuer_url,
               "federation_subject" => subject
             } = created

      assert String.ends_with?(issuer_url, "/oidc/accounts/#{account.id}")
      assert subject == "account:#{account.id}:agent-environment:#{created["id"]}"

      response =
        conn
        |> patch(~p"/api/accounts/#{account.name}/sandboxes/agent-environments/#{created["id"]}", %{
          anthropic_federation_rule_id: nil
        })
        |> json_response(:bad_request)

      assert response["message"] =~ "anthropic_federation_rule_id"

      cleared =
        conn
        |> patch(
          ~p"/api/accounts/#{account.name}/sandboxes/agent-environments/#{created["id"]}",
          Map.new(federation_ids, fn {key, _value} -> {key, nil} end)
        )
        |> json_response(:ok)

      assert %{"anthropic_organization_id" => nil, "anthropic_federation_rule_id" => nil} = cleared
    end

    test "stores the agent settings, reports has_api_key and drops the cached agent when the model changes", %{
      conn: conn,
      account: account
    } do
      created =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/agent-environments", %{
          anthropic_environment_id: "env_agent",
          environment_key: "sk-ant-secret",
          anthropic_api_key: "sk-ant-api",
          agent_model: "claude-opus-5",
          agent_system_prompt: "Be brief."
        })
        |> json_response(:created)

      assert %{
               "has_api_key" => true,
               "agent_model" => "claude-opus-5",
               "agent_system_prompt" => "Be brief.",
               "anthropic_agent_id" => nil
             } = created

      refute Map.has_key?(created, "anthropic_api_key")
      refute inspect(created) =~ "sk-ant-api"

      agent_environment = agent_environment_fixture(account: account, anthropic_agent_id: "agent_cached")

      listed =
        conn
        |> get(~p"/api/accounts/#{account.name}/sandboxes/agent-environments")
        |> json_response(:ok)

      assert %{"has_api_key" => false, "anthropic_agent_id" => "agent_cached", "agent_model" => "claude-sonnet-5"} =
               Enum.find(listed["agent_environments"], &(&1["id"] == agent_environment.id))

      updated =
        conn
        |> patch(~p"/api/accounts/#{account.name}/sandboxes/agent-environments/#{agent_environment.id}", %{
          anthropic_api_key: "sk-ant-api-2"
        })
        |> json_response(:ok)

      assert %{"has_api_key" => true, "anthropic_agent_id" => "agent_cached", "agent_model" => "claude-sonnet-5"} =
               updated

      refute inspect(updated) =~ "sk-ant-api-2"

      assert %{"anthropic_agent_id" => nil, "agent_model" => "claude-opus-5", "has_api_key" => true} =
               conn
               |> patch(~p"/api/accounts/#{account.name}/sandboxes/agent-environments/#{agent_environment.id}", %{
                 agent_model: "claude-opus-5"
               })
               |> json_response(:ok)

      response =
        conn
        |> patch(~p"/api/accounts/#{account.name}/sandboxes/agent-environments/#{agent_environment.id}", %{
          agent_model: ""
        })
        |> json_response(:bad_request)

      assert response["message"] =~ "minLength"
    end

    test "sets a Claude Code environment's setup script and refuses one on other environments", %{
      conn: conn,
      account: account
    } do
      claude_code =
        agent_environment_fixture(account: account, kind: :claude_code, anthropic_environment_id: "ccpool_01linux")

      Logger.put_module_level(Sandboxes, :info)

      {response, log} =
        with_log([level: :info], fn ->
          conn
          |> patch(~p"/api/accounts/#{account.name}/sandboxes/agent-environments/#{claude_code.id}", %{
            setup_script: "mise install\n"
          })
          |> json_response(:ok)
        end)

      assert %{"setup_script" => "mise install\n"} = response

      # Logged with the script's hash, never its text: sha256("mise install\n").
      assert log =~
               "sandboxes: agent environment #{claude_code.id} setup_script sha256 d817e4ae63ff713bc03f0ba7965709d57e2ae4d84a71df7a9a1f5fdb9980e284 of account #{account.id} by user "

      managed_agents = agent_environment_fixture(account: account)

      response =
        conn
        |> patch(~p"/api/accounts/#{account.name}/sandboxes/agent-environments/#{managed_agents.id}", %{
          setup_script: "mise install\n"
        })
        |> json_response(:bad_request)

      assert response["message"] =~ "setup_script"
    end
  end

  describe "authorization" do
    test "forbids a user outside the account", %{conn: conn, account: account} do
      other_user = AccountsFixtures.user_fixture()

      response =
        conn
        |> Authentication.put_current_user(other_user)
        |> get(~p"/api/accounts/#{account.name}/sandboxes")
        |> json_response(:forbidden)

      assert response["message"] =~ "not authorized"
    end

    test "forbids an account token without the sandboxes write scope", %{account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      reject(&Nodes.call/4)

      for scopes <- [["account:runners:write"], ["ci"], ["mcp"]] do
        conn = token_conn(account, scopes)

        conn |> get(~p"/api/accounts/#{account.name}/sandboxes") |> json_response(:forbidden)
        conn |> post(~p"/api/accounts/#{account.name}/sandboxes", %{}) |> json_response(:forbidden)

        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/exec", %{command: "true"})
        |> json_response(:forbidden)
      end
    end

    test "forbids an account token for another account", %{account: account} do
      other_account = AccountsFixtures.organization_fixture(preload: [:account]).account
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      reject(&Nodes.call/4)
      conn = token_conn(other_account, ["account:sandboxes:write"])

      conn |> get(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}") |> json_response(:forbidden)
      conn |> post(~p"/api/accounts/#{account.name}/sandboxes", %{}) |> json_response(:forbidden)
    end

    test "requires authentication", %{account: account} do
      build_conn()
      |> get(~p"/api/accounts/#{account.name}/sandboxes")
      |> json_response(:unauthorized)
    end
  end

  describe "sandboxes" do
    test "creates a Linux sandbox with a picked CPU guarantee and refuses others", %{conn: conn, account: account} do
      stub(Capacity, :place, fn %{platform: :linux} -> {:ok, "node-a"} end)

      # The node weighs the VM's cgroup by its guarantee: the pick, or a
      # quarter vCPU per GiB of memory when that is more.
      expect(Nodes, :call, 2, fn "node-a", "create", %{vcpus: 16, cpu_guarantee_milli: milli}, _opts
                                 when milli in [2000, 4000] ->
        {:ok, %{"template_tag" => "sha-1"}}
      end)

      for {body, guaranteed} <- [
            {%{memory_mb: 4096, vcpus: 2, guaranteed_vcpus: 2}, 2},
            {%{memory_mb: 16_384, vcpus: 8, guaranteed_vcpus: 1}, 4}
          ] do
        assert %{"vcpus" => 16, "guaranteed_vcpus" => ^guaranteed} =
                 conn |> post(~p"/api/accounts/#{account.name}/sandboxes", body) |> json_response(:created)
      end

      for body <- [%{guaranteed_vcpus: 3}, %{platform: "darwin", vcpus: 8, memory_mb: 8192, guaranteed_vcpus: 2}] do
        assert %{"message" => message} =
                 conn |> post(~p"/api/accounts/#{account.name}/sandboxes", body) |> json_response(:bad_request)

        assert message =~ "guaranteed_cpu_milli"
      end
    end

    test "creates a persistent Linux sandbox without a lifetime, only where sandboxes can sleep in storage", %{
      conn: conn,
      account: account
    } do
      stub(Capacity, :place, fn %{platform: :linux} -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{"template_tag" => "sha-1"}} end)

      stub(Environment, :sandbox_archive_after_hours, fn -> nil end)

      assert %{"code" => "persistent_unavailable"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes", %{persistent: true})
               |> json_response(:unprocessable_entity)

      stub(Environment, :sandbox_archive_after_hours, fn -> 4 end)

      assert %{
               "id" => id,
               "persistent" => true,
               "retention_days" => 30,
               "lifetime_seconds" => nil,
               "expires_at" => nil
             } =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes", %{persistent: true, retention_days: 30})
               |> json_response(:created)

      # Nothing to extend: it has no lifetime.
      conn |> post(~p"/api/accounts/#{account.name}/sandboxes/#{id}/extend", %{}) |> json_response(:conflict)

      for {body, field} <- [
            {%{persistent: true, platform: "darwin", vcpus: 8, memory_mb: 8192}, "persistent"},
            {%{persistent: true, lifetime_seconds: 3600}, "lifetime_seconds"},
            {%{retention_days: 30}, "retention_days"}
          ] do
        assert %{"message" => message} =
                 conn |> post(~p"/api/accounts/#{account.name}/sandboxes", body) |> json_response(:bad_request)

        assert message =~ field
      end
    end

    test "creates, inspects, runs commands in, pauses, resumes and deletes a sandbox", %{conn: conn, account: account} do
      stub(Capacity, :place, fn %{template: "default"} -> {:ok, "node-a"} end)
      # Resume admission budgets only a node it can see; this one reports nothing to budget.
      stub(Nodes, :await_lookup, fn "node-a" -> {:ok, self(), %{}} end)

      expect(Nodes, :call, fn "node-a", "create", %{vcpus: 16, memory_mb: 16_384, memory_request_mb: 8192}, _opts ->
        {:ok, %{"template_tag" => "sha-1"}}
      end)

      created =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes", %{vcpus: 4, memory_mb: 8192})
        |> json_response(:created)

      assert %{"id" => id, "state" => "running", "node_name" => "node-a", "vcpus" => 16, "template_tag" => "sha-1"} =
               created

      assert created["hostname"] == "sbx-" <> String.slice(id, 0, 8)

      assert %{"sandboxes" => [%{"id" => ^id}]} =
               conn |> get(~p"/api/accounts/#{account.name}/sandboxes") |> json_response(:ok)

      assert %{"id" => ^id, "state" => "running"} =
               conn |> get(~p"/api/accounts/#{account.name}/sandboxes/#{id}") |> json_response(:ok)

      expect(Nodes, :call, fn "node-a", "exec", %{cmd: ["/bin/bash", "-lc", "echo hi"], timeout_ms: 2_000}, opts ->
        opts[:on_stream].({:stdout, "hi\n"})
        {:ok, %{"exit_code" => 0}}
      end)

      assert %{"exit_code" => 0, "stdout" => "hi\n", "stderr" => ""} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{id}/exec", %{command: "echo hi", timeout_ms: 2_000})
               |> json_response(:ok)

      assert activation_events(id) == [{account.id, "api"}]

      expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:ok, %{}} end)

      assert %{"state" => "paused", "paused_at" => paused_at} =
               conn |> post(~p"/api/accounts/#{account.name}/sandboxes/#{id}/pause") |> json_response(:ok)

      assert is_binary(paused_at)

      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)

      assert %{"state" => "running", "paused_at" => nil} =
               conn |> post(~p"/api/accounts/#{account.name}/sandboxes/#{id}/resume") |> json_response(:ok)

      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)
      conn |> delete(~p"/api/accounts/#{account.name}/sandboxes/#{id}") |> response(:no_content)
      assert Repo.get(Sandbox, id) == nil
    end

    test "creates a sandbox with a name and labels, finds it by them and keeps the name unique", %{
      conn: conn,
      account: account
    } do
      stub(Capacity, :place, fn _sandbox -> {:ok, "node-a"} end)
      stub(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{"template_tag" => "sha-1"}} end)
      labels = %{"thread" => "f1c4f2a0-5b1e-4a43-9a7e-2f1c0e6a0b11", "team/app" => "ios"}

      assert %{"id" => id, "name" => "agent-thread.1", "labels" => ^labels} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes", %{name: "agent-thread.1", labels: labels})
               |> json_response(:created)

      # A sandbox of another name and labels, and one of another account with the same name.
      sandbox_fixture(account: account, name: "other", labels: %{"thread" => "other"})
      sandbox_fixture(name: "agent-thread.1")

      assert %{"name" => "agent-thread.1", "labels" => ^labels} =
               conn |> get(~p"/api/accounts/#{account.name}/sandboxes/#{id}") |> json_response(:ok)

      for query <- [
            "name=agent-thread.1",
            "labels[thread]=f1c4f2a0-5b1e-4a43-9a7e-2f1c0e6a0b11",
            "labels[thread]=f1c4f2a0-5b1e-4a43-9a7e-2f1c0e6a0b11&labels[team/app]=ios",
            "search=thread.1"
          ] do
        assert %{"sandboxes" => [%{"id" => ^id}], "pagination_metadata" => %{"total_count" => 1}} =
                 conn |> get("/api/accounts/#{account.name}/sandboxes?#{query}") |> json_response(:ok)
      end

      # Every label must match, and a name matches exactly.
      for query <- ["labels[thread]=f1c4f2a0-5b1e-4a43-9a7e-2f1c0e6a0b11&labels[team/app]=android", "name=agent-thread"] do
        assert %{"sandboxes" => []} =
                 conn |> get("/api/accounts/#{account.name}/sandboxes?#{query}") |> json_response(:ok)
      end

      assert %{"code" => "name_taken", "message" => message} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes", %{name: "agent-thread.1"})
               |> json_response(:conflict)

      assert message =~ id

      for body <- [%{name: "-leading"}, %{name: "has space"}, %{labels: %{"-key" => "v"}}, %{labels: %{"k" => 1}}] do
        assert %{"message" => _} =
                 conn |> post(~p"/api/accounts/#{account.name}/sandboxes", body) |> json_response(:bad_request)
      end

      # A deleted sandbox gives its name back.
      Repo.update_all(from(s in Sandbox, where: s.id == ^id), set: [state: :deleted])

      assert %{"name" => "agent-thread.1"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes", %{name: "agent-thread.1"})
               |> json_response(:created)
    end

    test "names a sandbox whose creator chose no name", %{conn: conn, account: account} do
      stub(Capacity, :place, fn _sandbox -> {:ok, "node-a"} end)
      stub(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{"template_tag" => "sha-1"}} end)

      names =
        for _ <- 1..2 do
          assert %{"id" => id, "name" => name} =
                   conn |> post(~p"/api/accounts/#{account.name}/sandboxes", %{}) |> json_response(:created)

          assert name =~ ~r/\A[a-z]+-[a-z]+\z/

          assert %{"sandboxes" => [%{"id" => ^id}]} =
                   conn |> get("/api/accounts/#{account.name}/sandboxes?name=#{name}") |> json_response(:ok)

          name
        end

      assert names == Enum.uniq(names)
    end

    test "two sandboxes of an account cannot hold one name even when their creates race", %{account: account} do
      sandbox_fixture(account: account, name: "taken")

      assert {:error, %Ecto.Changeset{errors: [name: {"is taken", _}]}} =
               %Sandbox{}
               |> Sandbox.create_changeset(%{
                 account_id: account.id,
                 template: "default",
                 vcpus: 2,
                 memory_mb: 4096,
                 workspace_gb: 10,
                 name: "taken"
               })
               |> Repo.insert()
    end

    test "lists one filtered page with each sandbox's dashboard status", %{conn: conn, account: account} do
      now = DateTime.utc_now()
      idle = sandbox_fixture(account: account, state: :running, inserted_at: DateTime.add(now, -3, :minute))

      active =
        sandbox_fixture(
          account: account,
          state: :running,
          residency_work_id: "w-1",
          inserted_at: DateTime.add(now, -2, :minute)
        )

      failed =
        sandbox_fixture(
          account: account,
          state: :error,
          vcpus: 4,
          memory_mb: 8192,
          inserted_at: DateTime.add(now, -1, :minute)
        )

      sandbox_fixture(state: :running)

      assert %{
               "sandboxes" => [%{"id" => failed_id, "status" => "failed"}, %{"id" => active_id, "status" => "active"}],
               "pagination_metadata" => %{"total_count" => 3, "total_pages" => 2, "has_next_page" => true}
             } = conn |> get(~p"/api/accounts/#{account.name}/sandboxes?page_size=2") |> json_response(:ok)

      assert {failed_id, active_id} == {failed.id, active.id}

      assert %{"sandboxes" => [%{"id" => idle_id, "status" => "idle"}]} =
               conn |> get(~p"/api/accounts/#{account.name}/sandboxes?page=2&page_size=2") |> json_response(:ok)

      assert idle_id == idle.id

      assert %{
               "sandboxes" => [%{"id" => ^idle_id}, %{"id" => ^active_id}],
               "pagination_metadata" => %{"total_count" => 2}
             } =
               conn
               |> get(~p"/api/accounts/#{account.name}/sandboxes?vcpus=2&sort_order=asc")
               |> json_response(:ok)

      assert %{"sandboxes" => [%{"id" => ^failed_id}]} =
               conn |> get(~p"/api/accounts/#{account.name}/sandboxes?status=failed") |> json_response(:ok)

      by_identifier =
        [failed, active, idle]
        |> Enum.sort_by(&(&1.amp_orb_id || &1.anthropic_session_id || &1.id))
        |> Enum.map(& &1.id)

      assert by_identifier ==
               conn
               |> get(~p"/api/accounts/#{account.name}/sandboxes?sort_by=identifier")
               |> json_response(:ok)
               |> Map.fetch!("sandboxes")
               |> Enum.map(& &1["id"])

      conn |> get(~p"/api/accounts/#{account.name}/sandboxes?status=sleeping") |> json_response(:bad_request)
      conn |> get(~p"/api/accounts/#{account.name}/sandboxes?sort_by=name") |> json_response(:bad_request)
    end

    test "queues the archive of a paused sandbox and refuses a running one", %{conn: conn, account: account} do
      paused = sandbox_fixture(account: account, state: :paused, node_name: "node-a", paused_at: DateTime.utc_now())
      running = sandbox_fixture(account: account, state: :running, node_name: "node-a")

      assert %{"id" => id, "state" => "paused"} =
               conn |> post(~p"/api/accounts/#{account.name}/sandboxes/#{paused.id}/archive") |> json_response(:accepted)

      assert_enqueued(worker: ArchiveSandboxesWorker, args: %{sandbox_id: id})

      assert conn
             |> post(~p"/api/accounts/#{account.name}/sandboxes/#{running.id}/archive")
             |> json_response(:conflict)
             |> Map.fetch!("message") =~ "running"
    end

    test "answers analytics for a range with the account's limits and validates the range", %{
      conn: conn,
      account: account
    } do
      sandbox_fixture(account: account, state: :running, vcpus: 4, memory_mb: 8192, workspace_gb: 10)
      finish = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      start = DateTime.utc_now() |> DateTime.add(-12, :hour) |> DateTime.truncate(:second) |> DateTime.to_iso8601()

      assert %{
               "bucket" => "hour",
               "vcpu_hours" => vcpu_hours,
               "memory_gib_hours" => memory_gib_hours,
               "created" => %{"count" => 0, "points" => points},
               "concurrency" => %{
                 "limits" => %{"vcpus" => 32, "memory_gb" => 64.0},
                 # A quarter vCPU per GiB guaranteed.
                 "in_use" => %{"vcpus" => 2, "memory_gb" => 8.0}
               }
             } =
               conn
               |> get(~p"/api/accounts/#{account.name}/sandboxes/analytics?start=#{start}&end=#{finish}")
               |> json_response(:ok)

      assert vcpu_hours == 0
      assert memory_gib_hours == 0
      assert length(points) in 12..13

      too_long = DateTime.utc_now() |> DateTime.add(-91, :day) |> DateTime.to_iso8601()

      conn
      |> get(~p"/api/accounts/#{account.name}/sandboxes/analytics?start=#{too_long}")
      |> json_response(:bad_request)
    end

    test "answers 503 when no node can host the sandbox", %{conn: conn, account: account} do
      stub(Capacity, :place, fn _ -> {:error, :no_node} end)

      conn = post(conn, ~p"/api/accounts/#{account.name}/sandboxes", %{})

      assert json_response(conn, :service_unavailable)["message"] =~ "No sandbox node"
      # Longer than the CLI's retry budget, so it reports the error instead of replaying the wait.
      assert get_resp_header(conn, "retry-after") == ["300"]
    end

    test "answers 503 with the reason when the sandbox's archive store is not configured",
         %{conn: conn, account: account} do
      sandbox =
        sandbox_fixture(account: account, state: :archived, archive_key: "archives/gone", archive_store: "removed-store")

      conn = delete(conn, ~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}")

      assert json_response(conn, :service_unavailable)["message"] =~ "archive can't be reached"
    end

    test "answers fleet_busy with an honest retry-after once a create has waited for room", %{
      conn: conn,
      account: account
    } do
      test_pid = self()

      stub(Capacity, :place, fn _ ->
        send(test_pid, :placed)
        {:error, :no_capacity}
      end)

      conn = post(conn, ~p"/api/accounts/#{account.name}/sandboxes", %{})

      assert %{"code" => "fleet_busy", "message" => message} = json_response(conn, :service_unavailable)
      assert message =~ "Do not retry in a loop"
      assert get_resp_header(conn, "retry-after") == ["300"]
      # It placed again while it waited instead of answering the first refusal.
      assert_received :placed
      assert_received :placed
      # The caller got no id, so a refused create leaves no failed sandbox behind.
      assert Sandboxes.list_sandboxes(account) == []
    end

    test "answers fleet_busy and account_limit at once when the caller doesn't wait for capacity", %{
      conn: conn,
      account: account
    } do
      test_pid = self()

      stub(Capacity, :place, fn _ ->
        send(test_pid, :placed)
        {:error, :no_capacity}
      end)

      busy = post(conn, ~p"/api/accounts/#{account.name}/sandboxes", %{wait_for_capacity: false})

      assert %{"code" => "fleet_busy"} = json_response(busy, :service_unavailable)
      assert_received :placed
      refute_received :placed

      {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 1, sandbox_memory_gb_limit: 1})

      limited = post(conn, ~p"/api/accounts/#{account.name}/sandboxes", %{wait_for_capacity: false})

      assert %{"code" => "account_limit"} = json_response(limited, :too_many_requests)
      # Admitted once: a waiting create records a refusal for every 2-second retry.
      assert [1] =
               Repo.all(from(r in "sandbox_limit_refusals", where: r.account_id == ^account.id, select: r.refusals))
    end

    test "tells the account's limit apart from a busy fleet", %{conn: conn, account: account} do
      {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 1, sandbox_memory_gb_limit: 1})
      reject(&Capacity.place/1)

      conn = post(conn, ~p"/api/accounts/#{account.name}/sandboxes", %{})

      assert %{"code" => "account_limit"} = json_response(conn, :too_many_requests)
      # The create already waited at the limit, so the CLI must report it instead of replaying it.
      assert get_resp_header(conn, "retry-after") == ["300"]
    end

    test "does not rate-limit creates that succeed", %{conn: conn, account: account} do
      {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 1000, sandbox_memory_gb_limit: 1000})
      stub(Capacity, :place, fn _ -> {:ok, "node-a"} end)
      stub(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

      until_next_window = 60_000 - rem(System.system_time(:millisecond), 60_000)
      if until_next_window < 10_000, do: Process.sleep(until_next_window + 50)

      for _ <- 1..12 do
        assert %{"id" => _} =
                 conn |> post(~p"/api/accounts/#{account.name}/sandboxes", %{}) |> json_response(:created)
      end
    end

    test "limits how often an account's creates are refused", %{conn: conn, account: account} do
      stub(Capacity, :place, fn _ -> {:error, :no_node} end)

      # The limit is a fixed one-minute window aligned to the clock, which a
      # burst crossing a minute boundary would split in two; start it after the
      # next boundary when one is close.
      until_next_window = 60_000 - rem(System.system_time(:millisecond), 60_000)
      if until_next_window < 10_000, do: Process.sleep(until_next_window + 50)

      for _ <- 1..10 do
        assert %{"code" => "no_node"} =
                 conn |> post(~p"/api/accounts/#{account.name}/sandboxes", %{}) |> json_response(:service_unavailable)
      end

      conn = post(conn, ~p"/api/accounts/#{account.name}/sandboxes", %{})

      assert %{"code" => "rate_limited"} = json_response(conn, :too_many_requests)
      assert [seconds] = get_resp_header(conn, "retry-after")
      assert String.to_integer(seconds) in 1..60
    end

    test "extends a sandbox's lifetime, and answers 409 for one an integration owns", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, lifetime_seconds: 7200, expires_at: DateTime.utc_now())
      orb = sandbox_fixture(account: account, amp_orb_id: "orb-1")
      reject(&Nodes.call/4)

      assert %{"lifetime_seconds" => 14_400, "expires_at" => expires_at} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/extend", %{lifetime_seconds: 14_400})
               |> json_response(:ok)

      {:ok, expires_at, 0} = DateTime.from_iso8601(expires_at)
      assert_in_delta DateTime.diff(expires_at, DateTime.utc_now()), 14_400, 5

      conn
      |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/extend", %{lifetime_seconds: 90_000})
      |> json_response(:bad_request)

      assert %{"message" => message} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{orb.id}/extend", %{})
               |> json_response(:conflict)

      assert message =~ "no lifetime"
    end

    test "answers 409 for an operation the sandbox state does not allow", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :paused)
      reject(&Nodes.call/4)

      response =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/pause")
        |> json_response(:conflict)

      assert response["message"] =~ "paused"
    end

    test "answers 502 when the node rejects the operation", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:error, "worker running"} end)

      response =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/pause")
        |> json_response(:bad_gateway)

      assert response["message"] =~ "worker running"
    end

    # A proxy such as Cloudflare replaces a 502's body, which hid why a macOS
    # host refused to pause while a port forward was open.
    test "answers 409 sandbox_busy when the node refuses to pause a busy sandbox", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")

      for refusal <- [
            "sandbox has active work",
            "sandbox has active guest work",
            "sandbox has a worker or exec running: #{sandbox.id}"
          ] do
        expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:error, refusal} end)

        assert %{"code" => "sandbox_busy", "message" => message} =
                 conn
                 |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/pause")
                 |> json_response(:conflict)

        assert message =~ "paused only once they end"
      end

      assert %{state: :running} = Repo.reload!(sandbox)
    end

    test "answers 404 for unknown or foreign sandboxes", %{conn: conn, account: account} do
      foreign = sandbox_fixture()

      conn |> get(~p"/api/accounts/#{account.name}/sandboxes/#{foreign.id}") |> json_response(:not_found)
      conn |> get(~p"/api/accounts/#{account.name}/sandboxes/not-a-uuid") |> json_response(:not_found)

      conn
      |> post(~p"/api/accounts/#{account.name}/sandboxes/#{Ecto.UUID.generate()}/exec", %{command: "ls"})
      |> json_response(:not_found)
    end

    test "validates the exec body", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      reject(&Nodes.call/4)

      conn
      |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/exec", %{})
      |> json_response(:bad_request)
    end

    test "opens a macOS sandbox's live view, and refuses a simulator's Mac", %{conn: conn, account: account} do
      stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
      # simstream already serves, so opening the view runs one status check.
      stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
      mac = sandbox_fixture(account: account, platform: :darwin, template: "macos")
      host = sandbox_fixture(account: account, platform: :darwin, template: "macos", simulator_host: true)
      linux = sandbox_fixture(account: account)

      view = conn |> post(~p"/api/accounts/#{account.name}/sandboxes/#{mac.id}/view") |> json_response(:ok)

      assert view["sandbox_id"] == mac.id
      assert view["websocket_url"] =~ ~r{^wss://[0-9a-f-]+\.ports\.example\.net/$}
      assert is_binary(view["access_token"]) and is_binary(view["stream_token"])
      assert view["dashboard_url"] =~ "/#{account.name}/sandboxes/#{mac.id}?tab=screen"

      assert %{"code" => "desktop_view_unsupported"} =
               conn |> post(~p"/api/accounts/#{account.name}/sandboxes/#{linux.id}/view") |> json_response(422)

      assert conn |> post(~p"/api/accounts/#{account.name}/sandboxes/#{host.id}/view") |> json_response(403)
    end
  end

  describe "commands" do
    # The guest's read answer: a header line, then the stdout chunk.
    defp guest_read(header, stdout) do
      fn "node-a", "exec", _args, opts ->
        opts[:on_stream].({:stdout, header <> "\n" <> stdout})
        {:ok, %{"exit_code" => 0}}
      end
    end

    defp member_conn(conn, role) do
      admin = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
      member = AccountsFixtures.user_fixture()
      :ok = Tuist.Accounts.add_user_to_organization(member, organization, role: role)
      {Authentication.put_current_user(conn, member), organization.account}
    end

    test "a member starts a command and streams its output to the exit", %{conn: conn} do
      {conn, account} = member_conn(conn, :user)
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")

      expect(Nodes, :call, fn "node-a", "exec", %{env: env}, _opts ->
        assert env["TUIST_COMMAND"] == "exec 'xcodebuild' '-scheme' 'My App'"
        {:ok, %{"exit_code" => 0}}
      end)

      assert %{"id" => id, "status" => "running"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands", %{
                 command: "xcodebuild",
                 args: ["-scheme", "My App"]
               })
               |> json_response(:accepted)

      running = Repo.get!(SandboxCommand, id)
      assert activation_events(sandbox.id) == []

      expect(Nodes, :call, guest_read("running - 6 0 -", "hello\n"))
      expect(Nodes, :call, guest_read("exited 0 12 0 -", "world\n"))

      response = get(conn, ~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands/#{id}/logs?stdout_offset=0")

      assert response.status == 200
      assert response |> get_resp_header("content-type") |> hd() =~ "application/x-ndjson"

      assert response.resp_body |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1) == [
               %{"type" => "stdout", "data" => "hello\n", "offset" => 6},
               %{"type" => "stdout", "data" => "world\n", "offset" => 12},
               %{"type" => "exit", "status" => "exited", "exit_code" => 0}
             ]

      assert %{"commands" => [%{"id" => ^id, "status" => "exited", "exit_code" => 0}]} =
               conn |> get(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands") |> json_response(:ok)

      # A watcher may already have read the running row when the stream records the exit.
      assert %SandboxCommand{status: :exited, exit_code: 0} = Commands.record(sandbox, running, :exited, 0)
      assert activation_events(sandbox.id) == [{account.id, "api"}]
    end

    test "a start that waits answers a short command's output and exit, and a long one's offsets", %{conn: conn} do
      {conn, account} = member_conn(conn, :user)
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      path = ~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands"

      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)
      # Output can arrive before the exit: the start reads again until the command ended.
      expect(Nodes, :call, guest_read("running - 6 0 -", "hello\n"))
      expect(Nodes, :call, guest_read("exited 3 12 0 -", "world\n"))

      assert %{
               "status" => "exited",
               "exit_code" => 3,
               "stdout" => "hello\nworld\n",
               "stdout_offset" => 12,
               "stderr_offset" => 0,
               "complete" => true
             } = conn |> post(path, %{command: "true", wait_seconds: 5}) |> json_response(:accepted)

      # A command that is still running past the wait answers what it printed and where to continue.
      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)
      expect(Nodes, :call, guest_read("running - 4 0 -", "abc\n"))
      # The guest's read waits out the second before it answers nothing new.
      expect(Nodes, :call, fn node, op, args, opts ->
        Process.sleep(1_000)
        guest_read("running - 4 0 -", "").(node, op, args, opts)
      end)

      assert %{"status" => "running", "stdout" => "abc\n", "stdout_offset" => 4, "complete" => false} =
               conn |> post(path, %{command: "sleep 60", wait_seconds: 1}) |> json_response(:accepted)

      # Without a wait, the start answers at once without reading.
      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)
      refute conn |> post(path, %{command: "true"}) |> json_response(:accepted) |> Map.has_key?("stdout")
    end

    test "failed API commands and successful internal commands do not count as activation", %{
      conn: conn,
      account: account
    } do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      {id, _env} = command_env(conn, account, sandbox, %{command: "false"})
      assert %SandboxCommand{exit_code: 1} = Commands.record(sandbox, Repo.get!(SandboxCommand, id), :exited, 1)

      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)
      assert {:ok, %{id: id}} = Commands.start(Repo.reload!(sandbox), %{command: "true"})
      assert %SandboxCommand{exit_code: 0} = Commands.record(sandbox, Repo.get!(SandboxCommand, id), :exited, 0)

      assert activation_events(sandbox.id) == []
    end

    # The environment the next command launches with.
    defp command_env(conn, account, sandbox, body) do
      test = self()

      expect(Nodes, :call, fn "node-a", "exec", %{env: env}, _opts ->
        send(test, {:env, env})
        {:ok, %{"exit_code" => 0}}
      end)

      %{"id" => id} =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands", body)
        |> json_response(:accepted)

      assert_received {:env, env}
      {id, env}
    end

    defp exchange(token) do
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> post(~p"/api/auth/oidc/token", %{token: token})
    end

    test "a member's command signs in to the account's cache while it runs", %{conn: conn} do
      {conn, account} = member_conn(conn, :user)
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")

      {id, env} = command_env(conn, account, sandbox, %{command: "tuist cache", timeout_ms: 600_000})

      assert env["TUIST_URL"] == Environment.app_url()
      assert "tuist-sandbox-" <> _ = token = env["TUIST_OIDC_TOKEN"]
      refute inspect(Repo.get!(SandboxCommand, id)) =~ token

      response = token |> exchange() |> json_response(:ok)
      {:ok, claims} = Tuist.Guardian.decode_and_verify(response["access_token"])
      assert claims["sub"] == to_string(account.id)
      assert claims["scopes"] == ["ci"]
      assert claims["all_projects"] == true
      # Never past the command's deadline.
      assert response["expires_in"] in 590..601

      # A forged or altered token is refused.
      assert token |> String.slice(0..-2//1) |> exchange() |> json_response(:unauthorized)

      # Once the command ended, its token no longer exchanges.
      SandboxCommand |> Repo.get!(id) |> Ecto.Changeset.change(status: :exited) |> Repo.update!()
      assert token |> exchange() |> json_response(:unauthorized)

      # Variables the caller sends win.
      {_id, env} = command_env(conn, account, Repo.reload!(sandbox), %{command: "true", env: %{"TUIST_URL" => "x"}})
      assert env["TUIST_URL"] == "x"
      assert env["TUIST_OIDC_TOKEN"] != token
    end

    test "a repository Mac's background boot signs its creator in and starts the compilation cache proxy", %{
      conn: conn
    } do
      {conn, account} = member_conn(conn, :user)
      member = Authentication.authenticated_subject(conn)

      sandbox =
        sandbox_fixture(
          account: account,
          state: :running,
          node_name: "node-a",
          platform: :darwin,
          repository: "tuist/tuist"
        )

      test = self()

      stub(Capacity, :admit_turn, fn _sandbox, fun -> fun.() end)
      stub(Sandboxes, :hold_host_residency, fn _sandbox, _residency -> :ok end)

      stub(Sandboxes, :exec_running, fn _sandbox, _argv, opts ->
        send(test, {:env, opts[:env]})
        {:ok, %{exit_code: 0}}
      end)

      # The proxy's agent exited at login without a session, so the command
      # stores one from its creator's cache access and then starts the agent.
      assert {:ok, _command} = Devices.boot_in_background(sandbox, member)
      assert_received {:env, env}
      assert "tuist-sandbox-" <> _ = token = env["TUIST_OIDC_TOKEN"]
      # It generates the project from source, as the snapshot's build did.
      assert env["TUIST_GENERATE_CACHE_PROFILE"] == "none"
      {:ok, claims} = Tuist.Guardian.decode_and_verify(json_response(exchange(token), :ok)["access_token"])
      assert claims["sub"] == to_string(account.id)
      assert claims["scopes"] == ["ci"]

      assert env["TUIST_COMMAND"] =~
               ~r/"\$tuist" auth token .*launchctl kickstart "gui\/\$\(id -u\)\/tuist.cas-proxy".*xcrun simctl boot/s

      # A Mac created for no repository gets no credential.
      bare = sandbox_fixture(account: account, state: :running, node_name: "node-a", platform: :darwin)
      assert {:ok, _command} = Devices.boot_in_background(bare, member)
      assert_received {:env, env}
      refute Map.has_key?(env, "TUIST_OIDC_TOKEN")
      refute Map.has_key?(env, "TUIST_GENERATE_CACHE_PROFILE")
    end

    test "a command's credential is never broader than its starter's cache access", %{conn: conn} do
      {member, account} = member_conn(conn, :user)
      {:ok, account} = Tuist.Accounts.update_account(account, %{cache_write_policy: :tokens_only})

      # Each caller starts its command in a sandbox it created, whose guest
      # holds what its creator's commands get (`CommandCredentials.creator_grant/2`).
      created_by = fn conn ->
        grant = CommandCredentials.creator_grant(Authentication.authenticated_subject(conn), account)
        sandbox_fixture(account: account, state: :running, node_name: "node-a", guest_grant: grant)
      end

      sandbox = created_by.(member)

      # Members of an account whose cache only tokens write only read it.
      {_id, env} = command_env(member, account, sandbox, %{command: "true"})

      {:ok, claims} =
        env["TUIST_OIDC_TOKEN"]
        |> exchange()
        |> json_response(:ok)
        |> then(&Tuist.Guardian.decode_and_verify(&1["access_token"]))

      assert claims["scopes"] == ["account:cache:read", "project:cache:read"]

      # A token without cache access gets the environment but no credential.
      # Each caller gets its own sandbox: a guest one caller's credential
      # reached is closed to callers with less (see "repository Macs").
      sandboxes_only = token_conn(account, ["account:sandboxes:write"])
      {_id, env} = command_env(sandboxes_only, account, created_by.(sandboxes_only), %{command: "true"})
      assert env["TUIST_URL"]
      refute Map.has_key?(env, "TUIST_OIDC_TOKEN")

      # A token keeps its own projects and the CI scopes it holds, never the sandboxes scope.
      project_token =
        build_conn()
        |> assign(:current_subject, %AuthenticatedAccount{
          account: account,
          scopes: ["account:sandboxes:write", "account:cache:write", "project:cache:write"],
          all_projects: false,
          project_ids: [42]
        })
        |> put_req_header("content-type", "application/json")

      {_id, env} = command_env(project_token, account, created_by.(project_token), %{command: "true"})

      {:ok, claims} =
        env["TUIST_OIDC_TOKEN"]
        |> exchange()
        |> json_response(:ok)
        |> then(&Tuist.Guardian.decode_and_verify(&1["access_token"]))

      assert claims["scopes"] == ["account:cache:write", "project:cache:write"]
      assert claims["project_ids"] == [42]
      refute claims["all_projects"]
    end

    test "a member's command gets only the CI scopes their role allows", %{conn: conn} do
      {conn, account} = member_conn(conn, :user)
      edit_user_role(account, &(&1 -- ~w(project:runs:write project:runs:read_session project:previews:delete)))
      grant = CommandCredentials.creator_grant(Authentication.authenticated_subject(conn), account)
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a", guest_grant: grant)

      {_id, env} = command_env(conn, account, sandbox, %{command: "true"})
      response = env["TUIST_OIDC_TOKEN"] |> exchange() |> json_response(:ok)
      {:ok, claims} = Tuist.Guardian.decode_and_verify(response["access_token"])

      # `project:previews:write` also lets a token delete previews.
      assert Enum.sort(claims["scopes"]) ==
               ~w(account:cache:write project:builds:write project:bundles:write project:cache:write project:tests:write)

      # A token issued to the member is held to their role too.
      issued = %AuthenticatedAccount{
        account: account,
        scopes: ["ci"],
        all_projects: true,
        issued_by: Authentication.authenticated_subject(conn)
      }

      assert Enum.sort(CommandCredentials.creator_grant(issued, account)["scopes"]) == Enum.sort(claims["scopes"])
    end

    test "an administrator's command in an agent's sandbox gets no Tuist credential", %{conn: conn, account: account} do
      environment = agent_environment_fixture(account: account)

      sandbox =
        sandbox_fixture(account: account, state: :running, node_name: "node-a", agent_environment_id: environment.id)

      {_id, env} = command_env(conn, account, sandbox, %{command: "true"})
      refute Map.has_key?(env, "TUIST_OIDC_TOKEN")
      refute Map.has_key?(env, "TUIST_URL")
    end

    @tag :tmp_dir
    test "refuses a working directory missing in the sandbox with 400", %{conn: conn, account: account, tmp_dir: home} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      missing = Path.join(home, "does-not-exist")

      # Runs the real start script. The guest agent cannot start a process in
      # a missing directory, so the exec itself must run in the workspace.
      expect(Nodes, :call, fn "node-a", "exec", %{cmd: ["/bin/bash", "-c", script], cwd: cwd, env: env}, _opts ->
        assert cwd == Sandboxes.workspace(sandbox)
        {_output, code} = System.cmd("/bin/bash", ["-c", script], env: Map.put(env, "HOME", home), cd: home)
        {:ok, %{"exit_code" => code}}
      end)

      assert %{"message" => message} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands", %{
                 command: "true",
                 cwd: missing
               })
               |> json_response(:bad_request)

      assert message =~ missing

      assert conn |> get(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands") |> json_response(:ok) == %{
               "commands" => []
             }

      refute File.exists?(Path.join(home, ".cache"))
    end

    # A node's connection as `TuistWeb.SandboxNodeWebSock` runs it, without
    # the network: the process says hello, takes the commands `Nodes.call/4`
    # routes to it and answers exec reads with `reads`, each a guest read's
    # output or `{:drop, reads}`, which ends the connection the way a host
    # agent restart does and connects again half a second later to answer
    # `reads`.
    defp node_connection(node_name, reads, test \\ self()) do
      {:ok, pid} =
        Task.start(fn ->
          {:ok, state} = SandboxNodeWebSock.init(%{node_name: node_name})
          hello = %{"type" => "hello", "node" => node_name, "templates" => [], "sandboxes" => []}
          {:ok, state} = SandboxNodeWebSock.handle_in({JSON.encode!(hello), [opcode: :text]}, state)
          serve_node(state, node_name, reads, test)
        end)

      pid
    end

    defp serve_node(state, node_name, reads, test) do
      receive do
        message ->
          case SandboxNodeWebSock.handle_info(message, state) do
            {:push, {:text, frame}, state} ->
              %{"id" => id, "args" => args} = JSON.decode!(frame)
              read? = Map.has_key?(args["env"] || %{}, "TUIST_STDOUT_OFFSET")

              case reads do
                [{:drop, next} | _rest] when read? ->
                  SandboxNodeWebSock.terminate({:error, :closed}, state)
                  send(test, {:node_dropped, args["env"]})
                  Process.sleep(500)
                  node_connection(node_name, next, test)

                [output | rest] when read? ->
                  send(test, {:node_read, args["env"]})
                  stream = %{"type" => "stream", "id" => id, "stream" => "stdout", "data_b64" => Base.encode64(output)}
                  {:ok, state} = SandboxNodeWebSock.handle_in({JSON.encode!(stream), [opcode: :text]}, state)
                  serve_node(answer(state, id), node_name, rest, test)

                _other ->
                  serve_node(answer(state, id), node_name, reads, test)
              end

            {:stop, _reason, _close, state} ->
              SandboxNodeWebSock.terminate(:normal, state)

            {:ok, state} ->
              serve_node(state, node_name, reads, test)
          end
      end
    end

    # Presence converges asynchronously.
    defp eventually(fun, attempts \\ 50) do
      cond do
        fun.() -> true
        attempts == 0 -> false
        true -> Process.sleep(10) && eventually(fun, attempts - 1)
      end
    end

    defp answer(state, id) do
      result = %{"type" => "result", "id" => id, "ok" => true, "data" => %{"exit_code" => 0}}
      {:ok, state} = SandboxNodeWebSock.handle_in({JSON.encode!(result), [opcode: :text]}, state)
      state
    end

    test "keeps streaming across the node reconnecting", %{conn: conn, account: account} do
      stub(Sandboxes, :reconcile_node_report, fn _node, _report -> :ok end)
      node_name = "node-#{System.unique_integer([:positive])}"
      sandbox = sandbox_fixture(account: account, state: :running, node_name: node_name)
      # The host agent restarts during the second read and connects again.
      node_connection(node_name, ["running - 6 0 -\nhello\n", {:drop, ["exited 0 12 0 -\nworld\n"]}])
      assert eventually(fn -> Nodes.connected?(node_name) end)

      %{"id" => id} =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands", %{command: "sleep", args: ["600"]})
        |> json_response(:accepted)

      response = get(conn, ~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands/#{id}/logs")

      assert response.resp_body |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1) == [
               %{"type" => "stdout", "data" => "hello\n", "offset" => 6},
               %{"type" => "stdout", "data" => "world\n", "offset" => 12},
               %{"type" => "exit", "status" => "exited", "exit_code" => 0}
             ]

      assert_received {:node_dropped, %{"TUIST_STDOUT_OFFSET" => "6"}}
      assert_received {:node_read, %{"TUIST_STDOUT_OFFSET" => "6"}}
    end

    test "ends the stream quietly when a later read fails after the client went away", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)

      %{"id" => id} =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands", %{command: "sleep", args: ["600"]})
        |> json_response(:accepted)

      expect(Nodes, :call, guest_read("running - 0 0 -", ""))
      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:error, "connection reset"} end)
      # Writing the error line finds the client's socket closed.
      expect(Plug.Adapters.Test.Conn, :chunk, fn _state, _body -> {:error, :closed} end)

      response = get(conn, ~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands/#{id}/logs")

      assert response.status == 200
      assert response.state == :chunked
    end

    test "streams 404 as a plain status for an unknown command", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      reject(&Nodes.call/4)

      conn
      |> get(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands/#{Ecto.UUID.generate()}/logs")
      |> json_response(:not_found)
    end

    test "reading, driving and uploading to a sandbox's commands log their caller", %{conn: conn} do
      {conn, account} = member_conn(conn, :user)
      member = conn.assigns.current_user
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      stub(Nodes, :call, fn _node, _op, _args, _opts -> {:error, :not_connected} end)
      Logger.put_module_level(Sandboxes, :info)
      command = Ecto.UUID.generate()
      # Other async tests log too, and their warnings name paths such as
      # /var/run/secrets, so the stdin must be text only it could log.
      stdin = "stdin-#{Ecto.UUID.generate()}"

      for {kind, method, path, body} <- [
            {"list commands", :get, "commands", %{}},
            {"show command", :get, "commands/#{command}", %{}},
            {"stream command logs", :get, "commands/#{command}/logs", %{}},
            {"write command stdin", :post, "commands/#{command}/stdin", %{data: Base.encode64(stdin)}},
            {"cancel command", :post, "commands/#{command}/cancel", %{}},
            {"create upload", :post, "uploads", %{}}
          ] do
        log =
          capture_log([level: :info], fn ->
            conn
            |> put_req_header("content-type", "application/json")
            |> dispatch(@endpoint, method, "/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/#{path}", body)
          end)

        assert log =~ "sandboxes: #{kind} in #{sandbox.id} of account #{account.id} by user #{member.id}"
        refute log =~ stdin
      end
    end

    # Every request that reaches inside a sandbox: runs a command in it,
    # reads or drives one, hands it files, or changes or reads what it reaches.
    defp guest_requests(sandbox) do
      command = Ecto.UUID.generate()

      [
        {:post, "#{sandbox.id}/exec", %{command: "cat /proc/*/environ"}},
        {:get, "#{sandbox.id}/ports/3200/connect", %{}},
        {:get, "#{sandbox.id}/ports/3200/tunnel", %{}},
        {:post, "#{sandbox.id}/commands", %{command: "env"}},
        {:get, "#{sandbox.id}/commands", %{}},
        {:get, "#{sandbox.id}/commands/#{command}", %{}},
        {:get, "#{sandbox.id}/commands/#{command}/logs", %{}},
        {:post, "#{sandbox.id}/commands/#{command}/stdin", %{data: Base.encode64("x")}},
        {:post, "#{sandbox.id}/commands/#{command}/cancel", %{}},
        {:post, "#{sandbox.id}/uploads", %{}},
        {:put, "#{sandbox.id}/files?path=/etc/hosts", "127.0.0.1 tuist.dev"},
        {:get, "#{sandbox.id}/files?path=/etc/hosts", %{}},
        {:put, "#{sandbox.id}/egress", %{egress: nil}},
        {:delete, "#{sandbox.id}/egress", %{}},
        {:get, "#{sandbox.id}/egress/log", %{}}
      ]
    end

    defp assert_guest_forbidden(conn, account, sandbox) do
      for {method, path, body} <- guest_requests(sandbox) do
        content_type = if is_binary(body), do: "application/octet-stream", else: "application/json"
        conn = put_req_header(conn, "content-type", content_type)
        response = dispatch(conn, @endpoint, method, "/api/accounts/#{account.name}/sandboxes/#{path}", body)
        assert %{"code" => "forbidden"} = json_response(response, :forbidden), "#{method} #{path}"
      end
    end

    # Integration sandboxes: a Claude Code session's, whose runner holds the
    # session's work order, and an Amp Orb's, with someone's checkout.
    defp integration_sandboxes(account) do
      environment = agent_environment_fixture(account: account, kind: :claude_code, anthropic_environment_id: "ccpool_01")

      session =
        sandbox_fixture(
          account: account,
          state: :running,
          node_name: "node-a",
          agent_environment_id: environment.id,
          anthropic_session_id: "session-1"
        )

      orb = sandbox_fixture(account: account, state: :running, node_name: "node-a", amp_orb_id: "orb-1")
      {environment, [session, orb]}
    end

    test "a member reaches inside only plain sandboxes, and still manages an agent's or an Orb's", %{conn: conn} do
      {conn, account} = member_conn(conn, :user)
      {environment, sandboxes} = integration_sandboxes(account)

      paused =
        sandbox_fixture(
          account: account,
          state: :paused,
          paused_at: DateTime.utc_now(),
          agent_environment_id: environment.id
        )

      reject(&Nodes.call/4)

      for sandbox <- sandboxes do
        assert_guest_forbidden(conn, account, sandbox)
        id = sandbox.id
        assert %{"id" => ^id} = conn |> get(~p"/api/accounts/#{account.name}/sandboxes/#{id}") |> json_response(:ok)
      end

      assert %{"id" => paused_id} =
               conn |> post(~p"/api/accounts/#{account.name}/sandboxes/#{paused.id}/archive") |> json_response(:accepted)

      assert_enqueued(worker: ArchiveSandboxesWorker, args: %{sandbox_id: paused_id})
      conn |> get(~p"/api/accounts/#{account.name}/sandboxes/analytics") |> json_response(:ok)
      conn |> get(~p"/api/accounts/#{account.name}/sandboxes/agent-environments") |> json_response(:forbidden)
    end

    # Simulators bill per simulator, not their Mac, so a command there would
    # be a whole Mac at a simulator's price.
    test "not even an administrator reaches inside a simulator's Mac", %{conn: conn, account: account} do
      host =
        sandbox_fixture(account: account, platform: :darwin, state: :running, node_name: "node-a", simulator_host: true)

      reject(&Nodes.call/4)

      assert_guest_forbidden(conn, account, host)

      for {method, path} <- [get: "ports", put: "ports/3400", delete: "ports/3400"] do
        response = dispatch(conn, @endpoint, method, "/api/accounts/#{account.name}/sandboxes/#{host.id}/#{path}", %{})
        assert %{"code" => "forbidden"} = json_response(response, :forbidden), "#{method} #{path}"
      end

      assert %{"message" => message} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{host.id}/exec", %{command: "uname"})
               |> json_response(:forbidden)

      assert message =~ "hosts cloud simulators"
    end

    test "an administrator runs commands in an agent's sandbox, and the log names who did", %{
      conn: conn,
      account: account,
      user: user
    } do
      {_environment, [session, _orb]} = integration_sandboxes(account)
      Logger.put_module_level(Sandboxes, :info)

      expect(Nodes, :call, fn "node-a", "exec", %{cmd: ["/bin/bash", "-lc", "echo secret"]}, _opts ->
        {:ok, %{"exit_code" => 0}}
      end)

      log =
        capture_log([level: :info], fn ->
          conn
          |> post(~p"/api/accounts/#{account.name}/sandboxes/#{session.id}/exec", %{command: "echo secret"})
          |> json_response(:ok)
        end)

      assert log =~ "sandboxes: exec in #{session.id} of account #{account.id} by user #{user.id}"
      refute log =~ "echo secret"
      assert activation_events(session.id) == []
    end

    test "a member allowed to change sandbox settings reaches inside no more sandboxes", %{conn: conn} do
      {conn, account} = member_conn(conn, :user)
      member = Authentication.authenticated_subject(conn)
      edit_user_role(account, &["account:sandbox_settings:write" | &1])
      # Members only read this cache, so a sandbox whose guest writes it is closed to them.
      {:ok, account} = Tuist.Accounts.update_account(account, %{cache_write_policy: :tokens_only})
      {_environment, sandboxes} = integration_sandboxes(account)

      wider =
        [account: account, state: :running, node_name: "node-a"]
        |> sandbox_fixture()
        |> Ecto.Changeset.change(guest_grant: %{"scopes" => ["ci"], "all_projects" => true})
        |> Repo.update!()

      reject(&Nodes.call/4)

      for sandbox <- [wider | sandboxes] do
        assert_guest_forbidden(conn, account, sandbox)
        stub(FeatureFlags, :sandboxes_enabled?, fn _ -> true end)
        assert {:error, reason} = Ports.authorize(member, sandbox)
        assert reason in [:integration_sandbox, :guest_grant_exceeded]
      end

      conn
      |> patch(~p"/api/accounts/#{account.name}/sandboxes/settings", %{creator_only_access: true})
      |> json_response(:ok)
    end

    test "a viewer cannot run commands", %{conn: conn} do
      {conn, account} = member_conn(conn, :viewer)
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      reject(&Nodes.call/4)

      conn
      |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands", %{command: "true"})
      |> json_response(:forbidden)
    end

    test "an account token with the sandboxes write scope creates, runs commands in and deletes a sandbox", %{
      account: account
    } do
      conn = token_conn(account, ["account:sandboxes:write"])
      stub(Capacity, :place, fn %{template: "default"} -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{"template_tag" => "sha-1"}} end)

      assert %{"id" => id, "state" => "running"} =
               conn |> post(~p"/api/accounts/#{account.name}/sandboxes", %{}) |> json_response(:created)

      assert %{"sandboxes" => [%{"id" => ^id}]} =
               conn |> get(~p"/api/accounts/#{account.name}/sandboxes") |> json_response(:ok)

      assert %{"id" => ^id} = conn |> get(~p"/api/accounts/#{account.name}/sandboxes/#{id}") |> json_response(:ok)

      expect(Nodes, :call, fn "node-a", "exec", %{cmd: ["/bin/bash", "-lc", "echo hi"]}, opts ->
        opts[:on_stream].({:stdout, "hi\n"})
        {:ok, %{"exit_code" => 0}}
      end)

      assert %{"exit_code" => 0, "stdout" => "hi\n"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{id}/exec", %{command: "echo hi"})
               |> json_response(:ok)

      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)

      assert %{"id" => command_id, "status" => "running"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{id}/commands", %{command: "xcodebuild"})
               |> json_response(:accepted)

      assert %{"commands" => [%{"id" => ^command_id}]} =
               conn |> get(~p"/api/accounts/#{account.name}/sandboxes/#{id}/commands") |> json_response(:ok)

      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)
      conn |> delete(~p"/api/accounts/#{account.name}/sandboxes/#{id}") |> response(:no_content)
      assert Repo.get(Sandbox, id) == nil
    end

    test "an account token, such as one a Claude Code session or an Orb exchanged, cannot reach inside integration sandboxes",
         %{account: account} do
      # The grant `OIDCController` gives a Claude Code session or an Amp Orb.
      conn =
        build_conn()
        |> assign(:current_subject, %AuthenticatedAccount{
          account: account,
          scopes: ["ci", "account:sandboxes:write"],
          all_projects: true
        })
        |> put_req_header("content-type", "application/json")

      {_environment, sandboxes} = integration_sandboxes(account)
      reject(&Nodes.call/4)

      for sandbox <- sandboxes do
        assert_guest_forbidden(conn, account, sandbox)
        id = sandbox.id
        assert %{"id" => ^id} = conn |> get(~p"/api/accounts/#{account.name}/sandboxes/#{id}") |> json_response(:ok)
      end

      conn |> get(~p"/api/accounts/#{account.name}/sandboxes/analytics") |> json_response(:ok)
      conn |> get(~p"/api/accounts/#{account.name}/sandboxes/agent-environments") |> json_response(:forbidden)
    end

    test "tells the caller whether they created a sandbox a name finds", %{conn: conn} do
      organization = AccountsFixtures.organization_fixture(preload: [:account])
      account = organization.account
      [creator, other] = for _ <- 1..2, do: AccountsFixtures.user_fixture()
      for member <- [creator, other], do: :ok = Tuist.Accounts.add_user_to_organization(member, organization, role: :user)

      token_subject = fn attrs ->
        token = AccountsFixtures.account_token_fixture(account: account, scopes: ["account:sandboxes:write"])
        struct!(%AuthenticatedAccount{account: account, scopes: ["account:sandboxes:write"], token_id: token.id}, attrs)
      end

      as = fn
        %AuthenticatedAccount{} = subject ->
          build_conn() |> assign(:current_subject, subject) |> put_req_header("content-type", "application/json")

        user ->
          Authentication.put_current_user(conn, user)
      end

      stub(Capacity, :place, fn _attrs -> {:ok, "node-a"} end)
      stub(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{"template_tag" => "sha-1"}} end)

      base = "/api/accounts/#{account.name}/sandboxes"
      [token, other_token] = [token_subject.(%{}), token_subject.(%{})]
      creators_token = token_subject.(%{issued_by: creator})
      sandbox_fixture(account: account, name: "nobodys")

      for {subject, name} <- [{creator, "by-user"}, {token, "by-token"}] do
        assert %{"created_by_me" => true} = subject |> as.() |> post(base, %{name: name}) |> json_response(:created)
      end

      for {name, creators} <- [{"by-user", [creator, creators_token]}, {"by-token", [token]}, {"nobodys", []}],
          subject <- [creator, creators_token, other, token, other_token] do
        mine? = subject in creators

        assert %{"sandboxes" => [%{"id" => id, "created_by_me" => ^mine?}]} =
                 subject |> as.() |> get("#{base}?name=#{name}") |> json_response(:ok)

        assert %{"created_by_me" => ^mine?} = subject |> as.() |> get("#{base}/#{id}") |> json_response(:ok)
      end
    end

    test "with creator-only access, only a sandbox's creator reaches inside it, while everyone still manages it", %{
      conn: conn
    } do
      admin = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
      account = organization.account
      [creator, other] = for _ <- 1..2, do: AccountsFixtures.user_fixture()

      for member <- [creator, other] do
        :ok = Tuist.Accounts.add_user_to_organization(member, organization, role: :user)
      end

      as = fn user -> Authentication.put_current_user(conn, user) end
      settings = ~p"/api/accounts/#{account.name}/sandboxes/settings"

      creator |> as.() |> patch(settings, %{creator_only_access: true}) |> json_response(:forbidden)

      assert %{"creator_only_access" => true, "member_limit_enabled" => false} =
               admin |> as.() |> patch(settings, %{creator_only_access: true}) |> json_response(:ok)

      stub(Capacity, :place, fn _attrs -> {:ok, "node-a"} end)
      stub(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{"template_tag" => "sha-1"}} end)

      create = fn conn -> conn |> post(~p"/api/accounts/#{account.name}/sandboxes", %{}) |> json_response(:created) end
      exec = fn conn, id -> post(conn, ~p"/api/accounts/#{account.name}/sandboxes/#{id}/exec", %{command: "true"}) end

      %{"id" => id} = creator |> as.() |> create.()
      sandbox = Repo.get!(Sandbox, id)

      for user <- [other, admin] do
        assert_guest_forbidden(as.(user), account, sandbox)

        assert %{"id" => ^id} =
                 user |> as.() |> get(~p"/api/accounts/#{account.name}/sandboxes/#{id}") |> json_response(:ok)

        assert {:error, :creator_only} = Ports.authorize(user, sandbox)
      end

      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)
      assert %{"exit_code" => 0} = creator |> as.() |> exec.(id) |> json_response(:ok)
      creator |> as.() |> get(~p"/api/accounts/#{account.name}/sandboxes/#{id}/egress/log") |> json_response(:ok)

      # A shared account token is its own creator: the token that made the
      # sandbox reaches inside, another token of the account does not.
      [token, other_token] =
        for _ <- 1..2, do: AccountsFixtures.account_token_fixture(account: account, scopes: ["account:sandboxes:write"])

      token_conn = fn %{id: token_id} ->
        build_conn()
        |> assign(:current_subject, %AuthenticatedAccount{
          account: account,
          scopes: ["account:sandboxes:write"],
          token_id: token_id
        })
        |> put_req_header("content-type", "application/json")
      end

      %{"id" => token_sandbox_id} = token |> token_conn.() |> create.()

      assert %Sandbox{created_by_user_id: nil, created_by_account_token_id: token_id} =
               Repo.get!(Sandbox, token_sandbox_id)

      assert token_id == token.id

      assert %{"code" => "forbidden"} =
               other_token |> token_conn.() |> exec.(token_sandbox_id) |> json_response(:forbidden)

      assert %{"code" => "forbidden"} = admin |> as.() |> exec.(token_sandbox_id) |> json_response(:forbidden)

      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)
      assert %{"exit_code" => 0} = token |> token_conn.() |> exec.(token_sandbox_id) |> json_response(:ok)

      # Off again, every member reaches inside, as before.
      admin |> as.() |> patch(settings, %{creator_only_access: false}) |> json_response(:ok)
      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)
      assert %{"exit_code" => 0} = other |> as.() |> exec.(id) |> json_response(:ok)

      # Members and admins still delete what they can't reach inside.
      admin |> as.() |> patch(settings, %{creator_only_access: true}) |> json_response(:ok)
      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)
      other |> as.() |> delete(~p"/api/accounts/#{account.name}/sandboxes/#{id}") |> response(:no_content)
    end

    test "a member creates an upload, which is deleted once its URLs expire", %{conn: conn} do
      {conn, account} = member_conn(conn, :user)
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      other_sandbox = sandbox_fixture(state: :running, node_name: "node-a")
      prefix = "sandbox-uploads/#{account.id}/#{sandbox.id}/"
      reject(&Nodes.call/4)

      expect(Tuist.Storage, :generate_upload_url, fn key, %{id: account_id}, [expires_in: 3600] ->
        assert account_id == account.id
        assert String.starts_with?(key, prefix)
        "https://storage/#{key}?put"
      end)

      expect(Tuist.Storage, :generate_download_url, fn key, _account, [expires_in: 3600] ->
        "https://storage/#{key}?get"
      end)

      assert %{
               "upload_url" => "https://storage/" <> upload,
               "download_url" => "https://storage/" <> download,
               "expires_at" => expires_at
             } =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/uploads")
               |> json_response(:ok)

      # Whole seconds: the CLI's generated client fails to decode fractional ones.
      assert expires_at =~ ~r/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/

      key = String.trim_trailing(upload, "?put")
      assert download == key <> "?get"
      assert [%Oban.Job{args: args, scheduled_at: scheduled_at}] = all_enqueued(worker: DeleteUploadWorker)
      assert args == %{"account_id" => account.id, "key" => key}
      assert DateTime.diff(scheduled_at, DateTime.utc_now()) > 3600

      expect(Tuist.Storage, :delete_object, fn ^key, %{id: account_id} when account_id == account.id -> :ok end)
      assert :ok = perform_job(DeleteUploadWorker, args)

      conn
      |> post(~p"/api/accounts/#{account.name}/sandboxes/#{other_sandbox.id}/uploads")
      |> json_response(:not_found)
    end

    test "a member writes a file: the bytes reach the guest through one storage object, deleted after", %{conn: conn} do
      {conn, account} = member_conn(conn, :user)
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      # Not UTF-8, so a body decoded as text would not survive.
      content = <<0, 255, 254>> <> :crypto.strong_rand_bytes(300_000)
      stub(Tuist.Storage, :generate_upload_url, fn key, _account, _opts -> "https://storage/#{key}?put" end)
      stub(Tuist.Storage, :generate_download_url, fn key, _account, _opts -> "https://storage/#{key}?get" end)

      expect(Tuist.Storage, :upload_file, fn source, key, %{id: account_id} when account_id == account.id ->
        assert File.read!(source) == content
        send(self(), {:uploaded, key})
        {:ok, %{}}
      end)

      expect(Nodes, :call, fn "node-a", "exec", %{cmd: ["/bin/bash", "-c", _script], env: env}, opts ->
        send(self(), {:exec_env, env})
        opts[:on_stream].({:stdout, "  300003\n"})
        {:ok, %{"exit_code" => 0}}
      end)

      expect(Tuist.Storage, :delete_object, fn key, _account ->
        send(self(), {:deleted, key})
        :ok
      end)

      assert conn
             |> put_req_header("content-type", "application/octet-stream")
             |> put(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/files?path=out/data.bin", content)
             |> json_response(:ok) == %{"path" => "out/data.bin", "size" => 300_003}

      assert_received {:uploaded, key}
      assert_received {:exec_env, env}
      assert env == %{"TUIST_FILE_PATH" => "out/data.bin", "TUIST_FILE_URL" => "https://storage/#{key}?get"}
      assert_received {:deleted, ^key}
    end

    test "a member reads a file, streamed from the object the guest uploaded", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      stub(Tuist.Storage, :generate_upload_url, fn key, _account, _opts -> "https://storage/#{key}?put" end)
      stub(Tuist.Storage, :generate_download_url, fn key, _account, _opts -> "https://storage/#{key}?get" end)

      expect(Nodes, :call, fn "node-a", "exec", %{env: env}, opts ->
        send(self(), {:exec_env, env})
        opts[:on_stream].({:stdout, "6\n"})
        {:ok, %{"exit_code" => 0}}
      end)

      expect(Tuist.Storage, :stream_object, fn key, _account ->
        send(self(), {:streamed, key})
        [<<0, 1, 2>>, "abc"]
      end)

      expect(Tuist.Storage, :delete_object, fn key, _account ->
        send(self(), {:deleted, key})
        :ok
      end)

      response = get(conn, ~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/files?path=/etc/hosts")

      assert response.status == 200
      assert response.resp_body == <<0, 1, 2>> <> "abc"
      assert get_resp_header(response, "x-tuist-file-size") == ["6"]
      assert get_resp_header(response, "content-type") == ["application/octet-stream"]

      # The guest uploads to the object the server streams and then deletes.
      assert_received {:exec_env, %{"TUIST_FILE_PATH" => "/etc/hosts", "TUIST_FILE_URL" => "https://storage/" <> url}}
      key = String.trim_trailing(url, "?put")
      assert String.starts_with?(key, "sandbox-uploads/#{account.id}/#{sandbox.id}/")
      assert_received {:streamed, ^key}
      assert_received {:deleted, ^key}

      # An empty file needs no storage read.
      expect(Nodes, :call, fn "node-a", "exec", _args, opts ->
        opts[:on_stream].({:stdout, "0\n"})
        {:ok, %{"exit_code" => 0}}
      end)

      reject(&Tuist.Storage.stream_object/2)
      expect(Tuist.Storage, :delete_object, fn _key, _account -> :ok end)
      response = get(conn, ~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/files?path=/empty")
      assert {response.status, response.resp_body} == {200, ""}
    end

    test "file errors answer stable codes", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      stub(Tuist.Storage, :generate_upload_url, fn key, _account, _opts -> "https://storage/#{key}?put" end)
      stub(Tuist.Storage, :generate_download_url, fn key, _account, _opts -> "https://storage/#{key}?get" end)
      stub(Tuist.Storage, :upload_file, fn _source, _key, _account -> {:ok, %{}} end)
      stub(Tuist.Storage, :delete_object, fn _key, _account -> :ok end)
      reject(&Tuist.Storage.stream_object/2)
      path = "/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/files?path=/work/a"
      octets = put_req_header(conn, "content-type", "application/octet-stream")

      for {exit_code, stderr, status, code} <- [
            {101, "", :not_found, "file_not_found"},
            {102, "", :bad_request, "not_a_file"},
            {1, "mkdir: /work: Permission denied\n", :unprocessable_entity, "file_transfer_failed"}
          ] do
        expect(Nodes, :call, fn "node-a", "exec", _args, opts ->
          opts[:on_stream].({:stderr, stderr})
          {:ok, %{"exit_code" => exit_code}}
        end)

        assert %{"code" => ^code, "message" => message} = conn |> get(path) |> json_response(status)
        if stderr != "", do: assert(message =~ "Permission denied")
      end

      # A guest that prints something other than a size fails the transfer.
      expect(Nodes, :call, fn "node-a", "exec", _args, opts ->
        opts[:on_stream].({:stdout, "welcome!\n"})
        {:ok, %{"exit_code" => 0}}
      end)

      assert %{"code" => "file_transfer_failed"} = octets |> put(path, "x") |> json_response(:unprocessable_entity)

      reject(&Nodes.call/4)

      # A compressed body would land compressed in the sandbox.
      assert %{"code" => "invalid_request"} =
               octets |> put_req_header("content-encoding", "gzip") |> put(path, "x") |> json_response(:bad_request)

      # Storage that does not take the body is a failed transfer, not a 500.
      expect(Tuist.Storage, :upload_file, fn _source, _key, _account -> {:error, :timeout} end)
      assert %{"code" => "file_transfer_failed"} = octets |> put(path, "x") |> json_response(:unprocessable_entity)

      too_large = :binary.copy("x", 50 * 1024 * 1024 + 1)
      assert %{"code" => "file_too_large"} = octets |> put(path, too_large) |> json_response(:request_entity_too_large)

      assert %{"code" => "invalid_path"} =
               octets
               |> put("/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/files?path=a%00b", "x")
               |> json_response(:bad_request)
    end

    test "a large file write past the node's disk cap answers 503", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      stub(Tuist.Storage, :generate_upload_url, fn key, _account, _opts -> "https://storage/#{key}?put" end)
      stub(Tuist.Storage, :generate_download_url, fn key, _account, _opts -> "https://storage/#{key}?get" end)
      stub(Tuist.Storage, :delete_object, fn _key, _account -> :ok end)
      test = self()
      held = fn address -> Map.get(:sys.get_state(BodyDiskLimiter).owners, address, 0) end

      # Half of the cap, which is all that one address may hold.
      start_supervised!(
        {Task,
         fn ->
           send(test, {:reserved, BodyDiskLimiter.reserve(4_000_000_000, "203.0.113.50")})
           Process.sleep(:infinity)
         end}
      )

      assert_receive {:reserved, :ok}

      write = fn ip, content ->
        %{conn | remote_ip: ip}
        |> put_req_header("content-type", "application/octet-stream")
        |> put("/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/files?path=/work/a", content)
      end

      large = String.duplicate("a", 3_000_000)
      refused = write.({203, 0, 113, 50}, large)
      assert %{"code" => "server_busy"} = json_response(refused, :service_unavailable)
      assert get_resp_header(refused, "retry-after") == ["5"]
      # A client still sending would not see the response.
      assert {:ok, "", _conn} = Plug.Conn.read_body(refused)

      stub(Tuist.Storage, :upload_file, fn _source, _key, _account ->
        send(test, {:held, held.("203.0.113.51")})
        {:ok, %{}}
      end)

      # The guest may take minutes, long after the file left the disk.
      stub(Nodes, :call, fn "node-a", "exec", _args, opts ->
        send(test, {:held, held.("203.0.113.51")})
        opts[:on_stream].({:stdout, "3000000\n"})
        {:ok, %{"exit_code" => 0}}
      end)

      assert {203, 0, 113, 51} |> write.(large) |> json_response(:ok)
      assert_receive {:held, 3_000_000}
      assert_receive {:held, 0}

      # Small files pass even for the address at its limit.
      assert {203, 0, 113, 50} |> write.("small") |> json_response(:ok)
    end

    test "writes the decoded stdin bytes to the command", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)

      %{"id" => id} =
        conn
        |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands", %{command: "cat", stdin: true})
        |> json_response(:accepted)

      bytes = <<"hello", 0, 255, "\n">>

      expect(Nodes, :call, fn "node-a", "exec", %{env: env}, _opts ->
        assert env["TUIST_STDIN_PARTS"] == "1"
        assert Base.decode64!(env["TUIST_STDIN_DATA_0"]) == bytes
        assert env["TUIST_STDIN_CLOSE"] == "1"
        {:ok, %{"exit_code" => 0}}
      end)

      assert %{"id" => ^id} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands/#{id}/stdin", %{
                 data: Base.encode64(bytes),
                 close: true
               })
               |> json_response(:ok)
    end

    test "rejects stdin data that is not base64", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      reject(&Nodes.call/4)

      conn
      |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands/#{Ecto.UUID.generate()}/stdin", %{
        data: "not base64!"
      })
      |> json_response(:bad_request)
    end
  end

  describe "repository Macs" do
    @macos_setup "mise install\n"

    setup do
      Logger.put_module_level(Sandboxes, :info)

      admin = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
      # Room for every Mac a test creates.
      account = organization.account |> Ecto.Changeset.change(sandbox_macos_vcpus_limit: 64) |> Repo.update!()
      member = AccountsFixtures.user_fixture(preload: [:account])
      :ok = Tuist.Accounts.add_user_to_organization(member, organization, role: :user)

      repository_project =
        ProjectsFixtures.project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])

      environment =
        agent_environment_fixture(account: account, kind: :claude_code, anthropic_environment_id: "ccpool_01repo")

      {:ok, _environment} = Sandboxes.update_agent_environment(environment, %{macos_setup_script: @macos_setup})

      # The repository's Mac snapshot, as its build saves it.
      {:ok, source} = ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin"})
      :ok = ClaudeCodeSnapshots.request_mac_build(source)

      snapshot =
        DiskSnapshot
        |> Repo.get_by!(repository: "acme/app", platform: :darwin, state: :building)
        |> Ecto.Changeset.change(state: :ready, node_name: "mac-a", template_tag: "sha-mac")
        |> Repo.update!()

      test = self()

      stub(Nodes, :connected_nodes, fn ->
        [%{name: "mac-a", templates: [%{name: "macos", ready: true, tag: "sha-mac"}]}]
      end)

      stub(Capacity, :place, fn sandbox, _filter, _opts ->
        sandbox |> Ecto.Changeset.change(node_name: "mac-a", node_uid: "node-uid", resident: true) |> Repo.update!()
        {:ok, "mac-a"}
      end)

      stub(Nodes, :call, fn
        "mac-a", "create", args, _opts ->
          send(test, {:created_from, args[:from_disk_snapshot]})
          {:ok, %{}}

        "mac-a", _method, _args, _opts ->
          {:ok, %{}}
      end)

      stub(Capacity, :admit_turn, fn _sandbox, fun -> fun.() end)
      stub(Sandboxes, :hold_host_residency, fn _sandbox, _residency -> :ok end)

      stub(Sandboxes, :exec_running, fn _sandbox, _argv, opts ->
        send(test, {:env, opts[:env]})
        {:ok, %{exit_code: 0}}
      end)

      %{account: account, admin: admin, member: member, repository_project: repository_project, snapshot: snapshot}
    end

    # Creates a Mac for the repository and returns the environment its boot
    # command, which signs the compilation cache proxy in, launched with.
    defp create_repository_mac(create, snapshot) do
      log = capture_log([level: :info], fn -> assert {:ok, _sandbox} = create.() end)
      assert_received {:created_from, snapshot_id}
      assert snapshot_id == snapshot.id
      assert_received {:env, env}
      {env, log}
    end

    defp api_create(conn, account) do
      fn ->
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/accounts/#{account.name}/sandboxes", %{platform: "darwin", repository: "acme/app"})
        |> json_response(:created)
        |> then(&{:ok, &1})
      end
    end

    defp boot_grant(env) do
      {:ok, %{sandbox_command: %{"grant" => grant}}} = CommandCredentials.claims(env["TUIST_OIDC_TOKEN"])
      grant
    end

    test "a Mac that asks for a smaller workspace than the snapshot's boots from it with the snapshot's", %{
      conn: conn,
      account: account,
      admin: admin,
      snapshot: snapshot
    } do
      snapshot = snapshot |> Ecto.Changeset.change(workspace_gb: 80) |> Repo.update!()
      test = self()

      stub(Nodes, :call, fn
        "mac-a", "create", args, _opts ->
          send(test, {:created_from, args[:from_disk_snapshot], args.workspace_gb})
          {:ok, %{}}

        "mac-a", _method, _args, _opts ->
          {:ok, %{}}
      end)

      response =
        conn
        |> Authentication.put_current_user(admin)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/accounts/#{account.name}/sandboxes", %{
          platform: "darwin",
          repository: "acme/app",
          workspace_gb: 30
        })
        |> json_response(:created)

      snapshot_id = snapshot.id
      assert_received {:created_from, ^snapshot_id, 80}
      assert response["workspace_gb"] == 80
    end

    test "its boot credential is never broader than its creator's cache access", %{
      account: account,
      member: member,
      repository_project: repository_project,
      snapshot: snapshot
    } do
      # A token that may only use sandboxes, limited to one project, can run
      # commands on the Mac while it boots, so its boot gets no credential.
      sandboxes_only = %AuthenticatedAccount{
        account: account,
        scopes: ["account:sandboxes:write"],
        all_projects: false,
        project_ids: [repository_project.id],
        token_id: AccountsFixtures.account_token_fixture(account: account).id
      }

      {env, log} =
        create_repository_mac(api_create(assign(build_conn(), :current_subject, sandboxes_only), account), snapshot)

      assert env["TUIST_URL"]
      refute Map.has_key?(env, "TUIST_OIDC_TOKEN")

      assert log =~
               ~r/repository Mac boot no cache credential for its creator in \S+ of account #{account.id} by account token #{sandboxes_only.token_id} of account #{account.id}/

      # One that writes its project's cache gets that, on its projects only.
      project_cache = %{
        sandboxes_only
        | scopes: ["account:sandboxes:write", "account:cache:write", "project:cache:write"]
      }

      {env, _log} =
        create_repository_mac(api_create(assign(build_conn(), :current_subject, project_cache), account), snapshot)

      assert boot_grant(env) == %{
               "project_ids" => [repository_project.id],
               "scopes" => ["account:cache:write", "project:cache:write"]
             }

      # A member of an account whose cache only tokens write only reads it.
      {:ok, tokens_only} = Tuist.Accounts.update_account(account, %{cache_write_policy: :tokens_only})

      {env, log} =
        create_repository_mac(api_create(Authentication.put_current_user(build_conn(), member), tokens_only), snapshot)

      assert boot_grant(env) == %{"all_projects" => true, "scopes" => ["account:cache:read", "project:cache:read"]}
      assert log =~ "repository Mac boot cache credential account:cache:read,project:cache:read on all projects"
      assert log =~ "by user #{member.id}"
    end

    test "a Mac created through MCP signs its proxy in with its user's own cache access", %{
      account: account,
      member: member,
      repository_project: repository_project,
      snapshot: snapshot
    } do
      mcp_create = fn conn ->
        fn ->
          assert %{"structuredContent" => %{"platform" => "darwin"}} =
                   CreateSandbox.call(conn, %{
                     "account_handle" => account.name,
                     "platform" => "darwin",
                     "repository" => "acme/app"
                   })

          {:ok, :created}
        end
      end

      # The MCP tool's OAuth credential holds only the `mcp` preset, so the Mac
      # gets what the member who granted it holds: CI, as members write the cache.
      oauth = %AuthenticatedAccount{account: member.account, scopes: ["mcp"], all_projects: true, issued_by: member}
      conn = %Plug.Conn{assigns: %{current_subject: oauth, current_user: member}}

      {env, log} = create_repository_mac(mcp_create.(conn), snapshot)
      assert boot_grant(env) == %{"all_projects" => true, "scopes" => ["ci"]}

      assert log =~
               ~r/repository Mac boot cache credential ci on all projects for its creator through MCP in \S+ of account #{account.id} by user #{member.id}/

      # The proxy signs in with it while the boot runs.
      %{"access_token" => access_token} =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/auth/oidc/token", %{token: env["TUIST_OIDC_TOKEN"]})
        |> json_response(:ok)

      {:ok, claims} = Tuist.Guardian.decode_and_verify(access_token)
      assert claims["scopes"] == ["ci"]
      assert claims["all_projects"] == true

      # The cache tokens it mints end with it, at the boot's five-minute deadline.
      assert %{"token" => cache_token} =
               build_conn()
               |> put_req_header("authorization", "Bearer " <> access_token)
               |> post(~p"/api/cache/token")
               |> json_response(:ok)

      {:ok, cache_claims} = Tuist.CacheGuardian.decode_and_verify(cache_token)
      assert cache_claims["exp"] <= claims["exp"]

      # An account token limited to sandboxes reaches the MCP endpoint too,
      # and gets no more there than through the API.
      sandboxes_only = %AuthenticatedAccount{
        account: account,
        scopes: ["account:sandboxes:write"],
        all_projects: false,
        project_ids: [repository_project.id]
      }

      conn = %Plug.Conn{assigns: %{current_subject: sandboxes_only}}
      {env, _log} = create_repository_mac(mcp_create.(conn), snapshot)
      refute Map.has_key?(env, "TUIST_OIDC_TOKEN")

      # Its device tools stay out of the user's Mac, whose guest holds CI;
      # the user's own reach it.
      user_mac = Sandbox |> Repo.all_by(account_id: account.id) |> Enum.find(&(&1.guest_grant["scopes"] == ["ci"]))
      args = %{"account_handle" => account.name, "sandbox_id" => user_mac.id}

      assert {:error, message} = SandboxTools.execute(:devices, conn, args)
      assert message =~ "cache access this credential lacks"

      user_conn = %Plug.Conn{assigns: %{current_subject: oauth, current_user: member}}

      stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts ->
        {:ok, %{exit_code: 0, stdout: ~s({"devices":{}}), stderr: ""}}
      end)

      assert {:ok, %{devices: []}} = SandboxTools.execute(:devices, user_conn, args)

      # Once only tokens write the cache, that Mac holds more than the member
      # does. A Mac they create then only reads the cache, and stays theirs to use.
      {:ok, _account} = Tuist.Accounts.update_account(account, %{cache_write_policy: :tokens_only})
      assert {:error, message} = SandboxTools.execute(:devices, user_conn, args)
      assert message =~ "cache access this credential lacks"

      known = Sandbox |> Repo.all_by(account_id: account.id) |> Enum.map(& &1.id)
      {env, _log} = create_repository_mac(mcp_create.(user_conn), snapshot)
      read_only = %{"all_projects" => true, "scopes" => ["account:cache:read", "project:cache:read"]}
      assert boot_grant(env) == read_only

      assert [%Sandbox{guest_grant: ^read_only} = own_mac] =
               Sandbox |> Repo.all_by(account_id: account.id) |> Enum.reject(&(&1.id in known))

      assert {:ok, %{devices: []}} = SandboxTools.execute(:devices, user_conn, %{args | "sandbox_id" => own_mac.id})
    end

    test "only callers whose cache access covers what a Mac's guest may hold reach inside it", %{
      account: account,
      admin: admin,
      member: member,
      repository_project: repository_project,
      snapshot: snapshot
    } do
      other_project = ProjectsFixtures.project_fixture(account: account)

      # An administrator's Mac boots with CI on every project, which its boot
      # stores on disk with `tuist auth token`.
      {boot_env, _log} =
        create_repository_mac(api_create(Authentication.put_current_user(build_conn(), admin), account), snapshot)

      assert boot_grant(boot_env) == %{"all_projects" => true, "scopes" => ["ci"]}
      [sandbox] = Repo.all_by(Sandbox, account_id: account.id)

      start = fn conn, sandbox ->
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands", %{command: "true"})
      end

      # A token limited to sandboxes and one project could otherwise read that
      # session, or plant code in `~/.bash_profile` or the repository's boot,
      # and write project P2's cache and previews with it.
      sandboxes_only = %AuthenticatedAccount{
        account: account,
        scopes: ["account:sandboxes:write"],
        all_projects: false,
        project_ids: [repository_project.id],
        token_id: AccountsFixtures.account_token_fixture(account: account).id
      }

      attacker = assign(build_conn(), :current_subject, sandboxes_only)
      assert %{"code" => "forbidden"} = attacker |> start.(sandbox) |> json_response(:forbidden)

      assert %{"code" => "forbidden"} =
               attacker
               |> put_req_header("content-type", "application/json")
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/exec", %{command: "cat ~/.bash_profile"})
               |> json_response(:forbidden)

      assert_guest_forbidden(attacker, account, sandbox)
      refute_received {:env, _env}
      assert Tuist.Authorization.authorize(:project_cache_create, sandboxes_only, other_project) != :ok

      # A member who writes the whole cache, and an automation token holding
      # CI on every project, hold what it holds and still run commands there.
      build_conn() |> Authentication.put_current_user(member) |> start.(sandbox) |> json_response(:accepted)
      assert_received {:env, env}
      assert boot_grant(env) == %{"all_projects" => true, "scopes" => ["ci"]}

      automation = %{sandboxes_only | scopes: ["account:sandboxes:write", "ci"], all_projects: true, project_ids: []}
      build_conn() |> assign(:current_subject, automation) |> start.(sandbox) |> json_response(:accepted)
      assert_received {:env, _env}

      # The other way round: a member's commands in a Mac that token created
      # get no more than the token itself, so it reads nothing broader back.
      {_env, _log} =
        create_repository_mac(api_create(assign(build_conn(), :current_subject, sandboxes_only), account), snapshot)

      [narrow] = Sandbox |> Repo.all_by(account_id: account.id) |> Enum.reject(&(&1.id == sandbox.id))
      build_conn() |> Authentication.put_current_user(member) |> start.(narrow) |> json_response(:accepted)
      assert_received {:env, env}
      refute Map.has_key?(env, "TUIST_OIDC_TOKEN")
    end

    test "a Mac created before guest grants were stored is reached only by callers holding CI on every project", %{
      account: account,
      admin: admin,
      repository_project: repository_project,
      snapshot: snapshot
    } do
      # Its boot stored an administrator's CI session on every project, but
      # the row predates `guest_grant`.
      {boot_env, _log} =
        create_repository_mac(api_create(Authentication.put_current_user(build_conn(), admin), account), snapshot)

      assert boot_grant(boot_env) == %{"all_projects" => true, "scopes" => ["ci"]}
      [sandbox] = Repo.all_by(Sandbox, account_id: account.id)
      sandbox |> Ecto.Changeset.change(guest_grant: nil) |> Repo.update!()

      start = fn conn ->
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/commands", %{command: "true"})
      end

      sandboxes_only = %AuthenticatedAccount{
        account: account,
        scopes: ["account:sandboxes:write"],
        all_projects: false,
        project_ids: [repository_project.id],
        token_id: Ecto.UUID.generate()
      }

      # Its first caller must not get to decide what the guest holds.
      assert %{"code" => "forbidden"} =
               build_conn() |> assign(:current_subject, sandboxes_only) |> start.() |> json_response(:forbidden)

      refute_received {:env, _env}

      automation = %{sandboxes_only | scopes: ["account:sandboxes:write", "ci"], all_projects: true, project_ids: []}
      build_conn() |> assign(:current_subject, automation) |> start.() |> json_response(:accepted)
      assert_received {:env, env}
      assert %{"all_projects" => true} = boot_grant(env)

      # Nothing it did fixed the grant at its own either.
      assert %{"code" => "forbidden"} =
               build_conn() |> assign(:current_subject, sandboxes_only) |> start.() |> json_response(:forbidden)

      refute Repo.reload!(sandbox).guest_grant
    end
  end

  describe "port forwarding" do
    setup do
      stub(System, :get_env, fn
        "TUIST_MACOS_EGRESS_NAMESPACE", _default -> "tailscale-operator"
        name, default -> Mimic.call_original(System, :get_env, [name, default])
      end)

      :ok
    end

    defp websocket(conn) do
      %{conn | host: "www.example.com", req_headers: [{"host", "www.example.com"} | conn.req_headers]}
      |> put_req_header("connection", "upgrade")
      |> put_req_header("upgrade", "websocket")
      |> put_req_header("sec-websocket-key", 16 |> :crypto.strong_rand_bytes() |> Base.encode64())
      |> put_req_header("sec-websocket-version", "13")
    end

    test "admits one connection to a Mac's port with a ticket the node holds only the hash of", %{
      conn: conn,
      account: account
    } do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a", platform: :darwin)
      stub(Capacity, :admit_turn, fn _sandbox, fun -> fun.() end)
      test = self()

      expect(Nodes, :call, fn "node-a", "open_port", args, _opts ->
        send(test, {:open_port, args})
        {:ok, %{"relay_host" => "10.0.0.5", "relay_port" => 7800}}
      end)

      conn = conn |> websocket() |> get(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports/3200/connect")

      assert conn.state == :upgraded
      assert_received {:open_port, %{sandbox_id: id, port: 3200, ticket_sha256: hash, expires_at_ms: expires_at_ms}}
      assert id == sandbox.id
      assert hash =~ ~r/^[0-9a-f]{64}$/
      assert (expires_at_ms - System.system_time(:millisecond)) in 1..60_000
    end

    test "a resumable forward asks the host for a session and resumes it on a new WebSocket", %{
      conn: conn,
      account: account
    } do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a", platform: :darwin)
      stub(Capacity, :admit_turn, fn _sandbox, fun -> fun.() end)
      test = self()
      session = String.duplicate("cd", 16)

      expect(Nodes, :call, 2, fn "node-a", "open_port", args, _opts ->
        send(test, {:open_port, args})
        {:ok, %{"relay_host" => "10.0.0.5", "relay_port" => 7800, "session" => session}}
      end)

      Logger.put_module_level(Sandboxes, :info)
      # The first 16 hex digits of sha256(session), computed outside the code under test.
      session_hash = "83422a41180c2a61"

      {opened, log} =
        with_log([level: :info], fn ->
          conn
          |> websocket()
          |> get(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports/3200/connect?session=new")
        end)

      assert log =~ "port 3200 forward through node-a.tailscale-operator.svc.cluster.local:5910 (session #{session_hash})"

      assert opened.state == :upgraded
      assert get_resp_header(opened, "x-tuist-port-session") == [session]
      assert_received {:open_port, %{port: 3200, session: "new"}}

      # A resumed reverse connection names its session: the host knows the rest.
      {resumed, log} =
        with_log([level: :info], fn ->
          conn
          |> websocket()
          |> get(
            ~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports/3200/connect?session=#{session}&connection=#{String.duplicate("ab", 16)}"
          )
        end)

      # A resume is logged as one, linked to its session by the hash, never by the id itself.
      assert log =~ "port 3200 forward resumed session #{session_hash} through"
      refute log =~ session

      assert resumed.state == :upgraded
      assert_received {:open_port, %{port: 3200, session: ^session} = args}
      refute Map.has_key?(args, :connection_id)
    end

    test "a session id that is not one the host hands out is gone without asking the host", %{
      conn: conn,
      account: account
    } do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a", platform: :darwin)
      reject(&Nodes.call/4)

      assert %{"code" => "connection_gone"} =
               conn
               |> websocket()
               |> get(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports/3200/connect?session=../x")
               |> json_response(:not_found)
    end

    test "dials the Mac's egress Service, never an address the node reports", %{account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a", platform: :darwin)
      stub(Capacity, :admit_turn, fn _sandbox, fun -> fun.() end)

      # A compromised host answers with an address inside the server pod's
      # network (Postgres, Redis, a sidecar on loopback).
      expect(Nodes, :call, fn "node-a", "open_port", _args, _opts ->
        {:ok, %{"relay_host" => "127.0.0.1", "relay_port" => 5432}}
      end)

      assert {:ok, %{relay_host: "node-a.tailscale-operator.svc.cluster.local", relay_port: 5910}} =
               Sandboxes.open_port(sandbox, 3200)

      expect(Nodes, :call, fn "node-a", "open_reverse_port", _args, _opts ->
        {:ok, %{"relay_host" => "127.0.0.1", "relay_port" => 5432}}
      end)

      assert {:ok, %{relay_host: "node-a.tailscale-operator.svc.cluster.local", relay_port: 5910}} =
               Sandboxes.open_reverse_port(sandbox, 3200)
    end

    test "the kill switch dials the address the node reports again", %{account: account} do
      stub(FeatureFlags, :macos_relay_derived_address_enabled?, fn -> false end)
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a", platform: :darwin)
      stub(Capacity, :admit_turn, fn _sandbox, fun -> fun.() end)

      expect(Nodes, :call, fn "node-a", "open_port", _args, _opts ->
        {:ok, %{"relay_host" => "10.0.0.5", "relay_port" => 7800}}
      end)

      {result, log} = with_log(fn -> Sandboxes.open_port(sandbox, 3200) end)

      assert {:ok, %{relay_host: "10.0.0.5", relay_port: 7800}} = result

      assert log =~
               ~s(node node-a reported port relay "10.0.0.5":7800, derived "node-a.tailscale-operator.svc.cluster.local":5910, dialing the reported one)
    end

    test "forwards no ports without the egress namespace", %{account: account} do
      stub(System, :get_env, fn
        "TUIST_MACOS_EGRESS_NAMESPACE", default -> default
        name, default -> Mimic.call_original(System, :get_env, [name, default])
      end)

      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a", platform: :darwin)
      stub(Capacity, :admit_turn, fn _sandbox, fun -> fun.() end)
      reject(&Nodes.call/4)

      assert {:error, :ports_unsupported} = Sandboxes.open_port(sandbox, 3200)
    end

    test "a Linux sandbox forwards through the relay its node advertised", %{account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      stub(Nodes, :lookup, fn "node-a" -> {:ok, self(), %{port_relay_endpoint: "10.0.0.7:7072"}} end)

      expect(Nodes, :call, fn "node-a", "open_port", %{port: 3200, ticket_sha256: hash} = args, _opts ->
        refute Map.has_key?(args, :session)
        send(self(), {:hash, hash})
        {:ok, %{}}
      end)

      assert {:ok, %{relay_host: "10.0.0.7", relay_port: 7072, ticket: ticket, session: nil}} =
               Sandboxes.open_port(sandbox, 3200, resume: false, session: "new")

      assert_received {:hash, hash}
      assert hash == Base.encode16(:crypto.hash(:sha256, ticket), case: :lower)
      # Linux keeps no sessions to resume.
      assert {:error, :connection_gone} = Sandboxes.open_port(sandbox, 3200, session: String.duplicate("a", 32))
    end

    test "a Linux node without a port relay forwards no ports", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      stub(Capacity, :admit_turn, fn _sandbox, fun -> fun.() end)
      stub(Nodes, :lookup, fn "node-a" -> {:ok, self(), %{}} end)
      reject(&Nodes.call/4)

      for action <- ["connect", "tunnel"] do
        assert %{"code" => "ports_unsupported"} =
                 conn
                 |> websocket()
                 |> get("/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports/3200/#{action}")
                 |> json_response(:bad_request)
      end
    end

    test "a tunnel upgrades without admitting a connection: each stream is admitted when it opens", %{
      conn: conn,
      account: account
    } do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a", platform: :darwin)
      reject(&Nodes.call/4)

      tunnel = conn |> websocket() |> get(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports/3200/tunnel")

      assert tunnel.state == :upgraded
      assert get_resp_header(tunnel, "x-tuist-tunnel-features") == ["early-data"]
    end

    test "a reverse forward opens the guest listener, then claims each announced connection", %{
      conn: conn,
      account: account
    } do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a", platform: :darwin)
      stub(Capacity, :admit_turn, fn _sandbox, fun -> fun.() end)
      test = self()
      connection = String.duplicate("ab", 16)

      expect(Nodes, :call, 2, fn "node-a", "open_reverse_port", args, _opts ->
        send(test, {:open_reverse_port, args})
        {:ok, %{"relay_host" => "10.0.0.5", "relay_port" => 7800}}
      end)

      listen = conn |> websocket() |> get(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports/8443/listen")
      assert listen.state == :upgraded
      assert_received {:open_reverse_port, %{sandbox_id: id, port: 8443, ticket_sha256: hash} = args}
      assert id == sandbox.id
      assert hash =~ ~r/^[0-9a-f]{64}$/
      refute Map.has_key?(args, :connection_id)

      Logger.put_module_level(Sandboxes, :info)

      {claim, log} =
        with_log([level: :info], fn ->
          conn
          |> websocket()
          |> get(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports/8443/connect?connection=#{connection}")
        end)

      assert claim.state == :upgraded
      # The first 16 hex digits of sha256(connection), computed outside the code under test.
      assert log =~
               "sandboxes: port 8443 reverse forward connection d2f9fa9d99bb30b2 claimed through node-a.tailscale-operator.svc.cluster.local:5910 in #{sandbox.id} of account #{account.id} by user"

      refute log =~ connection
      assert_received {:open_reverse_port, %{port: 8443, connection_id: ^connection}}
    end

    test "a reverse connection id that is not one the host hands out is gone without asking the host", %{
      conn: conn,
      account: account
    } do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a", platform: :darwin)
      reject(&Nodes.call/4)

      assert %{"code" => "connection_gone"} =
               conn
               |> websocket()
               |> get(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports/8443/connect?connection=../x")
               |> json_response(:not_found)
    end

    test "a host that predates reverse forwards forwards no reverse ports", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a", platform: :darwin)
      stub(Capacity, :admit_turn, fn _sandbox, fun -> fun.() end)

      expect(Nodes, :call, fn "node-a", "open_reverse_port", _args, _opts ->
        {:error, "unsupported macOS sandbox operation \"open_reverse_port\""}
      end)

      assert %{"code" => "ports_unsupported"} =
               conn
               |> websocket()
               |> get(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports/8443/listen")
               |> json_response(:bad_request)
    end

    test "a host without a port relay forwards no ports", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a", platform: :darwin)
      stub(Capacity, :admit_turn, fn _sandbox, fun -> fun.() end)

      expect(Nodes, :call, fn "node-a", "open_port", _args, _opts ->
        {:error, "unsupported macOS sandbox operation \"open_port\""}
      end)

      assert %{"code" => "ports_unsupported"} =
               conn
               |> websocket()
               |> get(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports/3200/connect")
               |> json_response(:bad_request)
    end
  end

  describe "snapshots" do
    defp snapshot_node(name), do: %{name: name, disk: %{}, templates: [%{name: "default", ready: true, rootfs_bytes: 1}]}

    setup do
      # Snapshots are stored in the archive tier.
      stub(Environment, :sandbox_archive_after_hours, fn -> 24 end)
      stub(Nodes, :connected_nodes, fn -> [snapshot_node("node-a")] end)
      stub(Nodes, :await_lookup, fn "node-a" -> {:ok, self(), %{}} end)
      :ok
    end

    test "snapshots a running sandbox without stopping it, and creates sandboxes from the snapshot", %{
      conn: conn,
      user: user,
      account: account
    } do
      source = sandbox_fixture(account: account, state: :running, node_name: "node-a", workspace_gb: 30)

      # Paused for the save, which needs synced disks, and resumed right after.
      expect(Nodes, :call, fn "node-a", "pause", %{sync_disks: true}, _opts -> {:ok, %{"disks_synced" => true}} end)

      expect(Nodes, :call, fn "node-a", "status", _args, _opts -> {:ok, %{"state" => "paused"}} end)

      expect(Nodes, :call, fn "node-a", "save_disks", %{sandbox_id: id}, _opts when id == source.id ->
        {:ok, %{"bytes" => 123}}
      end)

      expect(Nodes, :call, fn "node-a", "resume", %{sandbox_id: id}, _opts when id == source.id -> {:ok, %{}} end)
      before = DateTime.truncate(DateTime.utc_now(), :second)

      # Who took, booted and deleted a snapshot is logged: no row stores it.
      # Sandboxes' level stays set: concurrent tests capture its log lines.
      Logger.put_module_level(Sandboxes, :info)
      Logger.put_module_level(Query, :info)
      on_exit(fn -> Logger.delete_module_level(Query) end)

      log =
        capture_log([level: :info], fn ->
          send(
            self(),
            conn
            |> post(~p"/api/accounts/#{account.name}/sandboxes/#{source.id}/snapshots", %{
              name: "after setup",
              expires_in_seconds: 3600
            })
            |> json_response(:created)
          )
        end)

      # Only its node can restore it until the upload completes.
      assert_received %{"id" => snapshot_id, "status" => "saving", "name" => "after setup", "expires_at" => expires_at} =
                        created

      assert log =~ "sandboxes: snapshot in #{source.id} of account #{account.id} by user #{user.id}"

      assert created["sandbox_id"] == source.id
      assert created["workspace_gb"] == 30
      {:ok, expires_at, _} = DateTime.from_iso8601(expires_at)
      assert DateTime.diff(expires_at, before) >= 3600
      assert DateTime.diff(expires_at, DateTime.utc_now()) <= 3600
      assert Repo.reload!(source).state == :running
      # Uploaded to the archive like any disk snapshot.
      assert [_] = all_enqueued(worker: Tuist.Sandboxes.Workers.ArchiveDiskSnapshotWorker)

      assert %{"snapshots" => [%{"id" => ^snapshot_id}], "pagination_metadata" => %{"total_count" => 1}} =
               conn |> get(~p"/api/accounts/#{account.name}/sandboxes/snapshots") |> json_response(:ok)

      assert %{"id" => ^snapshot_id, "status" => "saving"} =
               conn |> get(~p"/api/accounts/#{account.name}/sandboxes/snapshots/#{snapshot_id}") |> json_response(:ok)

      # Uploaded, any node can restore it.
      DiskSnapshot
      |> Repo.get!(snapshot_id)
      |> Ecto.Changeset.change(archived_at: DateTime.utc_now(:second))
      |> Repo.update!()

      assert %{"id" => ^snapshot_id, "status" => "ready"} =
               conn |> get(~p"/api/accounts/#{account.name}/sandboxes/snapshots/#{snapshot_id}") |> json_response(:ok)

      # The new sandbox clones the snapshot's disks and runs its workspace.
      stub(Capacity, :place_on_node, fn _sandbox, ["node-a"] -> {:ok, "node-a"} end)

      expect(Nodes, :call, fn "node-a", "create", %{from_disk_snapshot: ^snapshot_id, workspace_gb: 30}, _opts ->
        {:ok, %{"template_tag" => "sha-abc"}}
      end)

      log =
        capture_log([level: :info], fn ->
          send(
            self(),
            conn
            |> post(~p"/api/accounts/#{account.name}/sandboxes", %{snapshot_id: snapshot_id, vcpus: 2, memory_mb: 4096})
            |> json_response(:created)
          )
        end)

      assert_received %{"id" => copy_id, "state" => "running", "workspace_gb" => 30}

      assert log =~
               "sandboxes: create from snapshot #{snapshot_id} of sandbox #{source.id} in #{copy_id} of account #{account.id} by user #{user.id}"

      # The snapshot fixes the platform, image and workspace.
      assert %{"code" => "invalid_input", "message" => message} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes", %{snapshot_id: snapshot_id, workspace_gb: 10})
               |> json_response(:bad_request)

      assert message =~ "`workspace_gb`"

      expect(Nodes, :call, fn "node-a", "delete_disks", %{snapshot_id: ^snapshot_id}, _opts -> {:ok, %{}} end)

      assert capture_log([level: :info], fn ->
               conn
               |> delete(~p"/api/accounts/#{account.name}/sandboxes/snapshots/#{snapshot_id}")
               |> response(:no_content)
             end) =~
               "sandboxes: delete snapshot #{snapshot_id} of sandbox #{source.id} of account #{account.id} by user #{user.id}"

      assert %{"code" => "not_found"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes", %{snapshot_id: snapshot_id})
               |> json_response(:not_found)
    end

    test "a sandbox created from a snapshot takes its source's egress policy, which the caller cannot change", %{
      conn: conn,
      account: account
    } do
      egress = %{"cidrs" => ["203.0.113.0/24"], "domains" => ["api.example.com"], "mode" => "enforce"}
      source = sandbox_fixture(account: account, state: :running, node_name: "node-a", egress: egress)
      # The resume after the save goes to a node that enforces the policy.
      stub(Nodes, :lookup, fn "node-a" -> {:ok, self(), %{egress: true}} end)
      expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:ok, %{"disks_synced" => true}} end)
      expect(Nodes, :call, fn "node-a", "status", _args, _opts -> {:ok, %{"state" => "paused"}} end)
      expect(Nodes, :call, fn "node-a", "save_disks", _args, _opts -> {:ok, %{"bytes" => 123}} end)
      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)

      assert %{"id" => snapshot_id, "egress" => ^egress} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{source.id}/snapshots", %{})
               |> json_response(:created)

      DiskSnapshot
      |> Repo.get!(snapshot_id)
      |> Ecto.Changeset.change(archived_at: DateTime.utc_now(:second))
      |> Repo.update!()

      assert %{"code" => "invalid_input", "message" => message} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes", %{snapshot_id: snapshot_id, egress: %{}})
               |> json_response(:bad_request)

      assert message =~ "`egress`"

      stub(Capacity, :place_on_node, fn _sandbox, ["node-a"] -> {:ok, "node-a"} end)
      app_host = URI.parse(Environment.app_url()).host

      expect(Nodes, :call, fn "node-a", "create", %{from_disk_snapshot: ^snapshot_id, egress: sent}, _opts ->
        # The node also lets the guest reach Tuist.
        assert sent.cidrs == ["203.0.113.0/24"]
        assert sent.domains -- [app_host] == ["api.example.com"]
        assert app_host in sent.domains or "#{app_host}/32" in sent.cidrs
        {:ok, %{"template_tag" => "sha-abc"}}
      end)

      assert %{"id" => copy_id, "egress" => ^egress} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes", %{snapshot_id: snapshot_id})
               |> json_response(:created)

      assert Repo.get!(Sandbox, copy_id).egress == egress
    end

    test "a sandbox created from a snapshot takes its policy's rules as they are now", %{conn: conn, account: account} do
      {:ok, policy} = EgressPolicies.create(account.id, %{name: "ci", egress: %{"domains" => ["github.com"]}})
      source = sandbox_fixture(account: account, egress: policy.egress, egress_policy_id: policy.id)

      snapshot =
        disk_snapshot_fixture(
          account: account,
          source_sandbox_id: source.id,
          expires_at: DateTime.add(DateTime.utc_now(), 3600)
        )

      snapshot
      |> Ecto.Changeset.change(egress: policy.egress, egress_policy_id: policy.id, archived_at: DateTime.utc_now(:second))
      |> Repo.update!()

      {:ok, _policy} = EgressPolicies.update(policy, %{egress: %{"domains" => ["gitlab.com"]}})
      stub(Capacity, :place_on_node, fn _sandbox, ["node-a"] -> {:ok, "node-a"} end)
      stub(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{"template_tag" => "sha-abc"}} end)
      path = ~p"/api/accounts/#{account.name}/sandboxes"
      policy_id = policy.id

      assert %{"egress" => %{"domains" => ["gitlab.com"]}, "egress_policy_id" => ^policy_id} =
               conn |> post(path, %{snapshot_id: snapshot.id}) |> json_response(:created)

      # Once the policy is gone, the snapshot's own copy.
      {:ok, _deleted} = EgressPolicies.delete(Repo.reload!(policy))

      assert %{"egress" => %{"domains" => ["github.com"]}, "egress_policy_id" => nil} =
               conn |> post(path, %{snapshot_id: snapshot.id}) |> json_response(:created)
    end

    test "snapshots a sandbox with its memory, and creates sandboxes of its shape that resume it", %{
      conn: conn,
      account: account
    } do
      stub(Nodes, :connected_nodes, fn -> [Map.put(snapshot_node("node-a"), :memory_snapshots, true)] end)

      source =
        sandbox_fixture(
          account: account,
          state: :running,
          node_name: "node-a",
          workspace_gb: 30,
          vcpus: 16,
          memory_mb: 4096,
          memory_limit_mb: 16_384
        )

      expect(Nodes, :call, fn "node-a", "pause", %{sync_disks: true}, _opts -> {:ok, %{"disks_synced" => true}} end)

      expect(Nodes, :call, fn "node-a", "status", _args, _opts ->
        {:ok, %{"state" => "paused", "disks_bytes" => 3 * 1024 ** 3, "mem_bytes" => 1024 ** 3}}
      end)

      expect(Nodes, :call, fn "node-a", "save_disks", %{sandbox_id: id, memory: true}, _opts when id == source.id ->
        {:ok, %{"memory_bytes" => 1024 ** 3}}
      end)

      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)

      assert %{"id" => snapshot_id, "memory" => true} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{source.id}/snapshots", %{memory: true})
               |> json_response(:created)

      # The node holds the image of the guest's boot shape beside the disks,
      # reserved at what it allocates, not the guest's 16 GiB.
      assert %DiskSnapshot{vcpus: 16, memory_mb: 16_384, memory_bytes: memory_bytes, disk_bytes: disk_bytes} =
               Repo.get!(DiskSnapshot, snapshot_id)

      assert memory_bytes == 1024 ** 3
      assert disk_bytes == 4 * 1024 ** 3

      # Every Linux guest boots at the burst shape whatever its request, the
      # snapshot's shape, so the node restores the memory.
      stub(Capacity, :place_on_node, fn _sandbox, ["node-a"] -> {:ok, "node-a"} end)

      expect(Nodes, :call, fn "node-a",
                              "create",
                              %{from_disk_snapshot: ^snapshot_id, vcpus: 16, memory_mb: 16_384, memory_request_mb: 8192},
                              _opts ->
        {:ok, %{"template_tag" => "sha-abc", "memory_restored" => true}}
      end)

      assert %{"state" => "running", "memory_mb" => 8192} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes", %{snapshot_id: snapshot_id, vcpus: 4, memory_mb: 8192})
               |> json_response(:created)
    end

    test "refuses to keep the memory of a sandbox whose host cannot, without pausing it", %{conn: conn, account: account} do
      source = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      reject(&Nodes.call/4)

      assert %{"code" => "snapshot_memory_unsupported"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{source.id}/snapshots", %{memory: true})
               |> json_response(:unprocessable_entity)

      assert Repo.reload!(source).state == :running
    end

    test "frees disk on the source's node for a snapshot, and says so when the node has none", %{
      conn: conn,
      account: account
    } do
      source = sandbox_fixture(account: account, state: :running, node_name: "node-a", workspace_gb: 30)
      node = snapshot_node("node-a")
      # The source's disks and one snapshot of them fit, with a copy of
      # another snapshot taking the rest until it is dropped.
      budget =
        Capacity.disk_ceiling_bytes(source, node) +
          Capacity.disk_snapshot_ceiling_bytes(%{workspace_gb: 30, template: "default"}, node) + 1024 ** 3

      stub(Nodes, :connected_nodes, fn -> [%{node | disk: %{budget_bytes: budget}}] end)
      other = disk_snapshot_fixture(account: account, node_name: "node-b", workspace_gb: 10)
      disk_snapshot_copy_fixture(other, node_name: "node-a", last_used_at: DateTime.add(DateTime.utc_now(), -7200))

      stub(Nodes, :call, fn
        "node-a", "pause", _args, _opts -> {:ok, %{"disks_synced" => true}}
        "node-a", "resume", _args, _opts -> {:ok, %{}}
        "node-a", "delete_disks", %{snapshot_id: id}, _opts when id == other.id -> {:ok, %{}}
        "node-a", "status", _args, _opts -> {:ok, %{"state" => "paused"}}
        "node-a", "save_disks", _args, _opts -> {:ok, %{"bytes" => 123}}
      end)

      assert %{"status" => "saving"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{source.id}/snapshots", %{})
               |> json_response(:created)

      # A second snapshot finds nothing left to drop: the error names the
      # host's disk, not a busy fleet another host could serve.
      assert %{"code" => "host_disk_full"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{source.id}/snapshots", %{})
               |> json_response(:service_unavailable)

      assert Repo.reload!(source).state == :running
      assert DiskSnapshots.count_user(account.id) == 1
    end

    test "reserves the disks the node measured for a snapshot, not their ceiling", %{conn: conn, account: account} do
      source = sandbox_fixture(account: account, state: :running, node_name: "node-a", workspace_gb: 30)
      node = snapshot_node("node-a")
      measured = 2 * 1024 ** 3
      # The source's disks fit with room for what a clone of them holds, far
      # below a snapshot's 30 GiB workspace ceiling: on 2026-12-12 such a host
      # answered `host_disk_full`.
      budget = Capacity.disk_ceiling_bytes(source, node) + measured + 1024 ** 3
      assert Capacity.disk_snapshot_ceiling_bytes(%{workspace_gb: 30, template: "default"}, node) > 10 * measured
      node = %{node | disk: %{budget_bytes: budget}}
      stub(Nodes, :connected_nodes, fn -> [node] end)
      test_pid = self()

      stub(Nodes, :call, fn
        "node-a", "pause", _args, _opts ->
          {:ok, %{"disks_synced" => true}}

        "node-a", "resume", _args, _opts ->
          {:ok, %{}}

        "node-a", "status", _args, _opts ->
          {:ok, %{"state" => "paused", "disks_bytes" => measured}}

        "node-a", "save_disks", _args, _opts ->
          send(test_pid, :saved)
          {:ok, %{}}
      end)

      assert %{"id" => snapshot_id, "status" => "saving", "size_bytes" => ^measured} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{source.id}/snapshots", %{})
               |> json_response(:created)

      assert_received :saved
      assert Repo.get!(DiskSnapshot, snapshot_id).disk_bytes == measured
      # The node now holds the snapshot at its measured disks, so a second
      # one does not fit.
      assert Capacity.reserved_disk_bytes(node) <= budget

      assert %{"code" => "host_disk_full"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{source.id}/snapshots", %{})
               |> json_response(:service_unavailable)

      # A daemon that does not measure them leaves the ceiling reserved.
      Repo.delete_all(DiskSnapshot)

      stub(Nodes, :call, fn
        "node-a", "pause", _args, _opts -> {:ok, %{"disks_synced" => true}}
        "node-a", "resume", _args, _opts -> {:ok, %{}}
        "node-a", "status", _args, _opts -> {:ok, %{"state" => "paused"}}
      end)

      assert %{"code" => "host_disk_full"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{source.id}/snapshots", %{})
               |> json_response(:service_unavailable)
    end

    test "never answers a create from a snapshot with a sandbox booted from the template", %{
      conn: conn,
      account: account
    } do
      snapshot =
        disk_snapshot_fixture(account: account, node_name: "node-a", expires_at: DateTime.add(DateTime.utc_now(), 3600))

      # The only node holding it is full and it is not uploaded yet: before
      # the fix, this booted the template on another node and answered 201.
      stub(Capacity, :place_on_node, fn _sandbox, ["node-a"] -> {:error, :no_capacity} end)
      stub(Capacity, :place, fn _sandbox -> {:ok, "node-b"} end)
      stub(Capacity, :place, fn _sandbox, _filter -> {:ok, "node-b"} end)
      stub(Nodes, :call, fn node, op, _args, _opts -> flunk("unexpected #{op} on #{node}") end)

      assert %{"code" => "snapshot_host_busy"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes", %{snapshot_id: snapshot.id})
               |> json_response(:service_unavailable)

      # The node takes it but the clone fails: the create fails too.
      stub(Capacity, :place_on_node, fn _sandbox, ["node-a"] -> {:ok, "node-a"} end)

      stub(Nodes, :call, fn
        "node-a", "create", %{from_disk_snapshot: _}, _opts -> {:error, "clone failed"}
        "node-a", "delete", _args, _opts -> {:ok, %{}}
      end)

      assert %{"code" => "snapshot_restore_failed"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes", %{snapshot_id: snapshot.id})
               |> json_response(:bad_gateway)

      refute Repo.exists?(from(s in Sandbox, where: s.account_id == ^account.id and s.state == :running))
    end

    test "creating from a snapshot needs the cache access its source's commands could hold", %{
      conn: conn,
      account: account
    } do
      snapshot =
        disk_snapshot_fixture(
          account: account,
          node_name: "node-a",
          expires_at: DateTime.add(DateTime.utc_now(), 3600),
          guest_grant: %{"scopes" => ["ci"], "all_projects" => true}
        )

      # One create in all: the refused one never reaches a node.
      stub(Capacity, :place_on_node, fn _sandbox, ["node-a"] -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", %{from_disk_snapshot: _}, _opts -> {:ok, %{}} end)

      assert %{"code" => "forbidden", "message" => message} =
               account
               |> token_conn(["account:sandboxes:write"])
               |> post(~p"/api/accounts/#{account.name}/sandboxes", %{snapshot_id: snapshot.id})
               |> json_response(:forbidden)

      assert message =~ "cache access this credential lacks"

      # The account's own administrator covers it.
      assert %{"state" => "running"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes", %{snapshot_id: snapshot.id})
               |> json_response(:created)

      assert %Sandbox{guest_grant: %{"scopes" => ["ci"]}} =
               Repo.one!(from(s in Sandbox, where: s.account_id == ^account.id))
    end

    test "refuses sandboxes an integration owns, and snapshots without an archive tier", %{
      conn: conn,
      account: account
    } do
      orb = sandbox_fixture(account: account, amp_orb_id: "amp-thread", node_name: "node-a")
      reject(&Nodes.call/4)

      assert %{"code" => "snapshot_not_supported"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{orb.id}/snapshots", %{})
               |> json_response(:conflict)

      stub(Environment, :sandbox_archive_after_hours, fn -> nil end)
      plain = sandbox_fixture(account: account, node_name: "node-a")

      assert %{"code" => "snapshots_unavailable"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/sandboxes/#{plain.id}/snapshots", %{})
               |> json_response(:unprocessable_entity)
    end
  end

  describe "usage" do
    setup do
      stub(DateTime, :utc_now, fn -> ~U[2026-10-20 00:00:00.000000Z] end)
      stub(Tuist.Billing, :current_billing_period, fn _account -> nil end)
      stub(Environment, :sandboxes_billing_starts_at, fn -> ~U[2026-10-10 00:00:00Z] end)

      # Runners spent 60 of the 100 free macOS minutes.
      stub(Tuist.Runners.Billing, :compute_units_by_platform, fn _account_id, _from, _to ->
        [%{platform: :macos, total_units: 60 * 60_000}]
      end)

      :ok
    end

    defp ran_mac(account, from, to), do: mac_events(account, "api", [{"started", from}, {"paused", to}])

    defp mac_events(account, source, events) do
      sandbox_id = Ecto.UUID.generate()

      SandboxEvent.Buffer.insert_all(
        for {event, at} <- events do
          %{
            id: UUIDv7.generate(),
            account_id: account.id,
            sandbox_id: sandbox_id,
            event: event,
            source: source,
            vcpus: 8,
            memory_mb: 8192,
            workspace_gb: 10,
            boot_source: "",
            duration_ms: 0,
            wait_ms: 0,
            guaranteed_cpu_milli: 8000,
            error_message: "",
            node_name: "",
            template: "",
            repository: "",
            platform: "darwin",
            inserted_at: %{DateTime.to_naive(at) | microsecond: {0, 6}}
          }
        end
      )
    end

    test "answers the current period's value, credits, billed amount, days and projection", %{
      conn: conn,
      account: account
    } do
      # Two hours before billing started ($6.00 of early access), one after:
      # 40 free minutes are left, so 40 minutes ($2.00) are free and 20 ($1.00) billed.
      ran_mac(account, ~U[2026-10-05 10:00:00Z], ~U[2026-10-05 12:00:00Z])
      ran_mac(account, ~U[2026-10-12 10:00:00Z], ~U[2026-10-12 11:00:00Z])

      # A simulator's 10 minutes before simulators were billed ($0.20 of
      # early access, left off its card) and 25 after ($0.50, 10 macOS
      # minutes). The meter's 70 billable minutes spend the 40 free ones and
      # bill 30 ($1.50), and the simulator's 1/7 share of them is 21 cents.
      stub(Environment, :simulators_billing_starts_at, fn -> ~U[2026-10-10 00:00:00Z] end)

      mac_events(account, "simulator", [
        {"simulator_started", ~U[2026-10-05 10:00:00Z]},
        {"simulator_stopped", ~U[2026-10-05 10:10:00Z]},
        {"simulator_started", ~U[2026-10-12 10:00:00Z]},
        {"simulator_stopped", ~U[2026-10-12 10:25:00Z]}
      ])

      no_simulators = %{
        "minutes" => 0,
        "previous_period_minutes" => 0,
        "projected_minutes" => 0,
        "value_cents" => 0,
        "trial_credit_cents" => 0,
        "free_minutes_credit_cents" => 0,
        "billed_cents" => 0
      }

      assert conn |> get(~p"/api/accounts/#{account.name}/sandboxes/usage") |> json_response(:ok) == %{
               "period" => %{"start" => "2026-10-01", "end" => "2026-11-01"},
               "currency" => "USD",
               "value_cents" => 970,
               "billed_cents" => 150,
               "macos" => %{
                 "minutes" => 180,
                 "previous_period_minutes" => 0,
                 # 180 minutes in 19 of October's 31 days.
                 "projected_minutes" => 293,
                 "cents_per_minute" => 5,
                 "value_cents" => 900,
                 "early_access_credit_cents" => 600,
                 "trial_credit_cents" => 0,
                 "free_minutes_credit_cents" => 171,
                 "billed_cents" => 129
               },
               "linux" => %{
                 "vcpu_hours" => 0.0,
                 "memory_gib_hours" => 0.0,
                 "previous_period_vcpu_hours" => 0.0,
                 "projected_vcpu_hours" => 0,
                 "cents_per_vcpu_hour" => 4.8,
                 "cents_per_gib_hour" => 0.6,
                 "value_cents" => 0,
                 "early_access_credit_cents" => 0,
                 "trial_credit_cents" => 0,
                 "free_minutes_credit_cents" => 0,
                 "billed_cents" => 0
               },
               "simulators" => %{
                 "value_cents" => 50,
                 "billed_cents" => 21,
                 "cents_per_minute" => 2,
                 "ios" => %{
                   no_simulators
                   | "minutes" => 25,
                     # 25 minutes in 19 of October's 31 days.
                     "projected_minutes" => 40,
                     "value_cents" => 50,
                     "free_minutes_credit_cents" => 29,
                     "billed_cents" => 21
                 },
                 "android" => no_simulators
               },
               "days" => [
                 %{"date" => "2026-10-05", "value_cents" => 620, "simulators_value_cents" => 0},
                 %{"date" => "2026-10-12", "value_cents" => 350, "simulators_value_cents" => 50}
               ]
             }
    end

    test "is readable with account:sandboxes:write and not with other scopes", %{account: account} do
      account
      |> token_conn(["account:sandboxes:write"])
      |> get(~p"/api/accounts/#{account.name}/sandboxes/usage")
      |> json_response(:ok)

      account
      |> token_conn(["account:runners:read"])
      |> get(~p"/api/accounts/#{account.name}/sandboxes/usage")
      |> json_response(:forbidden)
    end
  end

  describe "sandbox settings" do
    test "members read them, admins change them, and invalid settings change nothing", %{conn: conn} do
      admin = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
      account = organization.account
      member = AccountsFixtures.user_fixture(preload: [:account])
      :ok = Tuist.Accounts.add_user_to_organization(member, organization, role: :user)
      path = ~p"/api/accounts/#{account.name}/sandboxes/settings"
      as = fn user -> Authentication.put_current_user(conn, user) end

      assert %{"member_limit_enabled" => false, "running_sandboxes_per_member" => nil} =
               member |> as.() |> get(path) |> json_response(:ok)

      member |> as.() |> patch(path, %{member_limit_enabled: true}) |> json_response(:forbidden)

      token = token_conn(account, ["account:sandboxes:write"])
      assert %{"member_limit_enabled" => false} = token |> get(path) |> json_response(:ok)
      token |> patch(path, %{member_limit_enabled: true}) |> json_response(:forbidden)

      assert %{"code" => "invalid_input", "message" => "running_sandboxes_per_member is required while the limit is on"} =
               admin |> as.() |> patch(path, %{member_limit_enabled: true}) |> json_response(:bad_request)

      assert %{"member_limit_enabled" => true, "running_sandboxes_per_member" => 2} =
               admin
               |> as.()
               |> patch(path, %{member_limit_enabled: true, running_sandboxes_per_member: 2})
               |> json_response(:ok)

      # Only the fields given change.
      assert %{"member_limit_enabled" => false, "running_sandboxes_per_member" => 2} =
               admin |> as.() |> patch(path, %{member_limit_enabled: false}) |> json_response(:ok)
    end
  end

  describe "egress" do
    setup do
      stub(Capacity, :place, fn _sandbox -> {:ok, "node-a"} end)
      stub(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{"template_tag" => "sha-1"}} end)
      :ok
    end

    test "members read policies, admins write them, and one is the default at a time", %{conn: conn} do
      admin = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
      account = organization.account
      member = AccountsFixtures.user_fixture(preload: [:account])
      :ok = Tuist.Accounts.add_user_to_organization(member, organization, role: :user)
      path = ~p"/api/accounts/#{account.name}/sandboxes/egress-policies"
      as = fn user -> Authentication.put_current_user(conn, user) end

      member |> as.() |> post(path, %{name: "ci", egress: %{}}) |> json_response(:forbidden)

      admin |> as.() |> post(path, %{name: "CI", egress: %{}}) |> json_response(:bad_request)

      assert %{"code" => "invalid_input", "message" => "egress `exa mple.com` in `domains` is not a domain" <> _} =
               admin
               |> as.()
               |> post(path, %{name: "ci", egress: %{domains: ["exa mple.com"]}})
               |> json_response(:bad_request)

      assert %{"id" => ci_id, "default" => true, "egress" => %{"domains" => ["github.com"], "mode" => "enforce"}} =
               admin
               |> as.()
               |> post(path, %{name: "ci", egress: %{domains: ["GitHub.com"]}, default: true})
               |> json_response(:created)

      assert %{"code" => "invalid_input", "message" => "name is taken by another policy"} =
               admin |> as.() |> post(path, %{name: "ci", egress: %{}}) |> json_response(:bad_request)

      # Any 16 bytes are a raw UUID to Ecto, but a name of that length isn't an ID.
      named = &(admin |> as.() |> post(path, %{name: &1, egress: %{}}) |> json_response(&2))
      assert %{"id" => sixteen_id} = named.("agent-test-block", :created)
      assert %{"id" => ^sixteen_id} = member |> as.() |> get("#{path}/agent-test-block") |> json_response(:ok)
      assert named.(Ecto.UUID.generate(), :bad_request)["message"] =~ "can't be a UUID"
      admin |> as.() |> delete("#{path}/agent-test-block") |> json_response(:ok)

      # A new default takes over from the old one.
      assert %{"name" => "offline", "default" => true} =
               admin |> as.() |> post(path, %{name: "offline", egress: %{}, default: true}) |> json_response(:created)

      assert %{"egress_policies" => [%{"name" => "offline", "default" => true}, %{"id" => ^ci_id, "default" => false}]} =
               member |> as.() |> get(path) |> json_response(:ok)

      # By name or ID; only the fields given change.
      assert %{"id" => ^ci_id, "name" => "ci-github", "egress" => %{"domains" => ["github.com"]}} =
               admin |> as.() |> patch(path <> "/ci", %{name: "ci-github"}) |> json_response(:ok)

      member |> as.() |> patch(path <> "/#{ci_id}", %{default: true}) |> json_response(:forbidden)
      member |> as.() |> delete(path <> "/#{ci_id}") |> json_response(:forbidden)
      assert %{"name" => "ci-github"} = member |> as.() |> get(path <> "/#{ci_id}") |> json_response(:ok)

      admin |> as.() |> delete(path <> "/ci-github") |> json_response(:ok)
      member |> as.() |> get(path <> "/ci-github") |> json_response(:not_found)
    end

    test "a create takes the named policy, else its own egress, else the account's default", %{
      conn: conn,
      account: account
    } do
      {:ok, default} =
        EgressPolicies.create(account.id, %{name: "ci", egress: %{"domains" => ["github.com"]}, default: true})

      {:ok, offline} = EgressPolicies.create(account.id, %{name: "offline", egress: %{"mode" => "observe"}})
      path = ~p"/api/accounts/#{account.name}/sandboxes"
      default_id = default.id
      offline_id = offline.id

      assert %{"egress" => %{"domains" => ["github.com"]}, "egress_policy_id" => ^default_id} =
               conn |> post(path, %{}) |> json_response(:created)

      assert %{"egress" => %{"domains" => [], "mode" => "observe"}, "egress_policy_id" => ^offline_id} =
               conn |> post(path, %{egress_policy: "offline"}) |> json_response(:created)

      assert %{"egress" => %{"domains" => ["pypi.org"]}, "egress_policy_id" => nil} =
               conn |> post(path, %{egress: %{domains: ["pypi.org"]}}) |> json_response(:created)

      assert %{"egress" => nil, "egress_policy_id" => nil} = conn |> post(path, %{egress: nil}) |> json_response(:created)

      conn |> post(path, %{egress_policy: "missing"}) |> json_response(:not_found)

      assert %{"code" => "invalid_input"} =
               conn |> post(path, %{egress_policy: "ci", egress: nil}) |> json_response(:bad_request)
    end

    test "editing or deleting a policy leaves the sandboxes created from it alone", %{conn: conn, account: account} do
      {:ok, policy} = EgressPolicies.create(account.id, %{name: "ci", egress: %{"domains" => ["github.com"]}})
      policies = ~p"/api/accounts/#{account.name}/sandboxes/egress-policies"

      %{"id" => id} =
        conn |> post(~p"/api/accounts/#{account.name}/sandboxes", %{egress_policy: "ci"}) |> json_response(:created)

      conn |> patch(policies <> "/ci", %{egress: %{domains: ["gitlab.com"]}}) |> json_response(:ok)
      assert %Sandbox{egress: %{"domains" => ["github.com"]}, egress_policy_id: policy_id} = Repo.get!(Sandbox, id)
      assert policy_id == policy.id

      conn |> delete(policies <> "/ci") |> json_response(:ok)
      assert %Sandbox{egress: %{"domains" => ["github.com"]}, egress_policy_id: nil} = Repo.get!(Sandbox, id)
    end

    test "changes a sandbox's policy and reads its log", %{conn: conn, account: account} do
      {:ok, policy} = EgressPolicies.create(account.id, %{name: "ci", egress: %{"domains" => ["github.com"]}})
      policy_id = policy.id
      sandbox = sandbox_fixture(account: account, state: :archived, node_name: nil)
      path = ~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/egress"

      assert %{"code" => "invalid_input"} = conn |> put(path, %{}) |> json_response(:bad_request)

      assert %{"egress" => %{"domains" => ["github.com"]}, "egress_policy_id" => ^policy_id} =
               conn |> put(path, %{egress_policy: "ci"}) |> json_response(:ok)

      # Rules of its own stop following the policy.
      assert %{"egress" => %{"cidrs" => ["203.0.113.0/24"], "mode" => "observe"}, "egress_policy_id" => nil} =
               conn |> put(path, %{egress: %{cidrs: ["203.0.113.7/24"], mode: "observe"}}) |> json_response(:ok)

      assert %{"egress" => nil} = conn |> put(path, %{egress: nil}) |> json_response(:ok)

      conn |> put(path, %{egress: %{}}) |> json_response(:ok)
      assert %{"egress" => nil} = conn |> delete(path) |> json_response(:ok)

      assert %{"records" => [], "suggested_egress" => nil, "since" => _} =
               conn |> get(path <> "/log") |> json_response(:ok)

      assert %{"code" => "invalid_input"} = conn |> get(path <> "/log?since=yesterday") |> json_response(:bad_request)
    end

    test "every policy change is recorded with who made it and what it replaced", %{
      conn: conn,
      account: account,
      user: user
    } do
      policies = ~p"/api/accounts/#{account.name}/sandboxes/egress-policies"
      sandbox = sandbox_fixture(account: account, state: :archived, node_name: nil)
      egress = ~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/egress"
      rules = &%{"cidrs" => [], "domains" => [&1], "mode" => "enforce"}

      %{"id" => old} =
        conn |> post(policies, %{name: "old", egress: rules.("a.test"), default: true}) |> json_response(:created)

      %{"id" => ci} = conn |> post(policies, %{name: "ci", egress: rules.("a.test")}) |> json_response(:created)
      conn |> put(egress, %{egress: rules.("a.test")}) |> json_response(:ok)
      # The same rules, now followed from a policy, and then no change at all.
      conn |> put(egress, %{egress_policy: "ci"}) |> json_response(:ok)
      conn |> put(egress, %{egress_policy: "ci"}) |> json_response(:ok)
      conn |> patch(policies <> "/ci", %{egress: rules.("b.test"), default: true}) |> json_response(:ok)
      conn |> patch(policies <> "/ci", %{name: "ci"}) |> json_response(:ok)
      conn |> delete(policies <> "/ci") |> json_response(:ok)
      conn |> delete(egress) |> json_response(:ok)

      policy = &%{"name" => &1, "egress" => rules.(&2), "default" => &3}
      followed = &%{"egress" => &1, "egress_policy_id" => &2}

      changes =
        Repo.all(from(c in EgressChange, where: c.account_id == ^account.id, order_by: c.id))

      assert Enum.map(changes, &{&1.action, &1.policy_id || &1.sandbox_id, &1.before, &1.after}) == [
               {:policy_created, old, nil, policy.("old", "a.test", true)},
               {:policy_created, ci, nil, policy.("ci", "a.test", false)},
               {:sandbox_updated, sandbox.id, followed.(nil, nil), followed.(rules.("a.test"), nil)},
               {:sandbox_updated, ci, followed.(rules.("a.test"), nil), followed.(rules.("a.test"), ci)},
               # The default moves from one policy to the other.
               {:policy_updated, old, policy.("old", "a.test", true), policy.("old", "a.test", false)},
               {:policy_updated, ci, policy.("ci", "a.test", false), policy.("ci", "b.test", true)},
               {:policy_deleted, ci, policy.("ci", "b.test", true), nil},
               {:sandbox_updated, sandbox.id, followed.(rules.("a.test"), nil), followed.(nil, nil)}
             ]

      assert changes |> Enum.map(& &1.actor) |> Enum.uniq() == ["user #{user.id}"]
    end

    test "too many changes answer rate_limited with when to retry", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, state: :archived, node_name: nil)

      stub(Tuist.RateLimit.InMemory, :hit, fn
        "sandboxes:egress:changes:" <> _, _window, _limit, _increment -> {:deny, 30_000}
        _key, _window, _limit, _increment -> {:allow, 1}
      end)

      conn = put(conn, ~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/egress", %{egress: %{}})
      assert %{"code" => "rate_limited"} = json_response(conn, :too_many_requests)
      assert get_resp_header(conn, "retry-after") == ["30"]
      assert Repo.reload!(sandbox).egress == nil
    end

    test "names the log's new destinations, in the shape the schema publishes", %{conn: conn, account: account} do
      now = DateTime.utc_now()
      older = sandbox_fixture(account: account, node_name: "node-a", inserted_at: DateTime.add(now, -20, :day))
      sandbox = sandbox_fixture(account: account, node_name: "node-a", inserted_at: DateTime.add(now, -1, :hour))

      lookup = fn host, at ->
        ms = DateTime.to_unix(at, :millisecond)

        %{
          "kind" => "dns",
          "host" => host,
          "verdict" => "allowed",
          "count" => 1,
          "first_seen_ms" => ms,
          "last_seen_ms" => ms
        }
      end

      :ok =
        Sandboxes.EgressLog.ingest("node-a", %{
          "sandboxes" => [
            %{"sandbox_id" => older.id, "records" => [lookup.("github.com", DateTime.add(now, -10, :day))]},
            %{"sandbox_id" => sandbox.id, "records" => [lookup.("github.com", now), lookup.("telemetry.example", now)]}
          ]
        })

      response =
        conn
        |> get(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/egress/log")
        |> json_response(:ok)

      assert_schema(response, "SandboxEgressLog", Spec.spec())
      assert response["new_destinations"] == ["telemetry.example"]

      assert Map.new(response["records"], &{&1["host"], &1["new"]}) == %{
               "github.com" => false,
               "telemetry.example" => true
             }
    end
  end

  defp network_list_stdout do
    request = %{
      "t" => "e",
      "id" => "r1",
      "method" => "GET",
      "url" => "https://api.test/",
      "started_at" => 1_766_400_000_000,
      "status" => 200,
      "duration_ms" => 80
    }

    JSON.encode!(%{paused: false, full: false, cursor: "3:90", reset: false, more: false, events: [request]})
  end
end
