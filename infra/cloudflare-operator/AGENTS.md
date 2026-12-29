# cloudflare-operator

Kubernetes controller that reconciles CRDs under `cloudflare.tuist.dev`
against the Cloudflare API. It exists so zone-level Cloudflare
configuration lives in git and reaches production through a reviewed
PR, not through the Cloudflare dashboard.

**Scope today: `CloudflareRateLimit`, `CloudflareCustomRule`,
`CloudflareCacheRule`, `CloudflareRequestHeaderRule`,
`CloudflareBotManagement`, and `CloudflareCustomCertificate`.** Additional
custom resources, such as other zone settings, and Artificial Intelligence Crawl
Control, should remain separate kinds rather than overloading any
existing shape.

`CloudflareCacheRule` manages one Cache Rule (`set_cache_settings` in
the `http_request_cache_settings` phase) with the same adopt/create,
read_only and retain semantics as the other rule kinds. It models only
cache eligibility and edge/browser TTLs; adopting a rule replaces its
action parameters, so adopt only rules that set nothing else.

`CloudflareRequestHeaderRule` manages one request header Transform Rule
(`rewrite` in the `http_request_late_transform` phase) with the same
adopt/create, read_only and retain semantics. Each header is set to a static
value or to an expression's result, or removed; adopting a rule replaces its
action parameters.

`CloudflareBotManagement` is settings-shaped rather than
ruleset-shaped: a singleton per zone (identity is `spec.zoneId`, no
`ref`), reconciled against `/zones/{zoneId}/bot_management` with GET +
overlay + PUT. Fields are optional so a CR only manages what it sets;
Cloudflare-side fields the CR does not model (AI Crawl Control today)
round-trip verbatim.

`CloudflareCustomCertificate` uploads a `kubernetes.io/tls` Secret in the
operator's namespace (named in the chart's `customCertificateSecrets`, read
uncached with `get` only) as a zone custom certificate, and re-uploads it in
place when Cloudflare's reported expiry, hosts or bundle method differ, which
is how a cert-manager renewal reaches the edge. It refuses a leaf whose names
differ from `spec.hosts`, whose key does not match, or that expires within
Cloudflare's 14-day upload minimum. Without `adopt` it binds to the custom
certificate with the same hosts and key type (an ECDSA and an RSA certificate
share a pack), else creates one. `retainOnDelete` defaults to false here:
deleting the CR in `active` is the revert, handing the hostnames back to
Universal SSL. A CR in `read_only` deletes nothing in Cloudflare, so a revert
must not switch it to `read_only` first.
Its use is in `infra/flux/cloudflare-config/edge-certificates/README.md`.

`CloudflareBotManagement` deliberately does not expose `spec.retainOnDelete`. Deleting
a `CloudflareBotManagement` CR drops the finalizer and leaves zone
state untouched, always. Cloudflare has no reset-to-defaults endpoint
and the notional "defaults" are plan-tier-specific, so a delete
handler that tried to reset would be both underspecified and a big
blast radius; if the intent is to walk a value back, edit the CR
rather than delete it.

## Why an operator, not Terraform

Terraform requires a state backend (S3-style bucket + locking) and
turns every edit into a `terraform apply` pipeline. The tenant here
is a small team on a Kubernetes-heavy stack; the natural GitOps loop
is "desired state in git → reconciler in the cluster → API is actual
state," matching Kubernetes' own model. The operator uses stable
`Ref` identifiers Cloudflare stores on each rule so it can find and
update the same rule across reconciles with no client-side state.

## Safe-first-deploy design

The rule custom resource definitions are designed so the first deployment
against a live zone is provably zero-risk:

- **`spec.mode` defaults to `read_only`.** In read_only the operator
  computes the intended diff, logs it, mirrors it into
  `status.proposedChanges`, and never issues a Cloudflare write —
  including no ruleset creation and no rule delete on finalizer
  cleanup. Flip to `active` only after a zero-change reconcile has
  been observed.
- **`spec.paused` halts the loop entirely.** Break-glass without
  editing every other field.
- **Adoption vs create is explicit.** `spec.adopt.ruleId` binds the
  CR to an existing Cloudflare rule id (e.g. one created via the
  dashboard) and the operator merges only the fields the CR
  explicitly sets over that rule's live configuration —
  Cloudflare-stored fields the operator does not model are preserved
  verbatim. To create a brand-new rule the CR must have
  `spec.createNewRule: true` and no `spec.adopt`; the CRD schema
  enforces "one of the two must be set". This makes accidental
  duplicate rules structurally impossible.
- **`spec.retainOnDelete` defaults to `true`.** A `kubectl delete` on
  the CR drops the finalizer without deleting the Cloudflare rule.
  Flip to `false` for rules the operator itself created and that
  should follow the CR out of git.
- **`spec.zoneId` is CRD-level immutable** (CEL `x-kubernetes-validations`).
  Combined with `status.managedZoneId` (written on the first
  successful reconcile and used by the delete path), the operator
  cannot orphan a rule if someone tries to mutate the zone id.
- **`ratelimit.characteristics` must include `cf.colo.id`.** CRD-level
  CEL validation enforces this — Cloudflare's Advanced Rate
  Limiting requires it for correct per-datacenter counting.

## Reconciliation model

Each CR either:

- **Pins an existing rule** (`spec.adopt.ruleId` set). The operator
  finds the rule by id, merges CR-set fields over the live payload,
  and updates only when the merge would change something. First
  adoption of a matching dashboard rule is a no-op.
- **Manages a new rule** (`spec.adopt` unset, `spec.createNewRule:
  true`). The operator computes a stable ref from name + UID
  (`makeRef`, hex-encoded SHA-256 prefix, fits Cloudflare's
  `^[a-zA-Z0-9_]{1,32}$`) and creates/updates by ref.

Reconcile requeues every `--resync-interval` (5 min default), which
is also how quickly a dashboard edit gets corrected back to what git
says — provided the CR is in `active` mode.

## Deploying

The operator ships as a container image and a Helm chart at
`infra/helm/cloudflare-operator/`. It runs in the management cluster
(not per-workload cluster) because the resources it manages are
zone-global.

Flux installs the chart through
`infra/flux/mgmt/cloudflare-operator.yaml`, which points at the local
HelmRelease manifest under `infra/flux/cloudflare-operator/`. That release
selects versioned OCI charts published by `cloudflare-operator-image.yml`;
each chart contains the source commit image tag and immutable image digest.
No image-bump commits or Git write-back automation are needed. Publication
is main-only and follows image publication; PR validation has read-only
permissions and tests the packaged chart without credentials. Cloudflare
configuration lives under `infra/flux/cloudflare-config/` and is applied
by a separate Flux Kustomization that depends on `cloudflare-operator`,
so the custom resource definition and controller are ready before any
managed resource is applied. Imported resources start in `read_only` and
must report no proposed changes before a separate pull request switches
them to `active`.

The Cloudflare [application programming interface](https://developers.cloudflare.com/fundamentals/api/)
token lives in a Kubernetes Secret referenced by the chart. The token
needs `Zone:Read`, `Zone WAF:Edit`, `Cache Rules:Edit` (for
`CloudflareCacheRule`), `Transform Rules:Edit` (for
`CloudflareRequestHeaderRule`), `Zone Settings:Edit` (the `bot_management`
endpoint the `CloudflareBotManagement` reconciler PUTs to), where WAF means
[Web Application Firewall](https://www.cloudflare.com/learning/ddos/glossary/web-application-firewall-waf/),
scoped to the account and zone under management. `CloudflareCustomCertificate`
uses a separate token when `--cloudflare-certificates-token-path` is set
(chart `certificatesToken`, on in our Flux release): `Zone:Read`,
`SSL and Certificates:Edit`, and `DNS:Edit` for the edge certificates'
DNS-01 Issuer, which reads the same Secret. The file is read on every
call, so the Secret may be created or rotated while the operator runs,
and a missing token fails the call rather than falling back.

## Local development

Requires Go 1.25.

```
cd infra/cloudflare-operator
go build ./...
go test ./...
```

The reconcilers are tested with a scripted fake implementing the
narrow `RulesetAPI` interface, so tests don't need real Cloudflare
credentials.

## Related

- `server/lib/tuist_web/plugs/public_page_header_plug.ex` — sets the
  `x-tuist-public` response header the sample rate limit rule keys on.
- Hive spec #72 (GitOps and health monitoring for the workload
  clusters) — Flux installs this operator and applies its configuration
  to the management cluster.
