defmodule TuistWeb.SimulatorLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Simulator
  alias Tuist.Sandboxes.Simulators
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AppBuildsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.SandboxesFixtures
  alias TuistWeb.Errors.NotFoundError

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture()
    %{account: account} = AccountsFixtures.organization_fixture(creator: user, preload: [:account])
    host = SandboxesFixtures.sandbox_fixture(account: account, platform: :darwin)

    simulator =
      Repo.insert!(%Simulator{
        account_id: account.id,
        sandbox_id: host.id,
        device_type: "iPhone 18 Pro",
        state: :ready,
        last_active_at: DateTime.utc_now(:second)
      })

    conn = conn |> assign(:selected_account, account) |> log_in_user(user)
    %{conn: conn, user: user, account: account, simulator: simulator}
  end

  test "pushes a gateway URL whose grant admits only this exposure", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    # simstream already serves, so opening the view runs one status check.
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)

    {:ok, view, html} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert html =~ "iPhone 18 Pro"
    assert has_element?(view, "#simulator-device[phx-hook='SimulatorScreen']")
    render_async(view)

    assert_push_event(view, "simulator-view", %{url: url, token: token})
    %URI{scheme: "wss", host: host, query: query} = URI.parse(url)
    [exposure_id, "ports", "example", "net"] = String.split(host, ".")
    %{"tuist_port_grant" => grant} = URI.decode_query(query)
    assert {:ok, %{port: 3300}} = Ports.validate(exposure_id, grant)
    assert byte_size(token) > 20
    {:ok, other} = Ports.expose(Repo.get!(Sandbox, simulator.sandbox_id), 3301)
    assert {:error, :unauthorized} = Ports.validate(other.id, grant)
  end

  test "follows a booting simulator and streams it once it is ready", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
    # A cold create places the simulator on a host only once one has room.
    booting = simulator |> Ecto.Changeset.change(state: :creating, sandbox_id: nil) |> Repo.update!()

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert_push_event(view, "simulator-status", %{message: "Booting the simulator…"})
    refute_push_event(view, "simulator-view", %{})
    assert has_element?(view, "#simulator-delete-button[disabled]")

    booting |> Ecto.Changeset.change(state: :ready, sandbox_id: simulator.sandbox_id) |> Repo.update!()
    send(view.pid, :poll_boot)
    render_async(view)
    assert_push_event(view, "simulator-view", %{url: url})
    assert url =~ "wss://"
  end

  test "shows why a simulator's boot failed", %{conn: conn, account: account, simulator: simulator} do
    simulator
    |> Ecto.Changeset.change(state: :failed, error_message: "No Mac had room for the simulator.")
    |> Repo.update!()

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert_push_event(view, "simulator-failed", %{message: "No Mac had room for the simulator."})
  end

  test "deletes the simulator after confirming and returns to the list", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")

    view |> element("#simulator-delete-button") |> render_click()
    assert_push_event(view, "open-modal", %{id: "simulator-confirm-delete"})
    # The modal's body renders through a portal, out of `element/2`'s reach.
    render_click(view, "delete")

    assert_redirect(view, "/#{account.name}/simulators", 1_000)
    refute Repo.get(Simulator, simulator.id)
  end

  test "installs one of the account's previews with a simulator build and launches it", %{
    conn: conn,
    user: user,
    account: account,
    simulator: simulator
  } do
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    other_project = ProjectsFixtures.project_fixture()

    runnable =
      AppBuildsFixtures.preview_fixture(project: project, display_name: "Runnable", supported_platforms: [:ios_simulator])

    AppBuildsFixtures.preview_fixture(project: project, display_name: "DeviceOnly", supported_platforms: [:ios])
    AppBuildsFixtures.preview_fixture(project: project, display_name: "AndroidOnly", supported_platforms: [:android])

    AppBuildsFixtures.preview_fixture(
      project: other_project,
      display_name: "Foreign",
      supported_platforms: [:ios_simulator]
    )

    runnable_id = runnable.id
    simulator_id = simulator.id
    user_id = user.id

    expect(Simulators, :install, fn %Simulator{id: ^simulator_id}, {:preview, ^runnable_id}, opts ->
      assert opts[:launch] == true
      assert %{id: ^user_id} = opts[:subject]
      {:ok, %{}}
    end)

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    view |> element("#simulator-install-button") |> render_click()

    # The modal's body renders through a portal, out of `element/2`'s reach.
    html = render(view)
    assert html =~ "Runnable"
    refute html =~ "DeviceOnly"
    refute html =~ "AndroidOnly"
    refute html =~ "Foreign"
    assert html =~ ~s(id="simulator-install-#{runnable.id}")

    render_click(view, "install_preview", %{"id" => runnable.id})
    render_async(view)
    assert render(view) =~ "The preview was installed and launched."
  end

  test "an Android emulator's page offers Back and no rotate or shake", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    assert {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    refute has_element?(view, "[data-simulator-button='back']")
    assert has_element?(view, "[data-simulator-action='rotate'][data-direction='left']")
    # iOS draws the Dynamic Island into the stream, so the frame adds none.
    assert has_element?(view, "#simulator-device[data-frame='iphone']")
    refute has_element?(view, "#simulator-device [data-part='cutout']")

    simulator |> Ecto.Changeset.change(platform: :android, device_type: "pixel_7") |> Repo.update!()
    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert has_element?(view, "#simulator-device-toolbar [data-simulator-button='back']")
    refute has_element?(view, "[data-simulator-action='rotate']")
    refute has_element?(view, "[data-simulator-action='shake']")
    # Its frame is a Pixel's, with a punch-hole camera, not an iPhone's.
    assert has_element?(view, "#simulator-device[data-frame='pixel'] [data-part='cutout'][data-kind='hole']")
  end

  test "Live view and Logs are page tabs that keep the stream and the log rendered", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert has_element?(view, "#simulator-tab-live[data-selected]")
    refute has_element?(view, "[data-part='workspace'][hidden]")
    assert has_element?(view, "[data-part='logs-panel'][hidden] #simulator-logs")

    view |> element("#simulator-tab-logs") |> render_click()
    assert_patch(view, ~p"/#{account.name}/simulators/#{simulator.id}?tab=logs")
    refute has_element?(view, "[data-part='logs-panel'][hidden]")
    # Hidden, not removed, so the hook keeps streaming the device.
    assert has_element?(view, "[data-part='workspace'][hidden] #simulator-card")

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}?tab=logs")
    assert has_element?(view, "#simulator-tab-logs[data-selected]")
  end

  test "shows who created the simulator", %{conn: conn, user: user, account: account, simulator: simulator} do
    simulator |> Ecto.Changeset.change(created_by_user_id: user.id) |> Repo.update!()
    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert has_element?(view, "#simulator-creator", Repo.preload(user, :account).account.name)
  end

  test "another account's simulator is not found", %{conn: conn, account: account} do
    other = AccountsFixtures.account_fixture()
    host = SandboxesFixtures.sandbox_fixture(account: other, platform: :darwin)

    foreign =
      Repo.insert!(%Simulator{
        account_id: other.id,
        sandbox_id: host.id,
        device_type: "iPhone 18 Pro",
        state: :ready,
        last_active_at: DateTime.utc_now(:second)
      })

    assert_raise NotFoundError, fn -> live(conn, ~p"/#{account.name}/simulators/#{foreign.id}") end
  end

  test "populates the App log picker from installed apps, auto-follows the first, and supports switching or custom entry",
       %{
         conn: conn,
         account: account,
         simulator: simulator
       } do
    stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)

    stub(Sandboxes, :exec, fn _sandbox, cmd, _opts ->
      script = inspect(cmd)

      if script =~ "Info.plist" do
        {:ok, %{exit_code: 0, stdout: "dev.tuist.App\tTuist\t1.0\t[]\n", stderr: ""}}
      else
        {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}}
      end
    end)

    {:ok, view, _html} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    render_async(view, 1_000)
    render_async(view, 1_000)

    assert_push_event(view, "simulator-view", %{})
    assert_push_event(view, "simulator-logs-select", %{app: "dev.tuist.App", follow: true})
    assert has_element?(view, "#simulator-logs-app-select [data-value='dev.tuist.App']", "Tuist (dev.tuist.App)")
    assert has_element?(view, "#simulator-logs-app-select [data-value='com.apple.mobilesafari']")
    refute has_element?(view, "#simulator-logs-app-id")

    # Switching to a built-in app pushes a follow event for it.
    render_hook(view, "select_log_app", %{"value" => ["com.apple.mobilesafari"]})
    assert_push_event(view, "simulator-logs-select", %{app: "com.apple.mobilesafari", follow: true})

    # Choosing the custom option reveals the manual bundle ID input without auto-following.
    render_hook(view, "select_log_app", %{"value" => ["__custom__"]})
    assert has_element?(view, "#simulator-logs-app-id")
    refute_push_event(view, "simulator-logs-select", %{app: "__custom__"})

    # Opening the Logs tab reloads the installed apps without overriding the current selection.
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts ->
      {:ok, %{exit_code: 0, stdout: "dev.tuist.App\tTuist\t1.0\t[]\ndev.tuist.Beta\tBeta\t2.0\t[]\n", stderr: ""}}
    end)

    view |> element("#simulator-tab-logs") |> render_click()
    render_async(view, 1_000)

    assert has_element?(view, "#simulator-logs-app-select [data-value='dev.tuist.Beta']", "Beta (dev.tuist.Beta)")
    assert has_element?(view, "#simulator-logs-app-id")
  end

  test "an Android emulator without user apps offers built-in apps and does not auto-follow", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)

    host =
      SandboxesFixtures.sandbox_fixture(
        account: account,
        platform: :linux,
        template: "android",
        simulator_host: true
      )

    simulator
    |> Ecto.Changeset.change(platform: :android, device_type: "pixel_7", sandbox_id: host.id)
    |> Repo.update!()

    stub(Sandboxes, :exec, fn _sandbox, cmd, _opts ->
      if inspect(cmd) =~ "pm list packages -3" do
        {:ok, %{exit_code: 0, stdout: "", stderr: ""}}
      else
        {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}}
      end
    end)

    {:ok, view, _html} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    render_async(view, 1_000)
    render_async(view, 1_000)

    assert_push_event(view, "simulator-view", %{})
    refute_push_event(view, "simulator-logs-select", %{})
    assert has_element?(view, "#simulator-logs-app-select [data-value='com.android.settings']")
    assert has_element?(view, "#simulator-logs-app-select [data-value='com.android.chrome']")
    assert has_element?(view, "#simulator-logs-app-select [data-value='__custom__']", "Other package name…")
  end

  test "is not found without the account's cloud simulators flag", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    stub(Tuist.FeatureFlags, :cloud_simulators_enabled?, fn ^account -> false end)

    assert_raise NotFoundError, fn -> live(conn, ~p"/#{account.name}/simulators/#{simulator.id}") end
    assert_raise NotFoundError, fn -> live(conn, ~p"/#{account.name}/simulators") end
  end

  test "the simulators page lists only the account's simulators and leads to each one's page, which leads back", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    other = AccountsFixtures.account_fixture()

    foreign =
      Repo.insert!(%Simulator{
        account_id: other.id,
        device_type: "iPhone 18",
        state: :ready,
        last_active_at: DateTime.utc_now(:second)
      })

    {:ok, list, _} = live(conn, ~p"/#{account.name}/simulators")
    assert has_element?(list, "#simulators-table", "iPhone 18 Pro")
    assert has_element?(list, "#simulators-table", "Ready")
    refute render(list) =~ foreign.id

    {:ok, page, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert has_element?(page, "[data-part='back-button'][href='/#{account.name}/simulators']")
  end

  test "the simulators page creates a simulator of the chosen device and opens its page while it boots", %{
    conn: conn,
    user: user,
    account: account
  } do
    user_id = user.id
    account_id = account.id

    expect(Simulators, :create, fn %{id: ^account_id}, "pixel_9", opts ->
      assert opts[:platform] == :android
      assert opts[:wait_ms] == 0
      assert opts[:created_by_user_id] == user_id

      {:ok,
       Repo.insert!(%Simulator{
         account_id: account_id,
         platform: :android,
         device_type: "pixel_9",
         state: :creating,
         last_active_at: DateTime.utc_now(:second)
       })}
    end)

    {:ok, list, _} = live(conn, ~p"/#{account.name}/simulators")
    assert has_element?(list, "#create-simulator-button")
    # The modal's body renders through a portal, out of `form/3`'s reach.
    assert render(list) =~ ~s(id="create-simulator-device-ios" name="device" value="iPhone 18 Pro")

    render_hook(list, "select_platform", %{"value" => ["android"]})
    assert render(list) =~ ~s(id="create-simulator-device-android" name="device" value="pixel_7")

    render_submit(list, "create", %{"device" => " pixel_9 "})
    {path, _flash} = assert_redirect(list, 1_000)

    [created] = Repo.all(from(s in Simulator, where: s.device_type == "pixel_9"))
    assert path == "/#{account.name}/simulators/#{created.id}"
  end

  test "the simulators page shows when an idle simulator goes", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    simulator
    |> Ecto.Changeset.change(last_active_at: DateTime.add(DateTime.utc_now(:second), -270))
    |> Repo.update!()

    {:ok, list, _} = live(conn, ~p"/#{account.name}/simulators")
    assert has_element?(list, "#simulators-table", "In 5 min")
  end
end
