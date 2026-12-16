defmodule Tuist.Runners.WorkflowJobsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Repo
  alias Tuist.Runners.Claim
  alias Tuist.Runners.JobCompletion
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.Telemetry
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Runners.WorkflowJobs
  alias Tuist.Runners.WorkflowJobTransitionEvent

  defp attrs(account, workflow_job_id, opts \\ []) do
    %{
      workflow_job_id: workflow_job_id,
      account_id: account.id,
      fleet_name: Keyword.get(opts, :fleet, "fleet-a"),
      platform: "linux",
      vcpus: 4,
      memory_gb: 16,
      repository: Keyword.get(opts, :repository, "acme/cli"),
      workflow_run_id: workflow_job_id * 10,
      workflow_name: "CI",
      run_attempt: 1,
      job_name: "build",
      head_branch: "main",
      head_sha: "deadbeef",
      requested_dispatch_label: "tuist-linux",
      enqueued_at: Keyword.get(opts, :enqueued_at),
      runner_image: Keyword.get(opts, :runner_image)
    }
  end

  defp get_row!(workflow_job_id), do: Repo.get!(WorkflowJob, workflow_job_id)

  defp record_completion!(account, workflow_job_id) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    Repo.insert_all(JobCompletion, [
      %{
        workflow_job_id: workflow_job_id,
        account_id: account.id,
        conclusion: "cancelled",
        completed_at: now,
        inserted_at: now,
        updated_at: now
      }
    ])
  end

  describe "upsert_queued/1" do
    test "inserts a queued row carrying the candidate metadata" do
      account = account_fixture()

      assert :ok = WorkflowJobs.upsert_queued(attrs(account, 910_001))

      row = get_row!(910_001)
      assert row.status == "queued"
      assert row.account_id == account.id
      assert row.fleet_name == "fleet-a"
      assert row.repository == "acme/cli"
      assert row.platform == "linux"
      assert row.vcpus == 4
      assert row.requested_dispatch_label == "tuist-linux"
      assert %DateTime{} = row.enqueued_at
    end

    test "a redelivery leaves an existing row alone, whatever its status" do
      account = account_fixture()

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_002))
      claimed_at = DateTime.utc_now()
      :ok = WorkflowJobs.transition_claimed(910_002, "pod-1", claimed_at)

      assert :ok = WorkflowJobs.upsert_queued(attrs(account, 910_002))
      assert get_row!(910_002).status == "claimed"
    end

    test "does not resurrect a job whose completion is recorded" do
      account = account_fixture()
      record_completion!(account, 910_003)

      assert :ok = WorkflowJobs.upsert_queued(attrs(account, 910_003))
      assert Repo.get(WorkflowJob, 910_003) == nil
    end
  end

  describe "transition_claimed/3" do
    test "CAS queued → claimed stamps pod_name and claimed_at" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_010))
      claimed_at = DateTime.utc_now()

      assert :ok = WorkflowJobs.transition_claimed(910_010, "pod-1", claimed_at)

      row = get_row!(910_010)
      assert row.status == "claimed"
      assert row.pod_name == "pod-1"
      assert DateTime.compare(row.claimed_at, claimed_at) == :eq
    end

    test "is a :noop when the row is not queued" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_011))
      :ok = WorkflowJobs.record_completed(attrs(account, 910_011), "success", DateTime.utc_now())

      claimed_at = DateTime.utc_now()
      assert :noop = WorkflowJobs.transition_claimed(910_011, "pod-1", claimed_at)
      assert get_row!(910_011).status == "completed"
    end

    test "is a :noop when the row is missing" do
      claimed_at = DateTime.utc_now()
      assert :noop = WorkflowJobs.transition_claimed(910_012, "pod-1", claimed_at)
    end
  end

  describe "transition_running/3" do
    test "CAS claimed → running stamps runner_name and started_at" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_020))
      claimed_at = DateTime.utc_now()
      :ok = WorkflowJobs.transition_claimed(910_020, "pod-1", claimed_at)

      assert :ok = WorkflowJobs.transition_running(910_020, "runner-x", claimed_at)

      row = get_row!(910_020)
      assert row.status == "running"
      assert row.runner_name == "runner-x"
      assert %DateTime{} = row.started_at
    end

    test "is a :noop from queued — the claim transition cannot be skipped" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_021))

      assert :noop = WorkflowJobs.transition_running(910_021, "runner-x", DateTime.utc_now())
      assert get_row!(910_021).status == "queued"
    end
  end

  describe "transition_executing/3" do
    test "CAS queued → running stamps the executing Pod's identity" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_025))

      assert :ok = WorkflowJobs.transition_executing(910_025, "runner-x", "pod-1")

      row = get_row!(910_025)
      assert row.status == "running"
      assert row.runner_name == "runner-x"
      assert row.pod_name == "pod-1"
      assert row.executed_workflow_job_id == 910_025
      assert %DateTime{} = row.started_at
      assert %DateTime{} = row.claimed_at
    end

    # A row another Pod holds belongs to that Pod's claim generation;
    # stamping this runner over it would misattribute the next execution.
    test "leaves a row another Pod already claimed alone" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_026))
      claimed_at = DateTime.utc_now()
      :ok = WorkflowJobs.transition_claimed(910_026, "pod-other", claimed_at)

      assert :noop = WorkflowJobs.transition_executing(910_026, "runner-x", "pod-1")

      row = get_row!(910_026)
      assert row.status == "claimed"
      assert row.pod_name == "pod-other"
    end

    test "cannot resurrect a terminal row" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_027))
      :ok = WorkflowJobs.record_completed(attrs(account, 910_027), "success", DateTime.utc_now())

      assert :noop = WorkflowJobs.transition_executing(910_027, "runner-x", "pod-1")
      assert get_row!(910_027).status == "completed"
    end

    # The handle it stamps is its own, not the minting claim's, so the
    # stale claim a ClickHouse-lagged dispatch can still hand this job
    # cannot re-queue it mid-flight.
    test "the stamped handle does not match the minting claim's" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_028))
      now = DateTime.utc_now()
      stub(DateTime, :utc_now, fn -> now end)
      # Distinct generations must not depend on consecutive clock reads advancing.
      minting_claimed_at = DateTime.add(now, -1, :microsecond)

      assert :ok = WorkflowJobs.transition_executing(910_028, "runner-x", "pod-1")

      row = get_row!(910_028)
      assert DateTime.compare(row.claimed_at, now) == :eq
      assert :noop = WorkflowJobs.requeue_by_handle(910_028, minting_claimed_at)
      assert get_row!(910_028).status == "running"

      assert :ok = WorkflowJobs.requeue_by_handle(910_028, row.claimed_at)
      assert get_row!(910_028).status == "queued"
    end
  end

  describe "take_over_executing/4" do
    test "moves a row off the stale claim's handle onto the executing Pod" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_040))
      stale_claimed_at = DateTime.utc_now()
      :ok = WorkflowJobs.transition_claimed(910_040, "pod-stale", stale_claimed_at)
      :ok = WorkflowJobs.transition_running(910_040, "runner-stale", stale_claimed_at)

      assert :ok = WorkflowJobs.take_over_executing(910_040, "runner-x", "pod-1", stale_claimed_at)

      row = get_row!(910_040)
      assert row.status == "running"
      assert row.pod_name == "pod-1"
      assert row.runner_name == "runner-x"
      assert row.executed_workflow_job_id == 910_040
      assert :noop = WorkflowJobs.requeue_by_handle(910_040, stale_claimed_at)
    end

    test "leaves a row held under a different handle alone" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_041))
      :ok = WorkflowJobs.transition_claimed(910_041, "pod-other", DateTime.utc_now())

      assert :noop = WorkflowJobs.take_over_executing(910_041, "runner-x", "pod-1", DateTime.add(DateTime.utc_now(), -60))
      assert get_row!(910_041).pod_name == "pod-other"
    end

    test "cannot resurrect a terminal row" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_042))
      claimed_at = DateTime.utc_now()
      :ok = WorkflowJobs.transition_claimed(910_042, "pod-stale", claimed_at)
      :ok = WorkflowJobs.record_completed(attrs(account, 910_042), "success", DateTime.utc_now())

      assert :noop = WorkflowJobs.take_over_executing(910_042, "runner-x", "pod-1", claimed_at)
      assert get_row!(910_042).status == "completed"
    end
  end

  describe "hand_over/3" do
    test "rebinds the row to the claim it was handed to" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_043))
      minting_claimed_at = DateTime.utc_now()
      :ok = WorkflowJobs.transition_claimed(910_043, "pod-1", minting_claimed_at)
      :ok = WorkflowJobs.transition_running(910_043, "runner-1", minting_claimed_at)
      idle = %Claim{pod_name: "pod-2", runner_name: "runner-2", claimed_at: DateTime.add(minting_claimed_at, 5)}

      handed_at = DateTime.utc_now()
      assert :ok = WorkflowJobs.hand_over(910_043, minting_claimed_at, idle)

      row = get_row!(910_043)
      assert row.status == "running"
      assert row.pod_name == "pod-2"
      assert row.runner_name == "runner-2"
      assert DateTime.compare(row.claimed_at, idle.claimed_at) == :eq
      assert DateTime.compare(row.started_at, handed_at) != :lt
      assert :noop = WorkflowJobs.requeue_by_handle(910_043, minting_claimed_at)
    end

    test "leaves a row that moved on alone" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_044))
      idle = %Claim{pod_name: "pod-2", runner_name: "runner-2", claimed_at: DateTime.utc_now()}

      assert :noop = WorkflowJobs.hand_over(910_044, DateTime.utc_now(), idle)
      assert get_row!(910_044).status == "queued"
    end
  end

  describe "start_executing_queued/1" do
    # The claim carries the whole proof, so the strand is built the way
    # the webhook path leaves it: the claim records the execution, and
    # the row it names never moved out of `queued`.
    defp strand_executing!(account, workflow_job_id, pod_name, runner_name) do
      Repo.insert_all(Claim, [
        %{
          workflow_job_id: nil,
          account_id: account.id,
          fleet_name: "fleet-a",
          pod_name: pod_name,
          claimed_at: DateTime.utc_now(),
          platform: :linux,
          vcpus: 4,
          memory_gb: 16,
          lifecycle_state: "running",
          runner_name: runner_name,
          executed_workflow_job_id: workflow_job_id
        }
      ])
    end

    test "starts the rows a live claim proves are executing" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_060))
      strand_executing!(account, 910_060, "pod-1", "runner-stuck")

      assert [started] = WorkflowJobs.start_executing_queued(10)
      assert started.workflow_job_id == 910_060

      row = get_row!(910_060)
      assert row.status == "running"
      assert row.runner_name == "runner-stuck"
      assert row.pod_name == "pod-1"
      assert %DateTime{} = row.started_at
      assert %DateTime{} = row.claimed_at
    end

    # The row's own `runner_name` is stamped by a separate write that
    # never ran when the `queued` webhook arrived after the execution
    # did. Requiring the two to agree would exclude exactly this row.
    test "starts a row that never learned the runner's name" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_061))
      strand_executing!(account, 910_061, "pod-1", "runner-late")

      assert [_started] = WorkflowJobs.start_executing_queued(10)

      row = get_row!(910_061)
      assert row.status == "running"
      assert row.runner_name == "runner-late"
    end

    test "leaves a row another Pod has since claimed alone" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_062))
      strand_executing!(account, 910_062, "pod-1", "runner-raced")
      :ok = WorkflowJobs.transition_claimed(910_062, "pod-other", DateTime.utc_now())

      assert WorkflowJobs.start_executing_queued(10) == []
      assert get_row!(910_062).status == "claimed"
    end

    test "cannot resurrect a row a completion already settled" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_063))
      strand_executing!(account, 910_063, "pod-1", "runner-done")
      :ok = WorkflowJobs.record_completed(attrs(account, 910_063), "success", DateTime.utc_now())

      assert WorkflowJobs.start_executing_queued(10) == []
      assert get_row!(910_063).status == "completed"
    end

    test "does not cross accounts" do
      account = account_fixture()
      other_account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_064))
      strand_executing!(other_account, 910_064, "pod-1", "runner-foreign")

      assert WorkflowJobs.start_executing_queued(10) == []
      assert get_row!(910_064).status == "queued"
    end

    test "honours the per-tick limit, oldest arrival first" do
      account = account_fixture()
      now = DateTime.utc_now()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_065, enqueued_at: DateTime.add(now, -60, :second)))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_066, enqueued_at: DateTime.add(now, -600, :second)))
      strand_executing!(account, 910_065, "pod-1", "runner-newer")
      strand_executing!(account, 910_066, "pod-2", "runner-older")

      assert [started] = WorkflowJobs.start_executing_queued(1)
      assert started.workflow_job_id == 910_066
      assert get_row!(910_065).status == "queued"
    end

    # One statement for the batch, one outbox insert alongside it — the
    # ClickHouse replay has to see every row this moved.
    test "emits one transition event per started row" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_067))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_068))
      strand_executing!(account, 910_067, "pod-1", "runner-a")
      strand_executing!(account, 910_068, "pod-2", "runner-b")

      Repo.delete_all(WorkflowJobTransitionEvent)

      assert length(WorkflowJobs.start_executing_queued(10)) == 2

      events = Repo.all(WorkflowJobTransitionEvent)
      assert length(events) == 2
      assert Enum.all?(events, &(&1.payload["status"] == "running"))
      assert Enum.sort(Enum.map(events, & &1.workflow_job_id)) == [910_067, 910_068]
    end

    test "returns an empty list when nothing is stranded" do
      assert WorkflowJobs.start_executing_queued(10) == []
    end
  end

  describe "requeue/1" do
    test "moves a claimed row back to queued and clears the claim binding" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_030))
      claimed_at = DateTime.utc_now()
      :ok = WorkflowJobs.transition_claimed(910_030, "pod-1", claimed_at)

      assert :ok = WorkflowJobs.requeue(910_030)

      row = get_row!(910_030)
      assert row.status == "queued"
      assert row.pod_name == nil
      assert row.runner_name == nil
      assert row.claimed_at == nil
      assert row.started_at == nil
    end

    test "moves a running row back to queued" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_031))
      claimed_at = DateTime.utc_now()
      :ok = WorkflowJobs.transition_claimed(910_031, "pod-1", claimed_at)
      :ok = WorkflowJobs.transition_running(910_031, "runner-x", claimed_at)

      assert :ok = WorkflowJobs.requeue(910_031)
      assert get_row!(910_031).status == "queued"
    end

    test "leaves terminal rows alone" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_032))
      :ok = WorkflowJobs.record_completed(attrs(account, 910_032), "success", DateTime.utc_now())

      assert :noop = WorkflowJobs.requeue(910_032)
      assert get_row!(910_032).status == "completed"
    end
  end

  describe "requeue_by_handle/2" do
    test "re-queues a running row that still carries the handle" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_035))
      claimed_at = DateTime.utc_now()
      :ok = WorkflowJobs.transition_claimed(910_035, "pod-1", claimed_at)
      :ok = WorkflowJobs.transition_running(910_035, "runner-x", claimed_at)

      handler_id = "workflow-jobs-requeued-#{System.unique_integer([:positive])}"
      test_pid = self()

      :ok =
        :telemetry.attach(
          handler_id,
          Telemetry.event_name_job_requeued(),
          fn _name, _measurements, metadata, _config -> send(test_pid, {:requeued, metadata}) end,
          nil
        )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      assert :ok = WorkflowJobs.requeue_by_handle(910_035, claimed_at, "stale_claim")
      assert_received {:requeued, %{reason: "stale_claim"}}

      row = get_row!(910_035)
      assert row.status == "queued"
      assert row.pod_name == nil
      assert row.claimed_at == nil
    end

    test "leaves a row re-claimed under a newer handle alone" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_036))
      stale_handle = DateTime.utc_now()
      :ok = WorkflowJobs.transition_claimed(910_036, "pod-1", stale_handle)
      :ok = WorkflowJobs.requeue(910_036)
      newer_handle = DateTime.add(stale_handle, 5, :second)
      :ok = WorkflowJobs.transition_claimed(910_036, "pod-2", newer_handle)

      assert :noop = WorkflowJobs.requeue_by_handle(910_036, stale_handle)

      row = get_row!(910_036)
      assert row.status == "claimed"
      assert row.pod_name == "pod-2"
    end

    test "leaves a terminal row alone even with a matching handle" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_037))
      claimed_at = DateTime.utc_now()
      :ok = WorkflowJobs.transition_claimed(910_037, "pod-1", claimed_at)
      :ok = WorkflowJobs.record_completed(attrs(account, 910_037), "success", DateTime.utc_now())

      assert :noop = WorkflowJobs.requeue_by_handle(910_037, claimed_at)
      assert get_row!(910_037).status == "completed"
    end
  end

  describe "record_completed/3" do
    test "transitions an existing row from any non-terminal status" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_040))
      claimed_at = DateTime.utc_now()
      :ok = WorkflowJobs.transition_claimed(910_040, "pod-1", claimed_at)
      completed_at = DateTime.utc_now()

      assert :ok = WorkflowJobs.record_completed(attrs(account, 910_040), "failure", completed_at)

      row = get_row!(910_040)
      assert row.status == "completed"
      assert row.conclusion == "failure"
      assert DateTime.compare(row.completed_at, completed_at) == :eq
      # The CAS update preserves the claim-path columns the insert
      # branch would not know about.
      assert row.pod_name == "pod-1"
    end

    test "inserts a terminal row when completed arrives before queued" do
      account = account_fixture()

      assert :ok = WorkflowJobs.record_completed(attrs(account, 910_041), "success", DateTime.utc_now())

      row = get_row!(910_041)
      assert row.status == "completed"
      assert row.conclusion == "success"
    end

    test "stores workflow, job, and branch names longer than 255 characters" do
      # GitHub sends the run name as `workflow_name`; one built from a pull
      # request title and commit message can run to hundreds of characters.
      account = account_fixture()
      workflow_name = "Merge queue: " <> String.duplicate("Describe the change in detail. ", 15)
      job_name = String.duplicate("Test Shard ", 30)
      head_branch = "gh-readonly-queue/main/" <> String.duplicate("a", 300)

      attrs =
        account
        |> attrs(910_099)
        |> Map.merge(%{workflow_name: workflow_name, job_name: job_name, head_branch: head_branch})

      assert :ok = WorkflowJobs.record_completed(attrs, "skipped", DateTime.utc_now())

      row = get_row!(910_099)
      assert row.workflow_name == workflow_name
      assert row.job_name == job_name
      assert row.head_branch == head_branch
    end

    test "maps a cancelled conclusion to the cancelled status" do
      account = account_fixture()

      assert :ok = WorkflowJobs.record_completed(attrs(account, 910_042), "cancelled", DateTime.utc_now())

      assert get_row!(910_042).status == "cancelled"
    end

    test "a redelivery cannot rewrite an already-terminal row" do
      account = account_fixture()
      :ok = WorkflowJobs.record_completed(attrs(account, 910_043), "cancelled", DateTime.utc_now())

      assert :ok = WorkflowJobs.record_completed(attrs(account, 910_043), "success", DateTime.utc_now())

      row = get_row!(910_043)
      assert row.status == "cancelled"
      assert row.conclusion == "cancelled"
    end
  end

  describe "record_execution/3" do
    test "stamps the binding on both the executed job's row and the claim's row" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_050))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_051))
      claimed_at = DateTime.utc_now()
      :ok = WorkflowJobs.transition_claimed(910_050, "pod-1", claimed_at)
      :ok = WorkflowJobs.transition_running(910_050, "runner-x", claimed_at)

      # GitHub ran 910_051 on the runner minted for 910_050.
      assert :ok = WorkflowJobs.record_execution("runner-x", 910_051, account.id)

      claim_row = get_row!(910_050)
      executed_row = get_row!(910_051)
      assert claim_row.executed_workflow_job_id == 910_051
      assert executed_row.runner_name == "runner-x"
      assert executed_row.executed_workflow_job_id == 910_051
    end

    test "stamps the claim time of the runner's session on the executed job and replicates it once" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_053))
      runner_claimed_at = ~U[2026-10-28 15:37:38.431474Z]

      Repo.insert!(%RunnerSession{
        account_id: account.id,
        workflow_job_id: 910_054,
        fleet_name: "fleet-a",
        pod_name: "pod-1",
        runner_name: "runner-x",
        started_at: runner_claimed_at
      })

      Repo.delete_all(WorkflowJobTransitionEvent)

      assert :ok = WorkflowJobs.record_execution("runner-x", 910_053, account.id)
      assert :ok = WorkflowJobs.record_execution("runner-x", 910_053, account.id)

      assert get_row!(910_053).executor_claimed_at == runner_claimed_at
      assert [%WorkflowJobTransitionEvent{payload: payload}] = Repo.all(WorkflowJobTransitionEvent)
      assert WorkflowJobs.decode_transition_payload(payload).executor_claimed_at == runner_claimed_at
    end

    test "observes the queue time to the runner's claim once, apart from limit holds" do
      handler_id = "workflow-jobs-executed-#{System.unique_integer([:positive])}"
      test_pid = self()

      :ok =
        :telemetry.attach(
          handler_id,
          Telemetry.event_name_job_executed(),
          fn _name, measurements, metadata, _config -> send(test_pid, {:executed, measurements, metadata}) end,
          nil
        )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      account = account_fixture()
      enqueued_at = DateTime.utc_now()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_056, enqueued_at: enqueued_at))

      Repo.insert!(%RunnerSession{
        account_id: account.id,
        workflow_job_id: 910_057,
        fleet_name: "fleet-a",
        pod_name: "pod-1",
        runner_name: "runner-x",
        platform: :linux,
        vcpus: 4,
        memory_gb: 16,
        started_at: DateTime.add(enqueued_at, 12, :second)
      })

      assert :ok = WorkflowJobs.record_execution("runner-x", 910_056, account.id)
      assert :ok = WorkflowJobs.record_execution("runner-x", 910_056, account.id)

      assert_received {:executed, %{queue_time_ms: 12_000}, %{fleet: "fleet-a", platform: "linux", limit_held: "false"}}
      refute_received {:executed, _, _}

      # The account's sessions fill its 64 GB Linux memory limit when the
      # next job is enqueued.
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_058, enqueued_at: DateTime.add(enqueued_at, 30, :second)))

      Repo.insert!(%RunnerSession{
        account_id: account.id,
        workflow_job_id: 910_059,
        fleet_name: "fleet-a",
        pod_name: "pod-2",
        runner_name: "runner-z",
        platform: :linux,
        vcpus: 16,
        memory_gb: 48,
        started_at: DateTime.add(enqueued_at, 20, :second)
      })

      Repo.insert!(%RunnerSession{
        account_id: account.id,
        workflow_job_id: 910_058,
        fleet_name: "fleet-a",
        pod_name: "pod-3",
        runner_name: "runner-y",
        platform: :linux,
        vcpus: 4,
        memory_gb: 16,
        started_at: DateTime.add(enqueued_at, 45, :second)
      })

      assert :ok = WorkflowJobs.record_execution("runner-y", 910_058, account.id)

      assert_received {:executed, %{queue_time_ms: 15_000}, %{limit_held: "true"}}
    end

    test "leaves the claim time unset for a runner with no session" do
      account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_055))

      assert :ok = WorkflowJobs.record_execution("runner-x", 910_055, account.id)

      assert get_row!(910_055).executor_claimed_at == nil
    end

    test "is scoped to the webhook's account" do
      account = account_fixture()
      other_account = account_fixture()
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_052))

      assert :ok = WorkflowJobs.record_execution("runner-x", 910_052, other_account.id)

      assert get_row!(910_052).runner_name == nil
    end
  end

  describe "recent_volume_candidates/3" do
    test "bounds recent served identities, preserves recency and excludes unserved demand" do
      account = account_fixture()
      now = DateTime.utc_now()
      since = DateTime.add(now, -24, :hour)

      for {name, status, conclusion, fleet, enqueued_at} <- [
            {"old", "completed", "success", "fleet-a", DateTime.add(since, -1, :second)},
            {"boundary", "completed", "success", "fleet-a", since},
            {"queued", "queued", nil, "fleet-a", now},
            {"cancelled", "cancelled", "cancelled", "fleet-a", now},
            {"skipped", "completed", "skipped", "fleet-a", now},
            {"other-fleet", "completed", "success", "fleet-b", now},
            {"build", "completed", "success", "fleet-a", DateTime.add(now, -60, :second)},
            {"test", "completed", "failure", "fleet-a", DateTime.add(now, -30, :second)},
            {"build", "running", nil, "fleet-a", now}
          ] do
        Repo.insert!(%WorkflowJob{
          workflow_job_id: System.unique_integer([:positive]),
          account_id: account.id,
          fleet_name: fleet,
          repository: "acme/cli",
          workflow_name: "CI",
          job_name: name,
          status: status,
          conclusion: conclusion,
          enqueued_at: enqueued_at
        })
      end

      assert Enum.map(WorkflowJobs.recent_volume_candidates("fleet-a", since, 5), & &1.job_name) == ["build", "test"]
      assert Enum.map(WorkflowJobs.recent_volume_candidates("fleet-a", since, 1), & &1.job_name) == ["build"]
      assert WorkflowJobs.recent_volume_candidates("missing-fleet", since, 5) == []
    end
  end

  describe "pick_queued_top_k/6" do
    test "returns queued candidates in (enqueued_at, workflow_job_id) order with the CH candidate shape" do
      account = account_fixture()
      now = DateTime.utc_now()
      floor = DateTime.add(now, -7 * 86_400, :second)

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_061, enqueued_at: DateTime.add(now, -60, :second)))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_060, enqueued_at: DateTime.add(now, -120, :second)))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_062, enqueued_at: DateTime.add(now, -30, :second)))

      assert {:ok, [first, second, third]} = WorkflowJobs.pick_queued_top_k("fleet-a", [], [], [], 20, floor)

      assert [first.workflow_job_id, second.workflow_job_id, third.workflow_job_id] == [910_060, 910_061, 910_062]

      assert %{
               workflow_job_id: 910_060,
               account_id: _,
               fleet_name: "fleet-a",
               platform: "linux",
               vcpus: 4,
               memory_gb: 16,
               repository: "acme/cli",
               workflow_run_id: _,
               workflow_name: "CI",
               run_attempt: 1,
               job_name: "build",
               head_branch: "main",
               head_sha: "deadbeef",
               enqueued_at: %DateTime{},
               requested_dispatch_label: "tuist-linux"
             } = first
    end

    test "applies the account, repository, and workflow_job exclusions" do
      account = account_fixture()
      excluded_account = account_fixture()
      floor = DateTime.add(DateTime.utc_now(), -7 * 86_400, :second)

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_070))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_071))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_072, repository: "acme/other"))
      :ok = WorkflowJobs.upsert_queued(attrs(excluded_account, 910_073))

      assert {:ok, [candidate]} =
               WorkflowJobs.pick_queued_top_k("fleet-a", [excluded_account.id], ["acme/other"], [910_070], 20, floor)

      assert candidate.workflow_job_id == 910_071
    end

    test "skips non-queued rows and rows older than the floor" do
      account = account_fixture()
      now = DateTime.utc_now()
      floor = DateTime.add(now, -7 * 86_400, :second)

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_080))
      :ok = WorkflowJobs.transition_claimed(910_080, "pod-1", now)
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_081, enqueued_at: DateTime.add(now, -8 * 86_400, :second)))

      assert {:error, :empty} = WorkflowJobs.pick_queued_top_k("fleet-a", [], [], [], 20, floor)
    end

    test "hands an image pool's runner only jobs of its own image" do
      account = account_fixture()
      now = DateTime.utc_now()
      floor = DateTime.add(now, -7 * 86_400, :second)

      :ok =
        WorkflowJobs.upsert_queued(
          attrs(account, 910_090, runner_image: "img-a", enqueued_at: DateTime.add(now, -90, :second))
        )

      :ok =
        WorkflowJobs.upsert_queued(
          attrs(account, 910_091, runner_image: "img-b", enqueued_at: DateTime.add(now, -60, :second))
        )

      :ok =
        WorkflowJobs.upsert_queued(
          attrs(account, 910_092, runner_image: "img-a", enqueued_at: DateTime.add(now, -30, :second))
        )

      assert {:ok, [%{workflow_job_id: 910_091}]} =
               WorkflowJobs.pick_queued_top_k("fleet-a", [], [], [], 20, floor, runner_image: "img-b")

      # A runner whose image could not be read takes nothing.
      assert {:error, :empty} = WorkflowJobs.pick_queued_top_k("fleet-a", [], [], [], 20, floor, runner_image: nil)

      assert WorkflowJobs.queued_images("fleet-a", floor, 10) ==
               [{account.id, "img-a"}, {account.id, "img-b"}, {account.id, "img-a"}]
    end
  end

  describe "queued counts" do
    test "count totals and per-account breakdown match the queued rows" do
      account = account_fixture()
      other_account = account_fixture()
      floor = DateTime.add(DateTime.utc_now(), -7 * 86_400, :second)

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_090))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_091))
      :ok = WorkflowJobs.upsert_queued(attrs(other_account, 910_092))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_093, fleet: "fleet-b"))
      claimed_at = DateTime.utc_now()
      :ok = WorkflowJobs.transition_claimed(910_091, "pod-1", claimed_at)

      assert WorkflowJobs.queued_count_by_fleet("fleet-a", floor) == 2

      assert WorkflowJobs.queued_count_by_fleet_and_account("fleet-a", floor) == %{
               account.id => 1,
               other_account.id => 1
             }
    end

    test "queue_stats_by_fleet groups every fleet with its depth and oldest arrival" do
      account = account_fixture()
      now = DateTime.utc_now()
      floor = DateTime.add(now, -7 * 86_400, :second)
      oldest = DateTime.add(now, -3600, :second)

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_110, enqueued_at: oldest))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_111))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_112, fleet: "fleet-b"))
      # Left the queue, so it counts for neither fleet.
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_113))
      :ok = WorkflowJobs.transition_claimed(910_113, "pod-1", now)
      # Older than the floor — unreachable to dispatch, so invisible here too.
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_114, enqueued_at: DateTime.add(now, -8 * 86_400, :second)))

      stats = WorkflowJobs.queue_stats_by_fleet(floor)

      assert %{"fleet-a" => %{count: 2, oldest_enqueued_at: reported}, "fleet-b" => %{count: 1}} = stats
      assert DateTime.compare(reported, oldest) == :eq
      refute Map.has_key?(stats, "fleet-c")
    end

    # The dispatchable-age gauge needs to know which account each queued
    # job belongs to, because headroom is per account. Carrying it on the
    # same scan keeps depth, age and dispatchable age describing one queue.
    test "queue_stats_by_fleet carries each account's oldest arrival per fleet" do
      account = account_fixture()
      other_account = account_fixture()
      now = DateTime.utc_now()
      floor = DateTime.add(now, -7 * 86_400, :second)
      oldest = DateTime.add(now, -3600, :second)
      newer = DateTime.add(now, -600, :second)

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_210, enqueued_at: oldest))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_211, enqueued_at: newer))
      :ok = WorkflowJobs.upsert_queued(attrs(other_account, 910_212, enqueued_at: newer))

      stats = WorkflowJobs.queue_stats_by_fleet(floor)

      assert %{"fleet-a" => %{count: 3, by_account: by_account}} = stats
      assert DateTime.compare(Map.fetch!(by_account, account.id), oldest) == :eq
      assert DateTime.compare(Map.fetch!(by_account, other_account.id), newer) == :eq
    end
  end

  describe "hold_dispatch/2" do
    test "keeps a parked job out of dispatch and every queue count until its hold lapses or is released" do
      account = account_fixture()
      other_account = account_fixture()
      now = DateTime.utc_now()
      floor = DateTime.add(now, -7 * 86_400, :second)
      oldest = DateTime.add(now, -3600, :second)

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_300, enqueued_at: oldest))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_301, enqueued_at: DateTime.add(now, -60, :second)))
      :ok = WorkflowJobs.upsert_queued(attrs(other_account, 910_302, enqueued_at: DateTime.add(now, -1800, :second)))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_303))
      :ok = WorkflowJobs.transition_claimed(910_303, "pod-1", now)

      assert :ok = WorkflowJobs.hold_dispatch(910_300, DateTime.add(now, 1800, :second))
      # A hold that already lapsed parks nothing.
      assert :ok = WorkflowJobs.hold_dispatch(910_302, DateTime.add(now, -1, :second))
      # Only a queued row can be parked.
      assert :noop = WorkflowJobs.hold_dispatch(910_303, DateTime.add(now, 1800, :second))

      assert {:ok, candidates} = WorkflowJobs.pick_queued_top_k("fleet-a", [], [], [], 20, floor)
      assert Enum.map(candidates, & &1.workflow_job_id) == [910_302, 910_301]
      assert WorkflowJobs.queued_count_by_fleet("fleet-a", floor) == 2
      assert WorkflowJobs.queued_count_by_fleet_and_account("fleet-a", floor) == %{account.id => 1, other_account.id => 1}

      assert %{"fleet-a" => %{count: 2, by_account: by_account}} = WorkflowJobs.queue_stats_by_fleet(floor)
      assert DateTime.compare(Map.fetch!(by_account, account.id), DateTime.add(now, -60, :second)) == :eq

      # Another account's holds are not released.
      assert WorkflowJobs.release_dispatch_holds(account.id) == 1

      assert {:ok, [%{workflow_job_id: 910_300} | _]} = WorkflowJobs.pick_queued_top_k("fleet-a", [], [], [], 20, floor)
      assert WorkflowJobs.queued_count_by_fleet("fleet-a", floor) == 3
      assert get_row!(910_302).dispatch_held_until
    end
  end

  describe "transition outbox" do
    test "writes one event per applied transition carrying the CH insert shape" do
      account = account_fixture()
      claimed_at = DateTime.utc_now()

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_101))
      :ok = WorkflowJobs.transition_claimed(910_101, "pod-1", claimed_at)
      :ok = WorkflowJobs.transition_running(910_101, "runner-x", claimed_at)
      :ok = WorkflowJobs.record_completed(attrs(account, 910_101), "success", DateTime.utc_now())

      events = Repo.all(from(e in WorkflowJobTransitionEvent, order_by: [asc: e.id]))
      assert Enum.map(events, & &1.workflow_job_id) == [910_101, 910_101, 910_101, 910_101]
      assert Enum.all?(events, &(&1.account_id == account.id))

      statuses = Enum.map(events, & &1.payload["status"])
      assert statuses == ["queued", "claimed", "running", "completed"]

      completed = List.last(events)
      assert completed.payload["conclusion"] == "success"
      assert completed.payload["pod_name"] == "pod-1"
      assert completed.payload["runner_name"] == "runner-x"
      assert completed.payload["fleet_name"] == "fleet-a"
      assert completed.payload["account_id"] == account.id
      assert is_binary(completed.payload["enqueued_at"])
      assert is_binary(completed.payload["updated_at"])
    end

    test "guard misses emit no events and a cancelled status maps to CH completed" do
      account = account_fixture()

      :ok = WorkflowJobs.record_completed(attrs(account, 910_102), "cancelled", DateTime.utc_now())
      # Terminal redelivery and a stale requeue both miss their guards.
      :ok = WorkflowJobs.record_completed(attrs(account, 910_102), "success", DateTime.utc_now())
      :noop = WorkflowJobs.requeue(910_102)

      assert [event] = Repo.all(WorkflowJobTransitionEvent)
      assert event.payload["status"] == "completed"
      assert event.payload["conclusion"] == "cancelled"
    end
  end

  describe "decode_transition_payload/1" do
    test "round-trips a stored payload into the CH insert row" do
      account = account_fixture()

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_110))

      [event] = Repo.all(WorkflowJobTransitionEvent)
      row = WorkflowJobs.decode_transition_payload(event.payload)

      assert row.workflow_job_id == 910_110
      assert row.account_id == account.id
      assert row.status == "queued"
      assert %DateTime{microsecond: {_, 6}} = row.enqueued_at
      assert %DateTime{microsecond: {_, 6}} = row.updated_at
      assert row.claimed_at == nil
      assert row.pod_name == ""
    end
  end

  describe "recovery scans" do
    test "list_orphaned_running/1 returns running rows older than the threshold with the worker shape" do
      account = account_fixture()
      claimed_at = DateTime.utc_now()

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_130))
      :ok = WorkflowJobs.transition_claimed(910_130, "pod-1", claimed_at)
      :ok = WorkflowJobs.transition_running(910_130, "runner-x", claimed_at)

      Repo.update_all(
        from(j in WorkflowJob, where: j.workflow_job_id == ^910_130),
        set: [started_at: DateTime.add(claimed_at, -600, :second)]
      )

      # Still claimed (not running) and recently running rows are not candidates.
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_131))
      :ok = WorkflowJobs.transition_claimed(910_131, "pod-2", claimed_at)
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_132))
      :ok = WorkflowJobs.transition_claimed(910_132, "pod-3", claimed_at)
      :ok = WorkflowJobs.transition_running(910_132, "runner-z", claimed_at)

      threshold = DateTime.add(DateTime.utc_now(), -300, :second)

      assert [candidate] = WorkflowJobs.list_orphaned_running(threshold)
      assert %{workflow_job_id: 910_130, repository: "acme/cli", pod_name: "pod-1", started_at: %DateTime{}} = candidate
      assert DateTime.compare(candidate.claimed_at, claimed_at) == :eq
      assert candidate.account_id == account.id
    end

    test "list_running_for_pod/1 returns the pod's running rows regardless of whether a claim survives" do
      account = account_fixture()
      claimed_at = DateTime.utc_now()

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_150))
      :ok = WorkflowJobs.transition_claimed(910_150, "pod-stopped", claimed_at)
      :ok = WorkflowJobs.transition_running(910_150, "runner-x", claimed_at)

      # Another Pod's running row, and a row this Pod only got as far as
      # claiming — neither is recoverable on this Pod stopping.
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_151))
      :ok = WorkflowJobs.transition_claimed(910_151, "pod-other", claimed_at)
      :ok = WorkflowJobs.transition_running(910_151, "runner-y", claimed_at)
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_152))
      :ok = WorkflowJobs.transition_claimed(910_152, "pod-stopped", claimed_at)

      assert [candidate] = WorkflowJobs.list_running_for_pod("pod-stopped")
      assert %{workflow_job_id: 910_150, repository: "acme/cli", pod_name: "pod-stopped"} = candidate
      assert DateTime.compare(candidate.claimed_at, claimed_at) == :eq

      assert WorkflowJobs.list_running_for_pod("pod-never-existed") == []
      assert WorkflowJobs.list_running_for_pod("") == []
    end

    test "list_running_since/1 returns the running rows the staleness floor excludes" do
      account = account_fixture()
      claimed_at = DateTime.utc_now()

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_160))
      :ok = WorkflowJobs.transition_claimed(910_160, "pod-young", claimed_at)
      :ok = WorkflowJobs.transition_running(910_160, "runner-x", claimed_at)

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_161))
      :ok = WorkflowJobs.transition_claimed(910_161, "pod-old", claimed_at)
      :ok = WorkflowJobs.transition_running(910_161, "runner-y", claimed_at)

      Repo.update_all(
        from(j in WorkflowJob, where: j.workflow_job_id == ^910_161),
        set: [started_at: DateTime.add(claimed_at, -600, :second)]
      )

      threshold = DateTime.add(DateTime.utc_now(), -300, :second)

      # Exactly the complement of `list_orphaned_running/1`: between them
      # every `running` row is considered by one arm or the other.
      assert [%{workflow_job_id: 910_160, pod_name: "pod-young"}] = WorkflowJobs.list_running_since(threshold)
      assert [%{workflow_job_id: 910_161}] = WorkflowJobs.list_orphaned_running(threshold)
    end

    test "list_stale_queued/2 returns queued rows inside the enqueued_at window with the worker shape" do
      account = account_fixture()
      now = DateTime.utc_now()

      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_140, enqueued_at: DateTime.add(now, -7_200, :second)))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_141, enqueued_at: DateTime.add(now, -60, :second)))
      :ok = WorkflowJobs.upsert_queued(attrs(account, 910_142, enqueued_at: DateTime.add(now, -7_200, :second)))
      :ok = WorkflowJobs.transition_claimed(910_142, "pod-1", now)

      for {workflow_job_id, provider} <- [{910_143, "gitlab"}, {910_144, "buildkite"}] do
        :ok =
          account
          |> attrs(workflow_job_id, enqueued_at: DateTime.add(now, -7_200, :second))
          |> Map.put(:provider, provider)
          |> WorkflowJobs.upsert_queued()
      end

      candidates = WorkflowJobs.list_stale_queued(DateTime.add(now, -86_400, :second), DateTime.add(now, -3_600, :second))

      assert [%{workflow_job_id: 910_140, repository: "acme/cli", enqueued_at: %DateTime{}, account_id: _}] = candidates
    end
  end
end
