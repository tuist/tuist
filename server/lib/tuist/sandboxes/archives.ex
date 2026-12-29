defmodule Tuist.Sandboxes.Archives do
  @moduledoc """
  The archive tier of paused Amp Orbs.

  A paused Orb holds its memory image and disks on one node, reserving its
  full disk ceiling there. Once it has been paused for longer than
  `Tuist.Environment.sandbox_archive_after_hours/0`, or its node's reserved
  disk exceeds `Tuist.Environment.sandbox_archive_disk_high_water_percent/0`
  or its host's /data has less than 30% free, or no node has disk left for
  a new sandbox (`make_node_room/1`), least recently paused first, its node
  uploads the
  kernel, rootfs and workspace, with the memory image and VM state ahead of
  them when they are current, through presigned
  multipart URLs to the in-rack store at its node's site, or to the
  account's object storage when there is none available or the store's
  sandbox archive budget is exhausted or its physical free space cannot
  safely fit the upload, and the row becomes
  `archived` with no node, and the jail is deleted. The next spawn restores
  it on a node with room (`Tuist.Sandboxes` creates it `from_archive`). An
  archive with memory (`archive_memory`) goes to a node with the writing
  node's snapshot compatibility and resumes warm, its memory read from the
  archive as the guest touches it, so the object stays until that node
  reports `memory_loaded`; without memory, or when no such node is
  connected or has room, it cold boots: files survive, processes do not.

  With `Tuist.Environment.sandbox_archive_cache_after_minutes/0` set, a
  Linux Orb paused that long is uploaded early, in the background (a lower
  priority job on the `sandbox_archives` queue, one upload per node, paced
  by the node), and keeps its jail: the row stays `paused` on its node with
  `archive_cached_epoch` set to the residency epoch of the pause it was
  uploaded from (`cached?/1`). The jail is then only a cache of the archive:
  a resume on the node is as fast as before, and the archive becomes stale
  (the resume clears the epoch, and the next pause bumps the residency
  epoch past it), so `run/0` deletes it and the next pause uploads again.
  Placement counts a cached jail as reclaimable instead of reserved
  (`Tuist.Sandboxes.Capacity`), and disk pressure, a CI reclaim, a refused
  resume, the archive threshold or a placement that took its room drop it
  (`drop_cached/2`): the row becomes `archived` with no node in the time a
  node `delete` takes, without an upload. A node that loses, errors or
  leaves with a cached sandbox makes it `archived` too (`release_cached/1`).

  Any paused sandbox can also be archived on request (`request/1`, the
  dashboard's Archive button), whatever its source or pause age.

  The archive object is the only copy of an archived Orb, so nothing here
  deletes it without a verified replacement, a restore running on a node,
  or deletion of the sandbox or account. The upload runs without the sandbox's
  lock: the lock is taken to start it and again to finish it, and a resume meanwhile wins
  (the node cancels the upload, and a finish that finds the row changed
  since the upload started aborts it).

  An in-rack store is a shard storage target
  (`Tuist.Environment.shard_storage_targets/0`) with an `archive_bucket`.
  The row records which one holds its archive (`archive_store`), so a
  restore and a delete read it from there even after the target stops
  taking new archives, and a restore is placed on a node at its site.
  Accounts with their own S3 storage keep their archives there.

  Ready disk snapshots (`Tuist.Sandboxes.DiskSnapshot`) are archived the
  same way while the tier is on (`archive_disk_snapshot/1`, queued after
  each save and retried by `run/0`), with `archive_disks`, under
  `sandbox-archives/<account_id>/disk-snapshots/<snapshot_id>/`, so any
  node can create a sandbox from them (`create` with `from_archive`). The
  node copy stays: it is the fast path on its node. A snapshot archive is
  not the only copy of anything, so it is deleted with its snapshot row.
  Both kinds count toward each in-rack store's `archive_budget_bytes`, shared
  by all accounts, including restored archives awaiting deletion. The budget
  defaults to 100 GiB; Gravelines configures 1,250 GiB and canary 100 GiB to
  leave room for shard artifacts on their respective stores. Once reached,
  new uploads use account storage (Tigris by default, `archive_store: nil`).
  There is no per-account archive limit. Account-storage bytes and archives
  in other stores do not consume a store's budget. Uploads can cross the
  budget; it is a routing threshold, not a reservation. Before each upload,
  the store must report free bytes sufficient for the archive's worst-case
  size plus 1 GiB of headroom: a Garage store through every URL in its
  `archive_capacity_urls` (data and metadata volumes), a RustFS store
  (`archive_capacity: "rustfs"`) through its signed admin storage info, taking
  its tightest drive. Below 20% free on any RustFS drive, new archives go to
  account storage and offloading targets 25% free on every drive. Pending
  deletions count toward recovery for copying, but not for new uploads.
  Missing configuration, failed probes or missing readings
  route new archives to account storage too. These readings include other
  objects and delayed reclamation, but concurrent writers can still consume
  space after admission.

  Upload pressure and the periodic pass queue `offload_oldest/3`: completed
  Orb and snapshot archives move to account storage oldest `archived_at`
  first, across accounts, until enough bytes have been selected to relieve
  budget or measured-space pressure. Each pass copies at most ten objects,
  streaming to a fresh key under the same prefix and rereading the destination
  to verify its size and SHA-256 before atomically changing `archive_key` and
  `archive_store`. Failed or interrupted copies never replace the source.
  A pass starts no copy after its first once twelve minutes have passed and
  snoozes to continue, so it ends inside the worker's timeout.
  Durable cleanup jobs are scheduled before copying and with publication;
  unreferenced copies are deleted after two hours, longer than existing
  signed restore URLs and restore timeouts. Retiring rack copies still count
  against the budget until cleanup succeeds. New uploads continue falling
  back safely until both budget and measured free space allow vRack again;
  unknown capacity alone never triggers offloading. This moves data, not its
  retention deadline: no Orb archive expiry or account-storage cap is added.

  The same pass moves any sandbox's archive to account storage once it has
  slept untouched for seven days, whatever the store's pressure: the rack is
  a fast path for recently archived sandboxes, so it keeps only those, and
  the ones nobody wakes go where copies are redundant (Marek's decision,
  2026-12-24: 11 archives of November stayed in the rack while the store sat
  under its budget). A wake and the next sleep write a new archive to the
  rack again.
  """
  import Ecto.Query

  alias Tuist.AccountKeys
  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.KeyValueStore
  alias Tuist.Repo
  alias Tuist.Runners.Sites
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.DiskSnapshotCopy
  alias Tuist.Sandboxes.DiskSnapshots
  alias Tuist.Sandboxes.Events
  alias Tuist.Sandboxes.MacosCapacity
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.ProviderEnvironment
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Workers.ArchiveDiskSnapshotWorker
  alias Tuist.Sandboxes.Workers.ArchiveSandboxesWorker
  alias Tuist.Sandboxes.Workers.DeleteArchiveCopyWorker
  alias Tuist.Sandboxes.Workers.OffloadArchivesWorker
  alias Tuist.Sandboxes.Workers.RecoverArchiveUploadWorker
  alias Tuist.Shards.Storage, as: ShardStorage
  alias Tuist.Storage
  alias Tuist.Tasks

  require Logger

  @mib 1024 * 1024
  # HKDF salt of archive keys, so they never equal a Kura volume passphrase
  # derived from the same tenant key.
  @archive_key_salt "tuist-sandbox-archive/v1"
  @gib 1024 * @mib
  @default_archive_budget_bytes 100 * @gib
  @rustfs_low_percent 20
  @rustfs_recovery_percent 25
  # How long a macOS sandbox archive's image stays cached on every host
  # (`restore_images/0`). Restores of the week to 2026-12-06 came within
  # two days of their archive.
  @restore_image_days 7
  @empty_sha256 "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
  # The archived kernel, and room for the archive's framing and an
  # incompressible worst case on top of the disk ceiling.
  @kernel_allowance_bytes 512 * @mib
  # A sandbox's archive also holds its memory image (at most its memory,
  # since zero chunks are left out), its VM state and the memory index.
  @memory_state_allowance_bytes 64 * @mib
  # A warm restore reads memory from the archive until its node reports it
  # all loaded; past the download URL's lifetime it can no longer read it,
  # so a report that never arrived no longer protects the archive.
  @memory_loading_grace_seconds 2 * 3600
  # A warm restore loads its memory in 8 to 163 s (production, 2026-11-19).
  @restoring_window_seconds 180
  @min_part_size 32 * @mib
  @max_parts 2000
  @per_run 10
  # How long a sandbox's archive sleeps untouched in an in-rack store before
  # it moves to account storage (`offload_oldest/3`).
  @cold_after_days 7
  # An offload job starts no copy after this, except its first. A copy and
  # its verification took about 5.5 minutes for a 6 GiB archive (production,
  # 2026-12-23), so the largest rack archive (15.4 GiB) needs about 14: the
  # job ends inside Lifeline's 30-minute rescue and the worker's 31-minute
  # timeout, which killed batches of ten copies mid-transfer.
  @offload_window_ms to_timeout(minute: 12)
  # Fixed and bounded: retry real failures within minutes without a tight loop.
  @retry_after_minutes 5
  @interrupted_reasons [:not_connected, :node_disconnected, :timeout]
  # Above the node's 30-minute archive timeout: an upload this old belongs
  # to a caller that died.
  @abandoned_after_minutes 45
  # A macOS snapshot uploads in about 3 minutes. Recovery snoozes a minute
  # at a time while the uploader still holds its lock.
  @disk_snapshot_recovery_seconds 60
  # Cache uploads (`queue_cache_uploads/0`) wait behind every other job on
  # the `sandbox_archives` queue, such as disk snapshot archives.
  @cache_priority 3
  # A restore not settled by then belongs to a caller that died.
  @stuck_restore_minutes 15
  # How long a CI reclaim must last before its node's paused sandboxes move.
  # Linux host reservations last 38 s at the median and 114 s at p90
  # (production, 2026-11-15 to 2026-11-18), while a session restored from an
  # archive waits 44 s at the median; the job rechecks the reclaim when it
  # runs, so a reservation that ended by then leaves them where they are.
  @ci_archive_delay_seconds 120
  # Share of a host's /data (`disk.host_available_bytes`) below which the
  # sweep archives the host's paused sandboxes. Placement wants a new
  # sandbox's whole ceiling above 25% free (`Capacity.filesystem_room?/2`),
  # and the disk guard takes the host at 20%. On 2026-12-14 five hosts
  # reached 20.6-22.4% free with neither archiving, so the sweep started at
  # 23%. That still left a band where a host took no new sandbox and archived
  # nothing: a default Orb's ceiling (about 40 GiB, 4.5% of an 889 GB /data)
  # fits only above about 30%. On 2026-12-15, 10 to 13 of the 18 runner hosts
  # sat under 30% from 11:00 to 17:00 UTC, every archive restore was refused
  # for `filesystem` and waited for an on-demand archive upload, and the
  # restore p90 went from 38 s to 88 s (wait p90 from 1 s to 67 s).
  @host_free_percent 30
  # The proactive sweep leaves an Orb paused for less than this on its node:
  # Amp pauses an Orb between turns, and the next turn often follows within
  # minutes. Once the sweep started at 30% free, it archived 208 Orbs a day
  # paused under 10 minutes (83 a day before), 43% of them came back within
  # 30 minutes and restored from the archive (13 s at p50 against 0.17 s for
  # a resume on the node), and resumes cancelled uploads mid-way (36 a day,
  # 2026-12-16). A placement every node refused still archives any of them
  # (`make_node_room/1` without `disk_pressure`).
  @pressure_min_paused_minutes 10
  # A report can still bring an errored row back (a create the stuck reaper
  # errored that then finishes), so only one errored this long is cleared.
  @errored_settled_minutes 30
  # A macOS restore downloads its whole disk delta for up to 31 minutes.
  @stuck_macos_restore_minutes 35
  @archive_timeout to_timeout(minute: 31)
  @url_ttl_seconds 3600
  @readable_attempts 20
  @readable_interval_ms 3_000
  # Longer than the signed URL's lifetime plus a node's restore timeout.
  @copy_grace_seconds 2 * @url_ttl_seconds
  @copy_storage_salt "sandbox-archive-copy-storage"
  @storage_fields [:id, :s3_bucket_name, :s3_access_key_id, :s3_secret_access_key, :s3_region, :s3_endpoint]

  def object_prefix(account_id), do: "sandbox-archives/#{account_id}/"

  @doc """
  The bytes an account keeps in sandbox and disk snapshot archives,
  counting archives of restored Orbs whose deletion is still pending.
  """
  def archived_bytes(account_id) do
    archived_bytes(Sandbox, account_id: account_id) + archived_bytes(DiskSnapshot, account_id: account_id)
  end

  defp archived_bytes(schema, filters) do
    Repo.one(
      from s in schema,
        where: ^filters,
        where: not is_nil(s.archived_at),
        select: type(coalesce(sum(s.archive_bytes), 0), :integer)
    )
  end

  defp in_rack_archived_bytes(store) do
    routed_bytes(store) + retiring_bytes(store)
  end

  defp routed_bytes(store) do
    ids = store_ids(store)
    filter = dynamic([s], s.archive_store in ^ids)
    archived_bytes(Sandbox, filter) + archived_bytes(DiskSnapshot, filter)
  end

  # A retired store's ID (the chart's `target.aliases`) names the same
  # buckets as the store it was copied into, so its rows share that store's
  # disk: count them against its budget and offload them with it.
  defp store_ids(store) do
    [store | for({id, {%{"alias_of" => ^store}, _target}} <- stores(), do: id)]
  end

  # Switching the row does not reclaim disk: keep counting old copies until
  # their durable deletion jobs succeed, including jobs awaiting operator retry.
  defp retiring_bytes(store) do
    worker = Oban.Worker.to_string(DeleteArchiveCopyWorker)

    Repo.one(
      from j in Oban.Job,
        where: j.worker == ^worker and j.state not in ["completed", "cancelled"],
        where: fragment("?->>'store' = ANY(?)", j.args, ^store_ids(store)),
        select: fragment("COALESCE(SUM((?->>'bytes')::bigint), 0)::bigint", j.args)
    )
  end

  @doc """
  One pass of the archive tier: deletes the archives of restored Orbs,
  aborts uploads and restores whose caller died, queues the oldest idle Orb
  on each node above its disk high-water mark, then archives Orbs paused
  for longer than the configured threshold and queues the archives of
  ready disk snapshots not archived yet. Archiving is off while no
  threshold is configured; the cleanups always run.
  """
  def run do
    delete_restored_archives()
    abandon_stuck_uploads()
    revert_stuck_restores()
    for {id, {config, _target}} <- stores(), accepting?(config), do: queue_offload(id, 0)

    case Environment.sandbox_archive_after_hours() do
      nil ->
        :ok

      hours ->
        for {node, excess} <- pressure_nodes(),
            do: make_node_room([node.name], disk_pressure: true, bytes: excess)

        drop_expired_caches(hours)
        hours |> candidates() |> Enum.each(&archive/1)
        queue_cache_uploads()
        queue_disk_snapshot_archives()
    end
  end

  @doc """
  Makes room on nodes whose disk refused a new sandbox, any account's:
  drops a copy of a disk snapshot made for another node's sake
  (`DiskSnapshots.drop_copy/2`; the proactive `disk_pressure` sweep only
  drops a copy unused for an hour), else drops the jails of cached
  sandboxes there, least recently paused first, until `bytes:` (default one
  jail's worth) are freed (`drop_cached/2`), else queues the archive of the
  least recently paused idle Orb on them. Answers whether room is on its way,
  which is also the case while an archive is uploading from one of them.
  Answers false when archiving is off or they hold no Orb to archive. With
  `disk_pressure: true`, the worker rechecks the high-water mark before
  archiving; used by the proactive sweep.
  """
  def make_node_room(node_names, opts \\ []) when is_list(node_names) do
    node_names = node_names |> Enum.uniq() |> Enum.sort()

    cond do
      DiskSnapshots.drop_copy(node_names, idle_only: opts[:disk_pressure] == true) ->
        true

      DiskSnapshots.drop_archived_node_copy(node_names, idle_only: opts[:disk_pressure] == true) ->
        true

      !Environment.sandbox_archive_after_hours() or node_names == [] ->
        false

      freeing_on?(node_names, Keyword.get(opts, :bytes, 1)) ->
        true

      idle_paused_sessions() |> settled_for(opts) |> archivable() |> on_nodes(node_names) |> Repo.exists?() ->
        args = %{node_names: node_names}
        args = if opts[:disk_pressure], do: Map.put(args, :disk_pressure, true), else: args
        {:ok, _job} = args |> ArchiveSandboxesWorker.new() |> Oban.insert()
        true

      true ->
        false
    end
  end

  # Room already on its way: cached jails dropped now, or an upload running.
  defp freeing_on?(node_names, bytes), do: drop_cached(node_names, bytes) > 0 or uploading_on?(node_names)

  @doc """
  Whether a Linux node is about to free disk: an Orb archive uploads from
  it, or an archive of the oldest paused Orb on some nodes is due
  (`make_node_room/2`) and not yet uploading. A CI move-off scheduled for
  later (`move_off_node/1`) does not count: most never run. A Linux restore
  every node refused waits for it (`Tuist.Sandboxes`).
  """
  def freeing_room? do
    worker = Oban.Worker.to_string(ArchiveSandboxesWorker)

    Repo.exists?(
      from s in Sandbox,
        where: s.platform == :linux and not is_nil(s.node_name) and not is_nil(s.archive_upload_id)
    ) or
      Repo.exists?(
        from j in Oban.Job,
          where: j.worker == ^worker and j.state in ["available", "executing"],
          where: not is_nil(fragment("?->>'node_names'", j.args))
      )
  end

  @doc """
  Moves the paused sandboxes off a node CI is taking (its controller
  allocation asks for a reclaim, or a macOS host's grant is revoked for a
  CI host reservation), any source's, so a session that comes
  back resumes on any node with room instead of waiting for that one:
  queues the archive of the least recently paused one, two minutes later,
  when it only runs if CI still reclaims the node: most host reservations
  end sooner, and a sandbox they moved off would wait for a restore from
  the archive instead of a resume. Each allocation
  observation calls this again while the reclaim lasts, and one upload
  runs from the node at a time, so they move one after another. Off while
  the archive tier is.
  """
  def move_off_node(node_name) when is_binary(node_name) do
    # A cached jail is dropped without an upload, so an upload in flight
    # does not hold it back.
    if Environment.sandbox_archive_after_hours() &&
         (Repo.exists?(on_nodes(cached_paused(idle_paused()), [node_name])) or
            (not uploading_on?([node_name]) and Repo.exists?(on_nodes(archivable(idle_paused()), [node_name])))) do
      {:ok, _job} =
        %{node_names: [node_name], ci: true}
        |> ArchiveSandboxesWorker.new(schedule_in: @ci_archive_delay_seconds)
        |> Oban.insert()
    end

    :ok
  end

  @doc """
  Deletes the errored Linux agent sandboxes on a node CI reclaims (a cordon
  before the box is replaced, or the encryption rollout's maintenance),
  jail and row, once they have been errored for 30 minutes. Their jail cannot
  be archived and is lost with the box anyway, and the session's next turn
  would delete the row and start afresh (`Router.find_or_create_sandbox/3`);
  left alone, they blocked `encryption_drain/1` until a person deleted them.
  A row that still has an archive keeps it for a person to decide, and macOS
  rows are left to recovery. So is a row that errored while paused
  (`paused_at`: a failed resume, a report that missed it): its pause
  snapshot may be intact and the only copy, and a cordon is not always a
  replacement (…-dkf8m was cordoned for a network repair on 2026-12-23).
  Called with each allocation observation
  (`Capacity.reconcile_allocation/1`), never from a node's socket process.
  """
  def delete_errored_on_node(node_name) when is_binary(node_name) do
    settled_before = DateTime.add(DateTime.utc_now(), -@errored_settled_minutes * 60, :second)

    from(s in Sandbox,
      where:
        s.node_name == ^node_name and s.platform == :linux and s.purpose == :agent and s.state == :error and
          is_nil(s.archive_key) and is_nil(s.paused_at) and s.updated_at < ^settled_before
    )
    |> Repo.all()
    |> Enum.each(fn sandbox ->
      Logger.info("sandboxes: deleting an errored sandbox from a node CI reclaims",
        sandbox_id: sandbox.id,
        node: node_name,
        reason: sandbox.error_message
      )

      with {:error, reason} <- Sandboxes.delete(sandbox) do
        Logger.warning("sandboxes: could not delete an errored sandbox from a node CI reclaims",
          sandbox_id: sandbox.id,
          node: node_name,
          reason: inspect(reason)
        )
      end
    end)
  end

  @doc """
  What releasing `node_name` would lose: the agent sandboxes the node still
  holds (creating, resuming, running, paused or errored), with the account,
  whether an upload is in flight and when the last attempt was. Once the node
  is cordoned, CI reclaims it (`Capacity.ci_reclaim?/1`), idle running
  sandboxes are paused and paused ones are archived one at a time; this also
  queues the next archive, so a check keeps the drain moving. A running Orb
  in a turn pauses when Amp pauses it or the guest goes idle for ten minutes.

  With `pause_turns: true`, it also pauses the running sandboxes a turn
  still holds (`Sandboxes.pause_turn/1`), in the background: their memory
  travels with the archive, so the turn continues on another node once its
  sandbox is restored, and one with an exec in flight is tried again by the
  next check.

  `drained` is true once only errored rows are left: they hold a jail that
  cannot be archived and are lost with the box, like the release would lose
  them anyway. Remote-execution rows belong to their scheduler and are not
  listed.
  """
  def node_drain(node_name, opts \\ []) when is_binary(node_name) do
    # A macOS host's denied grant (a CI reservation, or the encryption
    # rollout's maintenance) is its reclaim.
    reclaiming = ci_taking?(node_name)
    if reclaiming, do: move_off_node(node_name)

    sandboxes =
      Repo.all(
        from s in Sandbox,
          join: a in assoc(s, :account),
          where:
            s.node_name == ^node_name and s.purpose == :agent and
              s.state in [:creating, :resuming, :running, :paused, :error],
          order_by: [asc: s.state, asc: s.paused_at],
          select: %{
            id: s.id,
            account: a.name,
            state: s.state,
            amp_orb_id: s.amp_orb_id,
            residency_work_id: s.residency_work_id,
            paused_at: s.paused_at,
            uploading: not is_nil(s.archive_upload_id),
            archive_attempted_at: s.archive_attempted_at
          }
      )

    if reclaiming and opts[:pause_turns] do
      for %{state: :running, residency_work_id: work_id, id: id} <- sandboxes, is_binary(work_id) do
        Tasks.run_async(fn -> pause_turn(id, node_name) end)
      end
    end

    %{
      node: node_name,
      reclaiming: reclaiming,
      archive_tier: not is_nil(Environment.sandbox_archive_after_hours()),
      sandboxes: sandboxes,
      drained: Enum.all?(sandboxes, &(&1.state == :error))
    }
  end

  @doc """
  The runners controller's check before it encrypts a node's
  `/data/sandboxes` (`infra/runners-controller`, the sandbox encryption
  rollout). Stricter than `node_drain/2`: the volume is created on an empty
  directory, so anything still on the node that is not disposable is lost.

  Moves the node's sandboxes like `node_drain/2` (only while its grant asks
  for a reclaim) and, while it does, gives up disposable disk on the node: a
  snapshot copy, then an archived snapshot's node copy, one of each per call.

  `empty` is true only when no agent sandbox row in any live or errored state
  names the node (errored rows block: their jail cannot be archived, and
  `delete_errored_on_node/1` clears those without an archive after 30
  minutes), no disk snapshot or copy is placed there, and the node is
  connected and reports no sandbox and no snapshot bytes. `blocking` lists what
  holds it. `connected` and `template_ready` let the controller check a node
  it just encrypted.
  """
  def encryption_drain(node_name) when is_binary(node_name) do
    drain = node_drain(node_name)

    if drain.reclaiming do
      DiskSnapshots.drop_copy([node_name])
      DiskSnapshots.drop_archived_node_copy([node_name])
    end

    snapshots = Repo.aggregate(from(s in DiskSnapshot, where: s.node_name == ^node_name), :count)

    copies =
      Repo.aggregate(from(c in DiskSnapshotCopy, where: c.node_name == ^node_name), :count)

    {connected, reported, snapshot_bytes, template_ready} =
      case Nodes.lookup(node_name) do
        {:ok, _pid, info} ->
          {true, length(Map.get(info, :sandboxes, [])), get_in(info, [:disk, :snapshots_bytes]) || 0,
           Enum.any?(Map.get(info, :templates, []), & &1.ready)}

        {:error, _reason} ->
          {false, 0, 0, false}
      end

    blocking =
      if(connected, do: [], else: ["node not connected"]) ++
        Enum.map(drain.sandboxes, &"sandbox #{&1.id} #{&1.state}") ++
        Enum.flat_map(
          [
            {snapshots, "#{snapshots} disk snapshots"},
            {copies, "#{copies} disk snapshot copies"},
            {reported, "node reports #{reported} sandboxes"},
            {snapshot_bytes, "node reports #{snapshot_bytes} snapshot bytes"}
          ],
          fn {count, reason} -> if count > 0, do: [reason], else: [] end
        )

    %{
      node: node_name,
      reclaiming: drain.reclaiming,
      archive_tier: drain.archive_tier,
      connected: connected,
      template_ready: template_ready,
      blocking: blocking,
      empty: blocking == []
    }
  end

  defp pause_turn(id, node_name) do
    with %Sandbox{} = sandbox <- Sandboxes.get_sandbox_by_id(id),
         {:error, reason} <- Sandboxes.pause_turn(sandbox) do
      Logger.warning("sandboxes: could not pause a turn off a node CI reclaims",
        sandbox_id: id,
        node: node_name,
        reason: inspect(reason)
      )
    end
  end

  @doc """
  Queues the archive of a paused sandbox whose own node refused its resume
  for room, so a later resume restores it on any node instead of waiting
  for that one. A resume the node admits meanwhile cancels the upload.
  Failed uploads back off as in `run/0`. Off while the archive tier is.
  """
  def move_off(%Sandbox{id: id}) do
    if Environment.sandbox_archive_after_hours() &&
         Repo.exists?(where(movable(idle_paused()), [s], s.id == ^id)) do
      {:ok, _job} = %{sandbox_id: id} |> ArchiveSandboxesWorker.new() |> Oban.insert()
    end

    :ok
  end

  @doc """
  Archives the least recently paused idle Orb on the nodes, queued by
  `make_node_room/1`, or drops the least recently paused cached sandbox's
  jail there instead when there is one (`drop_cached/2`). With
  `disk_pressure: true`, only nodes still above the high-water mark qualify.
  With `ci: true` (`move_off_node/1`), any paused sandbox on the nodes CI
  still reclaims, after every cached jail there is dropped.
  """
  def archive_oldest_on(node_names, opts \\ []) when is_list(node_names) do
    # Recheck a queued pressure job: a delete or another archive may have
    # freed room since the sweep. On-demand jobs still make room unconditionally.
    node_names = still_short(node_names, opts)
    base = if opts[:ci], do: idle_paused(), else: settled_for(idle_paused_sessions(), opts)
    # CI takes the whole node, so none of its cached jails can resume there.
    dropped = drop_cached(node_names, if(opts[:ci], do: :all, else: 1))

    cond do
      dropped > 0 and not opts[:ci] -> {:ok, :dropped}
      uploading_on?(node_names) -> {:ok, :skipped}
      true -> base |> archivable() |> on_nodes(node_names) |> archive_first(opts[:ci] == true)
    end
  end

  defp still_short(node_names, opts) do
    cond do
      opts[:disk_pressure] && Environment.sandbox_archive_after_hours() ->
        for {node, _excess} <- pressure_nodes(), node.name in node_names, do: node.name

      opts[:disk_pressure] ->
        []

      # A reservation released meanwhile leaves the sandboxes resumable where they are.
      opts[:ci] ->
        Enum.filter(node_names, &ci_taking?/1)

      true ->
        node_names
    end
  end

  defp settled_for(query, opts) do
    if opts[:disk_pressure] do
      paused_before = DateTime.add(now(), -@pressure_min_paused_minutes, :minute)
      where(query, [s], s.paused_at < ^paused_before)
    else
      query
    end
  end

  # A Linux node whose controller allocation asks for a reclaim, or a macOS
  # host whose grant CI's host reservation revoked.
  defp ci_taking?(node_name), do: Capacity.ci_reclaim?(node_name) or MacosCapacity.ci_reserved?(node_name)

  # The Linux nodes above the high-water mark, or whose host's /data is
  # below `@host_free_percent` free, each with how far past the larger of
  # the two. Cached jails count here, though placement counts them as free:
  # they still take the node's disk, and they are what the sweep drops first.
  # macOS hosts budget their disk themselves (`MacosCapacity`).
  defp pressure_nodes do
    percent = Environment.sandbox_archive_disk_high_water_percent()

    for node <- Nodes.connected_nodes(),
        node[:platform] != "darwin",
        excess = max(budget_excess(node, percent), host_excess(node)),
        excess > 0,
        do: {node, excess}
  end

  defp budget_excess(_node, nil), do: 0

  defp budget_excess(node, percent) do
    case Capacity.disk_budget_bytes(node) do
      budget when is_integer(budget) ->
        Capacity.reserved_disk_bytes(node) + Capacity.cached_disk_bytes(node) - div(budget * percent, 100)

      :unbounded ->
        0
    end
  end

  # A daemon without HOST_DATA_DIR reports no /data apart from its volume.
  defp host_excess(%{disk: %{host_available_bytes: available, host_total_bytes: total}})
       when is_integer(available) and is_integer(total), do: div(total * @host_free_percent, 100) - available

  defp host_excess(_node), do: 0

  # A node drain (`ci`) reruns until the node is empty, so say why a run
  # left its sandbox on the node: a skip or failure is otherwise silent.
  defp archive_first(query, ci) do
    query
    |> order_by([s], asc: s.paused_at, asc: s.id)
    |> limit(1)
    |> Repo.one()
    |> case do
      nil ->
        {:ok, :skipped}

      sandbox ->
        result = archive(sandbox)

        if ci and not match?({:ok, %Sandbox{state: :archived}}, result) do
          Logger.warning("sandboxes: could not move a sandbox off a node CI reclaims",
            sandbox_id: sandbox.id,
            node: sandbox.node_name,
            reason: inspect(result)
          )
        end

        result
    end
  end

  defp on_nodes(query, node_names), do: where(query, [s], s.node_name in ^node_names)

  defp uploading_on?(node_names) do
    Repo.exists?(from s in Sandbox, where: s.node_name in ^node_names and not is_nil(s.archive_upload_id))
  end

  defp archivable(base \\ idle_paused_sessions()), do: where(base, ^uploadable())

  # Rows a move off their node takes: a cached one is dropped, any other uploaded.
  defp movable(base), do: where(base, ^dynamic([s], ^cached_condition() or ^uploadable()))

  defp cached_paused(base), do: where(base, ^cached_condition())

  defp uploadable do
    retry_before = DateTime.add(now(), -@retry_after_minutes, :minute)

    dynamic(
      [s],
      is_nil(s.archived_at) and is_nil(s.archive_upload_id) and
        (is_nil(s.archive_attempted_at) or s.archive_attempted_at < ^retry_before or
           s.archive_attempted_at < s.paused_at)
    )
  end

  @doc """
  Whether a paused sandbox's jail is only a cache of its archive: the
  archive was uploaded from this very pause (`archive_cached_epoch` is the
  residency epoch, which every pause bumps) and the jail stayed on its
  node. Dropping the jail then loses nothing (`drop_cached/2`).
  """
  def cached?(%Sandbox{
        state: :paused,
        node_name: node_name,
        archived_at: %DateTime{},
        archive_cached_epoch: epoch,
        residency_epoch: epoch
      })
      when is_binary(node_name) and is_integer(epoch), do: true

  def cached?(_sandbox), do: false

  @doc "`cached?/1` as a query condition on a sandbox binding."
  def cached_condition do
    # Never NULL, so a negation of it keeps every uncached row.
    dynamic(
      [s],
      s.state == :paused and not is_nil(s.node_name) and not is_nil(s.archived_at) and
        not is_nil(s.archive_cached_epoch) and s.archive_cached_epoch == s.residency_epoch
    )
  end

  # Orbs, persistent sandboxes, Claude Code sessions' and legacy Tuist
  # threads' sandboxes. A persistent sandbox sleeps here: it has no lifetime
  # whose expiry would archive it, and it is never deleted, so without the
  # tier it would hold its node's disk for good.
  # Active consumers restore an archive through `AmpOrbs` or
  # `Router.find_or_create_sandbox/3`. On macOS,
  # every source's: a paused VM holds its disk on a Mac it shares with CI,
  # and a resume restores an archived one (`Sandboxes.resume/1`).
  defp idle_paused_sessions do
    claude_code = from(e in AgentEnvironment, where: e.kind == :claude_code, select: e.id)
    threads = from(e in ProviderEnvironment, where: like(e.external_key, "threads/%"), select: e.id)
    # A repository snapshot's builder (its row shares the build's ID) pauses
    # once its script ends and then waits on its node for room to save the
    # snapshot; archiving it fails the build (`ClaudeCodeSnapshots`).
    builders = from(d in DiskSnapshot, where: d.state == :building, select: d.id)

    where(
      idle_paused(),
      [s],
      (s.platform == :darwin or not is_nil(s.amp_orb_id) or s.persistent or
         s.agent_environment_id in subquery(claude_code) or s.provider_environment_id in subquery(threads)) and
        s.id not in subquery(builders)
    )
  end

  # Remote-execution rows belong to their scheduler and lease, never archived.
  # A macOS VM is archived once evicted: its host saved it to disk and
  # released its slot; a resident pause still holds the VM in memory.
  # A simulator host is never archived: its simulators are processes of the
  # VM, which an archive (disks only) cannot carry, so a restore cold boots a
  # Mac whose `ready` simulators are gone. On 2026-12-21 a resume CI refused
  # moved one off its host a minute after its create, and every device action
  # then answered `device_not_booted`. Its eviction checkpoint keeps them; a
  # refused resume waits for room on its host instead, and an idle simulator
  # is reaped with its host after 10 minutes anyway (`Simulators.reap/0`).
  defp idle_paused do
    from(s in Sandbox,
      where:
        s.state == :paused and (s.platform == :linux or (s.platform == :darwin and not s.resident)) and
          s.purpose == :agent and not s.simulator_host and not is_nil(s.node_name) and is_nil(s.residency_work_id) and
          not is_nil(s.paused_at)
    )
  end

  defp candidates(hours) do
    paused_before = DateTime.add(now(), -hours, :hour)

    archivable()
    |> where([s], s.paused_at < ^paused_before)
    |> order_by([s], asc: s.paused_at)
    |> limit(@per_run)
    |> Repo.all()
  end

  # Queues the background upload of the least recently paused Linux Orb
  # paused longer than the cache threshold on each node that is not already
  # uploading, loading a warm restore (which shares the node's bandwidth to
  # the store) or taken by CI (which moves its sandboxes off at full speed).
  defp queue_cache_uploads do
    with minutes when is_integer(minutes) <- Environment.sandbox_archive_cache_after_minutes() do
      paused_before = DateTime.add(now(), -minutes, :minute)
      busy = MapSet.new(restoring_nodes() ++ uploading_nodes())

      archivable()
      |> where([s], s.platform == :linux and s.paused_at < ^paused_before)
      |> order_by([s], asc: s.paused_at, asc: s.id)
      |> Repo.all()
      |> Enum.uniq_by(& &1.node_name)
      |> Enum.reject(&(MapSet.member?(busy, &1.node_name) or Capacity.ci_reclaim?(&1.node_name)))
      |> Enum.take(@per_run)
      |> Enum.each(&queue_cache_upload/1)
    end

    :ok
  end

  defp queue_cache_upload(%Sandbox{id: id}) do
    {:ok, _job} =
      %{sandbox_id: id, cache: true}
      |> ArchiveSandboxesWorker.new(queue: :sandbox_archives, priority: @cache_priority)
      |> Oban.insert()
  end

  defp uploading_nodes do
    Repo.all(from s in Sandbox, where: not is_nil(s.node_name) and not is_nil(s.archive_upload_id), select: s.node_name)
  end

  # A cached jail is kept for as long as an uncached paused Orb would have
  # stayed on its node, so a long pause gives its disk back as before.
  defp drop_expired_caches(hours) do
    paused_before = DateTime.add(now(), -hours, :hour)

    idle_paused()
    |> cached_paused()
    |> where([s], s.paused_at < ^paused_before)
    |> order_by([s], asc: s.paused_at)
    |> limit(@per_run)
    |> Repo.all()
    |> Enum.each(&drop_cached_sandbox/1)
  end

  @doc """
  Drops the jails of cached sandboxes (`cached?/1`) on the nodes, least
  recently paused first, until they held `bytes` (each counted as
  `Capacity.cached_jail_bytes/2` does), or all of them with `:all`. Each row
  becomes `archived` with no node, and its node deletes the jail; a
  sandbox whose lock is held, such as one resuming, is passed over. Answers
  how many it dropped.
  """
  def drop_cached(node_names, bytes) when is_list(node_names) and (is_integer(bytes) or bytes == :all) do
    nodes = Map.new(node_names, &{&1, node_info(&1)})

    idle_paused()
    |> cached_paused()
    |> on_nodes(node_names)
    |> order_by([s], asc: s.paused_at, asc: s.id)
    |> Repo.all()
    |> Enum.reduce_while({0, 0}, fn sandbox, {dropped, freed} ->
      if bytes != :all and freed >= bytes do
        {:halt, {dropped, freed}}
      else
        case drop_cached_sandbox(sandbox) do
          {:ok, %Sandbox{}} ->
            {:cont, {dropped + 1, freed + Capacity.cached_jail_bytes(nodes[sandbox.node_name], sandbox)}}

          _not_dropped ->
            {:cont, {dropped, freed}}
        end
      end
    end)
    |> elem(0)
  end

  defp node_info(node_name) do
    case Nodes.lookup(node_name) do
      {:ok, _pid, info} -> Map.put(info, :name, node_name)
      {:error, _reason} -> %{name: node_name}
    end
  end

  defp drop_cached_sandbox(%Sandbox{id: id}) do
    case Sandboxes.with_sandbox_lock(id, fn -> drop_cached_locked(id) end, wait: false) do
      {:error, :locked} -> {:ok, :skipped}
      result -> result
    end
  end

  @doc """
  Drops the jail of a cached sandbox (`cached?/1`) for a caller that holds
  its lock: the row becomes `archived` with no node, and its archive is the
  sandbox's copy. Answers `{:ok, %Sandbox{state: :archived}}`, or
  `{:ok, :skipped}` when the sandbox is not cached.
  """
  def drop_cached_locked(id) do
    with %Sandbox{} = sandbox <- Sandboxes.get_sandbox_by_id(id),
         true <- cached?(sandbox),
         1 <- uncache(sandbox) do
      archived = Sandboxes.get_sandbox_by_id(id)
      Events.record(archived, "archived")

      Logger.info("sandboxes: dropped a cached sandbox's jail from its node",
        sandbox_id: id,
        node: sandbox.node_name,
        archive_bytes: sandbox.archive_bytes
      )

      delete_from_node(sandbox)
      {:ok, archived}
    else
      _ -> {:ok, :skipped}
    end
  end

  @doc """
  Makes a cached sandbox (`cached?/1`) whose node lost its jail, reported it
  errored, or left the cluster `archived` with no node: its archive holds
  everything the jail did, so its next spawn restores it like any archived
  sandbox. Runs from a node's socket, which never waits on a sandbox lock,
  so it only applies while the row is still cached on that node. Answers
  how many rows it changed.
  """
  def release_cached(%Sandbox{} = sandbox) do
    case uncache(sandbox) do
      1 ->
        Events.record(%{sandbox | state: :archived, node_name: nil}, "archived")
        Logger.info("sandboxes: archived a cached sandbox its node no longer holds", sandbox_id: sandbox.id)
        1

      count ->
        count
    end
  end

  # The jail is a copy of the archive, which a later warm restore reads
  # again until its node reports the memory loaded (`memory_loading_attrs/1`).
  defp uncache(%Sandbox{id: id, node_name: node_name}) when is_binary(node_name) do
    {count, _} =
      Repo.update_all(
        from(s in Sandbox,
          where: s.id == ^id and s.node_name == ^node_name,
          where: ^cached_condition(),
          update: [
            set: [
              state: :archived,
              node_name: nil,
              residency_work_id: nil,
              archive_cached_epoch: nil,
              archive_memory: fragment("? - 'loaded'", s.archive_memory),
              updated_at: ^now()
            ]
          ]
        ),
        []
      )

    count
  end

  defp uncache(_sandbox), do: 0

  @doc """
  Whether `request/1` can archive the sandbox now: it is paused on a node
  and neither archived nor uploading, or it is cached (`cached?/1`) and
  its jail is dropped instead. The same conditions `archive/1` starts an
  upload under.
  """
  def archivable?(%Sandbox{
        platform: :linux,
        state: :paused,
        node_name: node_name,
        paused_at: %DateTime{},
        residency_work_id: nil,
        archived_at: nil,
        archive_upload_id: nil
      })
      when is_binary(node_name), do: true

  def archivable?(%Sandbox{
        platform: :darwin,
        simulator_host: false,
        resident: false,
        state: :paused,
        node_name: node_name,
        paused_at: %DateTime{},
        residency_work_id: nil,
        archived_at: nil,
        archive_upload_id: nil
      })
      when is_binary(node_name), do: true

  def archivable?(%Sandbox{residency_work_id: nil} = sandbox), do: cached?(sandbox)
  def archivable?(%Sandbox{}), do: false

  @doc """
  Queues the archive of one paused sandbox someone asked for, whatever its
  source and however long it has been paused. The upload can take minutes,
  so it runs in `ArchiveSandboxesWorker`; the sandbox stays paused until
  it completes.
  """
  def request(%Sandbox{} = sandbox) do
    if archivable?(sandbox) do
      {:ok, _job} = %{sandbox_id: sandbox.id} |> ArchiveSandboxesWorker.new() |> Oban.insert()
      :ok
    else
      {:error, {:invalid_state, sandbox.state}}
    end
  end

  @doc """
  Archives a paused Orb and removes it from its node. Answers
  `{:ok, %Sandbox{state: :archived}}`, `{:ok, :skipped}` when the sandbox
  is not archivable right now (busy, resumed, not idle, storage or node
  unsuited), or `{:error, reason}` when the upload failed; it stays paused
  on its node either way.
  """
  def archive(%Sandbox{id: id}, opts \\ []) do
    cache = Keyword.get(opts, :cache, false)

    result =
      with_upload_lock(id, fn ->
        case Sandboxes.with_sandbox_lock(id, fn -> start(id, cache) end, wait: false) do
          {:ok, %Sandbox{}} = dropped ->
            dropped

          {:ok, %{} = upload} ->
            case upload |> transfer() |> finish(upload) do
              {:error, :locked} = error ->
                # The finish callback did not run. Do not leave its upload claimed.
                discard(Sandbox, upload, cancelled: true)
                error

              result ->
                result
            end

          {:error, :locked} ->
            {:ok, :skipped}

          other ->
            other
        end
      end)

    if result == :aborted, do: {:ok, :skipped}, else: result
  end

  # Held by the uploading process, not a database connection. Unlike the
  # lifecycle lock it spans transfer, but resume/delete never take this lock.
  # Process/replica death releases it even if Oban still says "executing".
  defp with_upload_lock(id, fun) do
    :global.trans({{__MODULE__, :upload, id}, self()}, fun, [node() | Node.list()], 0)
  end

  # A cached sandbox is moved off by dropping its jail: its archive is
  # current. A cache upload runs only on a Linux node with no other upload,
  # so one node's bandwidth to the store serves one background upload.
  defp start(id, cache) do
    case Sandboxes.get_sandbox_by_id(id) do
      %Sandbox{} = sandbox ->
        cond do
          cached?(sandbox) and not cache -> drop_cached_locked(id)
          cache and not cache_uploadable?(sandbox) -> {:ok, :skipped}
          true -> start_sandbox_upload(sandbox, cache)
        end

      nil ->
        {:ok, :skipped}
    end
  end

  defp cache_uploadable?(sandbox),
    do: not cached?(sandbox) and sandbox.platform == :linux and not uploading_on?([sandbox.node_name])

  defp start_sandbox_upload(sandbox, cache) do
    with %Sandbox{
           state: :paused,
           node_name: node_name,
           paused_at: %DateTime{},
           residency_work_id: nil,
           archived_at: nil,
           archive_upload_id: nil
         }
         when is_binary(node_name) <- sandbox,
         %Account{} = account <- Repo.get(Account, sandbox.account_id),
         {:ok, node} <- connected_node(node_name),
         :ok <- archiving_host(sandbox, node) do
      key = object_prefix(account.id) <> "#{sandbox.id}/#{Ecto.UUID.generate()}.sbxa"

      case start_upload(account, node, sandbox, key) do
        {:ok, upload} ->
          upload = with_seal(upload, account, node)
          recover_args = %{sandbox_id: sandbox.id, upload_id: upload.upload_id}
          recover_args = if cache, do: Map.put(recover_args, :cache, true), else: recover_args
          # Publish ownership and its recovery job together. No connection is
          # checked out while the node transfers or object readability is polled.
          {:ok, _} =
            Repo.transaction(fn ->
              sandbox
              |> Sandbox.update_changeset(%{
                archive_key: key,
                archive_store: upload.store,
                archive_upload_id: upload.upload_id,
                archive_attempted_at: now()
              })
              |> Repo.update!()

              recover_args
              |> RecoverArchiveUploadWorker.new(schedule_in: @retry_after_minutes * 60)
              |> Oban.insert!()
            end)

          {:ok, Map.merge(upload, %{sandbox: sandbox, cache: cache})}

        {:error, reason} ->
          mark_attempted(Sandbox, sandbox.id)
          {:error, reason}

        :unsupported ->
          {:ok, :skipped}
      end
    else
      _ -> {:ok, :skipped}
    end
  end

  # A macOS host archives only once its tart-kubelet says so. Back off an
  # older host's sandboxes like a failed upload, so they do not stay at the
  # head of every run's oldest-first candidates.
  defp archiving_host(%Sandbox{platform: :darwin} = sandbox, node) do
    if Map.get(node, :archives) == true do
      :ok
    else
      mark_attempted(Sandbox, sandbox.id)
      :skip
    end
  end

  defp archiving_host(_sandbox, _node), do: :ok

  # Starts the multipart upload of the disks of `subject` (a sandbox or a
  # disk snapshot) on `node` into the store `select_store/3` picks, and
  # presigns its part URLs for the node. An attempt that failed since its
  # last success or cancellation (`archive_attempted_at`) retries into the
  # account's storage, which any node reaches: a node keeps its
  # private-network label while its link to the in-rack store is down
  # (…-dkf8m, 2026-12-23), so its drain would retry that store forever.
  defp start_upload(account, %{name: node_name} = node, subject, key) do
    max_bytes = archive_ceiling_bytes(subject, node) + @kernel_allowance_bytes + memory_allowance(subject)
    max_bytes = max_bytes + div(max_bytes, 100)

    {store, actor} =
      if subject.archive_attempted_at, do: {nil, account}, else: select_store(account, node_name, max_bytes)

    if Storage.supports_signed_upload_headers?(actor) do
      {part_size, parts} = parts(max_bytes)

      with {:ok, upload_id} <- Storage.multipart_start(key, actor) do
        urls =
          for part <- 1..parts,
              do: Storage.multipart_generate_url(key, upload_id, part, actor, expires_in: @url_ttl_seconds)

        {:ok, %{store: store, actor: actor, key: key, upload_id: upload_id, part_size: part_size, urls: urls}}
      end
    else
      :unsupported
    end
  end

  # A macOS snapshot is the overlay its host measured, not a whole root disk.
  defp archive_ceiling_bytes(%DiskSnapshot{platform: :darwin, disk_bytes: bytes}, _node) when is_integer(bytes), do: bytes
  defp archive_ceiling_bytes(subject, node), do: Capacity.disk_snapshot_ceiling_bytes(subject, node)

  defp memory_allowance(%Sandbox{platform: :darwin}), do: 0

  defp memory_allowance(%Sandbox{memory_mb: memory_mb} = sandbox) when is_integer(memory_mb),
    do: Sandbox.boot_memory_mb(sandbox) * @mib + @memory_state_allowance_bytes

  defp memory_allowance(_subject), do: 0

  # The archive is at most the files' sizes plus a small framing and
  # compression overhead; parts grow past the minimum so no archive needs
  # more than @max_parts presigned URLs.
  defp parts(max_bytes) do
    part_size = max(@min_part_size, div(max_bytes + @max_parts - 1, @max_parts))
    part_size = div(part_size + @mib - 1, @mib) * @mib
    {part_size, div(max_bytes + part_size - 1, part_size)}
  end

  # A node that restores lazy disks also writes them: the rootfs and the
  # workspace chunked after the memory, so a restore reads them by range.
  # A macOS host archives the VM's disk delta alone: its checkpoint is
  # encrypted for that Mac, so a moved session cold boots.
  defp transfer(%{sandbox: sandbox} = upload) do
    args = put_seal(%{sandbox_id: sandbox.id, part_size: upload.part_size, part_urls: upload.urls}, upload)

    args =
      if sandbox.platform == :darwin,
        do: Map.put(args, :node_uid, sandbox.node_uid),
        else: Map.merge(args, %{memory: true, lazy_disks: lazy_disks_node?(sandbox.node_name)})

    # A cache upload frees nothing by itself: the node paces it so it never
    # crowds out a warm restore's or a forced archive's transfer.
    args = if upload.cache, do: Map.put(args, :background, true), else: args

    Nodes.call(sandbox.node_name, "archive", args, timeout: @archive_timeout)
  end

  defp lazy_disks_node?(node_name) do
    match?({:ok, _pid, %{lazy_disks: true}}, Nodes.lookup(node_name))
  end

  defp finish({:ok, %{"parts" => [_ | _] = parts, "bytes" => bytes, "sha256" => sha256} = data}, upload)
       when is_integer(bytes) and is_binary(sha256) do
    %{sandbox: sandbox, actor: actor, key: key, upload_id: upload_id, cache: cache} = upload
    parts = for %{"part_number" => number, "etag" => etag} <- parts, do: {number, etag}

    Sandboxes.with_sandbox_lock(sandbox.id, fn ->
      fresh = Sandboxes.get_sandbox_by_id(sandbox.id)

      if unchanged?(fresh, sandbox, upload_id) do
        case complete(key, upload_id, parts, actor) do
          :ok when cache ->
            cache(fresh, data, upload)

          :ok ->
            {:ok, archived} =
              fresh
              |> Sandbox.update_changeset(%{
                state: :archived,
                node_name: nil,
                residency_work_id: nil,
                archive_upload_id: nil,
                archive_attempted_at: nil,
                archive_bytes: bytes,
                archive_sha256: sha256,
                archive_memory: archive_memory(data, fresh.node_name),
                archive_seal: archive_seal(data, upload),
                archived_at: now()
              })
              |> Repo.update()

            Events.record(archived, "archived")

            Logger.info("sandboxes: sandbox archived",
              sandbox_id: sandbox.id,
              node: sandbox.node_name,
              archive_bytes: bytes,
              stored_bytes: data["stored_bytes"],
              memory_bytes: data["memory_bytes"],
              disks_synced: data["disks_synced"],
              duration_ms: data["duration_ms"]
            )

            delete_from_node(sandbox)
            {:ok, archived}

          {:error, reason} ->
            discard(Sandbox, upload)
            {:error, reason}
        end
      else
        discard(Sandbox, upload, cancelled: true)
        {:ok, :skipped}
      end
    end)
  end

  defp finish({:ok, _data}, upload) do
    discard(Sandbox, upload)
    {:error, :invalid_archive_result}
  end

  # sandboxd distinguishes a resume/delete cancellation from upload failures.
  # The next pause is eligible immediately, not after the failure backoff.
  defp finish({:error, "archive interrupted by a resume or delete"}, upload) do
    discard(Sandbox, upload, cancelled: true)
    {:ok, :skipped}
  end

  # Older daemon shutdowns paused without syncing. Never drop the memory
  # image or bypass the node's sync guard: admit a resume and synced pause,
  # then let the next sweep upload the refreshed checkpoint. A node that
  # admits no resume, such as one CI reclaims, backs the sandbox off like a
  # failed upload, so it does not stay the oldest candidate of every run.
  defp finish({:error, "disks were not synced by the last pause: " <> _id}, %{sandbox: sandbox} = upload) do
    discard(Sandbox, upload, cancelled: true)

    case Sandboxes.sync_paused_disks(sandbox) do
      {:ok, _} ->
        {:ok, :skipped}

      {:error, reason} ->
        Logger.warning("sandboxes: archiving a sandbox failed",
          sandbox_id: sandbox.id,
          node: sandbox.node_name,
          reason: inspect({:disks_not_synced, reason})
        )

        mark_attempted(Sandbox, sandbox.id)
        {:error, {:disks_not_synced, reason}}
    end
  end

  # Losing the command caller/socket says nothing about the Orb's disks.
  # Abort this upload, but do not penalize the Orb on the next sweep.
  defp finish({:error, reason}, upload) when reason in @interrupted_reasons do
    discard(Sandbox, upload, cancelled: true)
    {:error, reason}
  end

  defp finish({:error, reason}, %{sandbox: sandbox} = upload) do
    Logger.warning("sandboxes: archiving a sandbox failed",
      sandbox_id: sandbox.id,
      node: sandbox.node_name,
      reason: inspect(reason)
    )

    discard(Sandbox, upload)
    {:error, reason}
  end

  # A resume, pause or delete since the upload started means the archive no
  # longer holds the sandbox's latest disks.
  # A node that archived the memory image ahead of the disks says where the
  # disks start; older nodes archive the disks alone.
  # `node` is the node it was archived from, which a warm restore avoids.
  # `lazy_disks`: the disks are chunked ahead of the disk stream too, which
  # only a node whose hello sets `lazy_disks` can restore.
  # A node archives a pause that did not sync its disks only with its
  # memory (`disks_synced: false`); such an archive never cold boots.
  defp archive_memory(%{"tail_offset" => offset, "tail_sha256" => sha256, "compat" => compat} = data, node)
       when is_integer(offset) and offset > 0 and is_binary(sha256) and is_binary(compat) do
    memory = %{"tail_offset" => offset, "tail_sha256" => sha256, "compat" => compat, "node" => node}
    # What a warm restore installs before its balloon holds the guest again
    # (`Capacity.charge_bytes/1`).
    memory = if is_integer(data["memory_bytes"]), do: Map.put(memory, "memory_bytes", data["memory_bytes"]), else: memory
    memory = if data["lazy_disks"] == true, do: Map.put(memory, "lazy_disks", true), else: memory
    if data["disks_synced"] == false, do: Map.put(memory, "warm_only", true), else: memory
  end

  defp archive_memory(_data, _node), do: nil

  # A cache upload keeps the sandbox paused on its node. Its archive is
  # complete on the node (`loaded`), so `loading_disks?/1` never mistakes
  # the archive of a sandbox resumed since for the only copy of its disks;
  # `uncache/1` drops the mark again when the jail goes.
  defp cache(fresh, %{"bytes" => bytes, "sha256" => sha256} = data, upload) do
    memory =
      case archive_memory(data, fresh.node_name) do
        nil -> nil
        memory -> Map.put(memory, "loaded", true)
      end

    {:ok, cached} =
      fresh
      |> Sandbox.update_changeset(%{
        archive_upload_id: nil,
        archive_attempted_at: nil,
        archive_bytes: bytes,
        archive_sha256: sha256,
        archive_memory: memory,
        archive_seal: archive_seal(data, upload),
        archived_at: now(),
        archive_cached_epoch: fresh.residency_epoch
      })
      |> Repo.update()

    Logger.info("sandboxes: sandbox archive uploaded, its jail kept as a cache",
      sandbox_id: fresh.id,
      node: fresh.node_name,
      archive_bytes: bytes,
      stored_bytes: data["stored_bytes"],
      memory_bytes: data["memory_bytes"],
      duration_ms: data["duration_ms"]
    )

    {:ok, cached}
  end

  defp unchanged?(%Sandbox{} = fresh, sandbox, upload_id) do
    fresh.state == :paused and fresh.node_name == sandbox.node_name and fresh.paused_at == sandbox.paused_at and
      fresh.residency_work_id == nil and fresh.residency_epoch == sandbox.residency_epoch and
      fresh.archive_upload_id == upload_id
  end

  defp unchanged?(nil, _sandbox, _upload_id), do: false

  # Tigris answers a completion before the object is readable, so the
  # archive only counts once a HEAD finds it.
  defp complete(key, upload_id, parts, actor) do
    with result when result in [:ok, {:error, :multipart_upload_not_found}] <-
           Storage.multipart_complete_upload(key, upload_id, parts, actor),
         true <- readable?(key, actor, @readable_attempts) do
      :ok
    else
      false -> {:error, :archive_not_readable}
      {:error, reason} -> {:error, reason}
    end
  end

  defp readable?(key, actor, attempts) do
    cond do
      Storage.object_exists?(key, actor) ->
        true

      attempts <= 1 ->
        false

      true ->
        Process.sleep(@readable_interval_ms)
        readable?(key, actor, attempts - 1)
    end
  end

  # Aborts the upload and clears it from the row of `schema` (a sandbox or
  # a disk snapshot) that still records it. Only failures retain backoff.
  defp discard(schema, %{upload_id: upload_id} = upload, opts \\ []) do
    abort(upload)
    clear_upload(schema, upload_id, opts)
  end

  defp clear_upload(schema, upload_id, opts) do
    attrs = [archive_key: nil, archive_store: nil, archive_upload_id: nil, updated_at: now()]
    attrs = if opts[:cancelled], do: Keyword.put(attrs, :archive_attempted_at, nil), else: attrs

    Repo.update_all(from(s in schema, where: s.archive_upload_id == ^upload_id and is_nil(s.archived_at)),
      set: attrs
    )

    :ok
  end

  defp abort(%{actor: actor, key: key, upload_id: upload_id}) do
    case Storage.multipart_abort(key, upload_id, actor) do
      :ok -> :ok
      other -> Logger.warning("sandboxes: could not abort an archive upload", archive_key: key, reason: inspect(other))
    end
  end

  defp mark_attempted(schema, id) do
    Repo.update_all(from(s in schema, where: s.id == ^id), set: [archive_attempted_at: now()])
  end

  # The row is archived already, so a node that is away removes the jail
  # when its next report lists a sandbox the server keeps archived.
  # A macOS host runs only commands for its current incarnation.
  defp delete_from_node(%Sandbox{node_name: node_name, id: id} = sandbox) do
    args = if sandbox.platform == :darwin, do: %{sandbox_id: id, node_uid: sandbox.node_uid}, else: %{sandbox_id: id}

    case Nodes.call(node_name, "delete", args, []) do
      {:ok, _data} ->
        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: could not delete an archived sandbox from its node",
          sandbox_id: id,
          node: node_name,
          reason: inspect(reason)
        )
    end
  end

  @doc """
  Queues the upload of a ready disk snapshot when the archive tier is on.
  Answers whether it queued one.
  """
  def queue_disk_snapshot(%DiskSnapshot{} = snapshot) do
    if disk_snapshot_archivable?(snapshot) do
      {:ok, _job} = %{disk_snapshot_id: snapshot.id} |> ArchiveDiskSnapshotWorker.new() |> Oban.insert()
      true
    else
      false
    end
  end

  # A macOS snapshot's upload is its overlay, sized by the bytes its host
  # measured; one saved before they were recorded is never uploaded.
  defp disk_snapshot_archivable?(%DiskSnapshot{platform: :darwin, disk_bytes: nil}), do: false

  defp disk_snapshot_archivable?(%DiskSnapshot{state: :ready, node_name: node_name, archived_at: nil})
       when is_binary(node_name) do
    Environment.sandbox_archive_after_hours() != nil
  end

  defp disk_snapshot_archivable?(%DiskSnapshot{}), do: false

  # Ready snapshots still only on their node whose last upload failed long
  # enough ago, or that were never tried (a save while the tier was off, or
  # a job lost with its replica).
  defp queue_disk_snapshot_archives do
    retry_before = DateTime.add(now(), -@retry_after_minutes, :minute)

    from(s in DiskSnapshot,
      where:
        s.state == :ready and (s.platform == :linux or not is_nil(s.disk_bytes)) and not is_nil(s.node_name) and
          is_nil(s.archived_at) and is_nil(s.archive_upload_id) and
          (is_nil(s.archive_attempted_at) or s.archive_attempted_at < ^retry_before),
      order_by: [desc: s.last_used_at],
      limit: @per_run
    )
    |> Repo.all()
    |> Enum.each(&queue_disk_snapshot/1)
  end

  @doc """
  Uploads a ready disk snapshot from its node (`archive_disks`), which
  keeps its copy. Answers `{:ok, %DiskSnapshot{}}` once the archive is
  readable, `{:ok, :skipped}` when the snapshot is not archivable right now
  (already archived or uploading, archiving off, node away)
  or changed while uploading, or `{:error, reason}` when the upload failed;
  the next automatic try waits until five minutes after the attempt began.
  Interrupted node calls and abandoned uploads do not retain this backoff.

  No lock is held during the upload. The row is claimed by recording the
  upload on it only while it has none, and the archive is recorded only
  while the row still names that upload: a snapshot deleted or superseded
  meanwhile has its upload aborted, or its object deleted.
  """
  def archive_disk_snapshot(%DiskSnapshot{id: id}) do
    case with_upload_lock(id, fn -> archive_disk_snapshot_locked(id) end) do
      :aborted -> {:ok, :skipped}
      result -> result
    end
  end

  defp archive_disk_snapshot_locked(id) do
    with %DiskSnapshot{node_name: node_name, archive_upload_id: nil} = snapshot when is_binary(node_name) <-
           Repo.get(DiskSnapshot, id),
         true <- disk_snapshot_archivable?(snapshot),
         %Account{} = account <- Repo.get(Account, snapshot.account_id),
         {:ok, node} <- connected_node(node_name) do
      key = object_prefix(account.id) <> "disk-snapshots/#{snapshot.id}/#{Ecto.UUID.generate()}.sbxa"

      case start_upload(account, node, snapshot, key) do
        {:ok, upload} ->
          upload = upload |> with_seal(account, node) |> Map.put(:snapshot, snapshot)
          if claim(upload), do: upload |> transfer_disks() |> finish_disks(upload), else: skip(upload)

        {:error, reason} ->
          mark_attempted(DiskSnapshot, snapshot.id)
          {:error, reason}

        :unsupported ->
          {:ok, :skipped}
      end
    else
      _ -> {:ok, :skipped}
    end
  end

  # The claim and its recovery job commit together, so an uploader that dies
  # with its replica (a deploy) is reclaimed within minutes, not by the
  # 45-minute abandoned-upload sweep.
  defp claim(%{snapshot: snapshot, key: key, store: store, upload_id: upload_id}) do
    {:ok, claimed} =
      Repo.transaction(fn ->
        {count, _} =
          Repo.update_all(
            from(s in DiskSnapshot,
              where: s.id == ^snapshot.id and is_nil(s.archive_upload_id) and is_nil(s.archived_at)
            ),
            set: [archive_key: key, archive_store: store, archive_upload_id: upload_id, archive_attempted_at: now()]
          )

        if count == 1 do
          %{disk_snapshot_id: snapshot.id, upload_id: upload_id}
          |> RecoverArchiveUploadWorker.new(schedule_in: @disk_snapshot_recovery_seconds)
          |> Oban.insert!()
        end

        count == 1
      end)

    claimed
  end

  defp skip(upload) do
    abort(upload)
    {:ok, :skipped}
  end

  # A node that restores them chunks the disks ahead of the disk stream, so
  # an Orb created from the archive on another node boots while they
  # arrive instead of after downloading them (a minute at the median).
  defp transfer_disks(%{snapshot: snapshot} = upload) do
    args = %{snapshot_id: snapshot.id, part_size: upload.part_size, part_urls: upload.urls}

    args =
      if match?({:ok, _pid, %{lazy_disk_snapshots: true}}, Nodes.lookup(snapshot.node_name)),
        do: Map.put(args, :lazy_disks, true),
        else: args

    Nodes.call(
      snapshot.node_name,
      "archive_disks",
      Nodes.command_args(snapshot.node_name, put_seal(args, upload)),
      timeout: @archive_timeout
    )
  end

  defp finish_disks({:ok, %{"parts" => [_ | _] = parts, "bytes" => bytes, "sha256" => sha256} = data}, upload)
       when is_integer(bytes) and is_binary(sha256) do
    %{snapshot: snapshot, actor: actor, key: key, upload_id: upload_id} = upload
    parts = for %{"part_number" => number, "etag" => etag} <- parts, do: {number, etag}
    uploading = from(s in DiskSnapshot, where: s.id == ^snapshot.id and s.archive_upload_id == ^upload_id)

    with true <- Repo.exists?(uploading),
         :ok <- complete(key, upload_id, parts, actor) do
      now = now()

      case Repo.update_all(uploading,
             set: [
               archive_upload_id: nil,
               archive_bytes: bytes,
               archive_sha256: sha256,
               archive_seal: archive_seal(data, upload),
               archive_tail: archive_tail(data),
               archived_at: now,
               updated_at: now
             ]
           ) do
        {1, _} ->
          Logger.info("sandboxes: disk snapshot archived",
            disk_snapshot_id: snapshot.id,
            node: snapshot.node_name,
            archive_bytes: bytes,
            stored_bytes: data["stored_bytes"],
            duration_ms: data["duration_ms"]
          )

          {:ok, Repo.get(DiskSnapshot, snapshot.id)}

        # Deleted while the upload completed: nothing would ever delete it.
        {0, _} ->
          Storage.delete_object(key, actor)
          {:ok, :skipped}
      end
    else
      false ->
        abort(upload)
        {:ok, :skipped}

      {:error, reason} ->
        discard(DiskSnapshot, upload)
        {:error, reason}
    end
  end

  defp finish_disks({:ok, _data}, upload) do
    discard(DiskSnapshot, upload)
    {:error, :invalid_archive_result}
  end

  defp finish_disks({:error, reason}, upload) when reason in @interrupted_reasons do
    discard(DiskSnapshot, upload, cancelled: true)
    {:error, reason}
  end

  # An older daemon answers `unknown op "archive_disks"`; like any other
  # failure, the snapshot stays on its node and is tried again later.
  defp finish_disks({:error, reason}, %{snapshot: snapshot} = upload) do
    Logger.warning("sandboxes: archiving a disk snapshot failed",
      disk_snapshot_id: snapshot.id,
      node: snapshot.node_name,
      reason: inspect(reason)
    )

    discard(DiskSnapshot, upload)
    {:error, reason}
  end

  # An archive has a tail when its node chunked the disks, or put a memory
  # snapshot's image (`compat`) ahead of them; an older node answers neither.
  defp archive_tail(%{"tail_offset" => offset, "tail_sha256" => sha256} = data)
       when is_integer(offset) and offset > 0 and is_binary(sha256) do
    tail = %{"tail_offset" => offset, "tail_sha256" => sha256}
    tail = if data["lazy_disks"] == true, do: Map.put(tail, "lazy_disks", true), else: tail

    cond do
      is_binary(data["compat"]) -> Map.put(tail, "compat", data["compat"])
      data["lazy_disks"] == true -> tail
      true -> nil
    end
  end

  defp archive_tail(_data), do: nil

  @doc """
  Deletes the archive of a disk snapshot, aborting an upload in flight.
  Answers `:ok` when there is none.
  """
  def delete_disk_snapshot_archive(%DiskSnapshot{archive_upload_id: upload_id, archive_key: key} = snapshot)
      when is_binary(upload_id) do
    with {:ok, actor} <- actor(snapshot), do: abort(%{actor: actor, key: key, upload_id: upload_id})
    delete_object(snapshot)
  end

  def delete_disk_snapshot_archive(%DiskSnapshot{} = snapshot), do: delete_object(snapshot)

  @doc """
  Deletes a completed disk snapshot archive once the URLs restores and
  copies already signed for it have expired. The job deletes the object
  only after the caller deletes the row.
  """
  def delete_disk_snapshot_archive_later(%DiskSnapshot{archive_key: nil}), do: :ok

  def delete_disk_snapshot_archive_later(%DiskSnapshot{} = snapshot) do
    case Repo.get(Account, snapshot.account_id) do
      %Account{} = account ->
        queue_copy_cleanup(snapshot, snapshot.archive_key, snapshot.archive_store, account)
        :ok

      nil ->
        delete_object(snapshot)
    end
  end

  @doc """
  What a node needs to restore the archive of an archived sandbox or of an
  archived disk snapshot: a presigned GET URL and the size and checksum it
  was uploaded with.
  """
  def restore_source(%Sandbox{state: :archived} = sandbox), do: download_source(sandbox)

  def restore_source(%DiskSnapshot{id: id, archived_at: %DateTime{}}) do
    # Snapshot callers don't hold a lifecycle lock. Never mint a new URL
    # for a retired copy from a struct loaded before an offload published.
    case Repo.get(DiskSnapshot, id) do
      %DiskSnapshot{archived_at: %DateTime{}} = snapshot -> download_source(snapshot)
      _ -> {:error, :archive_missing}
    end
  end

  def restore_source(_subject), do: {:error, :archive_missing}

  defp download_source(%{archive_key: key, archive_bytes: bytes, archive_sha256: sha256} = subject)
       when is_binary(key) and is_integer(bytes) and is_binary(sha256) do
    with {:ok, actor} <- actor(subject),
         {:ok, seal} <- restore_seal(subject) do
      url = Storage.generate_download_url(key, actor, expires_in: @url_ttl_seconds)

      source =
        case Map.get(subject, :archive_memory) || Map.get(subject, :archive_tail) do
          %{"tail_offset" => offset, "tail_sha256" => tail_sha256} = memory ->
            source = %{url: url, bytes: bytes, sha256: sha256, tail_offset: offset, tail_sha256: tail_sha256}
            if memory["lazy_disks"], do: Map.put(source, :lazy_disks, true), else: source

          _ ->
            %{url: url, bytes: bytes, sha256: sha256}
        end

      {:ok, if(seal, do: Map.put(source, :seal, seal), else: source)}
    end
  end

  defp download_source(_subject), do: {:error, :archive_missing}

  @doc """
  The snapshot compatibility a node needs to resume an archived sandbox
  from its memory image, or nil when the archive holds only its disks.
  """
  def memory_compat(%Sandbox{archive_memory: %{"compat" => compat}}), do: compat
  def memory_compat(%DiskSnapshot{archive_tail: %{"compat" => compat}}), do: compat
  def memory_compat(_subject), do: nil

  @doc """
  Whether an archive restores only warm: its node archived a pause that
  had not synced the guest's disks, so they miss what only its memory holds.
  """
  def warm_only?(%Sandbox{archive_memory: %{"warm_only" => true}}), do: true
  def warm_only?(_subject), do: false

  @doc """
  The node an archive with memory was written from, as a list for
  `Capacity.place/3`'s `avoid:`: the node was archived off because it was
  short of room, refused a resume, or CI took it, so a restore goes there
  only when no other node of its kind can take it.
  """
  def origin_nodes(%Sandbox{archive_memory: %{"node" => node}}) when is_binary(node), do: [node]
  def origin_nodes(_subject), do: []

  @doc """
  The nodes still loading a warm restore's memory from the archive: one
  placed there and booting, or one running whose node has not reported
  `memory_loaded`. Restores on one node share its bandwidth to the store,
  and in production (2026-11-19) 8 GiB guests restored alone came back in
  26 s at the median, two at once in 42 to 49 s, and three at once hit the
  60 s agent timeout, so a restore avoids these nodes like `origin_nodes/1`.
  Rows older than #{@restoring_window_seconds} s do not count, so a lost
  `memory_loaded` never keeps a node avoided.
  """
  def restoring_nodes do
    since = DateTime.add(now(), -@restoring_window_seconds)

    Repo.all(
      from(s in Sandbox,
        where: not is_nil(s.archived_at) and not is_nil(s.node_name) and s.updated_at >= ^since,
        where:
          s.state == :creating or (s.state == :running and not is_nil(fragment("?->>'loading_since'", s.archive_memory))),
        distinct: true,
        select: s.node_name
      )
    )
  end

  @doc """
  Whether an archive holds its disks chunked (lazy disks), which only nodes
  whose hello sets `lazy_disks` can restore, or for a disk snapshot's
  archive, which holds no memory, `lazy_disk_snapshots`.
  """
  def lazy_disks?(%Sandbox{archive_memory: %{"lazy_disks" => true}}), do: true
  def lazy_disks?(%DiskSnapshot{archive_tail: %{"lazy_disks" => true}}), do: true
  def lazy_disks?(_subject), do: false

  @doc """
  Whether a sandbox restored warm from a lazy-disk archive may still lack
  part of its disks on its node: they stream from the archive until the
  node reports `memory_loaded`, so until then the archive is the only
  complete copy. A daemon that restarts meanwhile cannot finish them.
  """
  def loading_disks?(%Sandbox{archived_at: %DateTime{}, archive_memory: %{"lazy_disks" => true} = memory}),
    do: memory["loaded"] != true

  def loading_disks?(%Sandbox{}), do: false

  @doc """
  Deletes the archive object of a sandbox or a disk snapshot. Answers `:ok`
  when there is none.
  """
  def delete_object(%{archive_key: nil}), do: :ok

  def delete_object(%{archive_key: key} = subject) do
    case actor(subject) do
      {:ok, actor} -> Storage.delete_object(key, actor)
      {:error, :not_found} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Deletes the archive of a sandbox that is back on a node. A failure is
  retried by the next `run/0`; the object never outlives the sandbox's
  deletion, which deletes it too.
  """
  def delete_restored(%Sandbox{state: state, archived_at: %DateTime{}} = sandbox)
      when state in [:running, :paused, :resuming] do
    if loading_memory?(sandbox) or cached?(sandbox), do: :ok, else: delete_restored_object(sandbox)
  end

  def delete_restored(%Sandbox{}), do: :ok

  defp delete_restored_object(sandbox) do
    case delete_object(sandbox) do
      :ok ->
        Repo.update_all(
          from(s in Sandbox,
            where: s.id == ^sandbox.id and s.archive_key == ^sandbox.archive_key and s.state != :archived
          ),
          set: [
            archive_key: nil,
            archive_store: nil,
            archive_bytes: nil,
            archive_sha256: nil,
            archive_memory: nil,
            archive_seal: nil,
            archived_at: nil,
            archive_attempted_at: nil,
            archive_cached_epoch: nil
          ]
        )

        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: could not delete a restored sandbox's archive",
          sandbox_id: sandbox.id,
          reason: inspect(reason)
        )

        {:error, reason}
    end
  end

  defp loading_memory?(%Sandbox{archive_memory: %{"loading_since" => since}}) do
    case DateTime.from_iso8601(since) do
      {:ok, since, _offset} -> DateTime.diff(now(), since) < @memory_loading_grace_seconds
      _ -> false
    end
  end

  defp loading_memory?(%Sandbox{}), do: false

  @doc """
  The attributes that mark a sandbox resumed from its archive's memory image
  as still reading it, which keeps the archive until `memory_loaded/1`.
  Write them in the same update that makes the row running: `run/0` deletes
  the archive of a running row that is not marked, and in production
  (2026-11-25) one ran between two separate updates and deleted a lazy-disk
  restore's only copy under it. A node may report the memory loaded before
  its create answer arrives; then nothing is marked and `delete_restored/1`
  deletes the archive.
  """
  def memory_loading_attrs(%Sandbox{archive_memory: %{"loaded" => true}}), do: %{}

  def memory_loading_attrs(%Sandbox{archive_memory: %{} = memory}),
    do: %{archive_memory: Map.put(memory, "loading_since", DateTime.to_iso8601(now()))}

  def memory_loading_attrs(%Sandbox{}), do: %{}

  @doc """
  A node reports that a warm restore holds all of its memory: the archive
  is no longer needed.
  """
  def memory_loaded(%Sandbox{archive_memory: %{} = memory} = sandbox) do
    {:ok, sandbox} =
      sandbox
      |> Sandbox.update_changeset(%{archive_memory: memory |> Map.delete("loading_since") |> Map.put("loaded", true)})
      |> Repo.update()

    delete_restored(sandbox)
  end

  def memory_loaded(%Sandbox{}), do: :ok

  # Also the archive a cached sandbox left behind when it resumed: the jail
  # moved past it.
  defp delete_restored_archives do
    from(s in Sandbox, where: s.state in [:running, :paused, :resuming] and not is_nil(s.archived_at))
    |> where(^dynamic([s], not (^cached_condition())))
    |> Repo.all()
    |> Enum.each(&delete_restored/1)
  end

  @doc """
  Reclaims an upload whose caller stopped, without waiting for the
  abandoned-upload timeout or Oban to notice a dead replica. A live
  uploader holds the upload lock and is left alone.
  """
  def recover_upload(sandbox_id, upload_id, opts \\ []) do
    result =
      with_upload_lock(sandbox_id, fn ->
        Sandboxes.with_sandbox_lock(
          sandbox_id,
          fn -> recover_orphaned_upload(sandbox_id, upload_id, opts[:cache] == true) end,
          wait: false
        )
      end)

    if result in [:aborted, {:error, :locked}], do: {:snooze, 60}, else: result
  end

  @doc """
  Reclaims a disk snapshot upload whose uploader died, such as with a
  replica replaced by a deploy: the node may have finished, but only the
  dead caller had the part tags and seal to complete it. Aborts the upload
  and queues the snapshot's archive again. A live uploader holds the
  upload lock, and recovery snoozes until it finishes.
  """
  def recover_disk_snapshot_upload(id, upload_id) do
    case with_upload_lock(id, fn -> recover_orphaned_disk_snapshot_upload(id, upload_id) end) do
      :aborted -> {:snooze, 60}
      result -> result
    end
  end

  defp recover_orphaned_disk_snapshot_upload(id, upload_id) do
    uploading =
      from s in DiskSnapshot,
        where: s.id == ^id and s.archive_upload_id == ^upload_id and is_nil(s.archived_at)

    with %DiskSnapshot{} = snapshot <- Repo.one(uploading),
         {:ok, actor} <- actor(snapshot) do
      Logger.warning("sandboxes: reclaiming an orphaned disk snapshot upload", disk_snapshot_id: id)
      discard(DiskSnapshot, %{actor: actor, key: snapshot.archive_key, upload_id: upload_id}, cancelled: true)
      if fresh = Repo.get(DiskSnapshot, id), do: queue_disk_snapshot(fresh)
      :ok
    else
      nil -> :ok
      error -> error
    end
  end

  # A cache upload is not requeued as an archive, which would delete the
  # jail: the next `run/0` queues the cache upload again.
  defp recover_orphaned_upload(sandbox_id, upload_id, cache) do
    uploading =
      from s in Sandbox,
        where: s.id == ^sandbox_id and s.archive_upload_id == ^upload_id and is_nil(s.archived_at)

    with %Sandbox{} = sandbox <- Repo.one(uploading),
         {:ok, actor} <- actor(sandbox) do
      abort(%{actor: actor, key: sandbox.archive_key, upload_id: upload_id})

      # Releasing the claim must not lose the manual request if
      # the pool fails again between clearing and enqueueing.
      {:ok, :ok} =
        Repo.transaction(fn ->
          clear_upload(Sandbox, upload_id, cancelled: true)
          fresh = Sandboxes.get_sandbox_by_id(sandbox_id)
          if not cache and archivable?(fresh), do: request(fresh)
          :ok
        end)

      :ok
    else
      nil -> :ok
      error -> error
    end
  end

  defp abandon_stuck_uploads do
    before = DateTime.add(now(), -@abandoned_after_minutes, :minute)

    for {schema, id_key} <- [{Sandbox, :sandbox_id}, {DiskSnapshot, :disk_snapshot_id}] do
      from(s in schema, where: not is_nil(s.archive_upload_id) and s.archive_attempted_at < ^before)
      |> Repo.all()
      |> Enum.each(fn row ->
        Logger.warning("sandboxes: aborting an abandoned archive upload", [{id_key, row.id}])

        case actor(row) do
          {:ok, actor} ->
            discard(schema, %{actor: actor, key: row.archive_key, upload_id: row.archive_upload_id}, cancelled: true)

          {:error, _reason} ->
            :ok
        end
      end)
    end

    :ok
  end

  @doc """
  Puts a restore whose caller died, or whose node lost the disks it was
  still loading (`loading_disks?/1`), back to `archived`, so the next spawn
  restores it again. Guarded by the state it was read in, and by its node
  when given, so a restore that finished or moved on meanwhile is left
  alone. Answers how many rows it reverted.

  It drops the interrupted restore's `loading_since`: a next restore that
  boots cold never sets it, and a stale one would keep `delete_restored/1`
  and `loading_disks?/1` treating that sandbox's complete disks as loading.
  """
  def revert_restore(id, from_state \\ :creating, node_name \\ nil) do
    query =
      from(s in Sandbox,
        where: s.id == ^id and s.state == ^from_state and not is_nil(s.archived_at),
        update: [
          set: [
            state: ^:archived,
            node_name: nil,
            error_message: "restore interrupted",
            residency_work_id: nil,
            archive_cached_epoch: nil,
            archive_memory: fragment("? - 'loading_since' - 'loaded'", s.archive_memory),
            updated_at: ^now()
          ],
          inc: [residency_epoch: 1]
        ]
      )

    query = if node_name, do: where(query, [s], s.node_name == ^node_name), else: query
    {count, _} = Repo.update_all(query, [])
    count
  end

  defp revert_stuck_restores do
    before = DateTime.add(now(), -@stuck_restore_minutes, :minute)
    macos_before = DateTime.add(now(), -@stuck_macos_restore_minutes, :minute)

    from(s in Sandbox,
      where:
        s.state == :creating and not is_nil(s.archived_at) and
          ((s.platform != :darwin and s.updated_at < ^before) or s.updated_at < ^macos_before),
      select: s.id
    )
    |> Repo.all()
    |> Enum.each(fn id ->
      Logger.warning("sandboxes: reverting a stuck restore", sandbox_id: id)
      revert_restore(id)
    end)
  end

  @doc """
  The site of the in-rack store holding the archive of a sandbox or a disk
  snapshot, whose nodes alone can restore it, or `nil` when it is in the
  account's storage.
  """
  def restore_site(%{archive_store: nil}), do: nil

  def restore_site(%{archive_store: store}) do
    case Map.fetch(stores(), store) do
      {:ok, {config, _target}} -> config["site"]
      :error -> nil
    end
  end

  @doc """
  Deletes every archive of an account, in its storage and in every in-rack
  store.
  """
  def purge_account(%Account{} = account) do
    prefix = object_prefix(account.id)
    Storage.delete_all_objects(prefix, account)
    for {_id, {_config, target}} <- stores(), do: Storage.delete_all_objects(prefix, target)
    :ok
  end

  # The in-rack store an archive of a sandbox on `node_name` goes to, or the
  # account's storage. The node's site is only read when a store could take
  # the archive.
  defp select_store(account, node_name, max_bytes) do
    open =
      for {id, {config, target}} <- Enum.sort(stores()),
          accepting?(config),
          do: {id, config, target}

    site = if open != [] and not Account.custom_s3_storage_configured?(account), do: Sites.shard_storage_site(node_name)

    Enum.find_value(open, {nil, account}, fn {id, config, target} ->
      if is_binary(site) and config["site"] == site and Storage.available?(target) do
        if room_in_store?(id, config, max_bytes) do
          {id, target}
        else
          queue_offload(id, max_bytes)
          nil
        end
      end
    end)
  end

  defp accepting?(config), do: config["enabled"] == true and config["private_network_ready"] == true

  # Query each replica, not a load-balanced sample: every node must be able
  # to retain the archive. Leave room for metadata and metric sampling lag.
  defp room_in_store?(id, config, max_bytes) do
    budget = Map.get(config, "archive_budget_bytes", @default_archive_budget_bytes)

    with true <- in_rack_archived_bytes(id) < budget,
         {:ok, free, 0} <- archive_capacity(id, config) do
      free >= max_bytes + @gib
    else
      _ -> false
    end
  end

  # RustFS reports drive space only through its signed admin API, which the
  # store's own service user may call for this (admin:StorageInfo). The
  # tightest drive bounds what one more archive can use.
  defp archive_capacity(id, %{"archive_capacity" => "rustfs"} = config) do
    with {:ok, %{config: aws}} <- ShardStorage.in_cluster_target(id, config),
         url = "#{aws.scheme}#{aws.host}:#{aws.port}/rustfs/admin/v3/storageinfo",
         {:ok, headers} <- ExAws.Auth.headers(:get, url, :s3, aws, [{"x-amz-content-sha256", @empty_sha256}], ""),
         {:ok, %Req.Response{status: 200, body: %{"info" => %{"disks" => [_ | _] = disks}}}} <-
           Req.get(url,
             headers: headers,
             retry: false,
             redirect: false,
             receive_timeout: 1_000,
             pool_timeout: 1_000,
             connect_options: [timeout: 1_000]
           ),
         true <- Enum.all?(disks, &valid_drive?/1) do
      free = Enum.min_by(disks, & &1["availspace"])["availspace"]
      low = Enum.any?(disks, &(&1["availspace"] * 100 < &1["totalspace"] * @rustfs_low_percent))

      deficit =
        Enum.reduce(disks, 0, fn disk, needed ->
          target = div(disk["totalspace"] * @rustfs_recovery_percent + 99, 100)
          max(needed, target - disk["availspace"])
        end)

      # Passes can run on different replicas while copies await deletion.
      # Only actual free space clears recovery, never projected reclamation.
      key = "sandbox-archive-recovery:#{id}"
      recovering = KeyValueStore.get(key, persist_across_deployments: true) == true

      cond do
        deficit == 0 ->
          if recovering, do: KeyValueStore.invalidate(key, persist_across_deployments: true)
          {:ok, free, 0}

        low or recovering ->
          KeyValueStore.put(key, true, persist_across_deployments: true, ttl: to_timeout(day: 1))
          {:ok, free, deficit}

        true ->
          {:ok, free, 0}
      end
    else
      _ -> :unknown
    end
  end

  defp archive_capacity(_id, %{"archive_capacity_urls" => [_ | _] = urls}) do
    Enum.reduce_while(urls, nil, fn url, minimum ->
      with {:ok, %Req.Response{status: 200, body: body}} when is_binary(body) <-
             Req.get(url,
               retry: false,
               redirect: false,
               receive_timeout: 1_000,
               pool_timeout: 1_000,
               connect_options: [timeout: 1_000]
             ),
           {:ok, free} <- metric_free_bytes(body) do
        {:cont, {:ok, if(minimum, do: min(elem(minimum, 1), free), else: free), 0}}
      else
        _ -> {:halt, :unknown}
      end
    end)
  end

  defp archive_capacity(_id, _config), do: :unknown

  defp valid_drive?(%{"availspace" => free, "totalspace" => total}) do
    is_integer(total) and total > 0 and is_integer(free) and free >= 0 and free <= total
  end

  defp valid_drive?(_), do: false

  defp metric_free_bytes(metrics) do
    readings =
      Regex.scan(~r/^garage_local_disk_avail\{volume="(data|metadata)"\} (\S+)\s*$/m, metrics, capture: :all_but_first)

    with [["data", data], ["metadata", metadata]] <- Enum.sort(readings),
         {data, ""} <- Float.parse(data),
         {metadata, ""} <- Float.parse(metadata) do
      {:ok, min(data, metadata)}
    else
      _ -> :unknown
    end
  end

  defp queue_offload(store, max_bytes) do
    %{store: store, max_bytes: max_bytes} |> OffloadArchivesWorker.new() |> Oban.insert!()
  end

  @doc """
  Offloads the oldest completed Orb and snapshot archives in a pressured store
  to their accounts' storage. Runs outside upload/placement locks. Each copy is
  streamed and verified against the recorded size and SHA-256 before switching
  the row. Old signed URLs remain usable during the deferred source cleanup.

  No copy starts once a copy has finished past `deadline` (monotonic
  milliseconds, twelve minutes from the call by default); the pass then
  snoozes so the job continues in a fresh attempt.
  """
  def offload_oldest(store, max_bytes, deadline \\ System.monotonic_time(:millisecond) + @offload_window_ms) do
    result =
      :global.trans(
        {{__MODULE__, :offload, store}, self()},
        fn ->
          case Map.fetch(stores(), store) do
            {:ok, {config, _target}} ->
              if accepting?(config), do: offload_needed(store, config, max_bytes, deadline), else: :ok

            :error ->
              :ok
          end
        end,
        [node() | Node.list()],
        0
      )

    if result == :aborted, do: {:snooze, 60}, else: result
  end

  @doc """
  Moves one archived sandbox's in-rack archive to its account's storage the
  way `offload_oldest/3` does, for an operator moving archives one at a time.
  It also takes archives under a retired store's ID (a RustFS alias), which
  `offload_oldest/3` never selects because that ID takes no placements. The
  copy is verified against the recorded size and SHA-256 before the row
  switches, and the rack copy is deleted only after the grace period.
  """
  def offload_archive(sandbox_id) do
    case Repo.get(Sandbox, sandbox_id) do
      %Sandbox{state: :archived, archive_store: store, archive_upload_id: nil, archive_key: key} = sandbox
      when is_binary(store) and is_binary(key) ->
        offload(sandbox)

      %Sandbox{} ->
        {:error, :not_offloadable}

      nil ->
        {:error, :not_found}
    end
  end

  defp offload_needed(store, config, max_bytes, deadline) do
    with :ok <- offload_cold(store, deadline), do: offload_pressured(store, config, max_bytes, deadline)
  end

  # A sandbox's archive stays in the rack while it is recent, since a wake
  # and the next sleep write a new archive there. Once one has slept
  # untouched for `@cold_after_days`, it moves to account storage, whatever
  # the store's pressure: the rack only speeds up recently archived
  # sandboxes, and account storage keeps redundant copies.
  defp offload_cold(store, deadline) do
    candidates = cold_archives(store)

    candidates
    |> Enum.reduce_while(:ok, fn subject, :ok ->
      case offload(subject) do
        {:error, _reason} = error -> {:halt, error}
        _offloaded_or_skipped -> if past?(deadline), do: {:halt, :deadline}, else: {:cont, :ok}
      end
    end)
    |> case do
      :deadline -> {:snooze, 1}
      :ok when length(candidates) == @per_run -> {:snooze, 60}
      result -> result
    end
  end

  defp past?(deadline), do: System.monotonic_time(:millisecond) >= deadline

  defp cold_archives(store) do
    cold_before = DateTime.add(DateTime.utc_now(), -@cold_after_days, :day)

    Repo.all(
      from s in Sandbox,
        where: s.state == :archived and s.archive_store in ^store_ids(store),
        where: s.archived_at < ^cold_before and is_nil(s.archive_upload_id),
        where: not is_nil(s.archive_key) and s.archive_bytes > 0 and not is_nil(s.archive_sha256),
        order_by: [asc: s.archived_at, asc: s.id],
        limit: @per_run
    )
  end

  defp offload_pressured(store, config, max_bytes, deadline) do
    budget = Map.get(config, "archive_budget_bytes", @default_archive_budget_bytes)
    budget_deficit = max(0, routed_bytes(store) - budget + 1)

    space_deficit =
      case archive_capacity(store, config) do
        {:ok, free, recovery_deficit} -> max(recovery_deficit, ceil(max_bytes + @gib - free)) - retiring_bytes(store)
        :unknown -> 0
      end

    needed = max(budget_deficit, space_deficit)

    if needed > 0, do: offload_batch(store, needed, deadline), else: :ok
  end

  defp offload_batch(store, needed, deadline) do
    candidates = offload_candidates(store)

    candidates
    |> Enum.reduce_while(needed, fn subject, remaining ->
      case offload(subject) do
        :ok -> next_offload(remaining - subject.archive_bytes, deadline)
        # A skip can follow a whole copy whose publication lost a race.
        {:ok, :skipped} -> next_offload(remaining, deadline)
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      :deadline -> {:snooze, 1}
      remaining when is_integer(remaining) and length(candidates) == @per_run -> {:snooze, 60}
      remaining when is_integer(remaining) -> :ok
      result -> result
    end
  end

  defp next_offload(remaining, _deadline) when remaining <= 0, do: {:halt, :ok}

  defp next_offload(remaining, deadline) do
    if past?(deadline), do: {:halt, :deadline}, else: {:cont, remaining}
  end

  defp offload_candidates(store) do
    ids = store_ids(store)

    for_result =
      for {schema, offloadable} <- [
            {Sandbox, dynamic([s], s.state == :archived or ^cached_condition())},
            {DiskSnapshot, dynamic([s], s.state == :ready)}
          ],
          subject <-
            Repo.all(
              from s in schema,
                where: ^offloadable,
                where: s.archive_store in ^ids and not is_nil(s.archived_at) and is_nil(s.archive_upload_id),
                where: not is_nil(s.archive_key) and s.archive_bytes > 0 and not is_nil(s.archive_sha256),
                order_by: [asc: s.archived_at, asc: s.id],
                limit: @per_run
            ),
          reduce: [] do
        subjects -> [subject | subjects]
      end

    for_result
    |> Enum.sort_by(&{DateTime.to_unix(&1.archived_at, :microsecond), &1.id})
    |> Enum.take(@per_run)
  end

  defp offload(subject) do
    with {:ok, source} <- actor(subject),
         %Account{} = account <- Repo.get(Account, subject.account_id) do
      # A new key for every attempt lets an interrupted copy's cleanup run
      # without ever deleting a later attempt's successful copy.
      key = Path.join(Path.dirname(subject.archive_key), "#{Ecto.UUID.generate()}.sbxa")
      queue_copy_cleanup(subject, key, nil, account)

      # Storage's S3 downloader emits 1 MiB chunks, too small for multipart
      # upload's 5 MiB minimum. Assemble bounded 32 MiB parts, plus the tail.
      result =
        subject.archive_key
        |> Storage.stream_object(source)
        |> Stream.chunk_every(div(@min_part_size, @mib))
        |> Stream.map(&IO.iodata_to_binary/1)
        |> Storage.upload(key, account)

      case result do
        {:error, _reason} = error ->
          error

        _ ->
          with :ok <- verify_copy(subject, key, account) do
            publish_offload(subject, key, account)
          end
      end
    else
      nil -> {:ok, :skipped}
      {:error, _reason} = error -> error
    end
  end

  defp verify_copy(subject, key, account) do
    if readable?(key, account, @readable_attempts) do
      {bytes, hash} =
        key
        |> Storage.stream_object(account)
        |> Enum.reduce({0, :crypto.hash_init(:sha256)}, fn chunk, {bytes, hash} ->
          {bytes + byte_size(chunk), :crypto.hash_update(hash, chunk)}
        end)

      sha256 = hash |> :crypto.hash_final() |> Base.encode16(case: :lower)

      if bytes == subject.archive_bytes and sha256 == subject.archive_sha256,
        do: :ok,
        else: {:error, :archive_copy_mismatch}
    else
      {:error, :archive_not_readable}
    end
  end

  defp publish_offload(subject, key, account) do
    # Share the lifecycle lock only for publication, never for the transfer.
    # DiskSnapshots.delete/1 uses the same lock and reloads the current route.
    subject.id
    |> Sandboxes.with_sandbox_lock(
      fn ->
        fn ->
          {count, _} =
            Repo.update_all(
              from(s in subject.__struct__,
                where:
                  s.id == ^subject.id and s.archive_key == ^subject.archive_key and
                    s.archive_store == ^subject.archive_store and s.state == ^subject.state
              ),
              set: [archive_key: key, archive_store: nil, updated_at: now()]
            )

          if count == 1 do
            queue_copy_cleanup(subject, subject.archive_key, subject.archive_store, account)
            :ok
          else
            {:ok, :skipped}
          end
        end
        |> Repo.transaction()
        |> case do
          {:ok, result} -> result
          {:error, reason} -> {:error, reason}
        end
      end,
      wait: false
    )
    |> case do
      {:error, :locked} -> {:ok, :skipped}
      result -> result
    end
  end

  defp queue_copy_cleanup(subject, key, store, account) do
    # A copy can finish after account deletion purges its prefix. Like
    # DeleteAccountArtifactsWorker, retain only an encrypted storage actor so
    # cleanup can outlive that row, including accounts with custom S3 storage.
    storage = Phoenix.Token.encrypt(Tuist.Web.endpoint(), @copy_storage_salt, Map.take(account, @storage_fields))

    %{
      "account_id" => subject.account_id,
      "kind" => if(is_struct(subject, Sandbox), do: "sandbox", else: "snapshot"),
      "id" => subject.id,
      "key" => key,
      "store" => store,
      "bytes" => subject.archive_bytes,
      "encrypted_storage" => storage
    }
    |> DeleteArchiveCopyWorker.new(schedule_in: @copy_grace_seconds)
    |> Oban.insert!()
  end

  @doc """
  Deletes an unreferenced migration copy, or a deleted disk snapshot's
  archive, after its grace period. Both failed destination copies and
  retired rack copies have durable cleanup jobs; the active archive is never
  deleted by these jobs.
  """
  def delete_archive_copy(%{"kind" => kind, "id" => id, "key" => key, "store" => store} = args) do
    schema = if kind == "sandbox", do: Sandbox, else: DiskSnapshot

    case Repo.get(schema, id) do
      %{archive_key: ^key, archive_store: ^store} ->
        :ok

      _ ->
        with {:ok, actor} <- copy_actor(args) do
          Storage.delete_object(key, actor)
        end
    end
  end

  defp copy_actor(%{"store" => nil, "account_id" => id, "encrypted_storage" => encrypted}) do
    case Phoenix.Token.decrypt(Tuist.Web.endpoint(), @copy_storage_salt, encrypted, max_age: :infinity) do
      {:ok, %{id: ^id} = storage} -> {:ok, struct(Account, storage)}
      _ -> {:error, :invalid_archive_copy_storage}
    end
  end

  defp copy_actor(args), do: actor(%{archive_store: args["store"]})

  defp actor(%{archive_store: nil, account_id: account_id}) do
    case Repo.get(Account, account_id) do
      %Account{} = account -> {:ok, account}
      nil -> {:error, :not_found}
    end
  end

  defp actor(%{archive_store: store}) do
    case Map.fetch(stores(), store) do
      {:ok, {_config, target}} -> {:ok, target}
      :error -> {:error, :archive_store_unavailable}
    end
  end

  # Shard storage targets that hold archives, in their `archive_bucket`.
  defp stores do
    for {id, %{"archive_bucket" => bucket} = config} <- Environment.shard_storage_targets(),
        is_binary(bucket) and bucket != "",
        {:ok, target} <- [ShardStorage.in_cluster_target(id, Map.put(config, "bucket", bucket))],
        into: %{},
        do: {id, {config, target}}
  end

  @doc """
  Whether an archive was sealed on its node, which only nodes whose hello
  sets `sealed_archives` can open.
  """
  def sealed?(%{archive_seal: %{"id" => _}}), do: true
  def sealed?(_subject), do: false

  # An upload is sealed when the account opted in, its node seals and the
  # server holds root keys. The ID binds the sealed bytes to this upload, not
  # to its object key, which an offload to account storage changes. Any
  # failure to derive the key uploads unsealed, as before.
  defp with_seal(upload, account, node) do
    with true <- Map.get(node, :sealed_archives) == true,
         true <- FeatureFlags.sandbox_sealed_archives_enabled?(account),
         true <- AccountKeys.available?(),
         {:ok, tenant_key} <- AccountKeys.ensure_active_key(account),
         id = "#{account.id}/#{upload.upload_id}",
         {:ok, key} <- AccountKeys.derive_key(account, tenant_key, @archive_key_salt, id) do
      Map.put(upload, :seal, %{key: key, id: id, key_version: tenant_key.version})
    else
      {:error, reason} ->
        Logger.warning("sandboxes: archiving unsealed, no archive key", account_id: account.id, reason: inspect(reason))
        upload

      _ ->
        upload
    end
  end

  defp put_seal(args, %{seal: %{key: key, id: id}}), do: Map.put(args, :seal, %{key: Base.encode64(key), id: id})
  defp put_seal(args, _upload), do: args

  # Recorded only when the node says it sealed: an older daemon ignores the
  # seal and uploads an unsealed archive, which restores as before.
  defp archive_seal(%{"sealed" => true}, %{seal: %{id: id, key_version: version}}),
    do: %{"id" => id, "key_version" => version}

  defp archive_seal(_data, _upload), do: nil

  defp restore_seal(%{archive_seal: %{"id" => id, "key_version" => version}, account_id: account_id}) do
    with %Account{} = account <- Repo.get(Account, account_id),
         %{} = tenant_key <- AccountKeys.key_version(account, version),
         {:ok, key} <- AccountKeys.derive_key(account, tenant_key, @archive_key_salt, id) do
      {:ok, %{key: Base.encode64(key), id: id}}
    else
      {:error, _} = error -> error
      _ -> {:error, :archive_key_missing}
    end
  end

  defp restore_seal(_subject), do: {:ok, nil}

  defp connected_node(node_name) do
    case Enum.find(Nodes.connected_nodes(), &(&1.name == node_name)) do
      nil -> {:error, :not_connected}
      node -> {:ok, node}
    end
  end

  @doc """
  Tells every connected macOS host which images to keep cached for the
  archives it may restore (`restore_images/0`), every ten minutes
  (`Tuist.Sandboxes.Workers.KeepRestoreImagesWorker`). A host collects every
  cached image nothing on it uses (tart-kubelet's `collectImages`), so
  without the list a restore of an archive made on an earlier runner image
  pulled that image again: 3 to 7.5 minutes of the slowest macOS restores
  in the week to 2026-12-06. A host that predates the command refuses it,
  which changes nothing there.
  """
  def keep_restore_images do
    images = restore_images()

    for %{name: name, platform: "darwin"} <- Nodes.connected_nodes() do
      case Nodes.call(name, "keep_images", Nodes.command_args(name, %{images: images}), timeout: 15_000) do
        {:ok, _data} ->
          :ok

        {:error, reason} ->
          Logger.info("sandboxes: a macOS host did not take the images to keep for archives",
            node: name,
            reason: inspect(reason)
          )
      end
    end

    :ok
  end

  @doc """
  The images the archives of macOS sandboxes archived within the last
  #{@restore_image_days} days, and of ready macOS disk snapshots, were made
  on: what their restores clone before applying the archived overlay. Older
  sandbox archives pull theirs, so a host's disk does not keep every release.
  """
  def restore_images do
    since = DateTime.add(DateTime.utc_now(), -@restore_image_days, :day)

    sandboxes =
      from(s in Sandbox,
        where:
          s.platform == :darwin and s.state == :archived and s.archived_at >= ^since and
            not is_nil(s.template_tag),
        distinct: true,
        select: s.template_tag
      )

    snapshots =
      from(s in DiskSnapshot,
        where: s.platform == :darwin and s.state == :ready and not is_nil(s.archived_at) and not is_nil(s.template_tag),
        distinct: true,
        select: s.template_tag
      )

    (Repo.all(sandboxes) ++ Repo.all(snapshots)) |> Enum.uniq() |> Enum.sort()
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
