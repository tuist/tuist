defmodule TuistWeb.UserRegistrationLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase, async: true
  use Mimic

  import Phoenix.LiveViewTest
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Accounts.Workers.DeliverConfirmationInstructionsWorker
  alias Tuist.Marketing.Attribution.SignupAttribution
  alias TuistWeb.Errors.UnauthorizedError
  alias TuistWeb.RateLimit.Registration
  alias TuistWeb.Turnstile

  describe "Registration page" do
    test "hosted signups reject disposable and programmatic addresses without sending email", %{conn: conn} do
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.FeatureFlags, :castle_signups_enabled?, fn -> false end)
      {:ok, lv, _} = live(conn, ~p"/users/register")

      for email <- ["person@agentmail.to", " Person+test@Inbox.AGENTMAIL.TO ", "person@mailinator.com"] do
        user = %{"email" => email, "password" => "a-long-password-1", "username" => "user#{unique_integer()}"}
        assert render_submit(lv, "save", %{"user" => user}) =~ "different work or personal email"
        assert {:error, :not_found} = Tuist.Accounts.get_user_by_email(String.downcase(String.trim(email)))
      end

      refute_enqueued(worker: DeliverConfirmationInstructionsWorker)
    end

    test "renders registration page", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/users/register")

      assert html =~ "Create an account"
    end

    test "redirects to log in when email auth is disabled", %{conn: conn} do
      stub(Tuist.Environment, :email_auth_enabled?, fn -> false end)

      assert {:error, {:redirect, %{to: to}}} = live(conn, ~p"/users/register")
      assert to == ~p"/users/log_in"
    end

    test "renders the Google button when Google is configured and enabled", %{conn: conn} do
      stub(Tuist.Environment, :google_oauth_configured?, fn -> true end)

      {:ok, lv, _html} = live(conn, ~p"/users/register")

      assert has_element?(lv, "a[href='/users/auth/google']")
      assert has_element?(lv, "#google-one-tap[phx-hook='GoogleOneTap']")
    end

    test "hides the Google button when Google auth is disabled", %{conn: conn} do
      stub(Tuist.Environment, :google_oauth_configured?, fn -> true end)
      stub(Tuist.Environment, :google_auth_enabled?, fn -> false end)

      {:ok, lv, _html} = live(conn, ~p"/users/register")

      refute has_element?(lv, "a[href='/users/auth/google']")
      refute has_element?(lv, "#google-one-tap")
    end

    test "hides the Okta button when Okta auth is disabled", %{conn: conn} do
      stub(Tuist.Environment, :okta_oauth_configured?, fn -> true end)
      stub(Tuist.Environment, :okta_auth_enabled?, fn -> false end)

      {:ok, lv, _html} = live(conn, ~p"/users/register")

      refute has_element?(lv, "a[href='/users/auth/okta']")
    end

    test "redirects if already logged in", %{conn: conn} do
      user = user_fixture(preload: [:account])

      result =
        conn
        |> log_in_user(user)
        |> live(~p"/users/register")
        |> follow_redirect(conn, ~p"/#{user.account.name}/projects")

      assert {:ok, _conn} = result
    end
  end

  describe "Registration with email confirmation" do
    test "asks the user to reload when the session token is missing", %{conn: conn} do
      stub(Turnstile, :required?, fn -> true end)
      stub(Turnstile, :site_key, fn -> "site-key" end)
      stub(Registration, :hit, fn _session_token -> {:error, :missing_session} end)
      reject(&Turnstile.verify/2)

      {:ok, lv, _html} = live(conn, ~p"/users/register")

      render_hook(lv, "turnstile_state_changed", %{"id" => "email-signup-turnstile", "state" => "ready"})

      html =
        lv
        |> form("#login_form", %{
          "cf-turnstile-response" => "",
          "user" => %{
            "email" => "missing-session@example.com",
            "password" => "StrongP@ssword!2028",
            "username" => "missingsession"
          }
        })
        |> render_submit()

      assert html =~ "Your session has expired"
      refute html =~ "Too many sign-up attempts"
    end

    test "parks the submit and shows a verifying message when the user clicks before the widget is ready",
         %{conn: conn} do
      stub(Turnstile, :required?, fn -> true end)
      stub(Turnstile, :site_key, fn -> "site-key" end)
      reject(&Registration.hit/1)
      reject(&Turnstile.verify/2)

      {:ok, lv, html} = live(conn, ~p"/users/register")
      # Button is not pre-disabled; the optimistic-submit gate handles the wait.
      refute html =~ ~s(<button[^>]*disabled)

      after_submit =
        lv
        |> form("#login_form", %{
          "user" => %{
            "email" => "optimistic@example.com",
            "password" => "StrongP@ssword!2028",
            "username" => "optimistic"
          }
        })
        |> render_submit()

      # No Turnstile.verify was called (that would fail with a missing token);
      # the LiveView parked the intent and told the hook to re-fire the form
      # once the token arrives.
      assert after_submit =~ "Verifying, one moment"
      refute after_submit =~ "Please complete the security check"
      assert {:error, :not_found} = Tuist.Accounts.get_user_by_email("optimistic@example.com")
    end

    test "clears the verifying message once the Turnstile-driven re-fire completes",
         %{conn: conn} do
      stub(Turnstile, :required?, fn -> true end)
      stub(Turnstile, :site_key, fn -> "site-key" end)
      stub(Registration, :hit, fn _session_token -> {:allow, 2} end)

      stub(Turnstile, :verify, fn "token", [expected_action: "email_signup"] -> :ok end)

      stub(Tuist.Environment, :skip_email_confirmation?, fn -> true end)
      stub(Tuist.Environment, :skip_email_confirmation?, fn _ -> true end)

      {:ok, lv, _html} = live(conn, ~p"/users/register")

      # 1st click before ready parks the intent and renders the verifying banner.
      pending_html =
        lv
        |> form("#login_form", %{
          "user" => %{
            "email" => "verify-pending@example.com",
            "password" => "StrongP@ssword!2028",
            "username" => "verifypending"
          }
        })
        |> render_submit()

      assert pending_html =~ "Verifying, one moment"

      # Widget produces the token, hook re-fires with `cf-turnstile-response`
      # set. Emitted directly as a live_view event because Phoenix.LiveViewTest
      # `form/3` refuses to override a rendered hidden input's value, and
      # `cf-turnstile-response` is empty in the initial HTML — the hook fills
      # it in-browser before `requestSubmit()`, which the test simulates by
      # sending the save event with the token in the payload.
      render_hook(lv, "turnstile_state_changed", %{"id" => "email-signup-turnstile", "state" => "ready"})

      render_submit(lv, "save", %{
        "cf-turnstile-response" => "token",
        "user" => %{
          "email" => "verify-pending@example.com",
          "password" => "StrongP@ssword!2028",
          "username" => "verifypending"
        }
      })

      assert {:ok, user} = Tuist.Accounts.get_user_by_email("verify-pending@example.com")
      assert user.account.name == "verifypending"
    end

    test "surfaces a distinct error when the Turnstile bundle cannot load", %{conn: conn} do
      stub(Turnstile, :required?, fn -> true end)
      stub(Turnstile, :site_key, fn -> "site-key" end)

      {:ok, lv, _html} = live(conn, ~p"/users/register")

      html =
        render_hook(lv, "turnstile_state_changed", %{"id" => "email-signup-turnstile", "state" => "unavailable"})

      assert html =~ "The security check could not load"
    end

    test "surfaces a retry message when the Turnstile challenge itself fails", %{conn: conn} do
      stub(Turnstile, :required?, fn -> true end)
      stub(Turnstile, :site_key, fn -> "site-key" end)

      {:ok, lv, _html} = live(conn, ~p"/users/register")

      html =
        render_hook(lv, "turnstile_state_changed", %{"id" => "email-signup-turnstile", "state" => "error"})

      assert html =~ "The security check failed"
    end

    test "does not create a user when the security check is rejected", %{conn: conn} do
      email = "rejected-security-check@example.com"

      stub(Turnstile, :required?, fn -> true end)
      stub(Turnstile, :site_key, fn -> "site-key" end)
      stub(Registration, :hit, fn _session_token -> {:allow, 2} end)
      stub(Turnstile, :verify, fn _token, [expected_action: "email_signup"] -> {:error, :rejected} end)

      {:ok, lv, _html} = live(conn, ~p"/users/register")

      render_hook(lv, "turnstile_state_changed", %{"id" => "email-signup-turnstile", "state" => "ready"})

      html =
        lv
        |> form("#login_form", %{
          "user" => %{
            "email" => email,
            "password" => "StrongP@ssword!2028",
            "username" => "rejectedsecuritycheck"
          }
        })
        |> render_submit()

      assert html =~ "Please complete the security check and try again."
      assert {:error, :not_found} = Tuist.Accounts.get_user_by_email(email)
    end

    test "completes registration when confirmation email delivery fails", %{conn: conn} do
      stub(Tuist.Environment, :skip_email_confirmation?, fn -> false end)
      stub(Tuist.Environment, :skip_email_confirmation?, fn _ -> false end)

      stub(Tuist.Accounts.UserNotifier, :deliver_confirmation_instructions, fn _ ->
        raise "Mailgun is temporarily unavailable"
      end)

      {:ok, lv, _html} = live(conn, ~p"/users/register")

      lv
      |> form("#login_form",
        user: %{
          email: "mail-provider-outage@example.com",
          password: "StrongP@ssword!2028",
          username: "mailprovideroutage"
        }
      )
      |> render_submit()

      assert has_element?(lv, "#signup-success")
      assert {:ok, user} = Tuist.Accounts.get_user_by_email("mail-provider-outage@example.com")

      assert_enqueued(
        worker: DeliverConfirmationInstructionsWorker,
        args: %{user_id: user.id}
      )
    end

    test "trims whitespace from email and username before registration", %{conn: conn} do
      stub(Tuist.Environment, :skip_email_confirmation?, fn -> true end)
      stub(Tuist.Environment, :skip_email_confirmation?, fn _ -> true end)

      {:ok, lv, _html} = live(conn, ~p"/users/register")

      lv
      |> form("#login_form",
        user: %{email: "  trimtest@example.com  ", password: "StrongP@ssword!2024", username: "  trimuser  "}
      )
      |> render_submit()

      assert {:ok, user} = Tuist.Accounts.get_user_by_email("trimtest@example.com")
      assert user.email == "trimtest@example.com"
      assert user.account.name == "trimuser"
    end

    test "stores the campaign in the page's URL with the new user and passes it to the login page", %{
      conn: conn
    } do
      stub(Tuist.Environment, :skip_email_confirmation?, fn -> true end)
      stub(Tuist.Environment, :skip_email_confirmation?, fn _ -> true end)

      {:ok, lv, _html} = live(conn, ~p"/users/register?utm_source=ChatGPT.com&utm_campaign=Business-Hub")

      assert has_element?(lv, ~s{a[href="/users/log_in?utm_campaign=Business-Hub&utm_source=ChatGPT.com"]})

      lv
      |> form("#login_form",
        user: %{email: "campaign@example.com", password: "StrongP@ssword!2024", username: "campaign"}
      )
      |> render_submit()

      assert {:ok, user} = Tuist.Accounts.get_user_by_email("campaign@example.com")

      assert %{source: "chatgpt.com", medium: nil, campaign: "Business-Hub"} =
               Tuist.Repo.get!(SignupAttribution, user.id)
    end

    test "carries the campaign on every link that continues the sign-up", %{conn: conn} do
      for provider <- [:github, :google, :okta, :apple] do
        stub(Tuist.Environment, :"#{provider}_oauth_configured?", fn -> true end)
        stub(Tuist.Environment, :"#{provider}_auth_enabled?", fn -> true end)
      end

      {:ok, _lv, html} = live(conn, ~p"/users/register?utm_source=x&utm_campaign=launch&from_page=/cache")

      hrefs = signup_flow_hrefs(html)

      assert MapSet.new(hrefs, &URI.parse(&1).path) ==
               MapSet.new(~w(/users/auth/github /users/auth/google /users/auth/okta /users/auth/apple /users/log_in))

      for href <- hrefs do
        assert %{"utm_source" => "x", "utm_campaign" => "launch", "from_page" => "/cache"} =
                 URI.decode_query(URI.parse(href).query || ""),
               "#{href} drops the campaign"
      end
    end

    test "user is auto-confirmed when skip_email_confirmation is enabled" do
      stub(Tuist.Environment, :skip_email_confirmation?, fn -> true end)
      stub(Tuist.Environment, :skip_email_confirmation?, fn _ -> true end)

      {:ok, user} =
        Tuist.Accounts.create_user("skiptest@example.com", password: "StrongP@ssword!2024")

      assert user.confirmed_at
    end

    test "user requires confirmation when skip_email_confirmation is disabled" do
      stub(Tuist.Environment, :skip_email_confirmation?, fn -> false end)
      stub(Tuist.Environment, :skip_email_confirmation?, fn _ -> false end)

      {:ok, user} =
        Tuist.Accounts.create_user("nonskip@example.com", password: "StrongP@ssword!2025")

      assert user.confirmed_at == nil
    end

    test "user is auto-confirmed when skip_email_confirmation is not set and email not configured" do
      stub(Tuist.Environment, :mail_configured?, fn -> false end)
      stub(Tuist.Environment, :mail_configured?, fn _ -> false end)
      stub(Tuist.Environment, :skip_email_confirmation?, fn -> true end)
      stub(Tuist.Environment, :skip_email_confirmation?, fn _ -> true end)

      {:ok, user} =
        Tuist.Accounts.create_user("default@example.com", password: "StrongP@ssword!2026")

      # When email is not configured, skip_email_confirmation defaults to true
      assert user.confirmed_at
    end

    test "user requires confirmation when email is configured and skip_email_confirmation not set" do
      stub(Tuist.Environment, :mail_configured?, fn -> true end)
      stub(Tuist.Environment, :mail_configured?, fn _ -> true end)
      stub(Tuist.Environment, :skip_email_confirmation?, fn -> false end)
      stub(Tuist.Environment, :skip_email_confirmation?, fn _ -> false end)

      {:ok, user} =
        Tuist.Accounts.create_user("withmail@example.com", password: "StrongP@ssword!2027")

      # When email is configured and skip not explicitly set, default to false (require confirmation)
      assert user.confirmed_at == nil
    end
  end

  describe "self-hosted registration in the operator email domain" do
    # A self-hosted instance with mail unconfigured auto-confirms sign-ups.
    setup do
      stub(Tuist.Environment, :tuist_hosted?, fn -> false end)
      assert Tuist.Environment.skip_email_confirmation?()
      assert Tuist.Environment.operator_email_domain() == "tuist.dev"
      :ok
    end

    test "an auto-confirmed @tuist.dev registration cannot open the ops panel", %{conn: conn} do
      conn = register_and_log_in(conn)

      assert_raise UnauthorizedError, fn -> conn |> recycle() |> live(~p"/ops/db") end
    end

    test "an auto-confirmed registration stays out of the ops panel once the domain is configured", %{conn: conn} do
      conn = register_and_log_in(conn)

      # The administrator sets TUIST_OPERATOR_EMAIL_DOMAIN=tuist.dev afterwards.
      stub(Tuist.Environment, :operator_email_domain_configured?, fn -> true end)

      assert_raise UnauthorizedError, fn -> conn |> recycle() |> live(~p"/ops/db") end
    end
  end

  defp register_and_log_in(conn) do
    email = "probe-#{System.unique_integer([:positive])}@tuist.dev"
    password = "StrongP@ssword!2029"

    {:ok, lv, _html} = live(conn, ~p"/users/register")

    assert {:error, {:redirect, %{to: "/users/log_in"}}} =
             lv
             |> form("#login_form", user: %{email: email, password: password, username: "opsprobe"})
             |> render_submit()

    conn = post(conn, ~p"/users/log_in", %{"user" => %{"email" => email, "password" => password}})
    assert get_session(conn, :user_token)
    conn
  end

  # The links that continue a sign-up: identity providers and the switch
  # between the sign-up and log-in pages.
  defp signup_flow_hrefs(html) do
    html
    |> Floki.parse_document!()
    |> Floki.attribute("a[href]", "href")
    |> Enum.filter(
      &(String.starts_with?(&1, "/users/auth/") or URI.parse(&1).path in ["/users/register", "/users/log_in"])
    )
  end
end
