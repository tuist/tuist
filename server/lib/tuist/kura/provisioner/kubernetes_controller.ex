defmodule Tuist.Kura.Provisioner.KubernetesController do
  @moduledoc """
  Submits desired Kura endpoint state as `KuraInstance` custom resources.

  The Go controller in `infra/kura-controller` owns the actual StatefulSet,
  Kura ingress, and internal peer Service reconciliation; the customer plane is
  fronted by a shared regional ingress (host-network on bare metal, LB-fronted on
  cloud), not a per-account gateway. This provisioner is only the bridge from
  Tuist's account model to the CRDs.
  """

  @behaviour Tuist.Kura.Provisioner

  alias Tuist.Billing.Entitlements
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Kubernetes.Client
  alias Tuist.Kura.AccountPolicies
  alias Tuist.Kura.EgressLimits
  alias Tuist.Kura.Identity
  alias Tuist.Kura.Mesh
  alias Tuist.Kura.Regions
  alias Tuist.Kura.Server
  alias Tuist.Kura.StableEndpoint

  @namespace "kura"
  # Ceiling on the peer-roles read, retries included. See `peer_roles/2`.
  @peer_roles_timeout_ms 3_000
  @egress_bandwidth_annotation "kubernetes.io/egress-bandwidth"
  @node_local_nvme_storage_class "scw-local-nvme"
  @encrypted_nvme_storage_class "kura-encrypted-nvme"
  @thin_encrypted_nvme_storage_class "kura-thin-encrypted-nvme"
  @kura_disk_resource "tuist.dev/kura-disk"
  # The public host, ingress class and region label are not in the suffixes
  # below, so a change to any of them moves the base.
  @manifest_revision "2026-09-09-eu-west-region-rename-v1"
  @manifest_revision_annotation "tuist.dev/kura-manifest-revision"
  @client_endpoint_fields ~w(publicHost privateHost grpcPublicHost clientHostAliases)
  @warm_handoffs_enabled Application.compile_env(:tuist, :kura_warm_handoffs_enabled, false)
  # Kura's DEFAULT_TMP_DIR_MAX_BYTES (kura/crates/kura-core/src/constants.rs): 4 x
  # MAX_REPLICATION_BODY_BYTES, itself 4 x MAX_SEGMENT_BYTES. The ceiling upload
  # staging reaches inside the data volume when nothing narrows it. Keep in sync
  # if either constant moves.
  @kura_default_tmp_dir_max_bytes 8 * 1024 * 1024 * 1024
  # Kura's MAX_MODULE_TOTAL_BYTES: the largest single thing that stages here. A
  # multipart module upload reserves its whole assembled size in one call, and
  # `TmpBudget::try_reserve` rejects outright when one request exceeds the whole
  # budget, so a staging budget under this cannot stage a max-size module upload
  # at all — not slower, impossible. Peer catch-up is not in this number: it
  # charges a separate `peer_staging_budget`, sized from memory, so the two
  # cannot starve each other.
  @kura_max_staged_request_bytes 2 * 1024 * 1024 * 1024
  # Kura's MAX_SEGMENT_BYTES: the one extra segment a ring rotation appends
  # before evicting the oldest one.
  @kura_max_segment_bytes 512 * 1024 * 1024
  # Kura's SegmentRingLimits::legacy_floor (DESIRED_OLD + DESIRED_CURRENT +
  # DESIRED_NEW = 1 + 2 + 2 segments), which resolve_segment_ring_limits clamps
  # the ring count up to. A budget below this is not honoured, so it is the
  # smallest ring Kura will run and the floor any derived budget has to clear.
  @kura_segment_ring_floor_segments 5
  @kura_segment_ring_floor_bytes @kura_segment_ring_floor_segments * @kura_max_segment_bytes
  @impl true
  def provision(account, %Regions{} = region, %Server{}) do
    {:ok, instance_name(Identity.tenant_id(account), region)}
  end

  @impl true
  def rollout(name, %{server: %Server{} = server} = inputs) do
    if @warm_handoffs_enabled or server.move_phase == :none do
      do_rollout(name, inputs)
    else
      {:error, :stable_endpoint_binding_required}
    end
  end

  defp do_rollout(name, %{image_tag: image_tag, account: account, server: %Server{} = server, region: %Regions{} = region}) do
    entitlements = manifest_entitlements(account, region)
    external_peers = self_hosted_peers(account, region, entitlements)

    manifest = render_manifest(name, image_tag, account, region, server, external_peers, entitlements)

    with {:ok, manifest} <- preserve_paused_endpoints(manifest, account, server, region) do
      apply_manifests([manifest], region)
    end
  end

  # An image/resource update must not migrate hosts as a side effect. Preserve
  # the actual CR, including intermediate names and aliases from an earlier
  # opt-in, instead of guessing its endpoints from the immutable tenant.
  defp preserve_paused_endpoints(manifest, account, server, region) do
    if Identity.endpoint_migration_paused?(account) and owns_public_endpoints?(server) do
      case client_get_kura_instance(@namespace, manifest["metadata"]["name"], region) do
        {:ok, %{"spec" => spec}} when is_map(spec) ->
          endpoints = Map.take(spec, @client_endpoint_fields)
          {:ok, update_in(manifest["spec"], &Map.merge(Map.drop(&1, @client_endpoint_fields), endpoints))}

        {:error, :not_found} when is_nil(server.url) ->
          {:ok, manifest}

        {:error, :not_found} ->
          {:error, :endpoint_migration_paused}

        {:error, reason} ->
          {:error, reason}

        {:ok, _} ->
          {:error, :missing_instance_spec}
      end
    else
      {:ok, manifest}
    end
  end

  @impl true
  def destroy(name, %Regions{} = region) do
    case client_delete_kura_instance(@namespace, name, region) do
      :ok -> :ok
      {:error, :not_found} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Lists every KuraInstance in the cluster that serves `region`, whichever region it belongs to."
  def list_instances(%Regions{} = region) do
    Client.list_kura_instances(@namespace, Keyword.put(kubernetes_client_opts(region), :timeout, 5_000))
  end

  @doc "Synchronize only stable DNS intent, independently of image rollouts and archival."
  def sync_stable_endpoint(%Server{} = server, region, claimed \\ nil) do
    name = server.provisioner_node_ref

    with {:ok, instance} <- client_get_kura_instance(@namespace, name, region, timeout: 3_000) do
      StableEndpoint.observe(region.id, name, instance)
      desired = StableEndpoint.intent(server, region, claimed)

      changes =
        Enum.reject(desired, fn {key, value} ->
          current = get_in(instance, ["spec", key])
          current == value or (is_nil(current) and value in ["", false])
        end)

      if changes == [] do
        :ok
      else
        operations =
          [%{"op" => "test", "path" => "/metadata/resourceVersion", "value" => instance["metadata"]["resourceVersion"]}] ++
            Enum.map(changes, fn {key, value} -> %{"op" => "add", "path" => "/spec/#{key}", "value" => value} end)

        Client.patch(
          "/apis/kura.tuist.dev/v1alpha1/namespaces/#{@namespace}/kurainstances/#{name}",
          operations,
          Keyword.put(kubernetes_client_opts(region), :timeout, 3_000)
        )
      end
    end
  end

  @impl true
  def public_url(handle, %Regions{provisioner_config: config} = region, _ref) do
    cond do
      template = config[:public_host_template] ->
        "https://" <> interpolate_host(template, dns_handle(handle), config)

      url = config[:public_url] ->
        url

      template = config[:private_url_template] ->
        # Private region: build the in-cluster Service DNS URL. The
        # KuraInstance's primary Service is named after instance_name(),
        # which `{instance}` interpolates to.
        interpolate_private_url(template, handle, region)

      true ->
        raise ArgumentError,
              "region #{inspect(config[:cluster_id])} has neither :public_host_template, :public_url, nor :private_url_template"
    end
  end

  defp interpolate_private_url(template, handle, %Regions{provisioner_config: config} = region) do
    template
    |> String.replace("{instance}", instance_name(handle, region))
    |> String.replace("{account_handle}", dns_handle(handle))
    |> String.replace("{cluster_id}", config[:cluster_id] || "")
  end

  @impl true
  def grpc_public_url(handle, %Regions{provisioner_config: config}, _ref) do
    cond do
      template = config[:grpc_public_host_template] ->
        "grpcs://" <> interpolate_host(template, dns_handle(handle), config)

      url = config[:grpc_public_url] ->
        url

      true ->
        nil
    end
  end

  @impl true
  # The instance's Service is named after `provisioner_node_ref`
  # (`rollout/2` sets `metadata.name = ref`), which diverges from
  # `instance_name/2` after a warm-handoff move (`-m` suffix) — so the
  # ref, not the handle, is the source of truth for the in-cluster name.
  def internal_url(_handle, %Regions{provisioner_config: config}, ref) when is_binary(ref) do
    case config[:private_url_template] do
      template when is_binary(template) -> String.replace(template, "{instance}", ref)
      _ -> nil
    end
  end

  @impl true
  def current_image_tag(name, %Regions{} = region) do
    case client_get_kura_instance(@namespace, name, region) do
      {:ok, %{"status" => %{"observedImage" => image}}} -> {:ok, image_tag_from_image(image)}
      {:ok, _} -> {:ok, nil}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  The observed endpoint for a runner outside the pod network. Private gateways
  return HTTPS only after the controller observes DNS, TLS, gateway and primary
  readiness for the current spec. The observation timestamp is preserved so
  dispatch uses the same freshness clock rather than starting a second window.
  """
  @impl true
  def external_endpoint(name, %Regions{provisioner_config: %{data_plane: :private_gateway}} = region) do
    with {:ok, instance} <- client_get_kura_instance(@namespace, name, region) do
      status = instance["status"] || %{}
      generation = get_in(instance, ["metadata", "generation"])
      host = get_in(instance, ["spec", "privateHost"])

      with true <- is_binary(host) and host != "",
           true <- is_integer(generation) and status["endpointObservedGeneration"] == generation,
           true <- status["privateURL"] == "https://#{host}",
           timestamp when is_binary(timestamp) <- status["endpointLastCheckedAt"],
           {:ok, observed_at, _} <- DateTime.from_iso8601(timestamp),
           age = DateTime.diff(DateTime.utc_now(), observed_at),
           true <- age >= 0 and age < Regions.private_endpoint_staleness_seconds() do
        {:ok,
         %{
           url: status["privateURL"],
           observed_at: DateTime.truncate(observed_at, :second),
           entrances: entrance_observations(instance)
         }}
      else
        _ -> {:error, :private_endpoint_not_ready}
      end
    end
  end

  def external_endpoint(_name, %Regions{}), do: {:error, :private_endpoint_not_ready}

  # The entrances the controller observed ready for the current spec, by site,
  # each with its own observation time. Freshness is judged at dispatch.
  defp entrance_observations(instance) do
    generation = get_in(instance, ["metadata", "generation"])
    hosts = Map.new(get_in(instance, ["spec", "gatewayEntrances"]) || [], &{&1["site"], &1["host"]})

    for %{"site" => site, "url" => url, "lastCheckedAt" => checked_at} = status <-
          get_in(instance, ["status", "gatewayEntrances"]) || [],
        is_binary(url) and is_binary(hosts[site]) and url == "https://#{hosts[site]}",
        status["observedGeneration"] == generation,
        {:ok, observed_at, _} <- [DateTime.from_iso8601(checked_at)],
        into: %{} do
      {site, %{"url" => url, "observed_at" => observed_at |> DateTime.truncate(:second) |> DateTime.to_iso8601()}}
    end
  end

  @impl true
  def caught_up?(name, %Regions{} = region) do
    case client_get_kura_instance(@namespace, name, region) do
      {:ok, %{"status" => %{"phase" => "Ready"}}} -> {:ok, true}
      {:ok, _} -> {:ok, false}
      {:error, reason} -> {:error, reason}
    end
  end

  @impl true
  def rollout_health(name, %Regions{} = region) do
    case client_get_kura_instance(@namespace, name, region) do
      {:ok, %{"status" => %{"rolloutHealth" => health} = status}} when is_map(health) ->
        {:ok, health |> parse_rollout_health() |> Map.put(:image_hold, image_hold(status))}

      {:ok, _} ->
        {:ok, nil}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # The controller publishes the aggregate with explicit per-field
  # semantics (conjunctions, sums with reset clamping, max pressure,
  # oldest sample); this only normalizes the wire shape. Missing numeric
  # fields default to 0 and missing booleans to false so an old
  # controller that publishes a partial aggregate reads as unhealthy
  # rather than crashing the gate.
  defp parse_rollout_health(health) when is_map(health) do
    %{
      ready: health["ready"] == true,
      serving: health["serving"] == true,
      ring_consistent: health["ringConsistent"] == true,
      backfilling_peers: integer_field(health, "backfillingPeers"),
      backfill_degraded: health["backfillDegraded"] == true,
      backfill_budget_exhausted_peers: integer_field(health, "backfillBudgetExhaustedPeers"),
      fd_timeout_count: counter_field(health, "fdTimeoutCount"),
      peer_connection_failures: counter_field(health, "peerConnectionFailures"),
      memory_pressure_state: integer_field(health, "memoryPressureState"),
      sampled_pods: integer_field(health, "sampledPods"),
      expected_pods: integer_field(health, "expectedPods"),
      sampled_at: datetime_field(health, "sampledAt")
    }
  end

  # `status.imageHold` names the operator procedure the requested image waits
  # on (a fenced instance's runtime pin or manual replacement, a replica
  # recovery's hold). Absent or empty, the controller converges it alone.
  defp image_hold(%{"imageHold" => hold}) when is_binary(hold) and hold != "", do: hold
  defp image_hold(_status), do: nil

  # The cumulative failure counters are read as `nil` when the aggregate does
  # not carry them, not as 0. They are the two fields the gate compares a
  # server against its own pre-upgrade baseline, and a runtime too old to
  # emit one reports the same absence as a runtime reporting none — recording
  # that as a baseline of 0 would make the first error after the upgrade read
  # as a regression from a baseline that was never measured. A `nil` baseline
  # simply skips the comparison until there is one to make.
  defp counter_field(health, key) do
    case Map.get(health, key) do
      value when is_integer(value) -> value
      _ -> nil
    end
  end

  defp integer_field(health, key) do
    case Map.get(health, key) do
      value when is_integer(value) -> value
      _ -> 0
    end
  end

  defp datetime_field(health, key) do
    with value when is_binary(value) <- Map.get(health, key),
         {:ok, datetime, _offset} <- DateTime.from_iso8601(value) do
      datetime
    else
      _ -> nil
    end
  end

  @doc """
  The replication roles the kura-controller publishes for the instance's
  pods (`status.peerRoles`): `[%{url, gateway, primary}]`, `url` being the
  pod's internal peer URL exactly as the controller renders its
  `KURA_NODE_URL`. `{:ok, []}` until the controller has published any (an
  older controller, or no pod placed yet).

  Bounded explicitly: this is a cross-cluster read the reconciler makes for
  every mesh server in a tick, and Req's defaults (15 s receive timeout plus
  transient-GET retries) would let one unreachable regional apiserver hold
  the whole batch. Roles that arrive a tick late cost nothing — the nodes
  fall back to their local rule — so failing fast and retrying next tick is
  strictly better than waiting.
  """
  @impl true
  def peer_roles(name, %Regions{} = region) do
    case client_get_kura_instance(@namespace, name, region, timeout: @peer_roles_timeout_ms) do
      {:ok, %{"status" => %{"peerRoles" => roles}}} when is_list(roles) ->
        {:ok, Enum.flat_map(roles, &parse_peer_role/1)}

      {:ok, _} ->
        {:ok, []}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # An entry without a URL names nothing a node could match a role to, so it
  # is dropped rather than published as a role for an empty address.
  defp parse_peer_role(%{"nodeURL" => url} = role) when is_binary(url) and url != "" do
    [%{url: url, gateway: role["gateway"] == true, primary: role["primary"] == true}]
  end

  defp parse_peer_role(_role), do: []

  @impl true
  def current_manifest_revision(name, %Regions{} = region) do
    case client_get_kura_instance(@namespace, name, region) do
      {:ok, %{"metadata" => %{"annotations" => %{@manifest_revision_annotation => revision}}}} -> {:ok, revision}
      {:ok, _} -> {:ok, nil}
      {:error, reason} -> {:error, reason}
    end
  end

  @impl true
  def manifest_revision(%Server{account: account} = server, %Regions{} = region) do
    entitlements = manifest_entitlements(account, region)

    manifest_revision_string(
      region,
      storage_claim(account, region, server),
      self_hosted_peers(account, region, entitlements),
      entitlements,
      effective_egress(account, region, entitlements)
    ) <>
      endpoint_identity_revision(account) <>
      storage_revision(region, account) <> host_spread_revision(region, account)
  end

  @doc "The base manifest revision, independent of dynamic per-account inputs."
  def manifest_revision, do: @manifest_revision

  @impl true
  def resources_for(%Server{}), do: %{}

  def instance_name(handle, %Regions{provisioner_config: %{cluster_id: cluster_id}}) do
    "kura-#{dns_handle(handle)}-#{cluster_id}"
  end

  @doc false
  def image_tag_from_image(image) when is_binary(image) do
    image
    |> String.trim()
    |> String.split("/", trim: true)
    |> List.last()
    |> image_tag_from_last_path_segment()
  end

  defp image_tag_from_last_path_segment(nil), do: nil

  defp image_tag_from_last_path_segment(segment) do
    segment
    |> String.split("@", parts: 2)
    |> List.first()
    |> String.split(":", parts: 2)
    |> case do
      [_image, tag] when tag != "" -> tag
      _ -> nil
    end
  end

  @doc false
  def manifest(name, image_tag, account, %Regions{} = region, %Server{} = server, external_peers \\ []) do
    entitlements = manifest_entitlements(account, region)
    render_manifest(name, image_tag, account, region, server, external_peers, entitlements)
  end

  defp render_manifest(name, image_tag, account, region, server, external_peers, entitlements) do
    account_handle = Identity.tenant_id(account)
    endpoint_handle = Identity.endpoint_handle(account)
    external_peers = entitled_self_hosted_peers(region, external_peers, entitlements)
    claim = storage_claim(account, region, server)
    egress = effective_egress(account, region, entitlements)

    revision =
      manifest_revision_string(region, claim, external_peers, entitlements, egress) <>
        endpoint_identity_revision(account) <>
        storage_revision(region, account) <>
        host_spread_revision(region, account)

    annotations = %{@manifest_revision_annotation => revision}

    %{
      "apiVersion" => "kura.tuist.dev/v1alpha1",
      "kind" => "KuraInstance",
      "metadata" => %{
        "name" => name,
        "namespace" => @namespace,
        "annotations" => annotations,
        "labels" => %{
          "app.kubernetes.io/name" => "kura",
          "app.kubernetes.io/instance" => name,
          "tuist.dev/account" => account_handle,
          "tuist.dev/region" => region.id
        }
      },
      "spec" =>
        %{
          "accountHandle" => account_handle,
          "tenantID" => account_handle,
          "region" => region.id,
          "image" => "ghcr.io/tuist/kura:#{image_tag}",
          # Only the steady-state (`:none`) server publishes the account's
          # customer endpoints. Warm handoffs remain disabled in production
          # until the peer endpoint has a stable account-region owner.
          "publicHost" => if(owns_public_endpoints?(server), do: public_host(endpoint_handle, region)),
          "privateHost" => if(owns_public_endpoints?(server), do: private_host(endpoint_handle, region)),
          "grpcPublicHost" => if(owns_public_endpoints?(server), do: grpc_public_host(endpoint_handle, region)),
          "clientHostAliases" => if(owns_public_endpoints?(server), do: client_host_aliases(account, region)),
          "ingressClassName" => ingress_class_name(region),
          "publicHostNetwork" => public_host_network?(region),
          "peerTLSSecretName" => peer_tls_secret_name(region),
          "mesh" => mesh_enabled?(region),
          "meshPublicPeerHost" => mesh_public_peer_host(account_handle, region),
          "meshExternalPeers" => mesh_external_peers(region, external_peers),
          "meshPublicPeerLoadBalancerAnnotations" => mesh_public_peer_lb_annotations(region),
          "meshPeerHostNetwork" => mesh_peer_host_network?(region),
          "meshPeerFailoverIp" => mesh_peer_failover_ip(region),
          "private" => Regions.private?(region),
          "exposeNodePort" => region.provisioner_config[:expose_node_port],
          "clientCIDRs" => client_cidrs(region),
          "gatewayEntrances" => if(owns_public_endpoints?(server), do: gateway_entrances(endpoint_handle, region)),
          # The account's effective pair, not the region's. The controller
          # derives the shaper's tuist.dev/egress-class from these same two
          # fields, so one number per knob keeps the reservation, the pacing and
          # the shaped class from describing different limits.
          "podAnnotations" => pod_annotations(region, egress.burst_mbps),
          "egressGuaranteedMbps" => egress.floor_mbps,
          "memoryFloorMib" => entitlements.memory && entitlements.memory.floor_mib,
          "memoryCeilingMib" => entitlements.memory && entitlements.memory.ceiling_mib,
          "memoryFloorMaxMib" => entitlements.memory_floor_max_mib,
          "cpuCeilingMilli" => entitlements.cpu_ceiling_milli,
          "memoryCeilingBinPacked" => Regions.memory_ceiling_bin_packed?(region),
          "storageClassName" => storage_class(region, account),
          "diskResource" => disk_resource(region, account),
          "storageSize" => claim,
          "replicas" => replicas(region),
          "nodeSelector" => instance_node_selector(region, server),
          "replicaSpreadTopologyKey" => Regions.replica_spread_topology_key(region, account),
          "tolerations" => tolerations(region),
          "extraEnv" => auth_env(region, claim, entitlements)
        }
        |> Map.merge(StableEndpoint.intent(%{server | account: account}, region))
        |> Enum.reject(fn {_key, value} -> value in [nil, "", false] end)
        |> Map.new()
    }
  end

  defp client_host_aliases(account, region) do
    if Identity.endpoint_migration_enabled?(account), do: enabled_client_host_aliases(account, region)
  end

  defp enabled_client_host_aliases(account, region) do
    hosts =
      account
      |> Identity.client_handles()
      |> Enum.reject(&(&1 == String.downcase(account.name)))
      |> Enum.map(fn handle ->
        if Regions.private?(region), do: private_host(handle, region), else: public_host(handle, region)
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.sort()

    if hosts == [], do: nil, else: hosts
  end

  # Empty unless the flag alone spreads the account, so a region that spreads
  # on its own (its `+spread` suffix) and every unflagged account keep their
  # revision.
  defp host_spread_revision(region, account) do
    if Regions.host_spread?(region, account), do: "+host-spread", else: ""
  end

  defp endpoint_identity_revision(account) do
    if Identity.endpoint_migration_enabled?(account), do: enabled_endpoint_identity_revision(account), else: ""
  end

  defp enabled_endpoint_identity_revision(account) do
    handles = Identity.client_handles(account)

    if Identity.handles(account) == [Identity.tenant_id(account)] do
      ""
    else
      digest =
        :sha256 |> :crypto.hash(Enum.join([String.downcase(account.name) | handles], "\n")) |> Base.encode16(case: :lower)

      "-endpoints-" <> binary_part(digest, 0, 16)
    end
  end

  defp public_host(handle, %Regions{provisioner_config: %{public_host_template: template} = config}) do
    interpolate_host(template, dns_handle(handle), config)
  end

  defp public_host(_handle, _region), do: nil

  defp private_host(handle, %Regions{provisioner_config: %{private_host_template: template} = config})
       when is_binary(template), do: interpolate_host(template, dns_handle(handle), config)

  defp private_host(_handle, _region), do: nil

  # A rack site's node is published on another site's gateway, so a job at
  # that site reads it through its local gateway
  # (`Tuist.Kura.runner_cache_endpoint_url/3`): every site the region declares
  # an entrance for, or else every other available rack site
  # (`Regions.entrance_sites/1`). Only the site gateway's own fields come from
  # the entrance site; the host and the limits are this region's, because they
  # describe traffic leaving it.
  defp gateway_entrances(handle, %Regions{provisioner_config: %{entrance_host_template: template} = config} = region)
       when is_binary(template) do
    entrances =
      for entrance <- Regions.entrance_sites(region) do
        %{
          "site" => entrance.site,
          "host" => template |> String.replace("{site}", entrance.site) |> interpolate_host(dns_handle(handle), config),
          "ingressClassName" => entrance.ingress_class_name,
          "clientCIDRs" => entrance.client_cidrs,
          "nodeSelector" => entrance.node_selector,
          "rateLimitKBps" => config[:entrance_rate_limit_kbps],
          "connectionLimit" => config[:entrance_connection_limit]
        }
        |> Enum.reject(fn {_key, value} -> is_nil(value) end)
        |> Map.new()
      end

    if entrances == [], do: nil, else: entrances
  end

  defp gateway_entrances(_handle, _region), do: nil

  # Keyed on the spread and the node selector it spans, and empty for a
  # co-located region, so the site regions that keep their own pool keep
  # their revision.
  defp spread_revision_suffix(region) do
    case Regions.replica_spread_topology_key(region) do
      nil ->
        ""

      key ->
        nodes = Enum.map(node_selector(region) || %{}, fn {label, value} -> "node=#{label}=#{value}" end)
        "+spread" <> revision_digest(["key=#{key}" | nodes])
    end
  end

  # Keyed on what the entrances render, and empty where there are none, so a
  # single-site environment keeps its revision and rolls nothing.
  defp entrances_revision_suffix(region) do
    case gateway_entrances("{account_handle}", region) do
      nil ->
        ""

      entrances ->
        inputs =
          Enum.flat_map(entrances, fn entrance ->
            [
              "site=#{entrance["site"]}",
              "class=#{entrance["ingressClassName"]}",
              "rate=#{entrance["rateLimitKBps"]}",
              "connections=#{entrance["connectionLimit"]}"
            ] ++
              Enum.map(entrance["clientCIDRs"], &"cidr=#{entrance["site"]}:#{&1}") ++
              Enum.map(entrance["nodeSelector"] || %{}, fn {key, value} -> "node=#{entrance["site"]}:#{key}=#{value}" end)
          end)

        "+entrances#{revision_digest(inputs)}"
    end
  end

  # Host-network gateways publish per-account DNS directly. Private gateways
  # use the node's PN address; public gateways use its public InternalIP.
  defp public_host_network?(region) do
    (gateway_host_network?(region) and not Regions.private?(region)) or
      region.provisioner_config[:data_plane] == :private_gateway
  end

  defp grpc_public_host(handle, %Regions{provisioner_config: %{grpc_public_host_template: template} = config}) do
    interpolate_host(template, dns_handle(handle), config)
  end

  defp grpc_public_host(_handle, _region), do: nil

  defp ingress_class_name(%Regions{provisioner_config: %{ingress_class_name: ingress_class_name}})
       when is_binary(ingress_class_name) and ingress_class_name != "", do: ingress_class_name

  defp ingress_class_name(_region), do: nil

  defp peer_tls_secret_name(%Regions{provisioner_config: %{peer_tls_secret_name: secret_name}})
       when is_binary(secret_name) and secret_name != "", do: secret_name

  defp peer_tls_secret_name(_region), do: nil

  defp mesh_enabled?(region), do: Regions.mesh?(region)

  # The self-hosted peers injected into an account's managed pods are gated
  # on the `self_hosted_cache` entitlement — the same predicate
  # `SelfHostedClients.verify/2` authorizes enrollment with — so the roster can
  # never diverge from who may actually join a peer. The dynamic peer view
  # itself (KURA_MESH_PEERS_SYNC, see mesh_peers_sync_env/1) is no longer
  # gated on it: beside the self-hosted peers it now carries the replication
  # roles, which every managed pod of a mesh region needs.
  #
  # The account's replication-pull flag rides along in the same map: it is
  # another per-account input both the manifest and its revision derive from,
  # and resolving it here keeps the two from ever reading a different answer.
  defp manifest_entitlements(account, %Regions{} = region) do
    configured_egress_mbps = configured_egress_guaranteed_mbps(region)

    # Only a region that sizes instances per tier needs a plan resolved;
    # everywhere else the controller's default profile applies and the manifest
    # renders without a subscription lookup.
    memory_governed? = Regions.memory_governed?(region)

    features =
      []
      |> maybe_request_entitlement(mesh_enabled?(region), :self_hosted_cache)
      |> maybe_request_entitlement(not is_nil(configured_egress_mbps), :guaranteed_egress_floor)

    allowed_features = Entitlements.allowed_features(account, features)

    # Resolved through the context so the ops form validates an override against
    # the same floor the instance is actually built with, entitlement included.
    egress_guaranteed_mbps =
      if is_nil(configured_egress_mbps),
        do: nil,
        else: EgressLimits.region_floor_mbps(region, MapSet.member?(allowed_features, :guaranteed_egress_floor))

    # Resolved together, and only when governed: both are per-tier sizing of the
    # same box, a region that sizes every instance alike wants neither, and an
    # ungoverned region must not reach for a plan at all.
    {memory, cpu_ceiling_milli} =
      if memory_governed? do
        plan = AccountPolicies.sizing_plan(account)
        {Regions.memory_profile(plan), Regions.cpu_ceiling_milli(plan)}
      else
        {nil, nil}
      end

    %{
      allowed_features: allowed_features,
      egress_guaranteed_mbps: egress_guaranteed_mbps,
      memory: memory,
      memory_floor_max_mib: memory_floor_max_mib(account, memory),
      cpu_ceiling_milli: cpu_ceiling_milli,
      replication_pull: mesh_enabled?(region)
    }
  end

  # Only above the plan floor, so a plan with a fixed floor sends nothing. Off
  # by default per account: the field reaches a CRD that predates it only as a
  # pruned unknown, and the flag is how an account opts into restarts on growth.
  defp memory_floor_max_mib(account, %{floor_mib: floor_mib, floor_max_mib: floor_max_mib})
       when floor_max_mib > floor_mib do
    if FeatureFlags.kura_learned_memory_floor_enabled?(account), do: floor_max_mib
  end

  defp memory_floor_max_mib(_account, _memory), do: nil

  defp maybe_request_entitlement(features, true, feature), do: [feature | features]
  defp maybe_request_entitlement(features, false, _feature), do: features

  # Every mesh instance consumes the dynamic peer view: it carries the
  # replication roles (`peer_roles`, kura/docs/replication-design.md §2.2)
  # beside the self-hosted peers, and a managed pod needs the roles to know
  # who it pulls from whether or not its account can ever enroll a self-hosted
  # peer. Outside a mesh region there is no peer to have a role and the view
  # would only arm Kura's peer-view boot gate for nothing.
  defp mesh_peers_sync_enabled?(%Regions{} = region), do: mesh_enabled?(region)

  defp self_hosted_peers_entitled?(%Regions{} = region, entitlements) do
    mesh_enabled?(region) and MapSet.member?(entitlements.allowed_features, :self_hosted_cache)
  end

  defp self_hosted_peers(account, %Regions{} = region, entitlements) do
    if self_hosted_peers_entitled?(region, entitlements) do
      account |> Mesh.self_hosted_peer_urls() |> Mesh.dialable_from_managed()
    else
      []
    end
  end

  defp entitled_self_hosted_peers(%Regions{} = region, peer_urls, entitlements) do
    if self_hosted_peers_entitled?(region, entitlements), do: peer_urls, else: []
  end

  # The desired revision the reconciler compares against the live CR's
  # annotation. Both the reconcile check (manifest_revision/2) and the applied
  # manifest (manifest/7) build it here so they can never disagree and loop.
  defp manifest_revision_string(%Regions{} = region, claim, peer_urls, entitlements, egress) do
    @manifest_revision <>
      peers_revision_suffix(peer_urls) <>
      replication_pull_revision_suffix(entitlements) <>
      backfill_revision_suffix(entitlements) <>
      cpu_revision_suffix(entitlements) <>
      memory_revision_suffix(region, entitlements) <>
      claim_revision_suffix(claim) <>
      egress_revision_suffix(egress) <>
      private_endpoint_revision_suffix(region) <> control_plane_revision_suffix(region)
  end

  # The control-plane URL reaches existing instances only through a revision
  # change, and only the move to the internal TLS URL (server.internalTLS.kura)
  # moves it: every region on its plaintext URL keeps its revision and rolls
  # nothing. Moving it re-applies each instance, which the controller rolls
  # behind its primary handoff together with the CA it then mounts.
  defp control_plane_revision_suffix(region) do
    tls_url = Environment.kura_tuist_tls_url()
    if tls_url && tuist_base_url(region) == tls_url, do: "+cptls", else: ""
  end

  # Reapply existing private instances when replicas or their entrance changes.
  defp private_endpoint_revision_suffix(region) do
    if Regions.private?(region) do
      config = region.provisioner_config

      inputs =
        [
          "host=#{config[:private_host_template]}",
          "class=#{config[:ingress_class_name]}",
          "plane=#{config[:data_plane]}",
          "node-port=#{config[:expose_node_port]}"
        ] ++
          Enum.map(config[:client_cidrs] || [], &"cidr=#{&1}")

      digest = revision_digest(inputs)

      "+replicas#{replicas(region)}+endpoint#{digest}" <>
        spread_revision_suffix(region) <> entrances_revision_suffix(region)
    else
      ""
    end
  end

  # Keyed on the pair the manifest renders rather than on the override alone: the
  # reconciler converges on the revision, so anything that moves these two fields
  # — the override, the region's own numbers, the entitlement gating the floor —
  # has to move it too or sit unapplied.
  #
  # Cheap where the pair has not moved: the spec is identical, so the CR takes a
  # new annotation and no pod is touched.
  defp egress_revision_suffix(%{floor_mbps: nil, burst_mbps: nil}), do: ""

  defp egress_revision_suffix(%{floor_mbps: floor_mbps, burst_mbps: burst_mbps}) do
    "+egress#{floor_mbps || "-"}-#{burst_mbps || "-"}"
  end

  # Resolved from the entitlements this manifest already carries, so an override
  # costs no extra subscription lookup.
  defp effective_egress(account, %Regions{} = region, entitlements) do
    if Regions.egress_governed?(region) do
      EgressLimits.effective_limits(account, region, entitlements.egress_guaranteed_mbps)
    else
      %{floor_mbps: entitlements.egress_guaranteed_mbps, burst_mbps: nil}
    end
  end

  # The instance's claim is desired state like any other field on the manifest,
  # so moving it has to move the revision. The reconciler converges on the
  # revision alone: without this, a claim that changed would alter what the
  # manifest renders while leaving the desired revision where it was, and the
  # change would sit unapplied until some unrelated input happened to move it.
  #
  # Rendered from what the manifest actually carries rather than from the pinned
  # column, so an instance that pins nothing still moves when what it resolves
  # to moves.
  defp claim_revision_suffix(nil), do: ""
  defp claim_revision_suffix(claim), do: "+disk#{claim}"

  # Folded in so an account whose plan changes re-applies onto the other profile. Without it the instance would keep the
  # profile it was created with until some unrelated field happened to change.
  #
  # The bin-pack marker is separate from the profile because the flag is region
  # config, not a property of the account: flipping it alone leaves the floor and
  # ceiling identical, so without its own marker the rendered spec would gain or
  # lose the tuist.dev/memory-ceiling-mib request under an unchanged revision and
  # live instances would never re-apply. That matters most turning it off, which
  # is the remedy when pods go Pending because a node stopped advertising the
  # budget.
  defp memory_revision_suffix(%Regions{} = region, entitlements) do
    profile =
      case entitlements do
        %{memory: %{floor_mib: floor_mib, ceiling_mib: ceiling_mib}} -> "+mem#{floor_mib}-#{ceiling_mib}"
        _ -> ""
      end

    # Its own marker, so turning the flag on or off re-applies the instance.
    profile =
      case entitlements do
        %{memory_floor_max_mib: max} when is_integer(max) -> profile <> "-max#{max}"
        _ -> profile
      end

    if Regions.memory_ceiling_bin_packed?(region), do: profile <> "+binpack", else: profile
  end

  # Keyed on the granted ceiling, not on whether one was granted: the reconciler
  # converges on the revision, so retuning a plan's number has to move it or the
  # instances on that plan keep a manifest that no longer describes them. An
  # ungoverned region renders no ceiling and takes no suffix, so its instances
  # do not roll for a field they never gain.
  defp cpu_revision_suffix(%{cpu_ceiling_milli: milli}) when is_integer(milli), do: "+cpu#{milli}"
  defp cpu_revision_suffix(_), do: ""

  # Folded into the manifest revision so enrolling or dropping a self-hosted
  # peer changes the desired revision and the reconciler re-applies the manifest.
  defp peers_revision_suffix([]), do: ""

  defp peers_revision_suffix(peer_urls) when is_list(peer_urls), do: "+peers-" <> revision_digest(peer_urls)

  defp revision_digest(values) do
    values
    |> Enum.sort()
    |> Enum.join(",")
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 12)
  end

  # Unconditional for every mesh region since the push path was removed, and
  # kept for the same reason as the backfill suffix below: dropping it would
  # move every flipped account's revision and roll it for no behavioural
  # change. Held constant, flipped accounts are byte-identical (nothing
  # rolls) and an account the flip never reached crosses the boundary once,
  # onto pull on its current image. Instances outside a mesh region never
  # carried it and still do not. Must stay paired with replication_pull_env/1.
  defp replication_pull_revision_suffix(%{replication_pull: true}), do: "+pull"
  defp replication_pull_revision_suffix(_entitlements), do: ""

  # Unconditional since Release C, and deliberately kept rather than deleted:
  # dropping the suffix would move every already-gated account's revision and
  # roll it for no behavioural change, while leaving the ungated ones on the
  # legacy walker until something else happened to move their revision. Held
  # constant instead, gated accounts are byte-identical (nothing rolls) and
  # ungated accounts cross the boundary exactly once, onto backfill on their
  # current image. Must stay paired with backfill_env/1 — see the note there.
  defp backfill_revision_suffix(_entitlements), do: "+backfill"

  defp mesh_public_peer_host(handle, region) do
    if mesh_enabled?(region), do: Regions.peer_public_host(handle, region)
  end

  defp mesh_external_peers(region, external_peers) do
    case mesh_enabled?(region) && external_peers do
      [_ | _] = urls -> urls
      _ -> nil
    end
  end

  # Targeting annotations for the public peer LoadBalancer: pin it to the
  # region's hcloud location and restrict its targets to the account's node pool
  # (otherwise the cloud controller targets every node, including ones that
  # can't route to the account's pods). Mirrors the gateway LoadBalancer.
  defp mesh_public_peer_lb_annotations(%Regions{provisioner_config: config} = region) do
    location = Map.get(config, :hetzner_location)

    if mesh_enabled?(region) and is_binary(location) and location != "" do
      annotations = %{"load-balancer.hetzner.cloud/location" => location}

      case node_selector_annotation(region) do
        nil -> annotations
        selector -> Map.put(annotations, "load-balancer.hetzner.cloud/node-selector", selector)
      end
    end
  end

  # The peer plane is host-network exactly when the regional gateway is: on
  # bare metal there is no cloud LB, so the public peer endpoint is served by a
  # host-network SNI-passthrough demux on the box NIC instead of a per-instance
  # LoadBalancer. Tells the controller to make the per-instance peer Service
  # ClusterIP and publish DNS via a DNSEndpoint to the region's failover IP.
  defp mesh_peer_host_network?(region) do
    mesh_enabled?(region) and gateway_host_network?(region)
  end

  # The region's public peer failover IP that the host-network peer DNSEndpoint
  # targets. nil (dropped) on the Hetzner LB regions or when none is configured.
  defp mesh_peer_failover_ip(region) do
    if mesh_peer_host_network?(region), do: Map.get(region.provisioner_config, :failover_ip)
  end

  defp node_selector_annotation(region) do
    case node_selector(region) do
      %{} = selector when map_size(selector) > 0 ->
        Enum.map_join(selector, ",", fn {key, value} -> "#{key}=#{value}" end)

      _ ->
        nil
    end
  end

  # Tuist-platform-wide authorization material (cache-token public key,
  # control-plane client secret) is
  # mounted into the Kura pod from the shared kura-shared-secrets
  # Secret in the kura namespace, not embedded in the KuraInstance
  # spec. Anyone with list/watch on kurainstances can read its spec, so
  # putting global credentials there would leak them to every account
  # that ever runs Kura. The controller's envFrom on the StatefulSet
  # picks up that Secret automatically. Non-secret knobs such as the
  # introspection client ID are safe to keep in the spec.
  defp auth_env(%Regions{} = region, claim, entitlements) do
    [
      # Emitted alongside the URL so that authorizing is an instruction rather
      # than an inference. A node reads a blank URL as no configuration at all
      # and starts serving the cache with no authorization; with this set it
      # refuses to start instead, which is the failure we want to see.
      env_var("KURA_AUTH_ENABLED", "true"),
      env_var("KURA_CONTROL_PLANE_URL", tuist_base_url(region)),
      env_var("KURA_AUTH_TUIST_URL", tuist_base_url(region)),
      env_var("KURA_AUTH_TUIST_CONNECT_TIMEOUT_MS", "3000"),
      env_var("KURA_AUTH_TUIST_REQUEST_TIMEOUT_MS", "4000")
    ] ++
      maybe_env_var(
        "KURA_CONTROL_PLANE_CLIENT_ID",
        Environment.kura_control_plane_client_id()
      ) ++
      cas_capacity_env(region, claim) ++
      staging_env(region, claim) ++
      mesh_peers_sync_env(region) ++
      replication_pull_env(entitlements) ++
      backfill_env(entitlements) ++
      node_location_env(region) ++
      telemetry_env(region)
  end

  # Where the node runs, straight from the region's datacenter. Kura stamps it
  # on its OTel Resource as-is; it has no way to work the location out for
  # itself, so a region without one exports spans with no geography rather than
  # a guess. Adding either variable changes every managed instance's manifest,
  # so @manifest_revision moves with it or the reconciler never re-applies.
  defp node_location_env(%Regions{} = region) do
    case Regions.node_location(region) do
      nil ->
        []

      %{country: country, subdivision: subdivision} ->
        maybe_env_var("KURA_NODE_COUNTRY", country) ++
          maybe_env_var("KURA_NODE_SUBDIVISION", subdivision)
    end
  end

  # With KURA_CAS_CAPACITY_BYTES unset, Kura sizes its CAS segment ring from
  # statvfs() on the data dir. Every managed region is backed by the local-path
  # provisioner, where a volume is a plain directory on the node's shared disk,
  # so statvfs reports the whole box instead of the PVC's declared size: each
  # replica budgets a fraction of the box, and replicas co-located on a region's
  # single node over-commit it (2 replicas x 50% of the disk = 100% of it). The
  # box then crosses kubelet's imagefs eviction threshold long before any replica
  # reaches its own budget, so Kura's ring rotation never gets to evict and the
  # node evicts the whole region instead.
  #
  # Budget from the size the instance's volume was created at, so the ring stays
  # inside the claim on a class that enforces it and, on a class that enforces
  # nothing, inside the ephemeral-storage the pod reserved. A region whose claim
  # bounds nothing (local-path) can override with disk_envelope_size rather than
  # inflate storage_size, which the controller would try to apply to the live
  # PVCs.
  defp cas_capacity_env(%Regions{} = region, claim) do
    case cas_capacity_source(region, claim) do
      size when is_binary(size) and size != "" ->
        size
        |> parse_storage_quantity!(region)
        |> cas_capacity_bytes()
        |> cas_capacity_env_var()

      # The region declares no size at all (self-hosted peers carry their own
      # disk), so there is nothing to derive a budget from.
      _ ->
        []
    end
  end

  defp cas_capacity_env_var(capacity) when is_integer(capacity),
    do: [env_var("KURA_CAS_CAPACITY_BYTES", Integer.to_string(capacity))]

  defp cas_capacity_env_var(nil), do: []

  defp cas_capacity_source(%Regions{provisioner_config: %{disk_envelope_size: size}}, _claim)
       when is_binary(size) and size != "", do: size

  defp cas_capacity_source(%Regions{}, claim), do: claim

  # KURA_CAS_CAPACITY_BYTES budgets the CAS segment ring only, but the ring is
  # not the only thing in the data dir: the controller points KURA_TMP_DIR at
  # <data dir>/tmp, so upload staging shares the volume, and RocksDB's index sits
  # beside it with no budget of its own. Size the ring against what is left after
  # them rather than taking a flat percentage — the tmp budget is a fixed 8 GiB,
  # so a percentage that fits a 50Gi volume overruns a 20Gi one.
  #
  # Reserves, in order: the staging budget; one extra segment, which a rotation
  # appends before it evicts the oldest one; and a few percent for the RocksDB
  # index, which tracks entry count rather than bytes (measured ~1.2% of
  # resident segment bytes on a production instance, so 3% is slack).
  defp cas_capacity_bytes(storage_bytes) do
    usable = storage_bytes - staging_bytes(storage_bytes) - @kura_max_segment_bytes

    if usable > 0 do
      budget = div(usable * 97, 100)

      # Kura sizes the ring in whole segments and clamps the count up to a legacy
      # floor of @kura_segment_ring_floor_segments, so a budget under that floor
      # is silently raised to it and the runtime uses more disk than we derived.
      # Emitting a value we know will be overridden would make the reserves above
      # a fiction, so emit only what Kura honours verbatim.
      if budget >= @kura_segment_ring_floor_bytes, do: budget
      # Too small to carve a ring out of once staging and the floor are reserved.
      # Nothing this volume can hold satisfies the invariant, so emit nothing:
      # there is no honest budget to declare, and a region this small is a
      # misconfiguration to notice rather than a number to paper over.
    end
  end

  # Upload staging is a ceiling on <data dir>/tmp, which shares the volume with
  # the ring: an upload streams to disk there before it is committed into a
  # segment, so every byte reserved for it is a byte the ring cannot hold. On a
  # small claim Kura's flat 8 GiB default is most of the volume and would leave
  # an 8Gi claim no ring at all, so the reserve scales with the claim and is
  # capped at that default, which is what the large claims keep.
  #
  # An eighth rather than a half, because the half was a guess and the eighth
  # is measured. Peak `kura_tmp_dir_bytes` across production over a week is
  # about 840 MiB, on the busiest instance in the fleet holding the largest
  # claim; the CAS lane's largest single upload in a day of 6.4 million of them
  # is 21.6 MiB. A half-of-claim reserve therefore ran at roughly a tenth of
  # its budget while taking half of every small volume, which is exactly where
  # the ring can least afford it.
  #
  # The floor stays. A max-size module upload reserves its whole assembled size
  # in one call and `TmpBudget::try_reserve` rejects it outright rather than
  # queuing it when the budget is smaller, so a budget under
  # `@kura_max_staged_request_bytes` does not make that upload slow, it makes it
  # impossible. That leaves roughly 2.4x headroom over the observed peak at the
  # floor, and the floor binds only for claims under 16Gi.
  defp staging_bytes(storage_bytes) do
    storage_bytes
    |> div(8)
    |> min(@kura_default_tmp_dir_max_bytes)
    |> max(@kura_max_staged_request_bytes)
  end

  # Region specs are compile-time constants and an instance's pinned claim is
  # validated where it is written, so an unparseable size is a typo that would
  # otherwise degrade to exactly the statvfs behaviour this derivation exists to
  # prevent. Fail loudly instead of silently regressing.
  defp parse_storage_quantity!(value, %Regions{} = region) do
    case parse_storage_quantity(value) do
      {:ok, bytes} ->
        bytes

      :error ->
        raise ArgumentError,
              "an instance in region #{region.id} carries an unparseable storage quantity #{inspect(value)}; " <>
                "expected an integer with an optional Ki/Mi/Gi/Ti suffix"
    end
  end

  defp parse_storage_quantity(value), do: Regions.parse_storage_quantity(value)

  # Managed pods of a mesh region fetch the account's peer view from the
  # control plane at boot and on cadence: the self-hosted peer list, so a peer
  # joining or leaving propagates without rolling the fleet, and the
  # replication roles beside it. The variable also arms Kura's peer-view boot
  # gate. It used to be set only for accounts entitled to self-host (the view
  # carried nothing else then), with a `+nosync` revision marker for the
  # mesh-region instances that shed it, so that a plan change could not leave
  # a running instance ungated. Now that every mesh instance carries the
  # variable it is a function of the region alone and needs no marker; the
  # instances that used to carry `+nosync` cross a revision boundary exactly
  # once, onto the view, and the rest stay byte-identical. Once the whole
  # fleet runs an image that fetches, the peers digest can be dropped from the
  # manifest revision.
  defp mesh_peers_sync_env(region) do
    if mesh_peers_sync_enabled?(region) do
      [env_var("KURA_MESH_PEERS_SYNC", "true")]
    else
      []
    end
  end

  # A pull-only runtime ignores KURA_REPLICATION_PULL, but the variable is
  # still rendered for every mesh instance so the server and the runtime can
  # roll out in either order: a pod still on a pre-removal image boots
  # straight into pull rather than waiting for its first peer-view fetch to
  # tell it. Not a CRD field on purpose: a field the deployed CRD schema does
  # not declare fails every rollout bump until the CRD is upgraded, whereas
  # an env entry rides in `extraEnv` on any controller. Must stay paired with
  # replication_pull_revision_suffix/1.
  defp replication_pull_env(%{replication_pull: true}), do: [env_var("KURA_REPLICATION_PULL", "true")]
  defp replication_pull_env(_entitlements), do: []

  # Release C ignores KURA_BACKFILL_ENABLED — backfill is the only catch-up
  # path there — but the variable is still rendered, and unconditionally, so
  # the two images can roll out in either order. An AB pod that has not been
  # replaced yet reads it and runs backfill; a C pod ignores it; and a C -> AB
  # rollback lands on a backfill-enabled AB pod rather than on the legacy
  # walker, which by then has no peer left that can serve it. Must stay paired
  # with backfill_revision_suffix/1: the reconciler converges on the revision
  # alone, so an env change that does not move the revision would never be
  # applied (the KURA_MESH_PEERS_SYNC lesson above).
  defp backfill_env(_entitlements), do: [env_var("KURA_BACKFILL_ENABLED", "true")]

  defp telemetry_env(%Regions{provisioner_config: %{otlp_traces_endpoint: endpoint}})
       when is_binary(endpoint) and endpoint != "" do
    [env_var("KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT", endpoint)]
  end

  defp telemetry_env(_), do: []

  defp env_var(name, value), do: %{"name" => name, "value" => value}
  defp maybe_env_var(_name, nil), do: []
  defp maybe_env_var(_name, ""), do: []
  defp maybe_env_var(name, value), do: [env_var(name, value)]

  defp tuist_base_url(%Regions{id: "local-controller"}) do
    Environment.app_url()
    |> URI.parse()
    |> rewrite_loopback("host.docker.internal")
    |> URI.to_string()
  end

  defp tuist_base_url(%Regions{provisioner_config: %{tuist_base_url: url}}) when is_binary(url) and url != "", do: url

  defp tuist_base_url(_), do: Environment.app_url()

  defp rewrite_loopback(%URI{host: host} = uri, replacement) when host in ["localhost", "127.0.0.1", "0.0.0.0"] do
    %{uri | host: replacement}
  end

  defp rewrite_loopback(uri, _), do: uri

  defp storage_class(region, account) do
    cond do
      Regions.thin_volumes?(region, account) -> @thin_encrypted_nvme_storage_class
      encrypted_volumes?(region, account) -> @encrypted_nvme_storage_class
      true -> configured_storage_class(region)
    end
  end

  defp disk_resource(region, account) do
    if Regions.disk_resource(region) == @kura_disk_resource or Regions.thin_volumes?(region, account),
      do: @kura_disk_resource,
      else: ""
  end

  defp configured_storage_class(%Regions{provisioner_config: %{storage_class: storage_class}}), do: storage_class
  defp configured_storage_class(_), do: nil

  defp encrypted_volumes?(%Regions{provisioner_config: %{storage_class: storage_class} = config}, account)
       when storage_class in [@node_local_nvme_storage_class, "kura-lvm-nvme"] do
    Map.get(config, :encrypted_volumes, true) and
      (storage_class == "kura-lvm-nvme" or FeatureFlags.kura_encrypted_volumes_enabled?(account))
  end

  defp encrypted_volumes?(_region, _account), do: false

  # Flipping the flag moves the revision, so the account's instances are
  # re-applied and roll onto the new class one replica at a time.
  defp storage_revision(region, account) do
    if Regions.thin_volumes?(region, account) do
      "+thin-volumes-v1"
    else
      encryption = if encrypted_volumes?(region, account), do: "+encrypted-volumes-v1", else: ""
      disk = if Regions.disk_resource(region) == @kura_disk_resource, do: "+lvm-volumes-v1", else: ""
      encryption <> disk
    end
  end

  # The claim carried on the instance wins over anything else. A claim cannot be
  # expanded on the local-path class these regions run, so an instance whose
  # claim silently tracked its account would have that attempted under it every
  # time the account moved; `Tuist.Kura.Server` writes it where the volumes are
  # built instead.
  #
  # An instance carrying none has no volumes to contradict, so a region that
  # sizes per plan resolves the claim provisioning would build it at, and every
  # other region renders its own. Neither is a re-derivation of a carried value.
  defp storage_claim(_account, %Regions{}, %Server{storage_claim_size: size}) when is_binary(size) and size != "",
    do: size

  defp storage_claim(account, %Regions{} = region, %Server{}) do
    if Regions.storage_governed?(region) do
      # The plan's claim, deliberately, and not the account's claim override
      # (`Tuist.Kura.PlacerClaims`). Reading a sized claim means reading a table,
      # and this renders on every reconcile tick from an account the caller
      # already holds; the plan resolves from that account in memory. Nothing is
      # lost by it: a governed region pins a claim on every path that creates
      # volumes, and setting an override pins the rows that somehow carry none,
      # so a row reaching here with an override to apply is not a state this
      # reaches.
      Regions.storage_profile(AccountPolicies.sizing_plan(account)).claim_size
    else
      declared_storage_size(region)
    end
  end

  defp declared_storage_size(%Regions{provisioner_config: %{storage_size: storage_size}}), do: storage_size
  defp declared_storage_size(_), do: nil

  # Emitted only where the derivation lands somewhere other than Kura's own
  # default, which is every claim small enough for half of it to be under 8 GiB.
  # A claim big enough to keep the default renders exactly the manifest it
  # renders today, so nothing already running gains an env var — and gaining one
  # is not free, since it is part of the pod template and would roll the fleet
  # for a value identical to the one it already uses.
  #
  # The ring budget is derived against this same number, and the claim it is
  # derived from is part of the manifest revision, so the two can never be
  # applied out of step.
  defp staging_env(%Regions{} = region, claim) do
    with size when is_binary(size) and size != "" <- cas_capacity_source(region, claim),
         bytes when bytes != @kura_default_tmp_dir_max_bytes <-
           size |> parse_storage_quantity!(region) |> staging_bytes() do
      [env_var("KURA_TMP_DIR_MAX_BYTES", Integer.to_string(bytes))]
    else
      _ -> []
    end
  end

  defp replicas(%Regions{provisioner_config: %{replicas: replicas}}), do: replicas
  defp replicas(_), do: nil

  defp node_selector(%Regions{provisioner_config: %{node_selector: node_selector}}), do: node_selector

  defp node_selector(_), do: nil

  # Only the steady-state (`:none`) server publishes the account's customer and
  # peer endpoints. See the endpoint fields in `manifest/7`.
  defp owns_public_endpoints?(%Server{move_phase: :moving_in}), do: false
  defp owns_public_endpoints?(%Server{move_phase: :moving_out}), do: false
  defp owns_public_endpoints?(%Server{}), do: true

  # A `:moving_in` target is pinned to the destination box (its `target_node`)
  # so the warm handoff lands the account on the intended box, layered on top of
  # the region's pool `node_selector`. Every other row is placed by the
  # scheduler's egress/cpu bin-packing across the region's boxes.
  defp instance_node_selector(region, %Server{move_phase: :moving_in, target_node: node})
       when is_binary(node) and node != "" do
    region
    |> node_selector()
    |> Kernel.||(%{})
    |> Map.put("kubernetes.io/hostname", node)
  end

  defp instance_node_selector(region, %Server{}), do: node_selector(region)

  defp tolerations(%Regions{provisioner_config: %{tolerations: [_ | _] = tolerations}}), do: tolerations

  defp tolerations(_), do: nil

  # nil (not []) when unset so the manifest builder's reject drops the
  # key entirely.
  defp client_cidrs(%Regions{provisioner_config: %{client_cidrs: [_ | _] = cidrs}}), do: cidrs
  defp client_cidrs(_), do: nil

  # The region's annotations with the burst ceiling replaced by the account's.
  defp pod_annotations(region, burst_mbps) do
    region
    |> region_pod_annotations()
    |> then(fn annotations ->
      if is_integer(burst_mbps) do
        Map.put(annotations, @egress_bandwidth_annotation, "#{burst_mbps}M")
      else
        annotations
      end
    end)
    |> case do
      annotations when map_size(annotations) > 0 -> annotations
      _empty -> nil
    end
  end

  defp region_pod_annotations(%Regions{provisioner_config: %{pod_annotations: annotations}}) when is_map(annotations),
    do: annotations

  defp region_pod_annotations(_), do: %{}

  # Guaranteed egress floor: the region's per-tenant Mbps reserved as the
  # tuist.dev/egress-mbps extended resource so the scheduler bin-packs the pod
  # against the node's advertised budget. Enterprise-only — the default pattern
  # is bursty, so non-enterprise tenants run best-effort under the Cilium burst
  # ceiling alone and pack densely. A configured floor renders as zero for an
  # unentitled account, while nil drops the field when the region has no floor.
  defp configured_egress_guaranteed_mbps(%Regions{provisioner_config: %{egress_guaranteed_mbps: mbps}})
       when is_integer(mbps) and mbps > 0, do: mbps

  defp configured_egress_guaranteed_mbps(_region), do: nil

  # Whether the region's shared gateway runs host-network (directly on the
  # bare-metal box NIC) rather than as an LB-fronted controller. Drives the
  # customer- and peer-plane host-network signals on the KuraInstance.
  defp gateway_host_network?(%Regions{provisioner_config: %{gateway: :host_network}}), do: true
  defp gateway_host_network?(_region), do: false

  defp apply_manifests(manifests, region) do
    manifests
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce_while(:ok, fn manifest, :ok ->
      case client_apply(manifest, region) do
        {:ok, _} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp interpolate_host(template, handle, %{cluster_id: cluster_id}) do
    template
    |> String.replace("{account_handle}", handle)
    |> String.replace("{cluster_id}", cluster_id)
  end

  defp dns_handle(handle), do: String.downcase(handle)

  defp client_apply(manifest, region), do: Client.apply(manifest, kubernetes_client_opts(region))

  defp client_get_kura_instance(namespace, name, region, opts \\ []) do
    Client.get_kura_instance(namespace, name, Keyword.merge(kubernetes_client_opts(region), opts))
  end

  defp client_delete_kura_instance(namespace, name, region) do
    Client.delete_kura_instance(namespace, name, kubernetes_client_opts(region))
  end

  defp kubernetes_client_opts(%Regions{provisioner_config: %{kubernetes_client: opts}}), do: opts
  defp kubernetes_client_opts(_), do: []
end
