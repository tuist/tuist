defmodule TuistWeb.SignupCastleTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase, async: true
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Accounts
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias TuistWeb.SignupProtection

  setup %{conn: conn} do
    stub(Environment, :tuist_hosted?, fn -> true end)
    stub(Environment, :castle_publishable_key, fn -> "pk_test" end)
    stub(Environment, :castle_api_secret, fn -> "test-secret" end)
    stub(FunWithFlags, :enabled?, fn flag -> flag == :castle_signups end)
    %{conn: put_req_header(%{conn | remote_ip: {203, 0, 113, 42}}, "user-agent", "Mozilla/5.0")}
  end

  defp submit(lv, email, extra) do
    user = %{"email" => email, "password" => "a-long-password-1", "username" => "user#{unique_integer()}"}
    render_submit(lv, "save", Map.put(extra, "user", user))
  end

  defp decision(action), do: {:ok, %Req.Response{status: 201, body: JSON.encode!(%{policy: %{action: action}})}}

  test "requires approval before creation and links the created user without sending credentials", %{conn: conn} do
    stub(FeatureFlags, :signup_evaluations_enabled?, fn -> true end)
    {:ok, lv, html} = live(conn, ~p"/users/register")
    assert html =~ "CastleToken"
    refute html =~ "RadarSession"
    refute html =~ "test-secret"
    email = "castle@example.com"

    expect(Req, :post, fn "https://api.castle.io/v1/filter", opts ->
      assert {:error, :not_found} = Accounts.get_user_by_email(email)
      assert opts[:auth] == {:bearer, "test-secret"}
      assert %{type: "$registration", status: "$attempted", request_token: "first", context: %{ip: ip}} = opts[:json]
      assert ip == "203.0.113.42"
      assert opts[:json].context.headers == [["User-Agent", "Mozilla/5.0"]]
      assert opts[:json].params == %{email: email}
      decision("allow")
    end)

    expect(Req, :post, fn "https://api.castle.io/v1/risk", opts ->
      assert {:ok, user} = Accounts.get_user_by_email(email)
      assert opts[:json].user == %{id: to_string(user.id), email: email}
      assert %{status: "$succeeded", request_token: "first"} = opts[:json]
      {:error, %Req.TransportError{reason: :timeout}}
    end)

    submit(lv, " #{email} ", %{"castle-token" => "first"})
    assert {:ok, _} = Accounts.get_user_by_email(email)
  end

  test "missing tokens, denials, challenges and failed checks cannot create a user", %{conn: conn} do
    {:ok, lv, _} = live(conn, ~p"/users/register")
    email = "blocked@example.com"
    submit(lv, email, %{})
    assert render(lv) =~ "verify your sign-up"
    assert {:error, :not_found} = Accounts.get_user_by_email(email)

    for result <- [
          decision("deny"),
          decision("challenge"),
          decision(nil),
          {:ok, %Req.Response{status: 422}},
          {:ok, %Req.Response{status: 200, body: "bad json"}}
        ] do
      expect(Req, :post, fn "https://api.castle.io/v1/filter", _ -> result end)
      submit(lv, email, %{"castle-token" => "attempt", "action" => "allow"})
      assert {:error, :not_found} = Accounts.get_user_by_email(email)
    end
  end

  test "Castle outages do not stop registration or trigger a second request", %{conn: conn} do
    failures = for status <- [401, 403, 429, 500, 503], do: {:ok, %Req.Response{status: status, body: "unavailable"}}

    for failure <- [{:error, %Req.TransportError{reason: :timeout}} | failures] do
      {:ok, lv, _} = live(conn, ~p"/users/register")
      email = "castle#{unique_integer()}@example.com"
      expect(Req, :post, fn "https://api.castle.io/v1/filter", _ -> failure end)
      submit(lv, email, %{"castle-token" => "attempt"})
      assert {:ok, _} = Accounts.get_user_by_email(email)
    end
  end

  test "pool exhaustion does not interrupt signup", %{conn: conn} do
    {:ok, lv, _} = live(conn, ~p"/users/register")

    expect(Req, :post, fn "https://api.castle.io/v1/filter", _ ->
      raise "Finch was unable to provide a connection within the timeout due to excess queuing for connections."
    end)

    submit(lv, "pool@example.com", %{"castle-token" => "attempt"})
    assert {:ok, _} = Accounts.get_user_by_email("pool@example.com")
  end

  test "exact exceptions and the emergency switch leave Castle in force on an open form", %{conn: conn} do
    {:ok, lv, _} = live(conn, ~p"/users/register")
    stub(Environment, :signup_domain_allowlist, fn -> ["agentmail.to"] end)
    assert submit(lv, "test@sub.agentmail.to", %{}) =~ "different work or personal email"
    expect(Req, :post, fn "https://api.castle.io/v1/filter", _ -> decision("deny") end)
    assert submit(lv, "test@agentmail.to", %{"castle-token" => "token"}) =~ "verify your sign-up"

    stub(FunWithFlags, :enabled?, fn flag -> flag in [:castle_signups, :signup_domain_filter_kill_switch] end)
    expect(Req, :post, fn "https://api.castle.io/v1/filter", _ -> decision("deny") end)
    assert submit(lv, "test@sub.agentmail.to", %{"castle-token" => "token"}) =~ "verify your sign-up"
    assert {:error, :not_found} = Accounts.get_user_by_email("test@sub.agentmail.to")
  end

  test "checks the provider email rather than form input", %{conn: conn} do
    oauth = %{"provider" => "github", "uid" => "abc", "email" => "provider@example.com"}
    {:ok, lv, html} = conn |> init_test_session(%{"pending_oauth_signup" => oauth}) |> live(~p"/users/choose-username")
    assert html =~ "CastleToken"

    expect(Req, :post, fn "https://api.castle.io/v1/filter", opts ->
      assert opts[:json].params == %{email: oauth["email"]}
      decision("deny")
    end)

    render_submit(lv, "choose_username", %{
      "account" => %{"name" => "safe"},
      "user" => %{"email" => "other@example.com"},
      "castle-token" => "token"
    })

    assert render(lv) =~ "verify your sign-up"
    assert {:error, :not_found} = Accounts.get_user_by_email(oauth["email"])
  end

  test "local policy rejects the provider address before calling Castle", %{conn: conn} do
    reject(&Req.post/2)
    oauth = %{"provider" => "github", "uid" => "abc", "email" => "provider@agentmail.to"}
    {:ok, lv, _} = conn |> init_test_session(%{"pending_oauth_signup" => oauth}) |> live(~p"/users/choose-username")

    render_submit(lv, "choose_username", %{
      "account" => %{"name" => "safe"},
      "user" => %{"email" => "other@example.com"},
      "castle-token" => "token"
    })

    assert %{"error" => message} = assert_redirect(lv, ~p"/users/register")
    assert message =~ "different work or personal email"
    assert {:error, :not_found} = Accounts.get_user_by_email(oauth["email"])
  end

  test "on-premise registration ignores Castle even with keys and flag", %{conn: conn} do
    stub(Environment, :tuist_hosted?, fn -> false end)
    reject(&Req.post/2)
    {:ok, lv, html} = live(conn, ~p"/users/register")
    refute html =~ "CastleToken"
    submit(lv, "local@agentmail.to", %{})
    assert {:ok, _} = Accounts.get_user_by_email("local@agentmail.to")
  end

  test "organization SSO and unconfigured servers skip Castle" do
    for provider <- ["okta", "oauth2"], do: refute(SignupProtection.provider(%{"provider" => provider}))
    stub(Environment, :castle_api_secret, fn -> nil end)
    refute FeatureFlags.castle_signups_enabled?()
  end
end
