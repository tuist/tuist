defmodule Tuist.Kura.Mesh do
  @moduledoc """
  Signs the node certificates that let a customer's self-hosted Kura nodes join
  the account's mutually-authenticated mesh.

  The per-account peer CA is owned by the Kura controller (the `kura-<handle>-peer-ca`
  secret it maintains for an account whose managed instances run with `mesh`
  enabled). Enrollment reads that CA and signs the self-hosted node's CSR with
  it, so the node's leaf is trusted by the account's managed pods (which verify
  against the same CA) and vice versa.

  Node enrollment is the onboarding primitive: a node boots with only its
  tenant-scoped credential, the control-plane URL, and its own URL. It generates
  a keypair locally (the private key never leaves the customer's infrastructure),
  sends a CSR, and gets back its signed certificate, the account CA, the
  `tenant_id`, and the current peer list.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountCacheEndpoint
  alias Tuist.Environment
  alias Tuist.Kubernetes.Client
  alias Tuist.Kura
  alias Tuist.Kura.Identity
  alias Tuist.Kura.Regions
  alias Tuist.Kura.Server
  alias Tuist.Repo
  alias Tuist.URL
  alias X509.Certificate.Extension

  @kura_namespace "kura"
  # Mesh heartbeat cadence the control plane advertises back to enrolled
  # nodes. Independent from the registration heartbeat: registration advertises
  # the node's client-facing endpoint (public plane), the mesh heartbeat proves
  # mesh-membership liveness (peer plane).
  @mesh_heartbeat_interval_seconds 60
  # How long an enrolled node may go without a mesh heartbeat (an enrollment
  # also counts as proof of life) before it is withheld from the mesh. This is
  # the mesh's entire safety margin: the moment a peer is withheld, every
  # node's next heartbeat drops it from the dynamic view and its queued
  # replication messages are dropped immediately, so the window stays many
  # missed heartbeats wide to keep a blip from costing a full backfill
  # on recovery.
  @stale_peer_after_minutes 30
  # There is no CRL/OCSP in Kura's peer verifier, so a node is revoked by no
  # longer re-signing its CSR and letting the leaf expire: the leaf lifetime is
  # the revocation latency. Nodes re-enroll on each boot today, so the leaf is
  # sized for an operational restart cadence; it can be shortened once nodes
  # support zero-downtime in-process rotation.
  @leaf_validity_days 30
  @leaf_renew_after_seconds 1_296_000

  def mesh_heartbeat_interval_seconds, do: @mesh_heartbeat_interval_seconds
  def stale_peer_after_minutes, do: @stale_peer_after_minutes

  @doc """
  Reads the account's controller-managed peer CA (the `kura-<handle>-peer-ca`
  secret the Kura controller maintains once the account has a managed instance
  running with `mesh` enabled). Returns `{:ok, %{certificate_pem, private_key_pem}}`,
  or `{:error, :ca_unavailable}` when there is no shared CA yet for a self-hosted
  node to join.
  """
  def read_account_peer_ca(%Account{} = account) do
    with {:ok, opts} <- account_cluster_opts(account),
         {:ok, %{"data" => data}} when is_map(data) <- Client.get(peer_ca_secret_path(account), opts: opts),
         {:ok, cert_pem} <- decode_pem(data["ca.pem"]),
         {:ok, key_pem} <- decode_pem(data["ca-key.pem"]) do
      {:ok, %{certificate_pem: cert_pem, private_key_pem: key_pem}}
    else
      _ -> {:error, :ca_unavailable}
    end
  end

  defp account_cluster_opts(%Account{} = account) do
    account.id
    |> Kura.server_regions_for_account()
    |> Enum.find_value({:error, :ca_unavailable}, fn region_id ->
      case Regions.get(region_id) do
        %Regions{provisioner_config: config} -> {:ok, Map.get(config, :kubernetes_client, [])}
        _ -> nil
      end
    end)
  end

  defp peer_ca_secret_path(%Account{} = account) do
    "/api/v1/namespaces/#{@kura_namespace}/secrets/kura-#{Identity.tenant_id(account)}-peer-ca"
  end

  defp decode_pem(value) when is_binary(value), do: Base.decode64(value)
  defp decode_pem(_), do: :error

  @doc """
  Enrolls a node from its CSR, returning the signed certificate, the account CA,
  the `tenant_id`, the peer list, and when to renew. The node URL is registered
  as a self-hosted endpoint so the node joins the account's mesh and CLI cache
  resolution.
  """
  def enroll_node(%Account{} = account, %{csr: csr_pem, node_url: node_url}) do
    with {:ok, host} <- node_host(node_url),
         {:ok, certificate} <- sign_node_certificate(account, csr_pem, [host]) do
      register_node_endpoint(account, node_url)

      {:ok,
       %{
         tenant_id: Identity.tenant_id(account),
         account_handle: account.name,
         account_aliases: Identity.handles(account),
         endpoint_redirects: Identity.endpoint_redirects(account),
         certificate_pem: certificate.certificate_pem,
         ca_certificate_pem: certificate.ca_certificate_pem,
         not_after: certificate.not_after,
         renew_after_seconds: @leaf_renew_after_seconds,
         peers: mesh_peers(account, exclude: node_url),
         # Split out so the node can seed only platform-stable endpoints into
         # its static peer config; volatile (self-hosted) membership flows
         # exclusively through the heartbeat channel, so removals propagate
         # without a restart.
         managed_peers: managed_peer_urls(account)
       }}
    end
  end

  @doc """
  Signs a node CSR with the account CA. The certificate's SAN is set from
  `allowed_hosts` (the issuer controls it), not from the CSR, so a node cannot
  request a certificate for a host it does not own.
  """
  def sign_node_certificate(%Account{} = account, csr_pem, [primary_host | _] = allowed_hosts) do
    with {:ok, ca} <- read_account_peer_ca(account),
         {:ok, csr} <- parse_csr(csr_pem),
         :ok <- validate_csr(csr) do
      ca_certificate = X509.Certificate.from_pem!(ca.certificate_pem)
      ca_key = X509.PrivateKey.from_pem!(ca.private_key_pem)

      certificate =
        X509.Certificate.new(
          X509.CSR.public_key(csr),
          "/CN=#{primary_host}",
          ca_certificate,
          ca_key,
          template: :server,
          validity: @leaf_validity_days,
          extensions: [
            subject_alt_name: Extension.subject_alt_name(allowed_hosts)
          ]
        )

      {:ok,
       %{
         certificate_pem: X509.Certificate.to_pem(certificate),
         ca_certificate_pem: ca.certificate_pem,
         not_after: days_from_now(@leaf_validity_days)
       }}
    end
  end

  @doc """
  Peer node URLs in the account's mesh: the account's enrolled self-hosted nodes
  plus the public peer endpoint of each managed region the account runs in.

  Returning the managed endpoints seeds the self-hosted node to dial the managed
  mesh (the self-hosted->managed replication leg); the reverse leg is the
  controller injecting the self-hosted URLs into managed pods' `KURA_PEERS` (see
  `Tuist.Kura.Provisioner.KubernetesController`).
  """
  def mesh_peers(%Account{} = account, opts \\ []) do
    exclude = Keyword.get(opts, :exclude)

    (self_hosted_peer_urls(account) ++ managed_peer_urls(account))
    |> Enum.uniq()
    |> Enum.reject(&(&1 == exclude))
  end

  @doc """
  The account's enrolled self-hosted node peer URLs. These are the nodes' own
  `KURA_NODE_URL`s (recorded at enrollment), used both as mesh peers and as the
  external peers the managed pods dial back.
  """
  def self_hosted_peer_urls(%Account{} = account) do
    Repo.all(
      from(e in AccountCacheEndpoint,
        where:
          e.account_id == ^account.id and e.technology == :kura_self_hosted_peer and
            is_nil(e.deactivated_at),
        order_by: e.url,
        select: e.url
      )
    )
  end

  @doc """
  Keeps the self-hosted peer URLs that the account's managed pods may dial.

  A node chooses its own `node_url` at enrollment, and the managed pods run
  inside Tuist's network, so on Tuist-hosted deployments a URL naming a
  loopback, link-local, private, or cluster-internal host would make them send
  requests into that network (TUIST-X8-06). Such a URL stays a peer of the
  account's other self-hosted nodes, which share the customer's network, but is
  not handed to the managed pods. On a self-hosted Tuist deployment the whole
  mesh runs on the operator's network, so every URL is kept.

  Only `https` URLs are kept: a managed pod then sends no request bytes until
  the peer completes mTLS with a leaf from the account's CA, which no service
  outside the account's mesh holds, and its peer client never follows redirects.
  That is what bounds a public name that resolves to a private address, since
  this check reads the URL without DNS. The rest rejects every URL that the
  pods' URL parser (WHATWG rules: percent-decoding, IDNA, `\\` as a separator,
  IPv4 shorthands) or their resolver (`ndots:2` cluster search domains) could
  read differently from Elixir's.
  """
  def dialable_from_managed(peer_urls) when is_list(peer_urls) do
    if Environment.tuist_hosted?() do
      Enum.filter(peer_urls, &dialable_from_managed?/1)
    else
      peer_urls
    end
  end

  # Names that resolve only inside a cluster or a local network: Kubernetes
  # service and pod names (`.svc`, `.pod`, `.cluster`, `.cluster.local`, also
  # reached through the search domains) and the special-use domains.
  @internal_host_suffixes ~w(.localhost .local .internal .svc .pod .cluster .arpa)

  defp dialable_from_managed?(url) do
    with true <- Regex.match?(~r/\A[\x21-\x7e]+\z/, url) and not String.contains?(url, ["\\", "%"]),
         %URI{scheme: "https", userinfo: nil, host: host} when is_binary(host) and host != "" <- URI.parse(url) do
      host = host |> String.downcase() |> String.trim_trailing(".")

      case :inet.parse_strict_address(String.to_charlist(host)) do
        {:ok, ip} -> URL.public_ip?(ip)
        {:error, _} -> public_host_name?(host)
      end
    else
      _ -> false
    end
  end

  defp public_host_name?(host) do
    labels = String.split(host, ".")

    # The pods resolve with `ndots:2`, so a name with fewer than two dots
    # (`redis`, `kubernetes.default`) is looked up in the cluster's search
    # domains first. A name ending in a number is read as an IPv4 address
    # (`127.1`, `0x7f.0.0.1`) by the URL parser the pods use.
    Regex.match?(~r/\A[a-z0-9.-]+\z/, host) and length(labels) >= 3 and
      Enum.all?(labels, &(&1 != "")) and not numeric_label?(List.last(labels)) and
      not String.ends_with?(host, @internal_host_suffixes)
  end

  defp numeric_label?(label), do: Regex.match?(~r/^(\d+|0x[0-9a-f]*)$/, label)

  defp managed_peer_urls(%Account{} = account) do
    account.id
    |> Kura.server_regions_for_account()
    |> Enum.map(fn region_id ->
      case Regions.get(region_id) do
        %Regions{} = region -> Regions.peer_public_url(Identity.tenant_id(account), region)
        _ -> nil
      end
    end)
    |> Enum.reject(&is_nil/1)
  end

  @doc """
  The replication roles of the account's managed pods, published beside the
  peer list in the mesh view (kura/docs/replication-design.md §2.2): one
  `%{url, region, gateway}` per pod of every managed mesh region, `url` being
  the pod's internal peer URL exactly as the kura-controller renders its
  `KURA_NODE_URL`, `region` the region the instance runs in.

  Read entirely from `kura_servers.peer_roles`, which `Tuist.Kura.Reconciler`
  refreshes from each `KuraInstance` on the loop that already observes it.
  This is deliberately not a live cluster read: `/_internal/kura/mesh/peers`
  is polled by every managed pod at heartbeat cadence, and reading each
  region's apiserver from it made one slow regional cluster able to push the
  response past a node's own request deadline — in every account with a
  server in that region. The roles only move when the controller moves one,
  so a tick of staleness buys a Postgres-only request path. They are also an
  optimisation over the local lowest-URL rule a node applies when no role
  names a peer it can see, so lag costs a late role move and never a stalled
  region.

  Managed regions only: they are where the server knows something the nodes
  do not (which pod is the primary, from the `KuraInstance` status the
  controller publishes). An enrolled self-hosted node derives its own role
  from the same lowest-URL rule it would be published, so publishing it adds
  nothing.
  """
  def peer_roles(%Account{} = account) do
    account.id
    |> Kura.mesh_servers_for_account()
    |> Enum.flat_map(&server_peer_roles/1)
  end

  # The mesh/retired filter is applied on read as well as on write: a region
  # that leaves the mesh, or is retired, must stop being published without
  # waiting for a reconciler tick to blank the rows it left behind.
  defp server_peer_roles(%Server{region: region_id, peer_roles: roles}) when is_list(roles) do
    with %Regions{} = region <- Regions.get(region_id),
         true <- Regions.mesh?(region) and not Regions.retired?(region) do
      Enum.flat_map(roles, &published_role(&1, region.id))
    else
      _ -> []
    end
  end

  defp server_peer_roles(%Server{}), do: []

  defp published_role(%{"url" => url} = role, region_id) when is_binary(url) and url != "" do
    [%{url: url, region: region_id, gateway: role["gateway"] == true}]
  end

  defp published_role(_role, _region_id), do: []

  @doc """
  Every account's nodes replicate by pulling (kura/docs/replication-design.md
  §5.2): the per-account flip is over and the push path is gone from the
  runtime. Still published in the mesh view because a self-hosted node on a
  pre-removal release reads it to decide whether to keep pushing, and the
  answer for one that can pull is always yes.
  """
  def replication_pull?(%Account{}), do: true

  @doc """
  Records a mesh heartbeat from an enrolled self-hosted node: refreshes the
  liveness marker (`updated_at`) of the node's peer row, but only while the
  row is active. Returns the node's mesh view — whether it is currently a
  member and the current peer list, so heartbeats double as the peer-refresh
  channel (otherwise peers only refresh at certificate renewal).

  A deactivated, purged, or never-enrolled node is told `mesh_member: false`
  and recovers by re-enrolling — enrollment is the only path that creates or
  restores membership, and a recovery re-enrollment is the node's signal to
  backfill the data it missed while out of the mesh.

  The membership check and the marker bump are a single statement so a
  concurrent sweep or purge cannot be overwritten (or answered for) between a
  read and a write.
  """
  def heartbeat_node(%Account{} = account, node_url) when is_binary(node_url) do
    {count, _} =
      Repo.update_all(
        from(e in AccountCacheEndpoint,
          where:
            e.account_id == ^account.id and e.technology == :kura_self_hosted_peer and
              e.url == ^node_url and is_nil(e.deactivated_at)
        ),
        set: [updated_at: now()]
      )

    %{mesh_member: count > 0, peers: mesh_peers(account, exclude: node_url)}
  end

  @doc """
  Sweeps self-hosted peers that stopped sending mesh heartbeats. Peers whose
  liveness marker is older than the staleness window are deactivated —
  withheld from the mesh but kept, so a recovery re-enrollment from the
  returning node reactivates the row in place. Rows deactivated for longer
  than the peer-certificate lifetime are deleted: the node's leaf can no
  longer be valid, so rejoining requires re-enrollment (which recreates the
  row) anyway.

  Returns `%{deactivated: endpoints, purged: endpoints}`.

  Both statements re-check their predicate atomically (single
  `UPDATE`/`DELETE` with `RETURNING`), so a heartbeat or enrollment landing
  concurrently is never overwritten by a stale read.

  Deactivation cascades on its own: the peer disappears from enrollment and
  heartbeat responses, so every node's next heartbeat drops it from the
  dynamic peer set and its queued outbox messages are pruned after the grace
  window.
  """
  def sweep_stale_self_hosted_peers(opts \\ []) do
    stale_after_minutes = Keyword.get(opts, :stale_after_minutes, @stale_peer_after_minutes)
    now = now()
    cutoff = DateTime.add(now, -stale_after_minutes * 60, :second)

    {_count, deactivated} =
      Repo.update_all(
        from(e in AccountCacheEndpoint,
          where:
            e.technology == :kura_self_hosted_peer and is_nil(e.deactivated_at) and
              e.updated_at < ^cutoff,
          select: e
        ),
        set: [deactivated_at: now]
      )

    purge_cutoff = DateTime.add(now, -@leaf_validity_days * 24 * 60 * 60, :second)

    {_count, purged} =
      Repo.delete_all(
        from(e in AccountCacheEndpoint,
          where: e.technology == :kura_self_hosted_peer and e.deactivated_at < ^purge_cutoff,
          select: e
        )
      )

    %{deactivated: deactivated || [], purged: purged || []}
  end

  # The enrolled node's internal peer URL, recorded only for mesh discovery.
  # It is never a client-facing cache endpoint (that is the node's advertised
  # HTTP URL, reported via registration heartbeats), so it is stored under the
  # `kura_self_hosted_peer` technology and excluded from CLI endpoint lookup.
  # Re-enrollment bumps `updated_at` (the row's liveness marker for the stale
  # sweep) and reactivates a row deactivated while the node was away.
  defp register_node_endpoint(%Account{} = account, node_url) do
    %AccountCacheEndpoint{}
    |> AccountCacheEndpoint.create_changeset(%{
      account_id: account.id,
      url: node_url,
      technology: :kura_self_hosted_peer
    })
    |> Repo.insert(
      on_conflict: [set: [updated_at: now(), deactivated_at: nil]],
      conflict_target: [:account_id, :technology, :url]
    )
  end

  defp parse_csr(csr_pem) when is_binary(csr_pem) do
    case X509.CSR.from_pem(csr_pem) do
      {:ok, csr} -> {:ok, csr}
      {:error, _reason} -> {:error, :invalid_csr}
    end
  end

  defp parse_csr(_csr_pem), do: {:error, :invalid_csr}

  defp validate_csr(csr) do
    if X509.CSR.valid?(csr), do: :ok, else: {:error, :invalid_csr}
  end

  defp node_host(node_url) when is_binary(node_url) do
    case URI.parse(node_url) do
      %URI{scheme: scheme, host: host}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        {:ok, host}

      _ ->
        {:error, :invalid_node_url}
    end
  end

  defp node_host(_node_url), do: {:error, :invalid_node_url}

  defp days_from_now(days) do
    DateTime.utc_now()
    |> DateTime.add(days * 24 * 60 * 60, :second)
    |> DateTime.truncate(:second)
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
