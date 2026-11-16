defmodule Tuist.Runners.ClaimsConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import Mimic
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Runners.Claim
  alias Tuist.Runners.Claims
  alias Tuist.Runners.ConcurrencyLimit
  alias Tuist.Runners.GitLab
  alias Tuist.Runners.GitLab.Client
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Runners.WorkflowJobs

  @db_task_ready_timeout 5_000
  @claim_decision_timeout 10_000
  @linux_resources %{platform: :linux, vcpus: 1, memory_gb: 1}

  setup :verify_on_exit!

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    :ok
  end

  test "simultaneous claims never exceed an account's platform limit" do
    with_accounts(1, fn [account] ->
      macos_resources = %{platform: :macos, vcpus: 6, memory_gb: 14}

      attempts =
        Enum.map(1..8, fn index ->
          fn ->
            attempt_until_decided(
              80_000 + index,
              account.id,
              "fleet-macos",
              "pod-#{index}",
              macos_resources
            )
          end
        end)

      results = run_concurrently(attempts)

      assert Enum.count(results, &match?({:ok, _claim}, &1)) == 2

      assert Enum.count(results, fn
               {:error, {:concurrency_limit_reached, _details}} -> true
               _other -> false
             end) == 6

      claims = Repo.all(from(claim in Claim, where: claim.account_id == ^account.id and claim.platform == :macos))

      assert Enum.sum(Enum.map(claims, & &1.vcpus)) == 12
      assert Enum.sum(Enum.map(claims, & &1.memory_gb)) == 28
    end)
  end

  test "a busy platform returns immediately while other admission scopes proceed" do
    with_accounts(2, fn [first_account, second_account] ->
      lock_task = hold_platform_lock(first_account.id, :linux)

      try do
        busy_attempt =
          start_db_task(fn ->
            Claims.attempt(81_001, first_account.id, "fleet-linux", "busy-pod", @linux_resources)
          end)

        assert {:error, :account_busy} = Task.await(busy_attempt, 1_000)

        assert {:ok, _} =
                 Claims.attempt(
                   81_002,
                   first_account.id,
                   "fleet-macos",
                   "macos-pod",
                   %{platform: :macos, vcpus: 6, memory_gb: 14}
                 )

        assert {:ok, _} =
                 Claims.attempt(81_003, second_account.id, "fleet-linux", "other-account-pod", @linux_resources)
      after
        send(lock_task.pid, :release)
        Task.await(lock_task)
      end
    end)
  end

  test "a unique-index wait does not hold the account platform lock" do
    with_accounts(2, fn [account, conflicting_account] ->
      conflicting_claim = hold_uncommitted_claim(conflicting_account.id, 81_100, "shared-pod")

      blocked_attempt =
        start_db_task(fn ->
          Claims.attempt(81_101, account.id, "fleet-linux", "shared-pod", @linux_resources)
        end)

      blocked_before_release = Task.yield(blocked_attempt, 100)

      independent_result =
        Claims.attempt(81_102, account.id, "fleet-linux", "independent-pod", @linux_resources)

      send(conflicting_claim.pid, :commit)
      assert {:ok, :committed} = Task.await(conflicting_claim)

      blocked_result =
        case blocked_before_release do
          nil -> Task.await(blocked_attempt)
          {:ok, result} -> result
        end

      assert blocked_before_release == nil
      assert {:ok, _claim} = independent_result
      assert {:error, :pod_in_use} = blocked_result
    end)
  end

  # The atomic-claim primitive moved off the primary key when claims were
  # re-keyed by Pod, onto a partial unique index on `workflow_job_id`. Two
  # Pods racing for the same queued job must still collapse to one claim,
  # or the job is dispatched twice and burns a second runner.
  test "simultaneous claims for the same job collapse to one" do
    with_accounts(1, fn [account] ->
      results =
        run_concurrently([
          fn -> attempt_until_decided(83_001, account.id, "fleet-a", "race-pod-1", @linux_resources) end,
          fn -> attempt_until_decided(83_001, account.id, "fleet-a", "race-pod-2", @linux_resources) end
        ])

      assert Enum.count(results, &match?({:ok, _claim}, &1)) == 1
      assert Enum.count(results, &match?({:error, :lost_race}, &1)) == 1
    end)
  end

  test "one pod cannot acquire concurrent claims across accounts" do
    with_accounts(2, fn [first_account, second_account] ->
      results =
        run_concurrently([
          fn -> Claims.attempt(82_001, first_account.id, "fleet-a", "shared-pod", @linux_resources) end,
          fn -> Claims.attempt(82_002, second_account.id, "fleet-a", "shared-pod", @linux_resources) end
        ])

      assert Enum.count(results, &match?({:ok, _claim}, &1)) == 1
      assert Enum.count(results, &match?({:error, :pod_in_use}, &1)) == 1
    end)
  end

  # The stale claim's own webhook can be processed while another runner's
  # webhook is handing that claim the displaced job. Working from a claim
  # read before the hand-over, it detached the job it remembered and left
  # the handed-over one attached to no claim, with no path back to the
  # queue until the orphan sweep.
  test "a stale claim's own webhook sees the job handed to it while it waited" do
    with_accounts(1, fn [account] ->
      for {id, fleet} <- [{86_101, "fleet-a"}, {86_102, "fleet-a"}, {86_103, "fleet-a"}] do
        :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, id, fleet))
      end

      {:ok, _} = Claims.attempt(86_101, account.id, "fleet-a", "handover-pod-1", @linux_resources)
      {:ok, _} = Claims.attempt(86_102, account.id, "fleet-a", "handover-pod-2", @linux_resources)
      :ok = mark_running!(86_101, "handover-runner-1")
      :ok = mark_running!(86_102, "handover-runner-2")

      hand_over = hold_uncommitted(safely(fn -> Claims.record_execution("handover-runner-1", 86_102, account.id) end))

      own_webhook = start_db_task(safely(fn -> Claims.record_execution("handover-runner-2", 86_103, account.id) end))
      await_lock_wait()

      send(hand_over.pid, :commit)
      assert {:ok, {:mismatch, %{handed_to: "handover-pod-2"}}} = Task.await(hand_over)
      assert {:mismatch, %{workflow_job_id: 86_101, requeued: true}} = Task.await(own_webhook)

      assert Repo.get!(WorkflowJob, 86_101).status == "queued"
      assert Repo.get!(WorkflowJob, 86_102).pod_name == "handover-pod-1"
    end)
  end

  # A third runner can take the handed-over job while the hand-over is
  # still committing. That claim named another job when the waiting
  # webhook started, so a row lock alone never shows it to that webhook,
  # and the job's row stayed on the idle claim's handle while it ran.
  test "a job handed to an idle claim and taken by a third runner moves to that runner" do
    with_accounts(1, fn [account] ->
      for id <- [86_301, 86_302, 86_303] do
        :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, id, "fleet-a"))
      end

      {:ok, _} = Claims.attempt(86_301, account.id, "fleet-a", "third-pod-r", @linux_resources)
      {:ok, _} = Claims.attempt(86_302, account.id, "fleet-a", "third-pod-p", @linux_resources)
      {:ok, _} = Claims.attempt(86_303, account.id, "fleet-a", "third-pod-q", @linux_resources)
      :ok = mark_running!(86_301, "third-runner-r")
      :ok = mark_running!(86_302, "third-runner-p")
      :ok = mark_running!(86_303, "third-runner-q")

      hand_over = hold_uncommitted(safely(fn -> Claims.record_execution("third-runner-r", 86_302, account.id) end))
      third_runner = start_db_task(safely(fn -> Claims.record_execution("third-runner-q", 86_301, account.id) end))
      await_lock_wait()

      send(hand_over.pid, :commit)
      assert {:ok, {:mismatch, %{workflow_job_id: 86_301, handed_to: "third-pod-p"}}} = Task.await(hand_over)
      assert {:mismatch, %{workflow_job_id: 86_303, handed_to: "third-pod-p"}} = Task.await(third_runner)

      assert Repo.get!(WorkflowJob, 86_301).pod_name == "third-pod-q"
      assert Repo.get!(WorkflowJob, 86_302).pod_name == "third-pod-r"
      assert Repo.get!(WorkflowJob, 86_303).pod_name == "third-pod-p"
      assert Repo.one!(from(c in Claim, where: c.pod_name == "third-pod-p")).workflow_job_id == 86_303
    end)
  end

  # GitHub routinely gives each of two runners the job the other was
  # minted for, and both `in_progress` webhooks land together. Each
  # transaction locks its own claim and then the other's, so unordered
  # locking deadlocks.
  test "simultaneous mutual displacements settle without deadlocking" do
    with_accounts(1, fn [account] ->
      pairs =
        Enum.map(1..10, fn index ->
          a = 86_200 + index * 2
          b = a + 1
          :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, a, "fleet-a"))
          :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, b, "fleet-a"))
          {:ok, _} = Claims.attempt(a, account.id, "fleet-a", "mutual-pod-#{index}-a", @linux_resources)
          {:ok, _} = Claims.attempt(b, account.id, "fleet-a", "mutual-pod-#{index}-b", @linux_resources)
          :ok = mark_running!(a, "mutual-runner-#{index}-a")
          :ok = mark_running!(b, "mutual-runner-#{index}-b")
          {index, a, b}
        end)

      results =
        pairs
        |> Enum.flat_map(fn {index, a, b} ->
          [
            safely(fn -> Claims.record_execution("mutual-runner-#{index}-a", b, account.id) end),
            safely(fn -> Claims.record_execution("mutual-runner-#{index}-b", a, account.id) end)
          ]
        end)
        |> run_concurrently()

      assert Enum.all?(results, &(match?({:mismatch, _}, &1) or &1 == :matched))

      for {index, a, b} <- pairs do
        assert Repo.get!(WorkflowJob, a).pod_name == "mutual-pod-#{index}-b"
        assert Repo.get!(WorkflowJob, b).pod_name == "mutual-pod-#{index}-a"
        assert Repo.get!(WorkflowJob, a).status == "running"
        assert Repo.get!(WorkflowJob, b).status == "running"
      end
    end)
  end

  for state <- ["running", "failed"] do
    @tag poll_state: state
    test "slow GitLab #{state} updates leave the shared database pool available", %{test: name, poll_state: state} do
      opts = Keyword.merge(Repo.config(), name: name, pool: DBConnection.ConnectionPool, pool_size: 3)
      start_supervised!({Repo, opts})
      stub(Environment, :runners_available?, fn -> false end)
      parent = self()

      with_accounts(1, fn [account] ->
        connections =
          Enum.map(1..3, fn index ->
            connection =
              Repo.insert!(%GitLab.Connection{
                account_id: account.id,
                url: "https://gitlab-#{index}.example.com",
                runner_token: "glrt-test",
                enabled: state == "running"
              })

            job_id = System.unique_integer([:positive])

            job =
              Repo.insert!(%GitLab.Job{
                account_id: account.id,
                connection_id: connection.id,
                url: connection.url,
                job_id: job_id,
                project_path: "acme/cli",
                pipeline_id: 42,
                payload: JSON.encode!(%{"id" => job_id, "token" => "test-token"})
              })

            :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, job.workflow_job_id, "fleet-a"))
            connection
          end)

        expect(Client, :update_job, 3, fn _, _, ^state, _ ->
          send(parent, {:coordinator_wait, self()})
          receive do: (:reply -> {:ok, %{}})
        end)

        polls =
          Enum.map(connections, fn connection ->
            Task.async(fn ->
              Repo.put_dynamic_repo(name)
              GitLab.poll(connection)
            end)
          end)

        try do
          for _ <- polls, do: assert_receive({:coordinator_wait, _pid}, @db_task_ready_timeout)

          probe =
            Task.async(fn ->
              Repo.put_dynamic_repo(name)
              Repo.query("SELECT 1")
            end)

          assert {:ok, %{rows: [[1]]}} = Task.await(probe)
        after
          Enum.each(polls, &send(&1.pid, :reply))
          Task.await_many(polls)
        end
      end)
    end
  end

  test "GitLab commits failure before HTTP so concurrent dispatch is rejected without blocking" do
    with_accounts(1, fn [account] ->
      for existing_claim? <- [true, false] do
        job_id = System.unique_integer([:positive])

        connection =
          Repo.insert!(%GitLab.Connection{account_id: account.id, runner_token: "glrt-test", enabled: false})

        job =
          Repo.insert!(%GitLab.Job{
            account_id: account.id,
            connection_id: connection.id,
            url: "https://gitlab.com",
            job_id: job_id,
            project_path: "acme/cli",
            pipeline_id: 42,
            payload: JSON.encode!(%{"id" => job_id, "token" => "test-token", "tuist_dispatched" => true})
          })

        attrs = lifecycle_attrs(account, job.workflow_job_id, "fleet-a")
        :ok = WorkflowJobs.upsert_queued(Map.put(attrs, :provider, "gitlab"))

        claim =
          if existing_claim? do
            {:ok, claim} = Claims.attempt(job.workflow_job_id, account.id, "fleet-a", "settling-pod", @linux_resources)
            claim
          end

        parent = self()

        expect(Client, :update_job, fn _, _, "failed", "runner_system_failure" ->
          send(parent, {:settling, self()})
          receive do: (:reply -> {:ok, %{}})
        end)

        poll = start_db_task(safely(fn -> GitLab.poll(connection) end))
        assert_receive {:settling, poll_pid}, @db_task_ready_timeout

        try do
          assert Repo.get!(WorkflowJob, job.workflow_job_id).status == "completed"
          assert JSON.decode!(GitLab.get_job(job.workflow_job_id).payload)["tuist_settlement_pending"]

          dispatch =
            start_db_task(
              safely(fn ->
                if claim do
                  Claims.mark_running(job.workflow_job_id, "settling-runner", claim.claimed_at)
                else
                  Claims.attempt(job.workflow_job_id, account.id, "fleet-a", "settling-pod", @linux_resources)
                end
              end)
            )

          if claim do
            assert {:error, :stale_claim} = Task.await(dispatch)
          else
            assert {:ok, late_claim} = Task.await(dispatch)
            assert {:error, :completed} = Jobs.record_claimed(attrs, "settling-pod", late_claim.claimed_at)
            assert :ok = Claims.release(job.workflow_job_id, late_claim.claimed_at)
          end
        after
          send(poll_pid, :reply)
          assert {:ok, 0} = Task.await(poll)
        end

        assert Repo.get!(WorkflowJob, job.workflow_job_id).status == "completed"
        assert is_nil(Repo.get(Claim, "settling-pod"))
        assert is_nil(GitLab.get_job(job.workflow_job_id).payload)
      end
    end)
  end

  # A raise inside a linked task kills the test before `with_accounts/2`
  # cleans up, leaving committed rows behind for every later test.
  defp safely(function) do
    fn ->
      try do
        function.()
      rescue
        error -> {:raised, error}
      end
    end
  end

  defp await_lock_wait(deadline \\ System.monotonic_time(:millisecond) + @db_task_ready_timeout) do
    %{rows: [[waiting]]} =
      Repo.query!("SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND wait_event_type = 'Lock'")

    cond do
      waiting > 0 ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        flunk("no database session started waiting on a lock")

      true ->
        Process.sleep(10)
        await_lock_wait(deadline)
    end
  end

  defp hold_uncommitted(function) do
    parent = self()

    task =
      Task.async(fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)

        try do
          Repo.transaction(fn ->
            result = function.()
            send(parent, {:uncommitted_held, self()})

            receive do
              :commit -> result
            end
          end)
        after
          Sandbox.checkin(Repo)
        end
      end)

    pid = task.pid
    assert_receive {:uncommitted_held, ^pid}, @db_task_ready_timeout
    task
  end

  defp lifecycle_attrs(account, workflow_job_id, fleet_name) do
    %{
      workflow_job_id: workflow_job_id,
      account_id: account.id,
      fleet_name: fleet_name,
      platform: "linux",
      vcpus: 1,
      memory_gb: 1,
      repository: "acme/cli"
    }
  end

  defp mark_running!(workflow_job_id, runner_name) do
    claim = Repo.one!(from(c in Claim, where: c.workflow_job_id == ^workflow_job_id))
    Claims.mark_running(workflow_job_id, runner_name, claim.claimed_at)
  end

  defp run_concurrently(functions) do
    tasks = Enum.map(functions, &prepare_db_task/1)

    tasks
    |> MapSet.new(& &1.pid)
    |> await_db_tasks(System.monotonic_time(:millisecond) + @db_task_ready_timeout)

    Enum.each(tasks, &send(&1.pid, :go))
    Task.await_many(tasks, @claim_decision_timeout + 5_000)
  end

  defp await_db_tasks(pending_pids, deadline) do
    if MapSet.size(pending_pids) == 0 do
      :ok
    else
      timeout = max(deadline - System.monotonic_time(:millisecond), 0)

      receive do
        {:db_task_ready, pid} ->
          await_db_tasks(MapSet.delete(pending_pids, pid), deadline)
      after
        timeout ->
          flunk("database tasks did not become ready: #{inspect(pending_pids)}")
      end
    end
  end

  defp start_db_task(function) do
    task = prepare_db_task(function)
    pid = task.pid
    assert_receive {:db_task_ready, ^pid}, @db_task_ready_timeout
    send(pid, :go)
    task
  end

  defp prepare_db_task(function) do
    parent = self()

    Task.async(fn ->
      send(parent, {:db_task_ready, self()})

      receive do
        :go ->
          :ok = Sandbox.checkout(Repo, sandbox: false)

          try do
            function.()
          after
            Sandbox.checkin(Repo)
          end
      end
    end)
  end

  defp hold_platform_lock(account_id, platform) do
    parent = self()

    task =
      Task.async(fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)

        try do
          Repo.transaction(fn ->
            Repo.one!(
              from(limit in ConcurrencyLimit,
                where: limit.account_id == ^account_id and limit.platform == ^platform,
                lock: "FOR UPDATE"
              )
            )

            send(parent, {:platform_lock_held, self()})

            receive do
              :release -> :ok
            end
          end)
        after
          Sandbox.checkin(Repo)
        end
      end)

    pid = task.pid
    assert_receive {:platform_lock_held, ^pid}, @db_task_ready_timeout
    task
  end

  defp hold_uncommitted_claim(account_id, workflow_job_id, pod_name) do
    parent = self()

    task =
      Task.async(fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)

        try do
          Repo.transaction(fn ->
            {1, _rows} =
              Repo.insert_all(Claim, [
                %{
                  workflow_job_id: workflow_job_id,
                  account_id: account_id,
                  fleet_name: "conflicting-fleet",
                  pod_name: pod_name,
                  claimed_at: DateTime.utc_now(),
                  platform: :linux,
                  vcpus: 1,
                  memory_gb: 1,
                  lifecycle_state: "claimed",
                  runner_name: ""
                }
              ])

            send(parent, {:uncommitted_claim_inserted, self()})

            receive do
              :commit -> :committed
            end
          end)
        after
          Sandbox.checkin(Repo)
        end
      end)

    pid = task.pid
    assert_receive {:uncommitted_claim_inserted, ^pid}, @db_task_ready_timeout
    task
  end

  # Bounded by time, not attempts: on a loaded CI runner each lock holder can
  # keep the limit row for hundreds of milliseconds, so a fixed retry count
  # ran out and surfaced `:account_busy` instead of the admission decision.
  defp attempt_until_decided(
         workflow_job_id,
         account_id,
         fleet_name,
         pod_name,
         resources,
         deadline \\ System.monotonic_time(:millisecond) + @claim_decision_timeout
       ) do
    case Claims.attempt(workflow_job_id, account_id, fleet_name, pod_name, resources) do
      {:error, :account_busy} ->
        if System.monotonic_time(:millisecond) < deadline do
          Process.sleep(2)
          attempt_until_decided(workflow_job_id, account_id, fleet_name, pod_name, resources, deadline)
        else
          {:error, :account_busy}
        end

      result ->
        result
    end
  end

  defp with_accounts(count, function) do
    users = Enum.map(1..count, fn _index -> user_fixture(preload: [:account]) end)
    Enum.each(users, &Tuist.Runners.Concurrency.raise_to_plan_defaults(&1.account, :pro))
    Enum.each(users, &pin_small_paid_limits(&1.account.id))

    try do
      function.(Enum.map(users, & &1.account))
    after
      Enum.each(users, fn user ->
        Repo.delete!(user.account)
        Repo.delete!(user)
      end)
    end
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
