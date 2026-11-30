# tuist-ops chart

Deploys the `tuist-ops` Phoenix app + its CNPG Postgres + the ESO
ExternalSecrets that feed them. Single deploy, targeted at the production
cluster (same pattern as `slack/` — internal Tuist-team tooling lives
alongside the customer workload). Pomerium pods in staging/canary
cross-call this deployment via the tailnet for the policy lookup.

## What's in the box

- **Deployment** — single-replica `ghcr.io/tuist/tuist-ops:<tag>` pod
  with `Recreate` strategy. Reads runtime credentials from the ESO-
  synced `*-runtime` Secret + DATABASE_URL from CNPG's `*-app` Secret.
- **Service** — ClusterIP + `tailscale.com/expose: true` annotation
  so Pomerium pods in workload clusters can reach it on the tailnet
  as `ops.<tailnet>.ts.net`.
- **Ingress** — public ingress on `ops.tuist.dev`, **only routing
  `/webhooks/slack/*`**. The Pomerium impersonation policy endpoint
  (`/api/v1/policy`) and any future LiveView paths (`/db`, etc.) are
  reachable only on the tailnet, never publicly.
- **CNPG Cluster**: two-instance Postgres, 20Gi storage, daily
  backups to Tigris under `s3://tuist-prod-pg-backups/tuist-ops`.
  The second instance exists so a CAPI node drain can evict the
  primary; see the comment on `postgresql.instances` in `values.yaml`.
- **ExternalSecrets** — three of them:
  - `tuist-ops-runtime` — Slack, Tailscale, and GitHub credentials from `TUIST_OPS_BOT`
  - `tuist-ops-app`     — `SECRET_KEY_BASE` from the same 1P item
  - `tuist-ops-backup-credentials` — tuist-ops's own Tigris key from `TUIST_OPS_PG_BACKUP`, scoped to the `tuist-ops/` prefix (see "Backup key")

## Manual prereqs (do these before first deploy)

1. **Create `TUIST_OPS_BOT` 1P item** in the production vault with fields:
   - `tailscale_client_id`, `tailscale_client_secret`, `tailscale_tailnet`
   - `slack_signing_secret`, `slack_bot_token`, `slack_approvals_channel_id`
   - `github_app_id`, `github_app_installation_id`, `github_app_private_key` —
     GitHub App credentials for `/elevate-github` organization admin
     elevations. The App installation needs read and write access to the
     organization "Members" permission; metadata access is always included by
     GitHub.
   - `secret_key_base` — generate via `mix phx.gen.secret`
2. **Update the Slack app**'s slash command URL to
   `https://ops.tuist.dev/webhooks/slack/slash` and the interactivity
   request URL to `https://ops.tuist.dev/webhooks/slack/interactive`.
   The bot token and signing secret stay the same as the prior
   TAILSCALE_JIT_BOT item — same Slack app, just a different host.
3. **Create the Tailscale OAuth client** with `users:read` scope (only).
   The previous client (which had `policy_file:write`) can be deleted
   since the ACL is no longer mutated at runtime.
4. **Cloudflare DNS** — A/AAAA record for `ops.tuist.dev` pointing at
   the production cluster's ingress-nginx external IP.
5. **Tailscale operator** in the production cluster must be running with
   the cluster egress feature enabled (it is — same operator as the
   workload clusters).
6. **CloudNativePG operator** is already present (deployed by `infra/helm/platform/`; same operator the main Tuist server's CNPG cluster uses). No bootstrap needed.

## Customer paging

`paging` lets an enterprise customer's named contacts page on-call by
mentioning the **Tuist On-call** Slack app in their shared Slack Connect
channel (`TuistOps.Paging`). It is a separate app from Tuist Ops, so the
app in customers' channels holds only `app_mentions:read` and `chat:write`.
To set it up:

1. Create the app from `tuist-ops/slack-oncall-app-manifest.yaml`, first
   without `event_subscriptions` (Slack checks the events URL with the app's
   own signature), and install it. Store its signing secret and bot token
   as `oncall_slack_signing_secret` and `oncall_slack_bot_token` in
   `TUIST_OPS_BOT`, deploy, then save the full manifest.
2. In Grafana IRM, create an OnCall API token (a user token; service account
   tokens can't direct-page) and store it as `irm_api_token` in
   `TUIST_OPS_BOT`. Set `paging.irm.apiUrl` to the OnCall API URL.
3. Make sure the team's Direct Paging integration routes important
   escalations (`payload.oncall.important`) to a chain that wakes on-call.
4. Add Tuist On-call to the customer's channel (channel → Integrations →
   Add an app).
5. Add the customer and its contacts' Slack user IDs to `paging.customers`
   in `values-managed-production.yaml`.

## Backup key

The CNPG cluster archives to `s3://tuist-prod-pg-backups/tuist-ops` with a
Tigris key of its own, the `TUIST_OPS_PG_BACKUP` item (fields `access_key_id`,
`secret_access_key`) in `tuist-k8s-production`. The chart refuses the shared
`S3_BACKUP_CREDENTIALS`, which covers the whole bucket, the server's customer
backups included. Create the key exactly as in
[`../symptoms/README.md`](../symptoms/README.md#backup-key) ("Backup key"),
with `tuist-ops` in place of `symptoms` and `prod` as the environment, before
the next tuist-ops deploy: until the item exists the backup ExternalSecret
fails and WAL archiving stops.

## Image + deploy

Built, pushed, and deployed by `.github/workflows/tuist-ops-deployment.yml`
on every push to `main` that touches `tuist-ops/**`,
`infra/helm/tuist-ops/**`, or the workflow itself. Two tags per build:
- `ghcr.io/tuist/tuist-ops:sha-<first-12-of-commit>`
- `ghcr.io/tuist/tuist-ops:latest`

The `deploy` job pulls the production kubeconfig from the
`kubeconfig: tuist-production` document in the `tuist-k8s-production` 1P vault
(via the `OP_SERVICE_ACCOUNT_TOKEN` repo secret, scoped to the
`server-k8s-production` GitHub environment — same env slack-deployment uses)
and runs `helm upgrade --install` with `--atomic --wait --timeout 10m`.

PR-side CI (format / credo / test) lives in
`.github/workflows/tuist-ops.yml` and runs on every PR. No image
build there; the deployment workflow handles both.

## Manual rollback / break-glass deploy

```bash
helm upgrade --install tuist-ops infra/helm/tuist-ops \
  -n tuist-ops --create-namespace \
  -f infra/helm/tuist-ops/values-managed-production.yaml \
  --set image.tag=sha-<known-good-12-char-sha> \
  --kube-context tuist-production
```

Or trigger the deployment workflow with a specific `image_tag` input
via `gh workflow run tuist-ops-deployment.yml -f image_tag=sha-<sha>`.
