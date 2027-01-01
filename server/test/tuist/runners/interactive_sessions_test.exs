defmodule Tuist.Runners.InteractiveSessionsTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  import Ecto.Query
  import ExUnit.CaptureLog
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Accounts
  alias Tuist.Accounts.Audit
  alias Tuist.Kubernetes.Client, as: K8sClient
  alias Tuist.Repo
  alias Tuist.Runners.Claims
  alias Tuist.Runners.InteractiveSession
  alias Tuist.Runners.InteractiveSessionConnection
  alias Tuist.Runners.InteractiveSessions
  alias Tuist.Runners.InteractiveShellBroker
  alias Tuist.Runners.RemoteBuilds.RemoteBuild
  alias Tuist.Runners.RunnerSessions
  alias Tuist.Runners.Workers.CloseDisconnectedInteractiveSessionWorker
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Secrets
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  defp job(account, attrs \\ %{}) do
    Map.merge(
      %{
        account_id: account.id,
        workflow_job_id: System.unique_integer([:positive]),
        fleet_name: "macos-xcode-26-5",
        status: "running",
        pod_name: "tuist-macos-runner-#{System.unique_integer([:positive])}"
      },
      attrs
    )
  end

  describe "request_vnc/3" do
    test "creates a requested VNC session with a virtual token and persisted hash" do
      account = account_fixture()
      user = user_fixture()

      assert {:ok, %InteractiveSession{} = session} = InteractiveSessions.request_vnc(job(account), account, user)

      assert session.kind == :vnc
      assert session.state == :requested
      assert session.account_id == account.id
      assert session.requested_by_user_id == user.id
      assert is_binary(session.token)
      assert byte_size(session.token_hash) == 32
      assert DateTime.after?(session.expires_at, DateTime.utc_now())

      persisted = Repo.get!(InteractiveSession, session.id)
      assert persisted.token_hash == session.token_hash
      assert persisted.token == nil
    end

    test "validates the freshly minted token against the stored hash" do
      account = account_fixture()
      user = user_fixture()
      {:ok, session} = InteractiveSessions.request_vnc(job(account), account, user)

      assert {:ok, validated} = InteractiveSessions.validate_token(session.token, account, user)
      assert validated.id == session.id
    end

    test "rejects a token for the wrong account or user" do
      account = account_fixture()
      user = user_fixture()
      other_account = account_fixture()
      other_user = user_fixture()
      {:ok, session} = InteractiveSessions.request_vnc(job(account), account, user)

      assert {:error, :invalid_or_expired} = InteractiveSessions.validate_token(session.token, other_account, user)
      assert {:error, :invalid_or_expired} = InteractiveSessions.validate_token(session.token, account, other_user)
    end

    test "returns the existing open session with a rotated token for duplicate requests" do
      account = account_fixture()
      user = user_fixture()
      job = job(account, %{workflow_job_id: 70_001, pod_name: "pod-one"})

      assert {:ok, first} = InteractiveSessions.request_vnc(job, account, user)
      assert {:ok, second} = InteractiveSessions.request_vnc(job, account, user)

      assert second.id == first.id
      assert is_binary(second.token)
      assert second.token != first.token
      assert {:error, :invalid_or_expired} = InteractiveSessions.validate_token(first.token, account, user)
      assert {:ok, validated} = InteractiveSessions.validate_token(second.token, account, user)
      assert validated.id == first.id
    end

    test "moves token ownership to the latest requester when refreshing an open session" do
      account = account_fixture()
      first_user = user_fixture()
      second_user = user_fixture()
      job = job(account, %{workflow_job_id: 70_003, pod_name: "pod-two-users"})

      assert {:ok, first} = InteractiveSessions.request_vnc(job, account, first_user)
      assert {:ok, second} = InteractiveSessions.request_vnc(job, account, second_user)

      assert second.id == first.id
      assert second.requested_by_user_id == second_user.id
      assert {:error, :invalid_or_expired} = InteractiveSessions.validate_token(second.token, account, first_user)
      assert {:ok, validated} = InteractiveSessions.validate_token(second.token, account, second_user)
      assert validated.id == second.id

      # An upgrade authorized just before rotation must not attach as the new owner.
      assert {:error, :closed_session} = InteractiveSessions.mark_active(first)
      assert {:ok, _} = InteractiveSessions.mark_active(second)
      assert {:ok, :no_open_session} = InteractiveSessions.close(first, "expired")
      assert InteractiveSessions.open?(second.id)
    end

    test "keeps active connection rows when refreshing an open session token" do
      account = account_fixture()
      user = user_fixture()
      job = job(account, %{workflow_job_id: 70_002, pod_name: "pod-token-refresh"})

      {:ok, session} = InteractiveSessions.request_vnc(job, account, user)
      {:ok, active} = InteractiveSessions.mark_active(session, "connection-before-refresh")

      assert {:ok, refreshed} = InteractiveSessions.request_vnc(job, account, user)

      assert refreshed.id == active.id

      assert Repo.get_by!(InteractiveSessionConnection,
               interactive_session_id: active.id,
               connection_id: "connection-before-refresh"
             ).disconnected_at == nil
    end

    test "refreshes an existing VNC session to the live claimed pod" do
      account = account_fixture()
      user = user_fixture()
      job = job(account, %{workflow_job_id: 70_004, pod_name: "stale-vnc-pod"})

      assert {:ok, first} = InteractiveSessions.request_vnc(job, account, user)
      assert first.pod_name == "stale-vnc-pod"

      assert {:ok, _claim} =
               Claims.attempt(70_004, account.id, first.fleet_name, "live-vnc-pod", %{
                 platform: :macos,
                 vcpus: 6,
                 memory_gb: 14
               })

      assert :ok = mark_running!(70_004, "runner-vnc")

      assert {:ok, second} = InteractiveSessions.request_vnc(job, account, user)

      assert second.id == first.id
      assert second.pod_name == "live-vnc-pod"
      assert Repo.get!(InteractiveSession, first.id).pod_name == "live-vnc-pod"
    end

    test "refreshes an existing VNC session to the live runner-session pod" do
      account = account_fixture()
      user = user_fixture()
      workflow_job_id = 70_005
      job = job(account, %{workflow_job_id: workflow_job_id, pod_name: "stale-vnc-runner-session-pod"})

      assert {:ok, first} = InteractiveSessions.request_vnc(job, account, user)

      assert {:ok, _runner_session} =
               RunnerSessions.open(%{
                 workflow_job_id: workflow_job_id,
                 account_id: account.id,
                 fleet_name: first.fleet_name,
                 platform: :macos,
                 vcpus: 6,
                 memory_gb: 14,
                 pod_name: "live-vnc-runner-session-pod",
                 started_at: DateTime.utc_now()
               })

      assert {:ok, second} = InteractiveSessions.request_vnc(job, account, user)

      assert second.id == first.id
      assert second.pod_name == "live-vnc-runner-session-pod"
    end

    test "refreshes an existing VNC session to the current job pod when no live binding exists" do
      account = account_fixture()
      user = user_fixture()
      workflow_job_id = 70_006

      assert {:ok, first} =
               InteractiveSessions.request_vnc(
                 job(account, %{
                   workflow_job_id: workflow_job_id,
                   pod_name: "stale-vnc-current-job-pod"
                 }),
                 account,
                 user
               )

      current_job =
        job(account, %{
          workflow_job_id: workflow_job_id,
          pod_name: "live-vnc-current-job-pod",
          fleet_name: first.fleet_name
        })

      assert {:ok, second} = InteractiveSessions.request_vnc(current_job, account, user)

      assert second.id == first.id
      assert second.pod_name == "live-vnc-current-job-pod"
      assert Repo.get!(InteractiveSession, first.id).pod_name == "live-vnc-current-job-pod"
    end

    test "rejects non-macOS jobs" do
      account = account_fixture()
      user = user_fixture()

      assert {:error, :unsupported_platform} =
               InteractiveSessions.request_vnc(job(account, %{fleet_name: "linux-amd64"}), account, user)
    end

    test "rejects jobs that are not running or claimed" do
      account = account_fixture()
      user = user_fixture()

      assert {:error, :job_not_running} =
               InteractiveSessions.request_vnc(job(account, %{status: "completed"}), account, user)
    end
  end

  describe "request_shell/3" do
    test "creates a requested shell session for a Linux runner job" do
      account = account_fixture()
      user = user_fixture()

      assert {:ok, %InteractiveSession{} = session} =
               InteractiveSessions.request_shell(job(account, %{fleet_name: "linux-amd64"}), account, user)

      assert session.kind == :shell
      assert session.state == :requested
      assert session.account_id == account.id
      assert session.requested_by_user_id == user.id
      assert is_binary(session.token)
      assert byte_size(session.token_hash) == 32
    end

    test "creates a requested shell session for a macOS runner job" do
      account = account_fixture()
      user = user_fixture()

      assert {:ok, %InteractiveSession{} = session} = InteractiveSessions.request_shell(job(account), account, user)

      assert session.kind == :shell
      assert session.state == :requested
      assert is_binary(session.token)
    end

    test "uses the live claim pod when creating a shell session" do
      account = account_fixture()
      user = user_fixture()
      workflow_job_id = 70_111

      assert {:ok, _claim} =
               Claims.attempt(workflow_job_id, account.id, "linux-amd64", "live-shell-pod", %{
                 platform: :linux,
                 vcpus: 4,
                 memory_gb: 8
               })

      assert :ok = mark_running!(workflow_job_id, "runner-shell")

      assert {:ok, %InteractiveSession{} = session} =
               InteractiveSessions.request_shell(
                 job(account, %{
                   workflow_job_id: workflow_job_id,
                   pod_name: "stale-shell-pod",
                   fleet_name: "linux-amd64"
                 }),
                 account,
                 user
               )

      assert session.pod_name == "live-shell-pod"
      assert session.fleet_name == "linux-amd64"
    end

    test "uses the live runner-session pod when creating a shell session without a claim" do
      account = account_fixture()
      user = user_fixture()
      workflow_job_id = 70_113

      assert {:ok, _runner_session} =
               RunnerSessions.open(%{
                 workflow_job_id: workflow_job_id,
                 account_id: account.id,
                 fleet_name: "macos-xcode-26-5",
                 platform: :macos,
                 vcpus: 6,
                 memory_gb: 14,
                 pod_name: "live-macos-shell-pod",
                 started_at: DateTime.utc_now()
               })

      assert {:ok, %InteractiveSession{} = session} =
               InteractiveSessions.request_shell(
                 job(account, %{
                   workflow_job_id: workflow_job_id,
                   pod_name: "stale-macos-shell-pod",
                   fleet_name: "macos-xcode-26-5"
                 }),
                 account,
                 user
               )

      assert session.pod_name == "live-macos-shell-pod"
      assert session.fleet_name == "macos-xcode-26-5"
    end

    test "rotates the token for duplicate shell requests" do
      account = account_fixture()
      user = user_fixture()
      job = job(account, %{workflow_job_id: 70_101, pod_name: "pod-shell-refresh", fleet_name: "linux-amd64"})

      assert {:ok, first} = InteractiveSessions.request_shell(job, account, user)
      assert {:ok, second} = InteractiveSessions.request_shell(job, account, user)

      assert second.id == first.id
      assert second.token != first.token
      assert {:error, :invalid_or_expired} = InteractiveSessions.validate_token(first.token, account, user)
      assert {:ok, validated} = InteractiveSessions.validate_token(second.token, account, user)
      assert validated.id == first.id
    end

    test "validates a shell token by requesting user for API websocket upgrades" do
      account = account_fixture()
      user = user_fixture()

      {:ok, session} =
        InteractiveSessions.request_shell(job(account, %{fleet_name: "linux-amd64"}), account, user)

      assert {:ok, validated} = InteractiveSessions.validate_token(session.token, user)
      assert validated.id == session.id
    end

    test "resolves the open shell session for the runner pod" do
      account = account_fixture()
      user = user_fixture()
      pod_name = "pod-shell-agent"

      {:ok, session} =
        InteractiveSessions.request_shell(job(account, %{pod_name: pod_name, fleet_name: "linux-amd64"}), account, user)

      assert InteractiveSessions.current_shell_for_pod(pod_name).id == session.id
      assert {:ok, same_session} = InteractiveSessions.validate_shell_pod(session.id, pod_name)
      assert same_session.id == session.id
      assert {:error, :not_found} = InteractiveSessions.validate_shell_pod(session.id, "other-pod")
    end

    test "resolves a stale shell session through the live runner claim" do
      account = account_fixture()
      user = user_fixture()
      workflow_job_id = 70_112

      {:ok, session} =
        InteractiveSessions.request_shell(
          job(account, %{
            workflow_job_id: workflow_job_id,
            pod_name: "stale-shell-agent-pod",
            fleet_name: "linux-amd64"
          }),
          account,
          user
        )

      assert {:ok, _claim} =
               Claims.attempt(workflow_job_id, account.id, "linux-amd64", "live-shell-agent-pod", %{
                 platform: :linux,
                 vcpus: 4,
                 memory_gb: 8
               })

      assert :ok = mark_running!(workflow_job_id, "runner-shell-agent")

      assert InteractiveSessions.current_shell_for_pod("live-shell-agent-pod").id == session.id
      assert Repo.get!(InteractiveSession, session.id).pod_name == "live-shell-agent-pod"
      assert {:ok, same_session} = InteractiveSessions.validate_shell_pod(session.id, "live-shell-agent-pod")
      assert same_session.id == session.id
    end

    test "resolves a stale shell session through the open runner session" do
      account = account_fixture()
      user = user_fixture()
      workflow_job_id = 70_114

      {:ok, session} =
        InteractiveSessions.request_shell(
          job(account, %{
            workflow_job_id: workflow_job_id,
            pod_name: "stale-macos-shell-agent-pod",
            fleet_name: "macos-xcode-26-5"
          }),
          account,
          user
        )

      assert {:ok, _runner_session} =
               RunnerSessions.open(%{
                 workflow_job_id: workflow_job_id,
                 account_id: account.id,
                 fleet_name: "macos-xcode-26-5",
                 platform: :macos,
                 vcpus: 6,
                 memory_gb: 14,
                 pod_name: "live-macos-shell-agent-pod",
                 started_at: DateTime.utc_now()
               })

      assert InteractiveSessions.current_shell_for_pod("live-macos-shell-agent-pod").id == session.id
      assert Repo.get!(InteractiveSession, session.id).pod_name == "live-macos-shell-agent-pod"
      assert {:ok, same_session} = InteractiveSessions.validate_shell_pod(session.id, "live-macos-shell-agent-pod")
      assert same_session.id == session.id
    end

    test "resolves the shell session by pod when the live claim has no job attached" do
      account = account_fixture()
      user = user_fixture()
      pod_name = "live-shell-detached-claim-pod"

      {:ok, session} =
        InteractiveSessions.request_shell(
          job(account, %{pod_name: pod_name, fleet_name: "linux-amd64"}),
          account,
          user
        )

      # A claim outlives the job it was minted for: a displaced job is detached
      # from the claim so the Pod keeps its slot, leaving `workflow_job_id` NULL
      # until GitHub binds the next one. The Pod still holds the session.
      stub(Claims, :by_pod_name, fn ^pod_name ->
        {:ok,
         %{
           workflow_job_id: nil,
           account_id: account.id,
           fleet_name: "linux-amd64",
           pod_name: pod_name
         }}
      end)

      assert InteractiveSessions.current_shell_for_pod(pod_name).id == session.id
      assert {:ok, same_session} = InteractiveSessions.validate_shell_pod(session.id, pod_name)
      assert same_session.id == session.id
    end

    test "refreshes an existing shell session to the current job pod when no live binding exists" do
      account = account_fixture()
      user = user_fixture()
      workflow_job_id = 70_115

      assert {:ok, first} =
               InteractiveSessions.request_shell(
                 job(account, %{
                   workflow_job_id: workflow_job_id,
                   pod_name: "stale-shell-current-job-pod",
                   fleet_name: "linux-amd64"
                 }),
                 account,
                 user
               )

      current_job =
        job(account, %{
          workflow_job_id: workflow_job_id,
          pod_name: "live-shell-current-job-pod",
          fleet_name: first.fleet_name
        })

      assert {:ok, second} = InteractiveSessions.request_shell(current_job, account, user)

      assert second.id == first.id
      assert second.pod_name == "live-shell-current-job-pod"
      assert Repo.get!(InteractiveSession, first.id).pod_name == "live-shell-current-job-pod"
      assert InteractiveSessions.current_shell_for_pod("live-shell-current-job-pod").id == first.id
    end

    test "rejects unsupported platforms" do
      account = account_fixture()
      user = user_fixture()

      assert {:error, :unsupported_platform} =
               InteractiveSessions.request_shell(job(account, %{fleet_name: "windows-amd64"}), account, user)
    end

    test "rejects jobs that are not running or claimed" do
      account = account_fixture()
      user = user_fixture()

      assert {:error, :job_not_running} =
               InteractiveSessions.request_shell(
                 job(account, %{status: "completed", fleet_name: "linux-amd64"}),
                 account,
                 user
               )
    end
  end

  describe "a job that may hold the account's secrets" do
    setup do
      admin = user_fixture(preload: [:account])
      %{account: account} = organization = organization_fixture(creator: admin, preload: [:account])
      member = user_fixture()
      Accounts.add_user_to_organization(member, organization, role: :user)
      %{account: account, admin: admin, member: member}
    end

    defp deliver_secret(account, admin, job) do
      actor = Secrets.actor(admin, :api)
      {:ok, vault} = Secrets.create_vault(account, "ios", actor)
      {:ok, _} = Secrets.put_secret(vault, "TOKEN", "s3cret", actor)
      {:ok, _} = Secrets.connect(vault, "remote_builds", "*", actor)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      build = %RemoteBuild{
        account_id: account.id,
        project_id: project.id,
        created_by_user_id: admin.id,
        receives_secrets: true
      }

      {:ok, %{"TOKEN" => "s3cret"}, false} =
        Secrets.deliver(build, Map.merge(job, %{repository: "acme/app", commit_sha: "abc"}))
    end

    test "opens only to those who may change secrets", %{account: account, admin: admin, member: member} do
      job = job(account)
      deliver_secret(account, admin, job)

      for request <- [&InteractiveSessions.request_shell/3, &InteractiveSessions.request_vnc/3] do
        assert request.(job, account, member) == {:error, :secrets_access_required}
        assert {:ok, session} = request.(job, account, admin)
        assert {:ok, _} = InteractiveSessions.mark_active(session)
        # A job that received none is open to whoever could open it before.
        assert {:ok, ordinary} = request.(job(account), account, member)
        assert {:ok, _} = InteractiveSessions.mark_active(ordinary)
      end

      events = Enum.filter(Audit.list(account), &(&1.resource_type == "interactive_session"))
      assert Enum.sort(Enum.map(events, & &1.metadata["kind"])) == ["shell", "vnc"]

      assert Enum.all?(
               events,
               &(&1.action == "connected" and &1.actor == Audit.describe(admin) and
                   &1.metadata["workflow_job_id"] == job.workflow_job_id)
             )
    end

    test "closes sessions opened before it received them", %{account: account, admin: admin, member: member} do
      job = job(account)
      {:ok, session} = InteractiveSessions.request_shell(job, account, member)
      assert {:ok, _} = InteractiveSessions.validate_token(session.token, account, member)
      assert {:ok, _} = InteractiveSessions.validate_shell_pod(session.id, job.pod_name)

      deliver_secret(account, admin, job)
      assert {:error, :invalid_or_expired} = InteractiveSessions.validate_token(session.token, account, member)
      assert {:error, :invalid_or_expired} = InteractiveSessions.validate_token(session.token, member)
      assert {:error, _} = InteractiveSessions.validate_shell_pod(session.id, job.pod_name)
    end

    defp check_run(account, attrs) do
      sha = String.duplicate("b", 40)

      Repo.insert!(
        struct(
          %Tuist.Checks.Run{
            account_id: account.id,
            repository: "acme/app",
            idempotency_key: "run-#{System.unique_integer([:positive])}",
            event: "vcs.ref_changed",
            ref: "refs/heads/main",
            revision: sha,
            definition_revision: sha
          },
          attrs
        )
      )
    end

    defp check_job(run, job) do
      Repo.insert!(%Tuist.Checks.Job{
        run_id: run.id,
        trigger: "push",
        position: 0,
        verb: "test",
        configuration: %{},
        status: "running",
        workflow_job_id: job.workflow_job_id
      })
    end

    # Like GitLab's protected branches: no secrets are needed for the rule.
    test "so does every job of a trusted check run", %{account: account, admin: admin, member: member} do
      for {attach, name} <- [{&check_job/2, "job"}, {nil, "plan"}] do
        job = job(account)
        attrs = %{trusted: true, created_by_user_id: member.id}
        attrs = if attach, do: attrs, else: Map.put(attrs, :plan_workflow_job_id, job.workflow_job_id)
        run = check_run(account, attrs)
        if attach, do: attach.(run, job)

        refute Secrets.delivered?(job.workflow_job_id)
        assert InteractiveSessions.request_shell(job, account, member) == {:error, :secrets_access_required}, name
        assert InteractiveSessions.request_vnc(job, account, member) == {:error, :secrets_access_required}, name
        assert {:ok, _} = InteractiveSessions.request_shell(job, account, admin)
      end
    end

    test "opens a job Tuist started only to whoever started it", %{account: account, admin: admin, member: member} do
      other = user_fixture()
      Accounts.add_user_to_organization(other, Repo.preload(account, :organization).organization, role: :user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      started = [
        fn job, starter -> check_job(check_run(account, %{created_by_user_id: starter}), job) end,
        fn job, starter ->
          check_run(account, %{created_by_user_id: starter, plan_workflow_job_id: job.workflow_job_id})
        end,
        fn job, starter ->
          Repo.insert!(%Tuist.Runners.APIJobs.Job{
            workflow_job_id: job.workflow_job_id,
            account_id: account.id,
            name: "build",
            repository: "acme/app",
            repository_url: "https://github.com/acme/app",
            ref: "refs/heads/main",
            commit_sha: String.duplicate("a", 40),
            default_branch: "main",
            payload: "{}"
          })

          Repo.insert!(%RemoteBuild{
            account_id: account.id,
            project_id: project.id,
            workflow_job_id: job.workflow_job_id,
            created_by_user_id: starter,
            action: "build",
            scheme: "App"
          })
        end
      ]

      for start <- started do
        job = job(account)
        start.(job, member.id)
        assert {:ok, _} = InteractiveSessions.request_shell(job, account, member)
        assert InteractiveSessions.request_shell(job, account, other) == {:error, :secrets_access_required}
        assert {:ok, _} = InteractiveSessions.request_shell(job, account, admin)

        # A pull request's run, which GitHub started, or a token's, has nobody
        # to open it to.
        nobody = job(account)
        start.(nobody, nil)
        assert InteractiveSessions.request_shell(nobody, account, member) == {:error, :secrets_access_required}
        assert {:ok, _} = InteractiveSessions.request_shell(nobody, account, admin)
      end

      # A GitHub Actions job keeps the runners rule.
      assert {:ok, _} = InteractiveSessions.request_shell(job(account), account, other)
    end

    test "closes to a session whose requester was deleted", %{account: account, member: member} do
      job = job(account)
      {:ok, session} = InteractiveSessions.request_shell(job, account, member)
      session |> Ecto.Changeset.change(requested_by_user_id: nil) |> Repo.update!()

      assert {:error, _} = InteractiveSessions.validate_shell_pod(session.id, job.pod_name)
    end

    test "counts as holding them until Tuist decided", %{account: account, member: member} do
      job = job(account, %{status: "claimed"})
      row = %WorkflowJob{workflow_job_id: job.workflow_job_id, account_id: account.id, provider: "api", status: "claimed"}
      row = Repo.insert!(%{row | fleet_name: job.fleet_name, enqueued_at: DateTime.utc_now()})
      assert InteractiveSessions.request_shell(job, account, member) == {:error, :secrets_access_required}

      row |> Ecto.Changeset.change(status: "running") |> Repo.update!()
      assert {:ok, _} = InteractiveSessions.request_shell(%{job | status: "running"}, account, member)
    end
  end

  describe "request_vnc_relay/1" do
    test "patches the runner pod with the server-owned VNC request annotation" do
      account = account_fixture()
      user = user_fixture()
      {:ok, session} = InteractiveSessions.request_vnc(job(account, %{pod_name: "pod-request"}), account, user)

      expect(K8sClient, :patch_pod, fn "tuist-runners", "pod-request", patch ->
        annotations = get_in(patch, ["metadata", "annotations"])

        assert annotations[InteractiveSessions.vnc_session_id_annotation()] == Integer.to_string(session.id)
        assert is_binary(annotations[InteractiveSessions.vnc_requested_at_annotation()])
        assert is_binary(annotations[InteractiveSessions.vnc_relay_token_hash_annotation()])

        {:ok, %{}}
      end)

      assert :ok = InteractiveSessions.request_vnc_relay(session)
    end

    test "closes the session when the runner pod no longer exists" do
      account = account_fixture()
      user = user_fixture()
      {:ok, session} = InteractiveSessions.request_vnc(job(account, %{pod_name: "pod-missing"}), account, user)

      expect(K8sClient, :patch_pod, fn "tuist-runners", "pod-missing", _patch ->
        {:error, :not_found}
      end)

      assert {:error, :pod_unavailable} = InteractiveSessions.request_vnc_relay(session)

      closed = Repo.reload!(session)
      assert closed.state == :closed
      assert closed.close_reason == "pod_not_found"
      assert closed.closed_at
      assert InteractiveSessions.current_for_job(account.id, session.workflow_job_id, :vnc) == nil
    end
  end

  describe "sync_vnc_relay_state/1" do
    setup do
      stub(System, :get_env, fn
        "TUIST_MACOS_EGRESS_NAMESPACE", _default -> "tailscale-operator"
        name, default -> Mimic.call_original(System, :get_env, [name, default])
      end)

      :ok
    end

    test "marks a requested session ready at its node's egress Service" do
      account = account_fixture()
      user = user_fixture()
      {:ok, session} = InteractiveSessions.request_vnc(job(account, %{pod_name: "pod-ready"}), account, user)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-ready" ->
        {:ok,
         %{
           "metadata" => %{
             "annotations" => %{
               InteractiveSessions.vnc_session_id_annotation() => Integer.to_string(session.id),
               InteractiveSessions.vnc_state_annotation() => "ready",
               InteractiveSessions.vnc_relay_host_annotation() => "macmini-1.tailscale-operator.svc.cluster.local",
               InteractiveSessions.vnc_relay_port_annotation() => "5901"
             }
           },
           "spec" => %{"nodeName" => "macmini-1"}
         }}
      end)

      assert {:ok, ready} = InteractiveSessions.sync_vnc_relay_state(session)
      assert ready.state == :ready
      assert ready.relay_host == "macmini-1.tailscale-operator.svc.cluster.local"
      assert ready.relay_port == 5901
      assert ready.relay_ready_at
    end

    test "never dials the address or a port outside the relay range a host annotates" do
      account = account_fixture()
      user = user_fixture()
      {:ok, session} = InteractiveSessions.request_vnc(job(account, %{pod_name: "pod-hostile"}), account, user)

      pod = fn host, port ->
        {:ok,
         %{
           "metadata" => %{
             "annotations" => %{
               InteractiveSessions.vnc_session_id_annotation() => Integer.to_string(session.id),
               InteractiveSessions.vnc_state_annotation() => "ready",
               InteractiveSessions.vnc_relay_host_annotation() => host,
               InteractiveSessions.vnc_relay_port_annotation() => port
             }
           },
           "spec" => %{"nodeName" => "macmini-1"}
         }}
      end

      # Postgres on the server pod's own network: the port is refused.
      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-hostile" -> pod.("10.0.0.12", "5432") end)
      assert {:ok, unchanged} = InteractiveSessions.sync_vnc_relay_state(session)
      assert unchanged.state == :requested
      assert unchanged.relay_host == nil

      # An in-range port keeps the node's Service, whatever host is annotated.
      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-hostile" -> pod.("127.0.0.1", "5900") end)
      assert {:ok, ready} = InteractiveSessions.sync_vnc_relay_state(session)
      assert ready.relay_host == "macmini-1.tailscale-operator.svc.cluster.local"
      assert ready.relay_port == 5900
    end

    test "the kill switch dials the address the host annotates again" do
      stub(Tuist.FeatureFlags, :macos_relay_derived_address_enabled?, fn -> false end)
      account = account_fixture()
      user = user_fixture()
      {:ok, session} = InteractiveSessions.request_vnc(job(account, %{pod_name: "pod-legacy"}), account, user)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-legacy" ->
        {:ok,
         %{
           "metadata" => %{
             "annotations" => %{
               InteractiveSessions.vnc_session_id_annotation() => Integer.to_string(session.id),
               InteractiveSessions.vnc_state_annotation() => "ready",
               InteractiveSessions.vnc_relay_host_annotation() => "100.88.125.7",
               InteractiveSessions.vnc_relay_port_annotation() => "49152"
             }
           },
           "spec" => %{"nodeName" => "macmini-1"}
         }}
      end)

      {result, log} = with_log(fn -> InteractiveSessions.sync_vnc_relay_state(session) end)

      assert {:ok, ready} = result
      assert ready.relay_host == "100.88.125.7"
      assert ready.relay_port == 49_152
      assert log =~ "dialing the reported one"
    end

    test "ignores stale relay annotations for a different session" do
      account = account_fixture()
      user = user_fixture()
      {:ok, session} = InteractiveSessions.request_vnc(job(account, %{pod_name: "pod-stale"}), account, user)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-stale" ->
        {:ok,
         %{
           "metadata" => %{
             "annotations" => %{
               InteractiveSessions.vnc_session_id_annotation() => "9999",
               InteractiveSessions.vnc_state_annotation() => "ready",
               InteractiveSessions.vnc_relay_host_annotation() => "100.88.125.7",
               InteractiveSessions.vnc_relay_port_annotation() => "49152"
             }
           }
         }}
      end)

      assert {:ok, unchanged} = InteractiveSessions.sync_vnc_relay_state(session)
      assert unchanged.state == :requested
      assert unchanged.relay_host == nil
      assert unchanged.relay_port == nil
    end

    test "closes the session when the runner pod disappears" do
      account = account_fixture()
      user = user_fixture()
      {:ok, session} = InteractiveSessions.request_vnc(job(account, %{pod_name: "pod-gone"}), account, user)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-gone" ->
        {:error, :not_found}
      end)

      assert {:ok, closed} = InteractiveSessions.sync_vnc_relay_state(session)
      assert closed.state == :closed
      assert closed.close_reason == "pod_not_found"
      assert closed.closed_at
      assert InteractiveSessions.current_for_job(account.id, session.workflow_job_id, :vnc) == nil
    end
  end

  test "shell and VNC events never move a session backwards, even with stale callbacks" do
    account = account_fixture()
    user = user_fixture()
    events = [:ready, :active, :closed]

    for request <- [&InteractiveSessions.request_shell/3, &InteractiveSessions.request_vnc/3],
        first <- events,
        second <- events,
        third <- events do
      {:ok, original} = request.(job(account), account, user)
      trace = [first, second, third]

      # Every callback holds the original snapshot. The furthest event seen wins.
      Enum.reduce(trace, :requested, fn event, state ->
        result =
          case event do
            :ready when original.kind == :shell -> InteractiveSessions.mark_shell_ready(original)
            :ready -> InteractiveSessions.mark_vnc_relay_ready(original, "127.0.0.1", 5900)
            :active -> InteractiveSessions.mark_active(original)
            :closed -> InteractiveSessions.close(original)
          end

        expected = Enum.find([:closed, :active, :ready], &(&1 in [state, event]))
        stored = Repo.reload!(original)
        assert stored.state == expected, inspect({original.kind, trace, state, event, stored.state})
        assert is_nil(stored.closed_at) == (expected != :closed)

        if state == :closed and event != :closed do
          assert result == {:error, :closed_session}
        else
          assert {:ok, %{state: ^expected}} = result
        end

        expected
      end)
    end
  end

  test "hard expiry rejects readiness and connection before the sweep runs" do
    account = account_fixture()
    {:ok, session} = InteractiveSessions.request_shell(job(account), account, user_fixture())
    session |> Ecto.Changeset.change(expires_at: DateTime.utc_now(:second)) |> Repo.update!()

    assert {:error, :closed_session} = InteractiveSessions.mark_active(session)
    assert {:error, :closed_session} = InteractiveSessions.mark_shell_ready(session)
    refute Repo.get_by(InteractiveSessionConnection, interactive_session_id: session.id)
  end

  describe "mark_vnc_relay_ready/3" do
    test "marks a requested VNC session ready without touching Kubernetes" do
      account = account_fixture()
      user = user_fixture()
      {:ok, session} = InteractiveSessions.request_vnc(job(account), account, user)

      assert {:ok, ready} = InteractiveSessions.mark_vnc_relay_ready(session, "127.0.0.1", 5900)
      assert ready.state == :ready
      assert ready.relay_host == "127.0.0.1"
      assert ready.relay_port == 5900
      assert ready.relay_ready_at
    end
  end

  describe "close_by_pod_name/3" do
    test "a late close keeps the first close reason and time" do
      account = account_fixture()
      {:ok, session} = InteractiveSessions.request_shell(job(account), account, user_fixture())
      {:ok, closed} = InteractiveSessions.close_by_pod_name(session.pod_name, ~U[2026-07-06 12:00:00Z])

      assert {:ok, ^closed} = InteractiveSessions.close(session, "expired")
      assert Repo.reload!(session) == closed
    end

    test "closes open sessions for the stopped pod" do
      account = account_fixture()
      user = user_fixture()
      pod_name = "tuist-macos-runner-stopped"
      {:ok, session} = InteractiveSessions.request_vnc(job(account, %{pod_name: pod_name}), account, user)

      assert {:ok, closed} = InteractiveSessions.close_by_pod_name(pod_name, ~U[2026-07-06 12:00:00Z])

      assert closed.id == session.id
      assert closed.state == :closed
      assert closed.close_reason == "pod_exit"
      assert DateTime.compare(closed.closed_at, ~U[2026-07-06 12:00:00Z]) == :eq
      assert InteractiveSessions.current_for_job(account.id, session.workflow_job_id, :vnc) == nil
    end

    test "notifies shell clients when their stopped pod closes the session" do
      account = account_fixture()
      user = user_fixture()
      pod_name = "tuist-linux-runner-stopped"

      {:ok, session} =
        InteractiveSessions.request_shell(job(account, %{pod_name: pod_name, fleet_name: "linux-amd64"}), account, user)

      :ok = InteractiveShellBroker.subscribe_client(session.id)

      assert {:ok, closed} = InteractiveSessions.close_by_pod_name(pod_name, ~U[2026-07-06 12:00:00Z])

      assert closed.id == session.id
      refute InteractiveSessions.open?(session.id)
      assert_receive {:runner_shell, :runner_disconnected}
    end
  end

  describe "mark_active/2" do
    test "records a connection row for the active browser WebSocket" do
      account = account_fixture()
      user = user_fixture()
      {:ok, session} = InteractiveSessions.request_vnc(job(account), account, user)

      assert {:ok, active} = InteractiveSessions.mark_active(session, "connection-one")

      assert active.state == :active
      assert active.connected_at
      assert active.last_activity_at

      connection =
        Repo.get_by!(InteractiveSessionConnection,
          interactive_session_id: active.id,
          connection_id: "connection-one"
        )

      assert connection.connected_at
      assert connection.disconnected_at == nil
    end
  end

  describe "schedule_disconnect_close/2" do
    test "enqueues delayed cleanup for the active connection" do
      account = account_fixture()
      user = user_fixture()
      {:ok, session} = InteractiveSessions.request_vnc(job(account), account, user)
      {:ok, active} = InteractiveSessions.mark_active(session, "connection-scheduled")

      assert {:ok, _job} =
               InteractiveSessions.schedule_disconnect_close(active, "connection-scheduled", grace_seconds: 15)

      connection =
        Repo.get_by!(InteractiveSessionConnection,
          interactive_session_id: active.id,
          connection_id: "connection-scheduled"
        )

      assert connection.disconnected_at

      assert_enqueued(
        worker: CloseDisconnectedInteractiveSessionWorker,
        args: %{session_id: active.id, connection_id: "connection-scheduled"}
      )
    end
  end

  describe "close_if_disconnected/2" do
    test "closes the still-disconnected session and clears the VNC relay request" do
      account = account_fixture()
      user = user_fixture()
      pod_name = "pod-disconnected"
      {:ok, session} = InteractiveSessions.request_vnc(job(account, %{pod_name: pod_name}), account, user)
      {:ok, active} = InteractiveSessions.mark_active(session, "connection-disconnected")

      assert {:ok, _job} =
               InteractiveSessions.schedule_disconnect_close(active, "connection-disconnected", grace_seconds: 15)

      expect(K8sClient, :get_pod, fn "tuist-runners", ^pod_name ->
        {:ok,
         %{
           "metadata" => %{
             "resourceVersion" => "456",
             "annotations" => %{
               InteractiveSessions.vnc_session_id_annotation() => Integer.to_string(active.id),
               InteractiveSessions.vnc_requested_at_annotation() => "2026-07-08T10:00:00Z",
               InteractiveSessions.vnc_relay_token_hash_annotation() =>
                 Base.url_encode64(active.token_hash, padding: false),
               InteractiveSessions.vnc_state_annotation() => "ready",
               InteractiveSessions.vnc_relay_host_annotation() => "100.88.125.7",
               InteractiveSessions.vnc_relay_port_annotation() => "49152",
               InteractiveSessions.vnc_relay_ready_at_annotation() => "2026-07-08T10:00:02Z"
             }
           }
         }}
      end)

      expect(K8sClient, :patch_pod, fn "tuist-runners", ^pod_name, patch ->
        assert get_in(patch, ["metadata", "resourceVersion"]) == "456"
        annotations = get_in(patch, ["metadata", "annotations"])

        assert annotations[InteractiveSessions.vnc_session_id_annotation()] == nil
        assert annotations[InteractiveSessions.vnc_requested_at_annotation()] == nil
        assert annotations[InteractiveSessions.vnc_relay_token_hash_annotation()] == nil
        assert annotations[InteractiveSessions.vnc_state_annotation()] == nil
        assert annotations[InteractiveSessions.vnc_relay_host_annotation()] == nil
        assert annotations[InteractiveSessions.vnc_relay_port_annotation()] == nil
        assert annotations[InteractiveSessions.vnc_relay_ready_at_annotation()] == nil

        {:ok, %{}}
      end)

      assert {:ok, closed} = InteractiveSessions.close_if_disconnected(active.id, "connection-disconnected")

      assert closed.state == :closed
      assert closed.close_reason == "browser_disconnect"
      assert closed.closed_at
    end

    test "keeps the session open while another WebSocket connection is active" do
      account = account_fixture()
      user = user_fixture()
      {:ok, session} = InteractiveSessions.request_vnc(job(account), account, user)
      {:ok, active} = InteractiveSessions.mark_active(session, "connection-old")
      {:ok, reconnected} = InteractiveSessions.mark_active(active, "connection-new")

      assert {:ok, _job} = InteractiveSessions.schedule_disconnect_close(reconnected, "connection-old", grace_seconds: 15)
      assert {:ok, :active_connections} = InteractiveSessions.close_if_disconnected(reconnected.id, "connection-old")

      assert Repo.reload!(session).closed_at == nil

      assert Repo.get_by!(InteractiveSessionConnection,
               interactive_session_id: reconnected.id,
               connection_id: "connection-old"
             ).disconnected_at

      assert Repo.get_by!(InteractiveSessionConnection,
               interactive_session_id: reconnected.id,
               connection_id: "connection-new"
             ).disconnected_at == nil
    end

    test "waits for the newest disconnected browser cleanup before closing a shared session" do
      account = account_fixture()
      user = user_fixture()
      pod_name = "pod-shared-disconnect"
      {:ok, session} = InteractiveSessions.request_vnc(job(account, %{pod_name: pod_name}), account, user)
      {:ok, active} = InteractiveSessions.mark_active(session, "connection-old")
      {:ok, shared} = InteractiveSessions.mark_active(active, "connection-new")

      assert {:ok, _job} = InteractiveSessions.schedule_disconnect_close(shared, "connection-old", grace_seconds: 15)
      assert {:ok, _job} = InteractiveSessions.schedule_disconnect_close(shared, "connection-new", grace_seconds: 15)

      assert {:ok, :newer_disconnect_pending} =
               InteractiveSessions.close_if_disconnected(shared.id, "connection-old")

      assert Repo.reload!(session).closed_at == nil

      expect(K8sClient, :get_pod, fn "tuist-runners", ^pod_name ->
        {:error, :not_found}
      end)

      assert {:ok, closed} = InteractiveSessions.close_if_disconnected(shared.id, "connection-new")

      assert closed.state == :closed
      assert closed.close_reason == "browser_disconnect"
      assert closed.closed_at
    end
  end

  describe "close_expired/1" do
    test "does not clear the relay or close a session renewed during the pod lookup" do
      account = account_fixture()
      user = user_fixture()
      job = job(account)
      {:ok, session} = InteractiveSessions.request_vnc(job, account, user)
      now = DateTime.utc_now(:second)
      session |> Ecto.Changeset.change(expires_at: now) |> Repo.update!()

      reject(&K8sClient.patch_pod/3)

      expect(K8sClient, :get_pod, fn _, _ ->
        {:ok, renewed} = InteractiveSessions.request_vnc(job, account, user)

        annotations = %{
          InteractiveSessions.vnc_session_id_annotation() => Integer.to_string(renewed.id),
          InteractiveSessions.vnc_relay_token_hash_annotation() => Base.url_encode64(renewed.token_hash, padding: false)
        }

        {:ok, %{"metadata" => %{"resourceVersion" => "789", "annotations" => annotations}}}
      end)

      assert {:ok, 0} = InteractiveSessions.close_expired(now)
      assert InteractiveSessions.open?(session.id)
    end

    test "closes open sessions whose hard TTL elapsed" do
      account = account_fixture()
      user = user_fixture()
      {:ok, session} = InteractiveSessions.request_vnc(job(account), account, user)

      session
      |> Ecto.Changeset.change(expires_at: ~U[2026-07-06 11:59:59Z])
      |> Repo.update!()

      expect(K8sClient, :get_pod, fn "tuist-runners", _pod_name ->
        {:error, :not_found}
      end)

      assert {:ok, 1} = InteractiveSessions.close_expired(~U[2026-07-06 12:00:00Z])

      expired = Repo.reload!(session)
      assert expired.state == :closed
      assert expired.close_reason == "expired"
      assert DateTime.compare(expired.closed_at, ~U[2026-07-06 12:00:00Z]) == :eq
    end
  end

  # Production threads the caller's own claim handle into `mark_running/3`;
  # these tests only need "promote the claim that exists", so they read it
  # back. The guard itself is covered in the `mark_running/3` describe.
  defp mark_running!(workflow_job_id, runner_name) do
    claim = Repo.one!(from(c in Tuist.Runners.Claim, where: c.workflow_job_id == ^workflow_job_id))
    Claims.mark_running(workflow_job_id, runner_name, claim.claimed_at)
  end
end
