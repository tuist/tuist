defmodule Tuist.Runners.PromExPluginTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.BillingFixtures

  alias Tuist.Kubernetes.Client, as: K8sClient
  alias Tuist.Repo
  alias Tuist.Runners.AirShare
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.Claims
  alias Tuist.Runners.ConcurrencyLimit
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.PromExPlugin
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.Telemetry
  alias Tuist.Runners.Workers.FlushJobTransitionEventsWorker

  setup do
    handler_id = make_ref()

    on_exit(fn -> :telemetry.detach(handler_id) end)

    {:ok, handler_id: handler_id}
  end

  defp attach_collector(handler_id, event_name) do
    test_pid = self()

    :ok =
      :telemetry.attach(
        handler_id,
        event_name,
        fn name, measurements, metadata, _config ->
          send(test_pid, {:telemetry_event, name, measurements, metadata})
        end,
        nil
      )
  end

  defp stub_pool_list(fleets) when is_list(fleets) do
    items =
      Enum.map(fleets, fn name ->
        %{
          "metadata" => %{"name" => name},
          "spec" => %{"replicas" => 0, "dispatchLabel" => name},
          "status" => %{"observedReplicas" => 0}
        }
      end)

    Mimic.stub(K8sClient, :list_runner_pools, fn _ns -> {:ok, items} end)
  end

  describe "execute_queue_length_telemetry_event/0" do
    test "emits per-fleet queue length gauges", %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_queue_length())
      stub_pool_list(["fleet-poll"])

      account = pro_account_fixture()

      :ok =
        Jobs.enqueue(%{
          workflow_job_id: 999_001,
          account_id: account.id,
          fleet_name: "fleet-poll",
          repository: "acme/cli",
          workflow_run_id: 9001,
          run_attempt: 1,
          job_name: "build",
          head_branch: "main",
          head_sha: "deadbeef"
        })

      PromExPlugin.execute_queue_length_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length], %{count: 1}, %{fleet: "fleet-poll"}},
                     500
    end

    test "drains to zero for fleets with no remaining queued rows", %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_queue_length())

      # Fleet is declared in the cluster but has no queued rows in
      # Postgres. Without the drain-to-zero path, `last_value`
      # would keep whatever the last non-zero sample was; this
      # asserts we emit an explicit `0` instead.
      stub_pool_list(["fleet-empty"])

      PromExPlugin.execute_queue_length_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length], %{count: 0}, %{fleet: "fleet-empty"}},
                     500
    end

    test "reports the age of the oldest queued job", %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_queue_length())
      stub_pool_list(["fleet-age"])

      account = pro_account_fixture()

      # Relative to now, not fixed dates: the poll only scans back
      # `@queue_lookback_days`, so absolute timestamps would age out of
      # the window and silently drop the expected count.
      now = DateTime.utc_now()
      oldest_enqueued_at = DateTime.add(now, -4 * 60 * 60, :second)
      newer_enqueued_at = DateTime.add(now, -30 * 60, :second)

      # Two queued jobs on one fleet: the gauge tracks the oldest.
      for {id, enqueued_at} <- [
            {999_010, oldest_enqueued_at},
            {999_011, newer_enqueued_at}
          ] do
        :ok =
          Jobs.enqueue(%{
            workflow_job_id: id,
            account_id: account.id,
            fleet_name: "fleet-age",
            repository: "acme/cli",
            workflow_run_id: 9010,
            run_attempt: 1,
            job_name: "build",
            head_branch: "main",
            head_sha: "deadbeef",
            enqueued_at: enqueued_at
          })
      end

      PromExPlugin.execute_queue_length_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length],
                      %{count: 2, oldest_age_seconds: oldest_age_seconds}, %{fleet: "fleet-age"}},
                     500

      assert_in_delta oldest_age_seconds, 4 * 60 * 60, 60
    end

    # The queue-age alert fires on this measurement, and a queue parked
    # at an account's concurrency limit is the system working, not a
    # fault: dispatch declines those jobs on purpose and the autoscaler
    # declines to grow for them. Paging on it is paging on a design
    # decision, so the age the alert reads has to exclude them.
    test "reports zero dispatchable age when the whole queue is at the account's limit",
         %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_queue_length())
      stub_pool_list(["linux-capped"])

      account = pro_account_fixture()
      now = DateTime.utc_now()

      # Fills the default 32 vCPU / 64 GB Linux budget exactly, so no
      # job of the fleet's 2/8 shape has headroom left.
      assert {:ok, _} =
               Claims.attempt(999_100, account.id, "linux-capped", "pod-cap", %{
                 platform: :linux,
                 vcpus: 32,
                 memory_gb: 64
               })

      :ok =
        Jobs.enqueue(%{
          workflow_job_id: 999_101,
          account_id: account.id,
          fleet_name: "linux-capped",
          repository: "acme/cli",
          workflow_run_id: 9011,
          run_attempt: 1,
          job_name: "build",
          head_branch: "main",
          head_sha: "deadbeef",
          enqueued_at: DateTime.add(now, -2 * 60 * 60, :second)
        })

      PromExPlugin.execute_queue_length_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length],
                      %{
                        count: 1,
                        oldest_age_seconds: oldest_age_seconds,
                        oldest_dispatchable_age_seconds: 0
                      }, %{fleet: "linux-capped"}},
                     500

      # Depth and raw age still report the truth; only the alert's
      # measurement excludes the withheld work.
      assert_in_delta oldest_age_seconds, 2 * 60 * 60, 60
    end

    test "reports the oldest dispatchable age when the account has headroom",
         %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_queue_length())
      stub_pool_list(["linux-headroom"])

      account = pro_account_fixture()
      now = DateTime.utc_now()

      :ok =
        Jobs.enqueue(%{
          workflow_job_id: 999_110,
          account_id: account.id,
          fleet_name: "linux-headroom",
          repository: "acme/cli",
          workflow_run_id: 9012,
          run_attempt: 1,
          job_name: "build",
          head_branch: "main",
          head_sha: "deadbeef",
          enqueued_at: DateTime.add(now, -90 * 60, :second)
        })

      PromExPlugin.execute_queue_length_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length],
                      %{oldest_dispatchable_age_seconds: dispatchable}, %{fleet: "linux-headroom"}},
                     500

      assert_in_delta dispatchable, 90 * 60, 60
    end

    # A capped account must not mask a second account whose work the
    # fleet genuinely is not serving — that is the stall the alert exists
    # for, and it can happen while someone else sits at their limit.
    test "tracks an uncapped account's wait while another account is capped",
         %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_queue_length())
      stub_pool_list(["linux-mixed"])

      capped = pro_account_fixture()
      served = pro_account_fixture()
      now = DateTime.utc_now()

      assert {:ok, _} =
               Claims.attempt(999_120, capped.id, "linux-mixed", "pod-cap", %{
                 platform: :linux,
                 vcpus: 32,
                 memory_gb: 64
               })

      for {id, account_id, minutes} <- [
            {999_121, capped.id, 240},
            {999_122, served.id, 45}
          ] do
        :ok =
          Jobs.enqueue(%{
            workflow_job_id: id,
            account_id: account_id,
            fleet_name: "linux-mixed",
            repository: "acme/cli",
            workflow_run_id: 9013,
            run_attempt: 1,
            job_name: "build",
            head_branch: "main",
            head_sha: "deadbeef",
            enqueued_at: DateTime.add(now, -minutes * 60, :second)
          })
      end

      PromExPlugin.execute_queue_length_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length],
                      %{
                        count: 2,
                        oldest_age_seconds: oldest_age_seconds,
                        oldest_dispatchable_age_seconds: dispatchable
                      }, %{fleet: "linux-mixed"}},
                     500

      assert_in_delta oldest_age_seconds, 240 * 60, 60
      assert_in_delta dispatchable, 45 * 60, 60
    end

    # A missing concurrency-limit row is not a cap, it is a broken
    # invariant: Claims.attempt/5 fails it as :concurrency_limit_missing,
    # so NOTHING for that account can be dispatched. Filtering it out like
    # a capped account would hide a total dispatch failure behind a zero.
    test "keeps a missing concurrency limit visible instead of filtering it out",
         %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_queue_length())
      stub_pool_list(["linux-nolimit"])

      account = pro_account_fixture()
      Repo.delete_all(from(limit in ConcurrencyLimit, where: limit.account_id == ^account.id))
      now = DateTime.utc_now()

      :ok =
        Jobs.enqueue(%{
          workflow_job_id: 999_130,
          account_id: account.id,
          fleet_name: "linux-nolimit",
          repository: "acme/cli",
          workflow_run_id: 9014,
          run_attempt: 1,
          job_name: "build",
          head_branch: "main",
          head_sha: "deadbeef",
          enqueued_at: DateTime.add(now, -3 * 60 * 60, :second)
        })

      PromExPlugin.execute_queue_length_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length],
                      %{oldest_dispatchable_age_seconds: dispatchable}, %{fleet: "linux-nolimit"}},
                     500

      assert_in_delta dispatchable, 3 * 60 * 60, 60
    end

    # A free account past its allowance is refused at every claim, so its
    # queued jobs wait on the account, not on the fleet, as a capped
    # account's do. Another account's wait on the same fleet stays visible.
    test "leaves out an account whose free allowance is spent", %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_queue_length())
      stub_pool_list(["linux-allowance"])

      spent = account_fixture()
      paid = pro_account_fixture()
      Mimic.stub(Allowance, :exhausted?, fn account -> account.id == spent.id end)

      enqueue_waiting("linux-allowance", [{999_150, spent.id, 240}, {999_151, paid.id, 45}])

      PromExPlugin.execute_queue_length_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length],
                      %{count: 2, oldest_dispatchable_age_seconds: dispatchable}, %{fleet: "linux-allowance"}},
                     500

      assert_in_delta dispatchable, 45 * 60, 60
    end

    test "leaves out Air accounts once Air accounts hold their share of the fleet",
         %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_queue_length())
      stub_pool_list(["linux-air-full"])

      air = account_fixture()
      paid = pro_account_fixture()
      subscription_fixture(account_id: paid.id, plan: :pro)
      Mimic.stub(AirShare, :remaining_jobs, fn _resources -> 0 end)

      enqueue_waiting("linux-air-full", [{999_160, air.id, 240}, {999_161, paid.id, 45}])

      PromExPlugin.execute_queue_length_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length],
                      %{oldest_dispatchable_age_seconds: dispatchable}, %{fleet: "linux-air-full"}},
                     500

      assert_in_delta dispatchable, 45 * 60, 60
    end

    test "keeps an Air account's wait while the Air share has room", %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_queue_length())
      stub_pool_list(["linux-air-room"])

      air = account_fixture()
      Mimic.stub(AirShare, :remaining_jobs, fn _resources -> 2 end)

      enqueue_waiting("linux-air-room", [{999_170, air.id, 240}])

      PromExPlugin.execute_queue_length_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length],
                      %{oldest_dispatchable_age_seconds: dispatchable}, %{fleet: "linux-air-room"}},
                     500

      assert_in_delta dispatchable, 240 * 60, 60
    end

    # One account queued on two fleets must resolve identically on both;
    # the limits and usage behind that decision are read once for the
    # whole poll rather than per fleet.
    test "resolves one account consistently across several fleets", %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_queue_length())
      stub_pool_list(["linux-shared-a", "linux-shared-b"])

      account = pro_account_fixture()
      now = DateTime.utc_now()

      assert {:ok, _} =
               Claims.attempt(999_140, account.id, "linux-shared-a", "pod-cap", %{
                 platform: :linux,
                 vcpus: 32,
                 memory_gb: 64
               })

      for {id, fleet, minutes} <- [
            {999_141, "linux-shared-a", 120},
            {999_142, "linux-shared-b", 90}
          ] do
        :ok =
          Jobs.enqueue(%{
            workflow_job_id: id,
            account_id: account.id,
            fleet_name: fleet,
            repository: "acme/cli",
            workflow_run_id: 9015,
            run_attempt: 1,
            job_name: "build",
            head_branch: "main",
            head_sha: "deadbeef",
            enqueued_at: DateTime.add(now, -minutes * 60, :second)
          })
      end

      PromExPlugin.execute_queue_length_telemetry_event()

      for fleet <- ["linux-shared-a", "linux-shared-b"] do
        assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length], %{oldest_dispatchable_age_seconds: 0},
                        %{fleet: ^fleet}},
                       500
      end
    end

    test "reports zero age for a fleet with an empty queue", %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_queue_length())
      stub_pool_list(["fleet-empty-age"])

      PromExPlugin.execute_queue_length_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length], %{oldest_age_seconds: 0},
                      %{fleet: "fleet-empty-age"}},
                     500
    end

    test "emits a final zero when a queued fleet's pool is gone and its queue clears",
         %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_queue_length())

      # The fleet has a queued row but no active RunnerPool — the "pool
      # deleted while a job was still queued" case. It's visible this
      # tick only because it has a queued row.
      stub_pool_list([])

      account = pro_account_fixture()

      :ok =
        Jobs.enqueue(%{
          workflow_job_id: 999_020,
          account_id: account.id,
          fleet_name: "fleet-gone",
          repository: "acme/cli",
          workflow_run_id: 9020,
          run_attempt: 1,
          job_name: "build",
          head_branch: "main",
          head_sha: "deadbeef"
        })

      PromExPlugin.execute_queue_length_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length], %{count: 1}, %{fleet: "fleet-gone"}},
                     500

      # The queued row leaves `queued` and the pool is still gone, so the
      # fleet is now in neither the queue stats nor the active pool list.
      # Without the seen-set drain, this tick would emit nothing and
      # last_value would hold the stale non-zero age forever.
      {:ok, _} = Jobs.complete(999_020, "success")

      PromExPlugin.execute_queue_length_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length], %{count: 0, oldest_age_seconds: 0},
                      %{fleet: "fleet-gone"}},
                     500
    end

    test "ignores a ClickHouse row still queued after Postgres reached a terminal state",
         %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_queue_length())
      stub_pool_list(["fleet-diverged"])

      account = pro_account_fixture()

      :ok =
        Jobs.enqueue(%{
          workflow_job_id: 999_030,
          account_id: account.id,
          fleet_name: "fleet-diverged",
          repository: "acme/cli",
          workflow_run_id: 9030,
          run_attempt: 1,
          job_name: "build",
          head_branch: "main",
          head_sha: "deadbeef"
        })

      # Flush only the `queued` transition, so ClickHouse holds a
      # `queued` row, then complete the job WITHOUT flushing again. That
      # is the shape production ended up in: the outbox dropped a batch
      # of terminal transitions and the replica froze mid-lifecycle. A
      # terminal job emits no further events, so nothing ever corrects
      # those rows — a gauge reading ClickHouse reports them as a
      # backlog forever, while dispatch, which reads Postgres, cannot
      # see them at all.
      :ok = perform_job(FlushJobTransitionEventsWorker, %{})
      {:ok, _} = Jobs.complete(999_030, "success")

      PromExPlugin.execute_queue_length_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :queue, :length], %{count: 0, oldest_age_seconds: 0},
                      %{fleet: "fleet-diverged"}},
                     500
    end
  end

  describe "execute_claims_telemetry_event/0" do
    test "emits per-fleet per-lifecycle gauges", %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_claims_count())
      stub_pool_list(["fleet-claims"])

      account = pro_account_fixture()

      {:ok, _} =
        Claims.attempt(123_456, account.id, "fleet-claims", "pod-x", %{
          platform: :linux,
          vcpus: 1,
          memory_gb: 1
        })

      PromExPlugin.execute_claims_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :claims, :count], %{count: 1},
                      %{fleet: "fleet-claims", lifecycle_state: "claimed"}},
                     500
    end

    test "drains to zero for both lifecycle states when no claims remain", %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_claims_count())
      stub_pool_list(["fleet-drained"])

      PromExPlugin.execute_claims_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :claims, :count], %{count: 0},
                      %{fleet: "fleet-drained", lifecycle_state: "claimed"}},
                     500

      assert_receive {:telemetry_event, [:tuist, :runners, :claims, :count], %{count: 0},
                      %{fleet: "fleet-drained", lifecycle_state: "running"}},
                     500
    end
  end

  describe "execute_session_clamp_telemetry_event/0" do
    test "emits the count of open sessions past the safety bound", %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_session_clamp())
      stub_pool_list(["fleet-leaking"])

      account = pro_account_fixture()
      now = DateTime.utc_now()

      Repo.insert!(%RunnerSession{
        account_id: account.id,
        workflow_job_id: 999_501,
        fleet_name: "fleet-leaking",
        pod_name: "pod-leaked",
        runner_name: "",
        started_at: DateTime.add(now, -7 * 3600, :second),
        inserted_at: DateTime.truncate(now, :second),
        updated_at: DateTime.truncate(now, :second)
      })

      PromExPlugin.execute_session_clamp_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :session, :clamped], %{count: 1}, %{fleet: "fleet-leaking"}},
                     500
    end

    test "emits zero for a healthy fleet", %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_session_clamp())
      stub_pool_list(["fleet-clean"])

      PromExPlugin.execute_session_clamp_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :session, :clamped], %{count: 0}, %{fleet: "fleet-clean"}},
                     500
    end

    test "emits a final zero for a fleet that lost its pool and its clamped rows", %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_session_clamp())

      account = pro_account_fixture()
      now = DateTime.utc_now()

      session =
        Repo.insert!(%RunnerSession{
          account_id: account.id,
          workflow_job_id: 999_502,
          fleet_name: "fleet-retired",
          pod_name: "pod-leaked",
          runner_name: "",
          started_at: DateTime.add(now, -7 * 3600, :second),
          inserted_at: DateTime.truncate(now, :second),
          updated_at: DateTime.truncate(now, :second)
        })

      # The fleet is only visible through its leaked rows — its
      # RunnerPool is already gone.
      stub_pool_list([])
      PromExPlugin.execute_session_clamp_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :session, :clamped], %{count: 1}, %{fleet: "fleet-retired"}},
                     500

      # The reaper closes the rows. The fleet now belongs to neither
      # set, so without the drain `last_value` would hold the 1 forever
      # and the leak alert would never clear.
      Repo.update!(Ecto.Changeset.change(session, ended_at: now))
      PromExPlugin.execute_session_clamp_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :session, :clamped], %{count: 0}, %{fleet: "fleet-retired"}},
                     500
    end
  end

  describe "execute_pool_replicas_telemetry_event/0" do
    test "emits desired + observed gauges per pool", %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_pool_replicas())

      Mimic.stub(K8sClient, :list_runner_pools, fn _ns ->
        {:ok,
         [
           %{
             "metadata" => %{"name" => "pool-emit"},
             "spec" => %{"replicas" => 3, "dispatchLabel" => "tuist-runner-pool-emit"},
             "status" => %{"observedReplicas" => 2}
           }
         ]}
      end)

      PromExPlugin.execute_pool_replicas_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :pool, :replicas], %{desired: 3, observed: 2},
                      %{fleet: "pool-emit"}},
                     500
    end

    test "max gauge reports the autoscaling ceiling when set", %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_pool_replicas())

      Mimic.stub(K8sClient, :list_runner_pools, fn _ns ->
        {:ok,
         [
           %{
             "metadata" => %{"name" => "pool-autoscaled"},
             "spec" => %{"replicas" => 10, "autoscaling" => %{"enabled" => true, "maxReplicas" => 40}},
             "status" => %{"observedReplicas" => 10}
           }
         ]}
      end)

      PromExPlugin.execute_pool_replicas_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :pool, :replicas], %{desired: 10, observed: 10, max: 40},
                      %{fleet: "pool-autoscaled"}},
                     500
    end

    test "drains a pool to zero on the tick after it disappears from the cluster",
         %{handler_id: handler_id} do
      attach_collector(handler_id, Telemetry.event_name_pool_replicas())

      # Tick 1 — pool is alive.
      Mimic.stub(K8sClient, :list_runner_pools, fn _ns ->
        {:ok,
         [
           %{
             "metadata" => %{"name" => "pool-deleting"},
             "spec" => %{"replicas" => 5},
             "status" => %{"observedReplicas" => 5}
           }
         ]}
      end)

      PromExPlugin.execute_pool_replicas_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :pool, :replicas], %{desired: 5, observed: 5},
                      %{fleet: "pool-deleting"}},
                     500

      # Tick 2 — pool has been deleted. We expect an explicit `0`
      # so `last_value` stops reporting the stale `5`.
      Mimic.stub(K8sClient, :list_runner_pools, fn _ns -> {:ok, []} end)

      PromExPlugin.execute_pool_replicas_telemetry_event()

      assert_receive {:telemetry_event, [:tuist, :runners, :pool, :replicas], %{desired: 0, observed: 0},
                      %{fleet: "pool-deleting"}},
                     500
    end

    test "returns :ok when the K8s client is unavailable" do
      Mimic.stub(K8sClient, :list_runner_pools, fn _ns -> {:error, :not_in_cluster} end)

      assert :ok = PromExPlugin.execute_pool_replicas_telemetry_event()
    end
  end

  defp enqueue_waiting(fleet, jobs) do
    now = DateTime.utc_now()

    for {id, account_id, minutes} <- jobs do
      :ok =
        Jobs.enqueue(%{
          workflow_job_id: id,
          account_id: account_id,
          fleet_name: fleet,
          repository: "acme/cli",
          workflow_run_id: id,
          run_attempt: 1,
          job_name: "build",
          head_branch: "main",
          head_sha: "deadbeef",
          enqueued_at: DateTime.add(now, -minutes * 60, :second)
        })
    end
  end

  defp pro_account_fixture do
    account = account_fixture()
    Tuist.Runners.Concurrency.raise_to_plan_defaults(account, :pro)
    pin_small_paid_limits(account.id)
    account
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
