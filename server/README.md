# Tuist Server

This repository contains the source code of the server-side application that extends the functionality of the [Tuist](https://tuist.io) CLI.

## Contributing

Contributions to the Tuist Server require signing a Contributor License Agreement (CLA). Please see [CLA.md](./CLA.md) for details before submitting pull requests that modify server components.

## Hosted sign-up checks

Hosted web nodes load two MIT-licensed snapshots from `priv/signup` at startup:
the standard [disposable domains](https://github.com/disposable/disposable-email-domains/blob/master/domains.txt)
and [mail services](https://github.com/disposable/static-disposable-lists/blob/master/mailservices.json).
Public email and social registrations reject exact disposable domains.
In `SignupDomains`, keep confirmed omissions in `@local_disposable` and trusted
privacy relay hosts in `@privacy_relays`, separate from the downloaded files.
`@personal_relay_suffixes` also protects personal subdomains of Addy, Firefox
Relay and SimpleLogin, matching only at a dot boundary.
Only reviewed programmatic providers (AgentMail and Mailcat) also block subdomains.
Don't use the strict list or block all providers without identity checks:
that would reject Outlook users. Organization SSO and on-premise signups skip
this policy. No network lookup or Castle credentials are required.

The daily **Signup domains** workflow validates both downloads, decodes the mail
services with the server's Elixir JSON decoder, and pushes
changed snapshots together to `main` for normal server deployment. If validation
fails or `main` moves before the push, the workflow leaves the snapshots alone.
Inspect the failure before rerunning the workflow on `main`. For a false
positive, set `TUIST_SIGNUP_DOMAIN_FILTER_ALLOWLIST` to comma-separated exact
domains on all replicas and report it upstream. For widespread mistakes, enable
`signup_domain_filter_kill_switch` in `/ops/flags` to stop local filtering on
submission without disabling other checks. The counter
`tuist_authentication_signup_domain_rejected_total` groups attempts by reason
only. Compare rates against normal traffic before setting an alert threshold.

Set `TUIST_CASTLE_PUBLISHABLE_KEY` and `TUIST_CASTLE_API_SECRET` for the same
Castle environment on all hosted replicas before enabling `castle_signups`.
Test the policy in staging first. Castle runs after the local check.

Reject denials, challenges, missing or invalid tokens and malformed decisions.
If the Filter API is unreachable, returns 5xx, rate limits the server (429),
or rejects its credentials (401/403), log the failure and continue without
reporting success to Castle. Browser SDK failures still prevent token creation.
Disable `castle_signups` to restore the previous
flow, including observational Radar scoring if `signup_evaluations` is on.
On-premise installations need no configuration.

## Development

### Requirements

- [Postgres](https://formulae.brew.sh/formula/postgresql@16)
- [Mise](https://mise.jdx.dev/)

### Set up

1. Clone the repository: `git clone https://github.com/tuist/tuist.git`.
1. Open the folder: `cd server`.
1. Install system dependencies with: `mise install`.
1. Start Postgres with: `brew services start postgresql@16`.
1. Start ClickHouse with: `mise run clickhouse:start`
1. Install dependencies: `mise run install`
1. Create and set up the database: `mise run db:setup`
1. Run the server: `mise run dev`
1. Open the local URL for your current clone or worktree in your browser and log in with the pre-made test user account. With `mise activate` enabled, each checkout persists its own numeric suffix through Git metadata when available, while keeping the existing root `.tuist-dev-instance` file as a compatibility fallback. That suffix scopes the local service ports, MinIO ports, and the PostgreSQL and ClickHouse database names, while the local ClickHouse daemon itself stays shared across checkouts. For example, a suffix of `443` yields `http://localhost:8523`:

```
Email: tuistrocks@tuist.dev
Pass: tuistrocks
```

> [!NOTE]
> First-party developers load dev secrets from 1Password via fnox — `mise run dev` wraps the server in `fnox exec` (see `server/fnox.toml`). External contributors don't need 1Password access; the server runs locally without it. OAuth, Stripe, and other third-party integrations will be disabled, but core functionality works.

### Organization Pulse dashboard

Pulse appears in organization navigation only for members of the configured organization with the default-off `pulse` account feature flag enabled. Initial enrollment is limited to Tuist; the flag alone cannot grant another account access to the shared telemetry tenant. Configure every web replica identically, then enable the account through the audited feature-flag operator API:

| Variable | Purpose |
| --- | --- |
| `TUIST_PULSE_ACCOUNT_ID` | Stable Tuist organization account ID, not its handle. Leave unset to disable the pages. |
| `TUIST_PULSE_URL` | Pulse base URL reachable from the server. The managed instance is private to the cluster. |
| `TUIST_PULSE_TOKEN` | Password of Pulse's read-only `dashboard` user. |

Pulse is Tuist's observability database ([`pulse/`](../pulse/FORK.md)). The server authenticates with HTTP basic auth as `dashboard`, reads metrics through Pulse's Prometheus-compatible API (PromQL) and logs and traces through its SQL API (literal text search). Credentials and the database are never taken from browser parameters. Public projects do not grant Pulse access. Tables filter and sort bounded complete result sets before pagination (20 rows by default, at most 100 per page); oversized queries fail explicitly rather than presenting partial sorted results. Metric series have at most 361 points; queries cover at most 24 hours. These pages do not ingest or persist a copy of the telemetry. Restart replicas after changing the configuration; a mounted token can rotate without a restart. Flag changes use the existing cross-replica invalidation and bounded evaluation cache, without restarting replicas.

#### To run additional features
1. Clone the repository: `https://github.com/tuist/tuist.git`.
1. Go to `tuist/examples/xcode/generated_ios_app_with_frameworks`.
1. Change the url in `Tuist.swift` to the local URL for the current clone or worktree, for example `http://localhost:8523`.
1. Run `tuist auth` to authenticate.
1. You are now connected to the local Tuist Server!  You can try running `tuist cache` and see the binaries being uploaded.

### Local Kura Controller

To test the server's controller-backed Kura provisioning path from account settings, use the dev-only `Local Controller (kind)` region.

```bash
repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

suffix="${TUIST_DEV_INSTANCE:-0}"
cluster="kura-dev-${suffix}"

kind get clusters | grep -qx "$cluster" || \
  kind create cluster --name "$cluster" --config kura/ops/kind/dev-cluster.yaml

docker build -t ghcr.io/tuist/kura-controller:dev -f infra/kura-controller/Dockerfile .
docker build -t ghcr.io/tuist/kura:dev -f kura/Dockerfile kura
kind load docker-image ghcr.io/tuist/kura-controller:dev --name "$cluster"
kind load docker-image ghcr.io/tuist/kura:dev --name "$cluster"

# Optional controller verification from the repository root.
mise x go@1.25.0 -- go test ./infra/kura-controller/...

kubectl --context "kind-${cluster}" apply -f infra/helm/tuist/crds/kura.tuist.dev_kurainstances.yaml
helm template tuist infra/helm/tuist \
  --show-only templates/kura-controller.yaml \
  --set kuraController.enabled=true \
  --set kuraController.namespace=kura \
  --set kuraController.image.tag=dev \
  --set kuraController.image.pullPolicy=IfNotPresent \
  --set server.enabled=false \
  | kubectl --context "kind-${cluster}" apply -f -
```

When rebuilding the controller with the same `:dev` tag after the initial install, restart the Deployment so kind uses the newly-loaded image:

```bash
kubectl --context "kind-${cluster}" -n kura rollout restart deployment/tuist-tuist-kura-controller
kubectl --context "kind-${cluster}" -n kura rollout status deployment/tuist-tuist-kura-controller
```

Start the server, open the account settings page, and deploy a server in `Local Controller (kind)`.

```bash
cd server
TUIST_KURA_RUNTIME_IMAGE_TAG=dev mise run dev
```

After the controller creates the service, port-forward it:

```bash
port=$((4100 + suffix))
kubectl --context "kind-${cluster}" -n kura port-forward svc/kura-tuist-local-controller "${port}:4000"
curl "http://localhost:${port}/up"
```

### Managed Kura Regions

Managed deployments expose the regions listed in `TUIST_KURA_AVAILABLE_REGIONS`. The production Helm overlay currently sets `eu-west,us-east,us-west`, so account settings can deploy one Kura server per account in any managed region that is not already occupied by that account.

Managed deploys use the newest `kura@...-canary.N` tag contained in the deployed commit as the Kura version, so hosted Kura follows `main` like the server; the RC/stable train is for self-hosted operators. The reconciler rolls active Kura servers to the corresponding Docker tag, for example `kura@0.56.0-canary.8` maps to `ghcr.io/tuist/kura:0.56.0-canary.8`. Local development can still set `TUIST_KURA_RUNTIME_IMAGE_TAG=dev`.

Production maps those product regions to Hetzner-backed node pools inside the `tuist` workload cluster:

| Product region | Cluster ID | Kubernetes client | Node pool | Hetzner location |
| --- | --- | --- | --- | --- |
| `eu-west` | `eu-west-1` | in-cluster ServiceAccount on `tuist` | `kura-dedibox` | Scaleway Dedibox, Paris |
| `us-east` | `us-east-1` | in-cluster ServiceAccount on `tuist` | `kura-us-east` | `ash` |
| `us-west` | `us-west-1` | in-cluster ServiceAccount on `tuist` | `kura-us-west` | `hil` |

The Kura controller creates shared-ingress routes for the customer-specific hostnames and schedules each region onto its configured node pool.
