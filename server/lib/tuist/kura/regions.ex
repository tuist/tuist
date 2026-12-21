defmodule Tuist.Kura.Regions do
  @moduledoc """
  Catalog of regions where Kura servers can run. The customer-facing
  unit of provisioning: an account picks one or more regions and the
  control plane spins up exactly one Kura server per region.

  A region carries:

    * `id` — stable opaque identifier (`"eu-west"`, `"us-east"`,
      `"us-west"`, `"local-controller"`).
      Stored on `kura_servers.region`. Renaming one is a migration rather
      than an edit, because URLs and every region-keyed row reference it:
      `eu-west` was `eu-central` until 2026-09-09, and the rename rewrote
      every row, moved every public hostname with the cluster id, and left
      `provisioner_node_ref` alone so the instances kept their names and
      their volumes.
    * `display_name` — the customer-facing region label.
    * `provisioner` — the `Tuist.Kura.Provisioner` implementation that
      actually provisions, rolls, and destroys Kura servers here. The
      customer never sees this.
    * `provisioner_config` — opaque to the rest of the codebase; only the
      provisioner module reads it.

  The local controller region is worktree-scoped via `TUIST_DEV_INSTANCE`:
  its kind cluster name and forwarded port are suffixed with the instance
  number so multiple worktrees can run side by side without colliding.
  """

  alias Tuist.Kura.Provisioner.KubernetesController

  defstruct [:id, :display_name, :provisioner, :provisioner_config, :runner_platforms, :site, retired: false]

  @doc """
  The region's nodes as a Kubernetes label selector, or `nil` when the region
  pins its instances to no particular nodes.

  Built from the same `node_selector` the provisioner schedules instances
  with, so counting a region's machines and placing its instances can never
  disagree about which nodes are the region's.
  """
  def node_label_selector(%__MODULE__{provisioner_config: %{node_selector: selector}})
      when is_map(selector) and map_size(selector) > 0 do
    Enum.map_join(selector, ",", fn {label, value} -> "#{label}=#{value}" end)
  end

  def node_label_selector(%__MODULE__{}), do: nil

  # The local controller region's kind cluster + forwarded port are derived from
  # `TUIST_DEV_INSTANCE` so each worktree is isolated. Worktree
  # instance N runs Kura on `kura-dev-N`.
  @local_controller_kura_base_port 4100
  @managed_region_node_pool_label "node.cluster.x-k8s.io/pool"
  # Public Kura hostnames for every environment share the single
  # `*.kura.tuist.dev` Cloudflare zone. `{env_suffix}` is filled at runtime
  # (see `managed_region_host_suffix/0`): empty in production and
  # `-staging`/`-canary` elsewhere, so non-production deployments mint
  # distinct hostnames (e.g. `acme-eu-west-1-staging.kura.tuist.dev`).
  @managed_region_public_host_template "{account_handle}-{cluster_id}{env_suffix}.kura.tuist.dev"
  # gRPC (Bazel REAPI) co-hosts on the single public host: the regional Kura
  # ingress routes the gRPC service path prefixes to the gRPC backend and
  # everything else to the REST cache (see infra/kura-controller). The gRPC
  # host template is therefore identical to the public host template — there
  # is no separate `grpc.` hostname. Kept as its own attribute so the CR's
  # `grpcPublicHost` and the `grpcs://` CLI URL still flow through the gRPC
  # accessors.
  @managed_region_grpc_public_host_template @managed_region_public_host_template
  @managed_region_peer_public_host_template "peer.{account_handle}-{cluster_id}{env_suffix}.kura.tuist.dev"

  # The peer/replication port managed Kura instances listen on (matches the
  # controller's peerPort). Self-hosted nodes dial the public peer host here.
  @peer_port 7443
  @managed_region_storage_class "hcloud-volumes"
  # In-cluster Service DNS form of a region's per-account instance.
  # Port 4000 co-hosts the HTTP cache API and REAPI gRPC (h2c) on one
  # listener. Never CLI-facing — only runner dispatch hands it out
  # (`Tuist.Kura.runner_cache_endpoint_url/2`).
  @in_cluster_url_template "http://{instance}.kura.svc.cluster.local:4000"
  # The guaranteed egress floor an enterprise tenant reserves on a shared
  # bare-metal box, requested as the tuist.dev/egress-mbps extended resource the
  # scheduler bin-packs against the node's budget. Uniform across regions — a
  # tenant's guaranteed minimum shouldn't depend on which box it lands on.
  # Deliberately low to start: at 25 Mbps all ~20 enterprise tenants pack onto a
  # single box (even a ~1 Gbit/s one would still admit ~40); the per-region burst
  # ceiling does the real sharing. Bump as real per-tenant usage data lands. The
  # default bursty tenant reserves nothing (best-effort under the burst ceiling).
  @enterprise_egress_floor_mbps 25
  # Memory profile for a cache instance, as (floor, ceiling) in MiB. The floor
  # is the pod's requests.memory: a standing reservation the scheduler bin-packs
  # against node allocatable, and the pod's unreclaimable cgroup memory.min once
  # the kubelet runs with MemoryQoS. The ceiling is the pod's limits.memory,
  # which is what Kura sizes every admission pool from at startup, so it sets
  # how large a client burst the instance absorbs before it sheds.
  #
  # Ceilings exceed floors on purpose: the pools are semaphores rather than
  # allocations, so headroom is only consumed under load, and cache instances
  # are idle most of the time. That makes the sum of ceilings on a box exceed
  # its memory, which the tuist.dev/memory-ceiling-mib bin-pack bounds.
  #
  # The standard floor is sized from the measured idle footprint of a
  # non-enterprise instance with margin, not from its peak — over-reserving here
  # is what exhausts a box's schedulable memory and caps how many tenants fit.
  #
  # Both tiers sit well above a 2x ceiling-to-floor ratio, which is the point
  # where the tuist.dev/memory-ceiling-mib bin-pack overtakes the native
  # requests.memory pack and becomes the constraint that decides how many
  # instances fit on a box. Floors below that ratio buy reclaimable headroom and
  # kernel protection sized to real use, not extra tenants.
  #
  # Floors are standing reservations, not burst sizes, so they are set from the
  # 14-day peak working set of the instances on each plan rather than from what
  # those instances might one day want. An instance that runs hot spends its time
  # above its floor, which is the intended shape — memory above the floor is
  # best-effort and reclaimed from whoever is furthest above their own.
  #
  # Ceilings are what Kura sizes its admission pools from, so they set how large
  # a burst an instance absorbs before it sheds. Each is kept clear of the
  # measured peak by more than the pressure machine's 0.9x recovery hysteresis,
  # or one burst that trips shedding stays shedding for its whole duration.
  #
  # Measured peaks: enterprise instances run at whatever ceiling they are given
  # (1900-2025 MiB against the current 2Gi), the busiest pro instance reaches
  # ~1220 MiB, and air instances sit at ~150 MiB.
  @enterprise_memory_floor_mib 1024
  # Pro and Enterprise share the paid ceiling, so a busy Pro account absorbs
  # the same burst an Enterprise one does. The floor is not raised with it:
  # Kura sizes its fixed transient pool, the one materialized reads reserve
  # from, from the floor, so Pro keeps the floor that pool was sized on.
  @pro_memory_floor_mib 512
  @paid_memory_ceiling_mib 4096
  # How far the kura-controller may raise a paid plan's floor when the
  # instance's reads queue on the admission pool Kura sizes from it and shed
  # (`memory_autosize.go`). Replaying production's demand through it, the one
  # enterprise account that sheds needed 3072 MiB; the rest stayed on the plan
  # floor. Each MiB of raise also raises the ceiling by four, since Kura's pool
  # cannot exceed a quarter of it. Air keeps a fixed floor.
  @enterprise_memory_floor_max_mib 4096
  @pro_memory_floor_max_mib 2048
  # Air, and the fallback for any plan without its own profile.
  @standard_memory_floor_mib 256
  @standard_memory_ceiling_mib 768
  # CPU ceilings become the pod's limits.cpu. There is no floor here: the
  # controller observes requests.cpu per instance, so the plan grants only the
  # burst bound. Each sits several times over its plan's measured 14-day peak
  # (631m enterprise, 53m pro, 1-2m air, all 15-second averages) because a CFS
  # quota is not work-conserving: one set near real use stalls a burst on an
  # otherwise idle box. Pro shares the enterprise ceiling so the paid plans
  # burst alike. As a share of the smallest managed box, 11 cores: 36% paid,
  # 9% Air.
  @paid_cpu_ceiling_milli 4000
  @standard_cpu_ceiling_milli 1000
  # Filesystem quota one replica of a cache instance reserves, per plan. The
  # claim covers the whole data volume, not just the cache: Kura's artifact ring
  # shares it with the upload staging directory and the RocksDB index, and the
  # provisioner reserves those before deriving the ring budget it hands the pod
  # (see `cas_capacity_bytes/1` in the Kubernetes controller provisioner). The
  # rings these leave are 13.1 GiB for enterprise and pro and 3.4 GiB for air.
  #
  # These are where an account starts, not what it ends up with:
  # `Tuist.Kura.ClaimSizing` grows the claim from measured shedding, and it
  # acts within the hour when a ring is badly undersized. That is what lets
  # them start this small, and starting small is what a claim being an
  # admission decision demands — every replica requests its claim as
  # `ephemeral-storage`, so an oversized quota does not waste disk, it refuses
  # to place instances that would have fitted.
  #
  # Pro starts with Enterprise rather than Air because a paid account's first
  # module cache warm is the working set it arrives with: a Pro account's switch
  # off the legacy module cache on 2026-11-25 overran a 3.4 GiB ring in one
  # warm, and every resize that followed rebuilt the cache it was growing. A paid
  # plan still buys room to grow past that: `Tuist.Kura.ClaimSizing` lets a
  # paid account that proves it grow four times past where Air stops.
  #
  # Enterprise's and Pro's are a power of two so that growth lands squarely.
  # Past `fast_growth_until` sizing clamps a step at twice the current claim,
  # so a ladder of doubles reaches each plan's ceiling exactly, where an
  # off-ladder constant spends most of a step being clamped short of it. Air's
  # is not (6, then straight to its projection up to the 64Gi ceiling): it is the smallest
  # claim that keeps the full reserve below, and three quarters of the volumes
  # at the floor never evict off it.
  #
  # Measured on 2026-08-20 rather than projected, and the measurement is why
  # they came down. Every provisioned Kura instance was enterprise then, and
  # six of the ten held under 2.4 GiB against a 40 GiB ring: the reserve those
  # instances stood on was refusing neighbours it never used. Air's own volume
  # comes from the legacy lane, where 55 air accounts uploaded anything at all
  # in 30 days: the median moves 0.17 GiB a day, which a 3.4 GiB ring holds for
  # three weeks.
  #
  # The tier is long-tailed, and the tail is no longer left where it lands. Its
  # p90 moves 2.5 GiB a day and its heaviest account 21.7 GiB, which this ring
  # holds for hours rather than weeks — so sizing grows those accounts off the
  # starting value instead, up to the ceiling their plan funds. What the
  # constant has to serve is the account the tier is actually full of.
  #
  # Air is the floor as well as the default, and it came down from 8Gi on
  # 2026-11-17 because the small volumes were most of the gap between reserved
  # and used disk: of the 226 production volumes at 8Gi, 169 evicted nothing in
  # 30 days and 158 peaked under 60% of a 6Gi claim. It stops at 6Gi rather
  # than lower because of the reserve, not the cache. Staging keeps a 2 GiB
  # floor so a max-size module upload still fits (`staging_bytes/1` in the
  # Kubernetes controller provisioner), one rotation segment takes another
  # 512 MiB, and Kura will not run a ring under five segments (2.5 GiB): a 6Gi
  # claim leaves a 3.4 GiB ring with all three intact, and a 4Gi claim would
  # leave under 1.5 GiB, short of the floor. Instances already built keep the
  # claim pinned on them; only new and returning instances start here, and
  # sizing shrinks the rest on its usual occupancy evidence.
  @enterprise_storage_claim "16Gi"
  @pro_storage_claim "16Gi"
  @air_storage_claim "6Gi"

  # Which countries `accounts.region == :europe` accepts a datacenter in. The
  # European Economic Area plus Switzerland and the United Kingdom, because
  # that is the boundary the setting is answering for in a security review.
  @european_countries ~w[
    AT BE BG CH CY CZ DE DK EE ES FI FR GB GR HR HU IE IS IT LI LT LU LV MT NL
    NO PL PT RO SE SI SK
  ]

  @managed_region_specs [
    # US East (Vint Hill VA) and US West (Hillsboro OR) run on OVH bare metal:
    # their own OVH fleets (kura-us-east / kura-us-west node pools), local-NVMe
    # storage, a hostNetwork regional gateway bound to the box's public IP (OVH
    # has no Hetzner LB), and two bounded-size replicas — the same bare-metal
    # shape as eu-west (Dedibox) and ca-east (OVH BHS). The region
    # ids, cluster_ids, ingress classes, and public hostnames are unchanged from
    # the former Hetzner backing, so the cutover is invisible to customers. Only
    # production serves these regions (TUIST_KURA_AVAILABLE_REGIONS), so the
    # switch is prod-only.
    %{
      id: "us-east",
      aws_region: "us-east-1",
      display_name: "US East",
      cluster_id: "us-east-1",
      ingress_class_name: "kura-us-east",
      node_pool: "kura-us-east",
      storage_class: "scw-local-nvme",
      gateway: :host_network,
      replicas: 2,
      # Egress governance on the shared box (Advance-1 ~3 Gbit/s public NIC):
      # the enterprise per-tenant floor (uniform across regions) is bin-packed as
      # the tuist.dev/egress-mbps request; egress_burst_mbps is the Cilium burst
      # ceiling (~half the NIC) every tenant gets.
      egress_guaranteed_mbps: @enterprise_egress_floor_mbps,
      egress_burst_mbps: 1500,
      # OVH Vint Hill, Virginia.
      country: "US",
      subdivision: "US-VA"
    },
    %{
      id: "us-west",
      aws_region: "us-west-2",
      display_name: "US West",
      cluster_id: "us-west-1",
      ingress_class_name: "kura-us-west",
      node_pool: "kura-us-west",
      storage_class: "scw-local-nvme",
      gateway: :host_network,
      replicas: 2,
      # Egress governance on the shared box (Advance-1 ~3 Gbit/s public NIC):
      # the enterprise per-tenant floor (uniform across regions) is bin-packed as
      # the tuist.dev/egress-mbps request; egress_burst_mbps is the Cilium burst
      # ceiling (~half the NIC) every tenant gets.
      egress_guaranteed_mbps: @enterprise_egress_floor_mbps,
      egress_burst_mbps: 1500,
      # OVH Hillsboro, Oregon.
      country: "US",
      subdivision: "US-OR"
    },
    # Production EU West runs on OVH in Gravelines, retaining the historical
    # `kura-dedibox` pool selector and local-NVMe storage. Its hostNetwork
    # regional gateway publishes the OVH nodes' public IPs,
    # and two bounded-size replicas so a rolling deploy fails the cache Service
    # over to the warm standby instead of dropping traffic while the primary pod
    # restarts. Both replicas of an account stay co-located on its box (controller
    # pod affinity); the standby covers gapless deploys, not box loss (a dead box's
    # cache regenerates / backfills from cross-region peers).
    #
    # Named `eu-central` until 2026-09-09, after the Hetzner Falkenstein pool it
    # started on; the Dedibox cutover moved it to Paris and kept the name. The
    # rename rewrote the id on every row and changed the cluster id, so every
    # account's public hostname moved with it. `provisioner_node_ref` was left
    # alone: it is an opaque handle on the KuraInstance and its volumes, so each
    # instance kept its name and its data, and takes the new name when placement
    # next moves it.
    %{
      id: "eu-west",
      aws_region: "eu-west-3",
      display_name: "EU West",
      cluster_id: "eu-west-1",
      ingress_class_name: "kura-eu-west",
      node_pool: "kura-dedibox",
      storage_class: "scw-local-nvme",
      gateway: :host_network,
      replicas: 2,
      # Egress governance on the shared box (~1 Gbit/s NIC): the enterprise
      # per-tenant floor (uniform across regions) is bin-packed as the
      # tuist.dev/egress-mbps request; egress_burst_mbps is the Cilium burst ceiling.
      egress_guaranteed_mbps: @enterprise_egress_floor_mbps,
      egress_burst_mbps: 500,
      # OVHcloud Gravelines, Hauts-de-France.
      country: "FR",
      subdivision: "FR-HDF"
    },
    # Canada East (Beauharnois / OVHcloud BHS) on OVH bare metal: the
    # `kura-ca-east` node pool (the `ovhFleet`), local-NVMe storage, and a
    # hostNetwork regional gateway bound to the box's public IP (OVH has no
    # Hetzner LB) — the same bare-metal shape as eu-west on OVH. The
    # provider (OVH) is an implementation detail behind the geographic id. Gated
    # by TUIST_KURA_AVAILABLE_REGIONS (staging/canary-only while the integration
    # is validated; production serves us-east/us-west on their own OVH fleets).
    %{
      id: "ca-east",
      aws_region: "ca-central-1",
      display_name: "Canada East",
      cluster_id: "ca-east-1",
      ingress_class_name: "kura-ca-east",
      node_pool: "kura-ca-east",
      storage_class: "scw-local-nvme",
      gateway: :host_network,
      replicas: 2,
      # Egress governance on the shared box (SYS-1 ~1 Gbit/s NIC): the
      # enterprise per-tenant floor (uniform across regions) is bin-packed as the
      # tuist.dev/egress-mbps request; egress_burst_mbps is the Cilium burst ceiling.
      egress_guaranteed_mbps: @enterprise_egress_floor_mbps,
      egress_burst_mbps: 500,
      # OVHcloud BHS, Beauharnois, Quebec.
      country: "CA",
      subdivision: "CA-QC"
    },
    # Asia Pacific Southeast (Singapore / OVHcloud SGP) on OVH bare metal: the
    # `kura-ap-southeast` node pool (an `ovhFleets` entry), local-NVMe storage,
    # and a hostNetwork regional gateway bound to the box's public IP — the same
    # bare-metal shape as the other OVH regions. The id matches the legacy cache
    # fleet's `cache-ap-southeast.tuist.dev` endpoint, so an account moved off
    # the legacy lane keeps the region name it already knows.
    #
    # No storage-region preference names this region: `accounts.region` is
    # `all | europe | usa`, and none of the three derives to Asia Pacific. What
    # places accounts here is where their traffic comes from — `Tuist.Kura.Origins`
    # counts the origin, `Tuist.Kura.OriginMap` maps APAC to this region first,
    # and an account whose residency constrains nothing resolves here without an
    # operator. Air reaches it on the same rule as every other plan: what bounds
    # a region is the disk `Tuist.Kura.Admission` can actually find there, not
    # the tier of the account asking.
    #
    # Two further routes reach it, exactly as they reach us-west: an operator
    # pinning an account's resolved region with
    # `AccountPolicies.assign_service_region/4`, which carries plan checks, audit
    # and versioning; and a customer picking the region in account settings, which
    # goes through `selectable/0` and never consults AccountPolicies.
    %{
      id: "ap-southeast",
      aws_region: "ap-southeast-1",
      display_name: "Asia Pacific Southeast",
      cluster_id: "ap-southeast-1",
      ingress_class_name: "kura-ap-southeast",
      node_pool: "kura-ap-southeast",
      storage_class: "scw-local-nvme",
      gateway: :host_network,
      # Two, like every other managed region. Nothing else serves this region
      # while a replica restarts — Kura is terminal storage and a miss is a 404,
      # not an origin fetch — so the standby is what keeps a rolling restart
      # from costing every account in the region a cache miss.
      #
      # It also bounds how many accounts fit: `Capacity.resident_gib/2` is
      # claim x replicas and each replica requests its full claim as
      # ephemeral-storage, so an enterprise account reserves 100 GiB of the
      # region's disk and a pro one 60 GiB.
      replicas: 2,
      # Egress governance on the shared box: the enterprise per-tenant floor
      # (uniform across regions) is bin-packed as the tuist.dev/egress-mbps
      # request; egress_burst_mbps is the Cilium burst ceiling, half the box's
      # public bandwidth. Public is the number that matters: the NIC links at
      # 25 Gbit/s, but that is the vRack side, and a cache serves the 1 Gbit/s
      # public path. Same shape as ca-east, the other ~1 Gbit region.
      egress_guaranteed_mbps: @enterprise_egress_floor_mbps,
      egress_burst_mbps: 500,
      # OVHcloud SGP, Singapore. No subdivision: Singapore is a city-state whose
      # ISO 3166-2 codes are the five CDC statistical districts rather than
      # anything a datacenter address resolves to, so the country code already
      # locates the node as precisely as the pair can. Stating a district would
      # be the guess this field exists to avoid (see `node_location/1`).
      country: "SG"
    },
    # South America West (Santiago / Vultr) on Vultr bare metal: the
    # `kura-sa-west` node pool, local-NVMe storage, and a hostNetwork regional
    # gateway bound to the box's public IP, the same bare-metal shape as the OVH
    # regions. The id matches the legacy cache fleet's `cache-sa-west.tuist.dev`
    # endpoint, so an account moved off the legacy lane keeps the region name it
    # already knows.
    #
    # Vultr rather than OVH or Scaleway because neither sells in South America:
    # OVH's own datacenter availability API lists bhs, ca-east-tor-a,
    # eu-west-par-*, fra, gra, hil, lon, rbx, sbg, sgp, syd, waw and ynm, and
    # Scaleway and Hetzner have no presence there either.
    #
    # Nothing DERIVES here, exactly as with us-west and ap-southeast:
    # `accounts.region` is `all | europe | usa`, none of which resolves to South
    # America. An account reaches it through an explicit
    # `AccountPolicies.assign_service_region/4`, through a customer picking it in
    # account settings via `selectable/0`, or through a placement proposal.
    %{
      id: "sa-west",
      aws_region: "sa-east-1",
      display_name: "South America West",
      cluster_id: "sa-west-1",
      ingress_class_name: "kura-sa-west",
      node_pool: "kura-sa-west",
      storage_class: "scw-local-nvme",
      gateway: :host_network,
      replicas: 2,
      # Egress governance on the shared box. Unlike the OVH and Dedibox regions,
      # which buy unmetered public bandwidth, this plan meters a 10 TB/month
      # quota; the box's NIC links at 25 Gbit/s, so the quota rather than the
      # link is what binds. 500 Mbps is the same conservative burst ceiling
      # ap-southeast and ca-east carry, and it is provisional until the region
      # serves enough traffic to measure. South America moved ~150 GiB a month on
      # the legacy lane, so the quota has roughly 68x headroom at today's volume.
      egress_guaranteed_mbps: @enterprise_egress_floor_mbps,
      egress_burst_mbps: 500,
      # Vultr Santiago, Chile. Región Metropolitana de Santiago, where the
      # datacenter sits.
      country: "CL",
      subdivision: "CL-RM"
    },
    # EU East (Warsaw / OVHcloud WAW) on OVH bare metal: the `kura-eu-east` node
    # pool (an `ovhFleets` entry), local-NVMe storage, and a hostNetwork regional
    # gateway bound to the box's public IP, the same bare-metal shape as us-east
    # and us-west.
    #
    # Serves the east of the OriginMap's europe split: the Baltics, the Nordics,
    # and everything east of Germany. eu-west is in Paris, so those origins
    # read across the continent today, Vilnius being 400km from Warsaw and 1600
    # from Paris.
    #
    # OVH rather than Vultr, unlike sa-west: OVH sells in Warsaw, so the region
    # reuses the OVHDedicatedMachine kind, its prep tooling and its unmetered
    # bandwidth instead of adding a metered provider where an unmetered one is
    # available.
    %{
      id: "eu-east",
      aws_region: "eu-central-1",
      display_name: "EU East",
      cluster_id: "eu-east-1",
      ingress_class_name: "kura-eu-east",
      node_pool: "kura-eu-east",
      storage_class: "scw-local-nvme",
      gateway: :host_network,
      replicas: 2,
      # Egress governance on the shared box (Advance-1 ~3 Gbit/s public NIC), the
      # same shape us-east and us-west carry on the same range.
      egress_guaranteed_mbps: @enterprise_egress_floor_mbps,
      egress_burst_mbps: 1500,
      # OVHcloud WAW, Warsaw, Masovian Voivodeship.
      country: "PL",
      subdivision: "PL-MZ"
    },
    # US Central (Chicago / Vultr ORD) on Vultr bare metal: the `kura-us-central`
    # node pool (a `vultrFleets` entry), local-NVMe storage, and a hostNetwork
    # regional gateway bound to the box's public IP. The id matches the legacy
    # cache fleet's `cache-us-central.tuist.dev` endpoint, which was also in
    # Chicago, so an account moved off the legacy lane keeps the region name it
    # already knows.
    #
    # Vultr rather than OVH because no provider in the fleet sells bare metal in
    # the US interior: OVH's datacenter availability API lists vin and hil in the
    # United States, Hetzner sells Ashburn and Hillsboro, and Dedibox is EU-only.
    # Chicago is where the interior's CI runs, and neither Vint Hill nor
    # Hillsboro reaches it well.
    %{
      id: "us-central",
      aws_region: "us-east-2",
      display_name: "US Central",
      cluster_id: "us-central-1",
      ingress_class_name: "kura-us-central",
      node_pool: "kura-us-central",
      storage_class: "scw-local-nvme",
      gateway: :host_network,
      replicas: 2,
      # Same metered plan as sa-west: a 10 TB/month egress quota rather than the
      # unmetered bandwidth the OVH and Dedibox regions buy, so the quota rather
      # than the link binds. Vultr pools the quota account-wide, so sa-west's
      # unused allowance covers a burst here. 500 Mbps matches sa-west and is
      # provisional until the region serves enough to measure.
      egress_guaranteed_mbps: @enterprise_egress_floor_mbps,
      egress_burst_mbps: 500,
      # Vultr ORD, Chicago, Illinois.
      country: "US",
      subdivision: "US-IL"
    }
  ]
  # Private runner caches use the ordinary managed two-replica rollout and
  # continuous account mesh replication. Their regional gateway admits the
  # runner network and publishes a stable per-account private hostname.
  # The control plane provisions exactly one of
  # these per account whose runner jobs run beside the region (see
  # `Tuist.Kura.RunnerCache`) and the runner dispatch hands the URL back as
  # `cache_endpoint_url`.
  #
  # `runner_platforms` declares which runner fleets a region's nodes are
  # provisioned for and routed to — the cluster-locality boundary from
  # the runner's side. A region only serves fleets whose runtime is
  # network-adjacent to its node pool: the rack sites' regions sit beside
  # their Mac minis, so they serve `:macos` only — handing their URL to a
  # Linux runner would route cache traffic across the WAN, which is worse
  # than the public ingress it's meant to replace.
  #
  # Linux runners have no private cache region. `hetzner-staging-runners`
  # was one, on the staging cluster's Hetzner node pool, but that pool is
  # gone and its spec is now a retired tombstone. `scw-fr-par-runners`, on
  # Scaleway Elastic Metal beside the rented Apple-Silicon fleet, retired
  # the same way once every macOS job moved to a rack site.
  #
  # Each rack site's cache, on its storage node beside the site's minis, one
  # region per site named after it (`<site>-runners`, on node pool
  # `rack-storage-<site>`). Only the site's runner pools take it
  # (`Tuist.Runners.Catalog.fleet_site/1`) and only accounts on the
  # `runner_site` or `runner_site_cache` flag get a node, at every available
  # site once their cache traffic comes from any rack
  # (`Tuist.Kura.RunnerCache`). The display name and the site ID reach customers,
  # so neither names the facility, the city or the provider.
  #
  # The storage node is an ordinary cluster node: it runs Cilium, and the
  # rack edge forwards the cluster's tunnel, health and kubelet ports to it
  # on the site's public address (`rackLinuxFleet` in the tuist chart). So
  # the cache joins the account mesh pod to pod like any other region's and
  # reaches the server and the trace collector through their Services.
  #
  # The first site's region spans every site: `ber1-runners` keeps its id,
  # cluster id and private host (so its instances keep their names, their
  # volumes and the URLs running jobs hold) and runs two replicas, one per
  # site's storage node (`replica_spread_topology_key`), on the nodes labelled
  # `tuist.dev/kura-runner-region`. Only the controller's selected primary
  # serves (the Service and the gateways point at that one pod), so each
  # site's Macs reach it through their own site's gateway: the first site's
  # through the private host, every other site's through an entrance on its
  # gateway (`entrance_sites`). Until the sites have a private link, one rack's
  # traffic crosses both sites' internet ports to the other's primary, and a
  # rollout can move which rack that is. The other sites' own regions
  # (`larch-runners`) are retired tombstones: their nodes are gone, but usage
  # billing still reads their ids as private (`UsageMeters`), and the reconciler
  # resolves stored rows through them; see
  # infra/kura-controller/rack-runner-region.md.
  @rack_sites [
    # The machines segment of each site, where its minis sit
    # (infra/rack-switch-fleet/sites/<site>.json).
    %{site: "ber1", display_name: "Alder rack (runner cache)", client_cidr: "10.10.0.0/24"},
    # Retired: larch-store-a holds ber1-runners' second replicas, and larch's
    # jobs reach them through ber1-runners' entrance on larch's gateway.
    %{site: "larch", display_name: "Larch rack (runner cache)", client_cidr: "10.20.0.0/24", retired: true}
  ]

  rack_site_region_specs =
    for rack <- @rack_sites do
      %{
        id: "#{rack.site}-runners",
        site: rack.site,
        replicas: 1,
        ingress_class_name: "kura-#{rack.site}-runners",
        display_name: rack.display_name,
        cluster_id: rack.site,
        node_pool: "rack-storage-#{rack.site}",
        # The rack CSI release must be installed and this region explicitly
        # enrolled in LVM before encrypted volumes are provisioned.
        encrypted_volumes: false,
        # The node's XFS /data, through the same local-path class as
        # the other bare-metal pools.
        storage_class: "scw-local-nvme",
        # Sized by the account's claim like scw-fr-par-runners. With one
        # replica a raised claim rebuilds the volume, which refills from
        # the account's other regions.
        storage_size: "50Gi",
        storage_governed: true,
        # Sized per plan like the public bare-metal regions: the merged region
        # puts a replica of every rack account on each site's storage node, so
        # a flat 2Gi floor fills 16 GB larch-store-a with five accounts. The
        # nodes advertise no tuist.dev/memory-ceiling-mib budget, so ceilings
        # are not bin-packed.
        memory_governed: true,
        runner_platforms: [:macos],
        data_plane: :private_gateway,
        client_cidrs: [rack.client_cidr],
        # The other sites' gateways publish this site's nodes as a fallback
        # for jobs there (`Tuist.Kura.runner_cache_endpoint_url/3`). Until the
        # sites have a private link that traffic crosses both sites' internet
        # ports, so each response is capped (~52 Mbit/s). There is no
        # connection limit: ingress-nginx counts each concurrent HTTP/2
        # request as a connection, so 16 refused a build's parallel cache
        # lookups with HTML 503s past the sixteenth (measured, 2026-11).
        entrance_rate_limit_kbps: 6400,
        retired: Map.get(rack, :retired, false),
        tolerations: [
          %{"key" => "tuist.dev/rack-storage", "operator" => "Exists", "effect" => "NoSchedule"}
        ],
        country: "DE",
        subdivision: "DE-BE"
      }
    end

  [%{site: home_site} | other_racks] = @rack_sites

  rack_site_region_specs =
    Enum.map(rack_site_region_specs, fn
      %{site: ^home_site} = spec ->
        Map.merge(spec, %{
          display_name: "Rack sites (runner cache)",
          # A standby at the other site, so a rollout fails over rather than
          # going dark, and a dark site leaves the other serving.
          replicas: 2,
          node_selector: %{"tuist.dev/kura-runner-region" => "#{home_site}-runners"},
          replica_spread_topology_key: "tuist.dev/rack-storage",
          # The gateway that serves the private host runs on this site's node
          # alone, whichever site the primary is at.
          gateway_node_selector: %{@managed_region_node_pool_label => "rack-storage-#{home_site}"},
          entrance_sites:
            for rack <- other_racks do
              %{
                site: rack.site,
                ingress_class_name: "kura-#{rack.site}-runners",
                client_cidrs: [rack.client_cidr],
                node_selector: %{@managed_region_node_pool_label => "rack-storage-#{rack.site}"}
              }
            end,
          # An entrance here is its site's own front door rather than a
          # fallback, so it carries the site's traffic unthrottled.
          entrance_rate_limit_kbps: nil,
          entrance_connection_limit: nil
        })

      spec ->
        spec
    end)

  @rack_site_region_specs rack_site_region_specs

  @private_region_specs [
                          # A catalog tombstone. The rented Mac fleet it sat beside is gone (every
                          # macOS job runs on a rack site), so the region is retired: it is never
                          # offered for provisioning, and the reconciler destroys the servers left
                          # in it while its node pool still exists to run their teardown.
                          %{
                            id: "scw-fr-par-runners",
                            retired: true,
                            replicas: 2,
                            ingress_class_name: "kura-runners",
                            display_name: "Scaleway fr-par (runner cache)",
                            cluster_id: "scw-fr-par",
                            node_pool: "kura-scw-fr-par",
                            # The pool runs on Scaleway Elastic Metal (bare metal), which can't
                            # attach scw-bssd block volumes — and a regenerable cache wants fast
                            # local NVMe anyway. Per-account PVs come from the node's local NVMe
                            # via the local-path provisioner (`scw-local-nvme` StorageClass,
                            # installed on the pool out-of-band).
                            storage_class: "scw-local-nvme",
                            # Conservative accounting for legacy rows without a pin or loaded account.
                            # Governed provisioning still uses the account claim, not this fallback.
                            storage_size: "50Gi",
                            storage_governed: true,
                            memory_governed: true,
                            runner_platforms: [:macos],
                            # Tart VMs use the PN gateway hostname; retain allocated NodePorts for
                            # jobs that received the former node-address URL before migration.
                            data_plane: :private_gateway,
                            expose_node_port: true,
                            client_cidrs: ["172.16.0.0/22"],
                            # Per-account egress ceiling (Cilium bandwidth manager). The pool's
                            # node NIC is shared by every tenant pod on it; the cap keeps one
                            # account's restore burst from starving the rest. Conservative
                            # against the Elastic Metal node's 10G PN (~13 tenants at the cap
                            # before the NIC binds), so there's headroom to raise it.
                            egress_burst_mbps: 750,
                            # The pool's nodes carry a `tuist.dev/runner-cache=true:NoSchedule`
                            # taint so general workloads stay off this shared-NIC, egress-capped
                            # node; the cache pods tolerate it (node_selector already pins them
                            # here). Matches the `tuist.dev/macos` / `runner-tier` taint pattern.
                            tolerations: [
                              %{"key" => "tuist.dev/runner-cache", "operator" => "Exists", "effect" => "NoSchedule"}
                            ],
                            # Scaleway Elastic Metal fr-par-1, Paris.
                            country: "FR",
                            subdivision: "FR-IDF"
                          }
                        ] ++
                          @rack_site_region_specs ++
                          [
                            # A catalog tombstone for runner-cache rows created before the staging
                            # Hetzner runner pool was retired. It is never offered for provisioning,
                            # but keeping the original cluster identity lets the reconciler observe and
                            # delete the old KuraInstance resources instead of failing every tick with
                            # `:not_found` while resolving their stored region.
                            %{
                              id: "hetzner-staging-runners",
                              display_name: "Hetzner staging (retired runner cache)",
                              cluster_id: "staging",
                              node_pool: "kura",
                              storage_class: @managed_region_storage_class,
                              storage_size: "20Gi",
                              runner_platforms: [:linux],
                              retired: true
                            }
                          ]

  @doc "All registered regions."
  def all, do: managed_regions() ++ [local_controller_region()]

  @doc """
  Regions exposed in the current runtime environment. Dev/test sees
  only the controller-backed local region so a developer can't
  accidentally provision into managed infrastructure. Managed runtimes
  expose only the region IDs enabled through
  `TUIST_KURA_AVAILABLE_REGIONS`.
  """
  def available do
    if Tuist.Environment.dev?() or Tuist.Environment.test?() do
      [local_controller_region()]
    else
      available_region_ids = MapSet.new(Tuist.Environment.kura_available_region_ids())

      Enum.filter(managed_regions(), &(not retired?(&1) and MapSet.member?(available_region_ids, &1.id)))
    end
  end

  @doc """
  Regions a customer may explicitly select in the UI. This is
  `available/0` minus regions the control plane manages on the
  customer's behalf (the private runner-cache regions, which are
  provisioned automatically when an account turns on runners and are
  reachable only over the cluster's internal DNS — there is no public
  endpoint for a developer to point the CLI at). `create_server/1`
  still accepts these regions through `available/0`; they're only
  hidden from the picker.
  """
  def selectable, do: Enum.reject(available(), &private?/1)

  @doc """
  True iff the region has no public endpoint and is reachable only over
  the cluster's internal DNS (today: the runner-cache regions, which
  serve the in-cluster runner fleet). Private regions are managed by
  the control plane rather than picked by customers, skip the public
  DNS/HTTPS readiness probe at activation, and never mirror their URL
  into `account_cache_endpoints` (CLI-facing; developer machines can't
  reach the in-cluster endpoint).
  """
  def private?(%__MODULE__{provisioner_config: config}), do: config[:private] == true
  def private?(_), do: false

  @doc """
  True iff `endpoint` is a private region's hostname, which is the cache
  endpoint a runner build reports when its cache traffic went to the site's
  runner cache rather than to a public region.
  """
  def private_endpoint?(endpoint) when is_binary(endpoint) do
    with %URI{host: host} when is_binary(host) <- URI.parse(endpoint),
         [label | _] <- String.split(host, ".") do
      suffix = managed_region_host_suffix()
      Enum.any?(all(), &(private?(&1) and String.ends_with?(label, "-" <> &1.id <> suffix)))
    else
      _ -> false
    end
  end

  def private_endpoint?(_endpoint), do: false

  @doc """
  True iff the region's instances join the controller-managed per-account peer
  mesh (replicate with the account's other nodes under one per-account CA).
  """
  def mesh?(%__MODULE__{provisioner_config: %{mesh: mesh}}) when is_boolean(mesh), do: mesh
  def mesh?(_), do: false

  @doc """
  The `%{floor_mib:, ceiling_mib:, floor_max_mib:}` memory profile for a
  billing plan. `floor_max_mib` bounds the floor the kura-controller learns from
  the instance's demand; a value equal to the floor keeps it fixed.

  Every plan gets a profile, so this is a sizing decision rather than a feature
  grant. The paid plans share the larger ceiling, which sets how large a burst
  an instance absorbs. Each plan reserves its own floor, and every plan other
  than `:enterprise` and `:pro`, `:air` included, takes the smallest profile.
  Unknown plans fall there too, which is the safe side on a shared box.
  """
  def memory_profile(:enterprise),
    do: %{
      floor_mib: @enterprise_memory_floor_mib,
      ceiling_mib: @paid_memory_ceiling_mib,
      floor_max_mib: @enterprise_memory_floor_max_mib
    }

  def memory_profile(:pro),
    do: %{
      floor_mib: @pro_memory_floor_mib,
      ceiling_mib: @paid_memory_ceiling_mib,
      floor_max_mib: @pro_memory_floor_max_mib
    }

  def memory_profile(_plan),
    do: %{
      floor_mib: @standard_memory_floor_mib,
      ceiling_mib: @standard_memory_ceiling_mib,
      floor_max_mib: @standard_memory_floor_mib
    }

  @doc """
  The `limits.cpu` in millicores for a billing plan.

  The counterpart to `memory_profile/1`'s ceiling, and the burst bound half of
  the same pair egress already has: a floor that is guaranteed and a ceiling
  that is enforced. The floor has no entry here because the controller observes
  it per instance rather than granting it per plan.
  """
  def cpu_ceiling_milli(plan) when plan in [:enterprise, :pro], do: @paid_cpu_ceiling_milli
  def cpu_ceiling_milli(_plan), do: @standard_cpu_ceiling_milli

  @doc """
  True iff the region sizes its instances per tier rather than taking the
  controller's default memory profile.

  The shared bare-metal boxes do, because packing density is what constrains
  them. Elsewhere the default applies and no plan has to be resolved to render a
  manifest.
  """
  def memory_governed?(%__MODULE__{provisioner_config: config}), do: config[:memory_governed] == true

  def memory_governed?(_), do: false

  @doc """
  The `%{claim_size:}` storage profile for a billing plan: the filesystem quota
  each replica of that plan's cache instance reserves.

  Every plan gets a profile, the same way memory does. `:enterprise` and `:pro`
  have their own; every other plan takes air's, which is also the floor no
  instance is sized below. Unknown plans land there too, which is the side that
  admits rather than the side that refuses.
  """
  def storage_profile(:enterprise), do: %{claim_size: @enterprise_storage_claim}

  def storage_profile(:pro), do: %{claim_size: @pro_storage_claim}

  def storage_profile(_plan), do: %{claim_size: @air_storage_claim}

  @doc """
  The smallest claim any instance may be built with, whatever sets it.

  Air's claim, deliberately: the ladder's floor is already the smallest claim we
  are willing to run an instance on, and an operator override
  (`Tuist.Kura.PlacerClaims`) is not a reason to go under it. Tying the two
  together rather than repeating a number means the bound follows the ladder if
  the ladder moves, which it has.

  What stops the floor going lower is the reserve rather than the cache. Staging
  and one rotation segment come out of a claim before the ring is sized, and
  Kura clamps its ring up to five segments; a claim too small to clear that
  leaves `cas_capacity_bytes/1` emitting no `KURA_CAS_CAPACITY_BYTES` at all and
  the runtime sizes its ring from the whole box instead, which is the failure
  that derivation exists to prevent. Staging scales with the claim above a
  2 GiB floor (`staging_bytes/1` in the Kubernetes controller provisioner), so
  the cliff sits at about 5.1Gi and air's 6Gi clears it by nearly two
  segments; `regions_test` asserts that against the derivation rather than
  against a number.
  """
  def minimum_storage_claim, do: @air_storage_claim

  @doc """
  Parses a Kubernetes storage quantity like `"24Gi"` into bytes.

  Lives here, beside the claims it measures, because both the manifest that
  derives a CAS budget from a claim and the validation that admits an operator's
  override have to read the same quantity the same way.
  """
  def parse_storage_quantity(value) when is_binary(value) do
    case Integer.parse(value) do
      {quantity, suffix} when quantity > 0 ->
        case storage_multiplier(String.trim(suffix)) do
          nil -> :error
          multiplier -> {:ok, quantity * multiplier}
        end

      _ ->
        :error
    end
  end

  def parse_storage_quantity(_value), do: :error

  defp storage_multiplier(""), do: 1
  defp storage_multiplier("Ki"), do: 1024
  defp storage_multiplier("Mi"), do: 1024 * 1024
  defp storage_multiplier("Gi"), do: 1024 * 1024 * 1024
  defp storage_multiplier("Ti"), do: 1024 * 1024 * 1024 * 1024
  defp storage_multiplier(_suffix), do: nil

  @doc """
  True iff the region sizes an instance's data volume from its account's plan
  rather than giving every instance the region's declared claim.

  The claim is fixed when the volume is created and pinned on the instance from
  there (`Tuist.Kura.Server`), so this decides what a *new* instance is built
  with — never what a running one is moved to.
  """
  def storage_governed?(%__MODULE__{provisioner_config: config}), do: config[:storage_governed] == true

  def storage_governed?(_), do: false

  @doc """
  True iff the region shapes its instances' egress: it declares a guaranteed
  floor, a burst ceiling, or both.

  Only these regions read an account's egress override — everywhere else the
  NIC is not shared with another tenant and there is nothing to arbitrate, so an
  override would describe a limit nothing applies.
  """
  def egress_governed?(%__MODULE__{} = region) do
    not is_nil(egress_guaranteed_mbps(region)) or not is_nil(egress_burst_mbps(region))
  end

  def egress_governed?(_), do: false

  @doc """
  The region's guaranteed egress floor in Mbit/s, or `nil` when it reserves
  none.

  This is the region's own number, before the account's entitlement gate and
  before any per-account override.
  """
  def egress_guaranteed_mbps(%__MODULE__{provisioner_config: config}), do: config[:egress_guaranteed_mbps]

  def egress_guaranteed_mbps(_), do: nil

  @doc """
  The region's burst ceiling in Mbit/s, or `nil` when it caps no tenant.
  """
  def egress_burst_mbps(%__MODULE__{provisioner_config: config}), do: config[:egress_burst_mbps]

  def egress_burst_mbps(_), do: nil

  @doc """
  True iff the region's nodes advertise a `tuist.dev/memory-ceiling-mib` budget,
  so its instances can bin-pack their memory ceilings against it.

  Deliberately separate from `memory_governed?/1`: the profile is a property of
  the account, while the budget is a property of the node pool, and only the
  pools the CAPI provider patches have one. Requesting the extended resource
  before a pool advertises it leaves every cache pod Pending, so this stays off
  until the provider that supplies the capacity has rolled.
  """
  def memory_ceiling_bin_packed?(%__MODULE__{provisioner_config: config}), do: config[:memory_ceiling_bin_packed] == true

  def memory_ceiling_bin_packed?(_), do: false

  @doc """
  Where the region's nodes physically are, as `%{country:, subdivision:}` ISO
  3166-1 alpha-2 / 3166-2 codes, or `nil` when the region declares no location.

  This is deployment configuration derived from the datacenter each fleet was
  ordered in, not something a node discovers about itself: Kura stamps the pair
  onto its OTel Resource verbatim. A region that moves datacenter must be
  updated here, because nothing downstream can detect the move.
  """
  def node_location(%__MODULE__{provisioner_config: %{country: country, subdivision: subdivision}})
      when is_binary(country) or is_binary(subdivision) do
    %{country: country, subdivision: subdivision}
  end

  def node_location(_region), do: nil

  @doc """
  Which residency group a region satisfies, derived from where its nodes are:
  `:europe`, `:usa`, or `:other` for a region neither group admits.

  `accounts.region` states where an account's artifacts may live, so this is
  the predicate that turns that promise into a set of regions rather than a
  single one. Two regions can satisfy the same promise — the United States
  holds both of the American regions — and a customer who answered "United
  States" for a security review said nothing about which coast.

  Derived from `node_location/1` rather than listed, so a region added to the
  catalog is admitted by the group its datacenter is actually in, and a region
  that moves datacenter changes group when its location is corrected.
  """
  def residency_group(%__MODULE__{} = region) do
    case node_location(region) do
      %{country: "US"} -> :usa
      %{country: country} when is_binary(country) -> if country in @european_countries, do: :europe, else: :other
      _ -> :other
    end
  end

  def residency_group(_region), do: :other

  @doc """
  Region ids whose datacenters satisfy `residency`. `:all` states no
  constraint, so it admits every public region.

  Read from the catalog rather than from what is currently served, because
  this answers a compliance question: whether a region may hold the account's
  data, not whether it is running today. Callers choosing where to place
  something intersect this with `available/0`.
  """
  def admitted_by_residency(residency) do
    all()
    |> Enum.reject(&(private?(&1) or retired?(&1)))
    |> Enum.filter(&(residency == :all or residency_group(&1) == residency))
    |> Enum.map(& &1.id)
    |> Enum.sort()
  end

  @doc "True iff the region remains in the catalog only to clean up stored resources."
  def retired?(%__MODULE__{retired: retired}), do: retired
  def retired?(_), do: false

  @doc """
  Ids of regions kept only as catalog tombstones. A tombstone exists so the
  reconciler can still resolve a stored server's cluster identity long enough
  to tear its resources down; servers left in one can never schedule, because
  the node pool the tombstone names is gone.
  """
  def retired_ids do
    all()
    |> Enum.filter(&retired?/1)
    |> Enum.map(& &1.id)
  end

  @doc "Maximum age of the controller observation used for private endpoint validation and dispatch."
  def private_endpoint_staleness_seconds, do: 120

  def observed_private_endpoint?(%__MODULE__{provisioner_config: config}), do: config[:data_plane] == :private_gateway

  def observed_private_endpoint?(_), do: false

  @doc """
  The public hostname this region's account peer plane is reachable at from
  outside the cluster, or `nil` for regions without a peer host template (the
  local controller and the private runner-cache regions). The controller
  publishes this host (`meshPublicPeerHost`) and covers it in the peer-cert SAN.
  """
  def peer_public_host(handle, %__MODULE__{
        provisioner_config: %{peer_public_host_template: template, cluster_id: cluster_id}
      })
      when is_binary(handle) do
    template
    |> String.replace("{account_handle}", String.downcase(handle))
    |> String.replace("{cluster_id}", cluster_id)
  end

  def peer_public_host(_handle, _region), do: nil

  @doc """
  The public peer URL (`https://<peer_public_host>:<peer_port>`) a self-hosted
  node dials to join this region's managed mesh, or `nil` when the region has
  no public peer host.
  """
  def peer_public_url(handle, %__MODULE__{} = region) do
    case peer_public_host(handle, region) do
      nil -> nil
      host -> "https://#{host}:#{@peer_port}"
    end
  end

  @doc """
  The client-facing URL a managed instance for `handle` serves on in this
  region, or `nil` for a region with no public host.

  Deterministic for `(account, region)`, which is what lets a stored endpoint
  row be attributed back to its region without carrying one.
  """
  def public_url(handle, %__MODULE__{provisioner_config: %{public_host_template: template, cluster_id: cluster_id}})
      when is_binary(handle) do
    host =
      template
      |> String.replace("{account_handle}", String.downcase(handle))
      |> String.replace("{cluster_id}", cluster_id)

    "https://" <> host
  end

  def public_url(_handle, _region), do: nil

  @doc """
  The public region beside the Linux runner hosts and the remote execution
  workers, all in OVH Gravelines. Linux CI jobs and remote actions read the
  account's instance here when it has one, and placement keeps one here for
  every account that uses that compute (`Tuist.Kura.Placement`).
  """
  def linux_compute_region, do: "eu-west"

  @doc """
  True iff this region's runner-cache nodes serve runner fleets of the
  given platform (`:linux` | `:macos`). Always `false` for public
  regions — they have no `runner_platforms` and are CLI-facing, not
  runner-facing. This is the dispatch-side locality gate: a runner only
  ever receives a `cache_endpoint_url` from a region that declared its
  platform, so a region pinned next to one fleet can't leak its
  in-cluster URL to a fleet on the wrong side of a WAN.
  """
  def serves_runner_platform?(%__MODULE__{retired: true}, _platform), do: false

  def serves_runner_platform?(%__MODULE__{runner_platforms: platforms}, platform) when is_list(platforms) do
    platform in platforms
  end

  def serves_runner_platform?(_, _), do: false

  @doc """
  The site a private region's nodes are racked at, beside that site's runner
  pools. `nil` for public regions and the retired private tombstones.
  """
  def site(%__MODULE__{site: site}), do: site
  def site(_), do: nil

  @doc """
  Every site whose runners a private region serves: its own site first, then
  the sites it reaches through an entrance on their gateway. `[]` for public
  regions.
  """
  def sites(%__MODULE__{site: site, provisioner_config: config}) when is_binary(site) do
    [site | Enum.map(config[:entrance_sites] || [], & &1.site)]
  end

  def sites(_), do: []

  @doc """
  The sites that publish the region's instances on their own gateway, as
  `%{site:, ingress_class_name:, client_cidrs:, node_selector:}`. A region
  that declares none is published on every other available rack site's
  region's gateway, which is the cross-site fallback.
  """
  def entrance_sites(%__MODULE__{provisioner_config: config} = region) do
    case config[:entrance_sites] do
      [_ | _] = sites ->
        sites

      _ ->
        site = site(region)

        if is_binary(site) do
          available()
          |> Enum.filter(fn other ->
            private?(other) and observed_private_endpoint?(other) and site(other) not in [nil, site] and
              is_binary(other.provisioner_config[:ingress_class_name]) and
              (other.provisioner_config[:client_cidrs] || []) != []
          end)
          |> Enum.sort_by(&site/1)
          |> Enum.map(fn other ->
            %{
              site: site(other),
              ingress_class_name: other.provisioner_config[:ingress_class_name],
              client_cidrs: other.provisioner_config[:client_cidrs],
              node_selector: gateway_node_selector(other)
            }
          end)
        else
          []
        end
    end
  end

  @doc """
  The nodes the region's own gateway runs on, which is where its private host
  resolves: its node selector unless its instances span more than that site.
  """
  def gateway_node_selector(%__MODULE__{provisioner_config: config}) do
    config[:gateway_node_selector] || config[:node_selector]
  end

  @doc """
  The node label an instance's replicas must each hold a different value of,
  or `nil` for a region that co-locates them.
  """
  def replica_spread_topology_key(%__MODULE__{provisioner_config: config}), do: config[:replica_spread_topology_key]
  def replica_spread_topology_key(_), do: nil

  @doc """
  The node label `account`'s replicas in the region must each hold a different
  value of: the region's own, or the hostname for an account on the
  `kura_replica_spread` flag in a region that co-locates, so one host loss
  leaves a copy. `nil` when they co-locate.
  """
  def replica_spread_topology_key(region, account) do
    cond do
      key = replica_spread_topology_key(region) -> key
      host_spread?(region, account) -> "kubernetes.io/hostname"
      true -> nil
    end
  end

  @doc """
  Whether `account` spreads its replicas one per host only because of the
  `kura_replica_spread` flag, in a region that would otherwise co-locate them.
  """
  def host_spread?(region, account) do
    is_nil(replica_spread_topology_key(region)) and not is_nil(account) and
      Tuist.FeatureFlags.kura_replica_spread_enabled?(account)
  end

  @doc "The region with the given ID in the current runtime, or `nil` if unavailable."
  def available_region(id) when is_binary(id), do: Enum.find(available(), &(&1.id == id))
  def available_region(_), do: nil

  @doc "True iff the given ID is available in the current runtime."
  def available?(id) when is_binary(id), do: not is_nil(available_region(id))
  def available?(_), do: false

  @doc "The region with the given ID, or `nil` if unknown."
  def get(id) when is_binary(id), do: Enum.find(all(), &(&1.id == id))
  def get(_), do: nil

  @doc "Tagged-tuple variant of `get/1`."
  def fetch(id) do
    case get(id) do
      nil -> {:error, :not_found}
      region -> {:ok, region}
    end
  end

  @doc "True iff the given ID is in the catalog."
  def exists?(id) when is_binary(id), do: not is_nil(get(id))
  def exists?(_), do: false

  defp managed_regions do
    Enum.map(
      Enum.map(@managed_region_specs, &managed_region/1) ++ Enum.map(@private_region_specs, &private_region/1),
      &(&1 |> configure_lvm() |> configure_thin())
    )
  end

  @doc "The node resource used to admit data volumes in this region."
  def disk_resource(%__MODULE__{provisioner_config: config}) do
    config[:disk_resource] || "ephemeral-storage"
  end

  @doc """
  Whether the region is listed in `TUIST_KURA_THIN_REGIONS` and runs on a
  node-local class, so its accounts may be selected for thin volumes.
  """
  def thin_volumes?(%__MODULE__{provisioner_config: config}), do: config[:thin_volumes] == true

  @doc """
  Whether `account`'s instance in the region is built on
  `kura-thin-encrypted-nvme`: the region is thin-capable and either every
  account in it is enrolled (`TUIST_KURA_THIN_ENROLLED_REGIONS`) or the account
  is on the `kura_thin_volumes` flag. The flag is read only in thin-capable
  regions that are not enrolled as a whole.
  """
  def thin_volumes?(%__MODULE__{provisioner_config: config} = region, account) do
    thin_volumes?(region) and
      (config[:thin_enrolled] == true or Tuist.FeatureFlags.kura_thin_volumes_enabled?(account))
  end

  # A region enrolled as a whole is thin-capable too, so listing it in
  # `TUIST_KURA_THIN_ENROLLED_REGIONS` alone is enough. `:thin_enrolled` is only
  # ever added, so a thin-capable region's config is unchanged when no region is
  # enrolled.
  defp configure_thin(%__MODULE__{provisioner_config: config} = region) do
    enrolled? = region.id in Tuist.Environment.kura_thin_enrolled_region_ids()

    if (enrolled? or region.id in Tuist.Environment.kura_thin_region_ids()) and
         config[:storage_class] in ["scw-local-nvme", "kura-lvm-nvme"] do
      config = Map.put(config, :thin_volumes, true)
      config = if enrolled?, do: Map.put(config, :thin_enrolled, true), else: config
      %{region | provisioner_config: config}
    else
      region
    end
  end

  defp configure_lvm(%__MODULE__{provisioner_config: config} = region) do
    if region.id in Tuist.Environment.kura_lvm_region_ids() and
         config[:storage_class] == "scw-local-nvme" do
      %{
        region
        | provisioner_config:
            Map.merge(config, %{
              storage_class: "kura-lvm-nvme",
              disk_resource: "tuist.dev/kura-disk",
              encrypted_volumes: true,
              replicas: max(Map.get(config, :replicas) || 2, 2)
            })
      }
    else
      region
    end
  end

  defp managed_region(spec) do
    host_suffix = managed_region_host_suffix()

    %__MODULE__{
      id: spec.id,
      display_name: spec.display_name,
      provisioner: KubernetesController,
      provisioner_config: %{
        cluster_id: spec.cluster_id,
        aws_region: Map.get(spec, :aws_region),
        hetzner_location: Map.get(spec, :hetzner_location),
        public_host_template: String.replace(@managed_region_public_host_template, "{env_suffix}", host_suffix),
        private_url_template: @in_cluster_url_template,
        grpc_public_host_template: String.replace(@managed_region_grpc_public_host_template, "{env_suffix}", host_suffix),
        peer_public_host_template: String.replace(@managed_region_peer_public_host_template, "{env_suffix}", host_suffix),
        ingress_class_name: spec.ingress_class_name,
        storage_class: Map.get(spec, :storage_class, @managed_region_storage_class),
        encrypted_volumes: Map.get(spec, :encrypted_volumes, true),
        gateway: Map.get(spec, :gateway, :hetzner),
        # The region's public peer failover IP (bare-metal regions only): the
        # stable IP self-hosted nodes resolve `peer.<host>` to, kept routed to a
        # healthy box by the CAPI provider. nil on the Hetzner cloud regions
        # (their public peer plane is a per-instance LoadBalancer instead).
        failover_ip: Tuist.Environment.kura_peer_failover_ip(spec.id),
        # These regions declare no claim of their own: every instance carries the
        # one it is built at, and an instance carrying none is sized from its
        # account's plan at render time rather than from a region-wide constant.
        # nil replicas for the multi-box Hetzner regions (controller default
        # applies); bare-metal regions set 2 (a warm standby for gapless deploys).
        replicas: Map.get(spec, :replicas),
        storage_size: Map.get(spec, :storage_size),
        disk_envelope_size: Map.get(spec, :disk_envelope_size),
        tuist_base_url: Tuist.Environment.kura_tuist_base_url(),
        node_selector: %{@managed_region_node_pool_label => spec.node_pool},
        # Tolerate the customer-facing cache nodes' taint so the cache pod
        # still schedules onto the dedicated (Dedibox/OVH) bare-metal node.
        tolerations: [
          %{"key" => "tuist.dev/kura-cache", "operator" => "Exists", "effect" => "NoSchedule"}
        ],
        # Per-pod egress governance on the shared bare-metal boxes: every
        # tenant gets the Cilium burst ceiling (a pod annotation); enterprise
        # tenants additionally reserve egress_guaranteed_mbps as a bin-packed
        # tuist.dev/egress-mbps request (gated in the provisioner via Entitlements)
        # against the node budget the CAPI provider advertises. The default,
        # bursty tenant runs best-effort under the ceiling alone. Both unset on
        # the Hetzner cloud regions (no shared-NIC contention to govern).
        pod_annotations: egress_bandwidth_pod_annotations(spec),
        egress_guaranteed_mbps: Map.get(spec, :egress_guaranteed_mbps),
        egress_burst_mbps: Map.get(spec, :egress_burst_mbps),
        country: Map.get(spec, :country),
        subdivision: Map.get(spec, :subdivision),
        # Packing density is what constrains the shared bare-metal boxes, so
        # their instances are sized per tier rather than taking the controller
        # default, and their ceilings are bin-packed against the node budget the
        # CAPI provider advertises. Per-tier sizing rides with the kubelet's
        # MemoryQoS gate: a tiered floor is only a scheduling promise until the
        # kernel enforces it as memory.min. Runner caches use the same profiles
        # but do not request the extended ceiling resource, since their nodes
        # do not advertise it.
        memory_governed: true,
        memory_ceiling_bin_packed: true,
        # Same reason the memory profile is per tier: packing density is what
        # constrains these boxes, and disk is the tighter of the two constraints
        # because a claim is reserved whole rather than shared under a ceiling.
        # Private runner caches participate in the same account sizing policy.
        storage_governed: true,
        # Controller-managed per-account peer mesh: an account's nodes
        # across regions replicate to each other under one per-account CA.
        mesh: true
      }
    }
  end

  # Burst ceiling: a Cilium bandwidth-manager egress cap so one tenant pod
  # can't monopolize the shared box NIC. Set on every region that declares an
  # `egress_burst_mbps`; empty on the Hetzner cloud regions, whose NIC is not
  # shared with another tenant.
  #
  # The region's own ceiling, which is the default. The provisioner substitutes
  # the account's effective one before rendering the KuraInstance, so this single
  # annotation carries the ceiling either way (`Tuist.Kura.EgressLimits`).
  defp egress_bandwidth_pod_annotations(spec) do
    case Map.get(spec, :egress_burst_mbps) do
      nil -> %{}
      mbps -> %{"kubernetes.io/egress-bandwidth" => "#{mbps}M"}
    end
  end

  # Environment suffix woven into managed-region public hostnames so the
  # ingress hosts, external-dns Cloudflare records, and cert-manager
  # certificates of staging/canary never collide with production. The
  # managed regions (e.g. `eu-west`) are exposed in every environment
  # and share a `cluster_id`, so without a per-environment suffix all three
  # would mint the identical hostname and fight over the same DNS record.
  defp managed_region_host_suffix do
    case Tuist.Environment.env() do
      :stag -> "-staging"
      :can -> "-canary"
      _ -> ""
    end
  end

  defp private_region(spec) do
    %__MODULE__{
      id: spec.id,
      display_name: spec.display_name,
      runner_platforms: spec.runner_platforms,
      site: Map.get(spec, :site),
      retired: Map.get(spec, :retired, false),
      provisioner: KubernetesController,
      provisioner_config: %{
        cluster_id: spec.cluster_id,
        private: true,
        # Stable in-cluster access, including debugging gateway regions.
        # Off-cluster runner dispatch uses the observed private entrance.
        private_url_template: @in_cluster_url_template,
        data_plane: Map.get(spec, :data_plane, :cluster_dns),
        expose_node_port: Map.get(spec, :expose_node_port, false),
        private_host_template:
          if(spec[:data_plane] == :private_gateway,
            do: "{account_handle}-{cluster_id}-runners#{managed_region_host_suffix()}.kura.tuist.dev"
          ),
        # A rack site's node published on another site's gateway: one more
        # label of the wildcard zone, so the shared certificate covers it.
        entrance_host_template:
          if(spec[:data_plane] == :private_gateway and is_binary(spec[:site]),
            do: "{account_handle}-{cluster_id}-runners-via-{site}#{managed_region_host_suffix()}.kura.tuist.dev"
          ),
        entrance_rate_limit_kbps: Map.get(spec, :entrance_rate_limit_kbps),
        entrance_connection_limit: Map.get(spec, :entrance_connection_limit),
        ingress_class_name: Map.get(spec, :ingress_class_name),
        client_cidrs: Map.get(spec, :client_cidrs, []),
        pod_annotations: egress_bandwidth_pod_annotations(spec),
        egress_burst_mbps: Map.get(spec, :egress_burst_mbps),
        tolerations: Map.get(spec, :tolerations, []),
        node_selector: Map.get(spec, :node_selector, %{@managed_region_node_pool_label => spec.node_pool}),
        gateway_node_selector: Map.get(spec, :gateway_node_selector),
        replica_spread_topology_key: Map.get(spec, :replica_spread_topology_key),
        entrance_sites: Map.get(spec, :entrance_sites),
        country: Map.get(spec, :country),
        subdivision: Map.get(spec, :subdivision),
        storage_class: spec.storage_class,
        encrypted_volumes: Map.get(spec, :encrypted_volumes, true),
        storage_size: Map.get(spec, :storage_size),
        storage_governed: Map.get(spec, :storage_governed, false),
        memory_governed: Map.get(spec, :memory_governed, false),
        disk_envelope_size: Map.get(spec, :disk_envelope_size),
        replicas: Map.get(spec, :replicas, 1),
        tuist_base_url: Tuist.Environment.kura_tuist_base_url(),
        # The runner-cache node replicates with the account's other nodes
        # over the in-cluster peer mesh (cache content stays coherent; the
        # runner hot path stays on the site's own network).
        mesh: Map.get(spec, :mesh, true)
      }
    }
  end

  defp local_controller_region do
    suffix = Tuist.Environment.dev_instance_suffix()

    %__MODULE__{
      id: "local-controller",
      display_name: "Local Controller (kind)",
      provisioner: KubernetesController,
      provisioner_config: %{
        cluster_id: "local-controller",
        kubeconfig_context: "kind-kura-dev-#{suffix}",
        kubernetes_client: [
          mode: :kubeconfig,
          kubeconfig_path: Path.expand("~/.kube/config"),
          context: "kind-kura-dev-#{suffix}"
        ],
        node_selector: %{"kubernetes.io/os" => "linux"},
        otlp_traces_endpoint: "http://127.0.0.1:4318/v1/traces",
        public_url: "http://localhost:#{@local_controller_kura_base_port + suffix}",
        replicas: 1,
        storage_size: "10Gi",
        # kind's local-path volumes bound nothing, so without an envelope Kura
        # would fall back to statvfs and size the ring at half the developer's
        # own disk. 10Gi cannot carry one: the reserves plus Kura's ring floor
        # need ~11GiB, so a budget derived from it would be raised to the floor
        # and silently overrun the claim. Declare the envelope the dev cache is
        # actually allowed instead, on the claim rather than in it, since
        # local-path rejects the expansion a bigger storage_size would trigger.
        disk_envelope_size: "12Gi"
      }
    }
  end
end
