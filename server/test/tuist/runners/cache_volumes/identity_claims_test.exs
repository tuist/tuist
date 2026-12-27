defmodule Tuist.Runners.CacheVolumes.IdentityClaimsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Mimic

  alias Tuist.FeatureFlags
  alias Tuist.GitHub.Client, as: GitHubClient
  alias Tuist.KeyValueStore
  alias Tuist.Repo
  alias Tuist.Runners.CacheVolumes.Identity
  alias Tuist.Runners.CacheVolumes.Volume
  alias Tuist.Runners.Profile
  alias Tuist.Runners.RunnerSession
  alias Tuist.VCS
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup do
    stub(KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)
    stub(VCS, :get_github_app_installation_for_account, fn _ -> {:ok, %{installation_id: "99", client_url: nil}} end)
    account = AccountsFixtures.account_fixture()

    job = %{
      provider: "github",
      account_id: account.id,
      workflow_job_id: System.unique_integer([:positive]),
      workflow_run_id: 321,
      run_attempt: 1,
      repository: "org/repo"
    }

    %{account: account, job: job}
  end

  defp bind(job, claims) do
    Repo.insert!(%RunnerSession{
      account_id: job.account_id,
      workflow_job_id: job.workflow_job_id,
      executed_workflow_job_id: job.workflow_job_id,
      fleet_name: "linux",
      pod_name: "pod",
      node_name: "node",
      platform: :linux,
      vcpus: 2,
      memory_gb: 8,
      billing_multiplier: 10_000,
      started_at: DateTime.utc_now(),
      execution_identity:
        Map.merge(
          %{
            "workflow_job_id" => job.workflow_job_id,
            "repository_id" => "123",
            "repository" => "org/repo",
            "ref" => "refs/heads/main",
            "ref_type" => "branch",
            "event_name" => "push",
            "run_id" => "321",
            "run_attempt" => "1"
          },
          claims
        )
    })
  end

  defp default_branch(branch) do
    stub(GitHubClient, :get_repository, fn _, "org/repo" ->
      {:ok, %{"id" => 123, "full_name" => "org/repo", "default_branch" => branch}}
    end)
  end

  test "a push job's identity comes from its token without reading the run", %{job: job} do
    bind(job, %{})
    default_branch("main")
    reject(&GitHubClient.get_workflow_run/1)

    assert {:ok,
            %{repository_id: 123, trusted: true, same_repository: true, default_branch: "main", writer_branch: "main"}} =
             Identity.resolve(job)
  end

  test "a push to another branch or a tag is the repository's own but not the default branch", %{job: job} do
    default_branch("main")
    reject(&GitHubClient.get_workflow_run/1)

    bind(job, %{"ref" => "refs/tags/v1.0", "ref_type" => "tag"})
    assert {:ok, %{trusted: false, same_repository: true, writer_branch: "v1.0"}} = Identity.resolve(job)
  end

  test "a tag named like the default branch never saves as the default branch", %{job: job} do
    default_branch("main")
    reject(&GitHubClient.get_workflow_run/1)

    bind(job, %{"ref" => "refs/tags/main", "ref_type" => "tag", "event_name" => "workflow_dispatch"})
    assert {:ok, %{trusted: false, same_repository: true, writer_branch: "main"}} = Identity.resolve(job)
  end

  describe "merge queue jobs" do
    # main <- pull request 7 <- pull request 8: a queue ref names its pull
    # request and the commit it builds on.
    @main_sha String.duplicate("a", 40)
    @first_sha String.duplicate("b", 40)
    @second_sha String.duplicate("c", 40)
    @first "gh-readonly-queue/main/pr-7-" <> @main_sha
    @second "gh-readonly-queue/main/pr-8-" <> @first_sha

    setup %{account: account, job: job} do
      default_branch("main")
      reject(&GitHubClient.get_workflow_run/1)
      bind(job, %{"event_name" => "merge_group", "ref" => "refs/heads/" <> @second})

      profile =
        Repo.insert!(%Profile{
          account_id: account.id,
          name: "queue",
          platform: :linux,
          vcpus: 4,
          memory_gb: 16
        })

      %{profile: profile, job: Map.put(job, :requested_dispatch_label, Profile.dispatch_label(profile))}
    end

    # The head repository of each pull request, the commits on main and the queue refs GitHub lists.
    defp queue(head_repositories, on_main, refs) do
      stub(GitHubClient, :get_pull_request, fn %{repository_full_handle: "org/repo", pr_number: number} ->
        case head_repositories do
          %{^number => :unavailable} -> {:error, :server_error}
          %{^number => nil} -> {:ok, %{"head" => %{"repo" => nil}}}
          %{^number => id} -> {:ok, %{"head" => %{"repo" => %{"id" => id}}}}
        end
      end)

      stub(GitHubClient, :compare_commits, fn %{base: sha, head: "main"} ->
        {:ok, %{"status" => if(sha in on_main, do: "ahead", else: "diverged")}}
      end)

      stub(GitHubClient, :list_matching_refs, fn %{prefix: "heads/gh-readonly-queue/main/"} ->
        {:ok, for({ref, sha} <- refs, do: %{"ref" => "refs/heads/" <> ref, "object" => %{"sha" => sha}})}
      end)
    end

    test "save under their queue ref, never as the default branch, when the queue holds only the repository's own pull requests",
         %{job: job} do
      queue(%{7 => 123, 8 => 123}, [@main_sha], [{@first, @first_sha}, {@second, @second_sha}])

      for job <- [job, Map.delete(job, :requested_dispatch_label)] do
        assert {:ok, %{trusted: false, same_repository: true, writer_branch: @second}} = Identity.resolve(job)
      end
    end

    test "never read the queue when a profile limited to specific branches doesn't name it", %{job: job, profile: profile} do
      reject(&GitHubClient.get_pull_request/1)
      reject(&GitHubClient.compare_commits/1)
      reject(&GitHubClient.list_matching_refs/1)

      profile
      |> Ecto.Changeset.change(cache_writer_all_branches: false, cache_writer_branches: ["*"])
      |> Repo.update!()

      assert {:ok, %{same_repository: true, writer_branch: nil, read_only_reason: "runner_profile"}} =
               Identity.resolve(job)
    end

    test "escape the base branch's name", %{job: job} do
      base = "release#1/é"
      ref = "gh-readonly-queue/#{base}/pr-7-#{@main_sha}"
      Repo.delete_all(RunnerSession)
      bind(job, %{"event_name" => "merge_group", "ref" => "refs/heads/" <> ref})
      stub(GitHubClient, :get_pull_request, fn _ -> {:ok, %{"head" => %{"repo" => %{"id" => 123}}}} end)

      expect(GitHubClient, :compare_commits, fn %{head: "release%231/%C3%A9"} -> {:ok, %{"status" => "ahead"}} end)

      assert {:ok, %{writer_branch: ^ref}} = Identity.resolve(job)
    end

    test "ignore a fork's pull request that already merged", %{job: job} do
      queue(%{7 => 999, 8 => 123}, [@main_sha, @first_sha], [{@second, @second_sha}])
      assert {:ok, %{writer_branch: @second}} = Identity.resolve(job)
    end

    test "never save when any queued pull request they build may come from a fork", %{job: job} do
      refs = [{@first, @first_sha}, {@second, @second_sha}]

      for {name, head_repositories, on_main, refs} <- [
            {"its own is a fork's", %{7 => 123, 8 => 999}, [@main_sha], refs},
            {"the one before it is a fork's", %{7 => 999, 8 => 123}, [@main_sha], refs},
            {"the fork was deleted", %{7 => nil, 8 => 123}, [@main_sha], refs},
            {"a pull request can't be read", %{7 => :unavailable, 8 => 123}, [@main_sha], refs},
            {"the one before it left the queue", %{7 => 123, 8 => 123}, [@main_sha], [{@second, @second_sha}]},
            {"the queue doesn't start at main", %{7 => 123, 8 => 123}, [], refs}
          ] do
        queue(head_repositories, on_main, refs)
        assert {^name, {:ok, %{same_repository: true, writer_branch: nil}}} = {name, Identity.resolve(job)}
      end

      queue(%{7 => 123, 8 => 123}, [@main_sha], refs)
      stub(GitHubClient, :list_matching_refs, fn _ -> {:error, :server_error} end)
      assert {:ok, %{writer_branch: nil}} = Identity.resolve(job)
    end
  end

  test "the default branch the volumes recorded stands in when GitHub cannot answer", %{account: account, job: job} do
    bind(job, %{"event_name" => "schedule"})
    stub(GitHubClient, :get_repository, fn _, _ -> {:error, :server_error} end)
    reject(&GitHubClient.get_workflow_run/1)

    Repo.insert!(%Volume{
      account_id: account.id,
      repository_id: 123,
      scope_id: "123",
      repository: "org/repo",
      default_branch: "main",
      key: "gradle",
      architecture: "amd64",
      uid: 1001
    })

    assert {:ok, %{trusted: true, writer_branch: "main", default_branch: "main"}} = Identity.resolve(job)
  end

  test "without any default branch a push job reads but saves nothing", %{job: job} do
    bind(job, %{})
    stub(GitHubClient, :get_repository, fn _, _ -> {:error, :server_error} end)
    stub(GitHubClient, :get_workflow_run, fn _ -> {:error, :server_error} end)

    assert {:ok, identity} = Identity.resolve(job)
    assert identity == %{repository_id: 123, trusted: false, same_repository: true, writer_branch: nil}
  end

  test "a pull request job still reads the run, and reads without saving when GitHub cannot answer", %{job: job} do
    bind(job, %{"event_name" => "pull_request", "ref" => "refs/pull/7/merge", "head_ref" => "feature"})
    stub(GitHubClient, :get_workflow_run, fn _ -> {:error, :server_error} end)

    assert {:ok, identity} = Identity.resolve(job)
    assert identity == %{repository_id: 123, trusted: false, same_repository: false, writer_branch: nil}

    run = %{
      "id" => 321,
      "run_attempt" => 1,
      "head_repository" => %{"id" => 123},
      "head_branch" => "feature",
      "event" => "pull_request",
      "pull_requests" => [%{"head" => %{"repo" => %{"id" => 123}, "ref" => "feature"}}],
      "repository" => %{"id" => 123}
    }

    stub(GitHubClient, :get_workflow_run, fn _ -> {:ok, run} end)
    default_branch("main")

    assert {:ok, %{same_repository: true, writer_branch: "feature", default_branch: "main"}} = Identity.resolve(job)
  end

  test "claims for another job, run attempt or repository are ignored", %{job: job} do
    for claims <- [
          %{"workflow_job_id" => job.workflow_job_id + 1},
          %{"run_attempt" => "2"},
          %{"repository" => "org/other"}
        ] do
      session = bind(job, claims)
      expect(GitHubClient, :get_workflow_run, fn _ -> {:error, :server_error} end)
      assert {:error, :unavailable} = Identity.resolve(job)
      Repo.delete!(session)
    end
  end

  test "stored claims stop applying once the account loses the flag", %{job: job} do
    bind(job, %{})
    stub(FeatureFlags, :runner_oidc_execution_enabled?, fn _ -> false end)
    expect(GitHubClient, :get_workflow_run, fn _ -> {:error, :server_error} end)

    assert {:error, :unavailable} = Identity.resolve(job)
  end

  test "a session bound by GitHub's report alone resolves through the run as before", %{job: job} do
    bind(job, %{})
    Repo.update_all(RunnerSession, set: [execution_identity: nil])
    expect(GitHubClient, :get_workflow_run, fn _ -> {:error, :server_error} end)

    assert {:error, :unavailable} = Identity.resolve(job)
  end
end
