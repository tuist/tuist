# Sandbox HTTPS ports

An HTTP/WebSocket gateway for `tuist sandbox expose`. macOS first, using the
existing single-use TCP tickets and host relay on port 5910. It does not use
the CI VNC relay, carry raw TCP from browsers, or replace Amp's portal service.
The viewer signs in to Tuist; guest applications never receive Tuist cookies
or the gateway's workload token. Sharing a URL is not sharing authorization.

## Trust and lifetime

Each exposure has its own UUID hostname on a **separate registrable domain**
from the Tuist application. A subdomain of `tuist.dev` is not acceptable for
untrusted guest content; the gateway refuses same-site configurations using
the public suffix list. The configured domain must serve only this gateway.

The gateway creates a host-only nonce cookie. Phoenix checks guest access and
SSO/MFA, then issues a nonce-bound 60-second code backed by the original browser
session. Redemption atomically consumes it and returns a one-hour credential
stored in a Secure, HttpOnly, host-only `__Host-` cookie. PostgreSQL is the only
shared state: requests can land on any Phoenix or gateway replica.

Every HTTP request checks current membership, guest permissions, account
feature flags, original session validity and SSO/MFA policy. Streams repeat the
check every 30 seconds, closing on refusal or failure (15-second control timeout),
and have a hard one-hour connection ceiling. Revocation therefore takes at most
45 seconds for active streams, with no new requests admitted after revocation.
Browser sessions are not refreshed in the background: reload after expiry.

Exposing does not start/resume a VM or hold it active, except a persistent
sandbox's exposure with `wake`: its connect resumes or restores the sandbox,
so the gateway allows `connect` 90 seconds (other control calls 15). The control endpoint
refuses other paused/expired sandboxes with a 409 naming the reason and expiry, and
the gateway shows an admitted viewer why and how to resume or extend. An accepted host relay connection uses the
existing forwarding activity hold. In-flight WebSockets/streams end when a
gateway dies; applications must reconnect. They are not resumable TCP sessions.

Application Authorization and application cookies pass through. Gateway cookies
and caller-provided identity/forwarding headers do not. Responses disable caches
and framing; application CSP is preserved. App Set-Cookie is restricted to the
exposure hostname. Cross-origin requests and service workers are refused, with
one exception: a WebSocket upgrade whose `Origin` is exactly the Tuist app
(`APP_URL`), carrying a page grant as `tuist_port_grant`
(`Tuist.Sandboxes.Ports.issue_page_grant/2`). It lets a dashboard page, such
as a cloud simulator's live view, stream from an exposure it cannot frame.
The gateway ignores cookies on that path, checks the grant with control like a
browser grant (on connect and every 30 seconds), and strips it before
proxying. Other requests from that origin get 403.
A public exposure with `cross_origin` (for clients in another origin, such as
the T3 Code app's window) takes other cross-origin requests too. The gateway
marks them `cross_origin` and sends control no credential; control refuses
them unless the exposure is public with the option, before a connect can wake
the sandbox, and the gateway proxies only once control confirms
`cross_origin` in its answer, so a server that predates the option refuses
them. Every 30-second validation carries the mark. Those responses keep the
application's `Access-Control-*` headers and send
`Cross-Origin-Resource-Policy: cross-origin`; Tuist cookies and tokens never
reach the application. Control confirms `cross_origin` on every admission to
such an exposure, and the gateway serves a credential-free request the same
way when it carries no `Origin`, because the T3 Code desktop app strips
`Origin` and `Sec-Fetch-*` from its window's requests, which still enforces
CORS.
Keep applications' own authentication enabled, especially serve-sim remote
authentication; never enable its host-shell features solely because the URL is
authenticated. URL fragments stay in tab-local storage during interactive
sign-in, not in URLs sent to Phoenix or gateway logs.

## Configuration and deployment prerequisites

The approved hostname allocation is `tuist.run` for SSH,
`<exposure-id>.ports.staging.tuist.run` for staging HTTPS,
`<exposure-id>.ports.canary.tuist.run` for canary HTTPS, and
`<exposure-id>.ports.tuist.run` for production HTTPS. Do not introduce a parallel
`<exposure-id>.tuist.run` web-port scheme. SSH owns the apex record and SSH
host-key publication; the HTTPS gateway owns the ports subtrees and their
wildcard certificates. Each DNS record must have one reconciler and TXT owner;
sharing the zone does not require sharing a gateway or rollout.

`tuist.run` is an active Cloudflare zone in the connected account, and is a
different registrable domain from `tuist.dev`. Naming approval is not DNS
activation: DNS-record and zone-rule reads were forbidden, so check existing
uses, CAA records, delegations and any conflicting wildcard before activation.
Keep this domain for untrusted workloads; do not put a Tuist login or
parent-domain authentication cookie on it.

Nothing in this change enables a managed environment. Staging values prepare
`ports.staging.tuist.run` with every activation gate off; canary and production
remain off. The deployment workflows build `ghcr.io/tuist/sandbox-ports` at the
same SHA tag as the server. Build locally from the repository root with
`docker build -f infra/sandbox-ports/Dockerfile .`.

Gateway environment:

| Variable | Value |
| --- | --- |
| `PORTS_DOMAIN` | Guest domain without scheme or wildcard, e.g. `ports.example.net` |
| `APP_URL` | Public Tuist HTTPS origin, e.g. `https://tuist.example.com` |
| `CONTROL_URL` | Internal Phoenix URL ending in `/_internal/sandboxes/ports` |
| `SERVICE_ACCOUNT_TOKEN_FILE` | Projected Kubernetes token file, audience `tuist-sandbox-ports` |
| `LISTEN_ADDR` | Default `:8080`; TLS terminates at ingress |

Phoenix environment:

- `TUIST_SANDBOX_PORTS_DOMAIN`: exactly the gateway domain; unset disables grants
  and new exposures.
- `TUIST_SANDBOX_PORTS_SERVICE_ACCOUNT_USERNAME`: exact
  `system:serviceaccount:<namespace>:<name>` of the gateway. Unset refuses all
  gateway requests. The gateway's pod-bound token is checked through TokenReview;
  it needs no Kubernetes API permissions itself. Phoenix uses its existing
  in-cluster TokenReview permission.

Use an internal ClusterIP for the control URL, no public ingress to it, and
restrict its ingress to gateway pods. Allow gateway egress only to Phoenix, DNS,
and the trusted Tailscale Mac egress ProxyGroup. The logical host relay port is
TCP 5910, but the operator translates it to a dynamic 10xxx Pod port, so the
gateway's NetworkPolicy selects ProxyGroup pods without a fixed Pod-port filter.
Tailnet grants still restrict the destination host ports. No customer-selected
upstream host is accepted: Phoenix derives it from the sandbox placement. The
gateway fails closed on control-plane failure. TokenReview and database reads
occur per request; staging must measure their load, not infer capacity from a
stream benchmark. The control endpoint has a 6,000/minute peer-IP ceiling and
browser authorization a 30/minute user ceiling.

Ingress must preserve Host and support WebSocket upgrades, unbuffered streaming,
and long-lived requests. The prepared ingress uses DNS-only Cloudflare records,
cert-manager DNS-01 wildcard TLS, no retries or buffering, and no access logs
on guest hosts, especially `/_tuist/auth`; never log cookies or Authorization.
Probe `/healthz` with `Host: localhost`. Run the container non-root with a
read-only filesystem and projected token volume; no persistent volume or sticky
session is needed. The public application ingress diverts the internal control
prefix to the gateway, which rejects the application hostname; legitimate
control calls go straight to the Phoenix ClusterIP. TokenReview remains required
even if another route reaches Phoenix.

### Staging activation (requires approval)

Commit these gate changes separately when each preceding check passes. Use the
existing staging deployment workflow, not a production cascade or an ad-hoc
Helm install with incomplete values.

1. Confirm the absence of conflicting DNS, then add two DNS-only (grey cloud)
   records by hand in the `tuist.run` zone. Neither the cluster nor any agent
   needs a token for that zone:
   - `*.ports.staging` CNAME → `ports-origin-staging.tuist.dev` (DNS-only).
     The ingress's `sandboxPorts.ingress.originHostname` annotation has the
     cluster's external-dns publish that name at the load balancer's current
     address, so a replaced load balancer needs no `tuist.run` edit. Until the
     ingress is on, the name does not exist; point the wildcard at the
     `platform-ingress-nginx-controller` address meanwhile.
   - `_acme-challenge.ports.staging` CNAME →
     `_acme-challenge.ports-staging-tuist-run.tuist.dev`.

   The platform overlay lists `ports.staging.tuist.run` in
   `clusterIssuer.delegatedChallengeZones`, so cert-manager follows that CNAME
   and writes the DNS01 TXT record in `tuist.dev` with the existing
   `cloudflare-api-token`. No new token is needed for gateway-to-Phoenix
   authentication either: Kubernetes projects and rotates it.
2. Build/publish matching server and gateway images, run migrations, and deploy
   compatible Phoenix replicas with all gates still false. Confirm migration
   success and the existing server TokenReview permission.
3. In `infra/helm/tuist/values-managed-staging.yaml`, set
   `sandboxPorts.enabled: true`, leaving ingress and advertise false. Verify two
   Ready gateway replicas, projected audience/identity, health probes, control
   requests, network-policy reachability and rejection of public control calls.
4. Deploy the platform release so the issuer has the delegated solver. In the
   Tuist staging overlay, set `sandboxPorts.ingress.enabled: true`, leaving advertise false. Deploy platform
   and Tuist, then wait for the wildcard Certificate to be Ready and DNS to
   resolve to the staging ingress. Verify trusted HTTPS on a UUID hostname and
   fail-closed responses before exposing any sandbox.
5. Set `sandboxPorts.advertise: true` only after those checks. This sets the
   Phoenix domain, enabling new exposures and browser grants. Use an account
   already enabled for macOS sandboxes to run `tuist sandbox expose <id> <port>`
   against staging. Verify signed-out/member/foreign access, real serve-sim video
   and input with its own authentication enabled, logout/revocation, pause/expiry,
   control outage and gateway restart. Measure control-plane load as well as
   streaming throughput. A passed local fixture is not this staging acceptance.

The wildcard record is static and manual: exposures share one hostname
pattern, so no controller needs write access to `tuist.run`. Only the
`tuist.dev` origin name it points at moves, through the external-dns that
already owns `tuist.dev`. DNS-only avoids
Cloudflare edge caching, proxy timeouts and its CDN terms for streamed video,
at the cost of exposing the ingress IP and foregoing its edge WAF. Do not switch proxying on without testing streaming and auth
again.

Rollback: first set advertise false and ingress false, preserving the private
gateway. New grants and admissions stop; existing streams lose authorization
within 45 seconds. Stop the gateway as well if access must end immediately.
The manual wildcard record can stay; delete it only when retiring the
domain. Do not drop the
tables during an access rollback. Existing CLI `port-forward` and `-R` do not
depend on this gateway or its domain.

### Canary and production activation (requires approval)

Both overlays are prepared with every gate off: `sandboxPorts.domain` is
`ports.canary.tuist.run` and `ports.tuist.run`, and the platform overlays
(`values-tuist-canary.yaml`, `values-tuist.yaml`) list that zone in
`clusterIssuer.delegatedChallengeZones`. Pushes to main deploy canary and then
production through the cascade, so flip each gate in canary first and the same
gate in production only after canary's checks pass, one approved commit per
step:

1. Add DNS-only records by hand in the `tuist.run` zone (done 2026-12-07,
   with the wildcards as A records at 91.98.12.147 canary and 91.98.14.217
   production):

   | Name | Type | Content |
   | --- | --- | --- |
   | `*.ports.canary` | CNAME | `ports-origin-canary.tuist.dev` |
   | `_acme-challenge.ports.canary` | CNAME | `_acme-challenge.ports-canary-tuist-run.tuist.dev` |
   | `*.ports` | CNAME | `ports-origin.tuist.dev` |
   | `_acme-challenge.ports` | CNAME | `_acme-challenge.ports-tuist-run.tuist.dev` |

   The origin names exist only once that environment's ingress gate is on, so
   switch each wildcard from its A record to the CNAME after the ingress step
   and once the origin name resolves to the same address.

2. Set `sandboxPorts.enabled: true` (two Ready gateway replicas), then
   `sandboxPorts.ingress.enabled: true` (wildcard Certificate Ready, trusted
   HTTPS on a UUID hostname, signed-out requests refused), then
   `sandboxPorts.advertise: true`, repeating staging's checks. Canary lends its
   only macOS slots to the runners acceptance probe, so its serve-sim check
   runs only when a macOS sandbox can be placed there; production's runs with
   an internal account before customers are told.

Rollback is the same as staging's.

## Local checks

`go test -race ./...` covers real TCP relay prefaces, streamed HTTP, WebSocket
echo/revocation, cookie/header boundaries and callback nonce handling. Phoenix
contracts are in `server/test/tuist/sandboxes/ports_test.exs` and
`server/test/tuist_web/controllers/api/sandbox_ports_controller_test.exs`.
Use the generated Xcode workspace for `SandboxCommandServiceTests`.

With Helm and mikefarah/yq installed, run `helm dependency build
infra/helm/platform` and `python3 infra/helm/tuist/test-sandbox-ports.py` from the
repository root. These offline checks render disabled, private and published
configurations, assert identity/network/DNS isolation and require matching image
builds in both deployment workflows. They do not prove live credential scope,
certificate issuance or reachability through the deployed ingress.
