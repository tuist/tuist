defmodule Tuist.Runners.DispatchTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Mimic

  alias Tuist.Environment
  alias Tuist.Kubernetes.Client
  alias Tuist.Repo
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.Catalog
  alias Tuist.Runners.Claims
  alias Tuist.Runners.Concurrency
  alias Tuist.Runners.Dispatch
  alias Tuist.Runners.ImageRollout
  alias Tuist.Runners.ImageRolloutLine
  alias Tuist.Runners.ImageRolloutWaveAssignment
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.JobSteps
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.RunnerSessions
  alias Tuist.Runners.Workers.FetchLogsWorker
  alias Tuist.Runners.Workers.FlushJobTransitionEventsWorker
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Runners.WorkflowJobs
  alias Tuist.VCS
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup :verify_on_exit!

  setup do
    cache = :"runners_dispatch_#{System.unique_integer([:positive])}"
    start_supervised!({Cachex, name: cache})
    stub(Dispatch, :cache_name, fn -> cache end)

    # Default: no installation row for the webhook's installation_id, so
    # deliveries resolve to no account. Cases that need one call
    # `installed_for/1`.
    stub(VCS, :get_github_app_installation_by_installation_id, fn _, _ -> {:error, :not_found} end)

    # Disable the macOS protected-profile auto-bootstrap globally for
    # this suite. `Accounts.create_organization` and `Accounts.create_user`
    # auto-create a `macos` profile when the macOS catalog has a
    # default Xcode + shape; with `default_xcode_version/0 -> nil`
    # the bootstrap short-circuits to `{:ok, :no_macos_capable}` and
    # the resulting accounts only carry the `linux` protected
    # profile. Test cases that care about a macOS profile add their
    # own per-account inserts. (Stubbing Linux is unnecessary — the
    # `linux` bootstrap reads the test-config default shape.)
    stub(Catalog, :default_xcode_version, fn -> nil end)
    :ok
  end

  defp enabled_account do
    account = AccountsFixtures.organization_fixture().account
    Concurrency.raise_to_plan_defaults(account, :pro)
    account
  end

  defp queued_payload(opts) do
    owner = Keyword.get(opts, :owner, "tuist")
    labels = Keyword.get(opts, :labels, ["tuist-macos"])
    workflow_job_id = Keyword.get(opts, :id, System.unique_integer([:positive]))

    %{
      "action" => "queued",
      "workflow_job" => %{
        "id" => workflow_job_id,
        "labels" => labels,
        "run_id" => Keyword.get(opts, :run_id, 1),
        "run_attempt" => 1,
        "name" => "Build",
        "head_branch" => "main",
        "head_sha" => "abc"
      },
      "repository" => %{"full_name" => "#{owner}/repo"}
    }
  end

  defp pool_cr(opts) do
    %{
      "metadata" => %{"name" => Keyword.fetch!(opts, :name)},
      "spec" => %{"dispatchLabel" => Keyword.fetch!(opts, :label)}
    }
  end

  defp completed_payload(opts) do
    owner = Keyword.get(opts, :owner, "tuist")
    labels = Keyword.get(opts, :labels, ["tuist-macos"])

    job =
      maybe_put(
        %{
          "id" => Keyword.get(opts, :id, System.unique_integer([:positive])),
          "labels" => labels,
          "run_id" => Keyword.get(opts, :run_id, 1),
          "run_attempt" => 1,
          "name" => "Build",
          "head_branch" => "main",
          "head_sha" => "abc",
          "conclusion" => Keyword.get(opts, :conclusion, "success"),
          "started_at" => Keyword.get(opts, :job_started_at),
          "completed_at" => Keyword.get(opts, :job_completed_at),
          "steps" => Keyword.get(opts, :steps, [])
        },
        "runner_name",
        Keyword.get(opts, :runner_name)
      )

    %{
      "action" => "completed",
      "workflow_job" => job,
      "repository" => %{"full_name" => "#{owner}/repo"}
    }
  end

  defp in_progress_payload(opts) do
    %{
      "action" => "in_progress",
      "workflow_job" =>
        maybe_put(
          %{"id" => Keyword.get(opts, :id, System.unique_integer([:positive]))},
          "runner_name",
          Keyword.get(opts, :runner_name)
        ),
      "repository" => %{"full_name" => "tuist/repo"}
    }
  end

  # A real claim in `running`, lifecycle row and all, for the cases that
  # exercise the claim path itself rather than stubbing it.
  defp claim_running!(account, workflow_job_id, pod_name, runner_name) do
    :ok =
      WorkflowJobs.upsert_queued(%{
        workflow_job_id: workflow_job_id,
        account_id: account.id,
        fleet_name: "macos-pool",
        platform: "macos",
        vcpus: 6,
        memory_gb: 14,
        repository: "tuist/tuist"
      })

    {:ok, claim} =
      Claims.attempt(workflow_job_id, account.id, "macos-pool", pod_name, %{
        platform: :macos,
        vcpus: 6,
        memory_gb: 14
      })

    :ok = Claims.mark_running(workflow_job_id, runner_name, claim.claimed_at)

    claim
  end

  defp queue_job!(account, workflow_job_id) do
    :ok =
      WorkflowJobs.upsert_queued(%{
        workflow_job_id: workflow_job_id,
        account_id: account.id,
        fleet_name: "macos-pool",
        platform: "macos",
        vcpus: 6,
        memory_gb: 14,
        repository: "tuist/tuist"
      })
  end

  # The App installation every delivery in these cases comes from belongs
  # to `account`, the only way a github.com delivery resolves an account.
  defp installed_for(account) do
    stub(VCS, :get_github_app_installation_by_installation_id, fn _, _ -> {:ok, %{account_id: account.id}} end)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  describe "handle_webhook/2" do
    test "returns {:ignored, :no_account} when the installation has no row" do
      assert {:ignored, :no_account} =
               Dispatch.handle_webhook(queued_payload(owner: "ghost"), 1)
    end

    test "resolves the account via the installation even when the org login doesn't match the handle" do
      account = enabled_account()

      # The customer's GitHub org login differs from their Tuist handle,
      # but the App installation maps straight to the account.

      stub(VCS, :get_github_app_installation_by_installation_id, fn 123_975_483, [client_url: "https://github.com"] ->
        {:ok, %{account_id: account.id}}
      end)

      stub(Client, :list_runner_pools, fn _ns ->
        {:ok, [pool_cr(name: "macos-pool", label: "tuist-macos")]}
      end)

      payload = queued_payload(owner: "DigitalSolutionsPest", labels: ["tuist-macos"])

      assert {:ok, :queued} = Dispatch.handle_webhook(payload, 123_975_483)
      :ok = perform_job(FlushJobTransitionEventsWorker, %{})

      counts = Jobs.status_counts(account.id)
      assert Map.get(counts, "queued", 0) == 1
    end

    test "returns {:ignored, :allowance_exhausted} when a free account has spent its runner allowance" do
      account = enabled_account()
      installed_for(account)
      stub(Allowance, :exhausted?, fn a -> a.id == account.id end)

      # Nothing is enqueued and nothing tells GitHub, so the job stays
      # queued there until it times out. The server-side log is the only
      # signal that a limit rather than a capacity shortage stopped it.
      reject(&Jobs.enqueue_if_missing/1)

      assert {:ignored, :allowance_exhausted} =
               Dispatch.handle_webhook(queued_payload(owner: account.name), 1)
    end

    test "queues a job larger than its account's whole limit, to wait until the limit admits it" do
      account = enabled_account()
      installed_for(account)

      stub(Client, :list_runner_pools, fn _ns ->
        {:ok, [pool_cr(name: "macos-pool", label: "tuist-macos")]}
      end)

      # One vCPU short of the pool's guest, as Air's limit is of the larger shape.
      %{vcpus: vcpus, memory_gb: memory_gb} =
        ["tuist-macos"] |> Dispatch.match_pool() |> elem(1)

      {:ok, _} =
        Concurrency.update_limits(account, %{
          runner_linux_vcpus_limit: 32,
          runner_linux_memory_gb_limit: 64,
          runner_macos_vcpus_limit: vcpus - 1,
          runner_macos_memory_gb_limit: memory_gb
        })

      assert {:ok, :queued} =
               Dispatch.handle_webhook(queued_payload(owner: account.name, labels: ["tuist-macos"]), 1)
    end

    test "keeps dispatching for an account whose allowance is intact" do
      account = enabled_account()
      installed_for(account)
      stub(Allowance, :exhausted?, fn _account -> false end)

      stub(Client, :list_runner_pools, fn _ns ->
        {:ok, [pool_cr(name: "macos-pool", label: "tuist-macos")]}
      end)

      assert {:ok, :queued} =
               Dispatch.handle_webhook(queued_payload(owner: account.name, labels: ["tuist-macos"]), 1)
    end

    test "returns {:ignored, :runners_disabled} when runners aren't enabled for the account" do
      account = enabled_account()

      installed_for(account)
      stub(Environment, :runners_available?, fn -> false end)

      assert {:ignored, :runners_disabled} =
               Dispatch.handle_webhook(queued_payload(owner: account.name), 1)
    end

    test "refuses a github.com job whose repository a personal account owns instead of queueing it" do
      account = enabled_account()
      installed_for(account)

      stub(Client, :list_runner_pools, fn _ns ->
        {:ok, [pool_cr(name: "macos-pool", label: "tuist-macos")]}
      end)

      handler_id = make_ref()
      on_exit(fn -> :telemetry.detach(handler_id) end)
      test_pid = self()

      :ok =
        :telemetry.attach(
          handler_id,
          Tuist.Runners.Telemetry.event_name_dispatch_refused(),
          fn _name, measurements, metadata, _ -> send(test_pid, {:refused, measurements, metadata}) end,
          nil
        )

      # GitHub never lets the App register a runner for it, so a queued row
      # would only claim runners that fail to mint until GitHub cancels it.
      reject(&Jobs.enqueue_if_missing/1)

      payload = put_in(queued_payload(owner: account.name)["repository"]["owner"], %{"type" => "User"})

      assert {:ignored, :repository_not_org_owned} = Dispatch.handle_webhook(payload, 1)
      assert_receive {:refused, %{count: 1}, %{provider: "github", reason: "repository_not_org_owned"}}
    end

    test "queues a github.com job whose repository an organization owns" do
      account = enabled_account()
      installed_for(account)

      stub(Client, :list_runner_pools, fn _ns ->
        {:ok, [pool_cr(name: "macos-pool", label: "tuist-macos")]}
      end)

      payload = put_in(queued_payload(owner: account.name)["repository"]["owner"], %{"type" => "Organization"})

      assert {:ok, :queued} = Dispatch.handle_webhook(payload, 1)
    end

    test "leaves a GHES job whose repository a user owns to dispatch, whose App may be allowed to mint it" do
      account = enabled_account()

      stub(Client, :list_runner_pools, fn _ns ->
        {:ok, [pool_cr(name: "macos-pool", label: "tuist-macos")]}
      end)

      payload = put_in(queued_payload(owner: account.name)["repository"]["owner"], %{"type" => "User"})

      assert {:ok, :queued} = Dispatch.handle_webhook(payload, 1, account.id)
    end

    test "returns {:ignored, :no_matching_pool} when none of the pools' dispatchLabels match" do
      account = enabled_account()

      installed_for(account)

      stub(Client, :list_runner_pools, fn _ns ->
        {:ok, [pool_cr(name: "default", label: "tuist-linux")]}
      end)

      payload = queued_payload(owner: account.name, labels: ["tuist-macos"])
      assert {:ignored, :no_matching_pool} = Dispatch.handle_webhook(payload, 1)
    end

    test "enqueues waiting self-hosted jobs as queued work" do
      account = enabled_account()

      installed_for(account)

      stub(Client, :list_runner_pools, fn _ns ->
        {:ok, [pool_cr(name: "macos-pool", label: "tuist-macos")]}
      end)

      payload =
        [owner: account.name, labels: ["self-hosted", "tuist-macos"]]
        |> queued_payload()
        |> Map.put("action", "waiting")

      assert {:ok, :queued} = Dispatch.handle_webhook(payload, 1)
      :ok = perform_job(FlushJobTransitionEventsWorker, %{})

      counts = Jobs.status_counts(account.id)
      assert Map.get(counts, "queued", 0) == 1
    end

    test "stores when GitHub created the job, apart from when its webhook arrived" do
      account = enabled_account()

      installed_for(account)

      stub(Client, :list_runner_pools, fn _ns ->
        {:ok, [pool_cr(name: "macos-pool", label: "tuist-macos")]}
      end)

      workflow_job_id = System.unique_integer([:positive])

      payload =
        [owner: account.name, id: workflow_job_id, run_id: 7]
        |> queued_payload()
        |> put_in(["workflow_job", "created_at"], "2026-12-10T17:02:11Z")

      assert {:ok, :queued} = Dispatch.handle_webhook(payload, 1)
      :ok = perform_job(FlushJobTransitionEventsWorker, %{})

      assert {:ok, job} = Jobs.get_for_account(account.id, workflow_job_id)
      assert job.github_created_at == ~U[2026-12-10 17:02:11.000000Z]
      assert DateTime.after?(job.enqueued_at, job.github_created_at)

      assert [replicated] = Jobs.list_for_workflow_run(account.id, "#{account.name}/repo", 7)
      assert replicated.github_created_at == ~U[2026-12-10 17:02:11.000000Z]
    end

    test "returns an enqueue failure so the webhook worker retries it" do
      account = enabled_account()

      installed_for(account)

      stub(Client, :list_runner_pools, fn _ns ->
        {:ok, [pool_cr(name: "macos-pool", label: "tuist-macos")]}
      end)

      stub(Jobs, :enqueue_if_missing, fn _attrs -> {:error, :rollback} end)

      assert {:error, :rollback} =
               Dispatch.handle_webhook(queued_payload(owner: account.name), 1)
    end

    test "returns {:ignored, :no_pools} when the cluster has no RunnerPool CRs" do
      account = enabled_account()

      installed_for(account)
      stub(Client, :list_runner_pools, fn _ns -> {:ok, []} end)

      assert {:ignored, :no_pools} =
               Dispatch.handle_webhook(queued_payload(owner: account.name), 1)
    end

    test "caches the account lookup across two webhook calls within the TTL" do
      account = enabled_account()

      expect(VCS, :get_github_app_installation_by_installation_id, 1, fn _, _ -> {:ok, %{account_id: account.id}} end)
      stub(Client, :list_runner_pools, fn _ns -> {:ok, []} end)

      payload = queued_payload(owner: account.name)

      assert {:ignored, :no_pools} = Dispatch.handle_webhook(payload, 1)
      assert {:ignored, :no_pools} = Dispatch.handle_webhook(payload, 1)
    end
  end

  describe "handle_webhook/2 completed" do
    test "writes the workflow_job steps to runner_job_steps and skips nameless entries" do
      test_pid = self()

      stub(Jobs, :complete, fn _id, conclusion, _opts ->
        send(test_pid, {:completed, conclusion})
        {:ok, %{account_id: 777}}
      end)

      stub(JobSteps, :record, fn rows ->
        send(test_pid, {:steps, rows})
        :ok
      end)

      payload =
        completed_payload(
          id: 4242,
          conclusion: "success",
          steps: [
            %{
              "name" => "Set up job",
              "status" => "completed",
              "conclusion" => "success",
              "number" => 1,
              "started_at" => "2026-05-28T10:00:00Z",
              "completed_at" => "2026-05-28T10:00:05Z"
            },
            # A nameless entry is dropped rather than stored half-formed.
            %{"status" => "completed"}
          ]
        )

      assert {:ok, :completed} = Dispatch.handle_webhook(payload, 1)

      assert_receive {:completed, "success"}
      assert_receive {:steps, rows}

      assert [
               %{
                 workflow_job_id: 4242,
                 account_id: 777,
                 number: 1,
                 name: "Set up job",
                 status: "completed",
                 conclusion: "success",
                 started_at: %DateTime{} = started_at,
                 completed_at: %DateTime{} = completed_at
               }
             ] = rows

      assert DateTime.to_iso8601(started_at) =~ "2026-05-28T10:00:00"
      assert DateTime.to_iso8601(completed_at) =~ "2026-05-28T10:00:05"
    end

    test "skips the steps write entirely when the payload carries no steps" do
      test_pid = self()
      stub(Jobs, :complete, fn _id, _conclusion, _opts -> {:ok, %{account_id: 1}} end)

      stub(JobSteps, :record, fn rows ->
        send(test_pid, {:steps, rows})
        :ok
      end)

      assert {:ok, :completed} = Dispatch.handle_webhook(completed_payload(steps: []), 1)

      assert_receive {:steps, []}
    end

    test "enqueues the log fetch when the job actually ran steps" do
      stub(Jobs, :complete, fn _id, _conclusion, _opts -> {:ok, %{account_id: 1}} end)
      stub(JobSteps, :record, fn _rows -> :ok end)

      payload =
        completed_payload(
          id: 4310,
          conclusion: "success",
          steps: [%{"name" => "Set up job", "status" => "completed", "number" => 1}]
        )

      assert {:ok, :completed} = Dispatch.handle_webhook(payload, 1)

      assert_enqueued(worker: FetchLogsWorker, args: %{workflow_job_id: 4310, repository: "tuist/repo"})
    end

    test "skips the log fetch for a completed job that never ran a step" do
      # `skipped` (an `if:` gate) and `cancelled`-while-queued jobs ship
      # no steps and have no log archive on GitHub's side, so fetching
      # one only burns every retry on a permanent 404.
      stub(Jobs, :complete, fn _id, _conclusion, _opts -> {:ok, %{account_id: 1}} end)
      stub(JobSteps, :record, fn _rows -> :ok end)

      for {id, conclusion} <- [{4320, "skipped"}, {4321, "cancelled"}] do
        assert {:ok, :completed} =
                 Dispatch.handle_webhook(completed_payload(id: id, conclusion: conclusion, steps: []), 1)

        refute_enqueued(worker: FetchLogsWorker, args: %{workflow_job_id: id})
      end
    end

    test "propagates an unexpected error from the completion write so Oban retries" do
      stub(Jobs, :complete, fn _id, _conclusion, _opts -> {:error, :rollback} end)

      payload =
        completed_payload(
          id: 4400,
          conclusion: "success",
          steps: [%{"name" => "Set up job", "status" => "completed", "number" => 1}]
        )

      assert {:error, :rollback} = Dispatch.handle_webhook(payload, 1)

      refute_enqueued(worker: FetchLogsWorker, args: %{workflow_job_id: 4400})
    end

    test "propagates an unexpected error from the completed-before-queued write" do
      account = enabled_account()

      installed_for(account)

      stub(Client, :list_runner_pools, fn _ns ->
        {:ok, [pool_cr(name: "macos-pool", label: "tuist-macos")]}
      end)

      stub(Jobs, :complete, fn _id, _conclusion, _opts -> {:error, :not_found} end)
      stub(Jobs, :record_completed, fn _attrs, _conclusion -> {:error, :rollback} end)

      payload =
        completed_payload(
          owner: account.name,
          id: 4410,
          conclusion: "cancelled",
          labels: ["self-hosted", "tuist-macos"]
        )

      assert {:error, :rollback} = Dispatch.handle_webhook(payload, 1)
    end

    test "does not resurrect a canceled job when completed arrives before queued" do
      account = enabled_account()
      workflow_job_id = System.unique_integer([:positive])

      installed_for(account)
      stub(Claims, :complete, fn ^workflow_job_id -> :ok end)

      stub(Client, :list_runner_pools, fn _ns ->
        {:ok, [pool_cr(name: "macos-pool", label: "tuist-macos")]}
      end)

      completed =
        completed_payload(
          owner: account.name,
          id: workflow_job_id,
          conclusion: "cancelled",
          labels: ["self-hosted", "tuist-macos"]
        )

      assert {:ok, :completed} = Dispatch.handle_webhook(completed, 1)

      queued =
        queued_payload(
          owner: account.name,
          id: workflow_job_id,
          labels: ["self-hosted", "tuist-macos"]
        )

      assert {:ok, :queued} = Dispatch.handle_webhook(queued, 1)
      :ok = perform_job(FlushJobTransitionEventsWorker, %{})

      assert {:ok, job} = Jobs.get_for_account(account.id, workflow_job_id)
      assert job.status == "completed"
      assert job.conclusion == "cancelled"
      assert {:error, :empty} = Jobs.pick_queued("macos-pool")
    end
  end

  describe "handle_webhook/2 github.com delivery from an installation with no row" do
    # Anyone can install the public Tuist App on a GitHub organization and
    # skip the setup callback, which leaves no installation row. When that
    # organization's login equals a Tuist handle, its deliveries must not
    # speak for that account: GitHub verified the installation, not who
    # owns the handle.
    setup do
      victim = enabled_account()
      now = DateTime.utc_now()

      session =
        Repo.insert!(%RunnerSession{
          account_id: victim.id,
          workflow_job_id: 7_100,
          fleet_name: "macos-pool",
          pod_name: "victim-pod",
          runner_name: "victim-runner",
          platform: :macos,
          vcpus: 6,
          memory_gb: 14,
          billing_multiplier: 10_000,
          started_at: DateTime.add(now, -60, :second),
          inserted_at: DateTime.truncate(now, :second),
          updated_at: DateTime.truncate(now, :second)
        })

      stub(Client, :list_runner_pools, fn _ns ->
        {:ok, [pool_cr(name: "macos-pool", label: "tuist-macos")]}
      end)

      # Handles are citext, so any casing of the organization login used to match.
      %{victim: victim, session: session, owner: String.upcase(victim.name)}
    end

    test "does not enqueue work for the account whose handle matches the owner", %{victim: victim, owner: owner} do
      assert {:ignored, :no_account} = Dispatch.handle_webhook(queued_payload(owner: owner), 9_999)
      :ok = perform_job(FlushJobTransitionEventsWorker, %{})

      assert Map.get(Jobs.status_counts(victim.id), "queued", 0) == 0
    end

    test "does not bind or bill a job window on that account's runner", %{session: session, owner: owner} do
      now = DateTime.utc_now()

      payload =
        completed_payload(
          owner: owner,
          id: 7_101,
          runner_name: "victim-runner",
          job_started_at: now |> DateTime.add(-5 * 3600, :second) |> DateTime.to_iso8601(),
          job_completed_at: DateTime.to_iso8601(now)
        )

      Dispatch.handle_webhook(payload, 9_999)

      stored = Repo.get!(RunnerSession, session.id)
      assert is_nil(stored.executed_workflow_job_id)
      assert is_nil(stored.job_started_at)
      assert is_nil(stored.job_ended_at)
    end

    test "does not re-attribute a running claim of that account", %{victim: victim} do
      claim_running!(victim, 7_200, "victim-claim-pod", "victim-claim-runner")

      payload =
        put_in(
          in_progress_payload(id: 7_201, runner_name: "victim-claim-runner"),
          ["repository", "full_name"],
          "#{String.upcase(victim.name)}/repo"
        )

      assert :ignored = Dispatch.handle_webhook(payload, 9_999)
      assert Repo.get!(WorkflowJob, 7_200).status == "running"
    end
  end

  describe "handle_webhook/2 in_progress" do
    setup do
      account = enabled_account()
      installed_for(account)
      %{account: account}
    end

    test "records the runner→job binding and reports matched", %{account: account} do
      test_pid = self()
      account_id = account.id

      stub(Claims, :record_execution, fn "runner-a", 4300, ^account_id ->
        send(test_pid, {:claim_exec, "runner-a", 4300})
        :matched
      end)

      stub(RunnerSessions, :record_execution, fn "runner-a", 4300, ^account_id ->
        send(test_pid, {:session_exec, "runner-a", 4300})
        :matched
      end)

      assert {:ok, :matched} =
               Dispatch.handle_webhook(in_progress_payload(id: 4300, runner_name: "runner-a"), 1)

      assert_receive {:claim_exec, "runner-a", 4300}
      assert_receive {:session_exec, "runner-a", 4300}
    end

    test "surfaces a claim↔execution mismatch when GitHub ran a different job" do
      stub(Claims, :record_execution, fn "runner-b", 4400, _acct -> {:mismatch, nil} end)
      stub(RunnerSessions, :record_execution, fn "runner-b", 4400, _acct -> :mismatch end)

      assert {:ok, :mismatch} =
               Dispatch.handle_webhook(in_progress_payload(id: 4400, runner_name: "runner-b"), 1)
    end

    # The payoff of keying claims by Pod, end to end against a real claim:
    # GitHub gave this runner a sibling's job, so the job it was minted for
    # is running nowhere and goes straight back to the queue instead of
    # waiting for the Pod to stop. GitHub never re-announces it, so nothing
    # else would. The Pod keeps its slot for the job it actually took.
    test "re-queues the job displaced by the runner shuffle", %{account: account} do
      workflow_job_id = 4410
      claim = claim_running!(account, workflow_job_id, "pod-displaced", "runner-displaced")

      stub(RunnerSessions, :record_execution, fn "runner-displaced", 4411, _acct -> :mismatch end)

      assert {:ok, :mismatch} =
               Dispatch.handle_webhook(in_progress_payload(id: 4411, runner_name: "runner-displaced"), 1)

      row = Repo.get!(WorkflowJob, workflow_job_id)
      assert row.status == "queued"
      assert row.pod_name == nil
      assert row.runner_name == nil
      assert row.claimed_at == nil

      assert Claims.counts_per_account() == %{account.id => 1}
      assert Claims.by_pod_name(claim.pod_name) == :error
    end

    # The other half of the shuffle. The job GitHub actually placed on the
    # runner was never claimed by this Pod, so nothing in the claim path
    # moves it: `transition_running/3` only CASes the Pod's own
    # `claimed → running`. Left alone it reads `queued` for its entire
    # runtime — the dashboard says Queued while the build burns CPU, and
    # the queue gauges the autoscaler reads count it as work still to
    # provision for.
    test "moves the job GitHub actually ran to running", %{account: account} do
      claimed_job_id = 4420
      executed_job_id = 4421
      claim_running!(account, claimed_job_id, "pod-shuffle", "runner-shuffle")
      queue_job!(account, executed_job_id)

      stub(RunnerSessions, :record_execution, fn "runner-shuffle", 4421, _acct -> :mismatch end)

      assert {:ok, :mismatch} =
               Dispatch.handle_webhook(in_progress_payload(id: executed_job_id, runner_name: "runner-shuffle"), 1)

      executed = Repo.get!(WorkflowJob, executed_job_id)
      assert executed.status == "running"
      assert executed.runner_name == "runner-shuffle"
      assert executed.pod_name == "pod-shuffle"
      assert executed.executed_workflow_job_id == executed_job_id
      assert %DateTime{} = executed.started_at
      assert %DateTime{} = executed.claimed_at

      assert Repo.get!(WorkflowJob, claimed_job_id).status == "queued"
    end

    # A job the shuffle displaced onto this runner is no longer a dispatch
    # candidate, so the only way back to `queued` is a stale claim naming
    # it — the ClickHouse-lag double-claim shape. Releasing that claim must
    # not re-queue a job that is executing on someone else's Pod.
    test "keeps an executing job out of the queue when a stale claim is released", %{account: account} do
      claimed_job_id = 4430
      executed_job_id = 4431
      claim_running!(account, claimed_job_id, "pod-stale", "runner-stale")
      queue_job!(account, executed_job_id)

      stub(RunnerSessions, :record_execution, fn "runner-stale", 4431, _acct -> :mismatch end)

      assert {:ok, :mismatch} =
               Dispatch.handle_webhook(in_progress_payload(id: executed_job_id, runner_name: "runner-stale"), 1)

      {:ok, stale_claim} =
        Claims.attempt(executed_job_id, account.id, "macos-pool", "pod-late", %{
          platform: :macos,
          vcpus: 6,
          memory_gb: 14
        })

      assert :ok = Claims.release(executed_job_id, stale_claim.claimed_at)

      assert Repo.get!(WorkflowJob, executed_job_id).status == "running"
    end

    test "a mismatch on either store wins over a matched on the other" do
      stub(Claims, :record_execution, fn _runner, _job, _acct -> :unknown_runner end)
      stub(RunnerSessions, :record_execution, fn _runner, _job, _acct -> :mismatch end)

      assert {:ok, :mismatch} =
               Dispatch.handle_webhook(in_progress_payload(id: 4500, runner_name: "runner-c"), 1)
    end

    test "ignores when neither store knows the runner" do
      stub(Claims, :record_execution, fn _runner, _job, _acct -> :unknown_runner end)
      stub(RunnerSessions, :record_execution, fn _runner, _job, _acct -> :unknown_runner end)

      assert {:ignored, :unknown_runner} =
               Dispatch.handle_webhook(in_progress_payload(id: 4600, runner_name: "runner-d"), 1)
    end

    test "ignores an in_progress payload with no runner_name" do
      assert :ignored = Dispatch.handle_webhook(in_progress_payload(id: 4700), 1)
    end

    test "ignores, touching no runner state, when the delivery resolves to no account" do
      # A runner_name is only ours to act on within the account that
      # minted it. With no account resolved from the installation we
      # must not match the name against anyone's runners.
      stub(VCS, :get_github_app_installation_by_installation_id, fn _, _ -> {:error, :not_found} end)
      reject(&Claims.record_execution/3)
      reject(&RunnerSessions.record_execution/3)

      assert :ignored =
               Dispatch.handle_webhook(in_progress_payload(id: 4750, runner_name: "runner-x"), 1)
    end
  end

  describe "handle_webhook/2 completed — attribution backstop" do
    setup do
      account = enabled_account()
      installed_for(account)
      %{account: account}
    end

    # A dropped `in_progress` means nothing ever told us this runner took a
    # different job, so the claim reaches its completion still naming the
    # job it was minted for. The runner is finished, so that job ran
    # nowhere: freeing the slot is not enough, the job has to go back to
    # the queue too, or it waits on OrphanedRunnersWorker — the delay this
    # whole path exists to remove.
    test "re-queues a displaced job when in_progress never arrived", %{account: account} do
      workflow_job_id = 4900
      claim_running!(account, workflow_job_id, "pod-silent", "runner-silent")

      stub(RunnerSessions, :record_execution, fn _r, _j, _a, _w -> :matched end)
      stub(Jobs, :complete, fn _id, _conclusion, _opts -> {:ok, %{account_id: account.id}} end)
      stub(JobSteps, :record, fn _ -> :ok end)

      assert {:ok, :completed} =
               Dispatch.handle_webhook(
                 completed_payload(id: 4901, runner_name: "runner-silent", conclusion: "success"),
                 1
               )

      assert Repo.get!(WorkflowJob, workflow_job_id).status == "queued"
      assert Claims.counts_per_account() == %{}
    end

    # The normal ordering: `in_progress` already detached and re-queued the
    # displaced job, so the completion has nothing left to hand back and
    # must not disturb whatever has happened to that job since.
    test "hands nothing back when in_progress already detached the job", %{account: account} do
      workflow_job_id = 4910
      claim_running!(account, workflow_job_id, "pod-loud", "runner-loud")

      stub(RunnerSessions, :record_execution, fn _r, _j, _a -> :mismatch end)
      stub(RunnerSessions, :record_execution, fn _r, _j, _a, _w -> :matched end)
      stub(Jobs, :complete, fn _id, _conclusion, _opts -> {:ok, %{account_id: account.id}} end)
      stub(JobSteps, :record, fn _ -> :ok end)

      assert {:ok, :mismatch} =
               Dispatch.handle_webhook(in_progress_payload(id: 4911, runner_name: "runner-loud"), 1)

      # Another Pod picks the displaced job up before the completion lands.
      :ok = WorkflowJobs.transition_claimed(workflow_job_id, "pod-next", DateTime.utc_now())

      assert {:ok, :completed} =
               Dispatch.handle_webhook(
                 completed_payload(id: 4911, runner_name: "runner-loud", conclusion: "success"),
                 1
               )

      assert Repo.get!(WorkflowJob, workflow_job_id).status == "claimed"
    end

    test "binds the runner→job on the durable session before completing", %{account: account} do
      test_pid = self()
      account_id = account.id

      stub(RunnerSessions, :record_execution, fn "runner-late", 4800, ^account_id, job_window ->
        send(test_pid, {:session_exec, "runner-late", 4800, job_window})
        :matched
      end)

      stub(Claims, :complete_by_runner_name, fn "runner-late", ^account_id, _job -> %{released: 1, requeued: []} end)
      stub(Jobs, :complete, fn _id, _conclusion, _opts -> {:ok, %{account_id: account_id}} end)
      stub(JobSteps, :record, fn _ -> :ok end)

      assert {:ok, :completed} =
               Dispatch.handle_webhook(
                 completed_payload(id: 4800, runner_name: "runner-late", steps: []),
                 1
               )

      assert_receive {:session_exec, "runner-late", 4800, _job_window}
    end

    test "leaves the delivery unacknowledged when the session write fails", %{account: account} do
      account_id = account.id

      # The billable job window is recorded nowhere else, and a session
      # missing either bound bills nothing, so acknowledging here would
      # turn a transient Postgres failure into permanently lost usage.
      stub(RunnerSessions, :record_execution, fn "runner-broken", 4802, ^account_id, _window ->
        {:error, %Ecto.Changeset{errors: [job_started_at: {"boom", []}]}}
      end)

      stub(Claims, :complete_by_runner_name, fn "runner-broken", ^account_id, _job -> %{released: 1, requeued: []} end)
      reject(&Jobs.complete/2)

      assert {:error, {:session_execution_write_failed, _}} =
               Dispatch.handle_webhook(
                 completed_payload(id: 4802, runner_name: "runner-broken", steps: []),
                 1
               )
    end

    test "passes GitHub's job window through to the billing session", %{account: account} do
      test_pid = self()
      account_id = account.id

      stub(RunnerSessions, :record_execution, fn "runner-window", 4801, ^account_id, job_window ->
        send(test_pid, {:job_window, job_window})
        :matched
      end)

      stub(Claims, :complete_by_runner_name, fn "runner-window", ^account_id, _job -> %{released: 1, requeued: []} end)
      stub(Jobs, :complete, fn _id, _conclusion, _opts -> {:ok, %{account_id: account_id}} end)
      stub(JobSteps, :record, fn _ -> :ok end)

      assert {:ok, :completed} =
               Dispatch.handle_webhook(
                 completed_payload(
                   id: 4801,
                   runner_name: "runner-window",
                   steps: [],
                   job_started_at: "2026-08-18T13:50:02Z",
                   job_completed_at: "2026-08-18T13:50:08Z"
                 ),
                 1
               )

      # This window, not the Pod's, is what the customer is billed for.
      assert_receive {:job_window,
                      %{
                        started_at: ~U[2026-08-18 13:50:02.000000Z],
                        ended_at: ~U[2026-08-18 13:50:08.000000Z]
                      }}
    end

    test "releases the executor's claim, scoped to the webhook's account", %{account: account} do
      test_pid = self()
      account_id = account.id

      stub(RunnerSessions, :record_execution, fn _r, _j, _a -> :matched end)

      stub(Claims, :complete_by_runner_name, fn runner, acct, _job ->
        send(test_pid, {:released, runner, acct})
        %{released: 1, requeued: []}
      end)

      stub(Jobs, :complete, fn _id, _conclusion, _opts -> {:ok, %{account_id: account_id}} end)
      stub(JobSteps, :record, fn _ -> :ok end)

      assert {:ok, :completed} =
               Dispatch.handle_webhook(
                 completed_payload(id: 4850, runner_name: "runner-exec", steps: []),
                 1
               )

      assert_receive {:released, "runner-exec", ^account_id}
    end

    test "skips backstop attribution when the completed payload has no runner_name (cancelled-while-queued)" do
      stub(Jobs, :complete, fn _id, _conclusion, _opts -> {:ok, %{account_id: 1}} end)
      stub(JobSteps, :record, fn _ -> :ok end)

      reject(&RunnerSessions.record_execution/3)

      assert {:ok, :completed} = Dispatch.handle_webhook(completed_payload(id: 4900, steps: []), 1)
    end
  end

  describe "resolve_dispatch_target/2 — profile path" do
    setup do
      catalog_account = AccountsFixtures.organization_fixture(preload: [:account]).account

      catalog = [
        %{vcpus: 4, memory_gb: 16, key: "4vcpu-16gb", default?: true, pool_dispatch_label: ""},
        %{vcpus: 8, memory_gb: 32, key: "8vcpu-32gb", default?: false, pool_dispatch_label: ""}
      ]

      stub(Catalog, :shapes, fn
        :linux -> catalog
        :macos -> []
      end)

      stub(Catalog, :default_shape, fn
        :linux -> Enum.find(catalog, & &1.default?)
        :macos -> nil
      end)

      stub(Catalog, :xcode_versions, fn -> [] end)
      stub(Catalog, :default_xcode_version, fn -> nil end)

      {:ok, profile} =
        Profiles.create(catalog_account, %{
          "name" => "default",
          "vcpus" => 4,
          "memory_gb" => 16
        })

      %{account: catalog_account, profile: profile}
    end

    test "resolves through the profile to the shape pool name", %{account: account} do
      assert {:ok,
              %{
                pool_name: "tuist-runner-pool-linux-4vcpu-16gb",
                requested_dispatch_label: "tuist-default",
                platform: :linux,
                vcpus: 4,
                memory_gb: 16
              }} =
               Dispatch.resolve_dispatch_target(account, ["self-hosted", "tuist-default"])
    end

    test "routes an account-image profile to the shape's image pool with its source", %{account: account} do
      stub(Environment, :runner_linux_image_pools?, fn -> true end)
      source = "ghcr.io/acme/ci@sha256:#{String.duplicate("d4", 32)}"
      {:ok, image} = Tuist.Images.register(account, %{name: "custom", source: source})
      image |> Ecto.Changeset.change(state: "converted") |> Repo.update!()

      {:ok, _} =
        Profiles.create(account, %{"name" => "custom", "vcpus" => 4, "memory_gb" => 16, "account_image_id" => image.id})

      assert {:ok, %{pool_name: "tuist-runner-pool-linux-4vcpu-16gb-images", runner_image: ^source}} =
               Dispatch.resolve_dispatch_target(account, ["self-hosted", "tuist-custom"])

      assert {:ok, %{pool_name: "tuist-runner-pool-linux-4vcpu-16gb", runner_image: nil}} =
               Dispatch.resolve_dispatch_target(account, ["self-hosted", "tuist-default"])
    end

    test "runs a shape on its runsOn shape's pool while the job keeps its own shape", %{account: account} do
      catalog = [
        %{vcpus: 4, memory_gb: 16, key: "4vcpu-16gb", default?: true, runs_on: nil},
        %{vcpus: 16, memory_gb: 32, key: "16vcpu-32gb", default?: false, runs_on: %{vcpus: 16, memory_gb: 64}},
        %{vcpus: 16, memory_gb: 64, key: "16vcpu-64gb", default?: false, runs_on: nil}
      ]

      stub(Catalog, :shapes, fn
        :linux -> catalog
        :macos -> []
      end)

      stub(Environment, :runner_linux_image_pools?, fn -> true end)
      source = "ghcr.io/acme/ci@sha256:#{String.duplicate("d4", 32)}"
      {:ok, image} = Tuist.Images.register(account, %{name: "custom", source: source})
      image |> Ecto.Changeset.change(state: "converted") |> Repo.update!()

      {:ok, _} = Profiles.create(account, %{"name" => "linux-16x32", "vcpus" => 16, "memory_gb" => 32})

      {:ok, _} =
        Profiles.create(account, %{"name" => "jammy", "vcpus" => 16, "memory_gb" => 32, "os_version" => "ubuntu-22.04"})

      {:ok, _} =
        Profiles.create(account, %{"name" => "custom", "vcpus" => 16, "memory_gb" => 32, "account_image_id" => image.id})

      assert {:ok, %{pool_name: "tuist-runner-pool-linux-16vcpu-64gb", vcpus: 16, memory_gb: 32}} =
               Dispatch.resolve_dispatch_target(account, ["self-hosted", "tuist-linux-16x32"])

      assert {:ok, %{pool_name: "tuist-runner-pool-linux-16vcpu-64gb-ubuntu-22-04", memory_gb: 32}} =
               Dispatch.resolve_dispatch_target(account, ["self-hosted", "tuist-jammy"])

      assert {:ok, %{pool_name: "tuist-runner-pool-linux-16vcpu-32gb-images", memory_gb: 32}} =
               Dispatch.resolve_dispatch_target(account, ["self-hosted", "tuist-custom"])

      assert {:ok, %{pool_name: "tuist-runner-pool-linux-4vcpu-16gb"}} =
               Dispatch.resolve_dispatch_target(account, ["self-hosted", "tuist-default"])
    end

    test "routes each OS version to its own pool", %{account: account} do
      {:ok, _} =
        Profiles.create(account, %{"name" => "jammy", "vcpus" => 4, "memory_gb" => 16, "os_version" => "ubuntu-22.04"})

      assert {:ok,
              %{pool_name: "tuist-runner-pool-linux-4vcpu-16gb-ubuntu-22-04", requested_dispatch_label: "tuist-jammy"}} =
               Dispatch.resolve_dispatch_target(account, ["self-hosted", "tuist-jammy"])

      assert {:ok, %{pool_name: "tuist-runner-pool-linux-4vcpu-16gb"}} =
               Dispatch.resolve_dispatch_target(account, ["self-hosted", "tuist-default"])
    end

    test "falls back to legacy pool match for non-Linux labels (macOS)", %{account: account} do
      stub(Client, :list_runner_pools, fn _ns ->
        {:ok,
         [
           %{
             "metadata" => %{"name" => "macos-pool"},
             "spec" => %{
               "dispatchLabel" => "tuist-macos",
               "runnerLabels" => ["self-hosted", "macOS", "ARM64"]
             }
           }
         ]}
      end)

      assert {:ok,
              %{
                pool_name: "macos-pool",
                requested_dispatch_label: "tuist-macos"
              }} = Dispatch.resolve_dispatch_target(account, ["self-hosted", "tuist-macos"])
    end

    test "returns :no_matching_profile when neither path matches", %{account: account} do
      stub(Client, :list_runner_pools, fn _ns -> {:ok, []} end)

      # Legacy path returns :no_pools when there are no pools at all,
      # which trumps the profile-side miss.
      assert {:error, :no_pools} =
               Dispatch.resolve_dispatch_target(account, ["self-hosted", "tuist-unknown"])
    end
  end

  describe "Linux jobs share runner capacity" do
    test "different accounts resolve to the same profile pool" do
      account = enabled_account()
      other = enabled_account()
      {:ok, profile} = Profiles.create(account, %{name: "vrack-test", platform: :linux, vcpus: 2, memory_gb: 8})
      {:ok, _} = Profiles.create(other, %{name: "vrack-test", platform: :linux, vcpus: 2, memory_gb: 8})

      for actor <- [account, other] do
        assert {:ok, %{pool_name: name}} = Dispatch.resolve_dispatch_target(actor, ["tuist-vrack-test"])
        assert name == Catalog.pool_name(profile)
      end
    end

    test "legacy labels keep their pool and retired internal labels stay hidden" do
      account = enabled_account()
      normal = [name: "linux-shared", label: "linux-legacy"] |> pool_cr() |> put_in(["spec", "os"], "linux")

      retired = %{
        "metadata" => %{"name" => "linux-vrack", "labels" => %{"tuist.dev/network-cohort" => "vrack"}},
        "spec" => %{"dispatchLabel" => "linux-internal-vrack", "os" => "linux"}
      }

      stub(Client, :list_runner_pools, fn _ -> {:ok, [normal, retired]} end)
      assert {:ok, %{pool_name: "linux-shared"}} = Dispatch.resolve_dispatch_target(account, ["linux-legacy"])
      assert {:error, :no_matching_pool} = Dispatch.resolve_dispatch_target(account, ["linux-internal-vrack"])
    end
  end

  describe "resolve_dispatch_target/2 — site routing" do
    setup do
      account = AccountsFixtures.organization_fixture(preload: [:account]).account
      prefix = Environment.runners_macos_pool_name_prefix()

      Repo.insert!(%Profile{
        account_id: account.id,
        name: "macos",
        platform: :macos,
        xcode_version: "26.6",
        vcpus: Catalog.default_shape(:macos).vcpus,
        memory_gb: Catalog.default_shape(:macos).memory_gb
      })

      Repo.insert!(%Profile{
        account_id: account.id,
        name: "old-xcode",
        platform: :macos,
        xcode_version: "26.5",
        vcpus: Catalog.default_shape(:macos).vcpus,
        memory_gb: Catalog.default_shape(:macos).memory_gb
      })

      stub(Environment, :runners_site_pools, fn ->
        %{"#{prefix}-ber1-26-6" => %{site: "ber1", platform: :macos}}
      end)

      %{account: account, prefix: prefix}
    end

    test "a macOS profile runs on the rack pool for its Xcode and shape", %{account: account, prefix: prefix} do
      assert {:ok, %{pool_name: pool_name, requested_dispatch_label: "tuist-macos", platform: :macos}} =
               Dispatch.resolve_dispatch_target(account, ["tuist-macos"])

      assert pool_name == "#{prefix}-ber1-26-6"
    end

    test "a profile no site racks keeps its catalog pool name", %{account: account, prefix: prefix} do
      assert {:ok, %{pool_name: pool_name}} = Dispatch.resolve_dispatch_target(account, ["tuist-old-xcode"])
      assert pool_name == "#{prefix}-26-5"
    end

    test "a profile runs on the racked bundle holding its Xcode", %{account: account, prefix: prefix} do
      stub(Environment, :runner_macos_bundles, fn ->
        [%{name: "bundle-26", os_version: "macos-26", xcode_versions: ["26.6", "26.4.1"]}]
      end)

      stub(Environment, :runners_site_pools, fn ->
        %{
          "#{prefix}-ber1-26-6" => %{site: "ber1", platform: :macos},
          "#{prefix}-ber1-bundle-26" => %{site: "ber1", platform: :macos}
        }
      end)

      assert {:ok, %{pool_name: bundle_pool}} = Dispatch.resolve_dispatch_target(account, ["tuist-macos"])
      assert bundle_pool == "#{prefix}-ber1-bundle-26"

      # An Xcode no bundle holds keeps its own pool.
      assert {:ok, %{pool_name: own_pool}} = Dispatch.resolve_dispatch_target(account, ["tuist-old-xcode"])
      assert own_pool == "#{prefix}-26-5"
    end

    test "a bundle in rollout takes only accounts on the rollout flag", %{account: account, prefix: prefix} do
      stub(Environment, :runner_macos_bundles, fn ->
        [%{name: "bundle-26", os_version: "macos-26", xcode_versions: ["26.6"], flagged: true}]
      end)

      stub(Environment, :runners_site_pools, fn ->
        %{
          "#{prefix}-ber1-26-6" => %{site: "ber1", platform: :macos},
          "#{prefix}-ber1-bundle-26" => %{site: "ber1", platform: :macos}
        }
      end)

      assert {:ok, %{pool_name: own_pool}} = Dispatch.resolve_dispatch_target(account, ["tuist-macos"])
      assert own_pool == "#{prefix}-ber1-26-6"

      stub(FunWithFlags, :enabled?, fn
        :runner_xcode_bundle_rollout, [for: %{id: id}] -> id == account.id
        _, _ -> false
      end)

      assert {:ok, %{pool_name: bundle_pool}} = Dispatch.resolve_dispatch_target(account, ["tuist-macos"])
      assert bundle_pool == "#{prefix}-ber1-bundle-26"
    end

    test "a line's candidate pool takes only accounts on the candidate rollout flag", %{
      account: account,
      prefix: prefix
    } do
      other = AccountsFixtures.organization_fixture(preload: [:account]).account

      for owner <- [account, other] do
        Repo.insert!(%Profile{
          account_id: owner.id,
          name: "bundled",
          platform: :macos,
          xcode_version: "26.4.1",
          vcpus: Catalog.default_shape(:macos).vcpus,
          memory_gb: Catalog.default_shape(:macos).memory_gb
        })
      end

      stub(Environment, :runner_macos_bundles, fn ->
        [%{name: "bundle-26", os_version: "macos-26", xcode_versions: ["26.4.1"]}]
      end)

      stub(Environment, :runners_site_pools, fn ->
        %{
          "#{prefix}-ber1-26-6" => %{site: "ber1", platform: :macos},
          "#{prefix}-ber1-bundle-26" => %{site: "ber1", platform: :macos},
          "#{prefix}-ber1-bundle-26-candidate" => %{site: "ber1", platform: :macos}
        }
      end)

      stub(FunWithFlags, :enabled?, fn
        :runner_image_candidate_rollout, [for: %{id: id}] -> id == account.id
        _, _ -> false
      end)

      assert {:ok, %{pool_name: candidate}} = Dispatch.resolve_dispatch_target(account, ["tuist-bundled"])
      assert candidate == "#{prefix}-ber1-bundle-26-candidate"

      assert {:ok, %{pool_name: stable}} = Dispatch.resolve_dispatch_target(other, ["tuist-bundled"])
      assert stable == "#{prefix}-ber1-bundle-26"

      # A line with no candidate pool keeps its own pool, even for a flagged account.
      assert {:ok, %{pool_name: own}} = Dispatch.resolve_dispatch_target(account, ["tuist-macos"])
      assert own == "#{prefix}-ber1-26-6"
    end

    test "a runner image rollout that owns the candidate pool routes it by wave instead of the flag", %{
      account: account,
      prefix: prefix
    } do
      other = AccountsFixtures.organization_fixture(preload: [:account]).account
      candidate = "#{prefix}-ber1-bundle-26-candidate"

      for owner <- [account, other] do
        Repo.insert!(%Profile{
          account_id: owner.id,
          name: "bundled",
          platform: :macos,
          xcode_version: "26.4.1",
          vcpus: Catalog.default_shape(:macos).vcpus,
          memory_gb: Catalog.default_shape(:macos).memory_gb
        })
      end

      stub(Environment, :runner_macos_bundles, fn ->
        [%{name: "bundle-26", os_version: "macos-26", xcode_versions: ["26.4.1"]}]
      end)

      stub(Environment, :runners_site_pools, fn ->
        %{
          "#{prefix}-ber1-bundle-26" => %{site: "ber1", platform: :macos},
          candidate => %{site: "ber1", platform: :macos}
        }
      end)

      # The flag names `account` alone; the rollout puts it in wave 0 and `other` in wave 1.
      stub(FunWithFlags, :enabled?, fn
        :runner_image_candidate_rollout, [for: %{id: id}] -> id == account.id
        _, _ -> false
      end)

      rollout = Repo.insert!(%ImageRollout{release: "0.84.0", mode: :progressive})

      Repo.insert!(%ImageRolloutLine{
        runner_image_rollout_id: rollout.id,
        line: "bundle-26.stacked",
        candidate_pool: candidate,
        target_image: "ghcr.io/tuist/runner@sha256:" <> String.duplicate("a", 64)
      })

      Repo.insert!(%ImageRolloutWaveAssignment{runner_image_rollout_id: rollout.id, account_id: account.id, wave: 0})
      Repo.insert!(%ImageRolloutWaveAssignment{runner_image_rollout_id: rollout.id, account_id: other.id, wave: 1})

      pool_of = fn owner ->
        {:ok, %{pool_name: pool}} = Dispatch.resolve_dispatch_target(owner, ["tuist-bundled"])
        pool
      end

      # Lines still staging: not even the flagged account takes the candidate.
      assert pool_of.(account) == "#{prefix}-ber1-bundle-26"

      rollout =
        rollout
        |> Ecto.Changeset.change(wave_started_at: DateTime.truncate(DateTime.utc_now(), :second))
        |> Repo.update!()

      assert pool_of.(account) == candidate
      assert pool_of.(other) == "#{prefix}-ber1-bundle-26"

      rollout = rollout |> Ecto.Changeset.change(current_wave: 1) |> Repo.update!()
      assert pool_of.(other) == candidate

      # Aborted: the candidate takes nobody's jobs, not even the flagged account's.
      rollout |> Ecto.Changeset.change(status: :aborted) |> Repo.update!()
      assert pool_of.(account) == "#{prefix}-ber1-bundle-26"
      assert pool_of.(other) == "#{prefix}-ber1-bundle-26"
    end

    test "a Linux runner image rollout routes its started waves to the shape's open candidate pool", %{account: account} do
      other = AccountsFixtures.organization_fixture(preload: [:account]).account
      {:ok, _} = Profiles.create(account, %{name: "linux-rollout", platform: :linux, vcpus: 2, memory_gb: 8})
      {:ok, _} = Profiles.create(other, %{name: "linux-rollout", platform: :linux, vcpus: 2, memory_gb: 8})

      pool_of = fn owner ->
        {:ok, %{pool_name: pool}} = Dispatch.resolve_dispatch_target(owner, ["tuist-linux-rollout"])
        pool
      end

      line = pool_of.(account)
      candidate = line <> "-candidate"

      rollout =
        Repo.insert!(%ImageRollout{
          release: "0.84.0",
          mode: :progressive,
          platform: :linux,
          wave_started_at: DateTime.truncate(DateTime.utc_now(), :second)
        })

      line_row =
        Repo.insert!(%ImageRolloutLine{
          runner_image_rollout_id: rollout.id,
          line: "linux.2vcpu-8gb",
          candidate_pool: candidate,
          target_image: "ghcr.io/tuist/tuist-linux-runner@sha256:" <> String.duplicate("a", 64)
        })

      Repo.insert!(%ImageRolloutWaveAssignment{runner_image_rollout_id: rollout.id, account_id: account.id, wave: 0})
      Repo.insert!(%ImageRolloutWaveAssignment{runner_image_rollout_id: rollout.id, account_id: other.id, wave: 1})

      # Not opened yet: no candidate pool exists to route to.
      assert pool_of.(account) == line

      line_row
      |> Ecto.Changeset.change(candidate_opened_at: DateTime.truncate(DateTime.utc_now(), :second))
      |> Repo.update!()

      assert pool_of.(account) == candidate
      assert pool_of.(other) == line
    end

    test "without a racked bundle pool a profile keeps its Xcode's pool", %{account: account, prefix: prefix} do
      stub(Environment, :runner_macos_bundles, fn ->
        [%{name: "bundle-26", os_version: "macos-26", xcode_versions: ["26.6"]}]
      end)

      assert {:ok, %{pool_name: unracked}} = Dispatch.resolve_dispatch_target(account, ["tuist-macos"])
      assert unracked == "#{prefix}-ber1-26-6"
    end

    test "a Golden Gate profile runs on its own release's bundle", %{account: account, prefix: prefix} do
      Repo.insert!(%Profile{
        account_id: account.id,
        name: "golden-gate",
        platform: :macos,
        xcode_version: "27.1",
        os_version: "macos-27",
        vcpus: Catalog.default_shape(:macos).vcpus,
        memory_gb: Catalog.default_shape(:macos).memory_gb
      })

      stub(Environment, :runner_macos_bundles, fn ->
        [
          %{name: "bundle-27", os_version: "macos-26", xcode_versions: ["27.0", "27.1", "27.2"]},
          %{name: "bundle-27-macos-27", os_version: "macos-27", xcode_versions: ["27.0", "27.1", "27.2"]}
        ]
      end)

      stub(Environment, :runners_site_pools, fn ->
        %{
          "#{prefix}-ber1-bundle-27" => %{site: "ber1", platform: :macos},
          "#{prefix}-ber1-b27-macos-27" => %{site: "ber1", platform: :macos}
        }
      end)

      assert {:ok, %{pool_name: pool_name}} = Dispatch.resolve_dispatch_target(account, ["tuist-golden-gate"])
      assert pool_name == "#{prefix}-ber1-b27-macos-27"
    end
  end

  describe "match_pool/1" do
    test "returns the pool whose dispatchLabel matches one of the requested labels" do
      stub(Client, :list_runner_pools, fn _ns ->
        {:ok,
         [
           %{
             "metadata" => %{"name" => "macos-pool"},
             "spec" => %{
               "dispatchLabel" => "tuist-macos",
               "runnerLabels" => ["self-hosted", "macOS", "ARM64"]
             }
           },
           %{
             "metadata" => %{"name" => "linux-pool"},
             "spec" => %{
               "dispatchLabel" => "tuist-linux",
               "runnerLabels" => ["self-hosted", "Linux", "X64"]
             }
           }
         ]}
      end)

      assert {:ok,
              %{
                name: "linux-pool",
                dispatch_label: "tuist-linux",
                runner_labels: ["self-hosted", "Linux", "X64"]
              }} = Dispatch.match_pool(["self-hosted", "tuist-linux"])
    end

    test "returns :no_matching_pool when no dispatchLabel intersects" do
      stub(Client, :list_runner_pools, fn _ns ->
        {:ok,
         [
           %{
             "metadata" => %{"name" => "macos-pool"},
             "spec" => %{"dispatchLabel" => "tuist-macos"}
           }
         ]}
      end)

      assert {:error, :no_matching_pool} = Dispatch.match_pool(["ubuntu-latest"])
    end

    test "never routes a job to a warm macOS sandbox pool" do
      stub(Client, :list_runner_pools, fn _ns ->
        {:ok,
         [
           %{
             "metadata" => %{"name" => "macos-sandbox-warm", "labels" => %{"tuist.dev/macos-sandbox-warm" => "true"}},
             "spec" => %{"dispatchLabel" => "tuist-macos-sandbox-warm"}
           }
         ]}
      end)

      assert {:error, :no_matching_pool} = Dispatch.match_pool(["tuist-macos-sandbox-warm"])
    end

    test "returns :no_pools when no RunnerPool CRs exist" do
      stub(Client, :list_runner_pools, fn _ns -> {:ok, []} end)

      assert {:error, :no_pools} = Dispatch.match_pool(["tuist-macos"])
    end

    test "caches the K8s LIST result across calls within the TTL" do
      pool = pool_cr(name: "default", label: "tuist-linux")
      expect(Client, :list_runner_pools, 1, fn _ns -> {:ok, [pool]} end)

      assert {:error, :no_matching_pool} = Dispatch.match_pool(["tuist-macos"])
      assert {:error, :no_matching_pool} = Dispatch.match_pool(["tuist-macos"])
    end

    test "does NOT cache K8s LIST errors so a transient apiserver hiccup recovers" do
      expect(Client, :list_runner_pools, 2, fn _ns -> {:error, :unreachable} end)

      assert {:error, :no_pools} = Dispatch.match_pool(["tuist-macos"])
      assert {:error, :no_pools} = Dispatch.match_pool(["tuist-macos"])
    end
  end

  describe "pool_summary_by_name/1" do
    test "returns name + dispatch_label + runner_labels from the CR" do
      stub(Client, :get_runner_pool, fn _ns, "linux-pool" ->
        {:ok,
         %{
           "metadata" => %{"name" => "linux-pool"},
           "spec" => %{
             "dispatchLabel" => "tuist-linux-ubuntu-22-04",
             "os" => "linux",
             "podCPUMilli" => 7500,
             "podMemoryMB" => 18_000,
             "runnerLabels" => ["self-hosted", "Linux", "X64"]
           }
         }}
      end)

      assert {:ok,
              %{
                name: "linux-pool",
                dispatch_label: "tuist-linux-ubuntu-22-04",
                runner_labels: ["self-hosted", "Linux", "X64"],
                platform: :linux,
                vcpus: 8,
                memory_gb: 18
              }} = Dispatch.pool_summary_by_name("linux-pool")
    end

    test "returns [] when runnerLabels is absent" do
      stub(Client, :get_runner_pool, fn _ns, "macos-pool" ->
        {:ok,
         %{
           "metadata" => %{"name" => "macos-pool"},
           "spec" => %{"dispatchLabel" => "tuist-macos"}
         }}
      end)

      assert {:ok, %{runner_labels: []}} = Dispatch.pool_summary_by_name("macos-pool")
    end

    test "returns the catalog Xcode version the pool is labelled with, or nil without one" do
      stub(Client, :get_runner_pool, fn
        _ns, "catalog-pool" ->
          {:ok,
           %{
             "metadata" => %{"name" => "catalog-pool", "labels" => %{"tuist.dev/xcode-version" => "27.2-beta"}},
             "spec" => %{"dispatchLabel" => "shape-macos-27-2-beta"}
           }}

        _ns, "explicit-pool" ->
          {:ok, %{"metadata" => %{"name" => "explicit-pool"}, "spec" => %{"dispatchLabel" => "tuist-ber1-smoke"}}}
      end)

      assert {:ok, %{xcode_version: "27.2-beta"}} = Dispatch.pool_summary_by_name("catalog-pool")
      assert {:ok, %{xcode_version: nil}} = Dispatch.pool_summary_by_name("explicit-pool")
    end

    test "returns [] when runnerLabels is empty" do
      stub(Client, :get_runner_pool, fn _ns, "macos-pool" ->
        {:ok,
         %{
           "metadata" => %{"name" => "macos-pool"},
           "spec" => %{"dispatchLabel" => "tuist-macos", "runnerLabels" => []}
         }}
      end)

      assert {:ok, %{runner_labels: []}} = Dispatch.pool_summary_by_name("macos-pool")
    end

    test "filters non-string and empty entries from runnerLabels" do
      stub(Client, :get_runner_pool, fn _ns, "mixed-pool" ->
        {:ok,
         %{
           "metadata" => %{"name" => "mixed-pool"},
           "spec" => %{
             "dispatchLabel" => "tuist-mixed",
             "runnerLabels" => ["self-hosted", "", nil, "Linux", "X64"]
           }
         }}
      end)

      assert {:ok, %{runner_labels: ["self-hosted", "Linux", "X64"]}} =
               Dispatch.pool_summary_by_name("mixed-pool")
    end

    test "returns :no_dispatch_label when the CR has no dispatchLabel" do
      stub(Client, :get_runner_pool, fn _ns, "broken-pool" ->
        {:ok, %{"metadata" => %{"name" => "broken-pool"}, "spec" => %{}}}
      end)

      assert {:error, :no_dispatch_label} = Dispatch.pool_summary_by_name("broken-pool")
    end

    test "propagates K8s client errors" do
      stub(Client, :get_runner_pool, fn _ns, _name -> {:error, :not_found} end)

      assert {:error, :not_found} = Dispatch.pool_summary_by_name("missing-pool")
    end
  end
end
