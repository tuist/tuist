defmodule Tuist.Runners.ClaimsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query
  import Mimic
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Repo
  alias Tuist.Runners.AirShare
  alias Tuist.Runners.Claim
  alias Tuist.Runners.Claims
  alias Tuist.Runners.ConcurrencyLimit
  alias Tuist.Runners.JobCompletion
  alias Tuist.Runners.PodDispatch
  alias Tuist.Runners.Workers.StaleClaimsWorker
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Runners.WorkflowJobs

  @linux_resources %{platform: :linux, vcpus: 1, memory_gb: 1}

  describe "attempt/5" do
    test "claims a workflow_job and returns the claim" do
      account = pro_account_fixture()

      assert {:ok, %Claim{} = claim} =
               Claims.attempt(1001, account.id, "fleet-a", "pod-1", @linux_resources)

      assert claim.workflow_job_id == 1001
      assert claim.account_id == account.id
      assert claim.fleet_name == "fleet-a"
      assert claim.pod_name == "pod-1"
      assert claim.platform == :linux
      assert claim.vcpus == 1
      assert claim.memory_gb == 1
      assert claim.lifecycle_state == "claimed"
      assert %DateTime{} = claim.claimed_at
    end

    test "returns :lost_race on a duplicate workflow_job_id" do
      account = pro_account_fixture()

      assert {:ok, _} = Claims.attempt(1002, account.id, "fleet-a", "pod-1", @linux_resources)
      assert {:error, :lost_race} = Claims.attempt(1002, account.id, "fleet-a", "pod-2", @linux_resources)
    end

    test "returns :pod_in_use when the same pod already has a live claim" do
      account = pro_account_fixture()

      assert {:ok, _} = Claims.attempt(1300, account.id, "fleet-a", "pod-1", @linux_resources)

      # A customer-controlled workflow inside the VM that reads
      # /etc/tuist-sa-token and calls dispatch again must not be
      # able to claim a second job while the first is still
      # active — the live claim makes this fail-closed.
      assert {:error, :pod_in_use} = Claims.attempt(1301, account.id, "fleet-a", "pod-1", @linux_resources)
    end

    test "enforces pod ownership across accounts" do
      first_account = pro_account_fixture()
      second_account = pro_account_fixture()

      assert {:ok, _} = Claims.attempt(1310, first_account.id, "fleet-a", "shared-pod", @linux_resources)

      assert {:error, :pod_in_use} =
               Claims.attempt(1311, second_account.id, "fleet-a", "shared-pod", @linux_resources)
    end

    test "rejects invalid claim inputs" do
      account = pro_account_fixture()

      assert {:error, :invalid_resources} =
               Claims.attempt(0, account.id, "fleet-a", "pod-1", @linux_resources)

      assert {:error, :invalid_resources} =
               Claims.attempt(1320, account.id, "", "pod-1", @linux_resources)

      assert {:error, :invalid_resources} =
               Claims.attempt(1320, account.id, "fleet-a", "pod-1", %{
                 platform: :linux,
                 vcpus: 0,
                 memory_gb: 1
               })
    end

    test "atomically rejects a shape that would exceed a platform budget" do
      account = pro_account_fixture()
      macos_resources = %{platform: :macos, vcpus: 8, memory_gb: 24}

      assert {:ok, _} = Claims.attempt(1400, account.id, "fleet-macos", "pod-1", macos_resources)
      assert {:ok, _} = Claims.attempt(1401, account.id, "fleet-macos", "pod-2", macos_resources)

      assert {:error, {:concurrency_limit_reached, details}} =
               Claims.attempt(1402, account.id, "fleet-macos", "pod-3", macos_resources)

      assert details.platform == :macos
      assert details.used == %{vcpus: 16, memory_gb: 48}
      assert details.limit == %{vcpus: 16, memory_gb: 48}
      assert details.requested == macos_resources
      assert Claims.counts_per_account() == %{account.id => 2}
    end

    # The hazard the re-key must not open: detaching the displaced job
    # frees the JOB, never the Pod's slot. The runner is still executing
    # the job GitHub gave it, and admitting past it would put the account
    # over the limit it pays for.
    test "still charges an account for a claim whose job was displaced" do
      account = pro_account_fixture()
      macos_resources = %{platform: :macos, vcpus: 8, memory_gb: 24}

      assert {:ok, _} = Claims.attempt(1410, account.id, "fleet-macos", "pod-1", macos_resources)
      assert {:ok, _} = Claims.attempt(1411, account.id, "fleet-macos", "pod-2", macos_resources)
      assert :ok = mark_running!(1410, "runner-displaced")
      assert {:mismatch, _displaced} = Claims.record_execution("runner-displaced", 1499, account.id)

      assert {:error, {:concurrency_limit_reached, details}} =
               Claims.attempt(1412, account.id, "fleet-macos", "pod-3", macos_resources)

      assert details.used == %{vcpus: 16, memory_gb: 48}
    end

    test "keeps Linux and macOS budgets independent" do
      account = pro_account_fixture()
      macos_resources = %{platform: :macos, vcpus: 16, memory_gb: 48}
      linux_resources = %{platform: :linux, vcpus: 2, memory_gb: 8}

      assert {:ok, _} = Claims.attempt(1450, account.id, "fleet-macos", "pod-macos", macos_resources)
      assert {:ok, _} = Claims.attempt(1451, account.id, "fleet-linux", "pod-linux", linux_resources)
    end

    test "derives resources for live claims written by an old replica" do
      account = pro_account_fixture()
      now = DateTime.utc_now()

      {1, _} =
        Repo.insert_all(Claim, [
          %{
            workflow_job_id: 1455,
            account_id: account.id,
            fleet_name: "macos-26-5",
            pod_name: "legacy-pod",
            claimed_at: now,
            platform: :linux,
            vcpus: 0,
            memory_gb: 0,
            lifecycle_state: "running",
            runner_name: "legacy-runner"
          }
        ])

      assert {:error, {:concurrency_limit_reached, details}} =
               Claims.attempt(1456, account.id, "macos-26-5", "new-pod", %{
                 platform: :macos,
                 vcpus: 16,
                 memory_gb: 48
               })

      assert details.used == %{vcpus: 8, memory_gb: 24}
      refute Repo.exists?(from(claim in Claim, where: claim.workflow_job_id == 1456))
    end

    test "fails closed when a platform limit row is missing" do
      account = pro_account_fixture()

      Repo.delete_all(
        from(limit in ConcurrencyLimit,
          where: limit.account_id == ^account.id and limit.platform == :linux
        )
      )

      assert {:error, :concurrency_limit_missing} =
               Claims.attempt(1460, account.id, "fleet-linux", "pod-linux", @linux_resources)

      refute Repo.exists?(from(claim in Claim, where: claim.workflow_job_id == 1460))
    end
  end

  describe "attempt/6 Air fleet share" do
    @macos_baseline %{platform: :macos, vcpus: 8, memory_gb: 24}

    # One baseline macOS guest's worth of fleet for every Air account together.
    setup do
      stub(AirShare, :budget, fn
        :macos -> %{vcpus: 8, memory_gb: 24}
        :linux -> :unknown
      end)

      :ok
    end

    test "refuses an Air account once Air accounts together hold the share" do
      first = account_fixture()
      second = account_fixture()

      assert {:ok, claim} = Claims.attempt(3001, first.id, "fleet-macos", "air-pod-1", @macos_baseline)

      assert {:error, {:air_fleet_share_reached, %{used: %{vcpus: 8, memory_gb: 24}}}} =
               Claims.attempt(3002, second.id, "fleet-macos", "air-pod-2", @macos_baseline)

      refute Repo.get_by(Claim, workflow_job_id: 3002)

      # The share frees with the claim holding it.
      :ok = Claims.release(3001, claim.claimed_at)
      assert {:ok, _} = Claims.attempt(3002, second.id, "fleet-macos", "air-pod-2", @macos_baseline)
    end

    test "leaves paid and trial accounts and the other platform outside the share" do
      air = account_fixture()
      assert {:ok, _} = Claims.attempt(3101, air.id, "fleet-macos", "air-pod", @macos_baseline)

      paid = account_fixture()
      TuistTestSupport.Fixtures.BillingFixtures.subscription_fixture(account_id: paid.id, plan: :pro)
      assert {:ok, _} = Claims.attempt(3102, paid.id, "fleet-macos", "paid-pod", @macos_baseline)

      {:ok, trial} = Tuist.Runners.Trials.start(account_fixture())
      assert {:ok, _} = Claims.attempt(3103, trial.id, "fleet-macos", "trial-pod", @macos_baseline)

      # Linux capacity is unreadable here, so its share is not enforced.
      assert {:ok, _} = Claims.attempt(3104, air.id, "fleet-linux", "air-linux-pod", @linux_resources)
    end
  end

  describe "mark_running/2" do
    test "promotes a claimed row to running" do
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(1500, account.id, "fleet-a", "pod-1", @linux_resources)

      assert :ok = mark_running!(1500, "runner-abc")

      row = Repo.one(from(c in Claim, where: c.workflow_job_id == ^1500))
      assert row.lifecycle_state == "running"
      assert row.runner_name == "runner-abc"
    end

    test "rejects dispatch when the row is gone" do
      account = pro_account_fixture()
      {:ok, claim} = Claims.attempt(1501, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = Claims.complete(1501)

      assert {:error, :stale_claim} = Claims.mark_running(9_999_999, "runner-x", claim.claimed_at)
    end

    test "a mint from a reaped claim cannot promote the generation that replaced it" do
      # StaleClaimsWorker released a slow Pod's claim and another Pod
      # re-claimed the job. The first Pod's mint finally lands: neither
      # the claim nor the lifecycle row may take its runner name, or the
      # following in_progress webhook (which resolves rows by
      # runner_name) would attribute the execution to the wrong job.
      account = pro_account_fixture()

      :ok =
        WorkflowJobs.upsert_queued(%{workflow_job_id: 1502, account_id: account.id, fleet_name: "fleet-a"})

      {:ok, reaped} = Claims.attempt(1502, account.id, "fleet-a", "pod-slow", @linux_resources)
      :ok = Claims.release(1502, reaped.claimed_at)
      {:ok, replacement} = Claims.attempt(1502, account.id, "fleet-a", "pod-fresh", @linux_resources)

      assert {:error, :stale_claim} = Claims.mark_running(1502, "runner-from-reaped-pod", reaped.claimed_at)

      claim = Repo.one(from(c in Claim, where: c.workflow_job_id == ^1502))
      assert claim.lifecycle_state == "claimed"
      assert claim.runner_name == ""
      assert DateTime.compare(claim.claimed_at, replacement.claimed_at) == :eq

      row = Repo.get!(WorkflowJob, 1502)
      assert row.status == "claimed"
      assert row.runner_name == nil
    end
  end

  describe "record_dispatch/3" do
    test "refuses the Pod's next claim after its claim row is deleted" do
      account = pro_account_fixture()
      {:ok, _claim} = Claims.attempt(1600, account.id, "fleet-a", "pod-1", @linux_resources)
      assert :ok = Claims.record_dispatch("pod-1", account.id, 1600)
      :ok = Claims.complete(1600)

      other_account = pro_account_fixture()

      assert {:error, :pod_committed} =
               Claims.attempt(1601, other_account.id, "fleet-a", "pod-1", @linux_resources)

      refute Repo.get(Claim, "pod-1")
      assert {:ok, _claim} = Claims.attempt(1601, other_account.id, "fleet-a", "pod-2", @linux_resources)
    end

    test "a Pod whose dispatch failed before the record can claim again" do
      account = pro_account_fixture()
      {:ok, claim} = Claims.attempt(1610, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = Claims.release(1610, claim.claimed_at)

      assert {:ok, _claim} = Claims.attempt(1611, account.id, "fleet-a", "pod-1", @linux_resources)
    end

    test "the record survives deleting the account that ran the job" do
      account = pro_account_fixture()
      {:ok, _claim} = Claims.attempt(1630, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = Claims.record_dispatch("pod-1", account.id, 1630)

      Repo.delete!(account)

      refute Repo.get(Claim, "pod-1")
      assert %PodDispatch{workflow_job_id: 1630} = Repo.get(PodDispatch, "pod-1")
      victim = pro_account_fixture()
      assert {:error, :pod_committed} = Claims.attempt(1631, victim.id, "fleet-a", "pod-1", @linux_resources)
    end
  end

  describe "release/2" do
    test "deletes a claim when (workflow_job_id, claimed_at) match" do
      account = pro_account_fixture()
      {:ok, claim} = Claims.attempt(2001, account.id, "fleet-a", "pod-1", @linux_resources)

      assert :ok = Claims.release(claim.workflow_job_id, claim.claimed_at)
      assert Claims.counts_per_account() == %{}
    end

    test "returns :stale_claim when claimed_at has moved on" do
      account = pro_account_fixture()
      {:ok, _claim} = Claims.attempt(2002, account.id, "fleet-a", "pod-1", @linux_resources)

      # Pretend the worker released and someone re-claimed with a
      # fresh handle — original serve's release shouldn't stomp.
      stale_handle = DateTime.add(DateTime.utc_now(), -3600, :second)

      assert {:error, :stale_claim} = Claims.release(2002, stale_handle)
      # Original claim is still there.
      assert Claims.counts_per_account() == %{account.id => 1}
    end

    test "returns :stale_claim when the row is gone" do
      assert {:error, :stale_claim} = Claims.release(9_999_999, DateTime.utc_now())
    end

    # ClickHouse dispatch lag can hand a second claim to a job the runner
    # shuffle already started on someone else's Pod. Releasing that claim
    # must free the slot without putting a job that is actively burning
    # CPU back in the queue — where the autoscaler would then provision
    # for it a second time.
    test "does not re-queue a job running under another Pod's handle" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 2010))
      :ok = WorkflowJobs.transition_executing(2010, "runner-elsewhere", "pod-elsewhere")

      {:ok, stale} = Claims.attempt(2010, account.id, "fleet-a", "pod-late", @linux_resources)

      assert :ok = Claims.release(2010, stale.claimed_at)

      row = Repo.get!(WorkflowJob, 2010)
      assert row.status == "running"
      assert row.pod_name == "pod-elsewhere"
      assert Claims.counts_per_account() == %{}
    end
  end

  describe "counts_per_account/0" do
    test "returns per-account inflight counts across ALL fleets" do
      a = pro_account_fixture()
      b = pro_account_fixture()

      {:ok, _} = Claims.attempt(3001, a.id, "fleet-cnt", "pod-a-1", @linux_resources)
      {:ok, _} = Claims.attempt(3002, a.id, "fleet-cnt", "pod-a-2", @linux_resources)
      {:ok, _} = Claims.attempt(3003, b.id, "fleet-cnt", "pod-b-1", @linux_resources)
      # The count is account-level, so this fourth claim on a
      # different fleet must still roll up to account `a`'s total.
      {:ok, _} = Claims.attempt(3004, a.id, "fleet-other", "pod-a-3", @linux_resources)

      counts = Claims.counts_per_account()
      assert Map.get(counts, a.id) == 3
      assert Map.get(counts, b.id) == 1
    end

    test "returns empty map when nothing is in flight" do
      assert Claims.counts_per_account() == %{}
    end
  end

  describe "counts_per_fleet/0" do
    test "returns per-fleet inflight counts across ALL accounts" do
      a = pro_account_fixture()
      b = pro_account_fixture()

      {:ok, _} = Claims.attempt(6001, a.id, "fleet-macos", "pod-m-1", @linux_resources)
      {:ok, _} = Claims.attempt(6002, a.id, "fleet-macos", "pod-m-2", @linux_resources)
      {:ok, _} = Claims.attempt(6003, b.id, "fleet-linux", "pod-l-1", @linux_resources)

      counts = Claims.counts_per_fleet()
      assert Map.get(counts, "fleet-macos") == 2
      assert Map.get(counts, "fleet-linux") == 1
    end

    # The autoscaler sizes the warm pool off this number. A Pod running a
    # sibling's job is as busy as any other; counting the claimed job
    # rather than the Pod would drop it the moment the shuffle detached
    # its job and under-provision the fleet.
    test "counts a pod whose claimed job was displaced onto another runner" do
      account = pro_account_fixture()

      {:ok, _} = Claims.attempt(6101, account.id, "fleet-macos", "pod-m-1", @linux_resources)
      :ok = mark_running!(6101, "runner-displaced")
      assert {:mismatch, _displaced} = Claims.record_execution("runner-displaced", 6199, account.id)

      assert Map.get(Claims.counts_per_fleet(), "fleet-macos") == 1
    end

    test "returns empty map when nothing is in flight" do
      assert Claims.counts_per_fleet() == %{}
    end
  end

  describe "complete/1" do
    test "deletes the claim regardless of handle" do
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(5001, account.id, "fleet-c", "pod-1", @linux_resources)

      assert :ok = Claims.complete(5001)
      assert Claims.counts_per_account() == %{}
    end

    test "is idempotent for unknown workflow_job_id" do
      assert :ok = Claims.complete(9_999_999)
    end
  end

  describe "list_stale/1" do
    test "returns claimed rows older than the threshold without deleting" do
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(4001, account.id, "fleet-stale", "pod-1", @linux_resources)
      {:ok, _} = Claims.attempt(4002, account.id, "fleet-stale", "pod-2", @linux_resources)

      future = DateTime.add(DateTime.utc_now(), 3600, :second)
      stale = Claims.list_stale(future)

      assert length(stale) == 2
      ids = stale |> Enum.map(& &1.workflow_job_id) |> Enum.sort()
      assert ids == [4001, 4002]
      # Rows are still in place — the caller will release each
      # via Claims.release/2 after writing the CH transition.
      assert Claims.counts_per_account() == %{account.id => 2}
    end

    test "skips claims that already transitioned to running" do
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(4200, account.id, "fleet-running", "pod-1", @linux_resources)
      {:ok, _} = Claims.attempt(4201, account.id, "fleet-running", "pod-2", @linux_resources)

      # One claim is healthy and running for hours — must NOT be
      # reaped just because it's older than the threshold, since
      # the slot belongs to a real GitHub runner.
      :ok = mark_running!(4200, "runner-long")

      future = DateTime.add(DateTime.utc_now(), 3600, :second)
      stale = Claims.list_stale(future)

      ids = stale |> Enum.map(& &1.workflow_job_id) |> Enum.sort()
      assert ids == [4201]
    end

    test "leaves fresh claims alone" do
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(4101, account.id, "fleet-fresh", "pod-1", @linux_resources)

      past = DateTime.add(DateTime.utc_now(), -3600, :second)
      assert [] = Claims.list_stale(past)
      assert Claims.counts_per_account() == %{account.id => 1}
    end
  end

  describe "live_pod_names/0" do
    test "returns the pod names of every live claim, claimed and running alike" do
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(5001, account.id, "fleet-a", "pod-claimed", @linux_resources)
      {:ok, _} = Claims.attempt(5002, account.id, "fleet-a", "pod-running", @linux_resources)
      :ok = mark_running!(5002, "runner-x")

      assert Claims.live_pod_names() == MapSet.new(["pod-claimed", "pod-running"])
    end

    test "is empty when there are no claims" do
      assert Claims.live_pod_names() == MapSet.new()
    end
  end

  describe "complete_by_runner_name/3" do
    test "releases the claim held by the runner that actually ran the job" do
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(6001, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(6001, "runner-x")

      assert %{released: 1, requeued: []} = Claims.complete_by_runner_name("runner-x", account.id, 6001)
      assert Claims.counts_per_account() == %{}
    end

    # `record_execution/3` normally detaches the displaced job the moment
    # `workflow_job.in_progress` lands. Reaching a completion with the
    # binding still intact means that delivery never arrived, and the
    # runner is now finished — so the job it was minted for ran nowhere
    # and must not wait for OrphanedRunnersWorker to notice.
    test "re-queues a displaced job when in_progress never arrived" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 6010))
      {:ok, _} = Claims.attempt(6010, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(6010, "runner-silent")

      assert %{released: 1, requeued: [6010]} =
               Claims.complete_by_runner_name("runner-silent", account.id, 6011)

      assert Repo.get!(WorkflowJob, 6010).status == "queued"
    end

    # Same collision on the release path: freeing two claims at once must
    # hand back both their jobs, not just the first.
    test "re-queues every displaced job when a runner_name frees two claims" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 6030))
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 6031))
      {:ok, _} = Claims.attempt(6030, account.id, "fleet-a", "pod-1", @linux_resources)
      {:ok, _} = Claims.attempt(6031, account.id, "fleet-a", "pod-2", @linux_resources)
      :ok = mark_running!(6030, "runner-both")
      :ok = mark_running!(6031, "runner-both")

      assert %{released: 2, requeued: requeued} =
               Claims.complete_by_runner_name("runner-both", account.id, 6032)

      assert Enum.sort(requeued) == [6030, 6031]
      assert Repo.get!(WorkflowJob, 6030).status == "queued"
      assert Repo.get!(WorkflowJob, 6031).status == "queued"
    end

    test "hands nothing back when the claim was already detached at in_progress" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 6020))
      {:ok, _} = Claims.attempt(6020, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(6020, "runner-loud")
      assert {:mismatch, %{requeued: true}} = Claims.record_execution("runner-loud", 6021, account.id)

      assert %{released: 1, requeued: []} =
               Claims.complete_by_runner_name("runner-loud", account.id, 6021)
    end

    test "does not free a runner still executing a job it did not claim" do
      # The issue's scenario: A claims J1, B claims J2, GitHub runs J1
      # on B. J2's completion must NOT release B's slot — B is live and
      # executing J1. Releasing by the completed job's id would.
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(6200, account.id, "fleet-a", "pod-a", @linux_resources)
      :ok = mark_running!(6200, "runner-a")
      {:ok, _} = Claims.attempt(6201, account.id, "fleet-a", "pod-b", @linux_resources)
      :ok = mark_running!(6201, "runner-b")

      # J2 (6201) was cancelled while queued: no runner ever ran it, so
      # the payload carries no runner_name and nothing is released.
      assert %{released: 0, requeued: []} = Claims.complete_by_runner_name("", account.id, 6201)

      # Both runners still counted: both Pods are alive, and B is
      # executing J1.
      assert Claims.counts_per_account() == %{account.id => 2}

      # J1 completes on runner-b — the executor's slot is the one freed.
      assert %{released: 1} = Claims.complete_by_runner_name("runner-b", account.id, 6200)
      assert Claims.counts_per_account() == %{account.id => 1}
    end

    test "is idempotent when the runner's claim is already gone" do
      account = pro_account_fixture()
      assert %{released: 0, requeued: []} = Claims.complete_by_runner_name("ghost-runner", account.id, 6300)
    end

    test "never releases a colliding runner_name belonging to another account" do
      # Runner names are only unique within an account: any org can name
      # its own self-hosted runners whatever it likes, and its webhooks
      # authenticate as its own installation. A collision must not let
      # one account's delivery free another account's live claim.
      victim = pro_account_fixture()
      attacker = pro_account_fixture()
      {:ok, _} = Claims.attempt(9100, victim.id, "fleet-a", "victim-pod", @linux_resources)
      :ok = mark_running!(9100, "shared-name")

      assert %{released: 0, requeued: []} = Claims.complete_by_runner_name("shared-name", attacker.id, 9100)
      assert Claims.counts_per_account() == %{victim.id => 1}

      assert %{released: 1} = Claims.complete_by_runner_name("shared-name", victim.id, 9100)
      assert Claims.counts_per_account() == %{}
    end
  end

  describe "release_by_pod_name/1" do
    test "deletes the claim held by the pod and returns the job it freed" do
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(9001, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(9001, "runner-x")

      # The id is what the caller schedules recovery for: the released
      # job is still `running` in ClickHouse and undispatchable until
      # something re-queues it.
      assert [9001] == Claims.release_by_pod_name("pod-1")
      assert Claims.counts_per_account() == %{}
    end

    test "frees a stranded running claim regardless of lifecycle state" do
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(9002, account.id, "fleet-a", "pod-2", @linux_resources)
      # never minted — still `claimed`; a Pod that stopped pre-mint.
      assert [9002] == Claims.release_by_pod_name("pod-2")
    end

    test "re-queues the lifecycle row of a claim released before the mint" do
      # The Pod stopped between claim and JIT mint: nothing is running for
      # the job, and without this the row would sit `claimed` with no claim
      # behind it, invisible to dispatch and to every recovery scan.
      account = pro_account_fixture()

      :ok =
        WorkflowJobs.upsert_queued(%{workflow_job_id: 9003, account_id: account.id, fleet_name: "fleet-a"})

      {:ok, _} = Claims.attempt(9003, account.id, "fleet-a", "pod-3", @linux_resources)
      assert Repo.get!(WorkflowJob, 9003).status == "claimed"

      assert [9003] == Claims.release_by_pod_name("pod-3")

      row = Repo.get!(WorkflowJob, 9003)
      assert row.status == "queued"
      assert row.pod_name == nil
    end

    test "leaves the lifecycle row of a running claim for the orphan cross-check" do
      # Once minted, the runner may have taken a sibling's job; whether to
      # re-queue is GitHub's call, made by OrphanedRunnersWorker.
      account = pro_account_fixture()

      :ok =
        WorkflowJobs.upsert_queued(%{workflow_job_id: 9004, account_id: account.id, fleet_name: "fleet-a"})

      {:ok, _} = Claims.attempt(9004, account.id, "fleet-a", "pod-4", @linux_resources)
      :ok = mark_running!(9004, "runner-4")

      assert [9004] == Claims.release_by_pod_name("pod-4")
      assert Repo.get!(WorkflowJob, 9004).status == "running"
    end

    test "returns no jobs when the pod holds no claim (already completed before stop)" do
      assert [] == Claims.release_by_pod_name("idle-pod")
    end

    test "is a no-op for an empty pod_name" do
      assert [] == Claims.release_by_pod_name("")
    end
  end

  describe "executing?/1" do
    test "is true once GitHub proved the runner took the job it claimed" do
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(7300, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(7300, "runner-a")

      refute Claims.executing?(7300)

      assert :matched = Claims.record_execution("runner-a", 7300, account.id)
      assert Claims.executing?(7300)
    end

    # A displaced job stops resolving to a claim at all: it went back to
    # the queue the moment GitHub reported the runner took something else,
    # so the orphan sweep has nothing to hold back from.
    test "is false for a job the claim's runner was proven not to be running" do
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(7302, account.id, "fleet-a", "pod-3", @linux_resources)
      :ok = mark_running!(7302, "runner-c")

      assert {:mismatch, _displaced} = Claims.record_execution("runner-c", 7399, account.id)
      refute Claims.executing?(7302)
    end

    test "is false for a claim with no proven execution, or no claim at all" do
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(7301, account.id, "fleet-a", "pod-2", @linux_resources)

      refute Claims.executing?(7301)
      refute Claims.executing?(999_999)
    end
  end

  describe "record_started_run/2" do
    defp queued_in_run!(account, workflow_job_id, run_id) do
      :ok =
        WorkflowJobs.upsert_queued(%{
          workflow_job_id: workflow_job_id,
          account_id: account.id,
          fleet_name: "fleet-a",
          platform: "linux",
          vcpus: 1,
          memory_gb: 1,
          repository: "acme/cli",
          workflow_run_id: run_id
        })
    end

    # GitHub gave the runner a job we never heard of, so no webhook or
    # lookup will name it. The claimed job must become claimable now, while
    # the Pod keeps the slot its runner is using.
    test "re-queues the claimed job when the runner started a job of another run" do
      account = pro_account_fixture()
      queued_in_run!(account, 7401, 500)
      {:ok, _} = Claims.attempt(7401, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(7401, "runner-foreign")

      assert {:displaced, %{workflow_job_id: 7401, requeued: true}} = Claims.record_started_run("pod-1", 501)

      assert Repo.get!(WorkflowJob, 7401).status == "queued"
      assert Repo.one!(from(c in Claim, where: c.pod_name == "pod-1")).workflow_job_id == nil
      assert Claims.counts_per_account() == %{account.id => 1}
      assert {:ok, _} = Claims.attempt(7401, account.id, "fleet-a", "pod-2", @linux_resources)
    end

    # The runner may be running the claimed job itself, or a sibling whose
    # report names it; either way it is not ours to undo on this evidence.
    test "leaves the claim alone when the runner started a job of the claimed job's run" do
      account = pro_account_fixture()
      queued_in_run!(account, 7402, 500)
      {:ok, _} = Claims.attempt(7402, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(7402, "runner-same")

      assert :same_run = Claims.record_started_run("pod-1", 500)

      assert Repo.get!(WorkflowJob, 7402).status == "running"
      assert Repo.one!(from(c in Claim, where: c.pod_name == "pod-1")).workflow_job_id == 7402
    end

    test "does nothing once GitHub has reported what the runner executes" do
      account = pro_account_fixture()
      queued_in_run!(account, 7403, 500)
      {:ok, _} = Claims.attempt(7403, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(7403, "runner-bound")
      assert :matched = Claims.record_execution("runner-bound", 7403, account.id)

      assert :noop = Claims.record_started_run("pod-1", 501)

      assert Repo.get!(WorkflowJob, 7403).status == "running"
    end
  end

  describe "record_execution/2" do
    test "binds the executed job and reports :matched when it equals the claim" do
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(7001, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(7001, "runner-a")

      assert :matched = Claims.record_execution("runner-a", 7001, account.id)

      row = Repo.one(from(c in Claim, where: c.workflow_job_id == ^7001))
      assert row.executed_workflow_job_id == 7001
    end

    # The whole point of keying the claim by Pod: the Pod keeps its slot
    # for the job it actually took, and the job it was minted for is
    # detached so another Pod can claim it right away instead of waiting
    # for this one to stop.
    test "reports :mismatch, binds the real job, and detaches the displaced one" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7002))
      {:ok, _} = Claims.attempt(7002, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(7002, "runner-b")

      assert {:mismatch, displaced} = Claims.record_execution("runner-b", 7099, account.id)
      assert displaced == %{workflow_job_id: 7002, requeued: true}

      row = Repo.one(from(c in Claim, where: c.pod_name == "pod-1"))
      assert row.executed_workflow_job_id == 7099
      assert row.workflow_job_id == nil
      assert Claims.counts_per_account() == %{account.id => 1}
      assert Repo.get!(WorkflowJob, 7002).status == "queued"
    end

    # The slot moved from one job to the other, so both rows move with it.
    # Nothing else would start the executed one: it was never claimed
    # here, so no mint transitions it, and GitHub announces nothing more
    # about a job it has already placed.
    test "starts the executed job's lifecycle row on the claim's Pod" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7020))
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7021))
      {:ok, _} = Claims.attempt(7020, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(7020, "runner-shuffle")

      assert {:mismatch, %{workflow_job_id: 7020}} = Claims.record_execution("runner-shuffle", 7021, account.id)

      executed = Repo.get!(WorkflowJob, 7021)
      assert executed.status == "running"
      assert executed.runner_name == "runner-shuffle"
      assert executed.pod_name == "pod-1"
      assert %DateTime{} = executed.started_at
    end

    # The executed job may already belong to another Pod's claim — the
    # shuffle does not stop dispatch from having handed it out. GitHub has
    # just proved it runs here, so the row follows the execution.
    test "starts the executed job on this Pod when another Pod's claim holds its row" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7022))
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7023))
      {:ok, _} = Claims.attempt(7022, account.id, "fleet-a", "pod-1", @linux_resources)
      {:ok, _} = Claims.attempt(7023, account.id, "fleet-a", "pod-2", @linux_resources)
      :ok = mark_running!(7022, "runner-late")

      assert {:mismatch, %{workflow_job_id: 7022, requeued: true}} =
               Claims.record_execution("runner-late", 7023, account.id)

      executed = Repo.get!(WorkflowJob, 7023)
      assert executed.status == "running"
      assert executed.pod_name == "pod-1"
      assert executed.runner_name == "runner-late"
    end

    # A re-queued running job is claimable again, and the Pod that takes
    # it holds capacity for a job its runner will never get.
    test "never re-queues a running job when the Pod whose claim held its row is displaced" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7024))
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7025))
      {:ok, _} = Claims.attempt(7024, account.id, "fleet-a", "pod-1", @linux_resources)
      {:ok, _} = Claims.attempt(7025, account.id, "fleet-a", "pod-2", @linux_resources)
      :ok = mark_running!(7024, "runner-1")

      assert {:mismatch, _displaced} = Claims.record_execution("runner-1", 7025, account.id)

      :ok = mark_running!(7025, "runner-2")

      assert {:mismatch, %{workflow_job_id: 7025, requeued: false}} =
               Claims.record_execution("runner-2", 7090, account.id)

      executed = Repo.get!(WorkflowJob, 7025)
      assert executed.status == "running"
      assert executed.pod_name == "pod-1"
    end

    # The executing runner took a job another minted runner was reserved
    # for, so that runner is idle and eligible for the job the executing
    # one was minted for. Re-queueing that job instead would reserve a
    # third Pod for two jobs, and one of the three would idle until its
    # timeout while holding the account's capacity.
    test "hands the displaced job to the idle runner whose claim named the executed job" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7026))
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7027))
      {:ok, _} = Claims.attempt(7026, account.id, "fleet-a", "pod-1", @linux_resources)
      {:ok, _} = Claims.attempt(7027, account.id, "fleet-a", "pod-2", @linux_resources)
      :ok = mark_running!(7026, "runner-1")
      :ok = mark_running!(7027, "runner-2")

      assert {:mismatch, %{workflow_job_id: 7026, requeued: false, handed_to: "pod-2"}} =
               Claims.record_execution("runner-1", 7027, account.id)

      assert Claims.counts_per_account() == %{account.id => 2}

      idle = Repo.one!(from(c in Claim, where: c.pod_name == "pod-2"))
      assert idle.workflow_job_id == 7026
      assert idle.executed_workflow_job_id == nil

      displaced = Repo.get!(WorkflowJob, 7026)
      assert displaced.status == "running"
      assert displaced.pod_name == "pod-2"
      assert displaced.runner_name == "runner-2"

      executed = Repo.get!(WorkflowJob, 7027)
      assert executed.status == "running"
      assert executed.pod_name == "pod-1"
      assert executed.runner_name == "runner-1"

      assert :matched = Claims.record_execution("runner-2", 7026, account.id)
    end

    # A displaced job that already finished has nothing to hand over, and
    # the idle claim keeps the job it named.
    test "hands nothing over when the displaced job's row moved on" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7034))
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7035))
      {:ok, _} = Claims.attempt(7034, account.id, "fleet-a", "pod-1", @linux_resources)
      {:ok, _} = Claims.attempt(7035, account.id, "fleet-a", "pod-2", @linux_resources)
      :ok = mark_running!(7034, "runner-1")
      :ok = mark_running!(7035, "runner-2")
      :ok = WorkflowJobs.record_completed(lifecycle_attrs(account, 7034), "cancelled", DateTime.utc_now())

      assert {:mismatch, displaced} = Claims.record_execution("runner-1", 7035, account.id)
      assert displaced == %{workflow_job_id: 7034, requeued: false}

      assert Repo.one!(from(c in Claim, where: c.pod_name == "pod-2")).workflow_job_id == 7035
      assert Repo.get!(WorkflowJob, 7035).pod_name == "pod-1"
    end

    # The row can be `queued` under a stale claim when it arrived after
    # that claim was taken, so the stale claim's handle is not on it.
    test "starts the executed job when a stale claim names it but never moved its row" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7036))
      {:ok, _} = Claims.attempt(7036, account.id, "fleet-a", "pod-1", @linux_resources)
      {:ok, _} = Claims.attempt(7037, account.id, "fleet-a", "pod-2", @linux_resources)
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7037))
      :ok = mark_running!(7036, "runner-1")

      assert {:mismatch, _displaced} = Claims.record_execution("runner-1", 7037, account.id)

      executed = Repo.get!(WorkflowJob, 7037)
      assert executed.status == "running"
      assert executed.pod_name == "pod-1"
    end

    # A runner only takes jobs carrying its own labels, and a fleet is
    # one label set.
    test "re-queues the displaced job when the idle runner belongs to another fleet" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7028))
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7029))
      {:ok, _} = Claims.attempt(7028, account.id, "fleet-a", "pod-1", @linux_resources)
      {:ok, _} = Claims.attempt(7029, account.id, "fleet-b", "pod-2", @linux_resources)
      :ok = mark_running!(7028, "runner-1")
      :ok = mark_running!(7029, "runner-2")

      assert {:mismatch, %{workflow_job_id: 7028, requeued: true}} =
               Claims.record_execution("runner-1", 7029, account.id)

      assert Repo.get!(WorkflowJob, 7028).status == "queued"
      assert Repo.one!(from(c in Claim, where: c.pod_name == "pod-2")).workflow_job_id == 7029
    end

    # Before the mint lands, the claim's own promotion is keyed on the job
    # it names, so moving it to another job would strand it in `claimed`.
    test "re-queues the displaced job when the other claim has not minted its runner yet" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7032))
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7033))
      {:ok, _} = Claims.attempt(7032, account.id, "fleet-a", "pod-1", @linux_resources)
      {:ok, _} = Claims.attempt(7033, account.id, "fleet-a", "pod-2", @linux_resources)
      :ok = mark_running!(7032, "runner-1")

      assert {:mismatch, %{workflow_job_id: 7032, requeued: true}} =
               Claims.record_execution("runner-1", 7033, account.id)

      assert Repo.one!(from(c in Claim, where: c.pod_name == "pod-2")).workflow_job_id == 7033
    end

    # The failure the transaction closes. Committed separately, a re-queue
    # that fails after the detach leaves the job attached to no claim yet
    # still `running` — and unrepairable, because the redelivery reads a
    # claim that no longer names the job and so reports nothing to hand
    # back. Rolling the detach back with it keeps the job on the claim,
    # where the redelivery can still find and re-queue it.
    test "rolls the detach back when the displaced job's re-queue fails" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7005))
      {:ok, _} = Claims.attempt(7005, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(7005, "runner-crash")

      Mimic.stub(WorkflowJobs, :requeue_by_handle, fn _id, _handle, _reason ->
        raise "lifecycle write failed"
      end)

      assert_raise RuntimeError, fn -> Claims.record_execution("runner-crash", 7096, account.id) end

      assert Repo.one(from(c in Claim, where: c.pod_name == "pod-1")).workflow_job_id == 7005
      assert Repo.one(from(c in Claim, where: c.pod_name == "pod-1")).executed_workflow_job_id == nil
      assert Repo.get!(WorkflowJob, 7005).status == "running"
    end

    # The other half of the same guarantee: with the claim still naming the
    # job, GitHub's redelivery lands both halves once the write recovers.
    test "a redelivery after a failed re-queue still hands the job back" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7007))
      {:ok, _} = Claims.attempt(7007, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(7007, "runner-retry")

      assert {:mismatch, %{workflow_job_id: 7007, requeued: true}} =
               Claims.record_execution("runner-retry", 7094, account.id)

      assert Repo.get!(WorkflowJob, 7007).status == "queued"
    end

    # A job another Pod re-claimed carries a newer handle, so the re-queue
    # misses the guard and leaves the live claim's row alone.
    test "reports requeued: false when the displaced job moved on" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7006))
      {:ok, _} = Claims.attempt(7006, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(7006, "runner-late")

      :ok = WorkflowJobs.requeue(7006)
      :ok = WorkflowJobs.transition_claimed(7006, "pod-2", DateTime.utc_now())

      assert {:mismatch, %{workflow_job_id: 7006, requeued: false}} =
               Claims.record_execution("runner-late", 7095, account.id)

      assert Repo.get!(WorkflowJob, 7006).status == "claimed"
    end

    test "lets another pod claim the displaced job immediately" do
      account = pro_account_fixture()
      {:ok, _} = Claims.attempt(7003, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(7003, "runner-b")

      assert {:mismatch, _displaced} = Claims.record_execution("runner-b", 7098, account.id)

      assert {:ok, %Claim{pod_name: "pod-2"}} =
               Claims.attempt(7003, account.id, "fleet-a", "pod-2", @linux_resources)
    end

    # A redelivery has nothing to hand back, and needs nothing: the first
    # delivery could not have detached the job without also re-queueing it.
    # This is what makes it safe for a later step in the webhook handler to
    # fail after `record_execution/3` has committed.
    test "reports no displaced job on a redelivery, which is already queued" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7004))
      {:ok, _} = Claims.attempt(7004, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(7004, "runner-b")

      assert {:mismatch, %{workflow_job_id: 7004}} = Claims.record_execution("runner-b", 7097, account.id)
      assert {:mismatch, nil} = Claims.record_execution("runner-b", 7097, account.id)

      assert Repo.one(from(c in Claim, where: c.pod_name == "pod-1")).executed_workflow_job_id == 7097
      assert Repo.get!(WorkflowJob, 7004).status == "queued"
    end

    # A `runner_name` is only probabilistically unique: the mint truncates
    # a long service-account prefix, so a stale claim and a live one can
    # carry the same one. Writing by name would detach the job from both
    # while re-queueing only the one this call selected, stranding the
    # other detached from any claim with its lifecycle row still `running`.
    test "detaches only the claim it selected when a runner_name collides" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7010))
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7011))
      {:ok, _} = Claims.attempt(7010, account.id, "fleet-a", "pod-1", @linux_resources)
      {:ok, _} = Claims.attempt(7011, account.id, "fleet-a", "pod-2", @linux_resources)
      :ok = mark_running!(7010, "runner-collide")
      :ok = mark_running!(7011, "runner-collide")

      assert {:mismatch, %{workflow_job_id: selected, requeued: true}} =
               Claims.record_execution("runner-collide", 7099, account.id)

      untouched = Enum.find([7010, 7011], &(&1 != selected))

      # The selected claim gave its job up; the colliding one kept both
      # halves of its binding, so its job is still owned and recoverable.
      assert Repo.get!(WorkflowJob, selected).status == "queued"
      assert Repo.get!(WorkflowJob, untouched).status == "running"

      claims = Repo.all(from(c in Claim, select: {c.workflow_job_id, c.executed_workflow_job_id}))
      assert Enum.sort(claims) == Enum.sort([{nil, 7099}, {untouched, nil}])
    end

    test "reports :unknown_runner when no live claim carries the runner_name" do
      account = pro_account_fixture()
      assert :unknown_runner = Claims.record_execution("ghost-runner", 7100, account.id)
    end

    test "is a no-op for an empty runner_name" do
      account = pro_account_fixture()
      assert :unknown_runner = Claims.record_execution("", 7101, account.id)
    end

    test "never binds a colliding runner_name belonging to another account" do
      victim = pro_account_fixture()
      attacker = pro_account_fixture()
      {:ok, _} = Claims.attempt(7200, victim.id, "fleet-a", "victim-pod", @linux_resources)
      :ok = mark_running!(7200, "shared-name")

      assert :unknown_runner = Claims.record_execution("shared-name", 7299, attacker.id)
      assert Repo.one(from(c in Claim, where: c.workflow_job_id == ^7200)).executed_workflow_job_id == nil
    end
  end

  describe "by_workflow_job_id/1" do
    test "resolves the live claim for a workflow_job_id" do
      account = pro_account_fixture()

      {:ok, _} =
        Claims.attempt(6201, account.id, "fleet-a", "pod-1", %{
          platform: :linux,
          vcpus: 4,
          memory_gb: 8
        })

      :ok = mark_running!(6201, "runner-x")

      assert {:ok,
              %{
                workflow_job_id: 6201,
                account_id: account_id,
                fleet_name: "fleet-a",
                pod_name: "pod-1"
              }} = Claims.by_workflow_job_id(6201)

      assert account_id == account.id
    end

    test "returns :error when no live claim exists for the workflow_job_id" do
      assert Claims.by_workflow_job_id(9_999_999) == :error
    end
  end

  describe "release_completed/1" do
    defp completion_fixture(workflow_job_id, account) do
      Repo.insert_all(JobCompletion, [
        %{
          workflow_job_id: workflow_job_id,
          account_id: account.id,
          conclusion: "success",
          completed_at: DateTime.truncate(DateTime.utc_now(), :second),
          inserted_at: DateTime.truncate(DateTime.utc_now(), :second),
          updated_at: DateTime.truncate(DateTime.utc_now(), :second)
        }
      ])
    end

    defp backdate_claim(workflow_job_id, seconds) do
      Repo.update_all(
        from(c in Claim, where: c.workflow_job_id == ^workflow_job_id),
        set: [claimed_at: DateTime.add(DateTime.utc_now(), -seconds, :second)]
      )
    end

    defp backdate_claim_by_pod(pod_name, seconds) do
      Repo.update_all(
        from(c in Claim, where: c.pod_name == ^pod_name),
        set: [claimed_at: DateTime.add(DateTime.utc_now(), -seconds, :second)]
      )
    end

    # The leak this exists for: the completion webhook recorded the job as
    # finished but the claim survived, so the slot stayed consumed. It sits
    # in `running`, which the time-based sweep must never touch, and its
    # ClickHouse row has already left `status = 'running'`, so the orphan
    # worker's scan cannot see it either.
    test "releases a running claim whose runner's job has a recorded completion" do
      account = pro_account_fixture()

      assert {:ok, _} = Claims.attempt(7001, account.id, "fleet-a", "pod-1", @linux_resources)
      assert :ok = mark_running!(7001, "runner-1")
      assert :matched = Claims.record_execution("runner-1", 7001, account.id)
      completion_fixture(7001, account)
      backdate_claim(7001, 600)

      assert Claims.release_completed(DateTime.add(DateTime.utc_now(), -300, :second)) == 1
      refute Repo.exists?(from(c in Claim, where: c.workflow_job_id == 7001))
    end

    # The runner shuffle from the other side. Pod B was minted for J1, but
    # GitHub ran J1 on pod A's runner. J1's completion says nothing about B's
    # runner: it registered after its VM booted, so it is still idle inside
    # its 300 s timeout when the claim passes the sweep's 300 s threshold,
    # and GitHub then hands it J2. Releasing B's claim here left B running J2
    # with nothing charging its slot.
    test "leaves a claim whose claimed job completed on another runner" do
      account = pro_account_fixture()

      assert {:ok, _} = Claims.attempt(7012, account.id, "fleet-a", "pod-a", @linux_resources)
      assert :ok = mark_running!(7012, "runner-a")
      assert {:ok, _} = Claims.attempt(7011, account.id, "fleet-a", "pod-b", @linux_resources)
      assert :ok = mark_running!(7011, "runner-b")

      assert %{released: 1} = Claims.complete_by_runner_name("runner-a", account.id, 7011)
      completion_fixture(7011, account)
      backdate_claim_by_pod("pod-b", 330)

      assert Claims.release_completed(DateTime.add(DateTime.utc_now(), -300, :second)) == 0
      assert {:mismatch, _displaced} = Claims.record_execution("runner-b", 7012, account.id)
      assert Map.get(Claims.counts_per_account(), account.id) == 1
    end

    # The discriminator has to be the completion row, not age. A long build
    # legitimately holds its slot for hours, and reaping it would push the
    # account over its cap while a runner is still working.
    test "leaves a running claim with no recorded completion" do
      account = pro_account_fixture()

      assert {:ok, _} = Claims.attempt(7002, account.id, "fleet-a", "pod-1", @linux_resources)
      assert :ok = mark_running!(7002, "runner-1")
      backdate_claim(7002, 86_400)

      assert Claims.release_completed(DateTime.add(DateTime.utc_now(), -300, :second)) == 0
      assert Repo.exists?(from(c in Claim, where: c.workflow_job_id == 7002))
    end

    # The threshold only avoids racing the webhook's own release between
    # the completion insert and the delete. It is not the staleness signal.
    test "leaves a freshly claimed row inside the grace window" do
      account = pro_account_fixture()

      assert {:ok, _} = Claims.attempt(7003, account.id, "fleet-a", "pod-1", @linux_resources)
      assert :ok = mark_running!(7003, "runner-1")
      assert :matched = Claims.record_execution("runner-1", 7003, account.id)
      completion_fixture(7003, account)

      assert Claims.release_completed(DateTime.add(DateTime.utc_now(), -300, :second)) == 0
      assert Repo.exists?(from(c in Claim, where: c.workflow_job_id == 7003))
    end

    test "releases every stale claim and frees the account's capacity" do
      account = pro_account_fixture()

      for id <- [7101, 7102, 7103] do
        assert {:ok, _} = Claims.attempt(id, account.id, "fleet-a", "pod-#{id}", @linux_resources)
        assert :ok = mark_running!(id, "runner-#{id}")
        assert :matched = Claims.record_execution("runner-#{id}", id, account.id)
        completion_fixture(id, account)
        backdate_claim(id, 600)
      end

      assert {:ok, _} = Claims.attempt(7104, account.id, "fleet-a", "pod-live", @linux_resources)

      assert Claims.release_completed(DateTime.add(DateTime.utc_now(), -300, :second)) == 3

      remaining = Repo.all(from(c in Claim, select: c.workflow_job_id))
      assert remaining == [7104]
    end

    # The trap this nearly walked into. GitHub hands a queued job to any
    # label-eligible runner, so the Pod that claimed job A is frequently
    # executing job B. Releasing on A's completion alone would delete a
    # live runner's reservation mid-job and push the account over cap.
    # Production had two claims in exactly this shape.
    test "leaves a claim whose runner is executing an unfinished job" do
      account = pro_account_fixture()

      assert {:ok, _} = Claims.attempt(7201, account.id, "fleet-a", "pod-1", @linux_resources)
      assert :ok = mark_running!(7201, "runner-busy")
      assert {:mismatch, _displaced} = Claims.record_execution("runner-busy", 7299, account.id)

      # The CLAIMED job finished — it went back to the queue and ran
      # elsewhere. The job this runner actually took has not.
      completion_fixture(7201, account)
      backdate_claim_by_pod("pod-1", 86_400)

      assert Claims.release_completed(DateTime.add(DateTime.utc_now(), -300, :second)) == 0
      assert Repo.exists?(from(c in Claim, where: c.pod_name == "pod-1"))
    end

    # Once the executed job finishes the runner has nothing left and the
    # slot is genuinely leaked, so it must be reclaimed — the displaced job
    # the claim no longer names cannot hold it open.
    test "releases a displaced claim once the executed job is complete" do
      account = pro_account_fixture()

      assert {:ok, _} = Claims.attempt(7202, account.id, "fleet-a", "pod-1", @linux_resources)
      assert :ok = mark_running!(7202, "runner-done")
      assert {:mismatch, _displaced} = Claims.record_execution("runner-done", 7298, account.id)

      completion_fixture(7298, account)
      backdate_claim_by_pod("pod-1", 600)

      assert Claims.release_completed(DateTime.add(DateTime.utc_now(), -300, :second)) == 1
      refute Repo.exists?(from(c in Claim, where: c.pod_name == "pod-1"))
    end

    test "is a no-op when nothing is held past a completion" do
      assert Claims.release_completed(DateTime.utc_now()) == 0
    end
  end

  describe "release_pod_missing/2" do
    # The stale-delete race Codex flagged: between selection and delete,
    # another path can release the row and the Pod's name be reused by a
    # fresh claim. Deleting by name alone would drop that fresh claim and
    # free capacity a running job is using.
    test "does not delete a claim that was re-claimed after selection" do
      account = pro_account_fixture()
      handle = DateTime.add(DateTime.utc_now(), -600, :second)

      assert {:ok, _} = Claims.attempt(7401, account.id, "fleet-a", "pod-1", @linux_resources)

      Repo.update_all(
        from(c in Claim, where: c.workflow_job_id == 7401),
        set: [pod_missing_since: handle]
      )

      # Simulate the row being released and the job re-claimed by a live
      # Pod, which clears the absence stamp.
      Repo.update_all(
        from(c in Claim, where: c.workflow_job_id == 7401),
        set: [pod_missing_since: nil]
      )

      assert {:error, :stale_claim} = Claims.release_pod_missing("pod-1", handle)
      assert Repo.exists?(from(c in Claim, where: c.workflow_job_id == 7401))
    end

    test "deletes when the handle still matches" do
      account = pro_account_fixture()
      handle = DateTime.add(DateTime.utc_now(), -600, :second)

      assert {:ok, _} = Claims.attempt(7402, account.id, "fleet-a", "pod-1", @linux_resources)

      Repo.update_all(
        from(c in Claim, where: c.workflow_job_id == 7402),
        set: [pod_missing_since: handle]
      )

      assert :ok = Claims.release_pod_missing("pod-1", handle)
      refute Repo.exists?(from(c in Claim, where: c.workflow_job_id == 7402))
    end

    test "re-queues the job when the row still belongs to the vanished Pod" do
      account = pro_account_fixture()
      handle = DateTime.add(DateTime.utc_now(), -600, :second)
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7403))

      assert {:ok, _} = Claims.attempt(7403, account.id, "fleet-a", "pod-1", @linux_resources)
      Repo.update_all(from(c in Claim, where: c.workflow_job_id == 7403), set: [pod_missing_since: handle])

      assert :ok = Claims.release_pod_missing("pod-1", handle)
      assert Repo.get!(WorkflowJob, 7403).status == "queued"
    end

    # The same door `release/2` closes, reached from the other side. This
    # Pod vanishing says nothing about the Pod GitHub actually placed the
    # job on, so re-queueing here would send a job that is burning CPU
    # back through dispatch.
    test "does not re-queue a job running under another Pod's handle" do
      account = pro_account_fixture()
      handle = DateTime.add(DateTime.utc_now(), -600, :second)
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7404))
      :ok = WorkflowJobs.transition_executing(7404, "runner-elsewhere", "pod-elsewhere")

      assert {:ok, _} = Claims.attempt(7404, account.id, "fleet-a", "pod-late", @linux_resources)
      Repo.update_all(from(c in Claim, where: c.workflow_job_id == 7404), set: [pod_missing_since: handle])

      assert :ok = Claims.release_pod_missing("pod-late", handle)

      row = Repo.get!(WorkflowJob, 7404)
      assert row.status == "running"
      assert row.pod_name == "pod-elsewhere"
      assert Claims.counts_per_account() == %{}
    end
  end

  describe "workflow_job lifecycle transitions" do
    defp lifecycle_attrs(account, workflow_job_id) do
      %{
        workflow_job_id: workflow_job_id,
        account_id: account.id,
        fleet_name: "fleet-a",
        platform: "linux",
        vcpus: 1,
        memory_gb: 1,
        repository: "acme/cli"
      }
    end

    defp lifecycle_row!(workflow_job_id), do: Repo.get!(WorkflowJob, workflow_job_id)

    test "the stale sweep releases only claims still waiting for mint at deletion" do
      account = pro_account_fixture()

      for id <- [7550, 7551] do
        :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, id))
        {:ok, _} = Claims.attempt(id, account.id, "fleet-a", "pod-#{id}", @linux_resources)
      end

      candidates = Claims.list_stale(DateTime.add(DateTime.utc_now(), 60))

      expect(Claims, :list_stale, fn _ ->
        :ok = mark_running!(7550, "late-runner")
        candidates
      end)

      assert :ok = StaleClaimsWorker.perform(%Oban.Job{})
      assert lifecycle_row!(7550).status == "running"
      assert lifecycle_row!(7551).status == "queued"
      assert Claims.counts_per_account() == %{account.id => 1}
    end

    test "attempt/5 transitions the lifecycle row queued → claimed in the claim transaction" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7500))

      assert {:ok, claim} = Claims.attempt(7500, account.id, "fleet-a", "pod-1", @linux_resources)

      row = lifecycle_row!(7500)
      assert row.status == "claimed"
      assert row.pod_name == "pod-1"
      assert DateTime.compare(row.claimed_at, claim.claimed_at) == :eq
    end

    test "attempt/5 still claims when no lifecycle row exists" do
      account = pro_account_fixture()

      assert {:ok, _} = Claims.attempt(7501, account.id, "fleet-a", "pod-1", @linux_resources)
      assert Repo.get(WorkflowJob, 7501) == nil
    end

    test "a rejected attempt rolls the lifecycle transition back" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7502))

      assert {:error, {:concurrency_limit_reached, _}} =
               Claims.attempt(7502, account.id, "fleet-a", "pod-1", %{
                 platform: :linux,
                 vcpus: 1_000_000,
                 memory_gb: 1
               })

      assert lifecycle_row!(7502).status == "queued"
    end

    test "attempt/5 leaves a terminal lifecycle row alone" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.record_completed(lifecycle_attrs(account, 7503), "success", DateTime.utc_now())

      assert {:ok, _} = Claims.attempt(7503, account.id, "fleet-a", "pod-1", @linux_resources)
      assert lifecycle_row!(7503).status == "completed"
    end

    test "mark_running/2 transitions the lifecycle row claimed → running" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7510))
      assert {:ok, _} = Claims.attempt(7510, account.id, "fleet-a", "pod-1", @linux_resources)

      assert :ok = mark_running!(7510, "runner-x")

      row = lifecycle_row!(7510)
      assert row.status == "running"
      assert row.runner_name == "runner-x"
    end

    test "release/2 re-queues the lifecycle row with the claim delete" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7520))
      assert {:ok, claim} = Claims.attempt(7520, account.id, "fleet-a", "pod-1", @linux_resources)

      assert :ok = Claims.release(7520, claim.claimed_at)

      row = lifecycle_row!(7520)
      assert row.status == "queued"
      assert row.pod_name == nil
    end

    test "a stale release/2 leaves the lifecycle row alone" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7521))
      assert {:ok, _} = Claims.attempt(7521, account.id, "fleet-a", "pod-1", @linux_resources)

      assert {:error, :stale_claim} = Claims.release(7521, DateTime.add(DateTime.utc_now(), -3_600, :second))
      assert lifecycle_row!(7521).status == "claimed"
    end

    test "release/2 racing a completion leaves the terminal lifecycle state" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7522))
      assert {:ok, claim} = Claims.attempt(7522, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = WorkflowJobs.record_completed(lifecycle_attrs(account, 7522), "success", DateTime.utc_now())

      assert :ok = Claims.release(7522, claim.claimed_at)
      assert lifecycle_row!(7522).status == "completed"
    end

    test "release_pod_missing/2 re-queues the lifecycle row with the claim delete" do
      account = pro_account_fixture()
      handle = DateTime.add(DateTime.utc_now(), -600, :second)
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7530))
      assert {:ok, _} = Claims.attempt(7530, account.id, "fleet-a", "pod-1", @linux_resources)

      Repo.update_all(
        from(c in Claim, where: c.workflow_job_id == 7530),
        set: [pod_missing_since: handle]
      )

      assert :ok = Claims.release_pod_missing("pod-1", handle)
      assert lifecycle_row!(7530).status == "queued"
    end

    test "attempt/6 records the claiming runner's site on the claim and the lifecycle row" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7540))

      assert {:ok, claim} = Claims.attempt(7540, account.id, "fleet-a", "pod-1", @linux_resources, "larch")

      assert claim.site == "larch"
      assert Repo.get!(Claim, "pod-1").site == "larch"
      assert lifecycle_row!(7540).site == "larch"
    end

    test "release/2 clears the site, so the next claim decides it again" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7541))
      assert {:ok, claim} = Claims.attempt(7541, account.id, "fleet-a", "pod-1", @linux_resources, "larch")

      assert :ok = Claims.release(7541, claim.claimed_at)
      assert lifecycle_row!(7541).site == nil

      assert {:ok, _} = Claims.attempt(7541, account.id, "fleet-a", "pod-2", @linux_resources, "ber1")
      assert lifecycle_row!(7541).site == "ber1"
    end

    test "a job GitHub places on the runner takes the runner's site" do
      account = pro_account_fixture()
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7542))
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7543))
      assert {:ok, _} = Claims.attempt(7542, account.id, "fleet-a", "pod-1", @linux_resources, "larch")
      :ok = mark_running!(7542, "runner-larch")

      assert {:mismatch, _displaced} = Claims.record_execution("runner-larch", 7543, account.id)

      executed = lifecycle_row!(7543)
      assert executed.status == "running"
      assert executed.site == "larch"
      assert lifecycle_row!(7542).site == nil
    end

    test "release_pod_missing/2 frees a displaced claim without a job to re-queue" do
      account = pro_account_fixture()
      handle = DateTime.add(DateTime.utc_now(), -600, :second)
      :ok = WorkflowJobs.upsert_queued(lifecycle_attrs(account, 7531))
      assert {:ok, _} = Claims.attempt(7531, account.id, "fleet-a", "pod-1", @linux_resources)
      :ok = mark_running!(7531, "runner-displaced")

      # GitHub ran a sibling's job here, which handed 7531 back to the queue
      # and left the Pod holding the slot for 7599 alone.
      assert {:mismatch, _displaced} = Claims.record_execution("runner-displaced", 7599, account.id)

      Repo.update_all(
        from(c in Claim, where: c.pod_name == "pod-1"),
        set: [pod_missing_since: handle]
      )

      assert :ok = Claims.release_pod_missing("pod-1", handle)
      refute Repo.exists?(from(c in Claim, where: c.pod_name == "pod-1"))
    end
  end

  # Production threads the caller's own claim handle into `mark_running/3`;
  # these tests only need "promote the claim that exists", so they read it
  # back. The guard itself is covered in the `mark_running/3` describe.
  defp mark_running!(workflow_job_id, runner_name) do
    claim = Repo.one!(from(c in Claim, where: c.workflow_job_id == ^workflow_job_id))
    Claims.mark_running(workflow_job_id, runner_name, claim.claimed_at)
  end

  # The paid plans' limits, which these tests' resource figures assume.
  # A paid account whose macOS limit is two baseline guests (16 vCPU / 48 GB),
  # small enough for the tests to fill.
  defp pro_account_fixture do
    account = account_fixture()
    Tuist.Runners.Concurrency.raise_to_plan_defaults(account, :pro)

    ConcurrencyLimit
    |> where([l], l.account_id == ^account.id and l.platform == :macos)
    |> Repo.update_all(set: [vcpus: 16, memory_gb: 48])

    account
  end
end
