defmodule Tuist.Kura.Provisioner.KubernetesControllerTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Accounts.Account
  alias Tuist.Kubernetes.Client
  alias Tuist.Kura.Capacity
  alias Tuist.Kura.EgressLimits
  alias Tuist.Kura.Identity
  alias Tuist.Kura.Mesh
  alias Tuist.Kura.Provisioner.KubernetesController
  alias Tuist.Kura.Regions
  alias Tuist.Kura.Server
  alias Tuist.Kura.StableEndpoint

  setup :set_mimic_from_context

  setup do
    stub(Tuist.FeatureFlags, :kura_replica_spread_enabled?, fn _account -> false end)
    stub(Tuist.FeatureFlags, :kura_encrypted_volumes_enabled?, fn _account -> false end)
    stub(Tuist.FeatureFlags, :kura_thin_volumes_enabled?, fn _account -> false end)
    stub(Tuist.FeatureFlags, :kura_learned_memory_floor_enabled?, fn _account -> false end)
    stub(FunWithFlags, :enabled?, fn :kura_stable_hostname, _opts -> false end)

    stub(Identity, :endpoint_migration_enabled?, fn _account -> false end)
    stub(Identity, :endpoint_migration_paused?, fn _account -> false end)
    stub(Identity, :endpoint_handle, &Identity.tenant_id/1)
    stub(Identity, :client_handles, fn account -> [String.downcase(account.name)] end)
    # The manifest resolves the account's egress override from the database, the
    # same way it resolves its disk claim. These tests render manifests for
    # unpersisted accounts, so the unoverridden answer is stubbed here and the
    # tests that care about an override state their own.
    stub(EgressLimits, :override_for, fn _account, _region -> nil end)

    stub(EgressLimits, :effective_limits, fn _account, region, region_floor ->
      %{floor_mbps: region_floor, burst_mbps: Regions.egress_burst_mbps(region)}
    end)

    :ok
  end

  describe "sync_stable_endpoint/3" do
    setup do
      stub(StableEndpoint, :observe, fn _region, _name, _instance -> :ok end)
      stub(FunWithFlags, :enabled?, fn :kura_stable_hostname, _opts -> true end)
      :ok
    end

    test "disabled rollout leaves instances without stable fields untouched" do
      stub(FunWithFlags, :enabled?, fn :kura_stable_hostname, _opts -> false end)
      server = %Server{account: %Account{name: "acme"}, region: "eu-west", provisioner_node_ref: "instance"}
      expect(Client, :get_kura_instance, fn "kura", "instance", [timeout: 3_000] -> {:ok, %{"spec" => %{}}} end)
      reject(&Client.patch/3)
      assert :ok = KubernetesController.sync_stable_endpoint(server, Regions.get("eu-west"), [])
    end

    test "patches only stable intent with an optimistic concurrency guard" do
      stub(Tuist.Environment, :env, fn -> :prod end)

      region = Regions.get("eu-west")

      server = %Server{
        account: %Account{name: "acme"},
        region: region.id,
        status: :active,
        move_phase: :none,
        provisioner_node_ref: "instance"
      }

      instance = %{"metadata" => %{"resourceVersion" => "42", "generation" => 1}, "spec" => %{"image" => "unchanged"}}
      expect(Client, :get_kura_instance, fn "kura", "instance", [timeout: 3_000] -> {:ok, instance} end)

      expect(Client, :patch, fn "/apis/kura.tuist.dev/v1alpha1/namespaces/kura/kurainstances/instance",
                                [guard | changes],
                                [timeout: 3_000] ->
        assert guard == %{"op" => "test", "path" => "/metadata/resourceVersion", "value" => "42"}

        assert Map.new(changes, &{&1["path"], &1["value"]}) == %{
                 "/spec/stableHost" => "acme.cache.tuist.dev",
                 "/spec/stableAdvertise" => true,
                 "/spec/stableAWSRegion" => "eu-west-3"
               }

        {:ok, instance}
      end)

      assert {:ok, _} = KubernetesController.sync_stable_endpoint(server, region, [region.id])
    end

    test "explicitly withdraws advertisement when draining without removing rendering" do
      stub(Tuist.Environment, :env, fn -> :prod end)

      region = Regions.get("eu-west")

      server = %Server{
        account: %Account{name: "acme"},
        region: region.id,
        status: :drain_pending,
        move_phase: :none,
        provisioner_node_ref: "instance"
      }

      instance = %{
        "metadata" => %{"resourceVersion" => "42", "generation" => 1},
        "spec" => %{
          "stableHost" => "acme.cache.tuist.dev",
          "stableAdvertise" => true,
          "stableAWSRegion" => "eu-west-3"
        }
      }

      expect(Client, :get_kura_instance, fn "kura", "instance", [timeout: 3_000] -> {:ok, instance} end)

      expect(Client, :patch, fn _, [_guard, operation], [timeout: 3_000] ->
        assert operation == %{"op" => "add", "path" => "/spec/stableAdvertise", "value" => false}
        {:ok, instance}
      end)

      assert {:ok, _} = KubernetesController.sync_stable_endpoint(server, region, [region.id])
    end
  end

  describe "manifest/6" do
    test "host spread is opt-in per account and changes the manifest revision" do
      account = %{name: "tuist"}
      before = KubernetesController.manifest("test", "candidate", account, eu_region(), %Server{})
      refute Map.has_key?(before["spec"], "replicaSpreadTopologyKey")
      stub(Tuist.FeatureFlags, :kura_replica_spread_enabled?, fn ^account -> true end)
      after_manifest = KubernetesController.manifest("test", "candidate", account, eu_region(), %Server{})
      assert after_manifest["spec"]["replicaSpreadTopologyKey"] == "kubernetes.io/hostname"
      revision = "tuist.dev/kura-manifest-revision"

      assert after_manifest["metadata"]["annotations"][revision] ==
               before["metadata"]["annotations"][revision] <> "+host-spread"

      assert KubernetesController.manifest_revision(%Server{account: account}, eu_region()) ==
               after_manifest["metadata"]["annotations"][revision]
    end

    test "renders a KuraInstance without a per-account compute spec" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(),
          %Server{}
        )

      assert manifest["apiVersion"] == "kura.tuist.dev/v1alpha1"
      assert manifest["kind"] == "KuraInstance"
      assert manifest["metadata"]["name"] == "kura-tuist-eu-west-1"
      assert manifest["metadata"]["namespace"] == "kura"

      assert manifest["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"] ==
               KubernetesController.manifest_revision() <> "+backfill"

      spec = manifest["spec"]
      assert spec["accountHandle"] == "tuist"
      assert spec["tenantID"] == "tuist"
      assert spec["region"] == "eu-west"
      assert spec["image"] == "ghcr.io/tuist/kura:0.5.2"
      assert spec["publicHost"] == "tuist-eu-west-1.kura.tuist.dev"
      # gRPC co-hosts on the single public host: grpcPublicHost == publicHost.
      assert spec["grpcPublicHost"] == "tuist-eu-west-1.kura.tuist.dev"
      assert spec["ingressClassName"] == "kura-eu-west"
      refute Map.has_key?(spec, "peerTLSSecretName")
      refute Map.has_key?(spec, "tlsSecretName")
      assert spec["storageClassName"] == "hcloud-volumes"
      assert spec["nodeSelector"] == %{"node.cluster.x-k8s.io/pool" => "kura"}
      refute Map.has_key?(spec, "extensionScript")

      refute Map.has_key?(spec, "resources")
      refute Map.has_key?(spec, "podAnnotations")

      env = Map.new(spec["extraEnv"], &{&1["name"], &1["value"]})
      assert env["KURA_CONTROL_PLANE_URL"] == "https://tuist.dev"
      assert env["KURA_AUTH_TUIST_URL"] == "https://tuist.dev"

      # Paired with the URL on purpose. A node reads a blank URL as no
      # configuration and starts serving the cache unauthorized; with this set
      # it refuses to start, so the failure is visible rather than silent.
      assert env["KURA_AUTH_ENABLED"] == "true"
      assert env["KURA_CONTROL_PLANE_CLIENT_ID"] == "00000000-0000-0000-0000-000000000001"
      refute Map.has_key?(env, "KURA_CONTROL_PLANE_CLIENT_SECRET")

      refute Map.has_key?(env, "KURA_PEERS")

      # The verifier material lives in the kura-shared-secrets Kubernetes
      # Secret; the controller envFroms it into the pod. It must NEVER
      # appear in the spec, which anyone with list/watch on KuraInstance
      # can read. The signing secret must not reach a node at all — it
      # would let one mint what it verifies — and even the public half
      # belongs in the Secret rather than here.
      refute Map.has_key?(env, "KURA_AUTH_JWT_SECRET")
      refute Map.has_key?(env, "KURA_AUTH_JWT_PUBLIC_KEY")
    end

    test "reserves the Egress floor for enterprise accounts" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          eu_region(%{
            egress_guaranteed_mbps: 25,
            pod_annotations: %{"kubernetes.io/egress-bandwidth" => "1500M"}
          }),
          %Server{}
        )

      spec = manifest["spec"]
      # Enterprise floor: bin-packed against the node's tuist.dev/egress-mbps capacity.
      assert spec["egressGuaranteedMbps"] == 25
      # Burst ceiling rides the pod annotation (everyone gets it).
      assert spec["podAnnotations"] == %{"kubernetes.io/egress-bandwidth" => "1500M"}
    end

    test "renders a zero egress floor for non-enterprise accounts" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :air end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          eu_region(%{
            egress_guaranteed_mbps: 25,
            pod_annotations: %{"kubernetes.io/egress-bandwidth" => "1500M"}
          }),
          %Server{}
        )

      spec = manifest["spec"]
      # Zero keeps the effective value explicit without requesting the extended resource.
      assert spec["egressGuaranteedMbps"] == 0
      # The burst ceiling still applies.
      assert spec["podAnnotations"] == %{"kubernetes.io/egress-bandwidth" => "1500M"}
    end

    test "carries the account's egress override as its own fields" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)
      stub(EgressLimits, :override_for, fn _account, _region -> %{floor_mbps: 400, burst_mbps: 200} end)
      stub(EgressLimits, :effective_limits, fn _account, _region, _floor -> %{floor_mbps: 400, burst_mbps: 200} end)

      region =
        eu_region(%{
          egress_guaranteed_mbps: 25,
          egress_burst_mbps: 1500,
          pod_annotations: %{"kubernetes.io/egress-bandwidth" => "1500M"}
        })

      spec =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          region,
          %Server{}
        )["spec"]

      # The two fields that already carried the region's numbers now carry the
      # account's: the floor as the reservation the scheduler bin-packs, the
      # ceiling as the annotation Cilium paces and the shaper builds its class
      # from. No third field, so the three can never disagree.
      assert spec["egressGuaranteedMbps"] == 400
      assert spec["podAnnotations"] == %{"kubernetes.io/egress-bandwidth" => "200M"}
      refute Map.has_key?(spec, "egressFloorMbps")
      refute Map.has_key?(spec, "egressBurstMbps")
    end

    test "renders the region's own pair for an account that overrides nothing" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)

      region =
        eu_region(%{
          egress_guaranteed_mbps: 25,
          egress_burst_mbps: 1500,
          pod_annotations: %{"kubernetes.io/egress-bandwidth" => "1500M"}
        })

      spec =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          region,
          %Server{}
        )["spec"]

      assert spec["egressGuaranteedMbps"] == 25
      assert spec["podAnnotations"] == %{"kubernetes.io/egress-bandwidth" => "1500M"}
    end

    test "ignores an egress override in a region that shapes no egress" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(EgressLimits, :override_for, fn _account, _region -> %{floor_mbps: 400, burst_mbps: 200} end)

      stub(EgressLimits, :effective_limits, fn _account, _region, _floor ->
        %{floor_mbps: 400, burst_mbps: 200}
      end)

      spec =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          eu_region(),
          %Server{}
        )["spec"]

      refute Map.has_key?(spec, "egressGuaranteedMbps")
      refute Map.has_key?(spec, "podAnnotations")
    end

    test "sizes the memory profile per tier on a box that governs memory" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)

      profile = fn plan ->
        stub(Tuist.Billing, :effective_plan, fn _ -> plan end)

        spec =
          "kura-tuist-eu-west-1"
          |> KubernetesController.manifest(
            "0.5.2",
            %Account{id: 1, name: "tuist"},
            eu_region(%{memory_governed: true, memory_ceiling_bin_packed: true}),
            %Server{},
            "return true"
          )
          |> Map.fetch!("spec")

        {spec["memoryFloorMib"], spec["memoryCeilingMib"], spec["memoryCeilingBinPacked"], spec["cpuCeilingMilli"]}
      end

      # The floor is the standing reservation and descends with the tier. The
      # ceiling — how large a burst Kura admits before shedding — is shared by
      # the paid tiers. The CPU ceiling is
      # the same grant for the other compressible resource; its floor is absent
      # because the controller observes that per instance.
      assert profile.(:enterprise) == {1024, 4096, true, 4000}
      assert profile.(:pro) == {512, 4096, true, 4000}
      assert profile.(:air) == {256, 768, true, 1000}
    end

    test "lets the controller raise a paid plan's floor only for an account that opted in" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      region = eu_region(%{memory_governed: true})
      account = %Account{id: 1, name: "tuist"}

      render = fn plan, opted_in? ->
        stub(Tuist.Billing, :effective_plan, fn _ -> plan end)
        stub(Tuist.FeatureFlags, :kura_learned_memory_floor_enabled?, fn ^account -> opted_in? end)
        manifest = KubernetesController.manifest("kura-tuist-eu-west-1", "0.5.2", account, region, %Server{})
        revision = KubernetesController.manifest_revision(%Server{account: account}, region)
        assert manifest["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"] == revision
        {manifest["spec"]["memoryFloorMaxMib"], revision}
      end

      {nil, off} = render.(:enterprise, false)
      {4096, on} = render.(:enterprise, true)
      {2048, _pro} = render.(:pro, true)
      # Air's floor is fixed, so opting in changes nothing, revision included.
      assert {nil, :air |> render.(false) |> elem(1)} == render.(:air, true)

      # The revision moves with the flag, which is what re-applies a live
      # instance when an account opts in or out.
      refute off == on
    end

    test "sizes a self-hosted deployment off its license rather than a subscription" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      # A self-hosted deployment has no subscriptions, so resolving a plan would
      # put every account on the standard profile. Its Enterprise license is the
      # entitlement, which is why the plan is never looked up here.
      stub(Tuist.Environment, :tuist_hosted?, fn -> false end)
      reject(&Tuist.Billing.effective_plan/1)

      spec =
        "kura-tuist-eu-west-1"
        |> KubernetesController.manifest(
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          eu_region(%{memory_governed: true}),
          %Server{},
          "return true"
        )
        |> Map.fetch!("spec")

      assert {spec["memoryFloorMib"], spec["memoryCeilingMib"]} == {1024, 4096}
    end

    test "leaves the memory profile to the controller default on a box that does not govern memory" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      # A pod that requests tuist.dev/memory-ceiling-mib on a node pool the CAPI
      # provider does not patch never schedules, so an ungoverned region must
      # emit nothing at all rather than a profile the node cannot satisfy.
      reject(&Tuist.Billing.effective_plan/1)

      spec =
        "kura-tuist-eu-west-1"
        |> KubernetesController.manifest(
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          eu_region(),
          %Server{},
          "return true"
        )
        |> Map.fetch!("spec")

      refute Map.has_key?(spec, "memoryFloorMib")
      refute Map.has_key?(spec, "memoryCeilingMib")
      refute Map.has_key?(spec, "memoryCeilingBinPacked")
      refute Map.has_key?(spec, "cpuCeilingMilli")
    end

    test "arms the peer-view sync for every account in a mesh region, entitled to self-host or not" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)

      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)

      entitled =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          eu_region(%{mesh: true}),
          %Server{}
        )

      entitled_env = Map.new(entitled["spec"]["extraEnv"], &{&1["name"], &1["value"]})
      assert entitled_env["KURA_MESH_PEERS_SYNC"] == "true"

      # The peer view carries the replication roles beside the self-hosted
      # peers, and a managed pod needs the roles whether or not its account
      # can ever enroll a self-hosted peer.
      stub(Tuist.Billing, :effective_plan, fn _ -> :air end)

      non_entitled =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          eu_region(%{mesh: true}),
          %Server{}
        )

      non_entitled_env = Map.new(non_entitled["spec"]["extraEnv"], &{&1["name"], &1["value"]})
      assert non_entitled_env["KURA_MESH_PEERS_SYNC"] == "true"
    end

    test "renders KURA_REPLICATION_PULL and the +pull revision marker for every mesh instance" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Environment, :tuist_hosted?, fn -> false end)

      account = %Account{id: 1, name: "tuist"}
      region = eu_region(%{mesh: true})

      pulling = KubernetesController.manifest("kura-tuist-eu-west-1", "0.5.2", account, region, %Server{})
      pulling_env = Map.new(pulling["spec"]["extraEnv"], &{&1["name"], &1["value"]})
      assert pulling_env["KURA_REPLICATION_PULL"] == "true"

      # Rendered as env, never as a CRD field: an undeclared field fails every
      # rollout bump until the CRD is upgraded.
      refute Enum.any?(pulling["spec"], fn {key, _} -> String.contains?(String.downcase(key), "pull") end)

      # The marker every flipped account already carried, held constant so
      # the removal of the per-account flag rolls nothing.
      assert pulling["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"] ==
               KubernetesController.manifest_revision() <> "+pull+backfill"
    end

    test "leaves an instance outside a mesh region without the pull env or marker" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          eu_region(),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})
      refute Map.has_key?(env, "KURA_REPLICATION_PULL")

      # No peer to pull from, so nothing to roll the instance for.
      assert manifest["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"] ==
               KubernetesController.manifest_revision() <> "+backfill"
    end

    test "renders the backfill walker flag for every account, with a matching revision" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          eu_region(),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})
      assert env["KURA_BACKFILL_ENABLED"] == "true"

      # The env must move the revision or the reconciler would never apply it,
      # and the marker is the same one already-gated accounts carry, so they
      # stay byte-identical and are not rolled.
      assert manifest["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"] ==
               KubernetesController.manifest_revision() <> "+backfill"
    end

    test "renders runner sizing without requesting an unadvertised memory ceiling resource" do
      stub(Mesh, :self_hosted_peer_urls, fn _ -> [] end)
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)

      {:ok, region} = Regions.fetch("scw-fr-par-runners")

      account = %Account{id: 1, name: "tuist"}
      server = %Server{account: account, storage_claim_size: "50Gi"}

      manifest =
        KubernetesController.manifest(
          "kura-tuist-scw-fr-par-runners",
          "0.5.2",
          account,
          region,
          server
        )

      spec = manifest["spec"]
      assert spec["storageSize"] == "50Gi"
      assert spec["memoryFloorMib"] == 1024
      assert spec["memoryCeilingMib"] == 4096
      assert spec["cpuCeilingMilli"] == 4000
      refute Map.has_key?(spec, "memoryCeilingBinPacked")
      assert spec["replicas"] == 2
      assert spec["exposeNodePort"]

      legacy_region = %{region | provisioner_config: Map.put(region.provisioner_config, :memory_governed, false)}
      revision = KubernetesController.manifest_revision(server, region)
      refute revision == KubernetesController.manifest_revision(server, legacy_region)
      assert manifest["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"] == revision

      env = Map.new(spec["extraEnv"], &{&1["name"], &1["value"]})
      assert env["KURA_BACKFILL_ENABLED"] == "true"
    end

    test "hands the pod the country and subdivision its region's datacenter sits in" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          eu_region(%{country: "FR", subdivision: "FR-IDF"}),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})
      assert env["KURA_NODE_COUNTRY"] == "FR"
      assert env["KURA_NODE_SUBDIVISION"] == "FR-IDF"
    end

    test "omits both location variables for a region that declares no datacenter location" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          eu_region(),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})
      refute Map.has_key?(env, "KURA_NODE_COUNTRY")
      refute Map.has_key?(env, "KURA_NODE_SUBDIVISION")
    end

    test "does not resolve entitlements when the region has no gated manifest fields" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      reject(&Tuist.Billing.effective_plan/1)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          eu_region(),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})
      refute Map.has_key?(env, "KURA_MESH_PEERS_SYNC")
      refute Map.has_key?(manifest["spec"], "egressGuaranteedMbps")
    end

    test "emits the mesh flag only when the region enables the per-account peer mesh" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      meshed =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{mesh: true}),
          %Server{}
        )

      assert meshed["spec"]["mesh"] == true

      unmeshed =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(),
          %Server{}
        )

      refute Map.has_key?(unmeshed["spec"], "mesh")
    end

    test "injects self-hosted peers only for a self-hosting-capable account, syncing the view for both" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      region = eu_region(%{mesh: true})
      account = %Account{id: 1, name: "tuist"}
      external_peers = ["https://kura.acme.example:7443"]

      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)

      entitled =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          account,
          region,
          %Server{},
          external_peers
        )

      entitled_env = Map.new(entitled["spec"]["extraEnv"], &{&1["name"], &1["value"]})
      assert entitled_env["KURA_MESH_PEERS_SYNC"] == "true"
      assert entitled["spec"]["meshExternalPeers"] == external_peers

      # The entitlement still gates whose self-hosted peers reach the pods —
      # the roster can never diverge from who may actually join — but the
      # view itself is synced regardless, for the roles it carries.
      stub(Tuist.Billing, :effective_plan, fn _ -> :air end)

      non_entitled =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          account,
          region,
          %Server{},
          external_peers
        )

      non_entitled_env = Map.new(non_entitled["spec"]["extraEnv"], &{&1["name"], &1["value"]})
      assert non_entitled_env["KURA_MESH_PEERS_SYNC"] == "true"
      refute Map.has_key?(non_entitled["spec"], "meshExternalPeers")
    end

    test "resolves the subscription once for every entitlement-dependent manifest field" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      account = %Account{id: 1, name: "tuist"}

      expect(Tuist.Billing, :effective_plan, 1, fn ^account -> :enterprise end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          account,
          eu_region(%{mesh: true, egress_guaranteed_mbps: 25}),
          %Server{},
          ["https://kura.acme.example:7443"]
        )

      assert manifest["spec"]["meshExternalPeers"] == ["https://kura.acme.example:7443"]
      assert manifest["spec"]["egressGuaranteedMbps"] == 25

      assert Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})[
               "KURA_MESH_PEERS_SYNC"
             ] == "true"
    end

    test "withholds peer-view sync outside a mesh region" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          eu_region(),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})
      refute Map.has_key?(env, "KURA_MESH_PEERS_SYNC")
    end

    test "emits the public peer host and external peers for a meshed region" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      bridged =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          eu_region(%{mesh: true}),
          %Server{},
          ["https://kura.acme.example:7443"]
        )

      assert bridged["spec"]["meshPublicPeerHost"] == "peer.tuist-eu-west-1.kura.tuist.dev"
      assert bridged["spec"]["meshExternalPeers"] == ["https://kura.acme.example:7443"]

      assert bridged["spec"]["meshPublicPeerLoadBalancerAnnotations"] == %{
               "load-balancer.hetzner.cloud/location" => "fsn1",
               "load-balancer.hetzner.cloud/node-selector" => "node.cluster.x-k8s.io/pool=kura"
             }

      unbridged =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(),
          %Server{}
        )

      refute Map.has_key?(unbridged["spec"], "meshPublicPeerHost")
      refute Map.has_key?(unbridged["spec"], "meshExternalPeers")
    end

    test "fronts the public peer plane with host-network + failover IP on a bare-metal region" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      host_network =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{mesh: true, gateway: :host_network, hetzner_location: nil, failover_ip: "203.0.113.10"}),
          %Server{}
        )

      assert host_network["spec"]["meshPeerHostNetwork"] == true
      assert host_network["spec"]["meshPeerFailoverIp"] == "203.0.113.10"
      # The customer plane is host-network too, so each account resolves to its
      # own box via a per-account DNSEndpoint the controller publishes.
      assert host_network["spec"]["publicHostNetwork"] == true
      # The Hetzner peer LoadBalancer annotations drop out on host-network regions.
      refute Map.has_key?(host_network["spec"], "meshPublicPeerLoadBalancerAnnotations")

      hetzner =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{mesh: true}),
          %Server{}
        )

      refute Map.has_key?(hetzner["spec"], "meshPeerHostNetwork")
      refute Map.has_key?(hetzner["spec"], "meshPeerFailoverIp")
      # LB regions publish the customer host off the gateway Service/Ingress, so
      # the per-account DNSEndpoint (publicHostNetwork) stays off.
      refute Map.has_key?(hetzner["spec"], "publicHostNetwork")
    end

    test "withholds the customer host and pins the box for a moving-in warm-handoff target" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      region = eu_region(%{gateway: :host_network, mesh: true})

      moving_in =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1-m",
          "0.5.2",
          %{name: "tuist"},
          region,
          %Server{move_phase: :moving_in, target_node: "box-2"}
        )

      # A warm-handoff target warms on the peer plane only: no customer host, so
      # the controller leaves its Ingress/DNS/Certificate unreconciled and the
      # source keeps sole ownership until the target is promoted.
      refute Map.has_key?(moving_in["spec"], "publicHost")
      refute Map.has_key?(moving_in["spec"], "grpcPublicHost")
      assert moving_in["spec"]["meshPublicPeerHost"] == "peer.tuist-eu-west-1.kura.tuist.dev"
      # And it is pinned to the destination box.
      assert moving_in["spec"]["nodeSelector"]["kubernetes.io/hostname"] == "box-2"

      steady_state =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          region,
          %Server{move_phase: :none}
        )

      # The steady-state (:none) server owns the customer host.
      assert is_binary(steady_state["spec"]["publicHost"])
      refute Map.get(steady_state["spec"]["nodeSelector"] || %{}, "kubernetes.io/hostname")

      moving_out =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1-source",
          "0.5.2",
          %{name: "tuist"},
          region,
          %Server{move_phase: :moving_out}
        )

      assert moving_out["spec"]["meshPublicPeerHost"] == "peer.tuist-eu-west-1.kura.tuist.dev"
    end

    test "omits external peers for a meshed region with no self-hosted nodes" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{mesh: true}),
          %Server{},
          []
        )

      assert manifest["spec"]["meshPublicPeerHost"] == "peer.tuist-eu-west-1.kura.tuist.dev"
      refute Map.has_key?(manifest["spec"], "meshExternalPeers")
    end

    test "emits tolerations only when the region declares them" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      tolerations = [%{"key" => "tuist.dev/runner-cache", "operator" => "Exists", "effect" => "NoSchedule"}]

      tolerated =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{tolerations: tolerations}),
          %Server{}
        )

      assert tolerated["spec"]["tolerations"] == tolerations

      untolerated =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(),
          %Server{}
        )

      refute Map.has_key?(untolerated["spec"], "tolerations")
    end

    test "normalizes account handles for DNS-label KuraInstance fields" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      manifest =
        KubernetesController.manifest(
          "kura-bumble-eu-west-1",
          "0.5.2",
          %{name: "Bumble"},
          eu_region(),
          %Server{}
        )

      assert manifest["metadata"]["labels"]["tuist.dev/account"] == "bumble"

      spec = manifest["spec"]
      assert spec["accountHandle"] == "bumble"
      assert spec["tenantID"] == "bumble"
      assert spec["publicHost"] == "bumble-eu-west-1.kura.tuist.dev"
      assert spec["grpcPublicHost"] == "bumble-eu-west-1.kura.tuist.dev"
    end

    test "uses the shared regional ingress class and adds no dedicated-gateway annotation" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-us-east-1",
          "0.5.2",
          %{name: "tuist"},
          us_east_region(%{gateway: :host_network}),
          %Server{}
        )

      assert manifest["spec"]["ingressClassName"] == "kura-us-east"
      refute Map.has_key?(manifest["metadata"]["annotations"], "tuist.dev/kura-gateway")
    end

    test "uses the region-configured Tuist server URL for managed eu-west Kura instances" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{
            tuist_base_url: "http://tuist-tuist-server.tuist-canary.svc.cluster.local:80"
          }),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})

      assert env["KURA_CONTROL_PLANE_URL"] ==
               "http://tuist-tuist-server.tuist-canary.svc.cluster.local:80"

      assert env["KURA_AUTH_TUIST_URL"] ==
               "http://tuist-tuist-server.tuist-canary.svc.cluster.local:80"
    end

    test "falls back to the app URL when the region has no configured Tuist server URL" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})

      assert env["KURA_CONTROL_PLANE_URL"] == "https://tuist.dev"
      assert env["KURA_AUTH_TUIST_URL"] == "https://tuist.dev"
    end

    test "pins the CAS capacity to the region's declared storage size" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      stub(Tuist.Environment, :kura_control_plane_client_id, fn -> nil end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{storage_size: "50Gi"}),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})

      # 50Gi less the 6.2Gi tmp reserve (an eighth of the claim) and one 512Mi
      # segment, less 3% for the index. Without this the runtime would size the
      # ring from the node's whole disk instead.
      assert env["KURA_CAS_CAPACITY_BYTES"] == "45046153871"
    end

    test "leaves a 20Gi volume room for staging and index alongside the ring" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      stub(Tuist.Environment, :kura_control_plane_client_id, fn -> nil end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-staging-runners-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{storage_size: "20Gi"}),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})
      capacity = String.to_integer(env["KURA_CAS_CAPACITY_BYTES"])

      assert capacity == 17_706_002_677

      # The ring plus the tmp reserve plus a rotation has to stay inside the
      # volume. A flat percentage passes at 50Gi and overruns here, which on an
      # enforced class is ENOSPC.
      tmp = staging_bytes(env)
      segment = 512 * 1024 * 1024
      assert capacity + tmp + segment < 20 * 1024 * 1024 * 1024
    end

    test "every registered region derives a budget Kura can honour" do
      # This unpersisted account has no placement. Keep the catalog-wide
      # capacity check independent of the placement database.
      stub(StableEndpoint, :intent, fn server, region -> StableEndpoint.intent(server, region, []) end)

      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      stub(Tuist.Environment, :kura_control_plane_client_id, fn -> nil end)

      segment = 512 * 1024 * 1024
      floor = 5 * segment

      for region <- Enum.filter(Regions.all(), &(&1.provisioner == KubernetesController)) do
        # Building the manifest at all is the assertion for the sizes: an
        # unparseable quantity raises, so a typo in a spec fails here rather than
        # degrading to the statvfs budget in production.
        manifest =
          KubernetesController.manifest(
            "kura-tuist-#{region.id}-1",
            "0.5.2",
            # An empty subscription list keeps the plan lookup in memory, and
            # resolves to :air, which is the profile most regions render.
            %Account{id: 1, name: "tuist", subscriptions: []},
            region,
            %Server{}
          )

        env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})

        case env["KURA_CAS_CAPACITY_BYTES"] do
          nil ->
            :ok

          value ->
            capacity = String.to_integer(value)
            envelope = envelope_bytes(region)
            # Absent means Kura's own 8Gi default, which is what a claim large
            # enough to keep it renders.
            tmp = staging_bytes(env)

            assert capacity < Integer.pow(2, 64), "#{region.id} declares a capacity Kura's u64 config rejects"
            assert capacity >= floor, "#{region.id} budgets under Kura's ring floor, which the runtime raises"

            assert tmp >= 2 * 1024 * 1024 * 1024,
                   "#{region.id} stages less than one max-size module upload, which Kura rejects outright"

            assert div(capacity, segment) * segment + tmp + segment <= envelope,
                   "#{region.id} overruns its declared envelope once staging and a rotation are reserved"
        end
      end
    end

    test "omits the CAS capacity when the budget would land under Kura's ring floor" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      stub(Tuist.Environment, :kura_control_plane_client_id, fn -> nil end)

      # 5Gi clears the reserves, so a budget is derivable, but it comes to
      # ~2.4GiB and Kura clamps the ring up to its 2.5GiB floor. Emitting the
      # derived value would promise a ring the runtime does not honour, and the
      # floor plus the reserves overruns the volume. Every claim the ladder
      # actually hands out sits well clear of this: the smallest, 8Gi, now
      # derives a 5.3GiB ring.
      manifest =
        KubernetesController.manifest(
          "kura-tuist-under-floor-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{storage_size: "5Gi"}),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})

      refute Map.has_key?(env, "KURA_CAS_CAPACITY_BYTES")
    end

    test "emits a budget that Kura's ring floor does not raise" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      stub(Tuist.Environment, :kura_control_plane_client_id, fn -> nil end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-above-floor-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{storage_size: "12Gi"}),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})
      capacity = String.to_integer(env["KURA_CAS_CAPACITY_BYTES"])
      tmp = staging_bytes(env)

      segment = 512 * 1024 * 1024
      floor = 5 * segment

      # Above the floor the clamp is a no-op, so the ring Kura resolves is the
      # segment count this budget buys and the reserves still hold.
      assert capacity >= floor
      assert div(capacity, segment) * segment + tmp + segment < 12 * 1024 * 1024 * 1024
    end

    test "raises rather than falling back to statvfs when a region's size cannot be parsed" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      stub(Tuist.Environment, :kura_control_plane_client_id, fn -> nil end)

      assert_raise ArgumentError, ~r/unparseable storage quantity/, fn ->
        KubernetesController.manifest(
          "kura-tuist-typo-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{storage_size: "1.5Ti"}),
          %Server{}
        )
      end
    end

    test "omits the CAS capacity when the declared size cannot fit staging" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      stub(Tuist.Environment, :kura_control_plane_client_id, fn -> nil end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-tiny-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{storage_size: "2Gi"}),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})

      refute Map.has_key?(env, "KURA_CAS_CAPACITY_BYTES")
    end

    test "budgets the CAS from disk_envelope_size without moving the declared storage size" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      stub(Tuist.Environment, :kura_control_plane_client_id, fn -> nil end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-scw-fr-par-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{storage_size: "50Gi", disk_envelope_size: "200Gi"}),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})

      # Budgeted from the 200Gi override, not the 50Gi claim.
      assert env["KURA_CAS_CAPACITY_BYTES"] == "199452912517"

      # storageSize must stay at the claim: the controller patches live PVCs up to
      # spec.storageSize on every reconcile, and scw-local-nvme is not expandable,
      # so raising it would wedge every instance that already exists.
      assert manifest["spec"]["storageSize"] == "50Gi"
    end

    test "renders the instance's own claim over the region's" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      stub(Tuist.Environment, :kura_control_plane_client_id, fn -> nil end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{storage_size: "50Gi", replicas: 2}),
          %Server{storage_claim_size: "24Gi"}
        )

      assert manifest["spec"]["storageSize"] == "24Gi"

      # The replica count stays the region's.
      assert manifest["spec"]["replicas"] == 2
    end

    test "budgets the ring from the instance's claim, not the region's" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      stub(Tuist.Environment, :kura_control_plane_client_id, fn -> nil end)

      # The ring each claim leaves once the staging reserve, one rotation
      # segment and 3% for the index are taken: a region-derived budget would
      # hand all three the same ring and let a small instance overrun the claim
      # its pod reserved.
      for {claim, ring_gib} <- [{"50Gi", 41.95}, {"30Gi", 24.98}, {"8Gi", 5.33}, {"6Gi", 3.40}] do
        manifest =
          KubernetesController.manifest(
            "kura-tuist-eu-west-1",
            "0.5.2",
            %{name: "tuist"},
            eu_region(%{storage_size: "50Gi"}),
            %Server{storage_claim_size: claim}
          )

        env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})
        capacity = String.to_integer(env["KURA_CAS_CAPACITY_BYTES"])

        assert_in_delta capacity / (1024 * 1024 * 1024), ring_gib, 0.1

        # Whatever the claim, the ring plus staging plus one rotation stays
        # inside it.
        {claim_gib, "Gi"} = Integer.parse(claim)
        assert capacity + staging_bytes(env) + 512 * 1024 * 1024 < claim_gib * 1024 * 1024 * 1024
      end
    end

    test "keeps the envelope override ahead of the instance's claim" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      stub(Tuist.Environment, :kura_control_plane_client_id, fn -> nil end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-local-controller",
          "0.5.2",
          %{name: "tuist"},
          eu_region(%{storage_size: "50Gi", disk_envelope_size: "200Gi"}),
          %Server{storage_claim_size: "24Gi"}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})

      assert env["KURA_CAS_CAPACITY_BYTES"] == "199452912517"
      assert manifest["spec"]["storageSize"] == "24Gi"
    end

    test "omits the CAS capacity when the region declares no storage size" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      stub(Tuist.Environment, :kura_control_plane_client_id, fn -> nil end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          eu_region(),
          %Server{}
        )

      env = Map.new(manifest["spec"]["extraEnv"], &{&1["name"], &1["value"]})

      refute Map.has_key?(env, "KURA_CAS_CAPACITY_BYTES")
    end

    test "renders local controller overrides for kind testing" do
      stub(Tuist.Environment, :app_url, fn -> "http://localhost:8080" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-local-controller",
          "0.5.2",
          %{name: "tuist"},
          local_controller_region(),
          %Server{}
        )

      spec = manifest["spec"]
      assert spec["region"] == "local-controller"
      assert spec["replicas"] == 1
      assert spec["storageSize"] == "10Gi"
      assert spec["nodeSelector"] == %{"kubernetes.io/os" => "linux"}
      refute Map.has_key?(spec, "ingressClassName")
      refute Map.has_key?(spec, "publicHost")
      refute Map.has_key?(spec, "grpcPublicHost")

      env = Map.new(spec["extraEnv"], &{&1["name"], &1["value"]})
      assert env["KURA_CONTROL_PLANE_URL"] == "http://host.docker.internal:8080"

      assert env["KURA_AUTH_TUIST_URL"] ==
               "http://host.docker.internal:8080"

      assert env["KURA_CONTROL_PLANE_CLIENT_ID"] == "00000000-0000-0000-0000-000000000001"
      refute Map.has_key?(env, "KURA_CONTROL_PLANE_CLIENT_SECRET")

      assert env["KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT"] == "http://127.0.0.1:4318/v1/traces"
    end
  end

  # The reconcile path resolves an override from the database and nothing else.
  # It must never reach the cluster reads behind the ops form's headroom bound:
  # those exist to refuse a number an operator is typing, and a cluster that
  # cannot be read has to cost a bound on a form, never an instance its limits.
  # Rejected rather than stubbed, so wiring one in fails here.
  describe "the reconcile path and the cluster" do
    setup do
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      Mimic.reject(&Capacity.egress_headroom/2)
      Mimic.reject(&Capacity.egress_budget_mbps/1)
      Mimic.reject(&Client.list_pods_on_node/2)
      Mimic.reject(&Client.get_node/2)
      :ok
    end

    test "renders a manifest without reading the cluster" do
      region = eu_region(%{egress_guaranteed_mbps: 25, egress_burst_mbps: 1500})

      spec =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %Account{id: 1, name: "tuist"},
          region,
          %Server{}
        )["spec"]

      assert spec["egressGuaranteedMbps"] == 25
    end

    test "resolves a revision without reading the cluster" do
      region = eu_region(%{egress_guaranteed_mbps: 25, egress_burst_mbps: 1500})
      server = %Server{account: %Account{id: 1, name: "tuist"}}

      assert String.ends_with?(KubernetesController.manifest_revision(server, region), "+egress25-1500")
    end
  end

  describe "manifest_revision/2 and the egress pair" do
    # The reconciler converges on the revision alone, so the revision has to be
    # a function of what the manifest renders. Keying it on the override instead
    # was a hole: the same override renders different numbers when the region's
    # own pair or the account's entitlement moves, and the instance would sit on
    # a revision that no longer described it.
    test "moves the revision so the reconciler re-applies" do
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)

      region = eu_region(%{egress_guaranteed_mbps: 25, egress_burst_mbps: 1500})
      server = %Server{account: %Account{id: 1, name: "tuist"}}

      unoverridden = KubernetesController.manifest_revision(server, region)
      assert String.ends_with?(unoverridden, "+egress25-1500")

      stub(EgressLimits, :effective_limits, fn _account, _region, _floor ->
        %{floor_mbps: 400, burst_mbps: 200}
      end)

      overridden = KubernetesController.manifest_revision(server, region)

      refute overridden == unoverridden
      assert String.ends_with?(overridden, "+egress400-200")
    end

    # Nothing to describe where nothing shapes egress, and saying so would move
    # the revision of every instance in the cloud regions for no change.
    test "says nothing for a region that shapes no egress" do
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)

      server = %Server{account: %Account{id: 1, name: "tuist"}}

      refute String.contains?(KubernetesController.manifest_revision(server, eu_region()), "+egress")
    end
  end

  describe "manifest_revision/2 and the internal TLS control plane" do
    # Existing instances take a new control-plane URL only through a revision
    # change, and a region still on plaintext must keep its revision or every
    # instance would re-apply on the deploy that ships this.
    test "moves only for a region on the internal TLS URL" do
      tls_url = "https://tuist-tuist-server.tuist.svc.cluster.local"
      server = %Server{account: %Account{id: 1, name: "tuist"}}
      stub(Tuist.Environment, :kura_tuist_tls_url, fn -> nil end)
      plain = KubernetesController.manifest_revision(server, eu_region(%{tuist_base_url: "http://plain"}))
      refute plain =~ "+cptls"

      stub(Tuist.Environment, :kura_tuist_tls_url, fn -> tls_url end)
      assert KubernetesController.manifest_revision(server, eu_region(%{tuist_base_url: "http://plain"})) == plain

      moved = KubernetesController.manifest_revision(server, eu_region(%{tuist_base_url: tls_url}))
      assert moved == plain <> "+cptls"
    end
  end

  describe "manifest_revision/2 and the CPU ceiling" do
    # The reconciler re-applies an existing instance only when the desired
    # revision differs from the annotation the live resource carries. A new
    # manifest field that does not move the revision therefore reaches new
    # instances only, and every instance already running keeps a manifest that
    # no longer describes it.
    test "moves the revision so existing instances are re-applied" do
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)
      server = %Server{account: %Account{id: 1, name: "tuist"}}
      region = eu_region(%{memory_governed: true})

      revision = KubernetesController.manifest_revision(server, region)

      assert String.contains?(revision, "+cpu4000")
    end

    test "keys the revision on the granted ceiling, so retuning a plan re-applies" do
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      server = %Server{account: %Account{id: 1, name: "tuist"}}
      region = eu_region(%{memory_governed: true})

      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)
      enterprise = KubernetesController.manifest_revision(server, region)

      stub(Tuist.Billing, :effective_plan, fn _ -> :air end)
      air = KubernetesController.manifest_revision(server, region)

      refute enterprise == air
    end

    # An ungoverned region renders no ceiling, so its instances must not take a
    # new revision and roll for a field they do not gain.
    test "leaves an ungoverned region's revision alone" do
      server = %Server{account: %{name: "tuist"}}

      refute String.contains?(KubernetesController.manifest_revision(server, eu_region()), "+cpu")
    end
  end

  describe "manifest_revision/2" do
    test "matches the base revision when no self-hosted peers are enrolled" do
      # A non-hosted (self-hosted Tuist) deployment grants every feature, so the
      # account is sync-enabled and no marker is added — the base-revision case.
      stub(Tuist.Environment, :tuist_hosted?, fn -> false end)
      stub(Mesh, :self_hosted_peer_urls, fn _ -> [] end)

      assert KubernetesController.manifest_revision(%Server{account: %{name: "tuist"}}, eu_region(%{mesh: true})) ==
               KubernetesController.manifest_revision() <> "+pull+backfill"
    end

    test "changes when a peer is enrolled, matching the rendered manifest annotation" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      region = eu_region(%{mesh: true})
      peers = ["https://kura.acme.example:7443"]
      stub(Mesh, :self_hosted_peer_urls, fn _ -> peers end)

      revision = KubernetesController.manifest_revision(%Server{account: %{name: "tuist"}}, region)
      refute revision == KubernetesController.manifest_revision()

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          %{name: "tuist"},
          region,
          %Server{},
          peers
        )

      assert manifest["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"] == revision
    end

    # TUIST-X8-06: managed pods dial their KURA_PEERS from inside Tuist's network.
    test "on a hosted deployment, leaves out enrolled peers that name hosts inside Tuist's network" do
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)
      region = eu_region(%{mesh: true})
      server = %Server{account: %Account{id: 1, name: "tuist"}}

      stub(Mesh, :self_hosted_peer_urls, fn _ -> [] end)
      without_peers = KubernetesController.manifest_revision(server, region)

      stub(Mesh, :self_hosted_peer_urls, fn _ -> ["http://169.254.169.254", "https://kubernetes.default.svc:443"] end)
      assert KubernetesController.manifest_revision(server, region) == without_peers

      stub(Mesh, :self_hosted_peer_urls, fn _ -> ["https://kura.acme.example:7443"] end)
      refute KubernetesController.manifest_revision(server, region) == without_peers
    end

    test "is independent of the peer ordering" do
      region = eu_region(%{mesh: true})

      stub(Mesh, :self_hosted_peer_urls, fn _ -> ["https://b.example:7443", "https://a.example:7443"] end)
      sorted = KubernetesController.manifest_revision(%Server{account: %{name: "tuist"}}, region)

      stub(Mesh, :self_hosted_peer_urls, fn _ -> ["https://a.example:7443", "https://b.example:7443"] end)
      reordered = KubernetesController.manifest_revision(%Server{account: %{name: "tuist"}}, region)

      assert sorted == reordered
    end

    test "ignores peers for a region without the mesh enabled" do
      reject(&Mesh.self_hosted_peer_urls/1)

      assert KubernetesController.manifest_revision(%Server{account: %{name: "tuist"}}, eu_region()) ==
               KubernetesController.manifest_revision() <> "+backfill"
    end

    test "crosses a revision boundary on the claim so a change re-applies" do
      reject(&Mesh.self_hosted_peer_urls/1)
      account = %Account{id: 1, name: "tuist"}
      region = eu_region(%{storage_size: "50Gi", replicas: 2})

      # Without the claim in the revision, a claim that changed would alter what
      # the manifest renders while leaving the desired revision where it was, so
      # the reconciler would compare equal and never re-apply.
      legacy =
        KubernetesController.manifest_revision(
          %Server{account: account, storage_claim_size: "50Gi"},
          region
        )

      smaller =
        KubernetesController.manifest_revision(
          %Server{account: account, storage_claim_size: "24Gi"},
          region
        )

      refute legacy == smaller

      # An instance pinning nothing follows its region, so a region-level change
      # still moves it.
      assert KubernetesController.manifest_revision(%Server{account: account}, region) == legacy
    end

    test "leaves the revision alone for a region that declares no claim" do
      reject(&Mesh.self_hosted_peer_urls/1)

      # Self-hosted peers carry their own disk, so there is nothing to declare
      # and nothing to fold in.
      assert KubernetesController.manifest_revision(%Server{account: %{name: "tuist"}}, eu_region()) ==
               KubernetesController.manifest_revision() <> "+backfill"
    end

    test "crosses a revision boundary on the memory tier so an upgrade re-applies" do
      reject(&Mesh.self_hosted_peer_urls/1)
      account = %Account{id: 1, name: "tuist"}
      region = eu_region(%{memory_governed: true, memory_ceiling_bin_packed: true})
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)

      # Without the profile in the revision an account changing plan would keep
      # the memory profile its instance was created with until some unrelated
      # field happened to move.
      stub(Tuist.Billing, :effective_plan, fn _ -> :air end)
      air = KubernetesController.manifest_revision(%Server{account: account}, region)

      stub(Tuist.Billing, :effective_plan, fn _ -> :pro end)
      pro = KubernetesController.manifest_revision(%Server{account: account}, region)

      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)
      enterprise = KubernetesController.manifest_revision(%Server{account: account}, region)

      assert Enum.uniq([air, pro, enterprise]) == [air, pro, enterprise]
      assert String.contains?(air, "+mem256-768")
      assert String.contains?(pro, "+mem512-4096")
      assert String.contains?(enterprise, "+mem1024-4096")
    end

    test "crosses a revision boundary on the bin-pack flag so both flip directions re-apply" do
      reject(&Mesh.self_hosted_peer_urls/1)
      account = %Account{id: 1, name: "tuist"}
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)

      # memory_ceiling_bin_packed is region config, not a property of the
      # account, so flipping it alone leaves the profile identical. Without its
      # own marker the rendered spec would gain or lose the extended-resource
      # request under an unchanged revision and live instances would never
      # re-apply — worst of all turning it off, which is the remedy when pods go
      # Pending because a node stopped advertising the budget.
      packed =
        KubernetesController.manifest_revision(
          %Server{account: account},
          eu_region(%{memory_governed: true, memory_ceiling_bin_packed: true})
        )

      unpacked =
        KubernetesController.manifest_revision(%Server{account: account}, eu_region(%{memory_governed: true}))

      assert packed != unpacked
      assert String.contains?(packed, "+mem1024-4096")
      assert String.contains?(unpacked, "+mem1024-4096")
      assert String.ends_with?(packed, "+binpack")
      refute String.contains?(unpacked, "+binpack")
    end

    test "keeps one revision across the entitlement now that every mesh instance syncs the view" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Mesh, :self_hosted_peer_urls, fn _ -> [] end)

      region = eu_region(%{mesh: true})
      account = %Account{id: 1, name: "tuist"}

      stub(Tuist.Billing, :effective_plan, fn _ -> :air end)
      non_entitled = KubernetesController.manifest_revision(%Server{account: account}, region)

      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)
      entitled = KubernetesController.manifest_revision(%Server{account: account}, region)

      # Both render the same env, so both carry the base revision plus the
      # unconditional backfill marker: the entitled instances (already synced)
      # are not rolled, and the non-entitled ones shed their old `+nosync`
      # marker exactly once, crossing onto the view.
      assert non_entitled == entitled
      assert entitled == KubernetesController.manifest_revision() <> "+pull+backfill"

      # The rendered manifest stamps the same revision the reconciler computes,
      # so the two never disagree and loop.
      stub(Tuist.Billing, :effective_plan, fn _ -> :air end)

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          account,
          region,
          %Server{}
        )

      assert manifest["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"] == non_entitled
    end

    test "keeps the +pull revision marker on mesh regions and off the rest" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      stub(Tuist.Environment, :tuist_hosted?, fn -> false end)
      stub(Mesh, :self_hosted_peer_urls, fn _ -> [] end)

      region = eu_region(%{mesh: true})
      account = %Account{id: 1, name: "tuist"}

      outside = KubernetesController.manifest_revision(%Server{account: account}, eu_region())
      pulling = KubernetesController.manifest_revision(%Server{account: account}, region)

      refute outside == pulling
      assert outside == KubernetesController.manifest_revision() <> "+backfill"
      assert pulling == KubernetesController.manifest_revision() <> "+pull+backfill"

      manifest =
        KubernetesController.manifest(
          "kura-tuist-eu-west-1",
          "0.5.2",
          account,
          region,
          %Server{}
        )

      assert manifest["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"] == pulling
    end

    test "does not load self-hosted peers without the entitlement" do
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :air end)
      reject(&Mesh.self_hosted_peer_urls/1)

      revision =
        KubernetesController.manifest_revision(
          %Server{account: %Account{id: 1, name: "tuist"}},
          eu_region(%{mesh: true})
        )

      assert revision == KubernetesController.manifest_revision() <> "+pull+backfill"
    end
  end

  describe "rollout/2" do
    test "a paused missing instance is created only if it has never published a URL" do
      stub(Identity, :endpoint_migration_paused?, fn _account -> true end)
      stub(Client, :get_kura_instance, fn "kura", "kura-original-eu-west-1", [] -> {:error, :not_found} end)

      inputs = %{
        image_tag: "new",
        account: %{name: "latest", kura_tenant_id: "original"},
        server: %Server{url: "https://middle-eu-west-1.kura.tuist.dev"},
        region: eu_region()
      }

      stub(Client, :apply, fn _, _ -> flunk("cannot reconstruct published endpoints from a missing instance") end)
      assert {:error, :endpoint_migration_paused} = KubernetesController.rollout("kura-original-eu-west-1", inputs)

      expect(Client, :apply, fn manifest, [] ->
        assert manifest["spec"]["publicHost"] == "original-eu-west-1.kura.tuist.dev"
        refute Map.has_key?(manifest["spec"], "clientHostAliases")
        {:ok, manifest}
      end)

      assert :ok = KubernetesController.rollout("kura-original-eu-west-1", %{inputs | server: %Server{}})
    end

    test "paused migration preserves deployed public, gRPC, private hosts and aliases during image updates" do
      stub(Identity, :endpoint_migration_paused?, fn _account -> true end)

      # These may be intermediate names, not the immutable tenant or latest name.
      endpoints = %{
        "publicHost" => "middle-eu-west-1.kura.tuist.dev",
        "grpcPublicHost" => "grpc-middle.kura.tuist.dev",
        "privateHost" => "middle.kura.internal",
        "clientHostAliases" => ["original-eu-west-1.kura.tuist.dev"]
      }

      expect(Client, :get_kura_instance, fn "kura", "kura-original-eu-west-1", [] ->
        {:ok, %{"spec" => Map.put(endpoints, "image", "ghcr.io/tuist/kura:old")}}
      end)

      expect(Client, :apply, fn manifest, [] ->
        assert Map.take(manifest["spec"], Map.keys(endpoints)) == endpoints
        assert manifest["spec"]["image"] == "ghcr.io/tuist/kura:new"
        assert manifest["spec"]["tenantID"] == "original"
        {:ok, manifest}
      end)

      assert :ok =
               KubernetesController.rollout("kura-original-eu-west-1", %{
                 image_tag: "new",
                 account: %{name: "latest", kura_tenant_id: "original"},
                 server: %Server{},
                 region: eu_region()
               })
    end

    test "paused migration preserves absent endpoint fields and fails closed on observation errors" do
      stub(Identity, :endpoint_migration_paused?, fn _account -> true end)

      inputs = %{
        image_tag: "new",
        account: %{name: "latest", kura_tenant_id: "original"},
        server: %Server{},
        region: eu_region()
      }

      expect(Client, :get_kura_instance, fn "kura", "kura-original-eu-west-1", [] ->
        {:ok, %{"spec" => %{"publicHost" => "original-eu-west-1.kura.tuist.dev"}}}
      end)

      expect(Client, :apply, fn manifest, [] ->
        refute Map.has_key?(manifest["spec"], "clientHostAliases")
        refute Map.has_key?(manifest["spec"], "grpcPublicHost")
        refute Map.has_key?(manifest["spec"], "privateHost")
        {:ok, manifest}
      end)

      assert :ok = KubernetesController.rollout("kura-original-eu-west-1", inputs)

      for result <- [{:error, :timeout}, {:ok, %{}}] do
        expect(Client, :get_kura_instance, fn "kura", "kura-original-eu-west-1", [] -> result end)
        reject(&Client.apply/2)
        assert {:error, _} = KubernetesController.rollout("kura-original-eu-west-1", inputs)
      end
    end

    test "applies the KuraInstance without waiting for controller readiness" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      expect(Client, :apply, fn manifest, [] ->
        assert manifest["metadata"]["name"] == "kura-tuist-eu-west-1"
        assert manifest["spec"]["image"] == "ghcr.io/tuist/kura:0.5.2"
        {:ok, manifest}
      end)

      assert :ok =
               KubernetesController.rollout("kura-tuist-eu-west-1", %{
                 image_tag: "0.5.2",
                 account: %{name: "tuist"},
                 server: %Server{},
                 region: eu_region()
               })
    end

    test "applies managed US regions with the in-cluster Kubernetes client" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      region = us_east_region()

      expect(Client, :apply, fn manifest, [] ->
        assert manifest["metadata"]["name"] == "kura-tuist-us-east-1"
        assert manifest["spec"]["region"] == "us-east"
        assert manifest["spec"]["ingressClassName"] == "kura-us-east"
        assert manifest["spec"]["nodeSelector"] == %{"node.cluster.x-k8s.io/pool" => "kura-us-east"}
        {:ok, manifest}
      end)

      assert :ok =
               KubernetesController.rollout("kura-tuist-us-east-1", %{
                 image_tag: "0.5.2",
                 account: %{name: "tuist"},
                 server: %Server{},
                 region: region
               })
    end

    test "applies only the KuraInstance, with no dedicated gateway" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      test_process = self()

      expect(Client, :apply, fn manifest, [] ->
        send(test_process, {:applied, manifest})
        {:ok, manifest}
      end)

      assert :ok =
               KubernetesController.rollout("kura-tuist-us-east-1", %{
                 image_tag: "0.5.2",
                 account: %{name: "tuist"},
                 server: %Server{},
                 region: us_east_region(%{gateway: :host_network})
               })

      assert_receive {:applied, %{"kind" => "KuraInstance"} = instance_manifest}
      refute Map.has_key?(instance_manifest["metadata"]["annotations"], "tuist.dev/kura-gateway")
      refute_receive {:applied, %{"kind" => "KuraGateway"}}
    end
  end

  describe "destroy/2" do
    test "deletes the KuraInstance and treats already-missing resources as gone" do
      expect(Client, :delete_kura_instance, fn "kura", "kura-tuist-eu-west-1", [] ->
        {:error, :not_found}
      end)

      assert :ok = KubernetesController.destroy("kura-tuist-eu-west-1", eu_region())
    end
  end

  describe "public_url/3" do
    test "interpolates the production host template with the account handle" do
      assert KubernetesController.public_url("TUIST", eu_region(), "any-ref") ==
               "https://tuist-eu-west-1.kura.tuist.dev"
    end

    test "uses the configured public URL for local controller regions" do
      assert KubernetesController.public_url("TUIST", local_controller_region(), "any-ref") ==
               "http://localhost:4100"
    end
  end

  describe "grpc_public_url/3" do
    test "interpolates the gRPC host template with the account handle" do
      assert KubernetesController.grpc_public_url("TUIST", eu_region(), "any-ref") ==
               "grpcs://tuist-eu-west-1.kura.tuist.dev"
    end

    test "returns nil when the region has no gRPC host configured" do
      assert KubernetesController.grpc_public_url("TUIST", local_controller_region(), "any-ref") ==
               nil
    end
  end

  describe "current_image_tag/2" do
    test "passes local Kubernetes client options through" do
      expect(Client, :get_kura_instance, fn "kura", "kura-tuist-local-controller", opts ->
        assert opts == [
                 mode: :kubeconfig,
                 kubeconfig_path: Path.expand("~/.kube/config"),
                 context: "kind-kura-dev-0"
               ]

        {:ok, %{"status" => %{"observedImage" => "ghcr.io/tuist/kura:sha-abcdef123456"}}}
      end)

      assert {:ok, "sha-abcdef123456"} =
               KubernetesController.current_image_tag(
                 "kura-tuist-local-controller",
                 local_controller_region()
               )
    end
  end

  describe "rollout_health/2" do
    test "carries the controller's operator image hold with the aggregate" do
      expect(Client, :get_kura_instance, fn "kura", "kura-tuist-local-controller", _opts ->
        {:ok, %{"status" => %{"imageHold" => "ReplicaMoveHeld", "rolloutHealth" => %{"ready" => true}}}}
      end)

      assert {:ok, %{ready: true, image_hold: "ReplicaMoveHeld"}} =
               KubernetesController.rollout_health("kura-tuist-local-controller", local_controller_region())
    end

    test "reads no hold when the controller publishes none" do
      expect(Client, :get_kura_instance, fn "kura", "kura-tuist-local-controller", _opts ->
        {:ok, %{"status" => %{"imageHold" => "", "rolloutHealth" => %{"ready" => true}}}}
      end)

      assert {:ok, %{image_hold: nil}} =
               KubernetesController.rollout_health("kura-tuist-local-controller", local_controller_region())
    end
  end

  describe "image_tag_from_image/1" do
    test "extracts the tag from a normal image reference" do
      assert KubernetesController.image_tag_from_image("ghcr.io/tuist/kura:0.5.2") == "0.5.2"
    end

    test "extracts the tag from an image reference that uses a registry port" do
      assert KubernetesController.image_tag_from_image("localhost:5001/tuist/kura:0.5.2") ==
               "0.5.2"
    end

    test "returns nil when the image reference has no tag" do
      assert KubernetesController.image_tag_from_image("ghcr.io/tuist/kura") == nil
      assert KubernetesController.image_tag_from_image("ghcr.io/tuist/kura@sha256:abc123") == nil
    end

    test "extracts the tag from a reference that also has a digest" do
      assert KubernetesController.image_tag_from_image("ghcr.io/tuist/kura:sha-abcdef123456@sha256:abc123") ==
               "sha-abcdef123456"
    end
  end

  describe "resources_for/1" do
    test "does not expose per-account Kubernetes resources" do
      assert KubernetesController.resources_for(%Server{}) == %{}
    end
  end

  # The size the region's budget is derived against: the envelope override where
  # the claim is a fiction, the claim itself otherwise.
  # The staging budget the instance runs with: the variable when the derivation
  # narrows it, and Kura's own default when it does not, which is why a large
  # claim renders no variable at all.
  defp staging_bytes(env) do
    case env["KURA_TMP_DIR_MAX_BYTES"] do
      nil -> 8 * 1024 * 1024 * 1024
      value -> String.to_integer(value)
    end
  end

  # A region that declares no claim of its own sizes each instance from its
  # account's plan, and the accounts these manifests render for resolve to air.
  defp envelope_bytes(%Regions{provisioner_config: config}) do
    size =
      config[:disk_envelope_size] || config[:storage_size] ||
        Regions.storage_profile(:air).claim_size

    {quantity, "Gi"} = Integer.parse(size)
    quantity * 1024 * 1024 * 1024
  end

  defp eu_region(extra_config \\ %{}) do
    %Regions{
      id: "eu-west",
      provisioner_config:
        Map.merge(
          %{
            cluster_id: "eu-west-1",
            hetzner_location: "fsn1",
            public_host_template: "{account_handle}-{cluster_id}.kura.tuist.dev",
            grpc_public_host_template: "{account_handle}-{cluster_id}.kura.tuist.dev",
            peer_public_host_template: "peer.{account_handle}-{cluster_id}.kura.tuist.dev",
            ingress_class_name: "kura-eu-west",
            storage_class: "hcloud-volumes",
            node_selector: %{"node.cluster.x-k8s.io/pool" => "kura"}
          },
          extra_config
        )
    }
  end

  defp us_east_region(extra_config \\ %{}) do
    %Regions{
      id: "us-east",
      provisioner_config:
        Map.merge(
          %{
            cluster_id: "us-east-1",
            hetzner_location: "ash",
            public_host_template: "{account_handle}-{cluster_id}.kura.tuist.dev",
            grpc_public_host_template: "{account_handle}-{cluster_id}.kura.tuist.dev",
            ingress_class_name: "kura-us-east",
            storage_class: "hcloud-volumes",
            node_selector: %{"node.cluster.x-k8s.io/pool" => "kura-us-east"}
          },
          extra_config
        )
    }
  end

  defp local_controller_region do
    %Regions{
      id: "local-controller",
      provisioner_config: %{
        cluster_id: "local-controller",
        kubernetes_client: [
          mode: :kubeconfig,
          kubeconfig_path: Path.expand("~/.kube/config"),
          context: "kind-kura-dev-0"
        ],
        node_selector: %{"kubernetes.io/os" => "linux"},
        otlp_traces_endpoint: "http://127.0.0.1:4318/v1/traces",
        public_url: "http://localhost:4100",
        replicas: 1,
        storage_size: "10Gi"
      }
    }
  end

  describe "manifest/6 storage class" do
    setup do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      stub(Tuist.Environment, :kura_control_plane_client_id, fn -> "00000000-0000-0000-0000-000000000001" end)
      :ok
    end

    test "keeps the node-local NVMe class for accounts without encrypted volumes" do
      stub(Tuist.FeatureFlags, :kura_encrypted_volumes_enabled?, fn _account -> false end)

      assert storage_class_name(region_with_storage_class("scw-local-nvme")) == "scw-local-nvme"
    end

    test "builds node-local NVMe instances on encrypted volumes for flagged accounts" do
      stub(Tuist.FeatureFlags, :kura_encrypted_volumes_enabled?, fn %{name: "tuist"} -> true end)

      assert storage_class_name(region_with_storage_class("scw-local-nvme")) == "kura-encrypted-nvme"
      assert storage_class_name(region_with_storage_class("scw-bssd")) == "scw-bssd"
      assert storage_class_name(region_with_storage_class("hcloud-volumes")) == "hcloud-volumes"
    end

    test "re-applies a flagged account's node-local instance by moving its manifest revision" do
      region = region_with_storage_class("scw-local-nvme")
      stub(Tuist.FeatureFlags, :kura_encrypted_volumes_enabled?, fn _account -> false end)
      before = revision(region)
      stub(Tuist.FeatureFlags, :kura_encrypted_volumes_enabled?, fn _account -> true end)

      assert revision(region) == before <> "+encrypted-volumes-v1"
      refute revision(region_with_storage_class("hcloud-volumes")) =~ "+encrypted-volumes-v1"
    end

    test "gives the reconciler the revision it renders for a flagged account" do
      stub(Tuist.FeatureFlags, :kura_encrypted_volumes_enabled?, fn _account -> true end)
      region = region_with_storage_class("scw-local-nvme")

      assert KubernetesController.manifest_revision(%Server{account: %{name: "tuist"}}, region) == revision(region)
    end

    test "keeps the node-local NVMe class on regions that opt out of encrypted volumes" do
      stub(Tuist.FeatureFlags, :kura_encrypted_volumes_enabled?, fn _account -> true end)
      region = region_with_storage_class("scw-local-nvme")
      region = %{region | provisioner_config: Map.put(region.provisioner_config, :encrypted_volumes, false)}

      assert storage_class_name(region) == "scw-local-nvme"
      refute revision(region) =~ "+encrypted-volumes-v1"
    end

    test "LVM regions encrypt every account with matching revisions" do
      legacy = region_with_storage_class("scw-local-nvme")

      region = %{
        legacy
        | provisioner_config:
            Map.merge(legacy.provisioner_config, %{storage_class: "kura-lvm-nvme", disk_resource: "tuist.dev/kura-disk"})
      }

      for encrypted <- [false, true] do
        stub(Tuist.FeatureFlags, :kura_encrypted_volumes_enabled?, fn _ -> encrypted end)
        manifest = render(region)
        assert manifest["spec"]["storageClassName"] == "kura-encrypted-nvme"
        assert manifest["spec"]["diskResource"] == "tuist.dev/kura-disk"

        assert revision(region) ==
                 String.replace_suffix(revision(legacy), "+encrypted-volumes-v1", "") <>
                   "+encrypted-volumes-v1+lvm-volumes-v1"

        assert KubernetesController.manifest_revision(%Server{account: %{name: "tuist"}}, region) == revision(region)
      end
    end

    test "keeps alder unchanged until its LVM region is enrolled" do
      assert %Regions{provisioner_config: %{encrypted_volumes: false}} = Regions.get("ber1-runners")
    end

    test "enrolled alder uses encrypted LVM without the account flag" do
      stub(Tuist.Environment, :kura_lvm_region_ids, fn -> ["ber1-runners"] end)
      stub(Tuist.FeatureFlags, :kura_encrypted_volumes_enabled?, fn _ -> false end)
      region = Regions.get("ber1-runners")
      account = %Account{id: 1, name: "tuist", subscriptions: []}
      manifest = KubernetesController.manifest("kura-tuist-ber1", "0.5.2", account, region, %Server{})
      assert manifest["spec"]["storageClassName"] == "kura-encrypted-nvme"
      assert manifest["spec"]["diskResource"] == "tuist.dev/kura-disk"
      assert manifest["spec"]["replicas"] == 2

      assert KubernetesController.manifest_revision(%Server{account: account}, region) ==
               manifest["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"]
    end

    test "builds a selected account's instance in a thin region on the thin class" do
      region = thin_region(region_with_storage_class("scw-local-nvme"))
      before = revision(region)
      stub(Tuist.FeatureFlags, :kura_thin_volumes_enabled?, fn %{name: "tuist"} -> true end)

      manifest = render(region)
      assert manifest["spec"]["storageClassName"] == "kura-thin-encrypted-nvme"
      assert manifest["spec"]["diskResource"] == "tuist.dev/kura-disk"
      assert revision(region) == before <> "+thin-volumes-v1"
      assert KubernetesController.manifest_revision(%Server{account: %{name: "tuist"}}, region) == revision(region)
    end

    test "selects the thin class over encrypted and LVM storage" do
      stub(Tuist.FeatureFlags, :kura_encrypted_volumes_enabled?, fn _account -> true end)
      stub(Tuist.FeatureFlags, :kura_thin_volumes_enabled?, fn _account -> true end)
      legacy = region_with_storage_class("scw-local-nvme")

      lvm = %{
        legacy
        | provisioner_config:
            Map.merge(legacy.provisioner_config, %{storage_class: "kura-lvm-nvme", disk_resource: "tuist.dev/kura-disk"})
      }

      for region <- [thin_region(legacy), thin_region(lvm)] do
        manifest = render(region)
        assert manifest["spec"]["storageClassName"] == "kura-thin-encrypted-nvme"
        assert manifest["spec"]["diskResource"] == "tuist.dev/kura-disk"
        refute revision(region) =~ "+encrypted-volumes-v1"
        refute revision(region) =~ "+lvm-volumes-v1"
        assert String.ends_with?(revision(region), "+thin-volumes-v1")
      end
    end

    test "renders unselected accounts in a thin region byte-identically" do
      for {encrypted, storage_class} <- [{false, "scw-local-nvme"}, {true, "scw-local-nvme"}, {false, "kura-lvm-nvme"}] do
        stub(Tuist.FeatureFlags, :kura_encrypted_volumes_enabled?, fn _account -> encrypted end)
        stub(Tuist.FeatureFlags, :kura_thin_volumes_enabled?, fn _account -> false end)
        region = region_with_storage_class(storage_class)

        assert render(thin_region(region)) == render(region)

        assert KubernetesController.manifest_revision(%Server{account: %{name: "tuist"}}, thin_region(region)) ==
                 KubernetesController.manifest_revision(%Server{account: %{name: "tuist"}}, region)
      end
    end

    test "ignores the account flag in regions that are not thin-capable" do
      for storage_class <- ["scw-local-nvme", "hcloud-volumes"] do
        region = region_with_storage_class(storage_class)
        stub(Tuist.FeatureFlags, :kura_thin_volumes_enabled?, fn _account -> false end)
        unselected = render(region)
        stub(Tuist.FeatureFlags, :kura_thin_volumes_enabled?, fn _account -> true end)

        assert render(region) == unselected
      end
    end

    test "enrolls the account through the thin region list" do
      stub(Tuist.Environment, :kura_thin_region_ids, fn -> ["eu-west"] end)
      stub(Tuist.FeatureFlags, :kura_thin_volumes_enabled?, fn %Account{name: "tuist"} -> true end)
      stub(StableEndpoint, :intent, fn server, region -> StableEndpoint.intent(server, region, []) end)
      account = %Account{id: 1, name: "tuist", subscriptions: []}

      manifest = KubernetesController.manifest("kura-tuist-eu-west", "0.5.2", account, Regions.get("eu-west"), %Server{})
      assert manifest["spec"]["storageClassName"] == "kura-thin-encrypted-nvme"

      other = KubernetesController.manifest("kura-tuist-us-east", "0.5.2", account, Regions.get("us-east"), %Server{})
      assert other["spec"]["storageClassName"] == "scw-local-nvme"
    end

    defp thin_region(region) do
      %{region | provisioner_config: Map.put(region.provisioner_config, :thin_volumes, true)}
    end

    defp region_with_storage_class(storage_class) do
      region = scaleway_region()
      %{region | provisioner_config: Map.put(region.provisioner_config, :storage_class, storage_class)}
    end

    defp storage_class_name(region) do
      render(region)["spec"]["storageClassName"]
    end

    defp revision(region) do
      render(region)["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"]
    end

    defp render(region) do
      KubernetesController.manifest("kura-tuist-scw-fr-par", "0.5.2", %{name: "tuist"}, region, %Server{})
    end
  end

  describe "manifest/6 for a private runner-cache region" do
    test "marks the instance private and omits public/ingress fields" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      spec =
        KubernetesController.manifest(
          "kura-tuist-scw-fr-par",
          "0.5.2",
          %{name: "tuist"},
          scaleway_region(),
          %Server{}
        )["spec"]

      assert spec["private"] == true
      assert spec["storageClassName"] == "scw-bssd"
      assert spec["replicas"] == 1
      assert spec["nodeSelector"] == %{"node.cluster.x-k8s.io/pool" => "kura-scw-fr-par"}
      # No public endpoint, no ingress, no cert — runners reach the
      # pod by Kubernetes Service DNS over the cluster's internal net.
      refute Map.has_key?(spec, "publicHost")
      refute Map.has_key?(spec, "grpcPublicHost")
      refute Map.has_key?(spec, "ingressClassName")

      # Node-port data plane: the controller publishes http/grpc at the
      # node boundary, admits the PN client subnet through the instance
      # NetworkPolicy, and caps per-account egress on the shared NIC.
      assert spec["exposeNodePort"] == true
      assert spec["clientCIDRs"] == ["172.16.0.0/22"]
      assert spec["podAnnotations"] == %{"kubernetes.io/egress-bandwidth" => "750M"}
    end

    test "omits node-port fields for cluster-DNS private regions" do
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

      stub(Tuist.Environment, :kura_control_plane_client_id, fn ->
        "00000000-0000-0000-0000-000000000001"
      end)

      # Synthetic: no catalog region is cluster-DNS private today (the one that
      # was went with its node pool), but a private region that omits
      # `data_plane` still falls back to it, so the manifest builder has to keep
      # handling it.
      region = %Regions{
        id: "cluster-dns-runners",
        provisioner_config: %{
          cluster_id: "cluster-dns",
          private: true,
          private_url_template: "http://{instance}.kura.svc.cluster.local:4000",
          data_plane: :cluster_dns,
          client_cidrs: [],
          pod_annotations: %{},
          node_selector: %{"node.cluster.x-k8s.io/pool" => "kura-cluster-dns"},
          storage_class: "scw-local-nvme",
          replicas: 1
        }
      }

      spec =
        KubernetesController.manifest(
          "kura-tuist-cluster-dns",
          "0.5.2",
          %{name: "tuist"},
          region,
          %Server{}
        )["spec"]

      refute Map.has_key?(spec, "exposeNodePort")
      refute Map.has_key?(spec, "clientCIDRs")
      refute Map.has_key?(spec, "podAnnotations")
    end
  end

  describe "private gateway" do
    test "renders the catalog's two replicas on the shared ingress with legacy NodePort compatibility" do
      stub(Tuist.Environment, :env, fn -> :prod end)
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      region = Regions.get("scw-fr-par-runners")
      account = %Account{id: 1, name: "tuist", subscriptions: []}
      manifest = KubernetesController.manifest("kura-tuist-scw-fr-par", "0.5.2", account, region, %Server{})
      spec = manifest["spec"]
      assert spec["replicas"] == 2
      assert spec["private"]
      assert spec["privateHost"] == "tuist-scw-fr-par-runners.kura.tuist.dev"
      assert spec["ingressClassName"] == "kura-runners"
      assert spec["publicHostNetwork"]
      assert spec["exposeNodePort"]
      assert spec["clientCIDRs"] == ["172.16.0.0/22"]
      refute Map.has_key?(spec, "publicHost")
      refute Map.has_key?(spec, "rolloutPolicy")
      assert manifest["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"] =~ "+replicas2+endpoint"
      refute KubernetesController.public_url("tuist", region, "ignored") == "https://#{spec["privateHost"]}"
      assert KubernetesController.grpc_public_url("tuist", region, "ignored") == nil

      assert KubernetesController.internal_url("tuist", region, "actual-ref") ==
               "http://actual-ref.kura.svc.cluster.local:4000"
    end

    test "places the rack sites' cache on both storage nodes, one replica each, in the mesh on the cluster network" do
      stub(Tuist.Environment, :env, fn -> :stag end)
      stub(Tuist.Environment, :kura_tuist_base_url, fn -> "http://tuist.tuist.svc.cluster.local" end)
      region = Regions.get("ber1-runners")
      account = %Account{id: 1, name: "tuist", subscriptions: []}
      manifest = KubernetesController.manifest("kura-tuist-ber1", "0.5.2", account, region, %Server{})
      spec = manifest["spec"]

      assert spec["replicas"] == 2
      assert spec["replicaSpreadTopologyKey"] == "tuist.dev/rack-storage"
      assert spec["mesh"]
      # The instance keeps its name and its private host, so running jobs keep
      # their URL and the existing volume becomes ordinal 0's.
      assert spec["privateHost"] == "tuist-ber1-runners-staging.kura.tuist.dev"
      assert spec["ingressClassName"] == "kura-ber1-runners"
      assert spec["clientCIDRs"] == ["10.10.0.0/24"]
      assert spec["nodeSelector"] == %{"tuist.dev/kura-runner-region" => "ber1-runners"}

      # larch's Macs reach whichever site the primary is at through their own
      # gateway, at the site's full rate.
      assert spec["gatewayEntrances"] == [
               %{
                 "site" => "larch",
                 "host" => "tuist-ber1-runners-via-larch-staging.kura.tuist.dev",
                 "ingressClassName" => "kura-larch-runners",
                 "clientCIDRs" => ["10.20.0.0/24"],
                 "nodeSelector" => %{"node.cluster.x-k8s.io/pool" => "rack-storage-larch"}
               }
             ]

      revision = manifest["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"]
      assert revision =~ "+replicas2+endpoint"
      assert revision =~ "+spread"
      assert revision =~ "+entrances"

      assert spec["tolerations"] == [
               %{"key" => "tuist.dev/rack-storage", "operator" => "Exists", "effect" => "NoSchedule"}
             ]

      # The storage node runs Cilium, so the pod resolves and calls through
      # the cluster like every other region's.
      refute Map.has_key?(spec, "nodeLocalNetwork")
      env = Map.new(spec["extraEnv"], &{&1["name"], &1["value"]})
      assert env["KURA_CONTROL_PLANE_URL"] == "http://tuist.tuist.svc.cluster.local"
      assert env["KURA_MESH_PEERS_SYNC"] == "true"
      refute Map.has_key?(env, "KURA_ANALYTICS_SERVER_URL")
      refute Map.has_key?(env, "KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT")
    end

    test "publishes a rack site's node on every other available site's gateway" do
      stub(Tuist.Environment, :env, fn -> :prod end)
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)
      stub(Tuist.Environment, :kura_tuist_base_url, fn -> "http://tuist.tuist.svc.cluster.local" end)
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["eu-west", "ber1-runners", "larch-runners"] end)
      region = Regions.get("larch-runners")
      account = %Account{id: 1, name: "Tuist", subscriptions: []}
      manifest = KubernetesController.manifest("kura-tuist-larch", "0.5.2", account, region, %Server{})

      # The entrance is served by alder's gateway and admits alder's runners,
      # while its host and limits describe larch's node.
      assert manifest["spec"]["gatewayEntrances"] == [
               %{
                 "site" => "ber1",
                 "host" => "tuist-larch-runners-via-ber1.kura.tuist.dev",
                 "ingressClassName" => "kura-ber1-runners",
                 "clientCIDRs" => ["10.10.0.0/24"],
                 "nodeSelector" => %{"node.cluster.x-k8s.io/pool" => "rack-storage-ber1"},
                 "rateLimitKBps" => 6400
               }
             ]

      assert manifest["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"] =~ "+entrances"

      # With no other site available there is nothing to publish, and the
      # revision is the one instances already carry, so nothing re-applies.
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["eu-west", "larch-runners"] end)
      alone = KubernetesController.manifest("kura-tuist-larch", "0.5.2", account, region, %Server{})
      refute Map.has_key?(alone["spec"], "gatewayEntrances")
      refute alone["metadata"]["annotations"]["tuist.dev/kura-manifest-revision"] =~ "+entrances"
    end

    test "keeps cluster-routed private regions on the cluster network" do
      stub(Tuist.Environment, :env, fn -> :prod end)
      stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)
      region = Regions.get("scw-fr-par-runners")
      account = %Account{id: 1, name: "tuist", subscriptions: []}
      spec = KubernetesController.manifest("kura-tuist-scw-fr-par", "0.5.2", account, region, %Server{})["spec"]

      refute Map.has_key?(spec, "nodeLocalNetwork")
      assert spec["mesh"]
      names = Enum.map(spec["extraEnv"], & &1["name"])
      refute "KURA_ANALYTICS_SERVER_URL" in names
      refute "KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT" in names
    end

    test "reapplies existing private instances when their replica count or entrance changes" do
      stub(Mesh, :self_hosted_peer_urls, fn _ -> [] end)
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)
      region = Regions.get("scw-fr-par-runners")
      server = %Server{account: %Account{id: 1, name: "tuist"}}
      revision = KubernetesController.manifest_revision(server, region)

      for change <- [
            %{replicas: 1},
            %{private_host_template: "{account_handle}.replacement.kura.tuist.dev"},
            %{ingress_class_name: "replacement"},
            %{client_cidrs: ["172.16.4.0/22"]},
            %{expose_node_port: false}
          ] do
        changed = %{region | provisioner_config: Map.merge(region.provisioner_config, change)}
        refute KubernetesController.manifest_revision(server, changed) == revision
      end
    end

    test "canonical endpoint revision ignores CIDR ordering" do
      stub(Mesh, :self_hosted_peer_urls, fn _ -> [] end)
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Billing, :effective_plan, fn _ -> :enterprise end)
      region = Regions.get("scw-fr-par-runners")
      config = Map.put(region.provisioner_config, :client_cidrs, ["172.16.0.0/22", "172.16.4.0/22"])
      ordered = %{region | provisioner_config: config}
      reversed = %{region | provisioner_config: %{config | client_cidrs: Enum.reverse(config.client_cidrs)}}
      server = %Server{account: %Account{id: 1, name: "tuist"}}

      assert KubernetesController.manifest_revision(server, ordered) ==
               KubernetesController.manifest_revision(server, reversed)
    end

    test "publishes only the current, fresh, observed gateway URL" do
      region = Regions.get("scw-fr-par-runners")
      url = "https://tuist-scw-fr-par-runners.kura.tuist.dev"

      instance = %{
        "metadata" => %{"generation" => 2},
        "spec" => %{"privateHost" => "tuist-scw-fr-par-runners.kura.tuist.dev"},
        "status" => %{
          "privateURL" => url,
          "endpointObservedGeneration" => 2,
          "endpointLastCheckedAt" => DateTime.to_iso8601(DateTime.truncate(DateTime.utc_now(), :second)),
          "nodeAddress" => "172.16.0.2",
          "nodePortCache" => 30_080
        }
      }

      stub(Client, :get_kura_instance, fn "kura", "instance", [] -> {:ok, instance} end)
      assert {:ok, %{url: ^url, observed_at: observed_at}} = KubernetesController.external_endpoint("instance", region)
      assert DateTime.to_iso8601(observed_at) == instance["status"]["endpointLastCheckedAt"]

      # Storage maintenance can keep the generic workload timestamp old.
      maintenance = put_in(instance, ["status", "lastReconciledAt"], "2020-01-01T00:00:00Z")
      stub(Client, :get_kura_instance, fn "kura", "instance", [] -> {:ok, maintenance} end)
      assert {:ok, %{url: ^url, observed_at: ^observed_at}} = KubernetesController.external_endpoint("instance", region)

      for stale <- [
            put_in(instance, ["status", "privateURL"], ""),
            put_in(instance, ["status", "privateURL"], "https://wrong.example.com"),
            put_in(instance, ["metadata", "generation"], 3),
            put_in(
              instance,
              ["status", "endpointLastCheckedAt"],
              DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), -121))
            ),
            %{"status" => %{"nodeAddress" => "172.16.0.2", "nodePortCache" => 30_080}}
          ] do
        stub(Client, :get_kura_instance, fn "kura", "instance", [] -> {:ok, stale} end)
        assert KubernetesController.external_endpoint("instance", region) == {:error, :private_endpoint_not_ready}
      end
    end
  end

  describe "external_endpoint/2" do
    test "does not query cluster-DNS regions for an off-cluster endpoint" do
      reject(&Client.get_kura_instance/3)

      assert KubernetesController.external_endpoint("instance", scaleway_region()) ==
               {:error, :private_endpoint_not_ready}
    end

    test "propagates gateway client errors" do
      expect(Client, :get_kura_instance, fn "kura", "instance", [] -> {:error, :timeout} end)
      assert KubernetesController.external_endpoint("instance", Regions.get("scw-fr-par-runners")) == {:error, :timeout}
    end
  end

  describe "peer_roles/2" do
    test "reads the controller-published roles off the instance status" do
      expect(Client, :get_kura_instance, fn "kura", "kura-tuist-scw-fr-par", opts ->
        assert opts[:timeout] == 3_000

        {:ok,
         %{
           "status" => %{
             "peerRoles" => [
               %{
                 "nodeURL" => "https://kura-tuist-scw-fr-par-0.kura-tuist-scw-fr-par-peer.kura.svc.cluster.local:7443",
                 "gateway" => true,
                 "primary" => true
               },
               %{
                 "nodeURL" => "https://kura-tuist-scw-fr-par-1.kura-tuist-scw-fr-par-peer.kura.svc.cluster.local:7443",
                 "gateway" => false,
                 "primary" => false
               }
             ]
           }
         }}
      end)

      assert KubernetesController.peer_roles("kura-tuist-scw-fr-par", scaleway_region()) ==
               {:ok,
                [
                  %{
                    url: "https://kura-tuist-scw-fr-par-0.kura-tuist-scw-fr-par-peer.kura.svc.cluster.local:7443",
                    gateway: true,
                    primary: true
                  },
                  %{
                    url: "https://kura-tuist-scw-fr-par-1.kura-tuist-scw-fr-par-peer.kura.svc.cluster.local:7443",
                    gateway: false,
                    primary: false
                  }
                ]}
    end

    test "drops an entry without a node URL and reads a missing flag as false" do
      expect(Client, :get_kura_instance, fn "kura", "kura-tuist-scw-fr-par", opts ->
        assert opts[:timeout] == 3_000

        {:ok, %{"status" => %{"peerRoles" => [%{"gateway" => true}, %{"nodeURL" => "https://kura-0.peer:7443"}]}}}
      end)

      assert KubernetesController.peer_roles("kura-tuist-scw-fr-par", scaleway_region()) ==
               {:ok, [%{url: "https://kura-0.peer:7443", gateway: false, primary: false}]}
    end

    test "is empty until the controller has published roles" do
      expect(Client, :get_kura_instance, fn "kura", "kura-tuist-scw-fr-par", opts ->
        assert opts[:timeout] == 3_000

        {:ok, %{"status" => %{"phase" => "Ready"}}}
      end)

      assert KubernetesController.peer_roles("kura-tuist-scw-fr-par", scaleway_region()) == {:ok, []}
    end

    test "bounds the read so one unreachable regional apiserver cannot hold the reconciler tick" do
      expect(Client, :get_kura_instance, fn "kura", "kura-tuist-scw-fr-par", opts ->
        assert Keyword.fetch!(opts, :timeout) == 3_000
        {:ok, %{"status" => %{"peerRoles" => []}}}
      end)

      assert KubernetesController.peer_roles("kura-tuist-scw-fr-par", scaleway_region()) == {:ok, []}
    end

    test "propagates client errors" do
      expect(Client, :get_kura_instance, fn "kura", "kura-tuist-scw-fr-par", opts ->
        assert opts[:timeout] == 3_000

        {:error, :timeout}
      end)

      assert KubernetesController.peer_roles("kura-tuist-scw-fr-par", scaleway_region()) == {:error, :timeout}
    end
  end

  describe "public_url/3 for a private region" do
    test "returns the in-cluster Service DNS URL built from private_url_template" do
      assert KubernetesController.public_url("TUIST", scaleway_region(), "any-ref") ==
               "http://kura-tuist-scw-fr-par.kura.svc.cluster.local:4000"
    end
  end

  describe "internal_url/3" do
    test "renders the ref as the in-cluster Service name" do
      assert KubernetesController.internal_url("TUIST", scaleway_region(), "kura-tuist-scw-fr-par") ==
               "http://kura-tuist-scw-fr-par.kura.svc.cluster.local:4000"
    end

    test "keeps a moved server's -m ref — the Service is named after the ref, not the handle" do
      assert KubernetesController.internal_url("tuist", Regions.get("eu-west"), "kura-tuist-eu-west-1-m") ==
               "http://kura-tuist-eu-west-1-m.kura.svc.cluster.local:4000"
    end

    test "is nil for regions without an in-cluster template" do
      region = %Regions{id: "local-controller", provisioner_config: %{cluster_id: "local-controller"}}

      assert KubernetesController.internal_url("tuist", region, "kura-tuist-local") == nil
    end
  end

  defp scaleway_region do
    %Regions{
      id: "scw-fr-par-runners",
      provisioner_config: %{
        cluster_id: "scw-fr-par",
        private: true,
        private_url_template: "http://{instance}.kura.svc.cluster.local:4000",
        data_plane: :cluster_dns,
        expose_node_port: true,
        client_cidrs: ["172.16.0.0/22"],
        pod_annotations: %{"kubernetes.io/egress-bandwidth" => "750M"},
        node_selector: %{"node.cluster.x-k8s.io/pool" => "kura-scw-fr-par"},
        storage_class: "scw-bssd",
        replicas: 1
      }
    }
  end
end
