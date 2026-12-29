defmodule Tuist.Sandboxes.ArchivesTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query
  import ExUnit.CaptureLog
  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Accounts.Account
  alias Tuist.ClickHouseRepo
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Kura
  alias Tuist.Repo
  alias Tuist.Runners.Sites
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AmpOrbs
  alias Tuist.Sandboxes.Archives
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.Concurrency
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.DiskSnapshotCopy
  alias Tuist.Sandboxes.DiskSnapshots
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.ProviderEnvironment
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxEvent
  alias Tuist.Sandboxes.SandboxNode
  alias Tuist.Sandboxes.Workers.ArchiveDiskSnapshotWorker
  alias Tuist.Sandboxes.Workers.ArchiveSandboxesWorker
  alias Tuist.Sandboxes.Workers.DeleteArchiveCopyWorker
  alias Tuist.Sandboxes.Workers.OffloadArchivesWorker
  alias Tuist.Sandboxes.Workers.RecoverArchiveUploadWorker
  alias Tuist.Storage
  alias Tuist.Storage.S3Target

  @gib 1024 * 1024 * 1024
  @node %{name: "node-a", templates: [%{name: "default", ready: true, rootfs_bytes: 4 * @gib}]}

  defp failed_events(%{id: id}) do
    ClickHouseRepo.all(
      from(e in SandboxEvent,
        where: e.sandbox_id == ^id and e.event == "failed",
        select: map(e, [:node_name, :error_message])
      )
    )
  end

  setup do
    account = account_fixture()
    stub(Environment, :sandbox_archive_after_hours, fn -> 24 end)
    stub(Environment, :sandbox_archive_disk_high_water_percent, fn -> 85 end)
    stub(Nodes, :connected_nodes, fn -> [@node] end)
    stub(Storage, :supports_signed_upload_headers?, fn _account -> true end)

    stub(Storage, :multipart_generate_url, fn key, "upload-1", part, _account, _opts ->
      "https://s3/#{key}?part=#{part}"
    end)

    stub(Capacity, :admit_turn, fn _sandbox, fun -> fun.() end)
    stub(Sites, :node_site, fn _node -> nil end)
    stub(Kura, :runner_cache_endpoint_url, fn _account, _platform, _site -> nil end)
    %{account: account}
  end

  defp hours_ago(hours), do: DateTime.add(DateTime.utc_now(), -hours, :hour)

  # `:global` drops a killed uploader's lock when its own monitor fires, which
  # can come after `Task.yield/2` already saw the exit. Until then recovery
  # snoozes, as it should; it must proceed once the lock is gone.
  defp perform_once_owner_released(args, attempts \\ 50) do
    case perform_job(RecoverArchiveUploadWorker, args) do
      {:snooze, _} when attempts > 1 ->
        Process.sleep(20)
        perform_once_owner_released(args, attempts - 1)

      result ->
        result
    end
  end

  defp paused_orb(account, opts \\ []) do
    sandbox_fixture(
      Keyword.merge(
        [account: account, amp_orb_id: "orb-#{System.unique_integer([:positive])}", state: :paused],
        Keyword.merge([node_name: "node-a", paused_at: hours_ago(25)], opts)
      )
    )
  end

  defp archived_orb(account, opts \\ []) do
    sandbox_fixture(
      Keyword.merge(
        [
          account: account,
          amp_orb_id: "amp-thread",
          state: :archived,
          node_name: nil,
          paused_at: hours_ago(30),
          archive_key: "sandbox-archives/#{account.id}/x/y.sbxa",
          archive_bytes: 3 * @gib,
          archive_sha256: "abc123",
          archived_at: hours_ago(5)
        ],
        opts
      )
    )
  end

  defp archive_result do
    {:ok,
     %{
       "parts" => [%{"part_number" => 1, "etag" => ~s("e1")}, %{"part_number" => 2, "etag" => ~s("e2")}],
       "bytes" => 2 * @gib,
       "sha256" => "deadbeef",
       "stored_bytes" => 5 * @gib,
       "disks_synced" => true,
       "duration_ms" => 1000
     }}
  end

  describe "making room on nodes without disk" do
    setup do
      # Room for two default Orbs (18 GiB and 64 MiB each on @node), not three.
      stub(Nodes, :connected_nodes, fn -> [Map.put(@node, :disk, %{budget_bytes: 40 * @gib})] end)
      :ok
    end

    test "a create queues the archive of the least recently paused idle Orb there, any account's",
         %{account: account} do
      paused_orb(account, paused_at: hours_ago(1))
      paused_orb(account_fixture(), paused_at: hours_ago(3))
      other_account = account_fixture()
      archived_orb(other_account, archive_store: "gra-v1", archive_bytes: 500 * @gib)
      oldest = paused_orb(other_account, paused_at: hours_ago(5))

      assert {:error, :no_capacity} = Sandboxes.create_sandbox(account, %{})
      assert [%{args: %{"node_names" => ["node-a"]}}] = all_enqueued(worker: ArchiveSandboxesWorker)

      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive", %{sandbox_id: id}, _opts ->
        assert id == oldest.id
        {:error, "upload failed"}
      end)

      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
      assert {:error, "upload failed"} = Archives.archive_oldest_on(["node-a"])
    end

    test "a refused placement makes room on the node closest to fitting it, not on the fleet's oldest Orb",
         %{account: account} do
      # Each default Orb reserves about 18 GiB: node-a lacks about 6 GiB, node-b about 16.
      stub(Nodes, :connected_nodes, fn ->
        [
          Map.put(@node, :disk, %{budget_bytes: 30 * @gib}),
          @node |> Map.put(:name, "node-b") |> Map.put(:disk, %{budget_bytes: 20 * @gib})
        ]
      end)

      paused_orb(account, paused_at: hours_ago(1))
      paused_orb(account_fixture(), node_name: "node-b", paused_at: hours_ago(5))

      assert {:error, :no_capacity} = Sandboxes.create_sandbox(account, %{})
      assert [%{args: %{"node_names" => ["node-a"]}}] = all_enqueued(worker: ArchiveSandboxesWorker)
    end

    test "room for a repository snapshot never archives the paused builder waiting for it", %{account: account} do
      agent_environment =
        agent_environment_fixture(account: account, kind: :claude_code, anthropic_environment_id: "ccpool_01linux")

      {:ok, build} = DiskSnapshots.start_build(agent_environment, "acme/app", "sha")

      sandbox_fixture(
        account: account,
        id: build.id,
        agent_environment_id: agent_environment.id,
        state: :paused,
        node_name: "node-a",
        paused_at: hours_ago(5)
      )

      orb = paused_orb(account, paused_at: hours_ago(1))

      assert Archives.make_node_room(["node-a"])
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive", %{sandbox_id: id}, _opts ->
        assert id == orb.id
        {:error, "upload failed"}
      end)

      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
      assert {:error, "upload failed"} = Archives.archive_oldest_on(["node-a"])
    end

    test "a held Managed Agents work item makes room too, unless an archive already uploads there",
         %{account: account} do
      uploading = paused_orb(account, archive_upload_id: "upload-in-flight")
      paused_orb(account_fixture())
      environment = agent_environment_fixture(account: account)

      assert {:error, :no_room} = Capacity.admission(environment, "new-session")
      assert [] = all_enqueued(worker: ArchiveSandboxesWorker)

      Repo.update!(Ecto.Changeset.change(uploading, archive_upload_id: nil))
      assert {:error, :no_room} = Capacity.admission(environment, "new-session")
      assert [%{args: %{"node_names" => ["node-a"]}}] = all_enqueued(worker: ArchiveSandboxesWorker)
    end
  end

  describe "offloading paused sandboxes off a node CI takes" do
    setup do
      Repo.insert!(%SandboxNode{
        name: "node-a",
        pod_name: "sandboxd-a",
        memory_limit_bytes: @gib,
        allocation_reclaim: true
      })

      :ok
    end

    defp paused(account, opts), do: sandbox_fixture([account: account, state: :paused, node_name: "node-a"] ++ opts)

    defp expect_failed_upload(expected_id) do
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive", %{sandbox_id: id}, _opts ->
        assert id == expected_id
        {:error, "upload failed"}
      end)

      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
    end

    test "moves every source's paused sandboxes, oldest first and one at a time, however recent",
         %{account: account} do
      # Paused an hour ago: the age threshold (24 h) would leave them all on the node.
      plain = paused(account, paused_at: hours_ago(1))
      orb = paused(account, amp_orb_id: "orb-1", paused_at: hours_ago(2))
      paused(account, purpose: :remote_execution, paused_at: hours_ago(3))
      paused(account, residency_work_id: "turn", paused_at: hours_ago(4))
      sandbox_fixture(account: account, state: :running, node_name: "node-a")

      assert :ok = Archives.move_off_node("node-a")

      # Most reservations end within two minutes; the job rechecks the reclaim then.
      assert [%{args: %{"node_names" => ["node-a"], "ci" => true}, scheduled_at: scheduled_at}] =
               all_enqueued(worker: ArchiveSandboxesWorker)

      assert DateTime.diff(scheduled_at, DateTime.utc_now()) in 100..120

      expect_failed_upload(orb.id)
      assert {:error, "upload failed"} = Archives.archive_oldest_on(["node-a"], ci: true)

      # The failed one backs off, and the next observation moves the next one.
      expect_failed_upload(plain.id)
      assert {:error, "upload failed"} = Archives.archive_oldest_on(["node-a"], ci: true)
      assert {:ok, :skipped} = Archives.archive_oldest_on(["node-a"], ci: true)
    end

    test "an unsynced pause the reclaiming node cannot refresh backs off, says so, and lets the next one move",
         %{account: account} do
      # A daemon restart paused it without syncing: the node refuses its archive,
      # and the refresh needs a resume the reclaiming node does not admit.
      unsynced = paused(account, amp_orb_id: "orb-1", paused_at: hours_ago(2))
      next = paused(account, amp_orb_id: "orb-2", paused_at: hours_ago(1))

      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive", %{sandbox_id: id}, _opts ->
        assert id == unsynced.id
        {:error, "disks were not synced by the last pause: #{id}"}
      end)

      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
      expect(Capacity, :admit, fn _sandbox, _opts -> {:error, :no_capacity} end)

      log =
        capture_log(fn ->
          assert {:error, _reason} = Archives.archive_oldest_on(["node-a"], ci: true)
        end)

      assert log =~ "could not move a sandbox off a node CI reclaims"
      assert log =~ unsynced.id
      assert %Sandbox{state: :paused, archive_attempted_at: %DateTime{}, archive_upload_id: nil} = Repo.reload!(unsynced)

      expect_failed_upload(next.id)
      capture_log(fn -> assert {:error, "upload failed"} = Archives.archive_oldest_on(["node-a"], ci: true) end)
    end

    test "a turn the reclaiming node refuses pauses its idle VM and queues the archive now", %{account: account} do
      sandbox = sandbox_fixture(account: account, amp_orb_id: "orb-1", state: :running, node_name: "node-a")
      stub(Capacity, :admit_turn, fn _sandbox, _apply -> {:error, :no_capacity} end)

      expect(Nodes, :call, fn "node-a", "pause", %{sync_disks: true}, _opts -> {:ok, %{"disks_synced" => true}} end)
      assert {:error, :no_capacity} = Sandboxes.prepare_residency(sandbox, "amp:orb-1")
      assert %Sandbox{state: :paused, residency_work_id: nil} = Repo.reload!(sandbox)
      assert [%{args: %{"sandbox_id" => id}}] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert id == sandbox.id

      # A node merely full keeps the VM running for the retried turn.
      other = sandbox_fixture(account: account, amp_orb_id: "orb-2", state: :running, node_name: "node-b")
      reject(&Nodes.call/4)
      assert {:error, :no_capacity} = Sandboxes.prepare_residency(other, "amp:orb-2")
      assert Repo.reload!(other).state == :running
    end

    test "the drain check pauses turns that do not end only when asked, workers stopped first", %{account: account} do
      orb =
        sandbox_fixture(
          account: account,
          amp_orb_id: "orb-1",
          state: :running,
          node_name: "node-a",
          residency_work_id: "amp:orb-1"
        )

      environment = agent_environment_fixture(account: account)

      session =
        sandbox_fixture(
          account: account,
          agent_environment_id: environment.id,
          state: :running,
          node_name: "node-a",
          residency_work_id: "session-1"
        )

      test_pid = self()

      stub(Nodes, :call, fn "node-a", op, %{sandbox_id: id}, _opts ->
        send(test_pid, {op, id})
        if op == "pause", do: {:ok, %{"disks_synced" => true}}, else: {:ok, %{}}
      end)

      assert %{drained: false} = Archives.node_drain("node-a")
      refute_received {_op, _id}
      assert Repo.reload!(orb).state == :running

      assert %{drained: false} = Archives.node_drain("node-a", pause_turns: true)

      for sandbox <- [orb, session] do
        assert %Sandbox{state: :paused, residency_work_id: nil} = Repo.reload!(sandbox)
      end

      session_id = session.id
      orb_id = orb.id
      assert_received {"stop_worker", ^session_id}
      refute_received {"stop_worker", ^orb_id}
      queued = for job <- all_enqueued(worker: ArchiveSandboxesWorker), id = job.args["sandbox_id"], do: id
      assert Enum.sort(queued) == Enum.sort([orb.id, session.id])
    end

    test "leaves the sandboxes where they are once the reservation is gone, or with the tier off",
         %{account: account} do
      paused(account, paused_at: hours_ago(1))
      reject(&Nodes.call/4)

      Repo.update_all(from(n in SandboxNode, where: n.name == "node-a"), set: [allocation_reclaim: false])
      assert {:ok, :skipped} = Archives.archive_oldest_on(["node-a"], ci: true)

      stub(Environment, :sandbox_archive_after_hours, fn -> nil end)
      assert :ok = Archives.move_off_node("node-a")
      assert [] = all_enqueued(worker: ArchiveSandboxesWorker)
    end

    test "the drain check lists what a release would lose and keeps the archives moving", %{account: account} do
      waiting = paused(account, amp_orb_id: "orb-1", paused_at: hours_ago(1))
      in_turn = sandbox_fixture(account: account, state: :running, node_name: "node-a", residency_work_id: "amp:orb-2")
      paused(account, purpose: :remote_execution, paused_at: hours_ago(1))
      sandbox_fixture(account: account, state: :archived, node_name: nil)
      sandbox_fixture(account: account, state: :paused, node_name: "node-b", paused_at: hours_ago(1))

      drain = Archives.node_drain("node-a")

      assert %{reclaiming: true, archive_tier: true, drained: false} = drain
      assert drain.sandboxes |> Enum.map(& &1.id) |> Enum.sort() == Enum.sort([waiting.id, in_turn.id])
      assert [%{args: %{"node_names" => ["node-a"], "ci" => true}}] = all_enqueued(worker: ArchiveSandboxesWorker)

      Repo.update!(Ecto.Changeset.change(waiting, state: :archived, node_name: nil))
      Repo.update!(Ecto.Changeset.change(in_turn, state: :error))

      assert %{drained: true, sandboxes: [%{state: :error}]} = Archives.node_drain("node-a")
    end

    test "the drain check archives nothing on a node CI does not reclaim", %{account: account} do
      paused(account, paused_at: hours_ago(1))
      Repo.update_all(from(n in SandboxNode, where: n.name == "node-a"), set: [allocation_reclaim: false])

      assert %{reclaiming: false, drained: false} = Archives.node_drain("node-a")
      assert [] = all_enqueued(worker: ArchiveSandboxesWorker)
    end

    test "the encryption drain waits for errored rows, snapshots and the node's own report", %{account: account} do
      info = %{sandboxes: [], disk: %{snapshots_bytes: 0}, templates: [%{name: "default", ready: true}]}
      stub(Nodes, :lookup, fn "node-a" -> {:error, :not_connected} end)
      stub(Nodes, :call, fn "node-a", "delete_disks", _args, _opts -> {:ok, %{}} end)

      errored = sandbox_fixture(account: account, state: :error, node_name: "node-a")
      unarchived = disk_snapshot_fixture(account: account)
      archived = disk_snapshot_fixture(account: account, archived_at: DateTime.utc_now())
      disk_snapshot_copy_fixture(unarchived, node_name: "node-a")

      # node_drain lets an errored row through; erasing the disk under it must not.
      assert %{drained: true} = Archives.node_drain("node-a")
      drain = Archives.encryption_drain("node-a")
      assert %{empty: false, connected: false, template_ready: false} = drain
      assert "node not connected" in drain.blocking
      assert "sandbox #{errored.id} error" in drain.blocking

      # Each call drops one copy and one archived snapshot's node copy, never a snapshot only the node holds.
      refute Repo.exists?(from(c in DiskSnapshotCopy, where: c.node_name == "node-a"))
      assert Repo.reload!(archived).node_name == nil
      assert Repo.reload!(unarchived).node_name == "node-a"
      assert "1 disk snapshots" in drain.blocking

      Repo.delete!(errored)
      Repo.delete!(unarchived)

      stub(Nodes, :lookup, fn "node-a" ->
        {:ok, self(), %{info | sandboxes: [%{id: "left"}], disk: %{snapshots_bytes: 7}}}
      end)

      assert %{empty: false, connected: true, blocking: ["node reports 1 sandboxes", "node reports 7 snapshot bytes"]} =
               Archives.encryption_drain("node-a")

      stub(Nodes, :lookup, fn "node-a" -> {:ok, self(), info} end)

      assert %{empty: true, connected: true, template_ready: true, blocking: []} = Archives.encryption_drain("node-a")
    end

    test "a resume its node refuses for room queues that sandbox's archive", %{account: account} do
      sandbox = paused(account, paused_at: hours_ago(1))
      stub(Capacity, :admit, fn _sandbox, _opts -> {:error, :no_capacity} end)

      assert {:error, :no_capacity} = Sandboxes.resume(sandbox)
      assert [%{args: %{"sandbox_id" => id}}] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert id == sandbox.id

      # The account's quota is no reason to move it.
      other = paused(account, paused_at: hours_ago(1))
      stub(Capacity, :admit, fn _sandbox, _opts -> {:error, :sandbox_concurrency_limit} end)
      assert {:error, :sandbox_concurrency_limit} = Sandboxes.resume(other)
      assert [_only_the_first] = all_enqueued(worker: ArchiveSandboxesWorker)
    end

    test "deletes the node's errored Linux rows once they have settled, and only those", %{account: account} do
      errored = fn opts, minutes_ago ->
        sandbox = sandbox_fixture([account: account, state: :error, node_name: "node-a"] ++ opts)
        at = DateTime.add(DateTime.utc_now(:second), -minutes_ago * 60, :second)
        Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id), set: [updated_at: at])
        sandbox
      end

      settled = errored.([], 31)
      # A report can still bring it back within the half hour.
      fresh = errored.([], 29)
      # An archive is a copy a person decides about.
      archived = errored.([archive_key: "sandbox-archives/x.sbxa"], 60)
      macos = errored.([platform: :darwin], 60)
      execution = errored.([purpose: :remote_execution], 60)
      # A failed resume: its pause snapshot may be the only copy.
      errored_paused = errored.([paused_at: hours_ago(3)], 60)
      elsewhere = sandbox_fixture(account: account, state: :error, node_name: "node-b")
      Repo.update_all(from(s in Sandbox, where: s.id == ^elsewhere.id), set: [updated_at: hours_ago(2)])
      settled_id = settled.id

      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: ^settled_id}, _opts -> {:ok, %{}} end)

      Archives.delete_errored_on_node("node-a")

      refute Repo.get(Sandbox, settled.id)

      for kept <- [fresh, archived, macos, execution, errored_paused, elsewhere],
          do: assert(%Sandbox{state: :error} = Repo.reload!(kept))
    end
  end

  describe "proactive node disk pressure" do
    setup do
      stub(Nodes, :connected_nodes, fn ->
        for name <- ["node-a", "node-b"], do: Map.merge(@node, %{name: name, disk: %{budget_bytes: 40 * @gib}})
      end)

      :ok
    end

    test "archives the longest-paused idle Orb on each pressured node before demand", %{account: account} do
      oldest = paused_orb(account, paused_at: hours_ago(3))
      recent = paused_orb(account_fixture(), paused_at: hours_ago(1))
      other_node = paused_orb(account, node_name: "node-b", paused_at: hours_ago(4))
      paused_orb(account, node_name: "node-b", state: :running, paused_at: nil)

      Archives.run()
      Archives.run()
      jobs = all_enqueued(worker: ArchiveSandboxesWorker)

      assert Enum.sort(Enum.map(jobs, & &1.args)) == [
               %{"disk_pressure" => true, "node_names" => ["node-a"]},
               %{"disk_pressure" => true, "node_names" => ["node-b"]}
             ]

      for sandbox <- [oldest, other_node] do
        expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)
        expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
        expect(Storage, :object_exists?, fn _key, _account -> true end)

        expect(Nodes, :call, fn node, "archive", %{sandbox_id: id}, _opts ->
          assert node == sandbox.node_name
          assert id == sandbox.id
          archive_result()
        end)

        expect(Nodes, :call, fn node, "delete", %{sandbox_id: id}, _opts ->
          assert node == sandbox.node_name
          assert id == sandbox.id
          {:ok, %{}}
        end)

        job = Enum.find(jobs, &(&1.args["node_names"] == [sandbox.node_name]))
        assert :ok = perform_job(ArchiveSandboxesWorker, job.args)
        assert Repo.reload!(sandbox).state == :archived
        # Replaying a stale queued job must not archive the next Orb.
        assert :ok = perform_job(ArchiveSandboxesWorker, job.args)
      end

      assert Repo.reload!(recent).state == :paused
      Archives.run()
      # No further uploads: both nodes are now below the mark.
      reject(&Storage.multipart_start/2)
      for job <- jobs, do: assert(:ok = perform_job(ArchiveSandboxesWorker, job.args))
    end

    test "counts node snapshot copies and skips busy, uploading and backed-off Orbs", %{account: account} do
      paused_orb(account, paused_at: hours_ago(1), residency_work_id: "amp:busy", workspace_gb: 1, memory_mb: 2048)

      paused_orb(account,
        paused_at: hours_ago(2),
        archive_attempted_at: DateTime.utc_now(),
        workspace_gb: 1,
        memory_mb: 2048
      )

      disk_snapshot_fixture(account: account, node_name: "node-a", workspace_gb: 20, archived_at: hours_ago(1))
      eligible = paused_orb(account, paused_at: minutes_ago(20), workspace_gb: 1, memory_mb: 2048)
      paused_orb(account, node_name: "node-b", paused_at: hours_ago(1), archive_upload_id: "in-flight")
      paused_orb(account, node_name: "node-b", paused_at: hours_ago(2))

      Archives.run()
      assert [job] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert job.args == %{"disk_pressure" => true, "node_names" => ["node-a"]}
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive", %{sandbox_id: id}, _opts ->
        assert id == eligible.id
        {:error, "upload failed"}
      end)

      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
      assert :ok = perform_job(ArchiveSandboxesWorker, job.args)
    end

    test "uses the configured mark, strictly above the boundary, and ignores unbudgeted nodes", %{account: account} do
      sandbox = paused_orb(account, paused_at: hours_ago(1))
      # Default Orb: 4 GiB rootfs + 10 GiB workspace + 4 GiB memory + 64 MiB.
      ceiling = 18 * @gib + 64 * 1024 * 1024
      stub(Environment, :sandbox_archive_disk_high_water_percent, fn -> 80 end)

      stub(Nodes, :connected_nodes, fn ->
        [Map.put(@node, :disk, %{budget_bytes: div(ceiling * 100, 80)})]
      end)

      Archives.run()
      assert [] = all_enqueued(worker: ArchiveSandboxesWorker)

      stub(Nodes, :connected_nodes, fn -> [Map.put(@node, :disk, %{budget_bytes: div(ceiling * 100, 80) - 1})] end)
      Archives.run()
      assert [job] = all_enqueued(worker: ArchiveSandboxesWorker)

      # An upload can start after enqueueing, including on another replica.
      uploading = paused_orb(account, paused_at: hours_ago(0), archive_upload_id: "started-after-sweep")
      reject(&Storage.multipart_start/2)
      assert :ok = perform_job(ArchiveSandboxesWorker, job.args)
      Repo.delete!(uploading)

      stub(Nodes, :connected_nodes, fn -> [@node] end)
      assert :ok = perform_job(ArchiveSandboxesWorker, job.args)
      assert Repo.reload!(sandbox).state == :paused
    end

    test "archives a paused Orb when its host's /data falls below 30% free, whatever its budget", %{account: account} do
      sandbox = paused_orb(account, paused_at: hours_ago(1))
      # The budget holds the Orb far below the high-water mark.
      host = fn available ->
        [
          Map.put(@node, :disk, %{
            budget_bytes: 1000 * @gib,
            host_total_bytes: 100 * @gib,
            host_available_bytes: available
          })
        ]
      end

      stub(Nodes, :connected_nodes, fn -> host.(30 * @gib) end)
      Archives.run()
      assert [] = all_enqueued(worker: ArchiveSandboxesWorker)

      # The /data line holds even with the budget mark turned off.
      stub(Environment, :sandbox_archive_disk_high_water_percent, fn -> nil end)
      stub(Nodes, :connected_nodes, fn -> host.(30 * @gib - 1) end)
      Archives.run()
      assert [job] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert job.args == %{"disk_pressure" => true, "node_names" => ["node-a"]}

      # A host that recovered before the job ran keeps its Orb.
      stub(Nodes, :connected_nodes, fn -> host.(30 * @gib) end)
      assert :ok = perform_job(ArchiveSandboxesWorker, job.args)
      assert Repo.reload!(sandbox).state == :paused

      stub(Nodes, :connected_nodes, fn -> host.(30 * @gib - 1) end)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)
      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)
      sandbox_id = sandbox.id
      expect(Nodes, :call, fn "node-a", "archive", %{sandbox_id: ^sandbox_id}, _opts -> archive_result() end)
      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: ^sandbox_id}, _opts -> {:ok, %{}} end)
      assert :ok = perform_job(ArchiveSandboxesWorker, job.args)
      assert Repo.reload!(sandbox).state == :archived
    end

    test "leaves Orbs paused under ten minutes to a placement that needs their room", %{account: account} do
      # A running Orb on each node takes it past the high-water mark with one paused.
      for node <- ["node-a", "node-b"], do: paused_orb(account, node_name: node, state: :running, paused_at: nil)
      young = paused_orb(account, paused_at: minutes_ago(9))

      Archives.run()
      assert [] = all_enqueued(worker: ArchiveSandboxesWorker)
      reject(&Storage.multipart_start/2)
      assert :ok = perform_job(ArchiveSandboxesWorker, %{"node_names" => ["node-a"], "disk_pressure" => true})
      assert Repo.reload!(young).state == :paused

      # A placement every node refused still takes it.
      assert Archives.make_node_room(["node-a"])
      assert [job] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert job.args == %{"node_names" => ["node-a"]}

      settled = paused_orb(account, node_name: "node-b", paused_at: minutes_ago(11))
      Archives.run()

      assert Enum.any?(
               all_enqueued(worker: ArchiveSandboxesWorker),
               &(&1.args == %{"disk_pressure" => true, "node_names" => ["node-b"]})
             )

      assert Repo.reload!(settled).state == :paused
    end

    test "disabling pressure or the archive tier leaves recent Orbs alone", %{account: account} do
      for _ <- 1..3, do: paused_orb(account, paused_at: hours_ago(1))
      stub(Environment, :sandbox_archive_disk_high_water_percent, fn -> nil end)
      Archives.run()
      assert [] = all_enqueued(worker: ArchiveSandboxesWorker)
      reject(&Storage.multipart_start/2)
      assert :ok = perform_job(ArchiveSandboxesWorker, %{"node_names" => ["node-a"], "disk_pressure" => true})

      stub(Environment, :sandbox_archive_disk_high_water_percent, fn -> 85 end)
      stub(Environment, :sandbox_archive_after_hours, fn -> nil end)
      Archives.run()
      assert [] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert :ok = perform_job(ArchiveSandboxesWorker, %{"node_names" => ["node-a"], "disk_pressure" => true})
    end
  end

  describe "cached jails" do
    setup do
      stub(Environment, :sandbox_archive_cache_after_minutes, fn -> 15 end)
      :ok
    end

    defp minutes_ago(minutes), do: DateTime.add(DateTime.utc_now(), -minutes, :minute)

    defp cached_orb(account, opts \\ []) do
      paused_orb(
        account,
        Keyword.merge(
          [
            paused_at: minutes_ago(30),
            residency_epoch: 2,
            archive_cached_epoch: 2,
            archive_key: "sandbox-archives/#{account.id}/c/#{System.unique_integer([:positive])}.sbxa",
            archive_bytes: 3 * @gib,
            archive_sha256: "abc123",
            archive_memory: %{"tail_offset" => 700, "compat" => "zen5", "loaded" => true},
            archived_at: minutes_ago(10)
          ],
          opts
        )
      )
    end

    test "uploads an Orb paused past the cache threshold in the background and keeps its jail",
         %{account: account} do
      sandbox = paused_orb(account, paused_at: minutes_ago(20))
      paused_orb(account, paused_at: minutes_ago(18))
      paused_orb(account, paused_at: minutes_ago(5), node_name: "node-b")

      Archives.run()

      # One per node, and only past the threshold.
      assert [job] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert job.args == %{"sandbox_id" => sandbox.id, "cache" => true}
      assert job.queue == "sandbox_archives" and job.priority == 3

      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      # No `delete` follows: an unexpected call fails the test.
      expect(Nodes, :call, fn "node-a", "archive", args, _opts ->
        assert args.sandbox_id == sandbox.id and args.background
        {:ok, data} = archive_result()
        {:ok, Map.merge(data, %{"tail_offset" => 700, "tail_sha256" => "tail", "compat" => "zen5"})}
      end)

      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)
      assert :ok = perform_job(ArchiveSandboxesWorker, job.args)

      cached = Repo.reload!(sandbox)

      assert %Sandbox{
               state: :paused,
               node_name: "node-a",
               archive_upload_id: nil,
               archived_at: %DateTime{},
               archive_memory: %{"loaded" => true, "tail_offset" => 700}
             } = cached

      assert cached.archive_cached_epoch == cached.residency_epoch
      assert Archives.cached?(cached)

      # The next pass keeps its archive and does not upload it again.
      reject(&Storage.delete_object/2)
      reject(&Storage.multipart_start/2)
      Archives.run()
      assert [_job] = Enum.filter(all_enqueued(worker: ArchiveSandboxesWorker), &(&1.args["sandbox_id"] == sandbox.id))
      assert Repo.reload!(sandbox).archive_key == cached.archive_key
    end

    test "nothing is uploaded early without a cache threshold", %{account: account} do
      stub(Environment, :sandbox_archive_cache_after_minutes, fn -> nil end)
      paused_orb(account, paused_at: minutes_ago(60))

      Archives.run()
      assert [] = all_enqueued(worker: ArchiveSandboxesWorker)
    end

    test "a resume makes the archive stale: the next pass deletes it and the next pause uploads again",
         %{account: account} do
      sandbox = cached_orb(account)
      # What a resume (`Capacity.admit/2`) and the pause after it leave.
      Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id),
        set: [residency_epoch: 3, archive_cached_epoch: nil, paused_at: minutes_ago(20)]
      )

      expect(Storage, :delete_object, fn key, _account ->
        assert key == sandbox.archive_key
        :ok
      end)

      Archives.run()

      assert %Sandbox{state: :paused, archived_at: nil, archive_key: nil} = Repo.reload!(sandbox)
      assert [%{args: %{"sandbox_id" => id, "cache" => true}}] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert id == sandbox.id
    end

    test "disk pressure drops the oldest cached jail instead of uploading", %{account: account} do
      # Two default Orbs (18 GiB each) above 85% of 40 GiB.
      stub(Nodes, :connected_nodes, fn -> [Map.put(@node, :disk, %{budget_bytes: 40 * @gib})] end)
      newer = cached_orb(account, paused_at: minutes_ago(20))
      oldest = cached_orb(account, paused_at: minutes_ago(40))
      reject(&Storage.multipart_start/2)

      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: id}, _opts ->
        assert id == oldest.id
        {:ok, %{}}
      end)

      Archives.run()

      assert %Sandbox{state: :archived, node_name: nil, archive_cached_epoch: nil} = dropped = Repo.reload!(oldest)
      # The archive is the sandbox's copy now; a warm restore loads its memory again.
      assert dropped.archive_key == oldest.archive_key
      assert dropped.archive_memory == %{"tail_offset" => 700, "compat" => "zen5"}
      assert Archives.cached?(Repo.reload!(newer))
      assert [] = all_enqueued(worker: ArchiveSandboxesWorker)
    end

    test "a CI reclaim drops every cached jail, then uploads the rest", %{account: account} do
      Repo.insert!(%SandboxNode{
        name: "node-a",
        pod_name: "sandboxd-a",
        memory_limit_bytes: @gib,
        allocation_reclaim: true
      })

      first = cached_orb(account, paused_at: minutes_ago(40))
      second = cached_orb(account, paused_at: minutes_ago(30))
      uncached = paused_orb(account, paused_at: minutes_ago(20))
      parent = self()

      stub(Nodes, :call, fn
        "node-a", "delete", %{sandbox_id: id}, _opts ->
          send(parent, {:deleted, id})
          {:ok, %{}}

        "node-a", "archive", %{sandbox_id: id}, _opts ->
          assert id == uncached.id
          {:error, "upload failed"}
      end)

      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)

      assert {:error, "upload failed"} = Archives.archive_oldest_on(["node-a"], ci: true)
      assert_received {:deleted, id} when id == first.id
      assert_received {:deleted, id} when id == second.id
      assert %Sandbox{state: :archived} = Repo.reload!(first)
      assert %Sandbox{state: :archived} = Repo.reload!(second)
    end

    test "an archive request drops the jail of a cached sandbox", %{account: account} do
      sandbox = cached_orb(account)
      assert Archives.archivable?(sandbox)
      reject(&Storage.multipart_start/2)
      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: id}, _opts when id == sandbox.id -> {:ok, %{}} end)

      assert {:ok, %Sandbox{state: :archived, node_name: nil}} = Archives.archive(sandbox)
    end

    test "a node that no longer holds a cached sandbox archives it instead of failing it", %{account: account} do
      sandbox = cached_orb(account)
      stale = paused_orb(account, residency_epoch: 3, archive_cached_epoch: 2, archived_at: minutes_ago(10))

      Repo.update_all(from(s in Sandbox, where: s.id in ^[sandbox.id, stale.id]),
        set: [updated_at: DateTime.add(DateTime.utc_now(), -10, :minute)]
      )

      capture_log(fn -> assert :ok = Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => []}) end)

      assert %Sandbox{state: :archived, node_name: nil, archive_key: key} = Repo.reload!(sandbox)
      assert key == sandbox.archive_key
      # A stale archive is not what the jail held.
      assert %Sandbox{state: :error} = Repo.reload!(stale)
    end
  end

  describe "request/1" do
    test "queues the archive of a sandbox the hourly run would leave alone", %{account: account} do
      # Not an Amp Orb and paused for minutes, far below the threshold.
      sandbox = sandbox_fixture(account: account, state: :paused, node_name: "node-a", paused_at: hours_ago(0))

      assert :ok = Archives.request(sandbox)
      assert [job] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert job.args == %{"sandbox_id" => sandbox.id}

      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)
      expect(Nodes, :call, fn "node-a", "archive", %{sandbox_id: id}, _opts when id == sandbox.id -> archive_result() end)
      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)
      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: id}, _opts when id == sandbox.id -> {:ok, %{}} end)

      assert :ok = perform_job(ArchiveSandboxesWorker, job.args)
      assert %Sandbox{state: :archived, node_name: nil} = Repo.reload!(sandbox)
    end

    test "refuses sandboxes that are not paused on a node, or already uploading", %{account: account} do
      running = sandbox_fixture(account: account, node_name: "node-a")
      uploading = paused_orb(account, archive_upload_id: "upload-in-flight")
      held = paused_orb(account, residency_work_id: "amp:held")
      archived = archived_orb(account)

      assert {:error, {:invalid_state, :running}} = Archives.request(running)
      assert {:error, {:invalid_state, :paused}} = Archives.request(uploading)
      assert {:error, {:invalid_state, :paused}} = Archives.request(held)
      reject(&Storage.multipart_start/2)
      assert {:ok, :skipped} = Archives.archive(held)
      assert {:error, {:invalid_state, :archived}} = Archives.request(archived)
      assert [] = all_enqueued(worker: ArchiveSandboxesWorker)
    end

    test "queues archives even when the in-rack budget is exhausted", %{account: account} do
      sandbox = paused_orb(account)
      archived_orb(account, archive_store: "gra-v1", archive_bytes: 500 * @gib)

      assert :ok = Archives.request(sandbox)
      assert [%{args: %{"sandbox_id" => id}}] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert id == sandbox.id
    end
  end

  describe "run/0" do
    test "archives Orbs paused past the threshold and removes them from their node", %{account: account} do
      archived_orb(account, archive_store: "gra-v1", archive_bytes: 500 * @gib)
      sandbox = paused_orb(account)
      recent = paused_orb(account, paused_at: hours_ago(2))
      parent = self()

      expect(Storage, :multipart_start, fn key, _account ->
        assert String.starts_with?(key, Archives.object_prefix(account.id) <> sandbox.id <> "/")
        {:ok, "upload-1"}
      end)

      expect(Nodes, :call, fn "node-a", "archive", args, opts ->
        assert args.sandbox_id == sandbox.id
        assert opts[:timeout] > to_timeout(minute: 30)
        # 10 GiB workspace, 4 GiB rootfs, kernel and slack in parts of at least 32 MiB.
        assert args.part_size >= 32 * 1024 * 1024
        assert length(args.part_urls) * args.part_size > 14 * @gib
        assert length(args.part_urls) <= 2000
        # The upload runs without the sandbox's lock, so a resume never waits for it.
        assert {:ok, :free} =
                 fn -> Sandboxes.with_sandbox_lock(sandbox.id, fn -> {:ok, :free} end, wait: false) end
                 |> Task.async()
                 |> Task.await()

        assert Repo.reload!(sandbox).archive_upload_id == "upload-1"
        archive_result()
      end)

      expect(Storage, :multipart_complete_upload, fn key, "upload-1", [{1, ~s("e1")}, {2, ~s("e2")}], _account ->
        send(parent, {:completed, key})
        :ok
      end)

      expect(Storage, :object_exists?, fn _key, _account -> true end)
      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: id}, _opts when id == sandbox.id -> {:ok, %{}} end)

      Archives.run()

      assert_receive {:completed, key}

      assert %Sandbox{
               state: :archived,
               node_name: nil,
               archive_key: ^key,
               archive_upload_id: nil,
               archive_attempted_at: nil,
               archive_sha256: "deadbeef",
               archived_at: %DateTime{}
             } = archived = Repo.reload!(sandbox)

      assert archived.archive_bytes == 2 * @gib
      assert Repo.reload!(recent).state == :paused
      assert Archives.archived_bytes(account.id) == 502 * @gib
    end

    test "asks the node for the memory image too and records where the disks start", %{account: account} do
      sandbox = paused_orb(account, memory_mb: 8192)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive", args, _opts ->
        assert args.memory
        # The disks' 14 GiB and the 8 GiB memory image.
        assert length(args.part_urls) * args.part_size > 22 * @gib

        {:ok, data} = archive_result()

        {:ok,
         Map.merge(data, %{"tail_offset" => 700, "tail_sha256" => "tail", "compat" => "zen5", "memory_bytes" => 3 * @gib})}
      end)

      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)
      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)

      Archives.run()

      assert %Sandbox{
               state: :archived,
               archive_memory: %{"tail_offset" => 700, "tail_sha256" => "tail", "compat" => "zen5"}
             } =
               Repo.reload!(sandbox)
    end

    test "asks a node that restores lazy disks to chunk them and records it", %{account: account} do
      sandbox = paused_orb(account)
      stub(Nodes, :lookup, fn "node-a" -> {:ok, self(), %{lazy_disks: true}} end)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive", args, _opts ->
        assert args.memory and args.lazy_disks
        {:ok, data} = archive_result()
        {:ok, Map.merge(data, %{"tail_offset" => 700, "tail_sha256" => "tail", "compat" => "zen5", "lazy_disks" => true})}
      end)

      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)
      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)

      Archives.run()

      assert %Sandbox{state: :archived, archive_memory: %{"lazy_disks" => true, "node" => "node-a"}} =
               Repo.reload!(sandbox)
    end

    test "seals an opted-in account's archive on a node that seals, and restores it with the same key",
         %{account: account} do
      sandbox = paused_orb(account)
      root_key = :crypto.strong_rand_bytes(32)
      stub(Environment, :kura_volume_root_keys, fn -> [{"root-a", root_key}] end)
      stub(FeatureFlags, :sandbox_sealed_archives_enabled?, fn %Account{id: id} -> id == account.id end)
      stub(Nodes, :connected_nodes, fn -> [Map.put(@node, :sealed_archives, true)] end)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive", %{seal: %{key: key, id: id}}, _opts ->
        send(self(), {:sealed_with, Base.decode64!(key), id})
        {:ok, data} = archive_result()
        {:ok, Map.put(data, "sealed", true)}
      end)

      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)
      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)
      stub(Storage, :generate_download_url, fn _key, _actor, _opts -> "https://archive" end)

      Archives.run()

      assert_received {:sealed_with, key, id}
      assert byte_size(key) == 32
      # The upload's ID, not the object key an offload replaces.
      assert id == "#{account.id}/upload-1"
      archived = Repo.reload!(sandbox)
      assert %Sandbox{state: :archived, archive_seal: %{"id" => ^id, "key_version" => 1}} = archived
      assert {:ok, %{seal: %{key: restore_key, id: ^id}}} = Archives.restore_source(archived)
      assert Base.decode64!(restore_key) == key
      assert Archives.sealed?(archived)
    end

    test "records no seal when the node archived without one", %{account: account} do
      sandbox = paused_orb(account)
      root_key = :crypto.strong_rand_bytes(32)
      stub(Environment, :kura_volume_root_keys, fn -> [{"root-a", root_key}] end)
      stub(FeatureFlags, :sandbox_sealed_archives_enabled?, fn _account -> true end)
      stub(Nodes, :connected_nodes, fn -> [Map.put(@node, :sealed_archives, true)] end)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)
      # An older daemon ignores the seal and answers no `sealed`.
      expect(Nodes, :call, fn "node-a", "archive", %{seal: _}, _opts -> archive_result() end)
      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)
      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)
      stub(Storage, :generate_download_url, fn _key, _actor, _opts -> "https://archive" end)

      Archives.run()

      archived = Repo.reload!(sandbox)
      assert %Sandbox{state: :archived, archive_seal: nil} = archived
      assert {:ok, source} = Archives.restore_source(archived)
      refute Map.has_key?(source, :seal)
    end

    test "sends no seal to a node that does not seal, or for an account without the flag", %{account: account} do
      root_key = :crypto.strong_rand_bytes(32)
      stub(Environment, :kura_volume_root_keys, fn -> [{"root-a", root_key}] end)

      for {sealing_node?, flag?} <- [{false, true}, {true, false}] do
        paused_orb(account)
        stub(FeatureFlags, :sandbox_sealed_archives_enabled?, fn _account -> flag? end)
        stub(Nodes, :connected_nodes, fn -> [Map.put(@node, :sealed_archives, sealing_node?)] end)
        expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

        expect(Nodes, :call, fn "node-a", "archive", args, _opts ->
          refute Map.has_key?(args, :seal)
          {:error, :timeout}
        end)

        stub(Storage, :multipart_abort, fn _key, _id, _account -> :ok end)
        Archives.run()
        Repo.update_all(Sandbox, set: [state: :deleted])
      end
    end

    test "does nothing but clean up while no threshold is configured", %{account: account} do
      stub(Environment, :sandbox_archive_after_hours, fn -> nil end)
      sandbox = paused_orb(account)
      reject(&Storage.multipart_start/2)
      reject(&Nodes.call/4)
      Archives.run()
      assert Repo.reload!(sandbox).state == :paused
    end

    test "keeps recently paused Orbs on their nodes however many an account has", %{account: account} do
      for _ <- 1..15, do: paused_orb(account, paused_at: hours_ago(1))
      reject(&Storage.multipart_start/2)
      reject(&Nodes.call/4)
      Archives.run()
    end

    test "archives a Claude Code session's sandbox paused past the threshold, not another environment's",
         %{account: account} do
      claude_code =
        agent_environment_fixture(account: account, kind: :claude_code, anthropic_environment_id: "ccpool_archive")

      managed = agent_environment_fixture(account: account)

      # Paused longer, so it would go first if other environments' sandboxes qualified.
      other =
        sandbox_fixture(
          account: account,
          agent_environment_id: managed.id,
          anthropic_session_id: "session-managed",
          state: :paused,
          node_name: "node-a",
          paused_at: hours_ago(48)
        )

      sandbox =
        sandbox_fixture(
          account: account,
          agent_environment_id: claude_code.id,
          anthropic_session_id: "session-claude-code",
          state: :paused,
          node_name: "node-a",
          paused_at: hours_ago(25)
        )

      sandbox_id = sandbox.id
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)
      expect(Nodes, :call, fn "node-a", "archive", %{sandbox_id: ^sandbox_id}, _opts -> archive_result() end)
      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)
      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: ^sandbox_id}, _opts -> {:ok, %{}} end)

      Archives.run()

      assert %Sandbox{state: :archived, node_name: nil} = Repo.reload!(sandbox)
      assert %Sandbox{state: :paused, node_name: "node-a"} = Repo.reload!(other)
    end

    test "archives a thread's sandbox paused past the threshold, not another provider environment's",
         %{account: account} do
      thread_environment =
        Repo.insert!(%ProviderEnvironment{account_id: account.id, external_key: "threads/#{Ecto.UUID.generate()}"})

      provider_environment = Repo.insert!(%ProviderEnvironment{account_id: account.id, external_key: "orb-provider/1"})

      # Paused longer, so it would go first if other provider environments' sandboxes qualified.
      other =
        sandbox_fixture(
          account: account,
          provider_environment_id: provider_environment.id,
          state: :paused,
          node_name: "node-a",
          paused_at: hours_ago(48)
        )

      sandbox =
        sandbox_fixture(
          account: account,
          provider_environment_id: thread_environment.id,
          state: :paused,
          node_name: "node-a",
          paused_at: hours_ago(25)
        )

      sandbox_id = sandbox.id
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive", %{sandbox_id: ^sandbox_id, memory: true}, _opts ->
        archive_result()
      end)

      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)
      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: ^sandbox_id}, _opts -> {:ok, %{}} end)

      Archives.run()

      assert %Sandbox{state: :archived, node_name: nil} = Repo.reload!(sandbox)
      assert %Sandbox{state: :paused, node_name: "node-a"} = Repo.reload!(other)
    end

    test "leaves non-Amp sandboxes and busy Orbs alone", %{account: account} do
      sandbox_fixture(account: account, state: :paused, node_name: "node-a", paused_at: hours_ago(48))
      paused_orb(account, residency_work_id: "amp:busy")
      reject(&Storage.multipart_start/2)
      reject(&Nodes.call/4)
      Archives.run()
    end

    test "a failed upload aborts the multipart upload, keeps the Orb on its node and backs off", %{account: account} do
      sandbox = paused_orb(account)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)
      expect(Nodes, :call, fn "node-a", "archive", _args, _opts -> {:error, "object storage answered 503"} end)
      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)

      Archives.run()

      assert %Sandbox{state: :paused, node_name: "node-a", archive_key: nil, archive_upload_id: nil} =
               failed = Repo.reload!(sandbox)

      assert failed.archive_attempted_at
      stub(Nodes, :call, fn _, _, _, _ -> flunk("must respect retry backoff") end)
      Archives.run()
      refute Archives.make_node_room(["node-a"])
      assert {:ok, :skipped} = Archives.archive_oldest_on(["node-a"])

      # Both automatic entry points retry within minutes, not six hours.
      Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id),
        set: [archive_attempted_at: DateTime.add(DateTime.truncate(DateTime.utc_now(), :second), -6, :minute)]
      )

      assert Archives.make_node_room(["node-a"])
      expect(Nodes, :call, fn "node-a", "archive", _args, _opts -> {:error, "still broken"} end)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)
      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
      Archives.run()
      refute Archives.make_node_room(["node-a"])
    end

    test "a new pause bypasses an older attempt, but not the pause-age threshold", %{account: account} do
      sandbox = paused_orb(account, archive_attempted_at: DateTime.add(DateTime.utc_now(), -4, :minute))
      refute Archives.make_node_room(["node-a"])

      # A real resume/pause updates paused_at; an old failure must not follow it.
      Repo.update!(Ecto.Changeset.change(sandbox, paused_at: DateTime.truncate(DateTime.utc_now(), :second)))
      assert Archives.make_node_room(["node-a"])
      stub(Nodes, :call, fn _, _, _, _ -> flunk("must respect pause age") end)
      Archives.run()

      # The age-based sweep uses the same eligibility, while still respecting age.
      stub(Environment, :sandbox_archive_after_hours, fn -> 0 end)

      Repo.update!(
        Ecto.Changeset.change(Repo.reload!(sandbox),
          paused_at: DateTime.add(DateTime.truncate(DateTime.utc_now(), :second), -60, :second)
        )
      )

      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)
      expect(Nodes, :call, fn "node-a", "archive", _args, _opts -> {:error, "upload failed"} end)
      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
      Archives.run()
      assert Repo.reload!(sandbox).archive_upload_id == nil
      refute Archives.make_node_room(["node-a"])
    end

    test "multipart start failures use the short backoff too", %{account: account} do
      sandbox = paused_orb(account)
      expect(Storage, :multipart_start, fn _key, _account -> {:error, :unavailable} end)
      Archives.run()
      assert Repo.reload!(sandbox).archive_attempted_at
      refute Archives.make_node_room(["node-a"])

      Repo.update!(
        Ecto.Changeset.change(Repo.reload!(sandbox),
          archive_attempted_at: DateTime.add(DateTime.truncate(DateTime.utc_now(), :second), -6, :minute)
        )
      )

      assert Archives.make_node_room(["node-a"])
    end

    test "node transport interruptions abort without penalizing the Orb", %{account: account} do
      for reason <- [:not_connected, :node_disconnected, :timeout] do
        sandbox = paused_orb(account)
        expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)
        expect(Nodes, :call, fn "node-a", "archive", _args, _opts -> {:error, reason} end)
        expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)

        assert {:error, ^reason} = Archives.archive(sandbox)

        assert %Sandbox{state: :paused, node_name: "node-a", archive_upload_id: nil, archive_attempted_at: nil} =
                 Repo.reload!(sandbox)

        assert Archives.make_node_room(["node-a"])
        Repo.delete!(sandbox)
      end
    end

    test "a node-confirmed legacy pause becomes archivable and an unsynced checkpoint is safely refreshed", %{
      account: account
    } do
      sandbox = paused_orb(account, paused_at: nil, residency_work_id: "amp:old")

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => sandbox.id, "state" => "paused"}]})

      sandbox = Repo.reload!(sandbox)
      paused_at = sandbox.paused_at
      assert sandbox.residency_work_id == nil

      expect(Storage, :multipart_start, 2, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive", _args, _opts ->
        {:error, "disks were not synced by the last pause: #{sandbox.id}"}
      end)

      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
      expect(Capacity, :admit, fn actual, _opts -> {:ok, actual} end)
      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)
      expect(Nodes, :call, fn "node-a", "pause", %{sync_disks: true}, _opts -> {:ok, %{"disks_synced" => true}} end)

      assert {:ok, :skipped} = Archives.archive(sandbox)

      assert %Sandbox{state: :paused, paused_at: ^paused_at, archive_attempted_at: nil, residency_work_id: nil} =
               Repo.reload!(sandbox)

      expect(Nodes, :call, fn "node-a", "archive", _args, _opts -> archive_result() end)
      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)
      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)
      assert {:ok, %Sandbox{state: :archived, node_name: nil}} = Archives.archive(Repo.reload!(sandbox))
    end

    test "refreshing an unsynced pause still needs capacity and cannot interrupt a new turn", %{account: account} do
      sandbox = paused_orb(account)
      expect(Capacity, :admit, fn _actual, _opts -> {:error, :no_capacity} end)
      reject(&Nodes.call/4)
      assert {:error, :no_capacity} = Sandboxes.sync_paused_disks(sandbox)
      assert Repo.reload!(sandbox).state == :paused

      Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id),
        set: [state: :running, residency_work_id: "amp:new"],
        inc: [residency_epoch: 1]
      )

      assert {:ok, :skipped} = Sandboxes.sync_paused_disks(sandbox)
      assert %Sandbox{state: :running, residency_work_id: "amp:new"} = Repo.reload!(sandbox)
    end

    test "refreshing an unsynced pause is not refused by the account's sandbox limits", %{account: account} do
      {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 1, sandbox_memory_gb_limit: 4})
      sandbox_fixture(account: account, state: :running, memory_mb: 4096)
      sandbox = paused_orb(account, memory_mb: 4096)
      stub(Nodes, :await_lookup, fn _name -> {:ok, self(), %{}} end)

      # A user's resume stops at the limit...
      assert {:error, :sandbox_concurrency_limit} = Sandboxes.resume(sandbox)

      # ...but refreshing the checkpoint for its archive does not.
      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)
      expect(Nodes, :call, fn "node-a", "pause", %{sync_disks: true}, _opts -> {:ok, %{"disks_synced" => true}} end)
      assert {:ok, %Sandbox{state: :paused}} = Sandboxes.sync_paused_disks(Repo.reload!(sandbox))
    end

    test "an Orb resumed during the upload can be archived again after its next pause", %{account: account} do
      reject(&Storage.multipart_complete_upload/4)

      for result <- [archive_result(), {:error, "archive interrupted by a resume or delete"}] do
        sandbox = paused_orb(account)
        expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

        expect(Nodes, :call, fn "node-a", "archive", _args, _opts ->
          # A resume and a new pause land while the node uploads. The
          # result may arrive before or after the node notices cancellation.
          # Even when their second-precision pause time is identical, the
          # residency epoch distinguishes the newer checkpoint.
          Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id),
            inc: [residency_epoch: 2]
          )

          result
        end)

        expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
        assert {:ok, :skipped} = Archives.archive(sandbox)

        assert %Sandbox{
                 state: :paused,
                 node_name: "node-a",
                 archive_key: nil,
                 archived_at: nil,
                 archive_attempted_at: nil
               } =
                 Repo.reload!(sandbox)

        assert Archives.make_node_room(["node-a"])
        Repo.delete!(sandbox)
      end
    end

    test "an upload that never becomes readable leaves the Orb on its node", %{account: account} do
      sandbox = paused_orb(account)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)
      expect(Nodes, :call, fn "node-a", "archive", _args, _opts -> archive_result() end)
      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> {:error, :timeout} end)
      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)

      Archives.run()

      assert %Sandbox{state: :paused, node_name: "node-a", archived_at: nil} = Repo.reload!(sandbox)
    end

    test "killing an upload caller releases ownership for durable recovery", %{account: account} do
      sandbox = paused_orb(account)
      parent = self()
      supervisor = start_supervised!(Task.Supervisor)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive", _args, _opts ->
        send(parent, :transferring)
        receive do: (:finish -> archive_result())
      end)

      task = Task.Supervisor.async_nolink(supervisor, fn -> Archives.archive(sandbox) end)
      # The task claims the upload, enqueues its recovery and presigns every part
      # before it reaches the node, which a loaded CI machine can take past 100ms.
      assert_receive :transferring, 5_000
      assert %Sandbox{archive_upload_id: "upload-1", archive_attempted_at: %DateTime{}} = Repo.reload!(sandbox)
      assert [recovery] = all_enqueued(worker: RecoverArchiveUploadWorker)
      assert {:snooze, 60} = perform_job(RecoverArchiveUploadWorker, recovery.args)

      Process.exit(task.pid, :kill)
      assert {:exit, :killed} = Task.yield(task, 1_000)
      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
      assert :ok = perform_once_owner_released(recovery.args)
      assert %Sandbox{state: :paused, archive_upload_id: nil, archive_attempted_at: nil} = Repo.reload!(sandbox)
      assert [%{args: %{"sandbox_id" => id}}] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert id == sandbox.id
    end

    test "durable recovery requeues a crashed manual archive without waiting 45 minutes", %{account: account} do
      sandbox = paused_orb(account, paused_at: hours_ago(1))
      owner = %{sandbox_id: sandbox.id} |> ArchiveSandboxesWorker.new() |> Oban.insert!()
      owner = owner |> Ecto.Changeset.change(state: "executing") |> Repo.update!() |> Repo.reload!()
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive", _args, _opts ->
        # A recovery on another process/replica must not interrupt a live transfer.
        assert {:snooze, 60} =
                 fn -> Archives.recover_upload(sandbox.id, "upload-1") end
                 |> Task.async()
                 |> Task.await()

        raise DBConnection.ConnectionError, "pool full"
      end)

      assert_raise DBConnection.ConnectionError, fn -> ArchiveSandboxesWorker.perform(owner) end
      assert [recovery] = all_enqueued(worker: RecoverArchiveUploadWorker)
      assert DateTime.diff(recovery.scheduled_at, owner.inserted_at) in 299..301
      assert Repo.reload!(sandbox).archive_upload_id == "upload-1"
      assert {:error, {:invalid_state, :paused}} = Archives.request(Repo.reload!(sandbox))

      # A dead replica can leave Oban saying executing. Process ownership,
      # not that stale job state, decides whether recovery can proceed.
      assert Repo.reload!(owner).state == "executing"
      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
      expect(Oban, :insert, fn _changeset -> raise DBConnection.ConnectionError, "pool still full" end)
      assert_raise DBConnection.ConnectionError, fn -> perform_job(RecoverArchiveUploadWorker, recovery.args) end
      # Clearing the claim and requeueing commit together, so recovery can retry.
      assert Repo.reload!(sandbox).archive_upload_id == "upload-1"

      expect(Oban, :insert, fn changeset -> Mimic.call_original(Oban, :insert, [changeset]) end)
      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
      assert :ok = perform_job(RecoverArchiveUploadWorker, recovery.args)

      assert %Sandbox{state: :paused, node_name: "node-a", archive_upload_id: nil, archive_attempted_at: nil} =
               Repo.reload!(sandbox)

      assert [%{args: %{"sandbox_id" => id}}] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert id == sandbox.id

      # A replay cannot abort a newer attempt or erase its backoff.
      Repo.update!(
        Ecto.Changeset.change(Repo.reload!(sandbox),
          archive_upload_id: "new-upload",
          archive_attempted_at: DateTime.truncate(DateTime.utc_now(), :second)
        )
      )

      reject(&Storage.multipart_abort/3)
      assert :ok = perform_job(RecoverArchiveUploadWorker, recovery.args)
      assert %Sandbox{archive_upload_id: "new-upload", archive_attempted_at: %DateTime{}} = Repo.reload!(sandbox)
    end

    test "a refused finish lock discards its upload instead of leaving a completed job's claim", %{account: account} do
      sandbox = paused_orb(account)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)
      expect(Nodes, :call, fn "node-a", "archive", _args, _opts -> archive_result() end)
      expect(Sandboxes, :with_sandbox_lock, fn _id, _fun -> {:error, :locked} end)
      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
      reject(&Storage.multipart_complete_upload/4)

      assert {:error, :locked} = Archives.archive(sandbox)
      assert %Sandbox{state: :paused, archive_upload_id: nil, archive_attempted_at: nil} = Repo.reload!(sandbox)
    end

    test "recovery handles completed owners too, but never requeues a resumed Orb", %{account: account} do
      for state <- [:paused, :running] do
        sandbox = paused_orb(account, state: state, archive_key: "old", archive_upload_id: "orphan")
        owner = %{sandbox_id: sandbox.id} |> ArchiveSandboxesWorker.new() |> Oban.insert!()
        Repo.update!(Ecto.Changeset.change(owner, state: "completed"))
        expect(Storage, :multipart_abort, fn "old", "orphan", _account -> :ok end)

        assert :ok =
                 perform_job(RecoverArchiveUploadWorker, %{
                   sandbox_id: sandbox.id,
                   upload_id: "orphan"
                 })

        assert %Sandbox{state: ^state, archive_upload_id: nil, archive_attempted_at: nil} = Repo.reload!(sandbox)
        jobs = all_enqueued(worker: ArchiveSandboxesWorker)
        assert Enum.any?(jobs, &(&1.args["sandbox_id"] == sandbox.id)) == (state == :paused)
      end
    end

    test "aborts uploads whose caller died and reverts restores that never finished", %{account: account} do
      abandoned =
        paused_orb(account,
          archive_key: "k",
          archive_upload_id: "upload-old",
          archive_attempted_at: DateTime.add(DateTime.utc_now(), -2, :hour)
        )

      restoring = archived_orb(account, state: :creating, amp_orb_id: "restoring")

      Repo.update_all(from(s in Sandbox, where: s.id == ^restoring.id),
        set: [updated_at: DateTime.add(DateTime.utc_now(), -20, :minute)]
      )

      stub(Environment, :sandbox_archive_after_hours, fn -> nil end)
      expect(Storage, :multipart_abort, fn "k", "upload-old", _account -> :ok end)

      Archives.run()

      assert %Sandbox{archive_upload_id: nil, archive_key: nil, archive_attempted_at: nil, state: :paused} =
               Repo.reload!(abandoned)

      assert %Sandbox{state: :archived, node_name: nil, archive_key: key} = Repo.reload!(restoring)
      assert key == restoring.archive_key
    end

    test "deletes the archives of restored Orbs, never of archived or errored ones", %{account: account} do
      restored = archived_orb(account, state: :running, node_name: "node-a", archive_key: "restored-key")
      archived = archived_orb(account, amp_orb_id: "still-archived")
      errored = archived_orb(account, amp_orb_id: "errored", state: :error, archive_key: "errored-key")

      expect(Storage, :delete_object, fn "restored-key", _account -> :ok end)

      Archives.run()

      assert %Sandbox{archive_key: nil, archived_at: nil, archive_bytes: nil} = Repo.reload!(restored)
      assert Repo.reload!(archived).archive_key
      assert Repo.reload!(errored).archive_key == "errored-key"
    end
  end

  describe "restoring through Amp" do
    test "a spawn places an archived Orb on any node, cold boots it with fresh credentials and deletes the archive",
         %{account: account} do
      # Archives made before cooldown cleanup was fixed retain their attempt.
      sandbox = archived_orb(account, archive_attempted_at: hours_ago(1))

      expect(Storage, :generate_download_url, fn key, _account, _opts when key == sandbox.archive_key ->
        "https://s3/get"
      end)

      expect(Capacity, :place, fn %Sandbox{state: :creating, node_name: nil} = placed ->
        Repo.update!(Sandbox.update_changeset(placed, %{node_name: "node-b"}))
        {:ok, "node-b"}
      end)

      expect(Nodes, :call, fn "node-b", "create", args, opts ->
        assert args.sandbox_id == sandbox.id
        assert args.from_archive == %{url: "https://s3/get", bytes: 3 * @gib, sha256: "abc123"}
        assert opts[:timeout] > to_timeout(second: 120)
        {:ok, %{"template_tag" => "sha-new"}}
      end)

      expect(Storage, :delete_object, fn key, _account when key == sandbox.archive_key -> :ok end)

      expect(Nodes, :call, fn "node-b", "exec", %{env: env}, _opts ->
        assert env["ORB_TOKEN"] == "fresh"
        {:ok, %{"exit_code" => 0}}
      end)

      assert {:ok, %Sandbox{id: id, state: :running, node_name: "node-b"}} =
               AmpOrbs.dispatch(account, "amp-thread", %{operation: "spawn", orb_token: "fresh"})

      assert id == sandbox.id

      assert %Sandbox{archive_key: nil, archived_at: nil, archive_attempted_at: nil, residency_work_id: "amp:amp-thread"} =
               restored = Repo.reload!(sandbox)

      assert {:ok, idle} = Sandboxes.end_residency(restored)
      expect(Nodes, :call, fn "node-b", "pause", _args, _opts -> {:ok, %{}} end)
      assert {:ok, %{state: :paused}} = Sandboxes.pause(idle)
      # The sweep leaves an Orb paused under ten minutes alone.
      Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id), set: [paused_at: minutes_ago(11)])

      stub(Nodes, :connected_nodes, fn ->
        [Map.merge(@node, %{name: "node-b", disk: %{budget_bytes: 20 * @gib}})]
      end)

      Archives.run()
      assert [job] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert job.args == %{"disk_pressure" => true, "node_names" => ["node-b"]}

      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)
      expect(Nodes, :call, fn "node-b", "archive", _args, _opts -> archive_result() end)
      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)
      expect(Nodes, :call, fn "node-b", "delete", _args, _opts -> {:ok, %{}} end)
      assert :ok = perform_job(ArchiveSandboxesWorker, job.args)
      assert Repo.reload!(sandbox).state == :archived
    end

    test "an archive with memory resumes warm on a node of its kind and stays until that node loaded it",
         %{account: account} do
      memory = %{"tail_offset" => 900, "tail_sha256" => "tail", "compat" => "zen5", "node" => "node-d"}
      sandbox = archived_orb(account, archive_memory: memory)
      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)

      expect(Capacity, :place, fn placed, filter, opts ->
        assert opts[:avoid] == ["node-d"]
        assert filter.(%{name: "node-b", snapshot_compat: "zen5"})
        refute filter.(%{name: "node-a", snapshot_compat: "zen4"})
        refute filter.(%{name: "node-c"})
        Repo.update!(Sandbox.update_changeset(placed, %{node_name: "node-b"}))
        {:ok, "node-b"}
      end)

      expect(Nodes, :call, fn "node-b", "create", args, _opts ->
        assert args.from_archive ==
                 %{url: "https://s3/get", bytes: 3 * @gib, sha256: "abc123", tail_offset: 900, tail_sha256: "tail"}

        {:ok, %{"memory_pending" => true}}
      end)

      stub(Nodes, :call, fn "node-b", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)
      stub(Storage, :delete_object, fn _key, _account -> flunk("the archive went while its memory was loading") end)

      # A `run/0` on another replica can land as soon as the row is running,
      # here while its idle pause is scheduled (production, 2026-11-25).
      stub(Capacity, :shared_node?, fn _name -> false end)

      expect(Capacity, :shared_node?, fn _name ->
        Archives.run()
        false
      end)

      assert {:ok, %Sandbox{state: :running}} =
               AmpOrbs.dispatch(account, "amp-thread", %{operation: "spawn", orb_token: "fresh"})

      assert %Sandbox{archive_key: key, archive_memory: %{"loading_since" => _}} = Repo.reload!(sandbox)
      assert key == sandbox.archive_key
      Archives.run()
      assert Repo.reload!(sandbox).archive_key == key

      # Only the node holding it can report it loaded.
      Sandboxes.handle_node_event("node-a", %{"event" => "memory_loaded", "sandbox_id" => sandbox.id})
      assert Repo.reload!(sandbox).archive_key == key

      expect(Storage, :delete_object, fn ^key, _account -> :ok end)
      Sandboxes.handle_node_event("node-b", %{"event" => "memory_loaded", "sandbox_id" => sandbox.id})
      assert %Sandbox{archive_key: nil, archive_memory: nil, archived_at: nil} = Repo.reload!(sandbox)
    end

    test "an archive with lazy disks restores only on nodes that read them", %{account: account} do
      memory = %{
        "tail_offset" => 900,
        "tail_sha256" => "tail",
        "compat" => "zen5",
        "node" => "node-d",
        "lazy_disks" => true
      }

      archived_orb(account, archive_memory: memory)
      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)

      expect(Capacity, :place, fn _placed, warm, [avoid: ["node-d"]] ->
        refute warm.(%{name: "node-b", snapshot_compat: "zen5"})
        assert warm.(%{name: "node-b", snapshot_compat: "zen5", lazy_disks: true})
        {:error, :no_node}
      end)

      # Without a node of its kind it cold boots, still only where the disks
      # can be read.
      expect(Capacity, :place, fn placed, any ->
        refute any.(%{name: "node-a", snapshot_compat: "zen4"})
        assert any.(%{name: "node-a", snapshot_compat: "zen4", lazy_disks: true})
        Repo.update!(Sandbox.update_changeset(placed, %{node_name: "node-a"}))
        {:ok, "node-a"}
      end)

      expect(Nodes, :call, fn "node-a", "create", args, _opts ->
        assert args.from_archive.lazy_disks
        {:ok, %{}}
      end)

      stub(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)
      expect(Storage, :delete_object, fn _key, _account -> :ok end)

      assert {:ok, %Sandbox{state: :running, node_name: "node-a"}} =
               AmpOrbs.dispatch(account, "amp-thread", %{operation: "spawn", orb_token: "fresh"})
    end

    test "a warm restore avoids nodes still loading another restore's memory", %{account: account} do
      memory = %{"tail_offset" => 900, "tail_sha256" => "tail", "compat" => "zen5", "node" => "node-d"}
      loading = Map.put(memory, "loading_since", DateTime.to_iso8601(DateTime.utc_now()))
      restored = [account: account, amp_orb_id: nil, archived_at: hours_ago(1)]

      # Booting from its archive on node-c, its memory still loading on
      # node-e; node-f's has loaded, and node-g's report went missing long ago.
      sandbox_fixture(restored ++ [state: :creating, node_name: "node-c", archive_memory: memory])
      sandbox_fixture(restored ++ [state: :running, node_name: "node-e", archive_memory: loading])
      sandbox_fixture(restored ++ [state: :running, node_name: "node-f", archive_memory: Map.put(memory, "loaded", true)])

      stale = sandbox_fixture(restored ++ [state: :running, node_name: "node-g", archive_memory: loading])
      Repo.update_all(from(s in Sandbox, where: s.id == ^stale.id), set: [updated_at: hours_ago(1)])

      archived_orb(account, archive_memory: memory)
      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)

      expect(Capacity, :place, fn _placed, _warm, [avoid: avoid] ->
        assert Enum.sort(avoid) == ["node-c", "node-d", "node-e"]
        {:error, :no_capacity}
      end)

      assert {:error, _reason} = AmpOrbs.dispatch(account, "amp-thread", %{operation: "spawn", orb_token: "fresh"})
    end

    # A full kind is the same as an absent one: in production (2026-11-27) a
    # microcode rollout left kinds of two or three nodes, and Orbs waited on
    # full ones for hours while other nodes stood half empty.
    for {reason, why} <- [no_node: "no node of its kind is connected", no_capacity: "every node of its kind is full"] do
      test "an archive with memory cold boots elsewhere when #{why}", %{account: account} do
        sandbox =
          archived_orb(account, archive_memory: %{"tail_offset" => 900, "tail_sha256" => "tail", "compat" => "zen5"})

        stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)
        expect(Capacity, :place, fn _placed, _warm, [avoid: []] -> {:error, unquote(reason)} end)

        expect(Capacity, :place, fn placed, any ->
          assert any.(%{name: "node-a", snapshot_compat: "zen4"})
          Repo.update!(Sandbox.update_changeset(placed, %{node_name: "node-a"}))
          {:ok, "node-a"}
        end)

        expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)
        stub(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)
        expect(Storage, :delete_object, fn _key, _account -> :ok end)

        assert {:ok, %Sandbox{state: :running, node_name: "node-a"}} =
                 AmpOrbs.dispatch(account, "amp-thread", %{operation: "spawn", orb_token: "fresh"})

        assert Repo.reload!(sandbox).archive_key == nil
      end
    end

    test "an unsynced pause archived with its memory never cold boots", %{account: account} do
      sandbox = paused_orb(account, amp_orb_id: "amp-thread")
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive", %{memory: true}, _opts ->
        {:ok, result} = archive_result()

        {:ok,
         Map.merge(result, %{"disks_synced" => false, "tail_offset" => 900, "tail_sha256" => "tail", "compat" => "zen5"})}
      end)

      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)
      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)
      assert {:ok, %Sandbox{state: :archived, archive_memory: %{"warm_only" => true}}} = Archives.archive(sandbox)

      # No node of its kind is connected, or none has room: it waits instead
      # of cold booting.
      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)
      expect(Capacity, :place, fn _placed, _warm, [avoid: ["node-a"]] -> {:error, :no_node} end)
      expect(Capacity, :place, fn _placed, _warm, [avoid: ["node-a"]] -> {:error, :no_capacity} end)
      reject(&Capacity.place/2)
      stub(Storage, :delete_object, fn _key, _account -> flunk("the only copy of an unsynced Orb went") end)

      for _attempt <- 1..2 do
        assert {:error, :no_capacity} =
                 AmpOrbs.dispatch(account, "amp-thread", %{operation: "spawn", orb_token: "fresh"})
      end

      assert %Sandbox{state: :archived, archive_key: key} = Repo.reload!(sandbox)
      assert is_binary(key)
    end

    test "a memory report that beats the create answer still lets the archive go", %{account: account} do
      # The restore placed it and waits on the node's create answer.
      sandbox =
        archived_orb(account,
          state: :creating,
          node_name: "node-b",
          archive_memory: %{"tail_offset" => 900, "tail_sha256" => "tail", "compat" => "zen5"}
        )

      stub(Storage, :delete_object, fn _key, _account -> flunk("the archive went before the restore finished") end)
      Sandboxes.handle_node_event("node-b", %{"event" => "memory_loaded", "sandbox_id" => sandbox.id})
      assert Repo.reload!(sandbox).archive_key == sandbox.archive_key

      loaded = Repo.reload!(sandbox)
      assert Archives.memory_loading_attrs(loaded) == %{}
      running = loaded |> Sandbox.update_changeset(%{state: :running}) |> Repo.update!()
      expect(Storage, :delete_object, fn _key, _account -> :ok end)
      assert :ok = Archives.delete_restored(running)
      assert Repo.reload!(sandbox).archive_key == nil
    end

    # A server rollout closes the node's socket while it downloads the archive
    # (production, 2026-12). The node keeps restoring, refuses a second create
    # under the same id, and a second copy elsewhere would race it for the
    # archive, so the restore is followed on that node instead.
    test "a restore whose node connection dropped is followed on that node once it reconnects", %{account: account} do
      memory = %{"tail_offset" => 900, "tail_sha256" => "tail", "compat" => "zen5"}
      sandbox = archived_orb(account, archive_memory: memory)
      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)

      expect(Capacity, :place, fn placed, _filter, _opts ->
        Repo.update!(Sandbox.update_changeset(placed, %{node_name: "node-b"}))
        {:ok, "node-b"}
      end)

      expect(Nodes, :call, fn "node-b", "create", _args, _opts -> {:error, :node_disconnected} end)
      expect(Nodes, :await_lookup, 2, fn "node-b", _wait_ms -> {:ok, self(), %{name: "node-b"}} end)
      id = sandbox.id
      expect(Nodes, :call, fn "node-b", "status", %{sandbox_id: ^id}, _opts -> {:ok, %{"state" => "creating"}} end)

      expect(Nodes, :call, fn "node-b", "status", %{sandbox_id: ^id}, _opts ->
        {:ok, %{"state" => "running", "template_tag" => "sha-new"}}
      end)

      stub(Nodes, :call, fn "node-b", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)
      stub(Storage, :delete_object, fn _key, _account -> flunk("the archive went while its memory may be loading") end)

      assert {:ok, %Sandbox{state: :running, node_name: "node-b", template_tag: "sha-new"}} =
               AmpOrbs.dispatch(account, "amp-thread", %{operation: "spawn", orb_token: "fresh"})

      assert %Sandbox{archive_key: key, archive_memory: %{"loading_since" => _}} = Repo.reload!(sandbox)
      assert key == sandbox.archive_key
    end

    test "a restore the node never received is sent to it again once it reconnects", %{account: account} do
      sandbox = archived_orb(account)
      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)

      expect(Capacity, :place, fn placed ->
        Repo.update!(Sandbox.update_changeset(placed, %{node_name: "node-b"}))
        {:ok, "node-b"}
      end)

      expect(Nodes, :call, fn "node-b", "create", args, _opts ->
        send(self(), {:first_create, args})
        {:error, :not_connected}
      end)

      expect(Nodes, :await_lookup, fn "node-b", _wait_ms -> {:ok, self(), %{name: "node-b"}} end)
      expect(Nodes, :call, fn "node-b", "status", _args, _opts -> {:error, "sandbox not found: #{sandbox.id}"} end)

      expect(Nodes, :call, fn "node-b", "create", args, opts ->
        assert_received {:first_create, ^args}
        assert opts[:timeout] <= to_timeout(second: 200)
        {:ok, %{"template_tag" => "sha-new"}}
      end)

      stub(Nodes, :call, fn "node-b", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)
      expect(Storage, :delete_object, fn key, _account when key == sandbox.archive_key -> :ok end)

      assert {:ok, %Sandbox{state: :running, node_name: "node-b"}} =
               AmpOrbs.dispatch(account, "amp-thread", %{operation: "spawn", orb_token: "fresh"})
    end

    # A deploy replaced the daemon's Pod mid-restore; the new Pod came back
    # at its 1 GiB floor and the restore sent to it again OOM-killed its vmm
    # container (production, 2026-12-14).
    test "a lost restore is not sent again to a replaced daemon that cannot hold it", %{account: account} do
      sandbox = archived_orb(account)
      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)

      expect(Capacity, :place, fn placed ->
        Repo.update!(Sandbox.update_changeset(placed, %{node_name: "node-b"}))
        {:ok, "node-b"}
      end)

      expect(Nodes, :call, fn "node-b", "create", _args, _opts -> {:error, :node_disconnected} end)

      expect(Nodes, :await_lookup, fn "node-b", _wait_ms ->
        {:ok, self(),
         %{
           name: "node-b",
           capacity: %{memory_bytes: 1024 * 1024 * 1024, cpus: 16},
           elastic: %{
             pod_name: "sandboxd-new",
             memory_floor_bytes: 1024 * 1024 * 1024,
             memory_ceiling_bytes: 64 * 1024 * 1024 * 1024
           }
         }}
      end)

      expect(Nodes, :call, fn "node-b", "status", _args, _opts -> {:error, "sandbox not found: #{sandbox.id}"} end)
      reject(&Storage.delete_object/2)

      assert {:error, :node_disconnected} =
               AmpOrbs.dispatch(account, "amp-thread", %{operation: "spawn", orb_token: "fresh"})

      assert %Sandbox{state: :archived, node_name: nil, archive_key: key} = Repo.reload!(sandbox)
      assert key == sandbox.archive_key
    end

    test "a restore whose node does not come back keeps the Orb archived", %{account: account} do
      sandbox = archived_orb(account)
      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)

      expect(Capacity, :place, fn placed ->
        Repo.update!(Sandbox.update_changeset(placed, %{node_name: "node-b"}))
        {:ok, "node-b"}
      end)

      expect(Nodes, :call, fn "node-b", "create", _args, _opts -> {:error, :node_disconnected} end)
      expect(Nodes, :await_lookup, fn "node-b", _wait_ms -> {:error, :not_connected} end)
      reject(&Storage.delete_object/2)

      assert {:error, :node_disconnected} =
               AmpOrbs.dispatch(account, "amp-thread", %{operation: "spawn", orb_token: "fresh"})

      assert %Sandbox{state: :archived, node_name: nil, archive_key: key} = Repo.reload!(sandbox)
      assert key == sandbox.archive_key
    end

    test "a failed restore keeps the Orb archived for the next spawn", %{account: account} do
      sandbox = archived_orb(account)
      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)

      expect(Capacity, :place, fn placed ->
        Repo.update!(Sandbox.update_changeset(placed, %{node_name: "node-b"}))
        {:ok, "node-b"}
      end)

      expect(Nodes, :call, fn "node-b", "create", _args, _opts -> {:error, "restoring archive: checksum mismatch"} end)
      reject(&Storage.delete_object/2)

      assert {:error, "restoring archive: checksum mismatch"} =
               AmpOrbs.dispatch(account, "amp-thread", %{operation: "spawn", orb_token: "fresh"})

      assert %Sandbox{state: :archived, node_name: nil, archive_key: key} = Repo.reload!(sandbox)
      assert key == sandbox.archive_key

      # Going back to archived is no transition, so the failure records its own event, with the node it failed on.
      assert [%{node_name: "node-b", error_message: "restoring archive: checksum mismatch"}] = failed_events(sandbox)
    end

    test "a restore every node refuses waits for an archive upload freeing room, and fails at once without one",
         %{account: account} do
      sandbox = archived_orb(account)
      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)

      # Nothing is freeing room: Amp gets the refusal now and retries.
      expect(Capacity, :place, fn _placed -> {:error, :no_capacity} end)

      assert {:error, :no_capacity} =
               AmpOrbs.dispatch(account, "amp-thread", %{operation: "spawn", orb_token: "fresh"})

      assert %Sandbox{state: :archived, node_name: nil} = Repo.reload!(sandbox)
      # A refusal for room started nothing, as for a create.
      assert failed_events(sandbox) == []

      # Another Orb uploads from node-a, so the restore places again until
      # that room arrives instead of failing.
      uploading = paused_orb(account, archive_upload_id: "upload-1")
      refute uploading.id == sandbox.id
      expect(Capacity, :place, 2, fn _placed -> {:error, :no_capacity} end)

      expect(Capacity, :place, fn %Sandbox{node_name: nil} = placed ->
        Repo.update!(Sandbox.update_changeset(placed, %{node_name: "node-a"}))
        {:ok, "node-a"}
      end)

      expect(Nodes, :call, fn "node-a", "create", %{from_archive: _}, _opts -> {:ok, %{"template_tag" => "sha-new"}} end)
      stub(Storage, :delete_object, fn _key, _account -> :ok end)
      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)

      assert {:ok, %Sandbox{state: :running, node_name: "node-a"}} =
               AmpOrbs.dispatch(account, "amp-thread", %{operation: "spawn", orb_token: "fresh"})
    end

    test "pausing an archived Orb is a no-op and deleting it deletes the archive", %{account: account} do
      sandbox = archived_orb(account)
      reject(&Nodes.call/4)
      assert {:ok, %Sandbox{state: :archived}} = AmpOrbs.dispatch(account, "amp-thread", %{operation: "pause"})

      expect(Storage, :delete_object, fn key, _account when key == sandbox.archive_key -> {:error, :unavailable} end)
      assert {:error, :unavailable} = AmpOrbs.dispatch(account, "amp-thread", %{operation: "delete"})
      assert Repo.reload!(sandbox).archive_key == sandbox.archive_key

      expect(Storage, :delete_object, fn _key, _account -> :ok end)
      assert {:ok, nil} = AmpOrbs.dispatch(account, "amp-thread", %{operation: "delete"})
      refute Repo.reload(sandbox)
    end
  end

  describe "macOS sessions" do
    defp mac(name, opts \\ []) do
      %{
        name: name,
        platform: "darwin",
        archives: Keyword.get(opts, :archives, true),
        generation: "uid-#{name}",
        control_uid: "control-#{name}",
        capacity: %{memory_bytes: 24 * @gib, cpus: 8},
        templates: [%{name: "macos", ready: true, tag: Keyword.get(opts, :tag, "image:26.1"), rootfs_bytes: 100 * @gib}],
        admission: %{
          "allow" => Keyword.get(opts, :allow, true),
          "memory_bytes" => 24 * @gib,
          "cpu_milli" => 8000,
          "slots" => 2,
          "node_uid" => "uid-#{name}",
          "control_uid" => "control-#{name}",
          "observed_at" => DateTime.to_iso8601(DateTime.utc_now())
        }
      }
    end

    defp connect(nodes) do
      stub(Nodes, :connected_nodes, fn -> nodes end)

      stub(Nodes, :lookup, fn name ->
        case Enum.find(nodes, &(&1.name == name)) do
          nil -> {:error, :not_connected}
          node -> {:ok, self(), node}
        end
      end)
    end

    test "the encryption drain gives up a macOS host's disk copies only while its grant is denied", %{account: account} do
      stub(Nodes, :call, fn "mac-a", "delete_disks", _args, _opts -> {:ok, %{}} end)
      archived = disk_snapshot_fixture(account: account, archived_at: DateTime.utc_now(), node_name: "mac-a")

      connect([mac("mac-a")])
      assert %{reclaiming: false, empty: false} = Archives.encryption_drain("mac-a")
      assert Repo.reload!(archived).node_name == "mac-a"

      # The encryption rollout's maintenance denies the grant.
      connect([mac("mac-a", allow: false)])
      assert %{reclaiming: true} = Archives.encryption_drain("mac-a")
      assert Repo.reload!(archived).node_name == nil
      assert %{reclaiming: true, empty: true} = Archives.encryption_drain("mac-a")
    end

    defp evicted(account, node, opts \\ []) do
      [
        account: account,
        platform: :darwin,
        template: "macos",
        template_tag: "image:26.1",
        vcpus: 4,
        memory_mb: 8192,
        state: :paused,
        resident: false,
        node_name: node.name,
        node_uid: node.generation,
        paused_at: hours_ago(1)
      ]
      |> Keyword.merge(opts)
      |> sandbox_fixture()
    end

    test "a host CI reserves moves its evicted sessions to storage, disks only, and another Mac with the image restores them",
         %{account: account} do
      reserved = mac("mac-a", allow: false)
      connect([reserved])
      session = evicted(account, reserved)
      # Held in memory on its host: nothing to upload yet.
      evicted(account, reserved, resident: true, paused_at: hours_ago(2))

      report = %{"platform" => "darwin", "generation" => reserved.generation, "sandboxes" => []}
      assert :ok = Sandboxes.reconcile_node_report("mac-a", report)
      assert [%{args: %{"node_names" => ["mac-a"], "ci" => true} = args}] = all_enqueued(worker: ArchiveSandboxesWorker)

      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "mac-a", "archive", args, opts ->
        assert args.sandbox_id == session.id
        # A Mac refuses a command without the incarnation it is for.
        assert args.node_uid == reserved.generation
        refute Map.has_key?(args, :memory) or Map.has_key?(args, :lazy_disks)
        assert opts[:timeout] >= to_timeout(minute: 30)
        archive_result()
      end)

      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)

      expect(Nodes, :call, fn "mac-a", "delete", %{sandbox_id: id, node_uid: "uid-mac-a"}, _opts when id == session.id ->
        {:ok, %{}}
      end)

      assert :ok = perform_job(ArchiveSandboxesWorker, args)

      assert %Sandbox{state: :archived, node_name: nil, archive_memory: nil} = archived = Repo.reload!(session)

      # A Mac that restores archives and already runs the archived image goes
      # first, ahead of one that would pull it; one without archives never.
      connect([
        reserved,
        mac("mac-b", archives: false),
        mac("mac-c", tag: "image:26.2"),
        mac("mac-d")
      ])

      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)

      expect(Nodes, :call, fn "mac-d", "create", args, opts ->
        assert args.sandbox_id == session.id
        assert args.template_tag == "image:26.1"
        assert args.node_uid == "uid-mac-d"
        assert args.from_archive == %{url: "https://s3/get", bytes: 2 * @gib, sha256: "deadbeef"}
        assert opts[:timeout] >= to_timeout(minute: 30)
        {:ok, %{"template_tag" => "image:26.1"}}
      end)

      stub(Storage, :delete_object, fn _key, _account -> :ok end)

      assert {:ok, %Sandbox{state: :running, node_name: "mac-d", node_uid: "uid-mac-d", resident: true}} =
               Sandboxes.resume(archived)
    end

    # On 2026-12-21 a resume CI refused archived a simulator's Mac a minute
    # after its create; the restore cold booted it without the simulator,
    # which still showed `ready` and answered `device_not_booted`.
    test "a host CI reserves keeps an evicted simulator host, whose simulators an archive would lose",
         %{account: account} do
      reserved = mac("mac-a", allow: false)
      connect([reserved])
      host = evicted(account, reserved, simulator_host: true)

      report = %{"platform" => "darwin", "generation" => reserved.generation, "sandboxes" => []}
      assert :ok = Sandboxes.reconcile_node_report("mac-a", report)
      assert :ok = Archives.move_off(host)
      assert {:error, {:invalid_state, :paused}} = Archives.request(host)

      assert [] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert %Sandbox{state: :paused, node_name: "mac-a"} = Repo.reload!(host)
    end

    test "an archived session restores on a Mac running a newer image, which pulls the archived one",
         %{account: account} do
      connect([mac("mac-b", archives: false), mac("mac-c", tag: "image:26.2")])

      session =
        evicted(account, mac("mac-a"),
          state: :archived,
          node_name: nil,
          archive_key: "k",
          archive_bytes: 1,
          archive_sha256: "s",
          archived_at: hours_ago(1)
        )

      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)
      stub(Storage, :delete_object, fn _key, _account -> :ok end)

      expect(Nodes, :call, fn "mac-c", "create", %{template_tag: "image:26.1", node_uid: "uid-mac-c"}, _opts ->
        {:ok, %{"template_tag" => "image:26.1"}}
      end)

      assert {:ok, %Sandbox{state: :running, node_name: "mac-c", template_tag: "image:26.1"}} =
               Sandboxes.resume(session)
    end

    # On 2026-12-02 production moved every Xcode into bundles, and Macs
    # stopped offering `macos-xcode-*` templates: every archived session of
    # one was refused by every host as if the fleet were full.
    test "an archived session of an Xcode a bundle now holds restores under the bundle's template of it",
         %{account: account} do
      stub(Environment, :macos_sandbox_xcode_versions, fn -> ["26.6"] end)

      stub(Environment, :macos_sandbox_bundles, fn ->
        [%{name: "bundle-26", os_version: "macos-26", xcode_versions: ["26.1.1", "26.6"]}]
      end)

      bundled = mac("mac-c", tag: "image:bundle-26")
      bundled = %{bundled | templates: Enum.map(bundled.templates, &%{&1 | name: "macos-bundle-26-xcode-26-1-1"})}
      connect([bundled])

      session =
        evicted(account, mac("mac-a"),
          template: "macos-xcode-26-1-1",
          state: :archived,
          node_name: nil,
          archive_key: "k",
          archive_bytes: 1,
          archive_sha256: "s",
          archived_at: hours_ago(1)
        )

      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)
      stub(Storage, :delete_object, fn _key, _account -> :ok end)

      # The archived image can have a base the Mac lacks, 60 to 170 GB: a Mac
      # without the room for it refuses, and the caller hears why, not that
      # every host is busy. The session stays archived.
      expect(Nodes, :call, fn "mac-c", "create", _args, _opts ->
        {:error,
         "macOS sandbox capacity unavailable: no room to pull the archived image ghcr.io/tuist/tuist-runner@sha256:aa"}
      end)

      assert {:error, {:host_busy, :archived_image_room}} = Sandboxes.resume(session)

      assert %Sandbox{state: :archived, node_name: nil, error_message: "no Mac has the disk room" <> _} =
               Repo.reload!(session)

      assert failed_events(session) == []

      expect(Nodes, :call, fn "mac-c",
                              "create",
                              %{
                                template: "macos-bundle-26-xcode-26-1-1",
                                template_tag: "image:26.1",
                                xcode_version: "26.1.1"
                              },
                              _opts ->
        {:ok, %{"template_tag" => "image:26.1"}}
      end)

      assert {:ok, %Sandbox{state: :running, node_name: "mac-c"}} = Sandboxes.resume(session)
    end

    # On 2026-12-07 pulls of archived images ran past the 30 minutes a
    # restore's create allows, and every tart-kubelet restart cancelled one.
    # The Mac now pulls in the background and refuses the restore until it
    # is done; the next resume goes back to it rather than starting another
    # pull elsewhere.
    test "an archived session whose image a Mac is downloading stays archived and resumes on that Mac",
         %{account: account} do
      connect([mac("mac-c", tag: "image:27.0"), mac("mac-d", tag: "image:27.0")])
      tag = "image:26.1-#{System.unique_integer([:positive])}"

      session =
        evicted(account, mac("mac-a"),
          template_tag: tag,
          state: :archived,
          node_name: nil,
          archive_key: "k",
          archive_bytes: 1,
          archive_sha256: "s",
          archived_at: hours_ago(1)
        )

      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)
      stub(Storage, :delete_object, fn _key, _account -> :ok end)
      test_pid = self()

      expect(Nodes, :call, fn node_name, "create", %{template_tag: ^tag}, _opts ->
        send(test_pid, {:pulling_on, node_name})
        {:error, "macOS archived image downloading: ghcr.io/tuist/tuist-runner@sha256:aa"}
      end)

      # A command waits through a refusal its host clears within seconds, not
      # one that takes the pull's 10 to 60 minutes: one create, one failure.
      assert {:error, {:host_busy, :archived_image_pulling}} = Commands.start(session, %{command: "true"})
      assert_received {:pulling_on, pulling_on}

      # The API's `retry-after` asks for the 10 minutes its message does.
      assert %{status: :service_unavailable, code: "archived_image_downloading", retry_after: 600} =
               Query.error({:host_busy, :archived_image_pulling})

      assert %Sandbox{state: :archived, node_name: nil, error_message: "a Mac is downloading" <> _} =
               Repo.reload!(session)

      # The caller's resume failed, so `sandbox_events` counts it, with the Mac.
      assert [%{node_name: ^pulling_on, error_message: "a Mac is downloading" <> _}] = failed_events(session)

      # A sandbox on the Mac that pulled ranks it below the other one.
      evicted(account, %{name: pulling_on, generation: "uid-#{pulling_on}"}, state: :running, resident: true)

      expect(Nodes, :call, fn ^pulling_on, "create", %{template_tag: ^tag}, _opts ->
        {:ok, %{"template_tag" => tag}}
      end)

      assert {:ok, %Sandbox{state: :running, node_name: ^pulling_on}} = Sandboxes.resume(session)
    end

    # From 2026-12-08 to 12-19 every pull on an encrypted store failed as it
    # saved the image, and each resume went back to the Mac whose pull had
    # failed. A Mac that answers its pull failed is no longer preferred.
    test "an archived session whose image pull failed on a Mac is placed again on the next resume",
         %{account: account} do
      connect([mac("mac-c", tag: "image:27.0"), mac("mac-d", tag: "image:27.0")])
      tag = "image:26.1-#{System.unique_integer([:positive])}"

      session =
        evicted(account, mac("mac-a"),
          template_tag: tag,
          state: :archived,
          node_name: nil,
          archive_key: "k",
          archive_bytes: 1,
          archive_sha256: "s",
          archived_at: hours_ago(1)
        )

      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)
      stub(Storage, :delete_object, fn _key, _account -> :ok end)
      test_pid = self()

      expect(Nodes, :call, fn node_name, "create", %{template_tag: ^tag}, _opts ->
        send(test_pid, {:pulling_on, node_name})
        {:error, "macOS archived image downloading: ghcr.io/tuist/tuist-runner@sha256:aa"}
      end)

      assert {:error, {:host_busy, :archived_image_pulling}} = Sandboxes.resume(session)
      assert_received {:pulling_on, pulling_on}
      [other] = ["mac-c", "mac-d"] -- [pulling_on]

      expect(Nodes, :call, fn ^pulling_on, "create", %{template_tag: ^tag}, _opts ->
        {:error,
         "preparing archived image ghcr.io/tuist/tuist-runner@sha256:aa: tart pull: exit status 1 (stderr: Error: The file couldn't be saved in the folder \"tuist-runner\".)"}
      end)

      assert {:error, _reason} = Sandboxes.resume(session)
      assert %Sandbox{state: :archived} = Repo.reload!(session)

      # A sandbox on the Mac whose pull failed ranks it below the other one,
      # which placement now picks.
      evicted(account, %{name: pulling_on, generation: "uid-#{pulling_on}"}, state: :running, resident: true)

      expect(Nodes, :call, fn ^other, "create", %{template_tag: ^tag}, _opts ->
        {:ok, %{"template_tag" => tag}}
      end)

      assert {:ok, %Sandbox{state: :running, node_name: ^other}} = Sandboxes.resume(session)
    end

    test "an archived session whose restore failed on a Mac is not restored on another one right away",
         %{account: account} do
      connect([mac("mac-c"), mac("mac-d")])

      session =
        evicted(account, mac("mac-a"),
          state: :archived,
          node_name: nil,
          archive_key: "k",
          archive_bytes: 1,
          archive_sha256: "s",
          archived_at: hours_ago(1)
        )

      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)

      # The guest never answered on the first Mac (2026-12-21). Only one Mac
      # gets the restore: the next resume answers without placing it.
      expect(Nodes, :call, fn _node, "create", _args, _opts ->
        {:error,
         "context deadline exceeded\ncontext deadline exceeded\nguest returned no completion proof\nsignal: killed"}
      end)

      assert {:error, "context deadline exceeded" <> _} = Sandboxes.resume(session)
      assert {:error, {:host_busy, :archive_restore_failed} = reason} = Sandboxes.resume(session)
      assert %Sandbox{state: :archived} = Repo.reload!(session)
      assert %{status: :service_unavailable, code: "archive_restore_failed", retry_after: 600} = Query.error(reason)
    end

    test "an archived session a Mac refuses restores on the next one, trying Macs without a warm VM first",
         %{account: account} do
      warm = mac("mac-w")
      warm = %{warm | templates: Enum.map(warm.templates, &Map.put(&1, :warm, ["4x8192"]))}
      # One granted slot to mac-x's two, so mac-y is tried after it.
      connect([warm, mac("mac-x"), put_in(mac("mac-y").admission["slots"], 1)])

      session =
        evicted(account, mac("mac-a"),
          state: :archived,
          node_name: nil,
          archive_key: "k",
          archive_bytes: 1,
          archive_sha256: "s",
          archived_at: hours_ago(1)
        )

      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)
      stub(Storage, :delete_object, fn _key, _account -> :ok end)

      # A restore cannot claim the warm VM, which holds one of its host's slots.
      expect(Nodes, :call, 2, fn
        "mac-x", "create", %{node_uid: "uid-mac-x"}, _opts -> {:error, "macOS sandbox capacity unavailable"}
        "mac-y", "create", %{node_uid: "uid-mac-y"}, _opts -> {:ok, %{"template_tag" => "image:26.1"}}
      end)

      assert {:ok, %Sandbox{state: :running, node_name: "mac-y", node_uid: "uid-mac-y"}} = Sandboxes.resume(session)
    end

    test "an archived session waits while no Mac restores archives", %{account: account} do
      connect([mac("mac-b", archives: false)])

      session =
        evicted(account, mac("mac-a"),
          state: :archived,
          node_name: nil,
          archive_key: "k",
          archive_bytes: 1,
          archive_sha256: "s",
          archived_at: hours_ago(1)
        )

      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)
      reject(&Nodes.call/4)

      assert {:error, :no_capacity} = Sandboxes.resume(session)
      assert %Sandbox{state: :archived, archive_key: "k"} = Repo.reload!(session)
    end

    test "a resume its host refuses for room queues the session's archive, unless it is still resident",
         %{account: account} do
      full = put_in(mac("mac-a").admission["slots"], 0)
      connect([full])
      session = evicted(account, full)
      resident = evicted(account, full, resident: true)

      assert {:error, {:host_busy, :full}} = Sandboxes.resume(session)
      assert {:error, {:host_busy, :full}} = Sandboxes.resume(resident)
      assert [%{args: %{"sandbox_id" => id}}] = all_enqueued(worker: ArchiveSandboxesWorker)
      assert id == session.id
    end

    test "the pause-age sweep archives an evicted Mac sandbox of any source, but not a resident one",
         %{account: account} do
      host = mac("mac-a")
      connect([host])
      # Created through the API: neither an Orb nor a Claude Code session.
      plain = evicted(account, host, paused_at: hours_ago(25))
      resident = evicted(account, host, resident: true, paused_at: hours_ago(48))
      plain_id = plain.id

      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "mac-a", "archive", %{sandbox_id: ^plain_id, node_uid: "uid-mac-a"}, _ ->
        archive_result()
      end)

      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)
      expect(Nodes, :call, fn "mac-a", "delete", %{sandbox_id: ^plain_id}, _opts -> {:ok, %{}} end)

      Archives.run()

      assert %Sandbox{state: :archived, node_name: nil} = Repo.reload!(plain)
      assert %Sandbox{state: :paused, node_name: "mac-a"} = Repo.reload!(resident)
    end

    test "a host without archives, or whose grant allows sandboxes, keeps its sessions", %{account: account} do
      older = mac("mac-a", allow: false, archives: false)
      connect([older])
      session = evicted(account, older, amp_orb_id: "orb-mac", paused_at: hours_ago(30))
      reject(&Nodes.call/4)
      reject(&Storage.multipart_start/2)

      assert {:ok, :skipped} = Archives.archive_oldest_on(["mac-a"], ci: true)
      # Backed off, so it does not hold the head of every run's candidates.
      assert %Sandbox{state: :paused, archive_attempted_at: %DateTime{}} = Repo.reload!(session)

      open = mac("mac-b")
      connect([open])
      evicted(account, open)
      assert :ok = Sandboxes.reconcile_node_report("mac-b", %{"platform" => "darwin", "sandboxes" => []})
      assert [] = all_enqueued(worker: ArchiveSandboxesWorker)
    end

    test "a restore downloading its disk for longer than a Linux one is not reverted", %{account: account} do
      restoring =
        evicted(account, mac("mac-a"), state: :creating, archive_key: "k", archived_at: hours_ago(1))

      stuck = evicted(account, mac("mac-a"), state: :creating, archive_key: "k", archived_at: hours_ago(1))
      linux = archived_orb(account, state: :creating, node_name: "node-a")

      for {sandbox, minutes} <- [{restoring, 20}, {stuck, 36}, {linux, 20}] do
        Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id),
          set: [updated_at: DateTime.add(DateTime.utc_now(), -minutes, :minute)]
        )
      end

      Archives.run()

      assert Repo.reload!(restoring).state == :creating
      assert Repo.reload!(stuck).state == :archived
      assert Repo.reload!(linux).state == :archived
    end

    test "a host that still lists an archived session deletes it", %{account: account} do
      host = mac("mac-a")
      connect([host])
      session = evicted(account, host, state: :archived, node_name: nil, archived_at: hours_ago(1))

      expect(Nodes, :call, fn "mac-a", "delete", %{sandbox_id: id}, _opts when id == session.id -> {:ok, %{}} end)

      assert :ok =
               Sandboxes.reconcile_node_report("mac-a", %{
                 "platform" => "darwin",
                 "generation" => host.generation,
                 "sandboxes" => [%{"id" => session.id, "state" => "paused", "resident" => false}]
               })
    end
  end

  describe "node reports" do
    test "remove the jail of an archived sandbox and revert a restore the node lost", %{account: account} do
      archived = archived_orb(account)
      restoring = archived_orb(account, amp_orb_id: "restoring", state: :creating, node_name: "node-a")

      Repo.update_all(from(s in Sandbox, where: s.id == ^restoring.id),
        set: [updated_at: DateTime.add(DateTime.utc_now(), -10, :minute)]
      )

      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: id}, _opts when id == archived.id -> {:ok, %{}} end)

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => archived.id, "state" => "paused"}]})

      assert Repo.reload!(archived).state == :archived
      assert %Sandbox{state: :archived, node_name: nil} = Repo.reload!(restoring)
    end
  end

  describe "disk snapshots" do
    test "a ready snapshot is uploaded from its node and kept there", %{account: account} do
      snapshot = disk_snapshot_fixture(account: account, node_name: "node-a")
      assert Archives.queue_disk_snapshot(snapshot)
      assert [job] = all_enqueued(worker: ArchiveDiskSnapshotWorker)
      parent = self()

      expect(Storage, :multipart_start, fn key, %Account{} ->
        assert String.starts_with?(key, Archives.object_prefix(account.id) <> "disk-snapshots/#{snapshot.id}/")
        {:ok, "upload-1"}
      end)

      expect(Nodes, :call, fn "node-a", "archive_disks", args, opts ->
        assert args.snapshot_id == snapshot.id
        refute Map.has_key?(args, :lazy_disks)
        assert opts[:timeout] > to_timeout(minute: 30)
        assert length(args.part_urls) * args.part_size > 10 * @gib
        assert Repo.reload!(snapshot).archive_upload_id == "upload-1"
        archive_result()
      end)

      expect(Storage, :multipart_complete_upload, fn key, "upload-1", [{1, _}, {2, _}], _account ->
        send(parent, {:completed, key})
        :ok
      end)

      expect(Storage, :object_exists?, fn _key, _account -> true end)

      assert :ok = perform_job(ArchiveDiskSnapshotWorker, job.args)
      assert_receive {:completed, key}

      assert %DiskSnapshot{
               node_name: "node-a",
               archive_key: ^key,
               archive_upload_id: nil,
               archive_sha256: "deadbeef",
               archived_at: %DateTime{},
               archive_attempted_at: %DateTime{}
             } = Repo.reload!(snapshot)

      assert Archives.archived_bytes(account.id) == 2 * @gib
      refute Archives.queue_disk_snapshot(Repo.reload!(snapshot))
    end

    test "a node that restores lazy disk snapshots chunks the disks, and restores read the tail", %{account: account} do
      snapshot = disk_snapshot_fixture(account: account, node_name: "node-a")
      stub(Nodes, :lookup, fn "node-a" -> {:ok, self(), %{lazy_disk_snapshots: true}} end)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive_disks", args, _opts ->
        assert args.lazy_disks
        {:ok, data} = archive_result()
        {:ok, Map.merge(data, %{"tail_offset" => 700, "tail_sha256" => "tail", "lazy_disks" => true})}
      end)

      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      stub(Storage, :object_exists?, fn _key, _account -> true end)

      assert {:ok,
              %DiskSnapshot{archive_tail: %{"tail_offset" => 700, "tail_sha256" => "tail", "lazy_disks" => true}} =
                archived} = Archives.archive_disk_snapshot(snapshot)

      assert Archives.lazy_disks?(archived)
      stub(Storage, :generate_download_url, fn _key, _actor, _opts -> "https://s3/snapshot" end)

      assert {:ok, %{url: "https://s3/snapshot", tail_offset: 700, tail_sha256: "tail", lazy_disks: true}} =
               Archives.restore_source(archived)
    end

    test "a memory snapshot's archive records its memory, so restores elsewhere resume warm", %{account: account} do
      snapshot = disk_snapshot_fixture(account: account, node_name: "node-a")
      stub(Nodes, :lookup, fn "node-a" -> {:ok, self(), %{}} end)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive_disks", _args, _opts ->
        {:ok, data} = archive_result()
        {:ok, Map.merge(data, %{"tail_offset" => 700, "tail_sha256" => "tail", "compat" => "zen5", "memory_bytes" => 9})}
      end)

      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      stub(Storage, :object_exists?, fn _key, _account -> true end)

      assert {:ok,
              %DiskSnapshot{archive_tail: %{"tail_offset" => 700, "tail_sha256" => "tail", "compat" => "zen5"}} = archived} =
               Archives.archive_disk_snapshot(snapshot)

      assert Archives.memory_compat(archived) == "zen5"
      refute Archives.lazy_disks?(archived)
      stub(Storage, :generate_download_url, fn _key, _actor, _opts -> "https://s3/snapshot" end)
      assert {:ok, %{tail_offset: 700, tail_sha256: "tail"} = source} = Archives.restore_source(archived)
      refute Map.has_key?(source, :lazy_disks)
    end

    test "queueing requires archiving on and a ready snapshot, not room in the in-rack budget", %{account: account} do
      snapshot = disk_snapshot_fixture(account: account)
      stub(Environment, :sandbox_archive_after_hours, fn -> nil end)
      refute Archives.queue_disk_snapshot(snapshot)

      stub(Environment, :sandbox_archive_after_hours, fn -> 24 end)
      archived_orb(account, archive_store: "gra-v1", archive_bytes: 500 * @gib)
      assert Archives.queue_disk_snapshot(snapshot)
      refute Archives.queue_disk_snapshot(disk_snapshot_fixture(account: account_fixture(), state: :saving))
      assert [%{args: %{"disk_snapshot_id" => id}}] = all_enqueued(worker: ArchiveDiskSnapshotWorker)
      assert id == snapshot.id
    end

    test "a failed upload is aborted, keeps the node copy and is retried by the run after five minutes",
         %{account: account} do
      snapshot = disk_snapshot_fixture(account: account)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive_disks", _args, _opts ->
        {:error, ~s(unknown op "archive_disks")}
      end)

      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)

      assert {:error, _reason} = Archives.archive_disk_snapshot(snapshot)

      assert %DiskSnapshot{node_name: "node-a", archive_key: nil, archive_upload_id: nil, archived_at: nil} =
               failed = Repo.reload!(snapshot)

      assert failed.archive_attempted_at

      Archives.run()
      assert [] = all_enqueued(worker: ArchiveDiskSnapshotWorker)

      Repo.update_all(from(s in DiskSnapshot, where: s.id == ^snapshot.id),
        set: [archive_attempted_at: DateTime.add(DateTime.truncate(DateTime.utc_now(), :second), -6, :minute)]
      )

      Archives.run()
      assert [%{args: %{"disk_snapshot_id" => id}}] = all_enqueued(worker: ArchiveDiskSnapshotWorker)
      assert id == snapshot.id
    end

    test "a snapshot deleted while uploading is not recorded and its upload is aborted", %{account: account} do
      snapshot = disk_snapshot_fixture(account: account)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive_disks", _args, _opts ->
        # A newer save supersedes it while the node uploads.
        expect(Nodes, :call, fn "node-a", "delete_disks", _args, _opts -> {:ok, %{}} end)
        expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
        expect(Storage, :delete_object, fn _key, _account -> :ok end)
        assert :ok = DiskSnapshots.delete(Repo.reload!(snapshot))
        archive_result()
      end)

      reject(&Storage.multipart_complete_upload/4)
      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)

      assert {:ok, :skipped} = Archives.archive_disk_snapshot(snapshot)
      refute Repo.reload(snapshot)
    end

    test "node transport interruptions do not back off snapshot archives", %{account: account} do
      for reason <- [:not_connected, :node_disconnected, :timeout] do
        snapshot = disk_snapshot_fixture(account: account)
        expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)
        expect(Nodes, :call, fn "node-a", "archive_disks", _args, _opts -> {:error, reason} end)
        expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
        assert {:error, ^reason} = Archives.archive_disk_snapshot(snapshot)

        assert %DiskSnapshot{node_name: "node-a", archive_upload_id: nil, archive_attempted_at: nil} =
                 Repo.reload!(snapshot)
      end
    end

    test "an upload whose caller died is reclaimed and queued again without waiting 45 minutes",
         %{account: account} do
      snapshot = disk_snapshot_fixture(account: account)
      parent = self()
      supervisor = start_supervised!(Task.Supervisor)
      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive_disks", _args, _opts ->
        send(parent, :transferring)
        receive do: (:finish -> archive_result())
      end)

      task = Task.Supervisor.async_nolink(supervisor, fn -> Archives.archive_disk_snapshot(snapshot) end)
      assert_receive :transferring, 5_000
      assert %DiskSnapshot{archive_upload_id: "upload-1"} = Repo.reload!(snapshot)
      assert [recovery] = all_enqueued(worker: RecoverArchiveUploadWorker)
      assert recovery.args["disk_snapshot_id"] == snapshot.id

      # A live uploader keeps its upload.
      assert {:snooze, 60} = perform_job(RecoverArchiveUploadWorker, recovery.args)
      assert Repo.reload!(snapshot).archive_upload_id == "upload-1"

      # A deploy replaces the replica mid-upload; its job stays executing.
      Process.exit(task.pid, :kill)
      assert {:exit, :killed} = Task.yield(task, 1_000)
      %{disk_snapshot_id: snapshot.id} |> ArchiveDiskSnapshotWorker.new() |> Oban.insert!()

      Repo.update_all(from(j in Oban.Job, where: j.worker == ^inspect(ArchiveDiskSnapshotWorker)),
        set: [state: "executing"]
      )

      expect(Storage, :multipart_abort, fn _key, "upload-1", _account -> :ok end)
      assert :ok = perform_once_owner_released(recovery.args)

      assert %DiskSnapshot{archive_upload_id: nil, archive_key: nil, archive_attempted_at: nil, archived_at: nil} =
               Repo.reload!(snapshot)

      assert [%{args: %{"disk_snapshot_id" => id}}] = all_enqueued(worker: ArchiveDiskSnapshotWorker)
      assert id == snapshot.id
    end

    test "aborts abandoned snapshot uploads", %{account: account} do
      snapshot =
        disk_snapshot_fixture(
          account: account,
          archive_key: "k",
          archive_upload_id: "upload-old",
          archive_attempted_at: hours_ago(2)
        )

      stub(Environment, :sandbox_archive_after_hours, fn -> nil end)
      expect(Storage, :multipart_abort, fn "k", "upload-old", _account -> :ok end)

      Archives.run()

      assert %DiskSnapshot{archive_key: nil, archive_upload_id: nil, archive_attempted_at: nil} = Repo.reload!(snapshot)
    end
  end

  describe "in-rack stores" do
    @store %{
      "site" => "gra",
      "enabled" => true,
      "private_network_ready" => true,
      "endpoint" => "http://shard-storage.kura.svc.cluster.local:3900",
      "bucket" => "shards",
      "archive_bucket" => "sandbox-archives",
      "archive_capacity_urls" => ["http://shard-storage.kura.svc.cluster.local:3903/metrics"],
      "region" => "garage",
      "access_key_id" => "GK0123",
      "secret_access_key" => "secret"
    }

    setup do
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => @store} end)
      stub(Storage, :available?, fn %S3Target{bucket: "sandbox-archives"} -> true end)

      stub(Req, :get, fn _url, _opts ->
        {:ok, %Req.Response{status: 200, body: capacity_metrics(200 * @gib, 200 * @gib)}}
      end)

      stub(Sites, :shard_storage_site, fn node -> if node in ["node-a", "node-b"], do: "gra" end)
      :ok
    end

    defp capacity_metrics(data, metadata) do
      """
      # HELP garage_local_disk_avail Garage available disk space on each node
      # TYPE garage_local_disk_avail gauge
      garage_local_disk_avail{volume="data"} #{data}
      garage_local_disk_avail{volume="metadata"} #{metadata}
      garage_local_disk_total{volume="data"} #{300 * @gib}
      """
    end

    defp copy_metadata(account, content) do
      [
        archive_store: "gra-v1",
        archive_key: "sandbox-archives/#{account.id}/#{Ecto.UUID.generate()}/original.sbxa",
        archive_bytes: byte_size(content),
        archive_sha256: Base.encode16(:crypto.hash(:sha256, content), case: :lower)
      ]
    end

    defp copy_storage(content) do
      stub(Storage, :stream_object, fn _key, _actor -> Stream.map(content, & &1) end)

      stub(Storage, :upload, fn source, _key, %Account{} ->
        assert source |> Enum.to_list() |> IO.iodata_to_binary() == IO.iodata_to_binary(content)
        %{status_code: 200}
      end)

      stub(Storage, :object_exists?, fn _key, %Account{} -> true end)
    end

    test "offload streams use valid S3 multipart parts and preserve the final short tail", %{account: account} do
      mib = 1024 * 1024
      chunks = List.duplicate(:binary.copy("x", mib), 32) ++ ["tail"]
      original = archived_orb(account, copy_metadata(account, IO.iodata_to_binary(chunks)))
      store = Map.put(@store, "archive_budget_bytes", 1)
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store} end)
      copy_storage(chunks)

      expect(Storage, :upload, fn source, _key, %Account{} ->
        parts = Enum.to_list(source)
        assert Enum.all?(Enum.drop(parts, -1), &(byte_size(&1) >= 5 * mib))
        assert IO.iodata_to_binary(parts) == IO.iodata_to_binary(chunks)
        assert List.last(parts) == "tail"
        %{}
      end)

      assert :ok = Archives.offload_oldest("gra-v1", 0)
      assert Repo.reload!(original).archive_store == nil
    end

    test "offloads oldest Orb and snapshot archives across accounts, preserving newer data", %{account: account} do
      store = Map.put(@store, "archive_budget_bytes", 12)
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store} end)
      oldest = archived_orb(account, copy_metadata(account, "old!") ++ [archived_at: hours_ago(9)])
      other = account_fixture()

      snapshot =
        disk_snapshot_fixture(
          copy_metadata(other, "middle") ++ [account: other, archived_at: hours_ago(8), node_name: nil]
        )

      newest =
        archived_orb(account, copy_metadata(account, "new-data") ++ [amp_orb_id: "newest", archived_at: hours_ago(7)])

      # Archives in account storage or another rack must never be selected,
      # even when they are older than every candidate in this rack.
      archived_orb(account, amp_orb_id: "account-copy", archived_at: hours_ago(30))
      archived_orb(account, amp_orb_id: "other-rack", archive_store: "other", archived_at: hours_ago(31))
      content = %{oldest.archive_key => "old!", snapshot.archive_key => "middle"}
      test_pid = self()

      stub(Storage, :stream_object, fn key, %S3Target{id: "gra-v1"} ->
        [Map.fetch!(content, key)]
      end)

      stub(Storage, :upload, fn source, key, account ->
        chunks = Enum.to_list(source)
        expect(Storage, :stream_object, fn ^key, %Account{} -> chunks end)
        send(test_pid, {:copied, account.id, IO.iodata_to_binary(chunks)})
        %{}
      end)

      stub(Storage, :object_exists?, fn _key, _actor -> true end)
      reject(&Storage.delete_object/2)
      assert :ok = perform_job(OffloadArchivesWorker, %{store: "gra-v1", max_bytes: 0})
      assert_receive {:copied, account_id, "old!"}
      assert account_id == account.id
      assert_receive {:copied, other_id, "middle"}
      assert other_id == other.id
      refute_receive {:copied, _, _}

      for original <- [oldest, snapshot] do
        fresh = Repo.reload!(original)
        assert fresh.archive_store == nil
        refute fresh.archive_key == original.archive_key
        assert Path.dirname(fresh.archive_key) == Path.dirname(original.archive_key)
        assert fresh.archive_sha256 == original.archive_sha256
        assert fresh.archived_at == original.archived_at
        assert fresh.archive_bytes == original.archive_bytes
        assert Archives.restore_site(fresh) == nil
      end

      assert Repo.reload!(newest).archive_store == "gra-v1"
      cleanups = all_enqueued(worker: DeleteArchiveCopyWorker)
      assert length(cleanups) == 4

      for cleanup <- cleanups do
        assert DateTime.diff(cleanup.scheduled_at, DateTime.utc_now()) in 7190..7200
      end

      # Even with stale capacity readings, already retiring bytes prevent
      # repeatedly offloading newer data before the old copies are reclaimed.
      assert :ok = Archives.offload_oldest("gra-v1", 0)
      assert length(all_enqueued(worker: DeleteArchiveCopyWorker)) == 4
    end

    test "moves any sandbox's archive untouched for a week to account storage without pressure", %{
      account: account
    } do
      cold_orb = archived_orb(account, copy_metadata(account, "cold") ++ [archived_at: hours_ago(13 * 24)])

      cold_persistent =
        archived_orb(
          account,
          copy_metadata(account, "cold") ++ [amp_orb_id: nil, persistent: true, archived_at: hours_ago(8 * 24)]
        )

      # Archives asleep under a week stay in the rack while the store has room.
      warm =
        for {orb_id, persistent} <- [{"warm", false}, {nil, true}] do
          archived_orb(
            account,
            copy_metadata(account, "warm") ++
              [amp_orb_id: orb_id, persistent: persistent, archived_at: hours_ago(6 * 24)]
          )
        end

      copy_storage(["cold"])

      # Past its deadline a job finishes the copy it started, oldest first,
      # and snoozes instead of starting the next.
      assert {:snooze, 1} = Archives.offload_oldest("gra-v1", 0, System.monotonic_time(:millisecond) - 1)
      assert Repo.reload!(cold_orb).archive_store == nil
      assert Repo.reload!(cold_persistent).archive_store == "gra-v1"

      assert :ok = perform_job(OffloadArchivesWorker, %{store: "gra-v1", max_bytes: 0})
      assert Repo.reload!(cold_persistent).archive_store == nil
      for sandbox <- warm, do: assert(Repo.reload!(sandbox).archive_store == "gra-v1")
    end

    test "a pressured job past its deadline snoozes after the copy it started", %{account: account} do
      store = Map.put(@store, "archive_budget_bytes", 1)
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store} end)
      oldest = archived_orb(account, copy_metadata(account, "data") ++ [archived_at: hours_ago(9)])
      newer = archived_orb(account, copy_metadata(account, "data") ++ [amp_orb_id: "newer", archived_at: hours_ago(8)])
      copy_storage(["data"])

      assert {:snooze, 1} = Archives.offload_oldest("gra-v1", 0, System.monotonic_time(:millisecond) - 1)
      assert Repo.reload!(oldest).archive_store == nil
      assert Repo.reload!(newer).archive_store == "gra-v1"

      assert :ok = perform_job(OffloadArchivesWorker, %{store: "gra-v1", max_bytes: 0})
      assert Repo.reload!(newer).archive_store == nil
    end

    test "physical pressure offloads only enough old data, counting pending reclamation", %{account: account} do
      oldest = archived_orb(account, copy_metadata(account, "old-data") ++ [archived_at: hours_ago(9)])
      newer = archived_orb(account, copy_metadata(account, "new-data") ++ [amp_orb_id: "newer"])
      copy_storage(["old-", "data"])

      # Budget is well below its limit, but a replica has eight bytes less
      # than the upload plus safety margin needs.
      stub(Req, :get, fn _url, _opts ->
        {:ok, %Req.Response{status: 200, body: capacity_metrics(@gib + 12, 200 * @gib)}}
      end)

      assert :ok = Archives.offload_oldest("gra-v1", 20)
      assert Repo.reload!(oldest).archive_store == nil
      assert Repo.reload!(newer).archive_store == "gra-v1"
      reject(&Storage.upload/3)
      assert :ok = Archives.offload_oldest("gra-v1", 20)
      assert Repo.reload!(newer).archive_store == "gra-v1"
    end

    test "does not move data solely because capacity is unknown or a store is disabled", %{account: account} do
      original = archived_orb(account, copy_metadata(account, "content"))
      stub(Req, :get, fn _url, _opts -> {:error, :timeout} end)
      reject(&Storage.upload/3)
      assert :ok = Archives.offload_oldest("gra-v1", 100 * @gib)
      disabled = @store |> Map.put("archive_budget_bytes", 1) |> Map.put("enabled", false)
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => disabled} end)
      assert :ok = Archives.offload_oldest("gra-v1", 100 * @gib)
      assert Repo.reload!(original).archive_store == "gra-v1"
    end

    test "uploads keep falling back until retired rack copies are deleted", %{account: account} do
      original = archived_orb(account, copy_metadata(account, "original"))
      store = Map.put(@store, "archive_budget_bytes", 8)
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store} end)
      copy_storage(["original"])
      assert :ok = Archives.offload_oldest("gra-v1", 0)
      assert Repo.reload!(original).archive_store == nil
      source = Enum.find(all_enqueued(worker: DeleteArchiveCopyWorker), &(&1.args["store"] == "gra-v1"))

      stub(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _actor -> :ok end)
      stub(Storage, :object_exists?, fn _key, _actor -> true end)
      stub(Nodes, :call, fn _node, op, _args, _opts -> if op == "delete", do: {:ok, %{}}, else: archive_result() end)
      expect(Storage, :multipart_start, fn _key, %Account{} -> {:ok, "upload-1"} end)
      assert {:ok, %{archive_store: nil}} = Archives.archive(paused_orb(account))
      assert_enqueued(worker: OffloadArchivesWorker, args: %{store: "gra-v1"})

      # Oban executes and completes the durable cleanup obligation. Only
      # then may the logical budget stop charging the retired source copy.
      stub(Storage, :delete_object, fn _key, %S3Target{} -> :ok end)
      assert :ok = perform_job(DeleteArchiveCopyWorker, source.args)
      Repo.update!(Ecto.Changeset.change(source, state: "completed", completed_at: DateTime.utc_now()))
      expect(Storage, :multipart_start, fn _key, %S3Target{id: "gra-v1"} -> {:ok, "upload-1"} end)
      assert {:ok, %{archive_store: "gra-v1"}} = Archives.archive(paused_orb(account))
    end

    # …-dkf8m kept its private-network label while its link to the store
    # was down, so every attempt picked the store it could not reach.
    test "retries a failed upload into the account's storage, which any site restores", %{account: account} do
      sandbox = paused_orb(account)
      stub(Storage, :multipart_abort, fn _key, _upload_id, _actor -> :ok end)
      expect(Storage, :multipart_start, fn _key, %S3Target{id: "gra-v1"} -> {:ok, "upload-1"} end)

      stub(Nodes, :call, fn "node-a", "archive", _args, _opts ->
        {:error, "dial tcp 10.134.235.54:19443: connect: network is unreachable"}
      end)

      assert {:error, _} = Archives.archive(sandbox)
      assert %Sandbox{state: :paused, archive_store: nil, archive_attempted_at: %DateTime{}} = Repo.reload!(sandbox)

      expect(Storage, :multipart_start, fn _key, %Account{id: id} when id == account.id -> {:ok, "upload-1"} end)
      stub(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, %Account{} -> :ok end)
      stub(Storage, :object_exists?, fn _key, %Account{} -> true end)
      stub(Nodes, :call, fn "node-a", op, _args, _opts -> if op == "delete", do: {:ok, %{}}, else: archive_result() end)

      assert {:ok, %Sandbox{state: :archived, archive_store: nil} = archived} = Archives.archive(sandbox)
      assert Archives.restore_site(archived) == nil

      expect(Storage, :generate_download_url, fn key, %Account{id: id}, _opts when id == account.id ->
        assert key == archived.archive_key
        "https://account-storage/archive"
      end)

      assert {:ok, %{url: "https://account-storage/archive"}} = Archives.restore_source(archived)
    end

    test "competing offload callers do not copy the same oldest archive concurrently", %{account: account} do
      original = archived_orb(account, copy_metadata(account, "original"))
      store = Map.put(@store, "archive_budget_bytes", 1)
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store} end)
      copy_storage(["original"])
      parent = self()

      stub(Storage, :upload, fn source, _key, _account ->
        assert Enum.to_list(source) == ["original"]
        send(parent, {:copying, self()})

        receive do
          :finish_copy -> %{}
        after
          5_000 -> flunk("copy was not released")
        end
      end)

      task = Task.async(fn -> Archives.offload_oldest("gra-v1", 0) end)

      try do
        assert_receive {:copying, copier}, 5_000
        assert {:snooze, 60} = Archives.offload_oldest("gra-v1", 0)
        assert Repo.reload!(original).archive_store == "gra-v1"
        send(copier, :finish_copy)
        assert :ok = Task.await(task)
        assert Repo.reload!(original).archive_store == nil
      after
        Task.shutdown(task, :brutal_kill)
      end
    end

    test "cleanup survives account deletion, including its custom storage credentials", %{account: account} do
      account =
        Repo.update!(
          Ecto.Changeset.change(account,
            s3_bucket_name: "custom-bucket",
            s3_access_key_id: "custom-key",
            s3_secret_access_key: "custom-secret"
          )
        )

      archived_orb(account, copy_metadata(account, "original"))
      store = Map.put(@store, "archive_budget_bytes", 1)
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store} end)
      copy_storage(["original"])

      stub(Storage, :upload, fn source, _key, _account ->
        Enum.to_list(source)
        Repo.delete!(account)
        %{}
      end)

      assert :ok = Archives.offload_oldest("gra-v1", 0)
      assert [cleanup] = all_enqueued(worker: DeleteArchiveCopyWorker)
      refute inspect(cleanup.args) =~ "custom-secret"

      expect(Storage, :delete_object, fn _key,
                                         %Account{s3_bucket_name: "custom-bucket", s3_secret_access_key: "custom-secret"} ->
        :ok
      end)

      assert :ok = perform_job(DeleteArchiveCopyWorker, cleanup.args)
    end

    test "a truncated or same-size corrupted destination never replaces the only good copy", %{account: account} do
      original = archived_orb(account, copy_metadata(account, "original"))
      store = Map.put(@store, "archive_budget_bytes", 1)
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store} end)
      copy_storage(["original"])
      reject(&Storage.delete_object/2)

      for bad <- ["short", "corrupt!"] do
        stub(Storage, :stream_object, fn
          _key, %S3Target{} -> ["original"]
          _key, %Account{} -> [bad]
        end)

        assert {:error, :archive_copy_mismatch} = Archives.offload_oldest("gra-v1", 0)
        assert Repo.reload!(original).archive_key == original.archive_key
        assert Repo.reload!(original).archive_store == "gra-v1"
      end

      assert length(all_enqueued(worker: DeleteArchiveCopyWorker)) == 2
      for cleanup <- all_enqueued(worker: DeleteArchiveCopyWorker), do: assert(cleanup.args["store"] == nil)
    end

    test "an operator moves one archive under a retired store ID, which the periodic offload skips", %{
      account: account
    } do
      # A RustFS alias of Garage's retired ID: same buckets, no placements.
      alias_store = Map.merge(@store, %{"private_network_ready" => false, "archive_budget_bytes" => 1})
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => @store, "gra-old" => alias_store} end)
      moved = archived_orb(account, Keyword.put(copy_metadata(account, "original"), :archive_store, "gra-old"))

      other =
        archived_orb(
          account,
          account
          |> copy_metadata("another")
          |> Keyword.put(:archive_store, "gra-old")
          |> Keyword.put(:amp_orb_id, "other")
        )

      paused = sandbox_fixture(account: account, state: :paused, archive_store: "gra-old", archive_key: "k")
      copy_storage(["original"])

      assert :ok = Archives.offload_oldest("gra-old", 0)
      assert Repo.reload!(moved).archive_store == "gra-old"

      # A copy that does not read back as the original keeps the rack route.
      stub(Storage, :stream_object, fn
        _key, %S3Target{} -> ["original"]
        _key, %Account{} -> ["corrupt!"]
      end)

      assert {:error, :archive_copy_mismatch} = Archives.offload_archive(moved.id)
      assert %Sandbox{archive_store: "gra-old", archive_key: key} = Repo.reload!(moved)
      assert key == moved.archive_key

      copy_storage(["original"])
      assert :ok = Archives.offload_archive(moved.id)

      assert %Sandbox{archive_store: nil, archive_key: new_key} = Repo.reload!(moved)
      assert new_key != moved.archive_key
      assert Repo.reload!(other).archive_store == "gra-old"

      # The rack copy is deleted only after the grace period, through the alias.
      assert [rack_copy] =
               Enum.filter(all_enqueued(worker: DeleteArchiveCopyWorker), &(&1.args["store"] == "gra-old"))

      assert rack_copy.args["key"] == moved.archive_key
      assert DateTime.diff(rack_copy.scheduled_at, DateTime.utc_now()) in 7190..7200

      assert {:error, :not_offloadable} = Archives.offload_archive(paused.id)
      assert {:error, :not_found} = Archives.offload_archive(Ecto.UUID.generate())
    end

    test "a store's budget counts its aliases' archives and offloads the oldest of them first", %{account: account} do
      alias_store = Map.merge(@store, %{"private_network_ready" => false, "alias_of" => "gra-v1"})
      store = Map.put(@store, "archive_budget_bytes", 4)
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store, "gra-old" => alias_store} end)

      # Each store alone is within the four-byte budget; together they are two over.
      old =
        archived_orb(
          account,
          account
          |> copy_metadata("old")
          |> Keyword.put(:archive_store, "gra-old")
          |> Keyword.put(:archived_at, hours_ago(30 * 24))
        )

      new = archived_orb(account, copy_metadata(account, "new") ++ [amp_orb_id: "newer"])
      copy_storage(["old"])

      assert :ok = perform_job(OffloadArchivesWorker, %{store: "gra-v1", max_bytes: 0})
      assert Repo.reload!(old).archive_store == nil
      assert Repo.reload!(new).archive_store == "gra-v1"

      assert [rack_copy] =
               Enum.filter(all_enqueued(worker: DeleteArchiveCopyWorker), &(&1.args["store"] == "gra-old"))

      assert rack_copy.args["key"] == old.archive_key
    end

    test "upload failure and worker death leave durable cleanup without changing the route", %{account: account} do
      original = archived_orb(account, copy_metadata(account, "original"))
      store = Map.put(@store, "archive_budget_bytes", 1)
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store} end)
      copy_storage(["original"])
      stub(Storage, :upload, fn _source, _key, _account -> {:error, :unavailable} end)
      assert {:error, :unavailable} = Archives.offload_oldest("gra-v1", 0)
      stub(Storage, :upload, fn _source, _key, _account -> raise "transfer interrupted" end)
      assert_raise RuntimeError, "transfer interrupted", fn -> Archives.offload_oldest("gra-v1", 0) end
      assert Repo.reload!(original).archive_store == "gra-v1"

      cleanups = all_enqueued(worker: DeleteArchiveCopyWorker)
      assert length(cleanups) == 2
      assert length(Enum.uniq_by(cleanups, & &1.args["key"])) == 2
      stub(Storage, :delete_object, fn _key, %Account{} -> :ok end)
      for job <- cleanups, do: assert(:ok = perform_job(DeleteArchiveCopyWorker, job.args))
    end

    test "a restore or delete during copying wins and the unpublished copy is cleaned up", %{account: account} do
      store = Map.put(@store, "archive_budget_bytes", 1)
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store} end)
      copy_storage(["original"])

      for action <- [:restore, :delete] do
        original =
          archived_orb(account, copy_metadata(account, "original") ++ [amp_orb_id: Atom.to_string(action)])

        stub(Storage, :upload, fn source, _key, _account ->
          Enum.to_list(source)

          case action do
            :restore -> Repo.update!(Sandbox.update_changeset(original, %{state: :creating}))
            :delete -> Repo.delete!(original)
          end

          %{}
        end)

        assert :ok = Archives.offload_oldest("gra-v1", 0)
        if action == :restore, do: assert(Repo.reload!(original).archive_store == "gra-v1")
      end

      cleanups = all_enqueued(worker: DeleteArchiveCopyWorker)
      assert length(cleanups) == 2
      for job <- cleanups, do: assert(job.args["store"] == nil)
      stub(Storage, :delete_object, fn _key, %Account{} -> :ok end)
      for job <- cleanups, do: assert(:ok = perform_job(DeleteArchiveCopyWorker, job.args))
    end

    test "offloaded snapshots restore and delete from the new route even with a stale caller", %{account: account} do
      original =
        disk_snapshot_fixture(copy_metadata(account, "original") ++ [account: account, archived_at: hours_ago(9)])

      store = Map.put(@store, "archive_budget_bytes", 1)
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store} end)
      copy_storage(["ori", "ginal"])
      assert :ok = Archives.offload_oldest("gra-v1", 0)
      fresh = Repo.reload!(original)

      expect(Storage, :generate_download_url, fn key, %Account{}, _opts ->
        assert key == fresh.archive_key
        "https://account-storage/archive"
      end)

      assert {:ok, %{url: "https://account-storage/archive"}} = Archives.restore_source(original)
      stub(Storage, :delete_object, fn _key, _actor -> flunk("must not delete the active archive") end)
      destination = Enum.find(all_enqueued(worker: DeleteArchiveCopyWorker), &is_nil(&1.args["store"]))
      assert :ok = perform_job(DeleteArchiveCopyWorker, destination.args)

      stub(Nodes, :call, fn _node, "delete_disks", _args, _opts -> {:ok, %{}} end)
      assert :ok = DiskSnapshots.delete(original)
      refute Repo.get(DiskSnapshot, original.id)

      active = Enum.find(all_enqueued(worker: DeleteArchiveCopyWorker), &(&1.args["key"] == fresh.archive_key))
      assert active.args["store"] == nil

      expect(Storage, :delete_object, fn key, %Account{} ->
        assert key == fresh.archive_key
        :ok
      end)

      assert :ok = perform_job(DeleteArchiveCopyWorker, active.args)

      source = Enum.find(all_enqueued(worker: DeleteArchiveCopyWorker), &(&1.args["store"] == "gra-v1"))

      expect(Storage, :delete_object, fn key, %S3Target{id: "gra-v1"} ->
        assert key == original.archive_key
        {:error, :unavailable}
      end)

      assert {:snooze, 300} = perform_job(DeleteArchiveCopyWorker, source.args)

      expect(Storage, :delete_object, fn key, %S3Target{id: "gra-v1"} ->
        assert key == original.archive_key
        :ok
      end)

      assert :ok = perform_job(DeleteArchiveCopyWorker, source.args)
    end

    test "physical space must fit the full Orb or snapshot archive plus headroom", %{account: account} do
      # 4 GiB rootfs + 7 GiB workspace + 64 MiB disk overhead + 512 MiB
      # kernel, for an Orb also its 4 GiB of memory and 64 MiB of VM state,
      # then 1% framing/compression allowance and 1 GiB headroom.
      snapshot_bytes = 11 * @gib + 576 * 1024 * 1024
      orb_bytes = snapshot_bytes + 4 * @gib + 64 * 1024 * 1024

      for {subject, uncompressed} <- [orb: orb_bytes, snapshot: snapshot_bytes],
          required = uncompressed + div(uncompressed, 100) + @gib,
          volume <- [:data, :metadata],
          offset <- [-1, 0, 1] do
        {data, metadata} =
          if volume == :data, do: {required + offset, 200 * @gib}, else: {200 * @gib, required + offset}

        stub(Req, :get, fn _url, _opts ->
          {:ok, %Req.Response{status: 200, body: capacity_metrics(data, metadata)}}
        end)

        expected_store = if offset >= 0, do: "gra-v1"

        stub(Storage, :multipart_start, fn _key, actor ->
          if expected_store, do: assert(%S3Target{id: "gra-v1"} = actor), else: assert(%Account{} = actor)
          {:ok, "upload-1"}
        end)

        stub(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _actor -> :ok end)
        stub(Storage, :object_exists?, fn _key, _actor -> true end)

        stub(Nodes, :call, fn "node-a", op, _args, _opts ->
          if op == "delete", do: {:ok, %{}}, else: archive_result()
        end)

        if subject == :orb do
          assert {:ok, archived} = Archives.archive(paused_orb(account, workspace_gb: 7))
          assert archived.archive_store == expected_store
        else
          snapshot = disk_snapshot_fixture(account: account, workspace_gb: 7)
          assert {:ok, snapshot} = Archives.archive_disk_snapshot(snapshot)
          assert snapshot.archive_store == expected_store
        end
      end
    end

    test "unknown physical capacity uses account storage without blocking archives", %{account: account} do
      stub(Storage, :multipart_start, fn _key, %Account{} -> {:ok, "upload-1"} end)
      stub(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, %Account{} -> :ok end)
      stub(Storage, :object_exists?, fn _key, %Account{} -> true end)
      stub(Nodes, :call, fn "node-a", op, _args, _opts -> if op == "delete", do: {:ok, %{}}, else: archive_result() end)

      for response <- [
            {:error, %Req.TransportError{reason: :timeout}},
            {:ok, %Req.Response{status: 503, body: "unavailable"}},
            {:ok, %Req.Response{status: 200, body: ""}},
            {:ok, %Req.Response{status: 200, body: "garage_local_disk_avail{volume=\"data\"} 999999999999\n"}},
            {:ok, %Req.Response{status: 200, body: capacity_metrics("NaN", "NaN")}},
            {:ok, %Req.Response{status: 200, body: capacity_metrics("+Inf", "+Inf")}},
            {:ok, %Req.Response{status: 200, body: %{}}}
          ] do
        stub(Req, :get, fn _url, _opts -> response end)
        assert {:ok, %{archive_store: nil}} = Archives.archive(paused_orb(account))
      end

      reject(&Req.get/2)

      for store <- [Map.delete(@store, "archive_capacity_urls"), Map.put(@store, "archive_capacity_urls", [])] do
        stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store} end)
        assert {:ok, %{archive_store: nil}} = Archives.archive(paused_orb(account))
      end
    end

    defp rustfs_store do
      @store
      |> Map.delete("archive_capacity_urls")
      |> Map.merge(%{
        "access" => "public",
        "endpoint" => "https://s3.tuist.dev",
        "private_endpoint" => "http://rustfs-s3.rustfs-production.svc.cluster.local:9000",
        "region" => "us-east-1",
        "archive_capacity" => "rustfs"
      })
    end

    test "RustFS starts below 20%, credits retiring copies and recovers at 25%", %{account: account} do
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => rustfs_store()} end)
      oldest = archived_orb(account, copy_metadata(account, "data") ++ [archived_at: hours_ago(9)])
      next = archived_orb(account, copy_metadata(account, "data") ++ [amp_orb_id: "next", archived_at: hours_ago(7)])
      newest = archived_orb(account, copy_metadata(account, "data") ++ [amp_orb_id: "newest"])
      copy_storage(["data"])

      report = fn free ->
        disks = [
          %{"availspace" => 2 * @gib, "totalspace" => 4 * @gib},
          %{"availspace" => free, "totalspace" => 100 * @gib}
        ]

        stub(Req, :get, fn _, _ -> {:ok, %Req.Response{status: 200, body: %{"info" => %{"disks" => disks}}}} end)
      end

      report.(20 * @gib)
      assert :ok = Archives.offload_oldest("gra-v1", 0)
      assert Repo.reload!(oldest).archive_store == "gra-v1"

      report.(20 * @gib - 1)
      assert {:snooze, 1} = Archives.offload_oldest("gra-v1", 0, System.monotonic_time(:millisecond) - 1)
      assert is_nil(Repo.reload!(oldest).archive_store)
      assert Repo.reload!(next).archive_store == "gra-v1"

      # Eight bytes short, four already scheduled for deletion.
      report.(25 * @gib - 8)
      assert :ok = Archives.offload_oldest("gra-v1", 0)
      assert is_nil(Repo.reload!(next).archive_store)
      assert :ok = Archives.offload_oldest("gra-v1", 0)
      assert Repo.reload!(newest).archive_store == "gra-v1"

      report.(25 * @gib)
      assert :ok = Archives.offload_oldest("gra-v1", 0)
      report.(21 * @gib)
      assert :ok = Archives.offload_oldest("gra-v1", 0)
      assert Repo.reload!(newest).archive_store == "gra-v1"
    end

    test "a RustFS store admits by its signed storage info over the private endpoint", %{account: account} do
      store = rustfs_store()

      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store} end)
      stub(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _actor -> :ok end)
      stub(Storage, :object_exists?, fn _key, _actor -> true end)
      stub(Nodes, :call, fn "node-a", op, _args, _opts -> if op == "delete", do: {:ok, %{}}, else: archive_result() end)

      # The same worst case as the Garage boundary test above.
      uncompressed = 11 * @gib + 576 * 1024 * 1024 + 4 * @gib + 64 * 1024 * 1024
      required = uncompressed + div(uncompressed, 100) + @gib

      storage_info = fn disks ->
        fn url, opts ->
          assert url == "http://rustfs-s3.rustfs-production.svc.cluster.local:9000/rustfs/admin/v3/storageinfo"
          headers = Map.new(opts[:headers])
          assert headers["Authorization"] =~ "AWS4-HMAC-SHA256 Credential=GK0123/"
          assert headers["host"] == "rustfs-s3.rustfs-production.svc.cluster.local:9000"
          {:ok, %Req.Response{status: 200, body: %{"info" => %{"disks" => disks}}}}
        end
      end

      for {disks, expected} <- [
            {[
               %{"availspace" => 200 * @gib, "totalspace" => 400 * @gib},
               %{"availspace" => required, "totalspace" => 4 * required}
             ], "gra-v1"},
            {[%{"availspace" => required - 1, "totalspace" => 3 * required}], nil},
            {[%{"availspace" => 19 * @gib, "totalspace" => 100 * @gib}], nil},
            {[%{"availspace" => 24 * @gib, "totalspace" => 100 * @gib}], nil},
            {[%{"availspace" => 25 * @gib, "totalspace" => 100 * @gib}], "gra-v1"},
            {[%{"availspace" => 200 * @gib}], nil},
            {[], nil},
            {[%{"availspace" => "lots"}], nil}
          ] do
        stub(Req, :get, storage_info.(disks))

        stub(Storage, :multipart_start, fn _key, actor ->
          if expected do
            assert %S3Target{id: "gra-v1", config: %{host: "rustfs-s3.rustfs-production.svc.cluster.local"}} = actor
          else
            assert %Account{} = actor
          end

          {:ok, "upload-1"}
        end)

        assert {:ok, %{archive_store: ^expected}} = Archives.archive(paused_orb(account, workspace_gb: 7))
      end
    end

    test "a replicated store falls back when any replica is full", %{account: account} do
      store = Map.put(@store, "archive_capacity_urls", ["http://replica-0/metrics", "http://replica-1/metrics"])
      stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store} end)

      stub(Req, :get, fn url, _opts ->
        bytes = if url == "http://replica-0/metrics", do: 200 * @gib, else: 0
        {:ok, %Req.Response{status: 200, body: capacity_metrics(bytes, bytes)}}
      end)

      expect(Storage, :multipart_start, fn _key, %Account{} -> {:ok, "upload-1"} end)
      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, %Account{} -> :ok end)
      expect(Storage, :object_exists?, fn _key, %Account{} -> true end)
      expect(Nodes, :call, fn "node-a", "archive", _args, _opts -> archive_result() end)
      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)

      assert {:ok, %{archive_store: nil}} = Archives.archive(paused_orb(account))
    end

    for budget_gib <- [nil, 100, 500], offset <- [-1, 0, 1] do
      @budget_gib budget_gib
      @offset offset
      test "routes new Orb and snapshot archives with budget #{inspect(budget_gib)} GiB at offset #{offset}",
           %{account: account} do
        budget = (@budget_gib || 100) * @gib
        store = if @budget_gib, do: Map.put(@store, "archive_budget_bytes", budget), else: @store
        stub(Environment, :shard_storage_targets, fn -> %{"gra-v1" => store} end)

        # Account storage and other rack stores must not consume this budget.
        archived_orb(account, archive_bytes: 600 * @gib)
        archived_orb(account, amp_orb_id: "other-store", archive_store: "retired-store", archive_bytes: 600 * @gib)

        # Share one store's budget across accounts and count restored Orbs
        # awaiting deletion as well as snapshots whose node copy is gone.
        retained =
          archived_orb(account_fixture(),
            amp_orb_id: "restored",
            state: :running,
            archive_store: "gra-v1",
            archive_bytes: budget - 20 * @gib
          )

        disk_snapshot_fixture(
          account: account,
          node_name: nil,
          archived_at: hours_ago(1),
          archive_store: "gra-v1",
          archive_bytes: 20 * @gib + @offset,
          archive_key: "snapshot.sbxa"
        )

        sandbox = paused_orb(account)
        snapshot = disk_snapshot_fixture(account: account)

        expected_store = if @offset < 0, do: "gra-v1"

        stub(Storage, :multipart_start, fn _key, actor ->
          case expected_store do
            nil ->
              assert %Account{id: id} = actor
              assert id == account.id

            "gra-v1" ->
              assert %S3Target{id: "gra-v1"} = actor
          end

          {:ok, "upload-1"}
        end)

        stub(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _actor -> :ok end)
        stub(Storage, :object_exists?, fn _key, _actor -> true end)

        stub(Nodes, :call, fn "node-a", op, _args, _opts ->
          if op == "delete", do: {:ok, %{}}, else: archive_result()
        end)

        assert {:ok, archived} = Archives.archive(sandbox)
        assert archived.archive_store == expected_store

        # Remove only the newly written object from the accounting to test
        # both kinds against the exact same boundary.
        Repo.update!(Ecto.Changeset.change(archived, archived_at: nil))
        assert {:ok, archived_snapshot} = Archives.archive_disk_snapshot(snapshot)
        assert archived_snapshot.archive_store == expected_store

        if expected_store == nil do
          # Even if rack usage later falls, reads/deletes must keep using
          # the recorded account-storage route, not select a new store.
          Repo.delete!(retained)
          assert Archives.restore_site(archived) == nil

          expect(Storage, :generate_download_url, fn key, %Account{id: id}, _opts ->
            assert key == archived.archive_key
            assert id == account.id
            "https://account-storage/archive"
          end)

          assert {:ok, %{url: "https://account-storage/archive", bytes: bytes, sha256: "deadbeef"}} =
                   Archives.restore_source(archived)

          assert bytes == 2 * @gib

          expect(Storage, :delete_object, fn key, %Account{id: id} ->
            assert key == archived_snapshot.archive_key
            assert id == account.id
            :ok
          end)

          assert :ok = Archives.delete_disk_snapshot_archive(archived_snapshot)
        end
      end
    end

    test "archive an Orb to the store at its node's site and restore it on a node at that site", %{account: account} do
      sandbox = paused_orb(account)

      expect(Storage, :multipart_start, fn _key, %S3Target{id: "gra-v1", bucket: "sandbox-archives"} ->
        {:ok, "upload-1"}
      end)

      expect(Nodes, :call, fn "node-a", "archive", _args, _opts -> archive_result() end)
      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, %S3Target{id: "gra-v1"} -> :ok end)
      expect(Storage, :object_exists?, fn _key, %S3Target{id: "gra-v1"} -> true end)
      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)

      Archives.run()

      assert %Sandbox{state: :archived, archive_store: "gra-v1", archive_key: key} = archived = Repo.reload!(sandbox)
      assert Archives.restore_site(archived) == "gra"

      expect(Storage, :generate_download_url, fn ^key, %S3Target{bucket: "sandbox-archives"}, _opts ->
        "http://shard-storage/get"
      end)

      expect(Capacity, :place, fn %Sandbox{state: :creating} = placed, node_filter ->
        assert node_filter.(%{name: "node-b"})
        refute node_filter.(%{name: "node-c"})
        Repo.update!(Sandbox.update_changeset(placed, %{node_name: "node-b"}))
        {:ok, "node-b"}
      end)

      expect(Nodes, :call, fn "node-b",
                              "create",
                              %{from_archive: %{url: "http://shard-storage/get"}, expires_at_unix: expires_at},
                              opts ->
        # The node stops the restore when the server stops waiting for it.
        assert_in_delta expires_at, System.os_time(:second) + div(opts[:timeout], 1000), 5
        {:ok, %{"template_tag" => "sha-new"}}
      end)

      expect(Storage, :delete_object, fn ^key, %S3Target{id: "gra-v1"} -> :ok end)
      expect(Nodes, :call, fn "node-b", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)

      assert {:ok, %Sandbox{state: :running, node_name: "node-b"}} =
               AmpOrbs.dispatch(account, sandbox.amp_orb_id, %{operation: "spawn", orb_token: "fresh"})

      assert %Sandbox{archive_key: nil, archive_store: nil, archived_at: nil} = Repo.reload!(sandbox)
    end

    test "archives stay in the account's storage off the store's site and for accounts with their own storage",
         %{account: account} do
      off_site = paused_orb(account, node_name: "node-c")
      stub(Nodes, :connected_nodes, fn -> [@node, %{@node | name: "node-c"}] end)
      stub(Nodes, :call, fn _node, "archive", _args, _opts -> {:error, :unavailable} end)

      expect(Storage, :multipart_start, fn _key, %Account{id: id} when id == account.id -> {:ok, "upload-1"} end)
      expect(Storage, :multipart_abort, fn _key, "upload-1", %Account{} -> :ok end)
      assert {:error, :unavailable} = Archives.archive(off_site)

      custom =
        Repo.update!(
          Ecto.Changeset.change(account_fixture(),
            s3_bucket_name: "custom",
            s3_access_key_id: "key",
            s3_secret_access_key: "secret"
          )
        )

      reject(&Sites.shard_storage_site/1)
      expect(Storage, :multipart_start, fn _key, %Account{id: id} when id == custom.id -> {:ok, "upload-1"} end)
      expect(Storage, :multipart_abort, fn _key, "upload-1", %Account{} -> :ok end)
      assert {:error, :unavailable} = Archives.archive(paused_orb(custom))
    end

    test "an archive whose store is no longer configured stays archived", %{account: account} do
      sandbox = archived_orb(account, archive_store: "gra-v0")
      reject(&Capacity.place/2)
      reject(&Storage.delete_object/2)

      assert {:error, :archive_store_unavailable} =
               AmpOrbs.dispatch(account, "amp-thread", %{operation: "spawn", orb_token: "fresh"})

      assert %Sandbox{state: :archived, archive_store: "gra-v0"} = Repo.reload!(sandbox)

      assert {:error, :archive_store_unavailable} = AmpOrbs.dispatch(account, "amp-thread", %{operation: "delete"})
      assert %Sandbox{archive_key: key, archive_store: "gra-v0"} = Repo.reload!(sandbox)
      assert key == sandbox.archive_key
    end

    test "purging an account deletes its archives in its storage and in every store", %{account: account} do
      prefix = Archives.object_prefix(account.id)
      expect(Storage, :delete_all_objects, fn ^prefix, %Account{} -> :ok end)
      expect(Storage, :delete_all_objects, fn ^prefix, %S3Target{id: "gra-v1", bucket: "sandbox-archives"} -> :ok end)
      assert :ok = Archives.purge_account(account)
    end
  end

  describe "keep_restore_images/0" do
    test "sends every macOS host the images of recent macOS archives and of archived macOS snapshots", %{
      account: account
    } do
      recent = "ghcr.io/tuist/tuist-runner@sha256:" <> String.duplicate("a", 64)
      snapshot = "ghcr.io/tuist/tuist-runner@sha256:" <> String.duplicate("b", 64)
      stale = "ghcr.io/tuist/tuist-runner@sha256:" <> String.duplicate("c", 64)

      archived = fn opts ->
        sandbox_fixture([account: account, platform: :darwin, state: :archived, node_name: nil] ++ opts)
      end

      archived.(template_tag: recent, archived_at: hours_ago(24))
      archived.(template_tag: recent, archived_at: hours_ago(1))
      # Older than the window: its restore pulls the image.
      archived.(template_tag: stale, archived_at: hours_ago(8 * 24))
      # Not archived, or Linux: nothing to restore on a Mac.
      sandbox_fixture(account: account, platform: :darwin, state: :paused, template_tag: stale, archived_at: hours_ago(1))
      sandbox_fixture(account: account, state: :archived, template_tag: "sha-linux", archived_at: hours_ago(1))
      disk_snapshot_fixture(account: account, platform: :darwin, template_tag: snapshot, archived_at: hours_ago(24 * 30))
      disk_snapshot_fixture(account: account, platform: :darwin, template_tag: stale)

      stub(Nodes, :connected_nodes, fn ->
        [
          %{name: "mac-a", platform: "darwin"},
          %{name: "linux-a", platform: "linux"},
          %{name: "mac-b", platform: "darwin"}
        ]
      end)

      stub(Nodes, :command_args, fn name, args -> Map.put(args, :node_uid, "uid-" <> name) end)
      test_pid = self()

      stub(Nodes, :call, fn name, "keep_images", args, _opts ->
        send(test_pid, {:kept, name, args})
        if name == "mac-b", do: {:error, "unsupported macOS sandbox operation \"keep_images\""}, else: {:ok, nil}
      end)

      assert :ok = Archives.keep_restore_images()

      assert_received {:kept, "mac-a", %{images: [^recent, ^snapshot], node_uid: "uid-mac-a"}}
      assert_received {:kept, "mac-b", %{images: [^recent, ^snapshot]}}
      refute_received {:kept, "linux-a", _args}
    end
  end
end
