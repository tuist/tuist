defmodule TuistWeb.SnapshotCommitLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use TuistTestSupport.Cases.StubCase, dashboard_project: true
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Environment
  alias Tuist.GitHub.Client
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Snapshots
  alias Tuist.Snapshots.Build
  alias Tuist.Snapshots.Image
  alias Tuist.VCS

  setup :set_mimic_from_context

  test "review metadata identifies detached reviewers for both verdicts" do
    now = DateTime.utc_now()
    build = %Build{approved_at: now, approved_by_account: nil, approved_by_user_id: 42}
    commit = %Snapshots.Commit{rejected_at: now, rejected_by_account: nil, rejected_by_user_id: 73}
    assert TuistWeb.SnapshotBuildLive.reviewer(build).name == "user:42"
    assert TuistWeb.SnapshotBuildLive.reviewer(commit).name == "user:73"
    renamed = %Tuist.Accounts.Account{name: "renamed", user: nil}
    assert TuistWeb.SnapshotBuildLive.reviewer(%{build | approved_by_account: renamed}).name == "user:42"
    assert TuistWeb.SnapshotBuildLive.reviewer(%{commit | rejected_by_account: renamed}).name == "user:73"
  end

  test "a default-branch commit says how many screens it changed and links its Amp thread", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    previous = insert_build(project, "abc122", nil)
    build = insert_build(project, "abc123", previous.id)

    for {name, status} <- [{"a.png", "changed"}, {"b.png", "removed"}, {"c.png", "unchanged"}] do
      Repo.insert!(%Image{
        build_id: build.id,
        name: name,
        status: status,
        content_hash: "h",
        baseline_content_hash: "old"
      })
    end

    Snapshots.refresh_commit(project, "abc123")

    {:ok, installation} =
      VCS.create_github_app_installation(%{account_id: project.account_id, installation_id: "#{project.account_id}12345"})

    {:ok, _} =
      Projects.create_vcs_connection(%{
        project_id: project.id,
        provider: :github,
        repository_full_handle: "org/repo",
        github_app_installation_id: installation.id
      })

    stub(Environment, :github_app_configured?, fn -> true end)

    stub(Client, :get_git_commit, fn %{sha: "abc123"} ->
      {:ok, %{"message" => "Restyle\n\nAmp-Thread-ID: T-019b2a3c-4d5e-7f60-8a9b-0c1d2e3f4a5b"}}
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/snapshots/commits/abc123")

    assert lv |> element("#snapshot-commit-changes") |> render() =~ "2 screens changed in this commit"
    refute has_element?(lv, "#approve-snapshot-commit")

    render_async(lv)

    assert has_element?(
             lv,
             ~s(#snapshot-commit-amp-thread a[href="https://ampcode.com/threads/T-019b2a3c-4d5e-7f60-8a9b-0c1d2e3f4a5b"])
           )
  end

  defp insert_build(project, sha, baseline_build_id) do
    Repo.insert!(%Build{
      project_id: project.id,
      set_name: "phone",
      git_commit_sha: sha,
      git_branch: project.default_branch,
      baseline_build_id: baseline_build_id,
      state: "processed"
    })
  end
end
