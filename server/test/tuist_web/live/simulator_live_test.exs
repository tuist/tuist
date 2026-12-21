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
    refute has_element?(view, "#simulator-back")
    assert has_element?(view, "#simulator-rotate-left")
    assert has_element?(view, "#simulator-device[data-frame='iphone'] [data-part='cutout'][data-kind='island']")

    simulator |> Ecto.Changeset.change(platform: :android, device_type: "pixel_7") |> Repo.update!()
    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert has_element?(view, "#simulator-back[data-simulator-button='back']")
    refute has_element?(view, "#simulator-rotate-left")
    refute has_element?(view, "#simulator-shake")
    # Its frame is a Pixel's, with a punch-hole camera, not an iPhone's.
    assert has_element?(view, "#simulator-device[data-frame='pixel'] [data-part='cutout'][data-kind='hole']")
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

  test "is not found without the account's cloud simulators flag", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    stub(Tuist.FeatureFlags, :cloud_simulators_enabled?, fn ^account -> false end)

    assert_raise NotFoundError, fn -> live(conn, ~p"/#{account.name}/simulators/#{simulator.id}") end
  end
end
