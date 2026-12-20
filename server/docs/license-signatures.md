# Air-gapped license signatures

Self-hosted servers verify air-gapped license files offline for the whole
life of the license. Atlas (`Atlas.Licenses.Issuer`) signs them and
`Tuist.License` verifies them. A file is base64 JSON whose signatures all
cover `"license/" <> enc`:

| `alg` | Signatures | Pre-hybrid servers | Hybrid-aware servers |
| --- | --- | --- | --- |
| `base64+ed25519` | `sig` (Ed25519) | accept | accept, unless `TUIST_LICENSE_ALGORITHMS` excludes it |
| `base64+ed25519+mldsa65` | `sig` and `mldsa65_sig` (ML-DSA-65) | accept: they ignore `alg` and `mldsa65_sig` and verify `sig` | accept only if both verify |

Hybrid-aware servers trust only the ML-DSA-65 key pinned in
`server/priv/license/atlas_mldsa65_verify_key.hex`; no setting adds another.
Release builds trust only the pinned Atlas and Keygen Ed25519 keys;
`TUIST_LICENSE_VERIFY_KEY` adds one in dev and test builds only.

## What turns hybrid issuance on

Merging and deploying this code changes nothing: Atlas issues
`base64+ed25519` until `ATLAS_LICENSE_MLDSA65_SIGNING_SEED` is set. Two
settings control it:

- `ATLAS_LICENSE_MLDSA65_SIGNING_SEED`: the Base64 32-byte seed. Unset means
  Ed25519-only for everyone.
- `ATLAS_LICENSE_MLDSA65_SCOPE`: comma-separated license or account IDs that
  get hybrid files. `none` (or `off`) is the kill switch: every file is
  Ed25519-only and the seed is not even read, so it also works when the seed
  is broken. Unset or empty means every license once the seed is set.

Both come from 1Password through the `atlas-app` ExternalSecret, never from
the chart's `env:` (which would override them and which every deploy
resets). Atlas reads them at boot, so changing either is a 1Password edit,
an ExternalSecret sync and a restart, with no build or deploy, and a later
deploy keeps whatever 1Password holds.

The format is chosen when a file is checked out, and audits record it
(`license.air_gapped_checked_out`, metadata `algorithm`). A file already
handed to a customer never changes; they get the other format by checking out
again.

Atlas refuses the checkout, instead of issuing a file servers would reject,
when the seed is malformed or does not derive the key pinned in
`atlas/priv/licenses/mldsa65_verify_key.hex` (which must equal the server's
file). Licenses outside the scope keep checking out as Ed25519-only.

## Rollout

1. **Pin the production key.** Pedro, on a trusted machine, from `atlas/`:
   `mix atlas.licenses.mldsa65_key --generate /path/seed.b64`. It writes the
   public key to both pinned files and prints its SHA-256. Store the seed in
   1Password as `atlas-license-mldsa65-signing-key` (field `password`), then
   delete the file. Commit the two `.hex` files. Self-hosted production
   builds of the server (`TUIST_HOSTED` unset or 0: the public release
   images) fail while the server file is empty, so a public release cannot
   ship without a key. Managed builds (`TUIST_HOSTED=1`) never check it, so
   an empty key cannot block a managed deploy or revert. Done: the key has
   been pinned since 4 December 2026, and the build has no waiver.
2. **Release the server and deploy Atlas** with the seed still unset.
   Nothing changes for anyone.
3. **Ship the switch dark.** Create the 1Password item
   `atlas-license-mldsa65-scope` with `password` = `none`, then map both
   items under `externalSecrets.items` in
   `infra/helm/atlas/values-managed-production.yaml`
   (`ATLAS_LICENSE_MLDSA65_SIGNING_SEED: remoteRef:
   "atlas-license-mldsa65-signing-key/password"` and
   `ATLAS_LICENSE_MLDSA65_SCOPE: remoteRef:
   "atlas-license-mldsa65-scope/password"`) in their own push. Only add a
   mapping after its item exists; the ExternalSecret fails otherwise. With
   scope `none`, nothing changes.
4. **Pilot without a deploy.** Set the scope item to one internal or friendly
   license ID and apply it (below). Check its license out, confirm the audit
   says `base64+ed25519+mldsa65`, and have the customer load it. Any server
   version accepts it.
5. **Widen** the scope by adding IDs the same way, then set it to an empty
   value to sign every license.
6. **Later**, once every license in the field is hybrid and customers have
   upgraded, a server release drops `base64+ed25519` from the default
   accepted algorithms. Until then a forged Ed25519 signature is still
   enough. Operators can require the hybrid format earlier with
   `TUIST_LICENSE_ALGORITHMS=base64+ed25519+mldsa65`. The variable only
   narrows the release's default, so it cannot bring `base64+ed25519` back
   once a release drops it. The next section is the plan for that release.

Steps 1 to 5 are done: since 10 December 2026 at 13:21 UTC every checkout is
hybrid.

## Dropping Ed25519-only files

Dropping `base64+ed25519` refuses two kinds of file: Atlas files checked out
before 10 December 2026, and every Keygen-signed certificate (the
`data`-shaped files, verified with Keygen's key, `ed25519_verify_key/0`). Keygen cannot
sign ML-DSA, so a customer on a Keygen certificate needs an Atlas file. A
refused file fails the boot-time license check, so the upgraded server does
not start. Self-hosted operators upgrade on their own schedule, and nothing
can turn the old format back on for them, so this must not reach a customer
who still runs an old file.

**Warn first.** Every release since this section was written logs, at boot
and at each daily revalidation, that the license runs on an Ed25519-only file
(`The license file for license <id> has only an Ed25519 signature`), and that
a future release will refuse it. A refused file reports `Unsupported license
algorithm: this server does not accept license files with only an Ed25519
signature`, and both messages say to ask contact@tuist.dev for a new file.
Online keys (`TUIST_LICENSE` holding a `tuist_…` or Keygen key) are not files
and are unaffected.

**Measure.** Atlas audits each checkout as `license.air_gapped_checked_out`
with the `algorithm` in its metadata. With the Atlas MCP tools, compare
`list_licenses` (status `active`) against
`list_audit_activities(action: "license.air_gapped_checked_out")`. A license
is done once its latest checkout is `base64+ed25519+mldsa65` and the customer
has loaded that file (their server no longer logs the warning). A license
with no checkout at all either uses an online key or still runs a Keygen
certificate, so ask the customer which. On 20 December 2026, 2 of 13 active
licenses had a hybrid checkout (Tuist, and SumUp's checked out by Tuist), 8
last checked out an Ed25519-only file (Audi, Autodesk, Ebay, inDrive,
Kakaobank, Kaspi, Midas, Toss), and 3 had never checked one out (Hyperconnect,
Netflix, Trendyol). Renewals are the natural moment to reissue,
because a renewed expiry needs a new file anyway; several licenses expire
between 31 December 2026 and 31 January 2027.

**Then, in this order:**

1. **Atlas always signs hybrid.** Remove `ATLAS_LICENSE_MLDSA65_SCOPE`
   (`Atlas.Licenses.Config.mldsa65_scope/0` and `mldsa65_in_scope?/1` in the
   issuer) so every checkout is hybrid, and a checkout fails, rather than
   falling back to Ed25519-only, when the seed is unset or the NIF is not
   loaded. Then remove its `externalSecrets.items` mapping in
   `infra/helm/atlas/values-managed-production.yaml` and the 1Password item
   `atlas-license-mldsa65-scope`. This must ship before step 2: once servers
   refuse Ed25519-only files, the `none` kill switch would issue files they
   reject, so it stops being a safe revert. The revert after this step is
   redeploying the previous Atlas release.
2. **A server release drops the format.** Set `@default_algorithms` in
   `Tuist.License` to `[@hybrid_algorithm]`, remove the Keygen key from
   `ed25519_verify_keys/0` (it signs no hybrid file), remove the warning, and
   update the table at the top of this page. Call it out in the release notes
   as a breaking change for air-gapped installations. Turning this on is
   Pedro's decision, made only once every active air-gapped license is done.

Until step 2, an operator who wants it early sets
`TUIST_LICENSE_ALGORITHMS=base64+ed25519+mldsa65` and gets the same refusal.

## Applying a change, and the revert

Every step from 4 on, and the revert, is the same three commands, run by a
person with the 1Password vault the `onepassword` store reads and the
`atlas-production` kubeconfig. To revert, set the scope to `none`:

```sh
op item edit atlas-license-mldsa65-scope --vault <atlas vault> password=none
kubectl -n atlas-production annotate externalsecret atlas-app \
  force-sync="$(date +%s)" --overwrite
kubectl -n atlas-production rollout restart deployment/atlas
kubectl -n atlas-production rollout status deployment/atlas
```

It takes effect when the restarted pods are Ready (a few minutes; the
ExternalSecret alone refreshes only hourly, hence the forced sync). Until
then the old pods keep issuing the previous format, which every server
accepts. Prefer `none` to emptying or deleting the seed item: deleting a
mapped item makes the ExternalSecret fail, and an empty scope means every
license.

- **Stop issuing hybrid files:** scope `none` as above. New checkouts are
  Ed25519-only.
  Hybrid files already out keep working on every server: pre-hybrid servers
  only read `sig`, and hybrid-aware servers still pin the key. A customer can
  check out again in either format and gets the same license (same `enc`).
  The one exception is an operator who set
  `TUIST_LICENSE_ALGORITHMS=base64+ed25519+mldsa65`: an Ed25519-only
  reissue fails on that server, so give them a hybrid file or have them
  unset the variable.
- **ML-DSA NIF fails to load** (a broken image): neither the server nor
  Atlas fails to boot. `MLDSA.NIF` logs "The ML-DSA NIF failed to load" and
  `MLDSA.available?/0` turns false. The server then verifies hybrid files on
  their Ed25519 signature alone, with a warning, while it accepts
  `base64+ed25519`. Atlas refuses hybrid checkouts (`nif_not_loaded`), so set
  the scope to `none` until a fixed image ships.
- **Revert the server code:** servers that go back to a pre-hybrid release
  still accept both formats.
- **Seed leaked or lost:** stop issuance as above. Rotating means pinning a
  new key, shipping a server release, and reissuing. Servers trust one pinned
  ML-DSA key, so hybrid files signed by the old key stop verifying on
  releases that pin only the new one; a rotation release has to pin both.

`server/test/tuist/license_test.exs` and
`atlas/test/atlas/licenses/issuer_test.exs` cover each case above.
