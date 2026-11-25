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
