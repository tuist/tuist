defmodule Tuist.Tests.Coverage.Gates.Workers.CheckRunWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  import Ecto.Query

  alias Tuist.GitHub.Client
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.Coverage.Gates
  alias Tuist.Tests.Coverage.Gates.Workers.CheckRunWorker
  alias Tuist.Tests.Coverage.Workers.CommitWorker
  alias Tuist.VCS
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    account = AccountsFixtures.user_fixture(preload: [:account]).account

    project =
      ProjectsFixtures.project_fixture(
        account_id: account.id,
        default_branch: "main",
        vcs_connection: [repository_full_handle: "tuist/app"]
      )

    test_pid = self()
    stub(VCS, :github_app_credentials, fn _installation -> %{} end)
    stub(VCS, :changed_lines, fn _, _, _ -> {:error, :not_found} end)
    stub(Client, :get_git_commit, fn _params -> {:ok, %{"message" => "Change", "parents" => [%{"sha" => "m"}]}} end)

    stub(Client, :create_check_run, fn params ->
      send(test_pid, {:created, params})
      {:ok, %{"id" => 42}}
    end)

    stub(Client, :update_check_run, fn params ->
      send(test_pid, {:updated, params})
      {:ok, %{}}
    end)

    %{account: account, project: project}
  end

  defp measure(project, account, covered) do
    CoverageFixtures.run_with_coverage(
      project,
      account,
      [CoverageFixtures.file("Sources/Core.swift", List.duplicate(1, covered) ++ List.duplicate(0, 10 - covered))],
      %{git_commit_sha: "p", git_ref: "refs/pull/7/merge", is_pull_request: true, pull_request_number: 7}
    )

    Commits.signal_complete(project, "p")
    # The fold the run's report scheduled has run.
    Tuist.Repo.delete_all(from(j in Oban.Job, where: j.worker == ^inspect(CommitWorker)))
  end

  defp turn_on(project, values) do
    {:ok, _} = Gates.update_policy(project, %{enabled: true})
    {:ok, _} = Gates.create_rule(project, values)
  end

  defp perform(project, attempt \\ 1) do
    CheckRunWorker.perform(%Oban.Job{
      id: 1,
      worker: inspect(CheckRunWorker),
      attempt: attempt,
      args: %{"project_id" => project.id, "git_commit_sha" => "p"}
    })
  end

  test "queues nothing for a project without rules or with its gate off", %{project: project, account: account} do
    measure(project, account, 1)
    refute_enqueued(worker: CheckRunWorker)

    {:ok, _} = Gates.create_rule(project, %{total_minimum_fail: 50.0})
    measure(project, account, 1)
    refute_enqueued(worker: CheckRunWorker)

    {:ok, _} = Gates.update_policy(project, %{enabled: true})
    measure(project, account, 1)
    assert_enqueued(worker: CheckRunWorker, args: %{project_id: project.id, git_commit_sha: "p"})
  end

  test "fails on GitHub's merge checkout's head, and stays accepted when folded again", %{
    project: project,
    account: account
  } do
    turn_on(project, %{total_minimum_fail: 50.0})
    measure(project, account, 4)

    stub(Client, :get_git_commit, fn _params ->
      {:ok, %{"message" => "Merge h1 into m", "parents" => [%{"sha" => "m"}, %{"sha" => "h1"}]}}
    end)

    assert :ok = perform(project)
    assert_received {:created, %{head_sha: "h1", name: "tuist/coverage", conclusion: "action_required"} = created}
    assert [%{identifier: "accept_coverage"}] = created.actions
    assert created.output.summary =~ "40.0%, below 50.0%"

    check = Gates.get_check(project, "h1")
    assert check.id == created.external_id
    assert check.evaluated_at
    {:ok, _} = Gates.accept(check, %{handle: "octocat", user_github_id: nil})
    assert :ok = perform(project)
    assert_received {:updated, %{check_run_id: 42, conclusion: "success", actions: []} = updated}
    assert updated.output.summary =~ "Accepted by @octocat"

    # The next commit isn't accepted.
    stub(Client, :get_git_commit, fn _params ->
      {:ok, %{"message" => "Merge h2 into m", "parents" => [%{"sha" => "m"}, %{"sha" => "h2"}]}}
    end)

    assert :ok = perform(project)
    assert_received {:created, %{head_sha: "h2", conclusion: "action_required"}}
  end

  test "clears a failed check folded again after the gate was turned off", %{project: project, account: account} do
    turn_on(project, %{total_minimum_fail: 50.0})
    measure(project, account, 4)
    assert :ok = perform(project)
    assert_received {:created, %{conclusion: "action_required"}}

    {:ok, _} = Gates.update_policy(project, %{enabled: false})
    assert :ok = perform(project)
    assert_received {:updated, %{check_run_id: 42, conclusion: "neutral", actions: []}}
  end

  test "passes a pull request that touches no module with a rule", %{project: project, account: account} do
    turn_on(project, %{module: "Other", total_minimum_fail: 50.0})
    measure(project, account, 1)
    assert :ok = perform(project)
    assert_received {:created, %{conclusion: "success", output: %{title: "No coverage rule applied"}}}
    assert Gates.get_check(project, "p").evaluated_at == nil
  end

  test "keeps a head that merged the base branch into itself", %{project: project, account: account} do
    turn_on(project, %{total_minimum_warn: 50.0})
    measure(project, account, 4)

    stub(Client, :get_git_commit, fn _params ->
      {:ok, %{"message" => "Merge branch 'main' into feature", "parents" => [%{"sha" => "h1"}, %{"sha" => "m"}]}}
    end)

    assert :ok = perform(project)
    assert_received {:created, %{head_sha: "p", conclusion: "neutral", actions: []}}
  end

  test "waits for late runs, then reports a pull request without coverage as neutral", %{project: project} do
    turn_on(project, %{total_minimum_fail: 50.0})

    stub(Client, :list_commit_pull_requests, fn %{sha: "p"} ->
      {:ok, [%{"state" => "open", "number" => 7, "head" => %{"sha" => "p"}}]}
    end)

    assert Commits.signal_complete(project, "p") == nil
    assert_enqueued(worker: CheckRunWorker, args: %{git_commit_sha: "p"})

    assert {:snooze, _} = perform(project)
    assert_received {:created, %{status: "in_progress"} = created}
    refute Map.has_key?(created, :conclusion)

    assert :ok = perform(project, 4)
    assert_received {:updated, %{status: "completed", conclusion: "neutral"}}
    assert Gates.get_check(project, "p").evaluated_at == nil
  end

  test "stays in progress while the commit is about to be folded again", %{project: project, account: account} do
    turn_on(project, %{total_minimum_fail: 50.0})
    measure(project, account, 4)
    CommitWorker.enqueue(project.id, "p")

    assert {:snooze, _} = perform(project)
    assert_received {:created, %{status: "in_progress"} = created}
    refute Map.has_key?(created, :conclusion)

    Tuist.Repo.delete_all(Oban.Job)
    assert :ok = perform(project, 2)
    assert_received {:updated, %{status: "completed", conclusion: "action_required"}}
  end

  # Until then a patch would leave out the files read from other commits' runs.
  test "stays in progress while the commit's files are moved to its place", %{project: project, account: account} do
    turn_on(project, %{total_minimum_fail: 50.0})
    measure(project, account, 4)
    Tuist.Repo.delete_all(Oban.Job)
    %{git_repository_id: repository_id} = Commits.summary(project.id, "p")

    Tuist.GitHistory.record_listing(repository_id, "p", [%{path: "Sources/Core.swift", git_blob_id: "b", mode: 0o100644}],
      files_count: 1
    )

    assert {:snooze, _} = perform(project)
    assert_received {:created, %{status: "in_progress"}}

    CoverageFixtures.settle_account_file_changes(account.id)
    assert :ok = perform(project, 2)
    assert_received {:updated, %{status: "completed", conclusion: "action_required"}}
  end

  test "gives a commit that heads no open pull request no check", %{project: project} do
    turn_on(project, %{total_minimum_fail: 50.0})

    stub(Client, :list_commit_pull_requests, fn _params ->
      {:ok, [%{"state" => "closed", "number" => 6, "head" => %{"sha" => "p"}}]}
    end)

    assert :ok = perform(project, 4)
    refute_received {:created, _}
  end
end
