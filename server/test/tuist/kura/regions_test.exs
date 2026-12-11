defmodule Tuist.Kura.RegionsTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Kura.Provisioner.KubernetesController
  alias Tuist.Kura.Regions

  setup :set_mimic_from_context

  test "no two accounts can be given the same Kura instance name" do
    # Instances are named `kura-<tenant>-<cluster_id>`, or that plus `-m` for a
    # move target. Tenants may hold hyphens, so two names meet only when one
    # cluster's suffix ends with `-<another suffix>`: tenant `x-a` in cluster
    # `b` and tenant `x` in cluster `a-b` are both `kura-x-a-b`. Old rows keep
    # cluster ids no region uses any more (the identity backfill's list).
    retired = ~w(us-east-1 us-west-1 eu-west-1 eu-central-1 ca-east-1 ap-southeast-1 sa-west-1 eu-east-1
                 us-central-1 scw-fr-par staging local-controller)

    cluster_ids =
      for region <- Regions.all(),
          cluster_id = region.provisioner_config[:cluster_id],
          is_binary(cluster_id),
          do: cluster_id

    suffixes =
      for cluster_id <- cluster_ids ++ retired,
          suffix <- [cluster_id, cluster_id <> "-m"],
          uniq: true,
          do: suffix

    assert length(suffixes) > 2

    for suffix <- suffixes, other <- suffixes, suffix != other do
      refute String.ends_with?(suffix, "-" <> other),
             "cluster suffix #{suffix} ends with -#{other}, so two tenants could share an instance name"
    end
  end

  test "every eligible enrolled region has at least two replicas" do
    stub(Tuist.Environment, :kura_lvm_region_ids, fn -> [] end)
    ids = for region <- Regions.all(), region.provisioner_config[:storage_class] == "scw-local-nvme", do: region.id
    refute ids == []
    stub(Tuist.Environment, :kura_lvm_region_ids, fn -> ids end)

    for id <- ids do
      replicas = Regions.get(id).provisioner_config.replicas
      assert is_integer(replicas) and replicas >= 2
    end
  end

  test "LVM enrollment includes rack storage and leaves other regions unchanged" do
    stub(Tuist.Environment, :kura_lvm_region_ids, fn -> ["scw-fr-par-runners", "ber1-runners"] end)
    assert Regions.get("scw-fr-par-runners").provisioner_config.storage_class == "kura-lvm-nvme"
    assert Regions.disk_resource(Regions.get("scw-fr-par-runners")) == "tuist.dev/kura-disk"
    assert Regions.disk_resource(Regions.get("us-east")) == "ephemeral-storage"
    assert Regions.get("ber1-runners").provisioner_config.storage_class == "kura-lvm-nvme"
    assert Regions.disk_resource(Regions.get("ber1-runners")) == "tuist.dev/kura-disk"
    assert Regions.get("larch-runners").provisioner_config.storage_class == "scw-local-nvme"
    refute Regions.get("larch-runners").provisioner_config.encrypted_volumes
  end

  test "each rack site requires its own explicit LVM enrollment" do
    for id <- ["ber1-runners", "larch-runners"] do
      stub(Tuist.Environment, :kura_lvm_region_ids, fn -> [id] end)
      config = Regions.get(id).provisioner_config
      assert config.storage_class == "kura-lvm-nvme"
      assert config.encrypted_volumes
      assert config.replicas == 2
      assert Regions.disk_resource(Regions.get(id)) == "tuist.dev/kura-disk"

      other_id = if id == "ber1-runners", do: "larch-runners", else: "ber1-runners"
      other_config = Regions.get(other_id).provisioner_config
      assert other_config.storage_class == "scw-local-nvme"
      refute other_config.encrypted_volumes
      # The merged region runs a replica per site whatever its storage.
      assert other_config.replicas == if(other_id == "ber1-runners", do: 2, else: 1)
    end
  end

  describe "thin_volumes?/1" do
    test "marks only enrolled node-local regions as thin-capable, leaving their storage unchanged" do
      stub(Tuist.Environment, :kura_thin_region_ids, fn -> [] end)
      before = Regions.get("eu-west")
      refute Regions.thin_volumes?(before)

      stub(Tuist.Environment, :kura_thin_region_ids, fn -> ["eu-west", "hetzner-staging-runners"] end)
      region = Regions.get("eu-west")

      assert Regions.thin_volumes?(region)
      assert region.provisioner_config.storage_class == before.provisioner_config.storage_class
      assert Regions.disk_resource(region) == Regions.disk_resource(before)
      assert region.provisioner_config.replicas == before.provisioner_config.replicas
      refute Regions.thin_volumes?(Regions.get("us-east"))
      refute Regions.thin_volumes?(Regions.get("hetzner-staging-runners"))
    end

    test "an enrolled region selects every account without reading the flag, and only that region" do
      stub(Tuist.Environment, :kura_thin_region_ids, fn -> ["eu-west"] end)
      stub(Tuist.Environment, :kura_thin_enrolled_region_ids, fn -> ["us-central"] end)
      stub(Tuist.FeatureFlags, :kura_thin_volumes_enabled?, fn _account -> false end)
      account = %Tuist.Accounts.Account{id: 42}

      enrolled = Regions.get("us-central")
      assert Regions.thin_volumes?(enrolled)
      assert Regions.thin_volumes?(enrolled, account)

      capable = Regions.get("eu-west")
      assert Regions.thin_volumes?(capable)
      refute Regions.thin_volumes?(capable, account)
      refute Map.has_key?(capable.provisioner_config, :thin_enrolled)

      refute Regions.thin_volumes?(Regions.get("us-east"), account)

      reject(Tuist.FeatureFlags, :kura_thin_volumes_enabled?, 1)
      assert Regions.thin_volumes?(enrolled, account)
    end

    test "combines with LVM enrollment" do
      stub(Tuist.Environment, :kura_lvm_region_ids, fn -> ["eu-west"] end)
      stub(Tuist.Environment, :kura_thin_region_ids, fn -> ["eu-west"] end)
      region = Regions.get("eu-west")

      assert Regions.thin_volumes?(region)
      assert region.provisioner_config.storage_class == "kura-lvm-nvme"
    end
  end

  describe "all/0" do
    test "exposes concrete managed regions backed by KubernetesController" do
      ids = Enum.map(Regions.all(), & &1.id)

      ingress_classes = %{
        "eu-west" => "kura-eu-west",
        "us-east" => "kura-us-east",
        "us-west" => "kura-us-west"
      }

      assert "us-east" in ids
      assert "us-west" in ids
      assert "eu-west" in ids

      for id <- ["us-east", "us-west", "eu-west"] do
        assert %Regions{provisioner: KubernetesController, provisioner_config: config} =
                 Regions.get(id)

        refute Regions.get(id).display_name =~ "Hetzner"
        assert config.cluster_id == "#{id}-1"
        assert config.ingress_class_name == ingress_classes[id]
      end

      # us-east/us-west run on OVH bare metal (hostNetwork gateway, local-NVMe,
      # two replicas); eu-west retains its historical pool selector (asserted below).
      for id <- ["us-east", "us-west"] do
        config = Regions.get(id).provisioner_config
        assert config.hetzner_location == nil
        assert config.storage_class == "scw-local-nvme"
        assert config.gateway == :host_network
        assert config.replicas == 2
        assert config.storage_governed == true

        # No region-wide claim: every instance carries the one its volumes were
        # created at, resolved from its account's plan.
        assert config.storage_size == nil
      end

      assert Regions.get("us-east").provisioner_config.node_selector == %{
               "node.cluster.x-k8s.io/pool" => "kura-us-east"
             }

      assert Regions.get("us-west").provisioner_config.node_selector == %{
               "node.cluster.x-k8s.io/pool" => "kura-us-west"
             }

      assert Regions.get("eu-west").provisioner_config.node_selector == %{
               "node.cluster.x-k8s.io/pool" => "kura-dedibox"
             }

      for id <- ["us-east", "us-west", "eu-west"] do
        refute Map.has_key?(Regions.get(id).provisioner_config, :kubernetes_client)
        refute Map.has_key?(Regions.get(id).provisioner_config, :peer_tls_secret_name)
      end
    end

    test "sets a uniform enterprise egress floor across the bare-metal regions" do
      for id <- ["us-east", "us-west", "eu-west", "ca-east", "ap-southeast", "sa-west", "eu-east", "us-central"] do
        assert Regions.get(id).provisioner_config.egress_guaranteed_mbps == 25
      end

      # The burst ceiling stays per-box and rides the pod annotation.
      assert Regions.get("us-east").provisioner_config.pod_annotations == %{
               "kubernetes.io/egress-bandwidth" => "1500M"
             }
    end

    test "reads the egress pair the same way wherever it is declared" do
      assert Regions.egress_guaranteed_mbps(Regions.get("us-east")) == 25
      assert Regions.egress_burst_mbps(Regions.get("us-east")) == 1500
      assert Regions.egress_governed?(Regions.get("us-east"))

      # The runner-cache pool caps a tenant without reserving one a floor, and
      # its ceiling is read through the same accessor rather than by parsing the
      # annotation back out.
      runner_cache = Regions.get("scw-fr-par-runners")
      assert Regions.egress_burst_mbps(runner_cache) == 750
      assert Regions.egress_guaranteed_mbps(runner_cache) == nil
      assert Regions.egress_governed?(runner_cache)

      assert runner_cache.provisioner_config.pod_annotations == %{
               "kubernetes.io/egress-bandwidth" => "750M"
             }
    end

    test "a region with no shared NIC governs no egress" do
      stub(Tuist.Environment, :dev?, fn -> true end)

      local = Regions.get("local-controller")
      refute Regions.egress_governed?(local)
      assert Regions.egress_burst_mbps(local) == nil
    end

    test "sizes the managed regions per tier" do
      for id <- ["us-east", "us-west", "eu-west", "ca-east", "ap-southeast", "sa-west", "eu-east", "us-central"] do
        assert Regions.memory_governed?(Regions.get(id))
      end

      assert Regions.memory_governed?(Regions.get("scw-fr-par-runners"))

      # The rack sites hold a replica of every rack account on each storage
      # node, and larch-store-a fits only five flat 2Gi floors.
      for id <- ["ber1-runners", "larch-runners"] do
        assert Regions.memory_governed?(Regions.get(id))
        refute Regions.memory_ceiling_bin_packed?(Regions.get(id))
      end
    end

    test "bin-packs memory ceilings only where a node budget is advertised" do
      # Every managed region runs on a bare-metal pool the CAPI provider patches
      # with a tuist.dev/memory-ceiling-mib budget.
      for id <- ["us-east", "us-west", "eu-west", "ca-east", "ap-southeast", "sa-west", "eu-east", "us-central"] do
        assert Regions.memory_ceiling_bin_packed?(Regions.get(id))
      end

      # The private runner-cache pool runs on Elastic Metal, which the provider
      # does not patch; requesting the extended resource there would leave every
      # cache pod Pending.
      refute Regions.memory_ceiling_bin_packed?(Regions.get("scw-fr-par-runners"))
    end

    test "sizes the managed regions' storage per tier" do
      for id <- ["us-east", "us-west", "eu-west", "ca-east", "ap-southeast", "sa-west", "eu-east", "us-central"] do
        assert Regions.storage_governed?(Regions.get(id))
      end

      assert Regions.storage_governed?(Regions.get("scw-fr-par-runners"))
      assert Regions.storage_governed?(Regions.get("ber1-runners"))
      refute Regions.storage_governed?(Regions.get("hetzner-staging-runners"))
      refute Regions.storage_governed?(Regions.get("local-controller"))
    end

    test "descends the storage ladder and floors it at air" do
      claims = Enum.map([:enterprise, :pro, :air], &Regions.storage_profile(&1).claim_size)
      assert claims == ["16Gi", "16Gi", "6Gi"]

      # Air is the floor, and unknown plans land on it.
      assert Regions.storage_profile(:open_source) == Regions.storage_profile(:air)
    end

    test "bounds an operator override by the floor the ladder already sits on" do
      # One floor, not two. A hand-typed override is the one claim that can land
      # under the reserve, and the bound it is held to is air's claim rather than
      # a number of its own, so the budget-cliff test above covers it: whatever
      # clears the derivation for air clears it for the smallest override.
      assert Regions.minimum_storage_claim() == Regions.storage_profile(:air).claim_size

      {:ok, minimum_bytes} = Regions.parse_storage_quantity(Regions.minimum_storage_claim())

      for plan <- [:enterprise, :pro, :air, :open_source] do
        {:ok, claim_bytes} = Regions.parse_storage_quantity(Regions.storage_profile(plan).claim_size)

        assert claim_bytes >= minimum_bytes
      end
    end

    test "parses the storage quantities a claim is written in" do
      assert Regions.parse_storage_quantity("14Gi") == {:ok, 14 * 1024 * 1024 * 1024}
      assert Regions.parse_storage_quantity("1Ti") == {:ok, 1024 * 1024 * 1024 * 1024}
      assert Regions.parse_storage_quantity("512Mi") == {:ok, 512 * 1024 * 1024}
      assert Regions.parse_storage_quantity("1024") == {:ok, 1024}

      for value <- ["", "0Gi", "-4Gi", "24GB", "big", nil] do
        assert Regions.parse_storage_quantity(value) == :error
      end
    end

    test "keeps every claim clear of the budget cliff" do
      # Staging and one rotation segment come out of a claim before the ring is
      # sized, and Kura clamps its ring up to five segments. A claim too small to
      # clear that leaves `cas_capacity_bytes/1` emitting nothing at all, and the
      # runtime sizes its ring from the whole box instead — the failure the
      # derivation exists to prevent. Asserted against the derivation rather than
      # a claim number, so it still holds if the reserves move.
      gib = 1024 * 1024 * 1024
      kura_ring_floor = 5 * 512 * 1024 * 1024

      for plan <- [:enterprise, :pro, :air, :open_source] do
        {claim_gib, "Gi"} = Integer.parse(Regions.storage_profile(plan).claim_size)
        staging = (claim_gib * gib) |> div(8) |> min(8 * gib) |> max(2 * gib)
        ring = div((claim_gib * gib - staging - 512 * 1024 * 1024) * 97, 100)

        assert ring >= kura_ring_floor * 5 / 4,
               "#{plan} leaves #{ring} bytes of ring, too close to Kura's #{kura_ring_floor} floor"
      end
    end

    test "keeps every memory ceiling above its floor" do
      # A limit below its request is rejected by the API, and a ceiling equal to
      # the floor would leave no burst headroom for Kura's admission pools.
      for plan <- [:enterprise, :pro, :air, :open_source] do
        %{floor_mib: floor_mib, ceiling_mib: ceiling_mib} = Regions.memory_profile(plan)
        assert ceiling_mib > floor_mib
      end

      # Floors are standing reservations and decide how many tenants fit on a
      # box, so the ladder descends. Ceilings are bursts, and the paid plans
      # share theirs.
      floors = Enum.map([:enterprise, :pro, :air], &Regions.memory_profile(&1).floor_mib)
      assert floors == Enum.sort(floors, :desc)
      assert Enum.uniq(floors) == floors
      assert Regions.memory_profile(:pro).ceiling_mib == Regions.memory_profile(:enterprise).ceiling_mib
      assert Regions.memory_profile(:air).ceiling_mib < Regions.memory_profile(:pro).ceiling_mib

      # A learned floor starts at the plan floor and only grows from there.
      for plan <- [:enterprise, :pro, :air, :open_source] do
        %{floor_mib: floor_mib, floor_max_mib: floor_max_mib} = Regions.memory_profile(plan)
        assert floor_max_mib >= floor_mib
      end

      assert Regions.memory_profile(:air).floor_max_mib == Regions.memory_profile(:air).floor_mib

      # Each ceiling has to clear its plan's measured peak by more than the
      # runtime's 0.9x recovery hysteresis, or a burst that trips shedding stays
      # shedding. Peaks: ~1220 MiB for the busiest pro instance, ~150 MiB for air.
      for {plan, peak_mib} <- [pro: 1220, air: 150] do
        soft = Regions.memory_profile(plan).ceiling_mib * 0.6
        assert soft * 0.9 > peak_mib, "#{plan} recovers at #{soft * 0.9} MiB, under its #{peak_mib} MiB peak"
      end
    end

    test "keeps every CPU ceiling clear of its plan's measured peak" do
      # A CFS quota is not work-conserving: once a period's budget is spent the
      # container stalls for the rest of it, on an idle box as much as a busy
      # one. Each ceiling therefore sits several times over its plan's peak, and
      # the peaks below are 15-second averages, so real parallelism runs higher.
      for {plan, peak_milli} <- [enterprise: 631, pro: 53, air: 2] do
        ceiling = Regions.cpu_ceiling_milli(plan)
        assert ceiling > peak_milli * 5, "#{plan} caps at #{ceiling}m over a #{peak_milli}m peak"
      end

      # It bounds a runaway, so it also has to stay well inside the smallest
      # managed box rather than being generous enough to mean nothing.
      smallest_box_milli = 11_000

      for plan <- [:enterprise, :pro, :air, :open_source] do
        assert Regions.cpu_ceiling_milli(plan) < smallest_box_milli / 2
      end

      assert Regions.cpu_ceiling_milli(:pro) == Regions.cpu_ceiling_milli(:enterprise)
      assert Regions.cpu_ceiling_milli(:air) < Regions.cpu_ceiling_milli(:pro)

      # An unknown plan lands on the smallest, which is the safe side of a
      # shared box.
      assert Regions.cpu_ceiling_milli(:open_source) == Regions.cpu_ceiling_milli(:air)
    end

    test "runs eu-west on Dedibox bare metal" do
      config = Regions.get("eu-west").provisioner_config

      assert config.node_selector == %{"node.cluster.x-k8s.io/pool" => "kura-dedibox"}
      assert config.storage_class == "scw-local-nvme"
      assert config.gateway == :host_network
      assert config.replicas == 2
      assert config.storage_size == nil
      assert config.hetzner_location == nil

      # Identity is unchanged so the cutover is invisible to the customer and CLI.
      assert config.cluster_id == "eu-west-1"
      assert config.ingress_class_name == "kura-eu-west"
      assert Regions.get("eu-west").display_name == "EU West"
    end

    test "threads the per-region public peer failover IP from the environment" do
      stub(Tuist.Environment, :kura_peer_failover_ip, fn
        "eu-west" -> "203.0.113.10"
        _ -> nil
      end)

      assert Regions.get("eu-west").provisioner_config.failover_ip == "203.0.113.10"
      assert Regions.get("us-east").provisioner_config.failover_ip == nil
    end

    test "enables the per-account peer mesh on managed and private regions" do
      for id <- ["us-east", "us-west", "eu-west", "ca-east", "scw-fr-par-runners"] do
        assert Regions.get(id).provisioner_config.mesh == true,
               "expected region #{id} to enable the peer mesh"
      end
    end

    test "tolerates the runner-cache node taint only on the scaleway runner-cache region" do
      assert Regions.get("scw-fr-par-runners").provisioner_config.tolerations == [
               %{"key" => "tuist.dev/runner-cache", "operator" => "Exists", "effect" => "NoSchedule"}
             ]

      # The customer-facing cache pools carry their own taint, not the
      # runner-cache one, so their regions never tolerate it.
      assert Regions.get("eu-west").provisioner_config.tolerations == [
               %{"key" => "tuist.dev/kura-cache", "operator" => "Exists", "effect" => "NoSchedule"}
             ]
    end

    test "exposes a local controller-backed region for kind smoke tests" do
      assert %Regions{
               id: "local-controller",
               provisioner: KubernetesController,
               provisioner_config: config
             } =
               Enum.find(Regions.all(), &(&1.id == "local-controller"))

      assert config.cluster_id == "local-controller"
      assert config.kubernetes_client[:mode] == :kubeconfig
      assert config.kubernetes_client[:kubeconfig_path] == Path.expand("~/.kube/config")
      assert String.starts_with?(config.kubernetes_client[:context], "kind-kura-dev-")
      assert config.replicas == 1
      assert config.storage_size == "10Gi"
      assert config.node_selector == %{"kubernetes.io/os" => "linux"}
    end

    test "weaves a per-environment suffix into managed-region public hostnames" do
      stub(Tuist.Environment, :env, fn -> :stag end)

      config = Regions.get("eu-west").provisioner_config

      assert config.public_host_template == "{account_handle}-{cluster_id}-staging.kura.tuist.dev"

      # gRPC co-hosts on the single public host (no separate grpc. hostname).
      assert config.grpc_public_host_template == config.public_host_template

      stub(Tuist.Environment, :env, fn -> :can end)

      canary_config = Regions.get("us-east").provisioner_config

      assert canary_config.public_host_template ==
               "{account_handle}-{cluster_id}-canary.kura.tuist.dev"

      assert canary_config.grpc_public_host_template == canary_config.public_host_template
    end

    test "omits the environment suffix from managed-region public hostnames in production" do
      stub(Tuist.Environment, :env, fn -> :prod end)

      config = Regions.get("eu-west").provisioner_config

      assert config.public_host_template == "{account_handle}-{cluster_id}.kura.tuist.dev"

      assert config.grpc_public_host_template == config.public_host_template
    end

    test "reads the managed-region Tuist base URL from the environment adapter" do
      stub(Tuist.Environment, :kura_tuist_base_url, fn ->
        "http://tuist-tuist-server.tuist-canary.svc.cluster.local:80"
      end)

      assert Regions.get("eu-west").provisioner_config.tuist_base_url ==
               "http://tuist-tuist-server.tuist-canary.svc.cluster.local:80"
    end

    test "keeps managed regions aligned with platform ingress classes and production node pools" do
      platform_values = read_repo_yaml("infra/helm/platform/values.yaml")
      production_cluster = read_repo_yaml("infra/k8s/clusters/workloads/production/cluster.yaml")

      platform_ingress_keys = %{
        "eu-west" => "kura-eu-west-ingress-nginx",
        "us-east" => "kura-us-east-ingress-nginx",
        "us-west" => "kura-us-west-ingress-nginx",
        # Listed here while the region is still gated off everywhere. A region
        # whose ingress class no controller declares would have its Ingresses
        # go unclaimed the moment it was switched on, and nothing else in the
        # tree ties the two files together.
        "ap-southeast" => "kura-ap-southeast-ingress-nginx",
        "sa-west" => "kura-sa-west-ingress-nginx",
        "eu-east" => "kura-eu-east-ingress-nginx",
        "us-central" => "kura-us-central-ingress-nginx"
      }

      for {id, platform_ingress_key} <- platform_ingress_keys do
        assert %Regions{provisioner_config: config} = Regions.get(id)
        node_pool = config.node_selector["node.cluster.x-k8s.io/pool"]

        assert get_in(platform_values, [
                 platform_ingress_key,
                 "controller",
                 "ingressClass"
               ]) == config.ingress_class_name

        assert get_in(platform_values, [
                 platform_ingress_key,
                 "controller",
                 "ingressClassResource",
                 "name"
               ]) == config.ingress_class_name

        assert production_node_pool_location(production_cluster, node_pool) ==
                 config.hetzner_location
      end
    end
  end

  describe "node_location/1" do
    test "gives every provisionable region the location of the datacenter it runs in" do
      locations = %{
        # OVH Vint Hill VA / Hillsboro OR / Gravelines (Hauts-de-France),
        # OVHcloud BHS in Quebec, Scaleway Elastic Metal fr-par.
        "us-east" => %{country: "US", subdivision: "US-VA"},
        "us-west" => %{country: "US", subdivision: "US-OR"},
        "eu-west" => %{country: "FR", subdivision: "FR-HDF"},
        "ca-east" => %{country: "CA", subdivision: "CA-QC"},
        "scw-fr-par-runners" => %{country: "FR", subdivision: "FR-IDF"},
        # Singapore is a city-state: its ISO 3166-2 codes are CDC statistical
        # districts rather than anything a datacenter address resolves to, so
        # the country alone is the whole location and the subdivision is left
        # unstated instead of guessed.
        "ap-southeast" => %{country: "SG", subdivision: nil},
        # Vultr Santiago, in the Región Metropolitana.
        "sa-west" => %{country: "CL", subdivision: "CL-RM"},
        # OVHcloud Warsaw, in the Masovian Voivodeship.
        "eu-east" => %{country: "PL", subdivision: "PL-MZ"},
        # Vultr Chicago, in Illinois.
        "us-central" => %{country: "US", subdivision: "US-IL"}
      }

      for {id, location} <- locations do
        assert Regions.node_location(Regions.get(id)) == location
      end
    end

    test "leaves no provisionable region without one" do
      # Kura cannot work its own location out any more, so a fleet that ships
      # without this exports every span with no geography and nothing detects
      # it. The local controller region is a developer's own machine, and
      # tombstones never provision, so neither declares a location.
      unlocated =
        Regions.all()
        |> Enum.reject(&(&1.id == "local-controller" or Regions.retired?(&1)))
        |> Enum.filter(&is_nil(Regions.node_location(&1)))

      assert unlocated == []
    end

    test "returns nil for a region that declares no location" do
      # Two different shapes reach nil. The local controller omits the keys
      # entirely, while a tombstone carries them as nil, because the region
      # builders write both unconditionally through Map.get/2. Any future
      # region added without a location takes the tombstone's path, so it is
      # the one that has to keep resolving rather than raising.
      assert Regions.node_location(Regions.get("local-controller")) == nil
      assert Regions.node_location(Regions.get("hetzner-staging-runners")) == nil
    end
  end

  describe "available/0" do
    test "returns only the controller-backed local region in test" do
      assert Enum.map(Regions.available(), & &1.id) == ["local-controller"]
    end

    test "returns only configured managed regions outside test and development" do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["eu-west"] end)

      assert Enum.map(Regions.available(), & &1.id) == ["eu-west"]
    end

    test "returns every configured managed region outside test and development" do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)

      stub(Tuist.Environment, :kura_available_region_ids, fn ->
        ["eu-west", "us-east", "us-west"]
      end)

      assert Enum.map(Regions.available(), & &1.id) == ["us-east", "us-west", "eu-west"]
    end

    test "ignores unknown configured managed regions" do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["eu-west", "unknown"] end)

      assert Enum.map(Regions.available(), & &1.id) == ["eu-west"]
    end

    test "never makes a retired cleanup region available" do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)

      stub(Tuist.Environment, :kura_available_region_ids, fn ->
        ["hetzner-staging-runners"]
      end)

      assert Regions.available() == []
    end
  end

  describe "eu-west" do
    test "is the Gravelines OVH region, retaining its legacy placement identifiers" do
      assert %Regions{provisioner: KubernetesController, provisioner_config: config} =
               Regions.get("eu-west")

      assert Regions.get("eu-west").display_name == "EU West"
      assert config.cluster_id == "eu-west-1"
      assert config.ingress_class_name == "kura-eu-west"
      assert config.node_selector == %{"node.cluster.x-k8s.io/pool" => "kura-dedibox"}
      assert config.country == "FR"
      assert config.subdivision == "FR-HDF"
    end

    test "leaves nothing behind under the old name" do
      refute Regions.exists?("eu-central")
      refute "eu-central" in Regions.retired_ids()
    end
  end

  describe "sa-west" do
    test "is a bare-metal region on its own Vultr node pool" do
      assert %Regions{provisioner: KubernetesController, provisioner_config: config} =
               Regions.get("sa-west")

      assert Regions.get("sa-west").display_name == "South America West"
      assert config.cluster_id == "sa-west-1"
      assert config.ingress_class_name == "kura-sa-west"
      assert config.node_selector == %{"node.cluster.x-k8s.io/pool" => "kura-sa-west"}
      assert config.storage_class == "scw-local-nvme"
      assert config.gateway == :host_network
      assert config.hetzner_location == nil
      assert config.replicas == 2
      assert config.storage_size == nil
    end

    test "takes the conservative burst ceiling until the box's NIC is measured" do
      assert Regions.get("sa-west").provisioner_config.pod_annotations == %{
               "kubernetes.io/egress-bandwidth" => "500M"
             }
    end

    test "is not served in an environment whose gate omits it" do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)

      stub(Tuist.Environment, :kura_available_region_ids, fn ->
        ["eu-west", "scw-fr-par-runners", "ca-east"]
      end)

      refute Regions.available?("sa-west")
      refute "sa-west" in Enum.map(Regions.selectable(), & &1.id)
    end
  end

  describe "ap-southeast" do
    test "is a bare-metal region on its own OVH node pool" do
      assert %Regions{provisioner: KubernetesController, provisioner_config: config} =
               Regions.get("ap-southeast")

      assert Regions.get("ap-southeast").display_name == "Asia Pacific Southeast"
      assert config.cluster_id == "ap-southeast-1"
      assert config.ingress_class_name == "kura-ap-southeast"
      assert config.node_selector == %{"node.cluster.x-k8s.io/pool" => "kura-ap-southeast"}
      assert config.storage_class == "scw-local-nvme"
      assert config.gateway == :host_network
      assert config.hetzner_location == nil

      # Two, like every other managed region. Nothing serves this region while a
      # replica restarts (Kura is terminal storage; a miss is a 404), so the
      # standby is what keeps a rolling deploy from costing every account in the
      # region a cache miss. Sizing gives way to that, not the other way round.
      assert config.replicas == 2

      # No region-wide claim: every instance carries the one its volumes were
      # created at, resolved from its account's plan.
      assert config.storage_size == nil
    end

    test "takes the conservative burst ceiling until the box's NIC is measured" do
      assert Regions.get("ap-southeast").provisioner_config.pod_annotations == %{
               "kubernetes.io/egress-bandwidth" => "500M"
             }
    end

    test "is not served in an environment whose gate omits it" do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)

      # Staging and canary have no SGP hardware, so they leave it out. Being in
      # the catalog is not being served: the gate is what decides, and a region
      # served without its fleet and ingress controller behind it would leave
      # every instance Pending.
      stub(Tuist.Environment, :kura_available_region_ids, fn ->
        ["eu-west", "scw-fr-par-runners", "ca-east"]
      end)

      refute Regions.available?("ap-southeast")
      refute "ap-southeast" in Enum.map(Regions.selectable(), & &1.id)
    end

    test "becomes available and selectable once the gate names it" do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)

      stub(Tuist.Environment, :kura_available_region_ids, fn ->
        ["us-east", "ap-southeast"]
      end)

      assert Regions.available?("ap-southeast")
      assert Enum.map(Regions.available(), & &1.id) == ["us-east", "ap-southeast"]
      assert "ap-southeast" in Enum.map(Regions.selectable(), & &1.id)
    end
  end

  describe "private runner-cache regions" do
    test "only the rack sites serve; the retired regions remain for teardown" do
      # The retired entries remain fetchable only so old resources can be
      # deleted, which needs the cluster and node pool they were created on.
      assert Regions.all() |> Enum.filter(&Regions.private?/1) |> Enum.map(& &1.id) == [
               "scw-fr-par-runners",
               "ber1-runners",
               "larch-runners",
               "hetzner-staging-runners"
             ]

      assert Regions.retired?(Regions.get("hetzner-staging-runners"))
      assert Regions.retired?(Regions.get("scw-fr-par-runners"))
      refute Regions.retired?(Regions.get("ber1-runners"))
      assert Regions.retired?(Regions.get("larch-runners"))

      assert %{cluster_id: "scw-fr-par", node_selector: %{"node.cluster.x-k8s.io/pool" => "kura-scw-fr-par"}} =
               Regions.get("scw-fr-par-runners").provisioner_config
    end

    test "a retired region is never available, even when the gate still names it" do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)

      stub(Tuist.Environment, :kura_available_region_ids, fn ->
        ["eu-west", "scw-fr-par-runners", "ber1-runners", "larch-runners"]
      end)

      assert Enum.map(Regions.available(), & &1.id) == ["eu-west", "ber1-runners"]
      refute Regions.available?("scw-fr-par-runners")
      refute Regions.available?("larch-runners")
    end
  end

  describe "rack site regions" do
    test "the first site's region spans every site, one replica per site, and keeps its identity" do
      ber1 = Regions.get("ber1-runners")
      larch = Regions.get("larch-runners")

      assert Regions.site(ber1) == "ber1"
      assert Regions.sites(ber1) == ["ber1", "larch"]
      assert Regions.site(larch) == "larch"
      assert Regions.sites(larch) == ["larch"]

      assert ber1.display_name == "Rack sites (runner cache)"
      assert larch.display_name == "Larch rack (runner cache)"

      # Instance names, volumes and the private host all derive from the id
      # and cluster id, so existing instances are adopted in place.
      assert %{
               cluster_id: "ber1",
               ingress_class_name: "kura-ber1-runners",
               client_cidrs: ["10.10.0.0/24"],
               replicas: 2,
               node_selector: %{"tuist.dev/kura-runner-region" => "ber1-runners"},
               replica_spread_topology_key: "tuist.dev/rack-storage",
               data_plane: :private_gateway
             } = ber1.provisioner_config

      assert Regions.gateway_node_selector(ber1) == %{"node.cluster.x-k8s.io/pool" => "rack-storage-ber1"}

      # larch's own region stays a tombstone of the single-site shape, so
      # its destroyed rows still resolve.
      assert %{
               cluster_id: "larch",
               ingress_class_name: "kura-larch-runners",
               node_selector: %{"node.cluster.x-k8s.io/pool" => "rack-storage-larch"},
               client_cidrs: ["10.20.0.0/24"],
               replicas: 1,
               data_plane: :private_gateway
             } = larch.provisioner_config

      assert Regions.replica_spread_topology_key(larch) == nil
    end

    test "the merged region is published on larch's gateway, unthrottled, whatever else is available" do
      assert Regions.entrance_sites(Regions.get("ber1-runners")) == [
               %{
                 site: "larch",
                 ingress_class_name: "kura-larch-runners",
                 client_cidrs: ["10.20.0.0/24"],
                 node_selector: %{"node.cluster.x-k8s.io/pool" => "rack-storage-larch"}
               }
             ]

      config = Regions.get("ber1-runners").provisioner_config
      assert is_nil(config.entrance_rate_limit_kbps)
      assert is_nil(config.entrance_connection_limit)
    end
  end

  describe "private?/1" do
    test "is true only for private regions" do
      assert Regions.private?(Regions.get("ber1-runners"))
      refute Regions.private?(Regions.get("eu-west"))
      refute Regions.private?(Regions.get("local-controller"))
      refute Regions.private?(nil)
    end
  end

  describe "private_endpoint?/1" do
    test "is true only for a private region's hostname" do
      assert Regions.private_endpoint?("https://acme-scw-fr-par-runners.kura.tuist.dev")
      assert Regions.private_endpoint?("https://acme-ber1-runners.kura.tuist.dev/")
      assert Regions.private_endpoint?("https://acme-larch-runners.kura.tuist.dev/")
      refute Regions.private_endpoint?("https://acme-eu-west-1.kura.tuist.dev")
      refute Regions.private_endpoint?("https://acme.cache.tuist.dev")
      refute Regions.private_endpoint?("")
      refute Regions.private_endpoint?(nil)
    end
  end

  describe "serves_runner_platform?/2" do
    test "a rack site region serves only the macOS fleet racked beside it" do
      ber1 = Regions.get("ber1-runners")

      assert ber1.runner_platforms == [:macos]
      assert Regions.serves_runner_platform?(ber1, :macos)
      refute Regions.serves_runner_platform?(ber1, :linux)
    end

    test "a retired region serves no runner platform" do
      refute Regions.serves_runner_platform?(Regions.get("scw-fr-par-runners"), :macos)
    end

    test "no region serves the linux fleet" do
      # The Hetzner-backed staging region was the only :linux one, and it went
      # with its node pool. Linux runners fall back to the public endpoint.
      refute Enum.any?(Regions.all(), &Regions.serves_runner_platform?(&1, :linux))
    end

    test "runner gateway readiness is observed independently of the image rollout" do
      region = Regions.get("ber1-runners")
      assert region.provisioner_config.data_plane == :private_gateway
      assert Regions.observed_private_endpoint?(region)
      refute Regions.observed_private_endpoint?(Regions.get("eu-west"))
      refute Regions.observed_private_endpoint?(nil)
    end

    test "private gateway hostnames are distinct in each environment" do
      for {environment, suffix} <- [prod: "", stag: "-staging", can: "-canary"] do
        stub(Tuist.Environment, :env, fn -> environment end)

        assert Regions.get("ber1-runners").provisioner_config.private_host_template ==
                 "{account_handle}-{cluster_id}-runners#{suffix}.kura.tuist.dev"
      end
    end

    test "public regions and nil serve no runner platform" do
      refute Regions.serves_runner_platform?(Regions.get("eu-west"), :linux)
      refute Regions.serves_runner_platform?(Regions.get("local-controller"), :macos)
      refute Regions.serves_runner_platform?(nil, :linux)
    end
  end

  describe "selectable/0" do
    test "excludes private regions a customer cannot pick" do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["eu-west", "ber1-runners"] end)

      available_ids = Enum.map(Regions.available(), & &1.id)
      selectable_ids = Enum.map(Regions.selectable(), & &1.id)

      assert "ber1-runners" in available_ids
      refute "ber1-runners" in selectable_ids
      assert "eu-west" in selectable_ids
    end
  end

  describe "available_region/1" do
    test "returns the region when it is available in the current runtime" do
      assert %Regions{id: "local-controller"} = Regions.available_region("local-controller")
    end

    test "returns nil for regions that are not available here" do
      assert Regions.available_region("local") == nil
      assert Regions.available_region("eu-west") == nil
    end
  end

  describe "available?/1" do
    test "is true only for regions available in the current runtime" do
      refute Regions.available?("local")
      assert Regions.available?("local-controller")
      refute Regions.available?("eu-west")
      refute Regions.available?(:local)
    end
  end

  describe "get/1" do
    test "returns the region for a known ID" do
      assert %Regions{id: "eu-west"} = Regions.get("eu-west")
    end

    test "returns nil for an unknown ID" do
      assert Regions.get("nonexistent") == nil
    end

    test "returns nil for a non-binary input" do
      assert Regions.get(:eu) == nil
      assert Regions.get(nil) == nil
    end
  end

  describe "fetch/1" do
    test "returns {:ok, region} when found" do
      assert {:ok, %Regions{id: "local-controller"}} = Regions.fetch("local-controller")
    end

    test "returns {:error, :not_found} for an unknown region" do
      assert Regions.fetch("nonexistent") == {:error, :not_found}
    end
  end

  describe "exists?/1" do
    test "true for registered, false otherwise" do
      assert Regions.exists?("eu-west")
      assert Regions.exists?("us-east")
      assert Regions.exists?("us-west")
      assert Regions.exists?("ap-southeast")
      assert Regions.exists?("sa-west")
      assert Regions.exists?("local-controller")
      refute Regions.exists?("local")
      refute Regions.exists?("nope")
      refute Regions.exists?(nil)
      refute Regions.exists?(:eu)
    end
  end

  describe "local controller region with worktree scoping" do
    test "kind cluster + URL pick up TUIST_DEV_INSTANCE" do
      stub(Tuist.Environment, :dev_instance_suffix, fn -> 42 end)
      controller_region = Regions.get("local-controller")

      assert controller_region.provisioner_config.kubernetes_client[:context] ==
               "kind-kura-dev-42"

      assert controller_region.provisioner_config.public_url == "http://localhost:4142"
    end

    test "falls back to suffix 0 outside mise" do
      stub(Tuist.Environment, :dev_instance_suffix, fn -> 0 end)
      controller_region = Regions.get("local-controller")

      assert controller_region.provisioner_config.kubernetes_client[:context] == "kind-kura-dev-0"
      assert controller_region.provisioner_config.public_url == "http://localhost:4100"
    end
  end

  defp read_repo_yaml(path) do
    "../../../.."
    |> Path.expand(__DIR__)
    |> Path.join(path)
    |> File.read!()
    |> YamlElixir.read_from_string!()
  end

  defp production_node_pool_location(production_cluster, node_pool) do
    production_cluster
    |> get_in(["spec", "topology", "workers", "machineDeployments"])
    |> Enum.find_value(fn machine_deployment ->
      if get_in(machine_deployment, ["metadata", "labels", "node.cluster.x-k8s.io/pool"]) ==
           node_pool do
        machine_deployment["failureDomain"]
      end
    end)
  end

  describe "peer_public_host/2 and peer_public_url/2" do
    test "interpolate the account handle and cluster for a managed region" do
      region = Regions.get("eu-west")

      assert Regions.peer_public_host("Acme", region) == "peer.acme-eu-west-1.kura.tuist.dev"

      assert Regions.peer_public_url("Acme", region) ==
               "https://peer.acme-eu-west-1.kura.tuist.dev:7443"
    end

    test "return nil for regions without a peer public host (local controller)" do
      region = Regions.get("local-controller")

      assert Regions.peer_public_host("acme", region) == nil
      assert Regions.peer_public_url("acme", region) == nil
    end
  end
end
