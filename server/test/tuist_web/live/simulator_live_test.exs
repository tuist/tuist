defmodule TuistWeb.SimulatorLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Simulator
  alias TuistTestSupport.Fixtures.AccountsFixtures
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

  test "explains a simulator that cannot stream yet", %{conn: conn, account: account, simulator: simulator} do
    simulator |> Ecto.Changeset.change(state: :creating) |> Repo.update!()
    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    render_async(view)
    assert_push_event(view, "simulator-failed", %{message: message})
    assert message =~ "still booting"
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
end
