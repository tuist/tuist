# Kura wrapping-key custody, rotation and privileged access

## Status and boundaries

Each tenant share is wrapped by the `tuist_root` provider with an AES-256-GCM
root key. Root keys live in each environment's 1Password vault as item
`KURA_VOLUME_ROOT_KEYS`, field `value`, and reach the web server through
ExternalSecrets when `server.config.kuraVolumeRootKeys.enabled` is set. The value
is a comma-separated list of `<id>:<base64 32-byte key>` entries; the first wraps
new shares and every entry decrypts. Staging, canary and production enable root
sync. Missing or malformed roots fail closed.

The October 27, 2026 access review used only metadata. No root key, volume
passphrase, Secret value or backup object was retrieved. No production mutation
was performed. The staging identity could not create ValidatingAdmissionPolicies
or update ClusterRoles. Those objects required the normal deployment workflow.

## Staging admission rollout

The [chart-only deployment](https://github.com/tuist/tuist/actions/runs/40479579902)
completed successfully on October 27. Integration commit
`1457e5a1ef5365a8b26ca9af15be79b392dc9193` starts from staging's deployed
`130e8af72995f9e70dcf50fa3e52690eed5c1fdf`, preserving the newer KVM work.
Server/runtime/controller/CSI and other component images stayed pinned to their
previous values. The live CSI ClusterRole now has only read verbs on PVCs; the
new `kura` Role grants their updates/events.

A disposable **1 GiB diagnostic, unencrypted LVM** claim on Paris exercised the
real provisioner's node selection, PV creation, mount, write/sync/read, unstage
and deletion under the policies. The marker read back correctly and the PV was
reclaimed through normal CSI deletion. Pod/PVC/PV fixtures were removed. All
**12 existing Kura pods** retained their UID and readiness; CSI stayed **3/3
Ready**. No CSI authorization/capacity errors appeared in the checked ten-minute
log window. This confirms the normal provisioner lifecycle, not an
encrypted-data migration. Adversarial rejection cases and policy compilation
were verified on the disposable local API server; the human staging identity
cannot read admission-policy status directly. No privileged test role was
installed on staging.

## Rewrap, retirement and recovery

Root rotation does not change a tenant share, key version, share order, LUKS
passphrase or data encryption key. It requires no volume rewrite/restart. This
is different from rotating a compromised tenant share or LUKS keyslot; that
workflow is not delivered here.

1. Take a recoverable database backup and record its recovery point and the
   root identifiers it depends on. Verify the old root remains recoverable.
   Store only identifiers in the change record, never key material.
2. Prepend the new root to `KURA_VOLUME_ROOT_KEYS`, keeping every old root, and
   deploy. Wait until every web replica runs with the new configuration.
3. On the release, inspect `Tuist.Kura.VolumeKeys.Rotation.inventory/0`.
   It reports provider, wrapping identifier, active/retired state and counts.
4. Run a single batch pinned to the expected destination, initially with limit 1:

   ```elixir
   Tuist.Kura.VolumeKeys.Rotation.batch({"tuist_root", "<new-root-id>"}, limit: 1)
   ```

   Each operation unwraps, rewraps and verifies the same plaintext before
   committing. An atomic compare-and-swap refuses concurrent changes. The
   cryptographic work does not hold a database row lock.
5. Increase the bounded batch size (default 25, maximum 100), passing the
   returned `after_id` into the next call. Persist that non-secret cursor.
   A failure includes the last successful cursor; fix the cause and resume.
   A crash after commit can cause a repeated rewrap, which preserves the key.
   Include retired versions: old volumes still depend on them.
6. Verify inventory has zero references to the old root. Run inventory again
   after every replica has the new configuration, since UUID pagination alone
   does not catch concurrent inserts behind a cursor. Probe new volume creation
   and re-stage an existing disposable replica, preserving a healthy sibling.
   Check stored-object checksums, unchanged LUKS UUID and issuance version.
7. Remove the old root from the item, deploy, and restart **all** consumers of
   the shared server-config Secret (web, migration/processor workloads as
   applicable). Removing a Secret entry does not erase a running process's
   environment. Verify references/rollout completion without printing
   environments or keys.
8. Keep old roots in restricted offline recovery custody until every backup,
   snapshot, replica, rollback image and exported recovery bundle depending on
   them has expired or been replaced and a restore drill has passed. The observed
   database retention was 30 days, not evidence that all possible copies expire
   at 30 days. Never delete root history automatically from a zero live-row count.

For recovery, restore a selected backup into an isolated environment, restore
its matching roots, and verify a known volume's derived passphrase through an
actual re-stage/checksum probe. Never connect a restored database to production
controllers. A pre-rewrap backup still requires the old root. Losing a root and
its recoverable copies makes the volumes whose shares it wraps unrecoverable.
Already-open mappings continue through a key-service outage; new/re-staged
volumes fail closed. Removing a root does not revoke mounted plaintext.

## Future: external key custody

A root key is exportable: anyone who can read the 1Password item or the
server-config Secret holds it, and volume-key issuance is recorded only in the
server's own logs.
An external key service such as OpenBao Transit would add a non-exportable
root that never leaves the service, revocation by withdrawing the server's
decrypt permission, and an audit record for every unwrap.

Adopting one would require a highly available deployment spanning providers,
automatic unseal, durable audit delivery, encrypted off-cluster backups with a
tested restore, and an owner for its operation. Its storage must not live on
encrypted Kura volumes, which would create a circular boot dependency. It would
likely also cover `SECRET_KEYS/encryption` (`Tuist.Vault`). Stored shares
record their provider, so it would be a new `ShareProvider` and an entry in the
provider table, followed by the rewrap above with the new target. Revisit when a
customer or compliance requirement asks for audited, non-exportable key custody.

## CSI boundary and access review

**Claim/node binding (2026-11-01):** a compromised node plugin could previously
select an unassigned claim for its own node and pre-bind it. The plugin may now
only release a selection of its own node (Kura classes bind
`WaitForFirstConsumer`, so only the scheduler selects), and
`kura-csi-pv-claim-node` evaluates every claim labelled
`app.kubernetes.io/managed-by: kura-controller` in `kura` as a param: a PV may name
one only when its UID matches and the scheduler selected the caller's node. The
API server reads params through an informer, so a selection that just moved can
be observed a few seconds late; a claim without that label is not covered
(the controller's claim templates always carry it). Local kind 1.34 harness
only; not yet installed on a hosted cluster.

**Key-service transport (v2 deployed; v3 implemented, not yet deployed):** the
key service no longer trusts the TLS terminators on the public edge. Each fetch
mints a pod-bound token whose only audience is the SHA-256 of that request's
X25519 key, so a terminator replaying the token with its own key fails
TokenReview, and a replay with the original key yields only a response sealed
to the plugin. The response is additionally keyed by a static server X25519 key
that the plugin pins, and the AAD binds volume id and key version, so a
terminator cannot forge or relabel a passphrase. A terminator still sees
request metadata (volume ids, timing) and can deny service. A compromised node
plugin can still fetch keys for volumes pinned to its own node; that boundary
is unchanged. As of 2026-12-03 this v2 transport is live wherever the plugin
runs with a pinned key (staging, canary and production) and for sandboxd's
node data key on staging.

v2 is X25519 only, so traffic recorded today opens once X25519 does. The v3
transport adds a fresh ML-KEM-768 key per request, hashed into the token
audience with the X25519 key, and derives the sealing key from the ML-KEM
shared secret and both X25519 secrets, so recorded traffic stays secret unless
both break. A v3 client refuses a v3 answer without the ML-KEM ciphertext. The
server's ML-KEM encapsulation is pure Elixir and not constant time; its
secrets are single-use, and a leak of them leaves the transport as strong as
v2 (see `Tuist.Kura.VolumeKeys.MLKEM768`).

Enabling the transport per environment requires an operator, in order:
generate an X25519 keypair offline; store the base64 private key in the
environment vault as item `KURA_VOLUME_TRANSPORT_KEYS`, field `value`; set
`server.config.kuraVolumeTransportKeys.enabled` and deploy the server; then set
`kuraVolumesCSI.keyServicePublicKey` and explicitly upgrade the CSI digest.
Mounted volumes are unaffected by any step. To rotate, prepend the new private
key, deploy, re-pin the plugin, then remove the old key.

Moving an environment to v3 is a switch on the clients, flipped deliberately
at runtime; merging the code changes nothing, because the clients default to
v2 and the server accepts both. The switch is two optional ConfigMaps that no
chart renders, so a deploy never resets them and every revert is a kubectl
command: `kura-volumes-csi-key-transport` in `kura-volumes` (the CSI plugin
reads it through `envFrom` at start) and `sandboxd-key-transport` in
`tuist-sandboxes` (the data-key init container reads it on each Pod's next
start, never restarting a running sandbox). Each holds `KEY_TRANSPORT` (`v2`,
`v3-fallback` or `v3`; missing means `v2`, and a value a client does not know
keeps `v2` with an error log) and optionally `KEY_TRANSPORT_PERCENT` (0 to
100, nodes picked by a hash of their name). Never add either name to a
chart's `env`, which beats `envFrom`. Steps, each with its revert:

1. Deploy a server that accepts v3 (any ordinary deploy). Revert: roll the
   server back; no client asks for v3 yet.
2. Ship clients that know the switch, with no ConfigMap, so still on v2:
   dispatch the CSI image and upgrade its digest; sandboxd's data-key ships
   with ordinary deploys. Revert: the previous digest or deploy; nothing reads
   the switch yet.
3. Switch to `v3-fallback`:

   ```sh
   kubectl -n kura-volumes create configmap kura-volumes-csi-key-transport \
     --from-literal=KEY_TRANSPORT=v3-fallback   # optionally KEY_TRANSPORT_PERCENT=10
   kubectl -n kura-volumes rollout restart daemonset   # every CSI plugin DaemonSet
   kubectl -n tuist-sandboxes create configmap sandboxd-key-transport \
     --from-literal=KEY_TRANSPORT=v3-fallback
   ```

   Watch the server's `issued ... over v3` logs and the clients' `retrying
   over v2` warnings. Revert, taking effect as the plugin pods restart (one
   node at a time per DaemonSet, so about 36 pod restarts in production) and
   on each sandbox Pod's next start:

   ```sh
   kubectl -n kura-volumes patch configmap kura-volumes-csi-key-transport \
     --type merge -p '{"data":{"KEY_TRANSPORT":"v2"}}'
   kubectl -n kura-volumes rollout restart daemonset   # every CSI plugin DaemonSet
   kubectl -n tuist-sandboxes patch configmap sandboxd-key-transport \
     --type merge -p '{"data":{"KEY_TRANSPORT":"v2"}}'
   ```

   A server rollback past step 1 is also safe here: clients get 401 and
   repeat over v2.
4. Later, as its own change: patch `KEY_TRANSPORT` to `v3`, which removes that
   fallback (an active man in the middle can otherwise force v2 by answering
   401). From here the server cannot roll back past step 1: a server before
   v3 refuses every fetch, so no volume stages and no sandbox node opens its
   data until the server rolls forward or the switch is patched back to
   `v3-fallback` (and the plugin restarted). No key is lost either way; they
   stay in the database.
5. Only once every client in every environment runs `v3` (Kura CSI, Linux
   sandboxd, and the macOS tart-kubelet hosts, which still hard-code
   `v3-fallback`): stop accepting v2 on the server. The switch is
   `TUIST_KEY_TRANSPORT_REQUIRE_V3`, off by default and never a Helm value; it
   lives in the operator-owned `tuist-tuist-server-overrides` ConfigMap
   (`server/docs/signature-algorithms.md`, "Where the switches live"), per
   environment (`tuist-staging`, `tuist-canary`, `tuist`):

   ```sh
   kubectl -n tuist-staging patch configmap tuist-tuist-server-overrides \
     --type merge -p '{"data":{"TUIST_KEY_TRANSPORT_REQUIRE_V3":"1"}}'
   kubectl -n tuist-staging rollout restart deploy/tuist-tuist-server
   ```

   Before flipping, the server's `issued ... over v2` logs must be gone. After,
   both endpoints answer an authenticated v2 request with 400
   `v2_transport_refused` and log a `refused a v2 key request for <volume/node>`
   warning naming who still sends v2. It is deliberately not 401: `v3-fallback`
   clients repeat over v2 only on 401, and treat any other 4xx as permanent, so
   a straggler fails loudly instead of looping. Revert: patch the value to `0`
   (or delete the key) and restart the server again; v2 is accepted as the
   pods come back.

Cleanup later, once step 5 ships everywhere: remove the v2 and `v3-fallback`
paths from both clients, the `envFrom` entries and both ConfigMaps.

RBAC still lets the distributed provisioner manage cluster-scoped PVs, which
cannot be namespace-scoped. Five fail-closed ValidatingAdmissionPolicies (the claim/node policy above and four below) add
field/node restrictions for its exact ServiceAccount:

- PV create/update/delete must reference a Kura claim and the caller's bound
  node. The PV name must match its claim UID, driver and volume handle. Existing
  PV specifications cannot change; finalizer updates remain possible.
- PVC updates are restricted to namespace `kura`, immutable specification and
  ownership fields, and selecting/releasing only the caller's own node.
- Node-status updates can modify only `tuist.dev/kura-disk` capacity on the
  caller's node. CPU/memory, readiness and other status/metadata remain unchanged.
- TokenRequests must be bound to the caller's own pod (name and UID from its
  token), carry exactly one `kura-volume-keys.tuist.dev/v2/<sha256>` audience
  and expire within ten minutes. A namespaced Role grants `create` on only the
  plugin's own `serviceaccounts/token`.

PVC write/event permissions now live in a `kura` Role; snapshot permissions are
removed. The driver retains cluster-wide informer reads needed by the upstream
provisioner. Policies and bindings are retained across rollbacks like the CSI
resources. Install and verify them before claiming the stronger boundary.
Kubernetes 1.34 is the exercised API version. Re-run tests after upgrading the
provisioner or Kubernetes NodeStatus schema.

A privileged node can still read mounted plaintext and identities on that node.
An administrator able to change admission, impersonate identities or deploy as
the web server remains trusted. This is not protection against cluster-admin.

Read-only live findings (staging and production, October 27):

- Both environment vaults list Marek and Pedro with item read/export/history and
  management access. Owners and Administrators groups can manage vault access.
  Both groups have the same two active people; Administrators also lists one
  suspended member. Service-account/Connect access and historical exports were
  not established by this CLI review and need an administrative inventory.
- The current web server references `tuist-tuist-server-config-external-secrets`.
  Human default `view` bindings do not grant Secret read. Staging's standing
  write group and production's elevated write group bind `edit`, which does.
- Many platform identities have namespace-wide or cluster-wide Secret reads:
  ingress, cert-manager, monitoring, external-secrets, CAPI and node identities,
  among others. Root custody is therefore broader than vault membership alone;
  see [Future: external key custody](#future-external-key-custody). Do not
  revoke unrelated controller permissions without testing those controllers'
  dependencies. Kubernetes data-at-rest encryption was not
  established by this RBAC review.
- Barman ObjectStores use HTTPS Tigris endpoints, separate staging/production
  backup buckets and 30-day retention. Both reported a successful October 27
  backup. Their configuration specifies gzip, not client-side backup encryption.
  Bucket encryption, IAM, object-lock/version retention and actual restore
  success were not verified through these Kubernetes objects. Wrapped tenant
  shares remain encrypted in database backups; backup compromise plus a
  root compromises their confidentiality.

## Reproducible local validation

The focused server tests cover root rewrap/retirement, old-record recovery,
context/identity binding, target pinning, concurrent-update refusal, retired
versions and bounded resumption.

```sh
cd server
mix test test/tuist/kura/volume_keys_test.exs \
  test/tuist_web/controllers/internal/kura_volume_keys_controller_test.exs \
  test/tuist/environment_test.exs
```

From the repository root, `ruby infra/kura-volumes-csi/security/helm_test.rb`
checks root and transport key sync, policy rendering, key-bound token minting
and namespaced CSI writes. For real admission evaluation:

```sh
kind create cluster --name kura-key-security --image kindest/node:v1.34.0 \
  --kubeconfig /tmp/kura-key-security.kubeconfig
KURA_SECURITY_KUBECONFIG=/tmp/kura-key-security.kubeconfig \
  ruby infra/kura-volumes-csi/security/admission_test.rb
kind delete cluster --name kura-key-security
```

The admission test deliberately grants its local fixture identity cluster-admin
so admission must independently reject attacks. It refuses other context names
and removes its temporary token file. Never install that test role on staging
or production.
