defmodule TuistWeb.UserPasskeyControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import Bitwise
  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Accounts
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserPasskey
  alias Tuist.Accounts.UserToken
  alias Tuist.Accounts.Workers.SecurityNotificationWorker
  alias Tuist.Environment
  alias Tuist.OAuth2.SSOClient
  alias Tuist.Repo
  alias Tuist.Time
  alias TuistWeb.RateLimit.Auth

  # authenticatorData flags (WebAuthn §6.1)
  @user_present 0x01
  @user_verified 0x04
  @backup_eligible 0x08
  @backed_up 0x10
  @attested_credential 0x40

  setup do
    current = DateTime.truncate(DateTime.utc_now(), :second)
    stub(Time, :utc_now, fn -> current end)
    stub(Auth, :hit, fn _ -> {:allow, 1} end)
    stub(Auth, :hit_user, fn _ -> {:allow, 1} end)
    %{user: user_fixture(preload: [:account]), now: current}
  end

  test "registration and credential bookmarks work after unlinking", %{user: user} do
    signed_in = login(user)
    user.account |> Ecto.Changeset.change(user_id: nil) |> Repo.update!()
    registered = register(signed_in, authenticator(), "Laptop")
    assert redirected_to(registered) == ~p"/users/settings/security"

    for path <- [~p"/users/settings/passkeys", ~p"/users/settings/mfa"] do
      assert registered |> recycle() |> get(path) |> redirected_to() == ~p"/users/settings/security"
    end
  end

  test "a registered passkey signs in without a password and satisfies MFA", %{user: user, now: now} do
    authenticator = authenticator()
    registered = register(login(user), authenticator, "MacBook")

    assert redirected_to(registered) == ~p"/#{user.account.name}/settings/authentication"
    assert_enqueued(worker: SecurityNotificationWorker, args: %{user_id: user.id, event: "passkey_added"})

    assert [%UserPasskey{name: "MacBook", backup_eligible: true, transports: ["hybrid", "internal"]}] =
             UserPasskey.list(user)

    assert Phoenix.Flash.get(registered.assigns.flash, :info) == "Passkey added."

    authentication =
      registered |> recycle() |> get(~p"/#{user.account.name}/settings/authentication") |> html_response(200)

    assert authentication =~ "Passkey added."

    assert registered |> recycle() |> get(~p"/users/settings/passkeys") |> redirected_to() ==
             ~p"/#{user.account.name}/settings/authentication"

    document = Floki.parse_document!(authentication)

    assert document |> Floki.find("#passkey-list th") |> Enum.map(&Floki.text/1) ==
             ["Name", "Created", "Last used", ""]

    assert Floki.text(Floki.find(document, "#passkey-list")) =~ "MacBook"
    assert Floki.find(document, "#passkey-actions-#{hd(UserPasskey.list(user)).id}[aria-label='Actions']") != []

    assert Floki.find(
             document,
             "[phx-click='open-security-modal'][phx-value-id='rename-passkey-#{hd(UserPasskey.list(user)).id}']"
           ) != []

    assert Floki.find(
             document,
             "[phx-click='open-security-modal'][phx-value-id='remove-passkey-#{hd(UserPasskey.list(user)).id}']"
           ) != []

    assert Floki.find(
             document,
             "form[action='/users/settings/passkeys/#{hd(UserPasskey.list(user)).id}/delete'] input[name='confirm'][value='true']"
           ) != []

    refute authentication =~ "Manage passkeys"

    settings = registered |> recycle() |> get(~p"/#{user.account.name}/settings/passkeys") |> html_response(200)
    assert settings =~ "Passkey added."
    assert settings =~ "MacBook"
    assert settings =~ "Sign in without a password."
    assert settings =~ "Never used"
    refute settings =~ "mfa-enrollment"
    refute UserMFA.enabled?(user)

    settings =
      registered |> recycle() |> get(~p"/#{user.account.name}/settings/two-factor-authentication") |> html_response(200)

    refute settings =~ "passkey-list"
    refute settings =~ "MacBook"

    # Enabling the authenticator app afterwards must not make passkey sign-in
    # ask for a code: a user-verified passkey is already multi-factor.
    enable_mfa(user, now)

    {options_conn, options} = authentication_options(build_conn(), ~p"/users/log_in/passkey/options")
    assert options["publicKey"]["allowCredentials"] == []
    assert options["publicKey"]["userVerification"] == "required"

    # Repeated requests must not invalidate an earlier challenge.
    {options_conn, _later} = authentication_options(options_conn, ~p"/users/log_in/passkey/options")

    assertion = sign_assertion(authenticator, options, user_handle(user))
    signed_in = options_conn |> recycle() |> post(~p"/users/log_in/passkey", assertion)

    assert redirected_to(signed_in) == ~p"/#{user.account.name}/projects"
    session = Accounts.get_user_session(get_session(signed_in, :user_token))
    assert session.user_id == user.id
    assert session.auth_provider == "passkey"
    assert session.mfa_verified_at

    settings = signed_in |> recycle() |> get(~p"/#{user.account.name}/settings/passkeys") |> html_response(200)
    assert settings =~ Calendar.strftime(now, "%Y-%m-%d %H:%M UTC")
    refute settings =~ "Never used"

    # Presenting the same ceremony token and assertion again must not create
    # another session.
    replayed = options_conn |> recycle() |> post(~p"/users/log_in/passkey", assertion)
    assert redirected_to(replayed) == ~p"/users/log_in"
    refute get_session(replayed, :user_token)
  end

  test "sign-in rejects assertions that are not user-verified, regress the counter, or forge backup state",
       %{user: user} do
    authenticator = authenticator(sign_count: 5)
    register(login(user), authenticator, "Security key")

    for {flags, sign_count} <- [
          {@user_present ||| @backup_eligible, 6},
          {@user_present ||| @user_verified ||| @backup_eligible, 4},
          {@user_present ||| @user_verified ||| @backed_up, 6},
          # Backup eligibility is fixed at registration and must not change.
          {@user_present ||| @user_verified, 6}
        ] do
      {conn, options} = authentication_options(build_conn(), ~p"/users/log_in/passkey/options")

      assertion =
        sign_assertion(authenticator, options, user_handle(user), flags: flags, sign_count: sign_count)

      rejected = conn |> recycle() |> post(~p"/users/log_in/passkey", assertion)

      assert redirected_to(rejected) == ~p"/users/log_in"
      refute get_session(rejected, :user_token)
    end

    # The user handle must belong to the credential's user.
    {conn, options} = authentication_options(build_conn(), ~p"/users/log_in/passkey/options")
    assertion = sign_assertion(authenticator, options, :crypto.strong_rand_bytes(32), sign_count: 6)
    refute conn |> recycle() |> post(~p"/users/log_in/passkey", assertion) |> get_session(:user_token)

    {conn, options} = authentication_options(build_conn(), ~p"/users/log_in/passkey/options")
    assertion = sign_assertion(authenticator, options, user_handle(user), sign_count: 6)
    assert conn |> recycle() |> post(~p"/users/log_in/passkey", assertion) |> get_session(:user_token)
  end

  test "passkey sign-in is refused once its address used up its sign-ins", %{user: user} do
    authenticator = authenticator()
    register(login(user), authenticator, "MacBook")
    {conn, options} = authentication_options(build_conn(), ~p"/users/log_in/passkey/options")
    assertion = sign_assertion(authenticator, options, user_handle(user))

    stub(Auth, :hit, fn conn -> call_original(Auth, :hit, [conn]) end)
    for _ <- 1..10, do: assert({:allow, _} = Auth.hit(conn))

    refute conn |> recycle() |> post(~p"/users/log_in/passkey", assertion) |> get_session(:user_token)

    # The same assertion from another address shows that only the limit refused it.
    assert %{recycle(conn) | remote_ip: {198, 51, 100, 7}}
           |> post(~p"/users/log_in/passkey", assertion)
           |> get_session(:user_token)
  end

  test "a passkey completes the MFA challenge only for the challenged user", %{user: user, now: now} do
    authenticator = authenticator()
    register(login(user), authenticator, "MacBook")
    other_user = user_fixture()
    other_authenticator = authenticator()
    register(login(other_user), other_authenticator, "Other")
    enable_mfa(user, now)

    pending = login(user)
    assert redirected_to(pending) == ~p"/users/mfa"
    assert pending |> recycle() |> get(~p"/users/mfa") |> html_response(200) =~ "Use a passkey"

    # MFA passkey options require a pending challenge in this browser.
    assert build_conn() |> post(~p"/users/mfa/passkey/options") |> json_response(404)

    {conn, options} = authentication_options(pending, ~p"/users/mfa/passkey/options")
    assert [%{"id" => allowed}] = options["publicKey"]["allowCredentials"]
    assert Base.url_decode64!(allowed, padding: false) == authenticator.credential_id

    other = sign_assertion(other_authenticator, options, user_handle(other_user))
    rejected = conn |> recycle() |> post(~p"/users/mfa", other)
    assert html_response(rejected, 401) =~ "passkey could not be verified"

    # A rejected passkey is not a code guess, so it must not count toward
    # locking the authenticator app.
    expired_token = %{other | "challenge_token" => "not-a-token"}
    assert rejected |> recycle() |> post(~p"/users/mfa", expired_token) |> html_response(401)
    assert Repo.get_by!(UserMFA, user_id: user.id).failed_attempts == 0

    # A ceremony token issued for passwordless sign-in cannot answer the
    # MFA challenge.
    {conn, sign_in_options} = authentication_options(rejected, ~p"/users/log_in/passkey/options")
    wrong_ceremony = sign_assertion(authenticator, sign_in_options, user_handle(user))
    assert conn |> recycle() |> post(~p"/users/mfa", wrong_ceremony) |> html_response(401)

    {conn, options} = authentication_options(conn, ~p"/users/mfa/passkey/options")

    verified =
      conn |> recycle() |> post(~p"/users/mfa", sign_assertion(authenticator, options, user_handle(user)))

    session = Accounts.get_user_session(get_session(verified, :user_token))
    assert session.user_id == user.id
    assert session.auth_provider == "password"
    assert session.mfa_verified_at
  end

  test "changing passkeys requires a fresh sign-in and removal revokes other sessions", %{user: user, now: now} do
    authenticator = authenticator()
    current = login(user)
    register(current, authenticator, "MacBook")
    assert_enqueued(worker: SecurityNotificationWorker, args: %{user_id: user.id, event: "passkey_added"})
    other_browser = login(user)
    [passkey] = UserPasskey.list(user)

    stub(Time, :utc_now, fn -> DateTime.add(now, 301) end)

    settings = current |> recycle() |> get(~p"/#{user.account.name}/settings/authentication") |> html_response(200)
    document = Floki.parse_document!(settings)
    assert Floki.text(Floki.find(document, "#passkey-list")) =~ "MacBook"
    assert Floki.find(document, "#passkey-list button") == []

    # The refusal comes before the browser ceremony, so no unusable
    # credential is saved in the user's password manager.
    stale_options = current |> recycle() |> post(~p"/users/settings/passkeys/options")
    assert json_response(stale_options, 403)["error"] =~ "Sign in again"
    assert json_response(stale_options, 403)["reauthenticate"]

    stale = current |> recycle() |> post(~p"/users/settings/passkeys/#{passkey.id}/delete", %{"confirm" => "true"})
    assert Phoenix.Flash.get(stale.assigns.flash, :error) =~ "Sign in again"
    assert [_] = UserPasskey.list(user)

    stub(Time, :utc_now, fn -> now end)
    mfa = enable_mfa(user, now)

    fresh =
      user
      |> login()
      |> recycle()
      |> post(~p"/users/mfa", %{"mfa_code" => NimbleTOTP.verification_code(mfa.secret, time: DateTime.to_unix(now))})

    removed = fresh |> recycle() |> post(~p"/users/settings/passkeys/#{passkey.id}/delete", %{"confirm" => "true"})

    assert redirected_to(removed) == ~p"/users/settings/passkeys"
    assert UserPasskey.list(user) == []
    assert UserMFA.enabled?(user)
    assert_enqueued(worker: SecurityNotificationWorker, args: %{user_id: user.id, event: "passkey_removed"})
    refute Accounts.get_user_by_session_token(get_session(other_browser, :user_token))
    assert Accounts.get_user_by_session_token(get_session(removed, :user_token)).id == user.id
  end

  test "renaming is scoped to the signed-in user and requires a recent session", %{user: user, now: now} do
    current = register(login(user), authenticator(), "Original")
    other_user = user_fixture()
    other_browser = register(login(other_user), authenticator(), "Other")
    [passkey] = UserPasskey.list(user)
    [other_passkey] = UserPasskey.list(other_user)
    token = get_session(current, :user_token)

    renamed =
      current
      |> recycle()
      |> post(~p"/users/settings/passkeys/#{passkey.id}/rename", %{"name" => "  My vault  "})

    assert redirected_to(renamed) == ~p"/users/settings/passkeys"
    assert Phoenix.Flash.get(renamed.assigns.flash, :info) == "Passkey renamed."
    assert Repo.get!(UserPasskey, passkey.id).name == "My vault"
    assert get_session(renamed, :user_token) == token
    assert Accounts.get_user_by_session_token(get_session(other_browser, :user_token))
    refute_enqueued(worker: SecurityNotificationWorker, args: %{user_id: user.id, event: "passkey_removed"})

    for {name, expected} <- [{"   ", "Passkey"}, {String.duplicate("é", 65), String.duplicate("é", 64)}] do
      renamed |> recycle() |> post(~p"/users/settings/passkeys/#{passkey.id}/rename", %{"name" => name})
      assert Repo.get!(UserPasskey, passkey.id).name == expected
    end

    rejected =
      renamed
      |> recycle()
      |> post(~p"/users/settings/passkeys/#{other_passkey.id}/rename", %{"name" => "Not mine"})

    assert redirected_to(rejected) == ~p"/users/settings/passkeys"
    assert Phoenix.Flash.get(rejected.assigns.flash, :error)
    assert Repo.get!(UserPasskey, other_passkey.id).name == "Other"

    stub(Time, :utc_now, fn -> DateTime.add(now, 301) end)

    stale =
      renamed
      |> recycle()
      |> post(~p"/users/settings/passkeys/#{passkey.id}/rename", %{"name" => "Stale"})

    assert Phoenix.Flash.get(stale.assigns.flash, :error) =~ "Sign in again"
    assert Repo.get!(UserPasskey, passkey.id).name == String.duplicate("é", 64)
  end

  test "stale passkey pages offer reauthentication without exposing mutation forms", %{user: user, now: now} do
    current = register(login(user), authenticator(), "My vault")
    [passkey] = UserPasskey.list(user)
    stub(Time, :utc_now, fn -> DateTime.add(now, 301) end)

    for path <- [
          ~p"/#{user.account.name}/settings/passkeys",
          ~p"/users/settings/passkeys/new",
          ~p"/users/settings/passkeys/#{passkey.id}/delete"
        ] do
      document = current |> recycle() |> get(path) |> html_response(200) |> Floki.parse_document!()
      assert Floki.text(document) =~ "Confirm it's you"
      assert Floki.find(document, "[data-part='terms-notice']") == []
      assert Floki.find(document, "#passkey-add, #confirm-passkey-removal, form[action$='/rename']") == []
      assert Floki.find(document, "a[href='#{~p"/users/reauthenticate?#{%{return_to: path}}"}']") != []
      assert UserPasskey.list(user) == [passkey]
    end
  end

  test "removal confirmation and cancel are read-only and scoped to the signed-in user", %{user: user} do
    current = register(login(user), authenticator(), "My vault")
    other_browser = login(user)
    [passkey] = UserPasskey.list(user)
    token = get_session(current, :user_token)

    confirmation = current |> recycle() |> get(~p"/users/settings/passkeys/#{passkey.id}/delete")
    html = html_response(confirmation, 200)
    assert html =~ "My vault"
    assert html =~ "Your other sessions will be signed out"
    assert html =~ "This is your last passkey"
    assert html =~ "password reset"
    assert html =~ "saved credential will remain"
    document = Floki.parse_document!(html)
    assert Floki.find(document, "#sso-link #user-security-settings #confirm-passkey-removal") != []
    assert Floki.find(document, ".layout__content") == []
    assert Floki.attribute(document, "#cancel-passkey-removal", "href") == [~p"/users/settings/passkeys"]
    assert Floki.attribute(document, "form input[name=confirm]", "value") == ["true"]
    assert Floki.attribute(document, "form", "action") == [~p"/users/settings/passkeys/#{passkey.id}/delete"]

    canceled = confirmation |> recycle() |> get(~p"/#{user.account.name}/settings/passkeys")
    assert html_response(canceled, 200) =~ "My vault"
    assert Repo.get!(UserPasskey, passkey.id) == passkey
    assert get_session(canceled, :user_token) == token
    assert Accounts.get_user_by_session_token(get_session(other_browser, :user_token))
    refute_enqueued(worker: SecurityNotificationWorker, args: %{user_id: user.id, event: "passkey_removed"})

    unconfirmed = current |> recycle() |> post(~p"/users/settings/passkeys/#{passkey.id}/delete")
    assert redirected_to(unconfirmed) == ~p"/users/settings/passkeys/#{passkey.id}/delete"
    assert Repo.get!(UserPasskey, passkey.id) == passkey

    other_user = user_fixture()
    stranger = login(other_user)
    assert stranger |> recycle() |> get(~p"/users/settings/passkeys/#{passkey.id}/delete") |> response(404)

    denied = stranger |> recycle() |> post(~p"/users/settings/passkeys/#{passkey.id}/delete", %{"confirm" => "true"})
    assert redirected_to(denied) == ~p"/users/settings/passkeys"
    assert Repo.get!(UserPasskey, passkey.id) == passkey
  end

  test "passkeys are unavailable when email authentication is disabled", %{user: user, now: now} do
    authenticator = authenticator()
    signed_in = login(user)
    register(signed_in, authenticator, "MacBook")
    assert build_conn() |> get(~p"/users/log_in") |> html_response(200) =~ "passkey-login"

    document =
      signed_in |> recycle() |> get(~p"/users/settings/passkeys/new") |> html_response(200) |> Floki.parse_document!()

    assert Floki.find(document, "#sso-link #user-security-settings #passkey-registration") != []
    assert Floki.find(document, ".layout__content") == []
    stub(Environment, :email_auth_enabled?, fn -> false end)

    refute build_conn() |> get(~p"/users/log_in") |> html_response(200) =~ "passkey-login"

    refute signed_in
           |> recycle()
           |> get(~p"/#{user.account.name}/settings/two-factor-authentication")
           |> html_response(200) =~ "Add a passkey"

    assert build_conn() |> post(~p"/users/log_in/passkey/options") |> response(404)
    assert signed_in |> recycle() |> get(~p"/users/settings/passkeys") |> response(404)
    assert signed_in |> recycle() |> post(~p"/users/settings/passkeys/options") |> response(404)

    stub(Environment, :email_auth_enabled?, fn -> true end)
    enable_mfa(user, now)
    pending = login(user)
    assert redirected_to(pending) == ~p"/users/mfa"
    {_conn, mfa_options} = authentication_options(pending, ~p"/users/mfa/passkey/options")
    stub(Environment, :email_auth_enabled?, fn -> false end)

    assert pending |> recycle() |> post(~p"/users/mfa/passkey/options") |> response(404)

    # A ceremony token issued while passkeys were enabled no longer answers
    # the MFA challenge.
    mfa_assertion = sign_assertion(authenticator, mfa_options, user_handle(user))
    rejected = pending |> recycle() |> post(~p"/users/mfa", mfa_assertion)
    assert html_response(rejected, 401) =~ "passkey could not be verified"
    refute get_session(rejected, :user_token)

    assertion = %{
      "challenge_token" => "",
      "credential_id" => encode(authenticator.credential_id),
      "user_handle" => encode(user_handle(user))
    }

    refute build_conn() |> post(~p"/users/log_in/passkey", assertion) |> get_session(:user_token)
  end

  describe "when an organization requires two-factor authentication" do
    setup %{user: user} do
      organization = organization_fixture(creator: user, preload: [:account])
      {:ok, organization} = Accounts.update_organization_mfa_requirement(organization, ~U[2020-01-01 00:00:00Z])
      %{organization: organization}
    end

    test "a password sign-in asks for the passkey instead of an authenticator app", %{
      user: user,
      organization: organization
    } do
      authenticator = authenticator()
      user |> login() |> register(authenticator, "MacBook")

      pending = login(user)
      assert redirected_to(pending) == ~p"/users/mfa"
      refute get_session(pending, :user_token)

      page = pending |> recycle() |> get(~p"/users/mfa") |> html_response(200)
      assert page =~ "Use your passkey to finish signing in"
      assert page =~ "mfa-passkey"
      refute page =~ "mfa-code"

      {conn, options} = authentication_options(pending, ~p"/users/mfa/passkey/options")
      verified = conn |> recycle() |> post(~p"/users/mfa", sign_assertion(authenticator, options, user_handle(user)))
      session = Accounts.get_user_session(get_session(verified, :user_token))
      assert session.mfa_verified_at

      assert verified |> recycle() |> get(~p"/#{organization.account.name}/projects") |> html_response(200)
    end

    test "someone who can't use their passkey signs in without a second factor", %{user: user} do
      user |> login() |> register(authenticator(), "MacBook")

      skipped = user |> login() |> recycle() |> post(~p"/users/mfa/skip")
      session = Accounts.get_user_session(get_session(skipped, :user_token))
      assert session.user_id == user.id
      refute session.mfa_verified_at
    end

    test "the passkey can't be skipped once an authenticator app is enrolled", %{user: user, now: now} do
      user |> login() |> register(authenticator(), "MacBook")
      enable_mfa(user, now)

      pending = login(user)
      refused = pending |> recycle() |> post(~p"/users/mfa/skip")
      assert html_response(refused, 401)
      refute get_session(refused, :user_token)
      assert UserMFA.get_challenge(get_session(pending, :pending_mfa))
    end

    test "a password alone can't change a passkey user's factors to satisfy the organization", %{
      user: user,
      organization: organization
    } do
      authenticator = authenticator()
      user |> login() |> register(authenticator, "MacBook")
      [passkey] = UserPasskey.list(user)

      # Someone who knows only the password signs in and skips the passkey.
      password_only = user |> login() |> recycle() |> post(~p"/users/mfa/skip")
      assert get_session(password_only, :user_token)

      assert password_only |> recycle() |> post(~p"/users/settings/mfa/enroll") |> html_response(403)
      refute Repo.get_by(UserMFA, user_id: user.id)
      assert password_only |> recycle() |> post(~p"/users/settings/passkeys/options") |> json_response(403)

      password_only
      |> recycle()
      |> post(~p"/users/settings/passkeys/#{passkey.id}/delete", %{"confirm" => "true"})

      assert UserPasskey.list(user) == [passkey]

      # Confirming with the password doesn't help, and the page doesn't offer it.
      confirm = password_only |> recycle() |> get(~p"/users/reauthenticate") |> html_response(200)
      refute confirm =~ "reauthenticate-password"
      assert confirm =~ "reauthenticate-passkey"

      refused = password_only |> recycle() |> post(~p"/users/reauthenticate", %{"password" => valid_user_password()})
      assert html_response(refused, 401) =~ "Use your passkey to continue."

      assert password_only |> recycle() |> get(~p"/#{organization.account.name}/projects") |> redirected_to() =~
               "/users/reauthenticate"

      # Confirming with the passkey makes the session able to set up an app.
      {conn, options} = authentication_options(password_only, ~p"/users/reauthenticate/passkey/options")

      confirmed =
        conn |> recycle() |> post(~p"/users/reauthenticate", sign_assertion(authenticator, options, user_handle(user)))

      assert confirmed |> recycle() |> post(~p"/users/settings/mfa/enroll") |> html_response(200) =~ "mfa-setup-key"
    end

    test "a sign-in through the provider of an organization that enforces SSO isn't asked for the passkey", %{
      user: user,
      organization: organization
    } do
      user |> login() |> register(authenticator(), "MacBook")

      organization
      |> Ecto.Changeset.change(sso_enforced: true, sso_provider: :google, sso_organization_id: "passkeys.example")
      |> Repo.update!()

      refute UserMFA.challenge_required?(user, %{auth_method: :google, provider_organization_id: "passkeys.example"})
      assert UserMFA.challenge_required?(user, %{auth_method: :google, provider_organization_id: "other.example"})
      assert UserMFA.challenge_required?(user, %{})
    end

    test "a session that passed no second factor confirms it with the passkey in place", %{
      user: user,
      organization: organization
    } do
      authenticator = authenticator()
      user |> login() |> register(authenticator, "MacBook")
      path = ~p"/#{organization.account.name}/projects"

      # A session that skipped the passkey at sign-in.
      blocked = user |> login() |> recycle() |> post(~p"/users/mfa/skip") |> recycle() |> get(path)
      confirm_path = ~p"/users/reauthenticate?#{%{return_to: path, mfa: "true"}}"
      assert redirected_to(blocked) == confirm_path

      page = blocked |> recycle() |> get(confirm_path) |> html_response(200)
      assert page =~ "reauthenticate-passkey"
      refute page =~ "reauthenticate-password"

      # A password can't stand in for the second factor, and a ceremony token
      # issued for passwordless sign-in can't confirm this session.
      password = blocked |> recycle() |> post(confirm_path, %{"password" => valid_user_password()})
      assert html_response(password, 401)

      {_signed_out, sign_in_options} = authentication_options(build_conn(), ~p"/users/log_in/passkey/options")
      wrong_ceremony = sign_assertion(authenticator, sign_in_options, user_handle(user))
      assert blocked |> recycle() |> post(confirm_path, wrong_ceremony) |> html_response(401)

      # Nor can one issued to confirm another session of the same user.
      other_browser = user |> login() |> recycle() |> post(~p"/users/mfa/skip")
      {_other, other_options} = authentication_options(other_browser, ~p"/users/reauthenticate/passkey/options")
      other_session = sign_assertion(authenticator, other_options, user_handle(user))
      assert blocked |> recycle() |> post(confirm_path, other_session) |> html_response(401)

      {conn, options} = authentication_options(blocked, ~p"/users/reauthenticate/passkey/options")
      confirmed = conn |> recycle() |> post(confirm_path, sign_assertion(authenticator, options, user_handle(user)))
      assert redirected_to(confirmed) == path
      assert Accounts.get_user_session(get_session(confirmed, :user_token)).mfa_verified_at
      assert confirmed |> recycle() |> get(path) |> html_response(200)
    end
  end

  test "a password sign-in by a passkey user isn't challenged when no organization requires it", %{user: user} do
    user |> login() |> register(authenticator(), "MacBook")
    assert user |> login() |> get_session(:user_token)
  end

  describe "an account an organization's SCIM created" do
    setup do
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :skip_email_confirmation?, fn -> false end)
      stub(Environment, :sso_require_login_domain_verification?, fn -> true end)
      :ok
    end

    for claim <- [:google, :password_reset] do
      test "stops accepting the organization's passkey once the owner claims it through #{claim}" do
        %{user: user, organization: organization} = provisioned = provisioned_user()
        planted = authenticator()
        organization_browser = sso_sign_in(provisioned)
        planted_browser = register(organization_browser, planted, "Planted")
        assert [%UserPasskey{name: "Planted"}] = UserPasskey.list(user)
        planted_handle = user_handle(user)
        {:ok, _} = Tuist.SCIM.deactivate_user(organization, user.id)

        # Until someone claims it, the account is the organization's to use.
        assert user.id == passkey_session(planted, planted_handle).user_id

        owner_browser = claim(unquote(claim), user)
        assert get_session(owner_browser, :user_token)

        refute passkey_session(planted, planted_handle)
        refute Accounts.get_user_session(get_session(planted_browser, :user_token))

        # The owner's own passkey is theirs to keep, through later proofs too.
        own = authenticator()
        register(owner_browser, own, "Own")
        claim(unquote(claim), user)
        assert [%UserPasskey{name: "Own"}] = UserPasskey.list(user)
        session = passkey_session(own, user_handle(user))
        assert session.user_id == user.id
        assert session.mfa_verified_at
      end

      test "doesn't ask the owner who claims it through #{claim} for the organization's authenticator app" do
        %{user: user} = provisioned = provisioned_user()
        provisioned |> sso_sign_in() |> enroll_app()
        assert UserMFA.enabled?(user)

        owner_browser = claim(unquote(claim), user)
        assert get_session(owner_browser, :user_token)
        refute UserMFA.enabled?(user)

        # The owner's own app is theirs to keep, and later sign-ins ask for it.
        enroll_app(owner_browser)
        challenged = claim(unquote(claim), user)
        assert redirected_to(challenged) == ~p"/users/mfa"
        refute get_session(challenged, :user_token)
        assert UserMFA.enabled?(user)
      end
    end
  end

  defp enroll_app(browser) do
    enrollment = browser |> recycle() |> post(~p"/users/settings/mfa/enroll")
    document = enrollment |> html_response(200) |> Floki.parse_document!()
    [key] = Floki.attribute(document, "#mfa-setup-key", "value")
    code = key |> String.replace(" ", "") |> Base.decode32!(padding: false) |> NimbleTOTP.verification_code()
    confirmed = enrollment |> recycle() |> post(~p"/users/settings/mfa/confirm", %{"mfa_code" => code})
    assert html_response(confirmed, 200)
    confirmed
  end

  defp provisioned_user do
    unique = System.unique_integer([:positive])
    issuer = "https://login.passkey-vendor-#{unique}.example"

    organization =
      organization_fixture(
        sso_provider: :oauth2,
        sso_organization_id: issuer,
        oauth2_client_id: UUIDv7.generate(),
        oauth2_client_secret: UUIDv7.generate(),
        oauth2_authorize_url: issuer <> "/authorize",
        oauth2_token_url: issuer <> "/token",
        oauth2_user_info_url: issuer <> "/userinfo"
      )

    {:ok, user} = Tuist.SCIM.provision_user(organization, %{user_name: "victim-#{unique}@corp.example"})
    %{user: user, organization: organization}
  end

  defp sso_sign_in(%{user: user, organization: organization}) do
    expect(SSOClient, :exchange_token, fn _, "auth-code", _, _, _ -> {:ok, %{"access_token" => "access-token"}} end)
    expect(SSOClient, :fetch_userinfo, fn _, "access-token" -> {:ok, %{"sub" => "x", "email" => user.email}} end)

    build_conn()
    |> init_test_session(%{
      sso_organization_id: organization.id,
      sso_state: "expected-state",
      sso_route_provider: :oauth2
    })
    |> get("/users/auth/oauth2/callback?code=auth-code&state=expected-state")
  end

  defp claim(:google, user) do
    auth = %Ueberauth.Auth{
      provider: :google,
      uid: "google-#{user.id}",
      info: %Ueberauth.Auth.Info{email: user.email},
      extra: %{raw_info: %{user: %{"hd" => nil, "email_verified" => true}}}
    }

    build_conn()
    |> Map.put(:secret_key_base, TuistWeb.Endpoint.config(:secret_key_base))
    |> init_test_session(%{})
    |> assign(:ueberauth_auth, auth)
    |> TuistWeb.AuthController.callback(%{})
  end

  defp claim(:password_reset, user) do
    password = "Owner StrongP@ss #{System.unique_integer([:positive])}"
    {token, user_token} = UserToken.build_email_token(Accounts.get_user_by_id(user.id), "reset_password")
    Repo.insert!(user_token)
    {:ok, _} = Accounts.reset_user_password(token, %{"password" => password})
    post(build_conn(), ~p"/users/log_in", %{"user" => %{"email" => user.email, "password" => password}})
  end

  # Signs in with a passkey on a new browser; nil when the sign-in is refused.
  defp passkey_session(authenticator, user_handle) do
    {conn, options} = authentication_options(build_conn(), ~p"/users/log_in/passkey/options")
    # Each passkey answers a challenge only once per second.
    Repo.update_all(UserPasskey, set: [last_challenge_issued_at: nil])

    signed_in =
      conn |> recycle() |> post(~p"/users/log_in/passkey", sign_assertion(authenticator, options, user_handle))

    if token = get_session(signed_in, :user_token), do: Accounts.get_user_session(token)
  end

  defp login(user) do
    post(build_conn(), ~p"/users/log_in", %{"user" => %{"email" => user.email, "password" => valid_user_password()}})
  end

  defp enable_mfa(user, now) do
    Repo.insert!(%UserMFA{
      user_id: user.id,
      secret: NimbleTOTP.secret(),
      enrollment_session_hash: :crypto.hash(:sha256, "enrollment"),
      enrollment_expires_at: now,
      confirmed_at: now
    })
  end

  test "passkeys created without a name get distinct labels and can be renamed", %{user: user} do
    conn = login(user)
    settings = conn |> recycle() |> get(~p"/users/settings/passkeys/new") |> html_response(200)
    assert settings =~ "Create a passkey"
    refute settings =~ ~s(id="passkey-name")

    conn = register(conn, authenticator(), nil)
    assert redirected_to(conn) == ~p"/#{user.account.name}/settings/authentication"
    assert [%UserPasskey{name: "Passkey"} = first] = UserPasskey.list(user)

    conn = register(conn, authenticator(), nil)
    assert Enum.sort(Enum.map(UserPasskey.list(user), & &1.name)) == ["Passkey", "Passkey 2"]

    conn |> recycle() |> post(~p"/users/settings/passkeys/#{first.id}/rename", %{"name" => "My vault"})
    assert Repo.get!(UserPasskey, first.id).name == "My vault"

    register(conn, authenticator(), nil)
    assert Enum.sort(Enum.map(UserPasskey.list(user), & &1.name)) == ["My vault", "Passkey", "Passkey 2"]
  end

  defp register(conn, authenticator, name) do
    options_conn = conn |> recycle() |> post(~p"/users/settings/passkeys/options")
    %{"publicKey" => options, "token" => token} = json_response(options_conn, 200)
    assert options["authenticatorSelection"]["userVerification"] == "required"

    params = %{
      "challenge_token" => token,
      "transports" => "hybrid,internal,unknown",
      "attestation_object" => encode(attestation_object(authenticator)),
      "client_data_json" => encode(client_data("webauthn.create", options["challenge"]))
    }

    params = if name, do: Map.put(params, "name", name), else: params

    options_conn
    |> recycle()
    |> post(~p"/users/settings/passkeys", params)
  end

  defp authentication_options(conn, path) do
    conn = conn |> recycle() |> post(path)
    {conn, json_response(conn, 200)}
  end

  defp user_handle(user) do
    Repo.one!(from passkey in UserPasskey, where: passkey.user_id == ^user.id, select: passkey.user_handle)
  end

  defp authenticator(opts \\ []) do
    {<<4, x::binary-size(32), y::binary-size(32)>>, private_key} = :crypto.generate_key(:ecdh, :prime256v1)

    %{
      credential_id: :crypto.strong_rand_bytes(16),
      private_key: private_key,
      cose_key: %{1 => 2, 3 => -7, -1 => 1, -2 => bytes(x), -3 => bytes(y)},
      sign_count: Keyword.get(opts, :sign_count, 0)
    }
  end

  defp attestation_object(authenticator) do
    flags = @user_present ||| @user_verified ||| @backup_eligible ||| @backed_up ||| @attested_credential
    credential_id = authenticator.credential_id

    attested =
      <<0::128, byte_size(credential_id)::16>> <> credential_id <> CBOR.encode(authenticator.cose_key)

    CBOR.encode(%{
      "fmt" => "none",
      "attStmt" => %{},
      "authData" => bytes(authenticator_data(flags, authenticator.sign_count) <> attested)
    })
  end

  defp sign_assertion(
         authenticator,
         %{"publicKey" => %{"challenge" => challenge}, "token" => token},
         user_handle,
         opts \\ []
       ) do
    flags = Keyword.get(opts, :flags, @user_present ||| @user_verified ||| @backup_eligible ||| @backed_up)
    authenticator_data = authenticator_data(flags, Keyword.get(opts, :sign_count, authenticator.sign_count))
    client_data_json = client_data("webauthn.get", challenge)
    signed = authenticator_data <> :crypto.hash(:sha256, client_data_json)

    %{
      "challenge_token" => token,
      "credential_id" => encode(authenticator.credential_id),
      "authenticator_data" => encode(authenticator_data),
      "client_data_json" => encode(client_data_json),
      "signature" => encode(:crypto.sign(:ecdsa, :sha256, signed, [authenticator.private_key, :prime256v1])),
      "user_handle" => encode(user_handle)
    }
  end

  defp authenticator_data(flags, sign_count) do
    :crypto.hash(:sha256, URI.parse(origin()).host) <> <<flags, sign_count::32>>
  end

  defp client_data(type, challenge) do
    JSON.encode!(%{"type" => type, "challenge" => challenge, "origin" => origin(), "crossOrigin" => false})
  end

  defp origin do
    uri = URI.parse(Environment.app_url(route_type: :app))
    URI.to_string(%URI{scheme: uri.scheme, host: uri.host, port: uri.port})
  end

  defp bytes(value), do: %CBOR.Tag{tag: :bytes, value: value}
  defp encode(value), do: Base.url_encode64(value, padding: false)
end
