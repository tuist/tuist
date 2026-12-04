# Signature algorithm agility for offline verifiers

Two signed tokens are verified by code we can't update quickly: cache-signing
grants, verified by the released Tuist EE CLI, and operator project-access
grants, verified by Tuist servers. Both are Ed25519 (`EdDSA`) JWS today. This
document describes how their verifiers accept more than one key and algorithm,
so a later move to ML-DSA doesn't need a flag day. Air-gapped license files
follow the same idea with their own format; see the license runbook.

Origin installation receipts are out of scope: Cursor signs them, they expire
five minutes after issuance, and Cursor's JWKS chooses the key.

## The rules every verifier follows

- The header's `alg` must be on an explicit list the release knows. `none`,
  `HS256` and any unknown name are rejected before a key is consulted.
- A key carries its own algorithm, taken from its type, never from the token.
  A token can only choose among pinned keys of the algorithm its header names.
- `kid`, when present, is the RFC 7638 JWK thumbprint of the signing key and
  must name a pinned key. A token without `kid` (anything minted before the
  header was turned on) is tried against every pinned key of its algorithm.
- A `crit` header is rejected: these verifiers implement no extensions.

## Where the switches live

Every switch below must turn off without a deployment, and stay off through
the next one. So none of them is a Helm value. They live in objects the charts
reference with `optional: true` and never render, so a deploy neither creates
nor resets them:

| Switch | Object | Namespace (staging / canary / production) |
| --- | --- | --- |
| `TUIST_CACHE_GRANT_KEY_ID` | ConfigMap `tuist-tuist-server-overrides` | `tuist-staging` / `tuist-canary` / `tuist` |
| `TUIST_OPERATOR_GRANT_ADDITIONAL_PUBLIC_KEYS` | Secret `tuist-tuist-server-overrides` | same |
| `TUIST_OPERATOR_GRANT_ALGORITHMS` | ConfigMap `tuist-tuist-server-overrides` | same |
| `PROJECT_ACCESS_KEY_ID` | ConfigMap `tuist-ops-overrides` | `tuist-ops` (production only) |

`server.runtimeOverrides.enabled` (on in `values-managed-common.yaml`, off for
self-hosting) adds the server's references; tuist-ops always has its own. The
overrides come last in `envFrom`, but `env` beats all of `envFrom`, so never
also set one of these in `server.extraEnv`. A pod reads them at start, so
every change takes a rollout restart: about 40 s on staging, 30 s on canary,
2 minutes on production (7 pods, one at a time), and about a minute for
tuist-ops (one replica).

Cleanup later: once a switch is permanently on everywhere, move it into the
code's default or the chart, delete it from the overrides objects, and drop
`runtimeOverrides` when no switch is left.

## Cache-signing grants

- Issuer: `Tuist.Runners.CacheGrant`. With `TUIST_CACHE_GRANT_KEY_ID=1` it
  stamps `kid`; off by default. `runner_site/2` rejects a grant whose `kid`
  doesn't name the server's key, and accepts grants without one.
- Verifier: `CacheSigningGrantVerifier` in `cli/TuistCacheEE`. It holds a list
  of `TrustedKey`s (algorithm, key ID, verify function) and an `Algorithm`
  enum, today only `EdDSA` with the one baked key.
- Released CLIs (before this change) check only `alg == "EdDSA"` and the
  signature, so they accept grants with or without `kid`.

### Rollout

1. Ship the server and a CLI release with the new verifier. Nothing changes:
   grants carry no `kid` until the key below is set.
2. Per environment, staging, then canary, then production. Other switches
   share `tuist-tuist-server-overrides`, so patch it: `create … | apply`
   would record only this key as applied, and the next `apply` of another
   switch would drop it. Create the ConfigMap only if it doesn't exist yet.

   ```sh
   kubectl -n <ns> patch configmap tuist-tuist-server-overrides --type merge \
     -p '{"data":{"TUIST_CACHE_GRANT_KEY_ID":"1"}}' ||
     kubectl -n <ns> create configmap tuist-tuist-server-overrides \
       --from-literal=TUIST_CACHE_GRANT_KEY_ID=1
   kubectl -n <ns> rollout restart deploy/tuist-tuist-server
   ```

   Watch runner jobs for cache hits falling back to the machine MAC (a grant
   every CLI rejects makes cache volumes cold, not jobs fail).

   The key is on in every environment since 2026-12-05. Production had no
   overrides ConfigMap until then: it was created on 2026-12-05 holding only
   this key, so the next switch in production must patch it too.
3. ML-DSA, later: a CLI release adds the `ML-DSA-65` case and its pinned key
   next to the Ed25519 one. Once enough runner images carry that CLI, the
   server signs with the ML-DSA key. Older CLIs reject those grants and fall
   back to the MAC, so this step waits on the runner image rollout, and it
   needs its own deploy-free switch for the signing key.

### Revert

```sh
kubectl -n <ns> patch configmap tuist-tuist-server-overrides --type merge \
  -p '{"data":{"TUIST_CACHE_GRANT_KEY_ID":"0"}}'
kubectl -n <ns> rollout restart deploy/tuist-tuist-server
```

New grants lose `kid` once the restart finishes. Grants already handed out
keep working on every CLI and expire with the job (7 hours). Reverting the
server code is safe at any step: both old and new CLIs accept grants without
`kid`.

## Operator project-access grants

- Issuer: `TuistOps.ProjectAccess.Token` in tuist-ops. With
  `PROJECT_ACCESS_KEY_ID=1` it stamps `kid`; off by default.
- Verifier: `TuistWeb.OperatorGrant.verify/1`. It trusts the pinned
  `TUIST_OPERATOR_GRANT_PUBLIC_KEY` (Helm values, unchanged) plus any PEM
  blocks in `TUIST_OPERATOR_GRANT_ADDITIONAL_PUBLIC_KEYS`, and the additional
  keys only count beside a pinned one. Blocks that don't parse or aren't
  Ed25519 are ignored. `TUIST_OPERATOR_GRANT_ALGORITHMS` (comma-separated)
  narrows the accepted algorithms; unset accepts every algorithm the release
  knows (`accepted_algorithms/0`), and a list of only unknown names accepts
  nothing.
- A server from before this change ignores the additional-keys variable, so
  setting it is harmless there (it would reject every grant if the second
  key went into `TUIST_OPERATOR_GRANT_PUBLIC_KEY` instead).

### Rollout

1. Ship the server release in every environment, and tuist-ops. Nothing
   changes: one key, no `kid`.
2. Turn on `kid`:

   ```sh
   kubectl -n tuist-ops create configmap tuist-ops-overrides \
     --from-literal=PROJECT_ACCESS_KEY_ID=1 --dry-run=client -o yaml | kubectl -n tuist-ops apply -f -
   kubectl -n tuist-ops rollout restart deploy/tuist-ops
   ```

   Every server, old or new, accepts grants with `kid`.
3. Key or algorithm rollover: put the successor's public PEM in each
   environment's `tuist-tuist-server-overrides` Secret under
   `TUIST_OPERATOR_GRANT_ADDITIONAL_PUBLIC_KEYS` and restart the server. Then
   switch the tuist-ops signing key. Later, once the successor is the pinned
   key in values, delete the variable.

### Revert

- `kid`: patch `PROJECT_ACCESS_KEY_ID` to `0` in `tuist-ops-overrides` (or
  delete the ConfigMap) and `kubectl -n tuist-ops rollout restart
  deploy/tuist-ops`. Servers accept grants either way, so this is never urgent.
- Successor key: switch the tuist-ops signing key back first, then remove the
  variable from the server Secret and restart. Removing it while tuist-ops
  still signs with the successor rejects every grant until both match.
- Server code: rolling back needs no preparation, because the additional keys
  live in a variable older releases ignore.

### Revert rehearsal

On k3s v1.33 in an orb (2026-12-04), with Deployments carrying the exact
`envFrom` the production overlays render, two replicas each, and Helm
upgrades between steps standing in for deploys:

| Step | Result | Time to effect |
| --- | --- | --- |
| Ship dark (helm install) | no switch in any pod | n/a |
| Create the overrides, no restart | running pods unchanged | n/a |
| Rollout restart | new pods have all three switches | 2.5 s |
| Next deploy (helm upgrade) | objects kept, switches still on | n/a |
| Delete the overrides and restart | switches gone | 2.5 s |
| Next deploy | still off | n/a |
| Patch the value to `0` and restart | pods read `0`, which is off | 2.7 s |

Production timing is the rollout restart itself, measured from the live
Deployments' last rollouts (see the table above).

## Simulation

Run in an orb and on a Tuist macOS sandbox on 2026-12-04, with throwaway keys.
Cache grants were minted by the real `CacheGrant.mint/2` and checked by the
released verifier (TuistCacheEE `98fb50f`) and the new one, compiled together.
Operator grants were minted by the real `Token.mint/1` and checked by
`TuistWeb.OperatorGrant` from `main` (loaded under another name) and from this
change.

| Cache grant | Released CLI | New CLI |
| --- | --- | --- |
| Server, `kid` off | accept | accept |
| Server, `kid` on | accept | accept |
| Unpinned key, with or without the pinned key's `kid` | reject | reject |
| Pinned key, another key's `kid` | accept | reject |
| `alg: none`; `HS256` keyed with the public key | reject | reject |
| `alg: ML-DSA-65` over an Ed25519 signature | reject | reject |
| `crit` header, valid signature | accept | reject |

| Operator grant | `main` | New | New, two keys | New, two keys, algorithms `ML-DSA-65` |
| --- | --- | --- | --- | --- |
| ops, `kid` off | accept | accept | accept | reject |
| ops, `kid` on | accept | accept | accept | reject |
| ops, successor key | reject | reject | accept | reject |
| Unpinned key; successor key with the current key's `kid` | reject | reject | reject | reject |
| `alg: none`; `HS256` keyed with the public key PEM; `ML-DSA-65` label | reject | reject | reject | reject |
| `crit` header, valid signature | accept | reject | reject | reject |

The old verifiers' accepts are signed by the pinned key, so they are not
forgeries. `main` given two PEM blocks in `TUIST_OPERATOR_GRANT_PUBLIC_KEY`
rejected every grant, which is why the successor key has its own variable.
