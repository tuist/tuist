defmodule TuistWeb.AuthenticationTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase

  import Ecto.Query
  import Phoenix.LiveViewTest
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Phoenix.LiveView
  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserToken
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AppBuildsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Authentication
  alias TuistWeb.Errors.NotFoundError

  @remember_me_cookie "_tuist_web_user_remember_me"

  setup %{conn: conn} do
    conn =
      conn
      |> Map.replace!(:secret_key_base, TuistWeb.Endpoint.config(:secret_key_base))
      |> init_test_session(%{})

    %{
      user: user_fixture(preload: [:account]),
      project: ProjectsFixtures.project_fixture(),
      conn: conn
    }
  end

  describe "authenticated_subject_account/1" do
    test "when the authenticated subject is a user", %{user: user, conn: conn} do
      # Given
      conn = assign(conn, :current_user, user)

      # Then
      assert Authentication.authenticated_subject_account(conn) == user.account
    end

    test "when the authenticated subject is a project", %{project: project, conn: conn} do
      # Given
      conn = assign(conn, :current_project, project)

      # Then
      assert Authentication.authenticated_subject_account(conn) == project.account
    end

    test "when the authenticated subject is an authenticated account", %{
      project: project,
      conn: conn
    } do
      # Given
      current_subject = %AuthenticatedAccount{
        account: project.account,
        scopes: ["scope-1", "scope-2"]
      }

      conn = assign(conn, :current_subject, current_subject)

      # Then
      assert Authentication.authenticated_subject_account(conn) == current_subject.account
    end
  end

  describe "attributed_user/1" do
    test "when the authenticated subject is a user", %{user: user, conn: conn} do
      # Given
      conn = assign(conn, :current_user, user)

      # Then
      assert Authentication.attributed_user(conn) == user
    end

    test "when the authenticated subject is an account token that carries its issuer", %{
      user: user,
      project: project,
      conn: conn
    } do
      # Given
      conn =
        assign(conn, :current_subject, %AuthenticatedAccount{
          account: project.account,
          scopes: ["project:runs:write"],
          issued_by: user
        })

      # Then
      assert Authentication.attributed_user(conn) == user
    end

    test "when the authenticated subject is a long-lived token minted for CI", %{
      user: user,
      project: project,
      conn: conn
    } do
      # The account that created the token is recorded, but nobody authorized the
      # request it is now signing, so the run must not be attributed to them.
      conn =
        assign(conn, :current_subject, %AuthenticatedAccount{
          account: project.account,
          scopes: ["ci"],
          all_projects: true,
          token_id: Ecto.UUID.generate(),
          created_by_account_id: user.account.id
        })

      # Then
      assert Authentication.attributed_user(conn) == nil
    end

    test "when the authenticated subject is a CI token obtained through OIDC", %{
      project: project,
      conn: conn
    } do
      # Given
      conn =
        assign(conn, :current_subject, %AuthenticatedAccount{
          account: project.account,
          scopes: ["ci"],
          project_ids: [project.id]
        })

      # Then
      assert Authentication.attributed_user(conn) == nil
    end

    test "when the authenticated subject is a project", %{project: project, conn: conn} do
      # Given
      conn = assign(conn, :current_project, project)

      # Then
      assert Authentication.attributed_user(conn) == nil
    end

    test "when there is no authenticated subject", %{conn: conn} do
      assert Authentication.attributed_user(conn) == nil
    end
  end

  describe "log_in_user/3" do
    test "stores the user token in the session", %{conn: conn, user: user} do
      conn = Authentication.log_in_user(conn, user)
      assert token = get_session(conn, :user_token)
      assert get_session(conn, :live_socket_id) == "users_sessions:#{Base.url_encode64(token)}"
      assert redirected_to(conn) == ~p"/#{user.account.name}/projects"
      assert Accounts.get_user_by_session_token(token)
    end

    test "clears everything previously stored in the session", %{conn: conn, user: user} do
      conn = conn |> put_session(:to_be_removed, "value") |> Authentication.log_in_user(user)
      refute get_session(conn, :to_be_removed)
    end

    test "redirects to the configured path", %{conn: conn, user: user} do
      path = "/hello?next=https://authn-example.com/a#section"
      conn = conn |> put_session(:user_return_to, path) |> Authentication.log_in_user(user)
      assert redirected_to(conn) == path
    end

    test "unsafe stored return destinations fall back without interrupting sign-in", %{conn: conn, user: user} do
      for path <- [
            "https://authn-evil.example",
            "//authn-evil.example",
            "/\\authn-evil.example",
            "/\t/authn-evil.example",
            "/%09/authn-evil.example",
            "/\n/authn-evil.example",
            %{"path" => "/hello"}
          ] do
        completed = conn |> put_session(:user_return_to, path) |> Authentication.log_in_user(user)
        assert redirected_to(completed) == ~p"/#{user.account.name}/projects"
        assert Accounts.get_user_by_session_token(get_session(completed, :user_token)).id == user.id
        refute get_session(completed, :user_return_to)
      end
    end

    test "stores auth_method as :password by default", %{conn: conn, user: user} do
      conn = Authentication.log_in_user(conn, user)
      assert get_session(conn, :auth_method) == :password
    end

    test "stores auth_method when provided", %{conn: conn, user: user} do
      conn = Authentication.log_in_user(conn, user, %{auth_method: :google})
      assert get_session(conn, :auth_method) == :google
    end

    test "writes a cookie if remember_me is configured", %{conn: conn, user: user} do
      conn =
        conn |> fetch_cookies() |> Authentication.log_in_user(user, %{"remember_me" => "true"})

      assert get_session(conn, :user_token) == conn.cookies[@remember_me_cookie]

      assert %{value: signed_token, max_age: max_age} = conn.resp_cookies[@remember_me_cookie]
      assert signed_token != get_session(conn, :user_token)
      assert max_age == 2_592_000
    end

    test "flags the remember-me cookie Secure even when the origin is reached over plain HTTP", %{
      conn: conn,
      user: user
    } do
      # Production terminates TLS at Cloudflare, so the origin sees :http and
      # Plug only adds Secure for :https. test.exs mirrors production's
      # `session_cookie_secure`, so the flag must come from that setting.
      assert conn.scheme == :http

      conn =
        conn |> fetch_cookies() |> Authentication.log_in_user(user, %{"remember_me" => "true"})

      assert %{secure: true} = conn.resp_cookies[@remember_me_cookie]
    end

    test "keeps this browser's recent MFA verification when the same user signs in again", %{conn: conn, user: user} do
      now = DateTime.utc_now(:second)

      Repo.insert!(%UserMFA{
        user_id: user.id,
        secret: NimbleTOTP.secret(),
        enrollment_session_hash: :crypto.hash(:sha256, "enrollment"),
        enrollment_expires_at: now,
        confirmed_at: DateTime.add(now, -600)
      })

      verified_session = fn user, seconds_ago ->
        Accounts.generate_user_session_token(user, %{
          auth_method: :passkey,
          mfa_verified_at: DateTime.add(now, -seconds_ago)
        })
      end

      sso_params = %{"remember_me" => "true", auth_method: :google}

      # Such as an organization's SSO sending a passkey session through its provider.
      passkey_token = verified_session.(user, 295)
      stepped_up = conn |> put_session(:user_token, passkey_token) |> Authentication.log_in_user(user, sso_params)

      assert redirected_to(stepped_up) == ~p"/#{user.account.name}/projects"
      new_session = Accounts.get_user_session(get_session(stepped_up, :user_token))
      assert new_session.token != passkey_token
      assert new_session.user_id == user.id
      assert new_session.auth_provider == "google"
      assert new_session.mfa_verified_at == DateTime.add(now, -295)

      for token <- [
            nil,
            Accounts.generate_user_session_token(user),
            verified_session.(user, 305),
            verified_session.(user_fixture(), 0)
          ] do
        challenged = conn |> put_session(:user_token, token) |> Authentication.log_in_user(user, sso_params)
        assert redirected_to(challenged) == ~p"/users/mfa"
        refute get_session(challenged, :user_token)
      end
    end
  end

  describe "logout_user/1" do
    test "erases session and cookies", %{conn: conn, user: user} do
      user_token = Accounts.generate_user_session_token(user)

      conn =
        conn
        |> put_session(:user_token, user_token)
        |> put_req_cookie(@remember_me_cookie, user_token)
        |> fetch_cookies()
        |> Authentication.log_out_user()

      refute get_session(conn, :user_token)
      refute conn.cookies[@remember_me_cookie]
      # Cleared with the attributes it was written with, including Secure over :http.
      assert %{max_age: 0, same_site: "Lax", secure: true} = conn.resp_cookies[@remember_me_cookie]
      assert redirected_to(conn) == ~p"/"
      refute Accounts.get_user_by_session_token(user_token)
    end

    test "broadcasts to the given live_socket_id", %{conn: conn, user: user} do
      token = Accounts.generate_user_session_token(user)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      TuistWeb.Endpoint.subscribe(live_socket_id)

      conn
      |> put_session(:user_token, token)
      |> put_session(:live_socket_id, live_socket_id)
      |> Authentication.log_out_user()

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^live_socket_id}
    end

    test "works even if user is already logged out", %{conn: conn} do
      conn = conn |> fetch_cookies() |> Authentication.log_out_user()
      refute get_session(conn, :user_token)
      assert %{max_age: 0} = conn.resp_cookies[@remember_me_cookie]
      assert redirected_to(conn) == ~p"/"
    end
  end

  describe "fetch_current_user/2" do
    test "authenticates user from session", %{conn: conn, user: user} do
      user_token = Accounts.generate_user_session_token(user)
      conn = conn |> put_session(:user_token, user_token) |> Authentication.fetch_current_user([])
      assert conn.assigns.current_user.id == user.id
    end

    test "authenticates user from cookies", %{conn: conn, user: user} do
      logged_in_conn =
        conn |> fetch_cookies() |> Authentication.log_in_user(user, %{"remember_me" => "true"})

      user_token = logged_in_conn.cookies[@remember_me_cookie]
      %{value: signed_token} = logged_in_conn.resp_cookies[@remember_me_cookie]

      conn =
        conn
        |> put_req_cookie(@remember_me_cookie, signed_token)
        |> Authentication.fetch_current_user([])

      assert conn.assigns.current_user.id == user.id
      assert get_session(conn, :user_token) == user_token

      assert get_session(conn, :live_socket_id) ==
               "users_sessions:#{Base.url_encode64(user_token)}"
    end

    test "does not authenticate if data is missing", %{conn: conn, user: user} do
      _ = Accounts.generate_user_session_token(user)
      conn = Authentication.fetch_current_user(conn, [])
      refute get_session(conn, :user_token)
      refute conn.assigns.current_user
    end
  end

  describe "on_mount :mount_current_user" do
    test "assigns current_user based on a valid user_token", %{conn: conn, user: user} do
      user_token = Accounts.generate_user_session_token(user)
      session = conn |> put_session(:user_token, user_token) |> get_session()

      {:cont, updated_socket} =
        Authentication.on_mount(:mount_current_user, %{}, session, %LiveView.Socket{})

      assert updated_socket.assigns.current_user.id == user.id
    end

    test "assigns nil to current_user assign if there isn't a valid user_token", %{conn: conn} do
      user_token = "invalid_token"
      session = conn |> put_session(:user_token, user_token) |> get_session()

      {:cont, updated_socket} =
        Authentication.on_mount(:mount_current_user, %{}, session, %LiveView.Socket{})

      assert updated_socket.assigns.current_user == nil
    end

    test "assigns nil to current_user assign if there isn't a user_token", %{conn: conn} do
      session = get_session(conn)

      {:cont, updated_socket} =
        Authentication.on_mount(:mount_current_user, %{}, session, %LiveView.Socket{})

      assert updated_socket.assigns.current_user == nil
    end
  end

  describe "on_mount :ensure_authenticated" do
    test "authenticates current_user based on a valid user_token", %{conn: conn, user: user} do
      user_token = Accounts.generate_user_session_token(user)
      session = conn |> put_session(:user_token, user_token) |> get_session()

      {:cont, updated_socket} =
        Authentication.on_mount(:ensure_authenticated, %{}, session, %LiveView.Socket{})

      assert updated_socket.assigns.current_user.id == user.id
    end

    test "redirects to login page if there isn't a valid user_token", %{conn: conn} do
      user_token = "invalid_token"
      session = conn |> put_session(:user_token, user_token) |> get_session()

      socket = %LiveView.Socket{
        endpoint: TuistWeb.Endpoint,
        assigns: %{__changed__: %{}, flash: %{}}
      }

      {:halt, updated_socket} =
        Authentication.on_mount(:ensure_authenticated, %{}, session, socket)

      assert updated_socket.assigns.current_user == nil
    end

    test "redirects to login page if there isn't a user_token", %{conn: conn} do
      session = get_session(conn)

      socket = %LiveView.Socket{
        endpoint: TuistWeb.Endpoint,
        assigns: %{__changed__: %{}, flash: %{}}
      }

      {:halt, updated_socket} =
        Authentication.on_mount(:ensure_authenticated, %{}, session, socket)

      assert updated_socket.assigns.current_user == nil
    end
  end

  describe "on_mount :redirect_if_user_is_authenticated" do
    test "redirects if there is an authenticated  user ", %{conn: conn, user: user} do
      user_token = Accounts.generate_user_session_token(user)
      session = conn |> put_session(:user_token, user_token) |> get_session()

      assert {:halt, _updated_socket} =
               Authentication.on_mount(
                 :redirect_if_user_is_authenticated,
                 %{},
                 session,
                 %LiveView.Socket{}
               )
    end

    test "doesn't redirect if there is no authenticated user", %{conn: conn} do
      session = get_session(conn)

      assert {:cont, _updated_socket} =
               Authentication.on_mount(
                 :redirect_if_user_is_authenticated,
                 %{},
                 session,
                 %LiveView.Socket{}
               )
    end
  end

  describe "redirect_if_user_is_authenticated/2" do
    test "redirects if user is authenticated", %{conn: conn, user: user} do
      conn =
        conn
        |> fetch_query_params()
        |> assign(:current_user, user)
        |> Authentication.redirect_if_user_is_authenticated([])

      assert conn.halted
      assert redirected_to(conn) == ~p"/#{user.account.name}/projects"
    end

    test "does not redirect if user is not authenticated", %{conn: conn} do
      conn = Authentication.redirect_if_user_is_authenticated(conn, [])
      refute conn.halted
      refute conn.status
    end
  end

  describe "require_authenticated_user/2" do
    test "redirects if user is not authenticated", %{conn: conn} do
      conn = conn |> fetch_flash() |> Authentication.require_authenticated_user([])
      assert conn.halted

      assert redirected_to(conn) == ~p"/users/log_in?#{%{return_to: "/"}}"
    end

    test "stores the path to redirect to on GET", %{conn: conn} do
      halted_conn =
        %{conn | path_info: ["foo"], query_string: ""}
        |> fetch_flash()
        |> Authentication.require_authenticated_user([])

      assert halted_conn.halted
      assert get_session(halted_conn, :user_return_to) == "/foo"

      halted_conn =
        %{conn | path_info: ["foo"], query_string: "bar=baz"}
        |> fetch_flash()
        |> Authentication.require_authenticated_user([])

      assert halted_conn.halted
      assert get_session(halted_conn, :user_return_to) == "/foo?bar=baz"

      halted_conn =
        %{conn | path_info: ["foo"], query_string: "bar", method: "POST"}
        |> fetch_flash()
        |> Authentication.require_authenticated_user([])

      assert halted_conn.halted
      refute get_session(halted_conn, :user_return_to)
    end

    test "does not store a path too long for the session cookie", %{conn: conn} do
      halted_conn =
        %{conn | path_info: ["foo"], query_string: String.duplicate("a", 5000)}
        |> put_session(:user_return_to, "/stale")
        |> fetch_flash()
        |> Authentication.require_authenticated_user([])

      assert redirected_to(halted_conn) == ~p"/users/log_in"
      refute get_session(halted_conn, :user_return_to)
    end

    test "does not redirect if user is authenticated", %{conn: conn, user: user} do
      conn = conn |> assign(:current_user, user) |> Authentication.require_authenticated_user([])
      refute conn.halted
      refute conn.status
    end
  end

  describe "require_authenticated_user_for_private_projects/2" do
    test "does not redirect if a user is authenticated", %{conn: conn, user: user} do
      # Given
      project = Repo.preload(ProjectsFixtures.project_fixture(), :account)

      conn = %{
        conn
        | path_params: %{
            "account_handle" => project.account.name,
            "project_handle" => project.name
          }
      }

      # When
      conn =
        conn
        |> assign(:current_user, user)
        |> Authentication.require_authenticated_user_for_private_projects([])

      # Then
      refute conn.halted
      refute conn.status
    end

    test "does not redirect if a user is anonymous and a project is public", %{conn: conn} do
      # Given
      project =
        [visibility: :public]
        |> ProjectsFixtures.project_fixture()
        |> Repo.preload(:account)

      conn = %{
        conn
        | path_params: %{
            "account_handle" => project.account.name,
            "project_handle" => project.name
          }
      }

      # When
      conn = Authentication.require_authenticated_user_for_private_projects(conn, [])

      # Then
      refute conn.halted
      refute conn.status
    end

    test "redirects if a user is anonymous and a project is private", %{conn: conn} do
      # Given
      project =
        [visibility: :private]
        |> ProjectsFixtures.project_fixture()
        |> Repo.preload(:account)

      conn = %{
        conn
        | path_params: %{
            "account_handle" => project.account.name,
            "project_handle" => project.name
          }
      }

      # When
      conn = Authentication.require_authenticated_user_for_private_projects(conn, [])

      # Then
      assert conn.halted
      assert conn.status
    end
  end

  describe "require_authenticated_user_for_private_accounts/2" do
    test "does not redirect if a user is authenticated", %{conn: conn, user: user} do
      # Given
      %{account: account} = AccountsFixtures.organization_fixture(preload: [:account])
      conn = %{conn | path_params: %{"account_handle" => account.name}}

      # When
      conn =
        conn
        |> assign(:current_user, user)
        |> Authentication.require_authenticated_user_for_private_accounts([])

      # Then
      refute conn.halted
      refute conn.status
    end

    test "does not redirect if a user is anonymous and an account is public", %{conn: conn} do
      # Given
      %{account: account} = AccountsFixtures.organization_fixture(preload: [:account])
      {:ok, _account} = Accounts.update_account_visibility(account, :public)
      conn = %{conn | path_params: %{"account_handle" => account.name}}

      # When
      conn = Authentication.require_authenticated_user_for_private_accounts(conn, [])

      # Then
      refute conn.halted
      refute conn.status
    end

    test "redirects if a user is anonymous and an account is private", %{conn: conn} do
      # Given
      %{account: account} = AccountsFixtures.organization_fixture(preload: [:account])
      conn = %{conn | path_params: %{"account_handle" => account.name}}

      # When
      conn =
        conn
        |> Phoenix.ConnTest.init_test_session(%{})
        |> fetch_flash()
        |> Authentication.require_authenticated_user_for_private_accounts([])

      # Then
      assert conn.halted
      assert redirected_to(conn) == ~p"/users/log_in?#{%{return_to: "/"}}"
    end

    test "raises a 404 if the account doesn't exist, signed in or not", %{conn: conn} do
      # Given
      conn = %{conn | path_params: %{"account_handle" => "does-not-exist"}}

      # When/Then
      assert_raise NotFoundError, fn ->
        conn
        |> Phoenix.ConnTest.init_test_session(%{})
        |> fetch_flash()
        |> Authentication.require_authenticated_user_for_private_accounts([])
      end
    end

    test "raises a 404 if the account handle is a wildcard matching many accounts", %{conn: conn} do
      # Given
      AccountsFixtures.organization_fixture()
      AccountsFixtures.organization_fixture()
      conn = %{conn | path_params: %{"account_handle" => "%"}}

      # When/Then
      assert_raise NotFoundError, fn ->
        conn
        |> Phoenix.ConnTest.init_test_session(%{})
        |> fetch_flash()
        |> Authentication.require_authenticated_user_for_private_accounts([])
      end
    end
  end

  describe "require_authenticated_user_for_previews/2" do
    test "does not redirect if a user is authenticated", %{conn: conn, user: user} do
      # Given
      project = Repo.preload(ProjectsFixtures.project_fixture(), :account)

      preview = AppBuildsFixtures.app_build_fixture(project: project)

      conn = %{
        conn
        | path_params: %{
            "account_handle" => project.account.name,
            "project_handle" => project.name,
            "id" => preview.id
          }
      }

      # When
      conn =
        conn
        |> assign(:current_user, user)
        |> Authentication.require_authenticated_user_for_previews([])

      # Then
      refute conn.halted
      refute conn.status
    end

    test "does not redirect if a user is anonymous and a project is public", %{conn: conn} do
      # Given
      project =
        [visibility: :public]
        |> ProjectsFixtures.project_fixture()
        |> Repo.preload(:account)

      preview = AppBuildsFixtures.preview_fixture(project: project)

      conn = %{
        conn
        | path_params: %{
            "account_handle" => project.account.name,
            "project_handle" => project.name,
            "id" => preview.id
          }
      }

      # When
      conn = Authentication.require_authenticated_user_for_previews(conn, [])

      # Then
      refute conn.halted
      refute conn.status
    end

    test "redirects if a user is anonymous, a project is private, and preview type is :app_bundle",
         %{conn: conn} do
      # Given
      project =
        [visibility: :private]
        |> ProjectsFixtures.project_fixture()
        |> Repo.preload(:account)

      preview =
        AppBuildsFixtures.app_build_fixture(
          project: project,
          type: :app_bundle
        )

      conn = %{
        conn
        | path_params: %{
            "account_handle" => project.account.name,
            "project_handle" => project.name,
            "id" => preview.id
          }
      }

      # When
      conn = Authentication.require_authenticated_user_for_previews(conn, [])

      # Then
      assert conn.halted
      assert conn.status
    end

    test "does not redirect if a user is anonymous, a project is private, and preview type is :ipa",
         %{conn: conn} do
      # Given
      project =
        [visibility: :private]
        |> ProjectsFixtures.project_fixture()
        |> Repo.preload(:account)

      preview = AppBuildsFixtures.preview_fixture(project: project, visibility: :public)

      conn = %{
        conn
        | path_params: %{
            "account_handle" => project.account.name,
            "project_handle" => project.name,
            "id" => preview.id
          }
      }

      # When
      conn = Authentication.require_authenticated_user_for_previews(conn, [])

      # Then
      refute conn.halted
      refute conn.status
    end

    test "redirects if a user is anonymous and the public preview belongs to another project than the URL's",
         %{conn: conn} do
      # Given
      project = [visibility: :private] |> ProjectsFixtures.project_fixture() |> Repo.preload(:account)
      other_project = ProjectsFixtures.project_fixture(visibility: :private)
      preview = AppBuildsFixtures.preview_fixture(project: other_project, visibility: :public)

      conn = %{
        conn
        | path_params: %{
            "account_handle" => project.account.name,
            "project_handle" => project.name,
            "id" => preview.id
          }
      }

      # When
      conn = Authentication.require_authenticated_user_for_previews(conn, [])

      # Then
      assert conn.halted
      assert conn.status
    end
  end

  describe "require_sso_authentication/2 with a two-factor requirement" do
    setup %{user: user} do
      organization = AccountsFixtures.organization_fixture(creator: user, preload: [:account])
      earlier = DateTime.add(Tuist.Time.utc_now(), -1, :day)
      {:ok, organization} = Accounts.update_organization_mfa_requirement(organization, earlier)
      %{organization: organization}
    end

    defp account_request(conn, organization, user, session) do
      %{
        conn
        | params: %{"account_handle" => organization.account.name},
          path_info: [organization.account.name, "runners"],
          query_string: ""
      }
      |> Phoenix.ConnTest.init_test_session(%{})
      |> fetch_flash()
      |> assign(:current_user, user)
      |> assign(:current_user_session, session)
      |> Authentication.require_sso_authentication([])
    end

    test "sends a member whose session passed no second factor to set one up", %{
      conn: conn,
      user: user,
      organization: organization
    } do
      session = user |> Accounts.generate_user_session_token() |> Accounts.get_user_session()

      conn = account_request(conn, organization, user, session)

      assert conn.halted
      assert redirected_to(conn) == ~p"/users/settings/mfa"
      assert get_session(conn, :user_return_to) == "/#{organization.account.name}/runners"
    end

    test "lets a member through whose session passed a second factor", %{
      conn: conn,
      user: user,
      organization: organization
    } do
      session =
        user
        |> Accounts.generate_user_session_token(%{
          auth_method: :passkey,
          mfa_verified_at: DateTime.truncate(Tuist.Time.utc_now(), :second)
        })
        |> Accounts.get_user_session()

      refute account_request(conn, organization, user, session).halted
    end

    test "does not hold non-members to the requirement", %{conn: conn, organization: organization} do
      outsider = AccountsFixtures.user_fixture(preload: [:account])
      session = outsider |> Accounts.generate_user_session_token() |> Accounts.get_user_session()

      refute account_request(conn, organization, outsider, session).halted
    end
  end

  describe "require_sso_authentication/2" do
    test "does not redirect an anonymous visitor when the account is public and enforces SSO", %{conn: conn, user: user} do
      # Given
      organization =
        AccountsFixtures.organization_fixture(
          creator: user,
          sso_provider: :google,
          sso_organization_id: "authn-example.com",
          preload: [:account]
        )

      Accounts.update_organization(organization, %{sso_enforced: true})
      {:ok, _account} = Accounts.update_account_visibility(organization.account, :public)

      # When
      conn =
        Authentication.require_sso_authentication(
          %{
            conn
            | params: %{"account_handle" => organization.account.name},
              path_info: [organization.account.name, "runners"],
              query_string: ""
          },
          []
        )

      # Then
      refute conn.halted
      refute conn.status
    end

    test "still redirects a signed-in user when the account is public and enforces SSO", %{conn: conn, user: user} do
      # Given — signed-in users can see member-level data on a public account,
      # so the organization's enforcement still applies to them.
      organization =
        AccountsFixtures.organization_fixture(
          creator: user,
          sso_provider: :google,
          sso_organization_id: "authn-example.com",
          preload: [:account]
        )

      Accounts.update_organization(organization, %{sso_enforced: true})
      {:ok, _account} = Accounts.update_account_visibility(organization.account, :public)

      # When
      conn =
        %{
          conn
          | params: %{"account_handle" => organization.account.name},
            path_info: [organization.account.name, "runners"],
            query_string: ""
        }
        |> assign(:current_user, user)
        |> Authentication.require_sso_authentication([])

      # Then
      assert conn.halted
      assert redirected_to(conn) == ~p"/users/auth/google?#{%{return_to: "/#{organization.account.name}/runners"}}"
    end

    test "redirects an anonymous visitor when the account is private and enforces SSO", %{conn: conn, user: user} do
      # Given
      organization =
        AccountsFixtures.organization_fixture(
          creator: user,
          sso_provider: :google,
          sso_organization_id: "authn-example.com",
          preload: [:account]
        )

      Accounts.update_organization(organization, %{sso_enforced: true})

      # When
      conn =
        Authentication.require_sso_authentication(
          %{
            conn
            | params: %{"account_handle" => organization.account.name},
              path_info: [organization.account.name, "runners"],
              query_string: ""
          },
          []
        )

      # Then
      assert conn.halted
      assert redirected_to(conn) == ~p"/users/auth/google?#{%{return_to: "/#{organization.account.name}/runners"}}"
    end

    test "redirects to Google SSO when org has Google SSO enforced and session auth provider does not match",
         %{conn: conn, user: user} do
      organization =
        AccountsFixtures.organization_fixture(
          creator: user,
          sso_provider: :google,
          sso_organization_id: "authn-example.com",
          preload: [:account]
        )

      Accounts.update_organization(organization, %{sso_enforced: true})

      conn =
        %{
          conn
          | params: %{"account_handle" => organization.account.name},
            path_info: [organization.account.name, "settings"],
            query_string: ""
        }
        |> assign(:current_user, user)
        |> Authentication.require_sso_authentication([])

      assert conn.halted
      assert redirected_to(conn) == ~p"/users/auth/google?#{%{return_to: "/#{organization.account.name}/settings"}}"
      assert get_session(conn, :user_return_to) == "/#{organization.account.name}/settings"
    end

    test "redirects to Okta SSO when org has Okta SSO enforced and session auth provider does not match",
         %{conn: conn, user: user} do
      organization =
        AccountsFixtures.organization_fixture(
          creator: user,
          sso_provider: :okta,
          sso_organization_id: "authn-company.okta.com",
          existing_sso_configuration: true,
          oauth2_client_id: "client_id",
          oauth2_client_secret: "client_secret",
          preload: [:account]
        )

      organization = organization |> Ecto.Changeset.change(sso_enforced: true) |> Repo.update!()

      conn =
        %{
          conn
          | params: %{"account_handle" => organization.account.name},
            path_info: [organization.account.name, "projects"],
            query_string: ""
        }
        |> assign(:current_user, user)
        |> Authentication.require_sso_authentication([])

      assert conn.halted

      assert redirected_to(conn) ==
               "/users/auth/okta?organization_id=#{organization.id}&" <>
                 URI.encode_query(%{return_to: "/#{organization.account.name}/projects"})
    end

    test "does not redirect when the current session proves the configured Workspace",
         %{conn: conn, user: user} do
      organization =
        AccountsFixtures.organization_fixture(
          creator: user,
          sso_provider: :google,
          sso_organization_id: "authn-example.com",
          preload: [:account]
        )

      Accounts.update_organization(organization, %{sso_enforced: true})

      token =
        Accounts.generate_user_session_token(user, %{auth_method: :google, provider_organization_id: "authn-example.com"})

      conn =
        conn
        |> assign(:current_user_session, Accounts.get_user_session(token))
        |> Map.put(:params, %{"account_handle" => organization.account.name})
        |> assign(:current_user, user)
        |> Authentication.require_sso_authentication([])

      refute conn.halted
    end

    test "does not redirect when org has SSO but enforcement is disabled",
         %{conn: conn, user: user} do
      organization =
        AccountsFixtures.organization_fixture(
          creator: user,
          sso_provider: :google,
          sso_organization_id: "authn-example.com",
          preload: [:account]
        )

      conn =
        %{conn | params: %{"account_handle" => organization.account.name}}
        |> assign(:current_user, user)
        |> Authentication.require_sso_authentication([])

      refute conn.halted
    end

    test "does not redirect when no account_handle param is present",
         %{conn: conn} do
      conn = Authentication.require_sso_authentication(conn, [])
      refute conn.halted
    end
  end

  describe "organization SSO on connected navigation" do
    test "the correct Workspace proof does not grant membership to a nonmember", %{conn: conn} do
      organization = organization_fixture(sso_provider: :google, sso_organization_id: "authn-customer.example")
      {:ok, _} = Accounts.update_organization(organization, %{sso_enforced: true})
      outsider = user_fixture()
      refute Accounts.belongs_to_organization?(outsider, organization)

      token =
        Accounts.generate_user_session_token(outsider, %{
          auth_method: :google,
          provider_organization_id: "authn-customer.example"
        })

      conn = put_session(conn, :user_token, token)
      assert_error_sent 404, fn -> get(conn, ~p"/#{organization.account.name}/projects") end
    end

    test "an authorized account-bound support grant retains its HTTP and connected exception", %{conn: conn} do
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      organization = organization_fixture(sso_provider: :google, sso_organization_id: "authn-customer.example")
      {:ok, _} = Accounts.update_organization(organization, %{sso_enforced: true})
      operator = user_fixture(email: "operator-proof@tuist.dev")
      oauth2_identity_fixture(user: operator, provider: :google, provider_organization_id: "tuist.dev")
      refute Accounts.belongs_to_organization?(operator, organization)

      grant = %{
        tier: :read,
        account_id: organization.account.id,
        account_handle: organization.account.name,
        sub: operator.email,
        jti: "local-support-proof",
        exp: System.system_time(:second) + 600
      }

      conn = conn |> log_in_operator(operator) |> put_session(:operator_grants, %{organization.account.name => grant})
      protected_path = ~p"/#{organization.account.name}/projects"
      assert conn |> get(protected_path) |> html_response(200)
      assert {:ok, _, _} = live(conn, protected_path)
    end

    for scope <- [:public_account, :account, :project] do
      @tag :sso_boundary
      test "enforces the HTTP SSO requirement in the #{scope} live session", %{conn: conn, user: user} do
        organization =
          organization_fixture(creator: user, sso_provider: :google, sso_organization_id: "authn-example.com")

        {:ok, _} = Accounts.update_organization(organization, %{sso_enforced: true})
        personal_project = ProjectsFixtures.project_fixture(account: user.account)
        organization_project = ProjectsFixtures.project_fixture(account: organization.account)

        {allowed_path, protected_path} =
          case unquote(scope) do
            :public_account ->
              {~p"/#{user.account.name}/projects", ~p"/#{organization.account.name}/projects"}

            :account ->
              {~p"/#{user.account.name}/settings", ~p"/#{organization.account.name}/settings"}

            :project ->
              {~p"/#{user.account.name}/#{personal_project.name}/settings",
               ~p"/#{organization.account.name}/#{organization_project.name}/settings"}
          end

        conn = log_in_user(conn, user)
        assert conn |> get(protected_path) |> redirected_to() == ~p"/users/auth/google?#{%{return_to: protected_path}}"

        {:ok, view, _} = live(conn, allowed_path)

        fallback = ~p"/#{organization.account.name}/projects"
        assert {:error, {:redirect, %{to: ^fallback}}} = live_redirect(view, to: protected_path)
        challenged = get(conn, fallback)
        assert redirected_to(challenged) == ~p"/users/auth/google?#{%{return_to: fallback}}"
        assert get_session(challenged, :user_return_to) == fallback

        sso_conn =
          put_session(
            conn,
            :user_token,
            Accounts.generate_user_session_token(user, %{
              auth_method: :google,
              provider_organization_id: "authn-example.com"
            })
          )

        assert {:ok, _, _} = live(sso_conn, protected_path)
      end
    end

    @tag :sso_boundary
    test "preview pages require SSO from members only, so shared public previews stay open to outsiders", %{
      conn: conn,
      user: user
    } do
      organization = organization_fixture(creator: user, sso_provider: :google, sso_organization_id: "authn-example.com")
      {:ok, _} = Accounts.update_organization(organization, %{sso_enforced: true})
      private_project = ProjectsFixtures.project_fixture(account: organization.account, visibility: :private)
      public_project = ProjectsFixtures.project_fixture(account: organization.account, visibility: :public)
      private_preview = AppBuildsFixtures.preview_fixture(project: private_project)
      public_preview = AppBuildsFixtures.preview_fixture(project: public_project, visibility: :public)
      private_path = ~p"/#{organization.account.name}/#{private_project.name}/previews/#{private_preview.id}"
      public_path = ~p"/#{organization.account.name}/#{public_project.name}/previews/#{public_preview.id}"

      member = log_in_user(conn, user)
      assert member |> get(private_path) |> redirected_to() == ~p"/users/auth/google?#{%{return_to: private_path}}"
      assert member |> get(public_path) |> redirected_to() == ~p"/users/auth/google?#{%{return_to: public_path}}"

      sso_member =
        put_session(
          conn,
          :user_token,
          Accounts.generate_user_session_token(user, %{
            auth_method: :google,
            provider_organization_id: "authn-example.com"
          })
        )

      assert {:ok, _, _} = live(sso_member, private_path)

      outsider = log_in_user(build_conn(), user_fixture())
      assert outsider |> get(public_path) |> html_response(200)
      assert {:ok, _, _} = live(outsider, public_path)
      assert {:ok, _, _} = live(build_conn(), public_path)
    end

    for surface <- [:preview, :account, :project, :authenticated_account, :gradle_task] do
      test "a #{surface} join records its current URL before SSO instead of returning to an older preview", %{
        conn: conn,
        user: user
      } do
        organization =
          organization_fixture(creator: user, sso_provider: :google, sso_organization_id: "authn-example.com")

        {:ok, _} = Accounts.update_organization(organization, %{sso_enforced: true})

        oauth2_identity_fixture(
          user: user,
          provider: :google,
          id_in_provider: "preview-member",
          provider_organization_id: "authn-example.com"
        )

        project = ProjectsFixtures.project_fixture(account: organization.account)
        [older, current] = for _ <- 1..2, do: AppBuildsFixtures.preview_fixture(project: project)
        older_path = ~p"/#{organization.account.name}/#{project.name}/previews/#{older.id}"
        query = %{source: "shared + link", filter: %{branch: "feature/a"}}

        current_path =
          case unquote(surface) do
            :preview -> ~p"/#{organization.account.name}/#{project.name}/previews/#{current.id}?#{query}"
            :account -> ~p"/#{organization.account.name}/projects?#{query}"
            :project -> ~p"/#{organization.account.name}/#{project.name}/settings?#{query}"
            :authenticated_account -> ~p"/#{organization.account.name}/settings?#{query}"
            :gradle_task -> ~p"/#{organization.account.name}/#{project.name}/builds/tasks/#{":app:compile"}?#{query}"
          end

        token =
          Accounts.generate_user_session_token(user, %{
            auth_method: :google,
            provider_organization_id: "authn-example.com"
          })

        rendered =
          conn
          |> put_session(:user_token, token)
          |> put_session(:user_return_to, older_path)
          |> put_session(:oauth_return_to, older_path)
          |> get(current_path)

        assert html_response(rendered, 200)

        # An existing tab can reconnect after SSO enforcement changes or after
        # legacy sessions lose their provider proof. Its cookie still has the
        # return URL from an abandoned sign-in, not necessarily this preview.
        Repo.update_all(from(t in UserToken, where: t.user_id == ^user.id),
          set: [auth_provider: nil, auth_provider_organization_id: nil]
        )

        joined = put_connect_params(rendered, %{"tuist_return_to" => current_path})
        assert {:error, {:redirect, %{to: ^current_path}}} = live(joined)
        challenged = rendered |> recycle() |> get(current_path)
        assert redirected_to(challenged) == ~p"/users/auth/google?#{%{return_to: current_path}}"

        completed =
          build_conn()
          |> Map.replace!(:secret_key_base, TuistWeb.Endpoint.config(:secret_key_base))
          |> init_test_session(get_session(challenged))
          |> assign(:ueberauth_auth, %Ueberauth.Auth{
            provider: :google,
            uid: "preview-member",
            info: %Ueberauth.Auth.Info{email: user.email},
            extra: %{raw_info: %{user: %{"hd" => "authn-example.com"}}}
          })
          |> TuistWeb.AuthController.callback(%{})

        assert redirected_to(completed) == current_path
        returned = init_test_session(build_conn(), get_session(completed))
        assert {:ok, _, _} = live(returned, current_path)
      end
    end

    @tag :sso_boundary
    test "a connected join rechecks proof after its initial HTTP render", %{conn: conn, user: user} do
      organization = organization_fixture(creator: user, sso_provider: :google, sso_organization_id: "authn-example.com")
      {:ok, _} = Accounts.update_organization(organization, %{sso_enforced: true})

      token =
        Accounts.generate_user_session_token(user, %{auth_method: :google, provider_organization_id: "authn-example.com"})

      protected_path = ~p"/#{organization.account.name}/projects"
      rendered = conn |> put_session(:user_token, token) |> get(protected_path)
      assert html_response(rendered, 200)
      Repo.update_all(UserToken, set: [auth_provider: nil, auth_provider_organization_id: nil])
      assert {:error, {:redirect, %{to: ^protected_path}}} = live(rendered)
      challenged = rendered |> recycle() |> get(protected_path)
      assert redirected_to(challenged) == ~p"/users/auth/google?#{%{return_to: protected_path}}"
      assert get_session(challenged, :user_return_to) == protected_path
    end

    test "missing, unsafe and wrong-scope mount hints cannot bypass SSO or retain a stale preview", %{
      conn: conn,
      user: user
    } do
      organization = organization_fixture(creator: user, sso_provider: :google, sso_organization_id: "authn-example.com")
      {:ok, _} = Accounts.update_organization(organization, %{sso_enforced: true})
      project = ProjectsFixtures.project_fixture(account: organization.account)
      other_project = ProjectsFixtures.project_fixture(account: organization.account)

      token =
        Accounts.generate_user_session_token(user, %{auth_method: :google, provider_organization_id: "authn-example.com"})

      path = ~p"/#{organization.account.name}/#{project.name}/settings"
      fallback = ~p"/#{organization.account.name}/projects"

      rendered = conn |> put_session(:user_token, token) |> put_session(:user_return_to, "/stale-preview") |> get(path)
      assert html_response(rendered, 200)
      Repo.update_all(from(t in UserToken, where: t.user_id == ^user.id), set: [auth_provider: nil])

      for hint <- [
            nil,
            "https://authn-evil.example",
            "//authn-evil.example",
            "/\\authn-evil.example",
            "/users/log_in",
            ~p"/#{organization.account.name}/#{other_project.name}/settings",
            "/%"
          ] do
        joined = put_connect_params(rendered, %{"tuist_return_to" => hint})
        assert {:error, {:redirect, %{to: ^fallback}}} = live(joined)
      end

      challenged = rendered |> recycle() |> get(fallback)
      assert redirected_to(challenged) == ~p"/users/auth/google?#{%{return_to: fallback}}"
      assert get_session(challenged, :user_return_to) == fallback
    end

    test "revocation before an authenticated mount reloads through HTTP and records its return path", %{
      conn: conn,
      user: user
    } do
      path = ~p"/#{user.account.name}/settings?#{%{source: "shared"}}"
      rendered = conn |> log_in_user(user) |> get(path)
      assert html_response(rendered, 200)
      Accounts.delete_user_session_token(get_session(rendered, :user_token))
      joined = put_connect_params(rendered, %{"tuist_return_to" => path})
      assert {:error, {:redirect, %{to: ^path}}} = live(joined)

      challenged = rendered |> recycle() |> get(path)
      assert redirected_to(challenged) == ~p"/users/log_in?#{%{return_to: path}}"
      assert get_session(challenged, :user_return_to) == path
    end

    @tag :sso_boundary
    test "a provider cookie and historical identity do not upgrade a legacy session", %{conn: conn, user: user} do
      organization = organization_fixture(creator: user, sso_provider: :google, sso_organization_id: "authn-example.com")
      {:ok, _} = Accounts.update_organization(organization, %{sso_enforced: true})
      oauth2_identity_fixture(user: user, provider_organization_id: "authn-example.com")

      conn = conn |> log_in_user(user) |> put_session(:auth_method, :google)
      Repo.update_all(UserToken, set: [auth_provider: nil, auth_provider_organization_id: nil, last_active_at: nil])
      protected_path = ~p"/#{organization.account.name}/projects"
      assert conn |> get(protected_path) |> redirected_to() == ~p"/users/auth/google?#{%{return_to: protected_path}}"

      {:ok, view, _} = live(conn, ~p"/#{user.account.name}/projects")
      assert {:error, {:redirect, %{to: ^protected_path}}} = live_redirect(view, to: protected_path)
      assert conn |> get(protected_path) |> redirected_to() == ~p"/users/auth/google?#{%{return_to: protected_path}}"
    end

    @tag :sso_boundary
    test "checks changed SSO configuration before an already-open socket mutates a project", %{conn: conn, user: user} do
      organization = organization_fixture(creator: user, sso_provider: :google, sso_organization_id: "authn-example.com")
      {:ok, _} = Accounts.update_organization(organization, %{sso_enforced: true})
      project = ProjectsFixtures.project_fixture(account: organization.account)

      conn =
        put_session(
          conn,
          :user_token,
          Accounts.generate_user_session_token(user, %{
            auth_method: :google,
            provider_organization_id: "authn-example.com"
          })
        )

      path = ~p"/#{organization.account.name}/#{project.name}/settings"
      {:ok, view, _} = live(conn, path)
      {:ok, _} = Accounts.update_organization(organization, %{sso_organization_id: "new.authn-example.com"})

      render_hook(view, "rename_project", %{"project" => %{"name" => "must-not-change"}})
      assert_redirect(view, path)
      assert conn |> get(path) |> redirected_to() == ~p"/users/auth/google?#{%{return_to: path}}"
      assert Tuist.Projects.get_project_by_id(project.id).name == project.name
    end
  end

  describe "browser session expiry" do
    @tag :browser_session
    test "a remember-me cookie retains proof but cannot revive an idle or absolutely expired session", %{
      conn: conn,
      user: user
    } do
      organization = organization_fixture(creator: user, sso_provider: :google, sso_organization_id: "authn-example.com")
      {:ok, _} = Accounts.update_organization(organization, %{sso_enforced: true})

      logged_in =
        conn
        |> fetch_cookies()
        |> Authentication.log_in_user(user, %{
          "remember_me" => "true",
          :auth_method => :google,
          :provider_organization_id => "authn-example.com"
        })

      %{value: cookie} = logged_in.resp_cookies[@remember_me_cookie]
      remembered = put_req_cookie(conn, @remember_me_cookie, cookie)
      assert remembered |> get(~p"/#{organization.account.name}/projects") |> html_response(200)

      now = DateTime.truncate(Tuist.Time.utc_now(), :second)
      Repo.update_all(UserToken, set: [last_active_at: DateTime.add(now, -604_800)])
      expired = Authentication.fetch_current_user(remembered, [])
      refute expired.assigns.current_user
      refute get_session(expired, :user_token)
      # An ordinary request must not delete a newer login's browser cookie.
      refute expired.resp_cookies[@remember_me_cookie]

      Repo.update_all(UserToken,
        set: [inserted_at: now |> DateTime.add(-2_592_000) |> DateTime.to_naive(), last_active_at: now]
      )

      refute Authentication.fetch_current_user(remembered, []).assigns.current_user
    end

    @tag :browser_session
    test "an expired connected session cannot submit a project mutation", %{conn: conn, user: user} do
      project = ProjectsFixtures.project_fixture(account: user.account)
      conn = log_in_user(conn, user)
      path = ~p"/#{user.account.name}/#{project.name}/settings"
      {:ok, view, _} = live(conn, path)
      now = DateTime.truncate(Tuist.Time.utc_now(), :second)
      Repo.update_all(UserToken, set: [last_active_at: DateTime.add(now, -604_800)])

      render_hook(view, "rename_project", %{"project" => %{"name" => "must-not-change"}})
      # The socket reloads its page; HTTP then sends the expired session to login.
      assert_redirect(view, path)
      assert conn |> get(path) |> redirected_to() == ~p"/users/log_in?#{%{return_to: path}}"
      assert Tuist.Projects.get_project_by_id(project.id).name == project.name
    end

    @tag :browser_session
    test "an expired session on an open public page falls back to the anonymous page, not login", %{
      conn: conn,
      user: user
    } do
      project = ProjectsFixtures.project_fixture(account: user.account, visibility: :public)
      conn = log_in_user(conn, user)
      path = ~p"/#{user.account.name}/#{project.name}"
      {:ok, view, _} = live(conn, path)
      now = DateTime.truncate(Tuist.Time.utc_now(), :second)
      Repo.update_all(UserToken, set: [last_active_at: DateTime.add(now, -604_800)])

      send(view.pid, :check_browser_session)
      # The check runs asynchronously in the LiveView process and reads the
      # session from the database, which can exceed the default 100ms in CI.
      assert_redirect(view, path, 5_000)
      reloaded = get(conn, path)
      assert html_response(reloaded, 200)
      refute reloaded.assigns.current_user
    end
  end

  describe "mixed-version browser sessions" do
    @tag :session_compatibility
    test "legacy credentials remain readable without issuing authority until an authentication action", %{user: user} do
      path = ~p"/#{user.account.name}/settings"
      legacy_login = cookie_session(%{user_token: Accounts.generate_user_session_token(user)})
      restored = [legacy_login] |> browser_request() |> get(path)
      assert html_response(restored, 200)
      assert restored.assigns.current_user.id == user.id
      refute restored.resp_cookies["_tuist_key_auth"]

      logged_out = [legacy_login] |> browser_request() |> delete(~p"/users/log_out")
      assert logged_out.resp_cookies["_tuist_key_auth"]

      # A late legacy response must not replace the logout's signed-out marker.
      late_legacy = cookie_session(%{user_token: Accounts.generate_user_session_token(user)})
      signed_out = [legacy_login, logged_out, late_legacy] |> browser_request() |> get(path)
      refute signed_out.assigns.current_user
    end

    @tag :session_compatibility
    test "legacy account switching and MFA token rotation survive a compatible reader", %{user: user} do
      other = user_fixture(preload: [:account])
      old_token = Accounts.generate_user_session_token(user)
      legacy_login = cookie_session(%{user_token: old_token})
      Accounts.delete_user_session_token(old_token)

      rotated_token =
        Accounts.generate_user_session_token(other, %{
          auth_method: :password,
          mfa_verified_at: DateTime.truncate(Tuist.Time.utc_now(), :second)
        })

      legacy_rotation =
        legacy_login
        |> login_request()
        |> put_session(:user_token, rotated_token)
        |> send_resp(200, "")

      restored = [legacy_login, legacy_rotation] |> browser_request() |> get(~p"/dashboard")
      assert restored.assigns.current_user.id == other.id
      assert restored.assigns.current_user_session.token == rotated_token
    end

    @tag :session_compatibility
    test "account switching and logout update established authority", %{user: user} do
      isolated = nil |> login_request() |> Authentication.log_in_user(user)
      assert isolated.resp_cookies["_tuist_key_auth"]

      other = user_fixture(preload: [:account])
      replacement = isolated |> login_request() |> Authentication.log_in_user(other)
      assert replacement.resp_cookies["_tuist_key_auth"]

      selected = [isolated, replacement] |> browser_request() |> get(~p"/dashboard")
      assert selected.assigns.current_user.id == other.id

      signed_out = [isolated, replacement] |> browser_request() |> delete(~p"/users/log_out")
      assert signed_out.resp_cookies["_tuist_key_auth"]
      restored = [isolated, replacement, signed_out] |> browser_request() |> get(~p"/dashboard")
      refute restored.assigns.current_user
    end
  end

  describe "browser credential boundary" do
    @tag :credential_boundary
    test "the authentication cookie works without the ordinary session and rejects tampering", %{user: user} do
      path = ~p"/#{user.account.name}/settings"
      logged_in = nil |> login_request() |> Authentication.log_in_user(user)
      auth_cookie = logged_in.resp_cookies["_tuist_key_auth"]
      refute auth_cookie[:max_age]
      assert auth_cookie[:http_only]
      assert auth_cookie[:secure]
      assert auth_cookie[:same_site] == "Lax"

      authenticated = build_conn() |> Plug.Test.put_req_cookie("_tuist_key_auth", auth_cookie.value) |> get(path)
      assert html_response(authenticated, 200)
      assert authenticated.assigns.current_user.id == user.id

      legacy = cookie_session(%{user_token: Accounts.generate_user_session_token(user)})

      tampered =
        [legacy, logged_in]
        |> browser_request()
        |> Plug.Test.put_req_cookie("_tuist_key_auth", auth_cookie.value <> "invalid")
        |> get(path)

      assert redirected_to(tampered) == Authentication.login_path(~p"/users/log_in", path)
      refute tampered.assigns.current_user
    end

    @tag :credential_boundary
    test "a session-only credential signature lasts for the token's absolute lifetime", %{user: user} do
      path = ~p"/#{user.account.name}/settings"
      logged_in = nil |> login_request() |> Authentication.log_in_user(user)
      now = System.os_time(:millisecond)

      # Advance the cookie verifier's clock without making the database session
      # idle. Non-remembered cookies must not acquire Plug's one-day default.
      stub(System, :os_time, fn unit -> System.convert_time_unit(now + 2 * 86_400_000, :millisecond, unit) end)
      assert [logged_in] |> browser_request() |> get(path) |> html_response(200)

      stub(System, :os_time, fn unit -> System.convert_time_unit(now + 31 * 86_400_000, :millisecond, unit) end)
      expired = [logged_in] |> browser_request() |> get(path)
      assert redirected_to(expired) == Authentication.login_path(~p"/users/log_in", path)
      assert Accounts.get_user_session(get_session(logged_in, :user_token))
    end

    @tag :credential_boundary
    test "a revoked authoritative token never falls back to valid legacy or remember-me credentials", %{user: user} do
      path = ~p"/#{user.account.name}/settings"
      initial = cookie_session(%{user_token: Accounts.generate_user_session_token(user)})
      remembered = initial |> login_request() |> Authentication.log_in_user(user, %{"remember_me" => "true"})
      authoritative = remembered |> login_request() |> Authentication.log_in_user(user)
      Accounts.delete_user_session_token(get_session(authoritative, :user_token))

      reloaded = browser_request([authoritative, remembered])
      # Keep the newer authority alongside valid older session/remember cookies.
      reloaded =
        Plug.Test.put_req_cookie(reloaded, "_tuist_key_auth", authoritative.resp_cookies["_tuist_key_auth"].value)

      reloaded = get(reloaded, path)

      assert redirected_to(reloaded) == Authentication.login_path(~p"/users/log_in", path)
      refute reloaded.assigns.current_user
      assert Accounts.get_user_session(get_session(remembered, :user_token))
    end

    @tag :credential_boundary
    test "late session writes cannot erase or roll back a completed login", %{user: user} do
      path = ~p"/#{user.account.name}/settings"
      old_token = Accounts.generate_user_session_token(user)

      for session <- [
            %{},
            %{user_token: :crypto.strong_rand_bytes(32)},
            %{user_token: old_token, phoenix_flash: %{"info" => "Old notification"}}
          ] do
        initial = cookie_session(session)
        stale = [initial] |> browser_request() |> get(path)
        logged_in = initial |> login_request() |> Authentication.log_in_user(user, %{auth_method: :google})
        new_token = get_session(logged_in, :user_token)

        for responses <- [[logged_in, stale], [stale, logged_in]] do
          reloaded = responses |> browser_request() |> get(path)
          assert html_response(reloaded, 200)
          assert reloaded.assigns.current_user_session.token == new_token
          assert reloaded.assigns.current_user_session.auth_provider == "google"
          assert Accounts.get_user_session(new_token)

          {:ok, view, _} = live(reloaded)
          assert render(view)
        end
      end
    end

    @tag :credential_boundary
    test "late invalid-session cleanup cannot remove a newly remembered login", %{user: user} do
      path = ~p"/#{user.account.name}/settings"
      initial = cookie_session(%{user_token: :crypto.strong_rand_bytes(32)})
      stale = [initial] |> browser_request() |> get(path)
      logged_in = initial |> login_request() |> Authentication.log_in_user(user, %{"remember_me" => "true"})

      reloaded = [logged_in, stale] |> browser_request() |> get(path)
      assert html_response(reloaded, 200)
      assert reloaded.assigns.current_user.id == user.id
      refute stale.resp_cookies[@remember_me_cookie]
    end

    @tag :credential_boundary
    test "logout cannot be undone by a late response carrying an older valid session", %{user: user} do
      path = ~p"/#{user.account.name}/settings"
      old_token = Accounts.generate_user_session_token(user)
      initial = cookie_session(%{user_token: old_token, phoenix_flash: %{"info" => "Old notification"}})
      stale = [initial] |> browser_request() |> get(path)
      logged_in = initial |> login_request() |> Authentication.log_in_user(user)
      logged_out = [logged_in] |> browser_request() |> delete(~p"/users/log_out")

      reloaded = [logged_out, stale] |> browser_request() |> get(path)
      assert redirected_to(reloaded) == Authentication.login_path(~p"/users/log_in", path)
      refute reloaded.assigns.current_user
      assert Accounts.get_user_session(old_token)

      signed_in_again =
        reloaded
        |> recycle()
        |> post(~p"/users/log_in", %{"user" => %{"email" => user.email, "password" => valid_user_password()}})

      assert signed_in_again |> recycle() |> get(path) |> html_response(200)
    end

    @tag :credential_boundary
    test "an already authenticated login request preserves its explicit destination", %{user: user} do
      path = ~p"/#{user.account.name}/settings?#{%{tab: "first"}}"
      initial = cookie_session(%{})
      logged_in = initial |> login_request() |> Authentication.log_in_user(user)

      reloaded = [logged_in] |> browser_request() |> get(Authentication.login_path(~p"/users/log_in", path))
      assert redirected_to(reloaded) == path

      unsafe = [logged_in] |> browser_request() |> get(~p"/users/log_in?#{%{return_to: "//evil.example"}}")
      assert redirected_to(unsafe) == Authentication.signed_in_path(user)
    end
  end

  # Replay only response cookies, in arrival order. Recycling each stale
  # request would incorrectly reintroduce its unrelated request cookies too.
  defp browser_request(responses) do
    cookies =
      Enum.reduce(responses, %{}, fn response, cookies ->
        Enum.reduce(response.resp_cookies, cookies, fn {name, opts}, cookies ->
          if opts[:max_age] == 0, do: Map.delete(cookies, name), else: Map.put(cookies, name, opts.value)
        end)
      end)

    Enum.reduce(cookies, build_conn(), fn {name, value}, conn -> Plug.Test.put_req_cookie(conn, name, value) end)
  end

  defp cookie_session(session) do
    conn = login_request(nil)
    conn = Enum.reduce(session, conn, fn {key, value}, conn -> put_session(conn, key, value) end)
    send_resp(conn, 200, "")
  end

  defp login_request(previous) do
    opts = Plug.Session.init(store: :cookie, key: "_tuist_key", signing_salt: "tmgjS63H")

    previous
    |> List.wrap()
    |> browser_request()
    |> Map.replace!(:secret_key_base, TuistWeb.Endpoint.config(:secret_key_base))
    |> Plug.Session.call(opts)
    |> fetch_session()
  end

  describe "get_authorization_token_from_conn/1" do
    test "extracts token from Bearer authorization header", %{conn: conn} do
      token = "my_bearer_token_123"

      conn = put_req_header(conn, "authorization", "Bearer #{token}")

      assert Authentication.get_authorization_token_from_conn(conn) == token
    end

    test "returns nil when no authorization header is present", %{conn: conn} do
      assert Authentication.get_authorization_token_from_conn(conn) == nil
    end

    test "returns nil for invalid authorization header format", %{conn: conn} do
      conn = put_req_header(conn, "authorization", "InvalidFormat token123")

      assert Authentication.get_authorization_token_from_conn(conn) == nil
    end
  end
end
