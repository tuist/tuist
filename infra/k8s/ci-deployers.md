# CI deployers: short-lived credentials

How GitHub Actions authenticates to the workload clusters, and how to roll
it out. Written after the Bitrise November 2026 incident review, which found
that one 1Password token per environment gave both every app secret and
cluster-admin.

## What changed

| Before | After |
| --- | --- |
| Each deploy job read `kubeconfig: tuist-<env>`, an x509 cluster-admin certificate that cannot be revoked without rotating the cluster CA, from the `tuist-k8s-<env>` vault. | Deploy jobs present the job's GitHub OIDC token (valid for minutes). The admin kubeconfig moves to `tuist-k8s-<env>-admin`, which only people read. |
| The same 1Password service account backed the in-cluster `onepassword` ClusterSecretStore and CI. | The ESO token stays in the cluster and its own vault, which it syncs itself from ([Rotate an ESO token](../credential-rotation.md#rotate-an-eso-token)). GitHub holds no copy. |
| The ClusterSecretStore served every namespace. | It serves an explicit namespace list (`mgmt/bootstrap/onepassword-secretstore.yaml`, `mgmt/external-secrets.yaml`). Luft uses its own [store](onboarding.md#luft-production-vault). Until commit 4 the list still includes `observability`, `slack`, `typesense`, `mdm` and `tuist-ops`. The `tuist-ci-externalsecret-items` admission policy holds scoped deployers to their own items. |
| `github-actions-deployer` ServiceAccounts with long-lived token Secrets, bound to cluster-admin (workload clusters and Atlas). | No ServiceAccount. RBAC binds each workflow file; only workflows that own cluster-scoped objects keep cluster-admin. |
| `ATLAS_OP_SERVICE_ACCOUNT_TOKEN`, Atlas's ESO service account, was a repository secret for the inbox worker deploy. | The inbox worker reads one item from its own `atlas-inbox-worker` vault with its own service account, held by the `production` environment. |

## How the OIDC path works

1. `.github/actions/kube-oidc` writes a kubeconfig with no secret in it. Its
   exec credential plugin asks GitHub for an ID token with the cluster's
   audience (`tuist-k8s-<env>`, `atlas-k8s-production`) whenever client-go
   needs one, so long `helm --wait` runs refresh it. The endpoint and CA
   come from `.github/actions/kube-oidc/clusters.json`; both are public
   (`kube-public/cluster-info`).
2. The API server accepts the token through a structured
   `AuthenticationConfiguration` rendered by the `GitHubActionsOIDC` patch in
   `clusters/clusterclass-tuist.yaml` when a Cluster sets
   `githubActionsOIDCAudience`. It requires:
   - `repository_id` and `repository_owner_id` of tuist/tuist (immune to
     renames and look-alike repositories);
   - the executing workflow in tuist/tuist: `job_workflow_ref` for reusable
     workflows, otherwise `workflow_ref` for direct jobs;
   - an `environment` claim in `githubActionsOIDCEnvironments`, so only jobs
     that passed that GitHub environment's protection rules get in;
   - on canary, production and Atlas, `ref` and the executing workflow on
     `refs/heads/main` (`githubActionsOIDCRequireMain`, default true).
     Staging sets it to false because it is deployed from branches today.

   The main check pins the workflow file, not the code it deploys: a run
   from main can still check out any commit its `commit_sha` input names.
   Production deploys that take such an input therefore run
   `.github/scripts/production-source-guard.sh` before touching the
   cluster (server, tuist-ops, Luft, Slack, Typesense, Noora, Omada, Remote
   Execution, Symptoms, and Pomerium for its `image_tag`).
   `.github/scripts/production-source-guard-check.py` fails CI when one does
   not; MDM is its only exemption (see "Residual risks").
3. The identity is user `github-actions:<environment>:<workflow file>` in
   groups `github-actions` and `github-actions:workflow:<workflow file>`, with
   the run ID, commit, actor, triggering event, ref and calling workflow in
   the user's extra fields. They reach a log only where the API server audit
   log (`apiServerAuditLog`) is on, which logs every `github-actions` request;
   it is off on every cluster until someone sets it.
   The file is the one whose job runs, so a reusable workflow such as
   `server-deployment.yml` is bound once, whichever workflow calls it.
4. RBAC in `mgmt/ci-deployers.yaml` (every workload cluster),
   `mgmt/ci-deployers-production.yaml` and `atlas/ci-deployers.yaml` binds those
   groups. A workflow file with no binding authenticates with no permissions.

x509 client certificates and ServiceAccount tokens keep working beside the
JWT authenticator, so the admin kubeconfig remains the break-glass path and
in-cluster workloads are unaffected.

## Applying the RBAC

`.github/workflows/ci-deployers-apply.yml` applies `mgmt/ci-deployers.yaml`
(plus `ci-deployers-staging.yaml` or `ci-deployers-production.yaml`) on every
main change to them. `plan` writes each cluster's `kubectl diff` to the run
summary; `approve` waits in `ci-deployers-<env>` for a reviewer (required
reviewers, main-only deployment, no admin bypass); `apply` runs once all three
are approved, one environment at a time, and refuses a commit whose RBAC main
has since changed. Jobs are skipped until the repository variable
`CI_DEPLOYERS_APPLY_ENABLED=true`. Applying by hand stays the break-glass path.

Plan and apply run in `server-k8s-<env>`, so the workflow adds no secret of
its own; the approval environments hold none. Both hold cluster-admin:
creating RBAC needs `bind`/`escalate`, and `kubectl diff` authorizes its
dry-run writes like real ones. They sign in with GitHub OIDC, which needs
the cluster's CR to trust `server-k8s-<env>` and the `ci-deployers-apply.yml`
binding to exist. A new cluster, or one that lost that binding, gets its
first apply by hand.

## Who gets what

| Workflow | Access | Why |
| --- | --- | --- |
| `server-deployment.yml`, `cilium-apply.yml`, `csi-deployment.yml`, `hccm-deployment.yml`, `capi-in-cluster-upgrade.yml`, `pomerium-deployment.yml`, `omada-deployment.yml`, `rack-switch-fleet.yml`, `remote-execution-deployment.yml`, `openobserve-instance-deployment.yml`, `cnpg-restore-drill.yml`, `ci-deployers-apply.yml`, `atlas-release.yml` | cluster-admin | They install CRDs, ClusterRoles, webhooks, kube-system add-ons or StorageClasses. Creating ClusterRoles needs `escalate`/`bind` or the permissions themselves, which amounts to cluster-admin. |
| `cluster-maintenance.yml` (started by hand) | cluster-admin, after a reviewer approves the run in `ci-deployers-<env>` | Run one of six fixed actions the write tier cannot run under its admission fence: the internal TLS revert, a runner host's cache resize, the Kura egress shaping removal. The last two put a privileged pod on a node, which amounts to cluster-admin. `infra/mise/tasks/k8s/cluster-maintenance.sh` holds the list and refuses anything else; the inputs carry no command, image or size. The approval is a job in the workflow file, as in `ci-deployers-apply.yml`, so on staging, which accepts branch runs, a branch can drop it. It counts for one attempt: re-running only the failed job is refused, so use "Re-run all jobs". |
| `slack-deployment.yml`, `noora-storybook-deployment.yml`, `typesense-deployment.yml`, `mdm-deployment.yml`, `tuist-ops-deployment.yml`, `luft-server-deployment.yml`, `luft-git-deployment.yml` (shares `luft`) | `tuist-ci-namespace-deployer` plus `tuist-ci-namespace-secrets` in their own namespace, which enforces Pod Security `baseline` and holds only that app's Secrets: workloads, Services, Secrets (Helm's release state), ExternalSecrets naming only that app's 1Password items, CNPG resources, and cert-manager Certificates and Ingresses that ask the `letsencrypt-cloudflare` ClusterIssuer only for the app's own public host (`tuist-ci-certificates`, `tuist-ci-ingresses`; anything else from a namespaced selfSigned or CA Issuer, `tuist-ci-issuers`) | Their charts render only namespaced objects. The role is explicit rather than `admin`, which can impersonate ServiceAccounts, mint their tokens and (through pomerium's `tuist-edit-live-debug`) add ephemeral containers; it also writes no RBAC, SecretStores or PushSecrets. |
| `vm-registry-deployment.yml` | `tuist-ci-namespace-deployer` in `vm-image-registry` (Pod Security `restricted`), staging and production, with Helm state in ConfigMaps and no Secret read grant | Install the Tigris-backed VM image registry and copy images into it with a Job. The namespace holds only the registry's bucket key, which any pod the deployer creates could mount. |
| `pulse-deployment.yml`, `pulse-metric-split.yml` | the same in `observability` (plus `CiliumNetworkPolicy`), held by two admission policies to objects named `pulse*`, the `default` ServiceAccount, no host access and pods that read only `pulse*` Secrets. Pulse has no public host, so it gets no ClusterIssuer certificate and no public Ingress (its Grafana Ingress is Tailscale's), and its Certificates, and the Issuers they and its CA Issuers name, are `pulse*` only, since cert-manager writes and reads whatever Secret they name. They may create Secrets but not read them, because `observability` also holds k8s-monitoring's: Helm keeps the `pulse` and `pulse-grafana-staging` history in ConfigMaps (`HELM_DRIVER=configmap`, moved once by `.github/scripts/helm-storage-to-configmap.sh` in the deploy, which must run before the narrowed role is applied); `pulse-deployment.yml` also reads nodes, pods and StorageClasses, and on staging only reads server Deployments and pods and may `pods/exec` | Capacity check and preflight; `inspect_readers` runs one RPC in a staging server pod. `observability` also runs k8s-monitoring, whose alloy-operator ServiceAccount holds `*` on Secrets and RBAC cluster-wide. With `admin` there, impersonating it was cluster-admin, and admission policies never see an impersonated request; `observability` cannot enforce Pod Security because its collectors need the host. |
| `symptoms-deployment.yml` | `tuist-ci-namespace-deployer` plus `tuist-ci-namespace-secrets` in `symptoms-<env>` (Pod Security `baseline`); read Events and create TokenReviews cluster-wide; create, and by name change or delete, its chart's two ClusterRoles and their bindings, which `tuist-ci-symptoms-cluster-rbac` holds to those names, no aggregation and the `symptoms` ServiceAccount; read Pulse's CertificateRequests in `observability` | The chart's ServiceAccount reads Events and reviews tokens. The API server lets a user grant only permissions it holds, so holding those two is what bounds the roles it can write. |
| `runner-image-release.yml` | read RunnerPools and nodes; list ConfigMaps in `tuist-runners`, and create, get, patch and update only `tuist-runners/tuist-upcoming-runner-images`, labelled only `tuist.dev/upcoming-runner-images` | Announce images and run the staging gate. It signs in with GitHub OIDC on a GitHub-hosted runner. |
| `runner-image-base-announce.yml` (reusable, called on base publication and runner releases) | read RunnerPools and nodes; create, get, patch and update only `tuist-runners/tuist-upcoming-runner-bases`, labelled only `tuist.dev/upcoming-runner-bases` | Prewarm immutable Layer 1 bases before runner overlays publish, only those that differ from the bases the latest runner-image release is stacked on (hosts already hold those, and a plain pull would store a second copy). It cannot patch runner readiness, RunnerPools, or Pods, or read Secrets. RBAC cannot limit `create` by name, so the `tuist-ci-runner-announcements` admission policy holds each announcer to its one ConfigMap and label; without it either could create a `tuist.dev/runner-golden-budgets` ConfigMap that empties every Mac host's goldens, and, while the Roles sat in the server's namespace, the optional `<release>-clickhouse-tls-revert` ClickHouse merges last into `config.d` (TLS off, executable UDFs). tart-kubelet and the staging gate read announcements only by name, and each write records its run and commit in `tuist.dev/announced-by-run` and `tuist.dev/announced-from-commit`. Apply its RBAC before enabling the callers; existing hosts ignore base announcements until tart-kubelet is upgraded. It signs in with GitHub OIDC on a GitHub-hosted runner. |
| `macos-xcode-image.yml` (`warm-set` job, a bundle build that warms simulators) | get only `tuist-runner-warm-simulators` in `tuist-runners`, on production | Read the simulators CI used on the bundle, which the server ranks from test analytics (`Tuist.Runners.WarmSimulators`), so the build warms those. Nothing else; a build falls back to its default set when the read fails. It signs in with GitHub OIDC on a GitHub-hosted runner. |
| `linux-runner-image-release.yml` | read RunnerPools and nodes; list DaemonSets; manage DaemonSets and read pods in `tuist-linux-image-staging` (Pod Security `restricted`, no Secrets) | Stage images with pre-pull DaemonSets. |
| `staging-sandbox-ownership.yml` | get and patch the sandboxd ServiceAccount, reader Role and RoleBinding and the two sandboxd DaemonSets in `tuist-sandboxes`; an admission policy allows only label and annotation changes | Metadata-only repair. `tuist-sandboxes` runs privileged DaemonSets and cannot enforce Pod Security, so `admin` there was node root. |

The cluster-admin set is still most deploys by count. Narrowing
`server-deployment.yml` means splitting its platform, observability and
tailscale jobs into their own workflow files (each file is its own group), so
the server job itself can drop to namespace scope. That is the next step, not
part of this change.

## Not covered here

- **Management cluster.** It runs Talos, not the ClusterClass, so the OIDC
  patch does not apply. `mgmt-cluster-apply.yml` still uses the `kubeconfig: tuist-mgmt`
  admin credential, now from `tuist-k8s-mgmt-admin`, read with a dedicated
  1Password service account that can read only that vault. Moving it to
  OIDC needs a Talos patch (`cluster.apiServer.extraArgs.authentication-config`,
  the file under `/var`, an `extraVolumes` mount) applied by that same
  workflow, which deserves its own change and a staging rehearsal of
  `reconcile-talos.sh`.
- **`capi-workload-kubeconfig`.** The env vault also holds the in-cluster CAPI
  kubeconfig (`onboarding.md` §5b), a non-expiring token for the scoped
  `capi-remote` ServiceAccount. The ESO token can read it by design (ESO
  syncs it). It is not cluster-admin, but it is long-lived; moving it to a
  TokenRequest-minted token rotated in-cluster is a follow-up.
- **hive and once clusters** keep their own deploy paths.

## Residual risks

What this change does not remove, so nobody relies on it doing so:

- **Staging accepts branch runs.** Anyone who can push a branch can dispatch
  `server-deployment.yml` (cluster-admin) for staging with their own chart,
  so they get staging cluster-admin, including staging's ESO token. Setting
  `githubActionsOIDCRequireMain` on staging would not change that: a main
  run that deploys a branch commit still runs that commit's chart. Until
  commit 3 lands, the same holds for the `OP_SERVICE_ACCOUNT_TOKEN` the
  `server-k8s-staging` environment gives every job that names it. So
  "who can push" must equal "who may administer staging". Two controls
  can enforce that:
  - **Push access limited to staff** (the control since 2026-12-02): only
    the team's own accounts hold write, maintain or admin, and outside
    collaborators hold triage at most, so `server-k8s-staging` has no
    reviewers. Check it after adding anyone, and before giving anyone
    outside the team write (it must print only staff):
    `gh api --paginate 'repos/tuist/tuist/collaborators?affiliation=all' --jq '.[] | select(.permissions.push) | .login'`.
    GitHub Apps installed with `actions: write` or `workflows: write` can
    dispatch too, and `server-k8s-canary` has no reviewers, so such an app
    also reaches canary. On 2026-12-03 those apps were cursor, claude,
    amp-for-github, renovate, slack, tuist-automation, tuist-engops and
    tuist-staging, all trusted with every environment; avrea-organizations
    and glossia were uninstalled, and tuist-dev lost its actions,
    administration and organization self-hosted runner write. An app that
    can register org runners can serve a job's `runs-on` label and take
    its OIDC token, so treat that permission like `actions: write`.
    Review the installations at the same time
    (`gh api --paginate orgs/tuist/installations`, which needs an org
    admin).
  - **Required reviewers on `server-k8s-staging`**, the fallback whenever
    someone outside the team needs write. They were the stopgap for a few
    hours on 2026-12-02, while 30 outside collaborators held write, until
    those were moved to triage and the rule was deleted. GitHub asks for an
    approval per job that enters the environment, so each server deploy
    took two clicks: one for the chart jobs and one for the deploy job.

  Staging's vault must hold nothing that reaches canary or production.
  The same push access also reaches every repository secret, and pushing
  to main starts a production deploy (`server-production-deployment.yml`).
  The `main` ruleset requires no pull request (it blocks deletion and
  force-push), so unless classic branch protection does, limiting push
  access is what protects canary and production too.
- **GitHub environment rules.** The API server checks the environment name,
  not its protection rules. Required reviewers and branch policies on
  `server-k8s-*` and `production` are what stop a job before
  it gets a token; verify them after any change (`gh api
  repos/tuist/tuist/environments/<name>`). On 2026-12-02 (before the
  staging reviewers above) `server-k8s-staging`,
  `server-k8s-canary` and `production` had no rules, `server-k8s-production`
  had a protected-branches policy but no reviewers.
- **The ClusterIssuer serves every name its Cloudflare token covers.** Its
  DNS-01 solver has no selector, so any identity that can create a
  Certificate, or an Ingress with cert-manager's annotations, outside these
  policies (the cluster-admin deployers, and people with the write tier) can
  get a publicly trusted certificate for any tuist.dev name. A `dnsZones`
  selector would not narrow that, because the server's own hosts are in the
  same zone; Certificate Transparency logs (crt.sh for `tuist.dev`) are where
  an unexpected issuance shows.
- **`id-token: write` is job-wide.** Every step of a deploy job, including
  third-party actions, can mint a token for any audience. Keep deploy jobs
  to pinned actions.
- **tuist-ops** runs the JIT access policy service, so whoever deploys it
  controls who is granted production access. Treat
  `tuist-ops-deployment.yml` as privileged despite its namespace scope.
- **MDM** deploys any branch to production through its `ref` input, by
  design, for hardware validation; it has no production source guard. Its
  namespace scope and own vault bound the damage to the MDM namespace.
- **Canary** deploys of a `commit_sha` are not source-guarded, as for the
  server; the guard covers production.
- **The x509 admin certificates** CI read until now remain valid until the
  cluster CAs are rotated (see "Revoke the old credentials").

## Rollout

Every step that touches a cluster, 1Password or GitHub settings is done by a
person, in this order. The repository change is four commits on main, pushed
separately, so that no deploy workflow switches to OIDC before its cluster
trusts it, canary, production and Atlas roll only after staging is proven,
and no chart moves to a per-app store before that store exists:

1. `trust GitHub OIDC for CI deployers and scope the ESO stores`: the
   ClusterClass patch and variables, staging's Cluster CR values, the RBAC
   and admission manifests, the store conditions, the admin-vault script
   changes, the mgmt workflows' switch to `tuist-k8s-mgmt-admin`, the
   `kube-oidc` action and `clusters.json`.
2. `trust GitHub OIDC on canary, production and Atlas`: those three Cluster
   CRs only.
3. `deploy workflows authenticate to clusters with GitHub OIDC`, with the
   production source guards and the Linux image stager's own namespace.
4. `give CI-deployed apps their own 1Password vaults`: the per-app
   SecretStores, the charts that use them, the shorter ClusterSecretStore
   list and the inbox worker's own token.

### Sequencing with other changes

- **API server audit log** (`apiServerAuditLog`, from the platform hardening
  work) is already on main and off by default, so it rolled nothing. Commit 1
  adds its `authentication-config` flag and volume to the shared
  `KubeadmControlPlaneKubeletAddressTypes` and `ApiServerExtraVolumes`
  templates (see [clusters/README.md](clusters/README.md)), and
  `mise run k8s:lint-clusterclass-patches` fails if either feature drops the
  other's entries. Turning the audit log on for a cluster rolls its control
  plane again; to roll once, set `apiServerAuditLog: true` in the same Cluster
  CR change that sets the OIDC variables.
- **CI hardening** (production source guard, step-scoped 1Password token,
  SHA-pinned actions) sits directly below these commits on main. The
  workflow commit's new `actions/checkout` steps use the same pin, and it
  removes the `1password/install-cli-action` steps the pinning touched.

### Before commit 1: admin vaults

Commit 1 changes `bootstrap-workload.sh`, `prepare-fleet-host.sh`,
`prepare-fleet-ssh-key.sh` and `mgmt-cluster-apply.yml` to read the admin kubeconfig from
`tuist-k8s-<env>-admin`, so those vaults and their reader must exist first.

1. Create vaults `tuist-k8s-staging-admin`, `tuist-k8s-canary-admin`,
   `tuist-k8s-production-admin`, `tuist-k8s-mgmt-admin` and
   `atlas-k8s-production-admin`, readable by the founders' accounts only. No
   ESO service account gets access.
2. **Copy** `kubeconfig: tuist-<env>` and `kubeconfig: tuist-mgmt` into them
   (`op document get … | op document create … --vault …-admin`). Keep the
   originals: the workload deploy workflows read them until commit 3 lands.
3. Create a new 1Password service account that can read only
   `tuist-k8s-mgmt-admin`. Store its token as `OP_SERVICE_ACCOUNT_TOKEN` in
   the `mgmt-cluster-apply` GitHub environment (used by
   `mgmt-cluster-apply.yml`, which reads nothing else from 1Password),
   replacing the token there, in the same
   minute you push commit 1: the old token cannot read the new vault, the
   new one cannot read the old. Do not grant an existing service account
   access to the admin vault: the mgmt ESO token would then read
   cluster-admin again.

### Commit 1: trust on staging, RBAC and stores

1. Push. `mgmt-cluster-apply.yml` applies the ClusterClass; Flux then
   reconciles the staging Cluster CR, which **rolls the staging control
   plane** to add the authentication config. Canary, production and Atlas
   render unchanged until commit 2. Watch it with
   `kubectl --context tuist-k8s-staging get kcp -A -w` on the mgmt cluster,
   or the Cluster's `ControlPlaneReady` condition.
2. Check the manifests against a disposable API server first (no cluster
   credential; `.github/workflows/mgmt-cluster-tests.yml` runs it too):
   `KUBEBUILDER_ASSETS="$(setup-envtest use 1.36.0 -p path)" infra/mise/tasks/k8s/test-ci-deployers.sh`.
   Then on each env, with the admin kubeconfig (break-glass, from your own
   1Password session). RBAC naming groups no token carries yet is inert, so
   canary, production and Atlas can be applied now. First check that no
   running pod in the six app namespaces breaks Pod Security `baseline`
   (production only; prints nothing when they all comply):

   ```bash
   for ns in slack noora typesense mdm tuist-ops luft; do
     kubectl label --dry-run=server --overwrite ns "$ns" pod-security.kubernetes.io/enforce=baseline
   done 2>&1 | grep -i warning
   sed -e 's/__NAMESPACE__/<tuist-staging|tuist-canary|tuist>/g' -e 's/__ENV__/<env>/g' infra/k8s/mgmt/ci-deployers.yaml | kubectl apply -f -
   kubectl apply -f infra/k8s/mgmt/ci-deployers-staging.yaml      # staging only
   kubectl apply -f infra/k8s/mgmt/ci-deployers-production.yaml   # production only
   kubectl apply -f infra/k8s/atlas/ci-deployers.yaml              # Atlas cluster
   kubectl get validatingadmissionpolicy -o custom-columns=N:.metadata.name,T:.status.typeChecking
   # The announcers' Roles moved to tuist-runners; apply does not remove the old ones.
   kubectl -n <tuist-staging|tuist-canary|tuist> delete role,rolebinding \
     tuist-ci-runner-image-announcer tuist-ci-runner-base-announcer --ignore-not-found
   ```

3. Prove OIDC end to end on staging. Staging accepts branch runs, so push
   commit 3 to a branch and dispatch a staging workflow from it, for example
   `cnpg-restore-drill.yml` with `environment=staging`, and check that it
   authenticates as `github-actions:server-k8s-staging:cnpg-restore-drill.yml`
   (`kubectl auth whoami` in a debug step, or the API server log). Also
   dispatch `pulse-deployment.yml` for staging from the branch: it exercises
   the `observability` admission policies against a real deploy.

### Namespace conditions on the stores

Apply after checking that no ExternalSecret would fall outside the list
(checked for all three envs on 2026-12-23, when no live store had the
conditions yet):

```bash
kubectl get externalsecrets -A -o json \
  | jq -r '.items[] | select(.spec.secretStoreRef.name=="onepassword") | .metadata.namespace' | sort -u
VAULT_NAME=tuist-k8s-<env> APP_NAMESPACE=<tuist-staging|tuist-canary|tuist> \
  envsubst '${VAULT_NAME} ${APP_NAMESPACE}' \
  < infra/k8s/mgmt/bootstrap/onepassword-secretstore.yaml | kubectl apply -f -
kubectl get clustersecretstore onepassword   # Ready
kubectl get externalsecrets -A | grep -v SecretSynced   # nothing new
```

On mgmt, list its ExternalSecrets the same way (flux-system, cloudflare-operator
and observability are the ones in the repository) and
`kubectl apply -f infra/k8s/mgmt/external-secrets.yaml`. On Atlas, re-apply the
store from `atlas/onboarding.md` §4.

Apply it from commit 1's tree now; commit 4 shortens the list again.

### Commit 2: trust on canary, production and Atlas

Only after staging rolled and authenticated a branch run.

1. Fill the `atlas-production` endpoint and CA in
   `.github/actions/kube-oidc/clusters.json` from Atlas's
   `kube-public/cluster-info` (staging, canary and production are filled).
   It is empty today, so `atlas-release.yml` fails at the kube-oidc step
   with a clear error until this is done. Push it with commit 2.
2. Push. Flux rolls the canary, production and Atlas control planes. Watch
   each `ControlPlaneReady` condition; roll production last if you prefer by
   pushing its Cluster CR separately.

### Commit 3: switch the workflows

1. Set the deployment-branch policy of `server-k8s-canary`,
   `server-k8s-production` and `production` to main only if it is not already;
   the API server checks the ref too, but the environment rule stops a branch
   job before it starts. Check all of them:
   `gh api repos/tuist/tuist/environments --jq '.environments[] | [.name, .deployment_branch_policy, ([.protection_rules[].type] | join(","))]'`.
2. Push commit 3 to main. Watch the next staging, canary and production
   deploys; the first canary deploy exercises the cluster-admin path, the
   next Slack or Typesense deploy the namespace path, and the next Linux
   runner image release the `tuist-linux-image-staging` namespace. The first
   production server deploy after it removes the pre-pull DaemonSets earlier
   releases left in `tuist`.

### Before commit 4: per-app vaults

Ship the prerequisite manifests and named SecretStore read access first.
This leaves current workflows, chart store references, shared-store namespace
conditions and Pulse's ClusterSecretStore read grant unchanged. Review the
`CI deployers apply` plan and approve the RBAC through its existing reviewer
gate. A person still needs to seed each namespace's token and apply the store
manifests below; that workflow applies RBAC only.

Pushing commit 4 deploys Slack, Typesense, tuist-ops, MDM and Pulse
with ExternalSecrets that read their app's own `ClusterSecretStore`, limited by
`conditions` to the app's namespace, so each store must be Ready first. Not a
namespaced `SecretStore`: that one reads its token from the app's namespace,
where the app's deployer can read it, directly or by mounting it in a pod.

1. Create the vaults and copy the items (copy, keep the originals until
   step 4 below):

   | Vault | Items, from `tuist-k8s-<env>` |
   | --- | --- |
   | `tuist-k8s-<staging, canary, production>-observability` | `PULSE_TOKEN`, `PULSE_S3_CREDENTIALS`, `PULSE_SENTRY_WRITER`, `PULSE_SYMPTOMS_READER` |
   | `tuist-k8s-production-slack` | `SLACK_INVITATION_APP` |
   | `tuist-k8s-production-typesense` | `TYPESENSE_API_KEY`, `SEARCH_GITHUB_TOKEN` |
   | `tuist-k8s-production-mdm` | `MDM`, `MDM_PG_BACKUP`, `TUIST_OPS_BOT` |
   | `tuist-k8s-production-tuist-ops` | `TUIST_OPS_BOT`, `TUIST_OPS_PG_BACKUP` |
   | `atlas-inbox-worker` | `cloudflare-inbox-worker` (from `atlas-k8s-production`) |

   Bootstrap Luft separately using [Luft production vault](onboarding.md#luft-production-vault).
   Its token lives in the Luft vault and its store has its own manifest.

2. For each vault, create a 1Password service account that can read only
   that vault, and keep its token in `Founders`. Put the app tokens in
   `onepassword`, named after their app, and apply the stores
   ([Luft's](mgmt/bootstrap/luft-onepassword.yaml) is the model):

   ```bash
   kubectl -n onepassword create secret generic <app>-onepassword-sa-token \
     --from-literal=token="$(op read 'op://Founders/<item>/credential')"
   sed 's/__ENV__/<env>/g' infra/k8s/mgmt/app-secret-stores.yaml | kubectl apply -f -   # every env
   kubectl apply -f infra/k8s/mgmt/app-secret-stores-production.yaml                       # production
   kubectl get clustersecretstore   # every onepassword store Ready
   ```

   Store the `atlas-inbox-worker` token as secret
   `ATLAS_INBOX_WORKER_OP_SERVICE_ACCOUNT_TOKEN` of the `production` GitHub
   environment.
3. Push commit 4. Watch the Slack, Typesense, tuist-ops and MDM
   deploys it starts (dispatch MDM and tuist-ops if no path triggered them),
   `pulse-production-deployment.yml` for all three envs, and an OpenObserve
   dispatch: every ExternalSecret must stay `SecretSynced`.
4. Re-apply the ClusterSecretStore from commit 4's tree ("Namespace
   conditions on the stores"), which drops `observability`, `slack`,
   `typesense`, `mdm` and `tuist-ops`, and re-apply
   `ci-deployers.yaml`, which drops Pulse's ClusterSecretStore read. Then
   delete the copied items from `tuist-k8s-<env>` except those another
   namespace still reads (`kubectl get externalsecrets -A -o json` lists
   every key in use).

### Retire the old kubeconfig items

After a full deploy cycle on OIDC, confirm nothing in CI still reads a
workload kubeconfig from an env vault. This must print only
`mgmt-cluster-apply.yml`, reading
`kubeconfig: tuist-mgmt` from `tuist-k8s-mgmt-admin`, and `flux-diff.yml`,
which reads its read-only `kubeconfig: tuist-mgmt-flux-diff` from
`tuist-k8s-mgmt-ci` (`mgmt/flux-diff-rbac.yaml`):

```bash
rg -n 'op document get "kubeconfig: ' .github/workflows
```

Then **delete** (not archive: archived items stay readable to the vault's
service accounts) `kubeconfig: tuist-<env>` and `kubeconfig: tuist-mgmt` from
the env vaults (the copies in the `-admin` vaults stay), and
`kubeconfig: atlas-production` (the old SA-token kubeconfig) from
`atlas-k8s-production`.

### Revoke the old credentials

Only after a full deploy cycle on OIDC and commit 4:

1. Remove `OP_SERVICE_ACCOUNT_TOKEN` from the `server-k8s-<env>` GitHub
   environments, and the repository secret `ATLAS_OP_SERVICE_ACCOUNT_TOKEN`.
2. Delete the long-lived deployer identities, which revokes their tokens, and
   the grants of the removed `eso-token-refresh.yml`, which the RBAC apply
   does not prune:

   ```bash
   kubectl delete clusterrole,clusterrolebinding tuist-ci-eso-token-refresh
   kubectl -n onepassword delete role,rolebinding tuist-ci-eso-token-refresh
   kubectl -n platform delete role,rolebinding tuist-ci-eso-token-refresh
   kubectl -n <app ns> delete secret github-actions-deployer-token
   kubectl -n <app ns> delete serviceaccount github-actions-deployer
   kubectl delete clusterrolebinding github-actions-deployer-cluster
   # Atlas:
   kubectl -n atlas-production delete secret github-actions-deployer-token
   kubectl -n atlas-production delete serviceaccount github-actions-deployer
   kubectl delete clusterrolebinding atlas-github-actions-deployer
   ```

3. Rotate every 1Password service-account token CI held until now:
   - each env's ESO token (staging, canary, production), as in
     [Rotate an ESO token](../credential-rotation.md#rotate-an-eso-token);
   - Atlas's ESO token (`atlas-k8s-production-sa`, formerly also
     `ATLAS_OP_SERVICE_ACCOUNT_TOKEN`), re-stamped on Atlas as in
     `atlas/onboarding.md` §4;
   - the mgmt token the `mgmt-cluster-apply` environment held before commit
     1 (it read `tuist-k8s-mgmt`, which held `kubeconfig: tuist-mgmt`):
     revoke it in 1Password; nothing uses it now.
4. The x509 admin certificates that CI read cannot be revoked. The copies in
   the `-admin` vaults are those same certificates, so the break-glass
   credential is itself one CI held. Rotating the cluster CAs (a
   control-plane operation per cluster) is the only full remedy; afterwards,
   store the new admin kubeconfigs in the `-admin` vaults. Decide whether that
   is warranted; until then they remain valid until their expiry.

### Rollback

Revert commit 3: the workflows read the kubeconfig from 1Password again
(restore the `OP_SERVICE_ACCOUNT_TOKEN` environment secret and the vault item
first if 'Retire' or 'Revoke' already ran). Commits 1 and 2 are inert without
commit 3; reverting either rolls the affected control planes again. Revert
commit 4 and re-apply commit 1's ClusterSecretStore together: the charts
return to the env-wide store, which must list their namespaces again.
