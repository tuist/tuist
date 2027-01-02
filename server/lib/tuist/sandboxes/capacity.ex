defmodule Tuist.Sandboxes.Capacity do
  @moduledoc """
  Memory and disk admission for sandboxes.

  Every guest on a node runs inside the daemon's cgroup, whose limit the
  node reports as `capacity.memory_bytes`. A sandbox that is creating,
  resuming or running is charged its guest memory plus a fixed VMM
  overhead; the daemon keeps a reserve of its own; a node whose sum
  would overflow is not used. Paused sandboxes cost no memory. A node
  that reports no capacity (an older daemon) is not budgeted.

  Idle running sandboxes, those with no residency, are reclaimable: when
  nothing fits and no carve-out grows within an admission's wait, the
  longest idle ones on the best candidate node are paused until the
  newcomer fits. A sandbox with a resident worker is never paused for room.

  Disk is reserved at the ceiling rather than at use. Everything a
  sandbox writes to the node is a fixed-size file (its rootfs clone, its
  sparse workspace image of `workspace_gb`, its memory image) plus a
  little snapshot state and a capped log, so its ceiling is known when it
  is placed. A new sandbox only goes to a node whose disk budget can hold
  its ceiling on top of the ceilings of every sandbox placed there
  (creating, running or resuming) and of every errored one whose jail the
  node still reports, so sandboxes growing into their images later can
  never overrun the budget together. A paused guest cannot grow, so a
  paused sandbox reserves what the node measures its jail holding, plus
  the largest growth one paused sandbox could make back to its ceiling,
  and a resume takes its full ceiling back under the node's lock. A
  resume the budget cannot take fails like one without memory, and the
  disk-pressure sweep archives the least recently paused Orb to restore
  the reserve (`reserved_disk_bytes/1`). A pause also writes a full memory image
  beside the previous one, so the filesystem must have that much free
  plus headroom at placement and at resume.

  Reservations are serialized per node with a transaction-scoped
  advisory lock. The reservation is the row itself: `node_name` set on a
  creating sandbox, or the `resuming` state on a paused one, both of
  which the reserved sums count.

  A node whose daemon reports a memory ceiling above its floor has an
  elastic carve-out: the daemon's Pod starts at the floor, normally just
  the daemon's own memory so runners keep the node until a sandbox needs
  it, and when nothing fits the Pod's memory is grown in place, in whole
  GiB, up to the ceiling: briefly before idle sandboxes are paused, and
  for longer after. The kubelet applies a growth that fits the node at
  once and defers one that does not; a deferred growth is given back and
  the next node tried, and only the last one stays asked for, so the
  runners controller retires idle warm runners there. The scheduler
  counts the requested size either way, so runner Pods cannot take room
  a growth is waiting for. The size the server asked for is a
  `Tuist.Sandboxes.SandboxNode` row, and placements budget against the
  smaller of it and the limit the node reports, so a growth is used only
  once the daemon reports it and a shrink stops placements before the
  kubelet applies it. Grown carve-outs shrink back toward what their
  running sandboxes hold a while after their last growth
  (`shrink_carve_outs/0`), which hands the memory back to the runner
  pools, keeping one default shape for a resume while an agent sandbox
  runs on the node.

  CPU is not admitted: guests burst into the node's idle cores. The
  daemon's CPU request follows what its sandboxes are guaranteed
  (`sync_cpu/1`), so those cores stay out of exclusive-CPU runners.
  """

  import Ecto.Query

  alias Tuist.Draining
  alias Tuist.Environment
  alias Tuist.Images
  alias Tuist.KeyValueStore
  alias Tuist.Kubernetes.Client, as: KubernetesClient
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.Archives
  alias Tuist.Sandboxes.Concurrency
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.DiskSnapshotCopy
  alias Tuist.Sandboxes.Egress
  alias Tuist.Sandboxes.MacosCapacity
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxNode
  alias Tuist.Sandboxes.Tasks
  alias Tuist.Sandboxes.Workers.ReclaimCapacityWorker

  require Logger

  @mib 1024 * 1024
  @gib 1024 * @mib
  # The daemon, the jailers and the Firecracker processes share the cgroup
  # with the guests.
  @daemon_reserve_bytes 512 * @mib
  # Per guest, outside its memory: the VMM process, vsock and tap buffers.
  @vm_overhead_bytes 64 * @mib
  # Room the filesystem must keep beyond the next memory image.
  @disk_headroom_bytes 1024 * @mib
  # Share of the data filesystem kept free for the kubelet. The runner hosts
  # evict at imagefs.available<15% (infra/k8s/clusters/bare-metal.yaml), and
  # /data also holds the runner-cache image and the Kata devmapper pool, so a
  # placement that only fits beside the next memory image still drove hosts
  # into eviction (2026-11-30). The line sits at the disk guard's 20% instead
  # (runnersFleetLinux.cacheVolumes.diskGuardFreePercent): below it the
  # cache-volumes agent taints the host tuist.dev/disk-guard, which then takes
  # no new sandboxes and archives its paused ones. A placement that left the
  # host between 15% and 20% free would trip it (it held xnmp9 and jdkg4 on
  # 2026-12-04). It applies to the filesystem the daemon measures, which on an
  # encrypted node is its 320 GB sandbox volume, not /data.
  @kubelet_free_percent 20
  # Share of the host's /data a new sandbox must leave free, when the daemon
  # reports /data apart from its volume (HOST_DATA_DIR). The disk guard taints
  # a host only after /data crosses 80% used, and running sandboxes keep
  # growing after placement: on 12-13 Dec hosts reached 711-717 GB of 889 GB,
  # about 40 GB under the kubelet's eviction at 85%. Stopping placements at
  # 75% leaves running sandboxes room to grow before the guard.
  @host_free_percent 25
  # Per sandbox beyond its three images: the vmstate file, the capped
  # console log and metadata.
  @sandbox_disk_overhead_bytes 64 * @mib
  # How far a running Orb the node has measured may still grow against the
  # disk budget, instead of its whole ceiling. On 2026-12-11 Orbs held 8-22
  # GiB of their 38 GiB ceilings, and 13 nodes refused about 620 Orb creates
  # an hour on their budget with six Orbs each. Free space is still checked
  # against a new sandbox's whole ceiling above the disk guard's line
  # (`filesystem_room?/2`), so a host near its /data peak takes none.
  @running_orb_disk_growth_bytes 12 * @gib
  # What a remote execution VM may write beyond its memory image, instead of
  # its 30 GiB workspace and 12 GiB rootfs: both are sparse clones, a VM runs
  # one action for at most ten minutes and is never paused. In the week to
  # 2026-12-14 a worker's VMs held at most their memory images plus under
  # 1 GiB each. Reserving the whole 44 GiB let three hosts' free /data hold
  # 0 to 6 VMs while their CPUs sat 60-90% idle, and 76-87% of preparations
  # found no node. The disk guard still stops placements on a host that
  # nears its kubelet line.
  @execution_disk_writes_bytes 6 * @gib
  @charged_states [:creating, :resuming, :running]
  @placed_states [:creating, :resuming, :running, :paused]
  @advisory_lock_namespace 7_302
  # Elastic carve-outs move in whole GiB.
  @carve_out_step_bytes @gib
  # How long a carve-out keeps a growth before a shrink gives it back (a
  # paused agent sandbox's room has its own `@resume_hold_seconds`); CI
  # pressure shrinks at once. Each growth the kubelet defers makes the
  # runners-controller retire an idle warm runner, and a shrink lets a new
  # one take the room, so
  # giving memory back between an Orb's pause and its next turn, or as a
  # remote execution worker's warm floor moves between workers, retired a
  # warm runner per cycle (production, November 2026).
  @shrink_hold_seconds 300
  # Room a carve-out keeps, past what its running sandboxes hold, while
  # an agent sandbox runs on its node: one default (8 GiB) shape and its
  # VMM, so a resume fits without a growth. Shrinking to the running
  # sandboxes made nearly every resume grow the carve-out again and wait
  # for the daemon to report it: admission took 866 ms p50 and 3.1 s p99
  # against the node's own 144 ms resume (production, December 2026). CI
  # pressure still shrinks it at once.
  @resume_headroom_bytes 8 * @gib + @vm_overhead_bytes
  # How long a node keeps a paused agent sandbox's memory and CPU guarantee
  # for its resume (`recently_paused/1`). With the shrink hold's 5 minutes,
  # 11 of 12 slow resumes from 19:08 to 20:08 UTC on 2026-12-17 came 12 to
  # 73 minutes after their pause and grew the carve-out, 157 to 427 ms; 9
  # came within 30 minutes. That day 251 of 809 pauses resumed within 5
  # minutes and 160 more within 30. The hold is soft: a placement takes the
  # room before it would be refused (`spend_held_room/3`).
  @resume_hold_seconds 1_800
  @allocation_ttl_seconds 15
  @ci_reclaim_idle_seconds 10
  # A placement pauses only a sandbox idle past the grace after which it
  # pauses itself on a shared node (`Tuist.Sandboxes`'
  # `@shared_command_pause_grace_seconds`): one used more recently belongs to
  # a client between two calls, whose next call waits for the pause and a
  # resume (`place_by_reclaiming/3`).
  @room_reclaim_idle_seconds 20
  # How long a placement or resume waits for a growth to be reported, and
  # how long the poller's admission check does before it leaves a work item
  # queued: it must still acknowledge within the queue's five seconds.
  @grow_wait_ms 15_000
  @applied_poll_ms 50
  # How long a wait for the kubelet watches the Pod before polling it.
  @growth_watch_ms 2_000
  # How long an admission waits for the growth it started early
  # (`start_early_growth/3`) to finish its resize request; the API calls
  # in it are bounded at 5 s each.
  @early_growth_wait_ms 12_000
  @admit_phases_key {__MODULE__, :admit_phases}
  @slow_admission_ms 100
  @admission_grow_wait_ms 2_500
  # How many growths a placement asks for when a concurrent placement keeps
  # reserving the one that landed (`place_by_growing/4`).
  @growth_attempts 3
  # How long a resume waits out a growth the kubelet deferred while the
  # grant still offers the memory, before its sandbox is moved off.
  @resume_deferral_wait_ms 60_000
  # Below the new limit, so the kubelet's check that usage fits passes.
  @shrink_reclaim_margin_bytes 256 * @mib
  # How long a node's last confirmed CPU request saves a Kubernetes read.
  @cpu_request_cache_ttl to_timeout(minute: 5)
  # The CPU of one remote execution slot, the default VM's guarantee.
  @execution_slot_cpu_milli 2000

  # A sandbox is charged its request and the VMM's overhead, or, bursting
  # above it, what its VM held (Pss) at the last report, as it is billed.
  # Its node's daemon caps each burst (`memory.high`) at its share of the
  # carve-out's headroom, so a burst throttles instead of OOM-killing the
  # VMM, and `grow_for_bursts/1` grows the carve-out as reports show
  # bursts using it.
  #
  # A warm restore from an archive holds the memory image's stored bytes
  # until its balloon holds the guest again, however little it held before
  # its pause, so it is charged at least those while it restores
  # (`restore_bytes/1`). Charged at its request, an archive of 15.5 GiB for
  # an 8 GiB request OOM-killed two nodes' vmm containers (production,
  # 2026-12-01).
  def charge_bytes(%{memory_mb: memory_mb} = sandbox) when is_integer(memory_mb) do
    request = memory_mb * @mib + @vm_overhead_bytes

    used =
      case {Map.get(sandbox, :memory_limit_mb), Map.get(sandbox, :metered_memory_bytes)} do
        {limit, used} when is_integer(limit) and is_integer(used) -> used
        _not_bursting -> 0
      end

    Enum.max([request, used, restore_bytes(sandbox)])
  end

  # While it is placed and booting (`creating`), or running before its node
  # reported the memory loaded (`loading_since`).
  defp restore_bytes(%{archive_memory: %{"memory_bytes" => bytes} = memory} = sandbox) when is_integer(bytes) do
    if Map.get(sandbox, :state) == :creating or Map.has_key?(memory, "loading_since"),
      do: bytes + @vm_overhead_bytes,
      else: 0
  end

  defp restore_bytes(_sandbox), do: 0

  @doc "What a sandbox is billed for at least: its memory request and the VMM's overhead."
  def request_bytes(%{memory_mb: memory_mb}) when is_integer(memory_mb), do: memory_mb * @mib + @vm_overhead_bytes

  # The memory image a pause writes is the size of the whole guest.
  def pause_bytes(%{memory_mb: memory_mb} = sandbox) when is_integer(memory_mb),
    do: Sandbox.boot_memory_mb(sandbox) * @mib

  @doc "Stores a controller observation, ordered across replicas and bound to a daemon Pod."
  def update_allocation(
        %{
          "node" => name,
          "pod" => pod,
          "observed_at" => observed,
          "memory_bytes" => memory,
          "free_bytes" => free,
          "reclaim" => reclaim
        } = params
      )
      when is_integer(memory) and memory >= 0 and is_integer(free) and free >= 0 and is_boolean(reclaim) do
    # Controllers that predate the compute allocator's remote execution
    # pool send no warm target, controllers before CPU grants send no
    # `cpu_free_milli` (their nodes' daemons keep their CPU request), and
    # controllers before reclaimable CPU send no `cpu_reclaimable_milli`.
    warm = Map.get(params, "warm_bytes", 0)
    warm_cpu = Map.get(params, "warm_cpu_milli", 0)
    cpu_free = params["cpu_free_milli"]
    cpu_reclaimable = Map.get(params, "cpu_reclaimable_milli", 0)
    # Controllers before the per-node budget send no `sibling_memory_bytes`.
    sibling = params["sibling_memory_bytes"]
    # Controllers before protected-floor hosts send no `avoid`.
    avoid = Map.get(params, "avoid", false)
    # Controllers before the disk guard send no `disk_guard`.
    disk_guard = Map.get(params, "disk_guard", false)

    with true <- count?(warm),
         true <- count?(warm_cpu),
         true <- is_nil(sibling) or count?(sibling),
         true <- valid_name?(name),
         true <- valid_name?(pod),
         true <- is_nil(cpu_free) or count?(cpu_free),
         true <- count?(cpu_reclaimable),
         true <- is_boolean(avoid),
         true <- is_boolean(disk_guard),
         {:ok, timestamp} <- allocation_timestamp(observed) do
      store_allocation(name, pod, timestamp, %{
        allocation_memory_bytes: memory,
        allocation_free_bytes: free,
        allocation_cpu_free_milli: cpu_free,
        allocation_cpu_reclaimable_milli: cpu_reclaimable,
        allocation_reclaim: reclaim,
        allocation_warm_bytes: warm,
        allocation_warm_cpu_milli: warm_cpu,
        allocation_sibling_memory_bytes: sibling,
        allocation_avoid: avoid,
        allocation_disk_guard: disk_guard
      })
    else
      _ -> {:error, :invalid_allocation}
    end
  end

  def update_allocation(_params), do: {:error, :invalid_allocation}

  defp count?(value), do: is_integer(value) and value >= 0

  defp valid_name?(name) when is_binary(name),
    do: byte_size(name) in 1..253 and Regex.match?(~r/^[a-z0-9]([-a-z0-9.]*[a-z0-9])?$/, name)

  defp valid_name?(_name), do: false

  defp allocation_timestamp(observed) when is_binary(observed) do
    with {:ok, timestamp, 0} <- DateTime.from_iso8601(observed),
         true <- fresh_allocation?(timestamp) do
      {:ok, timestamp}
    else
      _ -> {:error, :invalid_allocation}
    end
  end

  defp allocation_timestamp(_observed), do: {:error, :invalid_allocation}

  defp fresh_allocation?(timestamp) do
    age = DateTime.diff(DateTime.utc_now(), timestamp, :millisecond)
    age >= -1000 and age < @allocation_ttl_seconds * 1000
  end

  defp store_allocation(name, pod, timestamp, grant) do
    fn ->
      lock(name)
      row = Repo.get(SandboxNode, name)
      ensure_newer_allocation!(row, timestamp)

      (row || %SandboxNode{name: name})
      |> SandboxNode.changeset(
        Map.merge(grant, %{
          pod_name: pod,
          memory_limit_bytes: allocation_memory_limit(row, pod),
          allocation_observed_at: timestamp
        })
      )
      |> Repo.insert_or_update!()

      # Enqueue in this transaction: a server restart after acknowledgement
      # cannot lose the reclaim. Repeated grants also retry failed pauses.
      enqueue_reclaim(name)
    end
    |> Repo.transaction()
    |> case do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp ensure_newer_allocation!(%SandboxNode{allocation_observed_at: %DateTime{} = previous}, timestamp) do
    if DateTime.compare(timestamp, previous) != :gt, do: Repo.rollback(:stale_allocation)
  end

  defp ensure_newer_allocation!(_row, _timestamp), do: :ok

  defp allocation_memory_limit(%SandboxNode{pod_name: pod, memory_limit_bytes: limit}, pod), do: limit
  defp allocation_memory_limit(_row, _pod), do: @gib

  # A pause keeps a growth's hold: the growth may be another placement's
  # that has not reserved its memory yet, and shrinking under it refuses
  # that placement. CI pressure still shrinks at once.
  def enqueue_reclaim(node_name) do
    %{node: node_name} |> ReclaimCapacityWorker.new() |> Oban.insert!()
  end

  @doc """
  Whether the runners-controller's latest allocation for the node asks for
  a reclaim: a CI host reservation (or an unhealthy node) is taking it. An
  expired grant alone, such as a stopped controller, is not.
  """
  def ci_reclaim?(name) when is_binary(name) do
    match?(%SandboxNode{allocation_reclaim: true}, Repo.get(SandboxNode, name))
  end

  @doc """
  Whether the runners controller's latest grant for the node says its host
  is held by the disk guard (`tuist.dev/disk-guard`): its /data is close to
  the kubelet's eviction threshold, so no remote execution VM is placed on
  it, not even within the worker's current carve-out. A VM's workspace
  fills that filesystem, and an eviction there takes the host's sandbox
  daemons with it. Unlike `avoided?/1` an expired grant keeps the hold: the
  controller publishes the lift with its next grant.
  """
  def disk_guarded?(name) when is_binary(name),
    do: match?(%SandboxNode{allocation_disk_guard: true}, Repo.get(SandboxNode, name))

  def shared_node?(name) when is_binary(name), do: Repo.get(SandboxNode, name) != nil
  def shared_node?(_name), do: false

  def reconcile_allocation(node_name) do
    timed(node_name, :reclaim, fn -> do_reconcile_allocation(node_name) end)
  end

  defp do_reconcile_allocation(node_name) do
    case Nodes.lookup(node_name) do
      {:ok, _pid, info} ->
        node = Map.put(info, :name, node_name)
        # A failure is retried by the next grant, a few seconds later.
        sync_cpu(node)

        if elastic?(node) do
          pressure = not allocation_allows?(node, 0)
          if pressure, do: Enum.each(settled_reclaimable(node_name), &reclaim_one(node, &1))
          # CI is taking the node, so a paused sandbox would wait for it to
          # resume; move them, the ones just paused included, to storage, and
          # drop the errored ones, which cannot move.
          if ci_reclaim?(node_name) do
            Archives.move_off_node(node_name)
            Archives.delete_errored_on_node(node_name)
          end

          reconcile_result(keep_warm(node, pressure) || shrink(node, pressure))
        else
          :ok
        end

      {:error, :not_connected} ->
        :ok
    end
  end

  # :superseded means another growth or shrink rewrote the size asked for
  # while this one reclaimed; that writer resizes the Pod itself.
  defp reconcile_result({:error, :superseded}), do: :ok
  defp reconcile_result({:error, reason}), do: {:error, reason}
  defp reconcile_result(_resized_or_unchanged), do: :ok

  # A remote execution worker's share of the compute allocator's floor
  # (`allocation_warm_bytes`): its carve-out grows to it ahead of any
  # action, without waiting for the kubelet; a deferred growth keeps new
  # runner Pods off the room and makes the runners-controller retire idle
  # warm runners for it. Nil when nothing is missing, so the caller shrinks.
  defp keep_warm(node, pressure) do
    with false <- pressure,
         true <- execution_daemon?(node),
         warm when warm > 0 <- node.name |> then(&Repo.get(SandboxNode, &1)) |> warm_bytes(node),
         true <- warm > max(asked_limit(node) || 0, reported_limit(node) || 0),
         {:ok, limit} <- ask_for_growth(node, warm - reserved_bytes(node.name) - @daemon_reserve_bytes) do
      Logger.info("sandboxes: grew an execution carve-out to its warm floor", node: node.name, memory_bytes: limit)
      {:ok, limit}
    else
      {:error, reason} -> {:error, reason}
      _nothing_missing -> nil
    end
  end

  # The warm target of a fresh grant for the node's current Pod, in whole
  # GiB and within the ceiling; 0 when the grant is stale, revoked or for
  # another Pod, so a stopped controller leaves only the chart's floor.
  defp warm_bytes(
         %SandboxNode{
           pod_name: pod,
           allocation_reclaim: false,
           allocation_observed_at: %DateTime{} = at,
           allocation_warm_bytes: warm
         },
         %{elastic: %{pod_name: pod, memory_ceiling_bytes: ceiling}}
       )
       when is_integer(warm) do
    if fresh_allocation?(at), do: warm |> round_up_to_step() |> min(ceiling), else: 0
  end

  defp warm_bytes(_row, _node), do: 0

  # The CPU request a remote execution worker is kept at for its warm slots
  # (`allocation_warm_cpu_milli`), under the same conditions as its memory.
  defp warm_cpu_milli(
         %SandboxNode{
           pod_name: pod,
           allocation_reclaim: false,
           allocation_observed_at: %DateTime{} = at,
           allocation_warm_cpu_milli: warm
         },
         %{elastic: %{pod_name: pod}}
       )
       when is_integer(warm) do
    if fresh_allocation?(at), do: warm, else: 0
  end

  defp warm_cpu_milli(_row, _node), do: 0

  # A grant authorizes new work, never a speculative memory reservation.
  # Non-elastic nodes remain usable for standalone development daemons.
  # An execution daemon may grow past the memory the grant offers: its
  # actions serve CI jobs that already hold runners, so they go ahead of
  # queued CI up to the carve-out's ceiling. A revoked, expired or missing
  # grant (a host reservation, an unhealthy node, a stopped controller)
  # still refuses.
  defp allocation_allows?(node, needed) do
    if elastic?(node) do
      outcome =
        case allocation_outcome(Repo.get(SandboxNode, node.name), node, needed) do
          :allocation_limit -> if execution_daemon?(node), do: :ahead_of_ci, else: :allocation_limit
          outcome -> outcome
        end

      :telemetry.execute([:tuist, :sandboxes, :capacity], %{duration: 0}, %{
        node: node.name,
        operation: :admission,
        outcome: outcome
      })

      outcome in [:allowed, :ahead_of_ci]
    else
      true
    end
  end

  defp allocation_outcome(
         %SandboxNode{
           pod_name: pod,
           allocation_reclaim: false,
           allocation_observed_at: %DateTime{} = at,
           allocation_memory_bytes: bytes
         } = row,
         node,
         needed
       )
       when is_integer(bytes) do
    cond do
      pod != node.elastic.pod_name -> :replaced_pod
      not fresh_allocation?(at) -> :expired
      bytes - sibling_growth(node.name, row) < needed -> :allocation_limit
      true -> :allowed
    end
  end

  defp allocation_outcome(%SandboxNode{allocation_reclaim: true}, _node, _needed), do: :ci_reclaim
  defp allocation_outcome(_row, _node, _needed), do: :missing_grant

  # The agent daemon and the remote execution worker on a host share its
  # memory, but each grant counts the other carve-out at its size when the
  # controller looked. What the other has been asked to grow by since then
  # comes off this grant, so both cannot grow into the same free bytes
  # before the next observation. Both run under the host's lock.
  defp sibling_growth(name, %SandboxNode{allocation_sibling_memory_bytes: counted}) when is_integer(counted) do
    case Repo.get(SandboxNode, sibling_name(name)) do
      %SandboxNode{memory_limit_bytes: asked} when is_integer(asked) -> max(asked - counted, 0)
      _ -> 0
    end
  end

  defp sibling_growth(_name, _row), do: 0

  defp sibling_name(name) do
    suffix = Nodes.execution_daemon_suffix()
    if String.ends_with?(name, suffix), do: String.replace_suffix(name, suffix, ""), else: name <> suffix
  end

  # A host's two daemons connect under their own names but share its memory,
  # so they take one lock.
  defp host_name(name), do: String.replace_suffix(name, Nodes.execution_daemon_suffix(), "")

  @doc """
  Checks a new turn, command or exec on an already-running VM. The VM's
  memory is already charged to its node, so the turn needs no fresh grant,
  as on macOS: an expired grant refused the first command of two sandboxes
  created a second earlier, and while the command retried, the idle pause
  took one of them (production, 2026-12-30). Only a node CI reclaims
  refuses it, so the VM moves off (`Sandboxes.prepare_residency/3`).
  """
  def admit_turn(%Sandbox{platform: :darwin} = sandbox, apply), do: MacosCapacity.admit_turn(sandbox, apply)

  def admit_turn(%Sandbox{node_name: name}, apply) when is_binary(name) do
    case Nodes.lookup(name) do
      {:ok, _pid, info} ->
        if elastic?(info) and ci_reclaim?(name), do: {:error, :no_capacity}, else: apply.()

      {:error, :not_connected} ->
        if shared_node?(name), do: {:error, :no_capacity}, else: apply.()
    end
  end

  def admit_turn(_sandbox, apply), do: apply.()

  def memory_budget_bytes(node) do
    case memory_limit_bytes(node) do
      nil -> :unbounded
      limit -> max(limit - @daemon_reserve_bytes, 0)
    end
  end

  @doc """
  The memory limit placements on the node budget against: what the node
  reports, capped on an elastic node by what the server last asked its Pod
  for. `nil` for a node that reports no limit.
  """
  def memory_limit_bytes(node) do
    with reported when is_integer(reported) <- reported_limit(node) do
      case asked_limit(node) do
        asked when is_integer(asked) -> min(reported, asked)
        nil -> reported
      end
    end
  end

  @doc """
  Whether the node's carve-out can be resized: its daemon names its Pod and
  reports a ceiling above its floor.
  """
  def elastic?(%{elastic: %{pod_name: pod_name, memory_floor_bytes: floor, memory_ceiling_bytes: ceiling}})
      when is_binary(pod_name) and pod_name != "" and is_integer(floor) and is_integer(ceiling) and ceiling > floor,
      do: true

  def elastic?(_node), do: false

  defp reported_limit(%{capacity: %{memory_bytes: total}}) when is_integer(total) and total > 0, do: total
  defp reported_limit(_node), do: nil

  # What the server last asked this node's current Pod for. A row naming
  # another Pod predates a restart, which starts the Pod at the floor again.
  # A row a grant created before the daemon connected starts at 1 GiB; the
  # Pod never holds less than its floor.
  defp asked_limit(%{name: name, elastic: %{pod_name: pod_name, memory_floor_bytes: floor}} = node)
       when is_binary(name) do
    if elastic?(node) do
      case Repo.get(SandboxNode, name) do
        %SandboxNode{pod_name: ^pod_name, memory_limit_bytes: limit} -> max(limit, floor)
        _other -> nil
      end
    end
  end

  defp asked_limit(_node), do: nil

  @doc """
  Bytes charged to the node by sandboxes that hold or are about to hold
  guest memory.
  """
  def reserved_bytes(node_name) when is_binary(node_name) do
    {count, memory_mb, burst_bytes} =
      Repo.one(
        from s in Sandbox,
          where:
            s.node_name == ^node_name and
              (s.state in ^@charged_states or (s.purpose == :remote_execution and s.state == :error)),
          select:
            {count(s.id), coalesce(sum(s.memory_mb), 0),
             type(
               fragment(
                 """
                 COALESCE(SUM(GREATEST(GREATEST(
                   CASE WHEN ? IS NOT NULL THEN ? END,
                   CASE WHEN ? = 'creating' OR ?->>'loading_since' IS NOT NULL
                     THEN (?->>'memory_bytes')::bigint + ? END
                 ) - ? * 1048576::bigint - ?, 0)), 0)::bigint
                 """,
                 s.memory_limit_mb,
                 s.metered_memory_bytes,
                 s.state,
                 s.archive_memory,
                 s.archive_memory,
                 ^@vm_overhead_bytes,
                 s.memory_mb,
                 ^@vm_overhead_bytes
               ),
               :integer
             )}
      )

    # `charge_bytes/1` of each: the requests, and what bursts and warm
    # archive restores hold past them.
    memory_mb * @mib + count * @vm_overhead_bytes + burst_bytes
  end

  def free_bytes(%{name: node_name} = node) do
    case memory_budget_bytes(node) do
      :unbounded -> :unbounded
      budget -> budget - reserved_bytes(node_name)
    end
  end

  @doc """
  Running sandboxes with no resident worker on the node, longest idle
  first: what a pause can free without cutting a turn short.
  """
  def reclaimable(node_name) when is_binary(node_name) do
    Repo.all(
      from s in Sandbox,
        where: s.node_name == ^node_name and s.purpose == :agent,
        where: s.state == :running and is_nil(s.residency_work_id),
        order_by: [asc_nulls_first: s.last_active_at, asc: s.inserted_at]
    )
  end

  # CI pressure spares a sandbox created, resumed or used this recently: its
  # client is between two calls, and pausing it made the next one wait for
  # the pause and a resume, 5 to 7 seconds (staging, December 2026). The
  # pressure outlasts the window, so a later reconcile pauses it if the
  # others did not free enough.
  defp settled_reclaimable(node_name, idle_seconds \\ @ci_reclaim_idle_seconds) do
    settled_before = DateTime.add(DateTime.utc_now(), -idle_seconds, :second)

    node_name
    |> reclaimable()
    |> Enum.filter(&(DateTime.compare(&1.last_active_at || &1.inserted_at, settled_before) != :gt))
  end

  def reclaimable_bytes(node_name) do
    node_name |> reclaimable() |> Enum.map(&charge_bytes/1) |> Enum.sum()
  end

  @doc """
  The disk a sandbox reserves on its node: its rootfs clone, workspace
  image and memory image, plus a little for snapshot state and logs. The
  rootfs size comes from the node's report of the template.

  A bursting guest boots at its limit, but its memory image is sparse:
  zero pages are punched out after a pause, and the balloon keeps the guest
  at its request unless its processes burst. So it is reserved at its
  request, or at what its VM held at the last report when that is more,
  never above the guest's size, as its memory is charged. Reserving the
  whole limit left a 100 GiB budget room for two 4 GiB sandboxes.
  """
  def disk_ceiling_bytes(%{purpose: :remote_execution} = sandbox, _node),
    do: memory_image_bytes(sandbox) + @execution_disk_writes_bytes + @sandbox_disk_overhead_bytes

  def disk_ceiling_bytes(%{workspace_gb: workspace_gb} = sandbox, node) do
    (workspace_gb || 0) * @gib + memory_image_bytes(sandbox) + rootfs_bytes(node, Map.get(sandbox, :template)) +
      @sandbox_disk_overhead_bytes
  end

  defp memory_image_bytes(%{memory_mb: memory_mb} = sandbox) when is_integer(memory_mb) do
    boot = Sandbox.boot_memory_mb(sandbox) * @mib

    case Map.get(sandbox, :metered_memory_bytes) do
      used when boot > memory_mb * @mib and is_integer(used) -> used |> max(memory_mb * @mib) |> min(boot)
      _not_bursting_or_unmeasured -> memory_mb * @mib
    end
  end

  defp memory_image_bytes(_sandbox), do: 0

  defp rootfs_bytes(node, template) do
    sizes =
      for %{name: name} = info <- Map.get(node, :templates, []),
          is_integer(Map.get(info, :rootfs_bytes)),
          do: {name, info.rootfs_bytes}

    installable = for %{name: ^template, rootfs_bytes: size} <- Map.get(node, :installable_templates, []), do: size

    installable =
      if Images.sandbox_template?(template), do: [Images.sandbox_rootfs_bytes() | installable], else: installable

    case for({^template, size} <- sizes, do: size) ++ installable do
      [] -> sizes |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0 end)
      matching -> Enum.max(matching)
    end
  end

  def disk_budget_bytes(%{disk: %{budget_bytes: budget}}) when is_integer(budget) and budget > 0, do: budget
  def disk_budget_bytes(_node), do: :unbounded

  @doc """
  Disk reserved on the node: the ceilings of the sandboxes placed there
  (creating, running or resuming) and of the errored ones whose jail it
  still reports, except that a running Orb the node has measured holds
  its use plus a fixed growth allowance, never above its ceiling, and
  for each paused one the bytes the node reports its
  jail holding, plus the largest growth one of them could make back to its
  ceiling, so the node can always resume one paused sandbox. A paused
  guest writes nothing, so its use only changes once it resumes, which
  reserves its ceiling again (`admit/1`). A paused sandbox the node has
  not measured, or reports in another state, counts at its ceiling. Rows
  rather than the report decide the state, because the report lags by up
  to its interval: a create in flight is not in it yet, and a sandbox
  deleted a moment ago still is.
  """
  def reserved_disk_bytes(node), do: reserved_disk_bytes(node, nil)

  # With `resuming`, that paused sandbox counts at its ceiling and the
  # growth kept for one resume is not: the resume is what it was kept for.
  defp reserved_disk_bytes(%{name: node_name} = node, resuming) do
    reported_ids =
      for %{id: id} <- Map.get(node, :sandboxes, []), {:ok, uuid} <- [Ecto.UUID.cast(id)], do: uuid

    paused_use = node |> paused_disk_use() |> Map.delete(resuming)
    error_use = errored_disk_use(node)
    running_use = running_disk_use(node)
    reserved_error = dynamic([s], s.purpose == :remote_execution or s.id in ^reported_ids)
    reserved = dynamic([s], s.state in ^@placed_states or (s.state == :error and ^reserved_error))
    # A cached jail is reclaimable, not reserved (`cached_disk_bytes/1`),
    # unless it is the one resuming.
    uncached = dynamic([s], not (^Archives.cached_condition()))
    uncached = if resuming, do: dynamic([s], ^uncached or s.id == ^resuming), else: uncached
    reserved = dynamic([s], ^reserved and ^uncached)

    {held, growths} =
      from(s in Sandbox,
        where: s.node_name == ^node_name,
        where: ^reserved,
        select: %{
          id: s.id,
          state: s.state,
          purpose: s.purpose,
          workspace_gb: s.workspace_gb,
          memory_mb: s.memory_mb,
          memory_limit_mb: s.memory_limit_mb,
          metered_memory_bytes: s.metered_memory_bytes,
          template: s.template,
          amp_orb_id: s.amp_orb_id
        }
      )
      |> Repo.all()
      |> Enum.map(&held_disk_bytes(&1, disk_ceiling_bytes(&1, node), paused_use, error_use, running_use))
      |> Enum.unzip()

    growth = if resuming, do: 0, else: Enum.max(growths, fn -> 0 end)
    Enum.sum(held) + growth + reserved_disk_snapshot_bytes(node)
  end

  # The bytes the node measured each paused sandbox's jail holding.
  defp paused_disk_use(node) do
    for %{id: id, state: "paused", disk_bytes: bytes} <- Map.get(node, :sandboxes, []), is_integer(bytes), into: %{} do
      {id, bytes}
    end
  end

  # The bytes the node measured each running sandbox's jail holding.
  defp running_disk_use(node) do
    for %{id: id, state: "running", disk_bytes: bytes} <- Map.get(node, :sandboxes, []), is_integer(bytes), into: %{} do
      {id, bytes}
    end
  end

  # The bytes the node measured each errored sandbox's jail holding.
  defp errored_disk_use(node) do
    for %{id: id, state: "error", disk_bytes: bytes} <- Map.get(node, :sandboxes, []), is_integer(bytes), into: %{} do
      {id, bytes}
    end
  end

  # What a sandbox holds against the budget and how far it can still grow.
  defp held_disk_bytes(%{state: :paused, id: id}, ceiling, paused_use, _error_use, _running_use)
       when is_map_key(paused_use, id) do
    used = min(paused_use[id], ceiling)
    {used, ceiling - used}
  end

  # An errored jail's VM is gone and nothing runs it again (placed errored
  # rows are kept only for repair), so it holds what the node measured and
  # cannot grow. On 2026-12-02, while every Linux node refused restores on
  # its disk budget, ten Orbs whose Firecracker died on 12-01 reserved up
  # to a 38 GiB ceiling each on six nodes.
  defp held_disk_bytes(%{state: :error, id: id}, ceiling, _paused_use, error_use, _running_use)
       when is_map_key(error_use, id), do: {min(error_use[id], ceiling), 0}

  # A running Orb grows while it runs, so it keeps its allowance instead of
  # sharing the one growth kept for paused sandboxes.
  defp held_disk_bytes(%{state: :running, id: id, amp_orb_id: orb_id}, ceiling, _paused_use, _error_use, running_use)
       when is_binary(orb_id) and is_map_key(running_use, id),
       do: {min(running_use[id] + @running_orb_disk_growth_bytes, ceiling), 0}

  defp held_disk_bytes(_sandbox, ceiling, _paused_use, _error_use, _running_use), do: {ceiling, 0}

  @doc """
  The disk the jails of the node's cached sandboxes (`Archives.cached?/1`)
  hold, each counted as `cached_jail_bytes/2` does. Placement counts it as
  free, since dropping such a jail loses nothing and takes seconds
  (`drop_cached_overflow/2`); the disk-pressure sweep counts it as used.
  """
  def cached_disk_bytes(node) do
    node |> cached_on(nil) |> Enum.map(&cached_jail_bytes(node, &1)) |> Enum.sum()
  end

  @doc """
  What dropping a cached sandbox's jail frees on its node: the bytes the
  node measured the jail holding, or its ceiling while unmeasured.
  """
  def cached_jail_bytes(node, %{id: id} = sandbox) do
    case paused_disk_use(node) do
      %{^id => used} -> used
      _unmeasured -> disk_ceiling_bytes(sandbox, node)
    end
  end

  # The filesystem bytes dropping the node's cached jails would free, but
  # `except`'s: only measured jails count, since an unmeasured one's
  # ceiling is not what it holds.
  defp cached_free_bytes(node, except) do
    used = paused_disk_use(node)
    node |> cached_on(except) |> Enum.map(&Map.get(used, &1.id, 0)) |> Enum.sum()
  end

  defp cached_on(%{name: node_name}, except) do
    query =
      from(s in Sandbox,
        where: s.node_name == ^node_name,
        where: ^Archives.cached_condition(),
        select: %{
          id: s.id,
          workspace_gb: s.workspace_gb,
          memory_mb: s.memory_mb,
          memory_limit_mb: s.memory_limit_mb,
          metered_memory_bytes: s.metered_memory_bytes,
          template: s.template
        }
      )

    query = if except, do: where(query, [s], s.id != ^except), else: query
    Repo.all(query)
  end

  defp cached_on(_node, _except), do: []

  # Placement and resumes count cached jails as free. Once one of them took
  # a node's room, drop as many of those jails as the node's disk budget and
  # free space need back, least recently paused first, before its sandbox
  # writes to them. `fs_needed` is what the admitted sandbox will write
  # beyond what the node's report already counts.
  defp drop_cached_overflow(node_name, fs_needed) do
    with {:ok, _pid, info} <- Nodes.lookup(node_name),
         node = Map.put(info, :name, node_name),
         [_ | _] = cached <- cached_on(node, nil) do
      cached_bytes = cached |> Enum.map(&cached_jail_bytes(node, &1)) |> Enum.sum()

      over_budget =
        case disk_budget_bytes(node) do
          :unbounded -> 0
          budget -> reserved_disk_bytes(node) + cached_bytes - budget
        end

      over_filesystem =
        case node do
          %{disk: %{available_bytes: available}} when is_integer(available) ->
            filesystem_shortfall(node, fs_needed.(node))

          _node ->
            0
        end

      excess = max(over_budget, over_filesystem)
      if excess > 0, do: Archives.drop_cached([node_name], excess)
    end

    :ok
  end

  @doc """
  The most disk a disk snapshot can take: full copies of its rootfs and
  workspace once the sandboxes they were cloned from or into diverge, and
  of its memory image when it keeps one.
  """
  def disk_snapshot_ceiling_bytes(%{workspace_gb: workspace_gb, template: template} = snapshot, node) do
    (workspace_gb || 0) * @gib + rootfs_bytes(node, template) + @sandbox_disk_overhead_bytes +
      saved_memory_bytes(snapshot)
  end

  # A sandbox's `memory_mb` is its request, not a saved image: archiving one
  # adds its memory separately (`Archives`).
  defp saved_memory_bytes(%Sandbox{}), do: 0
  defp saved_memory_bytes(snapshot), do: (Map.get(snapshot, :memory_mb) || 0) * @mib

  # What a disk snapshot reserves on its node: the source's disks as the
  # save measured them (a Linux snapshot's `disk_bytes`), or its ceiling
  # without them.
  defp disk_snapshot_bytes(snapshot, node) do
    ceiling = disk_snapshot_ceiling_bytes(snapshot, node)

    case snapshot do
      %{disk_bytes: bytes} when is_integer(bytes) -> min(bytes, ceiling)
      _snapshot -> ceiling
    end
  end

  # An archived snapshot whose node copy is gone has no `node_name` and
  # reserves nothing. Copies on other nodes, written from the archive
  # rather than cloned, reserve its ceiling there.
  defp reserved_disk_snapshot_bytes(%{name: node_name} = node) do
    copies =
      from(c in DiskSnapshotCopy,
        join: s in assoc(c, :disk_snapshot),
        where: c.node_name == ^node_name,
        select: %{
          workspace_gb: s.workspace_gb,
          template: s.template,
          disk_bytes: type(^nil, :integer),
          memory_mb: type(^nil, :integer)
        }
      )

    from(s in DiskSnapshot,
      where: s.node_name == ^node_name,
      select: %{workspace_gb: s.workspace_gb, template: s.template, disk_bytes: s.disk_bytes, memory_mb: s.memory_mb}
    )
    |> union_all(^copies)
    |> Repo.all()
    |> Enum.map(&disk_snapshot_bytes(&1, node))
    |> Enum.sum()
  end

  # Whether the node's disk budget can take a paused sandbox's ceiling
  # back for its resume, on top of what everything else there holds. One
  # the node has not measured already reserves its ceiling.
  # A cached one reserves nothing until it resumes, so it is always checked.
  defp resume_disk_room?(node, %Sandbox{id: id} = sandbox) do
    case disk_budget_bytes(node) do
      :unbounded ->
        true

      budget ->
        (not is_map_key(paused_disk_use(node), id) and not Archives.cached?(sandbox)) or
          reserved_disk_bytes(node, id) <= budget
    end
  end

  @doc """
  Whether the node's disk budget can take a new sandbox's ceiling.
  """
  def disk_room?(node, sandbox) do
    case disk_budget_bytes(node) do
      :unbounded -> true
      budget -> reserved_disk_bytes(node) + disk_ceiling_bytes(sandbox, node) <= budget
    end
  end

  @doc """
  Runs `apply` under the node's lock when its disk budget and free space
  can take a new disk snapshot, so a concurrent placement never counts on
  the same bytes. Answers `{:error, :no_capacity}` otherwise. A snapshot
  with `disk_bytes` reserves those (`DiskSnapshots` measures its source's
  disks before the save); one without reserves its ceiling.
  `budget_percent:` admits only within that share of the budget.
  `releases:` names a sandbox placed on the node and deleted right after
  the save, whose reservation the snapshot takes over: a snapshot clones
  its source's disks, and its ceiling is within the source's.
  """
  def reserve_disk_snapshot(%{name: node_name} = node, snapshot, apply, opts \\ []) when is_function(apply, 0) do
    bytes = disk_snapshot_bytes(snapshot, node)
    percent = Keyword.get(opts, :budget_percent, 100)
    released = released_disk_bytes(opts[:releases], node)

    Repo.transaction(fn ->
      lock(node_name)

      fits_budget =
        case disk_budget_bytes(node) do
          :unbounded -> true
          budget -> (reserved_disk_bytes(node) - released + bytes) * 100 <= budget * percent
        end

      fits_filesystem =
        case node do
          %{disk: %{available_bytes: available}} when is_integer(available) ->
            available >= bytes + @disk_headroom_bytes + kubelet_free_bytes(node)

          _node ->
            true
        end

      if fits_budget and fits_filesystem do
        case apply.() do
          {:ok, result} -> result
          {:error, reason} -> Repo.rollback(reason)
        end
      else
        Logger.info("sandboxes: a node has no disk for a disk snapshot",
          node: node_name,
          bytes: bytes,
          ceiling_bytes: disk_snapshot_ceiling_bytes(snapshot, node),
          fits_budget: fits_budget,
          fits_filesystem: fits_filesystem
        )

        Repo.rollback(:no_capacity)
      end
    end)
  end

  defp released_disk_bytes(nil, _node), do: 0

  defp released_disk_bytes(sandbox, node),
    do:
      sandbox
      |> held_disk_bytes(
        disk_ceiling_bytes(sandbox, node),
        paused_disk_use(node),
        errored_disk_use(node),
        running_disk_use(node)
      )
      |> elem(0)

  @doc """
  Whether the filesystem has room for the sandbox's next pause, which
  writes a full memory image beside the previous one.
  """
  def disk_space?(%{disk: %{available_bytes: available}} = node, sandbox) when is_integer(available) do
    except = if is_struct(sandbox, Sandbox), do: sandbox.id

    available + cached_free_bytes(node, except) >=
      pause_bytes(sandbox) + @disk_headroom_bytes + kubelet_free_bytes(node)
  end

  def disk_space?(_node, _sandbox), do: true

  @doc """
  Whether the filesystem has room for a new sandbox's whole ceiling above
  the kubelet's eviction line, after the ceilings of the sandboxes placed
  on the node since its last report. A runner host's agent daemon and
  remote execution worker each have their own budget but share one
  filesystem, and the runner cache and the Kata pool take most of it, so
  only its free space bounds what both may still write. On 2026-12-02
  their budgets promised 470 GiB against about 213 GiB of free space above
  the kubelet's line. Resumes are not checked: refusing one strands the
  sandbox, and its jail already holds most of what it writes. The measured
  jails of cached sandboxes count as free, as in `disk_space?/2`: the
  placement drops what it needs of them. When the daemon reports the host's
  /data apart from its sandbox volume, the ceiling must also fit above 25%
  of /data free.
  """
  def filesystem_room?(%{disk: %{available_bytes: available}} = node, sandbox) when is_integer(available) do
    filesystem_shortfall(node, unreported_disk_bytes(node) + disk_ceiling_bytes(sandbox, node)) <=
      cached_free_bytes(node, nil)
  end

  def filesystem_room?(_node, _sandbox), do: true

  # How far the node's free space falls short of `needed` plus the headroom
  # and the line each filesystem keeps: the daemon's data filesystem and, when
  # reported, the host's /data. Positive means it does not fit.
  defp filesystem_shortfall(%{disk: %{available_bytes: available} = disk} = node, needed) do
    volume = needed + @disk_headroom_bytes + kubelet_free_bytes(node) - available

    case disk do
      %{host_available_bytes: host_available, host_total_bytes: host_total}
      when is_integer(host_available) and is_integer(host_total) ->
        max(volume, needed + @disk_headroom_bytes + div(host_total * @host_free_percent, 100) - host_available)

      _disk ->
        volume
    end
  end

  # A new sandbox's ceiling against its daemon's budget and the host's free space.
  defp new_disk_room?(node, sandbox), do: disk_room?(node, sandbox) and filesystem_room?(node, sandbox)

  # Sandboxes placed on the node that its report does not list yet: a
  # placement's `available_bytes` does not count them, and a burst of them
  # (a cold build's dozens of VMs) lands within one report interval.
  defp unreported_disk_bytes(%{name: node_name} = node) do
    reported_ids =
      for %{id: id} <- Map.get(node, :sandboxes, []), {:ok, uuid} <- [Ecto.UUID.cast(id)], do: uuid

    from(s in Sandbox,
      where: s.node_name == ^node_name and s.state in ^@charged_states and s.id not in ^reported_ids,
      select: %{
        purpose: s.purpose,
        workspace_gb: s.workspace_gb,
        memory_mb: s.memory_mb,
        memory_limit_mb: s.memory_limit_mb,
        metered_memory_bytes: s.metered_memory_bytes,
        template: s.template
      }
    )
    |> Repo.all()
    |> Enum.map(&disk_ceiling_bytes(&1, node))
    |> Enum.sum()
  end

  # A daemon that reports no filesystem size (an older one) keeps only the
  # headroom above.
  defp kubelet_free_bytes(%{disk: %{total_bytes: total}}) when is_integer(total),
    do: div(total * @kubelet_free_percent, 100)

  defp kubelet_free_bytes(_node), do: 0

  def ready_nodes(template) when is_binary(template) do
    Enum.filter(
      Nodes.connected_nodes(),
      &(Map.get(&1, :platform, "linux") != "darwin" and Map.get(&1, :execution_slots, 0) == 0 and
          template_ready?(&1, template))
    )
  end

  @doc """
  Reserves a VM on an execution daemon with the image ready: a dedicated
  host's fixed reservation, or a shared runner host's elastic carve-out.
  Every execution daemon serves every account; account limits are charged
  by `Tuist.RemoteExecution.VMs`.

  Memory a daemon's Pod already holds is committed to remote execution, so
  placing into it needs no runners-controller grant. Actions run on behalf
  of CI jobs that hold their runners while they wait, so a CI burst that
  revokes grants must not starve them: a shared host's floor always takes
  VMs, unless the disk guard holds the host (`disk_guarded?/1`). When
  nothing fits, a shared host's carve-out grows toward its ceiling ahead
  of queued CI (see `allocation_allows?/2`): a growth the kubelet defers
  stays asked for on every node it tried, not only the last, which keeps
  new runner Pods off the room that running jobs free and has the runners
  controller retire idle runners on all of them at once.
  `on_grow` runs before it waits for a growth, so
  callers can tell that wait for room from the VM's preparation.
  """
  def place_execution(%Sandbox{} = sandbox, image_tag, on_grow \\ fn -> :ok end) do
    workers = Enum.filter(Nodes.connected_nodes(), &execution_node?(&1, image_tag, sandbox))
    candidates = Enum.reject(workers, &disk_guarded?(&1.name))

    charge = charge_bytes(sandbox)

    reserve = fn node, lock ->
      reserve(node, charge, fn -> set_node(sandbox, node.name) end, fn -> execution_fits?(node, sandbox) end, false, lock)
    end

    case place_spread(rank(candidates), reserve) do
      %{name: node_name} ->
        {:ok, node_name}

      nil ->
        on_grow.()

        with {:ok, grown} <-
               candidates
               |> Enum.filter(&execution_fits?(&1, sandbox))
               |> Enum.sort_by(&avoided?(&1.name))
               |> grow_somewhere(charge, wait_ms(:grow_wait_ms), :reported, keep_deferred: true),
             :ok <- reserve.(grown, :wait) do
          {:ok, grown.name}
        else
          _no_room ->
            record_execution_refusals(workers, sandbox)
            {:error, :no_capacity}
        end
    end
  end

  # One `[:tuist, :remote_execution, :placement_refusal]` per worker a VM
  # found no room on, naming the first check it failed, so a `no_node`
  # preparation says what binds. `memory` covers a carve-out that could not
  # grow (grant, ceiling, deferral) and a lock a concurrent placement held.
  defp record_execution_refusals([], _sandbox), do: execution_refused(nil, :no_worker)

  defp record_execution_refusals(workers, sandbox),
    do: Enum.each(workers, &execution_refused(&1.name, execution_refusal(&1, sandbox)))

  defp execution_refusal(node, sandbox) do
    cond do
      disk_guarded?(node.name) -> :disk_guard
      Sandbox.guaranteed_cpu_milli(sandbox) > execution_cpu_room_milli(node) -> :cpu
      not disk_room?(node, sandbox) -> :disk_budget
      not disk_space?(node, sandbox) -> :disk_space
      not filesystem_room?(node, sandbox) -> :filesystem
      true -> :memory
    end
  end

  defp execution_refused(node_name, reason) do
    :telemetry.execute([:tuist, :remote_execution, :placement_refusal], %{count: 1}, %{
      reason: Atom.to_string(reason),
      node: node_name
    })
  end

  @doc """
  The execution image of the deployment: the `bazel` template tag the most
  connected execution daemons vote for, the greater tag on a tie, or nil
  when none votes. A daemon votes for the tag it was configured with once
  that tag is ready. It keeps older tags ready so it can take work during a
  rollout, so before its tag is ready, or when it does not report one, it
  votes for every tag it has ready. Workers roll out on delete, so while an
  operator replaces them the majority wins.
  """
  def execution_image_tag do
    Nodes.connected_nodes()
    |> Enum.filter(&(execution_daemon?(&1) and Map.get(&1, :execution_deadlines, false)))
    |> Enum.flat_map(&execution_image_votes/1)
    |> Enum.frequencies()
    |> Enum.max_by(fn {tag, count} -> {count, tag} end, fn -> {nil, 0} end)
    |> elem(0)
  end

  @doc """
  The rootfs identity (template metadata's `rootfs_source`) an execution
  daemon reports for the `bazel` template at `tag`, or nil. It changes only
  when the build environment does, so `tuist bazel setup` can pin actions to
  it instead of the tag (`Tuist.RemoteExecution.available_settings/2`).
  """
  def execution_rootfs_source(tag) when is_binary(tag) do
    Enum.find_value(Nodes.connected_nodes(), fn node ->
      if execution_daemon?(node) do
        Enum.find_value(Map.get(node, :templates, []), fn
          %{name: "bazel", tag: ^tag, rootfs_source: "sha-" <> _ = source} -> source
          _ -> nil
        end)
      end
    end)
  end

  def execution_rootfs_source(_tag), do: nil

  defp execution_image_votes(node) do
    ready =
      for %{name: "bazel", ready: true, tag: tag} <- Map.get(node, :templates, []), is_binary(tag), uniq: true, do: tag

    configured = Map.get(node, :default_template_tag)

    if Map.get(node, :default_template) == "bazel" and configured in ready, do: [configured], else: ready
  end

  defp execution_fits?(node, sandbox) do
    Sandbox.guaranteed_cpu_milli(sandbox) <= execution_cpu_room_milli(node) and
      disk_space?(node, sandbox) and
      new_disk_room?(node, sandbox)
  end

  defp execution_cpu_room_milli(node),
    do: min(node.capacity.cpus, node.execution_slots * 2) * 1000 - placed_cpu_milli(node.name)

  # Memory of the remote execution VMs reserved but not placed yet, oldest
  # first, as many as `room` and the node's CPU guarantees take, less what
  # growths other execution daemons were asked for and have not applied:
  # placements keep deferred growths (`grow_somewhere/5`), and without this
  # every node would ask for the whole build's waiting VMs.
  defp waiting_execution_bytes(node, room) do
    if execution_daemon?(node) do
      pending = pending_execution_growth(node.name)

      node
      |> waiting_execution_bytes_within(room + pending)
      |> Kernel.-(pending)
      |> max(0)
      |> min(room)
    else
      0
    end
  end

  # Growth asked of the other connected execution daemons beyond both what
  # they report and what their placed VMs hold.
  defp pending_execution_growth(node_name) do
    others =
      Enum.filter(Nodes.connected_nodes(), &(&1.name != node_name and execution_daemon?(&1) and elastic?(&1)))

    names = Enum.map(others, & &1.name)
    asked = Map.new(Repo.all(from r in SandboxNode, where: r.name in ^names, select: {r.name, r}))

    held =
      Map.new(
        Repo.all(
          from s in Sandbox,
            where:
              s.node_name in ^names and
                (s.state in ^@charged_states or (s.purpose == :remote_execution and s.state == :error)),
            group_by: s.node_name,
            select: {s.node_name, coalesce(sum(s.memory_mb), 0) * ^@mib + count(s.id) * ^@vm_overhead_bytes}
        )
      )

    Enum.reduce(others, 0, fn node, total ->
      case Map.get(asked, node.name) do
        %SandboxNode{pod_name: pod_name, memory_limit_bytes: limit} when pod_name == node.elastic.pod_name ->
          applied = max(reported_limit(node) || 0, Map.get(held, node.name, 0) + @daemon_reserve_bytes)
          total + max(limit - applied, 0)

        _no_growth ->
          total
      end
    end)
  end

  defp waiting_execution_bytes_within(node, room) do
    from(s in Sandbox,
      where:
        s.purpose == :remote_execution and is_nil(s.node_name) and s.state in ^@charged_states and
          s.execution_lease_expires_at > ^DateTime.utc_now(),
      order_by: [asc: s.inserted_at],
      select: {coalesce(s.guaranteed_cpu_milli, s.vcpus * 1000), s.memory_mb}
    )
    |> Repo.all()
    |> Enum.reduce_while({execution_cpu_room_milli(node), 0}, fn {cpu_milli, memory_mb}, {cpu_room, bytes} ->
      vm_bytes = memory_mb * @mib + @vm_overhead_bytes

      if cpu_milli <= cpu_room and bytes + vm_bytes <= room,
        do: {:cont, {cpu_room - cpu_milli, bytes + vm_bytes}},
        else: {:halt, {cpu_room, bytes}}
    end)
    |> elem(1)
  end

  defp execution_node?(node, image_tag, sandbox) do
    Map.get(node, :execution_deadlines, false) and
      execution_capacity?(node, sandbox) and
      Enum.any?(Map.get(node, :templates, []), &(&1.name == "bazel" and &1.tag == image_tag and &1.ready))
  end

  defp execution_daemon?(node), do: Map.get(node, :execution_slots, 0) > 0

  defp execution_capacity?(%{execution_slots: slots, capacity: %{cpus: cpus, memory_bytes: memory}}, sandbox)
       when is_integer(slots) and slots > 0 and is_integer(cpus) and is_integer(memory) and memory > 0,
       do: cpus >= sandbox.vcpus

  defp execution_capacity?(_node, _sandbox), do: false

  # A node that installs the template on demand counts as ready: the
  # create installs it first (`installable_template/2`).
  # A converted account image (`img-<sha256>`) is ready on every node that
  # installs account images (`Tuist.Images.runnable/2` authorized the
  # account); the create installs it first unless the node holds it.
  defp template_ready?(node, template) do
    installed?(node, template) or installable_template(node, template) != nil or
      (Images.sandbox_template?(template) and Map.get(node, :account_images, false))
  end

  @doc "Whether `node` reports `template` installed and ready."
  def holds_template?(node, template), do: installed?(node, template)

  defp installed?(node, template) do
    node
    |> Map.get(:templates, [])
    |> Enum.any?(fn candidate -> candidate.name == template and candidate.ready end)
  end

  @doc """
  The `install_template` args a create of `template` on `node` must send
  first: the node installs the template on demand and does not report the
  tag it would install. `nil` when the node holds that tag, or installs no
  such template.
  """
  def installable_template(node, template) do
    with %{tag: tag} = args <- Enum.find(Map.get(node, :installable_templates, []), &(&1.name == template)) do
      reported? = Enum.any?(Map.get(node, :templates, []), &(&1.name == template and &1.tag == tag and &1.ready))
      if reported?, do: nil, else: args
    end
  end

  @doc """
  The connected nodes that hold `template` already, which a create prefers
  over nodes that would install it first. `[]` when no ready node would
  install it, so templates every node holds keep the ordinary ranking.
  """
  def holding_nodes(template) when is_binary(template) do
    {holding, installing} =
      Enum.split_with(ready_nodes(template), fn node ->
        if Images.sandbox_template?(template),
          do: installed?(node, template),
          else: installable_template(node, template) == nil
      end)

    if installing == [], do: [], else: Enum.map(holding, & &1.name)
  end

  @doc """
  Picks and reserves the node a new sandbox boots on: the connected node
  with the template ready, disk for the sandbox and room for it that runs
  the most sandboxes already, so they burst into each other's idle cores
  and leave other nodes whole for runners.
  When no node has room and no carve-out grows within an admission's wait,
  idle sandboxes are paused on the node that can free the most. When no
  node has disk, the oldest paused Orb on them is archived
  (`Tuist.Sandboxes.Archives.make_node_room/1`), so a retry finds room
  once the upload completes. Returns `{:error, :no_node}` when no
  connected node has the template and `{:error, :no_capacity}` when none
  has room. A reservation that loses to deletion returns `{:error, :deleted}`.
  """
  def place(%Sandbox{platform: :darwin} = sandbox), do: MacosCapacity.place(sandbox)
  def place(%Sandbox{} = sandbox), do: place(sandbox, fn _node -> true end)

  @doc """
  `place/1` among the nodes `node_filter` accepts, such as the nodes that
  can reach the store holding the archive a sandbox is restored from, or
  the macOS hosts that have not refused the create yet.
  """
  def place(%Sandbox{platform: :darwin} = sandbox, node_filter), do: MacosCapacity.place(sandbox, node_filter)
  def place(%Sandbox{} = sandbox, node_filter), do: place(sandbox, node_filter, [])

  @doc """
  `place/2` that tries the nodes in `prefer:` first, ahead of the ranking by
  the sandboxes nodes run, such as the nodes holding the session repository's checkout.
  A preferred node only wins when it can take the sandbox like any other
  would; a full one is passed over, never waited for.

  The nodes in `avoid:` take the sandbox only when no other can, even by
  pausing idle sandboxes or growing a carve-out, such as the node an
  archived sandbox was moved off.

  A macOS sandbox goes to `Tuist.Sandboxes.MacosCapacity.place/3`, whose
  `disk_snapshot:` prefers hosts with a warm VM of that snapshot.
  """
  def place(%Sandbox{platform: :darwin} = sandbox, node_filter, opts), do: MacosCapacity.place(sandbox, node_filter, opts)

  def place(%Sandbox{node_name: nil, template: template} = sandbox, node_filter, opts) do
    ready =
      fn ->
        case ready_nodes(template) do
          [] -> {:retry, []}
          nodes -> nodes
        end
      end
      |> Nodes.await(Nodes.presence_wait_ms())
      |> Enum.filter(&(node_filter.(&1) and enforces_egress?(&1, sandbox)))

    candidates =
      Enum.filter(ready, &(disk_space?(&1, sandbox) and new_disk_room?(&1, sandbox) and cpu_room?(&1, sandbox)))

    cond do
      ready == [] ->
        {:error, :no_node}

      candidates == [] ->
        make_room_for(ready, sandbox)
        {:error, :no_capacity}

      true ->
        candidates
        |> place_avoiding(sandbox, Keyword.get(opts, :prefer, []), Keyword.get(opts, :avoid, []))
        |> drop_cached_for_placement()
    end
  end

  # Frees disk on one node that holds the sandbox's CPU guarantee, the one
  # closest to its disk ceiling that still has something to give, so each
  # refusal's archive adds to that node's room instead of landing anywhere
  # in the fleet; on every node when none of them has. A 44 GiB Orb (about
  # 75 GiB of ceiling) never restored while each refusal archived the
  # oldest Orb on any node, about 30 GB at a time (2026-12-14).
  defp make_room_for(ready, sandbox) do
    targeted =
      ready
      |> Enum.filter(&cpu_room?(&1, sandbox))
      |> Enum.sort_by(&disk_shortfall(&1, sandbox))
      |> Enum.any?(&Archives.make_node_room([&1.name]))

    targeted or ready |> Enum.map(& &1.name) |> Archives.make_node_room()
  end

  # How many bytes the node's disk budget or filesystem lacks for the
  # sandbox's ceiling, the larger of the two (`disk_room?/2`, `filesystem_room?/2`).
  defp disk_shortfall(node, sandbox) do
    ceiling = disk_ceiling_bytes(sandbox, node)

    budget =
      case disk_budget_bytes(node) do
        :unbounded -> 0
        budget -> reserved_disk_bytes(node) + ceiling - budget
      end

    filesystem =
      case node do
        %{disk: %{available_bytes: available}} when is_integer(available) ->
          filesystem_shortfall(node, unreported_disk_bytes(node) + ceiling) - cached_free_bytes(node, nil)

        _node ->
          0
      end

    max(budget, filesystem)
  end

  defp drop_cached_for_placement({:ok, node_name} = placed) do
    drop_cached_overflow(node_name, &unreported_disk_bytes/1)
    placed
  end

  defp drop_cached_for_placement(refused), do: refused

  defp place_avoiding(candidates, sandbox, prefer, avoid) do
    {others, avoided} = Enum.split_with(candidates, &(&1.name not in avoid))

    case others != [] && place_on(others, sandbox, prefer) do
      {:ok, node_name} -> {:ok, node_name}
      {:error, :deleted} = deleted -> deleted
      _no_room when avoided != [] -> place_on(avoided, sandbox)
      no_room -> no_room
    end
  end

  # A sandbox with an egress policy (`Tuist.Sandboxes.Egress`) runs only on
  # a node whose daemon enforces it, and an observe policy only on one that
  # also observes (`egress_changes`).
  defp enforces_egress?(_node, %Sandbox{egress: nil}), do: true

  defp enforces_egress?(node, %Sandbox{egress: egress}),
    do: Map.get(node, :egress) == true and (not Egress.observe?(egress) or Map.get(node, :egress_changes) == true)

  @doc """
  `place/1` restricted to the nodes that hold a copy of the disk snapshot a
  sandbox is cloned from. Answers `{:error, :no_node}` when none of them is
  connected with the template ready, so the caller can fall back to
  `place/1`.
  """
  def place_on_node(%Sandbox{node_name: nil, template: template} = sandbox, node_names) when is_list(node_names) do
    case Enum.filter(ready_nodes(template), &(&1.name in node_names and enforces_egress?(&1, sandbox))) do
      [] ->
        {:error, :no_node}

      nodes ->
        case Enum.filter(nodes, &(disk_space?(&1, sandbox) and new_disk_room?(&1, sandbox) and cpu_room?(&1, sandbox))) do
          [] -> {:error, :no_capacity}
          candidates -> candidates |> place_on(sandbox) |> drop_cached_for_placement()
        end
    end
  end

  @doc """
  Why each of `node_names` cannot take the sandbox, read right after a
  placement on them was refused, for its log, as a list per node: every
  disk and CPU check it fails, since the first one alone hid the others
  (2026-12-11: `:disk_budget` hid `:filesystem` on most refusing nodes),
  else one of the memory reasons. The reasons are `:not_ready`, `:disk_budget`,
  `:disk_space`, `:filesystem` when free space above the kubelet's
  eviction line cannot take its whole ceiling (`filesystem_room?/2`), the
  grant's outcome when the runners controller does not allow the memory (`:ci_reclaim`, `:allocation_limit`, `:expired`,
  `:missing_grant`, `:replaced_pod`), `:cpu` when it cannot hold the sandbox's CPU guarantee (`cpu_room?/2`), `:ceiling` when the carve-out cannot
  grow that far, `:growth_failed` when the memory does not fit yet but the
  grant and the ceiling allow a growth (the placement may not have tried this
  node: it grows one node at a time, and a growth can also be deferred or
  taken by a concurrent placement), and `:room` when the node has room by now.
  """
  def refusal_reasons(%Sandbox{template: template} = sandbox, node_names) when is_list(node_names) do
    ready = Map.new(ready_nodes(template), &{&1.name, &1})
    charge = charge_bytes(sandbox)

    Map.new(node_names, fn node_name ->
      reason =
        case Map.fetch(ready, node_name) do
          :error -> [:not_ready]
          {:ok, node} -> node_refusal(node, sandbox, charge)
        end

      {node_name, reason}
    end)
  end

  defp node_refusal(node, sandbox, charge) do
    reserved = reserved_bytes(node.name)

    grant =
      if elastic?(node),
        do: allocation_outcome(Repo.get(SandboxNode, node.name), node, reserved + charge + @daemon_reserve_bytes),
        else: :allowed

    cond do
      (placement = placement_refusals(node, sandbox)) != [] -> placement
      grant != :allowed -> [grant]
      memory_fits?(node, reserved, charge) -> [:room]
      not elastic?(node) -> [:no_memory]
      node.elastic.memory_ceiling_bytes - @daemon_reserve_bytes - reserved < charge -> [:ceiling]
      true -> [:growth_failed]
    end
  end

  defp placement_refusals(node, sandbox) do
    for {reason, fits?} <- [
          disk_budget: &disk_room?/2,
          disk_space: &disk_space?/2,
          filesystem: &filesystem_room?/2,
          cpu: &cpu_room?/2
        ],
        not fits?.(node, sandbox),
        do: reason
  end

  # Preferred nodes go first: their room, then a growth of their carve-out
  # (waiting no longer than an admission does, since a preferred node saves
  # seconds), and only then another node's room and a growth as short.
  # Pausing idle sandboxes comes after those growths: a pause snapshots the
  # guest's memory while the create waits, 27.7 s for a 16 GiB guest on
  # 2027-01-01, while a growth the grant offers lands in under a second, and
  # CI pressure still pauses idle sandboxes and shrinks the carve-out when
  # runners need the memory. Pausing still goes where it frees the most, and
  # the last, longer growth tries preferred nodes first again.
  defp place_on(candidates, sandbox, prefer \\ []) do
    charge = charge_bytes(sandbox)
    ranked = pack(candidates)
    {preferred, others} = Enum.split_with(ranked, &(&1.name in prefer))

    reserve = fn node ->
      reserve(node, charge, fn -> set_node(sandbox, node.name) end, fn ->
        new_disk_room?(node, sandbox) and cpu_room?(node, sandbox)
      end)
    end

    # Only a capacity refusal tries another strategy. Deletion ends placement.
    result =
      with {:error, :no_capacity} <- reserve_first(preferred, reserve),
           {:error, :no_capacity} <- grow_quickly(preferred, charge, reserve),
           {:error, :no_capacity} <- reserve_first(others, reserve),
           {:error, :no_capacity} <- grow_quickly(others, charge, reserve),
           {:error, :no_capacity} <- place_by_reclaiming(ranked, charge, reserve),
           {:error, :no_capacity} <- place_by_growing(ranked, charge, reserve, prefer) do
        spend_held_room(ranked, reserve, sandbox)
      end

    if prefer != [] do
      Logger.info("sandboxes: placed a sandbox with checkout nodes",
        sandbox_id: sandbox.id,
        node:
          case result do
            {:ok, node_name, _path} -> node_name
            _ -> nil
          end,
        checkout_nodes: Enum.join(prefer, " "),
        placement_path:
          case result do
            {:ok, _node_name, path} -> path
            _ -> :none
          end
      )
    end

    with {:ok, node_name, _path} <- result, do: {:ok, node_name}
  end

  # The resume hold is soft: a placement every node refused, by room, by
  # pausing idle sandboxes and by growing, takes the room held for paused
  # sandboxes' resumes instead of being refused. Those resumes grow the
  # carve-out again, as they did before the hold.
  defp spend_held_room(ranked, reserve, %Sandbox{} = sandbox) do
    with {:ok, node_name, _path} <- reserve_first(Enum.map(ranked, &Map.put(&1, :spend_hold, true)), reserve) do
      Logger.info("sandboxes: a placement took room held for a resume", sandbox_id: sandbox.id, node: node_name)
      {:ok, node_name, :held_room}
    end
  end

  defp reserve_first(nodes, reserve) do
    Enum.find_value(nodes, {:error, :no_capacity}, fn node ->
      case reserve.(node) do
        :ok -> {:ok, node.name, :room}
        {:error, :deleted} = deleted -> deleted
        _no_room -> nil
      end
    end)
  end

  defp grow_quickly([], _charge, _reserve), do: {:error, :no_capacity}

  defp grow_quickly(nodes, charge, reserve) do
    with {:ok, grown} <- grow_somewhere(nodes, charge, wait_ms(:admission_grow_wait_ms), :reported),
         :ok <- reserve.(grown) do
      {:ok, grown.name, :grown}
    else
      {:error, :deleted} = deleted -> deleted
      _no_room -> {:error, :no_capacity}
    end
  end

  # Only sandboxes idle past their own pause grace: a placement that paused
  # one its client had used 0.1 s before waited 13.5 s for the pause, and
  # that client's next call would have waited for a resume (production,
  # 2026-12-11). A client calling every 15 s looked idle at 10 s, so its
  # sandbox was paused for 27.7 s to make room and resumed a second later
  # (2027-01-01). With nothing that idle, the placement grows a carve-out.
  defp place_by_reclaiming(ranked, charge, reserve) do
    with {:ok, node} <- most_reclaimable(ranked, charge),
         :ok <- reclaim(node, charge, settled_reclaimable(node.name, @room_reclaim_idle_seconds)),
         :ok <- reserve.(node) do
      {:ok, node.name, :reclaimed}
    else
      {:error, :deleted} = deleted -> deleted
      _no_room -> {:error, :no_capacity}
    end
  end

  # Placements racing for one node can see the same growth land:
  # `ask_for_growth/2` sizes a growth on the rows already reserved there, so a
  # placement that asks while another's growth is landing asks for the limit
  # the other one already asked for. The first to reserve takes it, and the
  # other grows again, now counting that reservation, within the same wait.
  # Giving up instead sent a disk snapshot spawn off all its snapshot's nodes
  # while a sibling spawn took the growth (production, 2026-12-07).
  defp place_by_growing(ranked, charge, reserve, prefer) do
    deadline = System.monotonic_time(:millisecond) + wait_ms(:grow_wait_ms)
    place_by_growing(ranked, charge, reserve, prefer, deadline, @growth_attempts)
  end

  defp place_by_growing(ranked, charge, reserve, prefer, deadline, attempts) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    with {:ok, grown} <- grow_somewhere(ranked, charge, remaining, :reported, prefer: prefer),
         :ok <- reserve.(grown) do
      {:ok, grown.name, :grown}
    else
      :no_capacity when attempts > 1 and remaining > 0 ->
        place_by_growing(ranked, charge, reserve, prefer, deadline, attempts - 1)

      {:error, :deleted} = deleted ->
        deleted

      _no_room ->
        {:error, :no_capacity}
    end
  end

  @doc """
  Reserves memory on the sandbox's own node for a resume and marks the
  row `resuming`. A node that is not connected answers `:not_connected`
  and leaves the row paused: a daemon that connects later is a new Pod,
  whose carve-out starts at its floor, so the resume must be budgeted
  against it. Pauses idle sandboxes on the node when the
  paused one does not fit as is, and grows an elastic node's carve-out
  when that is not enough.
  """
  def admit(sandbox, opts \\ [])

  def admit(%Sandbox{platform: :darwin} = sandbox, _opts), do: MacosCapacity.admit(sandbox)

  def admit(%Sandbox{state: :paused, node_name: node_name} = sandbox, opts) when is_binary(node_name) do
    quota? = Keyword.get(opts, :quota, true)
    Process.put(@admit_phases_key, [])
    started = System.monotonic_time(:millisecond)

    result =
      with :ok <- admit_phase(:quota, fn -> if(quota?, do: Concurrency.check(sandbox.account_id, sandbox), else: :ok) end) do
        do_admit(sandbox, quota?)
      end

    log_slow_admission(sandbox, result, System.monotonic_time(:millisecond) - started)
    result
  end

  defp do_admit(%Sandbox{node_name: node_name} = sandbox, quota?) do
    charge = charge_bytes(sandbox)

    case admit_phase(:lookup, fn -> Nodes.await_lookup(node_name) end) do
      {:ok, _pid, info} ->
        node = Map.put(info, :name, node_name)

        reserve = fn target -> admit_phase(:reserve, fn -> reserve_resume(target, sandbox, charge, quota?) end) end

        with true <- admit_phase(:disk, fn -> disk_space?(node, sandbox) and resume_disk_room?(node, sandbox) end),
             :no_capacity <- reserve_or_grow(node, sandbox, charge, reserve),
             # The resume hold is soft for other sandboxes' resumes too.
             :no_capacity <- admit_phase(:spend_hold, fn -> reserve.(Map.put(node, :spend_hold, true)) end) do
          {:error, :no_capacity}
        else
          :ok ->
            admitted(sandbox)

          {:error, reason}
          when reason in [
                 :sandbox_concurrency_limit,
                 :sandbox_macos_concurrency_limit,
                 :sandbox_member_concurrency_limit,
                 :sandbox_account_busy,
                 :server_draining
               ] ->
            {:error, reason}

          _no_room ->
            {:error, :no_capacity}
        end

      # Not visible after the presence wait. Admitting unbudgeted let a
      # 16 GiB guest restore into a replacement daemon's 1 GiB carve-out,
      # which OOM-killed it (production, 2026-11-30). The caller keeps the
      # sandbox paused and the next resume is budgeted once it connects.
      {:error, :not_connected} = error ->
        error
    end
  end

  # The node's own room, then idle sandboxes' room, then a growth of its
  # carve-out. When the node's latest report already shows the resume will
  # not fit, the growth's resize goes out before the reserve, so the kubelet
  # applies it while the reserve and the reclaim run (20 to 55 ms in the
  # slow resumes of 2026-12-19). A growth the report wrongly called for, or
  # that the reclaim made unneeded, is given back by the shrink after the
  # five-minute hold of a grown carve-out.
  defp reserve_or_grow(node, sandbox, charge, reserve) do
    early = start_early_growth(node, sandbox, charge)

    with :no_capacity <- reserve.(node),
         {:error, :no_capacity} <- admit_phase(:reclaim, fn -> reclaim_and_reserve(node, charge, reserve) end) do
      await_early_growth(early)
      grow_and_reserve(node, sandbox, charge, reserve)
    else
      admitted_or_failed ->
        await_early_growth(early)
        admitted_or_failed
    end
  end

  defp start_early_growth(node, sandbox, charge) do
    node = Map.put(node, :resuming, sandbox.id)

    if elastic?(node) and not memory_fits?(node, reserved_bytes(node.name) + held_resume_bytes(node), charge) do
      Task.Supervisor.async_nolink(Tasks, fn ->
        started = System.monotonic_time(:millisecond)
        ask_for_growth(node, charge)
        System.monotonic_time(:millisecond) - started
      end)
    end
  end

  defp await_early_growth(nil), do: :ok

  defp await_early_growth(task) do
    case Task.yield(task, @early_growth_wait_ms) || Task.shutdown(task) do
      {:ok, elapsed} -> record_admit_phase(:grow_early, elapsed)
      _crashed_or_late -> :ok
    end

    :ok
  end

  defp grow_and_reserve(node, sandbox, charge, reserve) do
    case admit_phase(:grow, fn -> grow_for_resume(Map.put(node, :resuming, sandbox.id), charge) end) do
      {:ok, grown} -> reserve.(grown)
      {:error, :no_capacity} -> :no_capacity
      other -> other
    end
  end

  # The account row is claimed under the node's lock, where it is not waited
  # for, so the shared account of a team that uses sandboxes all day refused
  # resumes at once with 409 `account_busy` (production, 2026-12-11). Each
  # attempt is a whole transaction, so nothing is held between them.
  defp reserve_resume(node, sandbox, charge, quota?) do
    node = Map.put(node, :resuming, sandbox.id)

    Concurrency.retry_busy(fn ->
      reserve(node, charge, fn -> mark_resuming(sandbox, quota?) end, fn -> resume_disk_room?(node, sandbox) end)
    end)
  end

  # The resume took its ceiling back, and the room for its next pause, from
  # what cached jails on the node held.
  defp admitted(%Sandbox{node_name: node_name} = sandbox) do
    admit_phase(:drop_cached, fn ->
      drop_cached_overflow(node_name, &(unreported_disk_bytes(&1) + pause_bytes(sandbox)))
    end)

    {:ok, admit_phase(:reload, fn -> Repo.reload!(sandbox) end)}
  end

  # Admission took 866 ms at p50 in November and 110 ms in December 2026,
  # when it split into a group under 100 ms and one at 200 to 320 ms that
  # its total alone could not explain. Each phase's milliseconds, summed
  # when it runs more than once (`:reclaim` includes the reserves it makes),
  # go on a line for every admission past `@slow_admission_ms`.
  defp admit_phase(phase, fun) do
    started = System.monotonic_time(:millisecond)
    result = fun.()
    record_admit_phase(phase, System.monotonic_time(:millisecond) - started)
    result
  end

  defp record_admit_phase(phase, elapsed),
    do: Process.put(@admit_phases_key, [{phase, elapsed} | Process.get(@admit_phases_key, [])])

  # A step inside a phase that also runs outside admission, such as a
  # growth's request and its wait for the kubelet (`grow_request`,
  # `grow_wait`, both inside `grow`). Recorded only during an admission, so
  # other callers' processes collect nothing.
  defp admit_step(step, fun) do
    if Process.get(@admit_phases_key), do: admit_phase(step, fun), else: fun.()
  end

  defp log_slow_admission(sandbox, result, admit_ms) do
    phases = Process.delete(@admit_phases_key) || []

    if admit_ms >= @slow_admission_ms do
      breakdown =
        phases
        |> Enum.reverse()
        |> Enum.reduce([], fn {phase, ms}, acc -> Keyword.update(acc, phase, ms, &(&1 + ms)) end)
        |> Enum.map_join(" ", fn {phase, ms} -> "#{phase}=#{ms}" end)

      Logger.info("sandboxes: slow resume admission",
        sandbox_id: sandbox.id,
        node: sandbox.node_name,
        admit_ms: admit_ms,
        phases_ms: breakdown,
        reason: if(match?({:ok, _}, result), do: "admitted", else: inspect(elem(result, 1)))
      )
    end
  end

  # A paused sandbox resumes only on its own node, and a refusal archives it:
  # a restore from the archive takes tens of seconds where a resume takes a
  # fraction of one. So a growth the kubelet defers is waited out while the
  # grant still offers its memory, which it does only while idle runners on
  # the node can be retired for it (the runners controller retires them on
  # the deferral, and a Kata teardown takes up to 40 s). A revoked, expired or
  # shrunk grant ends the wait at once: nothing on the node is freeing room.
  #
  # The resume goes ahead once the kubelet applied the growth rather than
  # once the daemon reports it (`await_growth/4`), which was about 480 ms of
  # a growing resume's 630 ms admission. It is budgeted against that node
  # only: every other placement still waits for the report.
  defp grow_for_resume(node, charge) do
    case grow(node, charge, wait_ms(:grow_wait_ms), :applied) do
      {:deferred, limit} -> await_deferred_growth(node, limit, wait_ms(:resume_deferral_wait_ms))
      result -> result
    end
  end

  # A draining server closes its connections about 30 s after the drain
  # starts, sooner than this wait can end, so its request failed with a 502
  # (production, 2026-12-11: an exec and a resume of one sandbox during a
  # rollout that also restarted the runner controller, whose retirement
  # the growth waited for). It answers `:server_draining` instead, which
  # leaves the sandbox paused and the growth asked for, so the client's
  # retry on another server admits it.
  defp await_deferred_growth(node, limit, wait_ms) do
    Nodes.await(
      fn ->
        cond do
          Draining.draining?() ->
            {:error, :server_draining}

          allocation_outcome(Repo.get(SandboxNode, node.name), node, limit) == :allowed ->
            case await_growth(node, limit, 0, :applied) do
              {:ok, _grown} = grown -> grown
              not_yet -> {:retry, not_yet}
            end

          true ->
            {:deferred, limit}
        end
      end,
      wait_ms
    )
  end

  @doc """
  Whether a work item for the session could be placed right now, without
  reserving anything: the poller leaves an item queued when its sandbox
  would not fit anywhere, so the queue rather than a forced stop holds it
  until a pause frees memory. When only a growth of an elastic node's
  carve-out would fit it, the growth is asked for here and the item is
  admissible if the kubelet applies it within a couple of seconds on one
  of the nodes tried, those in `prefer:` first; a growth the kubelet defers
  on the last one stays asked for, and the item, left queued, fits once
  that node has room. Sessions whose sandbox already holds memory and
  environments with no connected node at all are admissible; the latter
  fail on dispatch as before.

  Returns `:ok`, or `{:error, reason}` saying why not for the logs: the
  account's quota, `{node, reason}` for the node of the session's sandbox,
  or `:no_room` for a new one. macOS gives per-host reasons
  (`Tuist.Sandboxes.MacosCapacity.admission/2`).
  """
  def admission(agent_environment, session_id, opts \\ [])

  def admission(%AgentEnvironment{platform: :darwin} = environment, session_id, _opts),
    do: MacosCapacity.admission(environment, session_id)

  def admission(%AgentEnvironment{} = agent_environment, session_id, opts) when is_binary(session_id) do
    case Sandboxes.get_sandbox_for_session(agent_environment.id, session_id) do
      %Sandbox{state: state, node_name: name} when state in @charged_states ->
        charged_admission(name)

      %Sandbox{state: :paused, node_name: node_name} = sandbox when is_binary(node_name) ->
        with :ok <- quota(sandbox.account_id, sandbox) do
          if resumable?(sandbox), do: :ok, else: {:error, {node_name, :no_room}}
        end

      _new ->
        with :ok <- quota(agent_environment.account_id, agent_environment) do
          if placeable?(agent_environment, Keyword.get(opts, :prefer, [])), do: :ok, else: {:error, :no_room}
        end
    end
  end

  @doc "Whether `admission/2` lets the session's work item through."
  def admissible?(agent_environment, session_id, opts \\ []), do: admission(agent_environment, session_id, opts) == :ok

  @doc "The account's CPU and memory quota check for a work item's sandbox."
  def quota(account_id, requested), do: Concurrency.check(account_id, requested)

  defp charged_admission(name) do
    case Nodes.lookup(name) do
      {:ok, _pid, info} ->
        if allocation_allows?(Map.put(info, :name, name), reserved_bytes(name) + @daemon_reserve_bytes),
          do: :ok,
          else: {:error, {name, :not_allocated}}

      _ ->
        if shared_node?(name), do: {:error, {name, :not_connected}}, else: :ok
    end
  end

  defp resumable?(%Sandbox{node_name: node_name} = sandbox) do
    case Nodes.lookup(node_name) do
      {:ok, _pid, info} ->
        node = Map.put(info, :name, node_name)
        resume_disk_room?(node, sandbox) and (memory_room?(node, sandbox) or grown_in_time?(node, sandbox))

      {:error, :not_connected} ->
        true
    end
  end

  defp placeable?(agent_environment, prefer) do
    case ready_nodes(agent_environment.template) do
      [] ->
        true

      nodes ->
        with_disk = Enum.filter(nodes, &disk_room?(&1, agent_environment))
        if with_disk == [], do: nodes |> Enum.map(& &1.name) |> Archives.make_node_room()
        Enum.any?(with_disk, &memory_room?(&1, agent_environment)) or grown_in_time?(with_disk, agent_environment, prefer)
    end
  end

  # The admission check only needs to know the kubelet applied the growth;
  # the placement that follows waits for the daemon to report it.
  defp grown_in_time?(nodes, sized, prefer) when is_list(nodes) do
    with_space = Enum.filter(nodes, &disk_space?(&1, sized))
    result = grow_somewhere(with_space, charge_bytes(sized), wait_ms(:admission_grow_wait_ms), :applied, prefer: prefer)
    match?({:ok, _node}, result)
  end

  defp grown_in_time?(node, sized) do
    disk_space?(node, sized) and
      match?({:ok, _node}, grow(node, charge_bytes(sized), wait_ms(:admission_grow_wait_ms), :applied))
  end

  # Tries the elastic nodes that could hold the charge, those in `prefer`
  # first and then the most observed free memory first, and moves on from
  # one whose growth the kubelet defers (the node has no memory no Pod
  # requests), releasing that growth. The
  # last node's deferred growth stays asked for, so the runners controller
  # frees room there and the next attempt fits. A node whose growth an
  # earlier attempt left asked for comes first and keeps it, deferred or
  # not: otherwise every attempt during a CI burst would release it and ask
  # every node again.
  #
  # `keep_deferred: true` (remote execution) keeps every deferred growth
  # asked for and moves on: a cold build places dozens of VMs at once, and
  # releasing each deferral within the same second left the runners
  # controller, which retires idle runners for a deferred growth every few
  # seconds, nothing to act on (production, 2026-11-27: about 30 releases in
  # 3 s, and workers waited up to a minute for CI jobs to end instead).
  # `ask_for_growth/2` keeps those asks from adding up past the waiting VMs.
  defp grow_somewhere(nodes, charge, wait_ms, until, opts \\ []) do
    keep? = Keyword.get(opts, :keep_deferred, false)
    deadline = System.monotonic_time(:millisecond) + wait_ms
    {growing, others} = nodes |> growable(charge) |> Enum.split_with(&growth_asked?/1)
    {preferred, others} = Enum.split_with(others, &(&1.name in Keyword.get(opts, :prefer, [])))

    case keep_growing(growing, charge, deadline, until, keep?) do
      {:error, _reason} ->
        try_growing(preferred ++ others, charge, deadline, until, keep?)

      {:deferred, _limit} = deferred when keep? ->
        case try_growing(preferred ++ others, charge, deadline, until, keep?) do
          {:error, _reason} -> deferred
          result -> result
        end

      result ->
        result
    end
  end

  defp growth_asked?(node), do: (asked_limit(node) || 0) > (reported_limit(node) || 0)

  defp keep_growing(nodes, charge, deadline, until, keep?) do
    Enum.reduce_while(nodes, {:error, :no_capacity}, fn node, result ->
      case grow(node, charge, max(deadline - System.monotonic_time(:millisecond), 0), until) do
        {:error, _reason} = error -> {:cont, if(match?({:deferred, _limit}, result), do: result, else: error)}
        {:deferred, _limit} = deferred when keep? -> {:cont, deferred}
        result -> {:halt, result}
      end
    end)
  end

  defp try_growing([], _charge, _deadline, _until, _keep?), do: {:error, :no_capacity}

  defp try_growing([node | rest], charge, deadline, until, keep?) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    case grow(node, charge, remaining, until) do
      {:deferred, limit} when rest != [] ->
        if !keep?, do: release_growth(node, limit)

        case try_growing(rest, charge, deadline, until, keep?) do
          {:error, _reason} when keep? -> {:deferred, limit}
          result -> result
        end

      # A growth that failed outright (a concurrent placement rewrote the
      # size asked for, or took the grant's last bytes; the resize call
      # failed) says nothing about the next node.
      {:error, _reason} when rest != [] ->
        try_growing(rest, charge, deadline, until, keep?)

      result ->
        result
    end
  end

  @doc """
  Grows an elastic node's carve-out so `charge` more bytes fit on top of
  what its sandboxes hold, rounded up to whole GiB and capped at the
  node's ceiling, and waits up to `wait_ms` for it to land: until the
  daemon reports the new limit (`until: :reported`, what a placement
  budgets against) or until the kubelet has applied it (`:applied`).
  Returns `{:ok, node}` with the node's latest report, `{:deferred, limit}`
  when the kubelet deferred it for lack of room on the node,
  `{:pending, limit}` when it has not landed in time, or `{:error, reason}`
  when the ceiling cannot hold it or the resize failed. A deferred or
  pending growth stays asked for.
  """
  def grow(%{name: _node_name} = node, charge, wait_ms, until \\ :reported)
      when is_integer(charge) and is_integer(wait_ms) and until in [:reported, :applied] do
    timed(node.name, :grow, fn -> do_grow(node, charge, wait_ms, until) end)
  end

  @doc """
  Makes the node's memory limit hold what is already charged to it, such as
  a restore placed there whose daemon restarted before it ran, growing an
  elastic carve-out and waiting up to `wait_ms` for the daemon to report it.
  A replaced Pod comes back at its floor, so a restore sent to it again
  without this ran in a 1 GiB vmm container and was OOM-killed while its
  memory loaded (production, 2026-12-14). Returns `:ok`, or `{:error, reason}`
  when the node cannot hold it yet (`:deferred` and `:pending` growths stay
  asked for).
  """
  def hold_charged(%{name: node_name} = node, wait_ms) when is_integer(wait_ms) do
    if memory_fits?(node, reserved_bytes(node_name), 0) do
      :ok
    else
      case grow(node, 0, min(wait_ms, wait_ms(:grow_wait_ms)), :reported) do
        {:ok, _node} -> :ok
        {:error, reason} -> {:error, reason}
        {status, _limit} -> {:error, status}
      end
    end
  end

  @doc """
  Grows a node's carve-out by a step when the bursts its sandboxes'
  latest reports show (`charge_bytes/1`) leave it less than a step of
  headroom, within the node's grant and ceiling, without waiting for it to
  land. The node's daemon gives a bursting guest only memory the carve-out
  holds (its balloon), and the shrink worker gives the memory back once
  the bursts end.

  When the grant or the ceiling refuses the growth, it makes the step of
  room by pausing idle sandboxes instead (`relieve_bursts/3`). A sandbox
  with an active turn or running commands is never paused: a burst that
  still finds no room waits inside its guest, whose balloon the daemon
  deflates only as far as the carve-out has room, rather than the host
  OOM-killing a VM. A growth the kubelet defers pauses nothing: the
  runners controller retires idle runners to make the room.
  """
  def grow_for_bursts(node_name) when is_binary(node_name) do
    with {:ok, _pid, info} <- Nodes.lookup(node_name),
         node = Map.put(info, :name, node_name),
         true <- elastic?(node),
         current = max(asked_limit(node) || 0, reported_limit(node) || 0),
         short = reserved_bytes(node_name) + @daemon_reserve_bytes + @carve_out_step_bytes - current,
         true <- short > 0 do
      case grow(node, @carve_out_step_bytes, 0, :applied) do
        {:error, :no_capacity} -> relieve_bursts(node, short)
        result -> result
      end
    else
      _no_growth_needed -> :unchanged
    end
  end

  # Pauses idle sandboxes on the node until `needed` bytes are free: first
  # those bursting above their request, most above it first, since they
  # hold the memory the bursts need and are billed for it; then the other
  # idle ones, longest idle first. `reclaimable/1` and `Sandboxes.pause_idle/2`
  # leave any sandbox with a residency or running commands alone.
  defp relieve_bursts(node, needed) do
    freed =
      node.name
      |> reclaimable()
      |> Enum.sort_by(&(request_bytes(&1) - charge_bytes(&1)))
      |> Enum.reduce_while(0, fn sandbox, freed ->
        if freed >= needed, do: {:halt, freed}, else: {:cont, freed + reclaim_one(node, sandbox)}
      end)

    if freed >= needed do
      {:relieved, freed}
    else
      Logger.info("sandboxes: bursts are short of memory and nothing idle is left to pause",
        node: node.name,
        memory_bytes: needed - freed
      )

      {:error, :no_capacity}
    end
  end

  defp do_grow(node, charge, wait_ms, until) do
    if elastic?(node) do
      with {:ok, limit} <- admit_step(:grow_request, fn -> ask_for_growth(node, charge) end),
           {:ok, _node} = grown <- admit_step(:grow_wait, fn -> await_growth(node, limit, wait_ms, until) end) do
        resync_cpu(node)
        grown
      end
    else
      {:error, :no_capacity}
    end
  end

  # A growth's resize sends back a CPU raise the kubelet deferred
  # (`KubernetesClient.resize_sandbox_daemon_memory/3`), so the guarantee is
  # asked for again once the memory is in, rather than at the next minute's
  # sync. Outside the admission: the caller needs only the memory. An
  # unchanged request reads only its cache.
  defp resync_cpu(node) do
    if cpu_elastic?(node), do: Task.Supervisor.start_child(Tasks, fn -> sync_cpu(node) end)
    :ok
  end

  defp timed(node_name, operation, fun) do
    started = System.monotonic_time()
    result = fun.()

    outcome =
      case result do
        {:error, reason} when is_atom(reason) -> reason
        {status, _} -> status
        status when is_atom(status) -> status
      end

    :telemetry.execute([:tuist, :sandboxes, :capacity], %{duration: System.monotonic_time() - started}, %{
      node: node_name,
      operation: operation,
      outcome: outcome
    })

    result
  end

  # Gives a deferred growth back: the size asked for returns to what the
  # Pod holds, so the scheduler stops counting the growth against the node.
  defp release_growth(%{name: node_name, elastic: %{pod_name: pod_name}} = node, limit) do
    fn ->
      lock(node_name)

      held =
        max(
          reported_limit(node) || node.elastic.memory_floor_bytes,
          round_up_to_step(reserved_bytes(node_name) + @daemon_reserve_bytes)
        )

      case Repo.get(SandboxNode, node_name) do
        %SandboxNode{pod_name: ^pod_name, memory_limit_bytes: ^limit} = row when held < limit ->
          row |> SandboxNode.changeset(%{memory_limit_bytes: held}) |> Repo.update!()
          held

        _changed_since ->
          Repo.rollback(:unchanged)
      end
    end
    |> Repo.transaction()
    |> case do
      {:ok, held} ->
        Logger.info("sandboxes: released a deferred carve-out growth", node: node_name, memory_bytes: held)
        resize(node, held)

      {:error, :unchanged} ->
        :ok
    end
  end

  # An execution daemon grows for every remote execution VM waiting for a
  # node, not only the one asking: a cold build reserves a few dozen at
  # once, and growing one VM at a time takes a resize and a scheduler round
  # trip per VM. The batch stays within the node's ceiling and grant, and
  # falls back to the one VM when they do not hold it.
  #
  # The size and the resize go in one transaction under the node's lock, as
  # `resize/2` would send it: taking the lock and reading the row again for
  # the resize cost a resume about 10 to 25 ms more. A resize that fails
  # leaves the size asked for, as before.
  defp ask_for_growth(%{name: node_name, elastic: elastic} = node, charge) do
    fn ->
      lock(node_name)
      limit = growth_limit(node, charge)

      %SandboxNode{}
      |> SandboxNode.changeset(%{
        name: node_name,
        pod_name: elastic.pod_name,
        memory_limit_bytes: limit,
        grown_at: DateTime.utc_now(:second)
      })
      |> Repo.insert!(
        on_conflict: {:replace, [:pod_name, :memory_limit_bytes, :grown_at, :updated_at]},
        conflict_target: :name
      )

      {limit, resize_pod(node_name, elastic.pod_name, limit)}
    end
    |> Repo.transaction()
    |> case do
      {:ok, {limit, :ok}} -> {:ok, limit}
      {:ok, {_limit, {:error, reason}}} -> {:error, reason}
      {:error, :no_capacity} -> {:error, :no_capacity}
    end
  end

  # The size `ask_for_growth/2` asks for, read under the node's lock; rolls
  # the transaction back when the ceiling or the grant cannot hold it.
  defp growth_limit(%{name: node_name, elastic: elastic} = node, charge) do
    held = reserved_bytes(node_name) + held_resume_bytes(node) + @daemon_reserve_bytes
    needed = held + charge

    if needed > elastic.memory_ceiling_bytes or not allocation_allows?(node, round_up_to_step(needed)),
      do: Repo.rollback(:no_capacity)

    batch = held + max(charge, waiting_execution_bytes(node, elastic.memory_ceiling_bytes - held))
    batch = if allocation_allows?(node, round_up_to_step(batch)), do: batch, else: needed

    current = max(asked_limit(node) || 0, reported_limit(node) || 0)
    limit = batch |> round_up_to_step() |> min(elastic.memory_ceiling_bytes) |> max(current)

    if limit > (reported_limit(node) || 0) and not allocation_allows?(node, limit), do: Repo.rollback(:no_capacity)

    limit
  end

  # The daemon reports a new limit within a second or two; the Pod's status
  # says sooner whether the kubelet applied the resize or deferred it.
  # A wait that ends on the kubelet's resize reads the Pod every 50 ms: at
  # the default 250 ms a resume on staging saw the resize applied at 220 ms
  # but was only admitted at 438 ms (2026-12-11).
  #
  # A wait for the kubelet watches the Pod first, so it ends as the kubelet
  # writes the status rather than up to a poll and a read later. On staging
  # (2026-12-20) the kubelet wrote it 192 to 213 ms after the resize, and the
  # poll added 25 ms on average to that. The watch gets `@growth_watch_ms`;
  # when it fails, as without the `watch` grant, or settles nothing in time,
  # the poll takes the rest of the wait.
  defp await_growth(node, limit, wait_ms, :applied) when wait_ms > 0 do
    started = System.monotonic_time(:millisecond)

    case watch_growth(node, limit, min(wait_ms, @growth_watch_ms)) do
      :unsettled -> poll_growth(node, limit, max(wait_ms - (System.monotonic_time(:millisecond) - started), 0), :applied)
      settled -> settled
    end
  end

  defp await_growth(node, limit, wait_ms, until), do: poll_growth(node, limit, wait_ms, until)

  defp watch_growth(%{name: node_name, elastic: %{pod_name: pod_name}} = node, limit, watch_ms) do
    namespace = Environment.sandboxes_namespace()
    latest = latest_report(node)

    with false <- (reported_limit(latest) || 0) >= limit,
         {:ok, %{"metadata" => %{"resourceVersion" => version}} = pod} when is_binary(version) <-
           KubernetesClient.get_pod(namespace, pod_name),
         :waiting <- resize_state(pod, limit) do
      settle = fn pod ->
        case resize_state(pod, limit) do
          :waiting -> :cont
          state -> {:halt, state}
        end
      end

      case KubernetesClient.watch_pod(namespace, pod_name, version, watch_ms, settle) do
        {:ok, state} ->
          growth_outcome(state, latest_report(node), limit)

        {:error, :timeout} ->
          :unsettled

        {:error, reason} ->
          Logger.warning("sandboxes: watching a carve-out growth failed, polling instead",
            node: node_name,
            reason: inspect(reason)
          )

          :unsettled
      end
    else
      true -> {:ok, latest}
      state when state in [:applied, :deferred] -> growth_outcome(state, latest, limit)
      _no_version -> :unsettled
    end
  end

  # The Pod's status shows a limit only once the runtime set it on the
  # container's cgroup, so the memory is there before the daemon notices and
  # reports it (about 480 ms later in production, December 2026). The node
  # is budgeted at it.
  defp growth_outcome(:applied, latest, limit),
    do: {:ok, Map.update(latest, :capacity, %{memory_bytes: limit}, &Map.put(&1, :memory_bytes, limit))}

  defp growth_outcome(:deferred, _latest, limit), do: {:deferred, limit}

  defp latest_report(%{name: node_name} = node) do
    case Nodes.lookup(node_name) do
      {:ok, _pid, info} -> Map.put(info, :name, node_name)
      {:error, :not_connected} -> node
    end
  end

  defp poll_growth(%{elastic: %{pod_name: pod_name}} = node, limit, wait_ms, until) do
    poll_ms = if until == :applied, do: @applied_poll_ms, else: Nodes.presence_poll_ms()

    Nodes.await(
      fn ->
        latest = latest_report(node)

        if (reported_limit(latest) || 0) >= limit do
          {:ok, latest}
        else
          case resize_status(pod_name, limit) do
            :applied when until == :applied -> growth_outcome(:applied, latest, limit)
            :deferred -> {:deferred, limit}
            _waiting -> {:retry, {:pending, limit}}
          end
        end
      end,
      wait_ms,
      poll_ms
    )
  end

  defp resize_status(pod_name, limit) do
    case KubernetesClient.get_pod(Environment.sandboxes_namespace(), pod_name) do
      {:ok, pod} -> resize_state(pod, limit)
      _unknown -> :waiting
    end
  end

  defp resize_state(%{"status" => status} = pod, limit) when is_map(status) do
    cond do
      applied_memory(status, KubernetesClient.sandbox_vm_container(pod)) >= limit -> :applied
      resize_deferred?(status, get_in(pod, ["metadata", "generation"])) -> :deferred
      true -> :waiting
    end
  end

  defp resize_state(_pod, _limit), do: :waiting

  defp applied_memory(status, container) do
    status
    |> Map.get("containerStatuses", [])
    |> Enum.find(%{}, &(&1["name"] == container))
    |> get_in(["resources", "limits", "memory"])
    |> memory_quantity()
  end

  # A condition the kubelet wrote before it saw the Pod's latest spec is
  # stale: right after a growth's PATCH, a CPU raise's earlier deferral is
  # still there and read as the growth's own, which the watch sees on its
  # first event. Kubernetes stamps conditions with the generation they
  # observed (1.36 in production); without the stamp, it counts as before.
  defp resize_deferred?(status, generation) do
    status
    |> Map.get("conditions", [])
    |> Enum.any?(
      &(&1["type"] == "PodResizePending" and &1["status"] == "True" and &1["reason"] in ["Deferred", "Infeasible"] and
          current_condition?(&1, generation))
    )
  end

  defp current_condition?(%{"observedGeneration" => observed}, generation)
       when is_integer(observed) and is_integer(generation), do: observed >= generation

  defp current_condition?(_condition, _generation), do: true

  @quantity_multipliers %{
    "" => 1,
    "k" => 1000,
    "M" => 1000 ** 2,
    "G" => 1000 ** 3,
    "T" => 1000 ** 4,
    "Ki" => 1024,
    "Mi" => 1024 ** 2,
    "Gi" => 1024 ** 3,
    "Ti" => 1024 ** 4
  }

  defp memory_quantity(quantity) when is_binary(quantity) do
    case Regex.run(~r/^(\d+)(Ki|Mi|Gi|Ti|k|M|G|T)?$/, quantity) do
      [_all, digits] -> String.to_integer(digits)
      [_all, digits, suffix] -> String.to_integer(digits) * Map.fetch!(@quantity_multipliers, suffix)
      nil -> 0
    end
  end

  defp memory_quantity(_quantity), do: 0

  defp resize(%{name: node_name} = node, limit) do
    # Serialize the API write as well as the desired-state update. A delayed
    # shrink must never overwrite a newer growth (or vice versa).
    fn ->
      lock(node_name)

      apply_resize(node, Repo.get(SandboxNode, node_name), limit)
    end
    |> Repo.transaction()
    |> case do
      {:ok, :ok} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp apply_resize(
         %{name: node_name, elastic: %{pod_name: pod_name}} = node,
         %SandboxNode{pod_name: pod_name, memory_limit_bytes: limit},
         limit
       ) do
    if limit > (reported_limit(node) || 0) and not allocation_allows?(node, limit),
      do: Repo.rollback(:no_capacity)

    case resize_pod(node_name, pod_name, limit) do
      :ok -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp apply_resize(_node, _row, _limit), do: Repo.rollback(:superseded)

  defp resize_pod(node_name, pod_name, limit) do
    case KubernetesClient.resize_sandbox_daemon_memory(Environment.sandboxes_namespace(), pod_name, limit) do
      {:ok, _pod} ->
        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: resizing a node's carve-out failed",
          node: node_name,
          pod: pod_name,
          memory_bytes: limit,
          reason: inspect(reason)
        )

        {:error, :resize_failed}
    end
  end

  @doc """
  Shrinks every grown carve-out back toward what its running sandboxes
  hold, never below the floor, after the bounded provisioning interval,
  and retries a shrink the kubelet has not applied yet. Run
  every minute by `Tuist.Sandboxes.Workers.ShrinkCarveOutsWorker`.
  """
  def shrink_carve_outs do
    Nodes.connected_nodes()
    |> Enum.filter(&elastic?/1)
    |> Enum.map(&{&1.name, shrink(&1)})
  end

  @doc """
  Lowers the size asked for first, under the node's lock, so no placement
  counts on the memory being released; then asks the daemon to reclaim
  page cache below the new limit (the kubelet will not lower a limit below
  current usage) and resizes the Pod. A shrink below a growth the kubelet
  deferred cancels it.
  """
  def shrink(%{name: node_name} = node, urgent \\ false) do
    case lower_limit(node, urgent) do
      {:ok, limit} ->
        limit = node_name |> reclaim_cgroup(limit) |> settle_limit(node, limit)

        with :ok <- resize(node, limit) do
          Logger.info("sandboxes: shrank a node's carve-out", node: node_name, memory_bytes: limit)
          {:ok, limit}
        end

      :unchanged ->
        :unchanged
    end
  end

  defp lower_limit(%{name: node_name, elastic: elastic} = node, urgent) do
    fn ->
      lock(node_name)

      with %SandboxNode{pod_name: pod_name} = row <- Repo.get(SandboxNode, node_name),
           true <- pod_name == elastic.pod_name,
           row = at_least_floor(row, elastic.memory_floor_bytes),
           false <- (held?(row) or executing?(node)) and not urgent do
        reserved = reserved_bytes(node_name)

        needed =
          max(reserved + resume_room_bytes(node_name, urgent), reserved + burst_reach_bytes(node_name)) +
            @daemon_reserve_bytes

        target =
          needed
          |> round_up_to_step()
          |> max(elastic.memory_floor_bytes)
          |> max(warm_bytes(row, node))
          |> min(row.memory_limit_bytes)

        cond do
          target < row.memory_limit_bytes ->
            row |> SandboxNode.changeset(%{memory_limit_bytes: target}) |> Repo.update!()
            target

          (reported_limit(node) || 0) > row.memory_limit_bytes ->
            row.memory_limit_bytes

          true ->
            Repo.rollback(:unchanged)
        end
      else
        _not_shrinkable -> Repo.rollback(:unchanged)
      end
    end
    |> Repo.transaction()
    |> case do
      {:ok, limit} -> {:ok, limit}
      {:error, :unchanged} -> :unchanged
    end
  end

  defp at_least_floor(%SandboxNode{memory_limit_bytes: limit} = row, floor) when limit < floor,
    do: row |> SandboxNode.changeset(%{memory_limit_bytes: floor}) |> Repo.update!()

  defp at_least_floor(row, _floor), do: row

  # Agent sandboxes on the node that paused within the resume hold: most
  # resume for their session's next turn, so the carve-out keeps their
  # memory and CPU guarantee for them. A sandbox a placement paused for room
  # (`paused_for_room`) is not kept: its memory went to that placement.
  defp recently_paused(node_name) do
    Repo.all(
      from s in Sandbox,
        where: s.node_name == ^node_name and s.purpose == :agent and s.state == :paused,
        where: s.paused_at > ago(@resume_hold_seconds, "second"),
        where: is_nil(s.paused_for_room) or not s.paused_for_room
    )
  end

  # The memory the hold keeps for those sandboxes, taken for every placement
  # on the node except the resume of the one it is kept for (a node map
  # carries that sandbox's id as `:resuming`). Kept only in the shrink, the
  # room went to whatever came next: from 13:05 to 14:05 UTC on 2026-12-17,
  # 14 of 16 resumes that grew the carve-out (150 to 340 ms) followed another
  # create or resume on their node since their pause, against 8 of 22 that
  # did not grow. CI pressure takes it, as it does in the shrink, and so
  # does a placement that would otherwise be refused (a node map with
  # `:spend_hold`, `spend_held_room/3`).
  defp held_resume_bytes(%{name: node_name} = node) do
    if execution_daemon?(node) or Map.get(node, :spend_hold, false) or ci_reclaim?(node_name) do
      0
    else
      resuming = Map.get(node, :resuming)

      node_name
      |> recently_paused()
      |> Enum.reject(&(&1.id == resuming))
      |> Enum.map(&charge_bytes/1)
      |> Enum.sum()
    end
  end

  # Room kept for resumes: the sandboxes paused within the hold, and at
  # least one default shape while an agent sandbox runs on the node.
  defp resume_room_bytes(_node_name, true = _urgent), do: 0

  defp resume_room_bytes(node_name, false = _urgent) do
    held = node_name |> recently_paused() |> Enum.map(&charge_bytes/1) |> Enum.sum()
    if runs_agent_sandbox?(node_name), do: max(held, @resume_headroom_bytes), else: held
  end

  # What the running bursting guests on the node can reach past their
  # charge: their whole boot memory, since the daemon caps each VM's cgroup
  # (`memory.max`) at its share of the carve-out's headroom and a guest whose
  # balloon deflated touches memory past its last reported Pss. Never given
  # back, not even under CI pressure or reclaim: shrinking below it
  # OOM-killed busy 16 GiB guests in their own cgroup, 9 of 11 Linux
  # `firecracker exited: signal: killed` deaths from 2026-11-21 to
  # 2026-12-04 (production).
  defp burst_reach_bytes(node_name) do
    from(s in Sandbox,
      where:
        s.node_name == ^node_name and s.purpose == :agent and s.state in ^@charged_states and
          not is_nil(s.memory_limit_mb)
    )
    |> Repo.all()
    |> Enum.map(fn sandbox ->
      max(Sandbox.boot_memory_mb(sandbox) * @mib + @vm_overhead_bytes - charge_bytes(sandbox), 0)
    end)
    |> Enum.sum()
  end

  defp runs_agent_sandbox?(node_name) do
    Repo.exists?(
      from s in Sandbox,
        where: s.node_name == ^node_name and s.purpose == :agent and s.state in ^@charged_states
    )
  end

  defp held?(%SandboxNode{grown_at: nil}), do: false

  defp held?(%SandboxNode{grown_at: grown_at}) do
    DateTime.diff(DateTime.utc_now(), grown_at, :second) < @shrink_hold_seconds
  end

  # An execution daemon runs one VM per action, so what its VMs hold dips
  # between actions while a build still has more queued. Shrinking to that
  # dip makes the next VMs wait for a growth, and larger VMs wait longest. Its
  # carve-out holds for the shrink hold after the last VM placed on it, which
  # also outlasts the gap between a CI job's builds: shrinking within a minute
  # of a build's end made the next build's first actions wait for the
  # carve-out to grow back (production, November 2026). CI pressure
  # (`urgent`) still shrinks it at once.
  defp executing?(%{name: node_name} = node) do
    execution_daemon?(node) and
      Repo.exists?(
        from s in Sandbox,
          where:
            s.node_name == ^node_name and s.purpose == :remote_execution and
              s.inserted_at > ago(@shrink_hold_seconds, "second")
      )
  end

  defp reclaim_cgroup(node_name, limit) do
    target = max(limit - @shrink_reclaim_margin_bytes, 0)

    case Nodes.call(node_name, "reclaim", %{target_bytes: target}, timeout: 10_000) do
      {:ok, %{"used_bytes" => used}} when is_integer(used) ->
        {:ok, used}

      {:ok, _cgroup} ->
        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: could not reclaim a node's page cache before a shrink",
          node: node_name,
          reason: inspect(reason)
        )
    end
  end

  # What the cgroup still charges after the reclaim is guest memory the
  # kernel cannot drop without swap: a limit below it would OOM-kill a VM,
  # so the shrink stops above it, a margin up, as the reclaim itself does.
  defp settle_limit({:ok, used}, %{name: node_name, elastic: elastic}, limit)
       when used + @shrink_reclaim_margin_bytes > limit do
    raised = (used + @shrink_reclaim_margin_bytes) |> round_up_to_step() |> min(elastic.memory_ceiling_bytes)

    fn ->
      lock(node_name)

      case Repo.get(SandboxNode, node_name) do
        %SandboxNode{pod_name: pod_name, memory_limit_bytes: ^limit} = row when pod_name == elastic.pod_name ->
          row |> SandboxNode.changeset(%{memory_limit_bytes: max(raised, limit)}) |> Repo.update!()
          max(raised, limit)

        %SandboxNode{memory_limit_bytes: current} ->
          current

        nil ->
          limit
      end
    end
    |> Repo.transaction()
    |> case do
      {:ok, settled} ->
        if settled > limit,
          do:
            Logger.warning("sandboxes: kept a node's carve-out above what its guests still hold",
              node: node_name,
              bytes: used,
              memory_bytes: settled
            )

        settled
    end
  end

  defp settle_limit(_reclaim, _node, limit), do: limit

  @doc """
  Whether the node's daemon CPU request can be resized: its daemon names its
  Pod and reports a CPU floor, and the CPU ceiling (the server's, else the
  one the daemon reports) is above it.
  """
  def cpu_elastic?(%{elastic: %{pod_name: pod_name, cpu_floor_milli: floor}} = node)
      when is_binary(pod_name) and pod_name != "" and is_integer(floor) and floor > 0 do
    case cpu_ceiling_milli(node) do
      ceiling when is_integer(ceiling) -> ceiling > floor
      nil -> false
    end
  end

  def cpu_elastic?(_node), do: false

  # The server's own ceiling (`Environment.sandbox_cpu_ceiling_milli/0`,
  # from the chart) wins over the one the daemon reports, so raising it rolls
  # only the server: a daemon restart pauses every sandbox on its node.
  # A remote execution worker keeps its own: its ceiling is its slots', not
  # an agent sandbox daemon's.
  defp cpu_ceiling_milli(%{elastic: elastic} = node) do
    if execution_daemon?(node),
      do: Map.get(elastic, :cpu_ceiling_milli),
      else: Environment.sandbox_cpu_ceiling_milli() || Map.get(elastic, :cpu_ceiling_milli)
  end

  @doc "Moves every connected node's daemon CPU request to its sandboxes' guarantee (`sync_cpu/1`)."
  def sync_cpus do
    Nodes.connected_nodes()
    |> Enum.filter(&cpu_elastic?/1)
    |> Enum.map(&{&1.name, sync_cpu(&1)})
  end

  @doc """
  Moves the node's daemon CPU request to its floor plus the guaranteed CPU
  (`Sandbox.guaranteed_cpu_milli/1`) of the agent sandboxes it charges, up to its
  ceiling. Guests have no CPU limit; the request keeps that much of the
  node's CPU out of exclusive-CPU runners and weighs the guests against the
  shared pool's other Pods when it is contended.

  A shrink always goes ahead. A growth goes, from the CPU the kubelet has
  allocated the daemon, into CPU the runners-controller's fresh grant
  reports no Pod requests or idle warm runners hold, the way a memory
  growth takes their memory: the kubelet defers the part idle runners hold
  until the controller retires them, and runners with a job are never
  touched. A deferred resize holds up the Pod's memory growths with it, so
  a request the next grant cannot fund (a runner claimed a job first) is
  lowered to what fits. A node without a grant row is not shared with CI
  and grows freely. What does not fit now is retried on the next sync, run
  on every grant (`reconcile_allocation/1`) and every minute; a request is
  only cached once the kubelet has applied it.
  """
  def sync_cpu(%{name: node_name} = node) do
    if cpu_elastic?(node), do: timed(node_name, :cpu, fn -> do_sync_cpu(node) end), else: :unchanged
  end

  defp do_sync_cpu(%{name: node_name, elastic: %{pod_name: pod_name}} = node) do
    fn ->
      lock(node_name)
      desired = desired_cpu_milli(node)
      cache_key = ["sandbox_daemon_cpu", node_name, pod_name]

      if KeyValueStore.get(cache_key) == desired,
        do: :unchanged,
        else: resize_cpu(node, desired, cache_key)
    end
    |> Repo.transaction()
    |> case do
      {:ok, result} ->
        result

      {:error, reason} ->
        Logger.warning("sandboxes: resizing a node's daemon CPU request failed",
          node: node_name,
          pod: pod_name,
          reason: inspect(reason)
        )

        {:error, :resize_failed}
    end
  end

  # Under the node's lock, like a memory resize, so a delayed write cannot
  # overwrite a newer one; the PATCH is fenced at the Pod version it read.
  defp resize_cpu(%{name: node_name, elastic: %{pod_name: pod_name}} = node, desired, cache_key) do
    room = cpu_room(Repo.get(SandboxNode, node_name), node)

    case KubernetesClient.resize_sandbox_daemon_cpu(
           Environment.sandboxes_namespace(),
           pod_name,
           &cpu_target(desired, &1, room)
         ) do
      {:ok, milli, applied?} ->
        # A request the kubelet has not applied yet drops the cached one:
        # a later sync back to that value would otherwise read as unchanged
        # and leave the pending request in place until the cache expired,
        # as when a reserved host takes a worker's warm slots away.
        if applied?,
          do: KeyValueStore.put(cache_key, milli, ttl: @cpu_request_cache_ttl),
          else: KeyValueStore.invalidate(cache_key)

        {:ok, milli}

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  # A remote execution worker's request is the larger of its warm slots' CPU
  # (`warm_cpu_milli/2`: the fleet-wide floor's CPU is held only on the
  # workers the compute allocator packed it onto) and the guarantees of the
  # VMs placed on it plus its share of those waiting for room, never below
  # its floor. Placement only fits a VM in the cores the worker may run on
  # (`execution_cpu_room_milli/1`), which exclusive-CPU runners take whole,
  # so without asking for the waiting VMs' CPU a burst never took a core
  # back from idle warm runners: the kubelet defers the part they hold and
  # the runners controller retires them, as for agent sandboxes. A revoked
  # grant stops growth (`cpu_target/3`). Its VMs still burst into idle cores.
  #
  # Elsewhere a recently paused sandbox keeps its guarantee, like its memory
  # (`recently_paused/1`), unless CI is reclaiming the node.
  defp desired_cpu_milli(%{name: node_name, elastic: %{cpu_floor_milli: floor}} = node) do
    if execution_daemon?(node) do
      SandboxNode
      |> Repo.get(node_name)
      |> warm_cpu_milli(node)
      |> max(placed_cpu_milli(node_name) + waiting_execution_cpu_share())
      |> max(floor)
      |> min(cpu_ceiling_milli(node))
    else
      held = if ci_reclaim?(node_name), do: [], else: recently_paused(node_name)
      min(floor + guaranteed_cpu_milli(node_name, held), cpu_ceiling_milli(node))
    end
  end

  # The guarantees of the remote execution VMs waiting for a worker, split
  # evenly across the connected workers and rounded up to a 2 vCPU slot, so
  # a burst asks every host for a share instead of each for all of it, and
  # the request moves a slot at a time rather than with every VM.
  defp waiting_execution_cpu_share do
    workers = Enum.count(Nodes.connected_nodes(), &execution_daemon?/1)

    waiting =
      Repo.one(
        from s in Sandbox,
          where:
            s.purpose == :remote_execution and is_nil(s.node_name) and s.state in ^@charged_states and
              s.execution_lease_expires_at > ^DateTime.utc_now(),
          select: coalesce(sum(coalesce(s.guaranteed_cpu_milli, s.vcpus * 1000)), 0)
      )

    if workers > 0 and waiting > 0 do
      share = div(waiting + workers - 1, workers)
      div(share + @execution_slot_cpu_milli - 1, @execution_slot_cpu_milli) * @execution_slot_cpu_milli
    else
      0
    end
  end

  defp guaranteed_cpu_milli(node_name, held) do
    from(s in Sandbox, where: s.node_name == ^node_name and s.purpose == :agent and s.state in ^@charged_states)
    |> Repo.all()
    |> Enum.concat(held)
    |> Enum.map(&Sandbox.guaranteed_cpu_milli/1)
    |> Enum.sum()
  end

  @doc """
  Whether the node can hold the sandbox's guarantee. A Linux sandbox needs,
  on a node whose daemon runs each VM in its own cgroup (hello
  `cpu_guarantees`) and can resize its CPU request, room for its guarantee
  under the daemon's CPU ceiling and, on a node shared with CI, that much
  CPU no other Pod requests or idle warm runners hold in the fresh grant, so
  `sync_cpu/1` can raise the request. A node without both, or whose controller reports no
  free CPU, still takes sandboxes guaranteed only their memory's CPU, as
  before guarantees were held, but not a picked guarantee. macOS sandboxes and
  remote execution VMs are placed on their shape. Run under the node's lock
  when placing, like the disk check.
  """
  def cpu_room?(node, sandbox) do
    cond do
      not Sandbox.burst?(sandbox) ->
        true

      Map.get(node, :cpu_guarantees) == true and cpu_elastic?(node) ->
        guarantee = Sandbox.guaranteed_cpu_milli(sandbox)

        node.elastic.cpu_floor_milli + guaranteed_cpu_milli(node.name, []) + guarantee <= cpu_ceiling_milli(node) and
          case cpu_room(Repo.get(SandboxNode, node.name), node) do
            :unbounded -> true
            :unreported -> not Sandbox.picked_guarantee?(sandbox)
            room -> guarantee <= room
          end

      true ->
        not Sandbox.picked_guarantee?(sandbox)
    end
  end

  defp cpu_target(desired, current, _room) when desired <= current, do: desired
  defp cpu_target(desired, _current, :unbounded), do: desired
  defp cpu_target(_desired, current, :unreported), do: current
  defp cpu_target(desired, current, room), do: min(desired, current + room)

  defp cpu_room(nil, _node), do: :unbounded
  # A controller from before grants reported free CPU.
  defp cpu_room(%SandboxNode{allocation_cpu_free_milli: nil}, _node), do: :unreported

  defp cpu_room(
         %SandboxNode{
           pod_name: pod,
           allocation_reclaim: false,
           allocation_observed_at: %DateTime{} = at,
           allocation_cpu_free_milli: free,
           allocation_cpu_reclaimable_milli: reclaimable
         },
         %{elastic: %{pod_name: pod}}
       )
       when is_integer(free) do
    if fresh_allocation?(at), do: free + (reclaimable || 0), else: 0
  end

  defp cpu_room(%SandboxNode{}, _node), do: 0

  defp wait_ms(:grow_wait_ms),
    do: :tuist |> Application.get_env(__MODULE__, []) |> Keyword.get(:grow_wait_ms, @grow_wait_ms)

  defp wait_ms(:resume_deferral_wait_ms) do
    :tuist
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:resume_deferral_wait_ms, @resume_deferral_wait_ms)
  end

  defp wait_ms(:admission_grow_wait_ms) do
    :tuist |> Application.get_env(__MODULE__, []) |> Keyword.get(:admission_grow_wait_ms, @admission_grow_wait_ms)
  end

  defp round_up_to_step(bytes), do: div(bytes + @carve_out_step_bytes - 1, @carve_out_step_bytes) * @carve_out_step_bytes

  defp growable(nodes, charge) do
    nodes
    |> Enum.filter(&elastic?/1)
    |> Enum.map(&{&1, reserved_bytes(&1.name) + held_resume_bytes(&1)})
    |> Enum.filter(fn {node, reserved} ->
      node.elastic.memory_ceiling_bytes - @daemon_reserve_bytes - reserved >= charge and
        allocation_allows?(node, round_up_to_step(reserved + charge + @daemon_reserve_bytes))
    end)
    |> Enum.sort_by(fn {node, _room} ->
      row = Repo.get(SandboxNode, node.name)
      {-(row.allocation_free_bytes || 0), -(row.allocation_memory_bytes || 0), node.name}
    end)
    |> Enum.map(fn {node, _room} -> node end)
  end

  defp reclaim_and_reserve(node, charge, reserve) do
    with :ok <- reclaim(node, charge),
         :ok <- reserve.(node) do
      :ok
    else
      {:error, reason} -> {:error, reason}
      _no_room -> {:error, :no_capacity}
    end
  end

  # Memory and room on the filesystem for the sandbox's next pause; a
  # resume also takes its disk ceiling back (`resume_disk_room?/2`).
  defp memory_room?(node, sandbox) do
    allocation_allows?(node, reserved_bytes(node.name) + charge_bytes(sandbox) + @daemon_reserve_bytes) and
      disk_space?(node, sandbox) and
      case free_bytes(node) do
        :unbounded -> true
        free -> free + reclaimable_bytes(node.name) >= charge_bytes(sandbox)
      end
  end

  # Execution placements of a burst would all rank the same node first and
  # queue on its lock, each holding a pooled connection: on 2026-12-02 a cold
  # Kura build's placements took 194 ms on average with six at a time and
  # 503 ms with twelve. So a placement skips a node another placement holds
  # and takes the next one with room, and waits for the held nodes, best
  # first, only when no free one takes it.
  defp place_spread(ranked, reserve) do
    {placed, held} =
      Enum.reduce_while(ranked, {nil, []}, fn node, {nil, held} ->
        case reserve.(node, :try) do
          :ok -> {:halt, {node, held}}
          :locked -> {:cont, {nil, [node | held]}}
          _refused -> {:cont, {nil, held}}
        end
      end)

    placed || held |> Enum.reverse() |> Enum.find(&(reserve.(&1, :wait) == :ok))
  end

  # Ranking cannot change a singleton; reserve/4 still checks its capacity under
  # the node lock before writing the placement.
  defp rank([]), do: []
  defp rank([node]), do: [node]

  # Execution VMs go where the most CPU is free, then the most memory. On a
  # shared host, exclusive-CPU runners keep their cores to themselves and
  # the guests share the rest, so a host whose runners took most of its
  # cores runs an action two to three times slower than an idle one
  # (production, November 2026). A host the runners controller asks to
  # avoid (`avoided?/1`) goes last whatever its room.
  defp rank(nodes) do
    nodes
    |> Enum.map(fn node ->
      free = free_bytes(node)
      {node, {not avoided?(node.name), execution_cpu_room(node), if(free == :unbounded, do: :infinity, else: free)}}
    end)
    |> Enum.sort_by(fn {_node, room} -> room end, :desc)
    |> Enum.map(fn {node, _room} -> node end)
  end

  # Millicores no Pod requests and no execution VM on the daemon uses. The
  # grant counts what Pods request, the worker's included, and that request
  # does not grow with its guests, so their vCPUs come off it; the CPU it
  # holds for its warm slots is its VMs' and counts as room. An idle warm
  # runner's CPU is not counted: its cores stay exclusive until it is
  # retired. A shared host without a fresh grant counts as having none; a
  # dedicated host has its own cores.
  defp execution_cpu_room(%{name: node_name} = node) do
    available =
      if elastic?(node) do
        case Repo.get(SandboxNode, node_name) do
          %SandboxNode{
            allocation_reclaim: false,
            allocation_observed_at: %DateTime{} = at,
            allocation_cpu_free_milli: free,
            allocation_warm_cpu_milli: warm
          }
          when is_integer(free) ->
            if fresh_allocation?(at), do: free + (warm || 0), else: 0

          _no_fresh_grant ->
            0
        end
      else
        node.capacity.cpus * 1000
      end

    available - placed_cpu_milli(node_name)
  end

  # A bursting VM counts its guarantee, not the vCPUs it boots with.
  defp placed_cpu_milli(node_name) do
    Repo.one(
      from s in Sandbox,
        where: s.node_name == ^node_name and s.state != :deleted,
        select: coalesce(sum(coalesce(s.guaranteed_cpu_milli, s.vcpus * 1000)), 0)
    )
  end

  # Agent sandboxes are packed onto the nodes that already run the most of
  # them, ties going to the node whose grant has the most CPU no runner
  # requests. Mostly idle sandboxes burst into each other's idle cores
  # rather than beside CI jobs that keep theirs busy, and the nodes left
  # whole take runners without a daemon carving them up. A node the runners
  # controller asks to avoid (`avoided?/1`) goes last, so its room, a
  # reclaim and a growth there are each tried only after every other node's.
  # Whether a node fits is still decided under its lock when reserving.
  defp pack(nodes) do
    Enum.sort_by(nodes, fn %{name: node_name} ->
      {avoided, cpu_free} =
        case Repo.get(SandboxNode, node_name) do
          %SandboxNode{allocation_cpu_free_milli: free} = row when is_integer(free) -> {avoided_grant?(row), free}
          row -> {avoided_grant?(row), 0}
        end

      {avoided, -reserved_bytes(node_name), -cpu_free, node_name}
    end)
  end

  @doc """
  Whether the node's fresh grant asks for new sandboxes and remote execution
  VMs to go elsewhere: the runners controller keeps the host whole for a
  protected warm floor whose runner needs nearly all of it. Placement still
  uses the node when no other can take the work, so this never refuses one.
  """
  def avoided?(node_name) when is_binary(node_name), do: node_name |> then(&Repo.get(SandboxNode, &1)) |> avoided_grant?()

  defp avoided_grant?(%SandboxNode{allocation_avoid: true, allocation_observed_at: %DateTime{} = at}),
    do: fresh_allocation?(at)

  defp avoided_grant?(_row), do: false

  defp most_reclaimable(nodes, charge) do
    nodes
    |> Enum.map(fn node -> {node, headroom(node)} end)
    |> Enum.filter(fn {_node, headroom} -> headroom >= charge end)
    |> Enum.max_by(fn {node, headroom} -> {not avoided?(node.name), headroom} end, fn -> nil end)
    |> case do
      {node, _headroom} -> {:ok, node}
      nil -> {:error, :no_capacity}
    end
  end

  defp headroom(node) do
    case free_bytes(node) do
      :unbounded ->
        :infinity

      free ->
        free +
          (node.name |> settled_reclaimable(@room_reclaim_idle_seconds) |> Enum.map(&charge_bytes/1) |> Enum.sum())
    end
  end

  # `disk_fits` runs under the node's lock too, so two placements racing
  # for the last of a node's disk budget see each other's rows. Without
  # `grant?`, memory the Pod holds is used whatever the grant says.
  defp reserve(node, charge, apply, disk_fits, grant? \\ true, lock \\ :wait) do
    fn ->
      take_lock(node.name, lock)
      reserved = reserved_bytes(node.name) + held_resume_bytes(node)

      if memory_fits?(node, reserved, charge) and
           (not grant? or allocation_allows?(node, reserved + charge + @daemon_reserve_bytes)) and
           disk_fits.(), do: apply.(), else: Repo.rollback(:no_capacity)
    end
    |> Repo.transaction()
    |> case do
      {:ok, _applied} -> :ok
      {:error, :no_capacity} -> :no_capacity
      {:error, :locked} -> :locked
      {:error, reason} -> {:error, reason}
    end
  end

  defp memory_fits?(node, reserved, charge) do
    case memory_budget_bytes(node) do
      :unbounded -> true
      budget -> budget - reserved >= charge
    end
  end

  defp take_lock(node_name, :wait), do: lock(node_name)
  defp take_lock(node_name, :try), do: try_lock(node_name) || Repo.rollback(:locked)

  defp try_lock(node_name) do
    %{rows: [[locked?]]} =
      Repo.query!("SELECT pg_try_advisory_xact_lock($1::integer, hashtext($2))", [
        @advisory_lock_namespace,
        host_name(node_name)
      ])

    locked?
  end

  defp lock(node_name) do
    Repo.query!("SELECT pg_advisory_xact_lock($1::integer, hashtext($2))", [
      @advisory_lock_namespace,
      host_name(node_name)
    ])
  end

  defp reclaim(node, charge, candidates \\ nil) do
    needed =
      case free_bytes(node) do
        :unbounded -> 0
        free -> charge - free
      end

    freed =
      Enum.reduce_while(candidates || reclaimable(node.name), 0, fn sandbox, freed ->
        if freed >= needed do
          {:halt, freed}
        else
          {:cont, freed + reclaim_one(node, sandbox)}
        end
      end)

    if freed >= needed, do: :ok, else: {:error, :no_capacity}
  end

  # The reclaim may run under the lock of the sandbox it makes room for,
  # so it never waits on another sandbox's lock: one that is busy is not
  # idle anyway.
  defp reclaim_one(node, sandbox) do
    case Sandboxes.pause_idle(sandbox.id, wait: false) do
      {:ok, %Sandbox{state: :paused} = paused} ->
        # Its memory is what this placement paused it for, so the room held
        # for recent pauses (`held_resume_bytes/1`) leaves it out. The epoch
        # keeps a later pause or resume from being marked.
        Repo.update_all(
          from(s in Sandbox,
            where: s.id == ^paused.id and s.state == :paused and s.residency_epoch == ^paused.residency_epoch
          ),
          set: [paused_for_room: true]
        )

        Logger.info("sandboxes: paused an idle sandbox to make room",
          sandbox_id: sandbox.id,
          node: node.name,
          freed_bytes: charge_bytes(sandbox)
        )

        charge_bytes(sandbox)

      {:ok, _skipped} ->
        0

      {:error, :locked} ->
        0

      {:error, reason} ->
        Logger.warning("sandboxes: could not pause an idle sandbox for room",
          sandbox_id: sandbox.id,
          node: node.name,
          reason: inspect(reason)
        )

        0
    end
  end

  # A failed delete leaves an error row with its deletion request intact.
  # Neither host type may reserve it while the delete waits for a retry.
  def reservation_query(%Sandbox{id: id}) do
    from(s in Sandbox, where: s.id == ^id and s.state != :deleted and is_nil(s.delete_requested_at))
  end

  defp set_node(sandbox, node_name) do
    case Repo.update_all(reservation_query(sandbox), set: [node_name: node_name, updated_at: DateTime.utc_now(:second)]) do
      {1, _} -> :ok
      {0, _} -> Repo.rollback(:deleted)
    end
  end

  # Housekeeping resumes (refreshing a checkpoint before archiving) pass
  # `quota?: false`: they pause again right after, and refusing them at the
  # account limit left accounts that sat at their limit unable to archive.
  # A resume makes a cached sandbox's archive stale (`Archives.cached?/1`):
  # the guest writes past it, so `Archives.run/0` deletes it.
  defp mark_resuming(sandbox, false) do
    sandbox |> Sandbox.update_changeset(%{state: :resuming, archive_cached_epoch: nil}) |> Repo.update!()
  end

  defp mark_resuming(sandbox, true) do
    case Concurrency.admit(sandbox.account_id, sandbox, fn ->
           sandbox |> Sandbox.update_changeset(%{state: :resuming, archive_cached_epoch: nil}) |> Repo.update()
         end) do
      {:ok, resumed} -> resumed
      {:error, reason} -> Repo.rollback(reason)
    end
  end
end
