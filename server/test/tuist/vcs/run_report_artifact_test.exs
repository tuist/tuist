defmodule Tuist.VCS.RunReportArtifactTest do
  use ExUnit.Case, async: false
  use TuistTestSupport.Cases.StubCase, billing: true
  use TuistTestSupport.Cases.DataCase
  use Mimic

  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.GitHub.Client
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.VCS
  alias Tuist.VCS.RunReportArtifact.Document
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures

  setup do
    account = AccountsFixtures.user_fixture(preload: [:account]).account

    project =
      ProjectsFixtures.project_fixture(
        account_id: account.id,
        default_branch: "main",
        vcs_connection: [repository_full_handle: "tuist/app", provider: :github]
      )

    test_pid = self()
    stub(Environment, :github_app_configured?, fn -> true end)
    stub(FeatureFlags, :pull_request_artifacts_enabled?, fn _account -> true end)
    # The bundle is built with the assets, which tests don't need.
    stub(Document, :stylesheet, fn -> "" end)
    stub(Client, :get_comments, fn _ -> {:ok, []} end)
    stub(Client, :compare_commits, fn _ -> {:error, "Unexpected status code: 404"} end)

    stub(Client, :create_comment, fn _ ->
      send(test_pid, :comment)
      {:ok, %{}}
    end)

    stub(Client, :put_pull_request_artifact, fn artifact ->
      send(test_pid, {:artifact, artifact})
      {:ok, %{}}
    end)

    url = fn kind -> fn _ -> "https://tuist.dev/#{kind}" end end

    post = fn ->
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_ref: "refs/pull/7/merge",
        git_commit_sha: "bead",
        git_remote_url_origin: "https://github.com/tuist/app",
        preview_url: url.("preview"),
        preview_qr_code_url: url.("qr"),
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test-runs/#{test_run.id}" end,
        build_url: url.("build"),
        bundle_url: url.("bundle"),
        coverage_url: url.("coverage")
      })
    end

    %{account: account, project: project, post: post}
  end

  defp run(project, attrs) do
    {:ok, run} =
      [
        project_id: project.id,
        account_id: project.account_id,
        scheme: "AppTests",
        git_commit_sha: "bead",
        git_ref: "refs/pull/7/merge",
        test_modules: []
      ]
      |> Keyword.merge(attrs)
      |> RunsFixtures.test_fixture()

    run
  end

  defp text(html), do: html |> Floki.parse_document!() |> Floki.text(sep: " ") |> String.replace(~r/\s+/, " ")

  test "reports failed and flaky tests with how they did in other CI runs", %{project: project, post: post} do
    [failing, flaky] = for _ <- 1..2, do: Ecto.UUID.generate()
    now = NaiveDateTime.utc_now()

    reported = run(project, status: "failure")

    test_case_run = fn test_run, id, attrs ->
      RunsFixtures.test_case_run_fixture(
        Keyword.merge(
          [project_id: project.id, test_run_id: test_run.id, test_case_id: id, is_ci: true, ran_at: now],
          attrs
        )
      )
    end

    failed = test_case_run.(reported, failing, name: "<script>alert(1)</script>", status: "failure")

    RunsFixtures.test_case_failure_fixture(
      test_case_run_id: failed.id,
      message: "expected </span><img src=x>",
      path: "Tests/AppTests.swift",
      line_number: 42
    )

    test_case_run.(reported, flaky, name: "sometimes()", status: "success", is_flaky: true)

    earlier = run(project, status: "success", git_ref: "refs/heads/main", git_commit_sha: "cafe")
    days_ago = &NaiveDateTime.add(now, -&1, :day)

    for day <- 1..2, do: test_case_run.(earlier, failing, name: "f", status: "success", ran_at: days_ago.(day))
    test_case_run.(earlier, failing, name: "f", status: "failure", ran_at: days_ago.(3))
    # Out of the window, skipped, or not on CI: none of them says how reliable the test is.
    test_case_run.(earlier, failing, name: "f", status: "failure", ran_at: days_ago.(45))
    test_case_run.(earlier, failing, name: "f", status: "skipped", ran_at: days_ago.(1))

    RunsFixtures.test_case_run_fixture(
      project_id: project.id,
      test_run_id: earlier.id,
      test_case_id: failing,
      is_ci: false,
      status: "failure",
      ran_at: days_ago.(1)
    )

    test_case_run.(earlier, flaky, name: "s", status: "success", is_flaky: true, ran_at: days_ago.(5))
    for day <- 1..4, do: test_case_run.(earlier, flaky, name: "s", status: "success", ran_at: days_ago.(day))
    test_case_run.(earlier, flaky, name: "s", status: "success", ran_at: days_ago.(6))

    RunsFixtures.optimize_test_case_runs()

    post.()

    assert_receive {:artifact, artifact}
    assert artifact.repository_full_handle == "tuist/app"
    assert artifact.pull_request_number == 7
    assert artifact.name == "Tuist run report - #{project.account.name}.#{project.name}"

    refute artifact.html =~ "<script"
    refute artifact.html =~ "<img"

    text = text(artifact.html)
    assert text =~ "1 test failed"
    assert text =~ "<script>alert(1)</script>"
    assert text =~ "Tests/AppTests.swift:42 expected </span><img src=x>"
    assert text =~ "Passed in 2 of 3 other CI runs of the last 30 days"

    assert text =~
             "Flaked in 1 other CI run in the last 30 days, most recently on #{Calendar.strftime(days_ago.(5), "%-d %B %Y")}"

    # From the previous flake, five days ago, to this pull request's.
    assert text =~ "CI runs since the previous flake 4 passed 2 flaky"
  end

  test "shows the source of the changed lines no test covers", %{account: account, project: project, post: post} do
    CoverageFixtures.seed_history(
      account,
      [CoverageFixtures.commit("ba5e", [], 1), CoverageFixtures.commit("bead", ["ba5e"], 2)],
      branch_heads: [main: "ba5e"]
    )

    CoverageFixtures.run_with_coverage(
      project,
      account,
      [CoverageFixtures.file("Sources/Core.swift", [1, 1, 1, 1, 0, 1, 1, 1, 1], targets: ["Core"])],
      %{
        git_commit_sha: "bead",
        git_ref: "refs/pull/7/merge",
        is_pull_request: true,
        pull_request_number: 7,
        base_branch: "main",
        merge_base_sha: "ba5e"
      }
    )

    Commits.signal_complete(project, "bead")

    stub(Client, :compare_commits, fn %{base: "ba5e", head: "bead"} ->
      patch =
        "@@ -1,7 +1,9 @@\n one\n two\n-gone\n+three\n+four\n+five <T>\n six\n seven\n eight\n nine\n\\ No newline at end of file"

      {:ok,
       %{"files" => [%{"filename" => "Sources/Core.swift", "status" => "modified", "changes" => 4, "patch" => patch}]}}
    end)

    post.()

    assert_receive {:artifact, %{html: html}}

    lines =
      html
      |> Floki.parse_document!()
      |> Floki.find("[data-part=line]")
      |> Enum.map(
        &{&1 |> Floki.children() |> Enum.map(fn cell -> Floki.text(cell) end),
         Floki.attribute(&1, "data-uncovered") != []}
      )

    assert lines == [
             {["2", "two"], false},
             {["3", "three"], false},
             {["4", "four"], false},
             {["5", "five <T>"], true},
             {["6", "six"], false},
             {["7", "seven"], false},
             {["8", "eight"], false}
           ]

    assert html =~ "https://github.com/tuist/app/blob/bead/Sources/Core.swift#L5"
    assert text(html) =~ "Nothing failed, one thing to look at"
  end

  test "doesn't say tests passed when none ran", %{project: project, post: post} do
    skipped = run(project, status: "success")

    CommandEventsFixtures.command_event_fixture(
      project_id: project.id,
      name: "test",
      test_run_id: skipped.id,
      test_targets: ["ATests", "BTests"],
      local_test_target_hits: ["ATests"],
      remote_test_target_hits: ["BTests"]
    )

    post.()
    assert_receive {:artifact, %{html: html}}
    assert text(html) =~ "No tests needed to run"
    assert text(html) =~ "Tests run 0 Skipped by selective testing"
    refute text(html) =~ ~r/everything passed|all passed/i

    # Nothing says why this one reported no tests.
    run(project, scheme: "OtherTests", status: "success")

    post.()
    assert_receive {:artifact, %{html: html}}
    assert text(html) =~ "Nothing failed, no tests ran"
    assert text(html) =~ "Tests run 0 No results reported"
    refute text(html) =~ ~r/everything passed|all passed/i
  end

  test "keeps the comment when the artifact can't be published", %{project: project, post: post} do
    run(project, status: "success")
    stub(Client, :put_pull_request_artifact, fn _ -> {:error, "Unexpected status code: 422"} end)
    assert {:ok, _} = post.()
    assert_received :comment

    stub(Document, :render, fn _report, _stylesheet -> raise "broken" end)
    assert {:ok, _} = post.()
    assert_received :comment
  end

  test "publishes nothing while the account's flag is off or for GitHub Enterprise Server", %{
    project: project,
    post: post
  } do
    run(project, status: "success")
    reject(&Client.put_pull_request_artifact/1)

    stub(FeatureFlags, :pull_request_artifacts_enabled?, fn _account -> false end)
    post.()
    assert_received :comment

    stub(FeatureFlags, :pull_request_artifacts_enabled?, fn _account -> true end)
    stub(VCS, :installation_api_url, fn _installation -> "https://github.example.com/api/v3" end)
    post.()
    assert_received :comment
  end
end
