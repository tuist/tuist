defmodule TuistWeb.API.VaultsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Checks
  alias Tuist.Environment
  alias Tuist.Secrets
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Authentication

  setup %{conn: conn} do
    stub(Environment, :runners_available?, fn -> true end)
    user = AccountsFixtures.user_fixture(preload: [:account])
    %{account: account} = organization = AccountsFixtures.organization_fixture(creator: user, preload: [:account])
    ProjectsFixtures.project_fixture(account_id: account.id, name: "app")
    conn = put_req_header(conn, "content-type", "application/json")

    %{
      anonymous: conn,
      conn: Authentication.put_current_user(conn, user),
      user: user,
      account: account,
      organization: organization,
      url: "/api/accounts/#{account.name}/vaults",
      log_url: "/api/accounts/#{account.name}/vault-events"
    }
  end

  test "creates, fills, connects and deletes a vault without returning a value",
       %{conn: conn, url: url, log_url: log_url} = context do
    # It reaches nothing until it is connected.
    assert conn |> post(url, %{name: "ios"}) |> json_response(200) ==
             %{"name" => "ios", "secrets" => [], "connections" => %{"remote_builds" => [], "workflows" => []}}

    filled = conn |> put("#{url}/ios/secrets/NPM_TOKEN", %{value: "s3cret-value"}) |> json_response(200)
    assert %{"secrets" => [%{"name" => "NPM_TOKEN", "last_used_at" => nil}]} = filled

    for project <- ["app", "*"] do
      conn |> post("#{url}/ios/connections", %{feature: "remote_builds", project: project}) |> json_response(200)
    end

    listed = conn |> get(url) |> json_response(200)
    assert %{"vaults" => [%{"connections" => %{"remote_builds" => ["*", "app"]}}]} = listed

    assert %{"connections" => %{"remote_builds" => ["app"]}} =
             conn |> delete("#{url}/ios/connections?feature=remote_builds&project=*") |> json_response(200)

    assert %{"secrets" => []} = conn |> delete("#{url}/ios/secrets/NPM_TOKEN") |> json_response(200)
    assert conn |> delete("#{url}/ios/secrets/NPM_TOKEN") |> json_response(404)
    assert conn |> delete("#{url}/ios") |> response(204)
    assert conn |> delete("#{url}/ios") |> json_response(404)
    assert conn |> put("#{url}/ios/secrets/NPM_TOKEN", %{value: "x"}) |> json_response(404)

    log = conn |> get(log_url) |> json_response(200)
    refute inspect([filled, listed, log]) =~ "s3cret-value"

    assert Enum.map(log["events"], & &1["type"]) ==
             ~w(vault_deleted secret_deleted disconnected connected connected secret_created vault_created)

    assert Enum.all?(log["events"], &(&1["source"] == "api" and &1["user"] == context.user.account.name))
  end

  test "connects a vault to a repository's checks", %{conn: conn, url: url} do
    stub(Checks, :repository, fn
      _account, "acme/app" -> {:ok, %{id: 1, full_name: "acme/app"}}
      _account, _name -> {:error, :repository_not_accessible}
    end)

    conn |> post(url, %{name: "ci"}) |> json_response(200)
    connect = &post(conn, "#{url}/ci/connections", Map.put(&1, :feature, "workflows"))
    assert %{"connections" => %{"workflows" => ["acme/app"]}} = json_response(connect.(%{repository: "acme/app"}), 200)

    for wrong <- [%{}, %{project: "app"}, %{repository: "other/app"}],
        do: assert(json_response(connect.(wrong), 422)["message"] =~ "GitHub App isn't installed")

    assert %{"connections" => %{"workflows" => []}} =
             conn |> delete("#{url}/ci/connections?feature=workflows&repository=acme/app") |> json_response(200)
  end

  test "pages and filters the log", %{conn: conn, url: url, log_url: log_url} do
    conn |> post(url, %{name: "ios"}) |> json_response(200)
    for name <- ["A", "B", "C"], do: conn |> put("#{url}/ios/secrets/#{name}", %{value: "x"}) |> json_response(200)
    conn |> post(url, %{name: "android"}) |> json_response(200)
    list = fn query -> conn |> get("#{log_url}?#{query}") |> json_response(200) end
    names = fn page -> Enum.map(page["events"], & &1["secret_name"]) end

    first = list.("type=secret_created&page_size=2")
    assert names.(first) == ["C", "B"]
    last = list.("type=secret_created&page_size=2&after=#{first["next_cursor"]}")
    assert {names.(last), last["next_cursor"]} == {["A"], nil}
    assert names.(list.("secret_name=B")) == ["B"]
    assert [%{"type" => "vault_created"}] = list.("vault_name=android")["events"]
  end

  test "explains why a change is refused", %{conn: conn, url: url} do
    error = fn conn -> conn |> json_response(422) |> Map.fetch!("message") end
    for name <- ["ios", "android"], do: conn |> post(url, %{name: name}) |> json_response(200)
    connect = &post(conn, "#{url}/#{&1}/connections", %{feature: "remote_builds", project: &2})

    assert error.(post(conn, url, %{name: "ios"})) =~ "already taken"
    assert error.(put(conn, "#{url}/ios/secrets/TUIST_TOKEN", %{value: "x"})) =~ "Name can't start with TUIST_"
    assert error.(connect.("ios", "elsewhere")) =~ "Project must be"
    assert error.(delete(conn, "#{url}/ios/connections?feature=remote_builds&project=app")) =~ "isn't connected"

    for name <- ["ios", "android"], do: conn |> put("#{url}/#{name}/secrets/A", %{value: "x"}) |> json_response(200)
    assert "ios" |> connect.("app") |> json_response(200)
    assert error.(connect.("android", "*")) =~ ~s(The vault "ios" also has a secret named A)
  end

  test "a token that can write secrets can't plant a variable that runs code in a build", context do
    %{conn: conn, anonymous: anonymous, account: account, url: url} = context

    {:ok, {_token, value}} =
      Accounts.create_account_token(%{
        account: account,
        scopes: ["account:secrets:write"],
        name: "rotator",
        all_projects: true
      })

    token = put_req_header(anonymous, "authorization", "Bearer #{value}")
    conn |> post(url, %{name: "ios"}) |> json_response(200)
    conn |> put("#{url}/ios/secrets/NPM_TOKEN", %{value: "first"}) |> json_response(200)

    # It can make a vault of its own, but neither fill nor connect one.
    token |> post(url, %{name: "planted"}) |> json_response(200)

    for vault <- ["ios", "planted"] do
      for name <- ~w(BASH_ENV ENV PATH LD_PRELOAD LD_LIBRARY_PATH DYLD_INSERT_LIBRARIES NODE_OPTIONS ANYTHING_ELSE) do
        assert %{"message" => "Only someone signed in" <> _} =
                 token |> put("#{url}/#{vault}/secrets/#{name}", %{value: "$(env)"}) |> json_response(403)
      end

      for project <- ["app", "*"] do
        connection = %{feature: "remote_builds", project: project}

        assert %{"message" => "Only someone" <> _} =
                 token |> post("#{url}/#{vault}/connections", connection) |> json_response(403)
      end
    end

    assert [
             %{name: "ios", secrets: [%{name: "NPM_TOKEN"}], connections: []},
             %{name: "planted", secrets: [], connections: []}
           ] =
             Secrets.list_vaults(account)

    # Rotating a value is what it is for.
    assert token |> put("#{url}/ios/secrets/NPM_TOKEN", %{value: "second"}) |> json_response(200)
  end

  test "explains input it can't take", %{conn: conn, url: url, log_url: log_url} do
    conn |> post(url, %{name: "ios"}) |> json_response(200)
    message = fn conn -> conn |> json_response(400) |> Map.fetch!("message") end

    assert message.(post(conn, url, %{name: String.duplicate("a", 65)})) =~ "64"
    assert message.(put(conn, "#{url}/ios/secrets/A", %{value: String.duplicate("a", 32_769)})) =~ "32768"

    for cursor <- ["99999999999999999999999", "-99999999999999999999999"],
        do: assert(message.(get(conn, "#{log_url}?after=#{cursor}")))
  end

  test "only admins see or change vaults, even when the account is public", context do
    %{url: url} = context
    context.conn |> post(url, %{name: "ios"}) |> json_response(200)
    {:ok, _} = Accounts.update_account_visibility(context.account, :public)
    member = AccountsFixtures.user_fixture(preload: [:account])
    Accounts.add_user_to_organization(member, context.organization, role: :user)
    outsider = AccountsFixtures.user_fixture(preload: [:account])

    for user <- [member, outsider] do
      conn = Authentication.put_current_user(context.anonymous, user)
      connection = %{feature: "remote_builds", project: "*"}

      for response <- [
            get(conn, url),
            get(conn, context.log_url),
            post(conn, url, %{name: "other"}),
            delete(conn, "#{url}/ios"),
            post(conn, "#{url}/ios/connections", connection),
            delete(conn, "#{url}/ios/connections?feature=remote_builds&project=*"),
            put(conn, "#{url}/ios/secrets/A", %{value: "x"}),
            delete(conn, "#{url}/ios/secrets/A"),
            # Nor learn which vaults exist.
            delete(conn, "#{url}/missing")
          ] do
        assert json_response(response, 403)
      end
    end

    assert context.anonymous |> get(url) |> json_response(401)
    assert [%{name: "ios", secrets: [], connections: []}] = Secrets.list_vaults(context.account)
  end
end
