<p align="center">
  <img src=".github/assets/kura-logo.png" alt="Kura logo" width="420" />
</p>

# Kura

`Kura` is a Rust server for building low-latency cache meshes for tenants, handling distributed cache traffic for binary artifacts and metadata.

> [!NOTE]
> `Kura` comes from the Japanese word `蔵` (`kura`), which refers to a storehouse or warehouse. The name fits the system's role: keeping build artifacts and cache metadata stored durably and close at hand so they can be served with low latency.

## License and Contributing

Kura is licensed under the GNU Affero General Public License, version 3 only. See [LICENSE.md](./LICENSE.md) for the full license text.

Contributions to Kura require signing the Kura Contributor License Agreement (CLA). Please see [CLA.md](./CLA.md) before submitting pull requests that modify Kura components.

See [Kura laws](laws/README.md) for the Lean checks on production policies and transfer arithmetic.

## Summary ✨

- ⚡ Hot reads come from local disk
- 🪨 Local metadata, multipart state, and the replication arrival feed live in RocksDB
- 🔁 Blobs and cache metadata replicate to peer nodes with eventual consistency
- 🔎 Nodes can discover peers through DNS and catch up from already-running nodes
- 📦 Kura actively supports Bazel and Buck2 REAPI, Xcode Cache, Gradle, and module-cache protocols
- 🧪 Compatibility endpoints for Nx and React Native Metro are available, but they are not a primary focus today
- 🧰 The gRPC API exposes Bazel's [Remote Execution API](https://github.com/bazelbuild/remote-apis) cache services
- 🧪 From Bazel Build Event Protocol test-result events, Kura can best-effort deliver conventional `test.xml` and `test.log` outputs to Tuist without delaying cache traffic
- 🧰 The gRPC API exposes Bazel's [Remote Execution API](https://github.com/bazelbuild/remote-apis) cache services and [Build Event Service](https://bazel.build/remote/bep) receiver
- 📊 The local stack includes Grafana, Prometheus, Loki, Promtail, and Tempo traces

## Supported cache protocols

Actively supported:

- `Bazel` and `Buck2`: Bazel [Remote Execution API](https://github.com/bazelbuild/remote-apis) v2 cache services over gRPC on `KURA_PORT`; Bazel also reports completed commands through the [Build Event Service](https://bazel.build/remote/bep) on that port
- `Xcode Cache`: HTTP CAS artifacts on `POST/GET /api/cache/cas/{id}` and action-cache style entries on `PUT/GET /api/cache/keyvalue`
- `Gradle`: `PUT/GET /api/cache/gradle/{cache_key}`
- `Module Cache`: multipart uploads on `POST /api/cache/module/start`, `POST /api/cache/module/part`, `POST /api/cache/module/complete`, and `HEAD/GET /api/cache/module/{id}`

The Xcode compilation-cache plugin negotiates the existing split/splice methods to upload missing chunks and reuse verified local chunks during downloads. Existing clients retain ordinary blob reads. See [Xcode client chunking](docs/client-chunking.md) for compression boundaries, compatibility, output-by-output investigation, and reproducible benchmarks. Gradle and binary/module-artifact transfers are unchanged.

Uploads on these HTTP lanes can opt into ingest verification, since their keys are input-derived cache keys rather than content hashes: a single-request PUT may declare the body's SHA-256 in a `tuist-checksum-sha256` header (64 hex characters), and a module-cache complete may declare the assembled object's SHA-256 as `checksum_sha256` in its JSON body. The server hashes the received bytes while they stream in and refuses the write with `422` when they do not reproduce the declared digest; a refused multipart complete drops the whole upload, since a whole-object digest cannot say which part is wrong, and the client retries from a fresh session. A verified digest is stored with the artifact, replicated with it, and returned on downloads as `tuist-checksum-sha256` (on `200` and `206` alike, always describing the whole object), so the downloading client can check the body it received. Requests that declare nothing are stored unverified and served without the header, as before. The REAPI lanes verify digests unconditionally, as the protocol requires.

Compatibility surfaces:

- `Nx`: self-hosted remote cache API on `GET/PUT /v1/cache/{hash}`
- `React Native Metro`: `HttpStore` / `HttpGetStore` on `GET/PUT /api/metro/cache/{cache_key}`

## Bazel dependency downloads

Kura supports Remote Asset `FetchBlob`: it fetches and verifies dependency archives once, stores them in the project CAS, and serves subsequent builds without contacting the origin while the bytes remain cached. `tuist bazel setup` enables it by default with local fallback. Use `--no-remote-downloader` to opt out. Fetches are capped at three minutes overall and 60 seconds per mirror. See [configuration, supported qualifiers, limits and rollout](docs/remote-assets.md).

## Local stack 🧪

Run:

```bash
docker compose up --build -d
```

Useful endpoints:

- `http://localhost:4101/up`
- `http://localhost:4101/ready`
- `http://localhost:4101/status/rollout`
- `http://localhost:4102/up`
- `http://localhost:4102/ready`
- `http://localhost:4102/status/rollout`
- `http://localhost:4103/up`
- `http://localhost:4103/ready`
- `http://localhost:4103/status/rollout`
- `grpc://localhost:4101` for Bazel/Buck2 Remote Execution API cache traffic and Bazel Build Event Service traffic against `kura-us`
- `grpc://localhost:4102` for Bazel/Buck2 Remote Execution API cache traffic and Bazel Build Event Service traffic against `kura-eu`
- `grpc://localhost:4103` for Bazel/Buck2 Remote Execution API cache traffic and Bazel Build Event Service traffic against `kura-ap`
- `http://localhost:3000` for Grafana with `admin` / `admin`
- `http://localhost:9090` for Prometheus
- `http://localhost:3100` for Loki
- `http://localhost:3200` for Tempo

## Toolchain 🛠️

Install the toolchain (Rust + Bazel) from `mise.toml`:

```bash
mise trust mise.toml
mise install
```

Build and test with Bazel (the path CI gates on):

```bash
mise run compile         # build all targets for the host
mise run test-unit       # bazel test //...
```

rules_rs resolves the crate graph from `Cargo.toml`/`Cargo.lock` on each build, so changing Rust
deps just updates `Cargo.lock` as usual.

If you have access to the `tuist/kura` project on Tuist, run `tuist bazel setup` (and re-run it after
changing location) to use the closest Kura remote cache; otherwise Bazel builds fine against the
local cache.

Cargo works as a fallback when Bazel is unavailable, and the end-to-end suite runs under shellspec:

```bash
mise x rust@1.94.1 -- cargo test
mise x shellspec@0.28.1 -- shellspec
```

Runtime configuration is summarized in the table under [Runtime Model And Limits](#-runtime-model-and-limits). Kura now derives sensible defaults for the main FD, memory, and metadata-store budgets at startup when you do not set them explicitly.

During startup, `/up` and `/metrics` are available while the store recovers, but `/ready` and cache requests return 503 until recovery completes. Cleanup can exceed five minutes as long as bounded scan pages or deletion batches keep completing. Five minutes without recovery progress makes `/up` fail; opaque RocksDB opening has a separate 15-minute limit. `kura_startup_recovery_*` metrics expose the phase and completed work. Store cleanup failures stop startup, and shutdown signals are handled before recovery begins. A requested shutdown during recovery logs `kura.startup.interrupted` at INFO and exits successfully (code 0), without marking the recovery phase as failed.


## 🗺️ Project Areas

Kura is easier to read by subsystem than by tutorial step. The sections below group the project by the main areas you operate or extend.

- 🔌 [Protocol surfaces](#-protocol-surfaces)
- 🗄️ [Storage and replication](#-storage-and-replication)
- ⚙️ [Runtime model and limits](#-runtime-model-and-limits)
- 📊 [Observability](#-observability)
- 📣 [Runtime analytics](#-runtime-analytics)
- ☸️ [Deployment options](#-deployment-options)
- 🔐 [Cache authorization](#-cache-authorization)

## 🔌 Protocol Surfaces

Kura exposes multiple cache protocols behind one service. Public HTTPS supports HTTP/2 so clients can multiplex concurrent artifact downloads on long-lived connections. The actively supported surfaces are:

- 🛠️ `Bazel` and `Buck2`: [Remote Execution API](https://github.com/bazelbuild/remote-apis) cache services over gRPC on `KURA_PORT`; Bazel's [Build Event Service](https://bazel.build/remote/bep) is co-hosted on the same port
- 🍎 `Xcode Cache`: `POST/GET /api/cache/cas/{id}?tenant_id=...&namespace_id=...`
- 🗂️ `KeyValue / action-cache entries`: `PUT /api/cache/keyvalue?tenant_id=...&namespace_id=...`
- 🐘 `Gradle`: `PUT/GET /api/cache/gradle/{cache_key}?tenant_id=...&namespace_id=...`
- 📦 `Module Cache`: `POST /api/cache/module/start?...`, `POST /api/cache/module/part?...`, `POST /api/cache/module/complete?...`, `HEAD/GET /api/cache/module/{id}?...`

Artifact GETs on those HTTP routes are resumable. Kura advertises `Accept-Ranges: bytes` on every artifact response, accepts a single `bytes=` range on the request, and answers it with `206 Partial Content` and a `Content-Range` header. A client whose download is cut short should re-request with `Range: bytes=<bytes it already has>-` and append, rather than restarting from zero. Multi-range requests are served whole; a range starting past the end of the artifact is refused with `416 Range Not Satisfiable` and a `Content-Range: bytes */<size>` header.

Account renames preserve the storage and peer tenant. Regional client endpoints migrate to the new name only after the separate, default-off per-account endpoint-migration gate is enabled; existing routing remains in place while paused. Historical client URLs remain DNS/TLS/routing aliases for 90 days, while their names stay reserved to the account; HTTP clients can negotiate a non-cacheable 307 redirect with `x-tuist-accept-endpoint-redirect: 1`, while gRPC continues serving through the alias. See [account identity and rollout](docs/account-renames.md) before enabling renames on an existing mesh.

For those HTTP cache routes, `tenant_id` is always required and `namespace_id` is optional. When `namespace_id` is present, the request is namespace-scoped. When it is omitted, the request is tenant-scoped and Kura stores it under an internal empty namespace key. REAPI requests carry their namespace explicitly through the gRPC `instance_name`/`resource_name`, and may declare the account with the `x-kura-tenant-id` metadata header (the gRPC analog of the `tenant_id` query param above).

Kura extends the REAPI ActionCache with a wildcard form of the standard `GetActionResult.inline_output_files` hint: a literal `"*"` entry asks Kura to inline the contents of **every** output file the response budget affords (the per-request REAPI materialization budget, up to 64MB depending on the node's memory limits). It exists for clients whose output-file paths are digests unknown before the response — the Xcode CAS plugin — collapsing the action lookup and the blob fetch into one round-trip. Semantics: wildcard-matched files inline best-effort (a file the budget cannot afford stays un-inlined and the client falls back to `BatchReadBlobs`); explicitly listed paths keep the standard hard `RESOURCE_EXHAUSTED` error on budget exhaustion; servers without the extension match no literal `"*"` path and inline nothing, so mixed client/server versions interoperate unchanged. Note the trade-off: inlining happens before the server can know which blobs the client already holds, so every inlined byte counts as metered download egress even when a warm client discards it. Optional files skipped because of materialization limits increment `kura_reapi_inline_fallbacks_total_total` per file. They do not increment `kura_capacity_sheds_total_total` or the `reapi_materialization_rejected` memory action; those retain required-read rejection accounting, under `kind="reapi_materialization"` when the response memory pool refused the read and `kind="reapi_request_budget"` when the request asked for more than one response may carry. Client size-hint skips and missing blobs are not capacity fallbacks. Older replicas still include optional fallbacks in shedding until upgraded.

Kura also exposes compatibility endpoints that are not a primary focus today:

- 🧱 `Nx`: `PUT/GET /v1/cache/{hash}`
- 📱 `Metro`: `PUT/GET /api/metro/cache/{cache_key}`

The local compose stack is still the quickest way to exercise all of those surfaces together:

```bash
docker compose up --build -d
```

Example Xcode artifact round trip:

```bash
curl -X POST \
  "http://localhost:4101/api/cache/cas/artifact-1?tenant_id=acme&namespace_id=ios" \
  -H "content-type: application/octet-stream" \
  --data-binary "xcode-binary"

curl \
  "http://localhost:4102/api/cache/cas/artifact-1?tenant_id=acme&namespace_id=ios"
```

Example keyvalue entry round trip:

```bash
curl -X PUT \
  "http://localhost:4101/api/cache/keyvalue?tenant_id=acme&namespace_id=ios" \
  -H "content-type: application/json" \
  -d '{"cas_id":"cas-1","entries":[{"value":"hello"},{"value":"world"}]}'

curl \
  "http://localhost:4103/api/cache/keyvalue/cas-1?tenant_id=acme&namespace_id=ios"
```

Example tenant-scoped Xcode artifact round trip without a namespace:

```bash
curl -X POST \
  "http://localhost:4101/api/cache/cas/account-artifact?tenant_id=acme" \
  -H "content-type: application/octet-stream" \
  --data-binary "account-binary"

curl \
  "http://localhost:4102/api/cache/cas/account-artifact?tenant_id=acme"
```

## 🗄️ Storage And Replication

Kura splits storage into two planes:

- 🪨 RocksDB stores metadata, keyvalue payloads, multipart state, tombstones, segment lifecycle state, and the replication arrival feed.
- 📦 Segment files store large immutable binary artifacts for the hot path. The segment ring's capacity derives from the data-dir filesystem size (or `KURA_CAS_CAPACITY_BYTES`), and rotating in a new segment evicts the oldest one once the budget is reached. Quota pressure can reduce the effective ring: rotation requests supervised background cleanup and refuses allocation until enough space is available. Cleanup preserves the active writer, pending writes/promotions, and the five-segment minimum. The metadata index has its own budget, what the volume has left beside a full ring (at least 10% of it): over it, the oldest inline records, such as action-cache entries, are deleted first. Backfill uses effective capacity; storage snapshots retain the configured budget for claim sizing. Pressure events are separately attributed and cannot justify automatic claim resizing.

Replication is leaderless and eventually consistent, and every node pulls (see `docs/replication-design.md`):

- 🔁 local writes become durable together with their replication state: one arrival-feed row, in the same atomic batch as the metadata commit
- ⬇️ a node reads its same-region siblings' arrival feed forward over loopback — lossless, long-polled, `GET /_internal/sync/forward` — and, while it holds its region's gateway role, each remote gateway's `version_ms` index ascending from a per-origin-region watermark, best effort
- 🌍 a joining peer catches up newest-first through the backfill walker, listing its own per-entry index against each peer's and fetching only the bodies it is missing; the pull links run their backward passes through the same pipeline
- 🧷 a peer on a release that predates pull is still served: its pushes land on the `/_internal/replicate/*` receivers this node keeps for it (and never sends on), and its link settles as `unsupported` until it is upgraded
- 🔎 DNS discovery can expand the peer set automatically

Peer-to-peer traffic always uses the dedicated internal plane:

- `KURA_INTERNAL_PORT`

Peer-to-peer mTLS is optional on that plane:

- `KURA_INTERNAL_TLS_CA_CERT_PATH`
- `KURA_INTERNAL_TLS_CERT_PATH`
- `KURA_INTERNAL_TLS_KEY_PATH`

When peer mTLS is disabled:

- `KURA_NODE_URL` and every value in `KURA_PEERS` must use `http://...:<KURA_INTERNAL_PORT>`
- `/_internal/*` is only served on the internal HTTP listener
- 🌍 the public API still stays on `KURA_PORT`

When peer mTLS is enabled:

- 🔒 `KURA_NODE_URL` and every value in `KURA_PEERS` must use `https://...:<KURA_INTERNAL_PORT>`
- 🧱 `/_internal/*` is only served on the internal mTLS listener
- 🌍 the public API still stays on `KURA_PORT`
- 🪪 the certificate configured through `KURA_INTERNAL_TLS_CERT_PATH` should be valid for both server and client auth
- 🏷️ the certificate SANs must cover the hostname used in `KURA_NODE_URL`

### Outbound certificate distrust

Kura embeds the twelve-key eMudhra incident policy independently of the OS PEM
bundle. Ordinary clients retain native/enterprise trust, including configured
extra CAs; peer mTLS retains explicit anchors and hot identity reload. Normal
hostname, certificate, signature and native context checks remain authoritative,
with an additional key deny over the constructed path and supplied peers.
Inbound peer client authentication is restrictive too. Sentry's invalid-certificate
override is not honored. An otherwise valid redundant blocked cross-sign can be
rejected: repair the served chain rather than disable TLS or fall back insecurely.

Run `bazel test //:certificate_trust_test --define=kura_deny_warnings=true`
for independent native/explicit-anchor and real TLS controls without RocksDB.
`node --test test/certificate-trust/wiring.test.mjs` checks policy/fixture
synchronization and a bounded production-factory inventory, not arbitrary Rust
data flow. The full Kura suite additionally covers auth, Sentry and peer rotation.
Public endpoint and OpenSSL-3 identity-format tests are opt-in:

```sh
bazel test //:certificate_trust_test --define=kura_deny_warnings=true \
  --nocache_test_results --test_output=all --test_arg=--ignored \
  --test_arg=public_controls_fail_for_certificates \
  --test_arg=valid_pkcs1_and_sec1_identities \
  --test_env=TUIST_TRUST_LIVE=1 --test_env=KURA_TRUST_OPENSSL=/usr/bin/openssl
```

Linux success does not qualify Apple's complete evaluated SecTrust paths or
minimum macOS runtime. Before merging behavior changes, compare current main
on memory/headroom, disk/retention, CPU/work and egress/work, including recovery
and native-client construction. Historical #14511 resource flags remain open:
cooldown anonymous/allocator memory, transient headroom, logical disk and RX,
plus an earlier unexplained peak-anonymous increase. Green tests or a completed
ABBA run do not clear these budgets. Exact release images/macOS binaries and
deployed Sentry/OTLP/enrollment/Kubernetes integrations require separate evidence.
OTLP gRPC TLS is currently unavailable, not protected by the HTTP client and
never downgraded to plaintext. Source changes do not patch existing processes
or authorize publication or rollout.

## ⚙️ Runtime Model And Limits

Kura is designed around explicit resource budgets instead of relying on ambient process limits.

When `Optional` is `Yes`, the `Default` column shows what Kura uses today. `auto` means Kura derives the value at startup from detected file-descriptor limits, memory limits, or CPU count.

| Name | Description | Optional | Default |
| --- | --- | --- | --- |
| `KURA_PORT` | Plaintext port for the co-hosted HTTP cache API + h2c REAPI gRPC service (one listener, dispatched by request path). | No | `—` |
| `KURA_HTTPS_PORT` | TLS port serving the same co-hosted HTTP + gRPC surface (ALPN-negotiated), active when `KURA_PUBLIC_TLS_*` is configured. | Yes | `4443` |
| `KURA_GATEWAY_GRPC_PORT` | Plaintext h2c port serving only the REAPI gRPC services; plain HTTP requests get 404. Set it when a reverse proxy in front of Kura pools upstream connections by address, and route the proxy's gRPC traffic here. Unbound when unset. | Yes | Unset |
| `KURA_INTERNAL_PORT` | Internal HTTP or mTLS port used for peer replication and discovery. | No | `—` |
| `KURA_TENANT_ID` | Default tenant identifier for the node. | No | `—` |
| `KURA_REGION` | Region label advertised in metrics and replication state. | No | `—` |
| `KURA_TMP_DIR` | Temporary directory for staged request bodies and multipart assembly. | No | `—` |
| `KURA_TMP_DIR_MAX_BYTES` | Process-wide byte budget shared by every temporary writer before requests receive backpressure. A request body reserves its `Content-Length` up front, or is charged for the bytes as they land when it declares none; reservations remain held until the staged file is moved or unlinked. | Yes | `8589934592` |
| `KURA_DATA_DIR` | Persistent directory for metadata state and segment files. | No | `—` |
| `KURA_CAS_CAPACITY_BYTES` | Artifact-body budget for the CAS segment ring. Rounded down to whole 512 MiB segments and capped at 80% of the `KURA_DATA_DIR` filesystem. Actual free-space pressure may lower the effective ring to preserve rotation and metadata headroom; the minimum ring remains five segments. | Yes | 50% of the `KURA_DATA_DIR` filesystem (legacy 5-segment ring when the filesystem size cannot be determined) |
| `KURA_NODE_URL` | Canonical internal URL other peers use to reach this node. | No | `—` |
| `KURA_PEER_GATEWAY_URL` | Optional regional gateway URL advertised to peers discovered through global discovery. Use this when remote regions must replicate through a stable region-level endpoint rather than pod-local DNS. | Yes | `KURA_NODE_URL` |
| `KURA_PEER_TOPOLOGY` | Optional JSON requiring all of `provider`, `private_network` and `private_url` when enabled; provider-only configuration is rejected. Requires peer mTLS. Same-domain peers use private transport only. Different same-provider domains require reciprocal `canonical_networks` allowlists of exact remote IDs to use canonical mTLS; failed private routes never fall back publicly. Unknown legacy peers retain HTTPS compatibility. See [private replication rollout](../infra/kura-controller/private-replication.md). | Yes | disabled |
| `KURA_PEER_DIAL_POLICY` | Optional `audit` or `enforce`, set by kura-controller on managed pods. Peer connections may reach a non-public address only through a host this node was configured with (`KURA_NODE_URL`, `KURA_PEER_GATEWAY_URL`, the discovery names, the topology `private_url`) or a per-pod name (`<pod>.<instance>-headless.<namespace>.svc.cluster.local`) in those hosts' namespace; every other peer name, including those in `KURA_PEERS`, must resolve to public addresses only. `audit` connects anyway and counts `kura_peer_dial_refusals_total`; `enforce` refuses. Leave unset on self-hosted nodes. | Yes | disabled |
| `KURA_PEERS` | Static seed peer list. Immutable for the process lifetime, so it should carry only platform-stable peers (enrollment seeds it with the managed regions' public peer gateways); volatile self-hosted membership flows through the mesh heartbeat instead. | Yes | empty |
| `KURA_MESH_PEERS_SYNC` | When `true` on a non-enrolled (managed) node, fetches the account's dynamic peer list from `{KURA_CONTROL_PLANE_URL}/_internal/kura/mesh/peers` at boot and on cadence, using the control-plane client credentials. Serving is gated on the first successful fetch, so a pod booting blind never accepts writes without enqueuing replication for peers it cannot see. | Yes | `false` |
| `KURA_DISCOVERY_DNS_NAME` | DNS name to probe for automatic peer discovery. | Yes | disabled |
| `KURA_GLOBAL_DISCOVERY_DNS_NAME` | Optional DNS name for cross-region gateway discovery. Status checks through this path advertise `KURA_PEER_GATEWAY_URL` instead of pod-local `KURA_NODE_URL`. | Yes | disabled |
| `KURA_FILE_DESCRIPTOR_POOL_SIZE` | App-managed file-descriptor budget for request and background I/O. | Yes | auto |
| `KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS` | How long a request waits before FD backpressure fails the checkout. | Yes | `5000` |
| `KURA_DRAIN_COMPLETION_TIMEOUT_MS` | Maximum grace window Kura gives in-flight HTTP and gRPC work to finish during shutdown before forcing exit progression. | Yes | `240000` |
| `KURA_RELAXED_DURABILITY_SYNC_INTERVAL_MS` | Opt-in relaxed durability for client uploads. Unset or `0` fsyncs every write before acknowledging it. A positive value (at most `60000`) acknowledges client uploads once they reach the page cache and fsyncs the active segment, then the metadata WAL, on this interval and at shutdown; replicated applies, deletes and handover records stay fully synced. A process crash or OOM kill loses nothing. A kernel crash or power loss can lose up to one interval of acknowledged uploads, and can leave a manifest whose bytes never reached disk: the blob then reads as present but fails (or returns zeros) when fetched. Dirty segment bytes stay capped at 64 MiB. Failed periodic syncs count on `kura_relaxed_durability_sync_failures_total`. | Yes | unset |
| `KURA_SEGMENT_HANDLE_CACHE_SIZE` | Maximum number of pinned segment read handles; must stay below the FD pool size. | Yes | auto |
| `KURA_ACCELERATED_FILE_SERVING_ENABLED` | Enables the same-port Linux file serving accelerator for eligible plaintext HTTP/1 public artifact downloads. Non-Linux builds, HTTPS, HTTP/2, non-GET requests, inline artifacts, unsupported routes, and denied requests use the normal Axum/Hyper path. | Yes | `true` |
| `KURA_ACCELERATED_FILE_SERVING_MODE` | Linux kernel transfer primitive used by the accelerator: `sendfile` or `splice`. | Yes | `sendfile` |
| `KURA_ACCELERATED_FILE_SERVING_MAX_CONCURRENT` | Maximum number of concurrent accelerated transfers per node. Requests above the limit fall back to the normal Axum/Hyper path before any request bytes are consumed. | Yes | `32` |
| `KURA_ACCELERATED_FILE_SERVING_CHUNK_BYTES` | Maximum per-syscall transfer size used by accelerated `splice`/`sendfile` loops. | Yes | `1048576` |
| `KURA_REAPI_SPLICE_VERIFICATION_CONCURRENCY` | Maximum number of `SpliceBlob` verifications that stream chunks at once per node. Further splices queue (up to four per slot) for at most 30 seconds before they are refused with retryable `RESOURCE_EXHAUSTED` carrying `google.rpc.RetryInfo`. | Yes | CPU count, clamped to 4–16 |
| `KURA_ACTION_CACHE_EVICTION_CASCADE_ENABLED` | When true, evicting a CAS blob cascades to the action-cache entries that reference it (removed in the same atomic batch) so an entry never outlives its blobs. Additionally gated on the node's one-time reverse-map backfill completing; the serve-side presence gates stay on regardless as the backstop. | Yes | `true` |
| `KURA_ACTION_CACHE_ON_DEMAND_BACKFILL_ENABLED` | When true, an action-cache entry another region wrote is not deleted when a blob it references leaves this node: eviction leaves it in place, and the first module-cache lookup (`x-tuist-artifact-kind: module`) that finds the blob missing misses while a background task pulls the blob from the other regions, the writer's first. The entry is deleted only when no region holds the blob. Other lookups, such as Bazel's, delete the entry on a miss as before, since their clients rebuild and upload. | Yes | `true` |
| `KURA_MEMORY_SOFT_LIMIT_BYTES` | Soft watermark where Kura starts shedding optional memory use. | Yes | auto |
| `KURA_MEMORY_HARD_LIMIT_BYTES` | Hard watermark where Kura pauses replication work and trims hot caches aggressively. | Yes | auto |
| `KURA_SNAPSHOT_CACHE_MAX_BYTES` | Maximum estimated retained bytes across action-cache snapshot indexes and cached encoded full views. | Yes | auto |
| `KURA_MANIFEST_CACHE_MAX_BYTES` | Maximum size of the in-memory manifest hot cache. | Yes | auto |
| `KURA_MAX_KEYVALUE_BYTES` | Maximum per-request keyvalue payload size on public and replication APIs. | Yes | `1048576` |
| `KURA_METADATA_STORE_MAX_OPEN_FILES` | Descriptor budget reserved for the metadata store itself. | Yes | auto |
| `KURA_METADATA_STORE_MAX_BACKGROUND_JOBS` | Background flush and compaction concurrency for the metadata store. | Yes | auto |
| `KURA_METADATA_STORE_READ_CACHE_BYTES` | Capacity of the metadata-store read cache. | Yes | auto |
| `KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES` | Total memory budget reserved for metadata write buffering. | Yes | auto |
| `KURA_METADATA_STORE_WRITE_BUFFER_BYTES` | Size of each metadata write buffer before flush. | Yes | auto |
| `KURA_METADATA_STORE_MAX_WRITE_BUFFERS` | Maximum number of metadata write buffers kept in memory. | Yes | auto |
| `KURA_REPLICATION_BANDWIDTH_LIMIT_BYTES_PER_SECOND` | Aggregate per-node byte-per-second ceiling for peer artifact body transfers. Kura dynamically divides this ceiling by the larger of `public_inflight + 1` and recent public request latency pressure, so sync traffic backs off while public HTTP or gRPC cache work is active or slow; `0` disables throttling. | Yes | `536870912` |
| `KURA_REPLICATION_PUBLIC_LATENCY_TARGET_MS` | Public HTTP/gRPC request latency target used to adapt peer artifact body bandwidth. If recent public latency exceeds the target, sync traffic backs off proportionally; `0` disables latency-based pressure. | Yes | `100` |
| `KURA_CONTROL_PLANE_URL` | Base URL for the control plane Kura reports usage to. When set with the client credentials below, Kura pushes usage rollups to `/_internal/kura/usage`. The same batches carry storage telemetry for control-plane claim sizing: a capacity-eviction report per segment the ring sheds under size pressure (with deterministic per-segment event ids) and a ring-occupancy snapshot at most every 15 minutes, both buffered in memory only with bounded queues. Falls back to `KURA_AUTH_TUIST_URL` when those credentials are set, since usage and authorization address the same server. | Yes | disabled |
| `KURA_CONTROL_PLANE_CLIENT_ID` | OAuth client id used for Kura control-plane calls. | Yes | disabled |
| `KURA_CONTROL_PLANE_CLIENT_SECRET` | OAuth client secret used for Kura control-plane calls. | Yes | disabled |
| `KURA_ENROLL_ON_BOOT` | When `true`, the node enrolls with the control plane on boot: it generates a keypair locally, sends a CSR to `/_internal/kura/mesh/enroll` with the control-plane credentials, writes the issued certificate, account CA, and key to the `KURA_INTERNAL_TLS_*` paths, and derives `KURA_TENANT_ID` and `KURA_PEERS` from the response. A background task then re-enrolls before the leaf expires and hot-reloads the new certificate into both the inbound mTLS server and the outbound peer client, so short leaves do not require a restart. Enrolled nodes also send a mesh heartbeat to `{KURA_CONTROL_PLANE_URL}/_internal/kura/mesh/heartbeat` (every 60s; the cadence is control-plane advertised): the control plane withholds peers that stop heartbeating from the mesh, and the response carries the current peer list, so peer additions and removals propagate at heartbeat cadence instead of at certificate renewal. A withheld node is answered `mesh_member: false` and recovers automatically with a backoff-limited re-enrollment, which restores its membership and arms a backfill pass for every peer in view; the writes it missed while out of the mesh were never enqueued for it, so those passes reconcile back to the backfill window from the node's durable watermarks, without leaving serving. This mesh heartbeat is independent from the registration heartbeat (`KURA_REGISTRATION_URL`), which advertises the node's client-facing endpoint. Requires `KURA_CONTROL_PLANE_*`, `KURA_NODE_URL`, and the three `KURA_INTERNAL_TLS_*` paths. | Yes | `false` |
| `KURA_REGISTRATION_URL` | Absolute URL of a control-plane registration endpoint. When set together with `KURA_ADVERTISED_HTTP_URL`, the node periodically POSTs a heartbeat (its node id, advertised HTTP cache URL, readiness, version, traffic state, ring size, and writer-lock ownership) authenticated with `KURA_CONTROL_PLANE_CLIENT_ID`/`KURA_CONTROL_PLANE_CLIENT_SECRET`. The control plane leases the registration and stops advertising the endpoint to clients when heartbeats stop. The payload is control-plane agnostic and the URL is absolute, so Kura never derives a control-plane route. | Yes | disabled |
| `KURA_ADVERTISED_HTTP_URL` | Client-facing HTTP cache URL advertised in registration heartbeats (for example a regional load balancer in front of the node). Distinct from `KURA_NODE_URL`, which is the internal peer/replication URL and must not be advertised to clients. | Yes | `—` |
| `KURA_REGISTRATION_INTERVAL_MS` | How often the node sends a registration heartbeat. | Yes | `60000` |
| `KURA_USAGE_WINDOW_SECS` | Usage rollup window size. Kura aggregates request traffic in memory by bounded dimensions before writing closed windows to the durable usage outbox. | Yes | `60` |
| `KURA_USAGE_FLUSH_INTERVAL_MS` | How often closed usage windows are flushed from memory to RocksDB. | Yes | `60000` |
| `KURA_USAGE_DELIVERY_INTERVAL_MS` | Normal usage delivery interval and base for exponential retry backoff with jitter (normally capped at 60 seconds). Numeric Retry-After responses set a minimum delay. Delivery pauses under critical memory pressure. | Yes | `5000` |
| `KURA_USAGE_BATCH_SIZE` | Maximum number of usage rollups sent in one control-plane request. | Yes | `1000` |
| `KURA_USAGE_MAX_BUCKETS` | Maximum number of in-memory usage aggregation buckets. New buckets are rejected when this cap is reached. | Yes | `10000` |
| `KURA_USAGE_OUTBOX_MAX_DEPTH` | Soft depth threshold at which closed windows stop flushing to RocksDB. A graceful shutdown can append one final batch, bounded by `KURA_USAGE_MAX_BUCKETS`, beyond this threshold. | Yes | `100000` |
| `KURA_MULTIPART_UPLOAD_TTL_MS` | How long an in-progress multipart upload may sit before the janitor expires it. | Yes | `86400000` |
| `KURA_MULTIPART_JANITOR_INTERVAL_MS` | How often the multipart janitor scans for stale uploads. | Yes | `600000` |
| `KURA_MULTIPART_MAX_ACTIVE_UPLOADS` | Optional fixed cap on active multipart sessions, overriding memory-based sizing. Durable sessions survive restarts and reductions in the automatic limit. | Yes | auto |
| `KURA_MULTIPART_MAX_STORED_BYTES` | Process-wide byte cap for durable, incomplete multipart parts. Defaults to the temporary-directory byte budget when unset. | Yes | `KURA_TMP_DIR_MAX_BYTES` |
| `KURA_BACKFILL_MARGIN_PERCENT` | Share of the age-ordered segment ring (counted from the newest) whose boundary segment's seal-time stat becomes the backfill horizon; the margin's share of the ring's time span is the window's structural slack. | Yes | `40` |
| `KURA_BACKFILL_READY_RING_PERCENT` | Segment-ring fullness percent at which a node still running its initial backfill cycle marks itself ready; readiness then latches for the process lifetime. | Yes | half of `KURA_BACKFILL_MARGIN_PERCENT` |
| `KURA_BACKFILL_BATCH_BYTES` | Byte threshold a backfill pass composes one bodies batch against, and the cutoff above which a listed entry is fetched through the per-artifact endpoint. Must not exceed the compiled 32 MiB response ceiling shared by both sides of the bodies protocol. | Yes | `33554432` |
| `KURA_SYNC_FEED_MAX_ROWS` | Rows the arrival feed retains before it drops its oldest. At ~100 B a row the default is ~100 MB logical; it must hold the writes that land during the longest backward pass a sibling can need, or a sibling that fell off the feed recovers into another `410`. Writes are never refused because the feed is full. | Yes | `1000000` |
| `KURA_SYNC_LONG_POLL_SECS` | How long a forward read (`/_internal/sync/forward`, and `order=asc` listings) blocks with nothing to return. Clamped to `[1, 60]` and kept below the peer client's 30 s idle read timeout so an idle long-poll never races it; an idle poll re-checks every second, bounding a missed wake. | Yes | `25` |
| `KURA_SYNC_PASS_START_BUFFER_MS` | How far below the region watermark a backward pass starts (`max(horizon, watermark − buffer)`) on a gateway entering or leaving the mesh, a restart or a promotion. Covers the origin region's own intra-region lag when the watermark last advanced; the cost is listing only, and the horizon floors it. | Yes | `600000` |
| `KURA_SYNC_REGION_SETTLE_MS` | The ascending region read lists no entry younger than this against the serving node's clock, so a commit landing out of `version_ms` order inside the window is never skipped by a puller. | Yes | `2000` |
| `KURA_SYNC_FEED_STALE_PEER_SECS` | A feed consumer unseen for this long no longer pins the trim floor or the drain gate, and a feed with no consumer for this long switches off and drops its rows. Matches the control plane's stale-peer window. | Yes | `1800` |
| `KURA_SYNC_DRAIN_MARGIN_MS` | What a departing node keeps back from its remaining drain budget when it waits for the sibling's forward cursor to reach the feed head before exiting, so the wait never eats the process exit. The wait is bounded by `KURA_DRAIN_COMPLETION_TIMEOUT_MS` less this margin; an expiry counts on `kura_sync_forward_drain_timeout_total`. | Yes | `5000` |
| `KURA_SYNC_PEER_BODIES_SLOTS_PER_PEER` | Bodies requests (`POST /_internal/backfill/bodies`) one peer identity may hold in flight on this node's serving side. Over it the node answers `503 peer_busy` with a `Retry-After`; it never queues, so the requester backs off or skips the entry. | Yes | `1` |
| `KURA_SYNC_PEER_SERVING_MAX_INFLIGHT` | Pins the bodies requests this node serves in flight across every peer identity. Unset, the bound is derived on every membership tick as `max(8, visible peers × slots per peer)`. Refusals answer the same `503 peer_busy` shape and count as `rejected_node_busy` on `kura_backfill_bodies_peer_requests_total`. | No | derived |
| `KURA_AUTH_CACHE_MAX_ENTRIES` | Maximum entries kept in each of the authentication and authorization caches. New entries are dropped once the cap is reached and no expired entries remain. | Yes | `100000` |
| `KURA_REQUEST_LOG_SAMPLE_RATE` | Fraction of successful request completions emitted as structured logs, deterministically selected by request identifier. Slow and failed request warnings are independent of this setting. | Yes | `0` |
| `KURA_SLOW_REQUEST_THRESHOLD_MS` | Total request duration that emits a structured slow-request warning. Set to `0` to disable these warnings. | Yes | `30000` |
| `KURA_WARNING_LOG_INTERVAL_MS` | Minimum interval between repeated warnings of the same bounded class. Suppressed counts are attached to the next emitted event. Set to `0` to disable rate limiting. | Yes | `60000` |
| `KURA_TOKIO_WORKER_THREADS` | Number of tokio worker threads. Pin this to the cgroup CPU quota in containers; defaults to detected parallelism clamped to `[2, 16]`. | Yes | auto |

### Backfill operations

- Backfill is the pass pipeline every catch-up path runs on — the backward passes of the pull links and every forward page they apply; there is no walker selection to make. A node builds its per-entry index at boot and answers `GET /_internal/backfill/entries` with `503 index_building` until `backfill/meta/build_complete` is set — a requester treats that as a budget-exempt retry, so a mesh whose peers are still indexing converges late rather than failing.
- The rollout report shows the catch-up per node as `pending` (a link readiness waits on is still bootstrapping), `complete` (every such link settled), or `degraded` (a link spent its bootstrap budget on real failures). A peer on a release that predates pull settles its link as `unsupported` and is counted under `backfill_budget_exhausted_capability_peers`, never as degraded.
- Region-move promotion gates on instance readiness only; the initial-cycle mode is not consumed by the control plane. A move target can latch ready before its full transfer settles, so before initiating a move where completeness matters, check `backfill_initial_cycle: complete` on the target's rollout report first. To abort a move, destroy the move TARGET server (`Kura.destroy_server` via the server ops surface); the source keeps serving.
- Index-build progress: a node still building answers listing requests with `503 index_building`; rebuilds (rollback-window staleness, cumulative crash forgiveness) are logged with the reason.

#### Wire protocol

A pass talks to a peer over three internal endpoints, and the pull links add a fourth. All are peer-plane routes, so mTLS and the peer verifier apply.

| Endpoint | Purpose |
|---|---|
| `GET /_internal/backfill/entries` | Lists the peer's index newest-first as `{record_kind, record_id, version_ms, size}` rows (`size` is absent for namespace tombstones). The requester pages with `?after=<cursor>&limit=<rows>`, passing back the page's `next_after`, and stops at its own window bound. Answers `503 index_building` while the peer is still indexing. With `order=asc` the same route serves the forward region read: ascending from `from_version_ms` (inclusive) toward newest, never past the peer's `now − KURA_SYNC_REGION_SETTLE_MS`, filtered to `origin_region` when given, and long-polling up to `wait` seconds while caught up. The page's `next_after` is returned whenever the scan moved, full page or not, so a caught-up requester keeps continuing from it; a page with neither entries nor cursor is the caught-up signal. Every page carries `now`, the serving node's wall clock, from which the requester derives `kura_peer_clock_skew_seconds` (an older peer omits it). `from_version_ms`, `origin_region` and `wait` are rejected without `order=asc`. All three backfill routes take an optional `peer` (the requester's node URL): when it names a sibling registered on this node's arrival feed, the request marks that sibling as seen, so a backward pass that outlasts `KURA_SYNC_FEED_STALE_PEER_SECS` does not switch the feed off under it. Unregistered peers are ignored. |
| `GET /_internal/sync/forward` | The arrival feed a same-region sibling reads forward. The requester names itself (`peer`, its node URL, which keys the consumer cursor used for trimming and the drain gate) and its `region` (checked: the feed is intra-region only), and may pass `limit` and `wait`. Four cases: without `after`, returns `{incarnation, head, floor, watermarks, now}` — the snapshot a bootstrapping sibling takes before its backward pass, which also switches the feed on; with `after={incarnation}:{seq}` at or above the floor, returns `{incarnation, entries, next, head, now}` with the rows above the cursor (`seq`, `kind`, `record_id`, `version_ms`, `size`, `arrived_at_ms`), blocking up to `wait` seconds when nothing is above it; `410 Gone` with `{error: "floor", incarnation, floor, head}` when the cursor is below the retained range (rows were dropped, or the feed is off); the same `410` with `error: "incarnation"` when the cursor names a store that no longer exists, or `error: "ahead"` when it is above the head (a crash lost a tail the sibling had already consumed). Every `410` sends the sibling back through snapshot, backward pass, forward. |
| `POST /_internal/backfill/bodies` | Takes the tuples the requester decided it is missing and answers one length-prefixed frame per requested tuple, in request order. A frame is `Present` (header, manifest meta, then the body), `Absent` (the row is gone), or `FetchIndividually` (the body does not fit the batch). Batches are composed against `KURA_BACKFILL_BATCH_BYTES` and are bounded by a 32 MiB response ceiling both sides compile in. |
| `GET /_internal/backfill/artifacts/{artifact_id}` | One entry, framed exactly like a bodies frame. Used for entries above the batch threshold and for `FetchIndividually` bounces. |

Both sides spool through the filesystem: the sender writes frames to a temp file before responding, moving each owned segment-read chunk directly into the spool writer, and the requester streams the response to its own temp file and applies from disk, so neither holds a batch in memory. A frame carries the version, kind and manifest meta of the manifest its bytes were opened from, never the requested tuple's, so a mid-flight overwrite cannot land under a stale stamp.

Kura also enforces a few hard-coded budgets that are not configurable:

- Replication ingest bodies on `/_internal/replicate/artifact` are capped at four times `MAX_SEGMENT_BYTES` (2 GiB) so a misbehaving peer cannot fill the data PVC. Its batched sibling `/_internal/replicate/artifacts` carries the metadata lane (inline artifacts only) and is capped at 512 items and 8 MiB per request; it answers one outcome per item so a single rejected item does not strand the rest, and a peer that predates the route answers 404, which sends the sender back to the per-artifact route. Backfill listing pages are capped at 32 MiB and 2048 rows, and a bodies response is bounded by the 32 MiB ceiling both sides compile in. When `KURA_REPLICATION_BANDWIDTH_LIMIT_BYTES_PER_SECOND` is positive, Kura also applies a shared per-node bandwidth ceiling to peer artifact body traffic. The effective rate shrinks as public HTTP and gRPC requests are in flight or recent public latency rises above `KURA_REPLICATION_PUBLIC_LATENCY_TARGET_MS`, so background sync yields network capacity to public cache reads.
- Cache writes are rejected with retryable transport-specific backpressure when memory pressure reaches `Critical`, when the file-descriptor pool is exhausted, or when the data volume has insufficient free space for a new segment.
- Catch-up passes are paused as background work under memory pressure; the usage (metering) outbox pauses under critical pressure.
- Kura samples the container charge every 200 milliseconds and removes clean file-backed cache before evaluating pressure, while exporting the complete charge and conventional working set as separate metrics. A file-cache reclaim signal activates on two arms: a working-set arm routed through the hysteretic pressure state machine so it does not flip per sample near the soft watermark, and a raw hard-watermark arm on `memory.current` that intentionally stays steady state on warm serving nodes so they keep trading clean file-cache warmth for request capacity. Either arm makes request paths release completed file ranges without constraining admission. Sampling only drives pressure state, cache trimming, and coarse background load shedding; it never participates in per-request admission arithmetic. Response materialization, foreground uploads, multipart assembly, and peer catch-up transfers share one fair Tokio byte budget derived from the soft-to-hard watermark gap. Response-stream capacity scales with both that gap and the reserve between the hard watermark and runtime limit, allowing request serving to use memory released by pressure-driven cache trimming instead of stopping at a fixed absolute ceiling. Owned permits remain attached to the allocation or transfer that consumed them, and growth while already holding a permit is always non-blocking. A foreground upload that fits the 16 MiB window reserves a source-plus-destination working set of twice its size, reduced automatically on smaller memory profiles; a larger object is charged for one 8 MiB drop interval of each, the most its bounded copy holds. Objects larger than the active window, smaller uploads that had to queue, and overlapping foreground uploads synchronize and release completed staging and append-only segment ranges every 8 MiB. Kura closes the synchronized writer before using aligned `DONTNEED` file advice through Rustix, then reopens it in append mode, so cache reclamation cannot invalidate later buffered bytes. Waiting upload admission times out after 30 seconds with `503 Service Unavailable` or gRPC `RESOURCE_EXHAUSTED`. REAPI ByteStream keeps its existing 64 MiB decode limit. A request-body scanner reads every five-byte gRPC envelope header and non-blockingly grows the owned permit to twice the largest message observed before Tonic allocates its retained wire buffer and decoded byte vector. Once the first resource name reveals the blob size, Kura adds only its bounded disk working set. A batch of remote-execution reads reserves its whole response budget once, before any blob is read, and waits up to a second for it rather than shedding against a momentarily full pool; it never borrows above the floor, because a materialized response holds its reservation until the client has read the body and no deadline bounds that. The reply of a remote-execution write (`BatchUpdateBlobs`, `UpdateActionResult`, `SpliceBlob`) is reserved before the write persists, from floor-derived memory only: the write's own floor bytes first, then the floor pool. A write the floor cannot answer for is refused before it stores anything, and a stored write is never refused its acknowledgement. Where a memory floor is published, the transient budget is sized from it and the remainder of the soft-to-hard gap is held as an elastic pool that write decoding and upload staging may borrow while pressure is normal (a queued upload still waits on the floor-derived pool), so a burst outgrowing the floor is served from headroom the ceiling already allows; borrowed bytes are returned before floor-derived ones, and above normal pressure the pool stops lending. Growth past both returns retryable `RESOURCE_EXHAUSTED` without waiting behind a shared HTTP/2 connection window. Mapped-file serving remains a separate try-only bound over already-resident reclaimable pages and always falls back to streaming. Constrained pressure pauses locally initiated catch-up and snapshot work, but a bounded peer-response pool continues serving backfill reads so the mesh can converge; critical pressure sheds those responses too. Every backpressure response carries a numeric `Retry-After` drawn uniformly between one second and a ceiling that rises with the response-stream queue depth, up to ten seconds at the original stream-capacity backlog threshold (independent of queue expansion), so a fleet shed together does not return together. A joining node retries temporary rate-limit and service-unavailable responses in place, honoring numeric `Retry-After` hints and releasing its memory reservation while it waits. Temporary upload, assembly, and peer-staging files are owned by cancellation-safe cleanup guards, so aborted futures cannot strand disk usage; cancellation cleanup runs on Tokio's blocking pool instead of a runtime worker. The allocator reclaims unused pages on one background thread with a four-second decay, so a quiet node returns memory after a burst without relying on a later request to trigger maintenance.
- Normal artifact and ByteStream readers also use weighted sublimits within that shared transient budget. File-backed artifact and backfill spool responses first ask the kernel for a chunk only if it is entirely in the page cache, copying it on the runtime worker, and otherwise take the blocking positional read; either read initializes an uninitialized, capacity-bounded vector. They move that allocation directly into the response body and reserve three live buffers sized from 8 KiB to 512 KiB according to the response size. Inline web, replication, and backfill consumers yield reference-counted slices without copying; web responses reserve the complete retained value plus two transport chunks. ByteStream reads a resident chunk of a file-backed identity read straight into the gRPC frame and keeps a message vector for every other chunk. Materialized Remote Execution responses reserve both their source payload and encoded transport copy. One transport guard follows each permit through encoding and every Hyper-owned byte buffer, so a stalled or cancelled client cannot release capacity early. When the guaranteed response pool is full and memory pressure is normal, public reads may borrow a second bounded tier from unused transient capacity, while retaining one quarter of that capacity for uploads, materialization, and allocator growth. HTTP reads that cannot reserve either tier promptly degrade to the 8 KiB chunk floor while still charging the 64 KiB per-stream transport send buffer. Queued ByteStream reads acquire their complete byte reservation when their FIFO turn arrives, before opening a reader or constructing compression state. The shared queue bounds requested bytes to two batches of effective foreground serving capacity, clamped by the transient budget (floor-derived when a floor is published, ceiling-derived otherwise). A separate count limit of four times the original full-buffer stream capacity, capped at 1024, bounds bookkeeping. Queued bytes are pending demand, not allocated stream buffers; stalled clients can still prevent the queue from draining. ByteStream waits at most five seconds and returns `RESOURCE_EXHAUSTED` on queue overflow or timeout. The degraded queue and slot wait are bounded; when either capacity or transient headroom is exhausted, Kura returns a retryable unavailable response instead of opening an unaccounted stream. Backfill reads never queue, cannot bypass public waiters, and use only their separate reserved progress quantum, leaving the guaranteed foreground capacity for public binary serving.
- Public plaintext HTTP/1 artifact downloads can use the same-port Linux accelerator after the request has been parsed, matched to a known artifact route, authorized, and resolved to a local file. The accelerator owns only a bounded pool of blocking transfer workers and falls back to the normal Axum/Hyper serving path whenever classification is incomplete or unsafe.
- RocksDB column families are configured with explicit level-0 slowdown/stop triggers and pending compaction limits so backlog turns into write-side backpressure instead of unbounded write-buffer growth.
- Inline keyvalue payloads are buffered in memory before being written. Total RAM committed to inline payloads is bounded by `KURA_FILE_DESCRIPTOR_POOL_SIZE * KURA_MAX_KEYVALUE_BYTES`; both knobs are tuned together when sizing per-pod memory.
- On startup, the soft `RLIMIT_NOFILE` is raised to the hard limit so the FD pool, RocksDB file descriptors, and socket budget all share the maximum the container runtime allows.

Auto-derived defaults currently follow these rules:

- Multipart session admission allows one slot per MiB of transient memory capacity (minimum one outside critical pressure). Normal pressure includes the elastic pool up to the ceiling-derived headroom; constrained pressure uses the smaller of the base pool and half that headroom; critical pressure admits no new sessions. With the default watermarks and normal pressure, 512 MiB, 1 GiB, and 4 GiB ceilings allow 128, 256, and 1,024 sessions respectively. This ratio sizes concurrency, not a per-session memory reservation: part storage and assembly remain independently byte-bounded. The limit uses the existing hysteretic pressure state, never raw free memory or clean page-cache occupancy. Lowering it preserves existing sessions; new starts wait up to one second for room before receiving 429. The waiting queue admits at most the current slot capacity, rejects overflow immediately, and holds no upload records or payload reservations. A FIFO admission turn prevents younger starts from overtaking queued starts; only the queue head listens for completion, abort, and pressure transitions. Cancellation releases the queue position. Record writes run off-runtime, and unclaimed results retain their slot until their record is cleaned up. Fixed overrides also report zero capacity at critical pressure. `kura_multipart_uploads` reports exact occupied slots and `kura_multipart_upload_capacity` reports the effective limit. `kura_multipart_upload_waiters` reports queue depth; `kura_multipart_upload_admissions_total{outcome}` separates immediate, waited, timeout, queue_full, critical, and cancelled admission; `kura_multipart_upload_admission_duration_seconds` tracks admission latency. Retry hints expand with queue occupancy. The staging-byte cap is independent of memory and unchanged: `/start` carries no expected size, so admission does not guarantee that subsequent parts fit the disk budget.

- `file_descriptor_limit` comes from `RLIMIT_NOFILE` when available, otherwise Kura falls back to a conservative host default.
- `memory_limit_bytes` comes from the exact cgroup memory limit when available, otherwise Kura falls back to physical host memory.
- `cpu_count` comes from detected parallelism via the runtime.
- `KURA_FILE_DESCRIPTOR_POOL_SIZE` is `usable_fds / 8`, clamped to `[64, 256]`, where `usable_fds` is the detected FD limit minus reserved headroom.
- `KURA_SEGMENT_HANDLE_CACHE_SIZE` is `KURA_FILE_DESCRIPTOR_POOL_SIZE / 4`, clamped to `[16, 64]`, and then capped below the FD pool so transient work keeps headroom.
- `KURA_MEMORY_SOFT_LIMIT_BYTES` is `60%` of detected memory, rounded down to MiB boundaries. The wider gap to the hard watermark is the fixed transient-admission budget.
- `KURA_MEMORY_HARD_LIMIT_BYTES` is `85%` of detected memory, rounded down to MiB boundaries. Both watermarks are validated below the exact runtime limit.
- `KURA_SNAPSHOT_CACHE_MAX_BYTES` is `KURA_MEMORY_SOFT_LIMIT_BYTES / 4`, rounded down to MiB boundaries and capped at `256 MiB`.
- `KURA_MANIFEST_CACHE_MAX_BYTES` is `KURA_MEMORY_SOFT_LIMIT_BYTES / 16`, rounded down to MiB boundaries and clamped to `[8 MiB, 64 MiB]`.
- `KURA_METADATA_STORE_MAX_OPEN_FILES` is `usable_fds / 2`, clamped to `[128, 1024]`.
- `KURA_METADATA_STORE_MAX_BACKGROUND_JOBS` is `cpu_count`, clamped to `[1, 8]`.
- `KURA_METADATA_STORE_READ_CACHE_BYTES` is `memory_limit_bytes / 32`, rounded down to MiB boundaries and clamped to `[16 MiB, 128 MiB]`.
- `KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES` follows the same `memory_limit_bytes / 32` rule as the metadata-store read cache.
- `KURA_METADATA_STORE_WRITE_BUFFER_BYTES` is `KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES / 4`, rounded down to MiB boundaries and clamped to `[4 MiB, 32 MiB]`.
- `KURA_METADATA_STORE_MAX_WRITE_BUFFERS` is `KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES / KURA_METADATA_STORE_WRITE_BUFFER_BYTES`, clamped to `[2, 8]`.
- `KURA_MAX_KEYVALUE_BYTES` defaults to `1048576`, `KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS` defaults to `5000`, `KURA_DRAIN_COMPLETION_TIMEOUT_MS` defaults to `240000`, `KURA_ACCELERATED_FILE_SERVING_ENABLED` defaults to `true`, `KURA_ACCELERATED_FILE_SERVING_MODE` defaults to `sendfile`, `KURA_ACCELERATED_FILE_SERVING_MAX_CONCURRENT` defaults to `32`, `KURA_ACCELERATED_FILE_SERVING_CHUNK_BYTES` defaults to `1048576`, `KURA_ACTION_CACHE_EVICTION_CASCADE_ENABLED` defaults to `true`, `KURA_ACTION_CACHE_ON_DEMAND_BACKFILL_ENABLED` defaults to `true`, `KURA_REPLICATION_BANDWIDTH_LIMIT_BYTES_PER_SECOND` defaults to `536870912`, and `KURA_REPLICATION_PUBLIC_LATENCY_TARGET_MS` defaults to `100`.

A minimal direct-binary deployment still looks like:

```bash
KURA_PORT=4000 \
KURA_INTERNAL_PORT=7443 \
KURA_TENANT_ID=default \
KURA_REGION=eu-west \
KURA_TMP_DIR=/var/cache/kura/tmp \
KURA_DATA_DIR=/var/cache/kura \
KURA_NODE_URL=http://cache-1.internal:7443 \
KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT=http://otel-collector:4318/v1/traces \
KURA_OTEL_SERVICE_NAME=kura-eu-west \
KURA_OTEL_DEPLOYMENT_ENVIRONMENT=production \
./target/release/kura
```

Set `KURA_SENTRY_DSN` to also forward panics and `tracing::error!` events to Sentry. Kura uses `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` as the Sentry environment, so set it to values such as `production`, `staging`, or `canary` when separating events by deployment. In the standalone Helm chart, inject the DSN via `extraEnv` or `extraEnvFrom`. In controller-managed Tuist deployments, set `kuraController.telemetry.deploymentEnvironment` and sync the DSN into `kura-shared-secrets` with `kuraController.sentry.externalSecret`.
`KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` accepts either an OTLP HTTP signal path such as `http://otel-collector:4318/v1/traces` or an OTLP gRPC root endpoint such as `http://otel-collector:4317`.

Set `KURA_SENTRY_PULSE_DSN` beside `KURA_SENTRY_DSN` to send a copy of every Sentry envelope to Tuist Pulse as well, for comparing the two backends. The DSN in `KURA_SENTRY_DSN` stays primary: the copy has its own queue, which drops envelopes when full, Sentry flushes (including on a panic) wait only for the primary, and shutdown gives the copy only the time the primary left. An invalid `KURA_SENTRY_PULSE_DSN` is logged and ignored. Managed installs set it through the Tuist chart's `sentryPulse.services.kura`.

Set `KURA_SENTRY_PULSE_CA_CERT_PEM` to a PEM CA bundle to send the copy over TLS: an `http://` Pulse DSN moves to `https://` on the same port, and Pulse's certificate is verified against that bundle only, never the native store (rustls on aws-lc-rs, which negotiates `X25519MLKEM768`). A bundle that holds no usable certificate is logged and the copy is dropped; it is never sent with other trust. `KURA_SENTRY_PULSE_TLS_OVERRIDE=off` ignores the bundle, so the copy goes back to the DSN as given. Managed installs set the bundle through the Tuist chart's `pulseTLS.kura` and the override through the controller's `kura-overrides` ConfigMap.

### Upload admission and sizing

`memory_pressure_state=0` does not guarantee upload admission: the byte budget bounds admitted work independently of measured memory use. Concurrent writers can fill it without an OOM or a pressure transition.

HTTP upload staging can wait up to 30 seconds **before** owning its reservation. ByteStream Write already owns a decode reservation when the blob size becomes known, so staging growth remains nonblocking. Waiting while holding part of the shared pool can deadlock competing writers and stall shared HTTP/2 flow control. Decode and staging refusals return `RESOURCE_EXHAUSTED` with a standard `google.rpc.RetryInfo` detail recommending a randomized delay of 1–10 seconds. Clients that do not understand the detail retain the same status and message; clients must restart a rejected write from byte zero. The hint adds no queue or payload reservation and does not lift the memory ceiling.

For Tuist's 1 MiB ByteStream messages, a large upload reserves approximately **34 MiB**: twice the 16 MiB staging window, plus twice the largest encoded message (protobuf overhead adds a small amount). Smaller uploads reserve less; other clients can send larger messages and incur larger decode charges. Plan for the sum of concurrent uploads across **all** warm jobs reaching a pod, not the total artifact size:

```text
upload reservation demand ≈ concurrent warms × uploads per warm × 34 MiB
pod limit lower bound ≈ upload reservation demand / 0.25
```

The second estimate applies to default 60%/85% watermarks without a limiting memory floor, and is an upload-only lower bound, not a production guarantee. Leave headroom in the transient pool for reads, batch decoding, materialization, and peer work, and validate CPU, disk throughput/capacity, and egress under sustained mixed load too.

- Three warms × eight uploads need approximately 816 MiB of reservations. Dividing by 25% gives roughly 3.2 GiB; a **4 GiB** pod is a reasonable starting point with additional margin.
- On a **1 GiB** pod the default gap is approximately 256 MiB. Three warms × two uploads need approximately 204 MiB, so `TUIST_CACHE_CONCURRENCY_LIMIT=2` is a useful starting point when increasing memory is not desirable. This is not a guarantee if other traffic consumes the remaining capacity.
- With `KURA_MEMORY_FLOOR_BYTES`, inspect the base and elastic capacities instead of assuming the full 25% is always available. Elastic borrowing stops above normal pressure; queued HTTP uploads use the base pool. Increasing only the ceiling need not increase guaranteed admission capacity.

Prefer reducing client concurrency or increasing pod memory before overriding `KURA_MEMORY_SOFT_LIMIT_BYTES` / `KURA_MEMORY_HARD_LIMIT_BYTES`. Lowering the soft watermark sheds optional work earlier; raising the hard watermark reduces the safety reserve beneath the container limit. Neither creates physical memory. Use explicit watermarks only after measuring the application's baseline and mixed-load peaks.

Watch `kura_memory_transient_{capacity,reserved}_bytes`, `kura_memory_elastic_transient_{capacity,reserved}_bytes`, pressure state, and `kura_memory_actions_total_total{action="bytestream_staging_admission_rejected"}` / `grpc_write_decode_admission_rejected` / `grpc_write_reply_admission_rejected`, together with `kura_capacity_sheds_total_total`. Short bursts can be absorbed by bounded client retries, including against older Kura versions without RetryInfo. Persistent refusals mean the offered concurrency exceeds capacity or requests exceed an individual budget; longer retries alone do not fix that.

## 📊 Observability

Public request latency exports both route-specific
`kura_public_request_latency_seconds` and transport-only
`kura_public_request_latency_by_transport_seconds` histograms with identical
bucket boundaries. The route family carries `latency_aggregate="true"` to
identify runtimes that also export the complete aggregate. Self-hosted scrapers
will see this additional label; existing queries that sum by their desired
labels keep working, but recording rules with explicit label lists should be
checked during an upgrade. Hosted filtering and mixed-version fallback are
staged separately; see the [monitoring rollout guide](../infra/helm/k8s-monitoring/README.md)
and [bounded resource qualification](docs/metrics-cost-controls.md).

Optional connectivity diagnostics emit bounded resolver and DNS/TCP/HTTP-header
observations to ordinary Kura JSON logs. Equipped pods read only the fixed
`KURA_CONNECTIVITY_CONFIG_FILE=/etc/kura/connectivity/selection.json` projection.
The controller selects exact instances through live-Pod annotations with a fixed
profile and absolute expiry within 24 hours. Sampling expires locally without
controller/API availability; activation and removal do not roll equipped pods.
Preparation defaults off and waits for normal image upgrades or creation, after
establishing the compatible controller rollback floor. Legacy profile env is no
longer honored by this runtime. A dedicated thread
and async runtime keep network waits and diagnostic failures out of startup and
readiness decisions; this remains telemetry inside Kura's process resource budget.
Each cycle includes four fixed server `/ready` checks and two Alloy OTLP HTTP
header checks on port 4318, followed by a 60-second pause. Alloy checks use GET,
not span submission; a 405 response measures reachability, not telemetry delivery.
See the [connectivity runbook](../infra/kura-controller/connectivity-diagnostics.md)
for fixed targets, sample interpretation, access boundaries, and rollout.

Kura ships with a fairly complete local observability story:

- 📈 Prometheus metrics
- 📉 Grafana dashboards
- 🪵 Loki and Promtail logs
- 🧭 Tempo traces
- 🚨 Optional Sentry error reporting for panics and error-level tracing events

The release version is included as `service.version` in startup and contextual log fields. Operators
can also inspect it directly from a running container or from Prometheus:

```bash
docker compose exec kura /usr/local/bin/kura --version
curl -sS http://127.0.0.1:4000/metrics | grep '^kura_build_info'
```

Prometheus exposes live metadata-store memory gauges:

- `kura_rocksdb_block_cache_usage_bytes`
- `kura_rocksdb_block_cache_pinned_usage_bytes`
- `kura_rocksdb_block_cache_capacity_bytes`
- `kura_rocksdb_write_buffer_usage_bytes`
- `kura_rocksdb_write_buffer_capacity_bytes`

Kura also exports:

- 📦 artifact read and write counters by `kind`, `client`, `artifact_class`, and `result`
- 🔁 replication latency and result metrics
- 💾 file descriptor pool pressure metrics
- 🧠 manifest cache occupancy and admission metrics

Every cache response carries an `x-request-id`. Kura preserves a valid incoming value or creates a
bounded identifier and adds it to request spans and structured completion events. Successful completion events are disabled by default and can be
sampled with `KURA_REQUEST_LOG_SAMPLE_RATE`. Requests exceeding
`KURA_SLOW_REQUEST_THRESHOLD_MS`, failed streams, and server errors emit rate-limited warnings with
response bytes, time to first byte, total duration, and the serving path. The rate limit uses
constant process memory and reports the number of suppressed events on the next warning.

Staged and inline artifact uploads distinguish incoming request-body failures from
storage I/O. Recognized disconnects (including premature EOF, remote HTTP/2 stream
resets, and remote GOAWAY errors surfaced while reading a body) are recorded as 499
with `kura.response.result=client_aborted`. Malformed framing is 400 with
`invalid_request_body`; incoming-body timeouts are 408 with `request_timeout`.
Unknown body failures remain 500 with `request_body_error`, and disk failures retain
their existing 5xx or capacity response. Actual inline size-limit failures remain 413.
Hyper enforces wire Content-Length framing: a short HTTP/1 body ends in the 499
premature-EOF path; bytes after the declared body belong to the next message.
Hyper 1.9 suppresses HTTP/2 CANCEL/NO_ERROR body errors. Public and peer listeners
therefore guard the concrete incoming body: EOF without END_STREAM becomes a typed
abort, including for bodies without Content-Length. A transport may instead cancel
the handler entirely; then no HTTP completion status can be emitted.

`/_internal/backfill/bodies`, the body-fetch stage every catch-up pass runs on,
classifies the same way: it distinguishes a transport failure from its own
`MAX_BACKFILL_BODIES_REQUEST_BYTES` ceiling rather than answering 413 for both.
The push replication receivers, kept for peers that predate pull, keep their
blanket 413.

A rejected body never commits an artifact or multipart part. Staging cleanup releases
its disk reservation after unlink succeeds; an unlink failure is logged and retains
the reservation to avoid oversubscribing disk. Body-read failures increment the existing
`result="error"` artifact-write/multipart-part counter or `outcome="error"`
replication-apply counter. A key-value payload refused by its size
limit is a 413 and not a write failure, so it is counted only as the size
rejection it is; the push receivers still book an apply error for their own
413. Use HTTP status counters and completion results to
distinguish client failures from storage faults.
Upload completion events retain bounded causes through internal response extensions;
ordinary error responses, including cache-miss 404s, keep their previous logging behavior.
Client-body failures have a separate warning limiter, so an abort storm cannot exhaust
the warning budget for server faults. An ingress may already have closed the upstream
connection, so correlate request IDs rather than expecting its status to match Kura's
local completion status. These classifications cover CAS, Gradle, Nx, Metro,
multipart parts, key-value uploads, and inline/file-backed peer artifact replication.
The ShellSpec upload regression runs in CI's clients shard.

HTTP request counters keep bounded `route` and `status` labels by using Axum route templates such as `/api/cache/cas/{id}` and folding unmatched paths into `/_unmatched`. Request methods stay on OpenTelemetry spans instead of Prometheus labels. The `kura_http_request_duration_seconds` histogram intentionally has no `route` label and records only public non-probe requests. Keeping route-level latency in Prometheus would multiply every route by every histogram bucket, so route-specific latency belongs in sampled traces instead.

### Node geographic attribution

Each pod resolves its own country and subdivision once at startup and stamps them on every exported OTel span as the `geo.country.iso_code` and `geo.region.iso_code` Resource attributes, alongside the existing `kura.region` (the cloud deployment region, e.g. `fr-par`) and `kura.tenant_id`. The same resolved country/subdivision also lands on the low-cardinality `kura_node_geo_info` Prometheus info metric so Grafana can map serving nodes without parsing traces. This is the serving node's own location; Kura does not geolocate clients, so a request span carries where it was served and never where it came from.

Both values come from deployment configuration alone: resolution is a pure function of the environment, performs no network call, and consults no geographic database. Country resolution chain, tried in order:

1. `KURA_NODE_COUNTRY` env var (2-letter ISO 3166-1 code), set from the datacenter the node runs in.
2. The country prefix of `KURA_NODE_SUBDIVISION`, when only the subdivision is configured (`US-CA` -> `US`).
3. A real country prefix already present in `KURA_REGION` (`fr-par` -> `FR`, `nl-ams` -> `NL`). Continent-style prefixes such as `eu-west` are deliberately not mapped: they name a Tuist region, not a country, and the region they name has changed datacenter before.

Subdivision resolution is `KURA_NODE_SUBDIVISION` (ISO 3166-2 code such as `US-CA`) and nothing else. Neither attribute has a runtime discovery path, so an unconfigured node simply does not stamp it — `geo.region.iso_code` whenever the subdivision is unset, and `geo.country.iso_code` when all three country steps come up empty.

### Disabling OTLP tracing

OTLP tracing is optional. Leaving `KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` unset (or empty) makes Kura skip exporter initialization and run without distributed traces — useful in environments without a collector (local kind, isolated edge nodes). Kura records that state once at info level and does not emit missing-layer warnings while handling requests. When the endpoint is set, Kura auto-detects OTLP HTTP vs gRPC from the endpoint shape: `/v1/traces` paths use HTTP, while root collector endpoints such as `http://collector:4317` use gRPC. Helm operators control it by setting `config.telemetry.otlpTracesEndpoint: ""` in a values overlay; the chart only renders the env when the value is non-empty, so an empty overlay disables tracing without crashlooping the pod.

## 📣 Runtime Analytics

Analytics webhooks are a separate optional subsystem for Tuist's current project-scoped cache analytics contract for Xcode, Gradle, and Bazel remote-cache traffic. Bazel's [Build Event Service](https://bazel.build/remote/bep) adds completed-command records separately, so cache observations can be attributed to the corresponding invocation.

Kura decodes Bazel test-result and test-summary events from the Build Event Protocol and recognizes conventional outputs named `test.xml` and `test.log`. It queues attempt metadata, target summaries, and content-addressable-storage digests, then reads each available artifact in a background worker before delivering at most two artifacts per test result to Tuist's test-artifact webhook. Each artifact is limited to 256 KiB and the dedicated queue is capped at 64 entries. The worker holds a background-memory reservation across reading, encoding, and retrying a delivery. Delivery is best-effort with bounded retries for temporary upstream responses. Result admission never waits; the small invocation-completion marker waits only for bounded queue capacity so Tuist processes every accepted event before completing the invocation. Kura does not make this a durable outbox and Tuist never pulls artifacts back from Kura: losing a diagnostic is preferable to allowing test reporting to consume unbounded memory, disk, or cache-path latency.

For completed invocations, Kura also retains fixed-size diagnostic summaries while the invocation is in flight. It keeps scalar build metrics, at most 32 of the longest action spans, at most 32 critical-path actions, a 32-entry, 32-kibibyte tail of progress output, and at most 20 custom build-metadata pairs. Custom metadata keys are limited to 50 bytes and values to 500 bytes; branch, commit, and continuous-integration keys are promoted to their dedicated invocation fields instead of being duplicated. Action and critical-path descriptions are limited to 256 bytes, while individual progress chunks are limited to 2 kibibytes. Build-event messages are limited to 2 mebibytes before decoding, which accommodates Bazel's default 1-mebibyte output chunks without exposing the cache process to the general 64-mebibyte remote-cache message ceiling. Bazel publishes metrics and tool logs after its build-finished event, so Kura waits for the build-tool event stream to close before it queues the completed invocation through the existing bounded analytics channel. Invocation webhook batches are capped at 32 entries regardless of the general analytics batch setting. This gives the dashboard useful timing and failure context without retaining the full event stream or allowing one build or request to consume unbounded memory.

Kura emits cache webhook events only for namespace-scoped Xcode and Gradle HTTP requests, plus Bazel [Remote Execution API](https://github.com/bazelbuild/remote-apis) action-cache and content-addressable-storage requests. It uses the request's `tenant_id` and `namespace_id` as `account_handle` and `project_handle` in the payload. Bazel Build Event Service requests use the `x-tuist-project-handle` metadata set by `tuist bazel setup`; Kura authenticates them with the same account metadata and credential helper as cache traffic. Tenant-scoped cache requests skip analytics until Tuist grows account-scoped binary analytics.

When enabled:

- 🍎 Xcode upload and download events are sent to `/webhooks/cache`
- 🐘 Gradle upload and download events are sent to `/webhooks/gradle-cache`
- 🛠️ completed Bazel invocations are sent to `/webhooks/bazel-invocations`
- ✍️ requests are signed with `x-cache-signature`
- 🧭 requests also include `x-cache-endpoint`
- 🪶 delivery stays in-memory and best-effort, so analytics never block the hot path
- 🧯 a per-pipeline circuit breaker opens after repeated delivery failures so Kura sheds analytics instead of backing up under a misbehaving upstream

Configure it with:

- `KURA_ANALYTICS_SERVER_URL` — give a cluster-local name in absolute form
  (`http://tuist-tuist-server.tuist.svc.cluster.local.:80`, with the trailing
  dot) so the node resolves it in one lookup instead of expanding it against
  every `ndots` search domain first
- `KURA_ANALYTICS_SIGNING_KEY`
- optional `KURA_ANALYTICS_BATCH_SIZE` default `100`
- optional `KURA_ANALYTICS_BATCH_TIMEOUT_MS` default `5000`
- optional `KURA_ANALYTICS_QUEUE_CAPACITY` default `1000`
- optional `KURA_ANALYTICS_REQUEST_TIMEOUT_MS` default `5000`, which spans the
  connect; the connect budget itself is the control plane's 3s, shared with
  Bazel test-artifact delivery and lowered to the request timeout when that is
  set below it
- optional `KURA_ANALYTICS_CIRCUIT_BREAKER_FAILURE_THRESHOLD` default `5`
- optional `KURA_ANALYTICS_CIRCUIT_BREAKER_OPEN_MS` default `30000`

It also exposes analytics-specific runtime metrics for:

- 📣 queue depth and drops
- 📦 batch sizes and flush outcomes
- 🧯 circuit-breaker state and open events

## Usage Metering

When `KURA_CONTROL_PLANE_URL`, `KURA_CONTROL_PLANE_CLIENT_ID`, and `KURA_CONTROL_PLANE_CLIENT_SECRET` are set, Kura records first-party usage rollups for public cache traffic and pushes them to:

```text
POST {KURA_CONTROL_PLANE_URL}/_internal/kura/usage
```

Usage delivery allows up to 3 seconds for connection setup, including DNS, within
a 5-second total request deadline covering setup, upload, and response.

ByteStream writes do not retain resumable partial uploads across requests. An interrupted upload must restart at offset zero. `QueryWriteStatus` still reports completed artifacts, but returns `UNIMPLEMENTED` when no completed blob is available, allowing clients such as Bazel to fall back to a full restart instead of treating `NOT_FOUND` as a terminal upload failure. Ordinary missing-blob reads and CAS existence checks retain their existing behavior. A Write whose blob the node already stores is read to completion without staging, decoding, storing, or billing it, and is answered exactly as a full write; it is counted as `kura_artifact_writes_total{result="already_present"}`. A restarted upload of a blob that landed meanwhile therefore costs its wire bytes but no disk or CPU. If the blob is evicted while such a write streams, Kura answers `UNAVAILABLE` and the client restarts the upload. The [Bazel upload recovery fixture](test/e2e/bytestream-recovery/README.md) exercises both paths with the real uploader.

Both surfaces are metered: the HTTP cache path records rollups with `protocol = "http"`, and the REAPI (gRPC) path — `ByteStream` read/write, CAS `BatchReadBlobs`/`BatchUpdateBlobs`/`GetTree`, and ActionCache `GetActionResult` (including inlined stdout/stderr/output files) / `UpdateActionResult` — records them with `protocol = "grpc"` and `artifact_kind = "reapi"`, so Bazel and other REAPI clients count toward the same usage surface.

The hot path increments bounded in-memory counters keyed by tenant, namespace, node, region, traffic plane, direction, operation, protocol, artifact kind, and fixed time window. Closed windows are persisted to a dedicated RocksDB usage outbox, then delivered in bounded batches with HTTP Basic client credentials. Delivery is at least once; the control plane deduplicates by deterministic `event_id`.

The usage pipeline caps bucket count and delivery batch size, and applies a soft durable outbox depth threshold; delivery pauses under critical memory pressure; and a full usage outbox causes new closed windows to remain in memory until the in-memory bucket cap is reached, after which new buckets are rejected and counted through memory-action metrics.

The server writes one complete batch at a time per replica, with a three-second
budget shared by attribution and all usage/storage inserts. Up to two
overlapping batches wait at most one second for that slot, inside the same
budget; any further batch is rejected immediately. It returns 202 only after
the required ClickHouse inserts complete; overload, timeout, and write failure
return 503 with Retry-After. Kura retains the durable rows until a 2xx response
and owns retries, including partial or ambiguous commits. Server ingestion has
no second durable queue and disables both application and driver insert retries.
The concurrency cap is replica-local, not a fleet-wide ClickHouse quota, and
HTTP timeout does not prove that remote ClickHouse work has stopped.

During graceful shutdown, Kura stops and joins periodic checkpoint and delivery
tasks, drains traffic producers, then synchronously checkpoints remaining usage
to RocksDB. It does not wait for remote delivery. Current-window partial rollups
carry an incarnation suffix so successive deploys in the same window cannot
overwrite each other's counters; those IDs remain stable across local retries.
One final batch of at most KURA_USAGE_MAX_BUCKETS is allowed beyond the normal
soft outbox depth. Repeated restarts during a prolonged outage can therefore
grow the durable backlog beyond that soft threshold. A failed local fsync, an
incomplete producer drain, SIGKILL before checkpoint, or loss of the local volume
can still lose unpersisted usage. Storage evictions and snapshots remain
best-effort in-memory telemetry. Shutdown reserves five seconds of scheduling
headroom for the local checkpoint, not a hard fsync deadline: a stalled disk can
still exhaust the orchestrator's termination grace.

## ☸️ Deployment Options

### Irreversible upgrade steps

Kura's on-disk metadata store opens with an explicit RocksDB column-family
descriptor list, and RocksDB refuses to open a database that contains a
column family the process does not declare. A release that first
introduces a new column family therefore closes the rollback door for
that database volume: once a pod on that release completes `Store::open`,
the manifest gains the new descriptor, and rolling that pod's image back
to a predecessor fails on the next start with `Column families not
opened`.

The rollback constraint applies to a specific data volume, not to the
release channel as a whole. Options if a rollback becomes necessary:

1. Restore the pod's PersistentVolume from a pre-upgrade snapshot before
   rolling the image back. This is the surgical recovery.
2. Delete the pod's PersistentVolume (or empty its data directory) and
   let it rebuild from peers. This is the safe recovery on a mesh
   configured for peer replication.
3. Never roll back that pod's binary past the release that declared the
   column family. This is the normal expectation once a fleet has been
   through the deploy.

Deploys that add a new column family are called out here so an operator
knows which releases lock in that boundary:

- **Release TBD, PR #13467 — `analytics_outbox`.** Adds the RocksDB
  column family for the future durable analytics outbox. No producer
  writes to it in that release; the column family stays empty until a
  follow-up release lights it up. The rollback boundary is set the
  moment the pod first opens its data volume on this release.

### Helm And Kubernetes

The repository includes a Helm chart at `ops/helm/kura` that deploys Kura as a `StatefulSet` with:

- 💾 one PVC per pod for metadata-state and segment storage
- 🔒 single-writer fencing through a process-held data-dir lock plus `ReadWriteOncePod` by default
- 🧭 a headless service for stable pod DNS and peer discovery
- 🌐 a regular service exposing both HTTP and gRPC
- 🚪 optional ingress for the HTTP API
- 🚪 optional ingress for the gRPC Remote Execution API
- 🔐 optional peer mTLS for `/_internal/*` traffic via a mounted Kubernetes `Secret`
- 🚦 `/ready` for public readiness and `/up` for liveness (process-local only, never blocking on cluster state; `/status/cluster` serves the node's view of the mesh), with a `preStop` `SIGUSR1` drain hook that removes pods from traffic before `SIGTERM`
- ⏱️ a pod grace period derived from Kura's own drain timeout plus small lifecycle buffers so Kubernetes does not cut shutdown short

Lint and render the chart:

```bash
helm lint ops/helm/kura
helm template kura ops/helm/kura --namespace kura
```

Enable `grpcIngress` when the Remote Execution API should be reachable outside the cluster. The Tuist CLI uses it for the module cache and Bazel, and it dials gRPC on the same host and port as the HTTP cache endpoint, so give `grpcIngress` the same host as `ingress` and route the gRPC service paths to it. It renders a separate ingress so you can attach controller-specific gRPC annotations without changing the HTTP API ingress. It routes to the service's `http` port, which serves gRPC alongside the HTTP API. When the ingress controller keeps a pool of upstream connections (ingress-nginx does by default), set `service.gatewayGrpcPort`: Kura then binds a gRPC-only port (`KURA_GATEWAY_GRPC_PORT`) and the ingress routes to the service's `grpc` port instead, so gRPC and HTTP connections to a pod are never pooled together. With ingress-nginx, only the HTTP ingress declares TLS for the shared host:

```yaml
service:
  gatewayGrpcPort: 4001

ingress:
  enabled: true
  className: nginx
  annotations:
    nginx.ingress.kubernetes.io/proxy-body-size: "0"
    nginx.ingress.kubernetes.io/proxy-request-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-read-timeout: "3600"
    nginx.ingress.kubernetes.io/proxy-send-timeout: "3600"
  hosts:
    - host: kura.example.com
      paths:
        - path: /
          pathType: Prefix
  tls:
    - hosts:
        - kura.example.com
      secretName: kura-tls

grpcIngress:
  enabled: true
  className: nginx
  annotations:
    nginx.ingress.kubernetes.io/backend-protocol: "GRPC"
    nginx.ingress.kubernetes.io/use-regex: "true"
    nginx.ingress.kubernetes.io/proxy-body-size: "0"
    nginx.ingress.kubernetes.io/proxy-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-request-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-read-timeout: "3600"
    nginx.ingress.kubernetes.io/proxy-send-timeout: "3600"
  hosts:
    - host: kura.example.com
      paths:
        - path: /build\.bazel\.remote\.execution\.v2\.
          pathType: ImplementationSpecific
        - path: /google\.bytestream\.
          pathType: ImplementationSpecific
        - path: /build\.bazel\.remote\.asset\.v1\.
          pathType: ImplementationSpecific
        - path: /google\.devtools\.build\.v1\.
          pathType: ImplementationSpecific
```

Install it on a generic cluster:

```bash
helm upgrade --install kura ./ops/helm/kura \
  --namespace kura \
  --create-namespace \
  --set image.repository=<registry>/kura \
  --set image.tag=latest \
  --set config.region=fr-par \
  --set config.telemetry.otlpTracesEndpoint=http://otel-collector.monitoring.svc.cluster.local:4318/v1/traces
```

The chart defaults persistence to `ReadWriteOncePod` so one Kura process owns each PVC. If your CSI driver does not support it, override `persistence.accessModes[0]=ReadWriteOnce`; Kura will still fence the volume with its app-level writer lock.

The chart computes `terminationGracePeriodSeconds` from `config.shutdown.drainCompletionTimeoutMs`, `podLifecycle.preStopDelaySeconds`, and `podLifecycle.terminationGraceExtraSeconds`. That keeps the platform budget aligned with the application's shared shutdown deadline instead of relying on a separate hard-coded Kubernetes timeout.

For a local kind smoke test, the repo includes:

```bash
./test/e2e/kura_helm_kind.sh
```

For a gated in-place StatefulSet rollout, the repo also includes:

```bash
./ops/helm/kura/rollout.sh kura kura --set image.tag=<new-tag>
```

That script is the Kubernetes adapter. The rollout gate itself lives in `ops/rollout/gate.sh` and only assumes it can fetch Kura's rollout status endpoint once per node per poll. The Helm adapter stages the new revision behind a StatefulSet partition, rolls the highest ordinal first, and only advances after every node reports the same membership generation, all nodes are back in `serving`, the updated pod stays ready, ring membership is restored cluster-wide, no node is under critical memory pressure, and the cluster is not introducing new file-descriptor timeout activity.

If the Kura container listens on a non-default HTTP port, set `KURA_HTTP_PORT=<port>` when invoking the rollout helper so the adapter samples the correct loopback endpoint inside each pod.

For adjacent-version mixed rollout and rollback validation on the same persistent Docker volumes, use:

```bash
PREVIOUS_REF=origin/main ./test/e2e/kura_compatibility_rollout.sh
```

That harness proves `PREVIOUS_REF -> HEAD -> PREVIOUS_REF` across a mixed-version window, but it validates protocol and on-disk compatibility only. It does not try to model Kubernetes PVC reattachment behavior.

To enable peer mTLS in Kubernetes, set:

- `peerTls.enabled=true`
- `peerTls.internalPort=<port>`
- `peerTls.secretName=<secret-with-ca-cert-and-key-material>`

The referenced secret should contain the files configured by:

- `peerTls.caCertFileName`
- `peerTls.certFileName`
- `peerTls.keyFileName`

When enabled, the chart advertises peer URLs over `https` on the internal port and mounts the secret into `/etc/kura/peer-tls`.

### Scaleway Kapsule

For Scaleway, start from the bundled overrides in `ops/helm/kura/values-scaleway.yaml`:

```bash
helm upgrade --install kura ./ops/helm/kura \
  --namespace kura \
  --create-namespace \
  -f ./ops/helm/kura/values-scaleway.yaml \
  --set image.repository=<registry>/kura \
  --set image.tag=latest \
  --set config.region=fr-par \
  --set config.telemetry.otlpTracesEndpoint=http://otel-collector.monitoring.svc.cluster.local:4318/v1/traces
```

That values file does two important things:

- 🚪 uses a `LoadBalancer` service, which is the simplest way to expose Kura on Kapsule
- 💾 pins persistence to `scw-bssd`, which Scaleway documents as the default block storage class for Kapsule multi-AZ clusters

## 🔐 Cache Authorization

Kura authorizes cache requests against a Tuist server. A token Tuist signs
carries the projects and accounts it grants, so a node holding the verification
key answers most requests from the token alone without leaving the machine.
When a token cannot settle a request — it is opaque, or its grants predate the
project being asked for — the node asks the server.

Core env vars:

- `KURA_AUTH_ENABLED=true`
- `KURA_AUTH_TUIST_URL=https://tuist.dev` — setting this enables authorization on
  its own, and `KURA_AUTH_ENABLED=false` does not override it; a node that knows
  which server to authorize against does not stay open. Unset the URL to run
  without authorization.
- `KURA_AUTH_JWT_PUBLIC_KEY` — the public half of the keypair the server signs
  cache tokens with, as one or more concatenated PEM blocks (`ES256`). A node
  holding it reads those tokens where the request lands and cannot mint one, so
  it is what a node reachable from the internet should be given. During a key
  rotation the value carries both blocks, and the token is tried against each.
- `KURA_AUTH_JWT_SECRET` — the shared-secret alternative, with
  `KURA_AUTH_JWT_ALGORITHM` defaulting to `HS256`. It signs as well as it
  verifies, so a node holding it can mint the tokens it checks; use it only
  where the node and the server are the same trust boundary. Mutually exclusive
  with `KURA_AUTH_JWT_PUBLIC_KEY`.
- Optional `KURA_AUTH_JWT_ISSUER` and `KURA_AUTH_JWT_AUDIENCES` for either
- A token no configured key can read is not refused; the node asks the server
  about it, exactly as a node holding no key at all does
- `KURA_CONTROL_PLANE_CLIENT_ID` and `KURA_CONTROL_PLANE_CLIENT_SECRET`, which
  let a node introspect tokens it cannot verify itself
- `KURA_AUTH_TUIST_CONNECT_TIMEOUT_MS` (default `3000`) and
  `KURA_AUTH_TUIST_REQUEST_TIMEOUT_MS` (default `4000`) bound the calls to the
  server. The request budget spans the connect, so keep it the larger of the
  two; a connect budget under about a second fails on a single dropped SYN,
  because TCP does not retransmit one until then.

A node given neither `KURA_AUTH_TUIST_URL` nor `KURA_AUTH_ENABLED` does not
authorize at all, so it serves the cache to anyone who can reach it. It logs a
warning on every start and refuses `DELETE /api/cache/clean` with `403`, because
the delete reaches every peer and nothing says who asked. A later version will
not start in this state. `KURA_AUTH_ENABLED=false`, with the URL unset, says the node is open on
purpose: it starts without the warning and lets anyone who can reach it clean
the cache too.

### Network-trusted self-hosted caches

Keep authorization configured and set `TUIST_NETWORK_TRUSTED_CACHE_ACCESS=true`
on the **Tuist server**, not Kura, to allow clients without credentials to read
and write caches on a private office/VPN network. The default is off; hosted
Tuist never enables it. Protect every public HTTP/gRPC listener with the network
boundary. Anyone inside it can read outputs and poison or exhaust the cache.
The dashboard, purges, Remote Asset downloads and BES reports remain protected;
reporting has its own independent server policy.

Kura uses its control-plane client ID/secret to fetch account-bound policy from
`GET /_internal/kura/cache-policy?tenant_id=...`. Public client discovery is not
authority. Concurrent checks coalesce in a separate bounded cache, with at most
60 seconds of authority measured from request start and no stale-on-outage
grace. An old/unreachable server, malformed response or missing node credentials
fails closed. Only absent credentials qualify; present invalid, blank or
duplicate credentials never downgrade. No peer or storage formats change.
Restart every server replica to enable/disable; block ingress first for immediate
revocation because in-flight transfers continue. Upgrade all server and Kura
replicas before credential-free clients; older nodes refuse unsigned traffic.

### Authenticated cache requests

A token the node can verify itself, whose own claims prove the request, is
answered from those claims and never reaches the server. What follows is about
every request the node cannot settle that way: opaque project, account and user
tokens, tokens signed by a key this node does not hold, every request on a node
with no verifier configured, and a verifiable token asking about a target its
own grants do not name — those grants are a snapshot from minting time, and the
server can still allow it through a route they know nothing about.

The cache below still holds what was settled for a verifiable token, which
saves repeating the signature check per request. But asking about one is a
local check rather than a round trip, so none of the outage behaviour applies
to it.

What an evaluation settles is held as one **access level** per credential and
target — `Refused`, `Read`, `ReadWrite` or `Clean`. The level is ordered and
write implies read, so the one confirmed for a read of a project also answers
the write the build issues next, and the other way round. Each fresh answer
**replaces** the entry outright — nothing held earlier survives it — so what
the server takes away stays taken away.

A level asked for an action above it — a write against `Read` — is not refused
outright: the server may still allow it through a route the level knows nothing
about, so the node asks, and the answer replaces the entry. For a short window
after any evaluation the refusal is answered from the entry alone, so a
read-only credential retrying uploads does not hammer the server.

`DELETE /api/cache/clean` needs `Clean`, not `ReadWrite`: every CI run holds a
credential that writes, including one for a pull request. The server says which
credentials may clean through a `clean` flag beside the handles in
`cache_grants`, and the node allows a clean only when the project is in `write`
and the flag is `true`. An explicit refusal is final and is not asked about
again elsewhere. Grants with no flag come from a server that predates it, where
every writer could clean, and still allow it.

The server and the nodes can be upgraded in either order, but the rule holds
only once both are: an older node ignores the flag, and a node cannot refuse
what an older server does not tell it. Upgrade every node of a mesh, because a
clean accepted by one is replicated to all of them. Hosted Tuist sends
`"clean": false` for CI tokens from 4 January 2027 at 08:00 UTC.

A refusal about one target says nothing about the next, and is held against
that target alone. A refusal about the credential itself — a 401, where the
server says the token is invalid or expired — voids every entry the credential
has at once, so the other projects it covered stop being served immediately.

A credential presented past its own expiry is refused without asking: the
server validates `exp` too and would only answer inactive. That refusal holds
off for the same minute of leeway the verifier allows, so the two cannot
disagree about a credential in its last seconds.

Every level is served for **10 minutes** and then revalidated against the
server, whatever the credential is. That is how long a revocation, a
deactivated user, or a narrowed grant can go unnoticed here. A credential
carrying an `exp` is bounded by it as well — an entry never outlives the
credential's own expiry, and never 25 minutes either — but carrying one is not
a reason to skip revalidation: expiry says when a credential runs out, not
whether it has been withdrawn. The `exp` is read without verifying the
signature, which is safe because it is only read off a credential the server
has just confirmed; a forged one would not have been.

Revalidation is what keeps a control-plane blip off the serving path. A server
that answers is taken at its word either way: its answer replaces the entry,
grant or refusal. A server that does **not** answer knows nothing new about the
credential, so a level that covers the request keeps serving it, up to 25
minutes from the answer that established it and no further — nothing is
written while the server is out of reach, so an outage can never extend its
own cover. A node holding nothing that covers the request still fails closed,
and a credential the server just failed to answer for is left alone for a few
seconds before any request dials again, so an outage costs one probe per
credential per backoff window rather than one per cold target.

Exactly one request asks the server a given question — one credential, one
target — at a time. Concurrent requests for the same question wait for its
answer, so a build starting a hundred requests at once makes one call rather
than a hundred, and a request whose level still answers it is served from that
rather than queueing, so a server that black holes instead of refusing does
not park every request for as long as its timeouts allow. A second project is
a second question and costs its own call, once per revalidation window.

Answers taken from a held entry are counted as
`kura_auth_cache_total{cache="access",result="hit"}` and the ones worked out as
`result="miss"`, with `kura_auth_decisions_total{stage="decide",...}` carrying
what was answered (`allow`, `deny`, or `unavailable`) and how long it took.
Reuse during an outage is `result="stale"`, a trip back to the server for a
held entry is `result="revalidate"`, and an outage the node could not cover is
`kura_auth_decisions_total{stage="authenticate",result="unavailable"}`, logged
with the underlying transport or status error — that stage's other results are
`access` and `deny`.

Everything above is decided against the target a request resolves to, not the
fields it happens to carry, so the two forms below reach the same answer.

Requests carry their target as `tenant_id` and `namespace_id`, also read from
`account_handle` and `project_handle` in the query. A request naming no project
is asking about the account's own cache, which is a different thing from any
project within it: an account grant does not reach a project, and a project
grant does not reach the account. A request naming a tenant this node does not
serve is refused before anything else happens.

When the node cannot reach an answer it denies the request; there is no
configuration that makes it do otherwise.

### Bazel build timelines

With build insights enabled by `tuist bazel setup`, Kura forwards Bazel's JSON trace profile and action diagnostics to the Tuist server. Profiles supply all recorded intervals and native resource counters; the existing bounded invocation summary remains available for older builds. Delivery reads only authenticated project CAS artifacts under a background memory reservation. Profile files above 32 MiB compressed are rejected; individual diagnostic streams retain their first and last 16 KiB. The server stores normalized timelines and sanitized logs for 90 days.

REAPI module-cache clients may send `x-tuist-artifact-kind: module` to retain module usage attribution. Other clients remain attributed to `reapi`; the hint does not change authentication or CAS storage. CAS batch requests count once per batch, and already-present blob uploads do not add usage.

A `GetActionResult` carrying `x-tuist-lookup: presence` only reports whether the entry is still served. It does not extend the lifetime of the entry or of the blobs it references, so a client can check for evicted entries without keeping them alive. Other lookups extend lifetimes as before.

Planned legacy thin-storage moves use a destination-bound write bridge before
changing endpoints. It verifies on the destination every write acknowledged
since the bridge pinned the feed; records retained from before the pin are
best-effort cache content either replica may evict. Closing old connections
alone does not synchronize asynchronous replicas. See
[thin storage handoff](../infra/kura-controller/thin-migration.md) for protocol
bounds, pause behavior, safe preparation retry and qualification limits.
