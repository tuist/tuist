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
| `TUIST_OPERATOR_GRANT_ADDITIONAL_PUBLIC_KEYS` | Secret `tuist-tuist-server-overrides` | `tuist-staging` / `tuist-canary` / `tuist` |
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

- Issuer: `Tuist.Runners.CacheGrant`. It stamps `kid` on every grant (a
  switch until 2026-12-19, on everywhere since 2026-12-05). `runner_site/2`
  rejects a grant whose `kid` doesn't name the server's key, and accepts
  grants without one, which older servers minted.
- Verifier: `CacheSigningGrantVerifier` in `cli/TuistCacheEE`. It holds a list
  of `TrustedKey`s (algorithm, key ID, verify function) and an `Algorithm`
  enum, today only `EdDSA` with the one baked key.
- Released CLIs (before this change) check only `alg == "EdDSA"` and the
  signature, so they accept grants with or without `kid`.

### Hybrid ML-DSA-65 grants

A grant stays one compact EdDSA JWS, so every runner path that carries it
(dispatch, the cache-volume agents, the Linux and macOS job hooks) and every
released CLI keeps working. With `TUIST_CACHE_GRANT_MLDSA65_SEED` set, the
server adds two members to the protected header:

- `mldsa65_sig`: an ML-DSA-65 (FIPS 204) signature, base64url without
  padding, over the token's payload segment (the base64url ASCII exactly as
  the token carries it), with the context string `tuist-cache-grant`.
- `mldsa65_kid`: the RFC 7638 thumbprint of the ML-DSA key as an `AKP` JWK
  (draft-ietf-cose-dilithium): SHA-256 of
  `{"alg":"ML-DSA-65","kty":"AKP","pub":"<base64url public key>"}`,
  base64url.

The Ed25519 signature covers the header, and so the ML-DSA members; the
ML-DSA signature covers the claims. Released CLIs ignore the new members:
both verifiers TuistCacheEE has shipped (50d448a, and 370c5a9 from
2026-12-04) read only `alg`, `kid` and `crit` from the header, and the server
never sets `crit`. The proposed CLI verifier
change, for Marek Fort and Eduardo Nunes to review before any TuistCacheEE
branch changes:

1. Pin one ML-DSA-65 public key next to the Ed25519 one, verified with
   CryptoKit's `MLDSA65.PublicKey.isValidSignature(_:for:context:)`. That
   needs macOS 26, so it sits behind `#available(macOS 26, *)` while the CLI
   deploys to macOS 15. swift-crypto does not help: on Apple platforms it
   re-exports CryptoKit, and the repository pins 3.15.1, which predates its
   ML-DSA (4.0). Runner VMs run macOS 26 (Tahoe) or later, which is where
   grants are used.
2. After the Ed25519 check passes, if `mldsa65_sig` is present, require
   `mldsa65_kid` to name the pinned ML-DSA key and the signature to verify;
   otherwise reject the grant (fall back to the MAC). If it is absent, accept
   on Ed25519 alone, as it does on macOS before 26, which cannot check
   ML-DSA. That release is safe to ship before the server signs.
3. A later release requires `mldsa65_sig`, and on macOS before 26 rejects
   every grant (the MAC default, as on a developer machine). Only then does
   forging Ed25519 stop being enough, as with licenses. It ships once the
   server has signed every grant for longer than the oldest CLI runner jobs
   use.

Size: the members add about 4.5 KB. A grant is about 6.4 KB, under the 8 KiB
that `tuist-cache-volume`, the CLI (`ServerClientRunnerHeadersMiddleware`,
which sends it as `x-tuist-runner-grant` on every server request) and
`runner_site/2` accept, and under ingress-nginx's 8 KiB header line and
Bandit's 10,000-byte header limit. The margin is about 1.7 KB, so the claims
must stay small.

Switch: `TUIST_CACHE_GRANT_MLDSA65_SEED` (Base64 32-byte seed) in the
`tuist-tuist-server-overrides` Secret, so it turns on and off with a restart
and no deploy. Unset means Ed25519-only grants. A malformed seed or an
unloaded NIF drops only the ML-DSA members, with a warning, and never the
grant. Pedro generates the seed on a trusted machine and stores it in each
environment's 1Password vault; the public key goes into TuistCacheEE.

### Rollout

1. Done: the server and a CLI release with the new verifier shipped, and
   every grant carries `kid` (on everywhere since 2026-12-05; the switch was
   removed on 2026-12-19). Released CLIs ignore the header.
2. Done, dark: the server adds `mldsa65_sig` and `mldsa65_kid` when the seed
   is set. No environment sets it.
3. A CLI release with verifier step 2 above and the pinned ML-DSA key.
4. Set the seed in staging, check a runner job's grant verifies with a new
   CLI and still gives cache hits with an old one, then canary and
   production (each a canary or production elevation). Revert: delete the
   key from the Secret and restart.
5. A CLI release requires the ML-DSA signature (verifier step 3).

### Revert

Revert the commit that made `kid` the default: both old and new CLIs accept
grants with and without `kid`, and grants already handed out expire with the
job (7 hours).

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
