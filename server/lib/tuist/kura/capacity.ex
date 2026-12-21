defmodule Tuist.Kura.Capacity do
  @moduledoc """
  How full a Kura region is, read from the cluster.

  Admission is not decided here. Every cache pod requests its claim's worth of
  the region's disk resource (`ephemeral-storage` or `tuist.dev/kura-disk`), so the scheduler bin-packs instances against each node's
  disk and simply declines to place one that does not fit. That is exact, per
  node, and cannot drift from what the cluster actually holds -- which a
  forecast built from a quota table in this repo did, by a factor of about
  three, until it was replaced by this.

  Three questions are left that the scheduler cannot answer, and all three are
  answered from the numbers it places against rather than from a table:

    * whether the region as a whole is tight enough that Air's inactivity
      window should shorten from 90 complete days to 60, so archival starts
      making room while admission still admits (`under_pressure?/1`). A
      region-level reading of the headroom admission refuses against, which
      stops fitting a new enterprise instance before it stops fitting a
      smaller one.
    * whether the region has room for one more instance of a plan at all
      (`room_for?/2`), so first placement can choose a sibling region that has
      instead of leaving the instance Pending in one that does not. A per-node
      reading over every resource the pod requests, because the scheduler
      declines per node and the resource that binds differs by region, and the
      region-level headroom `Tuist.Kura.Admission` creates instances against.
    * whether a particular instance can be placed, or grown from where it
      is (`placeable?/2`), so admission refuses a claim the scheduler will not
      be able to honour rather than leaving a replica Pending and its rolling
      rebuild stalled. Per node again, replaying the rebuild one replica at a
      time, each handing back what it holds before its replacement is placed.

  Reservations rather than live usage on purpose. A freshly provisioned
  instance holds almost nothing and fills over days, so a region full of new
  instances reads as empty right up to the moment they all fill at once. What
  the region has promised is the thing that has to fit.

  A region whose nodes cannot be read is unknown: pressure archival never runs,
  so the 90-day target holds, and placement chooses as it did before there was
  a reading. The scheduler still refuses to overfill a node in the meantime,
  because that has never depended on this module.
  """

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.KeyValueStore
  alias Tuist.Kubernetes.Client
  alias Tuist.Kubernetes.Quantity
  alias Tuist.Kura.AccountPolicies
  alias Tuist.Kura.Admission
  alias Tuist.Kura.Identity
  alias Tuist.Kura.PlacerClaims
  alias Tuist.Kura.Regions
  alias Tuist.Kura.Server
  alias Tuist.Repo

  @gib 1024 * 1024 * 1024

  # Share of a region's allocatable disk its instances may reserve. Admission
  # refuses past it, and pressure engages once what is left under it can no
  # longer take a new enterprise instance. Allocatable already excludes the
  # managed kubelet's 10% nodefs reserve. Keeping another 10% leaves about 19%
  # of physical capacity outside cache claims, above its 15% imagefs eviction
  # threshold. This is still reservation-based admission, not disk overcommit.
  @pressure_fraction 0.90

  # Replicas an instance runs when its region declares none, matching the
  # kura-controller's own default. Guessing lower would understate what an
  # instance reserves, which is the direction that overcommits.
  @default_replicas 3

  # Reserved by an instance whose region declares no claim size, matching the
  # controller's own fallback.
  @default_claim_gib 200

  @namespace "kura"
  # An operator is waiting on these reads, so they are bounded rather than left
  # on Req's defaults.
  @read_timeout to_timeout(second: 5)
  @node_local_topology_keys ["kubernetes.io/hostname", "topology.kura-volumes.tuist.dev/node"]
  @managed_by_selector "app.kubernetes.io/managed-by=kura-controller"

  # What the controller requests for a cache pod it has never observed: the
  # CPU cold start (`cpuColdStartMilli` in the kura-controller's
  # cpu_autosize.go), and the default memory profile where the region does not
  # size per plan (`defaultResources`). The CPU request is sized from observed
  # usage after that, so what a new instance asks the scheduler for is the
  # cold start, not what it will settle at.
  @pod_cpu_millicores 100
  @default_memory_floor_mib 2048
  @default_memory_ceiling_mib 4096
  @mib 1024 * 1024

  # Every resource a cache pod is scheduled against. The two extended resources
  # are requested only where the region bin-packs them. `pods` is the node's
  # pod slots, which the scheduler fits against like any other resource and
  # every pod takes one of.
  @cpu "cpu"
  @memory "memory"
  @ephemeral_storage "ephemeral-storage"
  @memory_ceiling "tuist.dev/memory-ceiling-mib"
  @egress "tuist.dev/egress-mbps"
  @pods "pods"
  @kura_disk "tuist.dev/kura-disk"
  @thin_extent_bytes 64 * 1024 * 1024
  @thin_ready_label "tuist.dev/kura-thin-ready"
  @scheduled_resources [@cpu, @memory, @ephemeral_storage, @kura_disk, @memory_ceiling, @egress, @pods]

  @doc """
  Bytes of disk one instance reserves, across every replica.

  An instance selected for thin volumes (`Regions.thin_volumes?/2`) reserves
  `thin_reservation_bytes/1` of its claim per replica on `tuist.dev/kura-disk`,
  which is what the kura-controller requests for it.
  """
  def resident_bytes(%Regions{} = region, %Server{} = server) do
    if thin_volumes?(region, server),
      do: thin_reservation_bytes(instance_claim_bytes(region, server)) * replicas(region),
      else: resident_gib(region, server) * @gib
  end

  @doc """
  Gibibytes of the region's disk one instance reserves.

  Every replica requests the instance's claim size, and the bare-metal regions
  co-locate an account's replicas on one box, so two replicas reserve two
  claims on the same disk. The claim is a property of the instance, sized from
  its account's plan where the region asks for that, so an Air instance
  reserves less than an Enterprise one and the two cannot be counted with a
  single per-region figure. The replica count stays a property of the region.
  An instance that carries no claim of its own falls back to what its region
  declares. A thin instance's reservation is rounded up to whole gibibytes.
  """
  def resident_gib(%Regions{} = region, %Server{} = server) do
    if thin_volumes?(region, server),
      do: div(resident_bytes(region, server) + @gib - 1, @gib),
      else: claim_gib(region, server) * replicas(region)
  end

  @doc """
  Bytes of `tuist.dev/kura-disk` one thin replica with a claim of `claim_bytes`
  reserves: the whole virtual device, cache ceiling plus workspace and
  metadata, rounded to the pool's 64 MiB extents. Mirrors `diskReservation` in
  `infra/kura-controller/controllers/disk_resource.go`, which mirrors the CSI's
  `ThinVirtualBytes`.
  """
  def thin_reservation_bytes(claim_bytes) when is_integer(claim_bytes) and claim_bytes > 0 do
    cache = div(claim_bytes + @mib - 1, @mib) * @mib
    size = cache + 2 * @gib + 288 * @mib + div(cache + 19, 20)
    div(size + @thin_extent_bytes - 1, @thin_extent_bytes) * @thin_extent_bytes
  end

  defp thin_volumes?(region, %Server{account: %Account{} = account}), do: Regions.thin_volumes?(region, account)

  defp thin_volumes?(region, %Server{account_id: account_id}) when is_integer(account_id),
    do: Regions.thin_volumes?(region, %Account{id: account_id})

  defp thin_volumes?(_region, %Server{}), do: false

  defp claim_gib(%Regions{} = region, %Server{} = server), do: div(instance_claim_bytes(region, server), @gib)

  # Through the same quantity parser the node and pod readings use, not a
  # Gi-only one. A claim is persisted in any unit Kubernetes accepts, and one
  # written as `1Ti` renders correctly on the manifest while a narrower parser
  # reads it as unparseable and silently substitutes the region's claim — an
  # instance counted at a fraction of what it reserves, in the direction that
  # overcommits.
  defp instance_claim_bytes(%Regions{} = region, %Server{storage_claim_size: size}) when is_binary(size) do
    case parse_quantity(size) do
      bytes when is_integer(bytes) and bytes > 0 -> bytes
      _ -> claim_gib(region) * @gib
    end
  end

  # A region that sizes per plan declares no claim of its own, so an instance
  # carrying none is read the way the manifest renders it rather than at the
  # controller's 200Gi fallback, which would overstate it by an order of
  # magnitude. The archival loop preloads the account this reads.
  defp instance_claim_bytes(%Regions{} = region, %Server{account: %Account{} = account}) do
    if Regions.storage_governed?(region) do
      case parse_quantity(Regions.storage_profile(AccountPolicies.sizing_plan(account)).claim_size) do
        bytes when is_integer(bytes) and bytes > 0 -> bytes
        _ -> claim_gib(region) * @gib
      end
    else
      claim_gib(region) * @gib
    end
  end

  defp instance_claim_bytes(%Regions{} = region, %Server{}), do: claim_gib(region) * @gib

  defp claim_gib(%Regions{provisioner_config: %{storage_size: size}}) when is_binary(size) do
    case parse_quantity(size) do
      bytes when is_integer(bytes) and bytes > 0 -> div(bytes, @gib)
      _ -> @default_claim_gib
    end
  end

  defp claim_gib(%Regions{}), do: @default_claim_gib

  defp replicas(%Regions{provisioner_config: %{replicas: replicas}}) when is_integer(replicas) and replicas > 0,
    do: replicas

  defp replicas(%Regions{}), do: @default_replicas

  @doc """
  Allocatable disk across the region's Ready nodes, in gibibytes, or `nil`
  when it cannot be read.
  """
  def allocatable_gib(region_id) do
    KeyValueStore.get_or_update(
      [__MODULE__, "allocatable_gib", region_id],
      [ttl: to_timeout(minute: 1), locking: true],
      fn -> measure_allocatable_gib(region_id) end
    )
  end

  # Summed from the nodes themselves rather than from a machine count times an
  # assumed size per machine: the regions do not run the same hardware, and an
  # assumed figure is wrong in whichever direction the real boxes differ.
  defp measure_allocatable_gib(region_id) do
    with {:ok, region} <- Regions.fetch(region_id),
         selector when is_binary(selector) <- Regions.node_label_selector(region),
         {:ok, %{"items" => items}} <- Client.list_nodes(selector) do
      items
      |> Enum.filter(&ready?/1)
      |> Enum.flat_map(fn node -> Enum.map(region_disks(region), &allocatable_bytes(node, &1)) end)
      |> Enum.sum()
      |> to_gib()
    else
      _ -> nil
    end
  end

  defp to_gib(0), do: nil
  defp to_gib(bytes), do: trunc(bytes / @gib)

  @doc """
  The egress budget, in Mbit/s, that the region's smallest Ready box advertises
  as `tuist.dev/egress-mbps`, or `nil` when no node advertises one or the
  cluster cannot be read.

  The *smallest*, not the sum and not the largest: this is the number a single
  tenant's floor and ceiling have to fit inside, and a pod lands on one box
  without anybody knowing which in advance. A region can hold boxes of different
  sizes (the budget is declared per machine, as its NIC ceiling minus headroom),
  so the only figure that holds wherever the pod lands is the smallest one on
  offer.

  This is the *only* real bound on a per-account egress override. A region's own
  floor/ceiling pair is a default sized for the fleet, not a statement about what
  the hardware can do, so it must never be used in this number's place.
  """
  def egress_budget_mbps(region_id) do
    cached([__MODULE__, "egress_budget_mbps", region_id], fn -> measure_egress_budget_mbps(region_id) end)
  end

  defp measure_egress_budget_mbps(region_id) do
    with {:ok, region} <- Regions.fetch(region_id),
         selector when is_binary(selector) <- Regions.node_label_selector(region),
         {:ok, %{"items" => items}} <- Client.list_nodes(selector) do
      items
      |> Enum.filter(&ready?/1)
      |> Enum.map(&egress_mbps/1)
      |> Enum.reject(&is_nil/1)
      |> case do
        [] -> nil
        budgets -> Enum.min(budgets)
      end
    else
      _ -> nil
    end
  end

  @doc """
  How much egress the box `account_handle`'s instances in `region_id` sit on can
  hold for that account, and across how many replicas — or `nil` when it has
  none placed there yet, where nothing pins it and `egress_budget_mbps/1` is the
  whole answer.

      %{node:, allocatable_mbps:, available_mbps:, replicas:, boxes:}

  `available_mbps` is the box less what *other* tenants reserve on it: a rollout
  hands each replica's own reservation in before asking for its replacement, so
  the account is not charged for what it already holds.

  Every replica reserves the floor, and the rollout replaces them one at a time,
  releasing the old value at each step. On the last step the old values are all
  gone, which is what a raise has to fit:

      replicas x floor <= allocatable - other tenants

  Nothing here reads what the replicas hold now. An account mid-rollout holds
  different values on different replicas, so a bound written in terms of them
  answers differently depending on when it is asked.

  Read from the boxes the account is on rather than from the region, whose other
  boxes cannot take the pod however much room they have. Normally that is one
  box; where an account straddles two, the one that can hold the smallest floor
  binds.

  Never read on the reconcile path: the manifest resolves an override from the
  database alone, so a cluster that cannot be read costs an operator a bound on
  the form, never an instance its limits.
  """
  def egress_headroom(region_id, account_handle) when is_binary(account_handle) do
    cached([__MODULE__, "egress_headroom", region_id, account_handle], fn ->
      measure_egress_headroom(region_id, account_handle)
    end)
  end

  # Two departures from how the disk readings above are cached, both about a
  # measurement that talks to the apiserver more than once:
  #
  # Unlocked, because `locking: true` runs the function inside a Cachex
  # transaction and Cachex serialises those through one process — a slow
  # apiserver would park every other locked cache read on the server behind this
  # one. Two renders measuring the same box at once is harmless.
  #
  # Wrapped, because Cachex stores a bare `nil` and reads it back as a miss, so
  # an unreadable box would be re-measured on every render and every save. The
  # tuple makes "nothing to report" a cached answer.
  defp cached(key, measure) do
    {:ok, value} =
      KeyValueStore.get_or_update(key, [ttl: to_timeout(minute: 1), locking: false], fn -> {:ok, measure.()} end)

    value
  end

  @doc """
  The highest floor a box can hold for an account, from its headroom, or `nil`
  without a reading.

  One place, because the form refuses against it, labels the column with it and
  sets the input's `max` from it — and because it is what decides which of an
  account's boxes binds.
  """
  def max_floor_mbps(%{available_mbps: available, replicas: replicas}) when replicas > 0 do
    div(available, replicas)
  end

  def max_floor_mbps(_headroom), do: nil

  defp measure_egress_headroom(region_id, account_handle) do
    with {:ok, pods} <- Client.list_pods(@namespace, account_selector(region_id, account_handle), timeout: @read_timeout),
         # Terminal pods are excluded from a box's reserved total by the field
         # selector below, so counting one here would add back a reservation
         # nobody holds and report the box as roomier than it is.
         [_ | _] = placed <- Enum.filter(pods, &(pod_node_name(&1) && not terminal?(&1))),
         [_ | _] = boxes <- measure_boxes(placed, region_id),
         false <- Enum.any?(boxes, &is_nil/1) do
      # By what each box can hold per replica, not by what it has left: an
      # account placed unevenly reserves a different number of replicas on each,
      # and the bound is the smallest floor any of them can take.
      boxes
      |> Enum.min_by(&(max_floor_mbps(&1) || 0))
      # How many boxes the account sits on, so the form can say why a bound is
      # lower than the box it names would suggest.
      |> Map.put(:boxes, length(boxes))
    else
      _ -> nil
    end
  end

  # Usually one box: the controller's podAffinity co-locates an account's
  # replicas and their volumes keep them there. It is only preferred, though --
  # required would deadlock the first replica -- so a box that cannot fit the
  # second leaves the account straddling two, and pinned that way. Each box
  # rebuilds its own replicas, so each is measured and the tightest binds.
  defp measure_boxes(placed, region_id) do
    placed
    |> Enum.group_by(&pod_node_name/1)
    |> Enum.map(&measure_box(&1, region_id, length(placed)))
  end

  defp measure_box({node, on_box}, region_id, placed_count) do
    with {:ok, node_body} <- Client.get_node(node, timeout: @read_timeout),
         allocatable when is_integer(allocatable) <- egress_mbps(node_body),
         {:ok, reserved} <- box_reserved_mbps(node) do
      own_mbps = on_box |> Enum.map(&pod_egress_mbps/1) |> Enum.sum()

      %{
        node: node,
        allocatable_mbps: allocatable,
        # The account's own reservation is added back: the rollout hands it in
        # before asking for the replacement.
        available_mbps: max(allocatable - (reserved - own_mbps), 0),
        # Replicas this box rebuilds, raised by the replicas the region declares
        # that no other box accounts for: one between deletion and recreation is
        # in no pod list, and its volume brings it back here.
        replicas: max(length(on_box), declared_replicas(region_id) - (placed_count - length(on_box)))
      }
    else
      _ -> nil
    end
  end

  # Everything on the box, whoever owns it -- an extended resource is reserved
  # against the node, not against a namespace. There is no API for a node's
  # allocated total, so this is summed the way `kubectl describe node` sums it.
  defp box_reserved_mbps(node) do
    case Client.list_pods_on_node(node, timeout: @read_timeout) do
      {:ok, pods} ->
        {:ok, pods |> Enum.map(&pod_egress_mbps/1) |> Enum.sum()}

      {:error, _reason} = error ->
        error
    end
  end

  # Pods of this account's instance in this region. A box can carry the same
  # account's pods from another region or from a self-hosted deployment, and
  # those are neither its replicas nor its reservation.
  defp account_selector(region_id, account_handle) do
    "#{@managed_by_selector},tuist.dev/region=#{region_id},tuist.dev/account=#{account_handle}"
  end

  defp declared_replicas(region_id) do
    case Regions.fetch(region_id) do
      {:ok, region} -> replicas(region)
      {:error, _reason} -> 1
    end
  end

  defp pod_node_name(%{"spec" => %{"nodeName" => name}}) when is_binary(name) and name != "", do: name
  defp pod_node_name(_pod), do: nil

  defp pod_egress_mbps(%{"spec" => %{"containers" => containers}}) when is_list(containers) do
    Enum.reduce(containers, 0, fn container, total -> total + container_egress_mbps(container) end)
  end

  defp pod_egress_mbps(_pod), do: 0

  defp container_egress_mbps(%{"resources" => %{"requests" => %{"tuist.dev/egress-mbps" => quantity}}}),
    do: parse_quantity(quantity) || 0

  defp container_egress_mbps(_container), do: 0

  defp egress_mbps(%{"status" => %{"allocatable" => %{"tuist.dev/egress-mbps" => quantity}}}) do
    parse_quantity(quantity)
  end

  defp egress_mbps(_node), do: nil

  # A node that is not Ready contributes nothing: its disk is not reachable
  # for scheduling, which a declared machine count could never express.
  defp ready?(%{"status" => %{"conditions" => conditions}}) when is_list(conditions) do
    Enum.any?(conditions, &match?(%{"type" => "Ready", "status" => "True"}, &1))
  end

  defp ready?(_node), do: false

  defp allocatable_bytes(node, disk) do
    parse_quantity(get_in(node, ["status", "allocatable", disk])) || 0
  end

  # The disks the region's caches are held on. A thin-capable region converts
  # host by host: a host not converted yet holds caches on the region's disk,
  # a converted one in the thin pool it advertises as `tuist.dev/kura-disk`
  # (its region disk is then only its root filesystem). A thin replica requests
  # only `tuist.dev/kura-disk` and any other replica only the region's disk, so
  # summing both counts no byte twice, and reading only the region's disk would
  # drop every converted host's pool while its thin replicas still count.
  defp region_disks(region) do
    if Regions.thin_volumes?(region),
      do: Enum.uniq([Regions.disk_resource(region), @kura_disk]),
      else: [Regions.disk_resource(region)]
  end

  defp pod_disk_requested(pod, region), do: region |> region_disks() |> Enum.map(&pod_requested(pod, &1)) |> Enum.sum()

  defp parse_quantity(quantity, scale \\ 1), do: Quantity.parse(quantity, scale)

  @doc """
  Gibibytes of the region's disk its pods have reserved, or `nil` when the
  cluster cannot be read.

  Read from the pods' own region-specific disk requests rather than derived
  from this repo's rows: it is the number the scheduler places against, it
  already accounts for replicas and for anything else sharing the region's
  nodes, and it cannot disagree with the cluster the way a parallel model can.
  Retained volumes on the region's nodes count as well
  (`retained_volume_bytes_by_node/1`): the scheduler cannot see them, but the
  disk they hold is gone all the same.
  """
  def reserved_gib(region_id) do
    KeyValueStore.get_or_update(
      [__MODULE__, "reserved_gib", region_id],
      [ttl: to_timeout(minute: 1), locking: true],
      fn -> measure_reserved_gib(region_id) end
    )
  end

  defp measure_reserved_gib(region_id) do
    with {:ok, region} <- Regions.fetch(region_id),
         {:ok, pods} <- Client.list_pods(@namespace, region_selector(region_id)),
         retained when is_map(retained) <- retained_volume_bytes_by_node(region_id) do
      pods
      |> Enum.reject(&terminal?/1)
      |> Enum.map(&pod_disk_requested(&1, region))
      |> Enum.concat(Map.values(retained))
      |> Enum.sum()
      |> div(@gib)
    else
      _ -> nil
    end
  end

  @doc """
  Gibibytes the region's pods have reserved, by the instance they belong to
  (`app.kubernetes.io/instance`, which is a server's `provisioner_node_ref`),
  or `nil` when the cluster cannot be read.

  Keyed so a reading can be matched against the rows it describes: a pod with
  no row still holds its disk, and a row whose pods do not exist yet will.

  A node-local volume that no claim is bound to any more counts too, under
  `persistentvolume/<name>`, because its directory still sits on the node's
  disk with nothing scheduled against it (see `retained_volume_bytes_by_node/1`).
  """
  def reserved_gib_by_instance(region_id) do
    KeyValueStore.get_or_update(
      [__MODULE__, "reserved_gib_by_instance", region_id],
      [ttl: to_timeout(minute: 1), locking: true],
      fn -> measure_reserved_gib_by_instance(region_id) end
    )
  end

  defp measure_reserved_gib_by_instance(region_id) do
    with {:ok, region} <- Regions.fetch(region_id),
         {:ok, pods} <- Client.list_pods(@namespace, region_selector(region_id)),
         {:ok, volumes} <- retained_volumes(region_id) do
      pods
      |> Enum.reject(&terminal?/1)
      |> Enum.group_by(
        &get_in(&1, ["metadata", "labels", "app.kubernetes.io/instance"]),
        &pod_disk_requested(&1, region)
      )
      |> Map.new(fn {instance, bytes} -> {instance, div(Enum.sum(bytes), @gib)} end)
      |> Map.merge(Map.new(volumes, fn volume -> {"persistentvolume/" <> volume.name, div(volume.bytes, @gib)} end))
    else
      _ -> nil
    end
  end

  @doc """
  Bytes of node-local volumes on each of the region's nodes that no claim is
  bound to, by node, or `nil` when the cluster cannot be read.

  The data volume of a cache replica is a directory on its node's disk, held
  to its size by a filesystem quota. While a pod requests it, that request is
  what the scheduler and admission count. A volume whose claim is gone keeps
  its directory and its quota with nothing requesting either: a replica
  quarantined by serving-authority recovery is retained until an operator
  decides what to do with it, and nothing deletes it in the meantime. Counted
  at the size it was provisioned at, which is what its quota lets it hold.

  Only volumes pinned to a node of the region count, so a volume left behind
  on a machine that has left the pool, whose disk is gone with it, does not.
  """
  def retained_volume_bytes_by_node(region_id) do
    case retained_volumes(region_id) do
      {:ok, volumes} ->
        volumes
        |> Enum.group_by(& &1.node, & &1.bytes)
        |> Map.new(fn {node, bytes} -> {node, Enum.sum(bytes)} end)

      _ ->
        nil
    end
  end

  defp retained_volumes(region_id) do
    cached([__MODULE__, "retained_volumes", region_id], fn -> measure_retained_volumes(region_id) end)
  end

  defp measure_retained_volumes(region_id) do
    with {:ok, region} <- Regions.fetch(region_id),
         {:ok, volumes} <- Client.list_persistent_volumes(timeout: @read_timeout),
         unbound = unbound_local_volumes(volumes),
         {:ok, nodes} <- if(unbound == [], do: {:ok, MapSet.new()}, else: region_node_names(region)) do
      {:ok, Enum.filter(unbound, &MapSet.member?(nodes, &1.node))}
    else
      _ -> :error
    end
  end

  defp unbound_local_volumes(volumes) do
    Enum.flat_map(volumes, fn volume ->
      case local_volume_node(volume) do
        node when is_binary(node) ->
          if bound?(volume),
            do: [],
            else: [%{name: get_in(volume, ["metadata", "name"]), node: node, bytes: volume_bytes(volume)}]

        nil ->
          []
      end
    end)
  end

  # A region that pins its instances to no pool has no nodes of its own to
  # attribute a volume to.
  defp region_node_names(region) do
    case Regions.node_label_selector(region) do
      nil ->
        {:ok, MapSet.new()}

      selector ->
        case Client.list_nodes(selector, timeout: @read_timeout) do
          {:ok, %{"items" => items}} -> {:ok, MapSet.new(items, &node_name/1)}
          _ -> :error
        end
    end
  end

  # Every phase but Bound: Released (its claim was deleted), Available (never
  # claimed, or unclaimed by hand) and Failed all leave the directory behind.
  defp bound?(%{"status" => %{"phase" => "Bound"}}), do: true
  defp bound?(_volume), do: false

  # Node-local provisioners pin each volume to the node its data is on with a
  # required affinity: local-path on `kubernetes.io/hostname`, the kura-volumes
  # driver on its own topology key. A volume without one is not on a node's
  # disk.
  defp local_volume_node(%{"spec" => %{"nodeAffinity" => %{"required" => %{"nodeSelectorTerms" => terms}}}})
       when is_list(terms) do
    Enum.find_value(terms, fn
      %{"matchExpressions" => expressions} when is_list(expressions) ->
        Enum.find_value(expressions, fn
          %{"key" => key, "operator" => "In", "values" => [node]} when key in @node_local_topology_keys -> node
          _expression -> nil
        end)

      _term ->
        nil
    end)
  end

  defp local_volume_node(_volume), do: nil

  defp volume_bytes(%{"spec" => %{"capacity" => %{"storage" => quantity}}}), do: parse_quantity(quantity) || 0
  defp volume_bytes(_volume), do: 0

  # A pod that has run to completion or been evicted holds no directory, and
  # the scheduler counts neither against the node.
  defp terminal?(%{"status" => %{"phase" => phase}}), do: phase in ["Succeeded", "Failed"]
  defp terminal?(_pod), do: false

  @doc """
  Whether every replica of `server` can be placed on a node of its region:
  `true`, `false`, or `nil` when the cluster cannot say.

  The region totals above cannot answer this. They compare one sum against
  another, and the scheduler places each replica whole on one node, so a
  region with room to spare in aggregate can have no node that takes a
  replica.

  Two questions, because an instance that is already running is not placed
  the way a new one is:

    * an instance with replicas placed grows the way the kura-controller
      resizes it. The storage class cannot expand a volume, so for each replica
      whose data claim is smaller than the new one the controller deletes the
      claim and the pod, the StatefulSet recreates both, and it moves on to the
      next ordinal only once that one is serving again. The new claim is
      unbound until its pod is scheduled, so the rebuilt replica lands on
      whichever node of the pool has room for everything it requests, beside
      its sibling when that node does. A replica whose claim is already at
      least the new size, left over from a shrink, keeps its volume and only
      restarts at the new request, on the node that volume is bound to, once
      the rebuilds are done. This replays that sequence: each replica below the
      new request, rebuilt ones in ordinal order and then kept ones, hands back
      what it holds on its node, then needs a node with room for the new
      request, which is charged before the next replica's turn. A sibling
      whose turn has not come keeps its old reservation where it is. The
      instance is placeable when every turn finds a node.
    * an instance with nothing placed has to fit whole somewhere. Its
      replicas split across nodes if no single node takes them all, because
      the controller's affinity only prefers co-location.

  A replica the region declares that no node holds takes its turn first, with
  nothing to hand back. It is either the one a resize already rebuilt, waiting
  for a node, which the controller finishes before touching another, or one a
  rollout is recreating, which needs the new claim somewhere before the resize
  is done either way.

  One reading, per node, of everything scheduled there at its effective
  request, whoever owns it: the one `room_for?/2` reads. The account's own
  replicas are picked out of those same pods, so what is handed back is
  always something that reading already charged to the node. Read against what
  the node makes allocatable rather than against the pressure line the region
  reads against, because this answers what the scheduler will do; holding it
  to the lower line would refuse instances `room_for?/2` had already told
  placement the region had room for. The pressure line still bounds the region
  as a whole.

  `nil` for everything that stops the reading being trusted: a cluster that
  cannot be read, a node whose pods cannot be listed or whose allocatable
  cannot be parsed, a region with no Ready, schedulable node, an instance with a
  replica on a node the scheduler places nothing on, or a replica whose data
  claim cannot be read. A claim growth or a move admits on all of them,
  deliberately: a false refusal there stops every legitimate claim growth in
  the region and produces nothing an operator would see, while the scheduler
  still refuses to overfill a node. A new instance or a cold return holds no
  replica for the reading to be missing about, so admission refuses it as
  `:capacity_unknown` instead and the lifecycle retries on its next tick.
  """
  def placeable?(%Regions{} = region, %Server{} = server) do
    with handle when is_binary(handle) <- account_handle(server),
         %{request: request} = sizing when request > 0 <- replica_sizing(region, server),
         %{nodes: [_ | _] = nodes, accounts_off_pool: %MapSet{} = off_pool} = pool <- node_headroom(region),
         false <- MapSet.member?(off_pool, handle) do
      nodes
      |> Enum.filter(&(&1.thin_ready? or not sizing.thin?))
      |> host_topology(host_spread?(region, server))
      |> fits?(
        handle,
        Map.put(
          sizing,
          :spread?,
          not is_nil(Regions.replica_spread_topology_key(region)) or host_spread?(region, server)
        ),
        replicas(region),
        new_replica_request(region, server, pool, sizing)
      )
    else
      _ -> nil
    end
  end

  # An account the `kura_replica_spread` flag spreads in a co-locating region
  # holds one replica per host, so each node is its own value of the spread
  # label: a box with room for both replicas places only one of them.
  defp host_topology(nodes, true), do: Enum.map(nodes, &%{&1 | topology: &1.name})
  defp host_topology(nodes, false), do: nodes

  defp host_spread?(region, %Server{account: %Account{} = account}), do: Regions.host_spread?(region, account)

  defp host_spread?(region, %Server{account_id: account_id}) when is_integer(account_id),
    do: Regions.host_spread?(region, %Account{id: account_id})

  defp host_spread?(_region, %Server{}), do: false

  # What a replica with nothing placed yet asks the scheduler for: every
  # resource `room_for?/3` reads, at the instance's own claim. Disk alone is not
  # what binds on every pool; a small storage node runs out of memory first.
  defp new_replica_request(region, server, pool, %{thin?: thin?, disk: disk, request: disk_request, claim: claim}) do
    plan = if match?(%Server{account: %Account{}}, server), do: AccountPolicies.sizing_plan(server.account)

    region
    |> pod_request(plan, claim, pool, thin?)
    |> Map.put(disk, disk_request)
  end

  # A thin replica asks for its virtual device on `tuist.dev/kura-disk` and,
  # through the controller's node selector, lands only on thin-ready nodes.
  defp replica_sizing(region, server) do
    if thin_volumes?(region, server) do
      claim = instance_claim_bytes(region, server)
      %{thin?: true, disk: @kura_disk, request: thin_reservation_bytes(claim), claim: claim}
    else
      claim = claim_gib(region, server) * @gib
      %{thin?: false, disk: Regions.disk_resource(region), request: claim, claim: claim}
    end
  end

  # `request` is what each replica asks the scheduler for on `disk`; `claim` is
  # what its data volume asks for, which decides whether a replica is rebuilt.
  defp fits?(nodes, handle, sizing, replicas, new_request) do
    case placed_replicas(nodes, handle) do
      [] ->
        placements(nodes, &replicas_fitting(&1, new_request)) >= replicas

      placed ->
        with %{} = volumes <- data_volume_bytes(placed) do
          grows?(nodes, handle, placed, volumes, sizing, replicas)
        end
    end
  end

  defp grows?(nodes, handle, [%{requests: requests} | _] = placed, volumes, sizing, replicas) do
    %{disk: disk, request: disk_request, claim: claim} = sizing
    request = requests |> Map.put(@ephemeral_storage, 0) |> Map.put(disk, disk_request)
    unplaced = List.duplicate(%{node: nil, requests: %{}}, max(replicas - length(placed), 0))

    {kept, rebuilt} =
      placed
      |> Enum.filter(&(Map.fetch!(&1.requests, disk) < disk_request))
      |> Enum.split_with(&(Map.get(volumes, &1.volume, 0) >= claim))

    (Enum.map(unplaced ++ rebuilt, &{:rebuilt, &1}) ++ Enum.map(kept, &{:kept, &1}))
    |> Enum.reduce_while(Map.new(nodes, &{&1.name, &1}), fn {kind, replica}, nodes ->
      nodes = release(nodes, handle, replica)

      case landing(kind, replica, nodes, handle, request, disk, sizing.spread?) do
        nil -> {:halt, :unplaceable}
        name -> {:cont, charge(nodes, name, handle, request)}
      end
    end)
    |> case do
      :unplaceable -> false
      _nodes -> true
    end
  end

  # What each replica's data claim asks for, by claim name, which is what the
  # controller compares against the new claim to decide whether to replace the
  # volume. A claim that does not exist is left out: the StatefulSet creates it
  # unbound. `nil` when one cannot be read.
  defp data_volume_bytes(placed) do
    placed
    |> Enum.map(& &1.volume)
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce_while(%{}, fn volume, sizes ->
      case Client.get_persistent_volume_claim(@namespace, volume, timeout: @read_timeout) do
        {:ok, %{"spec" => %{"resources" => %{"requests" => %{"storage" => size}}}}} ->
          case parse_quantity(size) do
            bytes when is_integer(bytes) -> {:cont, Map.put(sizes, volume, bytes)}
            nil -> {:halt, nil}
          end

        {:error, :not_found} ->
          {:cont, sizes}

        _ ->
          {:halt, nil}
      end
    end)
  end

  # In the order the controller rebuilds them.
  defp placed_replicas(nodes, handle) do
    nodes
    |> Enum.flat_map(fn %{name: name, kura_replicas: replicas} ->
      replicas |> Map.get(handle, []) |> Enum.map(&Map.put(&1, :node, name))
    end)
    |> Enum.sort_by(& &1.ordinal)
  end

  defp release(nodes, _handle, %{node: nil}), do: nodes

  defp release(nodes, handle, %{node: name, requests: requests} = replica) do
    Map.update!(nodes, name, fn node ->
      %{
        node
        | reserved: Map.merge(node.reserved, requests, fn _resource, reserved, amount -> reserved - amount end),
          kura_replicas: Map.update!(node.kura_replicas, handle, &List.delete(&1, Map.delete(replica, :node)))
      }
    end)
  end

  defp charge(nodes, name, handle, request) do
    Map.update!(nodes, name, fn node ->
      %{
        node
        | reserved: Map.merge(node.reserved, request, fn _resource, reserved, amount -> reserved + amount end),
          kura_replicas:
            Map.update(
              node.kura_replicas,
              handle,
              [%{ordinal: nil, volume: nil, requests: request}],
              &[%{ordinal: nil, volume: nil, requests: request} | &1]
            )
      }
    end)
  end

  # A kept replica restarts on the node its volume is bound to. A rebuilt one
  # goes where the scheduler puts it: beside the account's other replicas when
  # that node has room, as the controller's affinity prefers, and otherwise on
  # the node with the most disk left.
  defp landing(:kept, %{node: name}, nodes, _handle, request, _disk, _spread?) do
    if replicas_fitting(Map.fetch!(nodes, name), request) >= 1, do: name
  end

  # In a region that spreads replicas across a node label, a rebuilt replica
  # may only land where no other replica of the account holds that label's
  # value.
  defp landing(:rebuilt, _replica, nodes, handle, request, disk, spread?) do
    occupied =
      for %{topology: topology, kura_replicas: replicas} <- Map.values(nodes),
          spread? and Map.get(replicas, handle, []) != [],
          do: topology

    nodes
    |> Map.values()
    |> Enum.filter(&(replicas_fitting(&1, request) >= 1 and &1.topology not in occupied))
    |> Enum.sort_by(&{Map.get(&1.kura_replicas, handle, []) == [], -disk_available(&1, disk), &1.name})
    |> case do
      [%{name: name} | _] -> name
      [] -> nil
    end
  end

  defp disk_available(%{allocatable: allocatable, reserved: reserved}, disk) do
    Map.fetch!(allocatable, disk) - Map.fetch!(reserved, disk)
  end

  # The handle the controller labels the instance's pods with. Read off the
  # row rather than asked for, so a caller holding a bare `%Server{}`, which is
  # what the claim re-pin builds, needs to know nothing about labels.
  defp account_handle(%Server{account: %Account{} = account}), do: Identity.tenant_id(account)

  defp account_handle(%Server{account_id: account_id}) when is_integer(account_id) do
    case Repo.one(from(account in Account, where: account.id == ^account_id, select: account.kura_tenant_id)) do
      name when is_binary(name) -> String.downcase(name)
      _ -> nil
    end
  end

  defp account_handle(%Server{}), do: nil

  # Includes independently managed, quota-backed storage (such as shard
  # artifacts) sharing the region. Its full reservation competes with Kura.
  defp region_selector(region_id), do: "tuist.dev/region=#{region_id}"

  @doc """
  Gibibytes a region's instances may reserve before admission refuses more, or
  `nil` when its nodes cannot be read.
  """
  def pressure_line_gib(region_id) do
    case allocatable_gib(region_id) do
      allocatable when is_integer(allocatable) -> trunc(allocatable * @pressure_fraction)
      _ -> nil
    end
  end

  @doc """
  Whether the region's admission headroom (`Tuist.Kura.Admission.headroom_gib/1`)
  can no longer take a new enterprise instance, the largest claim a plan starts
  at, so pressure engages while admission still admits the smaller plans. Only
  under that pressure may Air instances be drained at 60 complete inactive days
  instead of 90.

  False where admission is not enforced, and whenever the headroom cannot be
  read, so pressure archival never runs uninformed.
  """
  def under_pressure?(region_id) do
    case pressure_deficit_gib(region_id) do
      deficit when is_integer(deficit) -> deficit > 0
      nil -> false
    end
  end

  @doc """
  Gibibytes the region has to free before it is out of pressure, zero or less
  when it is not under pressure, or `nil` where admission is not enforced or
  its headroom cannot be read.
  """
  def pressure_deficit_gib(region_id) do
    with {:ok, region} <- Regions.fetch(region_id),
         headroom when is_integer(headroom) <- Admission.headroom_gib(region) do
      div(claim_bytes(region, :enterprise), @gib) * replicas(region) - headroom
    else
      _ -> nil
    end
  end

  @doc """
  Region occupancy as `%{reserved_gib:, allocatable_gib:, instances:, ratio:}`,
  for the region occupancy metric. Any of them is `nil` when the cluster
  cannot be read.
  """
  def occupancy(region_id) do
    reserved = reserved_gib(region_id)
    allocatable = allocatable_gib(region_id)

    %{
      reserved_gib: reserved,
      allocatable_gib: allocatable,
      instances: instance_count(region_id),
      ratio: if(reserved && allocatable && allocatable > 0, do: reserved / allocatable)
    }
  end

  # A move leaves two rows for one account; both hold a directory, so both
  # count.
  defp instance_count(region_id) do
    Repo.aggregate(
      from(s in Server,
        where: s.region == ^region_id,
        where: s.status not in [:destroyed, :archived]
      ),
      :count
    )
  end

  @doc """
  Whether `region_id` can take one more instance built for `plan`: `true`,
  `false`, or `nil` when the cluster cannot say.

  Read the way the scheduler will decide it. A cache pod is placed against six
  node resources: `cpu`, `memory` (its profile's floor), `ephemeral-storage`
  (its claim), a pod slot, and on the bare-metal pools the
  `tuist.dev/memory-ceiling-mib` and `tuist.dev/egress-mbps` extended
  resources. Each is checked on each Ready,
  schedulable node of the region's pool, as allocatable less the effective
  request of every pod already on the node, init containers and overhead
  included, whoever owns that pod. Each node takes as many
  replicas as its free resources cover, and the instance has room when the
  nodes together take all of them. The controller's affinity only prefers
  co-location, so replicas that cannot share a node split across two, and a
  pool that can take them split is a pool the scheduler will place them in.

  The instance also has to get past `Tuist.Kura.Admission`, which refuses to
  create one once the region's reservations would cross 90% of its allocatable
  disk. A node can have room beyond that line, so the plan's starting claim
  across every replica has to fit `Tuist.Kura.Admission.headroom_gib/1` too.
  Where admission is not enforced, only the nodes are read. Either reading
  saying no is enough for `false`; one that cannot be read, while the other
  says yes, is `nil`.

  Given the account, the disk asked for is the account's claim
  (`PlacerClaims.effective_claim_size/1`), the one `Kura.create_server/1`
  pins the instance at, where the region sizes storage per account. A grown
  account read at its plan's starting claim was told a region had room its
  instance could never be placed in: admission then refused it on every pass,
  or admitted it on a reading it could not take, and either way it sat
  Pending. Without the account, the plan's starting claim stands in. The
  egress floor stays the region's for the plans entitled to one rather than a
  per-account override, which understates in the direction that admits.

  Given the account, an instance it would build on thin volumes
  (`Regions.thin_volumes?/2`) is read the way the controller requests it: each
  replica asks for its whole thin reservation on `tuist.dev/kura-disk`, only
  thin-ready nodes count, and admission is charged that reservation.

  `nil` covers everything that stops the reading being trusted: a region that
  pins its instances to no pool, a cluster that cannot be read, a node whose
  pods cannot be listed or whose allocatable cannot be parsed, or a pool with
  no Ready node in it. That last one is
  deliberately not `false`. A box NotReady for the minutes a restart takes has
  not run out of room, and a placement taken against it is permanent in a way
  the restart is not.

  A reading of the moment, cached for a minute per region, and bounded: every
  read carries the same timeout the operator-facing readings do, so an
  apiserver that hangs costs the caller seconds per region rather than the
  better part of a minute. An instance created seconds ago holds nothing on a
  node until its pods are scheduled, so several accounts resolving inside the
  same minute can each be told the same region has room. The scheduler still
  refuses to overfill a node; what this bounds is how often it has to.
  """
  def room_for?(region_id, plan, account \\ nil) do
    with {:ok, region} <- Regions.fetch(region_id),
         thin = not is_nil(account) and Regions.thin_volumes?(region, account),
         spread = Regions.host_spread?(region, account),
         claim = room_claim_bytes(region, plan, account),
         schedulable when schedulable != false <- schedulable_room?(region, plan, claim, thin, spread),
         admissible when admissible != false <- admissible_room?(region, claim, thin) do
      schedulable && admissible
    else
      false -> false
      _ -> nil
    end
  end

  defp room_claim_bytes(region, plan, %Account{} = account) do
    if Regions.storage_governed?(region) do
      parse_quantity(PlacerClaims.effective_claim_size(account)) || claim_bytes(region, plan)
    else
      claim_bytes(region, plan)
    end
  end

  defp room_claim_bytes(region, plan, nil), do: claim_bytes(region, plan)

  defp schedulable_room?(region, plan, claim, thin, spread) do
    case node_headroom(region) do
      %{nodes: [_ | _] = nodes} = pool ->
        request = pod_request(region, plan, claim, pool, thin)

        nodes
        |> Enum.filter(&(&1.thin_ready? or not thin))
        |> host_topology(spread)
        |> placements(&replicas_fitting(&1, request)) >= replicas(region)

      _ ->
        nil
    end
  end

  @doc """
  `Tuist.Kura.Admission.headroom_gib/1` for the region, cached for a minute per
  region: the reading `room_for?/2` places against, and the one the admission
  headroom metric reports, so the two cannot disagree.

  Admission reads every live server row in the region to count reservations
  the cluster has not observed yet, so this is also what keeps that query off
  every placement and every metric poll.
  """
  def admission_headroom_gib(%Regions{id: region_id} = region) do
    cached([__MODULE__, "admission_headroom", region_id], fn -> Admission.headroom_gib(region) end)
  end

  defp admissible_room?(%Regions{} = region, claim, thin) do
    case admission_headroom_gib(region) do
      :unbounded -> true
      headroom when is_integer(headroom) -> replica_gib(claim, thin) * replicas(region) <= headroom
      nil -> nil
    end
  end

  # How many replicas the nodes take at once, given how many each takes alone.
  # A region that spreads its replicas across a node label takes at most one
  # per value of it, so larch's spare disk cannot stand in for ber1's.
  defp placements(nodes, fitting) do
    nodes
    |> Enum.group_by(&(&1.topology || {:node, &1.name}))
    |> Enum.map(fn
      {{:node, _name}, [node]} -> fitting.(node)
      {_value, group} -> group |> Enum.map(fitting) |> Enum.sum() |> min(1)
    end)
    |> Enum.sum()
  end

  # How many replicas the node's free resources cover, bound by whichever
  # resource covers fewest.
  defp replicas_fitting(%{allocatable: allocatable, reserved: reserved}, request) do
    request
    |> Enum.reject(fn {_resource, amount} -> amount == 0 end)
    |> Enum.map(fn {resource, amount} ->
      div(max(Map.get(allocatable, resource, 0) - Map.get(reserved, resource, 0), 0), amount)
    end)
    |> Enum.min()
  end

  # One replica's requests, as the controller renders them for the plan in this
  # region. Only a replica with nothing placed is sized here, and it starts on
  # the plan floor; a floor the controller has since raised
  # (`memory_autosize.go`) is on the live pods, which the node reservations
  # and `grows?/6` read instead.
  defp pod_request(%Regions{} = region, plan, claim, pool, thin) do
    memory = memory_profile(region, plan)
    disk = if thin, do: @kura_disk, else: Regions.disk_resource(region)

    %{
      @cpu => @pod_cpu_millicores,
      @memory => memory.floor_mib * @mib,
      disk => replica_disk_bytes(claim, thin),
      @memory_ceiling => if(ceiling_bin_packed?(region, pool), do: memory.ceiling_mib, else: 0),
      @egress => egress_floor_mbps(region, plan),
      @pods => 1
    }
  end

  # A thin replica asks for its whole virtual device, as resident_gib/2 charges it.
  defp replica_disk_bytes(claim, true), do: thin_reservation_bytes(claim)
  defp replica_disk_bytes(claim, false), do: claim

  defp replica_gib(claim, true), do: div(replica_disk_bytes(claim, true) + @gib - 1, @gib)
  defp replica_gib(claim, false), do: div(claim, @gib)

  defp memory_profile(region, plan) do
    if Regions.memory_governed?(region),
      do: Regions.memory_profile(plan),
      else: %{floor_mib: @default_memory_floor_mib, ceiling_mib: @default_memory_ceiling_mib}
  end

  defp claim_bytes(region, plan) do
    plan_claim = if Regions.storage_governed?(region), do: parse_quantity(Regions.storage_profile(plan).claim_size)

    plan_claim || claim_gib(region) * @gib
  end

  # The controller requests the ceiling only where a node in the pool actually
  # advertises the budget, whatever the region declares, so a pool the CAPI
  # provider has not patched yet is not read as full of a resource its pods
  # will never be asked for. Read from every node the selector matches, Ready
  # or not, because that is what the controller reads: a budget advertised only
  # by a cordoned box still puts the request on the pod.
  defp ceiling_bin_packed?(region, %{ceiling_budget_advertised?: advertised?}) do
    Regions.memory_ceiling_bin_packed?(region) and advertised?
  end

  # Enterprise alone is entitled to the guaranteed floor
  # (`Tuist.Billing.Entitlements`); every other plan reserves none and runs
  # best-effort under the burst ceiling.
  defp egress_floor_mbps(region, :enterprise), do: Regions.egress_guaranteed_mbps(region) || 0
  defp egress_floor_mbps(_region, _plan), do: 0

  # Per Ready, schedulable node of the region's pool: what it makes allocatable,
  # what the pods already on it request, for every resource a cache pod is
  # scheduled against, and the region's cache replicas among those pods by
  # account. Everything on the node counts, whoever owns it, for the same reason
  # `egress_headroom/2` reads whole boxes: the scheduler does not hand out what
  # another namespace's pod already holds. Alongside, whether any node the
  # selector matches advertises the memory-ceiling budget, and which accounts
  # have a replica on a node the scheduler places nothing on.
  defp node_headroom(%Regions{id: region_id} = region) do
    cached([__MODULE__, "node_headroom", region_id], fn -> measure_node_headroom(region) end)
  end

  defp measure_node_headroom(%Regions{id: region_id} = region) do
    with selector when is_binary(selector) <- Regions.node_label_selector(region),
         {:ok, %{"items" => items}} <- Client.list_nodes(selector, timeout: @read_timeout),
         {[_ | _] = nodes, off_pool} <- Enum.split_with(items, &schedulable?/1),
         retained when is_map(retained) <- retained_volume_bytes_by_node(region_id),
         headroom = Enum.map(nodes, &measure_node(&1, region, retained)),
         false <- Enum.any?(headroom, &is_nil/1) do
      %{
        nodes: headroom,
        accounts_off_pool: accounts_off_pool(off_pool, region_id),
        ceiling_budget_advertised?: Enum.any?(items, &ceiling_budget_advertised?/1)
      }
    else
      _ -> nil
    end
  end

  # A cordoned or NotReady node takes no new pod and its disk is not the
  # pool's, but a replica on it is still pinned there by its volume. `nil` when
  # one of them cannot be read, which leaves every account unknown to
  # `placeable?/2` without costing `room_for?/2` a reading it never needed.
  defp accounts_off_pool(nodes, region_id) do
    Enum.reduce_while(nodes, MapSet.new(), fn node, accounts ->
      with name when is_binary(name) and name != "" <- node_name(node),
           {:ok, pods} <- Client.list_pods_on_node(name, timeout: @read_timeout) do
        {:cont, pods |> kura_replicas(region_id) |> Map.keys() |> MapSet.new() |> MapSet.union(accounts)}
      else
        _ -> {:halt, nil}
      end
    end)
  end

  defp ceiling_budget_advertised?(%{"status" => %{"allocatable" => %{@memory_ceiling => quantity}}}) do
    (parse_quantity(quantity) || 0) > 0
  end

  defp ceiling_budget_advertised?(_node), do: false

  # A retained volume holds its node's disk the way a pod's request does, so it
  # is charged to the region's disk resource alongside them.
  defp measure_node(node, %Regions{id: region_id} = region, retained) do
    disk = Regions.disk_resource(region)

    with name when is_binary(name) and name != "" <- node_name(node),
         allocatable when is_map(allocatable) <- node_allocatable(node),
         {:ok, pods} <- Client.list_pods_on_node(name, timeout: @read_timeout) do
      %{
        name: name,
        allocatable: allocatable,
        thin_ready?: get_in(node, ["metadata", "labels", @thin_ready_label]) == "true",
        topology: node_topology(node, region),
        reserved: pods |> pods_requested() |> Map.update!(disk, &(&1 + Map.get(retained, name, 0))),
        kura_replicas: kura_replicas(pods, region_id)
      }
    else
      _ -> nil
    end
  end

  # The value of the label the region spreads replicas across, or nil.
  defp node_topology(node, region) do
    case Regions.replica_spread_topology_key(region) do
      nil -> nil
      key -> get_in(node, ["metadata", "labels", key])
    end
  end

  # The region's cache replicas among a node's pods, by the account they serve:
  # each one's StatefulSet ordinal and what it reserves at its effective
  # request. Picked out of the same pods the node's reservation is summed from,
  # so what a rebuild hands back is always something that reading already
  # charged. Another region's instance of the same account on this box is a
  # neighbour like any other.
  defp kura_replicas(pods, region_id) do
    pods
    |> Enum.reject(&terminal?/1)
    |> Enum.flat_map(fn
      %{
        "metadata" => %{
          "namespace" => @namespace,
          "labels" => %{
            "app.kubernetes.io/managed-by" => "kura-controller",
            "tuist.dev/region" => ^region_id,
            "tuist.dev/account" => account
          }
        }
      } = pod
      when is_binary(account) ->
        [{account, %{ordinal: pod_ordinal(pod), volume: data_volume(pod), requests: replica_requests(pod)}}]

      _pod ->
        []
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp pod_ordinal(%{"metadata" => %{"name" => name}}) when is_binary(name) do
    case name |> String.split("-") |> List.last() |> Integer.parse() do
      {ordinal, ""} -> ordinal
      _ -> nil
    end
  end

  defp pod_ordinal(_pod), do: nil

  # The claim the StatefulSet's `data` template made for this replica.
  defp data_volume(%{"spec" => %{"volumes" => volumes}}) when is_list(volumes) do
    Enum.find_value(volumes, fn
      %{"name" => "data", "persistentVolumeClaim" => %{"claimName" => claim}} when is_binary(claim) -> claim
      _volume -> nil
    end)
  end

  defp data_volume(_pod), do: nil

  defp replica_requests(pod) do
    Map.new(@scheduled_resources, fn
      @pods -> {@pods, 1}
      resource -> {resource, pod_requested(pod, resource)}
    end)
  end

  # Ready and not cordoned: the scheduler places on neither.
  defp schedulable?(node), do: ready?(node) and not match?(%{"spec" => %{"unschedulable" => true}}, node)

  defp node_name(%{"metadata" => %{"name" => name}}), do: name
  defp node_name(_node), do: nil

  # A resource the node does not advertise is one it has none of. A quantity
  # it advertises in a form this cannot read is not: reading it as none would
  # call the node full, so the node is unreadable instead and the region
  # unknown.
  defp node_allocatable(%{"status" => %{"allocatable" => allocatable}}) when is_map(allocatable) do
    amounts = Enum.map(@scheduled_resources, &{&1, allocatable_amount(&1, Map.get(allocatable, &1))})

    if Enum.any?(amounts, fn {_resource, amount} -> is_nil(amount) end), do: nil, else: Map.new(amounts)
  end

  defp node_allocatable(_node), do: nil

  defp allocatable_amount(_resource, nil), do: 0
  defp allocatable_amount(@cpu, quantity), do: parse_quantity(quantity, 1000)
  defp allocatable_amount(_resource, quantity), do: parse_quantity(quantity)

  defp pods_requested(pods) do
    scheduled = Enum.reject(pods, &terminal?/1)

    Map.new(@scheduled_resources, fn
      @pods -> {@pods, length(scheduled)}
      resource -> {resource, scheduled |> Enum.map(&pod_requested(&1, resource)) |> Enum.sum()}
    end)
  end

  # A pod's effective request, as the scheduler computes it, not the sum of its
  # app containers. Init containers run one at a time before the app, each
  # alongside the sidecars (init containers with `restartPolicy: Always`) that
  # started before it, so the pod reserves whichever is larger: the app and
  # sidecars together, or the busiest moment of initialization. Pod overhead
  # sits on top. Summing the app containers alone reads a pod whose init
  # container asked for most of the node as reserving a fraction of it.
  defp pod_requested(%{"spec" => spec}, resource) when is_map(spec) do
    app = spec |> containers("containers") |> Enum.map(&container_requested(&1, resource)) |> Enum.sum()

    {init_peak, sidecars} =
      spec
      |> containers("initContainers")
      |> Enum.reduce({0, 0}, fn container, {peak, sidecars} ->
        amount = container_requested(container, resource)
        running = sidecars + amount

        {max(peak, running), if(sidecar?(container), do: running, else: sidecars)}
      end)

    max(app + sidecars, init_peak) + resource_amount(resource, get_in(spec, ["overhead", resource]))
  end

  defp pod_requested(_pod, _resource), do: 0

  defp containers(spec, key) do
    case Map.get(spec, key) do
      containers when is_list(containers) -> containers
      _ -> []
    end
  end

  defp container_requested(container, resource) do
    resource_amount(resource, get_in(container, ["resources", "requests", resource]))
  end

  defp sidecar?(%{"restartPolicy" => "Always"}), do: true
  defp sidecar?(_container), do: false

  # CPU is compared in millicores; everything else in bytes or in units of the
  # extended resource. A request the API admitted but this cannot read counts
  # as nothing, which overstates room by at most that pod; the scheduler is
  # still the last word.
  defp resource_amount(_resource, nil), do: 0
  defp resource_amount(@cpu, quantity), do: parse_quantity(quantity, 1000) || 0
  defp resource_amount(_resource, quantity), do: parse_quantity(quantity) || 0
end
