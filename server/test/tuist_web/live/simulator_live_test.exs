defmodule TuistWeb.SimulatorLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Ecto.Query
  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  alias Tuist.Accounts
  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Runners.Allowance
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Simulator
  alias Tuist.Sandboxes.SimulatorArtifact
  alias Tuist.Sandboxes.SimulatorArtifacts
  alias Tuist.Sandboxes.Simulators
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AppBuildsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.SandboxesFixtures
  alias TuistWeb.Errors.NotFoundError

  # The page pushes its events from async work, which outlasts ExUnit's 100 ms
  # default on a busy machine.
  @async_timeout 5_000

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
    render_async(view, 1_000)

    assert_push_event(view, "simulator-view", %{url: url, token: token}, @async_timeout)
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
    assert_push_event(view, "simulator-status", %{message: "Booting the simulator… " <> _seconds}, @async_timeout)
    refute_push_event(view, "simulator-view", %{})
    assert has_element?(view, "#simulator-busy-button[disabled]")

    booting |> Ecto.Changeset.change(state: :ready, sandbox_id: simulator.sandbox_id) |> Repo.update!()
    send(view.pid, :poll_boot)
    render_async(view, 1_000)
    assert_push_event(view, "simulator-view", %{url: url}, @async_timeout)
    assert url =~ "wss://"
  end

  test "restores a paused simulator as its page opens and streams it once it is ready", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)

    paused =
      simulator
      |> Ecto.Changeset.change(state: :paused, sandbox_id: nil, paused_at: DateTime.utc_now(:second))
      |> Repo.update!()

    # The restore itself runs in the server's task (`Simulators.resume/1`).
    expect(Simulators, :resume, fn %Simulator{id: id, state: :paused} ->
      Repo.update_all(from(s in Simulator, where: s.id == ^id), set: [state: :resuming])
      :busy
    end)

    {:ok, view, _html} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert_push_event(view, "simulator-status", %{message: "Restoring the simulator… " <> _seconds}, @async_timeout)
    refute_push_event(view, "simulator-view", %{})
    assert has_element?(view, "#simulator-busy-button[disabled]")

    paused |> Ecto.Changeset.change(state: :ready, sandbox_id: simulator.sandbox_id, paused_at: nil) |> Repo.update!()
    send(view.pid, :poll_boot)
    render_async(view, 1_000)
    assert_push_event(view, "simulator-view", %{url: url}, @async_timeout)
    assert url =~ "wss://"
  end

  describe "pausing from the page" do
    setup do
      stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
      stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
      :ok
    end

    test "keeps every open page paused, though its stream drops, until someone resumes it", %{
      conn: conn,
      account: account,
      simulator: simulator
    } do
      stub(Simulators, :pause, fn %{id: id}, [source: :dashboard, user_id: _] ->
        set_simulator(id, state: :pausing)
        Phoenix.PubSub.broadcast(Tuist.PubSub, "simulator_activity:#{id}", :simulator_pausing)
        {:error, :stale}
      end)

      {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
      {:ok, teammate, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
      for page <- [view, teammate], do: render_async(page, 1_000)

      view |> element("#simulator-pause-button") |> render_click()

      for page <- [view, teammate] do
        assert_push_event(page, "simulator-paused", %{state: "pausing"}, @async_timeout)
        assert has_element?(page, "#simulator-busy-button[disabled]", "Pausing…")
      end

      set_simulator(simulator.id, state: :paused, sandbox_id: nil, paused_at: DateTime.utc_now(:second))
      reject(&Simulators.resume/1)

      for page <- [view, teammate] do
        send(page.pid, :poll_pause)
        assert_push_event(page, "simulator-paused", %{state: "paused"}, @async_timeout)
        # The hook asks for this as its stream drops.
        render_hook(page, "reopen", %{})
        assert has_element?(page, "#simulator-resume-button")
        refute has_element?(page, "#simulator-pause-button")
      end
    end

    test "Resume restores the simulator, and a teammate's paused page follows", %{
      conn: conn,
      account: account,
      simulator: simulator
    } do
      {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
      {:ok, teammate, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
      set_simulator(simulator.id, state: :paused, sandbox_id: nil, paused_at: DateTime.utc_now(:second))

      # Rendering waits for the page to handle the message before its push is asserted.
      for page <- [view, teammate] do
        send(page.pid, :simulator_pausing)
        render(page)
        assert_push_event(page, "simulator-paused", %{state: "paused"}, @async_timeout)
      end

      expect(Simulators, :resume, fn %{id: id, state: :paused} ->
        set_simulator(id, state: :resuming)
        Phoenix.PubSub.broadcast(Tuist.PubSub, "simulator_activity:#{id}", :simulator_resuming)
        :busy
      end)

      view |> element("#simulator-resume-button") |> render_click()

      for page <- [view, teammate] do
        render(page)
        assert_push_event(page, "simulator-status", %{message: "Restoring the simulator… " <> _}, @async_timeout)
      end
    end

    test "says when the save failed and keeps streaming", %{conn: conn, account: account, simulator: simulator} do
      {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
      render_async(view, 1_000)
      assert_push_event(view, "simulator-view", %{}, @async_timeout)

      expect(Simulators, :pause, fn %{id: id}, _activity ->
        set_simulator(id, state: :pausing)
        {:error, :stale}
      end)

      view |> element("#simulator-pause-button") |> render_click()
      set_simulator(simulator.id, state: :ready)
      send(view.pid, :poll_pause)

      assert render_async(view, 1_000) =~ "could not be paused and is still running"
      assert_push_event(view, "simulator-view", %{}, @async_timeout)
    end

    test "is not offered without the account's pausing flag, nor for an Android emulator", %{
      conn: conn,
      account: account,
      simulator: simulator
    } do
      reject(&Simulators.pause/2)
      set_simulator(simulator.id, platform: :android)
      {:ok, emulator, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
      refute has_element?(emulator, "#simulator-pause-button")
      render_click(emulator, "pause")

      set_simulator(simulator.id, platform: :ios)
      stub(Tuist.FeatureFlags, :simulator_pausing_enabled?, fn _account -> false end)
      {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
      refute has_element?(view, "#simulator-pause-button")
      assert has_element?(view, "#simulator-delete-button")
      render_click(view, "pause")
    end

    defp set_simulator(id, fields), do: Repo.update_all(from(s in Simulator, where: s.id == ^id), set: fields)
  end

  test "a watched simulator paused at its Mac's end says why and moves to another Mac by itself", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)

    {:ok, view, _html} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    render_async(view, 1_000)
    assert_push_event(view, "simulator-view", %{}, @async_timeout)

    # The Mac's day ends: the simulator is saved and the Mac goes, dropping the stream.
    simulator
    |> Ecto.Changeset.change(state: :paused, sandbox_id: nil, paused_at: DateTime.utc_now(:second))
    |> Repo.update!()

    expect(Simulators, :resume, fn %Simulator{id: id, state: :paused} ->
      Repo.update_all(from(s in Simulator, where: s.id == ^id), set: [state: :resuming])
      :busy
    end)

    render_hook(view, "reopen", %{})

    assert_push_event(
      view,
      "simulator-status",
      %{message: "This simulator's Mac reached the end of its day" <> _},
      @async_timeout
    )

    Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id),
      set: [state: :ready, sandbox_id: simulator.sandbox_id, paused_at: nil]
    )

    send(view.pid, :poll_boot)
    render_async(view, 1_000)
    assert_push_event(view, "simulator-view", %{url: "wss://" <> _}, @async_timeout)
  end

  test "says when a paused simulator could not be restored", %{conn: conn, account: account, simulator: simulator} do
    simulator |> Ecto.Changeset.change(state: :paused, sandbox_id: nil) |> Repo.update!()

    expect(Simulators, :resume, fn %Simulator{id: id} ->
      Repo.update_all(from(s in Simulator, where: s.id == ^id), set: [state: :resuming])
      :busy
    end)

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert_push_event(view, "simulator-status", %{message: "Restoring the simulator… " <> _seconds}, @async_timeout)

    # No Mac had room: the restore put it back.
    Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id), set: [state: :paused])
    send(view.pid, :poll_boot)

    assert_push_event(
      view,
      "simulator-failed",
      %{message: "The simulator could not be restored on a Mac right now." <> _},
      @async_timeout
    )
  end

  test "says why a paused simulator can no longer be restored", %{conn: conn, account: account, simulator: simulator} do
    simulator |> Ecto.Changeset.change(state: :paused, sandbox_id: nil) |> Repo.update!()

    expect(Simulators, :resume, fn %Simulator{id: id} ->
      Repo.update_all(from(s in Simulator, where: s.id == ^id), set: [state: :resuming])
      :busy
    end)

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")

    message = "This simulator runs iOS 27.2, which Tuist's Macs no longer have."
    Repo.update_all(from(s in Simulator, where: s.id == ^simulator.id), set: [state: :paused, error_message: message])
    send(view.pid, :poll_boot)

    assert_push_event(view, "simulator-failed", %{message: ^message}, @async_timeout)
  end

  describe "a free account's minutes" do
    setup do
      stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
      stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
      stub(Tuist.Sandboxes.Pricing, :simulators_billing_started?, fn -> true end)
      stub(Tuist.FeatureFlags, :simulator_pausing_enabled?, fn _account -> true end)
      :ok
    end

    test "warn from 80% used that its simulators will be paused", %{conn: conn, account: account, simulator: simulator} do
      stub(Allowance, :minutes_left, fn _account -> 21 end)
      {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
      refute has_element?(view, "#simulator-minutes-warning")

      stub(Allowance, :minutes_left, fn _account -> 13 end)
      send(view.pid, :check_minutes)
      assert has_element?(view, "#simulator-minutes-warning", "used 87% of this month's free minutes")

      stub(Allowance, :minutes_left, fn _account -> nil end)
      send(view.pid, :check_minutes)
      refute has_element?(view, "#simulator-minutes-warning")
    end

    test "running out pauses a watched simulator, which says why", %{conn: conn, account: account, simulator: simulator} do
      stub(Allowance, :minutes_left, fn _account -> 0 end)
      {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
      render_async(view, 1_000)
      assert has_element?(view, "#simulator-minutes-warning", "its running iOS simulators are paused")

      message = "This account has used this month's free minutes, so this simulator is paused."
      set_simulator(simulator.id, state: :pausing, error_code: "allowance_exhausted", error_message: message)
      Phoenix.PubSub.broadcast(Tuist.PubSub, "simulator_activity:#{simulator.id}", :simulator_pausing)
      assert_push_event(view, "simulator-paused", %{state: "pausing"}, @async_timeout)

      set_simulator(simulator.id, state: :paused, sandbox_id: nil, paused_at: DateTime.utc_now(:second))
      send(view.pid, :poll_pause)
      assert_push_event(view, "simulator-paused", %{state: "paused", message: ^message}, @async_timeout)
    end
  end

  test "says when the account's simulator limit keeps a paused simulator paused", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    simulator |> Ecto.Changeset.change(state: :paused, sandbox_id: nil) |> Repo.update!()
    expect(Simulators, :resume, fn %Simulator{} -> {:error, {:simulator_limit, 4}} end)

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")

    assert_push_event(view, "simulator-failed", %{message: "Your account already runs 4 simulators" <> _}, @async_timeout)
    assert %{state: :paused} = Repo.get!(Simulator, simulator.id)
  end

  test "shows why a simulator's boot failed", %{conn: conn, account: account, simulator: simulator} do
    simulator
    |> Ecto.Changeset.change(state: :failed, error_message: "No Mac had room for the simulator.")
    |> Repo.update!()

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert_push_event(view, "simulator-failed", %{message: "No Mac had room for the simulator."}, @async_timeout)
  end

  test "deletes the simulator after confirming and returns to the list", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")

    # In the menu beside Pause, which renders through a portal, out of `element/2`'s reach.
    refute has_element?(view, "#simulator-delete-button")
    assert render(view) =~ "simulator-pause-delete"
    render_click(view, "request_delete")
    assert_push_event(view, "open-modal", %{id: "simulator-confirm-delete"}, @async_timeout)
    # The modal's body renders through a portal, out of `element/2`'s reach.
    render_click(view, "delete")

    assert_redirect(view, "/#{account.name}/simulators", 1_000)
    refute Repo.get(Simulator, simulator.id)
  end

  test "offers Launch preview only while the account shared a runnable preview in the last 30 days", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    AppBuildsFixtures.preview_fixture(
      project: project,
      supported_platforms: [:ios_simulator],
      inserted_at: DateTime.add(DateTime.utc_now(), -31, :day)
    )

    AppBuildsFixtures.preview_fixture(project: project, supported_platforms: [:ios])

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    refute has_element?(view, "#simulator-install-button")

    AppBuildsFixtures.preview_fixture(
      project: project,
      supported_platforms: [:ios_simulator],
      inserted_at: DateTime.add(DateTime.utc_now(), -29, :day)
    )

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert has_element?(view, "#simulator-install-button")
  end

  test "installing a Preview on a simulator paused since the page loaded restores it first", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    preview = AppBuildsFixtures.preview_fixture(project: project, supported_platforms: [:ios_simulator])
    host_id = simulator.sandbox_id

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    render_async(view, 1_000)

    simulator |> Ecto.Changeset.change(state: :paused, sandbox_id: nil) |> Repo.update!()

    # The restore itself is `Simulators.wake/1`'s, tested with it.
    expect(Simulators, :wake, fn %Simulator{id: id} ->
      Repo.update_all(from(s in Simulator, where: s.id == ^id), set: [state: :ready, sandbox_id: host_id])
      {:ok, Repo.get!(Simulator, id)}
    end)

    expect(Simulators, :install, fn %Simulator{state: :ready, sandbox_id: ^host_id}, _source, _opts ->
      {:ok, %{app_id: "dev.tuist.App", launched: true}}
    end)

    render_click(view, "install_preview", %{"id" => preview.id})
    render_async(view, 2_000)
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
    test_pid = self()

    expect(Simulators, :install, fn %Simulator{id: ^simulator_id}, {:preview, ^runnable_id}, opts ->
      assert opts[:launch] == true
      assert %{id: ^user_id} = opts[:subject]
      opts[:on_progress].(45_000_000, 180_000_000)
      # Holds the launch until the test has seen the page while it runs.
      send(test_pid, {:installing, self()})

      receive do
        :downloaded -> opts[:on_progress].(180_000_000, 180_000_000)
      end

      send(test_pid, :downloaded)

      receive do
        :finish -> {:ok, %{app_id: "dev.tuist.Runnable", launched: true}}
      end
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
    assert_push_event(view, "close-modal", %{id: "simulator-install-modal"}, @async_timeout)
    assert_receive {:installing, install_pid}, @async_timeout
    assert view |> element("#simulator-launching") |> render() =~ "Launching Runnable"
    assert has_element?(view, "#simulator-launching", "Downloading 45.0 MB of 180.0 MB")
    assert has_element?(view, "#simulator-launching [data-part='launching-progress'][style='width: 25%']")

    send(install_pid, :downloaded)
    assert_receive :downloaded, @async_timeout
    assert has_element?(view, "#simulator-launching", "Installing it on the simulator…")
    refute has_element?(view, "#simulator-launching [data-determinate]")

    send(install_pid, :finish)
    render_async(view, 1_000)
    refute has_element?(view, "#simulator-launching")
    refute render(view) =~ "The preview was installed and launched."
    assert has_element?(view, "#simulator-activity li", "Installed dev.tuist.Runnable")
    assert has_element?(view, "#simulator-activity li [data-part='activity-source']", "Dashboard")
  end

  test "the preview picker loads the next page when its list scrolls to the end", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    for _ <- 1..21,
        do: AppBuildsFixtures.preview_fixture(project: project, supported_platforms: [:ios_simulator])

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    view |> element("#simulator-install-button") |> render_click()

    rows = fn html -> length(Regex.scan(~r/id="simulator-install-[0-9a-f-]{36}"/, html)) end
    html = render(view)
    assert rows.(html) == 20
    assert html =~ "Loading more previews"

    html = render_hook(view, "more_previews", %{})
    assert rows.(html) == 21
    refute html =~ "Loading more previews"
  end

  test "launches the preview it was opened with once the viewer's simulator boots, over its stream", %{
    conn: conn,
    user: user,
    account: account,
    simulator: simulator
  } do
    stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    preview = AppBuildsFixtures.preview_fixture(project: project, supported_platforms: [:ios_simulator])
    preview_id = preview.id
    simulator_id = simulator.id
    test_pid = self()
    booting = simulator |> Ecto.Changeset.change(state: :creating, created_by_user_id: user.id) |> Repo.update!()

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}?#{[preview: preview.id]}")
    assert_push_event(view, "simulator-status", %{message: "Booting the simulator… " <> _seconds}, @async_timeout)
    refute has_element?(view, "#simulator-launching")

    expect(Simulators, :install, fn %Simulator{id: ^simulator_id, state: :ready}, {:preview, ^preview_id}, opts ->
      assert opts[:launch] == true
      send(test_pid, {:installing, self()})

      receive do
        :finish -> {:ok, %{app_id: "dev.tuist.Runnable", launched: true}}
      end
    end)

    booting |> Ecto.Changeset.change(state: :ready) |> Repo.update!()
    send(view.pid, :poll_boot)
    assert_receive {:installing, install_pid}, @async_timeout
    assert view |> element("#simulator-launching") |> render() =~ "Launching the preview"

    send(install_pid, :finish)
    render_async(view, 1_000)
    assert_push_event(view, "simulator-view", %{url: "wss://" <> _}, @async_timeout)
    refute has_element?(view, "#simulator-launching")
    refute render(view) =~ "The preview was installed and launched."
  end

  test "launches the preview a link names on someone else's simulator only once the viewer confirms", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
    teammate = AccountsFixtures.user_fixture()
    simulator |> Ecto.Changeset.change(created_by_user_id: teammate.id) |> Repo.update!()
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    preview =
      AppBuildsFixtures.preview_fixture(project: project, display_name: "Linked", supported_platforms: [:ios_simulator])

    preview_id = preview.id
    test_pid = self()

    stub(Simulators, :install, fn _simulator, {:preview, id}, _opts ->
      send(test_pid, {:installed, id})
      {:ok, %{app_id: "dev.tuist.Linked", launched: true}}
    end)

    installs = fn -> simulator |> Simulators.activity() |> Enum.filter(&(&1.action == "installed")) end

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}?#{[preview: preview.id]}")
    render_async(view, 5_000)
    refute_received {:installed, _id}
    assert installs.() == []
    assert_push_event(view, "simulator-view", %{url: "wss://" <> _}, @async_timeout)
    assert_push_event(view, "open-modal", %{id: "simulator-confirm-launch"}, @async_timeout)
    assert render(view) =~ "Linked"

    render_click(view, "cancel_launch")
    render_click(view, "confirm_launch")
    render_async(view, 5_000)
    refute_received {:installed, _id}

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}?#{[preview: preview.id]}")
    render_click(view, "confirm_launch")
    render_async(view, 5_000)
    assert_received {:installed, ^preview_id}
    assert [_install] = installs.()
  end

  test "logs who installed a preview from the page", %{conn: conn, user: user, account: account, simulator: simulator} do
    Logger.put_module_level(Sandboxes, :info)
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
    stub(Simulators, :install, fn _simulator, _source, _opts -> {:ok, %{app_id: "dev.tuist.App", launched: true}} end)

    log =
      capture_log([level: :info], fn ->
        {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
        render_click(view, "install_preview", %{"id" => Ecto.UUID.generate()})
        render_async(view, 5_000)
      end)

    assert log =~
             "sandboxes: dashboard simulator install in #{simulator.sandbox_id} of account #{account.id} by user #{user.id}"
  end

  test "streams the simulator and says why when the preview it was opened with does not install", %{
    conn: conn,
    user: user,
    account: account,
    simulator: simulator
  } do
    stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
    simulator |> Ecto.Changeset.change(created_by_user_id: user.id) |> Repo.update!()
    expect(Simulators, :install, fn _simulator, {:preview, "missing"}, _opts -> {:error, :preview_not_found} end)

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}?preview=missing")
    render_async(view, 1_000)
    assert render(view) =~ "No Preview with that ID"
    assert_push_event(view, "simulator-view", %{url: "wss://" <> _}, @async_timeout)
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
    assert_patch(view, ~p"/#{account.name}/simulators/#{simulator.id}?tab=logs", @async_timeout)
    refute has_element?(view, "[data-part='logs-panel'][hidden]")
    # Hidden, not removed, so the hook keeps streaming the device.
    assert has_element?(view, "[data-part='workspace'][hidden] #simulator-card")

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}?tab=logs")
    assert has_element?(view, "#simulator-tab-logs[data-selected]")
  end

  test "the Network tab lists the simulator's requests as they end, opens one, and turns on headers and bodies", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    test_pid = self()
    start = %{"id" => "r1", "method" => "GET", "url" => "https://api.test/feed?page=*", "started_at" => 1_766_400_000_000}

    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      send(test_pid, {:network, opts[:env]})

      stdout =
        case opts[:env] do
          # The first read sees the request start; the next, its end.
          %{"TUIST_NETWORK_OP" => "list", "TUIST_CURSOR" => ""} ->
            JSON.encode!(%{
              paused: false,
              full: false,
              cursor: "1:10",
              reset: true,
              more: false,
              events: [Map.put(start, "t", "s")]
            })

          %{"TUIST_NETWORK_OP" => "list"} ->
            done = Map.merge(start, %{"t" => "e", "status" => 503, "duration_ms" => 120, "mime" => "application/json"})
            JSON.encode!(%{paused: false, full: false, cursor: "1:20", reset: false, more: false, events: [done]})

          %{"TUIST_NETWORK_OP" => "show"} ->
            JSON.encode!(Map.merge(start, %{"t" => "e", "status" => 503, "duration_ms" => 120, "full" => false}))

          %{"TUIST_NETWORK_OP" => "set"} ->
            ~s({"paused": false, "full": true})

          _other ->
            "running\n"
        end

      {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}
    end)

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    refute has_element?(view, "#simulator-network-card")

    view |> element("#simulator-panel-tab-network") |> render_click()
    render_async(view, 1_000)
    assert has_element?(view, "#simulator-network-r1", "/feed?page=*")
    refute has_element?(view, "#simulator-network-r1", "503")

    send(view.pid, :poll_network)
    render_async(view, 1_000)
    assert_received {:network, %{"TUIST_NETWORK_OP" => "list", "TUIST_CURSOR" => "1:10"}}
    assert has_element?(view, "#simulator-network-list > li", "503")
    assert has_element?(view, "[data-part='net-wf-bar'][data-kind='failed']")

    assert view
           |> element("#simulator-network-list")
           |> render()
           |> Floki.parse_fragment!()
           |> Floki.find("li")
           |> length() == 1

    # Focusing the waterfall on a window after the request ended rescales it and leaves the request out.
    render_hook(view, "network_range", %{"from" => 1_766_400_000_500, "to" => 1_766_400_001_500})
    assert has_element?(view, "#simulator-network-range", "500 ms – 1.50 s")
    refute has_element?(view, "#simulator-network-r1")
    view |> element("#simulator-network-range [phx-click='network_range_clear']") |> render_click()
    refute has_element?(view, "#simulator-network-range")
    assert has_element?(view, "#simulator-network-r1")

    view |> element("#simulator-network-filter-form") |> render_change(%{"filter" => "nothing-matches"})
    refute has_element?(view, "#simulator-network-r1")
    view |> element("#simulator-network-filter-form") |> render_change(%{"filter" => "FEED"})

    view |> element("#simulator-network-r1") |> render_click()
    render_async(view, 1_000)
    assert_received {:network, %{"TUIST_NETWORK_OP" => "show", "TUIST_REQUEST" => "r1"}}

    # The toggle's hook pushes its checked state.
    render_hook(view, "network_full", %{"checked" => true})
    assert_received {:network, %{"TUIST_NETWORK_OP" => "set", "TUIST_FULL" => "true", "TUIST_PAUSED" => ""}}
  end

  describe "access to the network capture" do
    setup do
      test_pid = self()

      request = %{
        "id" => "r1",
        "method" => "POST",
        "url" => "https://api.test/login?code=oauth-code",
        "started_at" => 1_766_400_000_000,
        "t" => "e",
        "status" => 200,
        "duration_ms" => 120,
        "full" => true,
        "request_headers" => [["X-Api-Key", "secret-key"]]
      }

      stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)

      stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
        op = opts[:env]["TUIST_NETWORK_OP"]
        if op, do: send(test_pid, {:network, op})

        stdout =
          case op do
            "list" ->
              JSON.encode!(%{paused: false, full: true, cursor: "1:10", reset: false, more: false, events: [request]})

            "show" ->
              JSON.encode!(request)

            "har" ->
              "2048\n"

            nil ->
              "running\n"
          end

        {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}
      end)

      :ok
    end

    test "a viewer neither reads nor exports it", %{conn: conn, account: account, simulator: simulator} do
      {:ok, view, _} = live(log_in_viewer(conn, account), ~p"/#{account.name}/simulators/#{simulator.id}")
      refute has_element?(view, "#simulator-panel-tab-network")

      render_hook(view, "panel_tab", %{"tab" => "network"})
      render_async(view, 1_000)
      refute render(view) =~ "oauth-code"
      refute has_element?(view, "#simulator-network-har")

      render_hook(view, "network_select", %{"id" => "r1"})
      render_async(view, 1_000)
      refute render(view) =~ "secret-key"

      render_hook(view, "network_har", %{})
      render_async(view, 1_000)
      refute_push_event(view, "simulator-network-download", %{})
      refute_received {:network, _}
    end

    test "a member who loses access stops reading it on a page already open", %{
      conn: conn,
      user: user,
      account: account,
      simulator: simulator
    } do
      {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
      view |> element("#simulator-panel-tab-network") |> render_click()
      render_async(view, 1_000)
      assert render(view) =~ "oauth-code"
      assert_received {:network, "list"}

      {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)
      Accounts.remove_user_from_organization(user, organization, enforce_last_admin: false, may_change_admins: true)

      send(view.pid, :poll_network)
      render_async(view, 1_000)
      refute render(view) =~ "oauth-code"
      refute_received {:network, _}
    end

    test "logs who read and exported it", %{conn: conn, user: user, account: account, simulator: simulator} do
      Logger.put_module_level(Sandboxes, :info)

      log =
        capture_log([level: :info], fn ->
          {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
          view |> element("#simulator-panel-tab-network") |> render_click()
          render_async(view, 1_000)
          # The polls that follow the first read add no line.
          send(view.pid, :poll_network)
          render_async(view, 1_000)
          view |> element("#simulator-network-r1") |> render_click()
          assert render_async(view, 1_000) =~ "secret-key"
          render_click(view, "network_back")
          view |> element("#simulator-network-har") |> render_click()
          render_async(view, 1_000)
          assert_push_event(view, "simulator-network-download", %{url: _}, @async_timeout)
        end)

      by = "in #{simulator.sandbox_id} of account #{account.id} by user #{user.id}"

      for action <- ["network requests", "network request", "network har"],
          do: assert(length(String.split(log, "sandboxes: dashboard simulator #{action} #{by}")) == 2)
    end
  end

  test "a viewer's page leaves a paused simulator paused", %{conn: conn, account: account, simulator: simulator} do
    simulator
    |> Ecto.Changeset.change(state: :paused, sandbox_id: nil, paused_at: DateTime.utc_now(:second))
    |> Repo.update!()

    reject(&Simulators.resume/1)

    {:ok, view, _} = live(log_in_viewer(conn, account), ~p"/#{account.name}/simulators/#{simulator.id}")
    assert_push_event(view, "simulator-paused", %{state: "paused"}, @async_timeout)
    render_hook(view, "resume", %{})
    assert_push_event(view, "simulator-paused", %{state: "paused"}, @async_timeout)
  end

  test "logs who restored a paused simulator by opening its page", %{
    conn: conn,
    user: user,
    account: account,
    simulator: simulator
  } do
    Logger.put_module_level(Sandboxes, :info)

    simulator
    |> Ecto.Changeset.change(state: :paused, sandbox_id: nil, paused_at: DateTime.utc_now(:second))
    |> Repo.update!()

    expect(Simulators, :resume, fn %Simulator{id: id} ->
      Repo.update_all(from(s in Simulator, where: s.id == ^id), set: [state: :resuming])
      {:ok, Task.async(fn -> :ok end)}
    end)

    log =
      capture_log([level: :info], fn ->
        {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
        assert_push_event(view, "simulator-status", %{message: "Restoring the simulator… " <> _seconds}, @async_timeout)
      end)

    assert log =~ "sandboxes: simulator #{simulator.id} resumed of account #{account.id} by user #{user.id}"
  end

  defp log_in_viewer(conn, account) do
    viewer = AccountsFixtures.user_fixture()
    {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)
    Accounts.add_user_to_organization(viewer, organization, role: :viewer)
    conn |> recycle() |> assign(:selected_account, account) |> log_in_user(viewer)
  end

  test "the Network tab shows a page of a busy capture's requests and loads the rest", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    # All overlapping, so without a cap each would take a waterfall lane of its own.
    events =
      for i <- 1..150 do
        %{
          "t" => "e",
          "id" => "r#{i}",
          "method" => "GET",
          "url" => "https://api.test/items/#{i}",
          "started_at" => 1_766_400_000_000 + i,
          "duration_ms" => 5_000,
          "status" => 200
        }
      end

    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      stdout =
        case opts[:env] do
          %{"TUIST_NETWORK_OP" => "list"} ->
            JSON.encode!(%{paused: false, full: false, cursor: "1:10", reset: true, more: false, events: events})

          _other ->
            "running\n"
        end

      {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}
    end)

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    view |> element("#simulator-panel-tab-network") |> render_click()
    render_async(view, 1_000)

    assert has_element?(view, "#simulator-network-r150")
    assert has_element?(view, "#simulator-network-r51")
    refute has_element?(view, "#simulator-network-r50")
    assert has_element?(view, "#simulator-network-list[data-has-more]")
    refute has_element?(view, "#simulator-network-limit")

    # Every request keeps a bar, in a waterfall capped at 20 lanes.
    assert view |> render() |> Floki.parse_document!() |> Floki.find("[data-part='net-wf-bar']") |> length() == 150
    assert has_element?(view, "[data-part='net-wf-lanes'][style='height: 84px;']")
    assert has_element?(view, "[data-part='net-wf-bar'][data-request='r1']")

    # A window of 90 ms labels its ticks apart.
    render_hook(view, "network_range", %{"from" => 1_766_400_002_001, "to" => 1_766_400_002_091})
    assert has_element?(view, "#simulator-network-range", "2.000 s – 2.090 s")
    render_hook(view, "network_range_clear", %{})

    render_hook(view, "show_more_requests", %{})
    assert has_element?(view, "#simulator-network-r1")
    refute has_element?(view, "#simulator-network-list[data-has-more]")
  end

  test "the Network tab says when a capture reached the requests it keeps", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    events =
      for i <- 1..1001 do
        %{
          "t" => "s",
          "id" => "r#{i}",
          "method" => "GET",
          "url" => "https://api.test/items/#{i}",
          "started_at" => 1_766_400_000_000 + i * 1000
        }
      end

    stub(Sandboxes, :exec, fn _sandbox, _cmd, opts ->
      stdout =
        case opts[:env] do
          %{"TUIST_NETWORK_OP" => "list"} ->
            JSON.encode!(%{paused: false, full: false, cursor: "1:10", reset: true, more: false, events: events})

          _other ->
            "running\n"
        end

      {:ok, %{exit_code: 0, stdout: stdout, stderr: ""}}
    end)

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    view |> element("#simulator-panel-tab-network") |> render_click()
    render_async(view, 1_000)

    assert has_element?(view, "#simulator-network-limit", "latest 1,000 requests")
  end

  test "shows who created the simulator", %{conn: conn, user: user, account: account, simulator: simulator} do
    simulator |> Ecto.Changeset.change(created_by_user_id: user.id) |> Repo.update!()
    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert has_element?(view, "#simulator-creator", Repo.preload(user, :account).account.name)
  end

  test "the activity timeline shows who did what from where, live, including the viewer's own gestures", %{
    conn: conn,
    user: user,
    account: account,
    simulator: simulator
  } do
    stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    stub(Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)
    handle = Repo.preload(user, :account).account.name

    Simulators.record_activity(simulator, "installed",
      source: :cli,
      user_id: user.id,
      details: %{app_id: "dev.tuist.App"}
    )

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert has_element?(view, "#simulator-activity li", "Installed dev.tuist.App")
    assert has_element?(view, "#simulator-activity li", handle)
    assert has_element?(view, "#simulator-activity li [data-part='activity-source']", "CLI")

    # Opening the live view counts once, however often the hook reopens it.
    render_async(view, 1_000)
    render_hook(view, "reopen", %{})
    render_async(view, 1_000)

    # An agent's action shows up while the page is open.
    Simulators.record_activity(simulator, "tap",
      source: :mcp,
      details: %{label: "Sign in"},
      error_code: "element_not_found"
    )

    assert has_element?(view, "#simulator-activity li[data-failed='true']", "Tapped “Sign in”")

    # The viewer's gestures go to simstream directly; the hook reports their kind.
    render_hook(view, "activity", %{"action" => "button", "button" => "home", "text" => "ignored"})
    render_hook(view, "activity", %{"action" => "delete_everything"})
    assert has_element?(view, "#simulator-activity li", "Pressed home")

    assert [
             {"button", :dashboard, %{"button" => "home"}},
             {"tap", :mcp, %{"label" => "Sign in"}},
             {"viewed", :dashboard, %{}},
             {"installed", :cli, %{"app_id" => "dev.tuist.App"}}
           ] == simulator |> Simulators.activity() |> Enum.map(&{&1.action, &1.source, &1.details})

    # Network capture's switches read as what they changed.
    Simulators.record_activity(simulator, "network", source: :api, details: %{headers_and_bodies: false})
    Simulators.record_activity(simulator, "network", source: :api, details: %{paused: true})
    Simulators.record_activity(simulator, "network_cleared", source: :api)
    assert has_element?(view, "#simulator-activity li", "Turned off headers and bodies")
    assert has_element?(view, "#simulator-activity li", "Paused network capture")
    assert has_element?(view, "#simulator-activity li", "Cleared the network requests")
  end

  test "a viewer, who cannot use the simulator, adds nothing to its timeline", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    viewer = AccountsFixtures.user_fixture()
    {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)
    Accounts.add_user_to_organization(viewer, organization, role: :viewer)
    conn = conn |> recycle() |> assign(:selected_account, account) |> log_in_user(viewer)

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    render_hook(view, "activity", %{"action" => "button", "button" => "home"})
    render_hook(view, "activity", %{"action" => "tap"})
    assert Simulators.activity(simulator) == []
  end

  test "the timeline keeps only the buttons and directions the page has", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    render_hook(view, "activity", %{"action" => "button", "button" => String.duplicate("A", 100_000)})
    render_hook(view, "activity", %{"action" => "rotate", "direction" => "a message for whoever reads this"})
    render_hook(view, "activity", %{"action" => "rotate", "direction" => "left"})
    render_hook(view, "activity", %{"action" => "button", "button" => "lock"})

    assert [%{"button" => "lock"}, %{"direction" => "left"}, %{}, %{}] ==
             simulator |> Simulators.activity() |> Enum.map(& &1.details)
  end

  test "the activity timeline loads older entries past its first page", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    for i <- 1..100, do: Simulators.record_activity(simulator, "tap", source: :api, details: %{label: "Item #{i}"})

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    refute has_element?(view, "#simulator-activity[data-has-more]")
    assert view |> render() |> String.split(~s(data-part="activity-item")) |> length() == 101

    # A live entry at the limit pushes the oldest out of the page, which "Show more" brings back.
    Simulators.record_activity(simulator, "screenshot", source: :mcp)
    assert has_element?(view, "#simulator-activity li", "Took a screenshot")
    refute has_element?(view, "#simulator-activity li", "Tapped “Item 1”")
    assert has_element?(view, "#simulator-activity[data-has-more]")

    render_hook(view, "show_more_activity", %{})
    assert has_element?(view, "#simulator-activity li", "Tapped “Item 1”")
    refute has_element?(view, "#simulator-activity[data-has-more]")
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

    assert_push_event(view, "simulator-view", %{}, @async_timeout)
    assert_push_event(view, "simulator-logs-select", %{app: "dev.tuist.App", follow: true}, @async_timeout)
    assert has_element?(view, "#simulator-logs-app-select [data-value='dev.tuist.App']", "Tuist (dev.tuist.App)")
    assert has_element?(view, "#simulator-logs-app-select [data-value='com.apple.mobilesafari']")
    refute has_element?(view, "#simulator-logs-app-id")

    # Switching to a built-in app pushes a follow event for it.
    render_hook(view, "select_log_app", %{"value" => ["com.apple.mobilesafari"]})
    assert_push_event(view, "simulator-logs-select", %{app: "com.apple.mobilesafari", follow: true}, @async_timeout)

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

    assert_push_event(view, "simulator-view", %{}, @async_timeout)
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

  test "the simulators page starts on the newest runtime and leaves it to the Mac", %{conn: conn, account: account} do
    account_id = account.id

    expect(Simulators, :create, fn %{id: ^account_id}, "iPhone 18 Pro", opts ->
      # None, so a warm simulator on the Mac's newest runtime still fits.
      assert opts[:runtime] == nil

      {:ok,
       Repo.insert!(%Simulator{
         account_id: account_id,
         device_type: "iPhone 18 Pro",
         state: :creating,
         last_active_at: DateTime.utc_now(:second)
       })}
    end)

    {:ok, list, _} = live(conn, ~p"/#{account.name}/simulators")
    refute render(list) =~ ~s(value="latest")
    render_submit(list, "create", %{})
    assert {"/" <> _, _flash} = assert_redirect(list, 1_000)
  end

  test "the simulators page creates an iOS simulator on the chosen runtime", %{conn: conn, account: account} do
    account_id = account.id

    expect(Simulators, :create, fn %{id: ^account_id}, "iPhone Air", opts ->
      assert opts[:platform] == :ios
      assert opts[:runtime] == "iOS 27.2"

      {:ok,
       Repo.insert!(%Simulator{
         account_id: account_id,
         device_type: "iPhone Air",
         state: :creating,
         last_active_at: DateTime.utc_now(:second)
       })}
    end)

    {:ok, list, _} = live(conn, ~p"/#{account.name}/simulators")
    render_hook(list, "select_device", %{"value" => ["iPhone Air"]})
    render_hook(list, "select_runtime", %{"value" => ["iOS 27.2"]})
    render_submit(list, "create", %{})
    assert {"/" <> _, _flash} = assert_redirect(list, 1_000)
  end

  test "the simulators page creates a simulator of the chosen platform and device and opens its page while it boots", %{
    conn: conn,
    user: user,
    account: account
  } do
    user_id = user.id
    account_id = account.id

    expect(Simulators, :create, fn %{id: ^account_id}, "pixel_7", opts ->
      assert opts[:platform] == :android
      # The runtime picked for iOS does not follow the platform to Android.
      assert opts[:runtime] == nil
      assert opts[:wait_ms] == 0
      assert opts[:created_by_user_id] == user_id

      {:ok,
       Repo.insert!(%Simulator{
         account_id: account_id,
         platform: :android,
         device_type: "pixel_7",
         state: :creating,
         last_active_at: DateTime.utc_now(:second)
       })}
    end)

    {:ok, list, _} = live(conn, ~p"/#{account.name}/simulators")
    assert has_element?(list, "#create-simulator-button")
    # The modal's body renders through a portal, out of `element/2`'s reach.
    assert render(list) =~ "iPad Pro 13-inch (M5)"

    render_hook(list, "select_device", %{"value" => ["iPhone Air"]})
    render_hook(list, "select_runtime", %{"value" => ["iOS 27.2"]})
    # A device of the other platform, or one the page does not offer, is ignored.
    render_hook(list, "select_platform", %{"value" => ["android"]})
    render_hook(list, "select_device", %{"value" => ["iPhone Air"]})
    refute render(list) =~ "iPad Pro 13-inch (M5)"

    render_submit(list, "create", %{})
    {path, _flash} = assert_redirect(list, 1_000)

    [created] = Repo.all(from(s in Simulator, where: s.platform == :android))
    assert path == "/#{account.name}/simulators/#{created.id}"

    assert [%{action: "created", source: :dashboard, user_id: ^user_id}] = Simulators.activity(created)
  end

  test "the Artifacts tab plays and downloads kept recordings and screenshots, and outlives the simulator", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    artifact = fn kind, simulator_id, account_id ->
      Repo.insert!(%SimulatorArtifact{
        id: Ecto.UUID.generate(),
        account_id: account_id,
        simulator_id: simulator_id,
        platform: :ios,
        device_type: "iPhone 18 Pro",
        kind: kind,
        content_type: if(kind == :recording, do: "video/mp4", else: "image/jpeg"),
        size_bytes: 2_000_000,
        width: if(kind == :screenshot, do: 1206),
        height: if(kind == :screenshot, do: 2622),
        inserted_at: DateTime.utc_now(:second)
      })
    end

    recording = artifact.(:recording, simulator.id, account.id)
    screenshot = artifact.(:screenshot, simulator.id, account.id)
    # Another account's artifact under the same id never shows.
    foreign = artifact.(:screenshot, simulator.id, AccountsFixtures.account_fixture().id)

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}?tab=artifacts")
    assert has_element?(view, "#simulator-artifact-#{recording.id} video[controls]")
    assert has_element?(view, "#simulator-artifact-#{screenshot.id} img")
    assert has_element?(view, "#simulator-artifact-#{screenshot.id}", "1206×2622")
    refute has_element?(view, "#simulator-artifact-#{foreign.id}")

    html = render(view)

    [download] =
      html
      |> Floki.parse_document!()
      |> Floki.find("#simulator-artifact-#{recording.id} a[href*='attachment']")
      |> Floki.attribute("href")

    assert download =~ SimulatorArtifacts.key(recording)

    # The simulator is gone: its page keeps the artifacts and drops the device.
    Repo.delete!(simulator)
    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}")
    assert has_element?(view, "#simulator-deleted-badge")
    assert has_element?(view, "#simulator-artifact-#{recording.id}")
    refute has_element?(view, "#simulator-device")
    refute has_element?(view, "#simulator-tab-live")

    Repo.delete_all(SimulatorArtifact)
    assert_raise NotFoundError, fn -> live(conn, ~p"/#{account.name}/simulators/#{simulator.id}") end
  end

  test "the Artifacts tab shows the newest 24 and loads the rest on request", %{
    conn: conn,
    account: account,
    simulator: simulator
  } do
    # Captured in the same second, so the next page must continue by id too.
    at = DateTime.utc_now(:second)

    ids =
      for _ <- 1..26 do
        Repo.insert!(%SimulatorArtifact{
          id: Ecto.UUID.generate(),
          account_id: account.id,
          simulator_id: simulator.id,
          platform: :ios,
          device_type: "iPhone 18 Pro",
          kind: :screenshot,
          content_type: "image/jpeg",
          size_bytes: 1_000,
          inserted_at: at
        }).id
      end

    {:ok, view, _} = live(conn, ~p"/#{account.name}/simulators/#{simulator.id}?tab=artifacts")

    shown = fn ->
      view |> render() |> Floki.parse_document!() |> Floki.find("[id^='simulator-artifact-'][data-part='artifact']")
    end

    assert length(shown.()) == 24
    assert has_element?(view, "#simulator-artifacts-card", "Artifacts · 26")
    assert has_element?(view, "#simulator-artifacts-load-more", "Load more")

    view |> element("#simulator-artifacts-load-more") |> render_click()

    rendered =
      shown.() |> Enum.flat_map(&Floki.attribute(&1, "id")) |> Enum.map(&String.trim_leading(&1, "simulator-artifact-"))

    assert Enum.sort(rendered) == Enum.sort(ids)
    refute has_element?(view, "#simulator-artifacts-load-more")
  end
end
