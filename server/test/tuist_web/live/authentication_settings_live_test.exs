defmodule TuistWeb.AuthenticationSettingsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Ecto.Changeset
  alias Tuist.Accounts
  alias Tuist.Accounts.SSOLoginDomainVerification
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserPasskey
  alias Tuist.Accounts.UserSSHKey
  alias Tuist.Accounts.UserToken
  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Sandboxes.SSH
  alias Tuist.SCIM
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistWeb.Errors.UnauthorizedError

  setup %{conn: conn} do
    stub(Environment, :sandbox_ssh_host, fn -> "tuist.run" end)
    user = AccountsFixtures.user_fixture()

    %{account: account} =
      organization =
      AccountsFixtures.organization_fixture(
        name: "test-org",
        creator: user,
        preload: [:account]
      )

    conn =
      conn
      |> assign(:selected_account, account)
      |> log_in_user(user)

    %{conn: conn, user: user, account: account, organization: organization}
  end

  describe "instance-trusted login domains" do
    setup %{organization: organization} do
      {:ok, organization} =
        Accounts.update_sso_configuration(organization.id, :okta, %{
          sso_organization_id: "authsettings-company.okta.com",
          sso_login_domain: "authsettings-example.com",
          oauth2_client_id: "client",
          oauth2_client_secret: "secret"
        })

      stub(Environment, :sso_require_login_domain_verification?, fn -> false end)

      stub(Environment, :tuist_hosted?, fn -> false end)
      %{organization: organization}
    end

    test "unlocks switches and shows instance trust rather than a DNS proof", %{
      conn: conn,
      account: account
    } do
      {:ok, lv, html} = live(conn, ~p"/#{account.name}/settings/authentication")
      assert html =~ "Trusted by instance configuration"
      assert has_element?(lv, ~s([data-part="domain-verification-status"][data-status="instance"]))
      refute has_element?(lv, "#verify-sso-login-domain-button")
      refute has_element?(lv, "#sso-login-domain-record-value")
      refute has_element?(lv, ~s([data-testid="sso-automatic-enrollment-toggle"][data-disabled]))
      refute has_element?(lv, ~s([data-testid="sso-enforced-toggle"][data-disabled]))
    end

    test "shared domains keep DNS verification available as a discovery tie-breaker", %{
      conn: conn,
      account: account,
      user: user
    } do
      AccountsFixtures.organization_fixture(
        creator: user,
        sso_provider: :okta,
        sso_organization_id: "authsettings-other.okta.com",
        sso_login_domain: "authsettings-example.com",
        oauth2_client_id: "client",
        oauth2_client_secret: "secret"
      )

      {:ok, lv, _} = live(conn, ~p"/#{account.name}/settings/authentication")
      assert has_element?(lv, "#sso-shared-login-domain")
      assert has_element?(lv, "#verify-sso-login-domain-button")
      assert has_element?(lv, "#sso-login-domain-record-value")
    end

    test "persists enrollment without a TXT verification", %{conn: conn, account: account, organization: organization} do
      {:ok, lv, _} = live(conn, ~p"/#{account.name}/settings/authentication")
      render_hook(lv, "toggle_sso_automatic_enrollment")

      lv
      |> form("#sso-form", %{
        "sso" => %{
          "okta_domain" => "authsettings-company.okta.com",
          "sso_login_domain" => "authsettings-example.com",
          "oauth2_client_id" => "client",
          "oauth2_client_secret" => ""
        }
      })
      |> render_submit()

      {:ok, saved} = Accounts.get_organization_by_id(organization.id)
      assert saved.sso_automatic_enrollment
      refute saved.sso_login_domain_verified_at
    end

    test "still requires the administrator to authenticate before enforcing SSO", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, lv, _} = live(conn, ~p"/#{account.name}/settings/authentication")
      render_hook(lv, "toggle_sso_enforced")
      html = render_submit(lv, "save_sso", %{})
      assert html =~ "You must authenticate with the SSO provider before enforcing SSO"
      {:ok, saved} = Accounts.get_organization_by_id(organization.id)
      refute saved.sso_enforced
    end

    test "instance administrators can change issuers without new operator bindings", %{conn: conn, account: account} do
      {:ok, lv, _} = live(conn, ~p"/#{account.name}/settings/authentication")

      lv
      |> form("#sso-form", %{
        "sso" => %{
          "okta_domain" => "authsettings-different.okta.com",
          "sso_login_domain" => "authsettings-example.com",
          "oauth2_client_id" => "client"
        }
      })
      |> render_change()

      refute has_element?(lv, ~s([data-testid="sso-automatic-enrollment-toggle"][data-disabled]))
      refute has_element?(lv, ~s([data-testid="sso-enforced-toggle"][data-disabled]))
      assert has_element?(lv, ~s([data-part="domain-verification-status"][data-status="instance"]))
    end
  end

  test "instance trust preserves ordinary organization authorization on every save", %{
    conn: conn,
    account: account,
    user: user,
    organization: organization
  } do
    stub(Environment, :sso_require_login_domain_verification?, fn -> false end)
    {:ok, lv, _} = live(conn, ~p"/#{account.name}/settings/authentication")
    assert has_element?(lv, "#sso-form")
    assert has_element?(lv, ~s([data-part="scim-card"]))

    {:ok, _} =
      Accounts.update_user_role_in_organization(user, organization, :viewer,
        enforce_last_admin: false,
        may_change_admins: true
      )

    Process.flag(:trap_exit, true)
    assert catch_exit(render_hook(lv, "save_sso", %{}))
  end

  test "rejects a save from an administrator demoted while the page is open", %{
    conn: conn,
    account: account,
    user: user,
    organization: organization
  } do
    # Given — the page open while the user could still change settings.
    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

    # When — demoted without reloading. The socket outlives the role that opened
    # it, so mount's answer must not be what the write is checked against.
    {:ok, _} =
      Accounts.update_user_role_in_organization(user, organization, :viewer,
        enforce_last_admin: false,
        may_change_admins: true
      )

    # Then
    Process.flag(:trap_exit, true)
    assert catch_exit(render_hook(lv, "save_sso", %{}))

    {:ok, unchanged} = Accounts.get_organization_by_id(organization.id)
    assert is_nil(unchanged.sso_provider)
  end

  test "rejects minting a SCIM token after demotion", %{
    conn: conn,
    account: account,
    user: user,
    organization: organization
  } do
    # Given — tokens are provisioning credentials, so this is the write that
    # matters most on this page.
    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

    # When
    {:ok, _} =
      Accounts.update_user_role_in_organization(user, organization, :viewer,
        enforce_last_admin: false,
        may_change_admins: true
      )

    # Then
    Process.flag(:trap_exit, true)
    assert catch_exit(render_hook(lv, "generate_scim_token", %{"scim_token" => %{"name" => "idp"}}))

    assert SCIM.list_tokens(organization) == []
  end

  test "sets the right title", %{conn: conn, account: account} do
    {:ok, _lv, html} = live(conn, ~p"/#{account.name}/settings/authentication")
    assert html =~ "Authentication · #{account.name} · Tuist"
  end

  test "displays SSO and SCIM sections for organizations", %{conn: conn, account: account} do
    {:ok, lv, html} = live(conn, ~p"/#{account.name}/settings/authentication")
    assert html =~ "Single Sign-On"
    assert html =~ "Enable Single Sign-On"
    assert html =~ "SCIM provisioning"
    assert html =~ "/scim/v2"
    refute has_element?(lv, "#passkeys-settings")
    refute has_element?(lv, "#two-factor-settings")
  end

  test "personal authentication settings expose independent passkey and authenticator management" do
    user = AccountsFixtures.user_fixture(preload: [:account])

    conn =
      post(build_conn(), ~p"/users/log_in", %{
        "user" => %{"email" => user.email, "password" => AccountsFixtures.valid_user_password()}
      })

    conn = recycle(conn)
    {:ok, view, _html} = live(conn, ~p"/users/settings/security")

    assert has_element?(view, "#passkey-add[data-passkey-ceremony='register']", "Add passkey")
    refute has_element?(view, "#passkey-name")
    refute has_element?(view, "#add-passkey-modal")
    refute has_element?(view, "#passkeys-settings a", "Manage passkeys")
    refute has_element?(view, "#passkeys-settings", "0 passkeys added")
    refute has_element?(view, "#passkeys-settings", "1 passkey added")
    assert has_element?(view, "#two-factor-settings button", "Enable 2FA")
    refute has_element?(view, "#two-factor-settings", "Not enabled")
    refute has_element?(view, "#two-factor-settings", "passkeys")

    stub(Environment, :email_auth_enabled?, fn -> false end)
    {:ok, view, _html} = live(conn, ~p"/users/settings/security")
    refute has_element?(view, "#passkeys-settings")
    assert has_element?(view, "#two-factor-settings")
  end

  test "personal settings add and remove SSH keys after a fresh sign-in", %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILdvj/HWTrXc4NCwAQ5nla/8g05vlXnV5/c9iCKjKIa8 me@laptop"

    now = DateTime.utc_now()
    stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, -301) end)
    stale = log_in_user(conn, user)
    stub(Tuist.Time, :utc_now, fn -> now end)
    {:ok, view, _} = live(stale, ~p"/users/settings/ssh-keys")
    assert view |> render() |> LazyHTML.from_document() |> LazyHTML.to_tree() |> Floki.find("#ssh-key-form") == []
    assert has_element?(view, "#ssh-keys-settings a[href^='/users/reauthenticate?return_to=']")

    fresh =
      post(build_conn(), ~p"/users/log_in", %{
        "user" => %{"email" => user.email, "password" => AccountsFixtures.valid_user_password()}
      })

    {:ok, view, _} = fresh |> recycle() |> live(~p"/users/settings/ssh-keys")

    # The form renders through Noora's modal portal, which LiveViewTest's element queries can't reach.
    portal_form = fn ->
      view |> render() |> LazyHTML.from_document() |> LazyHTML.to_tree() |> Floki.find("#ssh-key-form")
    end

    assert [_] = portal_form.()

    keys =
      for n <- 1..UserSSHKey.max_keys() do
        Repo.insert!(%UserSSHKey{user_id: user.id, name: "Key #{n}", public_key: "key-#{n}", fingerprint: "key-#{n}"})
      end

    limit_message = "You can add up to #{length(keys)} SSH keys."
    render_submit(view, "add_ssh_key", %{"ssh_key" => %{"public_key" => line, "name" => "Laptop"}})
    assert Floki.text(portal_form.()) =~ limit_message
    assert Floki.find(portal_form.(), "input[value='Laptop']") != []
    assert length(UserSSHKey.list(user)) == length(keys)

    Enum.each(keys, &Repo.delete!/1)
    render_submit(view, "add_ssh_key", %{"ssh_key" => %{"public_key" => "nope", "name" => ""}})
    refute Floki.text(portal_form.()) =~ limit_message
    assert portal_form.() |> Floki.text() |> String.contains?("is not a supported OpenSSH public key")
    refute has_element?(view, "#ssh-key-list")

    render_submit(view, "add_ssh_key", %{"ssh_key" => %{"public_key" => line, "name" => ""}})
    assert_push_event(view, "close-modal", %{id: "add-ssh-key-modal"})
    assert has_element?(view, "#ssh-key-list", "me@laptop")
    assert has_element?(view, "#ssh-key-list", "SHA256:ZQDLkYQuR7Xa+KKfua/39yd37sg9W4H6R6HG5X0m67w")

    [key] = UserSSHKey.list(user)
    render_click(view, "remove_ssh_key", %{"id" => key.id})
    refute has_element?(view, "#ssh-key-list")
    assert UserSSHKey.list(user) == []
  end

  test "a password-only registration cannot inherit another browser's corporate sign-in", %{user: user, organization: org} do
    stub(Tuist.FeatureFlags, :sandboxes_enabled?, fn _ -> true end)
    user = Repo.preload(user, :account)

    org
    |> Changeset.change(sso_enforced: true, sso_provider: :google, sso_organization_id: "work.example")
    |> Repo.update!()

    corporate =
      Accounts.generate_user_session_token(user, %{auth_method: :google, provider_organization_id: "work.example"})

    personal =
      post(build_conn(), ~p"/users/log_in", %{
        "user" => %{"email" => user.email, "password" => AccountsFixtures.valid_user_password()}
      })

    {:ok, view, _} = personal |> recycle() |> live(~p"/users/settings/ssh-keys")
    line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILdvj/HWTrXc4NCwAQ5nla/8g05vlXnV5/c9iCKjKIa8"
    render_submit(view, "add_ssh_key", %{"ssh_key" => %{"public_key" => line, "name" => "Laptop"}})
    {:ok, key} = SSH.authenticate(line)
    assert Accounts.get_user_session(corporate)
    accounts = SSH.accounts(%{key | connection_token: Ecto.UUID.generate()})
    assert Enum.any?(accounts, &(&1.id == user.account.id))
    refute Enum.any?(accounts, &(&1.id == org.account.id))
  end

  test "organization settings show no SSH keys", %{conn: conn, account: account} do
    {:ok, view, _} = live(conn, ~p"/#{account.name}/settings/authentication")
    refute has_element?(view, "#ssh-keys-settings")
  end

  test "SSH keys stay hidden where the gateway does not run, and name its host where it does", %{conn: conn} do
    stub(Environment, :sandbox_ssh_host, fn -> nil end)
    {:ok, view, _} = live(conn, ~p"/users/settings")
    refute has_element?(view, "#ssh-keys-settings")

    stub(Environment, :sandbox_ssh_host, fn -> "staging.tuist.run" end)
    {:ok, view, _} = live(conn, ~p"/users/settings/ssh-keys")
    assert has_element?(view, "#ssh-keys-settings", "ssh staging.tuist.run")
  end

  test "passkey action menus open their rename and removal dialogs" do
    user = AccountsFixtures.user_fixture(preload: [:account])

    passkey =
      Repo.insert!(%UserPasskey{
        user_id: user.id,
        name: "MacBook",
        credential_id: :crypto.strong_rand_bytes(32),
        public_key: :crypto.strong_rand_bytes(32),
        user_handle: :crypto.strong_rand_bytes(32),
        aaguid: :crypto.strong_rand_bytes(16)
      })

    conn =
      post(build_conn(), ~p"/users/log_in", %{
        "user" => %{"email" => user.email, "password" => AccountsFixtures.valid_user_password()}
      })

    # A password alone can't change a passkey user's settings.
    {:ok, view, _html} = conn |> recycle() |> live(~p"/users/settings/security")
    refute has_element?(view, "#passkey-actions-#{passkey.id}")
    assert has_element?(view, "#passkeys-settings a[href^='/users/reauthenticate?return_to=']")

    token =
      Accounts.generate_user_session_token(user, %{
        auth_method: :passkey,
        mfa_verified_at: DateTime.truncate(DateTime.utc_now(), :second)
      })

    {:ok, view, _html} =
      build_conn() |> init_test_session(%{user_token: token}) |> live(~p"/users/settings/security")

    assert has_element?(view, "#passkey-actions-#{passkey.id}[aria-label='Actions']")

    rename_modal_id = "rename-passkey-#{passkey.id}"
    render_click(view, "open-security-modal", %{"id" => rename_modal_id})
    assert_push_event(view, "open-modal", %{id: ^rename_modal_id})

    remove_modal_id = "remove-passkey-#{passkey.id}"
    render_click(view, "open-security-modal", %{"id" => remove_modal_id})
    assert_push_event(view, "open-modal", %{id: ^remove_modal_id})
  end

  test "authenticator setup starts in settings only after a fresh sign-in", %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    now = DateTime.utc_now()
    stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, -301) end)
    stale = log_in_user(conn, user)
    stub(Tuist.Time, :utc_now, fn -> now end)
    {:ok, view, _} = live(stale, ~p"/users/settings/security")
    refute has_element?(view, "#passkey-add")
    assert has_element?(view, "#passkeys-settings", "Add passkey")
    assert has_element?(view, "#two-factor-settings", "Enable 2FA")
    assert has_element?(view, "#two-factor-settings a[href^='/users/reauthenticate?return_to=']")
    refute has_element?(view, "#setup-authenticator-modal")
    refute UserMFA.get_pending_enrollment(user, Accounts.get_user_session(get_session(stale, :user_token)))

    fresh =
      post(build_conn(), ~p"/users/log_in", %{
        "user" => %{
          "email" => user.email,
          "password" => AccountsFixtures.valid_user_password()
        }
      })

    {:ok, view, _} = fresh |> recycle() |> live(~p"/users/settings/security")
    view |> element("#setup-authenticator-modal > button") |> render_click()
    document = view |> render() |> Floki.parse_document!()
    assert Floki.find(document, "#mfa-setup-qr[src^='data:image/png;base64,']") != []
    assert Floki.find(document, "#mfa-setup-key[readonly]") != []
    assert Floki.find(document, "#mfa-manual-setup summary") != []
    assert Floki.attribute(document, "#mfa-code", "placeholder") == ["XXXXXX"]
    assert Floki.find(document, "form#mfa-enrollment[action='/users/settings/mfa/confirm']") != []
    assert Floki.attribute(document, "#mfa-enrollment", "data-recovery-modal") == ["mfa-recovery-modal"]
    assert Floki.find(document, "dialog#mfa-recovery-modal:not([open])") != []
    assert Floki.find(document, "#mfa-recovery-modal [data-recovery-content] #mfa-recovery-codes") == []
    refute UserMFA.enabled?(user)

    render_hook(view, "authenticator_modal_change", %{"open" => false})
    session = Accounts.get_user_session(get_session(fresh, :user_token))
    refute UserMFA.get_pending_enrollment(user, session)
  end

  test "expired sessions offer 2FA management rather than implying 2FA is disabled", %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    now = DateTime.truncate(DateTime.utc_now(), :second)
    confirmed_at = now |> DateTime.add(-1) |> DateTime.truncate(:second)

    Repo.insert!(%UserMFA{
      user_id: user.id,
      secret: NimbleTOTP.secret(),
      enrollment_session_hash: :crypto.strong_rand_bytes(32),
      enrollment_expires_at: DateTime.add(now, 300),
      confirmed_at: confirmed_at
    })

    token = Accounts.generate_user_session_token(user, %{auth_method: :password, mfa_verified_at: confirmed_at})

    stale_at = now |> DateTime.add(-301) |> DateTime.truncate(:second)

    {1, _} =
      Repo.update_all(
        from(token in UserToken, where: token.token == ^token),
        set: [inserted_at: stale_at]
      )

    stale = put_session(conn, :user_token, token)

    {:ok, view, _html} = live(stale, ~p"/users/settings/security")

    assert has_element?(view, "#two-factor-settings a[href^='/users/reauthenticate?return_to=']", "Manage 2FA")
    refute has_element?(view, "#two-factor-settings button", "Sign in again")
    refute has_element?(view, "#two-factor-settings", "Enable 2FA")
  end

  test "shows workload identities directly for personal accounts without SSO or SCIM", %{conn: conn} do
    user = AccountsFixtures.personal_user_fixture()
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/#{user.account.name}/settings/authentication")
    refute has_element?(lv, "#setup-authenticator-modal button", "Enable 2FA")
    assert has_element?(lv, "#oidc-trust-policy-modal[phx-hook=NooraModal]")
    assert has_element?(lv, "#oidc-add-trust-policy", "Add trust policy")
    refute has_element?(lv, "#oidc-configuration-toggle")
    refute has_element?(lv, "#sso-form")
    refute has_element?(lv, "[data-part=scim-card]")
    refute has_element?(lv, ".noora-tab-menu-horizontal-item", "Workload identities")

    for event <- ["toggle_sso", "save_sso", "generate_scim_token", "revoke_scim_token"] do
      render_hook(lv, event, %{})
      assert has_element?(lv, "#oidc-add-trust-policy", "Add trust policy")
      refute has_element?(lv, "#sso-form")
      refute has_element?(lv, "[data-part=scim-card]")
    end
  end

  test "only the person can change single sign-on for the organization that is their own account", %{
    conn: conn,
    user: user
  } do
    owner = AccountsFixtures.user_fixture(preload: [:account])
    {:ok, organization} = Accounts.get_organization_by_id(owner.account.organization_id)
    Accounts.add_user_to_organization(user, organization, role: :admin)

    {:ok, lv, _html} = live(conn, ~p"/#{owner.account.name}/settings/authentication")

    assert render_hook(lv, "save_sso", %{}) =~
             "Only #{owner.account.name} can change single sign-on for their own organization."
  end

  test "keeps personal sign-in methods off organization settings for both owner and admin", %{
    conn: conn,
    user: user
  } do
    path = ~p"/#{user.account.name}/settings/authentication"
    {:ok, lv, _html} = live(conn, path)
    refute has_element?(lv, "#two-factor-settings")
    assert has_element?(lv, "#sso-form")
    assert has_element?(lv, "[data-part=scim-card]")
    render_hook(lv, "toggle_sso", %{})
    refute has_element?(lv, "#two-factor-settings")

    {:ok, organization} = Accounts.get_organization_by_id(user.account.organization_id)
    admin = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(admin, organization, role: :admin)

    {:ok, lv, _html} = conn |> log_in_user(admin) |> live(path)
    refute has_element?(lv, "#two-factor-settings")
    assert has_element?(lv, "#sso-form")
  end

  test "raises UnauthorizedError when user is not an admin", %{conn: conn} do
    organization = AccountsFixtures.organization_fixture(preload: [:account])
    other_user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(other_user, organization)
    conn = log_in_user(conn, other_user)

    assert_raise UnauthorizedError, fn ->
      live(conn, ~p"/#{organization.account.name}/settings/authentication")
    end
  end

  test "hides provider options when SSO is disabled", %{conn: conn, account: account} do
    {:ok, lv, html} = live(conn, ~p"/#{account.name}/settings/authentication")
    refute html =~ "SSO provider"
    # Two-factor authentication is personal, so organizations don't show it.
    refute has_element?(lv, "[data-part=mfa-card]")
  end

  test "shows provider options when SSO is enabled via toggle", %{conn: conn, account: account} do
    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

    html = render_hook(lv, "toggle_sso")

    assert html =~ "SSO provider"
  end

  test "ignores an unsupported provider selection", %{conn: conn, account: account} do
    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

    render_hook(lv, "toggle_sso")
    html = render_hook(lv, "select_provider", %{"value" => ["unsupported"]})

    assert html =~ "Google Workspace domain"
    refute html =~ "Provider URL"
  end

  describe "Google SSO" do
    for {previous_provider, verified?} <- [{:okta, false}, {:google, true}] do
      test "saves Google SSO under instance trust after #{previous_provider}", %{
        conn: conn,
        account: account,
        user: user,
        organization: organization
      } do
        organization
        |> Changeset.change(
          sso_provider: unquote(previous_provider),
          sso_organization_id: "authsettings-example.com",
          sso_login_domain: "authsettings-example.com",
          sso_login_domain_verified_at: if(unquote(verified?), do: DateTime.truncate(DateTime.utc_now(), :second))
        )
        |> Repo.update!()

        stub(Environment, :sso_require_login_domain_verification?, fn -> false end)

        Accounts.link_oauth_identity_to_user(user, %{
          provider: :google,
          id_in_provider: "google-uid-#{System.unique_integer([:positive])}",
          provider_organization_id: "authsettings-example.com"
        })

        {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")
        render_hook(lv, "select_provider", %{"value" => ["google"]})

        lv
        |> form("#sso-form", %{"sso" => %{"google_domain" => "authsettings-example.com"}})
        |> render_change()

        render_hook(lv, "toggle_sso_enforced")

        lv
        |> form("#sso-form", %{"sso" => %{"google_domain" => "authsettings-example.com"}})
        |> render_submit()

        {:ok, updated} = Accounts.get_organization_by_id(organization.id)
        assert updated.sso_provider == :google
        assert updated.sso_enforced
      end
    end

    test "saves and verifies a login domain, and keeps it when the form is saved again", %{
      conn: conn,
      account: account,
      user: user,
      organization: organization
    } do
      Accounts.link_oauth_identity_to_user(user, %{
        provider: :google,
        id_in_provider: "google-uid-#{System.unique_integer([:positive])}",
        provider_organization_id: "authsettings-example.com"
      })

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")
      render_hook(lv, "toggle_sso")
      refute has_element?(lv, "#verify-sso-login-domain-button")

      form = %{
        "sso" => %{"google_domain" => "authsettings-example.com", "sso_login_domain" => "AuthSettings-Example.com"}
      }

      invalid = put_in(form, ["sso", "sso_login_domain"], "not a domain")
      lv |> form("#sso-form", invalid) |> render_change()
      assert lv |> form("#sso-form", invalid) |> render_submit() =~ "must be a valid domain"

      lv |> form("#sso-form", form) |> render_change()
      lv |> form("#sso-form", form) |> render_submit()

      {:ok, saved} = Accounts.get_organization_by_id(organization.id)
      assert saved.sso_login_domain == "authsettings-example.com"
      token = saved.sso_login_domain_verification_token
      expect(SSOLoginDomainVerification, :verified?, fn "authsettings-example.com", ^token -> true end)

      lv |> element("#verify-sso-login-domain-button") |> render_click()

      assert has_element?(
               lv,
               ~s([data-section="login-domain"] [data-part="domain-verification-status"][data-status="verified"])
             )

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")
      render_hook(lv, "toggle_sso_automatic_enrollment")
      lv |> form("#sso-form") |> render_submit()

      {:ok, saved} = Accounts.get_organization_by_id(organization.id)
      refute saved.sso_automatic_enrollment
      assert saved.sso_login_domain_verified_at
    end

    test "renders changeset errors instead of crashing on a rejected save", %{
      conn: conn,
      account: account,
      user: user,
      organization: organization
    } do
      Accounts.link_oauth_identity_to_user(user, %{
        provider: :google,
        id_in_provider: "google-uid-#{System.unique_integer([:positive])}",
        provider_organization_id: "authsettings-example.com"
      })

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")
      render_hook(lv, "toggle_sso")
      changeset = organization |> Changeset.change() |> Changeset.add_error(:sso_provider, "configuration changed")
      expect(Accounts, :update_organization, fn _, _ -> {:error, changeset} end)

      html =
        lv
        |> form("#sso-form", %{"sso" => %{"google_domain" => "authsettings-example.com"}})
        |> render_submit()

      assert html =~ "configuration changed"
      assert has_element?(lv, "#sso-form")
    end

    test "disables save button when domain is empty", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      html = render_hook(lv, "select_provider", %{"value" => ["google"]})

      assert html =~ "disabled"
    end

    test "shows error when user has no Google OAuth identity", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      render_hook(lv, "select_provider", %{"value" => ["google"]})

      html =
        lv
        |> form("#sso-form", %{"sso" => %{"google_domain" => "authsettings-example.com"}})
        |> render_submit()

      assert html =~ "You must be authenticated with Google"
    end

    test "configures Google SSO when user has matching Google identity", %{
      conn: conn,
      account: account,
      user: user,
      organization: organization
    } do
      Accounts.link_oauth_identity_to_user(user, %{
        provider: :google,
        id_in_provider: "google-uid-#{System.unique_integer([:positive])}",
        provider_organization_id: "authsettings-example.com"
      })

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      render_hook(lv, "select_provider", %{"value" => ["google"]})

      html =
        lv
        |> form("#sso-form", %{"sso" => %{"google_domain" => "authsettings-example.com"}})
        |> render_submit()

      refute html =~ "Failed to configure"
      assert html =~ "Enable Single Sign-On"

      {:ok, updated_organization} = Accounts.get_organization_by_id(organization.id)
      assert updated_organization.sso_automatic_enrollment
    end
  end

  describe "Okta SSO" do
    test "disables save button when required fields are empty", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      html = render_hook(lv, "select_provider", %{"value" => ["okta"]})

      assert html =~ "disabled"
    end

    test "configures Okta SSO with all fields", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      render_hook(lv, "select_provider", %{"value" => ["okta"]})

      html =
        lv
        |> form("#sso-form", %{
          "sso" => %{
            "okta_domain" => "authsettings-company.okta.com",
            "oauth2_client_id" => "test_client_id",
            "oauth2_client_secret" => "test_client_secret"
          }
        })
        |> render_submit()

      refute html =~ "Failed to configure"
      assert html =~ "Enable Single Sign-On"
    end

    test "offers the verification record for a login domain it did not enter itself", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, configured_organization} =
        Accounts.update_sso_configuration(organization.id, :okta, %{
          sso_organization_id: "authsettings-company.okta.com",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_client_secret"
        })

      configured_organization
      |> Changeset.change(%{
        sso_login_domain: "authsettings-customer.example",
        sso_login_domain_verification_token: "backfilled-token",
        sso_login_domain_verified_at: nil
      })
      |> Repo.update!()

      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/settings/authentication")

      assert html =~ "authsettings-customer.example"
      assert html =~ "Pending verification"
      assert html =~ "_tuist-verification.authsettings-customer.example"
      assert html =~ "tuist-domain-verification=backfilled-token"
    end

    test "describes the settings a lapsed verification keeps and still saves the configuration", %{
      conn: conn,
      account: account,
      organization: organization,
      user: user
    } do
      {:ok, configured_organization} =
        Accounts.update_sso_configuration(organization.id, :okta, %{
          sso_organization_id: "authsettings-company.okta.com",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_client_secret"
        })

      configured_organization
      |> Changeset.change(%{
        sso_login_domain: "authsettings-customer.example",
        sso_login_domain_verification_token: "verification-token",
        sso_login_domain_verified_at: nil,
        sso_login_domain_last_verified_at: ~U[2026-09-01 12:00:00Z],
        sso_automatic_enrollment: true,
        sso_enforced: true
      })
      |> Repo.update!()

      {:ok, _lv, html} =
        conn
        |> put_session(
          :user_token,
          Accounts.generate_user_session_token(user, %{
            auth_method: :okta,
            provider_organization_id: "authsettings-company.okta.com",
            sso_organization_id: organization.id
          })
        )
        |> live(~p"/#{account.name}/settings/authentication")

      assert html =~ "Automatic enrollment is paused until the login email domain is verified"
      refute html =~ "This existing configuration allows any email address reported by the provider"
      refute html =~ "Verify a login email domain before enforcing single sign-on"
      assert html =~ "tuist-domain-verification=verification-token"

      assert {:ok, _organization} =
               Accounts.update_sso_configuration(organization.id, :okta, %{
                 sso_organization_id: "authsettings-company.okta.com",
                 oauth2_client_id: "test_client_id",
                 oauth2_client_secret: "rotated_client_secret"
               })
    end
  end

  describe "private_key_jwt client authentication" do
    setup do
      private_key_pem = 2048 |> X509.PrivateKey.new_rsa() |> X509.PrivateKey.to_pem()
      stub(Environment, :sso_client_assertion_private_keys, fn -> private_key_pem end)
      :ok
    end

    test "configures Entra ID with Tuist's public key instead of a client secret", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      render_hook(lv, "select_provider", %{"value" => ["entra"]})
      html = render_hook(lv, "select_oauth2_client_authentication", %{"value" => ["private_key_jwt"]})

      assert html =~ "/.well-known/sso-client-jwks.json"
      assert html =~ "/.well-known/sso-client-certificates/"
      assert html =~ "Certificates &amp; secrets"
      refute has_element?(lv, ~s(input[name="sso[oauth2_client_secret]"]))

      lv
      |> form("#sso-form", %{
        "sso" => %{
          "entra_tenant_id" => "contoso.onmicrosoft.com",
          "oauth2_client_id" => "test_client_id"
        }
      })
      |> render_submit()

      {:ok, organization} = Accounts.get_organization_by_id(organization.id)
      assert organization.oauth2_client_authentication_method == :private_key_jwt
      assert is_nil(organization.oauth2_encrypted_client_secret)
      assert Accounts.entra_tenant(organization) == "contoso.onmicrosoft.com"
    end

    test "asks organizations that store a client secret to switch, and selects the public key for them", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, _} =
        Accounts.update_sso_configuration(organization.id, :okta, %{
          sso_organization_id: "authsettings-company.okta.com",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_client_secret"
        })

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      assert has_element?(lv, "#sso-client-secret-banner")
      refute has_element?(lv, ~s([data-testid="sso-client-public-key"]))

      render_click(lv, "switch_to_private_key_jwt")

      assert has_element?(lv, ~s([data-testid="sso-client-public-key"]))
      assert has_element?(lv, "#sso-client-secret-pending-deletion")
      refute has_element?(lv, ~s(input[name="sso[oauth2_client_secret]"]))

      lv |> form("#sso-form", %{}) |> render_submit()

      refute has_element?(lv, "#sso-client-secret-banner")
      # The secret stays until the first sign-in with the key succeeds.
      assert has_element?(lv, "#sso-client-secret-pending-deletion")
      {:ok, organization} = Accounts.get_organization_by_id(organization.id)
      assert organization.oauth2_client_authentication_method == :private_key_jwt
      assert organization.oauth2_encrypted_client_secret == "test_client_secret"

      Accounts.delete_oauth2_client_secret_after_key_sign_in(organization)
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")
      assert has_element?(lv, ~s([data-testid="sso-client-public-key"]))
      refute has_element?(lv, "#sso-client-secret-pending-deletion")
    end

    test "still renders for every organization when the signing keys are unusable", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, _} =
        Accounts.update_sso_configuration(organization.id, :okta, %{
          sso_organization_id: "authsettings-company.okta.com",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_client_secret"
        })

      stub(Environment, :sso_client_assertion_private_keys, fn -> "-----BEGIN RSA PRIVATE KEY-----\ntruncated" end)

      ExUnit.CaptureLog.capture_log(fn ->
        {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

        refute has_element?(lv, "#sso-client-secret-banner")
        refute has_element?(lv, "#sso-client-authentication-select")
        assert has_element?(lv, ~s(input[name="sso[oauth2_client_secret]"]))
      end)
    end

    test "hides the banner when the server has no signing keys", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, _} =
        Accounts.update_sso_configuration(organization.id, :okta, %{
          sso_organization_id: "authsettings-company.okta.com",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_client_secret"
        })

      stub(Environment, :sso_client_assertion_private_keys, fn -> nil end)
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      refute has_element?(lv, "#sso-client-secret-banner")
    end

    test "keeps the method while other fields change and shows the secret field again when switched back", %{
      conn: conn,
      account: account
    } do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      render_hook(lv, "select_provider", %{"value" => ["okta"]})
      render_hook(lv, "select_oauth2_client_authentication", %{"value" => ["private_key_jwt"]})

      lv
      |> form("#sso-form", %{"sso" => %{"okta_domain" => "authsettings-company.okta.com"}})
      |> render_change()

      assert has_element?(lv, ~s([data-testid="sso-client-public-key"]))

      render_hook(lv, "select_oauth2_client_authentication", %{"value" => ["client_secret_basic"]})

      refute has_element?(lv, ~s([data-testid="sso-client-public-key"]))
      assert has_element?(lv, ~s(input[name="sso[oauth2_client_secret]"]))
    end
  end

  describe "Microsoft Entra ID SSO" do
    test "disables save button when the tenant is empty", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      html = render_hook(lv, "select_provider", %{"value" => ["entra"]})

      assert html =~ "disabled"
      assert html =~ "Directory (tenant) ID"
    end

    test "derives the endpoints from the directory (tenant) ID", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      render_hook(lv, "select_provider", %{"value" => ["entra"]})

      lv
      |> form("#sso-form", %{
        "sso" => %{
          "entra_tenant_id" => "11111111-2222-3333-4444-555555555555",
          "sso_login_domain" => "authsettings-example.com",
          "oauth2_client_id" => "test_client_id",
          "oauth2_client_secret" => "test_client_secret"
        }
      })
      |> render_submit()

      {:ok, updated_organization} = Accounts.get_organization_by_id(organization.id)

      assert updated_organization.sso_provider == :oauth2

      assert updated_organization.sso_organization_id ==
               "https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555/v2.0"

      assert updated_organization.oauth2_authorize_url ==
               "https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555/oauth2/v2.0/authorize"

      assert updated_organization.oauth2_token_url ==
               "https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555/oauth2/v2.0/token"

      assert updated_organization.oauth2_user_info_url == "https://graph.microsoft.com/oidc/userinfo"
    end

    test "reopens a saved configuration on the Entra form with its tenant", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      render_hook(lv, "select_provider", %{"value" => ["entra"]})

      lv
      |> form("#sso-form", %{
        "sso" => %{
          "entra_tenant_id" => "contoso.onmicrosoft.com",
          "oauth2_client_id" => "test_client_id",
          "oauth2_client_secret" => "test_client_secret"
        }
      })
      |> render_submit()

      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/settings/authentication")

      document = Floki.parse_fragment!(html)
      assert Floki.attribute(document, "#sso_entra_tenant_id", "value") == ["contoso.onmicrosoft.com"]
    end

    test "keeps a hand-configured Entra organization on the generic OAuth2 form", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, _organization} =
        Accounts.update_sso_configuration(organization.id, :oauth2, %{
          sso_organization_id: "https://sts.windows.net/11111111-2222-3333-4444-555555555555/",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_client_secret",
          oauth2_authorize_url:
            "https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555/oauth2/v2.0/authorize",
          oauth2_token_url: "https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555/oauth2/v2.0/token",
          oauth2_user_info_url: "https://graph.microsoft.com/oidc/userinfo"
        })

      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/settings/authentication")

      document = Floki.parse_fragment!(html)

      assert Floki.attribute(document, "#sso_oauth2_site", "value") == [
               "https://sts.windows.net/11111111-2222-3333-4444-555555555555"
             ]
    end

    test "rejects a tenant that is not a single path segment", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      render_hook(lv, "select_provider", %{"value" => ["entra"]})

      html =
        lv
        |> form("#sso-form", %{
          "sso" => %{
            "entra_tenant_id" => "https://login.microsoftonline.com/tenant/v2.0",
            "oauth2_client_id" => "test_client_id",
            "oauth2_client_secret" => "test_client_secret"
          }
        })
        |> render_change()

      assert html =~ "disabled"
    end
  end

  describe "Custom OAuth2 SSO" do
    test "disables save button when required fields are empty", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      html = render_hook(lv, "select_provider", %{"value" => ["oauth2"]})

      assert html =~ "disabled"
    end

    test "shows error when submitting invalid URLs", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      render_hook(lv, "select_provider", %{"value" => ["oauth2"]})

      html =
        lv
        |> form("#sso-form", %{
          "sso" => %{
            "oauth2_site" => "not-a-url",
            "oauth2_client_id" => "test_client_id",
            "oauth2_client_secret" => "test_client_secret",
            "oauth2_authorize_url" => "not-a-url",
            "oauth2_token_url" => "not-a-url",
            "oauth2_user_info_url" => "not-a-url"
          }
        })
        |> render_submit()

      assert html =~ "must be a valid URL"

      document = Floki.parse_fragment!(html)

      assert Floki.attribute(document, "#sso_oauth2_site", "value") == ["not-a-url"]
      assert Floki.attribute(document, "#sso_oauth2_authorize_url", "value") == ["not-a-url"]
      assert Floki.attribute(document, "#sso_oauth2_token_url", "value") == ["not-a-url"]
      assert Floki.attribute(document, "#sso_oauth2_user_info_url", "value") == ["not-a-url"]
    end

    test "configures OAuth2 SSO with private Keycloak-style URLs on self-hosted installations", %{
      conn: conn,
      account: account
    } do
      stub(Environment, :tuist_hosted?, fn -> false end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      render_hook(lv, "select_provider", %{"value" => ["oauth2"]})

      html =
        lv
        |> form("#sso-form", %{
          "sso" => %{
            "oauth2_site" => "https://10.0.0.1/realms/master",
            "oauth2_client_id" => "test_client_id",
            "oauth2_client_secret" => "test_client_secret",
            "oauth2_authorize_url" => "https://10.0.0.1/realms/master/protocol/openid-connect/auth",
            "oauth2_token_url" => "https://10.0.0.1/realms/master/protocol/openid-connect/token",
            "oauth2_user_info_url" => "https://10.0.0.1/realms/master/protocol/openid-connect/userinfo"
          }
        })
        |> render_submit()

      refute html =~ "must be a valid URL"
      assert html =~ "Enable Single Sign-On"
    end

    test "stores the login domain separately and shows its verification record", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_hook(lv, "toggle_sso")
      render_hook(lv, "select_provider", %{"value" => ["oauth2"]})

      html =
        lv
        |> form("#sso-form", %{
          "sso" => %{
            "oauth2_site" => "https://login.authsettings-vendor.example",
            "sso_login_domain" => "Authsettings-Customer.Example.",
            "oauth2_client_id" => "test_client_id",
            "oauth2_client_secret" => "test_client_secret",
            "oauth2_authorize_url" => "https://login.authsettings-vendor.example/authorize",
            "oauth2_token_url" => "https://login.authsettings-vendor.example/token",
            "oauth2_user_info_url" => "https://login.authsettings-vendor.example/userinfo"
          }
        })
        |> render_submit()

      assert html =~ "Pending verification"
      assert html =~ "_tuist-verification.authsettings-customer.example"
      assert html =~ "tuist-domain-verification="
      assert has_element?(lv, ~s([data-testid="sso-automatic-enrollment-toggle"][data-disabled]))

      {:ok, updated_organization} = Accounts.get_organization_by_id(organization.id)
      assert updated_organization.sso_organization_id == "https://login.authsettings-vendor.example"
      assert updated_organization.sso_login_domain == "authsettings-customer.example"
      refute updated_organization.sso_login_domain_verified_at
      assert updated_organization.sso_login_domain_verification_token
    end

    test "keeps existing policies while an unverified organization adds its login domain", %{
      conn: conn,
      account: account,
      organization: organization,
      user: user
    } do
      {:ok, configured_organization} =
        Accounts.update_sso_configuration(organization.id, :oauth2, %{
          sso_organization_id: "https://login.authsettings-vendor.example",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_client_secret",
          oauth2_authorize_url: "https://login.authsettings-vendor.example/authorize",
          oauth2_token_url: "https://login.authsettings-vendor.example/token",
          oauth2_user_info_url: "https://login.authsettings-vendor.example/userinfo"
        })

      {:ok, _legacy_organization} =
        configured_organization
        |> Changeset.change(
          sso_enforced: true,
          sso_automatic_enrollment: true
        )
        |> Repo.update()

      Accounts.link_oauth_identity_to_user(user, %{
        provider: :oauth2,
        id_in_provider: "legacy-admin",
        provider_organization_id: "https://login.authsettings-vendor.example",
        organization_id: organization.id
      })

      conn =
        put_session(
          conn,
          :user_token,
          Accounts.generate_user_session_token(user, %{
            auth_method: :oauth2,
            provider_organization_id: "https://login.authsettings-vendor.example",
            sso_organization_id: organization.id
          })
        )

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      sso_form =
        form(lv, "#sso-form", %{
          "sso" => %{
            "oauth2_site" => "https://login.authsettings-vendor.example",
            "sso_login_domain" => "authsettings-customer.example",
            "oauth2_client_id" => "test_client_id",
            "oauth2_client_secret" => "",
            "oauth2_authorize_url" => "https://login.authsettings-vendor.example/authorize",
            "oauth2_token_url" => "https://login.authsettings-vendor.example/token",
            "oauth2_user_info_url" => "https://login.authsettings-vendor.example/userinfo"
          }
        })

      render_change(sso_form)
      html = render_submit(sso_form)

      assert html =~ "Pending verification"
      assert html =~ "Automatic enrollment is paused until the login email domain is verified"

      {:ok, updated_organization} = Accounts.get_organization_by_id(organization.id)
      assert updated_organization.sso_enforced
      assert updated_organization.sso_automatic_enrollment
      assert updated_organization.sso_login_domain == "authsettings-customer.example"
      refute updated_organization.sso_login_domain_verified_at
    end

    test "verifies a saved login domain", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, configured_organization} =
        Accounts.update_sso_configuration(organization.id, :oauth2, %{
          sso_organization_id: "https://login.authsettings-vendor.example",
          sso_login_domain: "authsettings-customer.example",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_client_secret",
          oauth2_authorize_url: "https://login.authsettings-vendor.example/authorize",
          oauth2_token_url: "https://login.authsettings-vendor.example/token",
          oauth2_user_info_url: "https://login.authsettings-vendor.example/userinfo"
        })

      expect(SSOLoginDomainVerification, :verified?, fn domain, token ->
        assert domain == "authsettings-customer.example"
        assert token == configured_organization.sso_login_domain_verification_token
        true
      end)

      {:ok, lv, html} = live(conn, ~p"/#{account.name}/settings/authentication")
      assert html =~ "Pending verification"

      lv |> element("#verify-sso-login-domain-button") |> render_click()

      assert has_element?(
               lv,
               ~s([data-section="login-domain"] [data-part="domain-verification-status"][data-status="verified"])
             )

      refute has_element?(lv, "#verify-sso-login-domain-button")
      refute has_element?(lv, "#sso-login-domain-verification")
      refute render(lv) =~ "Pending verification"
    end

    test "shows a missing verification record next to the Verify domain button", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, _configured_organization} =
        Accounts.update_sso_configuration(organization.id, :oauth2, %{
          sso_organization_id: "https://login.authsettings-vendor.example",
          sso_login_domain: "authsettings-customer.example",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_client_secret",
          oauth2_authorize_url: "https://login.authsettings-vendor.example/authorize",
          oauth2_token_url: "https://login.authsettings-vendor.example/token",
          oauth2_user_info_url: "https://login.authsettings-vendor.example/userinfo"
        })

      stub(SSOLoginDomainVerification, :verified?, fn _domain, _token -> false end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      html = lv |> element("#verify-sso-login-domain-button") |> render_click()

      assert has_element?(
               lv,
               ~s(#sso-login-domain-verification [data-part="domain-verification-error"][data-status="error"]),
               "No TXT record with the verification value was found at _tuist-verification.authsettings-customer.example. DNS changes can take a while to propagate"
             )

      assert has_element?(
               lv,
               ~s([data-section="login-domain"] [data-part="domain-verification-status"][data-status="pending"])
             )

      assert html |> String.split("No TXT record with the verification value was found") |> length() == 2
    end

    test "clears the verification result when the login domain changes", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, _configured_organization} =
        Accounts.update_sso_configuration(organization.id, :oauth2, %{
          sso_organization_id: "https://login.authsettings-vendor.example",
          sso_login_domain: "authsettings-customer.example",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_client_secret",
          oauth2_authorize_url: "https://login.authsettings-vendor.example/authorize",
          oauth2_token_url: "https://login.authsettings-vendor.example/token",
          oauth2_user_info_url: "https://login.authsettings-vendor.example/userinfo"
        })

      stub(SSOLoginDomainVerification, :verified?, fn _domain, _token -> false end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")
      lv |> element("#verify-sso-login-domain-button") |> render_click()
      assert has_element?(lv, "#sso-login-domain-verification-error")

      lv
      |> form("#sso-form", %{"sso" => %{"sso_login_domain" => "Authsettings-Customer.Example"}})
      |> render_change()

      assert has_element?(lv, "#sso-login-domain-verification-error")

      lv
      |> form("#sso-form", %{"sso" => %{"sso_login_domain" => "authsettings-other.example"}})
      |> render_change()

      refute has_element?(lv, "#sso-login-domain-verification-error")
    end

    test "offers the verification record as a TXT record with copy buttons", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, configured_organization} =
        Accounts.update_sso_configuration(organization.id, :oauth2, %{
          sso_organization_id: "https://login.authsettings-vendor.example",
          sso_login_domain: "authsettings-customer.example",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_client_secret",
          oauth2_authorize_url: "https://login.authsettings-vendor.example/authorize",
          oauth2_token_url: "https://login.authsettings-vendor.example/token",
          oauth2_user_info_url: "https://login.authsettings-vendor.example/userinfo"
        })

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      assert has_element?(
               lv,
               ~s([data-part="label"] [data-part="description"]),
               "Add the TXT record below at your DNS provider, then click Verify domain."
             )

      assert has_element?(lv, ~s(#sso-login-domain-verification [data-part="domain-records"]), "TXT")

      assert has_element?(
               lv,
               ~s(#sso-login-domain-record-name-copy-button[phx-hook="Clipboard"][data-clipboard-value="_tuist-verification.authsettings-customer.example"])
             )

      assert has_element?(
               lv,
               ~s(#sso-login-domain-record-value-copy-button[phx-hook="Clipboard"][data-clipboard-value="tuist-domain-verification=#{configured_organization.sso_login_domain_verification_token}"])
             )
    end

    test "does not verify a domain that changed after the form was rendered", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, configured_organization} =
        Accounts.update_sso_configuration(organization.id, :oauth2, %{
          sso_organization_id: "https://login.authsettings-vendor.example",
          sso_login_domain: "authsettings-customer.example",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_client_secret",
          oauth2_authorize_url: "https://login.authsettings-vendor.example/authorize",
          oauth2_token_url: "https://login.authsettings-vendor.example/token",
          oauth2_user_info_url: "https://login.authsettings-vendor.example/userinfo"
        })

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      assert {:ok, changed_organization} =
               Accounts.update_organization(configured_organization, %{
                 sso_login_domain: "authsettings-other.example"
               })

      reject(SSOLoginDomainVerification, :verified?, 2)

      lv |> element("#verify-sso-login-domain-button") |> render_click()

      assert has_element?(
               lv,
               ~s(#sso-login-domain-verification [data-part="domain-verification-error"][data-status="error"]),
               "Save the login domain before verifying it."
             )

      assert changed_organization.sso_login_domain == "authsettings-other.example"
      refute changed_organization.sso_login_domain_verified_at
    end

    test "persists the automatic enrollment policy", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, configured_organization} =
        Accounts.update_sso_configuration(organization.id, :oauth2, %{
          sso_organization_id: "https://login.authsettings-vendor.example",
          sso_login_domain: "authsettings-customer.example",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_client_secret",
          oauth2_authorize_url: "https://login.authsettings-vendor.example/authorize",
          oauth2_token_url: "https://login.authsettings-vendor.example/token",
          oauth2_user_info_url: "https://login.authsettings-vendor.example/userinfo"
        })

      expect(SSOLoginDomainVerification, :verified?, fn domain, token ->
        assert domain == "authsettings-customer.example"
        assert token == configured_organization.sso_login_domain_verification_token
        true
      end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")
      render_hook(lv, "verify_sso_login_domain")
      refute has_element?(lv, ~s([data-testid="sso-automatic-enrollment-toggle"][data-disabled]))
      render_hook(lv, "toggle_sso_automatic_enrollment")

      lv
      |> form("#sso-form", %{
        "sso" => %{
          "oauth2_site" => "https://login.authsettings-vendor.example",
          "sso_login_domain" => "authsettings-customer.example",
          "oauth2_client_id" => "test_client_id",
          "oauth2_client_secret" => "",
          "oauth2_authorize_url" => "https://login.authsettings-vendor.example/authorize",
          "oauth2_token_url" => "https://login.authsettings-vendor.example/token",
          "oauth2_user_info_url" => "https://login.authsettings-vendor.example/userinfo"
        }
      })
      |> render_submit()

      {:ok, updated_organization} = Accounts.get_organization_by_id(organization.id)
      assert updated_organization.sso_automatic_enrollment
    end

    test "persists the role automatic enrollment grants", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      {:ok, configured_organization} =
        Accounts.update_sso_configuration(organization.id, :oauth2, %{
          sso_organization_id: "https://login.authsettings-vendor.example",
          sso_login_domain: "authsettings-customer.example",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_client_secret",
          oauth2_authorize_url: "https://login.authsettings-vendor.example/authorize",
          oauth2_token_url: "https://login.authsettings-vendor.example/token",
          oauth2_user_info_url: "https://login.authsettings-vendor.example/userinfo"
        })

      expect(SSOLoginDomainVerification, :verified?, fn _domain, token ->
        assert token == configured_organization.sso_login_domain_verification_token
        true
      end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")
      render_hook(lv, "verify_sso_login_domain")
      render_hook(lv, "toggle_sso_automatic_enrollment")
      render_hook(lv, "select_sso_default_role", %{"value" => ["viewer"]})

      lv
      |> form("#sso-form", %{
        "sso" => %{
          "oauth2_site" => "https://login.authsettings-vendor.example",
          "sso_login_domain" => "authsettings-customer.example",
          "oauth2_client_id" => "test_client_id",
          "oauth2_client_secret" => "",
          "oauth2_authorize_url" => "https://login.authsettings-vendor.example/authorize",
          "oauth2_token_url" => "https://login.authsettings-vendor.example/token",
          "oauth2_user_info_url" => "https://login.authsettings-vendor.example/userinfo"
        }
      })
      |> render_submit()

      {:ok, updated_organization} = Accounts.get_organization_by_id(organization.id)
      assert updated_organization.sso_default_role == "viewer"
      assert Accounts.sso_default_role(updated_organization) == "viewer"
    end

    test "turns off automatic enrollment and enforcement when switching to an unverified custom provider", %{
      conn: conn,
      account: account,
      organization: organization,
      user: user
    } do
      {:ok, _organization} =
        Accounts.update_organization(organization, %{
          sso_provider: :google,
          sso_organization_id: "authsettings-customer.example",
          sso_enforced: true,
          sso_automatic_enrollment: true
        })

      conn =
        put_session(
          conn,
          :user_token,
          Accounts.generate_user_session_token(user, %{
            auth_method: :google,
            provider_organization_id: "authsettings-customer.example"
          })
        )

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")
      render_hook(lv, "select_provider", %{"value" => ["oauth2"]})

      assert has_element?(lv, ~s([data-testid="sso-automatic-enrollment-toggle"][data-disabled]))
      assert has_element?(lv, ~s([data-testid="sso-enforced-toggle"][data-disabled]))

      lv
      |> form("#sso-form", %{
        "sso" => %{
          "oauth2_site" => "https://login.authsettings-vendor.example",
          "sso_login_domain" => "",
          "oauth2_client_id" => "test_client_id",
          "oauth2_client_secret" => "test_client_secret",
          "oauth2_authorize_url" => "https://login.authsettings-vendor.example/authorize",
          "oauth2_token_url" => "https://login.authsettings-vendor.example/token",
          "oauth2_user_info_url" => "https://login.authsettings-vendor.example/userinfo"
        }
      })
      |> render_submit()

      {:ok, updated_organization} = Accounts.get_organization_by_id(organization.id)
      assert updated_organization.sso_provider == :oauth2
      refute updated_organization.sso_automatic_enrollment
      refute updated_organization.sso_enforced
    end
  end

  describe "SCIM provisioning" do
    test "shows the empty-state message when no tokens exist", %{conn: conn, account: account} do
      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/settings/authentication")
      assert html =~ "No SCIM tokens yet"
    end

    test "generates a token, reveals it in the modal, and lists it in the table", %{
      conn: conn,
      account: account,
      organization: org
    } do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      html = render_submit(lv, "generate_scim_token", %{"scim_token" => %{"name" => "okta"}})

      assert html =~ ~s(data-part="modal-message")
      assert html =~ ~s(data-part="title">)
      assert html =~ "Token created"
      assert html =~ ~s(data-part="subtitle">)
      assert html =~ "will not be shown again"
      assert html =~ "tuist_scim_"
      assert html =~ ~s(id="new-scim-token")
      document = Floki.parse_fragment!(html)
      plaintext_token = document |> Floki.find("#new-scim-token") |> Floki.text()
      assert Floki.attribute(document, "#copy-scim-token-button", "data-clipboard-value") == [plaintext_token]
      assert Floki.attribute(document, "#copy-scim-token-button", "type") == ["button"]
      assert html =~ ~s(aria-label="Revoke token")
      assert html =~ "icon-tabler-trash"
      refute html =~ "No SCIM tokens yet"

      [token] = SCIM.list_tokens(org)
      assert token.name == "okta"
      assert html =~ "okta"
    end

    test "rejects empty token name", %{conn: conn, account: account, organization: org} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      html = render_submit(lv, "generate_scim_token", %{"scim_token" => %{"name" => "  "}})

      assert html =~ "Token name is required"
      assert SCIM.list_tokens(org) == []
    end

    test "dismissing the modal clears the revealed plaintext", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_submit(lv, "generate_scim_token", %{"scim_token" => %{"name" => "okta"}})

      html = render_hook(lv, "dismiss_scim_token")
      refute html =~ "Token created"
      refute html =~ "tuist_scim_"
    end

    test "open_change reset clears any leftover plaintext", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      render_submit(lv, "generate_scim_token", %{"scim_token" => %{"name" => "okta"}})

      html = render_hook(lv, "scim_modal_open_change", %{"open" => false})
      refute html =~ "tuist_scim_"
    end

    test "revokes a token", %{conn: conn, account: account, organization: org} do
      {:ok, {token, _plaintext}} = SCIM.create_token(org, %{name: "to-revoke"})

      {:ok, lv, html} = live(conn, ~p"/#{account.name}/settings/authentication")
      assert html =~ "to-revoke"

      html = render_hook(lv, "revoke_scim_token", %{"id" => token.id})
      refute html =~ "SCIM token revoked."
      refute html =~ "to-revoke"
      assert SCIM.list_tokens(org) == []
    end

    test "does not revoke a token from another organization", %{conn: conn, account: account} do
      other_org = AccountsFixtures.organization_fixture()
      {:ok, {other_token, _plaintext}} = SCIM.create_token(other_org, %{name: "other-org-token"})

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/authentication")

      html = render_hook(lv, "revoke_scim_token", %{"id" => other_token.id})
      assert html =~ "Token not found."
      assert [%{id: token_id}] = SCIM.list_tokens(other_org)
      assert token_id == other_token.id
    end
  end
end
