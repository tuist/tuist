# Tuist ClusterClass + Cluster CRs

Self-hosted Kubernetes manifests for the Tuist workload clusters
(staging / canary / production), reconciled by our own
management cluster running CAPI + caph. Production Kura regions are
dedicated node pools inside the production workload cluster.

## Why a ClusterClass

ClusterClass is CAPI's native templating layer. We author one
`ClusterClass` (`tuist-hcloud`) that defines the reusable shape — HA
control plane, worker-pool variables, network config,
`KubeadmControlPlaneTemplate`, `HCloudMachineTemplate` — and per-cluster
`Cluster` CRs reference it via `topology.classRef.name`, only specifying
what differs (replica counts, machine types per pool, labels, taints).
K8s minor bumps are a `topology.version:` edit on each Cluster CR, one
cluster at a time. The ClusterClass pins `KUBERNETES_VERSION` for apt; a
Cluster ahead of the pin gets its packages from the
`*KubernetesPackages` patches. Once every Cluster has moved, move the pin
and both patches' `enabledIf` versions together (that rolls each cluster
once). Annotate a MachineDeployment topology with
`topology.cluster.x-k8s.io/defer-upgrade: ""` to keep it on the older
kubelet. The bare-metal `stateful-worker` pools need that: their templates
install from a fixed `pkgs.k8s.io` channel, and rolling them reinstalls the
box under ClickHouse.

## Layout

```
clusters/
├── README.md                  this file
├── clusterclass-tuist.yaml    the tuist-hcloud ClusterClass  (mgmt-cluster-apply.yml)
├── bare-metal.yaml            runner substrate: bare-metal-worker class
│                              (Kata, whole-disk root)        (mgmt-cluster-apply.yml)
├── bare-metal-stateful.yaml   stateful substrate: stateful-worker class
│                              (separate /data, no Kata, per-cluster RAID;
│                              carries ClickHouse)            (mgmt-cluster-apply.yml)
├── machinedrainrules.yaml     per-workload drain behaviour   (mgmt-cluster-apply.yml)
├── clusterclass-check/        render check for the control-plane patches
└── workloads/                 Flux-reconciled Cluster CRs (infra/flux/mgmt/)
    ├── staging/{cluster,kustomization}.yaml
    ├── canary/{cluster,kustomization}.yaml
    ├── production/{cluster,kustomization}.yaml
    └── atlas/{cluster,kustomization}.yaml   tenant (migrated from tuist/atlas)
```

## Reconciliation ownership

Two mechanisms apply these manifests, split deliberately (see
[spec 72](https://atlas.tuist.dev/engineering/specs/72) and `infra/flux/mgmt/README.md`):

- **Flux** (`infra/flux/mgmt/`) continuously reconciles the per-cluster
  `Cluster` CRs under `workloads/`, one Flux `Kustomization` per subdir,
  scoped never to prune a `Cluster` object. This is the source of truth
  for the staging / canary / production and atlas topologies.
- **`mgmt-cluster-apply.yml`** keeps everything else at the flat `clusters/`
  path: the immutable `clusterclass-tuist.yaml` and `bare-metal*.yaml`
  templates (whose delete-and-apply fallback for `field is immutable` a plain
  Kustomization can't reproduce — a new `bare-metal*.yaml` is picked up by its
  glob without touching the workflow) and `machinedrainrules.yaml`.
  Flux never sees these files.

### Changing a variable without a deploy

A ClusterClass variable on a Cluster CR changes through a PR, and Flux applies
it within ten minutes of the merge. To change one faster, or to revert one
without pushing to main (an incident, or a step that misbehaves), pin the
Cluster instead:

```bash
mise run k8s:cluster-variable <env> <variable> <value> "<why>"   # or --unset
```

It runs against the current kubeconfig context, the management cluster's
admin kubeconfig. It suspends `cluster-<env>` with the field manager
`flux-client-side-apply`, then patches that one variable on the Cluster. The
suspend has to come first and has to use that manager. Without the suspend,
Flux puts main's value back within ten minutes. A suspend made with kubectl's
default manager (`kubectl-patch`) lasts only until the parent `flux-system`
Kustomization's next apply, which every push to main triggers, because
kustomize-controller takes over every manager whose name starts with
`kubectl`. The patch itself takes effect at once; the control plane then rolls
one member at a time, which took about ten minutes on staging (2026-12-02).

While it is pinned, Flux applies nothing from main to that Cluster, including
unrelated changes such as a pool resize. So the tool stamps the Kustomization
with who pinned it, when and why (`tuist.dev/pinned-by`, `-at`, `-reason`,
kept from the first pin) and appends every change to
`tuist.dev/pinned-changes`; `mise run k8s:cluster-variable <env> --status`
prints them. "Workload Cluster pinned against Flux" in
`infra/helm/k8s-monitoring/alerts.md` fires once a `cluster-*` Kustomization
has been suspended for 24 hours. Bring main to the pinned value, then hand the
Cluster back:

```bash
mise run k8s:cluster-variable <env> --resume
```

`--resume` makes Flux fetch main first, then prints what applying that
revision would change on the live Cluster: the variables compared by name (a
dry run cannot show those, because Flux first takes over the fields the tool
wrote and then removes or resets them), and a server-side `kubectl diff` with
Flux's field manager for everything else. When anything differs it asks before
resuming (`--yes` skips the question; without a terminal it refuses). Resuming
clears the stamps.

A rehearsal against a local API server, applying with kustomize-controller
v1.9.5's own apply code (`fluxcd/pkg/ssa` v0.76.2), showed all of this: a bare
patch reverted by the next apply, a `kubectl-patch` suspend dropped by the
parent's next apply, a `flux-client-side-apply` suspend kept through two, the
stamps kept through the parent's apply and changes accumulating, `--resume`
listing the pinned variables it would reset and refusing without `--yes`, and
`--resume --yes` handing the Cluster back to main.

Tenant `Cluster` CRs were migrated in from `tuist/{hive,once,atlas}`
(`infra/k8s/cluster-production.yaml`). Keep each `workloads/<tenant>/cluster.yaml`
byte-identical to the live object so the first Flux reconcile is a no-op;
the tenant-repo copies are then retired to a pointer.

## Target shape per cluster

| Cluster | CP | Workers |
|---|---|---|
| `tuist-staging` | 3× cpx22 | md-0: 5× cpx32; md-egress: 2× cpx22 (`pool=egress`, HA stable-egress gateway); md-clickhouse: 1× AX42-1 in `fsn1` (`pool=clickhouse`, `stateful-worker`); kura: 3× ccx13 (`pool=kura`, autoscaled 3→12); runners-linux: 1× OVH RISE-S in `gra` (`pool=runners-linux`) |
| `tuist-canary` | 3× cpx22 | md-0: 6× cpx32; md-egress: 2× cpx22 (`pool=egress`, HA stable-egress gateway); kura: 3× ccx13 (`pool=kura`); runners-linux: 1× OVH RISE-S in `gra` (`pool=runners-linux`) |
| `tuist` (production) | 3× cpx32 | md-0: 10× ccx23 (`pool=general`); md-egress: 2× cpx22 (`pool=egress`, HA stable-egress gateway); md-processor: 2× cpx62 (`pool=processor`, autoscaled 2→6); kura: 3× ccx13 (`pool=kura`, autoscaled 3→12); kura-us-east: 3× ccx13 in `ash` (`pool=kura-us-east`, autoscaled 3→32); kura-us-west: 3× ccx13 in `hil` (`pool=kura-us-west`, autoscaled 3→12); runners-linux: 6× OVH RISE-L in `gra` (`pool=runners-linux`) |

Canary's general-purpose pool runs its three CNPG instances and reserves
capacity for deployment hooks and rolling-update surge pods. Without that
headroom the 512Mi ClickHouse schema-clone hook stays unschedulable until Helm
times out and rolls back. After
changing this pool, wait for Flux to reconcile and the new worker to become
Ready before retrying the deployment.

Production's general pool includes capacity to qualify Pulse's distributed
backend while Pulse continues serving live traffic. The increase from five to
eight ccx23 Hetzner Cloud VMs is preliminary qualification capacity, not a
load-qualified minimum; it does not add bare-metal workers. Scale it down only after
cutover and retirement of the old workload, with the remaining placement checked
for server rollout surge, host anti-affinity and a single worker failure. Removing
Pulse alone does not establish that the HA backend fits on the smaller pool.
The ninth and tenth workers (December 2026) are server capacity, not Pulse
capacity: they hold the server's HPA maximum of 7 replicas at 1 CPU, one per
node by required anti-affinity, plus rollout surge and a single worker failure.
A 1.5 CPU server request stalled production rollouts on this pool, so add
workers before raising it.
Keep the pool larger than the server's `maxReplicas` when scaling it down.

`tuist-pentest`, the fixed-duration security-assessment cluster, is retired.
Its manifest is removed, the live cluster was deleted on 2026-10-21, and its
workflows and values files were removed afterwards.

The `md-egress` pool is the HA (≥2 node) stable-egress gateway: the
production Phoenix server's public egress is SNAT'd through the active
node's Hetzner Floating IP, with the failover controller keeping the IP +
active label on one Ready candidate. It exists on staging/canary too so
the failover path is exercised down the deployment cascade before
production. See the pool comment in `cluster-production.yaml`.

## Worker health checks

Each MachineDeployment class in the ClusterClass defines a
`MachineHealthCheck`: Ready `Unknown` or `False` for 5 minutes on cloud
workers, and 10 minutes on bare metal, where remediation stays disabled. A
pool's `healthCheck` in a Cluster CR replaces the class block entirely, not
field by field. If an override sets only `remediation`, the pool gets no
unhealthy node conditions and only the default startup timeout. Overrides
must restate `checks`.

Cloud workers remediate one unhealthy node at a time (`unhealthyInRange:
"[0-1]"`). When two nodes in a pool are unhealthy at once, CAPI holds, and the
"Worker node pool below desired replicas" alert pages after 15 minutes.

`nodeLockupHardening` is an opt-in worker variable that applies the kernel
lockup panics and systemd watchdog from `cluster-api-provider-tuist` to cloud
workers. Changing it rolls the pool, so set it as a MachineDeployment override
one pool at a time.

These nodes get `net.mptcp.enabled = 0` (Multipath TCP off) from the platform
chart's `disableMultipathTCP` DaemonSet, not from the templates here: changing a
ClusterClass template rolls every pool that uses it. A node that joins later gets
the value when that pod starts, so the listeners its kubelet and Cilium opened
before then stay MPTCP until they restart.

Variables exposed by the ClusterClass: control plane replicas + machine
type, per-pool machine type, region (default `fsn1`), SSH key name,
optional Hetzner Cloud Network config, optional placement groups.

Managed Kura region mapping is:

| Product region | Cluster ID | CAPI Cluster | Hetzner location |
|---|---|---|---|
| `eu-west` | `eu-west-1` | `tuist` node pool `kura-dedibox` | OVHcloud, Gravelines |
| `us-east` | `us-east-1` | `tuist` node pool `kura-us-east` | `ash` |
| `us-west` | `us-west-1` | `tuist` node pool `kura-us-west` | `hil` |

## Image strategy

Hetzner-published Ubuntu images plus cloud-init that installs containerd
+ runc + kubelet at first boot (~2–3 min cold start). Simple to reason
about; no Packer pipeline. Acceptable for the autoscaler's `md-processor`
2→6 cadence; if scaling latency becomes painful we can introduce a
pre-baked image without changing the ClusterClass shape.

## Replacing a production runner node

Production runner-node replacement is not automated. The fleet has
exactly two pre-ordered physical hosts, so the current MachineDeployment
cannot create a current-revision replacement before releasing an old
node. Deleting an individual Machine can also let its outdated
MachineSet recreate the old revision.

Do not delete a claimed `HetznerBareMetalHost` or remove its finalizers.
The safe prerequisite is a third pre-ordered production runner host and
a matching replica increase. That gives the MachineDeployment spare
capacity to create and verify a current-revision node before an old node
is drained.

## Upgrading the ClickHouse pool in place

The `stateful-worker` class (`md-clickhouse`) is `OnDelete`. A new
`topology.version` moves the MachineDeployment's template and replaces no
Machine. Replacing a box would reinstall it, wiping `/data` and with it that
ClickHouse replica, and would change its node name, which
`clickhouse.managed.persistence.localVolume.nodeNames` pins the replica to.
Each Kubernetes minor is therefore applied to the boxes in place, one box at
a time.

CAPI's Cluster webhook refuses the next `topology.version` bump until every
Machine's `spec.version` matches its MachineDeployment
(`validateTopologyMachineDeploymentVersions`). It reads `spec.version` and
never the kubelet, and `spec.version` is mutable. So the procedure ends by
recording the new version on each Machine. The Machines stay owned by their
old MachineSet and show as not up to date, which `OnDelete` leaves alone. A
box that is reprovisioned later joins at the template's version anyway.

Everything below the PR is a human operation:
- On canary and production it needs an elevation covering cordon, drain
  and `kubectl debug node`, or root SSH to the box.
- The Machine patch needs write access to the management cluster.

1. Merge the Cluster CR change: drop `topology.cluster.x-k8s.io/defer-upgrade`
   from `md-clickhouse`, or bump `topology.version` with the pool following
   it. Wait for Flux to apply it. The MachineDeployment's
   `spec.template.spec.version` then reads the new version, and no Machine
   is replaced.
2. Check both replicas are healthy first. All `tuist-tuist-clickhouse-*` pods
   must be Ready: Ready means `/replicas_status` reports the replica caught
   up. The PodDisruptionBudget refuses the drain otherwise, and that refusal
   is the point. Check that the last backup CronJob runs succeeded.

   Then check that no backup is running. Don't drain either box while one
   is, including the box whose replica isn't running it. Backups run at
   01:00 UTC: the weekly full on Mondays takes about 11 hours on production,
   and the daily incremental takes much less. On production on 2026-11-09,
   draining `clickhouse-1`'s box failed the full that `clickhouse-0` had
   been writing for 7 hours. It failed with an S3 `RequestCanceled` 21
   seconds after the eviction, and the Job's one retry then started again
   from scratch. Before draining, both of these must be empty:

   ```bash
   kubectl -n <namespace> get jobs | grep clickhouse-backup | grep Running
   kubectl -n <namespace> exec tuist-tuist-clickhouse-0 -c clickhouse -- \
     sh -c 'clickhouse-client --password "$TUIST_CLICKHOUSE_PASSWORD" \
       -q "SELECT name, start_time FROM system.backups WHERE status = '\''CREATING_BACKUP'\''"'
   ```

   Repeat the `system.backups` query on `tuist-tuist-clickhouse-1`. The
   server can keep writing a backup after its Job has failed or hit its
   deadline. That's why `system.backups` is the check, not the Job's status.
3. For **one** box (`NODE=bm-...-md-clickhouse-...`):

   ```bash
   kubectl cordon "$NODE"
   kubectl drain "$NODE" --ignore-daemonsets --delete-emptydir-data --timeout=15m
   # ClickHouse stops; its local PV stays on disk.
   kubectl debug node/"$NODE" -it --profile=sysadmin --image=ubuntu:24.04 \
     -- nsenter --target 1 --mount --uts --ipc --net --pid -- bash
   ```

   On the host, first run `dpkg --audit`. A half-configured unrelated package
   makes every `apt-get install` exit 100 even when the requested packages
   install. We saw this with `openssh-server` after unattended-upgrades,
   because its postinst can't start `ssh.socket` while the boot-time sshd
   holds :22. Leave that package alone, and check the result with
   `dpkg -l kubeadm kubelet kubectl` (`ii` or `hi`) instead of apt's exit code.

   Then, with `V` the control plane's patch version (for example `1.35.10`):

   ```bash
   V=1.35.10; MINOR=${V%.*}
   cp -a /var/lib/kubelet/config.yaml /var/lib/kubelet/kubeadm-flags.env /root/
   curl -fsSL "https://pkgs.k8s.io/core:/stable:/v$MINOR/deb/Release.key" \
     | gpg --batch --yes --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
   echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v$MINOR/deb/ /" \
     > /etc/apt/sources.list.d/kubernetes.list
   apt-get update
   apt-mark unhold kubelet kubeadm kubectl
   apt-get install -y kubeadm="$V-*"
   kubeadm upgrade node
   apt-get install -y kubelet="$V-*" kubectl="$V-*"
   apt-mark hold kubelet kubeadm kubectl
   # The reservations and eviction thresholds are flags in kubeadm-flags.env;
   # both files should come back unchanged apart from version-specific defaults.
   # On 1.35, kubeadm drops --pod-infra-container-image (kubelet 1.35 rejects it).
   diff /root/kubeadm-flags.env /var/lib/kubelet/kubeadm-flags.env
   diff /root/config.yaml /var/lib/kubelet/config.yaml
   dpkg -l kubeadm kubelet kubectl
   systemctl daemon-reload
   # The debug shell's exec stream runs through this kubelet, so a direct
   # restart cuts it mid-command. Restart a few seconds after returning.
   systemd-run --on-active=3 --unit=tuist-kubelet-restart systemctl restart kubelet
   ```

   Expected noise: `kubeadm upgrade node` warns that it can't read the
   `kube-proxy` ConfigMap, because the node identity has no access to it.
   The node keeps the `node.cluster.x-k8s.io/outdated-revision:PreferNoSchedule`
   taint, because its Machine stays on the old MachineSet. The kubelet log's
   "Nameserver limits exceeded" errors predate the upgrade.

   Exit the debug shell, delete the debug pod (`kubectl get pods | grep node-debugger`),
   and then:

   ```bash
   kubectl get node "$NODE" -o jsonpath='{.status.nodeInfo.kubeletVersion}'  # v1.35.10
   kubectl uncordon "$NODE"
   ```

   Wait for that ClickHouse pod to be Ready again. It restarts on its own
   data and only catches up on the writes it missed. Before the next box,
   check in both pods (`clickhouse-client --password "$TUIST_CLICKHOUSE_PASSWORD"`):
   - In `system.replicas`, no table is `is_readonly`, `absolute_delay` is 0
     and `active_replicas` equals `total_replicas`.
   - `system.replication_queue` has no entries with `last_exception`.
   - Per-table `sum(rows)` over active `system.parts` agrees between the two
     pods. Small gaps from live inserts close within a minute.
     `last_queue_update_exception` keeps the last Keeper error after
     recovery, so a stale value there is not a failure.
4. Repeat step 3 for the other box. Never start it before the first replica
   is Ready.
5. On the management cluster, record the version on both Machines. Without
   `KUBECONFIG`, kubectl falls back to `localhost:8080`:

   ```bash
   export KUBECONFIG=$(mktemp)
   op document get "kubeconfig: tuist-mgmt" --vault tuist-k8s-mgmt-admin > "$KUBECONFIG"
   for m in $(kubectl -n org-tuist get machines \
       -l cluster.x-k8s.io/cluster-name=<cluster>,topology.cluster.x-k8s.io/deployment-name=md-clickhouse -o name); do
     kubectl -n org-tuist patch "$m" --type merge -p '{"spec":{"version":"v1.35.10"}}'
   done
   rm -f "$KUBECONFIG"; unset KUBECONFIG
   ```

   The next `topology.version` bump is then accepted.

## Resizing the control plane

`hcloudControlPlaneMachineType` is patched into the control-plane
`HCloudMachineTemplate`, so changing it makes the topology controller
create a new template and roll the `KubeadmControlPlane`. KCP uses its
default rolling update (`maxSurge: 1`): it adds a fourth member on the new
type, which joins etcd as a learner and is promoted to a voter, then removes
one old member. It repeats that three times. Each step replaces a Hetzner
server, so the control-plane nodes get new names and public IPs.

Merging a change under `workloads/` is the apply: Flux polls the repository
every minute, so the roll starts about a minute after merge. Before merging:

- If the CAPI or caph controllers changed since the last control-plane roll,
  rehearse with a same-type roll on staging (set the staging KCP's
  `spec.rollout.after` to now) rather than resizing staging. Check the field
  with `kubectl explain kcp.spec.rollout.after` (older APIs use
  `spec.rolloutAfter`), and confirm a new control-plane Machine appears;
  if none does, nothing rolled.
- Confirm etcd has three healthy voters (`etcdctl endpoint status --cluster`
  in an etcd pod, which needs `/elevate` for `pods/exec`; without it,
  `etcd_server_has_leader` is 1 on every member, leader changes are flat, and
  WAL fsync p99 is normal) and the KCP reports three up-to-date, Ready
  replicas.
- Check the fleet for host rules that pin the API endpoint to one member.
  The roll gives every member a new server, and a member's IP is not always
  reused, so a node whose host NATs the load balancer address to a single
  member loses the API when that member is removed. On 2026-10-07 a
  redirect left over from an incident took the EU East Kura node down this
  way (see `infra/kura-controller/incidents/2026-09-22-eu-east.md`). On
  each Linux fleet host, `sudo iptables -t nat -S OUTPUT` must show nothing
  that matches the load balancer address or a control-plane member's IP.
  During the roll, a worker that goes NotReady right after a member is
  deleted points to such a pin.
- Pick an off-peak window with no server deploy running or queued.
- Silence `Hetzner control-plane load-balancer target unhealthy` for the
  window: each new member is a load-balancer target for several minutes
  before its apiserver answers. The Flux `Kustomization` also times out
  (15 minutes) before the roll finishes. Neither is a failure signal.

The control-plane `MachineHealthCheck` never remediates a member that fails
to register a Node (`nodeStartupTimeoutSeconds: 0`), so a stuck join halts
the roll with the old members still serving. Deleting the stuck Machine also
deletes its server, and KCP immediately creates a replacement, so pause first:
annotate the `KubeadmControlPlane` with `cluster.x-k8s.io/paused` and diagnose
on the stuck host. Pause only the KCP, not the `Cluster`: pausing the Cluster
also stops every worker pool from scaling or remediating. Then remove the
annotation and either delete the stuck Machine (KCP retries) or revert.
Reverting the type is another full roll, not an undo.

## API server flags, volumes and files

Opt-in API server features (the metrics label manifest, the audit log, GitHub
Actions OIDC) each need a flag, a hostPath volume and a file. Cluster API
patches can only add or replace whole arrays at `apiServer.extraArgs` and
`apiServer.extraVolumes`, so one patch owns each array and builds it from
every feature's variable: `KubeadmControlPlaneKubeletAddressTypes` for
`extraArgs`, `ApiServerExtraVolumes` for `extraVolumes`. A feature adds its
entries to those two templates and appends only its file (`files/-`) in its
own patch. A second patch that writes either array replaces the first's
entries without any error, and the control plane rolls without them.

`mise run k8s:lint-clusterclass-patches` renders the control-plane patches
with every variable on, and with each feature on alone, and fails when a
flag or volume one patch renders is missing from the result, when a File
volume has no file, or when the defaults change the base template at all,
which would roll every control plane. `mgmt-cluster-apply.yml` runs it before
applying anything.

## Encryption at rest

Without an `EncryptionConfiguration` the API server stores Secrets in etcd as
plaintext. The `etcdEncryptionAtRest` variable adds one for `secrets`, with
secretbox (XSalsa20-Poly1305, a 256-bit key). It protects etcd data that
leaves a control-plane node: snapshots, a disk Hetzner reuses, a leaked etcd
client certificate. It does not protect against root on a control-plane node,
which holds the key, or against the management cluster, which holds it next to
the cluster's CA keys; Cluster API also passes the key to the server as user
data, like those CA keys.

The variable has three values, and every Cluster CR declares it (a test in
`clusterclass-check` fails otherwise):

| Value | API server reads | API server writes |
| --- | --- | --- |
| `off` | plaintext | plaintext (no `--encryption-provider-config`) |
| `identity-first` | plaintext and secretbox | plaintext |
| `secretbox-first` | secretbox and plaintext | secretbox |

Each change rolls the control plane one member at a time, so for a while
members of two neighbouring values serve together. Neighbours read what each
other write. `off` and `secretbox-first` do not, and the variable's validation
rule refuses a change between them. A member configured `off` in a cluster
holding encrypted Secrets never becomes Ready (its Secrets cache fails with
`identity transformer tried to read encrypted data`), so the roll would stall.
The rule only sees changes from a value the Cluster already declares, which is
why no Cluster CR may drop the entry.

The key lives in `<cluster>-etcd-encryption` (key `key`, base64 of 32 random
bytes) in `org-tuist` on the management cluster: `tuist-staging`,
`tuist-canary`, `tuist` for production, `atlas-production`. Cluster API copies it to each new
control-plane member, and `/usr/local/sbin/tuist-etcd-encryption-config`
joins it with the step's provider order before kubeadm runs. A missing Secret
leaves the new Machine waiting for its bootstrap data while the old members
keep serving; create the Secret or set the value back. A key that is not 32
bytes stops the member before kubeadm.

**Losing the key loses every Secret written since `secretbox-first`.** Most are
ESO-synced from 1Password and come back on the next sync; the rest (Helm
release state, ServiceAccount token Secrets, cert-manager keys, CNPG's
generated Secrets) do not.

### Turning it on, per cluster (staging, then canary, then production)

Everything here is a person's job: the key Secret needs the management
kubeconfig, and the rewrite reads and writes every Secret with the workload
cluster's admin kubeconfig, which no elevation grants. Use the pre-roll checks
in "Resizing the control plane" for each roll (three healthy etcd voters,
off-peak, no deploy running, the load-balancer alert silenced).

1. Create the key in 1Password (`tuist-k8s-mgmt-admin`, item
   `ETCD_ENCRYPTION`, one concealed field per cluster), then copy it to the
   management cluster. The key goes through pipes only, never a terminal,
   an argument or a file:

   ```bash
   # First cluster: create the item. Later clusters: add a field instead,
   # e.g. openssl rand -base64 32 | jq -Rc '{fields: [{label: "tuist-canary", type: "CONCEALED", value: .}]}' \
   #   | op item edit ETCD_ENCRYPTION --vault tuist-k8s-mgmt-admin
   openssl rand -base64 32 \
     | jq -Rc '{title: "ETCD_ENCRYPTION", category: "SECURE_NOTE",
                fields: [{label: "<cluster>", type: "CONCEALED", value: .}]}' \
     | op item create --vault tuist-k8s-mgmt-admin - > /dev/null
   op read -n "op://tuist-k8s-mgmt-admin/ETCD_ENCRYPTION/<cluster>" | base64 -d | wc -c   # 32

   op read -n "op://tuist-k8s-mgmt-admin/ETCD_ENCRYPTION/<cluster>" \
     | kubectl -n org-tuist create secret generic <cluster>-etcd-encryption \
         --from-file=key=/dev/stdin --dry-run=client -o json \
     | jq '.metadata.labels = {"cluster.x-k8s.io/cluster-name": "<cluster>"}' \
     | kubectl create -f -
   kubectl -n org-tuist get secret <cluster>-etcd-encryption \
     -o jsonpath='{.data.key}' | base64 -d | base64 -d | wc -c                    # 32
   ```

   `kubectl create` refuses to overwrite an existing Secret, so a rerun never
   replaces a key that data may already be encrypted with. While the variable
   is `off` nothing reads the Secret.

2. Set `etcdEncryptionAtRest: identity-first` on that Cluster CR and merge.
   Wait until the KubeadmControlPlane reports every replica up to date and
   Ready. Nothing is encrypted yet; every member can now read secretbox.
3. Take a snapshot ("Backing up etcd" below), in the same slot. Then set
   `secretbox-first` and merge. Wait for the same.
4. Rewrite every Secret, so the ones written before step 3 are encrypted, and
   check etcd holds no plaintext Secret:

   ```bash
   mise run k8s:etcd-encryption rewrite
   mise run k8s:etcd-encryption verify secretbox
   ```

   `verify` prints counts and key names, never values. Run the rewrite after
   the roll finishes: a write served by a member still on `identity-first`
   stays plaintext.

### Reverting

Every step goes back one step, without a deploy, and nothing becomes
unreadable on the way:

| Step | Revert | Takes effect |
| --- | --- | --- |
| Key Secret created | `kubectl -n org-tuist delete secret <cluster>-etcd-encryption`, only while the variable is `off` | at once |
| `identity-first` | `mise run k8s:cluster-variable <env> etcdEncryptionAtRest off "<why>"` | one control-plane roll, about 10 minutes |
| `secretbox-first` | `mise run k8s:cluster-variable <env> etcdEncryptionAtRest identity-first "<why>"`, then after the roll `mise run k8s:etcd-encryption rewrite` and `verify identity` | writes go plaintext member by member over the roll, about 10 minutes; the rewrite takes as long as the Secrets take to read and write |
| Rewrite | nothing to undo: every member reads both forms | n/a |

A revert in the middle of a roll is safe: neighbouring values read each
other's data, so the Cluster rolls to the reverted value with members of both
values serving. Never go from `secretbox-first` to `off` in one step (the
variable's rule refuses it), and keep the key Secret until `verify identity`
passes. Then make main match and `--resume` (see "Changing a variable without
a deploy").

**Cleanup later:** once every cluster is on `secretbox-first`, the
`identity-first` and `off` values, their branch of the patch and the
transition rule can go. identity then stays listed second only as the way
back.

### Validation

`clusterclass-check` renders each value and checks the provider order, the
flag, the volume and the key file, and that the transition rule allows exactly
the neighbouring pairs. Cluster API v1.13.8's variable validation, run on the
same definition, refused `off` to `secretbox-first` and back and allowed the
rest. A local simulation (Kubernetes 1.36.6 API servers sharing one etcd 3.6.6,
with the files this ClusterClass renders) moved three members one at a time
through every step and back, wrote from members of both values at each mixed
step, and read every Secret from every member; the rewrite and `verify` passed
in both directions.

## Backing up etcd

The workload clusters' etcd has no scheduled backup (the management cluster's
has, see `infra/k8s/mgmt/etcd-snapshot.yaml`). Take one by hand before a
change that can make stored data unreadable, above all `secretbox-first` and
its rewrite: if the key is lost there, the snapshot is the only copy of the
Secrets that 1Password does not hold.

A snapshot holds every Secret of the cluster, in the clear before
`secretbox-first` and encrypted with the cluster's key after. Treat it like
the key: it lives only in 1Password, next to the key, and never in a
terminal, an orb or a repository.

### Taking one

A person, on their own machine with `kubectl`, `jq`, `op` and `gzip`, the
workload cluster's admin kubeconfig as the current context and the management
admin vault in 1Password. It took 13 seconds in the rehearsal and grows with
the database; it adds no load beyond one snapshot read and puts two copies of
the database on one control-plane node's disk while it runs.

```bash
f=~/<cluster>-etcd-$(date -u +%Y%m%dT%H%MZ).db
mise run k8s:etcd-snapshot "$f"
```

The task runs one Pod on a control-plane node (deleted on exit, also on
failure): it saves a snapshot from that node's etcd member, restores it into a
new data directory, which checks the snapshot's integrity hash, starts a
separate etcd on the restored data, and compares every key, value and revision
with the live member at the snapshot's revision. Only then does it copy the
file out, check its sha256 against the Pod's, and print `OK` with the
revision, the sha256 and the key counts per resource. Values pass only through
`sha256sum`; nothing prints them. It fails with `compacted already?` when the
live member compacted past the snapshot's revision before the comparison (the
API server compacts every five minutes): run it again.

Store it and remove the local copy:

```bash
gzip -9 "$f"
op document create "$f.gz" --vault tuist-k8s-mgmt-admin \
  --title "<cluster> etcd $(date -u +%F) rev <revision> sha256 <first 12 of the sha256>"
op document get "<that title>" --vault tuist-k8s-mgmt-admin | gunzip | shasum -a 256   # the sha256 printed above
rm "$f.gz"
```

Keep it until `verify secretbox` passed on that cluster and two weeks went by,
then delete the document. Secrets rotated in between are stale in it.

### Restoring Secrets from it

This is the recovery the snapshot is for: Secrets that cannot be read any more
(the key is lost, or a rewrite stored something wrong). It puts the snapshot's
values back into the live etcd, raw, under the same keys. Before
`secretbox-first` they are plaintext, which every value of
`etcdEncryptionAtRest` reads. It does not restore a whole cluster; that is a
separate disaster recovery with Cluster API and is not covered here.

What to expect first: an API server that finds a Secret it cannot decrypt
fails to fill its Secrets cache, so `/readyz` fails on every member and every
LIST of Secrets fails, while other requests are still served (GETs were in
the rehearsal; `exec` into a member was not tried). With `controlPlaneLoadBalancerHealthCheck: https` that takes every
member out of the load balancer, so set it to `tcp` first ("Load balancer
health check").

On the same machine, with the snapshot fetched from 1Password into a private
directory and etcd's own tools (`brew install etcd`, or the release archive
for the cluster's etcd version):

```bash
umask 077; cd "$(mktemp -d)"
op document get "<title>" --vault tuist-k8s-mgmt-admin | gunzip > snapshot.db
etcdutl snapshot restore snapshot.db --data-dir restored --name verify \
  --initial-cluster verify=http://127.0.0.1:12380 --initial-advertise-peer-urls http://127.0.0.1:12380
etcd --data-dir restored --name verify --listen-client-urls http://127.0.0.1:12379 \
  --advertise-client-urls http://127.0.0.1:12379 --listen-peer-urls http://127.0.0.1:12380 \
  --initial-advertise-peer-urls http://127.0.0.1:12380 --initial-cluster verify=http://127.0.0.1:12380 >etcd.log 2>&1 &

snap=(etcdctl --endpoints=http://127.0.0.1:12379)
pod="$(kubectl -n kube-system get pods -l component=etcd -o jsonpath='{.items[0].metadata.name}')"
live=(kubectl -n kube-system exec -i "$pod" -- etcdctl --endpoints=https://127.0.0.1:2379
  --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt
  --key=/etc/kubernetes/pki/etcd/healthcheck-client.key)

# Put every Secret of the snapshot back. Values go through pipes only.
"${snap[@]}" get /registry/secrets/ --prefix --keys-only -w json | jq -r '.kvs[].key | @base64d' |
  while read -r key; do
    "${snap[@]}" get "$key" -w json | jq -r '.kvs[0].value' | base64 -d | "${live[@]}" put "$key" >/dev/null
  done
```

Secrets created after the snapshot cannot come back, and while one is
unreadable `/readyz` keeps failing. `mise run k8s:etcd-encryption verify
identity` lists the ones still encrypted; with the key lost, delete each in
etcd (`"${live[@]}" del <key>`). ESO-synced ones come back on the next sync;
the rest are lost, as "Encryption at rest" says about losing the key. Once `/readyz` passes,
`mise run k8s:etcd-encryption rewrite` and `verify` for the current step.
Stop the local etcd and delete the directory.

Rehearsed in an orb: the task against a TLS etcd 3.6.8 member in k3s with
the etcd and Cilium images staging runs (restore and content match under
concurrent writes; a failing save leaves no file); and the recovery against a
Kubernetes 1.36.6 API server and etcd 3.6.6, from a snapshot at
`identity-first` through `secretbox-first`, rewrite and a lost key, back to
`/readyz` and `verify secretbox` under a new key with every restored Secret's
data unchanged, a binary value included. The put-back there ran on etcd
directly, not through `kubectl exec` into a member of a cluster whose API
servers are not ready.

## PKI algorithm

`pkiEncryptionAlgorithm` sets kubeadm's `encryptionAlgorithm`. Unset is RSA-2048.
On an existing cluster, setting it rolls the control plane and the new members'
API server, etcd and front-proxy leaf certificates use it, under the existing
ten-year RSA-2048 CAs. The CAs and the
ServiceAccount signing key are not replaced; a Cluster created with the
variable set gets them in the chosen algorithm too. A 1.36.6 API server with
ECDSA-P256 leaves under RSA CAs served kubectl in the local simulation. No
algorithm here is post-quantum; kubeadm has no ML-DSA yet.

To revert, unset it without a deploy:
`mise run k8s:cluster-variable <env> pkiEncryptionAlgorithm --unset "<why>"`. The
control plane rolls again (about ten minutes) and each new member generates
RSA-2048 leaves under the same CAs, since `kubeadm join` creates a member's
leaves and the CAs never change. In a local rehearsal (two 1.36.6 API servers
and an etcd 3.6.6 member, all on ECDSA-P256 leaves under RSA-2048 CAs, moved
back to RSA-2048 one at a time), every mix of ECDSA and RSA members, including
an RSA etcd server with an ECDSA etcd client, kept serving, and the CA
fingerprint did not change. Not rehearsed: etcd peer TLS between members of
different algorithms (the simulation runs one etcd member).

Kubelet serving certificates are still verified by nothing. The cloud pools
set `serverTLSBootstrap` and caph approves their CSRs, but the bare-metal pools
(kubeadm's default kubelet configuration), the OVH, Vultr and rack Linux
kubelets (`cluster-api-provider-tuist` self-signs deliberately) and tart-kubelet
have no CA-signed serving certificate, so `--kubelet-certificate-authority` or
dropping metrics-server's `--kubelet-insecure-tls` would break logs, exec and
metrics on those nodes.

## Upgrading caph

Nothing in this repository installs or pins caph: the management cluster runs
whatever `clusterctl` installed (`ghcr.io/syself/caph:v1.1.0` on 2026-12-06).
One caph serves every workload cluster, so an upgrade has no staging-first
rollout: it is one change for staging, canary, production and atlas at once.
Give it its own slot.

### v1.1.0 → v1.1.14

What changes, from the two tags' sources and release assets:

- **CRDs:** the eleven caph CRDs stay `v1beta1` only, with the same contract
  (clusterctl `v1beta1`). The schema only grows: the load balancer
  `healthCheck` object and `enableProxyProtocol`, bare-metal hardware details,
  remediation `cooldown` and `onExhaustion`, and v1beta2 status conditions.
  The new CEL rules and enums sit on those new fields only. The one new default
  (`protocol: tcp`) is inside `healthCheck`, which no cluster sets.
- **Everything else in the release:** identical. RBAC, webhook configurations,
  the Deployment and the manager's flags do not change, so the upgrade is the
  new CRDs plus the new image, and going back to the old image restores
  v1.1.0's behaviour completely.
- **Behaviour:** 122 commits, mostly bare-metal provisioning and remediation
  (power-cycling over `power_long`, reboot types read from Robot on every
  Preparing, a `Retire` remediation option, fatal instead of permanent errors
  on reboot timeouts), HCloudMachines reconciled when Hetzner Secrets change,
  orphaned HCloudMachines finished deleting, and the load balancer's
  proxy-protocol and health-check gates. `enableProxyProtocol` defaults to
  false and `healthCheck` is unset, so no load balancer service changes.
- **Rolls:** none expected. Rolls come from template changes, and the upgrade
  changes no template. The first control-plane roll after it is the first one
  under the new caph, so rehearse it on staging first (see "Resizing the
  control plane").

Rehearsed against a real API server (k3s) with the v1.1.0 CRDs and our
objects (the HetznerClusterTemplate and HCloudMachineTemplate from the
ClusterClass, both bare-metal machine templates, and a HetznerCluster,
HCloudMachine and HetznerBareMetalHost shaped like staging's, with status).
Applying the v1.1.14 CRDs left all seven objects byte-identical, kept
`storedVersions: [v1beta1]`, and every object took an unchanged spec and
status write back under the new schema (what both a v1.1.14 and a rolled-back
v1.1.0 controller do). The v1.1.14 schema took an `https` health check and the
revert to `tcp`; the v1.1.0 schema drops the field with only a warning. The
controller swap itself was not rehearsed: the orb cannot run Service
networking, so caph, CAPI and cert-manager cannot run there.

### Upgrading, with the management cluster's admin kubeconfig

1. Preconditions: no control-plane roll on any cluster, no
   HetznerBareMetalHost provisioning or remediating, no Cluster pinned
   mid-change. Check:

   ```bash
   kubectl get providers.clusterctl.cluster.x-k8s.io -A                   # infrastructure-hetzner v1.1.0 in caph-system
   kubectl -n org-tuist get kcp,md                                        # upToDate == replicas everywhere
   kubectl -n org-tuist get hetznerbaremetalhosts -o custom-columns=N:.metadata.name,STATE:.spec.status.provisioningState,ERR:.spec.status.errorType
   ```

2. Snapshot, to compare after:

   ```bash
   kubectl -n org-tuist get machines --no-headers -o custom-columns=N:.metadata.name,UID:.metadata.uid,PHASE:.status.phase | sort > /tmp/caph-machines-before.txt
   kubectl -n org-tuist get hetznercluster -o custom-columns='HC:.metadata.name,LB:.status.controlPlaneLoadBalancer.id,READY:.status.conditions[?(@.type=="LoadBalancerReady")].status'
   ```

   Note each API load balancer's service and health check in the Hetzner
   Console.

3. CRDs first, while v1.1.0 keeps running:

   ```bash
   curl -fsSL -o /tmp/caph-v1.1.14.yaml \
     https://github.com/syself/cluster-api-provider-hetzner/releases/download/v1.1.14/infrastructure-components.yaml
   shasum -a 256 /tmp/caph-v1.1.14.yaml   # f865668b493b89cc8e6dcfcc929a4d0db78342c5de355fabfbc22da5101edc81
   yq 'select(.kind == "CustomResourceDefinition")' /tmp/caph-v1.1.14.yaml \
     | kubectl apply --server-side --force-conflicts --field-manager=clusterctl -f -
   kubectl wait --for=condition=Established crd -l cluster.x-k8s.io/provider=infrastructure-hetzner
   ```

   Wait five minutes: caph v1.1.0's logs show no new errors, the Machine list
   is unchanged, every `LoadBalancerReady` is still True. Stop here and
   leave the CRDs if not; they are a superset v1.1.0 runs against.

4. Then the controller, so clusterctl's inventory records v1.1.14:

   ```bash
   clusterctl upgrade apply --infrastructure caph-system/hetzner:v1.1.14 --wait-providers
   kubectl -n caph-system rollout status deploy/caph-controller-manager
   # clusterctl resets caph to one replica; take the repo's fields back, as mgmt-cluster-apply.yml does:
   kubectl apply --server-side --field-manager=mgmt-cluster-apply --force-conflicts -f infra/k8s/mgmt/controller-replicas.yaml
   kubectl apply -f infra/k8s/mgmt/controller-pdbs.yaml
   ```

   caph's webhooks fail closed, so while one replica restarts, writes to caph
   objects (the topology controller's included) are refused for a few
   seconds and retried.

5. Watch for 30 minutes: caph's logs, every HetznerCluster's
   `LoadBalancerReady` True, the Console showing each load balancer's service
   and check unchanged, and
   `diff /tmp/caph-machines-before.txt <(kubectl -n org-tuist get machines --no-headers -o custom-columns=N:.metadata.name,UID:.metadata.uid,PHASE:.status.phase | sort)`
   empty.

### Going back

```bash
kubectl -n caph-system set image deploy/caph-controller-manager manager=ghcr.io/syself/caph:v1.1.0
kubectl -n caph-system rollout status deploy/caph-controller-manager
```

Leave the v1.1.14 CRDs: they only add fields, and clusterctl has no
downgrade. This is only safe while no HetznerCluster sets `healthCheck` or
`enableProxyProtocol`, because v1.1.0 ignores both; once a cluster uses
`controlPlaneLoadBalancerHealthCheck: https`, go back to `tcp` first.
clusterctl's inventory then still says v1.1.14; record that, and the next
`clusterctl upgrade` corrects it.

## Adapting from caph upstream

`clusterclass-tuist.yaml` was originally forked from caph's
`cluster-class.yaml` release asset. To diff against a new caph release:

```bash
gh release download <tag> --repo syself/cluster-api-provider-hetzner \
  --pattern 'cluster-class*.yaml' --pattern 'cluster-template-hcloud*.yaml'
```

Adaptations to be aware of when porting upstream changes:

- Bare-metal `MachineDeployment` class + bare-metal templates dropped (we only run cloud servers).
- All 5 resources scoped to the `org-tuist` namespace (otherwise `topology.classRef` lookup fails because Cluster CRs live in `org-tuist`).
- `initConfiguration.skipPhases: [addon/kube-proxy]` on the KCP because Cilium replaces kube-proxy.
- `hcloudPlacementGroups` variable defaults to `[]` (otherwise the patch errors at render time).
- `hcloudControlPlanePlacementGroupName` and `hcloudWorkerMachinePlacementGroupName` patches split into separate `enabledIf` definitions: caph rejects empty-string `placementGroupName` with "Placement group does not exist", so we only emit the patch when the variable is non-empty.
- `KUBERNETES_VERSION` and `CONTAINERD` in `preKubeadmCommands` ported from the flat `cluster-template-hcloud.yaml`. The reference ClusterClass uses an old `cri-containerd-cni-` bundle that's no longer published for containerd 2.x.
- `containerd.service` systemd unit added to both KCP and worker `files:` blocks. The plain `containerd-` tarball doesn't ship one (only the older `cri-containerd-cni-` bundle did). Without this, `systemctl start containerd` finds no unit and PLEG never goes healthy.
- `containerRuntimeEndpoint`, `staticPodPath`, `cgroupDriver`, `clusterDNS`, `clusterDomain`, **`authentication.x509.clientCAFile`** added to the kubelet `KubeletConfiguration` shipped via the `files:` block. Critical: kubelet is invoked with two `--config` flags (kubeadm's default + ours via `kubeletExtraArgs`) and the second OVERRIDES the first, so any field omitted here gets cleared. Without `clientCAFile`, kubelet rejects the kube-apiserver's client cert as Unauthorized → `kubectl exec`, `kubectl port-forward`, and KCP's etcd health check all fail; KCP then refuses to scale the control plane to 3 replicas.
- Control-plane kubelets set `resolvConf` to `/run/systemd/resolve/resolv.conf`. Ubuntu's `/etc/resolv.conf` points at the host-local `127.0.0.53` stub, which is unreachable from pod network namespaces.
- Control-plane Machine deletion retries Kubernetes Node removal indefinitely. The default ten-second deletion window can expire during a brief control-plane interruption and leave an unreachable Node after its Machine and server are gone. The ClusterClass control-plane deletion policy propagates this in place, so changing the immutable control-plane template is unnecessary.
- All kubelets use `/run/systemd/resolve/resolv.conf` for resolver configuration. Ubuntu's `/etc/resolv.conf` points at a host-local `127.0.0.53` stub, which is unreachable from pod network namespaces. Cloud-worker MachineDeployments use an explicit rolling strategy that keeps all desired workers available and creates at most one additional worker per pool during this configuration change.
- CoreDNS remains kubeadm-owned. Do not fork or reconcile its ConfigMap: [kubeadm does not support persisting CoreDNS ConfigMap customizations](https://kubernetes.io/docs/setup/production-environment/tools/kubeadm/control-plane-flags/#customizing-coredns).
