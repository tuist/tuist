defmodule Tuist.MCP.Components.Tools.BuildReleaseToolsTest do
  use TuistTestSupport.Cases.ConnCase, async: true

  alias Tuist.MCP.Components.Tools.ListBuildReleases
  alias Tuist.MCP.Components.Tools.RecordBuildRelease
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id)
    args = %{"account_handle" => user.account.name, "project_handle" => project.name}
    %{conn: assign(conn, :current_subject, user), args: args, project: project}
  end

  test "records a release and lists it by project, build, version and channel", %{
    conn: conn,
    args: args,
    project: project
  } do
    {:ok, build} = RunsFixtures.build_fixture(project_id: project.id)
    filters = Map.merge(args, %{"build_id" => build.id, "version" => "1.2.3", "channel" => "beta"})
    input = Map.put(filters, "released_at", "2026-01-02T03:04:05Z")

    assert %{"structuredContent" => release} = RecordBuildRelease.call(conn, input)
    assert release == input |> Map.drop(Map.keys(args)) |> Map.put("build_system", "xcode")

    assert %{"structuredContent" => %{"releases" => [^release], "has_more" => false}} =
             ListBuildReleases.call(conn, filters)

    for {field, value} <- [{"build_id", UUIDv7.generate()}, {"channel", "production"}, {"version", "2.0"}, {"page", 2}] do
      assert %{"structuredContent" => %{"releases" => []}} = ListBuildReleases.call(conn, Map.put(filters, field, value))
    end
  end

  test "defaults to production and rejects invalid timestamps and missing builds", %{
    conn: conn,
    args: args,
    project: project
  } do
    {:ok, build} = RunsFixtures.build_fixture(project_id: project.id)
    input = Map.merge(args, %{"build_id" => build.id, "version" => "1.0"})

    assert %{"isError" => true} = RecordBuildRelease.call(conn, Map.put(input, "released_at", "yesterday"))

    assert %{"isError" => true, "content" => [%{"text" => "Build not found in this project."}]} =
             RecordBuildRelease.call(conn, Map.put(input, "build_id", UUIDv7.generate()))

    assert %{"structuredContent" => %{"channel" => "production"}} = RecordBuildRelease.call(conn, input)
  end

  test "public build read access does not allow recording releases", %{conn: conn} do
    public = ProjectsFixtures.project_fixture(visibility: :public)
    {:ok, build} = RunsFixtures.build_fixture(project_id: public.id)
    args = %{"account_handle" => public.account.name, "project_handle" => public.name}

    assert %{"isError" => true, "content" => [%{"text" => message}]} =
             RecordBuildRelease.call(conn, Map.merge(args, %{"build_id" => build.id, "version" => "1.0"}))

    assert message =~ "You do not have access"
    assert %{"structuredContent" => %{"releases" => []}} = ListBuildReleases.call(conn, args)
  end

  test "denies reading releases outside the user's private projects", %{conn: conn, args: args} do
    outsider = assign(conn, :current_subject, AccountsFixtures.user_fixture())
    assert %{"isError" => true} = ListBuildReleases.call(outsider, args)
  end
end
