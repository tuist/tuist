# Tuist Helm Chart

This chart deploys the Tuist server, processor, and optional server-owned public web workloads, with support for either embedded or external infrastructure dependencies.

Noora Storybook ships from the standalone `infra/helm/noora-storybook/` chart so it can keep an independent deployment workflow.

## Symptoms authentication

`server.symptoms.enabled` enables symptom-log sync and projects a pod-bound
ServiceAccount token into the server at `/var/run/secrets/tuist-symptoms-api/token`.
The kubelet rotates it with audience `tuist-symptoms-api` and a 3600-second
lifetime; `TUIST_SYMPTOMS_TOKEN_PATH` points to that file. No Symptoms API token
comes from the server-config ExternalSecret, and enabling sync does not require
`server.config.managedSecrets`.

Set `server.symptoms.url` to the evaluator Service. In the
[evaluator chart](../symptoms/README.md), set `tuist.namespace` and
`tuist.serviceAccount` to this server's exact Pod principal. Managed-common values
set `server.serviceAccount.name: tuist-server`. With release `tuist` and
`server.serviceAccount.create: true` but no name override, the helper instead
generates `tuist-tuist-server`.
Custom releases, fullname overrides, and `server.serviceAccount.name` require
matching evaluator values. The evaluator verifies this principal with TokenReview
for the fixed API audience, using only `create tokenreviews` RBAC.

The reverse direction still uses audience `tuist-symptoms-state`: configure
`server.symptoms.evaluatorNamespace` and `evaluatorServiceAccount` for the exact
evaluator principal. Managed staging and production enable server sync for their
configured Pulse accounts. Canary keeps sync disabled until a Pulse account is
enrolled there. Evaluator paging remains disabled in every managed environment.

## Conversation runtime cutover

The conversation runtime belongs to the standalone headless Luft API/auth server in `infra/helm/luft-server/`. This chart no longer deploys the dedicated `Tuist.Agents`/Threads workers, their HPA or PDB, or the server delegation flag. Old `agents` values do not recreate those resources. Sandbox agent sessions and sandbox/runner infrastructure are separate and remain in Tuist.

**Removing these templates is not approval to perform the live cutover.** An authorized operator must stop new conversation work and quiesce all old writers, including the dedicated production agents pods, before taking the offline export. Draining one pod while others can reclaim its leases is not quiescence; account for old web-hosted sessions as well. Resolve or explicitly retain uncertain external-tool effects rather than replaying them. Keep the old runtime stopped throughout export/import, preserve customer/author identity and delegation bindings, validate the imported state, and only then admit work in Luft. Never run both runtimes against the migrated conversations. A rollback after Luft accepts writes requires data reconciliation, not just a Helm rollback.

Deploying this chart removes the old worker resources from the release; it does not export/import their data or prove that outstanding work has drained. Schedule that removal with the offline migration, rather than letting an ordinary server rollout trigger it early. Do not delete Tuist's personal AI/MCP credentials or sandbox/runner resources as part of this cutover.

## Infrastructure dependencies

- `postgresql`
- `clickhouse`
- `objectStorage`
- `observability`

Each dependency defaults to `embedded` (deployed within the chart). To use an external provider instead, set its `mode` to `external` and configure the connection details under the corresponding section in `values.yaml`.

Embedded object storage uses the [Cool Labs community build of MinIO](https://github.com/coollabsio/minio), pinned to a release and multi-architecture digest. The upstream `quay.io/minio/minio` and `quay.io/minio/mc` images no longer allow anonymous pulls. Both the server and bucket initialization Job use the same image, which includes the `mc` client and shell. Override `objectStorage.embedded.image` and `objectStorage.embedded.mcImage` to use your own builds; keep the server's MinIO entrypoint and the initializer's `/bin/sh`, `mc`, and `sleep` available. This restores image availability; the community build does not provide an ongoing upstream security-support commitment. Managed environments use external object storage and do not run these images.

The Tuist server can use Azure Blob Storage for server-owned artifacts by setting `server.storage.provider: azure_blob` and filling `server.azureBlob.*`. The top-level `objectStorage` dependency remains S3-compatible because optional workloads such as the registry mirror still use S3-compatible APIs. For Azure-only deployments with those workloads disabled, set `objectStorage.mode: external` and leave the external object-storage endpoint and credentials empty to avoid deploying the embedded MinIO StatefulSet.

External PostgreSQL with an existing Secret:

```yaml
postgresql:
  mode: external
  external:
    port: 5432
    database: tuist
    existingSecret: tuist-postgresql
    existingSecretKeys:
      host: host
      username: username
      password: password
```

The chart reads `host`, `username`, and `password` from the named Secret and
builds `DATABASE_URL` through Kubernetes env-var substitution, so the password
does not appear in the rendered manifest. The Secret value for `password`
should be URL-safe because it is interpolated into a database URL.

## Artifact retention

Artifact cleanup is disabled by default. Opt in by setting positive retention
windows, in days, for the artifact families you want the server to clean from
object storage. Omitted families remain untouched.

```yaml
server:
  artifactRetentionDays:
    cacheArtifacts: 30
    appPreviews: 30
    buildArchives: 60
    runArtifacts: 30
    testAttachments: 30
    shardBundles: 14
```

## Kura analytics

Managed environments enable `kuraController.analytics.enabled`. The chart
syncs Kura's webhook signing key into `kura-shared-secrets` as
`KURA_ANALYTICS_SIGNING_KEY`: the first entry of the `keys` field of the
`kuraController.analytics.signingKeyItem` 1Password item, which the server
accepts alongside the shared `CACHE_API_KEY` (as
`TUIST_KURA_ANALYTICS_SIGNING_KEYS`), or `CACHE_API_KEY/password` itself
while that value is unset. It is synced alongside
`KURA_ANALYTICS_SERVER_URL` pointing to the server's internal Service in
absolute form, so a Kura node outside the control plane's region does not
spend a WAN round trip per search domain resolving it. Both
values are needed: Kura otherwise accepts Bazel build events while leaving
analytics delivery disabled. This also enables cache-operation analytics
and Bazel test-artifact delivery.

The controller rolls Kura pods when the shared Secret changes. After rollout,
`kura_analytics_queue_capacity` should be positive (the default is 1000).
Run a Bazel build with `--bes_upload_mode=wait_for_upload_complete`, then
verify its invocation appears in Tuist and that
`kura_analytics_events_total_total{pipeline="bazel_invocations",result="sent"}`
increases. Successful upload to Kura alone does not prove server ingestion.
Events accepted while analytics were disabled are not retained for replay.

This automatic secret sync requires `server.config.managedSecrets` and stays
disabled by default for self-hosted installs. Those installs can supply both
runtime variables through `kuraController.sharedSecrets.data` or an externally
managed shared Secret, using the same signing key as their server.

## Organization Pulse dashboard

Staging and production configure a reader; canary has none.
`server.config.pulse.enabled` syncs the existing `PULSE_TOKEN/password` field
from the environment's 1Password vault through the server-config
ExternalSecret. Verify that source exists before enabling this mapping: a
missing field fails the shared server-config sync. The `pulse` release's
`pulse-dashboard-auth` ExternalSecret reads the same field, so it being Ready
proves the source. No token is stored in chart values.

Both read the `pulse` release at
`http://pulse.observability.svc.cluster.local:4000`, database `public`, as the
readonly `dashboard` user, with the environment's stable `tuist` account ID:
`2` in staging and `3` in production (not production's organization ID `1`).
Never swap the two. The managed overlays own this configuration; do not patch
the Deployment separately. The Pulse chart admits the server only when deployed
with `dashboard=true`. Enable only that account's `pulse` actor gate, never the
flag globally, and confirm the live account still resolves to the configured
ID first. Disable the account gate to withdraw access without touching Pulse or
telemetry collection. The server reads the token from its environment at
startup, so after rotating `PULSE_TOKEN/password` and letting ESO reconcile,
roll the server replicas as well as Pulse.
Verify metrics, logs and traces (both tables and analytics) on every serving
replica, and verify other accounts and non-members remain denied. Log/span
queries are literal text searches, with `*` selecting all; Errors are not
supported by this backend. Configuring the connection alone does not enable
the feature flag or constitute a successful live-reader verification.

## Local validation

Render manifests:

```bash
helm template tuist infra/helm/tuist
```

Install into a local kind cluster:

```bash
kind create cluster --name tuist
helm install tuist infra/helm/tuist
```

Run the same [K3s](https://k3s.io/) smoke profile used by the Helm workflow. The task creates a disposable [k3d](https://k3d.io/) cluster, renders the chart, runs a server-side dry run, installs the chart, and waits for the embedded dependencies:

```bash
mise -C infra run helm:k3s-smoke
```

This profile keeps the server Deployment rendered, but scales it to zero
because booting the production server image requires a Tuist license. It
validates that K3s accepts the chart resources and can run the embedded
PostgreSQL, ClickHouse, and MinIO dependencies with its default storage class.

To validate only the Helm render without creating a cluster:

```bash
mise -C infra run helm:k3s-smoke --render-only
```

Lint the chart:

```bash
helm lint infra/helm/tuist
```

## Shared pod settings

The `global` block contains shared settings that apply across workloads rendered by the chart.

- `global.commonLabels` adds extra labels to chart resources.
- `global.podLabels` adds extra labels to pod templates.
- `global.imagePullSecrets` configures registry credentials for every pod in the chart.
- `global.nodeSelector` and `global.tolerations` let you steer pods onto specific node pools.

Example:

```yaml
global:
  podLabels:
    environment: production
  imagePullSecrets:
    - name: ghcr-pull-secret
  nodeSelector:
    nodepool: apps
  tolerations:
    - key: dedicated
      operator: Equal
      value: apps
      effect: NoSchedule
```

## Workload identity

Use per-workload service accounts when you need Kubernetes RBAC or cloud workload identity for a specific Tuist component.

```yaml
server:
  serviceAccount:
    create: true
    annotations:
      eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/tuist-server
```

The chart keeps service accounts scoped to the application workloads that need them:

- `server.serviceAccount` applies to the Tuist server deployment and migration job.

Embedded PostgreSQL, ClickHouse, and MinIO continue to use the namespace default service account unless you customize them separately.

## Compatibility overrides

Some cluster-specific fixes are intentionally opt-in:

- `clickhouse.embedded.service.nativePort` defaults to ClickHouse's standard `9000` service port and can be overridden for mesh or port-allocation conflicts.
- `clickhouse.embedded.systemLogs.ttlDays` applies a TTL to embedded ClickHouse `system.*` log tables such as `text_log`, `query_log`, `trace_log`, `metric_log`, and `part_log`. It is empty by default, leaving ClickHouse's unbounded retention untouched. Adopt it together with `supersededTables: delete`, in one `helm upgrade` — see below.
- `clickhouse.embedded.systemLogs.supersededTables` decides what happens to the `<name>_N` tables ClickHouse leaves behind when it supersedes a system log table, which it does on a retention change and on any ClickHouse upgrade that changes a system log schema. Defaults to `ignore`; `delete` drops them after each `helm upgrade`. There is no option to copy the rows back into the live table, because a ClickHouse upgrade changes the schema. A generation keeps whatever retention the live table had when it was superseded, so the ones a later window change produces expire on their own, while the ones from the first adoption — or from a ClickHouse upgrade on an install that never set a TTL — keep their rows indefinitely. ClickHouse never drops the tables themselves, so they accumulate either way.
- Setting `ttlDays` on an install that already has data is a one-time, one-way step, which is why it is not defaulted. Any value at all makes the table definitions stop matching, so ClickHouse renames each declared table aside and starts a fresh one. The generation it leaves behind holds every row accumulated so far and carries no TTL, so under `supersededTables: ignore` it is stranded permanently and the new window only bounds rows written from then on. Set both values in the same upgrade to get the intended end state:

  ```yaml
  clickhouse:
    embedded:
      systemLogs:
        ttlDays: 14
        supersededTables: delete
  ```

  That upgrade is self-contained because moving `ttlDays` from blank to set adds the drop-in mount, which rolls the StatefulSet: ClickHouse restarts, supersedes the tables, and the post-upgrade Job then drops them. It relies on the ClickHouse pod being rolled before hooks run, so deploy with `helm upgrade --wait`. Without it the generations appear after the Job has already looked and are reclaimed by the next `helm upgrade` instead.
- `clickhouse.embedded.systemLogs.level` controls the embedded ClickHouse server logger and `system.text_log` level. It defaults to `information`; use verbose levels like `debug` or `trace` only while investigating ClickHouse itself.
- Neither `clickhouse.embedded.systemLogs.ttlDays` nor `level` reaches a running pod on its own. Both drop-ins are `subPath` mounts, which Kubernetes does not update in place, and the chart does not roll the StatefulSet when its ConfigMap changes, so an edit applies the next time the ClickHouse pod restarts. Toggling `ttlDays` between blank and set is the exception, because the volume mount itself is conditional. The same delay means an upgrade that only edits these values produces no superseded tables for `supersededTables: delete` to reclaim during that upgrade; the generations appear at the later restart and are collected by the next `helm upgrade`.
- `clickhouse.external.pingUrl` lets the migration job wait for an external ClickHouse instance through a dedicated `/ping` URL when `clickhouse.external.url` includes a database path.

External ClickHouse example:

```yaml
clickhouse:
  mode: external
  external:
    url: http://user:password@clickhouse.example.com:8123/tuist
    pingUrl: http://clickhouse.example.com:8123/ping
```

Embedded compatibility override example:

```yaml
clickhouse:
  embedded:
    service:
      nativePort: 9100
    systemLogs:
      ttlDays: 7
      level: warning
```

## Scaling the server

### When to add replicas

A single web replica may be enough for a small installation. Add replicas when you need the web tier to remain available during restarts or node failures, or when one replica can no longer comfortably handle your request volume.

For availability, spread replicas across nodes or failure zones. Two pods on the same host do not protect against host failure, and shared dependencies still need their own availability strategy. For capacity, first check that the bottleneck is in the web tier: adding web replicas does not scale PostgreSQL, ClickHouse or background processors, and each replica adds database connections.

Geographic distribution is a separate concern. More replicas in one region do not bring the server closer to users elsewhere, and placing web replicas far from their shared databases can increase latency. A multi-region deployment needs a design for traffic routing, data placement and cross-region communication; increasing the replica count alone does not provide that.

### Configure the cluster

Tuist uses Erlang clustering to exchange notifications between web replicas, so features such as realtime updates can work across the web tier. Enable `server.cluster.enabled` before increasing the replica count or enabling autoscaling beyond one replica; the chart rejects multi-replica configurations without clustering. If you are upgrading an existing installation, first follow the [upgrade and clustering migration prerequisites](https://tuist.dev/en/docs/guides/server/self-host/server#multi-replica-clustering).

Create a high-entropy cookie Secret in the release namespace using your secret manager, then reference it:

```yaml
server:
  replicaCount: 2
  cluster:
    enabled: true
    distributionPort: 9100
    cookieExistingSecret: tuist-server-cluster
    cookieExistingSecretKey: release-cookie
```

The cookie lets the web replicas trust one another, so they must all use the same value, including during rolling upgrades. Treat it as a remote-execution credential: keep it private and never use an image-baked cookie. To rotate it, coordinate replacement of every participating process; updating the Secret alone does not change running nodes.

Use a separately managed Secret for offline `helm template` and GitOps deployments. Ordinary server-connected Helm upgrades can instead generate and reuse a cookie when `cookieExistingSecret` is empty, but offline renderers cannot preserve that generated value.

The replicas also need private connectivity on EPMD (TCP 4369) and the distribution port (TCP 9100 by default). Allow these connections only between trusted server peers. Enable `server.networkPolicy.enabled` to render the chart's peer rules, and verify that your cluster enforces them. Background processors remain outside the web cluster and scale separately.

### Encrypt distribution traffic

Distribution runs over plain TCP by default, authenticated only by the cookie. `server.cluster.tls.mode` moves it to TLS with mutual certificate authentication from one cluster CA, on a second listener (`server.cluster.tls.port`, TCP 9101 by default, which the chart's network policy and headless Service open). A node only connects to nodes one mode away, so move one step per deploy, and only after the previous step runs in every pod:

| Mode | Listens on | Dials with |
| --- | --- | --- |
| `off` | TCP | TCP |
| `accept` | TCP and TLS | TCP |
| `on` | TCP and TLS | TLS |
| `only` | TLS | TLS |

The chart records the mode on the server Deployment and refuses an upgrade that moves it more than one step, or that moves it while the server's previous rollout has not finished; `server.cluster.tls.allowModeJump` overrides both for a cluster that is not serving. It also refuses a change to `serverName` or `port` while TLS runs. Roll back the same way, one step at a time. When `server.cluster.tls.existingSecret` is empty, the chart generates the CA and certificate once and reuses them; offline renderers must provide a Secret with `ca.crt`, `tls.crt` and `tls.key` whose certificate names `server.cluster.tls.serverName`. Replacing the CA needs every server pod replaced at once, like a cookie rotation. See [Encrypting internal links](#encrypting-internal-links) for the rollout and revert steps.

After each step, check membership as below, and on one pod `rpc ':net_kernel.node_info(hd(Node.list()))'`: its address shows `protocol: :tls` from `on` onwards.

### Verify the rollout

Once the replicas are running, use the release's `rpc 'Node.list()'` command on each web pod to check membership. With two healthy replicas, each should list the other. If the lists are empty, check that the pods use the same cookie and can reach each other's distribution ports.

Before increasing traffic, exercise a rolling replacement and a replica failure under load. Check that requests continue to be served and that cross-replica PubSub and Oban notifications work across the deployed versions. Ready pods alone do not establish that the cluster is working.

A surviving single replica should still serve requests. Do not make readiness depend on having a peer: otherwise, losing one replica would take the survivor out of service too.

## Encrypting internal links

Four links run in plaintext by default: from the server to CNPG Postgres, to the embedded Valkey that backs the rate limiter, and to the managed ClickHouse, and between server pods (Erlang distribution). So do the in-cluster calls to the server's internal API. Each has its own value, off by default, and each turns on in steps that a rolling deploy can take with old and new pods mixed. Change one link by one step per deploy, staging first, then canary, then production, and let a step run in every pod before taking the next. `helm rollback` does not render templates, so it skips the chart's checks: roll back one revision at a time, or deploy the previous value.

### Postgres (`postgresql.cnpg.clientTLS`)

`true` makes the server, processor, registry sync and migrations connect to CNPG over TLS and verify its certificate against the cluster CA (`<cluster>-ca`, only `ca.crt` mounted). Pooled clients check the certificate against the `-rw` name, which the PgBouncer pooler presents. CNPG accepts TLS and plaintext on the same port, so either direction is one deploy: running pods keep their connections, and new pods open theirs with the new setting. The migration job runs first with the new setting, so a CA or name mismatch fails the deploy before any server pod rolls.

- Turn on: `clientTLS: true` in the environment's overlay.
- Revert: `clientTLS: false`. New pods connect in plaintext; nothing else changes.
- The xcresult processor (a macOS VM) is not covered: a macOS host is granted every Secret its Pod's env names, and CNPG's CA Secret also holds `ca.key`. Covering it needs a Secret with only `ca.crt`, kept in step with CNPG's CA renewals.

### Valkey (`redis.embedded.tls.mode`)

| Mode | Plaintext Valkey (6379) | TLS Valkey (6380, password) | Servers use |
| --- | --- | --- | --- |
| `off` | runs | - | plaintext |
| `serve` | runs | runs | plaintext |
| `use` | runs | runs | TLS |
| `only` | - | runs | TLS |

Only `serve` to `use` and back roll the server pods; the other steps only add or remove a Valkey that no server pod uses. While `use` rolls in or out, old and new pods count against different Valkeys, so a limit can admit up to twice its budget for the length of the roll. The chart refuses `use` until the TLS Valkey is available. The CA, certificate, key and password are generated once into `<release>-redis-tls`, read back on every upgrade and kept by Helm when the mode returns to `off`; renderers without cluster access must provide `existingSecret` (keys `ca.crt`, `tls.crt`, `tls.key`, `password`; the password must be URL-safe). `use` needs a server image that speaks `rediss://` with a private CA (the release that adds this mode); an older image denies rate-limited requests.

- Revert from `only`: `use` brings the plaintext Valkey back with nothing using it.
- Revert from `use`: `serve` rolls the servers back to plaintext.
- Revert from `serve`: `off` removes the TLS Valkey.

### ClickHouse (`clickhouse.managed.tls.mode`)

Covers the managed ClickHouse and its Keepers: the server and every other client, part fetches between replicas, `clusterAllReplicas` queries, Keeper sessions and backups. Keeper's raft port stays plaintext, because raft TLS is every member or none and would drop the quorum while members roll; pod-to-pod encryption covers it.

`use` and `only` need `clickhouse.managed.image.tag` pinned to a full version whose secure Keeper client checks Keeper's host name: 26.3.34, 26.7.14, 26.8.10 or 26.10.10 onwards ([ClickHouse #116724](https://github.com/ClickHouse/ClickHouse/pull/116724)). Older builds check the address the Keeper Service resolves to, which no certificate names, so the replica cannot open a session and exits at startup (exit code 231); the chart refuses the step. Pin it in the environment's overlay at `serve` or with the `use` step; the pin alone rolls ClickHouse and Keeper once.

| Mode | ClickHouse and Keeper listen on | Clients use | Replicas fetch parts, query peers and reach Keeper on | NetworkPolicy admits |
| --- | --- | --- | --- | --- |
| `off` | 8123, 9000, 9009; Keeper 9181 | `http://…:8123` | 9009, 9000, 9181 | plaintext |
| `serve` | adds 8443, 9440; Keeper adds 9281 | `http://…:8123` | 9009, 9000, 9181 | both |
| `use` | 8123, 9000, 8443, 9440, 9010 (not 9009); Keeper both | `https://…:8443`, CA-verified | 9010, 9440, 9281 | both |
| `only` | as `use` | as `use` | as `use` | TLS ports only |

`off`↔`serve` rolls ClickHouse and the Keepers, `serve`↔`use` rolls ClickHouse and the clients, and `use`↔`only` changes only the NetworkPolicies. The chart refuses `use` until both StatefulSets have finished rolling onto `serve`. The CA and certificate are generated once into `<release>-clickhouse-tls`, read back on every upgrade, re-signed by the same CA when the names they must cover change, and kept by Helm when the mode returns to `off`. Clients read the CA from `TUIST_CLICKHOUSE_CA_CERT_PEM`, which needs a server image that verifies `https://` ClickHouse URLs against it.

Part fetches are the one link with no accept-both: ClickHouse refuses to fetch a part from a replica registered with the other scheme, and refuses to start with both interserver ports. While `serve`↔`use` rolls, parts written on one replica wait in the other's queue until both have restarted, then catch up; queries and inserts keep working, but a read can miss the newest parts written on the other replica for that window. On one replica there is nothing to fetch.

Before `use`, the tailnet policy (`infra/tailscale/acls.json`) must admit 8443 from the Mac minis, which the xcresult VMs then dial. Before `only`, move anything else that reads 8123 from outside the chart, such as a Grafana data source through the PDC agent.

Each step also reverts at runtime, without a deploy, through objects the chart never renders, so later deploys of the server leave a revert in place. A deploy that moves the mode forward refuses to run while one is in place; a deploy of the previous mode makes the revert permanent, after which the objects can go. `<ns>` is `tuist-staging`, `tuist-canary` or `tuist`; canary and production need a write elevation.

- Revert from `only` (seconds, no restart): apply the plaintext-admitting policies the chart keeps in a ConfigMap. NetworkPolicies add up, so they reopen 8123, 9000, 9009 and 9181 beside the chart's.

  ```sh
  kubectl -n <ns> get configmap tuist-tuist-clickhouse-plaintext-revert \
    -o jsonpath='{.data.networkpolicies\.yaml}' | kubectl -n <ns> apply -f -
  ```

- Revert from `use`, clients (one rolling restart, about two minutes on production's server): set `TUIST_CLICKHOUSE_TLS_OVERRIDE` to `serve` in two operator-owned ConfigMaps, then restart. The server, processor, registry sync, migration job and backups read it from `tuist-tuist-server-overrides` (`server.runtimeOverrides`); the xcresult VMs read it from `tuist-tuist-xcresult-processor-clickhouse-tls`, which holds only that key, because a macOS host is granted every ConfigMap its Pod's env names. Patch the shared one rather than `apply`, which would drop its other keys.

  ```sh
  kubectl -n <ns> patch configmap tuist-tuist-server-overrides --type merge \
    -p '{"data":{"TUIST_CLICKHOUSE_TLS_OVERRIDE":"serve"}}' ||
    kubectl -n <ns> create configmap tuist-tuist-server-overrides \
      --from-literal=TUIST_CLICKHOUSE_TLS_OVERRIDE=serve
  kubectl -n <ns> create configmap tuist-tuist-xcresult-processor-clickhouse-tls \
    --from-literal=TUIST_CLICKHOUSE_TLS_OVERRIDE=serve --dry-run=client -o yaml |
    kubectl -n <ns> apply -f -
  kubectl -n <ns> rollout restart deploy/tuist-tuist-server deploy/tuist-tuist-processor \
    deploy/tuist-tuist-swift-registry-sync deploy/tuist-tuist-xcresult-processor
  ```

- Revert from `use`, replicas (one rolling restart of ClickHouse): copy the previous step's config from the chart's ConfigMap into `tuist-tuist-clickhouse-tls-revert`, which each replica mounts as `config.d/tuist-zz-tls-revert.xml`, merged last. Part fetches, peer queries and Keeper sessions go back to 9009, 9000 and 9181, with the same part-fetch window as a `serve`↔`use` roll. The TLS listeners stay, so clients on HTTPS keep working.

  ```sh
  kubectl -n <ns> get configmap tuist-tuist-clickhouse-config \
    -o jsonpath='{.data.tls-revert\.xml}' > replicas.xml
  kubectl -n <ns> create configmap tuist-tuist-clickhouse-tls-revert --from-file=replicas.xml
  kubectl -n <ns> rollout restart statefulset/tuist-tuist-clickhouse
  ```

- Revert from `serve` (one rolling restart of each StatefulSet): the same, with the `serve` step's `tls-revert.xml` from both ConfigMaps. It stops the TLS listeners; nothing uses them yet. Restart Keeper first and wait for it: a ClickHouse replica that starts while Keeper is down exits (code 999, `KEEPER_EXCEPTION`) and crash-loops until Keeper is back. Undo it in the same order.

  ```sh
  kubectl -n <ns> get configmap tuist-tuist-clickhouse-config -o jsonpath='{.data.tls-revert\.xml}' > replicas.xml
  kubectl -n <ns> get configmap tuist-tuist-clickhouse-keeper-config -o jsonpath='{.data.tls-revert\.xml}' > keeper.xml
  kubectl -n <ns> create configmap tuist-tuist-clickhouse-tls-revert --from-file=replicas.xml --from-file=keeper.xml
  kubectl -n <ns> rollout restart statefulset/tuist-tuist-clickhouse-keeper
  kubectl -n <ns> rollout status statefulset/tuist-tuist-clickhouse-keeper
  kubectl -n <ns> rollout restart statefulset/tuist-tuist-clickhouse
  ```

To undo a revert, delete what it created (the NetworkPolicies, the revert ConfigMaps, `tuist-tuist-xcresult-processor-clickhouse-tls`, or the shared override key with `kubectl patch ... --type json -p '[{"op":"remove","path":"/data/TUIST_CLICKHOUSE_TLS_OVERRIDE"}]'`) and restart the same workloads. By deploy, the previous mode reverts each step as before: `only` to `use`, `use` to `serve`, `serve` to `off`.

### Pulse (`pulseTLS`)

The in-cluster Pulse serves TLS beside plaintext on its port 4000 once its release runs `tls.mode` serve (infra/helm/pulse). Each Pulse client in this chart has its own switch, off by default: `pulseTLS.server` covers the web, processor and registry sync pods (`TUIST_PULSE_URL` and their Sentry copy), `pulseTLS.registry` covers the registry's Sentry copy, and `pulseTLS.kura` covers Kura's Sentry copy (`KURA_SENTRY_PULSE_CA_CERT_PEM`, added to the `kura-sentry-pulse-secrets` ExternalSecret, so it also needs `sentryPulse.services.kura`). A client that is on moves its `http://` Pulse URL and DSN to `https://` (`TuistCommon.PulseTLS`) and verifies Pulse against the Pulse CA, and nothing else.

The chart fails closed. It reads the CA with `lookup` from cert-manager's CertificateRequests in `pulseTLS.namespace`, which hold only public certificates, because no deployer may read the pulse release's Secrets. It needs the CA that signed the certificate Pulse serves now (`status.ca` of the newest Ready request of Certificate `pulse-tls`). When it finds it, it publishes the CA as ConfigMap `<release>-pulse-ca` and passes it to the client as `TUIST_PULSE_CA_CERT_PEM`, with a hash that rolls the pods when the CA changes. When it doesn't, a client that is on never falls back to plaintext against a cluster, since that would send its Pulse credentials and Sentry secret in the clear: the render fails and names the switch (a first install, a Pulse that doesn't serve TLS yet or is missing from `pulseTLS.namespace`, or a `pulse-tls` renewal whose new request isn't Ready while the old one was garbage collected). Wait for Certificate `pulse-tls` to be Ready, or turn that client's switch off to stay on `http://` on purpose. Only without a cluster (`helm template`, CI), where `lookup` returns nothing at all, does the client render on `http://`, with no ConfigMap. `test-pulse-tls.py` covers these cases; its lookup tests need a disposable K3s (`TUIST_HELM_TEST_UPGRADE=1`).

Rotation: the copy refreshes only when this release deploys, so the CA is long-lived. `pulse-tls-ca` lasts ten years with cert-manager's default renewal at two thirds of its life (staging's renews on 2033-08-03). When it renews, Pulse keeps serving its current certificate, signed by the old CA, until `pulse-tls` renews (yearly). In between, the bundle holds both the serving CA and the renewed one (`status.certificate` of the newest `pulse-tls-ca` request), so any deploy in that window trusts both. Deploy every client at least once between the CA's renewal and `pulse-tls`'s next renewal; routine deploys do.

Per environment, staging first, each its own deploy, after the environment's Pulse serves TLS: turn one switch on, check the client, then the next. The revert needs no deploy and survives later ones. Set `TUIST_PULSE_TLS_OVERRIDE=off` in the operator-owned `<release>-server-overrides` ConfigMap, then restart the clients (canary and production need an elevation):

```sh
kubectl -n <namespace> patch configmap tuist-tuist-server-overrides --type merge -p '{"data":{"TUIST_PULSE_TLS_OVERRIDE":"off"}}'
kubectl -n <namespace> rollout restart deployment/tuist-tuist-server deployment/tuist-tuist-processor deployment/tuist-tuist-swift-registry-sync deployment/tuist-tuist-registry
```

Remove the key and restart the same Deployments to undo it. By deploy, turning the switch off reverts it.

Kura reads its override from the operator-owned `kura-overrides` ConfigMap, which nothing renders and the write tier can edit. The Kura controller copies only allow-listed keys from it (`KURA_SENTRY_PULSE_TLS_OVERRIDE`; other keys are ignored, so it cannot shadow `kura-shared-secrets`) and rolls every Kura instance in the namespace when one of them changes. It needs a controller that includes the `kura-overrides` support. The revert is one command (`kura` namespace; canary and production need an elevation):

```sh
kubectl -n kura create configmap kura-overrides --from-literal=KURA_SENTRY_PULSE_TLS_OVERRIDE=off
```

If the ConfigMap already exists, `kubectl -n kura patch configmap kura-overrides --type merge -p '{"data":{"KURA_SENTRY_PULSE_TLS_OVERRIDE":"off"}}'` instead. Delete the ConfigMap (or remove the key) to undo it; either rolls every instance again. Time to effect is one fleet roll: about 40 s for canary's 10 instances (2026-12-05), and up to about 40 minutes for production's 219 (its 2026-12-05 roll moved 406 of 438 pods between 18:19 and 18:58 UTC). Losing the Pulse copy in between is the only failure mode; Kura's primary DSN and the cache path are unaffected. The ExternalSecret merges into that Secret and does not delete keys, so turning `pulseTLS.kura` off by deploy leaves `KURA_SENTRY_PULSE_CA_CERT_PEM` behind; keep the override set, or remove that key too.

### Post-quantum key exchange (Debian trixie images)

Erlang's TLS and PostgreSQL offer `X25519MLKEM768` only on OpenSSL 3.5, which the Debian trixie images ship. The overlays move an environment forward (`server.image.debianSuite: trixie`, and `postgresql.cnpg.image.tag: <version>-standard-trixie`), one deploy per environment, staging first. Every deploy builds the server in both suites, so either build of the running commit exists.

The revert needs no deploy. An operator sets a key in the `<release>-server-overrides` ConfigMap, which the chart reads with `lookup` and never renders, and patches the running objects. Later deploys render what the key says, until the key is cleared. Canary and production need a cluster elevation first.

- Server, processor and registry sync: `scripts/server-debian-suite-switch.sh <context> <namespace> bookworm` sets `TUIST_SERVER_DEBIAN_SUITE` and runs `kubectl set image` on the three Deployments. It refuses a build that doesn't exist. On staging, this took 1–7 minutes, depending on image pulls.
- CNPG operand: `scripts/cnpg-operand-switch.sh <context> <namespace> 16.16-standard-bookworm` sets `TUIST_CNPG_IMAGE_TAG` and patches the Cluster's `imageName`. CNPG rolls the replicas, then switches over, which costs about 30 seconds of connection errors. It refuses a change of PostgreSQL major. On staging, this took 80–100 seconds.
- Back to the overlay: run the same script with `trixie` (or the trixie tag), then with `clear` once the key matches the overlay.

### Distribution (`server.cluster.tls.mode`)

`off` → `accept` → `on` → `only`, as in [Encrypt distribution traffic](#encrypt-distribution-traffic). Each step rolls the server pods, and every pair of neighbouring modes connects in both directions, so a roll in either direction keeps one cluster. Revert by stepping back one mode per deploy; the chart refuses a bigger step and a step taken before the previous roll finished.

### Reverting distribution and Valkey without a deploy

With `server.runtimeOverrides.enabled` (on in the managed overlays), the server reads the distribution mode and the embedded Valkey's URL from the `<release>-server-defaults` ConfigMap and Secret through `envFrom`, and the optional `<release>-server-overrides` ConfigMap beats them. `mise run k8s:server-runtime-switch` writes a revert there and rolls the server, so it takes effect in about one rolling restart, and later deploys keep it:

```bash
# Distribution: step back one mode at a time (on -> accept -> off).
mise run k8s:server-runtime-switch -- tuist-k8s-staging tuist-staging distribution accept
# Valkey: from use, point the servers back at the plaintext Valkey.
mise run k8s:server-runtime-switch -- tuist-k8s-staging tuist-staging redis serve
# Show what the values file, the override and the pods hold.
mise run k8s:server-runtime-switch -- tuist-k8s-staging tuist-staging status
# Hand the link back to the values file, again one step at a time.
mise run k8s:server-runtime-switch -- tuist-k8s-staging tuist-staging distribution clear
```

The task moves one step per run and only after the previous rollout finished, so a roll mixes two neighbouring modes. It refuses a mode later than the values file's. While an override is set, the chart refuses a deploy that changes that link's mode: lower the values file to the reverted mode, or clear the override, first. `redis off` reverts `serve` without a deploy: it stops the TLS Valkey, which no server uses yet, and sets `TUIST_REDIS_TLS_CAP=off` in the overrides ConfigMap, which the chart reads with `lookup` so later deploys render `off` (no TLS Valkey) until `redis clear`. While the cap is set, the chart refuses a deploy that moves the mode to `use`. No server pod restarts. `use`↔`only` only adds or removes the plaintext Valkey, which no server uses at `only`; revert it with a deploy.

The task reads the overrides Secret only when the caller may, and otherwise treats a running `server-migrate` Job (a pre-upgrade hook) as an upgrade in progress, so it also works for identities without Secret access.

### Internal API (`server.internalTLS.mode`)

The in-cluster callers of the server's internal API send Kubernetes ServiceAccount tokens and cache bearers to the server Service in plaintext. `server.internalTLS.mode` moves them to TLS 1.3, on a second listener beside the plaintext one:

| Mode | Server listens | Callers use |
| --- | --- | --- |
| `off` | plaintext (Service port 80) | plaintext |
| `serve` | plaintext, and TLS on `server.internalTLS.port` (Service port 443, `https-internal`) | plaintext |
| `use` | both | `https://<server>.<namespace>.svc.cluster.local` |

`use` moves the runners controller's scaling-signals and sessions calls, the Linux cache-volumes agent and sandboxd. They trust the CA through `SSL_CERT_DIR`, on top of Go's default certificate directories. sandboxd with `vmm` reads the URL, `SSL_CERT_DIR` and the CA (`server-ca.crt`) from its ConfigMap, so in-place upgrades pick them up without replacing the Pod. The remote-execution release follows with its own `serverTLS.enabled`, deployed after this release reaches `serve`, and turned off before this release steps back to `off`. Both charts refuse the other order.

Kura moves with its own switch, `server.internalTLS.kura`. Its nodes enroll, authorize and report usage against the server with the control-plane client ID and secret, so the plaintext URL carried those credentials across the pod network. With the switch on and the mode at `serve`, the CA is also published in `kuraController.namespace` and the Kura controller gets `--server-ca-configmap`. Neither changes a running instance. In `use`, the server renders `TUIST_KURA_TUIST_TLS_URL` and hands Kura that URL instead of the plaintext one. The URL is part of the instance's manifest revision, so the reconciler re-applies every instance (200 a minute). The controller then mounts the CA on instances whose URL is https in the cluster and sets `SSL_CERT_FILE` (the image's bundle) and `SSL_CERT_DIR` (the CA). It rolls each instance behind its primary handoff, so a node that cannot reach the server over TLS never becomes Ready and the old pods keep serving. Kura's rustls client offers X25519MLKEM768.

Linux runner Pods move with `server.internalTLS.runnerDispatch`. Their poller, metrics sampler and interactive shell hold the pool's dispatch token, and dispatch responses carry job credentials. With the switch on and the mode at `serve`, the CA is published in the runners namespace and the dispatch egress policy admits the TLS port. In `use`, the runners controller gets `TUIST_RUNNER_DISPATCH_TLS_URL` (built from `TUIST_SERVER_INTERNAL_URL`) and the CA ConfigMap's name: new Pods' sidecars poll that URL with the CA mounted, and the controller rolls idle Pods built with another URL. The job container keeps the plaintext report URL, because its image may not be Tuist's and cannot trust the CA. A sidecar image older than the variable keeps polling in plaintext. The sidecars' curl negotiates X25519MLKEM768 only on an OpenSSL 3.5 base image; the shell agent (Go) always offers it.

These stay on plaintext: the ingress, Kura without `server.internalTLS.kura`, the sandboxd data-key init container (changing it would replace in-place-upgraded daemons; the node key it fetches is sealed end to end), runner Pods without `server.internalTLS.runnerDispatch`, and the report URL handed to a runner's job.

The CA and certificate are generated once into `<release>-server-internal-tls`, read back on every upgrade, and kept when the mode returns to `off`. The CA is published as the `<release>-server-internal-ca` ConfigMap in the release, sandbox and runner-cache namespaces. While a `serve` roll runs, the Service's `https-internal` port only has endpoints on pods that already serve TLS, and nothing calls it until `use`. The chart refuses a jump of more than one step and a step taken before the previous roll finished, like the modes above.

- Turn on: `serve` → `use` in the environment's overlay, one deploy each, then `serverTLS.enabled: true` in the remote-execution overlay.

Revert without a deploy (no push, image or workflow):

```sh
mise run k8s:internal-tls-cap <env> serve   # callers back to plaintext; the server keeps serving TLS
mise run k8s:internal-tls-cap <env> off     # also restarts the server pods without the TLS listener
mise run k8s:internal-tls-cap <env> clear   # removes the cap once the overlay matches it
```

`serve` sets `TUIST_INTERNAL_TLS_CAP` in the operator-owned `<release>-server-overrides` ConfigMap (the server's runtime overrides, `server.runtimeOverrides`), points the controller, cache-volumes and the remote-execution gateway at the plaintext URL (`kubectl set env`), rewrites `SERVER_URL` in the sandboxd and remote-execution worker ConfigMaps and restarts those daemons in place, and sets the server Deployment's mode annotation so the step guards see the live state. `off` also restarts the server pods, which read the cap through `envFrom` and skip the TLS listener. The charts read the cap with `lookup` and never render that ConfigMap, so every later deploy renders the capped mode (and remote execution's `serverTLS` off) until `clear`. With `server.internalTLS.kura`, `serve` also restarts the server pods so they read the cap and hand Kura the plaintext URL again. It then waits until no KuraInstance names the TLS URL and every Kura StatefulSet has rolled off the CA. With `server.internalTLS.runnerDispatch`, the controller's new `TUIST_SERVER_INTERNAL_URL` also moves new runner Pods back to plaintext and rolls idle ones; `off` waits until no idle Pod polls the TLS URL before it stops the listener, and Pods running a job lose their metrics and interactive shell until the job ends. Take the step forward again with `clear` and a deploy, from `serve` only. Kura stays on plaintext until that deploy, because running server pods read the cap only at start.

The overlay route still works: step back one mode per deploy, with `serverTLS.enabled: false` before the server goes back to `off`.

The server is Erlang on OpenSSL 3.0, so these connections negotiate X25519. They will offer X25519MLKEM768 once the image moves to OpenSSL 3.5. The Go callers already offer it.
