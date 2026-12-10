defmodule TuistWeb.UserSessionControllerAuthOutcomeTest do
  # Not async: asserting on these records means lowering the global Logger
  # level, which is shared state. ExUnit runs sync tests after the async ones,
  # so nothing else is in flight while it is lowered.
  use TuistTestSupport.Cases.ConnCase, async: false
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures

  alias TuistWeb.RateLimit.Auth

  setup do
    # The login bucket is keyed by client address, which every test shares, so
    # earlier sign-in tests in the suite can exhaust it and log `rate_limited`.
    stub(Auth, :hit, fn _conn -> {:allow, 1} end)
    %{user: user_fixture(preload: [:account])}
  end

  describe "POST /users/log_in" do
    # Every outcome of a sign-in attempt redirects, a wrong password just as
    # much as a success, so the response status cannot tell them apart.
    # Reviewing authentication depends on the explicit outcome these assert.
    test "records a failed sign-in as an explicit outcome", %{conn: conn, user: user} do
      log =
        capture_info_log(fn ->
          post(conn, ~p"/users/log_in", %{
            "user" => %{"email" => user.email, "password" => "not-the-password"}
          })
        end)

      assert log =~ "authentication attempt"
      assert log =~ "auth_outcome=invalid_credentials"
    end

    test "records a successful sign-in as an explicit outcome", %{conn: conn, user: user} do
      log =
        capture_info_log(fn ->
          post(conn, ~p"/users/log_in", %{
            "user" => %{"email" => user.email, "password" => valid_user_password()}
          })
        end)

      assert log =~ "auth_outcome=success"
    end

    # A username spray (one attempt each against several accounts from one
    # address) shows up as distinct principals per client_address, without
    # logging the emails tried.
    test "records a distinct pseudonymous principal per username tried", %{conn: conn, user: user} do
      log =
        capture_info_log(fn ->
          for email <- [user.email, "ci-bot@example.com", "release-bot@example.com"] do
            post(conn, ~p"/users/log_in", %{"user" => %{"email" => email, "password" => "not-the-password"}})
          end
        end)

      principals = Regex.scan(~r/auth_principal=([0-9a-f]{16})/, log, capture: :all_but_first)
      assert principals |> List.flatten() |> Enum.uniq() |> length() == 3
      assert log =~ "client_address="
      refute log =~ "ci-bot@example.com"
      refute log =~ user.email
    end
  end

  describe "POST /users/log_in when rate limited" do
    # A spray that trips the rate limit still has to count per username.
    test "records the principal of a rate-limited attempt", %{conn: conn, user: user} do
      stub(Auth, :hit, fn _conn -> {:deny, 1} end)

      log =
        capture_info_log(fn ->
          post(conn, ~p"/users/log_in", %{"user" => %{"email" => user.email, "password" => "x"}})
        end)

      assert log =~ "auth_outcome=rate_limited"
      assert log =~ ~r/auth_principal=[0-9a-f]{16}/
    end
  end

  describe "POST /api/auth" do
    test "records the outcome, principal and address of a password attempt", %{conn: conn, user: user} do
      log =
        capture_info_log(fn ->
          conn
          |> put_req_header("content-type", "application/json")
          |> post("/api/auth", %{email: user.email, password: "not-the-password"})
        end)

      assert log =~ "auth_outcome=invalid_credentials"
      assert log =~ ~r/auth_principal=[0-9a-f]{16}/
      assert log =~ "client_address="
      refute log =~ user.email
    end
  end

  # Confirming a signed-in session makes it fresh enough to change SSH keys,
  # passkeys and authenticator apps, and a second-factor challenge finishes a
  # sign-in. A stolen session cookie can guess at both, so each attempt needs
  # the same attributed record as a password sign-in.
  describe "POST /users/reauthenticate" do
    setup %{user: user} do
      stub(Auth, :hit_user, fn _user_id -> {:allow, 1} end)
      %{signed_in: login(user)}
    end

    test "records a wrong password with its factor, user and address", %{signed_in: signed_in, user: user} do
      log =
        capture_info_log(fn ->
          signed_in |> recycle() |> post(~p"/users/reauthenticate", %{"password" => "not-the-password"})
        end)

      assert attempt(log, "reauthentication") =~ "auth_outcome=invalid_password"
      assert attempt(log, "reauthentication") =~ "auth_factor=password "
      assert_attributed(attempt(log, "reauthentication"), user)
      refute log =~ "not-the-password"
    end

    test "records a confirmation", %{signed_in: signed_in, user: user} do
      log =
        capture_info_log(fn ->
          signed_in |> recycle() |> post(~p"/users/reauthenticate", %{"password" => valid_user_password()})
        end)

      assert attempt(log, "reauthentication") =~ "auth_outcome=success"
      assert_attributed(attempt(log, "reauthentication"), user)
      refute log =~ valid_user_password()
    end

    test "records an attempt refused by the rate limit", %{signed_in: signed_in, user: user} do
      stub(Auth, :hit_user, fn _user_id -> {:deny, 10} end)

      log =
        capture_info_log(fn ->
          signed_in |> recycle() |> post(~p"/users/reauthenticate", %{"password" => valid_user_password()})
        end)

      assert attempt(log, "reauthentication") =~ "auth_outcome=rate_limited"
      assert_attributed(attempt(log, "reauthentication"), user)
    end

    test "records a passkey that could not be verified", %{signed_in: signed_in, user: user} do
      log =
        capture_info_log(fn ->
          signed_in
          |> recycle()
          |> post(~p"/users/reauthenticate", %{"credential_id" => "forged", "challenge_token" => "forged"})
        end)

      assert attempt(log, "reauthentication") =~ "auth_outcome=invalid_passkey"
      assert attempt(log, "reauthentication") =~ "auth_factor=passkey"
      assert_attributed(attempt(log, "reauthentication"), user)
    end

    test "records a wrong authenticator code after the right password", %{user: user} do
      {signed_in, _secret} = enroll(user)

      log =
        capture_info_log(fn ->
          signed_in
          |> recycle()
          |> post(~p"/users/reauthenticate", %{"password" => valid_user_password(), "mfa_code" => "000000"})
        end)

      assert attempt(log, "reauthentication") =~ "auth_outcome=invalid_code"
      assert attempt(log, "reauthentication") =~ "auth_factor=password_and_code"
      assert_attributed(attempt(log, "reauthentication"), user)
      refute log =~ "mfa_code"
    end
  end

  describe "POST /users/mfa" do
    test "records a failed second-factor challenge and attributes it to the challenged user", %{user: user} do
      enroll(user)
      pending = login(user)

      log =
        capture_info_log(fn ->
          pending |> recycle() |> post(~p"/users/mfa", %{"mfa_code" => "000000"})
        end)

      assert attempt(log, "mfa_challenge") =~ "auth_outcome=invalid_code"
      assert attempt(log, "mfa_challenge") =~ "auth_factor=code"
      assert_attributed(attempt(log, "mfa_challenge"), user)
    end

    test "records a passed second-factor challenge", %{user: user} do
      {_signed_in, secret} = enroll(user)
      pending = login(user)
      # The enrollment just used the current window's code.
      later = DateTime.add(DateTime.utc_now(), 60)
      stub(Tuist.Time, :utc_now, fn -> later end)

      log =
        capture_info_log(fn ->
          pending
          |> recycle()
          |> post(~p"/users/mfa", %{"mfa_code" => NimbleTOTP.verification_code(secret, time: later)})
        end)

      assert attempt(log, "mfa_challenge") =~ "auth_outcome=success"
      assert_attributed(attempt(log, "mfa_challenge"), user)
    end
  end

  describe "POST /users/mfa/skip" do
    test "records a refused skip once an authenticator app is enrolled", %{user: user} do
      enroll(user)
      pending = login(user)

      log = capture_info_log(fn -> pending |> recycle() |> post(~p"/users/mfa/skip") end)

      assert attempt(log, "mfa_skip") =~ "auth_outcome=factor_required"
      assert attempt(log, "mfa_skip") =~ "auth_factor=none"
      assert_attributed(attempt(log, "mfa_skip"), user)
    end
  end

  defp login(user) do
    post(build_conn(), ~p"/users/log_in", %{"user" => %{"email" => user.email, "password" => valid_user_password()}})
  end

  defp enroll(user) do
    enrollment = user |> login() |> recycle() |> post(~p"/users/settings/mfa/enroll")

    secret =
      enrollment
      |> html_response(200)
      |> Floki.parse_document!()
      |> Floki.attribute("#mfa-setup-key", "value")
      |> List.first()
      |> Base.decode32!(padding: false)

    confirmed =
      enrollment
      |> recycle()
      |> post(~p"/users/settings/mfa/confirm", %{"mfa_code" => NimbleTOTP.verification_code(secret)})

    {confirmed, secret}
  end

  # The one `authentication attempt` line of a step, or "" when none was logged.
  defp attempt(log, step) do
    log |> String.split("\n") |> Enum.find("", &(&1 =~ "auth_step=#{step} " and &1 =~ "authentication attempt"))
  end

  # Pulse attributes an attempt by these fields, the same ones a password
  # sign-in carries, and never by the email itself.
  defp assert_attributed(line, user) do
    assert line =~ "auth_principal=#{Tuist.ThreatIndicators.principal(user.email)}"
    assert line =~ "auth_user_id=#{user.id} "
    assert line =~ "client_address="
    refute line =~ user.email
  end

  defp capture_info_log(fun) do
    previous = Logger.level()
    Logger.configure(level: :info)

    try do
      ExUnit.CaptureLog.capture_log(fun)
    after
      Logger.configure(level: previous)
    end
  end
end
