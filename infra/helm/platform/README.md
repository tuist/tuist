# Tuist Platform Helm Chart

Platform-level Helm umbrella chart installed **once per Kubernetes cluster** that hosts the Tuist-managed deployment. It bundles the infrastructure that our per-app chart (`infra/helm/tuist/`) assumes is already running.

## What's in it

| Component | Purpose |
|---|---|
| `cert-manager` | TLS certificate issuance via Let's Encrypt + Cloudflare DNS-01 |
| `ingress-nginx` | Ingress controller backed by a cloud LoadBalancer |
| `grpc-ingress-nginx` | Ingress controller (`nginx-grpc` class) for in-cluster gRPC backends, such as the Once events listener. Keeps upstream keepalive on, which the main controller turns off for its HTTP backends, so no `Connection` header reaches strict HTTP/2 servers |
| `kura-*-ingress-nginx` | Regional Kura gateways on host-network DaemonSets or shared cloud LoadBalancers |
| `external-dns` | Sync Ingress / Service hostnames into Cloudflare DNS |
| `external-secrets` | Pull secrets from external stores (1Password, SOPS, etc.) into the cluster |
| `metrics-server` | Resource metrics API (`pods.metrics.k8s.io`) consumed by HPAs and `kubectl top` |
| `ClusterIssuer` | Shared Let's Encrypt issuer wired to Cloudflare DNS-01 |
| `CiliumEgressGatewayPolicy` | Optional stable outbound source IP for hosted Tuist server traffic |
| `kuraGatewayNetworkPolicy` | Lets a region's host-network Kura gateways reach Kura pods on its other boxes |
| `kuraEgressFence` | Deny-only Cilium policy that keeps Kura pods from the API server, metadata, off-cluster private addresses, optionally node ports other than the peer port and NodePorts (`nodeAddresses.restrict`), and from every pod except DNS, the Tuist server, the OTLP receiver, the Pulse frontend and their own peers |
| `clusterPortsHostPolicy` | Cilium host policy that drops VXLAN (8472/udp), cilium-health (4240/tcp), Hubble (4244/tcp), the kubelet (10250/tcp), ingress-nginx health/metrics (10254/tcp), the Cilium agent, Hubble, operator and Envoy metrics (9962-9965/tcp) and node-exporter (9100/tcp) from sources outside the cluster |
| `ipv4OptionsTcpDrop` | Host-network DaemonSet that drops incoming IPv4 TCP packets carrying IP options (CVE-2026-98432) in a nftables table of its own; rack nodes get it from `infra/helm/rack-cache-gateways` |
| `disableMultipathTCP` | Managed-only DaemonSet that sets `net.mptcp.enabled = 0` in every Linux node's host network namespace and persists it in `/etc/sysctl.d`. Listeners opened before it ran stay MPTCP until their process restarts; rack nodes get it from `infra/helm/rack-cache-gateways` |
| `ktlsGuard` | Managed-only DaemonSet that refuses `setsockopt(SOL_TCP, TCP_ULP)` host-wide with an fmod_ret BPF program on `security_socket_setsockopt`, so nothing can attach kernel TLS (CVE-2026-145930). Deleting it detaches the program; rack nodes get it from `infra/helm/rack-cache-gateways`. See `infra/ktls-guard` |

## Workload etcd maintenance

The Tuist staging, canary and production overlays enable `kube-system/etcd-defrag`.
At minute 17 each hour it checks cluster health and defragments a member only
above 60% of quota with at least 256 MiB free inside its database. It processes
followers first, waits 15 seconds between operations and stops on failure.
Kubernetes already compacts revision history. The job neither compacts nor
clears alarms. It mounts only the kubeadm CA certificate and healthcheck client
pair on a control-plane node. Treat the client key as privileged etcd access.

Roll out in order: staging, canary, production. For each environment:

1. Install monitoring and enable the platform overlay before changing the quota.
   Check the first scheduled Job logs for three healthy endpoints and a skip or
   successful defrag per endpoint. Verify the [alerts](../k8s-monitoring/alerts.md#etcd-backend-quota-and-maintenance).
2. Follow the [control-plane rollout checks](../../k8s/clusters/README.md#resizing-the-control-plane).
   Check for an active Job and avoid overlapping maintenance with replacement.
   Land `etcdLargeQuota: true` for **one cluster only**. Flux starts replacing
   control-plane machines on merge. Reverting also replaces machines and can
   trigger NOSPACE if any backend is already above 2 GiB.
3. Wait for three healthy voters reporting 4294967296 bytes each, a stable
   leader and successful sandbox scheduling before proceeding. Rerun
   `k8s:install-platform` to switch the Job's trigger to the new quota. Until
   the installer sees three upgraded members it uses the lower 2 GiB baseline.

## Bootstrap

```bash
# 1. Create the target namespace.
kubectl create namespace platform

# 2. Create the Cloudflare API token Secret out-of-band. The token must have
#    Zone.DNS:Edit scope on the managed zone(s). Never commit this value.
kubectl -n platform create secret generic cloudflare-api-token \
  --from-literal=api-token="$CLOUDFLARE_API_TOKEN"

# 3. Install the platform through the managed-cluster task. It reconciles the
# cert-manager custom resource definitions before Helm renders the ClusterIssuer.
mise -C infra run k8s:install-platform "$KUBECONFIG" tuist-<environment>
```

Other clouds can plug in by adding a `values-<provider>.yaml` overlay that
sets the provider-specific LoadBalancer annotations + any LB-specific
ingress-nginx config. The production `values-tuist.yaml` overlay also enables
three Kura-specific ingress-nginx aliases (`kura-eu-west`, `kura-us-east`,
`kura-us-west`) so cache artifact traffic has dedicated regional gateways
instead of sharing the main Tuist web ingress dataplane.

Those gateways are host-network DaemonSets, one nginx per cache box. A region
running more than one box also needs `kuraGatewayNetworkPolicy.enabled`, or a
gateway can only serve the Kura pods that happen to share its box and answers
504 for the rest. See `templates/kura-gateway-network-policy.yaml`.

A rack's gateway (`kura-ber1-runners`) is configured in this chart's values but
deployed by `infra/helm/rack-cache-gateways`, which `k8s:install-platform`
installs after this release, from the same values, without waiting on it. This
release is waited on, and a DaemonSet with a pod on a dark rack node never
reads as ready.

`k8s:install-platform` also loads `values-<cluster-name>.yaml` when present.
Use that cluster overlay for static environment configuration such as stable
egress IPs and managed-cluster LoadBalancer locations.

## REAPI request metadata

Kura's regional and runner ingress controllers, and the dedicated gRPC controller
used by cold activation, set `ignore-invalid-headers: "false"`. Nginx's default
otherwise strips the standard dotted header
`build.bazel.remote.execution.v2.requestmetadata-bin`: cache RPCs still succeed,
but Kura cannot attribute them to Mix/Bazel builds and skips their signed cache
analytics. The shared Kura configuration keeps this consistent across regions
and runner gateways. The unrelated main web ingress retains its existing header
handling; cache authorization and webhook signature checks are unchanged.

The fix takes effect through the normal platform Helm deployment and nginx
configuration reload, not a Kura runtime restart. After deployment, use fresh
cache traffic with a known project and invocation ID to verify signed
`reapi_cache_events` reach ClickHouse with the expected client kind. The
`kura_analytics_events_total_total` counter's `skipped_no_bazel_metadata` result
is shared by missing/unsupported REAPI metadata, including Mix; it must not be
interpreted as a Mix-only counter. Forwarding success alone does not prove that
the producer retained request attribution. Previously skipped events are not
backfilled, and missing observations must not be replaced by fabricated zeros.

`infra/kura-controller/controllers/reapi_metadata_ingress_test.go` checks every
platform values overlay and reproduces the failure through a real HTTP/2 nginx
`grpc_pass` proxy. Set `TUIST_TEST_NGINX` to a local nginx binary to include the
transport regression; the values checks do not require nginx.

## Origin certificate keys

The ConfigMap `platform/origin-certificate-keys` sets the key type of every
Let's Encrypt Certificate in the cluster (issuer name starting with
`letsencrypt`). Without it, they keep cert-manager's default RSA-2048 (Let's
Encrypt YR1/YR2). With `mode: ecdsa-p384` they move to P-384 keys, which Let's
Encrypt signs from its P-384 YE1/YE2 intermediates. A MutatingAdmissionPolicy
that this chart always installs reads the ConfigMap, so ingress-shim's
Certificates and chart-rendered ones switch together. No chart renders or reads
the ConfigMap, so switching and reverting need no deploy, and a deploy leaves
the mode alone. A Certificate that chooses its own key type (the Kura wildcard,
ECDSA P-256) or is listed in the ConfigMap's space-separated `exclude` is left
alone. P-384 is not post-quantum; it raises the chain to the NSA's interim CNSA
level and the grade of
[ismywebsitepostquantum](https://ismywebsitepostquantum.vercel.app).

Rollout, one cluster at a time (staging, then canary, then production), each a
cluster write:

```sh
kubectl -n platform create configmap origin-certificate-keys --from-literal=exclude="<ns>/<name> ..."   # optional, before the switch
mise -C infra run k8s:origin-certificate-keys <kubeconfig> set ecdsa-p384
```

`set` writes the mode and rewrites every existing Certificate through the
policy; each reissues within seconds to minutes. `k8s:install-platform` runs the
same rewrite after every upgrade. Check with `mise -C infra run
k8s:origin-certificate-keys <kubeconfig> status` (Certificates only; it reads no
Secrets) and `openssl s_client -connect <host>:443 -servername <host>` on a
DNS-only host such as registry-staging.tuist.dev.

Revert, also without a deploy:

```sh
mise -C infra run k8s:origin-certificate-keys <kubeconfig> set rsa-2048
```

Every switched Certificate reissues as RSA-2048 with `rotationPolicy: Always`.
Do not delete the ConfigMap (or add a switched Certificate to `exclude`) while
it says `ecdsa-p384`: ingress-shim resets the key fields of its Certificates to
cert-manager's default (RSA, rotation `Never`), and cert-manager then refuses to
renew a Secret holding an ECDSA key ("User intervention required"). `set
rsa-2048` recovers that too. Once `status` shows every Certificate Ready on RSA,
the ConfigMap can be deleted without another reissue. Break-glass for a faulty
policy: `kubectl delete mutatingadmissionpolicybinding
tuist-origin-certificate-keys` (the next deploy restores it).

Rehearsed on k3s v1.36.7 with cert-manager v1.16.2 and Pebble: `set ecdsa-p384`
took 1 s and every switched Certificate served P-384 within 12 s; a deploy and
an ingress-shim resync reissued nothing; `set rsa-2048` had every Certificate on
RSA within 12 s and survived a later deploy; the stranded case recovered in
13 s; deleting the ConfigMap afterwards reissued nothing.

On staging (2026-12-05): `set ecdsa-p384` returned in 8 s and its four
Let's Encrypt Certificates served P-384 leaves from YE1/YE2 within 91 s (new
DNS-01 authorizations); `set rsa-2048` had them back on RSA in 17 s and the
second `set ecdsa-p384` took 19 s, because Let's Encrypt reuses
authorizations for 30 days. Each flip is a new certificate for every name, and
Let's Encrypt allows five per exact set of names a week, so do not rehearse
more than once per environment a week.

## Local validation

```bash
helm dependency update infra/helm/platform
helm template platform infra/helm/platform | kubectl apply --dry-run=client -f -
helm lint infra/helm/platform
```

## Stable Server Egress

Server pods use a Cilium egress gateway so customer-facing outbound traffic
leaves from a stable environment-specific address. These addresses are Hetzner
Floating IPs in the `tuist-workloads` project.

| Cluster | Namespace | Egress IP | HCloud resource | Host configurer | Status |
|---|---|---|---|---|---|
| `tuist-staging` | `tuist-staging` | `78.47.186.71` | Floating IP `tuist-staging-server-egress` | Enabled | Active and verified |
| `tuist-canary` | `tuist-canary` | `78.47.174.50` | Floating IP `tuist-canary-server-egress` | Enabled | Active and verified |
| `tuist` | `tuist` | `116.202.0.10` | Floating IP `tuist-production-server-egress` | Enabled | Active and verified |

When enabled, a `values-<cluster-name>.yaml` overlay renders:

- `CiliumEgressGatewayPolicy/tuist-server-stable-egress`, which selects server
  pods in the configured namespace and SNATs public-internet traffic to the
  configured egress IP via the node carrying the **active** label
  `tuist.dev/stable-egress-gateway=server`.
- `DaemonSet/kube-system/tuist-server-stable-egress-host-configurer`, which runs
  on every candidate node and keeps the Floating IP + source route prepared on
  its `eth0`. Hetzner routes the address only to the active cloud server.
- When `failoverController.enabled`, the
  `Deployment/kube-system/stable-egress-controller` (see
  [`infra/stable-egress-controller/`](../../stable-egress-controller/)).

### HA failover (no single point of failure)

The gateway runs **active/standby across a dedicated ≥2-node egress pool**, with
automatic failover — no manual steps and no SPOF:

- **Candidate pool:** the `md-egress` pool (`cluster-production.yaml`,
  `replicas: 2`) self-applies `tuist.dev/stable-egress-candidate=server` via the
  ClusterClass `workerNodeLabels` variable. kubelet sets it at registration, so
  it survives MachineHealthCheck remediation (CAPI's metadata-label sync would
  not — it only passes node-role/node-restriction/node.cluster prefixes).
- **Election + IP:** the stable-egress controller (leader-elected, 2 replicas)
  keeps the Hetzner Floating IP (Cloud API) **and** the active
  `tuist.dev/stable-egress-gateway` label on one node. It **adopts** whatever
  node already holds the active label as long as that node is Ready — even one
  outside the candidate pool — so it never disturbs a working gateway (enabling
  the controller, or any steady state, moves nothing: no blip). Only when there
  is no healthy active node does it fail over to a Ready `md-egress` candidate,
  moving the IP + label together (~30–60s: node-NotReady detection + reassign;
  faster on deletion).
- **Preparation:** the host-configurer runs on every candidate and reports
  Ready only after the outbound address is attached. The controller excludes
  unprepared candidates from election.
- **Datapath:** once the Floating IP is assigned, the controller applies the
  active label and Cilium re-selects the already-prepared gateway.

Why Cilium alone isn't enough: our Cilium 1.18 OSS egress gateway selects a
gateway node by lexical order with no health-based failover (cilium/cilium#30157
— HA is Enterprise), and it has no concept of the Hetzner Floating IP, which
must be reassigned via the Cloud API. The controller owns both.

### Reserved egress set (stable customer allowlist)

Customers allowlist a **fixed, reserved set** of egress IPs, not a single one,
so migrating the active address never forces an allowlist change on their side
(allowlist changes are slow, high-friction enterprise operations). The
controller's `egressIpAllowlist` lists the set's CIDRs and **fails closed** if
the active Floating IP falls outside it — egress can only ever originate from a
documented, allowlisted address.

The prod set is `tuist-production-server-egress` + `-2` (two reserved Floating
IPs in the `tuist-workloads` project: `116.202.0.10` active + `116.202.4.195`
spare). Two is enough because it's active/standby — only one IP is ever live;
the spare exists so the active can be migrated (Hetzner reclaim, region change)
without a customer allowlist change. To grow the set, reserve more Floating IPs
and add their `/32`s to **both** `egressIpAllowlist` (here) and the customer
network guide (`server/priv/docs/en/guides/server/network.md`) *before* they are
used.

#### Why a set of `/32`s, not a single CIDR

A contiguous block customers could allowlist as one line isn't available on
Hetzner Cloud: `hcloud floating-ip create` has no range/subnet parameter —
addresses come from Hetzner's pools, scattered. The alternatives, none of which
fit today:

- **Hetzner Robot** can order contiguous subnets (`/29`…`/24`) — but only for
  *dedicated* servers, not the Cloud nodes the egress pool runs on.
- **BYOIP** (own a PI `/24` + announce via BGP) — fully portable, the gold
  standard, but a real project (IPv4 `/24` acquisition + ASN + BGP). Only worth
  it if a stable egress *range* becomes a hard enterprise-sales requirement.
- **IPv6** Cloud Floating IPs are a `/64` (a real range) — but customer
  allowlists are virtually always IPv4.

So the set of `/32`s is the right shape here; BYOIP is the someday-if-needed path.

> Background: a 2026-06-14 production outage traced to this binding being a
> single hand-labelled general worker. It got remediated; neither the label nor
> the Floating IP migrated, so all server egress black-holed and the server
> crash-looped on its first outbound call. The HA pool + controller remove both
> the SPOF and the manual runbook.

### Manual failover (fallback)

Only needed if the controller is disabled or unavailable mid-incident:

```bash
export KUBECONFIG=~/.kube/tuist-production.yaml
export FLOATING_IP_NAME=tuist-production-server-egress
export NEW_NODE=<a-ready-md-egress-node>

# Move the cloud route in Hetzner, then the active label; the host-configurer
# follows the label and Cilium re-selects within ~1s.
hcloud floating-ip assign "$FLOATING_IP_NAME" "$NEW_NODE"
kubectl label node "$NEW_NODE" tuist.dev/stable-egress-gateway=server --overwrite

# Verify from any server pod (should print the configured egress IP).
kubectl -n tuist exec deploy/tuist-tuist-server -- curl -fsS https://api.ipify.org
```

## Notes

- The main ingress-nginx LoadBalancer is annotated for Hetzner Cloud (Nuremberg region) by default. Managed Tuist cluster overlays pin it explicitly to `fsn1`, matching the general worker pools; regional Kura LoadBalancers are pinned separately.
- Production Kura ingress controllers are shared per region. Their LoadBalancers are placed in `fsn1`, `ash`, and `hil` and their pods are pinned to the matching Kura node pools.
- external-dns is scoped by `txtOwnerId: tuist-platform` — one cluster, one TXT prefix. Run it with `policy: sync` only if you're happy with it deleting DNS records that aren't tracked by any Ingress.
- cert-manager custom resource definitions are reconciled by `k8s:install-platform` before the Helm release. A direct Helm install is supported only after another tool has applied those definitions.

## Runner Kura gateway

Each rack site runs its own runner Kura gateway
(`kura-<site>-runners-ingress-nginx`). It reuses the shared Kura streaming configuration and
terminates TLS for per-account private hostnames. Its listeners bind the host
interfaces; HTTP and gRPC access is restricted by each Ingress's source allowlist.
It does not trust forwarded headers, PROXY protocol or real-IP rewriting.
The controller publishes private A records through DNSEndpoint; ingress status
publication stays disabled so external-dns cannot substitute public node IPs.
The managed certificate issuer uses DNS-01, which works with private A records.

See [runner migration and verification](../../kura-controller/private-runner-rollouts.md).

The Tuist chart's managed gateway policy explicitly allows the backend hop from
Cilium host and remote-node identities to TCP 4000 on private gateway-labelled Kura pods.
The runner CIDR allowlist remains at nginx and on legacy NodePorts. A healthy DNS
gateway remains selected across primary handoffs, including cross-host ones.
