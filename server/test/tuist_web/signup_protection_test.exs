defmodule TuistWeb.SignupProtectionTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Authentication.SignupDomains
  alias Tuist.Environment
  alias TuistTestSupport.TelemetryCapture
  alias TuistWeb.RateLimit.Registration
  alias TuistWeb.SignupProtection
  alias TuistWeb.Turnstile

  test "both line endings load the same domains and invalid snapshots fail loudly" do
    for separator <- ["\n", "\r\n"] do
      assert SignupDomains.parse_domains!("mailinator.com#{separator}listed.example#{separator}") ==
               MapSet.new(~w(mailinator.com listed.example))
    end

    assert_raise ArgumentError, fn -> SignupDomains.parse_domains!("mailinator.com\ngmail.com") end
    assert_raise ArgumentError, fn -> SignupDomains.parse_domains!("mailinator.com\rlisted.example") end
  end

  test "disposable entries apply to exact hosts, including explicitly listed tenants" do
    for host <- ~w(team.pp.ua company.za.com custom.ddns.net) do
      assert :ok = SignupDomains.verify("person@#{host}")
    end

    assert {:error, :unsupported_email} = SignupDomains.verify("person@dmaji.ddns.net")
  end

  test "counts local rejections without identifying the person or email domain" do
    stub(Environment, :tuist_hosted?, fn -> true end)
    stub(Turnstile, :required?, fn -> false end)
    event = [:tuist, :authentication, :signup_domain_rejected]
    ref = TelemetryCapture.attach_event_handlers([event])

    for {host, reason} <- [
          {"agentmail.to", :programmatic},
          {"mailcat.ai", :programmatic},
          {"sub.Mailcat.ai", :programmatic},
          {"mailinator.com", :disposable}
        ] do
      params = %{"user" => %{"email" => "person@#{host}"}}

      assert {:error, :unsupported_email} =
               SignupProtection.verify_signup(%{registration_session_token: nil}, params, "email_signup")

      assert_received {^event, ^ref, measurements, metadata}
      assert measurements == %{count: 1}
      assert metadata == %{reason: reason}
    end
  end

  test "hosted users can still register with ordinary or similarly named domains and organization SSO" do
    stub(Environment, :tuist_hosted?, fn -> true end)
    stub(Turnstile, :required?, fn -> false end)
    assigns = %{registration_session_token: nil}

    for host <- ~w(outlook.com hotmail.com gmail.com tutanota.com notagentmail.to agentmail.to.example.com) do
      params = %{"user" => %{"email" => "user@#{host}"}}
      assert {:ok, _} = SignupProtection.verify_signup(assigns, params, "email_signup")
    end

    for provider <- ~w(okta oauth2) do
      oauth = %{"email" => "user@agentmail.to", "provider" => provider}
      assert {:ok, _} = SignupProtection.verify_signup(Map.put(assigns, :oauth_data, oauth), %{}, "oauth_signup")
    end
  end

  test "checks the session rate limit before sending a token for verification" do
    stub(Turnstile, :required?, fn -> true end)
    expect(Registration, :hit, fn "session-token" -> {:deny, 0} end)
    reject(&Turnstile.verify/2)

    assert {:error, :rate_limited} = SignupProtection.verify("session-token", %{}, "email_signup")
  end

  test "surfaces a missing session token as its own reason so the caller can prompt a reload" do
    stub(Turnstile, :required?, fn -> true end)
    expect(Registration, :hit, fn nil -> {:error, :missing_session} end)
    reject(&Turnstile.verify/2)

    assert {:error, :missing_session} = SignupProtection.verify(nil, %{}, "email_signup")
  end

  test "binds a successful verification to the registration action" do
    stub(Turnstile, :required?, fn -> true end)
    expect(Registration, :hit, fn "session-token" -> {:allow, 2} end)

    expect(Turnstile, :verify, fn "token", [expected_action: "oauth_signup"] ->
      :ok
    end)

    assert :ok = SignupProtection.verify("session-token", %{"cf-turnstile-response" => "token"}, "oauth_signup")
  end

  test "does not add friction when the hosted protection switch is off" do
    stub(Turnstile, :required?, fn -> false end)
    reject(&Registration.hit/1)
    reject(&Turnstile.verify/2)

    assert :ok = SignupProtection.verify("session-token", %{}, "email_signup")
  end
end
