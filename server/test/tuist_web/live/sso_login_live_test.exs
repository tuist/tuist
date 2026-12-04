defmodule TuistWeb.SSOLoginLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Environment
  alias TuistTestSupport.Fixtures.AccountsFixtures

  test "shows an actionable error instead of choosing an ambiguous organization", %{conn: conn} do
    for issuer <- ["ssologin-first.okta.com", "ssologin-second.okta.com"] do
      AccountsFixtures.organization_fixture(
        sso_provider: :okta,
        sso_organization_id: issuer,
        sso_login_domain: "ssologin-example.com",
        oauth2_client_id: "client",
        oauth2_client_secret: "secret"
      )
    end

    stub(Environment, :sso_require_login_domain_verification?, fn -> false end)
    {:ok, lv, _} = live(conn, ~p"/users/log_in/sso")
    html = render_submit(lv, "submit", %{"user" => %{"email" => "new@ssologin-example.com"}})
    assert html =~ "Multiple organizations use this login domain"
    assert html =~ "SSO sign-in link"
  end

  test "passes the campaign on to the organization's identity provider", %{conn: conn} do
    AccountsFixtures.organization_fixture(
      sso_provider: :okta,
      sso_organization_id: "ssologin-campaign.okta.com",
      sso_login_domain: "ssologin-campaign.com",
      oauth2_client_id: "client",
      oauth2_client_secret: "secret"
    )

    stub(Environment, :sso_require_login_domain_verification?, fn -> false end)
    {:ok, lv, _} = live(conn, ~p"/users/log_in/sso?utm_source=x&utm_campaign=launch&from_page=/cache")
    render_submit(lv, "submit", %{"user" => %{"email" => "new@ssologin-campaign.com"}})

    {path, _flash} = assert_redirect(lv)
    assert URI.parse(path).path == "/users/auth/okta"

    assert %{"utm_source" => "x", "utm_campaign" => "launch", "from_page" => "/cache"} =
             URI.decode_query(URI.parse(path).query)
  end
end
