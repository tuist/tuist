defmodule TuistWeb.API.DependenciesControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true

  alias Tuist.MCP.Components.Tools.ListDependencies
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Authentication

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    conn = put_req_header(conn, "content-type", "application/json")
    %{conn: Authentication.put_current_user(conn, user), account: user.account}
  end

  defp inventory_path(account, system) do
    project = ProjectsFixtures.project_fixture(account_id: account.id, build_system: system)
    "/api/projects/#{account.name}/#{project.name}/dependencies"
  end

  test "independent uploads preserve the first snapshot and isolate projects", %{conn: conn, account: account} do
    id = Ecto.UUID.generate()

    for system <- [:xcode, :gradle, :bazel, :cargo, :mix] do
      root = inventory_path(account, system)
      url = "#{root}/#{system}/#{id}"
      assert %{"version" => 1} = json_response(get(conn, root <> "/capabilities"), 200)
      assert %{"status" => "not_reported"} = json_response(get(conn, url), 200)
      package = %{namespace: "example", name: "foo", version: "1.0"}
      body = %{version: 1, scope: "pins", dependencies: [package, package]}
      assert response(put(conn, url, body), 204) == ""
      future = Map.put(body, :future, true)
      assert response(put(conn, url, %{future | dependencies: [Map.put(package, :extra, 1)]}), 204) == ""
      assert json_response(put(conn, url, %{body | dependencies: []}), 409)

      assert %{"status" => "partial", "dependencies" => [%{"name" => "foo", "revision" => "", "scope" => "pins"}]} =
               json_response(get(conn, url), 200)

      assert json_response(get(conn, root, build_id: id), 200) == json_response(get(conn, url), 200)

      assert %{"status" => "not_reported"} =
               json_response(get(conn, "#{inventory_path(account, system)}/#{system}/#{id}"), 200)
    end
  end

  test "infers Struo for opaque run IDs and still requires build access", %{conn: conn, account: account} do
    root = inventory_path(account, :once)
    id = "ci/release:001"
    assert %{"build_system" => "once", "build_id" => ^id} = json_response(get(conn, root, build_id: id), 200)
    assert json_response(get(conn, root), 400)
    other = Authentication.put_current_user(build_conn(), AccountsFixtures.user_fixture())
    assert json_response(get(other, root, build_id: id), 403)
  end

  test "REST and MCP return the same second page", %{conn: conn, account: account} do
    project = ProjectsFixtures.project_fixture(account_id: account.id, build_system: :bazel)
    url = "/api/projects/#{account.name}/#{project.name}/dependencies/bazel/AbC"
    rows = for i <- 1..51, do: %{namespace: "bzlmod", name: "lib#{i}", version: "1"}
    assert response(put(conn, url, %{version: 1, scope: "modules", dependencies: rows}), 204) == ""
    assert %{"has_more" => true, "dependencies" => first} = json_response(get(conn, url), 200)
    assert length(first) == 50
    assert %{"has_more" => false, "dependencies" => [last]} = second = json_response(get(conn, url <> "?page=2"), 200)
    refute last in first

    root = "/api/projects/#{account.name}/#{project.name}/dependencies"
    assert ^second = json_response(get(conn, root, build_id: "AbC", page: 2), 200)

    args = %{
      "account_handle" => account.name,
      "project_handle" => project.name,
      "build_system" => "bazel",
      "build_id" => "AbC",
      "page" => 2
    }

    assert %{"structuredContent" => ^second} = ListDependencies.call(conn, args)
    assert %{"structuredContent" => ^second} = ListDependencies.call(conn, Map.delete(args, "build_system"))
  end

  test "rejects incompatible or unauthorized writes", %{conn: conn, account: account} do
    url = inventory_path(account, :mix) <> "/mix/#{Ecto.UUID.generate()}"
    body = %{version: 1, scope: "mix", dependencies: []}
    assert json_response(put(conn, url, %{body | version: 2}), 400)
    assert json_response(put(conn, url, %{body | scope: "bad\0scope"}), 400)
    anonymous = put_req_header(build_conn(), "content-type", "application/json")
    assert json_response(put(anonymous, url, body), 401)
    other = Authentication.put_current_user(anonymous, AccountsFixtures.user_fixture())
    assert json_response(put(other, url, body), 403)
    assert %{"status" => "not_reported"} = json_response(get(conn, url), 200)
    assert response(put(conn, url, body), 204) == ""
    assert %{"status" => "partial", "dependencies" => []} = json_response(get(conn, url), 200)
  end
end
