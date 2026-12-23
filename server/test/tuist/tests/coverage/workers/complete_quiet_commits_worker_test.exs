defmodule Tuist.Tests.Coverage.Workers.CompleteQuietCommitsWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  import Ecto.Query

  alias Tuist.Repo
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.Coverage.Gates
  alias Tuist.Tests.Coverage.Gates.Workers.CheckRunWorker
  alias Tuist.Tests.Coverage.Workers.CompleteQuietCommitsWorker
  alias Tuist.Tests.CoverageCommit
  alias Tuist.Tests.CoverageReceipt
  alias Tuist.VCS
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    account = AccountsFixtures.user_fixture(preload: [:account]).account
    project = ProjectsFixtures.project_fixture(account_id: account.id, default_branch: "main")
    %{account: account, project: project}
  end

  test "completes a commit once no run reported for two hours", %{project: project, account: account} do
    measure(project, account, "quiet")
    measure(project, account, "recent")
    quiet_for(project, "quiet", 121)
    quiet_for(project, "recent", 119)
    before = Commits.summary(project.id, "quiet")

    assert :ok = perform_job(CompleteQuietCommitsWorker, %{})

    completed = Commits.summary(project.id, "quiet")
    assert {Commits.status(completed), completed.completeness} == {:complete, "inferred"}

    assert Map.drop(completed, [:complete, :completeness, :updated_at]) ==
             Map.drop(before, [:complete, :completeness, :updated_at])

    assert Commits.status(Commits.summary(project.id, "recent")) == :in_progress
  end

  test "waits while a report of the commit is still being stored", %{project: project, account: account} do
    measure(project, account, "abc123")
    quiet_for(project, "abc123", 180)
    CoverageFixtures.run_with_coverage(project, account, [file("Sources/B.swift", [1])], %{recompute: false})

    assert :ok = perform_job(CompleteQuietCommitsWorker, %{})
    assert Commits.status(Commits.summary(project.id, "abc123")) == :in_progress
  end

  test "a later run joins the figure and a later signal replaces the inference", %{project: project, account: account} do
    measure(project, account, "abc123")
    quiet_for(project, "abc123", 180)
    assert :ok = perform_job(CompleteQuietCommitsWorker, %{})

    CoverageFixtures.run_with_coverage(project, account, [file("Sources/B.swift", [1])])

    assert %{complete: true, completeness: "inferred", covered_lines: 2, executable_lines: 3} =
             Commits.summary(project.id, "abc123")

    assert %{complete: true, completeness: "signal"} = Commits.signal_complete(project, "abc123")
  end

  test "is incomplete while it lacks a scheme every recent signalled commit had", %{project: project, account: account} do
    for n <- 1..5 do
      measure(project, account, "base#{n}", "App", hours_ago(5))
      # Only some commits run this one, so it isn't expected of any.
      if n == 1, do: measure(project, account, "base#{n}", "Nightly", hours_ago(5))
      measure(project, account, "base#{n}", "UITests", hours_ago(5))
      Commits.signal_complete(project, "base#{n}")
    end

    for sha <- ["arrives", "signals"] do
      measure(project, account, sha)
      quiet_for(project, sha, 180)
    end

    assert :ok = perform_job(CompleteQuietCommitsWorker, %{})

    for sha <- ["arrives", "signals"] do
      summary = Commits.summary(project.id, sha)
      assert {Commits.status(summary), Commits.gap_reasons(summary)} == {:incomplete, [:missing_schemes]}
    end

    # Another run of a scheme it has doesn't make up for the missing one.
    measure(project, account, "arrives")
    summary = Commits.summary(project.id, "arrives")
    assert {Commits.status(summary), Commits.gap_reasons(summary)} == {:incomplete, [:missing_schemes]}

    # The scheme's job reports after all, or the pipeline says it isn't coming.
    measure(project, account, "arrives", "UITests")
    Commits.signal_complete(project, "signals")

    for sha <- ["arrives", "signals"] do
      summary = Commits.summary(project.id, sha)
      assert {Commits.status(summary), Commits.gap_reasons(summary)} == {:complete, []}
    end
  end

  test "updates the pull request comment of a recent commit only", %{project: project, account: account} do
    for {sha, hours} <- [{"recent", 3}, {"old", 25}] do
      measure(project, account, sha)
      quiet_for(project, sha, hours * 60)
    end

    expect(VCS, :enqueue_coverage_pull_request_comment, 1, fn _project, %{git_commit_sha: "recent"} -> :skipped end)

    assert :ok = perform_job(CompleteQuietCommitsWorker, %{})
    assert Commits.status(Commits.summary(project.id, "old")) == :complete
  end

  test "reports the coverage gate check of a pull request that never signalled", %{project: project, account: account} do
    {:ok, _} = Gates.update_policy(project, %{enabled: true})
    {:ok, _} = Gates.create_rule(project, %{total_minimum_fail: 50.0})

    CoverageFixtures.run_with_coverage(project, account, [file("Sources/A.swift", [1, 0])], %{
      git_commit_sha: "quiet",
      git_ref: "refs/pull/7/merge",
      is_pull_request: true,
      pull_request_number: 7
    })

    refute_enqueued(worker: CheckRunWorker)
    quiet_for(project, "quiet", 180)

    assert :ok = perform_job(CompleteQuietCommitsWorker, %{})
    assert_enqueued(worker: CheckRunWorker, args: %{project_id: project.id, git_commit_sha: "quiet"})
  end

  defp file(path, counts), do: CoverageFixtures.file(path, counts)

  defp measure(project, account, sha, scheme \\ "App", ran_at \\ NaiveDateTime.utc_now()) do
    CoverageFixtures.run_with_coverage(project, account, [file("Sources/A.swift", [1, 0])], %{
      git_commit_sha: sha,
      scheme: scheme,
      ran_at: ran_at
    })
  end

  defp hours_ago(hours), do: NaiveDateTime.add(NaiveDateTime.utc_now(), -hours, :hour)

  # As if the commit's last run had reported this many minutes ago.
  defp quiet_for(project, sha, minutes) do
    at = DateTime.add(DateTime.utc_now(), -minutes, :minute)

    Repo.update_all(from(c in CoverageCommit, where: c.project_id == ^project.id and c.git_commit_sha == ^sha),
      set: [updated_at: DateTime.truncate(at, :second), ran_at: at]
    )

    Repo.update_all(from(r in CoverageReceipt, where: r.project_id == ^project.id and r.git_commit_sha == ^sha),
      set: [inserted_at: at]
    )
  end
end
