defmodule TuistWeb.SignupRadarTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase, async: true
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Accounts
  alias Tuist.Accounts.Workers.EvaluateSignupWorker
  alias Tuist.Environment
  alias Tuist.FeatureFlags

  setup do
    stub(FeatureFlags, :signup_evaluations_enabled?, fn -> true end)
    stub(Environment, :stripe_publishable_key, fn -> "pk_test" end)
    :ok
  end

  defp sign_up_by_email(conn, email, radar_session, session_error \\ "") do
    {:ok, lv, html} = live(conn, ~p"/users/register")

    render_submit(lv, "save", %{
      "user" => %{"email" => email, "password" => "a-long-password-1", "username" => "user#{unique_integer()}"},
      "radar-session" => radar_session,
      "radar-session-error" => session_error
    })

    {:ok, user} = Accounts.get_user_by_email(email)
    {user, html}
  end

  defp sign_up_by_oauth(conn, provider, email, radar_session \\ "rse_123") do
    oauth_data = %{
      "provider" => provider,
      "uid" => "uid-#{unique_integer()}",
      "email" => email,
      "provider_organization_id" => nil,
      "oauth_return_url" => nil
    }

    {:ok, lv, html} =
      conn |> init_test_session(%{"pending_oauth_signup" => oauth_data}) |> live(~p"/users/choose-username")

    render_submit(lv, "choose_username", %{
      "account" => %{"name" => "user#{unique_integer()}"},
      "radar-session" => radar_session
    })

    {:ok, user} = Accounts.get_user_by_email(email)
    {user, html}
  end

  test "an email sign-up is evaluated with its Radar session", %{conn: conn} do
    {user, html} = sign_up_by_email(conn, "radar-email@example.com", "rse_123")

    assert html =~ ~s(data-publishable-key="pk_test")
    assert_enqueued(worker: EvaluateSignupWorker, args: %{user_id: user.id, radar_session: "rse_123"})
  end

  test "a sign-up without a session is evaluated by its address, with the reason", %{conn: conn} do
    conn = put_req_header(%{conn | remote_ip: {203, 0, 113, 42}}, "user-agent", "Mozilla/5.0")

    {user, _html} = sign_up_by_email(conn, "radar-blocked@example.com", "", "script_failed")

    assert_enqueued(
      worker: EvaluateSignupWorker,
      args: %{
        user_id: user.id,
        # Servers from before the fallback require the key during a deploy.
        radar_session: nil,
        ip: "203.0.113.42",
        user_agent: "Mozilla/5.0",
        session_error: "script_failed"
      }
    )
  end

  test "a GitHub sign-up without a session is evaluated by its address", %{conn: conn} do
    {user, _html} =
      sign_up_by_oauth(%{conn | remote_ip: {203, 0, 113, 42}}, "github", "radar-github-blocked@example.com", "")

    assert_enqueued(worker: EvaluateSignupWorker, args: %{user_id: user.id, ip: "203.0.113.42"})
  end

  test "a user agent that is not valid text does not break the sign-up", %{conn: conn} do
    conn = put_req_header(conn, "user-agent", "Mozilla/5.0 (caf\xE9)")

    {user, _html} = sign_up_by_email(conn, "radar-agent@example.com", "", "timeout")
    assert_enqueued(worker: EvaluateSignupWorker, args: %{user_id: user.id, user_agent: nil})
  end

  test "a made-up session or reason is not passed on, and the sign-up succeeds", %{conn: conn} do
    {user, _html} = sign_up_by_email(conn, "radar-forged@example.com", "not a session", "made up")
    assert_enqueued(worker: EvaluateSignupWorker, args: %{user_id: user.id, session_error: "missing"})
  end

  test "the address stays out of the job when there is a session", %{conn: conn} do
    sign_up_by_email(conn, "radar-session@example.com", "rse_123")
    assert [%{args: args}] = all_enqueued(worker: EvaluateSignupWorker)
    assert args |> Map.keys() |> Enum.sort() == ["radar_session", "user_id"]
  end

  test "a GitHub sign-up is evaluated", %{conn: conn} do
    {user, html} = sign_up_by_oauth(conn, "github", "radar-github@example.com")

    assert html =~ ~s(data-publishable-key="pk_test")
    assert_enqueued(worker: EvaluateSignupWorker, args: %{user_id: user.id, radar_session: "rse_123"})
  end

  test "an organization's single sign-on is not evaluated", %{conn: conn} do
    stub(Accounts, :create_user_from_pending_oauth, fn oauth_data, username, _opts ->
      Accounts.create_user(oauth_data["email"], password: "a-long-password-1", handle: username)
    end)

    {user, html} = sign_up_by_oauth(conn, "okta", "radar-okta@example.com")

    assert user
    refute html =~ "RadarSession"
    refute_enqueued(worker: EvaluateSignupWorker)
  end

  test "nothing is loaded or evaluated while the flag is off", %{conn: conn} do
    stub(FeatureFlags, :signup_evaluations_enabled?, fn -> false end)
    {user, html} = sign_up_by_email(conn, "radar-off@example.com", "rse_123")

    assert user
    refute html =~ "RadarSession"
    refute_enqueued(worker: EvaluateSignupWorker)
  end
end
