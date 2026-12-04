defmodule Tuist.Runners.GitLabTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query
  import Mimic

  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.Claim
  alias Tuist.Runners.Claims
  alias Tuist.Runners.Concurrency
  alias Tuist.Runners.ConcurrencyLimit
  alias Tuist.Runners.Dispatch
  alias Tuist.Runners.GitLab
  alias Tuist.Runners.GitLab.Cache
  alias Tuist.Runners.GitLab.Client
  alias Tuist.Runners.GitLab.Job
  alias Tuist.Runners.JobReportToken
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Runners.WorkflowJobs
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup :verify_on_exit!

  setup do
    %{account: account} = AccountsFixtures.organization_fixture(preload: [:account])
    # The stubbed target is a 16 vCPU / 48 GB macOS guest, larger than Air's limit.
    Concurrency.raise_to_plan_defaults(account, :pro)
    pin_small_paid_limits(account.id)
    stub(Allowance, :exhausted?, fn _ -> false end)

    stub(Dispatch, :resolve_dispatch_target, fn _, [label] ->
      {:ok, %{pool_name: "pool-macos", requested_dispatch_label: label, platform: :macos, vcpus: 16, memory_gb: 48}}
    end)

    {:ok, connection} =
      GitLab.save_connection(account.id, %{
        url: "https://gitlab.com",
        runner_token: "glrt-secret"
      })

    reject(&Req.request/1)
    stub(Client, :update_job, fn _, _, _, _ -> {:ok, %{}} end)
    stub(Client, :write_trace, fn _, _, _ -> {:ok, nil} end)
    %{account: account, connection: connection}
  end

  defp payload do
    %{
      "id" => System.unique_integer([:positive]),
      "token" => "job-secret",
      "job_info" => %{"name" => "test", "project_id" => 123},
      "git_info" => %{
        "repo_url" => "https://gitlab-ci-token:job-secret@gitlab.com/acme/mobile.git",
        "sha" => "abc",
        "ref" => "main"
      },
      "variables" => [
        %{"key" => "CI_PIPELINE_ID", "value" => "42"},
        %{"key" => "CI_JOB_TAGS", "value" => ~s(["tuist-macos"])},
        %{"key" => "SECRET", "value" => "private-value", "masked" => true}
      ]
    }
  end

  test "encrypts reusable tokens and preserves them on blank rotation", %{account: account, connection: connection} do
    assert {:ok, updated} = GitLab.save_connection(account.id, %{url: "https://gitlab.com/", runner_token: ""})
    assert updated.runner_token == "glrt-secret"
    assert updated.id == connection.id
    %{rows: [[stored]]} = Repo.query!("SELECT runner_token FROM runner_gitlab_connections WHERE id = $1", [connection.id])
    refute stored =~ "glrt-secret"
    refute inspect(updated) =~ "glrt-secret"
  end

  test "encrypts the optional API token and preserves it on blank rotation", %{account: account, connection: connection} do
    assert is_nil(connection.api_token)
    assert {:ok, updated} = GitLab.save_connection(account.id, %{id: connection.id, api_token: "glpat-secret"})
    assert updated.api_token == "glpat-secret"
    %{rows: [[stored]]} = Repo.query!("SELECT api_token FROM runner_gitlab_connections WHERE id = $1", [connection.id])
    refute stored =~ "glpat-secret"
    refute inspect(updated) =~ "glpat-secret"

    assert {:ok, kept} = GitLab.save_connection(account.id, %{id: connection.id, runner_token: "", api_token: ""})
    assert kept.api_token == "glpat-secret"
    assert kept.runner_token == "glrt-secret"
  end

  test "maps and encrypts exactly the acquired job in one transaction", %{connection: connection, account: account} do
    payload = payload()
    expect(Client, :request_job, fn ^connection -> {:ok, payload} end)
    assert {:ok, 1} = GitLab.poll(connection)
    job = Repo.one!(Job)
    assert job.workflow_job_id >= 2_000_000_000_000_000
    assert job.job_id == payload["id"]
    assert job.account_id == account.id
    assert job.project_path == "acme/mobile"
    assert JSON.decode!(job.payload) == payload
    assert Repo.get!(WorkflowJob, job.workflow_job_id).provider == "gitlab"

    %{rows: [[encrypted]]} =
      Repo.query!("SELECT payload FROM runner_gitlab_jobs WHERE workflow_job_id = $1", [job.workflow_job_id])

    refute encrypted =~ "job-secret"
    refute inspect(job) =~ "private-value"
    assert {:ok, acquisition} = GitLab.mint_acquisition(account.id, job.workflow_job_id)
    refute inspect(acquisition) =~ "glrt-secret"
    assert {:ok, %{workflow_job_id: id}} = JobReportToken.verify(acquisition.report_token)
    assert id == job.workflow_job_id
    assert {:error, :not_found} = GitLab.mint_acquisition(account.id + 1, id)
  end

  test "writes the waiting section the executor continues from", %{connection: connection, account: account} do
    payload = payload()
    test_pid = self()
    expect(Client, :request_job, fn ^connection -> {:ok, payload} end)

    expect(Client, :write_trace, fn "https://gitlab.com", ^payload, trace ->
      send(test_pid, {:waiting_trace, trace})
      {:ok, nil}
    end)

    assert {:ok, 1} = GitLab.poll(connection)
    assert_received {:waiting_trace, trace}
    job = Repo.one!(Job)
    unix = DateTime.to_unix(job.inserted_at)

    # GitLab reads the first line's timestamp header as the whole log's format.
    assert trace ==
             Calendar.strftime(job.inserted_at, "%Y-%m-%dT%H:%M:%S") <>
               ".000000Z 00O section_start:#{unix}:tuist_waiting_for_runner\r\e[0K" <>
               "Waiting for a Tuist runner for tuist-macos (16 vCPU, 48 GB)\n"

    assert {:ok, %{waiting_trace: ^trace}} = GitLab.mint_acquisition(account.id, job.workflow_job_id)
  end

  test "writes the waiting section without a timestamp when the job turns timestamps off", %{connection: connection} do
    payload = Map.update!(payload(), "variables", &(&1 ++ [%{"key" => "FF_TIMESTAMPS", "value" => "false"}]))
    test_pid = self()
    expect(Client, :request_job, fn _ -> {:ok, payload} end)
    expect(Client, :write_trace, fn _, _, trace -> send(test_pid, {:waiting_trace, trace}) end)

    assert {:ok, 1} = GitLab.poll(connection)
    assert_received {:waiting_trace, "section_start:" <> _}
  end

  test "does not write a waiting section for a job it rejects", %{connection: connection} do
    payload = put_in(payload(), ["variables"], [%{"key" => "CI_JOB_TAGS", "value" => ~s(["other"])}])
    expect(Client, :request_job, fn _ -> {:ok, payload} end)
    expect(Client, :reject_job, fn _, ^payload, _ -> {:ok, nil} end)
    reject(&Client.write_trace/3)

    assert {:error, :invalid_job_tags} = GitLab.poll(connection)
  end

  test "report tokens carry the coordinator's project and ref protection", %{connection: connection, account: account} do
    for protected? <- [true, false] do
      identity = mint_identity(connection, account, %{"protected" => protected?})

      assert identity.gitlab_instance == Cache.instance_id("https://gitlab.com")
      assert identity.gitlab_project_id == 123
      assert identity.ref_protected == protected?
    end
  end

  # Treating an unknown ref as unprotected would put a protected branch's
  # archives in the namespace unprotected pipelines write to. A pipeline can
  # override CI_COMMIT_REF_PROTECTED, so it is never a substitute.
  test "report tokens get no cache scope without the coordinator's ref protection", %{
    connection: connection,
    account: account
  } do
    for git_info <- [%{}, %{"protected" => nil}, %{"protected" => "true"}] do
      identity =
        mint_identity(connection, account, git_info, [%{"key" => "CI_COMMIT_REF_PROTECTED", "value" => "true"}])

      refute Map.has_key?(identity, :ref_protected), inspect(git_info)
      refute Map.has_key?(identity, :gitlab_project_id)
    end
  end

  defp mint_identity(connection, account, git_info, variables \\ []) do
    payload =
      payload()
      |> Map.update!("git_info", &Map.merge(&1, git_info))
      |> Map.update!("variables", &(&1 ++ variables))

    job =
      Repo.insert!(%Job{
        account_id: account.id,
        connection_id: connection.id,
        url: "https://gitlab.com",
        job_id: payload["id"],
        project_path: "acme/mobile",
        pipeline_id: 42,
        payload: JSON.encode!(payload)
      })

    :ok =
      WorkflowJobs.enqueue_many_if_missing([
        %{
          workflow_job_id: job.workflow_job_id,
          provider: "gitlab",
          account_id: account.id,
          fleet_name: "pool-macos",
          requested_dispatch_label: "tuist-macos",
          platform: "macos",
          vcpus: 4,
          memory_gb: 16
        }
      ])

    assert {:ok, acquisition} = GitLab.mint_acquisition(account.id, job.workflow_job_id)
    assert {:ok, identity} = JobReportToken.verify(acquisition.report_token)
    identity
  end

  test "does not acquire jobs when access or allowance is disabled", %{connection: connection} do
    reject(&Client.request_job/1)
    stub(Environment, :runners_available?, fn -> false end)
    assert {:ok, :inactive} = GitLab.poll(connection)
    stub(Allowance, :exhausted?, fn _ -> true end)
    assert {:ok, :inactive} = GitLab.poll(connection)
  end

  test "one connection routes each job using its own tags", %{connection: connection, account: account} do
    for platform <- [:linux, :macos] do
      label = "tuist-#{platform}"

      payload =
        put_in(payload(), ["variables"], [
          %{"key" => "CI_JOB_TAGS", "value" => JSON.encode!(["ci", label])},
          %{"key" => "CI_RUNNER_TAGS", "value" => ~s(["tuist-linux","tuist-macos"])}
        ])

      expect(Client, :request_job, fn ^connection -> {:ok, payload} end)

      expect(Dispatch, :resolve_dispatch_target, fn %{id: id}, [^label] ->
        assert id == account.id

        {:ok,
         %{pool_name: "pool-#{platform}", requested_dispatch_label: label, platform: platform, vcpus: 4, memory_gb: 16}}
      end)

      assert {:ok, 1} = GitLab.poll(connection)
      job = Repo.get_by!(Job, job_id: payload["id"])
      workflow = Repo.get!(WorkflowJob, job.workflow_job_id)
      assert workflow.platform == Atom.to_string(platform)
      assert workflow.requested_dispatch_label == label
    end
  end

  test "rejects missing, malformed, ambiguous and unknown job tags without dispatch", %{connection: connection} do
    reject(&Dispatch.resolve_dispatch_target/2)

    for tags <- [
          nil,
          "not-json",
          "{}",
          ~s([1]),
          "[]",
          ~s(["ci"]),
          ~s(["tuist-linux","tuist-macos"]),
          ~s(["tuist-does-not-exist"])
        ] do
      payload =
        put_in(payload(), ["variables"], [
          %{"key" => "CI_JOB_TAGS", "value" => tags},
          %{"key" => "CI_RUNNER_TAGS", "value" => ~s(["tuist-macos"])}
        ])

      expect(Client, :request_job, fn _ -> {:ok, payload} end)

      expect(Client, :reject_job, fn "https://gitlab.com", ^payload, message ->
        assert message =~ "tags: [tuist-macos]"
        {:ok, nil}
      end)

      assert {:error, :invalid_job_tags} = GitLab.poll(connection)
      job = Repo.get_by!(Job, job_id: payload["id"])
      assert is_nil(job.payload)
      assert is_nil(Repo.get(WorkflowJob, job.workflow_job_id))
    end
  end

  test "rejects a profile belonging to another account", %{connection: connection} do
    %{account: other} = AccountsFixtures.organization_fixture(preload: [:account])

    Repo.insert!(%Tuist.Runners.Profile{
      account_id: other.id,
      name: "other-only",
      platform: :linux,
      vcpus: 4,
      memory_gb: 16
    })

    payload = put_in(payload(), ["variables"], [%{"key" => "CI_JOB_TAGS", "value" => ~s(["tuist-other-only"])}])
    expect(Client, :request_job, fn _ -> {:ok, payload} end)
    expect(Client, :reject_job, fn _, ^payload, _ -> {:ok, nil} end)
    reject(&Dispatch.resolve_dispatch_target/2)
    assert {:error, :invalid_job_tags} = GitLab.poll(connection)
  end

  test "retains rejected assignments until GitLab acknowledges their failure", %{connection: connection, account: account} do
    payload = put_in(payload(), ["variables"], [])
    expect(Client, :request_job, fn _ -> {:ok, payload} end)
    expect(Client, :reject_job, fn _, ^payload, _ -> {:error, :transport} end)
    assert {:error, :invalid_job_tags} = GitLab.poll(connection)
    job = Repo.one!(Job)
    assert job.payload

    stub(Client, :reject_job, fn _, _, _ ->
      send(self(), :upstream_settlement)
      {:error, :transport}
    end)

    assert :ok = GitLab.delete_connection(account.id, connection.id)
    refute_received :upstream_settlement
    refute GitLab.get_connection(connection.id).enabled

    expect(Client, :reject_job, fn _, ^payload, _ -> {:ok, nil} end)
    reject(&Client.request_job/1)
    assert {:ok, 0} = GitLab.poll(connection)
    assert is_nil(GitLab.get_job(job.workflow_job_id).payload)
    assert is_nil(GitLab.get_connection(connection.id))
  end

  test "case variants of the same profile are not ambiguous", %{connection: connection} do
    payload = put_in(payload(), ["variables"], [%{"key" => "CI_JOB_TAGS", "value" => ~s(["tuist-macos","TUIST-MACOS"])}])
    expect(Client, :request_job, fn _ -> {:ok, payload} end)
    assert {:ok, 1} = GitLab.poll(connection)
    assert Repo.one!(WorkflowJob).requested_dispatch_label == "tuist-macos"
  end

  test "repository URLs without a path do not fail the assignment", %{connection: connection} do
    payload = put_in(payload(), ["git_info", "repo_url"], "https://gitlab.com")
    expect(Client, :request_job, fn _ -> {:ok, payload} end)
    assert {:ok, 1} = GitLab.poll(connection)
    assert Repo.one!(Job).project_path == ""
  end

  test "queues a job whose profile exceeds the account's whole limit", %{connection: connection, account: account} do
    {:ok, _} =
      Concurrency.update_limits(account, %{
        runner_linux_vcpus_limit: 16,
        runner_linux_memory_gb_limit: 64,
        runner_macos_vcpus_limit: 15,
        runner_macos_memory_gb_limit: 48
      })

    expect(Client, :request_job, fn _ -> {:ok, payload()} end)
    reject(&Client.reject_job/3)

    assert {:ok, 1} = GitLab.poll(connection)
    assert Repo.one!(WorkflowJob).status == "queued"
  end

  test "routing errors survive idle polls and clear after a routable job", %{connection: connection} do
    GitLab.record_poll_result(connection, {:error, :invalid_job_tags})
    message = GitLab.get_connection(connection.id).last_error
    assert message =~ "could not be routed"
    GitLab.record_poll_result(connection, {:ok, 0})
    assert GitLab.get_connection(connection.id).last_error == message
    GitLab.record_poll_result(connection, {:ok, 1})
    assert is_nil(GitLab.get_connection(connection.id).last_error)
    GitLab.record_poll_result(connection, {:error, :unauthorized})
    GitLab.record_poll_result(connection, {:ok, 0})
    assert is_nil(GitLab.get_connection(connection.id).last_error)
  end

  test "persistence exceptions are diagnosable without exposing payload values", %{connection: connection} do
    expect(Client, :request_job, fn _ -> {:ok, payload()} end)
    expect(WorkflowJobs, :enqueue_many_if_missing, fn _ -> raise "job-secret private-value" end)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, :persistence_failed} = GitLab.poll(connection)
      end)

    assert log =~ "GitLab assignment persistence failed"
    assert log =~ "RuntimeError"
    assert log =~ "gitlab.ex"
    refute log =~ "job-secret"
    refute log =~ "private-value"
    assert Repo.aggregate(Job, :count) == 0
  end

  test "connection updates are account scoped", %{connection: connection, account: account} do
    assert {:error, :not_found} = GitLab.save_connection(account.id + 1, %{id: connection.id, runner_token: "glrt-other"})
    assert GitLab.get_connection(connection.id).runner_token == "glrt-secret"
  end

  test "fails an acquired job if the lifecycle transaction fails", %{connection: connection} do
    payload = payload()
    expect(Client, :request_job, fn _ -> {:ok, payload} end)
    expect(WorkflowJobs, :enqueue_many_if_missing, fn _ -> raise "database unavailable" end)
    expect(Client, :update_job, fn _, ^payload, "failed", "runner_system_failure" -> {:ok, %{}} end)
    assert {:error, :persistence_failed} = GitLab.poll(connection)
    assert Repo.aggregate(Job, :count) == 0
  end

  test "caps waiting assignments and keeps them alive", %{connection: connection, account: account} do
    {:ok, _} =
      Concurrency.update_limits(account, %{
        runner_linux_vcpus_limit: 32,
        runner_linux_memory_gb_limit: 64,
        runner_macos_vcpus_limit: 128,
        runner_macos_memory_gb_limit: 256
      })

    stub(Client, :request_job, fn _ -> {:ok, payload()} end)
    for _ <- 1..5, do: assert({:ok, 1} = GitLab.poll(connection))
    reject(&Client.request_job/1)
    assert {:ok, 0} = GitLab.poll(connection)
  end

  test "stops acquiring while queued jobs take the account's remaining concurrency", %{connection: connection} do
    stub(Client, :request_job, fn _ ->
      send(self(), :requested)
      {:ok, payload()}
    end)

    assert {:ok, 1} = GitLab.poll(connection)
    assert_received :requested
    job = Repo.one!(Job)

    assert {:ok, 0} = GitLab.poll(connection)
    refute_received :requested
    assert Repo.get!(WorkflowJob, job.workflow_job_id).status == "queued"

    Repo.update_all(WorkflowJob, set: [status: "completed"])
    assert {:ok, 1} = GitLab.poll(connection)
    assert_received :requested
  end

  test "sums queued jobs of different sizes against the platform's remaining concurrency", %{connection: connection} do
    payload = fn -> put_in(payload(), ["variables"], [%{"key" => "CI_JOB_TAGS", "value" => ~s(["tuist-linux"])}]) end

    stub(Client, :request_job, fn _ ->
      send(self(), :requested)
      {:ok, payload.()}
    end)

    for {vcpus, memory_gb} <- [{4, 16}, {4, 16}, {8, 32}] do
      expect(Dispatch, :resolve_dispatch_target, fn _, [label] ->
        {:ok,
         %{pool_name: "pool-linux", requested_dispatch_label: label, platform: :linux, vcpus: vcpus, memory_gb: memory_gb}}
      end)

      assert {:ok, 1} = GitLab.poll(connection)
      assert_received :requested
    end

    assert {:ok, 0} = GitLab.poll(connection)
    refute_received :requested
  end

  test "keeps an assignment waiting for a machine until its GitLab timeout", %{connection: connection} do
    expect(Client, :request_job, fn _ -> {:ok, Map.put(payload(), "runner_info", %{"timeout" => 3600})} end)
    assert {:ok, 1} = GitLab.poll(connection)
    job = Repo.one!(Job)
    stub(Client, :request_job, fn _ -> {:ok, nil} end)

    age_assignments(3500)
    expect(Client, :update_job, fn _, _, "running", nil -> {:ok, nil} end)
    assert {:ok, 0} = GitLab.poll(connection)
    assert Repo.get!(WorkflowJob, job.workflow_job_id).status == "queued"
    assert GitLab.get_job(job.workflow_job_id).payload

    age_assignments(3600)
    expect(Client, :update_job, fn _, _, "failed", "runner_system_failure" -> {:ok, nil} end)
    assert {:ok, 0} = GitLab.poll(connection)
    assert Repo.get!(WorkflowJob, job.workflow_job_id).status == "completed"
    assert is_nil(GitLab.get_job(job.workflow_job_id).payload)
  end

  test "settles a waiting assignment before payload retention ends", %{connection: connection} do
    expect(Client, :request_job, fn _ -> {:ok, Map.put(payload(), "runner_info", %{"timeout" => 86_400})} end)
    assert {:ok, 1} = GitLab.poll(connection)
    job = Repo.one!(Job)
    stub(Client, :request_job, fn _ -> {:ok, nil} end)

    age_assignments(12 * 60 * 60)
    assert :ok = GitLab.purge_expired_payloads()
    assert GitLab.get_job(job.workflow_job_id).payload

    expect(Client, :update_job, fn _, _, "failed", "runner_system_failure" -> {:ok, nil} end)
    assert {:ok, 0} = GitLab.poll(connection)
    assert Repo.get!(WorkflowJob, job.workflow_job_id).status == "completed"
    assert is_nil(GitLab.get_job(job.workflow_job_id).payload)
  end

  test "a dispatched assignment keeps only what settlement and cache identity read", %{connection: connection} do
    acquired = Map.put(payload(), "runner_info", %{"timeout" => 3600})
    expect(Client, :request_job, fn _ -> {:ok, acquired} end)
    assert {:ok, 1} = GitLab.poll(connection)
    job = Repo.one!(Job)

    assert :ok = GitLab.strip_dispatched_payload(job.workflow_job_id)

    stripped = JSON.decode!(GitLab.get_job(job.workflow_job_id).payload)

    assert stripped == %{
             "tuist_dispatched" => true,
             "id" => acquired["id"],
             "token" => "job-secret",
             "job_info" => %{"name" => "test", "project_id" => 123},
             "runner_info" => %{"timeout" => 3600},
             "git_info" => %{"sha" => "abc", "ref" => "main"}
           }

    expect(Client, :update_job, fn _, %{"id" => id, "token" => "job-secret"}, "failed", "runner_system_failure" ->
      assert id == acquired["id"]
      {:ok, %{}}
    end)

    assert {:ok, {"completed", "failure"}} = GitLab.orphan_status(job, :pod_stopped)
    assert is_nil(GitLab.get_job(job.workflow_job_id).payload)
    assert :ok = GitLab.strip_dispatched_payload(job.workflow_job_id)
    assert is_nil(GitLab.get_job(job.workflow_job_id).payload)
  end

  test "a lost Pod's stripped assignment retries failure reporting, never execution", %{
    account: account,
    connection: connection
  } do
    expect(Client, :request_job, fn _ -> {:ok, payload()} end)
    assert {:ok, 1} = GitLab.poll(connection)
    job = Repo.one!(Job)
    resources = %{platform: :macos, vcpus: 16, memory_gb: 48}
    {:ok, claim} = Claims.attempt(job.workflow_job_id, account.id, "pool", "lost-pod", resources)
    assert {:ok, acquisition} = GitLab.mint_acquisition(account.id, job.workflow_job_id)
    assert acquisition.payload["variables"]
    assert :ok = Claims.mark_running(job.workflow_job_id, "runner-lost", claim.claimed_at)
    assert :ok = GitLab.strip_dispatched_payload(job.workflow_job_id)

    missing_since = DateTime.utc_now()

    Repo.update_all(from(c in Claim, where: c.workflow_job_id == ^job.workflow_job_id),
      set: [pod_missing_since: missing_since]
    )

    assert :ok = Claims.release_pod_missing("lost-pod", missing_since)
    assert Repo.get!(WorkflowJob, job.workflow_job_id).status == "queued"

    assert {:error, :not_found} = GitLab.mint_acquisition(account.id, job.workflow_job_id)
    expect(Client, :update_job, fn _, _, "failed", "runner_system_failure" -> {:error, :unavailable} end)
    stub(Client, :request_job, fn _ -> {:ok, nil} end)
    assert {:ok, 0} = GitLab.poll(connection)
    completed = Repo.get!(WorkflowJob, job.workflow_job_id)
    assert completed.status == "completed"
    pending = JSON.decode!(GitLab.get_job(job.workflow_job_id).payload)
    assert pending["tuist_settlement_pending"] == true
    refute Map.has_key?(pending, "variables")
    assert {:error, :not_found} = GitLab.mint_acquisition(account.id, job.workflow_job_id)

    expect(Client, :update_job, fn _, _, "failed", "runner_system_failure" -> {:ok, %{}} end)
    assert {:ok, 0} = GitLab.poll(connection)
    assert %{status: "completed", conclusion: "failure"} = Repo.get!(WorkflowJob, job.workflow_job_id)
    assert Repo.get!(WorkflowJob, job.workflow_job_id).completed_at == completed.completed_at
    assert is_nil(GitLab.get_job(job.workflow_job_id).payload)
    assert {:error, :not_found} = GitLab.mint_acquisition(account.id, job.workflow_job_id)
  end

  test "a stale acquisition cannot settle a replacement Pod's dispatched assignment", %{
    account: account,
    connection: connection
  } do
    expect(Client, :request_job, fn _ -> {:ok, payload()} end)
    assert {:ok, 1} = GitLab.poll(connection)
    job = Repo.one!(Job)
    resources = %{platform: :macos, vcpus: 16, memory_gb: 48}
    {:ok, old_claim} = Claims.attempt(job.workflow_job_id, account.id, "pool", "old-pod", resources)
    assert :ok = Claims.release(job.workflow_job_id, old_claim.claimed_at)
    {:ok, replacement} = Claims.attempt(job.workflow_job_id, account.id, "pool", "replacement-pod", resources)
    assert {:ok, _} = GitLab.mint_acquisition(account.id, job.workflow_job_id)
    assert :ok = Claims.mark_running(job.workflow_job_id, "replacement-runner", replacement.claimed_at)
    assert :ok = GitLab.strip_dispatched_payload(job.workflow_job_id)

    # The old dispatcher resumes after the replacement has committed dispatch.
    reject(&Client.update_job/4)
    assert {:error, :not_found} = GitLab.mint_acquisition(account.id, job.workflow_job_id)
    assert Repo.get!(Claim, "replacement-pod").lifecycle_state == "running"
    assert Repo.get!(WorkflowJob, job.workflow_job_id).status == "running"
    assert GitLab.get_job(job.workflow_job_id).payload
  end

  test "a poll's stale waiting snapshot cannot fail a job that has started", %{account: account, connection: connection} do
    expect(Client, :request_job, fn _ -> {:ok, payload()} end)
    assert {:ok, 1} = GitLab.poll(connection)
    job = Repo.one!(Job)
    resources = %{platform: :macos, vcpus: 16, memory_gb: 48}
    {:ok, claim} = Claims.attempt(job.workflow_job_id, account.id, "pool", "live-pod", resources)
    parent = self()

    stub(Repo, :all, fn query ->
      result = Mimic.call_original(Repo, :all, [query])

      if match?([{%Job{}, %WorkflowJob{}} | _], result) do
        send(parent, {:waiting_snapshot, self()})
        receive do: (:resume -> :ok)
      end

      result
    end)

    # Disconnect forces failure reporting even for a fresh, unstripped snapshot.
    Repo.update_all(from(c in GitLab.Connection, where: c.id == ^connection.id), set: [enabled: false])
    poll = Task.async(fn -> GitLab.poll(connection) end)
    assert_receive {:waiting_snapshot, poll_pid}
    assert :ok = Claims.mark_running(job.workflow_job_id, "live-runner", claim.claimed_at)
    assert :ok = GitLab.strip_dispatched_payload(job.workflow_job_id)
    reject(&Client.update_job/4)
    send(poll_pid, :resume)
    assert {:ok, 0} = Task.await(poll)
    assert Repo.get!(Claim, "live-pod").lifecycle_state == "running"
    assert Repo.get!(WorkflowJob, job.workflow_job_id).status == "running"
    assert GitLab.get_job(job.workflow_job_id).payload
  end

  test "a delayed keepalive cancellation cannot complete a job that has started", %{
    account: account,
    connection: connection
  } do
    expect(Client, :request_job, fn _ -> {:ok, payload()} end)
    assert {:ok, 1} = GitLab.poll(connection)
    job = Repo.one!(Job)
    resources = %{platform: :macos, vcpus: 16, memory_gb: 48}
    {:ok, claim} = Claims.attempt(job.workflow_job_id, account.id, "pool", "live-pod", resources)
    stub(Client, :request_job, fn _ -> {:ok, nil} end)

    expect(Client, :update_job, fn _, _, "running", nil ->
      # Dispatch commits after the keepalive's waiting check, before its reply.
      assert :ok = Claims.mark_running(job.workflow_job_id, "live-runner", claim.claimed_at)
      assert :ok = GitLab.strip_dispatched_payload(job.workflow_job_id)
      {:error, :cancelled}
    end)

    assert {:ok, 0} = GitLab.poll(connection)
    assert Repo.get!(Claim, "live-pod").lifecycle_state == "running"
    assert Repo.get!(WorkflowJob, job.workflow_job_id).status == "running"
    assert GitLab.get_job(job.workflow_job_id).payload
  end

  test "fails a lost machine through GitLab without requeueing its assignment", %{connection: connection} do
    expect(Client, :request_job, fn _ -> {:ok, payload()} end)
    assert {:ok, 1} = GitLab.poll(connection)
    job = Repo.one!(Job)
    expect(Client, :update_job, fn _, _, "failed", "runner_system_failure" -> {:ok, %{}} end)
    assert {:ok, {"completed", "failure"}} = GitLab.orphan_status(job, :pod_stopped)
    assert is_nil(GitLab.get_job(job.workflow_job_id).payload)
  end

  test "disconnect is account scoped and fails waiting jobs", %{account: account, connection: connection} do
    expect(Client, :request_job, fn _ -> {:ok, payload()} end)
    assert {:ok, 1} = GitLab.poll(connection)
    job = Repo.one!(Job)
    assert :ok = GitLab.delete_connection(account.id + 1, connection.id)
    assert GitLab.get_connection(connection.id)

    stub(Client, :update_job, fn _, _, _, _ ->
      send(self(), :upstream_settlement)
      {:error, :transport}
    end)

    assert :ok = GitLab.delete_connection(account.id, connection.id)
    refute_received :upstream_settlement
    refute GitLab.get_connection(connection.id).enabled
    assert :ok = GitLab.delete_connection(account.id, connection.id)
    expect(Client, :update_job, fn _, _, "failed", "runner_system_failure" -> {:ok, %{}} end)
    assert {:ok, 0} = GitLab.poll(connection)
    assert :ok = GitLab.delete_connection(account.id, connection.id)
    assert is_nil(GitLab.get_connection(connection.id))
    assert is_nil(GitLab.get_job(job.workflow_job_id).payload)
  end

  test "report tokens cannot outlive their job mapping", %{connection: connection} do
    expect(Client, :request_job, fn _ -> {:ok, payload()} end)
    assert {:ok, 1} = GitLab.poll(connection)
    job = Repo.one!(Job)
    token = JobReportToken.mint(job)
    assert {:ok, _} = JobReportToken.verify(token)
    assert {:error, :invalid} = JobReportToken.verify(token <> "x")
    Repo.delete!(job)
    assert {:error, :invalid} = JobReportToken.verify(token)
  end

  test "disconnection during a long poll cannot enqueue the returned assignment", %{
    account: account,
    connection: connection
  } do
    payload = payload()

    expect(Client, :request_job, fn _ ->
      :ok = GitLab.delete_connection(account.id, connection.id)
      {:ok, payload}
    end)

    expect(Client, :update_job, fn _, ^payload, "failed", "runner_system_failure" -> {:ok, %{}} end)
    assert {:error, :persistence_failed} = GitLab.poll(connection)
    assert Repo.aggregate(Job, :count) == 0
  end

  test "disconnect retains a disabled connection while GitLab is unavailable", %{account: account, connection: connection} do
    expect(Client, :request_job, fn _ -> {:ok, payload()} end)
    assert {:ok, 1} = GitLab.poll(connection)

    stub(Client, :update_job, fn _, _, _, _ ->
      send(self(), :upstream_settlement)
      {:error, :transport}
    end)

    assert :ok = GitLab.delete_connection(account.id, connection.id)
    refute_received :upstream_settlement
    refute GitLab.get_connection(connection.id).enabled
    reject(&Client.request_job/1)
    expect(Client, :update_job, fn _, _, "failed", "runner_system_failure" -> {:error, :transport} end)
    assert {:ok, 0} = GitLab.poll(connection)
    refute GitLab.get_connection(connection.id).enabled
    expect(Client, :update_job, fn _, _, "failed", "runner_system_failure" -> {:ok, %{}} end)
    assert {:ok, 0} = GitLab.poll(connection)
    assert is_nil(GitLab.get_connection(connection.id))
  end

  test "expired payloads are erased independently of connection lifetime", %{connection: connection} do
    expect(Client, :request_job, fn _ -> {:ok, payload()} end)
    assert {:ok, 1} = GitLab.poll(connection)
    job = Repo.one!(Job)
    Repo.update_all(WorkflowJob, set: [status: "running"])
    age_assignments(13 * 60 * 60)

    assert :ok = GitLab.purge_expired_payloads()
    assert is_nil(GitLab.get_job(job.workflow_job_id).payload)
    assert GitLab.get_job(job.workflow_job_id).project_path == "acme/mobile"
  end

  defp age_assignments(seconds) do
    Repo.update_all(Job, set: [inserted_at: DateTime.utc_now() |> DateTime.add(-seconds) |> DateTime.truncate(:second)])
  end

  # The paid plans' limits before 20261125120000, which these tests' resource
  # figures assume: 32 vCPU / 64 GB on Linux and 16 vCPU / 48 GB on macOS.
  defp pin_small_paid_limits(account_id) do
    for {platform, vcpus, memory_gb} <- [{:linux, 32, 64}, {:macos, 16, 48}] do
      ConcurrencyLimit
      |> where([l], l.account_id == ^account_id and l.platform == ^platform)
      |> Repo.update_all(set: [vcpus: vcpus, memory_gb: memory_gb])
    end
  end
end
