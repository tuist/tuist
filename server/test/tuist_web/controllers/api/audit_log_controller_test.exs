defmodule TuistWeb.API.AuditLogControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true

  alias Tuist.Accounts
  alias Tuist.Accounts.Audit
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Authentication

  setup %{conn: conn} do
    admin = AccountsFixtures.user_fixture(preload: [:account])
    %{account: account} = organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])

    %{
      anonymous: conn,
      conn: Authentication.put_current_user(conn, admin),
      admin: admin,
      account: account,
      organization: organization,
      url: "/api/accounts/#{account.name}/audit-log"
    }
  end

  test "names what changed and who changed it", context do
    %{conn: conn, admin: admin, account: account, url: url} = context
    token = AccountsFixtures.account_token_fixture(account: account)
    project = ProjectsFixtures.project_fixture(account_id: account.id, name: "app")
    other = AccountsFixtures.user_fixture(preload: [:account]).account
    by_token = %{"type" => "account_token", "token_id" => token.id}

    app =
      Map.merge(by_token, %{
        "token_id" => nil,
        "issued_by_user_id" => admin.id,
        "connection" => %{"type" => "oauth_grant"}
      })

    Audit.record!(other.id, "created", "vault", 1, admin, %{"name" => "somebody-elses"})

    Audit.record!(account.id, "connected", "vault", 2, admin, %{"name" => "ios", "vault_name" => "ios", "project" => "*"})

    Audit.record!(account.id, "updated", "webhook_endpoint", 3, by_token, %{
      "before" => %{"name" => "old", "url" => "https://hooks.example/s3cret-path"},
      "after" => %{"name" => "new", "url" => "https://hooks.example/s3cret-path"}
    })

    Audit.record!(account.id, "deleted", "vault_secret", 4, app, %{"name" => "NPM_TOKEN", "vault_name" => "ios"})
    Audit.record!(account.id, "disconnected", "vault", 5, project, %{"name" => "ios", "project" => "app"})
    Audit.record!(account.id, "deleted", "webhook_endpoint", 6, %{"type" => "user", "id" => 0}, %{})
    Audit.record!(account.id, "created", "account_image", 7, nil, %{"name" => "ubuntu"})

    response = conn |> get(url) |> json_response(200)
    assert %{"events" => events, "next_cursor" => nil} = response

    fields = ~w(action resource_id resource_name vault_name project actor_type actor_name)

    assert Enum.map(events, fn event -> Enum.map(fields, &event[&1]) end) == [
             ["created", "7", "ubuntu", nil, nil, "system", nil],
             ["deleted", "6", nil, nil, nil, "user", nil],
             ["disconnected", "5", "ios", nil, "app", "project_token", "app"],
             ["deleted", "4", "NPM_TOKEN", "ios", nil, "connected_app", admin.account.name],
             ["updated", "3", "new", nil, nil, "account_token", token.name],
             ["connected", "2", "ios", "ios", "*", "user", admin.account.name]
           ]

    # A webhook's URL can itself be a credential.
    refute inspect(response) =~ "s3cret-path"
  end

  test "filters and pages through the log", context do
    %{conn: conn, admin: admin, account: account, url: url} = context

    for {action, type} <- [
          {"created", "vault"},
          {"created", "webhook_endpoint"},
          {"deleted", "vault"},
          {"created", "vault"},
          {"created", "vault"}
        ],
        do: Audit.record!(account.id, action, type, System.unique_integer([:positive]), admin)

    read = fn query -> conn |> get(url, query) |> json_response(200) end
    filters = %{"action" => "created", "resource_type" => "vault"}
    %{"events" => all, "next_cursor" => nil} = read.(filters)
    assert [_, _, _] = all

    assert %{"events" => first, "next_cursor" => cursor} = read.(Map.put(filters, "page_size", 2))
    assert %{"events" => rest, "next_cursor" => nil} = read.(Map.merge(filters, %{"page_size" => 2, "after" => cursor}))
    assert first ++ rest == all

    assert conn |> get(url, %{"action" => "exploded"}) |> json_response(400)
  end

  test "only roles and tokens granted the audit log read it", context do
    %{anonymous: anonymous, account: account, url: url} = context
    member = AccountsFixtures.user_fixture(preload: [:account])
    Accounts.add_user_to_organization(member, context.organization, role: :user)

    assert anonymous |> Authentication.put_current_user(member) |> get(url) |> json_response(403)

    status = fn attrs ->
      {:ok, {_token, value}} =
        Accounts.create_account_token(
          Map.merge(%{account: account, name: "t#{System.unique_integer([:positive])}", all_projects: true}, attrs)
        )

      anonymous |> put_req_header("authorization", "Bearer #{value}") |> get(url) |> Map.fetch!(:status)
    end

    assert status.(%{scopes: ["account:audit_log:read"]}) == 200
    assert status.(%{scopes: ["ci", "account:secrets:write", "account:members:write"]}) == 403
    # The log covers the whole account.
    assert status.(%{scopes: ["account:audit_log:read"], all_projects: false}) == 403
  end
end
