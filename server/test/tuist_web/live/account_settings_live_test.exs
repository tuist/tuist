defmodule TuistWeb.AccountSettingsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Accounts
  alias Tuist.Accounts.UserMFA
  alias Tuist.Environment
  alias TuistTestSupport.Fixtures.AccountsFixtures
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
    refute has_element?(view, "#rename-organization")
    refute has_element?(view, "#delete-user-form")
    assert has_element?(view, "#delete-organization-form")
    assert Accounts.get_user_by_id(owner.id)

    {:ok, view, _html} = conn |> log_in_user(owner) |> live(~p"/users/settings")
    refute has_element?(view, "#rename-account")
    render_hook(view, "delete_user", %{"email" => owner.email})
    assert has_element?(view, "#user-settings", "Remove the other members")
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

    {:ok, view, html} = live(conn, ~p"/users/settings")
    assert has_element?(view, "#dashboard-language-selection")
    refute has_element?(view, "#rename-account")
    document = Floki.parse_document!(html)
    assert Floki.find(document, "#delete-user-form[phx-submit='delete_user'] input[name='email']") != []
    assert Floki.find(document, "button[type='submit'][form='delete-user-form']") != []
    refute has_element?(view, "#delete-organization-form")
    refute has_element?(view, "#region-selection")

    assert has_element?(view, "#personal-settings-sidebar a[href='/users/settings']", "Settings")
    assert has_element?(view, "#user-settings h1", "Personal settings")
    assert has_element?(view, ".noora-tab-menu-horizontal a[aria-current='page']", "General")
    refute has_element?(view, "#two-factor-settings")
    refute has_element?(view, "#sso-form")
    refute has_element?(view, "#oidc-trust-policies")

    other = log_in_user(build_conn(), AccountsFixtures.user_fixture())

    for {page, target} <- [
          {"settings", ~p"/users/settings"},
          {"settings/authentication", ~p"/users/settings?section=security"}
        ] do
      assert conn |> get("/#{account.name}/#{page}") |> redirected_to() == target
      assert_raise UnauthorizedError, fn -> live(other, "/#{account.name}/#{page}") end
    end
  end

  test "an existing session manages an unlinked person without deleting the former organization", %{
    conn: conn,
    user: user
  } do
    user.account |> Ecto.Changeset.change(user_id: nil) |> Tuist.Repo.update!()
    {:ok, view, _} = live(conn, ~p"/users/settings?section=security")
    assert has_element?(view, ".noora-tab-menu-horizontal a[aria-current='page']", "Security")
    assert has_element?(view, "#two-factor-settings")
    refute has_element?(view, "#delete-user-modal")
    {:ok, view, _} = live(conn, ~p"/users/settings")
    render_hook(view, "select_preferred_locale", %{"value" => ["en"]})
    assert Accounts.get_user_by_id(user.id).preferred_locale == "en"

    {:ok, view, _} = live(conn, ~p"/users/settings")
    html = render_submit(view, "delete_user", %{"email" => user.account.name})

    assert html |> Floki.parse_document!() |> Floki.find("#delete-user-form") |> Floki.text() =~
             "This email address doesn’t match your account."

    assert Accounts.get_user_by_id(user.id)
    render_submit(view, "delete_user", %{"email" => user.email})
    refute Accounts.get_user_by_id(user.id)
    assert {:ok, _} = Accounts.get_organization_by_id(user.account.organization_id)
    assert Tuist.Repo.reload(user.account)
  end

  test "organization settings keep their authentication tab separate from personal security", %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    conn = log_in_user(conn, user)
    {:ok, view, _html} = live(conn, ~p"/#{user.account.name}/settings")

    refute has_element?(view, "#passkeys-settings")
    refute has_element?(view, "#two-factor-settings")
    assert has_element?(view, "a[href='/#{user.account.name}/settings/authentication']", "Authentication")
    assert has_element?(view, ".noora-tab-menu-horizontal a[href='/users/settings']", "Personal settings")
  end

  test "credential management uses personal settings and action-specific confirmation dialogs", %{
    conn: conn
  } do
    user = AccountsFixtures.user_fixture(preload: [:account])
    conn = log_in_user(conn, user)

    assert conn |> get(~p"/users/settings/passkeys") |> redirected_to() ==
             ~p"/users/settings?section=security"

    assert conn |> get(~p"/users/settings/mfa") |> redirected_to() ==
             ~p"/users/settings?section=security"

    {:ok, view, html} = live(conn, ~p"/users/settings?section=security")
    assert has_element?(view, "#user-settings #passkeys-settings")
    assert has_element?(view, "#passkey-add", "Add passkey")
    refute html =~ "passkey-registration"

    session = Accounts.get_user_session(get_session(conn, :user_token))
    {:ok, factor} = UserMFA.begin_enrollment(user, session)

    {:ok, result} =
      UserMFA.confirm_enrollment(user, session, NimbleTOTP.verification_code(factor.secret))

    conn = put_session(conn, :user_token, result.session.token)
    {:ok, view, html} = live(conn, ~p"/users/settings?section=security")
    refute has_element?(view, "#mfa-recovery-count")
    document = Floki.parse_document!(html)

    assert Floki.find(document, "#regenerate-recovery-modal-portal form[action='/users/settings/mfa/recovery']") != []
    assert Floki.find(document, "#disable-mfa-modal-portal form[action='/users/settings/mfa/disable']") != []
    refute html =~ "<summary>"
    assert has_element?(view, "#user-settings #two-factor-settings")
  end

  test "old credential links redirect to the signed-in person regardless of handle", %{conn: conn, account: account} do
    for path <- [~p"/#{account.name}/settings/passkeys", ~p"/#{account.name}/settings/two-factor-authentication"] do
      assert conn |> get(path) |> redirected_to() == ~p"/users/settings?section=security"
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

  test "does not display the 'Update username' button when the selected account is a user account",
       %{
         conn: conn,
         user: user
       } do
    # When
    {:ok, lv, _html} = live(conn, ~p"/#{user.account.name}/settings")

    # Then
    refute has_element?(lv, "button", "Update username")
  end
end
