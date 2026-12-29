defmodule TuistWeb.GeminiIntegrationLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Phoenix.LiveViewTest
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Gemini.Client

  setup %{conn: conn} do
    user = user_fixture()
    stub(Tuist.FeatureFlags, :sandboxes_enabled?, fn _ -> true end)
    %{conn: log_in_user(conn, user), account: user.account}
  end

  test "creates and connects a Gemini environment with a one-time API key and disconnects it", %{
    conn: conn,
    account: account
  } do
    {:ok, view, _html} = live(conn, "/#{account.name}/settings/integrations")
    component = with_target(view, "#gemini-integration")

    view |> element("#gemini-integration button", "Connect") |> render_click()
    assert_push_event(view, "open-modal", %{id: "connect-gemini-modal"})

    expect(Client, :create_environment, fn "AIza_one_time_ui" ->
      {:ok, %{environment_id: "2d08f6d4-ui-gem", environment_key: "ek_ui_secret"}}
    end)

    render_submit(component, "connect", %{
      "gemini_api_key" => "AIza_one_time_ui",
      "name" => "Gemini macOS",
      "shape" => "darwin-8-16384"
    })

    assert_push_event(view, "close-modal", %{id: "connect-gemini-modal"})
    html = render(view)
    assert html =~ "2d08f6d4-ui-gem"
    assert html =~ "Gemini macOS"
    refute html =~ "AIza_one_time_ui"
    refute html =~ "ek_ui_secret"

    [env] = Sandboxes.list_agent_environments(account)
    assert env.kind == :gemini_managed_agents
    assert env.anthropic_environment_id == "2d08f6d4-ui-gem"
    assert env.platform == :darwin

    view |> element("#gemini-env-disconnect-#{env.id}") |> render_click()
    assert Sandboxes.list_agent_environments(account) == []
    refute render(view) =~ "2d08f6d4-ui-gem"
  end

  test "connects an existing Gemini environment with environment_id and environment_key", %{
    conn: conn,
    account: account
  } do
    {:ok, view, _html} = live(conn, "/#{account.name}/settings/integrations")
    component = with_target(view, "#gemini-integration")

    view |> element("#gemini-integration button", "Connect") |> render_click()
    render_click(component, "mode", %{"mode" => "existing"})

    render_submit(component, "connect", %{
      "environment_id" => "existing-gem-1",
      "environment_key" => "ek_existing_secret",
      "name" => "Existing Gemini",
      "shape" => "linux-2-4096"
    })

    assert_push_event(view, "close-modal", %{id: "connect-gemini-modal"})
    html = render(view)
    assert html =~ "existing-gem-1"
    refute html =~ "ek_existing_secret"
  end

  test "rejects connect when sandboxes are disabled for the account", %{conn: conn, account: account} do
    Process.flag(:trap_exit, true)
    stub(Tuist.FeatureFlags, :sandboxes_enabled?, fn _ -> false end)
    reject(Client, :create_environment, 1)

    {:ok, view, _html} = live(conn, "/#{account.name}/settings/integrations")
    component = with_target(view, "#gemini-integration")

    assert {{%TuistWeb.Errors.UnauthorizedError{}, _}, _} =
             catch_exit(
               render_submit(component, "connect", %{
                 "gemini_api_key" => "AIzaSyBlocked",
                 "shape" => "linux-2-4096"
               })
             )

    assert Sandboxes.list_agent_environments(account) == []
  end

  test "preserves modal mode across parent LiveView re-renders", %{conn: conn, account: account} do
    {:ok, view, _html} = live(conn, "/#{account.name}/settings/integrations")
    component = with_target(view, "#gemini-integration")

    view |> element("#gemini-integration button", "Connect") |> render_click()
    render_click(component, "mode", %{"mode" => "existing"})
    assert render(view) =~ "Environment key"

    # Simulate parent LiveView finishing an async assign and re-rendering the child.
    send(view.pid, {:update_noop})
    assert render(view) =~ "Environment key"
  end
end
