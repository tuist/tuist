defmodule Tuist.MCP.Components.Tools.SnapshotToolsTest do
  use TuistTestSupport.Cases.ConnCase, async: true

  alias Tuist.MCP.Components.Tools.GetSnapshotCommit
  alias Tuist.MCP.Components.Tools.ListSnapshotCommits
  alias Tuist.Repo
  alias Tuist.Snapshots.Build
  alias Tuist.Snapshots.Image
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  test "an agent lists the commits and reads the screens one changed", %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id, preload: [:account])
    conn = assign(conn, :current_subject, user)
    handles = %{"account_handle" => user.account.name, "project_handle" => project.name}

    build =
      Repo.insert!(%Build{
        project_id: project.id,
        set_name: "phone",
        git_commit_sha: "abc123",
        git_branch: project.default_branch,
        state: "processed"
      })

    Repo.insert!(%Image{
      build_id: build.id,
      name: "button.png",
      status: "changed",
      content_hash: "new",
      baseline_content_hash: "old"
    })

    Repo.insert!(%Image{build_id: build.id, name: "same.png", status: "unchanged", content_hash: "same"})
    Tuist.Snapshots.refresh_commit(project, "abc123")

    assert %{"structuredContent" => %{"commits" => [commit]}} = ListSnapshotCommits.call(conn, handles)
    assert %{"git_commit_sha" => "abc123", "changed_count" => 1, "status" => "baseline"} = commit

    assert %{"structuredContent" => %{"commits" => []}} =
             ListSnapshotCommits.call(conn, Map.put(handles, "git_branch", "feature"))

    arguments = Map.put(handles, "git_commit_sha", "abc123")

    assert %{"structuredContent" => %{"images" => [image], "truncated" => false}} =
             GetSnapshotCommit.call(conn, arguments)

    assert image["name"] == "button.png"
    assert image["head_url"] =~ "new.png"
    assert image["baseline_url"] =~ "old.png"

    assert %{"structuredContent" => %{"images" => [_, _]}} =
             GetSnapshotCommit.call(conn, Map.put(arguments, "include_unchanged", true))
  end
end
