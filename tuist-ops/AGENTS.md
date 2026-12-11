# Internal operations

Standalone Phoenix app for JIT cluster elevation and operator project-access
grants. It has its own production namespace, Helm release,
secrets, and CNPG database, independent of the customer server.

## Boundaries and security

- Business logic lives under `lib/tuist_ops/<feature>/`, web surfaces under
  `lib/tuist_ops_web/`. Mount routes at the subdomain root (`/db`, not `/ops/db`).
- Pomerium/Google Workspace authenticates human ops access, not the customer's
  Tuist OIDC provider. `X-Pomerium-Claim-Email` is spoofable on raw ingress:
  `/grants/*` must remain Pomerium-fronted.
- Public `ops.tuist.dev` ingress exposes only Slack-signed webhook routes and
  `/api/v1/atlas/*`, which requires Atlas's projected ServiceAccount token
  (`TuistOps.AtlasIdentity`: pinned `ATLAS_TOKEN_JWKS`, `ops.tuist.dev`
  audience, the `atlas-production:atlas` subject). `/api/v1/policy` and other
  internal surfaces are tailnet-only.
- `POST /api/v1/atlas/elevations` grants an orb thread elevation a person
  approved in Atlas (`request_cluster_elevation`). It trusts Atlas for the
  approver's email and the approval, still requires an engineering tailnet
  role, refuses staging, posts nothing to Slack, and grants each Atlas
  approval ID once. It is the only way to elevate an orb thread; Slack
  `/elevate` rejects `--thread`.
- `POST /api/v1/atlas/ssh-certificates` (`TuistOps.HostSSH`) signs an orb's
  throwaway Ed25519 key for one macOS or OVH Linux host after a person approved Atlas'
  `request_host_ssh`, in every env including staging. Same Atlas trust and
  tailnet-role check as elevations; each approval issues once. The
  certificate's principal is `diag@<machine>`, or `ops@<machine>` for the
  `operator` tier (`host_ssh_grants.tier`), its KeyID names approver,
  thread, approval and tier, and it carries `source-address
  100.64.0.0/10,192.168.0.0/16` (the tailnet, where macOS tunnels arrive,
  and the pod network, where the tunnel to an OVH Linux host's InternalIP
  arrives) and only `permit-pty`; keep all of those. The CA private key
  (`HOST_SSH_CA_KEY`) never leaves tuist-ops. `GET /api/v1/ssh-grants/:machine`
  is the kube-impersonator's tailnet-only check before it opens a tunnel; like
  `/api/v1/policy` it reads the orb identity headers only on `kube-orb-<env>`
  hosts.
- Canary/production cluster access defaults to `view`; staging's write tier is
  standing access and `/elevate staging` is rejected. Read `infra/AGENTS.md` for the human-only
  `/elevate` request/approval flow; agents must never request or approve elevation.
- Keep role decisions in `JIT.Policy`, using tailnet roles from
  `JIT.TailscaleClient`, not email allowlists.
- `/elevate-github <login> [duration] <intent>` uses the same human approval flow,
  but changes live organization membership. Elevate only active `member`s, never
  existing admins or non-members. `RevertWorker` must demote back to `member`
  the account with the GitHub user id recorded at promotion (logins can be
  renamed while it is an owner), retry failures or an answer about another
  account, and surface `revert_failed` on Slack; that job enforces expiry.
  The GitHub App needs organization Members read/write permission.
- Project-access read grants are self-serve with a reason; admin grants require
  Slack approval. The customer server verifies signed Ed25519 grants offline.
  See `infra/k8s/operator-project-access-audit.md` for the audit/deployment runbook.
- Customer paging (`TuistOps.Paging`): an enterprise customer's named contacts
  page on-call by mentioning the separate Tuist On-call Slack app in their
  shared Slack Connect channel (`/webhooks/slack/oncall/events`), and
  it calls Grafana IRM's direct-paging API with an important team escalation.
  It is an `app_mention` event, not a slash command, because Slack does not let
  external Slack Connect members run another workspace's slash commands.
  Contacts are Slack user IDs per customer in the chart's `paging.customers`;
  anyone else is told no and nobody is paged. Keep Tuist Ops itself out of
  customer channels. Never page from a check that
  trusts message text, display names or emails, which external members control.
- Migrations run on boot unless `SKIP_MIGRATIONS=true`.

Tool versions live in `mise.toml`; use `mix test` for tests. Deployment is defined
by `infra/helm/tuist-ops/` and `.github/workflows/tuist-ops-deployment.yml`.
