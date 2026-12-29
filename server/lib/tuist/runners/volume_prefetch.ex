defmodule Tuist.Runners.VolumePrefetch do
  @moduledoc """
  Which custom cache-volume HEADs a runner host should download before a job for
  them lands on it.

  The host asks here as the host itself, never through a guest: the answer names
  saved HEADs of every account on the fleet, which a guest running a customer's
  job must never see. A macOS host authenticates with a token for its own
  per-machine `tart-kubelet-<machine>` ServiceAccount, whose name is its Node's,
  so it can only ask about its own fleet. A Linux host's cache agent uses the
  agent ServiceAccount every Linux Node shares, which can already download any
  HEAD by its use, and names its Node as in its other requests.

  The list names the saved HEADs of the platform's custom volumes that jobs used
  on the Node's peers (`CacheVolumes.prefetch_heads/4`): first the volumes runs
  keep reusing and have left idle, so the account's next working day starts
  warm, then the volumes used in the last day. A Node gets only the repositories
  `VolumePlacement` places on it, weighted by the cache capacity each peer
  advertises, and dispatch leaves a repository's young jobs to its holders while
  one has an idle runner (`VolumeAffinities`). Peers are the Nodes of a macOS
  host class, or every Node of a Linux fleet, whose job shapes share its Nodes.
  Hosts download these into free space, making room only by evicting copies
  of lineages the list leaves out, and take those copies first under pressure.
  """
  alias Tuist.Environment
  alias Tuist.Kubernetes.Client, as: K8sClient
  alias Tuist.Runners.CacheVolumes
  alias Tuist.Runners.Catalog
  alias Tuist.Runners.VolumeAffinities
  alias Tuist.Runners.WorkflowJobs

  @host_service_account_prefix "tart-kubelet-"

  @doc """
  The Node a runner host's ServiceAccount identifies, or `:error` for any other
  ServiceAccount.
  """
  def node_for_service_account(namespace, name) when is_binary(namespace) and is_binary(name) do
    with true <- namespace == Environment.runner_host_identity_namespace(),
         @host_service_account_prefix <> node_name when node_name != "" <- name do
      {:ok, node_name}
    else
      _ -> :error
    end
  end

  def node_for_service_account(_namespace, _name), do: :error

  @image_lookback_days 7
  @image_limit 3

  @doc """
  The HEADs `node_name` should hold, most wanted first, each with the reason it
  is listed for. Empty for a Node that is not in a fleet of `platform`
  (`:macos` or `:linux`).

  A Linux Node's list starts with the job images its fleet's image pools ran
  most in the last #{@image_lookback_days} days, at most #{@image_limit}
  (`kind: "image"`), which the host keeps pulled and pinned while it has room:
  an image pool's Pod runs one job's image, and its pull is most of a cold
  start.
  """
  def for_node(node_name, platform) when platform in [:macos, :linux] do
    with {:ok, node} <- K8sClient.get_node(node_name),
         labels when is_map(labels) <- get_in(node, ["metadata", "labels"]),
         fleet when is_binary(fleet) <- labels[VolumeAffinities.fleet_label(platform)],
         [_ | _] = pools <- fleet_pools(fleet, platform),
         {:ok, peers} <- peers(node, fleet, platform),
         true <- Map.has_key?(peers, node_name) do
      images(pools) ++
        CacheVolumes.prefetch_heads(Atom.to_string(platform), Map.keys(peers), DateTime.utc_now(),
          node: node_name,
          weights: weights(peers)
        )
    else
      _ -> []
    end
  end

  defp images(pools) do
    case Enum.filter(pools, &Catalog.image_pool?/1) do
      [] ->
        []

      image_pools ->
        since = DateTime.add(DateTime.utc_now(), -@image_lookback_days, :day)

        for image <- WorkflowJobs.recent_images(image_pools, since, @image_limit),
            do: %{kind: "image", image: image, reason: "recent"}
    end
  end

  # The Node's fleet label is its CAPI fleet on macOS (`tuist.dev/fleet`, for
  # example `tuist-tuist-runners-fleet`, shared by every SKU group in it) and its
  # CAPI node pool on Linux (`node.cluster.x-k8s.io/pool`, for example
  # `runners-linux`). It is a fleet of a platform when a RunnerPool of that
  # platform has it as its `fleetSelector`, the same match the scheduler makes.
  # Returns those RunnerPools' names.
  defp fleet_pools(fleet, platform) do
    case K8sClient.list_runner_pools(Environment.runners_namespace()) do
      {:ok, pools} ->
        for pool <- pools,
            name = get_in(pool, ["metadata", "name"]),
            is_binary(name),
            get_in(pool, ["spec", "fleetSelector"]) == fleet,
            Catalog.fleet_platform(name) == platform,
            do: name

      {:error, _reason} ->
        []
    end
  end

  # The Nodes of a Linux fleet, or those of a macOS fleet in the same host class as
  # `node`, itself included. SKU groups of one fleet share its label, and the Node carries nothing naming
  # its group, but each class advertises its own capacity (an M2-L 8 CPU and
  # 14 GiB, an M4-XL 12 CPU and 28 GiB), which decides which jobs land on it.
  defp peers(node, fleet, platform) do
    class = node_class(node)

    case K8sClient.list_nodes("#{VolumeAffinities.fleet_label(platform)}=#{fleet}") do
      {:ok, %{"items" => items}} ->
        peers =
          for peer <- items,
              platform == :linux or node_class(peer) == class,
              name = get_in(peer, ["metadata", "name"]),
              is_binary(name),
              into: %{},
              do: {name, peer |> get_in(["metadata", "labels"]) |> capacity_gib()}

        {:ok, peers}

      _ ->
        :error
    end
  end

  # A Node holds repositories in proportion to the cache capacity it advertises.
  # While any peer advertises none, every peer weighs the same.
  defp weights(peers) do
    if Enum.all?(peers, fn {_name, gib} -> is_integer(gib) and gib > 0 end),
      do: peers,
      else: Map.new(peers, fn {name, _gib} -> {name, 1} end)
  end

  defp capacity_gib(labels) do
    case VolumeAffinities.cache_volumes_from_node_labels(labels) do
      %{capacity_bytes: bytes} when is_integer(bytes) -> div(bytes, 1024 * 1024 * 1024)
      _ -> nil
    end
  end

  defp node_class(node) do
    {get_in(node, ["status", "capacity", "cpu"]), get_in(node, ["status", "capacity", "memory"])}
  end
end
