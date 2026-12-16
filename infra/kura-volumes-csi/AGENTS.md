# kura-volumes-csi

The opt-in `thin-luks-xfs-v1` implementation is described in
[thin/design.md](thin/design.md), with the concrete API and rollout contract in
[thin/interface.md](thin/interface.md). It reserves complete virtual ceilings;
physical overcommit and floor-only scheduling are blocked. Legacy thick/file
paths remain supported. See [thin/AGENTS.md](thin/AGENTS.md) for qualification.
Do not present historical thick or shared-XFS results as thin validation.

CSI driver `kura-volumes.tuist.dev` behind the `kura-encrypted-nvme`
StorageClass and the plain-XFS `kura-lvm-nvme` class. Encrypted PVCs get their own LUKS2 container, backed by a
logical volume in the node's `--volume-group` when the node has one, and
otherwise by a preallocated file on the node's `/data` filesystem. The passphrase lives
only on the Tuist server and is fetched on every stage, so a volume can only
be opened by its node while the server agrees.

It runs only as a node DaemonSet. Identity, Controller and Node services share
one binary and one unix socket. `csi-provisioner` runs as a sidecar in
distributed mode (`--node-deployment=true`, `--strict-topology`), so
CreateVolume and DeleteVolume run on the node that owns the volume.

## Contract

- Driver name `kura-volumes.tuist.dev`; topology key
  `topology.kura-volumes.tuist.dev/node`, value = node name (`--node-id`).
- Access: mount only (no block), `SINGLE_NODE_*` modes, fs type empty or
  `xfs`. Controller capability `CREATE_DELETE_VOLUME`; node capabilities
  `STAGE_UNSTAGE_VOLUME`, `GET_VOLUME_STATS`. No expansion.
- Volume id = PV name, validated against `^pvc-<uuid>$` before any path is
  built.
- State dir (`--state-dir`, default `/data/kura-volumes`, must be canonical):
  - `<id>.img`: backing file (file backing only), 0600, fully reserved with
    `fallocate`; capacity is `required_bytes` rounded up to 1 MiB.
    CreateVolume keeps `--reserve-bytes` (default 20 GiB) free on the
    filesystem.
  - `<id>.unformatted`: exists from CreateVolume until the first successful
    `mkfs.xfs`.
  - `<id>.key-version`: decimal key version the volume was formatted under
    (0600, written via `<id>.key-version.new` + rename, fsynced). Written
    before `luksFormat`; every reopen asks the server for exactly this
    version.
  - `<id>.lock`: per-volume `flock`, held for every RPC on the volume.
  - `.thin-pool.lock`: on thin nodes, taken before the volume lock by create,
    delete, grant, reclaim and observation. Node stage/publish RPCs skip it so
    a slow key fetch never stalls the pool; never take it after a volume lock.
  - `<id>.img.new`: in-flight CreateVolume; renamed to `.img` after the marker
    is written.
- Device chain: `losetup --direct-io=on` loop, dm-crypt mapping `kura-<id>`
  (no discards; default workqueues, which keep throughput at the loop
  device's level where the inline `--perf-no_*_workqueue` modes cost 70%), XFS
  mounted `nodev,nosuid,noatime` at the staging path and bind mounted into
  pods. On an LV the dm-crypt mapping sits on the LV instead of a loop device.
- LUKS2: `aes-xts-plain64`, 512-bit key, PBKDF2 with 1000 iterations (the
  passphrase is already a uniformly random 32 bytes).

## Backing

- LVM (`--volume-group`, the chart's `kura-volumes`): LV `<vg>/<id>`, created
  by `lvcreate --wipesignatures y --zero y` after the unformatted marker is
  written, sized to the request rounded up to whole extents (an existing LV
  only has to hold the request). The volume group is Kura's alone, so no
  reserve is kept. Stage runs `lvchange --activate y` and `vgmknodes`, since
  nothing guarantees the device node after a reboot. Every LVM command passes
  `--config` disabling udev sync, the devices file and metadata backups; the
  DaemonSet shares `/run/lock/lvm` with the host. On staging (EPYC 7232P,
  same partition) a synced 16 KiB write took 3.4 ms on LVM against 3.3 ms on
  plain XFS and 6.9 ms on a loop file, whose inner journal flush also forces
  the outer filesystem's.
- File, on a node without the volume group: `<id>.img` in the state dir. The
  marker, key-version and lock files live in the state dir for both.
- A volume keeps the backing it was created with. Lookup checks for the LV
  first, then the file, so a node that gains the volume group serves both.

## Key fetch

The fetch is authenticated end to end, independent of TLS terminators on the
path. Per request the plugin generates an X25519 key, mints a ServiceAccount
token for its own pod (TokenRequest from `POD_*`/`SERVICE_ACCOUNT_NAME`, 600 s)
with the single audience `kura-volume-keys.tuist.dev/v2/<hex SHA-256 of the
public key>`, and sends `POST <--key-service-url>/_internal/kura/volume-keys`
with `{"volume_id", "public_key", "server_public_key", "key_version"}`.
`server_public_key` is the pinned `KEY_SERVICE_PUBLIC_KEY`; `key_version` is
omitted when the volume has no recorded version yet (the server then uses the
account's active key). The server answers `{"key_version",
"ephemeral_public_key", "nonce", "ciphertext"}`. The client derives
`HKDF-SHA256(X25519(eph) || X25519(static), salt = server_eph_pub ||
client_pub || server_static_pub, info = "kura-volume-key-transport/v2", 32)`
and opens AES-256-GCM with AAD = volume id || 0x00 || decimal key version; the
plaintext is the 32-byte LUKS passphrase. The controller docs in
`TuistWeb.Internal.KuraVolumeKeysController` are the wire contract.

`KEY_TRANSPORT` switches to the hybrid v3 transport, for a share of nodes with
`KEY_TRANSPORT_PERCENT`. Both come only through `envFrom` from the optional
`kura-volumes-csi-key-transport` ConfigMap in `kura-volumes`, which no chart
renders, so a deploy never resets them; never add them to the chart's `env`,
which would beat `envFrom`. The plugin reads them at start. In v3 the request
adds a fresh ML-KEM-768 `mlkem_public_key`, the audience hashes `public_key ||
mlkem_public_key`, the response adds `mlkem_ciphertext`, and the key becomes
`HKDF-SHA256(mlkem_shared || X25519(eph) || X25519(static), salt = the v2 salt
|| mlkem_public_key || mlkem_ciphertext, info =
"kura-volume-key-transport/v3", 32)`. Unset or `v2` is the protocol above.
`v3-fallback` repeats a fetch over v2 when the server answers 401, as one that
predates v3 does, so a server rollback does not stop stages; `v3` never falls
back and refuses a v3 answer without `mlkem_ciphertext`. A value the plugin
does not know keeps v2. `security/key-management.md` has the rollout and
revert order.

Without a pinned key, or without its pod identity, the plugin still unstages
and deletes but every fetch fails. 5xx, throttled TokenRequests and network
errors are retried and surface as `Unavailable`; 401/403 (after the
`v3-fallback` retry over v2) and refused
TokenRequests become `PermissionDenied`, 404 `NotFound`. A response that does
not open, lacks a positive `key_version` or differs from the requested version
is an `Internal` error.

## Deletion

DeleteVolume refuses (`FailedPrecondition`) while a loop device or the
mapping is still active. An LV gets the same erase and 32 MiB wipe and is then
`lvremove`d. Otherwise it runs `cryptsetup erase`, zeroes the
first 32 MiB of the file (header, backup header and keyslots), fsyncs, then
removes the file, marker, key-version file and lock. Without a header the
remaining ciphertext is unrecoverable even with the server key. A volume this
node does not have deletes successfully.

## Invariants

- Never format a device that is neither LUKS2 nor marked unformatted.
- Never guess a key version: a malformed or non-regular key-version file is
  `FailedPrecondition`. A LUKS volume with no key-version file is opened with
  the active key, and that version is recorded only after the open succeeds.
- The passphrase reaches cryptsetup on stdin only; it is never in argv, on
  disk or in logs, and the buffer is zeroed after use.
- Loop and dm devices do not survive a reboot; kubelet's re-stage rebuilds
  them and fetches the key again. There is no other recovery path.
- Mounts are verified through `/proc/self/mountinfo` (mapper path or device
  number); a foreign mount at a staging or target path is an error.

## Testing

```bash
cd infra/kura-volumes-csi
go test ./...
go vet ./...
```

Host commands and the mount table sit behind `Runner`, `MountTable` and
`Host`; the driver tests assert exact command sequences with fakes. The key
client test seals with an independent server-side implementation against an
`httptest` TLS server.

## Plain LVM and scheduling

`kura-lvm-nvme` selects `encryption: none`, which requires the VG and refuses
LUKS headers; the encrypted class retains its existing immutable parameters.
The driver advertises `tuist.dev/kura-disk` as VG size minus non-Kura LVs,
including the `data` LV (80 GiB on rented hosts converted from 2026-11-09,
128 GiB on earlier ones and rack hosts). It advertises total reservable capacity, not
free extents: kube-scheduler subtracts pod reservations. The server additionally
accounts for retained volumes. The driver removes capacity on nodes without the
VG and does not silently use files for plain volumes. Prepare replacement LVM
capacity before regional enrollment. Retain CSI and LVM-aware admission across
rollback; disabling enrollment is not a safe rollback onto the smaller `/data`.

## Staged encrypted migration and racks

CreateVolume returns `backing: lvm` or `backing: file` for both fresh allocations
and idempotent retries. The controller uses this immutable PV context to migrate
old file claims even when their encrypted StorageClass is unchanged. Old PVs
without this evidence are conservatively rebuilt once after LVM enrollment.
Deploy the new driver before enrolling any region.

Enrollment changes the desired layout; the controller's source-node gate paces
legacy migration. Cordon one source and set `tuist.dev/kura-lvm-migrate=true`
only after checking sufficient compatible spare capacity for its claims. Do not
select multiple nodes or use ordinary node evacuation to bypass this gate.
Unselected instances keep reconciling, but their templates keep the old claim
class, size and disk request so ordinary restarts still fit legacy nodes. If an instance has legacy claims across different hosts, the
shared-template transition holds until a separate placement/recovery plan is
completed; do not treat that topology as a qualified automatic migration.
Wait for its volumes to be reclaimed and replacements to finish backfill before
reinstalling it. The verified rebuilt node supplies capacity for the next move;
this does not require duplicating an entire multi-node fleet. A single-host
region still needs another host to remain available during conversion, and a
single-copy instance needs its standby before any destructive migration.

Both node plugins live in `infra/helm/rack-nodes`, outside the waited main
release: the rack plugin on explicitly configured `kuraVolumesCSI.rackPools` and
the rented plugin on the other cache pools. Its regression render checks the
shared host/key contract, pool helper parity and disjoint pool ownership. `go test ./...` requires Helm for this check. LVM-enrolled regions
now encrypt by default; plain CSI remains available for diagnostics. Rack fresh
installation uses curtin LVM; old hosts need a planned migration/reinstall.

Keep the reusable [rollout probe](cmd/rollout-probe/AGENTS.md) under `cmd/`;
generated run output belongs outside the source tree.
The [bounded cache benchmark](cmd/cache-bench/AGENTS.md) measures authenticated
request latency and eviction churn on disposable fixtures; it is a mutating
load test, not a production health probe.

## Key custody and admission

[Security runbook and tests](security/AGENTS.md) cover root-key custody, resumable
rewrap and recovery. The main chart owns four retained fail-closed
admission policies restricting the shared CSI identity to its token-bound node,
immutable PV/PVC ownership, its own disk-capacity field and short-lived
key-service tokens bound to its own pod. PVC writes/events
are namespaced to `kura`. Cluster administrators and privileged host access
remain trusted.

Thin mappings additionally enable discard and `--perf-submit_from_crypt_cpus`;
legacy mappings keep their existing settings. Fresh thin pools use 512 KiB
chunks. These are measured candidates, not permission to enable overcommit;
retain the physical allocation and safety gates in `thin/validation.md`.

The runtime image must include `thin-provisioning-tools`; LVM otherwise warns
and skips `thin_check` on activation. The Docker build verifies the installed
checker and pool preparation refuses to mutate a VG without it.

On thin nodes the plugin serves `kura_volumes_thin_pool_*` gauges (data and
metadata used/size bytes, `read_only`, `out_of_data_space`, `healthy`,
`last_observation_timestamp_seconds`, and the admission figures
`usable_bytes`, `committed_bytes`, `unattributed_mapped_bytes` and
`available_commitment_bytes`) on `METRICS_ADDRESS` (`:9809` in the
chart). They are recorded from the advertiser's pool observations, never by a
scrape running LVM, and carry only `node`, `vg` and `pool`. A failed
observation removes the usage series. Alerts are in
`infra/helm/k8s-monitoring/kura-thin-pool-alert-rules.json`. Do not treat VM
qualification with host-installed tooling as proof that the packaged image has
those tools. Never run offline metadata checks against a live metadata device.

`tuist.dev/kura-disk` advertises `usable_bytes` only. The scheduler subtracts
pod requests from it, while CreateVolume refuses against `committed_bytes`,
which also counts volumes no pod requests and unattributed mappings; the
server's capacity admission counts the former per node. Do not subtract either
from the advertised value: kubelet re-admits resident pods against it after a
restart, and a pod whose template reserves a larger sibling's volume can
request more than its own volume commits, so a lowered value can reject a
serving pod. Compare `committed_bytes` with the node's pod requests instead.

- Borrowed child volumes (`internal/driver/borrowed.go`) are experimental and build only with `-tags kuraborrowed`; `borrowed_disabled.go` is the shipping behaviour and refuses them. Keep new borrowed code behind the tag and keep shared record types in `borrowed_shared.go`.
