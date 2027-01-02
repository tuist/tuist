defmodule TuistWeb.AccountSettingsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Accounts
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.Workers.DeleteAccountRunArtifactsWorker
  alias Tuist.Environment
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Errors.UnauthorizedError

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture()

    %{account: account} =
      AccountsFixtures.organization_fixture(
        name: "test-org",
        creator: user,
        preload: [:account]
      )

    conn =
      conn
      |> assign(:selected_account, account)
      |> log_in_user(user)

    %{conn: conn, user: user, account: account}
  end

  test "sets the right title", %{conn: conn, account: account} do
    # When
    {:ok, _lv, html} = live(conn, ~p"/#{account.name}/settings")

    assert html =~ "Settings · #{account.name} · Tuist"
  end

  test "another admin of a person's organization can delete it, but not rename or delete the person", %{conn: conn} do
    owner = AccountsFixtures.user_fixture(preload: [:account])
    account = owner.account
    {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)
    admin = AccountsFixtures.user_fixture(preload: [:account])
    Accounts.add_user_to_organization(admin, organization, role: :admin)

    {:ok, view, _html} = conn |> log_in_user(admin) |> live(~p"/#{account.name}/settings")
    refute has_element?(view, "#rename-account")
    refute has_element?(view, "#rename-organization")
    refute has_element?(view, "#delete-user-form")
    assert has_element?(view, "#delete-organization-form")

    {:ok, view, _html} = conn |> log_in_user(owner) |> live(~p"/#{account.name}/settings")
    assert has_element?(view, "#rename-organization")
    assert render(view) =~ "also changes your username"
    refute has_element?(view, "#rename-account")
    refute has_element?(view, "#dashboard-language-selection")
    refute has_element?(view, "#delete-user-form")
    {:ok, view, _html} = conn |> log_in_user(owner) |> live(~p"/users/settings")
    render_hook(view, "delete_user", %{"name" => account.name})
    assert render(view) =~ "Remove the other members"
    assert Accounts.get_user_by_id(owner.id)
  end

  test "a person deletes their organization and keeps their own settings", %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    account = user.account
    conn = log_in_user(conn, user)

    {:ok, view, _html} = live(conn, ~p"/#{account.name}/settings")
    view |> form("#delete-organization-form", %{"name" => "not-it"}) |> render_submit()
    refute Accounts.organization_deleted?(Accounts.get_account_from_user(user))
    view |> form("#delete-organization-form", %{"name" => account.name}) |> render_submit()
    assert Accounts.organization_deleted?(Accounts.get_account_from_user(user))

    assert conn |> get(~p"/#{account.name}/settings") |> redirected_to() == ~p"/users/settings"
    {:ok, view, _html} = live(conn, ~p"/users/settings")
    assert has_element?(view, "#dashboard-language-selection")
    assert has_element?(view, "#rename-account")
    assert has_element?(view, "#delete-user-form")
    refute has_element?(view, "#delete-organization-form")
    refute has_element?(view, "#region-selection")

    assert conn |> get(~p"/#{account.name}/settings/authentication") |> redirected_to() == ~p"/users/settings/security"
    {:ok, view, _html} = live(conn, ~p"/users/settings/security")
    assert has_element?(view, "#two-factor-settings")
    refute has_element?(view, "#sso-form")
    refute has_element?(view, "#oidc-trust-policies")

    other = log_in_user(build_conn(), AccountsFixtures.user_fixture())

    for page <- ["settings", "settings/authentication"] do
      assert_raise UnauthorizedError, fn -> live(other, "/#{account.name}/#{page}") end
    end
  end

  test "an existing session manages its own settings without a linked workspace" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    conn = log_in_user(build_conn(), user)
    user.account |> Ecto.Changeset.change(user_id: nil) |> Tuist.Repo.update!()
    {:ok, view, _} = live(conn, ~p"/users/settings")
    assert has_element?(view, "#personal-sidebar a[href='/users/settings/security']")
    assert has_element?(view, "#delete-user-modal", "Their projects and history will remain")
    render_hook(view, "delete_user", %{"name" => user.account.name})
    assert Accounts.get_user_by_id(user.id)
    render_hook(view, "delete_user", %{"name" => user.email})
    assert Accounts.get_user_by_id(user.id)
    refute has_element?(view, "a[href='/#{user.account.name}/settings']")
    assert has_element?(view, ".headerbar a[href='/organizations/new']")
    assert has_element?(view, ".mobile-headerbar a[href='/organizations/new']")
    refute has_element?(view, "#personal-sidebar a[href='/organizations/new']")
    assert {:ok, _, _} = live(conn, ~p"/organizations/new")

    assert {:error, {:redirect, %{to: "/users/settings"}}} =
             render_hook(view, "select_preferred_locale", %{"value" => ["en"]})

    assert Accounts.get_user_by_id(user.id).preferred_locale == "en"
  end

  test "deletion waits for other organizations to rotate keys, not the user's own keys", %{
    conn: conn,
    user: user,
    account: other
  } do
    create = fn account ->
      {:ok, pair} =
        Accounts.create_account_token(%{account: account, created_by_user: user, scopes: ["ci"], name: "build"})

      pair
    end

    create.(user.account)
    {key, value} = create.(other)
    {:ok, view, _} = live(conn, ~p"/users/settings")
    render_hook(view, "delete_user", %{"name" => user.account.name})
    assert has_element?(view, "#delete-user-form", "Rotate or revoke")
    assert {:ok, _} = Accounts.account_token(value)
    {:ok, _} = Accounts.delete_account_token(key)
    render_hook(view, "delete_user", %{"name" => user.account.name})
    refute Accounts.get_user_by_id(user.id)
  end

  test "personal deletion confirms the current username, never the selected organization", %{
    conn: conn,
    user: user,
    account: other
  } do
    {:ok, view, _} = live(conn, ~p"/users/settings")
    assert has_element?(view, "#dashboard-language-selection")
    refute has_element?(view, "#personal-sidebar a[href='/dashboard']")
    refute has_element?(view, "#rename-account")
    refute has_element?(view, "#two-factor-settings")

    assert has_element?(view, "#delete-user-modal", "your organization #{user.account.name}")
    assert has_element?(view, "#delete-user-modal", "Other organizations keep their previews")

    render_hook(view, "rename_account", %{"account" => %{"name" => "forged"}})
    assert Accounts.get_account_from_user(user).name == user.account.name
    render_hook(view, "delete_user", %{"name" => other.name})
    assert Accounts.get_user_by_id(user.id)
    {:ok, renamed} = Accounts.update_account(user.account, %{name: "new-handle"})
    render_hook(view, "delete_user", %{"name" => user.account.name})
    assert Accounts.get_user_by_id(user.id)
    render_hook(view, "delete_user", %{"name" => renamed.name})
    refute Accounts.get_user_by_id(user.id)

    for handle <- [user.account.name, renamed.name] do
      assert_enqueued(worker: DeleteAccountRunArtifactsWorker, args: %{account_id: renamed.id, handle: handle})
    end

    assert {:ok, _} = Accounts.get_account_by_id(other.id)
  end

  test "personal settings keep the selectors on the last visited project while it can be opened", %{account: account} do
    member = AccountsFixtures.user_fixture(preload: [:account])
    {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)
    :ok = Accounts.add_user_to_organization(member, organization)
    project = ProjectsFixtures.project_fixture(name: "visited", account_id: account.id)
    ProjectsFixtures.project_fixture(name: "sibling", account_id: account.id)

    selectors = fn home ->
      {:ok, view, _html} = build_conn() |> log_in_user(member) |> live(~p"/users/settings")

      for header <- [".headerbar", ".mobile-headerbar"] do
        assert has_element?(view, "#{header} a[href='/#{home}'] .headerbar__logo")
      end

      for path <- [
            "test-org/projects",
            "test-org/visited",
            "test-org/sibling",
            "test-org/visited-public",
            "#{member.account.name}/projects"
          ],
          has_element?(view, "[id^='headerbar-breadcrumbs'] a[href='/#{path}']"),
          do: path
    end

    home = "#{member.account.name}/projects"
    accounts = ["test-org/projects", home]
    assert selectors.(home) == accounts

    Accounts.update_last_visited_project(member, project.id)
    assert selectors.("test-org/visited") == ["test-org/projects", "test-org/visited", "test-org/sibling", home]

    {:ok, organization} = Accounts.update_organization_mfa_requirement(organization, DateTime.utc_now(:second))
    assert selectors.(home) == accounts

    {:ok, organization} = Accounts.update_organization_mfa_requirement(organization, nil)
    :ok = Accounts.remove_user_from_organization(member, organization)
    assert selectors.(home) == [home]

    public = ProjectsFixtures.project_fixture(name: "visited-public", account_id: account.id, visibility: :public)
    Accounts.update_last_visited_project(member, public.id)
    assert selectors.("test-org/visited-public") == ["test-org/visited-public", home]
  end

  test "personal deletion rechecks the workspace MFA requirement", %{conn: conn, user: user} do
    {:ok, view, _} = live(conn, ~p"/users/settings")
    {:ok, organization} = Accounts.get_organization_by_id(user.account.organization_id)
    {:ok, _} = Accounts.update_organization_mfa_requirement(organization, DateTime.utc_now(:second))
    render_hook(view, "delete_user", %{"name" => user.account.name})
    assert Accounts.get_user_by_id(user.id)
  end

  test "personal and workspace settings have separate links", %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    conn = log_in_user(conn, user)
    {:ok, view, _html} = live(conn, ~p"/#{user.account.name}/settings")

    refute has_element?(view, "#passkeys-settings")
    refute has_element?(view, "#two-factor-settings")
    assert has_element?(view, "a[href='/#{user.account.name}/settings/authentication']", "Authentication")
    assert has_element?(view, "a[href='/users/settings']", "Personal settings")
    refute has_element?(view, "a", "Account settings")
    {:ok, view, _} = live(conn, ~p"/#{user.account.name}/settings/authentication")
    refute has_element?(view, "#authentication-settings a[href^='/users/settings/']")
  end

  test "credential management uses personal security settings and action-specific confirmation dialogs", %{
    conn: conn
  } do
    user = AccountsFixtures.user_fixture(preload: [:account])
    conn = log_in_user(conn, user)

    assert conn |> get(~p"/users/settings/passkeys") |> redirected_to() ==
             ~p"/users/settings/security"

    assert conn |> get(~p"/users/settings/mfa") |> redirected_to() ==
             ~p"/users/settings/security"

    {:ok, view, html} = live(conn, ~p"/users/settings/security")
    assert has_element?(view, "#user-settings #passkeys-settings")
    assert has_element?(view, "#passkey-add", "Add passkey")
    refute html =~ "passkey-registration"

    session = Accounts.get_user_session(get_session(conn, :user_token))
    {:ok, factor} = UserMFA.begin_enrollment(user, session)

    {:ok, result} =
      UserMFA.confirm_enrollment(user, session, NimbleTOTP.verification_code(factor.secret))

    conn = put_session(conn, :user_token, result.session.token)
    {:ok, view, html} = live(conn, ~p"/users/settings/security")
    refute has_element?(view, "#mfa-recovery-count")
    document = Floki.parse_document!(html)

    assert Floki.find(document, "#regenerate-recovery-modal-portal form[action='/users/settings/mfa/recovery']") != []
    assert Floki.find(document, "#disable-mfa-modal-portal form[action='/users/settings/mfa/disable']") != []
    refute html =~ "<summary>"
    assert has_element?(view, "#user-settings #two-factor-settings")
  end

  test "credential settings cannot be opened for an organization", %{conn: conn, account: account} do
    for path <- [~p"/#{account.name}/settings/passkeys", ~p"/#{account.name}/settings/two-factor-authentication"] do
      assert_raise TuistWeb.Errors.NotFoundError, fn -> live(conn, path) end
    end
  end

  test "renders cache endpoints but no managed cache section", %{
    conn: conn,
    account: account
  } do
    # Given
    stub(Environment, :tuist_hosted?, fn -> true end)
    stub(Tuist.Billing, :get_current_active_subscription, fn _ -> %{plan: :enterprise} end)

    # When
    {:ok, _lv, html} = live(conn, ~p"/#{account.name}/settings")

    # Then
    assert html =~ "Cache endpoints"
    refute html =~ "Manage passkeys"
    refute html =~ "Manage two-factor authentication"
    # Where an account's cache runs is neither asked of it nor reported to it.
    refute html =~ "Managed cache"
    refute html =~ "Deploy Kura server"
    refute html =~ "create_kura_server"
    refute html =~ "destroy_kura_server"
  end

  test "raises UnauthorizedError when the user is not authorized to update settings", %{
    conn: conn
  } do
    # Given
    organization =
      AccountsFixtures.organization_fixture(preload: [:account])

    user = AccountsFixtures.user_fixture()

    Accounts.add_user_to_organization(user, organization)

    conn = log_in_user(conn, user)

    # When / Then
    assert_raise UnauthorizedError, fn ->
      live(conn, ~p"/#{organization.account.name}/settings")
    end
  end

  test "a member allowed to manage organization settings can't delete it or change its cache endpoints", %{
    conn: conn
  } do
    stub(Accounts, :custom_cache_endpoints_available?, fn _ -> true end)
    organization = AccountsFixtures.organization_fixture(preload: [:account])
    account = organization.account
    {:ok, endpoint} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache.example.com"})
    member = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(member, organization, role: :user)
    role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
    {:ok, _} = Accounts.update_organization_role(role, %{permissions: ["account:organization:write" | role.permissions]})
    path = ~p"/#{account.name}/settings"
    conn = log_in_user(conn, member)

    {:ok, view, html} = live(conn, path)
    assert html =~ "Rename organization"
    refute has_element?(view, "#delete-organization-form")
    refute html =~ "Cache endpoints"

    for {event, params} <- [
          {"delete_organization", %{"name" => account.name}},
          {"create_cache_endpoint", %{"account_cache_endpoint" => %{"url" => "https://other.example.com"}}},
          {"delete_cache_endpoint", %{"id" => endpoint.id}},
          {"confirm_delete_last_cache_endpoint", %{"id" => endpoint.id}},
          {"toggle_custom_cache_endpoints", %{"checked" => true}}
        ] do
      {:ok, view, _html} = live(conn, path)
      Process.flag(:trap_exit, true)
      assert {{%UnauthorizedError{}, _}, _} = catch_exit(render_hook(view, event, params))
    end

    assert {:ok, _} = Accounts.get_organization_by_id(organization.id)
    assert [%{url: "https://cache.example.com"}] = Accounts.list_account_cache_endpoints(account)
    assert {:ok, %{custom_cache_endpoints_enabled: false}} = Accounts.get_account_by_id(account.id)
  end

  test "an admin deletes the organization", %{conn: conn, account: account} do
    {:ok, view, _html} = live(conn, ~p"/#{account.name}/settings")
    assert has_element?(view, "#delete-organization-form")

    render_hook(view, "delete_organization", %{"name" => account.name})

    assert {:error, :not_found} = Accounts.get_organization_by_id(account.organization_id)
  end

  test "allows an operator holding an admin grant to access settings for any account", %{
    conn: conn
  } do
    organization =
      AccountsFixtures.organization_fixture(preload: [:account])

    stub(Environment, :tuist_hosted?, fn -> true end)
    user = AccountsFixtures.user_fixture(email: "operator-#{System.unique_integer([:positive])}@tuist.dev")
    AccountsFixtures.oauth2_identity_fixture(user: user, provider: :google)
    now = System.system_time(:second)

    conn =
      conn
      |> log_in_operator(user)
      |> Plug.Conn.put_session("operator_grants", %{
        organization.account.name => %{
          tier: :admin,
          account_id: organization.account.id,
          account_handle: organization.account.name,
          sub: user.email,
          reason: "support",
          jti: "1",
          iat: now,
          exp: now + 600
        }
      })

    {:ok, view, html} = live(conn, ~p"/#{organization.account.name}/settings")

    assert html =~ "Settings · #{organization.account.name} · Tuist"

    render_hook(view, "delete_organization", %{"name" => organization.account.name})
    assert {:error, :not_found} = Accounts.get_organization_by_id(organization.id)
  end

  test "displays the 'Rename organization' button when the selected account is an organization",
       %{
         conn: conn,
         account: account
       } do
    # When
    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings")

    # Then
    assert has_element?(lv, "button", "Rename organization")
  end

  test "a legacy personal workspace keeps its username control", %{conn: conn} do
    user = AccountsFixtures.personal_user_fixture()
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/#{user.account.name}/settings")

    # Then
    assert has_element?(lv, "button", "Update username")
  end
end
