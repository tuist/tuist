# Cluster API Provider

- OVH runner public egress is opt-in through `capi.ovhRunnerEgress`. Keep
  Machine-UID address reservations until policy withdrawal and confirmed host
  cleanup, before deleting SSH credentials or requesting reinstall. Remove and
  reload kubelet's egress dependency before stopping the egress service; an
  explicit stop otherwise propagates through `Requires` and stops kubelet.
  Never move an existing cache vRack NIC automatically. Managed staging/canary
  enable activation; production activation requires advance allowlisting,
  confirmed block attachment and a drained, verified cutover;
  preserve private-cache enrollment during public-egress cleanup. Block inventory,
  staging qualification limits and rollout/rollback steps are in
  [OVH runner egress](docs/ovh-runner-egress.md).

- OVH private vRack reconciliation is additive on the Ready path, scoped by the
  environment ConfigMap and cache taint or explicit Kata Machine `spec.vRackID`.
  Public egress enrollment alone does not opt a runner into private peer routes.
  Persist address reservations across Machine deletion, preserve main-table
  unreachable guards for existing Machines,
  retire owned guards only after authoritative Machine removal, and advertise
  private topology only after every participant installs the same membership.
  See [managed private networking](../kura-controller/private-network-provisioning.md).

- Vultr private networks are declared by `capi.vultrPrivateNetwork` and reconciled
  by `controllers/linux/vultr_private_network.go`. Retain provider IDs and create
  and attachment intent in controller-owned state across Machine deletion;
  uncertain POSTs must not be blindly retried. Share successful provider inventory
  reads for at most one minute across host reconciles. Render provider-specific
  root/MTU/probe options explicitly, without rewriting another provider's script.
  Attach/configure only qualified regions without a
  restart, and attest every peer on its current boot before publication. Chicago
  and Santiago have passed physical host-pair private-path and replication checks;
  Santiago's checks used controller-converged routes on two enrolled hosts.
  Revalidate new hosts and retain the qualification limits in the guide below.
  Require reciprocal `canonicalPeers`
  for every qualified regional pair before provider calls. Resolve approvals to
  retained VPC IDs through read-only inventory checks after local routes converge.
  Missing remote state must never provision that region or block local attachment
  and route repair; preserve the last published policy and report the error.
  Never install private host routes across regional VPCs. `cmd/vultr-vpc`
  remains the empty-network bootstrap/planner. See
  [Vultr private networking](../kura-controller/vultr-private-networking.md).

Cluster API infrastructure provider that joins Scaleway and OVH nodes as
workers into the existing caph/Hetzner clusters, surfaced through
CAPI's standard Machine/MachineDeployment shape. It manages these
machine kinds:

- `ScalewayAppleSiliconMachine` — Mac minis (Tart), SSH-bootstrapped
  with tart-cri/tart-kubelet.
- `RackAppleSiliconMachine`: Mac minis **we own**, in a rack we
  operate (the alder colo programme). Same host bootstrap and drift
  loop as the Scaleway kind; each `RackHost` in the cluster's own
  inventory keeps one, rather than a vendor API supplying hosts, and
  its reboot is a PDU outlet. See "Rack-owned hosts" below.
- `RackLinuxMachine`: x86 Linux machines **we own** in the same rack (the
  alder edge, services and storage nodes), one per `RackLinuxHost`, which the
  operator creates with its CAPI Machine, joined over their own tailnet address with a kubeadm
  `system:node` identity and kept converged. See "Rack-owned Linux hosts"
  below.
- `OVHDedicatedMachine` — OVHcloud bare metal (including eu-west, us-east, us-west,
  and ap-southeast cache regions, and the Gravelines Linux runner pool); adopts a
  pre-prepped box and reinstalls it (wipe) back to the pool on release.

All bootstrap with an operator-minted kubelet identity + SSH self-join,
then wait for `Node.Ready`. The Linux kinds share the
`controllers/linux` package and bind that identity to `system:node`, which
reads every Secret, since the Node authorizer scopes only
`system:node:<name>` users; `macosFleet.linuxNodeCertificates` moves the OVH
and Vultr kubelets onto kubeadm certificate identities and drops the
operator's `bind` on `system:node` (see
[Linux node certificates](docs/linux-node-certificates.md));
Apple Silicon uses the `tart-kubelet` role, with a short-lived token the host
rotates (`credentials.EnsureTartKubeletIdentity`) and node-scoped grants the
node access controller (`controllers/macos/node_access_controller.go`) keeps:
see "Node access" in [`infra/tart-kubelet`](../tart-kubelet/AGENTS.md). A
macOS host's token lives `--node-credential-ttl` (7 days). A host whose Node
has been NotReady or Unknown with no heartbeat for half that gets a fresh
kubeconfig through the drift push, at most once per half lifetime
(`controllers/macos/credential_repush.go`), so one cut off longer than its
token rejoins once it is reachable again. A host config push, which restarts
tart-kubelet, waits while the host's Ready Node carries
`tuist.dev/staging-pull=true` (a runner image or base pull ahead of a
release), for at most 90 minutes per host (`controllers/macos/staging_hold.go`):
on release 0.86.5 a deploy's restarts cancelled every rack host's pull of a
new base, and the release staged an hour late. The chart's admission
policy holds a host to its own Node's labels, taints and Pods; the real-API
test is `controllers/macos/node_scope_envtest_test.go` (needs helm and
`KUBEBUILDER_ASSETS`, skips without). The sections below detail the
Apple Silicon kind.

Scaleway Elastic Metal support (`ScalewayElasticMetalMachine`, its template
and the `kura-scw-fr-par` runner-cache pool) was removed in November 2026;
Scaleway remains only for Apple Silicon. Helm does not delete installed CRDs,
so once a provider without that controller is deployed to an environment,
delete them there by hand (cluster-admin, as in "Renaming a machine kind"
below, including the CAPI core restart):
`kubectl delete crd scalewayelasticmetalmachines.infrastructure.cluster.x-k8s.io scalewayelasticmetalmachinetemplates.infrastructure.cluster.x-k8s.io`.

`VultrMachine` manages the Chicago and Santiago bare-metal cache fleets. It
adopts preordered hosts and performs the disk conversion the provider installer
cannot express, followed by the shared self-join. Its Ready path also reconciles
qualified private networks. See `docs/vultr-baremetal-support.md` and the Vultr
private-network guide above.

## The operator's own credentials

The operator holds Secrets and ServiceAccounts only in its release namespace
(`<name>-credentials` Role), and its manager caches them there only, so a
Secret this provider reads or writes lives in `--secrets-namespace`; one placed
anywhere else is unreadable by design. In the namespaces macOS Pods run in
(the runner and sandbox namespaces, `<name>-macos-pod-refs`) it holds `get` on
Secrets and ConfigMaps and `create` on ServiceAccount tokens, because RBAC lets
the node access controller write a per-node pod-refs Role only with what the
operator holds there; a macOS Pod in any other namespace gets no grant. In
kube-system it may create and delete `bootstrap-token-*` Secrets and read
nothing. RBAC cannot scope a binding by name or subject, so
`<name>-identity-writes` (a ValidatingAdmissionPolicy in
`capi-scaleway-applesilicon.yaml`) admits only `tart-kubelet-<machine>`
ClusterRoleBindings of the tart-kubelet role or `system:node` to the one
ServiceAccount of that name in the release namespace, and only RoleBindings of
a Role to one `tart-kubelet-<node>` ServiceAccount there; with `bind` on
`system:node`, a RoleBinding of it would otherwise read any namespace's
Secrets. Unless macOS Pods run in the release namespace, it also admits tokens there
(TokenRequests and legacy token Secrets) only for `tart-kubelet-*`
ServiceAccounts. That is defense in depth, not a boundary: the operator still
reads every Secret in the release namespace, and can create a
`tart-kubelet-*` ServiceAccount, bind it a Role that mints tokens, and mint
another account's token through it. Before this, a
cluster-wide Secret rule let the operator read every Secret, the 1Password
service account token included. `controllers/shared/operator_rbac_envtest_test.go`
checks the boundary and `controllers/macos/node_scope_envtest_test.go` the node
access grants under it, both against a real API server (needs helm and
`KUBEBUILDER_ASSETS`).

## CRDs

| Kind | Purpose |
|---|---|
| `ScalewayAppleSiliconMachine` | One Mac mini. Has the Scaleway server type, zone, OS, per-host pod CIDR, fleet name (ties Machines on the same fleet to one shared SSH key), and kubelet version. SSH and bootstrap material are operator-managed — no Secret refs in the spec. |
| `ScalewayAppleSiliconMachineTemplate` | Template MachineDeployments / MachineSets clone from. |
| `RackAppleSiliconMachine` | One Mac mini we own as a node: the RackHost it is (`host`), sizing and fleet. Its RackHost keeps it and the Machine that owns it. |
| `RackHost` | One physical Mac mini in a rack we operate: serial, dial address, the subnet routers that address is dialled through, rack/shelf/U, PDU outlet, node sizing, parked, the env it is lent to (`lendTo`). Status carries its outlet's state and draw, and how far a lend has got (`lease`). Its controller keeps the host's Machine. Nothing running on the host reads it. |
| `RackHostLease` | A rack host another env lends this cluster, in the borrowing cluster and named after the host. The lending operator writes the spec (the phase it asks for, the host's address, pinned host key and sizing, the key it authorized, its answer to a site request); this cluster's operator writes the status (its key, its Node, the drift bookkeeping for the runtime it pushes, the power cycle or macOS update it asks the lender for). See "A host lent to another env". |
| `RackPDU` | One switched PDU in a rack we operate, rendered from the site definition in `infra/rack-switch-fleet`: model, the MAC its address is reserved against, address, chain, `managedBy`, the outlets' startup state. Its controller adopts the card and owns its credentials, certificate pin and egress Service. Status carries every outlet's state and meter reading. See "RackPDU" below. |
| `RackATS` | One automatic transfer switch (EATS16N) in a rack we operate, rendered from the site definition: model, MAC, address, `managedBy`, `preferredSource`. Its controller adopts the card like a RackPDU's, keeps the preferred source, and every minute records which source powers the load and each source's state in status, metrics and events. See "RackATS" below. |
| `RackSite` | A rack site as a whole, rendered from its site definition and named after the site: its contracted power as dated steps and its power budget. Its controller keeps the step in effect in status and in `capt_racksite_contracted_power_watts`, and taints the Mac minis of a chain or site over budget so they start no new runner VM. See "RackSite" below. |
| `RackLinuxMachine` | One rack Linux node, created by the operator with its CAPI Machine under its host's name: the host it is, the name it joined under, its converge state. |
| `RackLinuxHost` | One x86 Linux machine we own, named after its SMBIOS UUID: its hostname, role, site, the tailnet tags its install joins it with, its node labels and taints, whether it is powered on (`online`), the reinstall it asks for (`reinstallGeneration`), its AMT and, for an edge, its way out on its first boot (`edge`). Status carries its provisioning state, boot MAC, hardware, current tailnet device, a published install, power and AMT's state. |
| `RackLinuxCandidate` | A machine whose install stick found no install published for it, from what it announced to a rack boot server: SMBIOS UUID (its name), serial, product, NICs, its TPM's endorsement key, the `bootMAC` to declare (its i226-LM), the edge that heard it, the host that declares it, if any, and the last announcement that conflicted with the first. The boot servers write it and the operator marks it. |
| `OVHDedicatedMachine` (+ `…Template`) | One OVHcloud US bare-metal server (the us-east / us-west / ap-southeast cache regions and the Gravelines runner pool): adopts a pre-prepped box by displayName prefix, `fleetName`, `nodeTaints`. Reinstall-on-release. |
| `TuistCluster` | Cluster-level stub (CAPI core requires it for the parent Cluster to validate). Sets `Status.Ready=true` once it exists. Shared by all machine kinds. |
| `FailoverIP` | One vendor failover/additional IP kept routed to a healthy box of a Kura bare-metal pool, draining off a box whose peer demux is rolling. Cluster-scoped, not a CAPI machine kind. |

API group: `infrastructure.cluster.x-k8s.io/v1alpha1`. Short names:
`samm`, `sammt`, `sasc`, `rasm`, `rh`, `rhl`, `rpdu`, `rats`, `rsite`, `rlm`, `rlmt`, `rlh`.

Every kind above is generated from the annotated types in
[`api/v1alpha1/`](api/v1alpha1/) by
`mise run capi-scaleway-applesilicon:generate`, which also writes
`zz_generated.deepcopy.go` and stamps the `cluster.x-k8s.io/v1beta1` contract
label CAPI core discovers providers by. Schema, printer columns, and the status
subresource all come from `+kubebuilder:` markers, so a manifest edited by hand
is reverted by the next run. The `generated` job in
[`capi-provider-scaleway-applesilicon-image.yml`](../../.github/workflows/capi-provider-scaleway-applesilicon-image.yml)
re-runs the task and fails on a diff.

## Architecture

```
 K8s API server                                  (control plane)
       │
       │ ScalewayAppleSiliconMachine CR
       ▼
 ┌──────────────────────────────────────────────┐
 │ capi-scaleway-applesilicon manager           │
 │   ├── ScalewayAppleSiliconMachineReconciler  │
 │   │   ├── 1. Stage: Adopting                 │
 │   │   │      scaleway.AdoptFromPool(...)     │
 │   │   │      → ProviderID, IP, sudo password │
 │   │   ├── 2. Stage: Bootstrapping            │
 │   │   │      bootstrap.Run(SSH, Tart, kubelet,│
 │   │   │      tart-cri, launchd, ...)         │
 │   │   └── 3. Stage: Ready                    │
 │   │          poll Node object until Ready    │
 │   └── TuistClusterReconciler  │
 │         └── stub: Status.Ready=true          │
 └──────────┬───────────────────────────────────┘
            │ HTTPS (Scaleway SDK)         │ SSH (per-machine SSH key)
            ▼                              ▼
       Scaleway API                  Mac mini host
                                       (kubelet + tart-cri)
                                              │
                                              │ kubelet self-registers
                                              ▼
                                     K8s API server (Node)
```

The MachineReconciler is idempotent at every stage: re-running on a
partially-bootstrapped host completes the missing steps without
redoing finished ones. Failures requeue with backoff; only terminal
errors (Scaleway 400s, validation failures) set
`Status.FailureReason`.

Beyond first bootstrap, a drift loop re-pushes host config to already-Ready
hosts when the operator's `bootstrap.HostConfigHash` differs from the
Machine's `Status.HostConfigHash`. That hash is a fleet-wide fingerprint over
everything the operator pushes — the rendered install scripts plus the
embedded binaries (tart-kubelet, the Tart release, tailscale, node_exporter, tuist-log-shipper) — computed once at
startup from operator-image + fleet-config inputs with every per-host field
zeroed. So shipping a new operator image with a changed script, fleet CIDR/tag,
or re-baked binary rolls to existing hosts on the next reconcile, not only on a
tart-kubelet binary change. The re-push is zero-downtime (running Tart VMs
survive `UpdateTartKubelet`).

The hash is an unkeyed SHA-256 stamped on Machine status, which the read-only
`view` tier can read, so its material (`hostConfigMaterial`) must never carry a
credential. Every credential (sudo password, SSH key, kubeconfig, Tailscale
auth key and state, runner registration token) is a `PerHost` field and is
stripped; a credential added to the fleet-wide part of `Config` would need a
keyed digest instead. A renderer that rejects its input is folded in as that
input, never as error text.

Terminal-failed CRs are excluded from the drift loop, but the exclusion
expires. It lifts on either a new `HostConfigHash` (compared against
`Status.FailedHostConfigHash`, not the last-applied one — a broken config never
becomes the applied one) or `--tartkubelet-terminal-retry-after` elapsing since
`Status.LastUpdateFailureTime` (default 30m). The cooldown exists because the
hash exit only covers a host that REJECTED the config, while most terminal
failures are a host the operator could not reach (`dial tcp ...:22: i/o
timeout`). Those used to stay terminal indefinitely — Ready, schedulable, still
running jobs — pinned to whatever config was last pushed, so a fleet-wide fix
could roll and silently miss them. A persistently-broken config still backs off
to one attempt budget per cooldown rather than per reconcile, so the retry cap
keeps doing its job.

The drift re-push dials the mini's **public IP first, then falls back to the
tailnet**. Once a runner mini starts booting Tart VMs its Internet Sharing /
vmnet setup filters inbound `:22` on the public interface, so a public-IP dial
times out and the fleet's roll wedges — while the same host stays reachable on
the tailnet (that's the path its metrics are scraped over). So when the public
handshake never completes (empty fingerprint = a pure connect failure, distinct
from a mid-session error), `UpdateTartKubelet` retries over the mini's
egress-Service DNS (`egressHost`, port 22 added to
`reconcileTailscaleEgressService`), which routes through the ProxyGroup — this
needs `tcp:22` in the `tag:tuist-k8s-<env>` → `tag:tuist-macmini-<env>` grant
(`infra/tailscale/acls.json`, mirrored to the admin console). The fallback sets
`SkipTailscaleInstall`: `installTailscale` stops tailscaled to swap its binary,
which over a tailnet-transported session would drop the tunnel mid-update and
strand the mini off the tailnet — so a tailnet-transported roll can't update
Tailscale itself (rare; needs the public path or re-provisioning). Public-first
means fresh/idle minis (public open, egress Service maybe not yet rewritten by
the operator) never touch the tailnet path, and by the time a mini's public
path is filtered its egress Service has long existed. cfg.IP is a pure dial
target on the update path (HostConfigHash strips it), so the fallback re-points
it without changing what's pushed; the whole transport is controller-side only,
so `HostConfigHash` is unchanged and an already-terminal CR only retries once
its cooldown elapses (or `Status.FailureReason` is cleared by hand).

Both legs are bounded. The reconcile context has no deadline, so an unbounded
push holds that Machine's reconcile until the operator restarts, and the host
silently keeps its old config. `DialAuth` gives the handshake 30s after the
TCP connect (`ClientConfig.Timeout` covers only the connect, and launchd
accepts `:22` before sshd runs, so a wedged host completes TCP and never sends
a banner). That failure leaves no fingerprint, so it falls back to the tailnet
like a connect failure. `UpdateTartKubelet` gives the whole update 15 minutes
and closes the client when it lapses, since session setup and uploads do not
watch the context. On 2026-10-14 one production mini sat on its pre-update
config for 1h45 behind a reconcile that never returned, until the leader was
restarted.

### Host observability

Two agents ride the operator image onto every mini, both installed by
`macos-host-bootstrap` and both re-pushed by the drift loop (their bytes are in
`HostConfigHash`, so forgetting to thread one through `UpdateTartKubelet` makes
it silently skip on every roll — which is exactly what happened to
`node_exporter` once).

They travel in opposite directions, and the asymmetry is not a preference:

- **`node_exporter`** is *pulled*. `alloy-metrics` dials `:9100` through the
  Tailscale operator's egress ProxyGroup. It binds the tailnet IP specifically
  so it is never exposed on the mini's public interface.
- **`tuist-log-shipper`** ([`infra/macos-log-shipper`](../macos-log-shipper))
  is *pushed*. A file has no scrapeable surface, and nothing in the cluster can
  tail one on a macOS host: a Pod on a macOS Node is a Tart VM, so a
  DaemonSet-shaped collector sees a guest filesystem, not the host's. It tails
  `/var/log/tart-kubelet.log` — the launchd sink for everything the reconciler,
  node agent and volume manager log — and POSTs to the in-cluster Alloy
  receiver's `loki.source.api` over the tailnet, so no Pulse ingest credential
  is distributed to the fleet. Its lines land in Pulse's `opentelemetry_logs`
  with `job=tuist-macos-tart-kubelet` in `resource_attributes`; see
  [`infra/macos-log-shipper/AGENTS.md`](../macos-log-shipper/AGENTS.md#querying).

Both are gated on Tailscale being wired, for mirrored reasons: without a
tailnet, the pull agent would have to listen somewhere public, and the push
agent has no route to its target at all.

### SSH ingress guard

Both dial paths land on the same listener, so both fail together. A Scaleway
Mac mini's public interface is internet-facing and its `:22` absorbs continuous
SSH brute-force traffic; several hundred half-open connections from scanner
ranges sit in `SYN_RCVD`, past `SOMAXCONN`, and the kernel drops every new SYN.
launchd (not sshd) owns that socket and binds it to `*:22`, so an exhausted
backlog blocks the tailnet fallback exactly as hard as the public path. That is
how a host stops accepting config pushes on every path at once and drifts on a
stale tart-kubelet until someone consoles in over VNC.

`installSSHIngressGuard` (bootstrap + drift, right after `installTailscale`)
drops inbound `:22` at the pf edge from everything except the tailnet
(`100.64.0.0/10`), loopback, `--ssh-ingress-allow-cidrs`, and the live session's
own source address. Notes:

- It runs *after* Tailscale so it never narrows `:22` before the fallback path
  exists, and it no-ops entirely when Tailscale isn't wired: without a second
  path, a wrong allow list strands the host behind VNC.
- The rules live in the `com.apple/tuist.sshguard` sub-anchor, the same trick
  `renderVMNATScript` uses. A top-level `anchor` appended to `/etc/pf.conf` is
  only read on a full ruleset load (i.e. at boot), so on a running host
  `pfctl -a` would populate an anchor nothing evaluates while the drift update
  stamped `HostConfigHash` as converged: the guard would report shipped and
  filter nothing until a reboot. The stock pf.conf already carries
  `anchor "com.apple/*"`, so a sub-anchor under it is live the moment it is
  written. Nothing here edits `/etc/pf.conf`, and a test asserts that.
  `dev.tuist.pfctl-sshguard` re-loads the anchor file at boot and every 60s, so
  the rules survive a reboot or an external flush with no SSH round trip.
- Loopback must stay open or `renderSSHReachabilityScript`'s `127.0.0.1:22`
  probe reads as a permanent wedge and reloads ssh every minute.
- Tart VMs keep `:22` to the internet and nothing on the host. A VM's egress
  arrives inbound on the vmnet bridge with its `192.168.64.x` source before it
  is NAT'd out, so the catch-all block would drop every SSH a customer workload
  makes, and the VM range gets its own pass. Two blocks sit above that pass:
  one for a sibling VM (`<vm_ssh_sources>`) and one for every host address
  (`self`). Blocking the bridge address alone is not enough. A VM that dials
  the host's en0, LAN or tailnet address is delivered to the same `*:22`
  listener, so a workload could flood the backlog the guard exists to protect.
  This was reproduced from a runner VM on `ber1-proto-01` on 2026-09-24.
- Use static `self`, never `(self)`. xnu's pf has no interface groups, so the
  dynamic form resolves to an empty table: it loads cleanly and blocks nothing
  (also verified on `ber1-proto-01`). pfctl expands static `self` to the host's
  current addresses on every load, and the re-arm reloads every 60s, so an
  address the host gains is covered within a minute. The re-arm must keep
  reloading even when the anchor file is unchanged.
- Every pass rule carries `flags any`. On a fresh host `installVMEgressFirewall`
  enables pf under the bootstrap's own session, so that session has no state
  when the guard loads, and under pf's default `flags S/SA` its next packet
  hits the block. macOS pf tracks a connection it picks up mid-stream with the
  maximum window scale, so the adopted session is not throttled.
- Folding the live session's source into the table makes the guard
  self-correcting: if the operator's egress address changes and the configured
  list goes stale, the public dial is dropped, the drift loop falls back to the
  tailnet, and that push rewrites the table with the new address. It is not
  durable, though: every push replaces the previous session's source, so
  anything that must keep working when the host has lost its tailnet identity
  belongs in the configured list.
- A rack host's list is the fleet's plus its RackHost `spec.sshIngressAllowCIDRs`:
  the address each subnet router in front of it forwards from on the host's
  side, which for alder is each edge's own address on the machines segment. A
  router forwards with SNAT (the default on Linux, the only mode on macOS), so
  the host sees the router, not the operator. A rented mini that drops off the
  tailnet can still be dialled on its public address because the operator's
  egress is in the fleet list; a rack mini has no public address, so without
  the router in its list it is reachable only from its console. That is what
  stranded the alder prototype on 2026-09-18 (see "Rack-owned hosts").
- Put the operator's SSH egress in `--ssh-ingress-allow-cidrs` to keep the
  public path usable, since a tailnet-transported roll can't update Tailscale
  itself (`SkipTailscaleInstall`, above).
- The host-side backlog drain alone can't fix this. It clears a queue the flood
  refills within seconds, which is why hosts stayed wedged for weeks with the
  watchdog installed and firing.

Three auxiliary controllers run alongside it:

- **OrphanReclaimer** (`controllers/orphan_reclaimer.go`) — a
  leader-gated periodic sweep that returns Scaleway hosts which were
  claimed by the controller but whose CR is gone (a legacy CR that
  skipped release, a force-delete that bypassed the finalizer, a crash
  mid-claim) back to the adopt pool, so a strand can't silently drain
  the pool and keep billing under Apple's 24h floor. The per-Machine
  delete path only covers what reaches it; the sweep is the convergent
  backstop. A host is left untouched unless it is certainly
  ours-but-unowned — not in the pool, not mid-adoption, and named after
  no live CR (the claim renames a pool host to its CR's name, so a live
  CR name is the authoritative "owned" signal). Active reclaim is gated
  on a claim-name prefix; report-only otherwise. Exports the
  `scaleway_orphan_servers` gauge. Enabled by
  `macosFleet.orphanReclaim.poolPrefix`, which also serves as the
  delete path's pool-prefix fallback for legacy CRs.
- **NodeIdentitySweep** (`controllers/shared/node_identity_gc.go`): a
  leader-gated sweep for the `tart-kubelet-<machine>` identities every kind
  mints (ServiceAccount, long-lived token, ClusterRoleBinding to tart-kubelet
  or `system:node`) whose machine, RackHostLease and Node are all gone. Each
  kind's delete path revokes its identity only while the finalizer runs, so a
  stripped finalizer or a removed CRD left valid tokens behind (staging's
  Elastic Metal `kura-fleet-*`, production's pre-MachineDeployment
  `macos-fleet-0/-1`). It exports `capt_orphaned_node_identities` and revokes
  them only with `macosFleet.nodeIdentitySweep.revoke`.
- **FleetSpreadReconciler** (`controllers/fleetspread_controller.go`) —
  re-rolls a target Deployment when the Ready Mac mini set changes so
  Pods spread across newly-joined hosts.

### VM egress guard

A Tart guest runs customer code. It may reach the internet and its cache
carve-outs, and nothing else: not the host's listeners on any of its addresses
(Screen Sharing, ARD, mDNSResponder, tart-kubelet, node_exporter, Tailscale's
`100.100.100.100`), not the networks the host sits on, not link-local.

- The `tuist.runners` anchor's rules are `out` rules on the `192.168.64.x`
  source. They do not filter: pf filters translated packets, and the host
  NATs that source to its own address on every leg (`renderVMNATScript`,
  InternetSharing). A guest's packet carries its own source only while it
  arrives `in` on the vmnet bridge, so the filter lives there, in the
  `com.apple/tuist.vmguard` sub-anchor, with the same re-arm as the SSH guard
  (`dev.tuist.pfctl-vmguard`, every 60s, static `self`).
- DNS and DHCP to the vmnet gateway pass. Every host address is dropped
  next, ahead of the carve-outs, since a carve-out range can hold one (the
  host's PN address). Then the carve-outs, `tuist.runners`'s turned inbound,
  and a drop for every other private range (RFC 1918, `100.64.0.0/10`,
  link-local, multicast). The PN carve-out covers 443 as well as the
  NodePorts: the fr-par runner cache is a private gateway whose HTTPS
  hostname resolves to a PN address.
- The cluster's node ports (8472/udp Cilium VXLAN, 51871/udp Cilium
  WireGuard, 4240/tcp cilium-health, 10250/tcp kubelet) are dropped to every
  destination, public ones included.
  A rack guest leaves through the rack's public address, which is also the
  storage node's cluster InternalIP, so every Cilium node takes its packets
  for that node's (`remote-node`). Cilium trusts the identity in a VXLAN
  header from a node address. A guest sending from 51871 to a node's 51871
  would take the edge's masquerade mapping for that pair, and the node's
  WireGuard replies to the storage node would reach the guest.
- The host's own connections to a guest (the metrics forwarder, VNC relays)
  get state from an outbound pass, or the guest's reply would hit the drop.
- IPv6 is keyed on the vmnet bridges (`bridge100`-`bridge103`; `bridge0` is
  Thunderbolt Bridge), since pf cannot tell a guest's ULA or link-local source
  from the host's own. DNS to the host passes: the guest's first resolver is
  the host's link-local address.
- The SSH guard drops a guest's `:22` to a private range itself, so the result
  does not depend on which sub-anchor pf evaluates first.
- InternetSharing's `com.apple.internet-sharing/network_isolation` anchor
  carries `pass quick on bridge100` between `192.168.64.0/24` addresses. No
  rule in the main ruleset references it once the boot-time `pfctl -f
  /etc/pf.conf` has run, so it does not override the guard today.
- `runners-staging-smoke.yml` with `vm_isolation` probes all of this from a
  staging runner VM.

## Rack-owned hosts

`RackAppleSiliconMachine` joins Mac minis we bought, in a rack we operate. It
is the Scaleway kind with the provider removed: same `bootstrap.Run`, same
`HostConfigHash` drift loop, same terminal-failure and cooldown rules, same
per-machine tailnet egress Service: all of which live in
`controllers/macos/hostagent.go` and are shared rather than copied, because
those rules are the ones this provider has repeatedly got wrong in ways that
stay invisible until a fleet has been running stale config for weeks.

### A host is its own Machine

Every other machine kind gets its hosts from a vendor API. Hardware we own has
none, so each box is a `RackHost`, rendered from `rackFleet.hosts`, carrying
the physical facts and the node's sizing (`spec.machine`). With
`--rackhost-fleet-name`, `--rackhost-cluster-name` and
`--rackhost-bootstrap-secret-name` set, the RackHost controller
(`rackhost_machine.go`) keeps a CAPI Machine and the `RackAppleSiliconMachine`
it owns for each host, named `<fleet>-<host>`, with the host as the Machine's
controller owner, and records the name in `status.machine`. A box upgrades in
place, so there is no MachineDeployment, template or pool: a change to
`spec.machine` reaches the host through the drift loop, and a deleted Machine
is made again for the same box.

The names keep the fleet's prefix because a Node is named after its machine,
and the Mac fleets' dashboards and alerts select a fleet by it: the PN VLAN
alert in `infra/helm/k8s-monitoring/alerts.md` excludes rack minis by
`-rack-fleet-`.

**The Machine carries the host's site** as `node.cluster.x-k8s.io/rack-site`
(`infrav1.RackSiteNodeLabel`), and so does a rack Linux host's. Cluster API
syncs labels in that domain from a Machine to its Node, kube-state-metrics
allowlists it, and the Racks dashboard reads a node's site from
`kube_node_labels` rather than from its name. A host with no `location.site`
gets no label.

**The fleet's MachineHealthCheck remediates through the host.** A check only
marks a Machine (`OwnerRemediated=False`); its owner remediates it. The
RackHost controller deletes a Machine so marked and makes a new one, which
bootstraps the host again. `cluster.x-k8s.io/skip-remediation` on the Machine
keeps the check off it.

**CAPI never drains or deletes these Nodes.** The cluster's control plane is
external, so CAPI core's Machine deletion skips both (its log reads `Skipping
deletion of Kubernetes Node associated with Machine as it is not allowed`,
`cause="no control plane members"`). The RackAppleSiliconMachine's delete path
deletes the Node, without a drain: cordon and drain a host's Node before
parking or retiring the host.

### A host lent to another env

A rack belongs to one env's operator: production's for alder. Staging and
canary run jobs on rack hardware by borrowing hosts, and a lent host is split
in two (runbook: "Lending a host to another env" in
[infra/rack-nodes/AGENTS.md](../rack-nodes/AGENTS.md)):

- **The site stays with the lender.** Its RackHost, Machine and
  RackAppleSiliconMachine, power and PDU outlet, MDM, OS updates, bootstrap
  from a reinstall, the edges and the host's authorized keys. There is still
  one controller per site.
- **The runner runtime is the borrower's.** tart-kubelet and its config, the
  VM egress firewall, cache volumes, Tailscale, the node identity and the Node.
  The borrowing operator pushes it with its own fleet config and drift loop,
  exactly as it does its rented minis, so a staging deploy that changes the
  runtime reaches a rack host in staging before production.

`RackHost.spec.lendTo` names the borrowing env. The two operators hand the host
over through a `RackHostLease` the lender writes into the borrowing cluster
(`rack_lend.go` is the lending side, `rackhostlease_controller.go` the
borrowing one). The lender records how far it got in `RackHost.status.lease`,
which outlives the Machine, so a Machine made again while the host is lent
picks the lend up rather than bootstrapping over it.

**Lending** runs Offered, Draining, Lent:

1. The lender creates the lease (`spec.phase: Offered`) with the host's
   address, serial, site, SSH user, edges (`sshIngressAllowCIDRs`), the host
   key it pinned and its sizing. Until the borrower accepts, the host keeps
   serving the lender, but the lender pushes nothing to it: no drift, and no
   bootstrap even for a new Machine, since the host may run the borrower's
   runtime already (lent by hand, or mid-handover). On 2026-10-20 a Machine
   replaced mid-handover bootstrapped ber1-runner-b01 with production's
   runtime and took it out of staging's cluster. So a new host is
   bootstrapped before it is lent.
2. The borrower accepts a host listed in its `--rack-lease-hosts` by minting a
   key of its own (`rack-lease-<host>-ssh`) and publishing the public half in
   `status.sshPublicKey`; any other host it refuses.
3. The lender cordons its Node and waits for its jobs to finish (a host is
   never handed over mid-job) and for its macOS sandboxes to leave the host
   (`bootstrap.SandboxState`: journals and `sbx-` VMs in tart-kubelet's
   store). The cordon makes the env's server archive them off the host. A
   journal names the Node that wrote it, and tart-kubelet under any other
   Node refuses every VM over it, as larch-runner-a05 did in staging on
   2026-12-03. Then it revokes the host's identity here, deletes its
   Node and its per-machine egress Service, and hands the runtime over
   (`bootstrap.HandOverRuntime`): it moves the host's runtime owner marker to
   the borrower and authorizes the borrower's key, then sets `spec.phase: Lent`
   with the key's fingerprint.
4. The borrower first drains the Node the host had in its cluster under the
   lender's name, if any (`spec.previousNodeName`: a host lent by hand). It
   does not wait for warm runners stranded there: polling for a job when that
   Node's tart-kubelet stopped reporting over ten minutes ago
   (`strandedRunners`). Their `vm-cleanup` finalizer waits for a tart-kubelet
   that is gone, and they had no job. It waits for a runner that had claimed
   one, which may still be running it in its VM, and says so. It then pushes
   its runtime with `bootstrap.UpdateTartKubelet` as a takeover
   (`PerHost.TakeOver`): its own node identity, Node name
   (`<rackFleet.name>-<host>`) and fleet label, its cache volume server,
   and a fresh tailnet login, which moves the host's device to the
   borrower's tags. Then it deletes the old Node and lets the stranded
   runners go, whose VMs the new tart-kubelet's orphan collector reaps.
   From then on its drift loop keeps the host converged, and
   `status.state` is Active. The lease's status is one write per
   reconcile, not the CAPI patch helper's separate one for
   conditions: a reconcile reading it between the two saw the host taken over
   with no runtime stamped and pushed it all again.

**Returning** (clearing `lendTo`) runs Returning, Released, Reclaimed. The
lender sets `spec.phase: Returning`; the borrower cordons its Node, waits for
its jobs and, on a host it ran its runtime on, for its macOS sandboxes to be
archived (`SandboxesOnHost`), revokes the identity, deletes the Node and
reports Released. Only
then does the lender take the runtime back: it removes the borrower's key and
moves the marker home, deletes the tailnet devices the host ran as in both
envs (each takeover logs it in as a new device, and the old one would keep
the name its next login wants, leaving it `<name>-1`, which no egress Service
addresses), marks the Machine not bootstrapped and deletes the lease. It then
holds the host (`AwaitingErase`, `EraseRequired`) until a reinstall
(`tuist.dev/os-reinstall`) started after the return has trusted the erased
host's new key, and only then does bootstrap push its own runtime as a
takeover (`eraseReturnedHost`). The borrower's key logs in as the SSH user,
who has passwordless sudo, and the return removes only the lease block from
`authorized_keys` while bootstrap rewrites only its own files, so anything the
borrower planted (another key, a launchd job, sshd or sudoers changes) would
otherwise run next to this env's node identity and jobs. The reinstall keeps
no tailnet state of a returned host. `tuist.dev/reclaim-without-erase=<why>`
on the RackHost skips the erase, logged with its reason, for a host whose
erase cannot run. A host taken back with `tuist.dev/reclaim-runtime` and no
lend on record is erased the same way. Lending and returning each log one line
(`rack host lent`, `rack host returned`) with the host, serial, borrower and
lease key fingerprint. The devices go through the
rack's tailnet API (`--rack-linux-tailscale-secret-name`); one it cannot
delete is named in a `TailnetCleanupFailed` event for a person and never holds
the return. A borrower
that stops listing the host releases it the same way, and the lender takes it
back. `tuist.dev/reclaim-runtime=true` on the RackHost takes it back without
the borrower, for one that is gone; whatever it ran on the host is lost.

**The two never push at once.** The host's runtime owner marker
(`/etc/tuist/runtime-owner`, `bootstrap.RuntimeOwnerPath`) is the fence: every
push from either operator claims it first (`--rack-env`, `PerHost.RuntimeOwner`)
and changes nothing on a host another env owns (`RuntimeOwnerError`, reported as
`RuntimeOwnedElsewhere`). Only the lender moves it, in the same step that
authorizes or revokes the borrower's key. A host with no marker is claimed by
the first push, which is how the fleet gets one. A bootstrap the fence refuses
(a lent host whose RackHost was made again, so no lend is on record) is never
escalated to a power cycle or a quarantine, since another env may be running
jobs on it: set `lendTo` back, or take it back with
`tuist.dev/reclaim-runtime=true`. While a host is lent the
lender pushes nothing to it but the lease key and what the borrower asks for
(below), and keeps the fleet's MachineHealthCheck off its Machine
(`cluster.x-k8s.io/skip-remediation`, marked `tuist.dev/lent-skip-remediation`).

**Credentials.** One per borrowing env, and no private material ever crosses
between clusters:

- The lender reaches the borrowing cluster with the borrowing chart's
  `rack-lender` ServiceAccount, which can do nothing but read and write
  RackHostLeases in that env's namespace. A person stores its kubeconfig once
  in the lender's vault; the lender's chart syncs it with the namespace
  (`rackFleet.borrowers`, as a hook, so no deploy waits on an item nobody has
  stored yet) and passes `--rack-lease-borrower=<env>=<secret>`. Until it
  syncs, or while the borrowing cluster cannot take a lease yet (not deployed
  with the kind), the hosts lent to that env stay as they are. The borrower,
  in turn, drains nothing before it has reached the host with its key
  (`bootstrap.Probe`), so a missing grant or route never takes a Node out of
  service for nothing.
- The borrower dials with its own per-lease key, of which the lender only
  ever sees the public half. Rotating it is deleting `rack-lease-<host>-ssh` in
  the borrowing cluster: the borrower mints a new one and waits, and the lender
  authorizes it on its next pass (`LeaseKeyRotated`). The lender's MDM fleet
  key and the account password never leave the lender.
- The node identity is minted by the borrower in its own cluster, as for any
  host it bootstraps, so lending takes no kubeconfig from anyone.

**Reaching the host.** The borrower dials the host's machines-segment address
through its own `rack-<host>` egress Service, through the rack's edges, like
the lender's first dial (see "The first dial"). That needs the borrowing
cluster's tcp:22 grant to the minis in `infra/tailscale/acls.json` and its
ProxyGroup to accept routes (`macminiEgress.proxyGroup.acceptRoutes` in
`infra/helm/tailscale-operator`). The grant covers every mini, so lending one
is a field; reaching :22 is not reaching the host, which authorizes only the
lent host's borrower's key. The edges SNAT every dial, so the borrower's SSH
ingress guard keeps admitting the lender. Once the host has joined the tailnet
with the borrower's tags, the borrower reaches tart-kubelet, node_exporter and
the VNC relay over its per-machine egress Service, and the host ships its logs
to the borrower's Alloy, as for any of its minis.

**Site requests.** The borrower holds no site credential, so it asks the
lender for what needs one (`rack_lease_site.go`). A person annotates the
borrower's RackHostLease with `tuist.dev/power-cycle=<why>` or
`tuist.dev/os-update=<version>`; the borrower turns it into `status.siteRequest`
and pushes nothing to the host while it is open. A power cycle is asked for at
once. An update first drains the borrower's Node (`drained`), then the lender
runs its own in-place update flow on the host (`osUpdateContext.lent`: no local
cordon, no local converge, done once the host restarted on the target with its
console session) and answers in `spec.siteRequestResult`, tied to its update by
`osUpdateID`. On the answer the borrower pushes its runtime again (the installer
resets files the host config owns) and puts its Node back in service, unless the
update failed after it changed the host (`returnToService` unset), which leaves
the Node cordoned as the lender's own update does. A reinstall is refused on both
sides: it wipes the borrower's runtime and the lease key, so the host is
returned, reinstalled, and lent again. The lender also refuses an update a
person sets on the lent host's Machine (`OSUpdateWhileLent`).

The borrower does nothing else the site owns: no quarantine and no recovery of
its own. A takeover or a push that fails is retried, and the drift loop's
terminal-failure rules are the shared ones (`hostagent.go`).

`spec.nodeCluster` and `spec.nodeFleet` are the manual lend this replaced, where
the lender pushed its own runtime with a kubeconfig the borrowing cluster
issued. They stay only until ber1-runner-b01 and b02 are off them and go with
`rackFleet.joiningNodes`. A host with both is left on the manual lend.

### Where it deliberately diverges from the Scaleway kind

Everything that differs is about ownership, and each divergence has a failure
mode behind it:

- **Credentials are read, never minted.** `EnsureFleetSSHKey` / `FleetSudoPassword`
  generate a credential when the Secret has none, which is right when the
  operator can then install it on the host. A rack host is keyed and given its
  account by MDM *before* the cluster sees it, so a minted credential is one no
  host has heard of: a generated SSH key fails every dial forever while reading
  as a key problem, and a generated sudo password is XOR'd into
  `/etc/kcpassword`, which breaks auto-login, so Virtualization.framework has
  no console and every `tart run` fails for the life of the host. Both are
  reachable in the window before ESO's first sync, so the static kind uses
  `ReadFleetSSHCredentials`, which errors and requeues instead.
- **Reboot is a PDU outlet.** Apple silicon powers on when mains is applied and
  every fleet host runs `pmset autorestart 1`, so cutting and restoring an
  outlet is a cold boot with nobody at a console. `internal/power` holds the
  drivers: `eaton` for the rack's Eaton Rack PDU G4s, and `shelly`, which is
  scoped to home and office prototypes (see "RackPDU" below).
  `power.Cycle` drives off/settle/on itself rather than using a
  device's native cycle verb, because the settle interval is the one parameter
  that matters and no two devices agree on it. It verifies the outlet actually
  went off before powering back on: a cycle that silently failed to cut power
  would return success, and the caller would wait out a boot that never happened
  and count the recovery as attempted.
- **A cycle cannot start a mini that has never booted.** `pmset autorestart 1`
  is set by our bootstrap, and a new Apple silicon mini does not start on AC
  without it, so a mini that arrives plugged in and off stays off through every
  cycle. Its outlet's meter (`power.Meter`, the G4's
  `outlets/<n>/measures`) tells it apart: an empty outlet reads exactly 0 W and
  0 VA, a mini plugged in and off about 0.1 W and 4 to 6 VA (its PSU's input
  filter), one running as an idle node 2.3 to 4 W (about what a sleeping one
  reads), and up to about 85 W under load. `power.Classify` splits them at
  1 VA and 1 W. The card's active and apparent power are not one sample: under
  load it has read active power 25 W above apparent, so nothing should take a
  power factor from them. While a host reads plugged in and off, the
  bootstrap-failure path skips its cycle with a `PowerButtonNeeded` event
  instead of cycling. It reads the outlet itself at that moment rather than
  the RackPDU's status, which can be ten minutes old. On 2026-10-14
  `ber1-runner-b04` to `b09` had sat for two and a half days in a loop of
  five-minute SSH timeouts and cycles that could never start them. A meter
  that cannot be read does not withhold the cycle, and Shelly reports no
  apparent power, so its outlets never read as off.
- **Giving up quarantines the host.** The Scaleway kind's bootstrap-exhaustion
  path releases the host so a *different* mini is ordered. A rack host's
  machine has no other box, so after `--bootstrap-max-attempts` the machine
  controller retires the machine's identity (below) and sets
  `status.quarantined` on the host, which holds bootstrap off until the
  quarantine expires.
- **It keeps its tailnet identity, and its router path does not depend on it.**
  A rented mini joins the tailnet as an ephemeral device, which Tailscale
  deletes 30 to 60 minutes after it was last seen, however long it had been
  online. (Tailscale's docs say an ephemeral device present for four hours
  "will count as a standard tagged device"; that is billing, not removal.)
  That suits rented capacity, which is wiped on release and can be re-joined
  over its public address. A rack mini joins as a standard device
  (`TailscalePersistentDevice`, set by `rackFleetConfig`) and its SSH ingress
  guard admits its subnet routers (see "SSH ingress guard"), so a box that sat
  powered off comes back reachable both ways. On 2026-09-18 the alder prototype
  had neither: after a few days unpowered with no Machine, it
  came back answering LAN ping, its device deleted from the tailnet, and `:22`
  silently dropped for the router, leaving the console as the only way in. A
  standard device outlives its host, so retiring a box for good (or
  re-imaging it) means deleting its device in the Tailscale admin console.
  An already registered ephemeral device is not converted by a re-push:
  `tailscale up` only uses the key when it has to log in again. The
  `tailscale-device-reaper`, once out of dry-run, still deletes a device
  unseen for its `graceHours` (7 days), so the router entry in the guard, not
  the standard device, is what reaches a box that was off for longer.
- **Its VMs reach the rack's cache gateways.** The VM egress firewall drops
  every private destination (see "VM egress guard"), and a rack's Kura
  gateway sits on the machines segment. `rackFleet.vmCacheGatewayCIDRs`, with
  each `rackFleet.sites.<site>.vmCacheGatewayCIDRs` after it, renders
  `--rackhost-vm-cache-gateway-cidrs`, which `rackFleetConfig` overlays as
  `VMCacheGatewayCIDRs`: a pf pass to each CIDR on TCP 443 ahead of the drop.
  The traffic leaves on the host's default route, so the VM NAT's general leg
  translates it. The value is in the hash, so changing it re-pushes the
  firewall to running hosts through the drift loop. The rented fleets never
  get it.
- **It pulls golden bases through the rack's image caches.**
  `rackFleet.imageCache` renders `--rackhost-image-mirrors`, which the manager
  validates at startup, and `routeHosts` renders `--rackhost-image-mirror-hosts`.
  `rackFleetConfig` overlays the mirrors as `ImageMirrors` on the hosts named
  there (`*` for all), after their site's `--rackhost-site-image-mirror`
  caches (`SiteImageMirrors`, a cache only that site's hosts reach): one
  `--image-mirror` per cache in tart-kubelet's launchd plist. tart-kubelet refuses to start on a malformed one, which is why the
  operator checks first. It is in the plist, so in the hash, and routing a
  host drifts that host only. See "The rack's VM image cache" in
  `infra/rack-nodes/AGENTS.md`.
- **Delete stops.** No reinstall, no wipe: no API can do either to hardware in
  our own rack. That makes Stage 1 of the delete path (dropping the node
  identity) matter *more* than on rented capacity, not less: nothing wipes the
  disk afterwards, so the kubeconfig stays on the box until the next bootstrap
  overwrites it.

  Bootstrap exhaustion retires the machine's identity the same way
  (`retireIdentity`): it revokes the kubelet identity, deletes the Node, and
  drops the TOFU fingerprint, so bootstrap starts over from nothing when the
  quarantine expires. Bootstrap starts tart-kubelet before its last fatal step
  (`installLogShipper`), so a host can exhaust its attempts while already
  registering a Node and holding a working token, and a host that
  was re-imaged presents a host key its old pin rejects on every dial.

### The first dial

A rented mini has a public IP the operator can reach before anything is
installed. A rack mini does not, and it is not on the tailnet yet either: 
bootstrap is what puts it there. So `RackHost.spec.address` is the mini's address
on the rack's machines segment, reached through the rack's two edges, which both
advertise it to the tailnet (see "The machines segment" in
[`infra/rack-switch-fleet`](../rack-switch-fleet/AGENTS.md)), with a matching
`tcp:22` grant in `infra/tailscale/acls.json`. Two routers rather than one, so
the first dial and every drift push into the rack survive losing an edge: the
tailnet fails over between them.

**Bootstrap checks it reached the right box.** An address only names a box
through the edges' DHCP, so anything that answers at it (a tray whose units
were swapped against the inventory, a box still holding the address on an old
lease) would otherwise be bootstrapped under this host's name and providerID,
with its host key pinned as this host's. So before pushing anything, bootstrap
reads the host's serial (`ioreg`) and stops unless it is `RackHost.spec.serial`,
returning no fingerprint, so the wrong box's key is not pinned
(`HostIdentityMismatchError` in `infra/macos-host-bootstrap`). It counts as a
failed attempt, and the recovery power-cycle after three of them reboots this
host's own outlet, which is what makes the right box ask for its address
again. A RackHost without a serial is not checked. On 2026-10-05 a recreated
Machine bootstrapped the wrong mini of the first alder tray this way, under the
other's serial, before this check existed.

**Advertise a /32 per host, not the rack's prefix**, for as long as the
catch-all `*->*` grant at the top of that ACL file still exists. A catch-all
subsumes every narrowing below it, so what an advertised route actually exposes
today is every address in it, on every port, to every device on the tailnet:
three clusters' nodes, the rented Mac mini fleet, ops laptops, and every Tart
runner VM holding a tailnet identity. The cost of a /32 is that the address is
load-bearing in the grant as well as in `RackHost.spec.address`, from which the
edges render the host's DHCP reservation and its route.

**Put each edge's own address on the machines segment in
`rackFleet.sshIngressAllowCIDRs`** (`rackFleet.sites.<site>.sshIngressAllowCIDRs`
for a host at another site; a host can override either with its own). An edge
forwards with SNAT from its own address there, so those are the sources every
dial through this path arrives from, and the host's SSH ingress guard drops
anything else. Both, because the tailnet can route a dial through either. The
chart refuses to render a rack host without one.

**The cluster reaches that address through an egress Service, not directly.**
A Pod has no route to a subnet-routed address; only the Tailscale proxies do.
So the machine reconciler creates a second egress Service per host, named
`rack-<rackhost>`, annotated `tailscale.com/tailnet-ip` with the host's address,
and dials that. It is the mirror of the per-Machine Service beside it: that one
carries `tailscale.com/tailnet-fqdn` and only works once the mini IS a tailnet
node, which is exactly what bootstrap has not done yet.

**And the ProxyGroup has to accept routes**, which is the part with no obvious
symptom. A proxy that does not answers `no matching peer` for a subnet-routed
address while the Service still resolves to a ClusterIP, so every connection
hangs and nothing anywhere names a route as the cause. That is what the
`macminiEgress.proxyGroup.acceptRoutes` ProxyClass in
`infra/helm/tailscale-operator` is for. Every other egress target in the cluster
is a tailnet node reached by its own FQDN, which is why no fleet before this one
needed it. Diagnose with:

```bash
kubectl -n tailscale-operator exec macmini-egress-0 -- tailscale debug prefs | grep RouteAll
kubectl -n tailscale-operator exec macmini-egress-0 -- tailscale ping 10.10.0.101
```

`RouteAll: false` or `no matching peer` is this, not a host fault and not the
ACL.

Routing it separately from the host's own tailnet identity is deliberate:
`installTailscale` stops and replaces tailscaled, which over a session
transported by the host's own tailnet identity would drop the tunnel it is
riding: exactly why the drift loop's tailnet fallback has to set
`SkipTailscaleInstall`. Through a separate router the session survives, so a
rack host can be fully bootstrapped in one pass. The drift loop still falls back
to the per-machine egress Service once the host has joined, for the case where
the segment address stops answering.

The edges' routes are in `autoApprovers`, for `tag:tuist-rack-edge` and only
inside the machines segment's prefix. They are rendered from the rack's
inventory, so racking a mini changes them, and hand approval would be a step per
mini per edge; scoped to the segment, the tag can put nothing else into the
tailnet's routing table.

### The console session

A host is only useful with an Aqua session for the SSH user on the console:
Virtualization.framework refuses to start a guest without one. Bootstrap writes
`/etc/kcpassword` + `autoLoginUser` and kicks loginwindow, then
`ensureGUISession` (`infra/macos-host-bootstrap/gui_session.go`) checks that
`/dev/console` is owned by the user and `launchctl print gui/<uid>` reports
`session = Aqua`. A host without it is restarted once (detached
`shutdown -r now`, then a redial until `kern.boottime` changes), and loginwindow
is kicked again if the restart alone does not bring the session up. A host
that already has the session is never restarted, and one with FileVault on is
not restarted at all: auto-login cannot work there and the restart would stop
at the unlock screen. If the session is still missing, bootstrap fails with a
`GUISessionError` and `Bootstrapped` goes False with reason
`GUISessionMissing`, so the host never reports Ready while unable to start a VM.
It then follows the usual failure ladder (outlet cycle, then quarantine), except
that a FileVault host (`RestartUnsafe`) is never cycled or rebooted by either
kind's recovery, for the same reason bootstrap did not restart it.

A freshly ADE-enrolled mini needs the restart: Setup Assistant's first-boot
session (`_mbsetupuser`) keeps the console, a loginwindow kick does not replace
it, and auto-login only applies on the next boot. On 2026-10-14
ber1-runner-b04..b07 bootstrapped into Ready Nodes in that state and failed
every Pod with `TartCreateFailed` until restarted by hand.

Once bootstrapped, the host's first tart-kubelet start registers a Node that
stays tainted `tuist.dev/prewarming` while it pulls its fleet's in-demand
runner images, so it takes no Pod that would wait on a download (see
[`infra/tart-kubelet`](../tart-kubelet/AGENTS.md)).

### RackPDU

The rack is zero touch: shipping a PDU is racking and cabling it. Everything
after that is the RackPDU controller's (`controllers/macos/rackpdu_controller.go`),
and nobody makes an account, a password or a certificate pin by hand. The one
thing provisioned once per environment is the root key the cards' passwords
are derived from ("Rack card passwords" below).

**Where the object comes from.** `infra/rack-switch-fleet` renders one `RackPDU`
per Eaton Rack PDU G4 (`evmafc20a`) node with a management address into
`k8s/<site>/<pdu>.yaml`, which the rack-switch-fleet workflow applies to the
site's namespace. An installed PDU is `managedBy: controller`; a planned one is
`standalone`, which the controller never contacts. The edge reserves the
card's address against `spec.mac`, so a factory card, which asks for DHCP,
lands on `spec.address`. A PDU whose MAC nobody has read off the unit yet has
no reservation: the controller still adopts a card already at the address and
reports `AddressReserved=False`, reason `NoMAC`.

**What a reconcile does**, one at a time, on the leader:

1. **The egress Service** `rackpdu-<name>` in the egress namespace, annotated
   `tailscale.com/tailnet-ip` with the address, on :443, when
   `--tailscale-egress-proxy-group` and `--tailscale-egress-namespace` are set.
   A Service in another namespace cannot be owned, so the RackPDU carries the
   finalizer `tuist.dev/rackpdu`: deleting it logs the controller's session out
   of the card and deletes the Service. Every path to the card dials it.
2. **The credentials Secret** `<name>-credentials`, labelled
   `tuist.dev/rack-pdu=<name>`: `admin-username` (`admin`), `admin-password`,
   `username` (`tuist-controller`), `password`, `initial-password` and
   `tlsFingerprint`. It records what the card holds, for people with cluster
   access and for the power paths, which read the controller's account from
   it; the passwords themselves are derived from the root key, so the Secret
   is not their only copy. Keys it lacks are filled with the derived values;
   keys it has are left until the card is moved onto the derived passwords,
   since a card an earlier build adopted is only reached with what the Secret
   records. It is not owned by the RackPDU, so deleting or recreating the
   RackPDU keeps the pin. Nothing needs it to exist: a RackPDU without one (a
   rebuilt cluster) logs in with the derived passwords, pins the certificate
   the card presents at that first contact, and writes the Secret again.
   Retiring a PDU for good is deleting the Secret by hand after its RackPDU.
3. **The certificate, trust on first use.** The card's leaf certificate is read
   without trusting anything. At first contact its SHA-256 is recorded in the
   Secret and `status.tlsFingerprint`, and every later connection is pinned to
   it. A card presenting another certificate (a replacement, a factory reset,
   or something else at the address) sets `CertificateChanged=True`, one
   warning event, and no writes, until `tuist.dev/accept-certificate=<the new
   SHA-256>` names it; the controller pins it, clears the annotation and adopts
   the card again (a card that presents a new certificate may have been reset
   to its factory state), and clears an annotation naming any other
   certificate with a warning.
4. **Adoption**, when the card is not adopted, the spec's generation moved,
   or the Secret records other passwords than the derived ones (a card an
   earlier build or an earlier root key set), as the administrator. The login
   is the first of these the card takes, with a `LoggedIn` event naming it:
   the derived administrator password; the passwords the Secret records as
   `admin-password` and `admin-password-previous`, when they are others; the
   administrator password of the one marked sibling Secret ("A card of the
   wrong kind" below); the factory `admin`/`admin`. Every one but the first
   sends the derived password as `newPassword` in the same token request,
   which is how the card answers its forced first-login change and how a
   non-derived password is rotated. The change is not believed until it is
   proved: that session is logged out (one session per account) and a fresh
   login with the derived password alone must take. Only then does the Secret
   record the derived password, keeping the one it replaced as
   `admin-password-previous` until a later pass's derived login takes alone,
   with a `PasswordRotated` event naming the role and where the old password
   came from. A card that refuses the derived password after taking the
   change keeps the password that worked, on the card and in the Secret: the
   controller logs in with it again and goes on managing and observing the
   card with it, with `Adopted=False` reason `PasswordRotationNotApplied`, a
   Warning event of that name, `Ready` as the pass found it, and the next try
   waiting out the login backoff. On the factory login the same refusal
   records nothing (the factory password is public) and the card is not
   adopted, with the same reason. So no Secret write drops the last
   administrator password known to work. Then, reading first and writing
   only what differs: accept the licence agreement for `admin`; make the controller's
   account in the `operators` profile (the least predefined profile holding
   `role-power-manager`) with its derived `controller-initial` password, which
   the card makes it change at its first login, so the driver logs in once
   with it and sets the derived `controller` password; accept its licence
   agreement; record both in the Secret; set every outlet's `stateOnStartup`
   to `spec.outletStateOnStartup` (default `on`, so a Mac comes back after a
   power loss) and read it back; read the card's model, serial, firmware and
   outlet count into status; log the administrator out. A controller account
   that does not take its derived password (one an earlier build made) is
   deleted and made again on it, with `AccountRecreated` and
   `PasswordRotated` naming the controller role. Every step is idempotent, so
   a pass stopped anywhere is finished by the next.
5. **Between generations it only reads**, every 10 minutes, as the
   controller's account through the driver's session: the outlets' startup
   state, that the account can still log in, and every outlet's switch state
   and meter (`status.outlets[]`, `status.outletsReadAt`; see "Outlet
   readings" below). Drift is reported
   (`drift: drifted`, `Converged=False` reason `Drifted`, one warning event)
   and not written over; a new generation converges it. An account whose
   password the card refuses starts an adoption pass at once: a card reset to
   its factory state (admin back to `admin`/`admin`, the account gone) is
   adopted again through the factory login, and an account whose password
   someone changed is made again, either way with the spec reapplied. An
   account that still cannot log in, or a card that does not answer, is not
   drift, since nothing was read: it is `Ready=False`, reason
   `ControllerLoginFailed`, `AdminLoginRefused` or `Unreachable`, with
   `Converged` Unknown and drift `unknown`. A card that answers
   `AccountBlocked` is `Ready=False`, reason `AccountBlocked`.

A refused login, the controller's account's or the administrator's (at
most four attempts a pass, as above), is not retried every minute: a card may
block an account after repeated failures. The wait doubles from a minute up to
an hour and starts over on a success, a new generation or a change to the
RackPDU's annotations (any annotation will do to retry at once). An adoption
pass started by a refused controller login, and one whose rotation the card
did not apply, count as refusals until a pass adopts the card. It is held in
memory (`controllers/macos/rackcard_backoff.go`), so a new leader starts
over.

An adopted PDU whose administrator cannot log in for a new generation (a
person holds the administrator's one session at the web UI, `AdminSessionBusy`,
or changed its password, `AdminLoginRefused`) stays adopted at the
generation it last converged: `Converged=False` carries the reason, and `Ready`
follows the controller's account, so the hosts on it keep their power while
the account reads the card. A refused administrator login waits its own
backoff meanwhile, and the controller's account is still verified.

One generation is one adoption pass, and so is a Secret recording other
passwords than the derived ones. The reconciler wakes for a new generation,
an annotation or a deletion, not for its own status writes, and before
adopting it reads the RackPDU past the manager's cache, whose copy can lag
the status the last pass wrote. A RackPDU switched to `managedBy: standalone`
is `Ready=False`, reason `Standalone`, and the controller logs its session out
of the card (so a person can log in with the account, and the card's one
session for it is free) and stops contacting it. Like a standalone RackATS, it
exports no metrics, so a planned PDU at a site that is not racked yet does not
read as one that cannot be observed. A logout that cannot reach the card is a
`LogoutFailed` event; the card then ends the session at its idle timeout.

**Conditions**: `Adopted`, `Converged`, `Ready`, `CertificateChanged`,
`AddressReserved`. `Adopted=False` reasons: `RootKeyMissing` (the root key
Secret is missing or shorter than 16 bytes; the message names it, and nothing
is contacted or written until it is there), `Unreachable`, `AdminLoginRefused`
(no password the controller knows works, the derived one, the Secret's, a
sibling's or the factory one: someone changed it; factory-reset the card),
`PasswordRotationNotApplied` (the card took a login asking for the derived
password and then refused it; see adoption above), `AdminSessionBusy` (the
card allows one session per account and another holds the administrator's;
it lapses after an hour idle), `FirstLoginBlocked` (the card refused the login
for any other reason, carried verbatim), `AccountBlocked`, `UnsupportedCard`
(the card's `powerDistributions/1` is not `specifications.type: pdu`, see
"A card of the wrong kind" below), `ConvergeFailed`.

**A card of the wrong kind.** Nothing on an Eaton card answers without a
login: in Eaton's collections only `oauth2/token` is unauthenticated, and its
refusal carries no product. A factory card forces the administrator's new
password in that same first login, so an object pointed at a card of the other
kind (a RackPDU at a transfer switch's address, or the reverse) has already
set its own administrator password on the card when `powerDistributions/1`
tells it the card is not its kind. It then stops there, writes nothing else,
and reports `Adopted=False UnsupportedCard` naming the Secret that now holds
the password. Every credentials Secret carries the label
`tuist.dev/rack-card-address=<address>`, and one whose password was set at a
card's forced first-login change records when and on which certificate
(`tuist.dev/rack-card-admin-set`, `tuist.dev/rack-card-admin-set-certificate`).
The administrator login tries, after the object's derived password and the one
its Secret records and before the factory one, the password of at most one
other Secret: of those with the same address label whose recorded certificate
is the one the card presents now, the most recent, skipping a password already
tried. Unmarked Secrets and marks for another certificate (a replaced card,
leftovers of deleted objects) are never tried, so a card that blocks an
account after a few failures is not walked through them; these attempts count
against the login backoff like any other. The login that works rotates the
card onto the object's own derived password, which its Secret records with a
fresh mark; the `LoggedIn` and `PasswordRotated` events name the Secret the old
password came from. So the object of the right kind adopts the card without
anyone at it, and the wrong one stays `UnsupportedCard` until its site
definition is fixed. When both objects carry the same `spec.mac` they derive
the same administrator password, and the right one's first login simply takes.

`UnsupportedCard` is for a card the object has not adopted. An adopted card
that answers unlike its API (a page or a missing login, as a card restarting
or upgrading can) keeps `Adopted=True` and is `Ready=False`, reason
`UnexpectedResponse`, until it answers as it did.

**Metrics**, labelled `pdu` and `site`: `capt_rackpdu_adopted`,
`capt_rackpdu_ready`, `capt_rackpdu_drifted` and
`capt_rackpdu_certificate_changed`, each 1 or 0. The alerts worth having:

- `capt_rackpdu_ready == 0` for 15 minutes: every host on the PDU has lost its
  remote reboot. The RackPDU's `Ready` reason says why. `Ready` is re-read
  every 10 minutes, so a shorter outage can pass without it moving: a
  six-minute chain failure on 2026-10-06 fell between two reads. The hosts'
  own `PowerReachable` (`capt_rackhost_power_reachable`) caught it within a
  minute, so alert on that for "remote power is gone now".
- `capt_rackpdu_certificate_changed == 1`: something else answers at the
  card's address, or the card was replaced or reset; nothing is written to it
  until someone accepts the certificate.
- `capt_rackpdu_drifted == 1` for an hour: someone changed an outlet's
  startup state on the card.
- `capt_rackpdu_adopted == 0` for an hour on a `controller` PDU: adoption is
  stuck; read `Adopted`'s reason.

**Outlet readings.** Every outlet is read, whatever is plugged into it: a PDU
feeds its chain's ToR, an edge and a storage node as well as minis, and none
of those declares an outlet. Each pass records every outlet's `state` (`On`,
`Off`, `Unknown`) and its `activePowerWatts`, `apparentPowerVA` and
`currentAmps` in `status.outlets[]`, and exports them as
`capt_rackpdu_outlet_on`, `capt_rackpdu_outlet_active_power_watts`,
`capt_rackpdu_outlet_apparent_power_va` and `capt_rackpdu_outlet_current_amps`,
labelled `pdu`, `site` and `outlet`. An outlet whose meter could not be read
keeps its state and has no reading; a pass that could not read the card drops
them all, and their series with them. The readings say nothing about what is
on an outlet: a RackHost on the PDU takes its outlet's entry and interprets
it for a mini (`HostDrawing`, below), and ignores one older than three resyncs
(30 minutes). It keeps using that reading when its own read of the outlet's
state fails (`PowerReachable=False`): on 2026-10-15 five hosts' reads failed
for three minutes while the PDU's stayed current. Nothing names the outlets of the Linux nodes and switches yet,
so their series are told apart by outlet number alone. The per-site sum of
`capt_rackpdu_outlet_active_power_watts` is what "Rack power draw near its
contracted limit" in `infra/helm/k8s-monitoring/alerts.md` compares with the
site's `capt_racksite_contracted_power_watts` ("RackSite" below), together
with the output of each transfer switch that feeds no reporting PDU. For that,
every RackPDU with a `chain` exports `capt_rackpdu_chain{pdu, site, ats}` = 1
while it reports active power on at least one outlet, naming the transfer
switch whose output its outlet readings already cover. A PDU that stops
reporting drops the series, and its switch's output then stands in for it.

**The administrator login for people** is `admin` with the password
`mise run rack:card-password <name>` prints ("Rack card passwords" below), or
the Secret's `admin-username`/`admin-password`, read with a JIT kubectl
elevation.

**RackHost outlets.** `RackHost.spec.power` is `{pdu: <RackPDU>, outlet: "<n>"}`
on the rack: the outlet's 1-based number on the PDU, the driver `eaton`, the
dial target the PDU's egress Service, and the credentials and pin its Secret's.
The CRD refuses `pdu` beside `driver`, `host` or `credentialsSecretRef`, and an
outlet that is not a positive number, and an empty `pdu` or `host`. Power
actions are refused, and `PowerReachable=False` with reason `PDUNotReady`,
while the RackPDU is not Ready, is standalone, or is being deleted (checked
first: the cache can still show it Ready after its controller logged out of
the card, and a new session would hold the account until the card's idle
timeout). A RackPDU's change wakes the
hosts plugged into it at once rather than at their poll. `driver: shelly` with
`host` and `credentialsSecretRef` stays for a desk plug; it is dialled
directly.

**The eaton driver** (`internal/power/eaton.go`) speaks the G4 REST API
(`/rest/mbdetnrs/2.0`). The card allows one session per account, so the driver
keeps one bearer token per card, serialises every call to it, and logs in again
only when the card rejects the token; the RackPDU controller's drift reads go
through the same session as the power paths. The manager logs out on shutdown so
the next leader is not refused; a crashed operator's session holds the account
until the card's hour of inactivity ends it. When the credentials or the pin
change, the old session is logged out first, through a client pinned to the new
certificate when the old one cannot connect, and a logout that still fails is
reported rather than dropped. A logout the card answers 401 (it no longer
knows the session, as after a factory reset) is done: nothing holds the
account. `Set` reads the outlet first, does
nothing when it is already in the requested state, refuses an outlet whose
`specifications.switchable` is false, and returns once the outlet reads the new
state. Account changes use the reauthentication token the card requires,
base64(access_token:password). `internal/power/eatontest` is a fake card.

**Unverified on a real G4**, since the controller has not met one: that the
factory login answers `newPassword` without anything else first; that the
token endpoint takes `newPassword` on an account whose password has not expired,
which rotating a card off a non-derived password relies on (the collection's
"OAuth2/change password" request; the fake card takes it, and a card that
does not is kept on its old password as `PasswordRotationNotApplied`); whether the
licence agreement gates the API before it is accepted; that `operators` may
switch outlets and read their settings (the collection lists its roles, not
what each allows); the exact refusal bodies; whether an account the
administrator creates starts with an expired password (the collection's
example says it does, so both cases are handled); how long an outlet takes to
read its new state; and whether a changed `stateOnStartup` survives the whole
settings object being written back.

### RackATS

The rack's three Eaton EATS16N transfer switches ("ATS 16 Netpack") are as zero
touch as its PDUs. A transfer switch has nothing to switch, so its controller
(`controllers/macos/rackats_controller.go`) does three things: adopts the card,
keeps the switch's preferred source, and observes the switch. The observation
is the point: which source powers the load, and whether the other one could
take it, as Kubernetes status, Prometheus metrics and events. That replaces an
SNMP exporter; nothing polls the switches over SNMP.

**Where the object comes from.** `infra/rack-switch-fleet` renders one
`RackATS` per `eats16n` node with a management address into
`k8s/<site>/<ats>.yaml`: its model, `mac` when recorded, address,
`managedBy: controller` once `installed` (`standalone`, never contacted,
before), and `preferredSource` from the node's `preferred_source`. Source 1 is
feed A and source 2 feed B, so `ber1-ats-1` and `ber1-ats-2` prefer 1 and
`ber1-ats-3` prefers 2. A standalone RackATS is `Ready=False`, reason
`Standalone`, and has no metrics.

**The lifecycle it shares with RackPDU** is `controllers/macos/rackcard.go`:
the egress Service (`rackats-<name>`), the finalizer `tuist.dev/rackats`,
held on every controller-managed RackATS so deleting it logs the
controller's session out of the card and deletes the Service (an object an
earlier build held with `tuist.dev/rackats-egress` is moved to it, and let go
on delete either way), the root key and the passwords derived from it, the
unowned `<name>-credentials` Secret (labelled `tuist.dev/rack-ats=<name>`, the
same keys, outliving the object), trust on first use with
`tuist.dev/accept-certificate`, the administrator login and its rotation onto
the derived password, adopting again after a refused controller login or an
accepted certificate, the login backoff (a refused or
blocked login waits a minute, doubling to an hour, reset by a success, a new
generation or an annotation; `AccountBlocked` is its own `Ready` and `Adopted`
reason), `RootKeyMissing`, the logout when it goes `standalone`, and
`AddressReserved=False`/`NoMAC` without a MAC, and an adopted card whose
administrator cannot log in for a new generation staying observed as the
controller's account while only the administrator's logins wait. What
differs otherwise:

1. **It identifies the switch before writing anything else.** Right after the
   administrator's login (which, on a factory card, is itself the forced
   password change) it reads `powerDistributions/1`; a card that is not a
   transfer switch the driver knows is left there (below, and "A card of the
   wrong kind" under RackPDU for the password the login already set).
2. **The controller's account is in `viewers`**: it only reads.
3. **The preferred source** is set as the administrator when it differs from
   `spec.preferredSource`, and read back. Between generations it is only
   read: someone changing it at the web UI is `drift: drifted`,
   `Converged=False` reason `Drifted` and one warning event, and it is not
   written over until the spec's next generation. Its own status writes do
   not start a pass (a generation, an annotation or a deletion does), so one
   generation is one administrator login.
4. **Every minute**, as the controller's account through the eaton driver's
   session: `status.activeSource` (1, 2, or 0 for neither), `status.inputs`
   (each source's `state`, one of `good`, `derated`, `outOfRange`,
   `missing`, `unknown`, with `voltage`, `frequency`, `current` and the
   card's raw `detail`), `status.outputs` (below), `status.preferredSource`,
   the device's and the card's identity, and `status.lastObserved`. Every change of the active source
   between two reads sets `status.lastTransfer`, with 0 for neither source,
   and counts in `capt_rackats_observed_transfers_total{from,to}`. The event
   tells them apart: `Transferred` between the sources (Warning when it moved
   off the preferred source, Normal when it moved back), `LoadNotPowered` when
   neither source powers the load, `LoadRestored` when one does again.

**`Redundant`** is True when the source not powering the load is `good`, so
losing the active one would move the load rather than drop it. False reasons:
`AlternateSourceNotGood`, `LoadNotPowered`. Unknown whenever the switch could
not be read (unreachable, changed certificate, unsupported card, failed login),
so nothing reads a stale observation as current, and reason
`ActiveSourceUnrecognised` when the inputs were read but neither or both claim
`status.supply`: the inputs are still reported, the active source is not. `RedundancyLost` and
`RedundancyRestored` events mark its transitions.

**Conditions**: `Adopted`, `Converged`, `Ready`, `Redundant`,
`CertificateChanged`, `AddressReserved`. `Adopted=False` reasons are the
RackPDU's plus `UnsupportedCard`. `Converged=False` reason
`PreferredSourceUnrecognised` is a card whose settings carry no preferred
source the driver recognises: no key it knows (the message lists the keys the
settings carry), or one whose value it cannot read, such as `"A"` or a
zero-based `0` (the message carries the value). The card is still adopted and
observed; the preferred source is not written. A
failed read is `Ready=False` with its own reason (`Unreachable`,
`ControllerLoginFailed`, `AccountBlocked`, `ObservationFailed`),
`Converged=Unknown` and `drift: unknown`, never drift. A standalone RackATS is
not observed either: `Redundant=Unknown`, reason `Standalone`.

**Metrics**, on the operator's `/metrics`, labelled `ats` and `site`:
`capt_rackats_active_source`, `capt_rackats_preferred_source`,
`capt_rackats_redundant`, `capt_rackats_input_good{source}`,
`capt_rackats_input_state{source,state}`,
`capt_rackats_input_voltage_volts{source}`,
`capt_rackats_input_current_amps{source}`, `capt_rackats_output_current_amps{output}`,
`capt_rackats_output_voltage_volts{output}`,
`capt_rackats_output_active_power_watts{output}`,
`capt_rackats_output_apparent_power_va{output}`,
`capt_rackats_last_observed_timestamp_seconds`, and the counter
`capt_rackats_observed_transfers_total{from,to}`. These exist only while the
last read succeeded; `capt_rackats_observed` is 1 or 0 for whether it did.
`capt_rackats_active_source` and `capt_rackats_redundant` are left out while
the card does not say which source powers the load.

**Outputs.** Each observation also reads `powerDistributions/1/outputs`, and
each listed output's measures, embedded in it or at its own `measures`
resource. `status.outputs` carries
`current`, `voltage`, `activePower` and `apparentPower` when the card reports
them as numbers, and every measure verbatim in `detail`, for a key the
controller does not recognise. A card that serves no outputs, or one the
controller cannot read, leaves `status.outputs` empty and says why in
`status.outputsMessage`. It fails nothing else: redundancy, the active source
and `Ready` stand without it. The output gauges exist only for a measure the
card reported. The input's `current` is read from the same `measures` object
as its voltage.

What the alder switches' Network-M3 cards (firmware 2.1.2) serve, read on
2026-10-16: one output, with its measures embedded, as `current`, `voltage`,
`frequency` and `percentLoad` (current as a share of the 16 A rating). There's no
active or apparent power, which matches the EATS16N manual's front-panel
measures. Current comes in 0.1 A steps and reads coarsely at a few percent of
the rating: at 184 W downstream, `ber1-ats-3` read 0.7 A where the load needs at
least 0.8 A. The current on the input powering the load equals the output
current.

The lifecycle is `capt_rackats_ready`, `capt_rackats_adopted`,
`capt_rackats_drifted` and `capt_rackats_certificate_changed`. The transfer
counter counts what the controller saw between reads a minute apart: a
transfer and its return within one minute is not counted, and the counter
restarts with the operator. Its series appear at their first transfer, so
`increase()` misses that one; alerts read changes of
`capt_rackats_active_source` instead.

The ATS alerts are live in Grafana (folder `Alerts`, group `Rack`, documented
with their exact queries in `infra/helm/k8s-monitoring/alerts.md`):

| Alert | Condition |
|---|---|
| Rack transfer switch lost redundancy | `capt_rackats_redundant == 0` for 5m |
| Rack load not powered | `capt_rackats_active_source == 0` for 1m |
| Rack power equipment not observed | `capt_rackats_observed == 0` for 15m (shared with `capt_rackpdu_ready`) |
| Rack transfer switch readings stale | `time() - capt_rackats_last_observed_timestamp_seconds > 600` for 5m |
| Rack load on its alternate source | active source is not the preferred one, both inputs good, for 10m |
| Rack transfer switch changed source | `capt_rackats_active_source` changed in the last 15m and the switch is redundant again |

`capt_rackats_ready` has no rule: `capt_rackats_observed` is 1 only while the
RackATS is Ready. A standby source that is not good is lost redundancy; an
active source that is derated without a transfer (`capt_rackats_input_good ==
0` on the active source) has no rule.

**Which card, and the unsupported case.** The controller speaks to the card
through `atsCard` (`rackats_card.go`): `Fingerprint`, `Adopt`, `Observe`. The
one implementation, `eaton-mbdetnrs`, is a Network-M2 (or M3) card over
`/rest/mbdetnrs/2.0`, the API the PDU driver speaks, and reuses its session,
pinning and account code (`internal/power/eaton_ats.go`). The evidence it rests
on:

- The EATS16N's 2015 manual describes its built-in card as the Network-MS
  class (web and SNMP, no REST API). The Network-MS reached end of life in
  2019; Eaton's Network-M2 sales bulletin for firmware 2.0 says it became
  compatible with the Eaton ATS, and its release notes (2.0.5, 3.0.5, 3.1.12)
  list the EATS16 as supported. The Network-M2 user guide (3.0.5) has a
  "Settings - ATS" page with the preferred source (source 1 by default), ATS
  alarm codes (F05/F0A "Source N used to power the load", F19 "On preferred
  source") and the ATS MIB. The factory card takes DHCP, logs in as
  `admin`/`admin` and requires a new password at first login; SNMP is off,
  v1 communities inactive, v3 users without passwords.
- Eaton's Postman collections document `powerDistributions/1` with
  `specifications.type` `ups` or `ats`, and inputs with `status.supply`,
  `supplied`, `inRange`, `health` and the voltage flags, all for a UPS.

So what is **unconfirmed**, until the controller meets `ber1-ats-1`: which card
the units in the rack carry (a Network-MS answers the login with a 404 page and
is reported `UnsupportedCard` saying so); that a Network-M2 in an EATS16N serves
`/rest/mbdetnrs/2.0` and not only `1.0` (the published M2 collection is 1.0,
with `accountsService` paths the driver does not speak: also
`UnsupportedCard`); that the switch is `powerDistributions/1` with type `ats`
and inputs 1 and 2; that `status.supply` marks the input powering the load;
that `health: warning` on an input in range means derated; the settings key of
the preferred source, which no collection shows (the driver recognises
`preferredInput`, `preferredSource` and `preferredInputSource`, as a number, a
string ending in the number, or an `@id` reference, and writes the whole
settings object back in the form it read); and that `viewers` may read all of
it. Anything the driver does not recognise is reported with what the card
answered, never silently. Only what makes the card another device (no
`powerDistributions/1`, a `specifications.type` other than `ats`, inputs other
than 1 and 2) is `Adopted=False UnsupportedCard`; one field the driver cannot
read is left out on its own (`Converged=False PreferredSourceUnrecognised`,
`Redundant=Unknown ActiveSourceUnrecognised`, an input's voltage or frequency
that is not a number), and the rest of the switch is still observed. `internal/power/eatontest`'s
`NewATS` fakes the card as assumed above.

**A second implementation**, if the rack's cards turn out not to serve the REST
resources: SNMPv3 against `EATON-ATS2-MIB` (enterprise 534.10.2), whose objects
are documented exactly: `ats2InputStatusUsed` (powering the load),
`ats2InputStatusGood` and `ats2InputStatusVoltage` (normal, derated, out of
range, missing), `ats2InputVoltage` (0.1 V), and `ats2ConfigPreferred`,
read-write. It would be a second `atsCard` with `Fingerprint` returning "",
and it needs SNMP enabled and a v3 user given a password, which on a factory
Network-M2 is the REST API's or the web UI's to do: either the REST
implementation enables it during adoption, or that step is a person at the
web UI, a zero-touch gap.

### RackSite

A `RackSite` is what belongs to a rack site rather than to one device in it.
`infra/rack-switch-fleet` renders one per site into `k8s/<site>/<site>.yaml`,
named after the site. It carries `spec.contractedPower`: the power
the colocation contract allows, as `{from, watts}` steps from the site
definition's `contracted_power`. Each step applies from its day, 00:00 UTC,
until the next step's. The last step stays in effect. It also carries
`spec.powerBudget` from `power_budget` (below).

The controller (`controllers/macos/racksite_controller.go`) sets
`status.contractedPowerWatts`, `contractedPowerSince` and
`nextContractedPowerChange`. It exports `capt_racksite_contracted_power_watts`
labelled `site`, and requeues for the next step's first day, so a step change
needs no edit anywhere. There is no series before the first step, without
steps, or when a step cannot be read (`status.message` says why; the CRD
already refuses a `from` that is not a date and `watts` below 1).
"Rack power draw near its contracted limit" in
`infra/helm/k8s-monitoring/alerts.md` divides each site's PDU draw by it.

#### Power-aware admission

A transfer switch puts its whole chain on one feed, so a chain that overloads
feed A's breaker moves to feed B in 8 ms and trips that one too. The chain,
its ToR and its side's internet port then stay dark until the colocation
resets both breakers. Sizing every chain for every mini at Apple's maximum
would cost half the rack's minis. Instead `spec.powerBudget` keeps the draw
under the breaker by holding back new work: a Mac mini whose chain, or whose
whole site, is over budget starts no new runner VM. Running jobs finish, so
the cost is some queueing at the margin.

- **`chainAmps`** is the output current at which a chain stops taking work:
  13 A at alder, under its 16 A breaker, with room for the dual-PSU gear a feed
  loss moves onto the same circuit. A chain is a transfer switch with the PDUs
  whose `spec.chain` names it, or a PDU that hangs off none. Its minis are the
  RackHosts whose `spec.power.pdu` is one of those PDUs.
- **`otherWatts`** is what the site draws outside its transfer switches, which
  nothing meters, such as dual-PSU gear on the colocation's own strips. The
  switches together may draw the contracted step in effect less it:
  `status.powerBudgetWatts`. It is derived rather than stated per step, so a
  contract change is one edit to `contracted_power`. Alder's is 0, because
  everything there hangs off a switch, including the critical gear on
  `ber1-ats-1`. A site whose dual-PSU gear sits on the colocation's strips sets
  that gear's peak draw here.

Every minute, the reconciler reads each chain's draw from its switch's output
(`status.outputs`, which covers everything the switch powers), observed within
the last five minutes. If the switch has no reading, it falls back to the sum
of its PDUs' outlet meters, read within the last 30. A chain at or over
`chainAmps` is held, and so is the whole site at or over its budget. A hold is
released once the draw is under 95% of the limit, and no sooner than ten
minutes after it began. Without that margin and minimum hold, retiring a held
mini's idle runners would lower the draw just enough to release it and start
them again.

A held mini's Node carries the NoSchedule taint `tuist.dev/power-budget`, with
the value `chain` or `site`. Runner Pods don't tolerate it, so no new VM lands
there. The runners-controller treats such a Node like a cordoned one: it counts
no capacity there (`nodeFilterReason`), and it retires the idle runners already
on it (`reapIdlePodsOnCordonedNodes`). A warm runner would otherwise take the
next job and draw more, and nothing would ever start a VM, since pools keep
warm runners up. The autoscaler replaces them on Nodes that are not held. A
taint rather than a cordon, because a cordon means someone is about to take the
box away: `nodeIsServing` treats a cordoned host as one power actions need no
force for, and a lease's cordon is the lease's own.

Admission fails open. A chain with minis but no recent reading holds nothing
and lifts a hold it had, and so does the site while any switch has no reading.
`PowerAdmission` is then `Unknown` (`ReadingsStale`). A meter that stops
answering must not take capacity away; "Rack power draw near its contracted
limit" still alerts on the draw. Removing `powerBudget`, or the RackSite,
lifts every hold. A host lent to another env registers its Node in that env's
cluster, so it is counted on its chain and never tainted.

The status carries `powerBudgetWatts`, `meteredWatts`, `siteHeld` and its
`siteHeldSince`, `chains[]` (`currentAmps`, `watts`, `hosts`, `held`,
`heldSince`) and the `PowerAdmission` condition: `True`, `False` with
`ChainOverBudget` or `SiteOverBudget`, or `Unknown`. The metrics are
`capt_racksite_power_budget_watts`, `capt_racksite_metered_power_watts`,
`capt_racksite_chain_current_amps`, `capt_racksite_chain_held` and
`capt_racksite_site_held`.

### Rack card passwords

Every PDU and transfer switch card's passwords are derived from one root key,
so nothing set on a card exists only in the cluster: a cluster rebuilt from
nothing computes the same passwords and adopts the cards again with nobody at
the rack (`internal/rackcard`):

```
password = "Rc7-" + base62(HMAC-SHA256(rootKey, "tuist-rack-card/v1|" + site + "|" + identity + "|" + role))
```

`site` is `spec.site`; `identity` is `spec.mac` in lower case, or `name:` and
the object's name when no MAC is recorded; `role` is `admin` (the card's
`admin`), `controller` (`tuist-controller`) or `controller-initial` (what
`tuist-controller` is made with). base62 writes the digest, read as a
big-endian integer, as its 20 least significant base-62 digits over
`0-9A-Za-z`, least significant first. The fixed prefix holds an upper and a
lower case letter, a digit and a special character, so every 24-character
password meets the card's default policy. Golden vectors computed outside Go
pin it (`internal/rackcard/derive_test.go`); changing any part of it changes
every card's passwords, which only the rotation below survives.

**The root key** is the 1Password item `BER1_RACK_CARD_ROOT`, field `key`, in
the environment's vault (`tuist-k8s-staging` for staging), at least 16 bytes;
make it once with `openssl rand -hex 32`. The tuist chart's
`rackFleet.cardRootKey` renders an ExternalSecret from the read-only
`onepassword` store into the Secret `rack-card-root` in the release namespace,
which the operator reads as `--rack-card-root-secret` in `--secrets-namespace`.
The value is used as stored, without a trailing newline. Without it no card is
contacted: `Adopted=False` and `Ready=False`, reason `RootKeyMissing`, naming
the Secret, looked at again every minute.

**A card an earlier build adopted** holds random passwords that only its
credentials Secret records. The Secret recording anything other than the
derived passwords starts an adoption pass, generation or not: the derived
administrator login is refused, the Secret's takes and asks for the derived
password in the same request, a fresh derived login proves it, and the
controller's account, which does not take its derived password, is made again
on it. Each is a `PasswordRotated` event, and the Secret then records the
derived values, keeping the old administrator password as
`admin-password-previous`. A card that does not apply the change stays on its
old password, in the Secret too, reported as `PasswordRotationNotApplied`.

**After losing the cluster** nothing is needed but the root key: a RackPDU or
RackATS applied again has no Secret, logs in with the derived password, pins
the certificate the card presents at that first contact (trust on first use
again, so a card swapped meanwhile is taken as it is), and writes the Secret.

**For a person**, `mise run rack:card-password <device> [--role admin|controller]`
pipes `op read 'op://<vault>/BER1_RACK_CARD_ROOT/key'` into
`cmd/rack-card-password`, which looks the device's MAC up in
`infra/rack-switch-fleet/sites/<site>.json` and prints the password. The vault
comes from the site's `kubernetes.namespace` (`tuist-<env>` reads
`tuist-k8s-<env>`, and production's `tuist` reads `tuist-k8s-production`) or
`--vault`. The key is never printed.

**Rotating the root key** is changing the item's value on a live cluster. Once
ESO syncs it, every object derives new passwords, its Secret no longer records
them, and its next pass rotates the card from the old ones the Secret records,
with `PasswordRotated` for both roles. A card that is unreachable meanwhile
keeps the old passwords in its Secret and is rotated when it answers. Keep the
old value until every RackPDU and RackATS is Ready again after its rotation:
a card whose Secret is lost before then is only reached with the old key.

### Before the machines segment is advertised as one prefix

**Remove the catch-all grant first.** A rack wants its machines segment
advertised as one prefix rather than a /32 per host, and that is only safe once `{"src": ["*"], "dst": ["*"], "ip": ["*"]}` is gone from
`infra/tailscale/acls.json`. While it is there it subsumes every narrowing
below it, so an advertised prefix is reachable on every port by every device on
the tailnet, CI runner VMs included: those execute customer build code and would
gain SSH to every mini in the rack. The per-env grants in that file were written
to survive the removal (their comment says exactly that), so the work is an
audit of what still depends on the catch-all, chiefly Talos node access and ops
laptops, not a rewrite. Until it is gone, the edges keep advertising per-host
/32s.

### Operating

Inventory is chart-rendered from `rackFleet.hosts` in the env's values, so
adding a mini is a reviewed values PR rather than a `kubectl apply` in someone's
history. Helm keeps RackHosts (`helm.sh/resource-policy: keep`), so retiring
one is removing it from the values and deleting it, which deletes its Machine
and its Node through the Machine's owner reference.

```bash
kubectl get rh                      # address, machine, power, quarantined, parked
kubectl get rh -o wide              # + serial, site and the outlet's watts
kubectl get rasm                    # the machines, with the host each is
kubectl delete rh <name>            # retire a host the values no longer declare
```

**Take a box out of service** without deleting its inventory record (bench
work, an RMA, a box that is off) with `parked: true` on its `rackFleet.hosts`
entry, or `kubectl patch rh <name> --type merge -p '{"spec":{"parked":true}}'`
until the next deploy. The controller deletes the host's Machine, and with it
the Node, undrained: cordon and drain the Node first. Unparking makes a new
Machine, which bootstraps the host again.

**Force a re-join** by deleting the host's Machine
(`kubectl delete machine <status.machine>`); the controller makes it again.

**Reboot a host remotely:**

```bash
kubectl annotate rackhost <name> tuist.dev/power-action=cycle
```

`on`, `off` and `cycle` are one-shot; the controller clears the annotation after
acting, including on failure: a failing `cycle` left annotated would
power-cycle the box on every reconcile. `off` and `cycle` are refused while the
host's Node is Ready and schedulable; cordon it first, or add
`tuist.dev/power-action-force=true`.

**Clear a host's DHCP lease list** (`/var/db/dhcpd_leases`, which hands VMs
their addresses) when it holds an address twice, as
`tuist_vm_dhcp_duplicate_addresses` shows:

```bash
kubectl annotate rackhost <name> tuist.dev/dhcp-leases-reset=<reason>
```

The machine controller cordons the Node (marked
`tuist.dev/dhcp-leases-reset-cordon`), waits until no runner Pod is active and
no `tart run` process is on the host, copies the list to
`dhcpd_leases.tuist-<UTC time>`, removes it and, if launchd has
`system/com.apple.bootpd` loaded, restarts it (launchd loads bootpd only while
a VM needs it). Success lifts its own cordon and clears the
annotation; an event names the copy. A failure, or bootpd writing entries
back, clears the annotation and leaves the Node cordoned for a person to read
the host. A running VM (a sandbox too) only delays it. It waits for an OS update
in progress, and refuses a lent host.

**A host nobody can power-cycle** reports `PowerReachable=False` and publishes
`capt_rackhost_power_reachable 0`. That is not a host fault: the mini may be
running perfectly, but it means the fleet has lost its only remote repair for
that box, and it is worth catching before the reboot is needed rather than at
the moment it cannot be done. `capt_rackhost_quarantined` is 1 while a host's
bootstrap is held off.

**A mini plugged in and powered off** reports `HostDrawing=False` with reason
`PoweredOffAtOutlet`, a `PoweredOffAtOutlet` event when it starts, and
`capt_rackhost_powered_off_at_outlet 1`. Someone at the rack has to press its
power button; no outlet action will start it. The other reasons are
`NoLoadOnOutlet` (nothing plugged in, or the host is on another outlet) and
`OutletOff`; `Drawing` is True, and `OutletDrawUnknown` is an outlet whose meter
could not be read or does not tell an off mini from an empty outlet. The last
reading is in `status.outletDraw` (its RackPDU's entry for the outlet;
`kubectl get rh -o wide` shows its watts) and in
`capt_rackhost_outlet_active_power_watts`,
`capt_rackhost_outlet_apparent_power_va` and
`capt_rackhost_outlet_current_amps`, which publish no series when there is no
reading.

**A quarantine expires on its own** after `--rackhost-quarantine-retry-after`
(default 30m), and bootstrap starts over with a `QuarantineExpired` event.
That is the normal path, and it is not a convenience: clearing one by
hand needs write access to `rackhosts/status`, which the operator's ClusterRole
has and a human reaching the cluster through the kubectl gateway does NOT, so
without the expiry a quarantined box is capacity nobody on call can recover. It
is usually the right answer too, since most exhaustions are a verdict on the
config being pushed rather than on the hardware, and the fix ships in the next
operator image.

If you do hold the permission, releasing one early is:

```bash
kubectl patch rackhost <name> --subresource=status --type=merge \
  -p '{"status":{"quarantined":false,"quarantineReason":"","quarantinedAt":null}}'
```

A host that keeps re-quarantining is a real fault: read `status.quarantineReason`
and the machine's `BootstrapFailed` events, and park it while you work on it. A
negative
`--rackhost-quarantine-retry-after` disables the expiry fleet-wide, which only
makes sense in a cluster where somebody can actually write that status.

**Recover a host whose guard drops its router.** A host bootstrapped before its
router was in its allow list, or whose router changed address, answers LAN ping
and times out on `:22` from the router. If it is still on the tailnet, the drift
loop's tailnet fallback delivers the new list on its own. If it is not, only
its console can (Screen Sharing over the LAN only helps if it was enabled on
the box; on the alder prototype it was not). Add the router to the anchor file
the re-arm LaunchDaemon reloads every minute:

```bash
sudo sed -i '' 's|{ 100.64.0.0/10|{ 100.64.0.0/10, <router-lan-ip>/32|' /etc/pf.anchors/tuist.sshguard
sudo /usr/local/bin/tuist-pf-sshguard
```

The next bootstrap or drift push rewrites the file from the RackHost, and
`installTailscale` re-joins a host whose device was deleted.

**Renaming a machine kind leaves three objects behind**, in every cluster the
old name reached. The deploy workflow ships CRDs with `kubectl apply -f crds/`,
which adds and updates but never prunes, and the superseded MachineTemplate
carries `helm.sh/resource-policy: keep` so Helm will not collect it either. The
MachineDeployment rolls onto the new kind and the old kind's objects stay:

```bash
kubectl get crd | grep <oldkind>
kubectl get <oldkind>machinetemplates -A
kubectl get machinesets -n <ns> -o custom-columns=\
NAME:.metadata.name,INFRA:.spec.template.spec.infrastructureRef.kind
```

They are inert once the fleet has drained through the old controller, since
nothing reconciles the kind any more and the retained MachineSet is at zero
replicas. Removing them is cluster-admin work and is not available through the
kubectl gateway on any tier, staging included: `machinesets`,
`<kind>machinetemplates` and `customresourcedefinitions` are all read-only
there by design. Delete oldest reference first so no live object is left
pointing at a kind that is going away:

```bash
kubectl delete machineset <old-revision-machineset> -n <ns>
kubectl delete <oldkind>machinetemplate <name> -n <ns>
kubectl delete crd <oldkind>machines.infrastructure.cluster.x-k8s.io \
                   <oldkind>machinetemplates.infrastructure.cluster.x-k8s.io
```

Check `spec.replicas` and that it owns no Machines before deleting a MachineSet:
the other MachineSets under a MachineDeployment are its rollout history and are
not stale.

**Restart CAPI core afterwards.** Its Machine and MachineSet controllers start a
dynamic watch per infrastructure kind they encounter, and that watch lives for
the process lifetime: nothing tears it down when the CRD goes away. The
controller is left listing a kind the apiserver no longer serves, roughly five
lines a minute forever, which on an otherwise silent pod is its entire log
output:

```
failed to list infrastructure.cluster.x-k8s.io/v1alpha1, Kind=<OldKind>:
the server could not find the requested resource
```

```bash
kubectl rollout restart deploy/capi-controller-manager -n capi-system
```

Nothing else reconciles the old kind, so this is log volume rather than a fleet
fault, and no fleet changes across the restart.

## Rack-owned Linux hosts

`RackLinuxMachine` joins x86 Linux machines we own (the alder MS-01s) and keeps
them converged. Its inventory is `RackLinuxHost`, rendered from
`rackLinuxFleet.hosts` and named after each machine's SMBIOS UUID; the name the
host runs under is `spec.hostname`. How a box is installed is in
[`infra/rack-nodes/AGENTS.md`](../rack-nodes/AGENTS.md).

**A host is its own Machine** (`racklinuxhost_machine.go`). With
`--rack-linux-cluster-name` and `--rack-linux-bootstrap-secret-name` set, the
host controller keeps a CAPI Machine and the `RackLinuxMachine` it owns under
the host's name, labelled with its role. A box is one host and upgrades in
place, so there is no MachineDeployment claiming boxes from a pool. The
machine's providerID is `rack-linux://<site>/<host UUID>`, so it survives a
rename.

**A host goes through `status.provisioning.state`**: `Registering` (declared,
with no install it can be given yet), `Provisioning` (an install is published
and it has not run it), `Provisioned` (on the tailnet, running the install its
`spec.reinstallGeneration` asks for) and `Deprovisioning` (deleted, being
retired). `status.provisioning.message` says what it waits for.

**The first dial is the host's own tailnet address.** The install joins the
host to the tailnet with a single-use tagged key, so no subnet router is
involved: `RackLinuxHostReconciler` finds the device through the Tailscale API
(the device it recorded, or one whose OS hostname is `spec.hostname` and that
carries every tag in `spec.tailnet.tags`), and the machine reconciler dials it
through an egress Service, `rack-linux-<host UUID>` in the egress namespace,
annotated `tailscale.com/tailnet-ip`. The operator reads the OAuth client from
`--rack-linux-tailscale-secret-name` (`client-id`, `client-secret`, Devices Core
and Auth Keys scopes on the rack tags); its device list is not filtered by tag.
The operator never touches tailscaled, so a session over the host's own tailnet
identity is safe.

**Every install registers a new device.** Once the newest device is connected
and an older one of the host is not, the host controller deletes the older one
and renames the newest to the hostname. Two connected devices are left alone
and reported as `DuplicateDevices`. The machine reconciler keys reinstalls off
the device ID: a new one is held to the SSH host key the install gave it
(below) once the boot server handed out that install's seed, and otherwise,
as for a host installed from its own stick, pinned to the first key it
presents.

**The host controller publishes installs** (`racklinuxhost_install.go`,
rendered by `internal/rackinstall`) when `--rack-linux-fleet-name` and
`--rack-linux-install-server-url` are set: for a host with no tailnet device
yet, and for one whose `spec.reinstallGeneration` is above
`status.provisioning.installedGeneration`. It mints a single-use join key for the host's
tags and an ed25519 SSH host key, and writes the autoinstall seed, which carries
both, and an iPXE script under the boot MAC to the `<fleet>-boot` Secret, which
the rack boot server serves, again whenever the Secret lost them, with the
host's UUID and the key's ID beside them. `status.install` records the key, the
MAC, the generation, the device the install replaces and the host key's
fingerprint. A join key lives two hours: one no host fetched yet is renewed 45
minutes before it expires, and one a host fetched is kept until it expires,
since a new one would not reach that installer. A key the Secret no longer
carries, renewed or withdrawn, is revoked. When the install's device joins, the
host controller pins its host key for that device before recording the device,
so the machine reconciler's first dial is held to the key the operator
generated rather than trusting the first one it sees. A device is the
install's only if the boot server handed out its seed (`status.boot.servedAt`
under the install's key), which it records before handing it out: one that
joins while the seed was never handed out came from another installer, such
as a per-host stick that carries its own join key and lets the host generate
its host key, so the install is withdrawn (`InstalledElsewhere`), its
generation recorded as installed, and the device pinned to the first key it
presents. The Tailscale API does not say which key a device joined with, so
the hand-out record is what tells the two apart. A host a stick installed
after its seed was handed out is still held to the install's key and fails its
converge with a host key mismatch; deleting `host-fingerprint` from its
`rack-linux-<host UUID>-<device ID>-bootstrap` Secret pins it on first use. Rack dials ask for the host's ed25519 key first (`dialRackSSH`), the only
key an install gives a host: openssh-server's package scripts later add ECDSA
and RSA keys, which Go's client otherwise prefers, and the host would answer
with a key nobody pinned. A host pinned to another key type, or with no ed25519
key, is dialed again with the default algorithms; the pin must match either way.
The boot MAC is `spec.bootMAC`, or the management port the
machine announced (its `RackLinuxCandidate`, below), in `status.bootMAC`; a
host with neither is `Registering` until its stick announces it. The host takes
what the machine announced once, into `status.hardware` (product, serial, NICs,
boot MAC, `pinnedAt`), and never again: a candidate changed since moves
nothing, and one with a `status.conflict` gives nothing (`HardwarePinned`
False, `CandidateConflict`). To take it again, as after replacing a NIC, delete
the candidate and the host's `status.hardware`, and boot the stick. The fleet
key's public half and `--rack-linux-authorized-key` are authorized, and the
console password is minted once per host into `<fleet>-console`. The host
controller reads each host through the manager's uncached `APIReader`: CAPI's
patch helper writes conditions before the rest of the status, and a reconcile
that read the host from the cache in between would mint a second key. A host's
installer is its install stick, which fetches the seed for its MAC from the boot
server (`rackinstall.StickUserData`), or a netboot. A host is rebooted into an install
only once the boot server answering its netboot reported it servable in
`status.boot.servers` (`WaitingForBootServer` until then): the one holding the
site's provisioning address, or, for an `edge`, every other connected edge of
its site, since the edge's own boot server goes down with it and another takes
the address over. A reinstall of a
connected host sets `BootNext` over SSH and reboots it, once: to a boot entry the script creates for a USB disk carrying
`nocloud/tuist-install-stick`, or else to the PXE entry for the MAC; one of a
host off the tailnet power-cycles it through AMT into its network boot (below).
A host with `spec.online: false` is not rebooted into an install. A new device
other than the replaced one withdraws the install and records its generation as
installed; one that comes back on its old install reports `ReinstallDidNotBoot`
after half an hour, and raising the generation again retries. Lowering the
generation back cancels a reinstall. An `edge` host gets an install only while
another `edge` of the same `spec.location.site` is connected to the tailnet to
serve it, or once it was rebooted into it; otherwise its install is withdrawn
and it is installed from a stick. `storage` has no layout yet. The `Installed`
condition says which step a host is on.

**The rack's boot server** (`cmd/rack-boot`, `internal/rackboot`) runs from the
operator's image as the rack-nodes chart's `<fleet>-boot` DaemonSet on each edge node of
the site, with host networking. It binds TFTP and HTTP to the provisioning
address with `IP_FREEBIND`, so the edge holding the address (keepalived's
master) answers and the other takes over the moment the address moves. It
watches the `<fleet>-boot` Secret through the API (its Role reads that Secret
alone) and serves, over TFTP, iPXE's Secure Boot shim, the signed iPXE, both
baked into the image at `/opt/rack-netboot`, and `boot.ipxe`; over HTTP, each
host's iPXE script by its boot MAC and by its UUID, its seed, and the
installer's kernel, initrd, Ubuntu shim and ISO. The ISO is downloaded once per
checksum into `/var/lib/tuist-rack-boot` on the node, from another edge over
the edges' link (`vrrp0`, where each offers its verified ISO and nothing else)
before the internet, verified, and the rest extracted from it. A rack node
reaches no Service address, so it reads the API server from
`/etc/tuist/kubernetes-api`, which the converge writes. Once its ISO is ready,
each edge's boot server reports each install it holds servable in the host's
`status.boot.servers`, with whether it holds the address, and again once it
takes the address over; the list is keyed by the install's join key, and the
operator writes nothing there.

**An install's seed goes only to its host** (`internal/rackseed`). The seed
carries the join key and the host key. For a host whose TPM is pinned
(`status.tpm`), the boot server seals it to that TPM: a machine asks with
`rack-node seed`, which posts to `/hosts/<mac>/seed` and, when the boot server
answers 401, attests with an attestation key its TPM makes; the boot server
checks that key is a TPM's restricted key, and encrypts the seed under a secret
it wraps with credential activation to the pinned endorsement key and that
attestation key, which only that TPM can unwrap. Anyone may ask, since nothing
else can open the answer. A plain `GET` of `user-data` for such a host, as a
netboot's cloud-init makes, gets the install stick's loader, which asks with
`rack-node seed` (fetched from `/tools/rack-node`). A host with no pinned TPM
gets its seed, over either path, only on its segment on a MAC, read from the
kernel's neighbor table for the address that asked, that is its boot MAC or one
of the NICs in its `status.hardware`, never what its candidate lists now, and
after the first only on that MAC. The first hand-out is recorded in
`status.boot` (`servedTo`, `servedAt`, `attested`) before it happens, and one
that could not be recorded is not made. It checks the host's `status.install`
first, so a superseded install is not handed out from a stale Secret. The rest
of an install is not secret.

**A host's TPM is pinned once** (`racklinuxhost_tpm.go`): from the endorsement
key the machine's first announcement carried, when the host takes its hardware
from its candidate, or else, once the host runs its own install, read with
`rack-node ek` over SSH, which holds the host to the host key the operator gave
the install. `TPMPinned` says which; a read that fails is tried again an hour
later. Pinning another, as after replacing a board, is deleting `status.tpm`.

**Machines announce themselves.** While nothing is published for it, a
machine's install stick posts its SMBIOS UUID, serial, product, NICs and TPM
endorsement key (`rack-node ek`) to the boot server's `cgi-bin/announce`, which accepts only those lines, at most 4096
bytes, and keeps a `RackLinuxCandidate` per machine, named after its UUID, with
the boot MAC it names (its i226-LM), for at most 256 machines. Anyone on the
segment can announce, so what a machine announced first is kept: an
announcement under its UUID with another serial, product, endorsement key or
set of NICs, or one that adds an endorsement key the first lacked, is refused
with HTTP 409 and kept only as the candidate's `status.conflict`. Its Role creates
candidates and patches their status; it reads and patches hosts' status for
`status.boot` and nothing else of them. The operator (`racklinux_candidates.go`)
marks each candidate with the hostname of the `RackLinuxHost` named after its
UUID, and drops an undeclared one no boot server has heard from for a week; a
declared one stays, since its host takes its boot MAC and model
(`status.hardware`) from it. Candidates exist because the MS-01 can only
describe itself from its install stick. A machine model with a BMC reports its
inventory out of band, and a fleet of those should take a host's hardware from
the BMC and drop `RackLinuxCandidate` and the announcements with it.

Not yet done: a host with no pinned TPM gets its seed on a MAC, which a machine
on the segment can spoof. The first announcement under a UUID is trusted, so a
machine that announces before the real one can stand in for it; checking the
endorsement key's certificate against the TPM vendor's CA would limit that to
real TPMs. The loader, rack-node and the netboot chain come over plain HTTP on
the segment, so a machine that can answer for the provisioning address can run
code on the real host, which its TPM then serves; sealing the seed to the
host's measured boot (a PCR policy) would close that.

**A rename is a new `spec.hostname`.** The host keeps its UUID, its Machine and
its providerID. The host controller finds the host's recorded device although
its OS hostname is still the old one, and renames it; the machine reconciler
deletes the Node the host joined under (only one with the host's providerID),
clears the owning Machine's `status.nodeRef`, since CAPI records a Machine's
Node once and drains and deletes that one when the Machine goes, and converges
with the rejoin: the new OS hostname, the kubelet's identity
dropped, and a bootstrap token for the new name. `status.nodeName` on the
`RackLinuxMachine` records the name it joined under. An edge's rename also
needs the site definition's edge entries (`infra/rack-switch-fleet`) renamed.

**Deleting a `RackLinuxHost` retires it** (`racklinuxhost_retire.go`, finalizer
`racklinuxhost.cluster.x-k8s.io/finalizer`). The controller withdraws its
install and deletes its Machine, and waits for the Machine to go: its
`RackLinuxMachine` stops the kubelet over the tailnet and deletes the Node
first. Then it deletes the host's egress Service, its tailnet devices (the
recorded one and any other with its hostname and tags) with their host key
pins, and its key in `<fleet>-console`, and drops the finalizer. A step that
fails keeps the finalizer and is retried. The host's AMT Secret stays: it
belongs to the box, whose AMT keeps the password.

**A node's configuration is data, and a node agent applies it**
(`rack_linux_converge.go`, `internal/racknode`, `cmd/rack-node`). The machine
reconciler renders a `RackNodeConfig`, the host's files (kubelet unit and
configuration, CA, local CNI, containerd's registry mirror, sysctl, modules,
the management port's networkd file (on a host with AMT only: one that names
its AMT, is a model in `--rack-linux-amt-products`, or whose AMT the operator
has read; it keeps the boot NIC AMT shares up with `ARP=no` and no address, and
a host with a BMC of its own, whose boot NIC is the host's, gets none),
`/etc/tuist/kubernetes-api`, the
translation of the kubernetes Service to the API server in
`/etc/tuist/kubernetes-service.nft`, an edge's host networking below), the
directories it needs, the exact kubelet release the control plane runs and the
hostname, into the `RackLinuxMachine`'s `status.nodeConfig`, hashed. The
translation needs the kubernetes Service's ClusterIP, which the operator reads
like the cluster DNS (a Role on `default/kubernetes` alone), and an API server
address that is an IP; without either it is removed. `rack-node` applies one:
it creates missing directories, writes only files whose content or mode
differs, loads modules and sysctls, loads its nftables files on every apply
(each recreates its own table, which undoes a flush), reloads networkd for a
changed `.network` file, restarts systemd-networkd or systemd-resolved for
their own configuration (each reads it only when it starts; networkd once every
file is written, and a restart stands in for the reload), installs containerd
with its default configuration on the systemd cgroup driver, installs exactly
the named kubelet from pkgs.k8s.io and never downgrades it, sets the hostname,
restarts containerd or the kubelet when their files changed, when they are not
running, or when the host has not finished applying this configuration
(`/var/lib/tuist/rack-converge.hash`; networkd and resolved too, when the
configuration carries files of theirs), and leaves a host kubeadm joined alone.
Its result is structured (`changed`, `restarted`, `applied`, `needsBootstrap`,
`foreignJoin`), not an exit code.

**Every rack node runs static pods** from `/etc/kubernetes/manifests`
(`staticPodPath` in its kubelet configuration, the directory created by the
converge), so what a node needs before it reaches the API server, such as an
edge's rack-edge after a cold boot, runs from the node alone.

**An edge's uplinks carry no address of its own.** The rack-edge pod
(`infra/helm/rack-edge`, rendered by `infra/rack-switch-fleet/lib/edge.sh`)
puts the WAN on a VLAN interface it creates (`wan0`), with the address
keepalived floats, and routes over the X710 uplinks itself, with `ip route` and
keepalived's `virtual_routes`. For a host whose `spec.role` is `edge` the
converge writes:

- `/etc/systemd/network/05-tuist-edge-uplinks.network`, matching
  `Driver=i40e`: no DHCP, no IPv6 link-local, no router advertisements,
  `ActivationPolicy=always-up`, `ConfigureWithoutCarrier=yes` and
  `RequiredForOnline=no`, so the uplinks are up with no address and boot does
  not wait for them. networkd applies the first `.network` file that matches a
  link, in filename order across directories, so it shadows the install's
  netplan (`/run/systemd/network/10-netplan-*.network`).
- with `spec.edge`, `/etc/systemd/network/05-tuist-edge-uplink-<n>.network`
  for each uplink it names, matching the interface by name, which sorts before
  the driver's file: the same settings plus `VLAN=vrrp0-<n>`. The install's
  netplan stacks the VRRP VLAN's members on the uplinks in its own uplink
  files, which these shadow, so without them networkd would stop creating the
  members on the next boot and an edge rebooted before its rack-edge pod was
  installed would be cut off. networkd ignores the line on a host whose
  install defined no `vrrp0-<n>`, where the pod creates them. An uplink the
  spec no longer names, or a host with no `spec.edge`, gets its file removed.
- `/etc/systemd/networkd.conf.d/10-tuist-edge.conf`:
  `ManageForeignRoutes=no` and `ManageForeignRoutingPolicyRules=no`, so
  networkd never removes the routes and rules keepalived and the rack-edge pod
  add. The routes on the uplinks belong to them.
- `/etc/systemd/resolved.conf.d/10-tuist-edge.conf`: global resolvers
  (`DNS=1.1.1.1 8.8.8.8`, `rackinstall.EdgeResolvedConf`, which an edge's
  install writes too). An uplink with no address gives systemd-resolved no
  resolver of its own.
- `/etc/sysctl.d/99-tuist-edge.conf`:
  `net.ipv4.conf.all.ignore_routes_with_linkdown = 1`, since the pod's routes
  to the ToRs' management addresses are multipath over both uplinks and a
  nexthop on a dead link has to be skipped, which the pod cannot set itself;
  and `accept_ra = 0` for `all` and `default`, so `wan0`, created at runtime,
  never takes router advertisements from upstream. IPv6 forwarding stays off.
  At the sites `--rack-edge-netdev-budget-site` lists (chart
  `rackLinuxFleet.edgeNetdevBudgetSites`) it also doubles the softirq budget
  (`net.core.netdev_budget` 600, `netdev_budget_usecs` 4000), so a busy
  uplink's receive rings drain before the NIC drops packets. Adding a site
  changes its edges' configuration hash, which restarts networkd, resolved,
  containerd and the kubelet there: add one while its runners are cordoned.

Another role gets these files removed, so a role change cleans up; the
sysctls' values stay in the kernel until the host reboots.

Storage nodes at the sites `--rack-store-ring-site` lists (chart
`rackLinuxFleet.storeRingSites`) carry `rings` in their configuration: the
agent raises every bnxt_en interface's rings from the driver's 511 to 2047
descriptors after the kubelet is up, and leaves an interface already that
large alone. Adding a site changes its storage nodes' hash, which restarts
containerd and the kubelet, and the resize resets each N225P port for a moment.

**A freshly installed edge goes out through the other edge.** At the colo
nothing serves DHCP on the management VLAN, and an edge is converged over the
tailnet, so its first boot needs a way out that neither DHCP nor its own
rack-edge pod gives it. An edge's `spec.edge` names its uplinks, the site's
VRRP VLAN, its VRRP address and the other edge's (`peer`); the chart renders it
from `infra/helm/tuist/rack-sites/<site>.yaml`, which `rack:fleet render`
writes from the site definition (`fleet_edge_install`), and fails for an edge
the site has no VRRP member for. With it the install's netplan
(`rackinstall.EdgeNetwork`) builds the VRRP VLAN exactly as the pod's
`edge_vlan_bond` does: an active-backup bond `vrrp0` (MII every 100 ms) over
`vrrp0-<n>`, the VLAN on the n-th uplink, with the edge's VRRP address and
`default via <peer> metric 200`, the route the pod adds (`proto static` from
both, so a networkd restart adds no second copy); the uplinks themselves
take no address, no DHCP and no link-local, and `network-online.target` waits
for `vrrp0` alone. It also writes the converge's global resolvers. The master
translates the VRRP prefix onto `wan0`, so the new edge reaches the tailnet,
joins, and is converged; the pod later finds the bond, its members, the address
and the route in place and changes nothing, and the converge's per-uplink
files keep networkd building them. netplan's output is tested with netplan
1.x on Ubuntu 24.04 (`TestNetplanGeneratesTheEdgesVRRPBond`, skipped where
netplan is not installed). On 2026-10-09 the rendered netplan ran under
systemd-networkd in a container with dummy uplinks: the pod's `edge_vlan_bond`
found everything in place and changed nothing, and after the converge's files
and a simulated reboot networkd rebuilt the bond, which it did not without the
per-uplink files. Not yet run: an install of a real edge at the colo.

This needs the other edge up as master: reinstall the edges one at a time.

**The first edge of a site** has no other edge up. With the WAN's address in
the site, `spec.edge.wan` carries the site's static WAN (VLAN, address,
gateway), and the install adds a first-boot WAN service
(`rackinstall.EdgeFirstWANPath`, `tuist-edge-first-wan.service`) beside the
netplan, never in it, since netplan would keep the address on the standby
too. Until a rack-edge static pod's manifest is on the node, every 20 seconds
it either:
- checks the gateway on what it holds, and lets go after three missed answers;
- or takes the WAN: tagged on `wan0`, built the way the pod's `edge_vlan_bond`
  builds it, then untagged on each uplink with link through a macvlan
  (`fwan<n>`), which networkd leaves alone. It takes it only when nobody
  answers for the address (`arping -D`) and the gateway answers, as the
  resident installer's `static_wan` does, with a default route at metric 50.

A factory ToR passes the carrier untagged, so the edge starts on the untagged
path. Once zero-touch provisioning puts the WAN on its VLAN (the PicOS
bootstrap's WAN path), the untagged path stops answering and it moves to
`wan0`. It records what it holds in `/run/rack-edge/first-wan`, and the pod's
path script gives that up before keepalived starts. On 2026-10-26 the rendered
script ran in an Ubuntu 24.04 container against a namespace standing in for
the ToR:
- with the carrier untagged, it took the WAN on `fwan1`;
- with the carrier moved onto VLAN 4001, it gave that up and took it on `wan0`;
- once a manifest appeared, it exited, and the path script's release left no
  address;
- with another host already answering for the address, it took nothing.

Not yet run on a real edge.

Without `spec.edge`, as at a site with no WAN, an edge's install takes DHCP on
its uplinks. A per-host stick (`cmd/rack-seed`) renders no edge network; an
edge at the colo is installed from the operator's install, netbooted or
through the site's stick.

The operator runs it over SSH (`rack-node apply`, the request on stdin and the
result on stdout, the binary uploaded under `/usr/local/lib/tuist/` by its
digest when the host lacks it) to join a host, for a new tailnet device, a
rename, and a Node NotReady for five minutes. Once a node is joined, the node
agent, the rack-nodes chart's `<fleet>-node-agent` DaemonSet running `rack-node agent`
privileged in the host's PID namespace on every rack Linux node, keeps it: it
finds its machine from its Node's providerID, applies the published
configuration within 30 s of a change and every five minutes otherwise, and
reports in `status.agent` (`appliedHash`, `appliedAt`, what it changed,
restarted, or why it failed). While the agent is live (it reported within 15
minutes, without an error), the operator leaves the node to it; a new
configuration it has not applied three minutes after publishing, or no live
agent, is applied over SSH, and without an agent every hour too. The two
never overlap on a host (`flock` on `/run/tuist-rack-node.lock`). A control
plane on a minor other than the operator's `KubernetesMinor` never upgrades a
running kubelet: one already on the control plane's minor follows it, one on
the operator's minor keeps its own version and still converges everything
else, and only one on a third minor holds (`ConvergeHeld`) until the operator
renders for it. Before any converge over
SSH it refuses while `kube-system/cilium` would schedule onto a node carrying
`cilium.io/no-schedule=true`.

**The kubelet's identity is `system:node:<hostname>`, not an operator-minted
ServiceAccount.** When `rack-node apply` reports `needsBootstrap` (the kubelet
has no client certificate valid for ten more minutes), the reconciler deletes a
stale Node of that name (only one with this host's providerID, or none), mints
a one-hour kubeadm bootstrap token labelled `tuist.dev/bootstrap-node`, applies
again with a bootstrap kubeconfig in the request (never in the published
configuration), and deletes the token once the kubelet holds its certificate.
kubeadm's bindings approve the CSR and later rotations. The labels
(`node.cluster.x-k8s.io/instance-type=rack`, `cilium.io/no-schedule=true`, the
role's), the taints, the providerID (`rack-linux://<site>/<host UUID>`) and the
local CNI (`10.254.254.0/24`) are all in place before the kubelet first starts.

**AMT is activated on the hardware the fleet lists** (`racklinuxhost_amt.go`).
A host whose model (`status.hardware.product`) is one of
`--rack-linux-amt-product` (the chart's `rackLinuxFleet.amt.products`), or that
sets `spec.amt.activate: true`, and that has a connected tailnet device, gets
(`spec.amt.activate: false` opts a host out), over SSH, the pinned `rpc` (the Device
Management Toolkit's AMT client, installed at `/usr/local/lib/tuist/rpc-<version>`
from the release tarball's digest), which reads AMT's state and, while AMT is
pre-provisioned, runs `rpc activate --acm`. The provisioning certificate
comes from `--rack-linux-amt-provisioning-secret-name` (`pfx`, `password`,
synced from 1Password `AMT_PROVISIONING_CERT`). The admin password is generated
and stored in the Secret `<host UUID>-amt` before the first attempt, and that
Secret outlives the host: AMT keeps the password. Secrets reach `rpc` through its
environment, exported by the script on the SSH session's stdin, so they are on
no command line and in no file on the host. A failed attempt is recorded in
`status.amt.activationError` and retried after an hour; an activated host is
read hourly. `AMTActivated` reports the outcome. Turning the switch off does not
deactivate AMT. AMT checks the certificate's domain against the DHCP domain
(option 15, `management.edge.domain`) or MEBx's PKI DNS suffix. A
pre-provisioned MS-01's AMT takes no DHCP lease and ignores the host's, so a
direct activation fails with `adminsetup failed: returned 5`. The script
therefore activates client control mode first (no certificate), waits for AMT's
own lease, and then upgrades to admin control mode with the certificate; a host
left in client control mode is upgraded on the next attempt. `rpc` is a 3.0
prerelease: 2.x's transport to AMT without Intel's LMS daemon hangs on the
MS-01. Each `rpc` run is bounded by `timeout`.

Activated AMT is then configured, in the same run or the next: MEBx's factory
password is replaced with one generated and kept as `mebx-password` in the
`<host UUID>-amt` Secret (`status.amt.mebxPasswordSet`), and AMT is moved to a
static address, so it keeps one whatever happens to the host:
`spec.amt.address` (with its prefix length) and `spec.amt.gateway`, or one from
`--rack-linux-amt-address-range` with `--rack-linux-amt-gateway` (the segment's
gateway with its prefix length, which the address carries). A range address is
recorded in `status.amt.assignedAddress` and kept: the one given before, else
AMT's current one when it is in the range and free, else the lowest free one.
The operator reads a host's AMT before it asks anything of it, so a host
declared again for a box whose AMT is already activated keeps AMT's address.
Staging puts the edges' AMT on the provisioning segment outside its DHCP range.
AMT reports its old address for a while after it is given one, and none while
its link is down, so the address is given again at most every two minutes and
never while AMT reports its link down. A failed configuration is recorded in
`status.amt.configurationError` and retried after an hour; it does not take
`AMTActivated` down.

**`spec.online` is the host's power state, and `tuist.dev/reboot` a one-off
reboot** (`racklinuxhost_amt_power.go`). A host on the tailnet is on
(`status.power.source` `Tailnet`); one that leaves it is read from AMT at once
and every ten minutes after (`AMT`). A host that should be off is shut down
from its own OS while it is on the tailnet and powered off through AMT
otherwise, and one that should be on and is off is powered on, which is how a
host comes back after a power loss its firmware does not restore. A change
waits five minutes after the last power change or reboot, doubled for each
change made since the state last matched (`status.power.changes`), up to an
hour; `PowerMatchesOnline` reports it, as a warning from the third change, and
each change is a `PowerChanged` event. An edge joining the tailnet wakes its
site's other hosts, since AMT is reached through it. `PowerReachable` (and
`capt_racklinuxhost_power_reachable`) says whether the host could be powered on
that way now: AMT activated, a link on the management port, and the last read
through an edge (`status.amt.lastPowerRead`, hourly while the host is on the
tailnet, a minute after a read that failed) answered. AMT reports no address while it sees no link, so the
operator falls back to the static one it gave it (`status.amt.assignedAddress`).
A host with no activated AMT that names its BMC (`spec.bmc`: its address and
MAC, which the chart takes from `rack-sites/<site>.yaml`, the address recorded
on the node's management link in the site definition, which the edges reserve
and route, or from the host's own `bmc` in the values), as the ASUS RS501A's
at larch, is driven through the BMC instead (`racklinuxhost_bmc_power.go`),
over Redfish through an edge on the management segment:
- Its power state is read the same way and on the same intervals, into
  `status.bmc`, and `PowerReachable` follows that read (`BMCUnreachable` when
  it failed, `BMCLoginRefused` when the BMC took no password the operator
  knows, which is tried again only after an hour so the account is not
  locked).
- Each successful power read also compares the BIOS settings as of the last
  POST with `redfish.Baseline`, in the same session, into `status.bmc.bios`
  (`drift`, or `error` when they could not be read), with every setting
  named from the BIOS's attribute registry (`settings`; unnamed, with
  `settingsError`, when the registry cannot be read). It only reads; applying
  the baseline stays with `cmd/rack-bmc apply`. The same read records the
  boot override in effect and the one pending in the BMC's settings object
  (`Systems/Self/SD`), the boot order and every boot option with its UEFI
  device path into `status.bmc.boot`, so a one-time network boot the firmware
  skipped shows whether it had an enabled entry for the boot NIC's MAC.
- It logs in as `admin` with a password derived from the rack power cards'
  root key (`rackcard.BMCPassword`, 20 characters, the most the BMC takes, for
  the BMC's MAC). A BMC that refuses it is adopted with the password a person
  left in the Secret `<host UUID>-bmc` as `adopt-password`, else primeLine's
  or ASUS's factory one: `admin` moves onto the derived password, and
  `Administrator` too while it still has ASUS's factory one. The Secret keeps
  only the pin of the certificate the BMC first presents (`tls-sha256`).
  `cmd/rack-card-password` does not derive BMC passwords yet.
- No password leaves the operator until the edge's neighbour table shows
  `spec.bmc.mac` at `spec.bmc.address` on the device the edge routes that
  address over (`bmcNeighborIs`, after a credential-free TCP handshake
  resolves it); an edge that does not is skipped like one that routes it
  through a gateway, and a BMC with no `mac` is not driven. The passwords are
  derived for the MAC alone and a new BMC is pinned at its first login, so
  without this check a `spec.bmc` patched by the elevated
  `tuist-fleet-unwedge` tier, which reads no Secrets, could pair one BMC's MAC
  with a listener's address (a tailnet peer, an edge's own address, another
  device on mgmt0) and collect that BMC's admin passwords. An attacker on the
  management segment's L2 can still spoof ARP; the segment is trusted.
- A reinstall power-cycles the host through the BMC instead of running the
  installer-once script on it: a graceful shutdown (forced off after three
  minutes), a one-time boot of the firmware's enabled UEFI PXE IPv4 entry for
  the boot MAC (`UefiBootNext` with `BootNext`), which the BMC takes only with
  the host off, and power on, recorded with its edge and any error in
  `status.bmc.lastPowerAction` (action `pxe`). Without such an entry, or with a BMC whose
  allowed override targets lack `UefiBootNext`, it leaves the host running
  (`ReinstallNotStarted`). larch-store-a's firmware ignored a one-time boot
  set from the running system twice, and a generic one-time `Pxe` boot, which
  starts the first network entry, an onboard port off the machines network,
  never reached the boot server (12 Dec 2026).
`spec.online` and `tuist.dev/reboot` still need AMT. Without either,
`PowerReachable` is `AMTNotActivated`.
Nothing powers on an edge while no edge is up: the edges need the firmware's
Restore On AC Power Loss (see `infra/rack-nodes/AGENTS.md`). The annotation
takes `cycle` (hard power cycle), `reset`, or `pxe` (a power cycle into the
network boot: the boot order cleared, the boot settings written back,
the configuration made the next one, and Force PXE Boot chosen, which boots the
firmware's first network entry). The operator makes
the change once, records it in `status.amt.lastPowerAction` and removes the
annotation. AMT answers on the management segment, where only the active edge
(the one holding the site's floating addresses) has an address, so the operator
tries the connected edges of the host's site (other edges first, the host itself
last), takes the first whose `ip route get` puts AMT's address on a link of its
own, and sends WS-MAN with digest authentication to AMT's address (`status.amt.address`) on its TLS port, 16993, through it: an activated AMT serves WS-MAN only there, with a self-signed certificate. The first power change pins that certificate's SHA-256 as `tls-sha256` in the `<host UUID>-amt` Secret, and later ones hold AMT to it; a reactivated AMT needs the key deleted.
It needs AMT activated and the host's `<host UUID>-amt` Secret, not the host itself:
a host that is off the tailnet is powered too. The MS-01's firmware keeps a fixed
boot order, the installed disk first, and rewrites `BootOrder` at every boot, so
a power cycle boots the disk; a reinstall requested for a host off the tailnet
uses `pxe` instead, and the install is published under the machine's SMBIOS
UUID (`status.amt.uuid`, from AMT) as well as its boot MAC, so the boot server
serves it to whichever NIC netboots. That needs the host's firmware set up to
netboot (network stack on); Secure Boot can stay on.

```bash
kubectl get rlh <uuid> -o jsonpath='{.status.amt}'
kubectl annotate rlh <uuid> tuist.dev/reboot=cycle
kubectl patch rlh <uuid> --type merge -p '{"spec":{"online":false}}'   # power it off
```

**Deleting a Machine** stops the host's kubelet and removes its certificate over
SSH (bounded, best effort), then deletes the Node, the egress Service and the
host key pins. A host that is off keeps its kubelet and re-registers its Node
when it returns; reinstall it to retire it. The host controller creates the
Machine again, which joins the host afresh: that is how to force a re-join.

```bash
kubectl get rlh                     # hosts: hostname, role, state, tailnet address, power
kubectl get rlh -o wide             # plus the boot MAC, the device, a published install's key, AMT and PowerReachable
kubectl patch rlh <uuid> --type merge -p '{"spec":{"reinstallGeneration":2}}'   # reinstall
kubectl delete rlh <uuid>           # retire a host the chart no longer declares
kubectl get rlm -o wide             # machines: node name, phase, last converge
kubectl describe rlm <name>         # HostConverged / TailnetReady / NodeReady, events
```

**Logs and exec.** The API server cannot reach a tailnet address, so each host
also gets a kubelet egress Service, `rack-linux-<host UUID>-kubelet`, outside the
ProxyGroup. The Tailscale operator runs a proxy Pod of its own for it, which
forwards every port to the host's tailnet address. The kubelet runs with
`--cloud-provider=external` and leaves the Node's addresses to the operator
(`rack_kubelet_address.go`): InternalIP is the tailnet address, ExternalIP the
proxy Pod's address while that Pod is Ready, and Hostname the host's name. The
staging API server dials ExternalIP first, so `kubectl logs`, `exec` and
`port-forward` go through the proxy, and the ExternalIP follows the Pod when it
moves. The operator also lifts `node.cloudprovider.kubernetes.io/uninitialized`
once the addresses are set, without waiting for the proxy. Until the proxy Pod
is Ready, `logs` and `exec` time out as for the Mac minis.

A host with `spec.clusterNetwork` is the exception: it runs Cilium, so the
control plane reaches its kubelet at the site's public address, which the
edges forward. Its InternalIP is that address, it has no ExternalIP, and the
operator deletes its kubelet egress.

**A host on the cluster network** (`spec.clusterNetwork`, rendered from a
host's `publicAddress`) runs Cilium instead of the rack-local bridge. Its
configuration (`rack_linux_converge.go`):

- drops the bridge conflist and the `cilium.io/no-schedule` registration label;
- runs the kubelet with `--node-ip=<publicAddress>`;
- holds that address on the `tuist-cluster` dummy (networkd);
- maps `<address>:4240` to it (`tuist_cluster_health`) for Cilium's health
  responder, which binds the node IP;
- SNATs its 8472/udp from `<address>` to it (`tuist_cluster_health`
  postrouting), so the VXLAN Cilium hands to `cilium_wg0` carries the
  InternalIP a WireGuard peer accepts. The site's edges then forward packets
  from their own WAN address on `machines0` (`accept_local`, loose rp_filter,
  `/etc/sysctl.d/99-tuist-cluster-tunnel.conf`, only on edges with
  cluster-network hosts); the masquerade matches only the machines prefix, so
  it leaves them alone;
- sets the Cilium nodes' `lxc*` rp_filter sysctl.

The operator removes the Cilium exclusion from an existing Node itself, since a
kubelet registers labels only once, and only once the host has applied the
configuration carrying the dummy (`clusterAddressApplied`: the agent's, or the
SSH converge's, applied hash equals the published one). Cilium binds its health
responder to the node IP once at start and never retries, so a Cilium that
starts before the address exists answers no node probe until it restarts. Every edge of the host's site renders
`tuist_cluster_forwards`: DNAT of 8472/udp, 51871/udp (Cilium's WireGuard), 4240/tcp and 10250/tcp on each
cluster-network host's public address to its address, from the set `nodes`.
`RackNodeConfig.clusterNodeSets` asks the node agent to keep that set equal to
the Cilium nodes' IPv4 InternalIPs and ExternalIPs (`racknode.ClusterNodeAddresses`): a Hetzner Cloud node, the control plane included, has only an ExternalIP. The
agent replaces it in one nft transaction when the Nodes change and every
reapply. The addresses stay out of the configuration and its hash, because a
hash change restarts the edge's kubelet, containerd and networkd. The file
declares the set and flushes only its chain, so reloading it keeps the
elements. A change to any host of a site wakes the site's edges
(`machinesForHost`). See "A storage node on the cluster network" in
[`infra/rack-nodes/AGENTS.md`](../rack-nodes/AGENTS.md).

```bash
kubectl -n tailscale-operator get pod -l tailscale.com/parent-resource=rack-linux-<host>-kubelet -o wide
kubectl get node <host> -o jsonpath='{.status.addresses}'
```

## Host macOS updates

The [macOS TCP clock runbook](macos-tcp-clock.md) records the October 26, 2026
long-uptime Tahoe incident, the safe binary installer, and the required drained
OS maintenance wave. Releasing an operator fixes the installer; it does not
upgrade the host kernel. Fleet provisioning OS families do not enforce a minimum
point release on already-adopted machines.

Host macOS updates are operator-run waves, one drained host at a time. They are
never automatic and not driven by MDM: NanoMDM cannot enforce update policy.
`bootstrap.Run` and the drift loop (`installSoftwareUpdatePolicy`, part of
`HostConfigHash`) write this into `/Library/Preferences/com.apple.SoftwareUpdate`
on every rented and rack host:

| Key | Value | Effect |
|---|---|---|
| `AutomaticCheckEnabled` | `true` | Catalog checks only. `softwareupdate --list` shows what the next wave installs |
| `AutomaticDownload` | `false` | No OS update is staged in the background |
| `AutomaticallyInstallMacOSUpdates` | `false` | No unattended OS install |
| `SplatEnabled` | `false` | Background Security Improvements wait for a wave. Each one restarts the host |
| `CriticalUpdateInstall` | `false` | Critical updates wait for a wave |
| `ConfigDataInstall` | `true` | XProtect, Gatekeeper and other data files keep installing: no restart, no OS version change |

`installSetupAssistantSuppression` writes `SkipSetupItems` (managed and local,
system-wide and for the auto-login user) plus the `DidSee*`/`LastSeen*` flags, so
the console session never opens on a Setup Assistant pane. Two panes change the
host when clicked through: "Update Mac Automatically" turns automatic installs
back on, and FileVault disables auto-login, which leaves Tart without a console.

- These are local preferences, honoured on macOS 26. `SplatEnabled` is
  undocumented (Apple's internal name for Background Security Improvements) and
  can change without notice. Re-check the table on the first macOS 27 host
  before its wave: Apple removes the `com.apple.SoftwareUpdate` MDM payload in
  27, and managed update policy moves to the
  `com.apple.configuration.softwareupdate.settings` declaration, which needs a
  DDM server beside NanoMDM.
- On an MDM-enrolled rack host ManagedClient owns `/Library/Managed Preferences`
  and can rewrite it. The durable form there is a `com.apple.SetupAssistant.managed`
  configuration profile, which NanoMDM can install.
- The `LastSeen*` flags lapse after a wave; `SkipSetupItems` does not. A pane that
  appears after a wave is missing from `setupAssistantSkipItems`: do not click
  Continue, add its key.

Check a host:

```bash
defaults read /Library/Preferences/com.apple.SoftwareUpdate
softwareupdate --history | grep -i -E 'xprotect|gatekeeper'
```

### Updating a rack host

An in-family update (a `_minor` in Apple's terms, such as 26.6 to 26.7) is one
annotation on the host's machine:

```bash
kubectl annotate rasm <machine> tuist.dev/os-update=26.7
kubectl get rasm -o wide          # OSUpdate and OSTarget columns
kubectl get rasm <machine> -o jsonpath='{.status.osUpdate}'
```

Setting it needs `tuist-fleet-unwedge`, which staging grants standing and canary
and production grant under a `tuist-<env>-write` elevation.

The controller moves `status.osUpdate.phase` through:

| Phase | What happens |
|---|---|
| `Preparing` | Checks the host is bootstrapped, reads its version, resolves the `softwareupdate` label for the target |
| `Draining` | Cordons the Node and waits for every pod on it to finish. The runners controller retires idle warm runners on a cordoned Node, so what is left are pods running jobs, which are never evicted |
| `Downloading` | Downloads the update on the drained host, so it never competes with a job for the uplink or the disk |
| `Installing` | Sets `cluster.x-k8s.io/skip-remediation` on the CAPI Machine and records the host's boot time, then installs and waits for the host to restart on the target version. The drift loop does not dial the host in this phase |
| `Converging` | Pushes the whole host config again, because the installer resets files it owns such as `/etc/pf.conf`. Waits for the push, a Ready Node and the auto-login console session |
| `Succeeded` | Uncordons, removes `skip-remediation`, clears the annotation |

Update one host, let it run real jobs, then do the next. Nothing sequences a
rack.

The update only lifts a cordon it placed and only removes a `skip-remediation`
it set. It marks its cordon with the `tuist.dev/os-update-cordon` Node
annotation and its `skip-remediation` with the value `tuist.dev/os-update`,
each in the same patch as the change itself, so an operator's own cordon or
`skip-remediation` is left alone.

**Refused without touching the host**, with the annotation cleared: a target in
another release family (see "Reinstalling a rack host"), a downgrade, a version Software
Update does not offer, a host that is not bootstrapped or holds a terminal
drift failure, and an SSH user with no secure token (`NoSecureToken`). A host
already on the target succeeds at once, unless an earlier update left its
cordon on the Node: then it goes through `Converging` and is uncordoned once
the host converges.

A newly enrolled host has no secure token for its SSH user: the only volume
owner is the MDM bootstrap token until that user first logs in at the login
window. Bootstrap configures auto-login, so restart the host once after its
first bootstrap and `sysadminctl -secureTokenStatus <sshUser>` reads ENABLED.

**Cancel** by removing the annotation during `Preparing`, `Draining` or
`Downloading`. The update stops its download first, and the Node is uncordoned
once the download has ended; while the host cannot be reached to stop it, the
cancel waits. Once `Installing` starts, the update runs to the end.

**Failures** are `phase: Failed` with a `reason` and a Warning event. Every
failure removes `skip-remediation`. `DownloadTimedOut` stops the download
before the update fails. The deadlines of the phases after the download hold
even while bootstrap or a config push keeps failing, because the reconcile
checks them before anything else. What happens to the Node depends on whether
the host changed:

| Reason | Node |
|---|---|
| `DownloadFailed`, `DownloadTimedOut`, `DownloadLost`, `InstallFailed` (exited before restarting) | Uncordoned: the host is unchanged |
| `InstallTimedOut`, `VersionMismatch`, `ConvergeFailed`, `ConvergeTimedOut` | Stays cordoned for a human; a NotReady Node goes back to the MachineHealthCheck |

Once an install has started, the drift loop pushes the whole host config again
however the update ends. To hand back a Node a failed update left cordoned, fix
the cause and set the annotation again rather than running `kubectl uncordon`,
which leaves the `tuist.dev/os-update-cordon` marker behind for a later update
to mistake for its own.

Reading the outcome on the host: each update's jobs log to
`/Users/Shared/tuist-os-update/<status.osUpdate.id>/`, which survives the
install. `/private/var/tmp` does not. Starting a job removes every other
update's directory.
Nothing in the cluster reports a host's macOS version outside
`status.osUpdate`, because `tart-kubelet` leaves `NodeInfo.OSImage` empty.

A host's version only changes this way while it has a Machine. A parked host
has neither the update policy nor the values-rendered SSH guard entries, so
unpark it and let it converge before updating it.

### Reinstalling a rack host

A move to another release family (27.0 from 26.x) is an erase and a fresh
install, one annotation on the host's machine:

```bash
kubectl annotate rasm <machine> tuist.dev/os-reinstall=27.0
```

It can also reinstall the version the host already runs, or an older one, as
long as `softwareupdate --list-full-installers` offers it. It wipes the host:
the host comes back without its Tart images and cache volume, so a warm runner
pulls the runner image again as soon as the host is back in service. An update
started before that pull finishes waits for it in `Draining`, because the
retired runner's Pod only goes once Tart has the image.

It shares `status.osUpdate` with the in-place update, with `reinstall: true`,
and replaces `Installing` with four phases:

| Phase | What happens |
|---|---|
| `Preparing`, `Draining` | As for an update, and the RackHost must record a `serial` |
| `Downloading` | `softwareupdate --fetch-full-installer`, about 18 GB and 9 minutes on the prototype |
| `Erasing` | Keeps tailscaled's state in the Machine's bootstrap Secret, then runs `startosinstall --eraseinstall`. The host restarts into the installer and comes back through automated enrollment, about 14 minutes on the prototype. Ends when the host answers with a new SSH host key |
| `Enrolling` | Dials without the pinned host key until the fleet key is accepted. Pins the new key only once the host reports the RackHost's `serial` and the target version, then marks the Machine not bootstrapped |
| `Bootstrapping` | The Machine bootstraps the host again. Restoring tailscaled's state brings it back as the same tailnet device, so its egress Service, metrics and VNC relay keep working; the kept state is dropped once bootstrap succeeds |
| `Restarting` | Only when the SSH user has no secure token yet: one restart, then a wait for the auto-login and the token it grants |
| `Converging`, `Succeeded` | As for an update |

Cancel by removing the annotation before `Erasing`; as for an update, the
installer download is stopped first.

| Reason | Node |
|---|---|
| `DownloadFailed`, `DownloadTimedOut`, `DownloadLost`, `EraseFailed` (exited before restarting) | Uncordoned: the host is unchanged |
| `EraseTimedOut`, `NotErased`, `EnrollTimedOut`, `HostIdentityMismatch`, `VersionMismatch`, `BootstrapTimedOut`, `RestartTimedOut`, `ConvergeFailed`, `ConvergeTimedOut` | Stays cordoned for a human |

`HostIdentityMismatch` means a host with another serial answers at the
RackHost's address after the erase; the key is not pinned and nothing else
touches that host. A reinstall that failed after the host came back on the
target is finished with `tuist.dev/os-update=<target>`, which converges and
uncordons without erasing again.

## Host Tart upgrades

Tart is upgraded and rolled back in place by the host-config drift loop, on
rented and rack hosts alike, with no drain and no Machine replacement. The image
carries every release in `TART_RELEASES` (Dockerfile) under
`/opt/tart/<version>/tart.tar.gz`. A host runs:

1. the release its Machine's `tuist.dev/tart-version` annotation names, else
2. `macosFleet.tart.version` (`CAPI_TART_VERSION`), else
3. the image's `TART_DEFAULT_VERSION`.

The resolved version and tarball are part of the host config, so changing any
of the three drifts exactly the hosts it changes. `installTart` puts the new
release beside the one running VMs use and switches `/usr/local/bin/tart` (see
[`macos-host-bootstrap/AGENTS.md`](../macos-host-bootstrap/AGENTS.md)). Those
VMs finish on the old binary and the new one manages them. An annotation naming
a release the image does not carry is ignored, with a `TartVersionUnavailable`
Warning event on the machine.

Roll a release out one host first, then per environment:

```bash
kubectl annotate samm <machine> tuist.dev/tart-version=2.41.1   # or rasm
kubectl get nodes -o wide   # CONTAINER-RUNTIME reads tart://2.41.1 once it lands
```

Then set `macosFleet.tart.version` for staging, canary and production in turn,
and remove the annotations. Roll back by pointing either back at the previous
release. Keep the version a fleet runs in `TART_RELEASES` until no environment
selects it, so a rollback never needs an image build. Before adding a release,
check its changelog against "Tart versions" in
[`tart-kubelet/AGENTS.md`](../tart-kubelet/AGENTS.md).

Tart is part of the runner runtime, so a lent rack host runs the borrowing
env's Tart: its `macosFleet.tart.version`, or a `tuist.dev/tart-version`
annotation on the `RackHostLease` in the borrowing cluster (see "A host lent to
another env"). An annotation on the lender's RackAppleSiliconMachine has no
effect on a lent host, so alder runs one Tart only when staging, canary and
production all select it.

## Host Tailscale upgrades

Mac hosts' `tailscaled` moves the same way as Tart, through the drift loop.
The image carries the default (`TAILSCALE_VERSION`) at
`/opt/tailscale/tailscale-darwin-arm64.tar.gz` and both it and
`TAILSCALE_NEXT_VERSION` under `/opt/tailscale/releases/<version>/`. A host
runs:

1. the release its Machine's (or lent host's `RackHostLease`'s)
   `tuist.dev/tailscale-version` annotation names, else
2. `macosFleet.tailscale.version` (`CAPI_TAILSCALE_VERSION`), else
3. the image's `TAILSCALE_VERSION`.

A pin never turns Tailscale on for a fleet without it, and one naming a release
the image lacks is ignored with a `TailscaleVersionUnavailable` event. Adding a
release to the image changes no unpinned host's hash; selecting it drifts
exactly the hosts that select it, `--machine-max-concurrent-reconciles` (4) at a
time. The push stops `tailscaled`, swaps the binaries and starts it again with
the same state, so each host is off the tailnet for a few seconds: its log
shipping, metrics scrapes, VNC relays and runner-cache routes resume when it
reconnects, and running VMs keep running.

A push that falls back to the tailnet (`SkipTailscaleInstall`) cannot swap
`tailscaled` under its own session. It stamps the host converged anyway, so
confirm the version rather than trusting the hash:

```bash
kubectl annotate rasm <machine> tuist.dev/tailscale-version=1.106.4   # or samm
# on any 1.106.4 node: a link with ML-KEM-768 reads wg-v1-ts-pqh-v1
tailscale status --json | jq '.Peer[] | {HostName, Protocol}'
```

The Tailscale admin console's Machines page (or the devices API's
`clientVersion`) lists every device's version.

The annotation is the switch and the revert, and neither needs a deploy: no
chart renders these objects, and the operators patch them by merge, so a
deploy keeps it. It wins over `macosFleet.tailscale.version` in either
direction. A host borrowed from another env is pinned on its `RackHostLease`
in the borrowing cluster.

```bash
kubectl -n <ns> annotate --overwrite samm|rasm|rackhostlease <name> tuist.dev/tailscale-version=1.106.4  # move
kubectl -n <ns> annotate --overwrite samm|rasm|rackhostlease <name> tuist.dev/tailscale-version=1.96.5   # revert
kubectl -n <ns> annotate --overwrite samm,rasm,rackhostlease --all tuist.dev/tailscale-version=1.96.5    # revert an env
```

The annotation starts a reconcile at once; the push takes about as long as a
drift push, and the host is off the tailnet for a few seconds. Move each env
by annotation, one host first, and set `macosFleet.tailscale.version` only once
every env runs the release, then remove the annotations. A Machine created
after a revert follows the fleet value, so annotate it too. Keep a release in
the image until no environment selects it.

Annotating a `samm` or `rasm` needs the write tier; a `rackhostlease` or `rlm`
needs `tuist-fleet-unwedge`'s patch on them (standing on staging, an elevation
on canary and production). RBAC cannot limit a patch to annotations, so that
grant also lets the write tier patch a lease's spec, which belongs to the
lender, and a RackLinuxMachine's. Patch only the annotation.

Confirm a link from the 1.106.3 operator proxies, which report no `Protocol`:
`tailscale whois --json <peer IP> | jq .Node.Cap` reads 152 for a 1.106 peer,
and `tailscale debug metrics` counts
`wireguard_handshake_hybrid_{initiator,responder}_completed` beside the
classical counters. On staging on 2026-12-05, a Scaleway mini's pin took 20 to
35 s from annotation to pushed hash and its revert 23 s; the xcresult VM's
ConfigMap switch and restart took 60 to 90 s to a Ready VM.

Rack Linux nodes install Tailscale from pkgs.tailscale.com at install time
(`rackinstall` seed), at whatever release is newest then. Their node
configuration pins it once `rackLinuxFleet.tailscale.version` or a
RackLinuxMachine's `tuist.dev/tailscale-version` names a release: the node
agent installs exactly that release, up or down, holds the package, and does it
before restarting containerd and the kubelet (any configuration change restarts
both). The install runs in a transient systemd unit, because the package
restarts `tailscaled` and the operator's own apply reaches the node over the
tailnet. An edge is one of its site's two subnet routers, so move one edge,
check `tailscale status` on it, then its pair. The annotation moves and reverts
a node without a deploy, as on the Macs, and wins over the fleet value:
`kubectl -n <ns> annotate --overwrite rlm <name> tuist.dev/tailscale-version=<release>`.
The node agent applies it within its 30-second poll; apt installs the release
in either direction. The operator honours a pin only when it is the fleet
release or is listed in `rackLinuxFleet.tailscale.allowedVersions`; any other
pin is ignored with a `TailscaleVersionNotAllowed` event, because the write tier
can set the annotation and an open pin would reach any published release. Add a
release to that list (a deploy) before pinning it.

Production's nodes ran these releases before any was pinned (read from the
admin console on 2026-12-04). They are the revert targets for the first move:

| Nodes | Release |
| --- | --- |
| ber1-edge-a, ber1-edge-b, ber1-store-a | 1.104.5 |
| larch-edge-a, larch-edge-b, larch-store-a | 1.104.7 |

## Module layout

```
infra/cluster-api-provider-tuist/
├── api/v1alpha1/
│   ├── groupversion_info.go
│   ├── scalewayapplesiliconmachine_types.go (+ …template)
│   ├── ovhdedicatedmachine_types.go (+ …template)
│   ├── racklinuxhost_types.go / racklinuxmachine_types.go / racklinuxcandidate_types.go
│   ├── tuistcluster_types.go
│   └── zz_generated.deepcopy.go
├── controllers/
│   ├── macos/
│   │   ├── scalewayapplesiliconmachine_controller.go
│   │   ├── rackapplesiliconmachine_controller.go  # rack-owned minis
│   │   ├── rack_os_update.go        # tuist.dev/os-update and os-reinstall: macOS updates
│   │   ├── rackhost_controller.go   # physical inventory: power, quarantine expiry
│   │   ├── rackhost_power.go        # a host's outlet through its RackPDU
│   │   ├── rackcard.go              # what RackPDU and RackATS share: root key, Secret, pin, egress Service, Eaton admin login and rotation, logout, release
│   │   ├── rackcard_backoff.go      # refused logins back off, one minute doubling to an hour
│   │   ├── rackpdu_controller.go    # RackPDU: adoption, outlets' startup state, drift
│   │   ├── rackats_controller.go    # RackATS: adoption, preferred source, observation, drift
│   │   ├── rackats_card.go          # the atsCard seam and its Eaton (Network-M2/M3 REST) implementation
│   │   ├── rackats_metrics.go       # capt_rackats_* series
│   │   ├── racksite_controller.go   # RackSite: the contracted power step in effect
│   │   ├── racksite_power.go        # power-aware admission: chain and site budgets, the tuist.dev/power-budget taint
│   │   ├── rackhost_machine.go      # each host's Machine: create, adopt, park, remediate
│   │   ├── rack_lend.go             # lending a host (RackHost lendTo): offer, drain, hand over, return
│   │   ├── rackhostlease_controller.go  # borrowing a host: accept, take over, drift, release
│   │   ├── rack_lease_clients.go    # the borrowing clusters' clients, from their kubeconfig Secrets
│   │   ├── rack_lease_drain.go      # a lease's cordon and the jobs it waits for
│   │   ├── rack_lease_site.go       # site requests: power cycles and macOS updates a borrower asks for
│   │   └── hostagent.go             # what both macOS kinds share once a host
│   │                                # is in hand: drift bookkeeping, terminal-
│   │                                # failure rules, sizing overlay, egress Service
│   ├── scalewayapplesiliconmachine_controller.go
│   ├── tuistcluster_controller.go
│   ├── fleetspread_controller.go
│   ├── orphan_reclaimer.go
│   └── linux/      # the Linux fleet kinds (OVH / Vultr / rack)
│       ├── ovhdedicatedmachine_controller.go
│       ├── racklinuxhost_*.go       # rack hosts: install, Machine, AMT, power, retirement
│       ├── racklinuxmachine_controller.go / rack_linux_converge.go  # rack join + converge
│       ├── racklinux_candidates.go  # tidies what the rack boot servers list
│       ├── linux_cloudinit.go       # shared self-join script + kubelet config (Layers 2+3)
│       ├── kubelet_config_drift.go  # zero-downtime re-push of kubelet config to Ready nodes
│       ├── kata_runtime_drift.go    # detect + repair a node that joined without the kata runtime
│       ├── kata_shared_memory.go    # /dev/shm ceiling for Kata guest RAM + the host-config proof
│       ├── kata_virtiofs.go         # virtiofsd file budget (fs.nr_open + Kata config.d drop-in)
│       ├── kata_block_rootfs.go     # opt-in devmapper rootfs for kata-qemu (thin pool on /data, virtio-blk)
│       ├── kata_block_rootfs_inplace.go # drain-and-convert a Ready box to it, one slot at a time
│       └── kata_kvm.go              # install + prove the KVM guest kernel, label tuist.dev/kata-kvm
├── internal/
│   ├── power/        # PDU / smart-plug drivers, eaton and shelly (the rack's remote reboot), the Eaton ATS reads; eatontest fakes a PDU card and an ATS card
│   ├── redfish/      # a rack x86 server's BMC over Redfish (AMI MegaRAC on the ASUS RS501A): inventory, BIOS baseline, accounts, virtual CD, boot override, power; redfishtest fakes that BMC
│   ├── rackcard/     # a rack power card's passwords, derived from the root key
│   ├── scaleway/     # Scaleway SDK wrapper
│   ├── rackinstall/  # a rack host's autoinstall seed, iPXE script, install stick, and the preinstall image's deploy and resident seeds
│   ├── rackboot/     # the rack boot server: TFTP/HTTP netboot, seeds, announcements; with Internet, only sealed seeds and declared hosts' announcements
│   ├── racknode/     # makes a rack Linux host the node its RackNodeConfig describes
│   ├── rackseed/     # a rack host's seed, sealed to its pinned TPM; rackseedtest is a TPM in software
│   ├── tailnet/      # Tailscale API: devices and join keys
│   ├── credentials/  # fleet SSH keys + per-machine kubelet identities
│   └── bootstrap/    # SSH-driven kubelet/tart-cri install
├── cmd/manager/    # controller-manager entry point
├── cmd/rack-boot/  # the rack boot server, run on a rack's edge nodes; --internet runs it on the cloud for preinstalled boxes
├── cmd/rack-bmc/   # adopts and drives a rack x86 server through its BMC (inventory, check/apply the BIOS, BMC and IPMI baseline, rotate, cd, boot-once, power)
├── cmd/rack-node/  # applies a rack node's configuration, reads its TPM, asks for its seed
├── cmd/rack-seed/  # renders a seed for rack:write-install-usb, or with -preinstall the preinstall image's
├── cmd/rack-card-password/  # derives a rack power card's password for rack:card-password
├── config/
│   └── rbac/       # ClusterRole for the manager
├── Dockerfile      # cross-builds the darwin/arm64 host artifacts (tart-kubelet,
│                   # tuist-log-shipper, tailscale) alongside the linux manager,
│                   # rack-boot and the signed iPXE it serves
└── AGENTS.md (this file)
```

CRDs live in [`infra/helm/tuist/crds/`](../helm/tuist/crds/) so Helm
installs them on first `helm install`. Helm 3 skips that directory on
upgrades, so the deploy workflow re-applies it every run
(`kubectl apply -f "$HELM_CHART_PATH/crds/"` in
[`server-deployment.yml`](../../.github/workflows/server-deployment.yml)) —
schema changes ship with the deploy that carries them, no operator step.

A schema change is therefore a live change to what the apiserver accepts,
including for the CRs **CAPI clones on its own**. Adding a required field
to a machine spec makes every MachineTemplate that predates it un-clonable,
which surfaces as `InfrastructureTemplateCloningFailed` on the next
MachineSet scale-up rather than at deploy time — and Helm does not backfill
the field onto a live template (it patches these CRs manifest-to-manifest,
so a field the live object never received is never added). Prefer an
optional field with a controller-side default over a required one.

## Bootstrap-time capabilities, and the once-at-bootstrap trap

The Linux self-join is rendered **once**, at bootstrap
(`renderLinuxBootstrapScript`), by whichever provider pod holds the leader lease
at that moment. Once a run has completed, nothing applies it again. That makes
every capability the script installs a one-shot decision, and it fails in a way
that looks like anything but a provisioning bug.

The SSH form can still be *dialed* twice. A successful bootstrap is recorded
only by the Machine's status patch, and a provider pod that terminates between
the SSH run and that patch leaves the next reconcile to dial the host again.
The script therefore opens with a guard: a host whose
`/var/lib/tuist/joined-node` names this node and whose kubelet is active exits
0, and the marker is written as the script's last step. Re-running the join on a
live node deletes Cilium's sysctl drop-ins, re-applies the distribution's
`rp_filter` defaults and restarts containerd. On 2026-10-16 that happened to
the second `kura-scw-fr-par` box, and the kubelet could not reach any pod on it
for about five minutes.

During a rolling provider upgrade the chart applies the new provider Deployment
and the fleet MachineDeployments in the same release. With `maxUnavailable: 0`
the OUTGOING pod keeps the lease until it terminates, so a Machine created in
that window is bootstrapped by the OLD build — which decodes the CR fine and
silently drops any spec field its Go struct does not have. On 2026-08-31 that
put `kataRuntime: true` boxes into production and canary bootstrapped by
`capi-scaleway@0.27.0`: Ready nodes, right pool, right taints, every DaemonSet
running, no error logged anywhere, and not one job taken — because the
`kata-qemu` RuntimeClass selects on a node label the old self-join never wrote.
It read as a scheduling bug for about an hour and was cleared by hand with
`kubectl delete machine`.

Two things follow, and both are load-bearing:

**Ordering cannot fix this inside one Helm release.** A `pre-upgrade` hook runs
before the new provider image is applied, and moving the fleet
MachineDeployments into a `post-upgrade` hook would take them out of the release
(hook resources are not tracked, and the default delete policy would reap them).
Splitting the provider into its own release ahead of the chart would work but
serializes every deploy behind a rollout that can wedge it. Convergence, not
ordering, is the answer.

**`strategy: OnDelete` means a spec change never rolls the fleet either.**
Flipping a bootstrap-time field on an existing MachineDeployment reaches exactly
zero live machines. So in-place repair is not just the nicer fix — it is the only
mechanism that converges at all.

### Adding a bootstrap-time capability

Anything the self-join installs that the node's schedulability depends on needs
all three of these, or it inherits the trap:

1. **An observable on the Node.** The check must read what actually decides the
   outcome — for kata that is the `katacontainers.io/kata-runtime` label the
   RuntimeClass selects on, not a provider version or a status flag, so a node
   that passes the check is one the scheduler will really place Pods on.
2. **A check on the Ready path**, next to `reconcileLinuxKataRuntimeDrift`, that
   reconciles that observable against the spec. Both paths render from one
   `hostOptions` builder (`ovhdedicatedmachine_controller.go`) so a new field
   reaches the bootstrap and the repair together rather than by remembering two
   call sites.
3. **A repair that is additive, never a re-bootstrap.** These boxes run live
   jobs, and the Kura cache boxes hold local state a reinstall destroys. The kata
   repair installs the runtime, registers the containerd handler, re-renders the
   kubelet unit, and restarts *containerd only* — which does not kill running
   containers, since their shims outlive it and reattach. It touches no apt
   source, no kubelet install, no `/data` mount, and never the kubelet itself, so
   it needs no drain, and it restarts unconditionally so that "the script exited
   0" always means "the running daemon loaded this config" (a restart skipped
   because the config file already looked right would let a stale daemon pass
   every file check). Order the steps so that **nothing that advertises the box
   to the scheduler runs before the proof**: here the runtime is verified first,
   the kata-labelled kubelet unit is written last, and the controller patches the
   live Node only on the script's exit status. Advertising an unrepaired box
   turns "no Pod ever schedules" into "every Pod wedged in ContainerCreating",
   which is harder to diagnose and burns the job instead of queueing it.

Note the trap is not OVH-specific. `VultrMachine` shares this renderer and
the same once-at-bootstrap property; only `OVHDedicatedMachine` carries a bootstrap-time capability today.

A repair that cannot complete must stay loud rather than retry quietly. The
`KataRuntimeReady` condition is marked False the moment the gap is observed,
before any SSH, and the `capt_node_kata_runtime_ready` gauge (0 = requested but
missing or unverified) is what the **Runner Box Missing Kata Runtime** rule alerts on
(Grafana Cloud, Alerts folder, `Runners` group, `for: 20m`, routed to Slack like
its siblings). `Machine.Status.Ready` is deliberately left alone: the node is a
healthy Kubernetes node, and failing it would make CAPI churn a box that needs a
two-minute in-place fix.

Kata's virtio-fs configuration backs guest RAM with files in `/dev/shm`. The
Linux default tmpfs ceiling is half of host RAM, below the runner node's
allocatable memory: concurrent guests can exhaust it while the host still has
free RAM, causing QEMU `kvm run failed Bad address` failures. The shared-memory
setup in `controllers/linux/kata_shared_memory.go` grows that ceiling to
`MemTotal`, preserves larger custom ceilings and mount flags, and verifies the
result. This changes a ceiling; it does not preallocate memory.

virtiofsd also bounds how many files a runner job can keep. It holds one host
descriptor for every inode the guest has cached, and Kata starts it without
`--rlimit-nofile`, so its budget is virtiofsd's default of min(1,000,000,
`fs.nr_open`). Once that is spent it answers the guest with EMFILE, whatever the
guest process's own rlimit is (job steps get 1048576). Measured 2026-10-22: a
job creating files on the rootfs failed at ~990k cached inodes while holding 7
descriptors, and the server `Seed` job peaks at ~888k (831k ClickHouse part
files), which is why it intermittently failed with ClickHouse
`Too many open files`. `controllers/linux/kata_virtiofs.go` writes
`/etc/sysctl.d/90-tuist-kata-virtiofs.conf` (`fs.nr_open = 4194304`), applies
and verifies it, and only then installs the Kata drop-in
`/opt/kata/share/defaults/kata-containers/config.d/50-tuist-virtiofs.toml`,
which repeats Kata's default `virtio_fs_extra_args` and adds
`--rlimit-nofile=4194304`. The order matters: virtiofsd exits when the value
exceeds `fs.nr_open`, which would fail every new Kata Pod. virtiofsd reads its
arguments when a Pod starts, so new Pods pick it up without restarting
containerd; running Pods keep the old budget until they are replaced. Every
cached inode also pins host kernel memory outside the Pod's cgroup, which is
why the budget is four times the default rather than unbounded.

The same sysctl file pins the kernel default dirty ratios
(`vm.dirty_ratio = 20`, `vm.dirty_background_ratio = 10`). A 256 MiB host-wide
`vm.dirty_bytes` cap (2026-11-18) kept virtiofsd's dirty page cache inside an
exclusive-CPU Pod's headroom, but it throttled every host writer: the runner
cache-volume agent's snapshot compression went from about 4 s to 95 s and
checkout publication timed out, which failed canary acceptance. Do not reintroduce a
host-wide byte cap; writing a ratio zeroes it, so the repair's `sysctl -p` lifts
it on running hosts. With the defaults, exclusive-CPU Pods are again exposed to
that QEMU OOM.

The alternatives were rejected. A pod-template `ulimit` changes nothing, since
the guest process limit is already high. `--inode-file-handles` would avoid the
descriptors only for filesystems with decodable file handles, which the
container rootfs (overlayfs without `nfs_export`) is not, and that rootfs is
where ClickHouse keeps its data. A stricter `virtio_fs_cache` mode would slow
every metadata-heavy build.

Bootstrap installs `tuist-kata-shared-memory.service`, ordered before containerd,
and the virtiofsd files. The Ready-path repair installs and runs both on
existing OVH Kata hosts without restarting containerd, kubelet, or guests. Only
a successful repair stamps `tuist.dev/kata-host-config` on the Node with the
hash of the shared-memory script and unit and the virtiofsd sysctl and drop-in,
plus `status.nodeInfo.bootID`. A changed configuration or boot invalidates that
proof; it is not continuous detection of manual changes within the same boot.
Missing proof sets `KataHostConfigUnverified`; a failed repair sets
`KataRuntimeRepairFailed`, leaving the machine Ready and the existing runtime
label intact. Non-Kata fleets are unaffected. The Hetzner worker template in
`infra/k8s/clusters/bare-metal.yaml` installs identical files for new workers
(checked by a test); existing Hetzner workers do not use this OVH repair path.

`spec.kataBlockRootfs` (Helm `ovhFleets.<fleet>.machine.kataBlockRootfs`, on
in staging only) gives kata-qemu containers a devmapper rootfs, which the guest
mounts as ext4 over virtio-blk, instead of the overlayfs snapshot shared over
virtio-fs. A Redis `make -j5` in a 4 vCPU staging VM took 24.8 s instead of
35.4 s. `controllers/linux/kata_block_rootfs.go` keeps the thin pool in
preallocated loop files under `/data/kata-devmapper`, sized to leave room for the runner cache volume and brought up before
containerd by `tuist-kata-devmapper.service`, fills in containerd's devmapper
section, sets `snapshotter = "devmapper"` on the kata-qemu handler only, and
installs the Kata drop-in `50-tuist-block-rootfs.toml`. The loops use direct
I/O, and the drop-in has QEMU drop the guest's flushes (passed through, each
was an fsync of `/data`'s md RAID1 and apt installs ran about 12 s slower than
over virtio-fs) and open the thin devices through the host page cache
(`block_device_cache_direct = false`): with O_DIRECT the job's work directory
and `/tmp`, which live in this rootfs, wrote back straight to md4, and
concurrent GitHub Actions cache saves saturated it. The drop-in names
`/opt/kata/bin/qemu-system-x86_64-tuist` as the hypervisor, a wrapper that
starts QEMU with `-global virtio-blk-device.write-cache=off`, so the guest stops
sending flushes `noflush` discards anyway (fsync 44k to 75k per second), and
with every virtio-blk device on one polling iothread, which cuts a request's
round trip from about 8.8 to 5.8 µs (fsync 74k to about 110k). Kata's own
`enable_iothreads` is slower; keep it off. Each idle iothread waits in
`io_uring_enter` with poll requests in flight, which the 6.8 kernel counts as
iowait, so host IO PSI (`node_pressure_io_*`) and CPU iowait read near one
blocked task per running VM even on an idle disk. Judge host disk contention by
md4/NVMe busy time and latency, or guest PSI, not host IO PSI. Write
the wrapper before the drop-in, and never keep it without `noflush`: without it
write-through flushes the host after every write. runc Pods keep
overlayfs. A fresh join sets it up; on the Ready path
`kata_block_rootfs_inplace.go` converts a box that joined without it, with no
reinstall. It probes the box first (pool active, handler snapshotter, drop-in,
`ctr plugins ls` shows devmapper `ok`) and stamps a passing box
`tuist.dev/kata-block-rootfs=<revision>` without draining it. A converted box
whose drop-in is out of date gets the new one written in place, also without a
drain (the shim reads it for each new sandbox); bump the revision to make
stamped boxes probe again. Otherwise it takes a
rollout slot (`tuist.dev/kata-block-rootfs-converting` on the Node; at most
`--linux-rollout-max-draining`, shared with the kubelet config re-push's
`tuist.dev/kubelet-config-draining`, across the cluster), cordons, waits for
runner jobs like a release does, runs the setup and restarts containerd, then
stamps and uncordons. The Machine's template (`cluster.x-k8s.io/cloned-from-name`)
decides, since the fleets are OnDelete and the Machine spec is a copy. A failed
conversion keeps the box cordoned with `KataBlockRootfsReady=False`
(`ConversionFailed`). `tuist.dev/kata-host-config` does not cover it. Kata runner Pods carry the
`io.containerd.cri.runtime-handler: kata-qemu` annotation (runners-controller
`podtemplate`), so the kubelet pulls their images straight into devmapper; a
Pod without it pulls into overlayfs, and containerd unpacks the image into
devmapper again on its first container start. The Hetzner worker template does
not have it.

Nested virtualization (`controllers/linux/kata_kvm.go`) follows the same
proof shape on every OVH Kata host, after the runtime and host-configuration proofs
hold. The repair downloads the pinned `kata-kvm-kernel@` release, checks it
against the `.sha256` beside it, links it at
`/opt/kata/share/kata-containers/vmlinux-tuist-kvm.container`, and writes the
`config.d/50-tuist-kvm.toml` drop-in that adds `kernel` to Kata's
`enable_annotations` (a drop-in array replaces the base one, so it restates
Kata's defaults). It then checks `kvm_amd`/`kvm_intel` `nested`, and only on
success labels the node `tuist.dev/kata-kvm=true` and stamps
`tuist.dev/kata-kvm-config` with the setup hash and boot ID. The host's
`/dev/kvm` mode is not touched; the runners-controller's device plugin sets the
container node's mode through CDI. A host whose KVM refuses nesting records
`<revision>:unavailable` and is not retried until it reboots or the setup
changes. Any lapse withdraws the label before re-verifying, and a KVM failure
marks only `KataKVMReady`, never `KataRuntimeReady`. Deliberately not part of
the first-boot self-join, so a node's join never depends on this download.
Hetzner workers get no KVM kernel and so never carry the label.

Alerts for this operator are Grafana-managed rules, created in Grafana Cloud
rather than checked in: managed clusters run no Prometheus Operator, so there is
no `PrometheusRule` to render. Add a new one alongside the existing `capt_*`
rules in the `Runners` group and put the reasoning in the rule's own
`description` annotation, which is where its siblings keep theirs.

## Node extended resources

The Linux machine controllers patch two integer extended resources onto the
Nodes they own (`controllers/shared/node_egress.go`, `node_memory.go`), both
re-applied every reconcile so a kubelet re-registration that resets status
cannot strand them. Each exists because the scheduler's native bin-pack cannot
see the quantity in question:

- `tuist.dev/egress-mbps` — the box's public egress budget, which Kubernetes has
  no concept of. On OVH it is derived from what the box reports, seeded by the
  machine's `EgressBudgetMbps` (see below); Vultr takes the spec value directly.
  The helper treats zero as "withdraw the capacity", so both kinds can retire
  a budget.
- `tuist.dev/memory-ceiling-mib` — a bounded multiple
  (`MemoryCeilingOversubscription`) of the node's own allocatable memory.
  Kura cache pods run a memory *ceiling* above their *floor*, so their ceilings
  oversubscribe the box while `requests.memory` only bin-packs the floors. This
  is what bounds that overlap, keeping the worst case within what kernel reclaim
  can absorb instead of what the OOM killer has to resolve.

Consumers request the matching resource with request == limit (extended
resources are integer and non-overcommittable). A pod that requests one on a
node that does not advertise it never schedules, which is why both are opt-in
on the consumer side.

### Per-box egress discovery (OVH)

`EgressBudgetMbps` reaches a machine from its MachineTemplate, so every box a
MachineDeployment clones carries the same number — wrong the moment a region
holds mixed hardware (a box on a purchased uplink upgrade, a slower one added
later). Over-stating a box fails silently: the scheduler bin-packs floors the
wire cannot deliver and the egress-tree agent rates its HTB root to match.

The OVH reconciler therefore reads each box's public egress limitation
(`bandwidth.OvhToInternet` on `/dedicated/server/{serviceName}/specifications/network`,
`internal/ovh/client.go`) and lets it raise the node's budget. The policy is
`shared.DecideEgress` (`controllers/shared/egress_policy.go`), a pure function of
the configured budget, what the node was last set to, OVH's last usable reading
and the two annotations below; `controllers/linux/ovh_egress.go` feeds it and
patches the node. Everything the decision depends on lives in `status.egress`, so
a failed node patch or an operator restart simply retries from status.

Rules, in priority order:

1. **`spec.egressBudgetMbps` ≤ 0 — ungoverned.** The capacity key is removed from
   the node, `status.egress` is cleared and the pin is ignored. Give the machine a
   budget to bring it into egress governance.
2. **`tuist.dev/egress-mbps-override: "<mbps>"` — pinned.** The node advertises the
   pinned value in either direction, whatever OVH says and even with discovery
   disabled. The pin is temporary: remove it once spec and/or OVH's reading are
   known to be right, and the node re-derives from those (rules 3–4), never from
   the pinned number. `status.egress.source` is `manual` while pinned. A value
   that is not a positive integer is ignored.
3. **The configured budget seeds and raises.** A machine's budget starts at
   `spec.egressBudgetMbps`; raising it on a live CR raises the node. Lowering it
   alone changes nothing — nothing lowers on the controller's own authority — and
   takes effect only when the budget is next re-derived, i.e. after a pin.
4. **A reading above the budget raises it; a reading below is recorded, not
   applied.** OVH's contractual bandwidth shrinks only because someone downgraded
   the plan, whereas a wrong-low reading (a blip, a partial response, a
   throttled box) is plausible and expensive. `status.egress.reportedMbps` and
   `capt_egress_reported_mbps` carry the standing disagreement.
5. **`tuist.dev/disable-egress-discovery` (presence only) — frozen.** No reads,
   no raises; the node keeps the budget it has. Discovery resumes, with an
   immediate read, when the annotation is removed. CAPI's SSA propagation owns
   only annotation keys the MachineSet template sets, so a hand-set key survives;
   putting it in a MachineDeployment template makes it fleet-wide.

**Accepting a reduction** is pin (the node drops now), lower `spec.egressBudgetMbps`
on the machine and in the fleet values (durable, and right for the next clone),
unpin (the node lands on the reading). Unpinning before lowering the budget lands
on the configured value — the floor — which is where rule 3 puts it.

**Check what is already allocated before pinning downward.** `tuist.dev/egress-mbps`
is an integer extended resource requested with `request == limit`, so it is not
overcommittable — but lowering a node's capacity below the sum of what its pods
hold is not refused and evicts nothing. The node sits over-allocated until the
next admission decision (a kubelet restart, a pod restart, a reschedule), and then
those pods fail admission with `OutOfExtendedResource`.

```
kubectl describe node <name> | grep -A12 'Allocated resources'
```

If the number you are about to pin sits below that total, move the excess cache
pods first. The same applies to removing the budget (rule 1).

**Reading the state.** `kubectl get odm` shows `EGRESS` (what the node was set
to), `EGRESSSOURCE` (`configured` / `discovery` / `manual`) and, with `-o wide`,
`EGRESSREPORTED`. The `EgressDiscovered` condition reports the last OVH read:
`True` when a usable reading is cached; `False` with `ReadFailed` (message carries
the consecutive-failure count and the last error), `Unresolved` (OVH answered but
with no bandwidth block or a unit we do not convert — the raw unit/value is in the
message) or `Disabled`. A box whose reads keep failing or keep coming back wrong
is what the disable annotation is for.

Reads are bounded by `status.egress.attemptedAt`: one a day after any answer,
one every 10 minutes while calls fail. Neither a failed call nor an unusable
answer overwrites the last usable reading. The reading records the box it came
from, so a machine re-adopted onto a different service is read again rather than
rated from its predecessor's number, and its budget restarts from the configured
value. Events (`EgressBudgetIncreased` / `EgressBudgetReduced` /
`EgressBudgetRemoved`) fire when the node's advertised budget actually moves,
naming both numbers and what decided the new one.

Three gauges, labelled `provider`, `node` and `fleet` (`node` is what joins them
against `kube_node_status_capacity{resource="tuist_dev_egress_mbps"}`):
`capt_egress_reported_mbps` (what the provider says, plus `service` and `tier`),
`capt_egress_configured_mbps` (the spec value) and `capt_egress_advertised_mbps`
(what was patched onto the node, plus `source`). All three are republished from
status on every reconcile, so an operator restart costs at most one reconcile of
gap rather than a day. `reported < advertised` is the standing disagreement
worth a dashboard.

Three things about OVH's response are load-bearing (`internal/ovh/client.go`):
`connection` and `vrack.bandwidth` sit next to the field we read and report the
switch link (25 Gbit/s on every box we run), so keying off either over-commits
the public path; the value is a `{unit, value}` pair whose unit is a free-form
string, so the bare number would advertise 5 Mbps for a box reported as
"5 Gbps"; and every field is nullable, so an absent bandwidth block is an
ordinary answer that resolves to zero.

## Host SSH for orbs on OVH Linux hosts

`reconcileHostSSH` (`controllers/linux/host_ssh.go`) is the Linux side of
macos-host-bootstrap's `installHostSSH`: the hidden `tuist-diag` user, the
CA from `--host-ssh-ca-public-key`, the principal `diag@<Machine>` and an
`sshd_config.d` drop-in. infra/AGENTS.md "SSH to a macOS host from an orb"
describes the whole flow.

- It runs last on the OVH Ready path and is never a return path: diagnostic
  access must not hold another repair. It restarts nothing and reloads sshd
  only after `sshd -t` and `sshd -T` pass. A script that fails exits 3 after
  removing the CA and principals file, which sshd reads at each login.
- `tuist.dev/host-ssh` on the Node is the hash of the script that last ran,
  so a CA change rolls to every node on its next resync. A host that rejected
  the script gets `tuist.dev/host-ssh-failed` with that hash and is retried
  only when the script changes; an unreachable host is retried every resync.
- Root may run only commands that can neither run another, write, nor print
  a file. GNU du's `--files0-from` prints the file it reads, so du stays
  behind its sudoers regular expression, and ctr is pinned to its listings.
  `TestHostSSHSudoAllowlist` checks this; never add a cleanup command or a
  content reader without the reviewers who own the host's data.
- Nothing of tuist-diag's outlives the grant: its home is root's and
  recreated empty on every run, the drop-in's `Match User tuist-diag` block
  turns off `authorized_keys` and forwarding (and ends with `Match all`; the
  install fails if `sshd -T` for another user changes), cron and at deny it,
  and the `tuist-diag-guard` timer reloads the nftables rule that rejects its
  sockets' packets and kills its processes unless one of them has a root
  `sshd` parent younger than `hostSSHMaxSessionSeconds` (tuist-diag can fake
  a title or stay young, not a root parent). Any failing step, `nft`
  missing included, removes certificate login and exits
  `hostSSHRejectedStatus`, so the Node is marked failed and not retried
  until the script changes; clear `tuist.dev/host-ssh-failed` to retry one.
  `TestHostSSHDropInConfig` and `TestHostSSHGuard` check both halves.

## sshd stays reachable on Linux hosts

Every repair the operator makes to a Linux host (kubelet config, private-network
membership, Kata, containerd quota) arrives over SSH, and kubelet stays Ready
when sshd is down, so a host without sshd silently stops converging. Ubuntu 24.04
socket-activates sshd: once ssh.service starts five times within 10s it fails
with `start-limit-hit`, ssh.socket fails with `service-start-limit-hit`, and
nothing listens on `:22` until someone runs `systemctl reset-failed`. Package
upgrades and a temporarily broken `sshd_config` under internet scanner traffic
both get there.

`internal/sshd` holds `10-tuist-no-start-limit.conf` drop-ins for both units:
`StartLimitIntervalSec=0` on each, plus `RestartSec=5s` on the service so a
failing sshd retries every 5s instead of spinning. On the SSH-bootstrapped
hosts, `sshStartLimitDropIns` (`controllers/linux/linux_cloudinit.go`) writes
them: the self-join writes them, and the kubelet config re-push writes them and
runs `systemctl daemon-reload`. Their content is part of
`desiredKubeletConfigHash`, so changing them rolls to every Ready node. A rack
Linux host's install writes them into the installed system
(`internal/rackinstall`), and its converge keeps them in the `units` group,
which the node agent loads with `systemctl daemon-reload`; they are in the
converge's hash, so changing them rolls to every rack host. Neither the re-push
nor the converge restarts sshd, because both run over the session sshd serves.
A host whose `:22` is already dead cannot receive them. Recover it out of band
with `systemctl reset-failed ssh.service ssh.socket && systemctl start ssh.socket`.

## No password login on Linux hosts

The fleet logs in with keys and tuist-diag with a certificate, but the OVH and
Vultr installs leave the stock global `sshd_config`, and the OVH bootstrap user
may hold a password (the fleet sudo password the self-join uses once). `sshNoPasswordsDropIn`
(`controllers/linux/linux_cloudinit.go`) writes
`/etc/ssh/sshd_config.d/001-tuist-no-passwords.conf` (`PasswordAuthentication
no`, `KbdInteractiveAuthentication no`) in the self-join and the kubelet config
re-push. sshd keeps the first value it reads and Ubuntu includes
`sshd_config.d` first, so 001 wins over cloud-init's `50-cloud-init.conf`; a
`Match` block can still override it. The script then requires `sshd -t` to
accept the config (otherwise it removes the drop-in and fails) and `sshd -T` to
show both settings for root and an ordinary user, and only then reloads
ssh.service, which keeps established sessions, including its own. A failure
fails the push, so the node is not stamped. The content is in
`desiredKubeletConfigHash`, so it reached every Ready node through one
re-push. Rack hosts get the same from their install (`allow-pw: false`).
`TestSSHNoPasswordsDropInTurnsPasswordLoginOff` runs it against a real sshd when
`TUIST_TEST_SSHD` names one.

## Host OpenSSH: post-quantum key exchange

The operator's SSH client (`golang.org/x/crypto/ssh`) offers
`mlkem768x25519-sha256` but not `sntrup761x25519-sha512`, and Ubuntu 24.04's
OpenSSH 9.6 offers only the latter, so its connections to OVH and Vultr hosts
(public addresses, off the tailnet) use classical `curve25519-sha256`. The
image carries `/opt/openssh-noble`: Ubuntu 26.04's OpenSSH source package
rebuilt for noble unchanged (Dockerfile `openssh-noble-builder`, pinned by
source sha256; same config paths, units and socket activation as noble's).
`reconcileHostOpenSSH` (`controllers/linux/host_openssh.go`) switches a host
by its Machine's annotation, last on the OVH and Vultr Ready paths and never
as a return path:

```bash
# On (one host), and the no-deploy revert to noble's own packages:
kubectl -n <ns> annotate --overwrite ovhdedicatedmachine <name> tuist.dev/openssh=backport
kubectl -n <ns> annotate --overwrite ovhdedicatedmachine <name> tuist.dev/openssh=stock
# (vultrmachine for Vultr hosts). Removing the annotation leaves the host as it is.
kubectl get node <name> -o jsonpath='{.metadata.annotations.tuist\.dev/openssh-applied}{"\n"}'
```

- No annotation, an unknown value, or `backport` on an image without the
  packages never dials the host, so the code ships dark. Annotations live on
  the Machine, which deploys do not reset.
- The provider pipes the packages over its pinned SSH connection, and
  `host_openssh.sh` runs as the transient oneshot unit `tuist-openssh-switch`,
  so a dropped connection cannot stop it half way; the next reconcile finds
  the result. It refuses (exit 3, nothing changed) unless ssh.service has
  `KillMode=process` and the target sshd accepts the live config (`sshd -t`
  from the unpacked package). It keeps the stock packages it replaces in
  `/var/lib/tuist/openssh/stock`, so the revert does not need the archive.
  `policy-rc.d` stops dpkg restarting sshd unchecked; after the install it
  runs `sshd -t`, restarts ssh.service (sessions survive), and needs a local
  connection to reach user authentication, with ML-KEM for the backport.
  Any failure reinstalls the previous packages (exit 3); exit 5 means that
  failed too. The Node's `tuist.dev/openssh-applied` or
  `tuist.dev/openssh-failed` holds the mode and script hash; a failed switch
  is not retried until it changes. Log on the host:
  `/var/lib/tuist/openssh/switch.log`.
- A listener systemd stopped tracking (`ssh.service: Found left-over process
  ... (sshd)` in syslog) survives every `KillMode=process` restart and keeps
  accepting beside the new one. After a switch it runs the other version's
  per-connection binary: a 9.6 listener re-execs `/usr/sbin/sshd -R`, which
  10.x refuses (`sshd[...]: -R not supported here` in syslog), and the
  connection resets before authentication. The restart therefore stops every
  `[listener]` in ssh.service's control group but its `MainPID`, and fails
  (rolling back) if one does not exit. A switch the provider could not reach
  logs `OpenSSH switch did not finish; will retry` and is retried only on
  the 10-minute resync.
- Roll the backport beyond one host only after a staging host has gone
  backport → stock → backport with each step stamped on the Node within a
  minute of the annotation, and the provider's own dials reached it from an
  exempt address (the pod subnet) with no resets.
- OpenSSH 9.8+ penalises source addresses that fail to authenticate
  (`PerSourcePenalties`, on by default): 5 s per failed authentication and
  1 s per connection dropped before it, and once an address has 15 s it is
  refused until they lapse. Callers that share an address (cluster egress,
  the kube-impersonator's orb tunnel) would share the penalty, so `backport`
  hosts exempt them in `/etc/ssh/sshd_config.d/005-tuist-penalty-exempt.conf`
  (`PerSourcePenaltyExemptList`): the pod subnet from
  `kube-system/kubeadm-config` plus `--ssh-ingress-allow-cidrs`. Changing
  either rewrites only the drop-in; `stock` removes it, since 9.6 rejects the
  keyword.
- Ubuntu 26.04's security updates are not picked up by `apt`: bump
  `OPENSSH_NOBLE_SOURCE` and its sha256s with each `resolute-security`
  release, which rolls every `backport` host on its next resync. The weekly
  `OpenSSH Noble Backport` workflow fails, and posts to Slack, when the pin
  is behind, and prints the new pins.

## Node memory governance

`kubeletMemoryGovernanceBlock` in `controllers/linux/linux_cloudinit.go` carries
three settings that only make sense together. Read that function's comment for
the per-setting reasoning; what matters here is the ordering between them and
how they reach a running node.

1. **`systemReserved` / `kubeReserved`** carve the daemons that live outside any
   pod out of allocatable. This has to come first: MemoryQoS derives its
   protection from pod *requests*, so with allocatable equal to capacity the
   scheduler can promise pods the whole box and the protection would then
   squeeze the kubelet itself.
2. **`evictionHard`** raises `memory.available` off the 100Mi default. On a
   31GiB box that default leaves so little margin that the kernel OOM killer
   usually beats the eviction manager, turning contention into a SIGKILL
   mid-transfer rather than an evicted pod with an event. It **replaces** the
   kubelet defaults rather than merging, so all four signals are restated.
3. **`MemoryQoS`** (alpha, off by default upstream — enabled here deliberately)
   maps requests onto cgroup v2 `memory.min` / `memory.low`, which is what makes
   the memory floor kernel-enforced instead of advisory. `memoryThrottlingFactor`
   is pinned to `1.0` so `memory.high` sits at the limit: the default 0.9 would
   throttle on `memory.current`, which counts the clean artifact page cache a
   warm cache node is supposed to hold.

**This is version-dependent, and the fleet is on v1.34.** There, MemoryQoS sets
`memory.min` from requests for Burstable containers too, so a cache pod's floor
is hard, unreclaimable protection. That is safe only because the reservations
land first: `memory.min` is memory the kernel may not reclaim, so it OOMs rather
than reclaims once the protected total approaches capacity. The
`sum(requests) <= allocatable` invariant with allocatable properly reserved is
what keeps the protected total clear of the box.

**v1.36 moves the protection behind `memoryReservationPolicy`**, which defaults
to `None`, and retiers it so `TieredReservation` gives Guaranteed pods
`memory.min` and Burstable pods the softer `memory.low`. Without it MemoryQoS
is a silent no-op there. The config is rendered for the kubelet's minor
(`kubeletConfigContent`'s `k8sMinor`): from v1.36 it carries
`TieredReservation`, and below it renders byte for byte as before.

**Propagation.** `desiredKubeletConfigHash` fingerprints the rendered config, so
any change here re-pushes through `kubelet_config_drift.go` to every already-Ready
node and restarts its kubelet — no machine roll, and running pods survive (the
re-push never touches containerd, apt, or the `/data` mounts), but it lands on
all three Linux fleets at once. Prefer a low-traffic window. A node running
exclusive-CPU Pods is the exception: the restart would leak their cores, so Kata
runner boxes drain first, a few at a time in rollout slots shared with the
devmapper conversion, and are pushed once empty (see "Exclusive CPUs on Kata
runner hosts" and docs/exclusive-runner-cpus.md).

**Rollback is not symmetric.** Turning `MemoryQoS` back off does not reliably
clear the `memory.min` / `memory.low` values already written to existing cgroups
(kubernetes/kubernetes#138436), so a node may need a kubelet restart or reboot to
fully shed them. Budget for that rather than assuming a revert is instant.

## Exclusive CPUs on Kata runner hosts

Kata hosts (`KataRuntime`) render the kubelet config with the static CPU
manager, `full-pcpus-only`, one whole reserved core and `system.slice` pinned
to it (`kubeletReservationBlock`, `kubeletCPUManagerSetup`); every other fleet
renders and hashes exactly as before. A kubelet does not start when its
checkpoint names another policy, so the re-push keeps a node whose
`cpu_manager_state` predates the static policy on its old shared-CPU config.
Moving it over is a drained, human, one-box-at-a-time step. Keep that guard
whenever the CPU manager config changes.

Never restart the kubelet on a host running exclusive-CPU Pods, idle or not: a
v1.36 kubelet re-admits them onto new cores, never frees the old ones, and
fails its next start (kubernetes/kubernetes#140989). Cordon the host and wait
until its runner Pods are gone before a manual restart, a reboot, or anything
that restarts the kubelet. The drift loop enforces this for re-pushes
(`exclusiveCPURunnerPods`): it holds a node's re-push while any runner Pod with
a Pod-level CPU budget is on it, so a kubelet config change reaches those hosts
only as each is cordoned and empties. Keep that hold in any new path that
restarts the kubelet.

From kubelet v1.36 Kata hosts also run the pod-level resource managers
(`podLevelResourceManagers`): the `PodLevelResourceManagers` gate, the
Topology Manager in pod scope, Kata's static sandbox sizing and the
`tuist.dev/pod-level-resource-managers` node label. A kubelet that does not know
the gate panics, so the config is always rendered for the kubelet a node runs:
the drift loop reads the Node's kubelet version, and a fresh OVH join installs
the minor of its CAPI Machine's `spec.version`. Rollout, validation, and runner
Pods' Pod-level budget:
[`docs/exclusive-runner-cpus.md`](docs/exclusive-runner-cpus.md).

## Operator UX: one Secret in 1Password

The only thing an operator manages by hand is **Scaleway IAM
credentials in 1Password**. The chart's `ExternalSecret` template
syncs those into a cluster Secret automatically; everything else is
operator-managed:

| Secret | Source | Purpose |
|---|---|---|
| `<release>-capi-scaleway-applesilicon` | 1Password → ESO | Scaleway API auth for the operator. Three fields: `access-key`, `secret-key`, `project-id`. |
| `<fleet-name>-ssh` | **Generated by the operator on first reconcile** | Per-fleet Ed25519 SSH keypair. The operator registers the public half with Scaleway via the IAM API, stores the private half here. The chart doesn't reference this Secret directly. |
| Bootstrap material | **Minted by the operator on each Machine reconcile** | API server URL + CA cert read from the operator pod's in-cluster service-account context. Bootstrap token created as a `bootstrap.kubernetes.io/token` Secret in `kube-system` with 24h TTL. No 1Password entry, no manual rotation. |

Day-1 operator runbook:

1. **Drop Scaleway IAM creds in 1Password.** One item per env in the
   matching `tuist-k8s-<env>` vault — same convention as
   `MASTER_KEY`, `PROCESSOR_DATABASE_PASSWORD`, and
   `KUBEADM_BOOTSTRAP_TOKEN`:

   - `op://tuist-k8s-staging/SCALEWAY_API/{access-key,secret-key,project-id}`
   - `op://tuist-k8s-canary/SCALEWAY_API/{access-key,secret-key,project-id}`
   - `op://tuist-k8s-production/SCALEWAY_API/{access-key,secret-key,project-id}`

   Each env gets its own Scaleway IAM application scoped to that
   cluster's needs; a leaked staging key rotates without disrupting
   production. The IAM policy attached to that application needs
   these permission sets, all at project scope:

   - `AppleSiliconFullAccess` — order/release Mac minis, list server
     types and OS images (the Apple Silicon fleets).
   - `PrivateNetworksFullAccess` — attach servers to the runner-cache
     Private Network (find-or-created by name).
   - `SSHKeysFullAccess` — register the per-fleet Ed25519 public key
     the operator generates on first reconcile. **Do not use
     `IAMManager`** despite the name suggesting it covers SSH keys;
     Scaleway gates `ssh_key` write under `SSHKeysFullAccess`
     specifically.

   Each cluster's pre-configured `ClusterSecretStore "onepassword"` is
   already scoped to the right vault, so the chart references the
   bare item name and ESO picks the correct vault automatically.

2. **Set the chart values** (managed cloud — defaults shown):

   ```yaml
   macosFleet:
     enabled: true
     controlPlane:
       host: api.tuist.dev
     scaleway:
       externalSecrets:
         item: SCALEWAY_API   # bare item name; vault from ClusterSecretStore
   ```

3. **Deploy.**

   ```bash
   helm upgrade tuist infra/helm/tuist -f ...
   ```

That's it. The MachineDeployment's `replicas` field controls the
fleet size from there. No `kubectl create secret` calls.

## Build

Run `go test ./...` and `go build ./...` here. For image changes, the Docker build context is the repository root:

```bash
docker build -f Dockerfile -t ghcr.io/tuist/capi-provider-scaleway-applesilicon:dev ../..
```

Unit tests never reach the network. The rack Linux test harness
(`newInstallHarness`) fakes every seam that dials a host (`RunScript`,
`AMTPower`, `ReadHostEK`); a reconciler field left nil falls back to a
real SSH dial, which hangs until its timeout on a runner that drops the
packets.

The Dockerfile is multi-stage: it cross-builds tart-cri + tart-cni
for darwin/arm64 (so the manager can ship them to Mac minis at
bootstrap time) and builds the manager itself for whatever
linux/<arch> the cluster runs on.

## Operating

### Bring a pre-ordered bare-metal box into the pool (OVH)

The OVH kind adopts a *pre-prepared* box rather than ordering or
installing one, the same shape as the Apple Silicon fleet. **Adoption is a claim
+ SSH self-join only; the OS install never runs on the adoption path** (that is
what keeps a *claimed* box's self-join fast). A box must be installed (Ubuntu +
the fleet key + a known sudo password) and marked *before* it joins the pool. The
`baremetal:prep-*` tasks do the install and the marking in one step.

**Prerequisites, per env, in the `tuist-k8s-<env>` 1Password vault:**

- Provider API token:
  - OVH: `OVH_API` with fields `application-key` / `application-secret` /
    `consumer-key`, minted on the **same entity** as the fleet's `endpoint` (the
    US boxes live on OVHcloud US, so `ovh-us` / api.us.ovhcloud.com; a token
    minted on a different entity reads as "invalid"). It must be scoped for the
    whole flow, not just reinstall: a reinstall-only token still 403s on naming
    (`PUT /service/*`) and can't read the displayName for adoption
    (`GET /services/*`). Mint it with this pre-filled link (OVH US):
    `https://api.us.ovhcloud.com/createToken/?GET=/dedicated/server&GET=/dedicated/server/*&GET=/services/*&GET=/service/*&GET=/me/*&POST=/dedicated/server/*&POST=/me/*&PUT=/service/*`
  - Exactly one item per title per vault. A duplicate makes `op read` (prep) and
    ESO ambiguous and wedges both.
- Fleet SSH key, when the fleet sets `sshExternalSecret.enabled: true` (the
  current default for managed fleets): a 1Password item (`OVH_FLEET_SSH`) with fields `private-key` / `public-key` / `sudo-password`.
  ESO syncs it to the `<fleet>-ssh` Secret, and the prep task reads the key
  material straight from 1Password (no cluster access needed). Legacy fleets that
  still mint the key in-cluster use `baremetal:mint-fleet-key` instead.

**Steps:**

1. **Pre-order the box** in the provider console (out of band; the controllers
   never order). OVH ADVANCE-1 for EU-West and the US cache regions, ADVANCE-2 for
   ap-southeast, RISE-L (production) or RISE-M (staging, canary) in Gravelines
   for the Linux runner pool. The RISE range's
   EU-datacenter plan codes (for example `25risel01-v1-eu`) are orderable
   on OVHcloud US, so a Gravelines box stays on the one `ovh-us` endpoint every
   OVH fleet shares. Stock per plan and datacenter is public and needs no token:
   `GET https://api.us.ovhcloud.com/1.0/dedicated/server/datacenter/availabilities`.
2. **Prep it.** Installs Ubuntu + the fleet key + sudo password, then sets the
   adoption marker as its final step, reading the displayName prefix from
   `values-managed-<env>.yaml`. The install is async (~20-40 min; poll the
   console). `PREP_NAMESPACE` selects the env (hence the `tuist-k8s-<env>` vault
   and the values file); the OVH second arg is the fleet name:
   ```bash
   PREP_NAMESPACE=tuist-production mise run baremetal:prep-ovh ns1034936.ip-40-160-72.us tuist-tuist-ovh-fleet-us-east
   ```
   Pass `PREP_SKIP_MARK=1` to stage capacity without marking it in yet, then
   release it later with `baremetal:mark-ovh` (also used to re-name a box).

   Or let the operator prep it (`controllers/linux/ovh_pool_prep.go`): rename
   the box `prep-<adoptDisplayNamePrefix>` and nothing else. Every five minutes
   (`--ovh-pool-prep-interval`) the leader finds such boxes for every
   `OVHDedicatedMachineTemplate`, checks the box is in the fleet's datacenter
   and offer and that no Machine holds it, and waits out any pending OVH task.
   It then renames the box `prepping-<id>-<prefix>`, where `<id>` is the newest
   install task the box already had, and installs it with the fleet's key and
   the `/data` plan. Once the first install after `<id>` is done and nothing is
   pending, it renames the box `<prefix>`, which the fleet adopts. A failed
   install leaves it `prep-failed-<prefix>`; renaming it `prep-<prefix>` again
   retries. The state is the displayName alone, so a restart resumes from
   OVH, and none of the markers starts with a prefix, so no fleet adopts a box
   mid-prep. Its events are on the fleet's template. This is how agents prep:
   one rename through Atlas's `ovh_set_server_display_name`, which needs no
   approval while the box still has OVH's default name (its service name) or
   is `prep-failed-<prefix>` (infra/AGENTS.md, "From an Amp orb"), never this
   task, which reads the `OVH_API` token.

   **Vultr is a conversion, not an install.** Its API exposes no partitioning
   control and its installer offers only RAID 1 across both disks (one
   filesystem spanning the pair) or no RAID, so neither option yields the
   mirrored root plus separate XFS `/data` the OVH installs lay
   down. Order the box as RAID 1 with the fleet key attached, then convert it in
   place, which splits the mirror and hands the freed disk to `/data`:
   ```bash
   PREP_NAMESPACE=tuist-production mise run baremetal:prep-vultr 64.176.17.88
   ```
   The root keeps running on the remaining leg, so there is no reinstall, no
   reboot and no bootloader change; the cost is that the root is no longer
   mirrored. `/data` is what the cluster gates on rather than the mirror:
   `tuist.kuraVolumeQuotaProgram` leaves every cache volume unbounded without an
   XFS `/data` carrying project quotas, and the self-join refuses a box that
   cannot enforce. It lands on the disk that does not hold the ESP, so losing
   the data disk leaves a box that still boots. The task waits on any in-flight
   array rebuild, is a no-op on an already-converted box, and prints the four
   gates at the end.
3. **Declare the fleet at `replicas: 1`** in `values-managed-<env>.yaml` and
   deploy. The controller claims the marked box and self-joins it in ~2-5 min.
   `replicas` here is the **box** count (one per region today); a region's
   KuraInstance runs its own pod replicas on top of the box. Because the box is
   prepped before the deploy, the fleet can come up at 1 directly. Only a *true*
   cold start (deploying before any box is prepped) needs the old `replicas: 0`
   then-scale dance, since an enabled fleet with no adoptable box sits at MD 0/1
   and wedges `helm --wait` (the `dig`-based template preserves an explicit 0).

**Fleet naming.** The singular `ovhFleet` renders `tuist-tuist-ovh-fleet`.
Additional OVH regions live
in the `ovhFleets` map and render `tuist-tuist-ovh-fleet-<key>` (e.g.
`tuist-tuist-ovh-fleet-us-east`). The adopt marker comes from that fleet's
values: `adoptDisplayNamePrefix` (a prefix match). Production cache fleets
use `tuist-kura-ovh-production-<region>`; the runner fleet uses
`tuist-runners-ovh-production`.

Not every `ovhFleets` entry is a cache region. `machine.nodeTaints` is what says
which it is: unset renders `tuist.dev/kura-cache=true:NoSchedule` and puts the
pool in the cache-only surfaces keyed off that map (the volume quota exporter's
node affinity in `infra/helm/tuist/templates/kura-fleet-storage.yaml`), while a
fleet that sets its own taints stays out of them. The Linux runner fleets set
`tuist.dev/runner-tier=bare-metal` plus a `tuist.dev/fleet-bringup` holdout
nothing tolerates, so their boxes join and stay empty until that second taint is
dropped.

Release (`reconcileDelete`) drops the Node + identity + TOFU pin and **reinstalls
the box back into the pool**. It stays a monthly contract (release is not a contract
termination), but the reinstall wipes the OS to a clean, claimable state — any
node-local volume is lost and the host key rotates, so the next claim re-TOFUs it.

**Release waits for runner jobs.** Cluster API core never drains a Machine in
these clusters. The `Cluster` has no control plane Machines, so Machine deletion
skips the drain, and with it every `MachineDrainRule`, and goes straight to the
infrastructure Machine (the CAPI controller logs `Skipping deletion of Kubernetes
Node ... cause="no control plane members"`). The OVH and Vultr
releases therefore start by cordoning the box's Node and requeue every 30s, with
a `WaitingForRunnerJobs` event, while any `tuist.dev/runner=true` Pod in
`tuist-runners` on it has not finished (`holdReleaseForRunnerJobs` in
`controllers/linux/runner_jobs.go`). The runners-controller retires idle runner
Pods on a cordoned Node, so only Pods running a job hold the release, and a
terminating Pod on an unreachable Node does not. No other Pod is waited on. See
"Replacing a runner box without killing CI jobs" in
[runners-controller](../runners-controller/AGENTS.md).

**A failing step waits out its requeue.** The OVH and Vultr
machine kinds ignore their own status writes (`ignoreOwnStatusWrites`), since
every pass patches status (a bootstrap attempt counted, a phase set) and that
patch would otherwise trigger the next pass at once, skipping the
`RequeueAfter`. Spec, labels, annotations, finalizers, owner references and a
started deletion still wake them. Before it, the staging GRA box that refused
the fleet key took 30,043 SSH logins in about 11 hours (2026-10-05).

**A reinstall already in flight is a completed release, not a failure.** OVH
reaches the provider before dropping the finalizer, so a controller restart
between a successful install call and the finalizer patch — or two Machines on one
box — has the release ask for a second wipe of a box already being wiped. Every
provider rejects that for the whole ~30 minute install, and retrying on it holds
the Machine in `Deleting`: the MachineDeployment stays a replica above spec and a
`helm upgrade --atomic` rollback waiting on that count runs out its step ceiling
(2026-09-03, 13 minutes on `ns3048220`). It therefore reads the box's own
install state and releases when a wipe is already running, gating on
`Client::BadRequest::TaskAlreadyExists` plus an install-function task in the task
list. A failure that is not that retries on a bounded
interval rather than controller-runtime's default backoff, which doubles to a
1000s cap and idles the Machine long after the provider frees the box.

### Disk layout, and why it is an install-time decision

Every install these kinds start lays down a redundant root plus a **separate XFS
`/data`**, and the self-join then mounts `/data` with `prjquota` and refuses to
join a box where it cannot (`dataProjectQuotaScript` in
`controllers/linux/linux_cloudinit.go`).

On a **cache box** the image store gets a reserved project of its own
(`containerdQuotaScript`, project 100). It is the only consumer of `/data` that
is not a tenant, and a per-volume quota is a ceiling rather than a reservation,
so a tenant inside its own ceiling can still be denied space something else took
first. Nothing else bounds it: the kubelet's image GC triggers on the FILESYSTEM
being nearly full, so it only reclaims once the box is already squeezing
tenants. The ceiling is deliberately generous, because containerd hitting it
means failed pulls that image GC cannot resolve, and unlike the `/data` mount
setup a failure to apply it does not fail the join.

**Only cache boxes get it** (`hostsKuraCacheVolumes`, keyed off the
`tuist.dev/kura-cache` taint). A runner box has no tenant volumes on `/data`, so
the quota protects nothing there while still being reachable: under `kata-qemu`
the runner container's writable layer is a host overlayfs snapshot inside the
image store, so ordinary CI writes land against project 100. XFS reports a blown
project quota as ENOSPC, and image GC keys on the filesystem's free space, which
on an 828 GiB `/data` never trips. A runner box that hit the ceiling therefore
failed every job it accepted, permanently, on a disk that was 94% free. Absence
of the taint means no quota: quota-ing a box with no tenants buys nothing and
costs an unclearable ceiling, while skipping one that has tenants only returns
it to the defence-in-depth it had before the quota existed.

Gating the self-join alone reaches no live box (see "strategy: OnDelete"
above), so `reconcileLinuxContainerdQuotaDrift` (`containerd_quota_drift.go`)
lifts the limit in place from any Ready non-cache box and stamps
`tuist.dev/containerd-quota-lifted` on the Node. The quota is XFS metadata with
no Kubernetes-visible observable, so like the kubelet-config hash the stamp IS
the observable, written only on the lift script's exit status. The lift is one
`xfs_quota limit -p bhard=0` plus dropping the `/etc/projects` line: no restart
of anything, effective in the kernel immediately, so a box mid-ENOSPC recovers
without a drain. `ContainerdQuotaLifted=False/ContainerdQuotaPresent` on the
Machine is the loud state before the lift, `ContainerdQuotaLiftFailed` after a
failed one.

The chain it exists to close: a Kura cache PV is a local-path *directory* on
`/data`, a directory has no size, so the pod's `ephemeral-storage` request is
scheduler admission at placement time and nothing bounds what one account
actually writes. An `ephemeral-storage` limit would not help: it is enforced
against the pod's writable layer, logs and emptyDir, none of which is where the
cache lives. XFS project quotas are the only real boundary, and the
local-path-provisioner hooks in `infra/helm/tuist/templates/kura-fleet-storage.yaml`
set one per volume from the PVC's requested size (which the kura-controller
sizes from `KuraInstance.spec.storageSize`). Without it, one instance filling
the box crosses kubelet's eviction line and takes down every tenant on it.

The layout comes from the box's real disk groups (`ovh.PlanStorage`,
`GET /dedicated/server/{name}/specifications/hardware`), so one code path covers
every shape in the fleet: `/boot` + a capped `/` + `/data` filling the rest, on
the box's LARGEST disk group.

The RAID level comes from that group's disk count (`DiskGroup.raidLevel`): RAID
10 on an even group of four or more disks, RAID 1 on two or three, none on one.
This decides usable capacity, not just redundancy. A layout installed at RAID 1
mirrors across every disk the partitioning covers, so a four-disk group installed
that way carries ONE disk of `/data` and the extra disks buy nothing. Order a box
with the larger disk option and it is RAID 10 that turns those disks into space.
Odd counts above three fall back to RAID 1 rather than parity: RAID 5/6 is a
different durability and rebuild trade to pick deliberately, and no box in the
fleet has that shape.

It is deliberately ONE storage entry. OVH documents storage customization for a
single disk group per install, so a box with a small OS mirror plus a larger data
mirror gets its whole layout on the larger mirror and leaves the smaller one
untouched, rather than the two-entry payload that shape invites. Two entries
would be either rejected or silently reduced to the first, and the silent case
installs a box with no `/data` at all. That is recoverable, since the self-join
then refuses to bring it up, but only after a wipe and a ~30 minute install.
Using the second group needs either a verified multi-group flow or post-install
assembly of the untouched disks; neither exists today, and no cache capacity is
lost by leaving it idle, since the cache lives on the larger group either way.

`StartInstall` refuses to post a reinstall it cannot plan a layout for, rather
than falling back to the provider's default single-root install.


**Already-adopted boxes need a reinstall.** Partitioning cannot change in place,
so a box installed before this has either no separate `/data` or an ext4 one, and
its cache volumes stay unbounded. They keep working: the provisioner hooks no-op
with a log rather than refusing, so an old box does not become unschedulable, and
`kura_volume_quota_enforced` is `0` on exactly those nodes, which is the query for
what is left to convert.

### Converting a live cache box

**Do not delete the Machine out from under running cache pods.** Nothing drains
it (see "Release waits for runner jobs" above): the release deletes the Node and
reaps the box's node-local PVCs at once, so both replicas of every instance on
the box lose their volume together, with no peer left to backfill from. The
StatefulSets reprovision cold on whatever box is left in the pool.

**The controller does this for you.** Annotate the outgoing node
`tuist.dev/kura-evacuate` and the kura-controller runs the sequence below
itself, one replica at a time, gated on each moved pod reporting a completed
catch-up (`infra/kura-controller/controllers/node_evacuation.go`). Bring up the
replacement box first; with nowhere to land it deliberately does nothing. Once
the box holds no cache pods, delete its Machine as normal.

The manual sequence, for reference and for anything the controller does not
cover. A region's instances run a primary plus a warm standby, and the public
Service selects ONE of them by pod name, so the standby can be moved with
nothing user-visible happening:

1. Prep a second box into the region's pool and raise `replicas`. Before
   touching anything live, confirm the new box can actually enforce: provision a
   throwaway PVC on it and check `kura_volume_quota_enforced` is `1` there. The
   provisioner hook is fail-closed, so a box that cannot enforce will hold the
   migration at Pending rather than proceeding, and that is much better
   discovered before the old box is cordoned.
2. Cordon the old box. This is not optional and the controller enforces it: an
   annotated box that is still schedulable is refused, because
   `instancePodAffinity` PREFERS co-locating an instance's pods, so the
   replacement would be pulled straight back onto the box being retired and the
   move would loop, burning the volume's cache on every turn.
3. Move the STANDBY replica: delete its PVC (it stays Terminating under
   `pvc-protection`), then delete its pod. Deleting the pod first only rebinds it
   to the same PV. Once both are gone the StatefulSet recreates them and
   `WaitForFirstConsumer` binds the new claim on the second box.
4. Wait for the moved replica to catch up from its peer before handing it
   traffic. Kura backfills a fresh replica from the peer it joins (`kura/crates/kura-node/src/backfill/`),
   so the cache content follows even though the volume does not; gate on that
   pod's backfill metrics rather than a timer.
5. Let the primary role hand over, then repeat 3-4 for the ex-primary.
6. Delete the old Machine once it holds no cache pods. Release reinstalls it
   onto the split layout and returns it to the pool.

Releasing an OVH box is not a contract termination, so a region left at two boxes
keeps paying for both. Decide whether the second box is capacity you want or a
contract to cancel out of band.

### Scale up
```bash
kubectl scale machinedeployment <fleet-name> --replicas=4
```
Two new ScalewayAppleSiliconMachines are created → operator orders
two Mac minis from Scaleway → ~5 min later `kubectl get nodes` shows
them Ready.

### Multi-guest hosts and mixed-SKU fleets

Apple's macOS SLA permits two virtualized macOS guests per host, and
Tart enforces it. Whether a host actually runs two is a sizing
decision, not a code path: tart-kubelet advertises `hostCPU` /
`hostMemoryMB` as the Node's capacity and kube-scheduler fits guest
Pods into it, so a host admits `hostMemoryMB / podMemoryMB` guests.
Size `hostMemoryMB` as an exact multiple of the pool's Pod memory
request so both dimensions bind at the same number — leaving CPU as
the only thing standing between the fleet and a third guest makes the
cap an accident of the current Pod shape.

Five spec fields are per-Machine so one operator can run a
heterogeneous fleet, all resolved in `hostConfig` and therefore all
reflected in `desiredHostConfigHash`:

| Field | What it sizes |
| --- | --- |
| `hostCPU` / `hostMemoryMB` | Node capacity — the actual guest-count control |
| `maxPods` | Node Pod ceiling. Counts **every** Pod bound to the Node, and a terminal Pod holds its slot until GC — so it is guests x 2, not guests + system Pods. See below |
| `guestCapacity` | The per-guest host resources: the VNC relay port range and the disk-pressure goldens floor. Declares intent; creates no capacity |
| `runnerCacheVolumeGiB` | The runner cache volume's quota, which tracks the SKU's disk |

`maxPods` is sized as guests x 2 + 1 because a Pod stays bound to its
Node after it finishes: each guest slot can transiently hold its running
Pod plus a predecessor GC has not collected yet (observed on the live
fleet 2026-08-25 — a single-guest host carrying one Running and one
Succeeded Pod), and the +1 is margin. So 3 for a single-guest host, 5
for a dual-guest one.

Keep that margin. It is not where the SLA is enforced and does not need
to be — Tart refuses a third VM and `hostCPU`/`hostMemoryMB` bind the
guest count first, so a higher value admits no extra guest. But a node
sitting exactly at its ceiling rejects Pods with `Too many pods` while
`macosFleetAllocatableMemory` still counts its slots as available, so
the autoscaler keeps targeting a node that cannot take them until GC
catches up. Nothing is reserved for host-system Pods — `hcloud-csi-node`, the
usual suspect, is kept off macOS by a `kubernetes.io/os NotIn [darwin]`
required nodeAffinity rather than by the macOS taint, which its blanket
`Exists` tolerations ignore.

`guestCapacity` exists so those last two resources have one source of
truth. Both are per-guest and neither is derivable from the others —
`maxPods` folds in system Pods, and `hostMemoryMB / podMemoryMB` is not
knowable host-side, since the host does not know the pool's Pod shape.

A single-guest host resolves `guestCapacity` to 1, which is already
tart-kubelet's default for both derived values, and the plist renderer
omits a flag at its default — so adding a multi-guest SKU to a fleet
does **not** drift the single-guest hosts already in it. There is a
test pinning that (`TestDesiredHostConfigHash_UnchangedForSingleGuestMachines`);
if it fails, deploying the operator silently rolls launchd on every
mini in every macOS fleet.

The VNC relay is the one thing that genuinely breaks without this. Its
port is pinned per host (so the per-Mac Tailscale egress Service can
declare it) while a relay is per *Pod*, so a second guest needs a
second port and the Service has to front it.

### Scale down
```bash
kubectl scale machinedeployment <fleet-name> --replicas=1
```
CAPI core picks the most-recently-created Machines for deletion. The
controller renames the host back into the pool namespace
(`<poolPrefix><uuid>`) and triggers a Scaleway OS reinstall onto the
Machine's own `spec.os`; the host stays alive, returns to
factory-default state, and becomes eligible for the next adoption
once Scaleway flips it back to `Delivered + Ready`. The 24h Apple
licensing floor stays in operator-owned territory — you keep paying
for capacity you already pre-ordered until you decide to release it
via the Scaleway console.

The controller never deletes a Scaleway server. To stop renting a host,
scale its fleet down (in the env's values, since the chart owns the
replica count), wait for the Machine's `Released` event, then delete the
`tuist-pool-<uuid>` server it became, in the env's Scaleway project. A
host on a `renewed_monthly` commitment cannot be deleted before its
`deletable_at`, the end of the month it is in, so schedule the deletion
instead; Scaleway deletes it then, and `schedule-deletion=false` undoes
it until it does:

```bash
scw apple-silicon server list zone=fr-par-1 project-id=<env project>
scw apple-silicon server update <server-id> schedule-deletion=true zone=fr-par-1
```

A pool host scheduled for deletion is still adoptable until it goes, so
schedule it only once nothing in that env needs a spare.

No env rents macOS runner hosts: macOS jobs run on the alder rack (staging
and canary on hosts production lends them, see `infra/rack-nodes/AGENTS.md`).
Staging and canary keep one `macosFleet` mini each for the xcresult processor. Their
pools hold no spare, so replacing that mini means ordering a
`tuist-pool-` host first.

`spec.os` names a macOS release **family** — `Tahoe`, `Sequoia`,
`Sonoma` — not a point release. Adoption accepts any pool host in the
family, and release reinstalls onto the family's newest published
image the host's SKU can boot, so a fleet tracks Scaleway's point
releases instead of chasing them.

Do not put an image name there. Scaleway retires point releases
without notice and reimages released hosts onto the server type's
current default, so an exact pin drifts out from under its fleet and
nothing in the pool can satisfy it again — staging lost its whole
runner pool that way in Aug 2026 while pinned to `macos-tahoe-26.3`.
Adoption therefore refuses a versioned pin outright with an
`InvalidOSPin` condition rather than quietly widening it. The values
to set are
`{macosFleet,runnersFleet,buildersFleet}.machine.os`; `OnDelete`
means live hosts are not churned by the change.

### A Machine stuck on `InvalidOSPin`

The pin lives on each Machine's own spec, cloned from the template at
creation and never re-synced, so a Machine created before the family
switch keeps its versioned pin. That is inert while it holds a host,
but the moment it goes hostless — bootstrap exhaustion releases the
host and leaves the Machine hostless, or it was already pending — its
next adoption is refused and it loops on `InvalidOSPin` every 5
minutes. Editing the fleet's values does nothing for it: the template
is already correct.

```bash
kubectl delete machine <machine-name>
```

The MachineSet re-clones from the current template and the
replacement carries the family. Safe when the Machine holds no host
(`status.serverID` empty) — there is nothing to release. Patching
`spec.os` to the family on the existing CR works too and skips the
re-clone.

### Replace a wedged host
```bash
kubectl delete machine <machine-name>
```
The MachineSet immediately creates a replacement; the old Mac mini
is renamed back into the pool, reinstalled, and re-eligible for the
next adoption. The replacement Machine will adopt either this host
(post-reinstall) or any other available pool host, whichever
Scaleway returns to `Ready` first.

If the host is genuinely broken (kernel panic loop, hardware fault,
retired SKU) and must not be re-adopted, release it via the
Scaleway console before deleting the Machine — the controller has
no physical-terminate path.

### Investigate a failure
```bash
kubectl describe scalewayapplesiliconmachine <name>
# Check Conditions (Provisioned / Bootstrapped) and Events (lifecycle
# transitions, drift-loop attempts, terminal-failure transitions)
kubectl get events --field-selector involvedObject.kind=ScalewayAppleSiliconMachine
```

### A Linux runner box is Ready but takes no jobs

The box joins Ready, lands in the right pool with the right taint, runs every
DaemonSet — and no runner Pod ever schedules on it. That is the once-at-bootstrap
trap above, almost always because the Machine was bootstrapped by a provider
build that predates the capability its spec asked for. Confirm in one read:

```bash
kubectl get ovhdedicatedmachine <name> -o jsonpath='{.status.conditions[?(@.type=="KataRuntimeReady")]}{"\n"}'
kubectl get node <name> -o jsonpath='{.metadata.labels.katacontainers\.io/kata-runtime}{"\n"}'
```

`KataRuntimeReady=False/KataRuntimeMissing` means the provider has seen it and is
repairing in place; it converges within a reconcile or two and needs no operator
action. `KataRuntimeRepairFailed` carries the reason — an unreachable box, or one
whose containerd cannot register the handler (its config predates `version = 3`,
which the self-join refuses to join around). Do NOT `kubectl delete machine` to
force a re-bootstrap: it wipes the box, and for a cache node it destroys the
local state. Fix what the condition names and let the repair land.

### Make `kubectl logs`/`exec` work on a fleet node

The apiserver dials the kubelet at the node's InternalIP:10250. When
`logs`/`exec`/`attach`/`port-forward` fail against a fleet node (OVH / Vultr), the error says which piece is off:

| `kubectl logs <fleet-pod>` error | Fix |
|---|---|
| `dial tcp: lookup <node> … no such host` | apiserver's `--kubelet-preferred-address-types` is missing `InternalIP`. It comes from the `kubeletPreferredAddressTypes` variable in `infra/k8s/clusters/cluster-<env>.yaml`; applying that Cluster CR via `mgmt-cluster-apply` rolls the CP with it. If the running flag doesn't change, the KCP is stuck: `kubectl -n <ns> describe kcp <name>` (a roll blocked behind a CP Machine with no Node). |
| `remote error: tls: internal error` | kubelet has no serving cert. |
| `401` / `Unauthorized` | kubelet config is missing `clientCAFile`. |

The kubelet-config rows converge on their own after a new operator image rolls;
check the node picked it up (the stamped hash appears once the re-push ran):

```bash
kubectl get node <fleet-node> -o jsonpath='{.metadata.annotations.tuist\.dev/kubelet-config-hash}'
```

`kubectl delete machine <name>` re-provisions to force it.

Emergency bypass for a wedged CP: add `InternalIP` to
`--kubelet-preferred-address-types` in
`/etc/kubernetes/manifests/kube-apiserver.yaml` on the CP node (`kubectl debug
node/<cp>` → `chroot /host`; back up outside `manifests/`, swap atomically). It
persists until the CP is rebuilt.

```bash
kubectl -n kube-system logs <pod-on-a-fleet-node> --tail=5   # streams, no dial error
kubectl exec <pod-on-a-fleet-node> -- true
```

### Unstick a host whose CAPI bootstrap is failing on sudo

Symptom: `kubectl describe scalewayapplesiliconmachine <name>` shows
`BootstrappedCondition=False` with a message containing `sudo:`
errors, or the bootstrap looping on early SSH steps after Stage 1
provisioning succeeded.

Root cause is almost always: the operator-stored `m1` password in
the bootstrap Secret has drifted from what's actually set on the
host (Scaleway-issued password rotated, host got reinstalled,
controller crashed mid-store, etc.). CAPI's bootstrap can SSH in
(fleet key works) but can't `sudo -S` to install
`/etc/sudoers.d/m1-nopasswd`, so every subsequent step fails.

Recovery: run `prepare-fleet-host` to install the sudoers entry
out-of-band using the operator-provided current password.

```bash
# Get the live m1 password from Scaleway:
scw apple-silicon server get <server-id> zone=<zone> -o json \
  | jq -r .vnc_url
# (Password is between `m1:` and `@` in the vnc:// URL.)

# Then:
mise run k8s:prepare-fleet-host <env> <fleet-name> <host-ip>
```

The script SSHes in with the fleet key (which Scaleway auto-injects
at first boot via project-level keys), prompts for the password,
installs `/etc/sudoers.d/m1-nopasswd` and `/etc/kcpassword` /
`autoLoginUser`. After that, CAPI's bootstrap proceeds without ever
needing a correct password in its Secret.

If the fleet pubkey isn't on the host (rare — Scaleway didn't
inject), the script's SSH probe fails with `Permission denied`.
Recover by VNC'ing into the host and pasting the pubkey into
`~/.ssh/scw_authorized_keys`, then re-running the script. Don't
bother with `~/.ssh/authorized_keys` — Scaleway's `sshd_config`
reads both files, but `scw_authorized_keys` is the one the
first-boot injection writes to, so anything you add there
mirrors the auto-inject convention.

### Detach a CR without releasing its Scaleway host

Reserved for recovering from a duplicate-claim state (multiple CRs
ended up bound to the same Scaleway server) or for hand-rolling a CR
off a host that's actively serving traffic. The standard
`kubectl delete machine <name>` path always calls Scaleway's
`ReleaseToPool` against the bound host (rename + reinstall), which
is the wrong move when the host is shared OR you want to keep its
current state intact.

The reconciler skips Scaleway release whenever `status.serverID` is
empty at delete time. But clearing `status.serverID` before the
delete races the reconcile loop — it sees the empty serverID and
runs `AdoptFromPool` against the pool. To latch the loop off
during cleanup, set the CAPI `cluster.x-k8s.io/paused` annotation
on the CR *before* clearing status:

```bash
NS=tuist
NAME=tuist-tuist-runners-fleet-mndbc-xxxxx

# 1. Latch the reconciler off — annotate FIRST. Until this lands,
#    every subsequent patch is racing.
kubectl -n "$NS" annotate scalewayapplesiliconmachine "$NAME" \
  cluster.x-k8s.io/paused=true --overwrite

# 2. Clear status.serverID (so reconcileDelete skips ReleaseToPool)
#    and spec.providerID (so CAPI core doesn't keep referencing
#    the abandoned binding).
kubectl -n "$NS" patch scalewayapplesiliconmachine "$NAME" \
  --subresource=status --type=merge -p '{"status":{"serverID":""}}'
kubectl -n "$NS" patch scalewayapplesiliconmachine "$NAME" \
  --type=merge -p '{"spec":{"providerID":null}}'

# 3. Delete the parent Machine. The pause annotation only latches
#    reconcileNormal — reconcileDelete still runs on
#    DeletionTimestamp regardless, observes the empty serverID,
#    and skips the Scaleway release.
kubectl -n "$NS" delete machine "$NAME"
```

The MachineSet will create a replacement CR with a fresh suffix,
which adopts an unclaimed pool host on its next reconcile.

After cleanup, if you renamed the original Scaleway host
out-of-band (e.g. during a duplicate-claim untangling), rename it
back so the pool prefix matches and a future `AdoptFromPool` can
pick it up:

```bash
scw apple-silicon server update <id> zone=<zone> name=tuist-pool-...
```

- macOS custom volumes reuse the shared runner-cache lifecycle with an APFS
  backend; rollout and compatibility are documented in `infra/tart-kubelet/custom-cache-volumes.md` at repository root.

### Scaleway processor maintenance

`ScalewayAppleSiliconMachine` accepts explicit `tuist.dev/os-update` requests for
the xcresult fleet. See [serialized maintenance](scaleway-os-maintenance.md) for
requirements, the plan-first task, status phases, the persistent fleet lock and
canary/rollback checks. The controller pauses only its configured Deployment,
evicts through namespace-scoped RBAC, and waits for the guest drain before an
install. Failures retain owned holds; never clear a fleet Lease just to advance
another host. No release-triggered or scheduled OS policy is enabled.

## Kura LVM first-boot layout

LVM installation requires the explicit `tuist.dev/kura-storage-layout: lvm-v1`
annotation on the infrastructure Machine or rack host (or `rack-seed --kura-lvm`
for a deliberately prepared standalone seed). For a rented pool, set it on the
MachineDeployment's `spec.template.metadata.annotations` (an OVH fleet does
this with `ovhFleets.<key>.kuraStorageLayout`); CAPI passes Machine
annotations to the cloned infrastructure Machine. Do not put it on the outer
infrastructure-template metadata. Select replacement pools only after planning
landing capacity; no managed pool opts in by
default. Cache taints alone retain the full shared-XFS data disk. Annotating a
joined host does not convert it.

A rack storage host sets the annotation through `rackLinuxFleet.hosts[].kuraStorageLayout`,
and its data LV size through `kuraDataLVSize` (`tuist.dev/kura-data-lv-size`,
default 128G). Both apply at the next published install, so the host's
`reinstallGeneration` must be raised for them to apply. The rack seed installs
`thin-provisioning-tools` and persists `dm_thin_pool`, so the CSI driver's thin
pool activates after a reboot.

Explicitly enrolled rented Linux cache hosts (the `tuist.dev/kura-cache`
taint) convert their installer's empty XFS `/data` md
filesystem to the `kura-volumes` VG before quota setup and kubelet binds.
When the installer omits the data mount/fstab entry, bootstrap accepts exactly
one unmounted XFS md filesystem and inspects it read-only; ambiguous devices,
populated filesystems and a populated unmounted `/data` directory are refused.
`controllers/linux/kura_lvm_setup.sh` creates an 80 GiB XFS `data` LV with
`prjquota` (128 GiB on hosts converted before 2026-11-09); the remaining
extents back CSI volumes. `/data` then holds only containerd's store, capped by
its 64 GiB project quota below the kubelet's 85% image GC and eviction line,
and the kubelet root. It journals the source
before wiping, resumes interrupted PV/VG/LV creation, and refuses a populated
filesystem or an already-joined legacy host. Existing nodes require a reinstall.
Before any destructive step it also installs `thin-provisioning-tools` (LVM
needs `thin_check` to activate thin pools after reboot), persists `dm_thin_pool`
in `/etc/modules-load.d/kura-thin-pool.conf`, loads it, and fails unless
`dmsetup targets` lists `thin-pool`
([thin contract](../kura-volumes-csi/thin/interface.md)). Rack curtin layouts
do not run this script.
The Vultr conversion uses the same function for its detached non-ESP RAID leg;
the root still loses its mirror, and conversion gates require the VG. Existing
successful Vultr conversion records are not invalidated by this change.
Explicitly enrolled rack storage installs create the same VG with a 128 GiB data LV directly through
curtin in `internal/rackinstall/seed.go`, for both USB and resident-installer
layouts. Existing rack disks are never converted by bootstrap or drift. Machine deletion also reaps claims pinned
by `topology.kura-volumes.tuist.dev/node`. Evacuate workloads and retained claims
before deleting an outgoing Machine; prepare replacement capacity first.
