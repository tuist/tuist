defmodule TuistWeb.AuthorizationTest do
  use Gettext, backend: TuistWeb.Gettext
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import Phoenix.LiveViewTest

  alias Phoenix.LiveView.Socket
  alias Tuist.Accounts
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AppBuildsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Authentication
  alias TuistWeb.Authorization
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Errors.UnauthorizedError

  setup %{conn: conn} do
    %{user: AccountsFixtures.user_fixture(preload: [:account]), conn: conn}
  end

  describe "authorization plug with options [:current_user, :read, :ops]" do
    test "raises an error when the user is not authenticated", %{conn: conn} do
      # Given/When/Then
      assert_raise UnauthorizedError,
                   gettext("You need to be authenticated to access this page."),
                   fn ->
                     Authorization.call(conn, Authorization.init([:current_user, :read, :ops]))
                   end
    end

    test "returns the same connection when the authenticated user is authorized", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = conn |> Authentication.put_current_user(user) |> assign(:current_user_session, workspace_session(user))
      expect(Tuist.Authorization, :authorize, fn :ops_read, ^user, :ops -> :ok end)

      # When
      got = Authorization.call(conn, Authorization.init([:current_user, :read, :ops]))

      # Then
      assert got == conn
    end

    test "raises an unauthorized error when the user is not authorized", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      expect(Tuist.Authorization, :authorize, fn :ops_read, ^user, :ops ->
        {:error, :forbidden}
      end)

      # When/Then
      assert_raise UnauthorizedError,
                   gettext("Only operations roles can access this page."),
                   fn ->
                     Authorization.call(conn, Authorization.init([:current_user, :read, :ops]))
                   end
    end
  end

  describe "authorization plug with options [:current_user, :read, :preview]" do
    test "raises an error when the user is not authenticated", %{conn: conn} do
      # Given
      preview = AppBuildsFixtures.preview_fixture()
      conn = assign(conn, :current_preview, preview)

      # When/Then
      assert_raise UnauthorizedError,
                   gettext("You need to be authenticated to access this page."),
                   fn ->
                     Authorization.call(
                       conn,
                       Authorization.init([:current_user, :read, :preview])
                     )
                   end
    end

    test "returns the same connection when the authenticated user is authorized", %{
      conn: conn,
      user: user
    } do
      # Given
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      preview = AppBuildsFixtures.preview_fixture(project: project)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> assign(:current_preview, preview)

      # When
      got = Authorization.call(conn, Authorization.init([:current_user, :read, :preview]))

      # Then
      assert got == conn
    end

    test "raises an unauthorized error when the user is not authorized", %{
      conn: conn,
      user: user
    } do
      # Given
      preview = AppBuildsFixtures.preview_fixture()

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> assign(:current_preview, preview)

      # When/Then
      assert_raise NotFoundError,
                   gettext("The page you are looking for doesn't exist or has been moved."),
                   fn ->
                     Authorization.call(
                       conn,
                       Authorization.init([:current_user, :read, :preview])
                     )
                   end
    end
  end

  describe "on_mount with options [:current_user, :read, :ops]" do
    test "raises an error if the socket doesn't have an authenticated user" do
      # Given
      socket = %Socket{assigns: %{}}

      # When/Then
      assert_raise UnauthorizedError,
                   gettext("You need to be authenticated to access this page."),
                   fn ->
                     Authorization.on_mount([:current_user, :read, :ops], %{}, %{}, socket)
                   end
    end

    test "continues the socket connection if the user is authorized to read the ops page",
         %{user: user} do
      # Given
      socket = %Socket{
        assigns: %{} |> Authentication.put_current_user(user) |> Map.put(:current_user_session, workspace_session(user))
      }

      expect(Tuist.Authorization, :authorize, fn :ops_read, ^user, :ops -> :ok end)

      # When/Then
      assert Authorization.on_mount([:current_user, :read, :ops], %{}, %{}, socket) ==
               {:cont, socket}
    end

    test "raises an error if the socket has an authenticated user and they don't have access to ops",
         %{user: user} do
      # Given
      socket = %Socket{assigns: Authentication.put_current_user(%{}, user)}

      expect(Tuist.Authorization, :authorize, fn :ops_read, ^user, :ops ->
        {:error, :forbidden}
      end)

      # When/Then
      assert_raise UnauthorizedError,
                   gettext("Only operations roles can access this page."),
                   fn ->
                     Authorization.on_mount([:current_user, :read, :ops], %{}, %{}, socket)
                   end
    end
  end

  describe "/ops on Tuist-hosted" do
    # An operator account: an operator-domain address and the Google identity
    # an earlier Workspace sign-in left on it. What differs between the tests
    # is how the session presenting it was signed in.
    setup %{conn: conn} do
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(TuistWeb.RateLimit.Auth, :hit, fn _ -> {:allow, 1000} end)

      operator =
        AccountsFixtures.user_fixture(email: "ops-#{System.unique_integer([:positive])}@tuist.dev", preload: [:account])

      AccountsFixtures.oauth2_identity_fixture(user: operator, provider: :google, provider_organization_id: "tuist.dev")
      assert Accounts.tuist_operator?(operator)

      %{conn: conn, operator: operator}
    end

    test "a password sign-in of an operator account cannot open /ops", %{conn: conn, operator: operator} do
      conn =
        post(conn, ~p"/users/log_in", %{
          "user" => %{"email" => operator.email, "password" => AccountsFixtures.valid_user_password()}
        })

      assert get_session(conn, :auth_method) == :password

      assert_raise UnauthorizedError,
                   gettext("Sign in with your Tuist Google Workspace account to access this page."),
                   fn -> conn |> recycle() |> get(~p"/ops/db?section=query") end
    end

    test "passkey and outside-Workspace Google sessions cannot open /ops", %{conn: conn, operator: operator} do
      for auth <- [
            %{auth_method: :passkey},
            %{auth_method: :github},
            %{auth_method: :google, provider_organization_id: "gmail.com"},
            %{auth_method: :google, provider_organization_id: nil}
          ] do
        assert_raise UnauthorizedError,
                     gettext("Sign in with your Tuist Google Workspace account to access this page."),
                     fn -> conn |> log_in_user(operator, auth) |> get(~p"/ops/db") end
      end
    end

    test "a Workspace Google sign-in opens /ops and runs a query", %{conn: conn, operator: operator} do
      conn = log_in_operator(conn, operator)

      {:ok, view, _html} = live(conn, ~p"/ops/db?section=query")
      html = view |> element("form[phx-submit=run_query]") |> render_submit(%{"query" => "select 42 as answer"})

      assert html =~ "answer"
      assert html =~ "42"
    end

    test "/ops/db runs queries as the read-only login, never the application pool", %{
      conn: conn,
      operator: operator
    } do
      conn = log_in_operator(conn, operator)
      {:ok, view, _html} = live(conn, ~p"/ops/db?section=query")
      submit = fn -> view |> element("form[phx-submit=run_query]") |> render_submit(%{"query" => "select 42"}) end

      stub(Tuist.Environment, :atlas_db_readonly_role, fn -> "tuist_ops_ro_missing" end)
      stub(Tuist.Environment, :atlas_db_readonly_password, fn -> nil end)
      assert submit.() =~ "read-only database login is not configured"

      stub(Tuist.Environment, :atlas_db_readonly_password, fn -> "wrong" end)
      assert submit.() =~ "read-only database login failed"
    end

    test "a LiveView join checks the session, not only the HTTP pipeline", %{operator: operator} do
      password_session =
        operator |> Accounts.generate_user_session_token(%{auth_method: :password}) |> Accounts.get_user_session()

      google_session =
        operator
        |> Accounts.generate_user_session_token(%{auth_method: :google, provider_organization_id: "tuist.dev"})
        |> Accounts.get_user_session()

      socket = fn session ->
        %Socket{assigns: %{__changed__: %{}, current_user: operator, current_user_session: session}}
      end

      assert_raise UnauthorizedError, fn ->
        Authorization.on_mount([:current_user, :read, :ops], %{}, %{}, socket.(password_session))
      end

      assert {:cont, _} = Authorization.on_mount([:current_user, :read, :ops], %{}, %{}, socket.(google_session))
    end
  end

  describe "require_user_can_read_project/2" do
    test "raises NotFoundError if a user can't read the given project using a conn", %{user: user} do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn =
        build_conn()
        |> get(~p"/#{account.name}/#{project.name}")
        |> assign(:current_user, user)

      # When / Then
      assert_raise NotFoundError, fn ->
        Authorization.require_user_can_read_project(conn, [])
      end
    end

    test "returns conn if a user can read the given project using a conn", %{user: user} do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn =
        build_conn()
        |> get(~p"/#{account.name}/#{project.name}")
        |> assign(:current_user, user)

      # When
      got = Authorization.require_user_can_read_project(conn, [])

      # Then
      assert conn == got
    end

    test "raises NotFoundError if a user can't read the given project", %{user: user} do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When / Then
      assert_raise NotFoundError, fn ->
        Authorization.require_user_can_read_project(%{
          user: user,
          account_handle: account.name,
          project_handle: project.name
        })
      end
    end

    test "returns conn if a user can read the given project", %{user: user} do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When / Then
      Authorization.require_user_can_read_project(%{
        user: user,
        account_handle: account.name,
        project_handle: project.name
      })
    end

    test "returns the project if a user can read the given project struct", %{user: user} do
      # Given
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      # When
      got =
        Authorization.require_user_can_read_project(%{
          user: user,
          project: project
        })

      # Then
      assert got == project
    end

    test "raises NotFoundError if a user can't read the given project struct", %{user: user} do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When / Then
      assert_raise NotFoundError, fn ->
        Authorization.require_user_can_read_project(%{
          user: user,
          project: project
        })
      end
    end
  end

  defp workspace_session(user) do
    user
    |> Accounts.generate_user_session_token(%{auth_method: :google, provider_organization_id: "tuist.dev"})
    |> Accounts.get_user_session()
  end
end
