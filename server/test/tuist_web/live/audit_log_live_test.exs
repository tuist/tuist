defmodule TuistWeb.AuditLogLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase

  import Phoenix.LiveViewTest

  alias Tuist.Accounts
  alias Tuist.Accounts.Audit
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistWeb.Errors.UnauthorizedError

  setup %{conn: conn} do
    admin = AccountsFixtures.user_fixture(preload: [:account])
    %{account: account} = organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])

    %{
      conn: assign(conn, :selected_account, account),
      admin: admin,
      account: account,
      organization: organization,
      path: ~p"/#{account.name}/settings/audit-log"
    }
  end

  test "shows the account's own changes, who made them, and filters them", %{conn: conn, admin: admin} = context do
    other = AccountsFixtures.user_fixture(preload: [:account]).account
    Audit.record!(other.id, "created", "vault", "1", admin, %{"name" => "somebody-elses"})
    Audit.record!(context.account.id, "created", "vault", "2", admin, %{"name" => "ios"})
    Audit.record!(context.account.id, "deleted", "webhook_endpoint", "3", nil, %{"name" => "ci-hook"})
    Audit.record!(context.account.id, "a_later_action", "a_later_type", "4", %{"type" => "a_later_actor"}, %{})
    conn = log_in_user(conn, admin)

    {:ok, lv, html} = live(conn, context.path)
    assert has_element?(lv, "#audit-log-table tr", ~r/Created.*ios.*Vault.*#{admin.account.name}/s)
    assert has_element?(lv, "#audit-log-table tr", ~r/Deleted.*ci-hook.*Webhook.*Tuist/s)
    assert has_element?(lv, "#audit-log-table tr", "A later action")
    refute html =~ "somebody-elses"

    query = URI.encode_query(%{"filter_resource_op" => "!=", "filter_resource_val" => "vault"})
    {:ok, lv, _html} = live(conn, "#{context.path}?#{query}")
    assert has_element?(lv, "#audit-log-table tr", "ci-hook")
    refute has_element?(lv, "#audit-log-table tr", "ios")
  end

  test "pages through the log", %{conn: conn, admin: admin, account: account} = context do
    for n <- 1..21, do: Audit.record!(account.id, "created", "vault", n, admin, %{"name" => "vault-#{n}."})
    conn = log_in_user(conn, admin)

    {:ok, lv, _html} = live(conn, context.path)
    refute has_element?(lv, "#audit-log-table tr", "vault-1.")
    lv |> element("#audit-log-pagination a", "Next") |> render_click()
    assert has_element?(lv, "#audit-log-table tr", "vault-1.")
    refute has_element?(lv, "#audit-log-table tr", "vault-2.")
  end

  test "only members whose role allows it see the log", %{conn: conn, organization: organization} = context do
    member = AccountsFixtures.user_fixture(preload: [:account])
    Accounts.add_user_to_organization(member, organization, role: :user)
    conn = log_in_user(conn, member)

    assert_raise UnauthorizedError, fn -> live(conn, context.path) end
    {:ok, lv, _html} = live(conn, ~p"/#{context.account.name}/settings/tokens")
    refute has_element?(lv, ~s(a[href="#{context.path}"]))
  end
end
