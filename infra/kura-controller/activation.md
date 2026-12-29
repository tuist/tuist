# Cache activation from the first request

New CLIs recognize known hosted server URLs and derive `<account>.cache.tuist.dev`
locally, without a discovery request. Self-hosted clients call
`GET /api/cache/endpoint`, which returns one main URL (the first configured
endpoint), or null when none is configured. Self-hosted answers are cached in
process for at most 60 seconds. Neither path records demand, provisions storage,
or measures latency. The deprecated plural `/api/cache/endpoints` route retains
legacy behavior; there is no public demand endpoint.

## Routing and lifecycle

An optional `*.cache.tuist.dev` Route53 record sends names with no exact DNS
record to two shared, stateless activation pods behind the `nginx-grpc` ingress. The
pods use ordinary general-purpose workers, no PVCs, no Kubernetes credentials
and no per-account resource reservation. They ship in the controller image but
run as a separate Deployment. Existing exact account latency records retain
precedence and keep warm traffic on the regional gateways. This does not turn
DNS into an outage fallback: an existing unhealthy exact record still wins.

Both HTTP and gRPC routes use the same `nginx-grpc` ingress class and load
balancer. Its upstream keepalive setting suppresses the `Connection` header.
The main `nginx` class intentionally disables upstream keepalive for its HTTP
backends and sends `Connection: close`, which the gateway's HTTP/2 server
rejects before a gRPC request reaches activation. Do not use that class, split
the two protocols across load balancers, or enable ingress snippets as a workaround.

The gateway selects the control plane from the stable hostname's environment
suffix. Production, canary and staging share one DNS wildcard, so there is one
global owner. Cold activation consequently depends on that owner's ingress and
cluster even for the other environments; direct regional traffic does not.

For an actual cache request with an Authorization bearer credential, the gateway
calls `POST /_internal/kura/activate` on the selected control plane. That internal
protocol accepts ordinary and exchanged cache credentials, checks the account,
retained client-name validity and billing, records demand, and enqueues the
existing unique `ProvisionOnDemandWorker` immediately. The worker applies the
normal admission, placement and provisioning rules; it does not wait for the
minute reconciliation tick. Regional ready URLs come from the managed-instance
projection, not arbitrary custom endpoints. The bounded activation worker
continues after regional readiness to publish
stable DNS intent and refresh the controller readiness projection. It stops
when stable routing is ready or the original polling budget expires, leaving
the minute reconciler as a fallback. A regional URL becoming active alone is
not completion of cold activation. The gateway never returns those
URLs to clients and never redirects credentials or proxies back to itself.

The gateway remembers a 401 or 403 from that call for one minute per host and
credential digest, so a client that keeps sending a refused credential does not
cost the control plane a token check per request.

Activation waits at most 20 seconds, polling every two seconds. At most 128
activation waits and, independently, 128 proxy streams per pod can be admitted.
A stream releases its activation slot before forwarding, so long transfers cannot
prevent other accounts from starting provisioning. Upload bodies
remain unread during the wait, using transport backpressure. Once ready, the
original HTTP or HTTP/2 gRPC request streams to the regional node, which performs
its normal artifact-level authorization. The gateway never replays uploads.
Timeout returns HTTP 503 with `Retry-After: 2`, or gRPC `UNAVAILABLE`; overload
returns HTTP 429 or gRPC `RESOURCE_EXHAUSTED`. Slow provisioning is not guaranteed
to complete within one request. Streams have five-minute network deadlines.

A drain that nothing can cancel yet also blocks provisioning until archival,
which waits out the stable DNS barrier. While an instance drains for never having
stored anything, the control plane answers reads with 404 (gRPC `NOT_FOUND`), a
cache miss, so the gateway stops polling. The gateway marks cache writes with
`X-Tuist-Cache-Activation-Write: 1`. A write cancels that drain and waits like
a cold start. Once teardown has begun, every request gets the 404.

Only pre-forwarding 429/503 responses carry `X-Tuist-Cache-Activation: pending`.
The Swift cache client can retry those responses with a re-iterable upload body,
honoring `Retry-After` and its bounded retry policy. Single-pass uploads,
ordinary upload errors and proxy transport failures are not replayed through
this exception. The gateway strips the marker from upstream responses.
The Bazel capability probe allows 30 seconds per attempt and up to four attempts
for `UNAVAILABLE`/`RESOURCE_EXHAUSTED`; authorization failures and deadlines stop
immediately. Self-hosted discovery does not activate capacity.

Billing refusals return HTTP 402 with the regional API's `application/json`
`{"message": "..."}` body so existing generated clients can decode them.
For gRPC, activation preserves the regional cache's `PERMISSION_DENIED` status
with `tuist-refusal-reason: payment_required`
metadata and an actionable message. Older clients that do not recognize the
metadata still stop; billing-aware clients surface it without matching message
text. Do not switch billing refusals to `RESOURCE_EXHAUSTED` without negotiating
support: existing clients retry that status as transient capacity pressure.
Neither billing nor authorization refusals carry `Retry-After` or the pending
activation marker. The gateway advertises support with
`X-Tuist-Cache-Activation-Billing: 1` on its internal activation request. The
server returns billing 402 only for that exact capability; absent or unknown
versions retain a terminal 403 because older gateways encode 402 as plain text,
which generated HTTP clients cannot decode. Older servers ignore the header;
their generic 403 remains unmarked, while any existing 402 is encoded correctly
by the new gateway. Server and gateway upgrades and rollbacks can happen in
either order without requiring a client update. An old server and old gateway
together retain their existing behavior, including plain-text 402 responses.
Activation reads verified, tenant-matching billing refusal claims before
requiring grants, because billing removes those grants. Those claims can only
refuse access, never authorize routing or provisioning. A cache JWT minted while
blocked remains refused until refreshed even after billing recovers, matching
the regional cache's signed-claim behavior and bounded by the token's lifetime.

The 20-second activation wait is a per-request budget, not a pod startup SLA.
Provisioning continues after a timeout. Production archive-to-active analysis
identified lingering PVC deletion as the main source of slow returns; improving
teardown coordination is separate work and does not block removing public
demand registration. Staging validation must cover a timeout followed by a
successful retry, rather than require every activation to finish within 20 seconds.

The existing cache-token exchange signs the trusted edge's coarse origin into
the JWT. Activation verifies that token and uses its origin for regional
ordering and demand persistence before enqueueing provisioning. It never uses
the gateway's location or caller-supplied geo headers. Raw credentials and old
JWTs without the claim remain unattributed; existing placement evidence/defaults
apply. The token reflects the exchange location for at most its 30-minute TTL.
Bazel setup, its credential helper, and `tuist cache config` exchange scoped
tokens too. The Xcode proxy keeps a separate token provider per project and
refreshes each JWT near expiry; it never shares one project's grant with another.
The server must be upgraded ahead of the CLI. Token-exchange failures, including
404, propagate without falling back to raw credentials. Direct proxy integrations
without a CLI keep their explicitly supplied bearer and have no signed origin unless they supply an exchanged token.

Stable DNS intent is independent of the `kura_stable_hostname` flag. That flag
now controls only legacy `/endpoints` hand-out. Disabling it must not withdraw
a hostname that new clients derive locally. All public regions must support
stable DNS before CLI release; private regions remain excluded.

The account endpoint-migration gate controls regional/private hostnames and their
aliases. It does not freeze the stable hostname: hosted clients derive that from
the current account handle. Rename regressions must check that regional routing
stays frozen while stable DNS intent uses the current handle and environment.

Self-hosted servers return their main configured URL automatically;
`TUIST_CACHE_ENDPOINT` is optional there. Hosted accounts using custom or registered
nodes need that override because known hosted URLs bypass discovery. Empty
self-hosted configurations use local storage with a warning; explicit remote
configuration commands report that no endpoint is available. Activation refuses
custom/registered accounts with HTTP 409 or gRPC FAILED_PRECONDITION and enqueues
no managed storage.

Fresh, nonempty public usage reports from trusted managed Kura nodes refresh the
account demand clock. Old rollup replays, empty reports, peer replication and
self-hosted reports do not keep managed storage reserved. Existing legacy
endpoint discovery and runner demand signals remain compatible. Usage covers
successful cache transfers; probe-only and miss-only activity need not keep an
unused instance allocated indefinitely. No Kura runtime change is required.

Publishing an exact regional record switches new DNS resolutions to the normal
route. A client holding the wildcard answer or an existing connection can still
use the proxy. Every request revalidates control-plane routing; no host-only
route cache can pin another origin to a region or reuse a draining target.
Only active, non-moving instances in desired regions with fresh stable readiness
are eligible. This adds a control lookup while a client retains the wildcard
answer, avoiding a separate invalidation protocol. Withdrawal keeps
the existing provider-confirmation and drain barriers. After all exact records
are gone, the wildcard makes the next authenticated request able to wake the
account. The fallback does not require retaining a dormant KuraInstance or PVC.

## Deployment and validation

The production overlay enables `kuraActivation.enabled` as the single global
owner, with both pods pinned to the general worker pool. Staging, canary and
self-hosted defaults remain disabled. Production platform
`cacheDNS.activationIngressClass: nginx-grpc` publishes the wildcard through the
same ingress after pinned production HTTP/gRPC and TLS validation. Other
environments keep ingress DNS sourcing disabled. When bootstrapping another
owner or changing ingress, deploy and validate the gateway before switching
DNS. The internal handler and usage-based demand tracking are additive.

Before releasing the new CLI:

1. Verify singular self-hosted discovery and configure overrides for hosted accounts
   using private/custom endpoints. Confirm every managed public region has stable DNS support.
   Deploy the server handler and image containing `/cache-activation` to each
   environment. Keep the CLI draft unreleased until activation is reachable.
2. Validate the gateway against a staging fixture using an explicit local DNS
   override or a test ingress target. Do not publish competing environment-wide
   wildcards. Confirm the existing shared certificate covers `*.cache.tuist.dev`.
   Include an already-serving account with no placement rows: both exact DNS
   publication and wildcard proxying must work without a placement backfill.
   Exercise real Bazel gRPC with its explicit `<account>.cache.tuist.dev:443`
   authority through nginx, including pending activation followed by a successful
   streamed operation. Keep explicit retiring regions excluded from activation.
3. After rollout approval, enable `kuraActivation.enabled` on the one global
   owner (intended: production). Verify both replicas and both ingress routes.
   Ensure the platform's dedicated `grpc-ingress-nginx` controller is ready. Verify
   TLS by pinning a fixture hostname to the `nginx-grpc` load-balancer address first.
4. On that same cluster enable platform `cacheDNS.activationIngressClass: nginx-grpc`.
   External-dns now reads the activation ingress status as well as existing DNSEndpoints;
   its existing `cache.tuist.dev` zone filter and ownership remain in force.
   It publishes the wildcard using the `nginx-grpc` load-balancer address.
   Regional classes are excluded from this additional source, avoiding a second
   writer for account latency records. Cloudflare keeps excluding this zone.
5. Check authoritative and recursive DNS for a cold fixture and a warm account;
   the latter must still resolve to its regional latency target. Watch for TXT
   ownership remnants or other explicit records suppressing wildcard answers.
6. With a fixture having no live Kura workload, run real HTTP and Bazel gRPC cache
   writes/reads. Verify authorization failures enqueue nothing, exactly one
   provisioning job is admitted per uniqueness window, uploads survive the
   wait, capacity refusal is retryable, and activation time is acceptable.
7. Complete an archival cycle and repeat the first-request wake-up, including an
   account without placement rows. Verify warm
   traffic refreshes demand without `/endpoints`. Compare direct traffic latency
   and gateway load before publishing the CLI.

Local tests cover the control protocol, credentials, environment/tenant
isolation, immediate job enqueue, request cancellation, retryable failures,
streamed uploads, gRPC trailers and Helm rendering. They do not establish live
DNS propagation, cluster scheduling time, full archival or capacity under load.

## Rollback

Before CLI release, leave or turn both opt-ins off. After new CLIs are released,
retain a functioning wildcard activation path: turning it off would strand cold
accounts. Roll the stateless gateway image back or keep affected accounts warm
while fixing it; do not withdraw regional records or bypass their drain barrier.
The deprecated `/endpoints` route retains legacy behavior. Self-hosted clients
discover their main URL through `/endpoint` or use `TUIST_CACHE_ENDPOINT`; they
do not use hosted activation. Hosted private/custom nodes require the override.
