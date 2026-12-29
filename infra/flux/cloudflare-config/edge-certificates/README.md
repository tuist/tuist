# Edge certificates (P-384 at Cloudflare)

Cloudflare's own certificates for the tuist.dev zone (Universal, Advanced, Total TLS) always have ECDSA P-256 or RSA-2048 leaves, and Google Trust Services' WE1 intermediate is P-256 too. A P-384 chain on the proxied hostnames therefore has to be a **custom certificate**, which the zone's Business plan includes (5 packs) and which Cloudflare serves ahead of its own certificates for the same hostnames. Cloudflare does not renew custom certificates, so this directory does:

1. cert-manager on the management cluster issues two Let's Encrypt certificates per environment through `issuer.yaml` (DNS-01): an ECDSA P-384 one, which Let's Encrypt signs from its P-384 intermediates (YE1/YE2, chain YE ← Root YE ← ISRG Root X2 ← ISRG Root X1), and an RSA-2048 one for clients that cannot do ECDSA. Both renew 30 days before their 90-day expiry.
2. A `CloudflareCustomCertificate` per certificate (cloudflare-operator) uploads the Secret with `bundle_method: force`, so Cloudflare serves exactly that chain, and re-uploads it after every renewal. Both land in one Cloudflare pack; Cloudflare picks the ECDSA one for clients that offer ECDSA and the RSA one for the rest. Cloudflare documents no fallback to Universal SSL for hostnames a custom certificate covers, so the RSA certificate is what keeps clients without ECDSA working; the rollout checks it explicitly.

Why: [ismywebsitepostquantum](https://ismywebsitepostquantum.vercel.app/tuist.dev) scores the weakest non-root certificate. P-256 anywhere in the chain gives 18/40 for certificates (78, B+); P-384 throughout gives 36/40 (96, A). This follows the NSA's interim CNSA guidance, but **P-384 is not post-quantum**: Shor's algorithm breaks it like P-256 and RSA. No CA issues post-quantum WebPKI certificates yet. Key exchange is already hybrid ML-KEM at Cloudflare.

## Prerequisites (people)

- A Cloudflare API token of its own, `cloudflare-operator-certificates`, with **Zone:Read**, **SSL and Certificates:Edit** (custom certificates) and **DNS:Edit** (the Issuer's DNS-01 challenges), on the tuist.dev zone only, stored in 1Password `tuist-k8s-mgmt` → `cloudflare-operator-certificates`, field `password`. The cloudflare-operator chart (`certificatesToken`) syncs it into the Secret `cloudflare-operator-certificates-token`; `CloudflareCustomCertificate` and `issuer.yaml` use only that Secret, and the WAF, cache and bot rules keep the `cloudflare-operator` token. Until the item exists, the ExternalSecret reports a sync error and nothing else changes. Check with `kubectl -n cloudflare-operator get externalsecret cloudflare-operator-certificates-token` (SecretSynced).
- The cloudflare-operator chart with `CloudflareCustomCertificate` is published and running (Flux picks it up after merge).

## Rollout: staging, then canary, then production

Merging this directory changes nothing: the `cloudflare-edge-certificates` Flux Kustomization (`infra/flux/mgmt/cloudflare-edge-certificates.yaml`) applies `kustomization.yaml` here, which lists no environment. That Kustomization is separate from `cloudflare-config` so the revert below can suspend it without freezing the other Cloudflare rules. Each step below is one commit, applied by Flux within 10 minutes.

1. **Issue (no Cloudflare change).** Add `issuer.yaml` (first time only) and `<env>.yaml` to `kustomization.yaml`. Check:
   ```sh
   kubectl -n cloudflare-operator get certificates          # Ready=True
   kubectl get cloudflarecustomcertificates                 # read_only, proposedChanges "create ..."
   ```
2. **Serve.** Set both `edge-<env>-*` CRs to `mode: active` in `<env>.yaml`. Check the host (staging.tuist.dev, canary.tuist.dev, or tuist.dev):
   ```sh
   echo | openssl s_client -connect $HOST:443 -servername $HOST -sigalgs ECDSA+SHA256:ECDSA+SHA384 -showcerts 2>/dev/null | grep -E "s:|i:|NIST CURVE" ; # P-384 leaf, CN=YE1|YE2
   echo | openssl s_client -connect $HOST:443 -servername $HOST -sigalgs RSA-PSS+SHA256:RSA+SHA256 2>/dev/null | grep -E "s:|i:"  # RSA fallback, CN=YR1|YR2
   ```
   and rescan https://ismywebsitepostquantum.vercel.app/$HOST (expected 96, A).

`staging.yaml` and `canary.yaml` cover only their exact hostname, which outranks the zone's wildcard certificates, so they change nothing else. `production.yaml` covers `tuist.dev` and `*.tuist.dev`, which is every first-level proxied hostname in the zone (docs, handbook, status, the Pages and Workers hostnames). Deeper names such as `a.b.tuist.dev` keep Cloudflare's certificates. luft.work is a different zone and needs its own copy.

## Revert (no deploy, no push)

On the management cluster, for the environment `<env>`:

```sh
kubectl -n flux-system patch kustomization cloudflare-edge-certificates --type=merge \
  --field-manager=flux-client-side-apply -p '{"spec":{"suspend":true}}'
kubectl delete cloudflarecustomcertificate edge-<env>-ecdsa edge-<env>-rsa
```

The delete returns once the operator has deleted both custom certificates in Cloudflare (its finalizer), and Cloudflare serves its Universal certificate again. Keep the CRs in `active` for this: an operator in `read_only` never writes to Cloudflare, so **patching to `read_only` before deleting leaves the custom certificate served**.

The suspend needs `--field-manager=flux-client-side-apply`. The parent `flux-system` Kustomization applies `infra/flux/mgmt/cloudflare-edge-certificates.yaml` on every Git sync (every push), and kustomize-controller's server-side apply removes the fields of any manager whose name starts with `kubectl`, so a plain `kubectl patch` suspend is undone by the next sync and Flux re-creates and re-uploads the certificates. Flux keeps the fields of `flux-client-side-apply`. Without any suspend, Flux re-creates the CRs as `active` on the child's next reconcile.

Then, in Git and without hurry, remove `<env>.yaml` from `kustomization.yaml` (or set it back to `read_only`). Before resuming, make the source fetch the commit with that change, or the resume re-applies the content you suspended to escape:

```sh
kubectl -n flux-system annotate gitrepository flux-system reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite
kubectl -n flux-system get gitrepository flux-system -o jsonpath='{.status.artifact.revision}{"\n"}'   # the commit with the change
kubectl -n flux-system patch kustomization cloudflare-edge-certificates --type=merge \
  --field-manager=flux-client-side-apply -p '{"spec":{"suspend":false}}'
```

Leaving the Kustomization suspended also stops every other environment's renewal uploads, so do not leave it suspended for more than a few weeks (an uploaded certificate expires 90 days after issue).

If the certificates token is missing or revoked, the delete waits: the CRs report `certificates token: ...` and their finalizer holds them, and nothing falls back to the rule token. Restore the token (the operator reads it on every call, no restart), or delete the custom certificates in the dashboard (SSL/TLS → Edge Certificates) and then release the CRs with `kubectl patch cloudflarecustomcertificate edge-<env>-ecdsa edge-<env>-rsa --type=merge -p '{"metadata":{"finalizers":null}}'`.

Rehearsed on k3s with kustomize-controller v1.9.5, a parent Kustomization applying `infra/flux/mgmt` as on the management cluster, and the operator against a fake Cloudflare API. A plain `kubectl patch` suspend was gone after the parent's first apply. With `flux-client-side-apply` it survived two parent applies. The delete removed both certificates, and nothing re-created them while suspended. Resuming re-created and uploaded them. With the certificates token file missing, the delete waited and the CRs reported it. Once the file appeared, the delete finished without a restart.

## Watch

The uploaded certificate expires 90 days after issue. If renewal or upload stops, the CR's `Ready` condition turns false and `status.expiresOn` stops moving. Cloudflare will not accept an upload within 14 days of expiry, so a stalled renewal must be fixed or reverted before then.
