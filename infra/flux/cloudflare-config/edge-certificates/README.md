# Edge certificates (P-384 at Cloudflare)

Cloudflare's own certificates for the tuist.dev zone (Universal, Advanced, Total TLS) always have ECDSA P-256 or RSA-2048 leaves, and Google Trust Services' WE1 intermediate is P-256 too. A P-384 chain on the proxied hostnames therefore has to be a **custom certificate**, which the zone's Business plan includes (5 packs) and which Cloudflare serves ahead of its own certificates for the same hostnames. Cloudflare does not renew custom certificates, so this directory does:

1. cert-manager on the management cluster issues two Let's Encrypt certificates per environment through `issuer.yaml` (DNS-01): an ECDSA P-384 one, which Let's Encrypt signs from its P-384 intermediates (YE1/YE2, chain YE ← Root YE ← ISRG Root X2 ← ISRG Root X1), and an RSA-2048 one for clients that cannot do ECDSA. Both renew 30 days before their 90-day expiry.
2. A `CloudflareCustomCertificate` per certificate (cloudflare-operator) uploads the Secret with `bundle_method: force`, so Cloudflare serves exactly that chain, and re-uploads it after every renewal. Both land in one Cloudflare pack; Cloudflare picks the ECDSA one for clients that offer ECDSA and the RSA one for the rest. Cloudflare documents no fallback to Universal SSL for hostnames a custom certificate covers, so the RSA certificate is what keeps clients without ECDSA working; the rollout checks it explicitly.

Why: [ismywebsitepostquantum](https://ismywebsitepostquantum.vercel.app/tuist.dev) scores the weakest non-root certificate. P-256 anywhere in the chain gives 18/40 for certificates (78, B+); P-384 throughout gives 36/40 (96, A). This follows the NSA's interim CNSA guidance, but **P-384 is not post-quantum**: Shor's algorithm breaks it like P-256 and RSA. No CA issues post-quantum WebPKI certificates yet. Key exchange is already hybrid ML-KEM at Cloudflare.

## Prerequisites (people)

- The cloudflare-operator token (1Password `tuist-k8s-mgmt` → `cloudflare-operator`) needs **Zone DNS:Edit** (DNS-01) and **SSL and Certificates:Edit** (custom certificates) on tuist.dev, on top of its rule scopes. A separate DNS token is the alternative if the operator should not edit DNS.
- The cloudflare-operator chart with `CloudflareCustomCertificate` is published and running (Flux picks it up after merge).

## Rollout: staging, then canary, then production

Merging this directory changes nothing: `../kustomization.yaml` does not list it. Each step below is one commit, applied by Flux within 10 minutes.

1. **Issue (no Cloudflare change).** Add `edge-certificates/issuer.yaml` (first time only) and `edge-certificates/<env>.yaml` to `../kustomization.yaml`. Check:
   ```sh
   kubectl -n cloudflare-operator get certificates          # Ready=True
   kubectl get cloudflarecustomcertificates                 # read_only, proposedChanges "create ..."
   ```
2. **Serve.** Set both `edge-<env>-*` CRs to `mode: active`. Check the host (staging.tuist.dev, canary.tuist.dev, or tuist.dev):
   ```sh
   echo | openssl s_client -connect $HOST:443 -servername $HOST -sigalgs ECDSA+SHA256:ECDSA+SHA384 -showcerts 2>/dev/null | grep -E "s:|i:|NIST CURVE" ; # P-384 leaf, CN=YE1|YE2
   echo | openssl s_client -connect $HOST:443 -servername $HOST -sigalgs RSA-PSS+SHA256:RSA+SHA256 2>/dev/null | grep -E "s:|i:"  # RSA fallback, CN=YR1|YR2
   ```
   and rescan https://ismywebsitepostquantum.vercel.app/$HOST (expected 96, A).

`staging.yaml` and `canary.yaml` cover only their exact hostname, which outranks the zone's wildcard certificates, so they change nothing else. `production.yaml` covers `tuist.dev` and `*.tuist.dev`, which is every first-level proxied hostname in the zone (docs, handbook, status, the Pages and Workers hostnames). Deeper names such as `a.b.tuist.dev` keep Cloudflare's certificates. luft.work is a different zone and needs its own copy.

## Revert

Remove the environment's line from `../kustomization.yaml` (or revert the step's commit). Flux prunes the CRs, the operator deletes the custom certificates (retainOnDelete is false), and Cloudflare serves its Universal certificate again within seconds. If Cloudflare refuses to delete the pack's primary certificate while the other is present, the operator retries until both are gone. Setting `mode: read_only` instead stops renewals but leaves the uploaded certificate in place.

Break-glass without Git: delete the custom certificate in the dashboard (SSL/TLS → Edge Certificates) and set `paused: true` on the CR, or the operator uploads it again within five minutes.

## Watch

The uploaded certificate expires 90 days after issue. If renewal or upload stops, the CR's `Ready` condition turns false and `status.expiresOn` stops moving. Cloudflare will not accept an upload within 14 days of expiry, so a stalled renewal must be fixed or reverted before then.
