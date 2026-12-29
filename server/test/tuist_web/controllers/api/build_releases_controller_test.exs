defmodule TuistWeb.API.BuildReleasesControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true

  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistWeb.Authentication

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id)
    {:ok, build} = RunsFixtures.build_fixture(project_id: project.id)
    base = "/api/projects/#{user.account.name}/#{project.name}"
    conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")

    %{
      conn: conn,
      base: base,
      id: build.id,
      path: "#{base}/builds/#{String.upcase(build.id)}/release",
      account: user.account
    }
  end

  test "retries preserve the original release, and promotions keep both channels", %{
    conn: conn,
    base: base,
    id: id,
    path: path
  } do
    attrs = %{version: "1.2.3", released_at: "2026-04-01T08:00:00+02:00"}
    beta = json_response(put(conn, path, Map.put(attrs, :channel, "beta")), 200)
    assert %{"build_id" => ^id, "channel" => "beta", "released_at" => "2026-04-01T06:00:00Z"} = beta
    production = json_response(put(conn, path, %{version: "1.2.3"}), 200)
    assert production["channel"] == "production"
    assert {:ok, %{microsecond: {0, 0}}, 0} = DateTime.from_iso8601(production["released_at"])
    assert ^production = json_response(put(conn, path, %{version: "1.2.3"}), 200)
    assert json_response(put(conn, path, %{version: "1.2.4"}), 409)
    assert json_response(put(conn, path, attrs), 409)
    assert %{"releases" => [^production, ^beta], "has_more" => false} = json_response(get(conn, base <> "/releases"), 200)
    assert %{"releases" => [^beta]} = json_response(get(conn, base <> "/releases?channel=beta"), 200)
  end

  test "preserves microseconds and compares retry instants rather than timestamp strings", %{
    conn: conn,
    path: path,
    base: base
  } do
    attrs = %{version: "1", released_at: "2026-04-01T08:00:00.1+02:00"}
    release = json_response(put(conn, path, attrs), 200)
    assert release["released_at"] == "2026-04-01T06:00:00.100000Z"
    assert ^release = json_response(put(conn, path, %{attrs | released_at: release["released_at"]}), 200)
    assert json_response(put(conn, path, %{attrs | released_at: "2026-04-01T06:00:00.100001Z"}), 409)
    assert %{"releases" => [^release]} = json_response(get(conn, base <> "/releases"), 200)
  end

  test "only a successful write counts as the account's first release", %{
    conn: conn,
    path: path,
    base: base,
    account: account
  } do
    {:ok, foreign} = RunsFixtures.build_fixture()
    assert json_response(put(conn, "#{base}/builds/#{foreign.id}/release", %{version: "1"}), 404)
    assert json_response(put(conn, path, %{version: " "}), 400)
    assert json_response(put(conn, path, %{version: "1", released_at: "invalid"}), 400)
    other = Authentication.put_current_user(conn, AccountsFixtures.user_fixture())
    assert json_response(put(other, path, %{version: "1"}), 403)
    assert json_response(get(other, base <> "/releases"), 403)
    assert %{"releases" => []} = json_response(get(conn, base <> "/releases"), 200)
    sql = "SELECT r.* FROM build_releases r JOIN projects p ON p.id = r.project_id WHERE p.account_id = $1"
    assert Repo.query!(sql, [account.id]).num_rows == 0
    assert json_response(put(conn, path, %{version: "1"}), 200)
    assert Repo.query!(sql, [account.id]).num_rows == 1
  end
end
