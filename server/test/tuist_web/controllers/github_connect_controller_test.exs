defmodule TuistWeb.GitHubConnectControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts.UserGitHubConnection
  alias Tuist.Environment
  alias Tuist.GitHub.InstallationAuthorization
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup do
    stub(Environment, :github_app_client_id, fn -> "app-client" end)
    stub(InstallationAuthorization, :identify, fn "github-code", _ -> {:ok, %{id: "42", login: "ana"}} end)
    user = AccountsFixtures.user_fixture(preload: [:account])
    verifier = String.duplicate("v", 43)
    challenge = Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)

    {:ok, attempt} =
      UserGitHubConnection.start_attempt(user, %{
        "code_challenge" => challenge,
        "redirect_uri" => "luft://oauth-callback",
        "state" => "app-state"
      })

    %{user: user, attempt: attempt, verifier: verifier}
  end

  defp github_state(conn),
    do: conn |> redirected_to() |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("state")

  test "the attempt's user, signed in, connects after confirming", c do
    conn = build_conn() |> log_in_user(c.user) |> get(~p"/integrations/github/connect", attempt: c.attempt)
    github = URI.parse(redirected_to(conn))
    assert github.host == "github.com"
    assert URI.decode_query(github.query)["prompt"] == "select_account"

    conn =
      conn |> recycle() |> get(~p"/integrations/github/connect/callback", code: "github-code", state: github_state(conn))

    assert html_response(conn, 200) =~ "ana"
    assert html_response(conn, 200) =~ c.user.account.name
    # Nothing is saved before the person confirms.
    assert is_nil(UserGitHubConnection.get(c.user))

    conn = conn |> recycle() |> post(~p"/integrations/github/connect")
    callback = URI.parse(redirected_to(conn))
    assert "#{callback.scheme}://#{callback.host}" == "luft://oauth-callback"
    params = URI.decode_query(callback.query)
    assert params["state"] == "app-state"
    assert is_nil(UserGitHubConnection.get(c.user))

    assert {:ok, %{github_id: "42", github_login: "ana"}} =
             UserGitHubConnection.redeem(c.user, params["code"], c.verifier)
  end

  # Carries the browser's session over to the next request, signed in as `user`.
  defp switch_user(conn, user) do
    session = Map.put(get_session(conn), "user_token", Tuist.Accounts.generate_user_session_token(user))
    init_test_session(build_conn(), session)
  end

  test "a link opened in someone else's signed-in browser never reaches GitHub", c do
    victim = AccountsFixtures.user_fixture()
    conn = build_conn() |> log_in_user(victim) |> get(~p"/integrations/github/connect", attempt: c.attempt)
    assert html_response(conn, 403) =~ c.user.account.name
  end

  test "switching to another Tuist user mid-flow stops before GitHub's answer is used or saved", c do
    other = AccountsFixtures.user_fixture()
    conn = build_conn() |> log_in_user(c.user) |> get(~p"/integrations/github/connect", attempt: c.attempt)
    state = github_state(conn)
    reject(InstallationAuthorization, :identify, 2)

    switched =
      conn |> switch_user(other) |> get(~p"/integrations/github/connect/callback", code: "github-code", state: state)

    assert html_response(switched, 403) =~ c.user.account.name
  end

  test "switching to another Tuist user before confirming issues no code", c do
    other = AccountsFixtures.user_fixture()
    conn = build_conn() |> log_in_user(c.user) |> get(~p"/integrations/github/connect", attempt: c.attempt)

    conn =
      conn |> recycle() |> get(~p"/integrations/github/connect/callback", code: "github-code", state: github_state(conn))

    assert html_response(conn, 200) =~ "ana"

    for request <- [&post/2, &delete/2] do
      refused = conn |> switch_user(other) |> request.(~p"/integrations/github/connect")
      assert html_response(refused, 410)
    end
  end

  test "a signed-out browser signs in first and comes back to the same attempt", c do
    conn = get(build_conn(), ~p"/integrations/github/connect", attempt: c.attempt)
    return_to = get_session(conn, :user_return_to)
    assert return_to =~ "/integrations/github/connect?attempt="
    assert redirected_to(conn) == "/users/log_in?" <> URI.encode_query(%{return_to: return_to})
  end

  test "GitHub's answer only completes in the browser that started it", c do
    conn = build_conn() |> log_in_user(c.user) |> get(~p"/integrations/github/connect", attempt: c.attempt)
    state = github_state(conn)

    other =
      build_conn()
      |> log_in_user(c.user)
      |> get(~p"/integrations/github/connect/callback", code: "github-code", state: state)

    assert html_response(other, 410)

    wrong = conn |> recycle() |> get(~p"/integrations/github/connect/callback", code: "github-code", state: "other")
    assert html_response(wrong, 410)
  end

  test "declining on GitHub or cancelling returns to the app without a code", c do
    conn = build_conn() |> log_in_user(c.user) |> get(~p"/integrations/github/connect", attempt: c.attempt)

    declined =
      conn
      |> recycle()
      |> get(~p"/integrations/github/connect/callback", error: "access_denied", state: github_state(conn))

    assert redirected_to(declined) == "luft://oauth-callback?error=access_denied&state=app-state"

    conn = build_conn() |> log_in_user(c.user) |> get(~p"/integrations/github/connect", attempt: c.attempt)

    conn =
      conn |> recycle() |> get(~p"/integrations/github/connect/callback", code: "github-code", state: github_state(conn))

    conn = conn |> recycle() |> delete(~p"/integrations/github/connect")
    assert redirected_to(conn) == "luft://oauth-callback?error=access_denied&state=app-state"
  end

  test "a forged or expired attempt is refused", c do
    assert build_conn()
           |> log_in_user(c.user)
           |> get(~p"/integrations/github/connect", attempt: "forged")
           |> html_response(410)
  end
end
