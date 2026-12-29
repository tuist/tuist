# App vault stores

Keep vault credentials in `onepassword`, never in an app namespace. Slack,
Typesense, MDM and Tuist Ops deployers can read or mount their namespace's
Secrets. Giving them a vault token lets a compromised job keep reading that
vault after its GitHub OIDC credential expires.

`mgmt/app-secret-stores.yaml` defines `onepassword-observability` on each
workload cluster. `mgmt/app-secret-stores-production.yaml` defines
`onepassword-{slack,typesense,mdm,tuist-ops}` on production. Each
ClusterSecretStore uses `onepassword/<app>-onepassword-sa-token` and permits
only its app namespace plus trusted `onepassword` for token self-sync. The
`tuist-ci-externalsecret-items` admission policy also prevents scoped deployers
from requesting `ESO_SERVICE_ACCOUNT_TOKEN`, including through extraction.
Neither app deployers nor app workloads have rights in `onepassword`.

The app vault contains `ESO_SERVICE_ACCOUNT_TOKEN/credential`, a read-only
service account token for that vault only. Its central ExternalSecret uses
`OnChange`, `Merge` and `Retain`, matching Luft: bootstrap the Secret once,
then force-sync it during rotation. Deleting the sync object retains the token.

## Bootstrap before switching consumers

Ship the manifests and bootstrap task first, without the chart or Pulse
workflow switches. A person runs the task on their Mac, staging first, then
canary, then production. Agents must not retrieve the admin kubeconfigs or
run this script. These commands assume the reviewed prerequisites commit is
checked out, `op`, `kubectl` and `jq` are installed, and 1Password's human
account has access to the existing vaults.

```bash
bash <<'BASH'
set -euo pipefail
set +x
unset OP_SERVICE_ACCOUNT_TOKEN OP_CONNECT_HOST OP_CONNECT_TOKEN
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
chmod 700 "$d"
export KUBECONFIG="$d/admin.yaml"
umask 077
for env in staging canary production; do
  op document get "kubeconfig: tuist-$env" --account tuist.1password.com \
    --vault "tuist-k8s-$env-admin" > "$KUBECONFIG"
  bash infra/mise/tasks/k8s/bootstrap-app-secret-stores.sh "$env"
done
BASH
```

The task verifies the cluster's environment and each token's vault access,
copies the existing `Founders/ESO tuist-k8s-<env>-<app>/credential` into the
app vault if the token item is missing, seeds absent central Secrets, applies
the stores and waits for Ready. A rerun does not replace existing tokens.
It never switches a consumer or deletes an old credential. Service accounts
must have `read_items` only; the vault-list check verifies vault isolation,
not whether the account also has item-write permissions.

Once all seven stores and their token syncs are Ready, ship the consumer
switches. Watch Slack, Typesense, MDM, Tuist Ops and all three Pulse deploys;
also reconcile Pulse Grafana and OpenObserve where installed. Management's
Pulse explicitly stays on the shared store. Confirm fresh successful syncs
and healthy workloads before cleanup.

## Remove old copies before rotating

With the same temporary human admin kubeconfig, run the task for the matching
environment with `--cleanup`. It refuses if a namespace has no consumers, any
consumer still names another store, or an old token-sync object remains.
It forces every consumer to refresh and requires a newer Ready refresh before
deleting the obsolete namespaced `SecretStore/onepassword` and
`Secret/onepassword-sa-token`. Repeat for staging, canary and production.

```bash
bash infra/mise/tasks/k8s/bootstrap-app-secret-stores.sh production --cleanup
```

Do not roll a chart back across the store cutover after cleanup. Keep the
central store reference when rolling application images back. Leave the shared
store's namespace conditions and source items alone until the separate broader
migration proves every remaining consumer has moved, including workloads
outside these charts.

Rotate the four production app tokens using the [app token rotation
plan](https://ampcode.com/artifacts/app-token-rotation-plan-507d7279-62a4-42e5-8f68-ba2342dbaf34).
Use a one-hour overlap, update the four vault items, force-sync the four central
token ExternalSecrets, then restart `platform/platform-external-secrets` once.
Force fresh app syncs after the restart and verify again after old tokens
expire. Never revoke a newly rotated service account by mistake. The three
observability tokens remain in use; do not retire them without replacements.
Luft has its own cleanup and rotation and is not part of this batch.

## Verify without real credentials

`test-ci-deployers.sh` uses real client identities against disposable Kubernetes
to check token reads, pod rights and admission denials. `test-app-secret-stores.sh`
uses the real ESO controller and CRDs with a fake provider to check store
namespace conditions and rendered app Secret contents. The fake provider tests
Kubernetes reconciliation, not live 1Password authentication. Both tests require
explicit disposable envtest binaries; the latter also requires `ESO_BINARY`
and `ESO_CRDS` for the pinned External Secrets version.
