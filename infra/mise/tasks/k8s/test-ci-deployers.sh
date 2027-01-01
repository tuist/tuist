#!/usr/bin/env bash
#MISE description="Check the GitHub Actions deployer RBAC and the admission policies, the write-tier fence included, against a disposable API server"

# Starts a throwaway etcd and kube-apiserver (envtest binaries from
# $KUBEBUILDER_ASSETS), applies infra/k8s/mgmt/ci-deployers*.yaml with a
# fixture that reproduces the live hazards (k8s-monitoring's alloy-operator
# ServiceAccount with cluster-wide `*` on Secrets and RBAC, and a chart role
# aggregating `pods/ephemeralcontainers` into `edit`), then acts as each
# deployer. Each deployer is an x509 client certificate whose organizations are
# exactly the groups the GitHub OIDC mapping gives that workflow, so RBAC and
# the admission policies see the same userInfo they see in production. Last, it
# enforces the write-tier fence (infra/helm/pomerium) and acts as an elevated
# person: the escalations are refused and the incident actions still work.
# The maintenance actions run for real too, on a loop-mounted XFS and a private
# bpffs path, so this needs Linux, passwordless sudo, xfsprogs, helm, jq and yq.
# Never point this at a real cluster: it uses no kubeconfig but its own.
#
#   KUBEBUILDER_ASSETS="$(setup-envtest use 1.36.0 -p path)" \
#     infra/mise/tasks/k8s/test-ci-deployers.sh

set -euo pipefail

: "${KUBEBUILDER_ASSETS:?set KUBEBUILDER_ASSETS to envtest binaries (setup-envtest use 1.36.0 -p path)}"
ROOT="$(git rev-parse --show-toplevel)"
work="$(mktemp -d)"
host=""
pids=()
cleanup() { [[ -z "${host:-}" ]] || { sudo umount "$host/cache" 2>/dev/null || true; sudo rm -rf "$host"; }; for p in "${pids[@]}"; do kill -9 "$p" 2>/dev/null || true; done; wait 2>/dev/null || true; rm -rf "$work"; }
trap cleanup EXIT

port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }
etcd_port="$(port)"; peer_port="$(port)"; api_port="$(port)"

cd "$work"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=test-ca -keyout ca.key -out ca.crt 2>/dev/null
openssl genrsa -out sa.key 2048 2>/dev/null
openssl rsa -in sa.key -pubout -out sa.pub 2>/dev/null
# client <name> <CN> [O...]: a client certificate for one identity.
client() {
  local name="$1" cn="$2" subj; shift 2
  subj="/CN=$cn"; for o in "$@"; do subj="$subj/O=$o"; done
  openssl req -newkey rsa:2048 -nodes -subj "$subj" -keyout "$name.key" -out "$name.csr" 2>/dev/null
  openssl x509 -req -in "$name.csr" -CA ca.crt -CAkey ca.key -CAcreateserial -days 1 -out "$name.crt" 2>/dev/null
}
client admin admin system:masters

"$KUBEBUILDER_ASSETS/etcd" --data-dir etcd --listen-client-urls "http://127.0.0.1:$etcd_port" \
  --advertise-client-urls "http://127.0.0.1:$etcd_port" --listen-peer-urls "http://127.0.0.1:$peer_port" \
  --initial-advertise-peer-urls "http://127.0.0.1:$peer_port" --initial-cluster "default=http://127.0.0.1:$peer_port" \
  >etcd.log 2>&1 &
pids+=($!)
"$KUBEBUILDER_ASSETS/kube-apiserver" --etcd-servers "http://127.0.0.1:$etcd_port" \
  --bind-address 127.0.0.1 --secure-port "$api_port" --cert-dir serving \
  --client-ca-file ca.crt --authorization-mode RBAC \
  --service-account-issuer https://kubernetes.default.svc --service-account-key-file sa.pub \
  --service-account-signing-key-file sa.key --service-cluster-ip-range 10.0.0.0/24 \
  --allow-privileged=true --disable-admission-plugins ServiceAccount >apiserver.log 2>&1 &
pids+=($!)

kc() { # kc <identity> kubectl-args...
  local who="$1"; shift
  "$KUBEBUILDER_ASSETS/kubectl" --server "https://127.0.0.1:$api_port" --insecure-skip-tls-verify \
    --client-certificate "$work/$who.crt" --client-key "$work/$who.key" "$@"
}
for _ in $(seq 120); do kc admin get --raw /readyz >/dev/null 2>&1 && break; sleep 0.5; done
kc admin get --raw /readyz >/dev/null || { tail -20 apiserver.log; exit 1; }

failures=0
check() { # check <description> <expected> <actual>
  if [[ "$2" == "$3" ]]; then echo "ok   $1"; else
    echo "FAIL $1: expected $2, got $3"; failures=$((failures + 1))
    [[ -s "$work/out" ]] && sed 's/^/     /' "$work/out" | tail -3
  fi
  : >"$work/out"
}
can() { local who="$1"; shift; kc "$who" auth can-i "$@" 2>/dev/null; } # can <identity> auth-can-i-args...
# admits <identity> <manifest-file>: does the API server accept it (dry run)?
admits() { if kc "$1" create --dry-run=server -f "$2" >"$work/out" 2>&1; then echo yes; else echo no; fi; }

# --- Fixture: the cluster the manifests land on --------------------------------
for ns in onepassword platform tuist-sandboxes tuist-runners kube-sensitive; do kc admin create namespace "$ns" >/dev/null; done
# Schemaless stand-ins for the CRDs the checks name. Without one, `auth can-i`
# answers "no" for an unknown type, so a deny check would pass vacuously.
crd() { # crd <plural> <group> <Kind> [scope]
  printf 'apiVersion: apiextensions.k8s.io/v1\nkind: CustomResourceDefinition\nmetadata: {name: %s.%s}\nspec:\n  group: %s\n  scope: %s\n  names: {kind: %s, plural: %s}\n  versions: [{name: v1, served: true, storage: true, schema: {openAPIV3Schema: {type: object, x-kubernetes-preserve-unknown-fields: true}}}]\n---\n' \
    "$1" "$2" "$2" "${4:-Namespaced}" "$3" "$1"
}
{
  crd externalsecrets external-secrets.io ExternalSecret
  crd secretstores external-secrets.io SecretStore
  crd clustersecretstores external-secrets.io ClusterSecretStore Cluster
  crd pushsecrets external-secrets.io PushSecret
  crd certificates cert-manager.io Certificate
  crd certificaterequests cert-manager.io CertificateRequest
  crd issuers cert-manager.io Issuer
  crd clusters postgresql.cnpg.io Cluster
  crd objectstores barmancloud.cnpg.io ObjectStore
  crd ciliumnetworkpolicies cilium.io CiliumNetworkPolicy
  crd runnerpools tuist.dev RunnerPool
} | kc admin apply -f - >/dev/null
for _ in $(seq 60); do kc admin get secretstores.external-secrets.io -A >/dev/null 2>&1 && kc admin get ciliumnetworkpolicies.cilium.io -A >/dev/null 2>&1 && break; sleep 0.5; done
kc admin apply -f - >/dev/null <<'EOF'
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: test-edit-live-debug
  labels: {rbac.authorization.k8s.io/aggregate-to-edit: "true"}
rules:
  - {apiGroups: [""], resources: ["pods/ephemeralcontainers"], verbs: ["get", "update", "patch"]}
EOF
sed -e 's/__NAMESPACE__/tuist-staging/g' -e 's/__ENV__/staging/g' "$ROOT/infra/k8s/mgmt/ci-deployers.yaml" | kc admin apply -f - >/dev/null
kc admin apply -f "$ROOT/infra/k8s/mgmt/ci-deployers-staging.yaml" >/dev/null
kc admin apply -f "$ROOT/infra/k8s/mgmt/ci-deployers-production.yaml" >/dev/null
kc admin apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: ServiceAccount
metadata: {name: k8s-monitoring-alloy-operator, namespace: observability}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata: {name: test-alloy-operator}
rules:
  - {apiGroups: [""], resources: ["secrets", "serviceaccounts"], verbs: ["*"]}
  - {apiGroups: ["rbac.authorization.k8s.io"], resources: ["clusterroles", "clusterrolebindings"], verbs: ["*"]}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata: {name: test-alloy-operator}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: test-alloy-operator}
subjects: [{kind: ServiceAccount, name: k8s-monitoring-alloy-operator, namespace: observability}]
---
apiVersion: v1
kind: Pod
metadata: {name: pulse-0, namespace: observability}
spec: {containers: [{name: pulse, image: pulse}]}
---
apiVersion: v1
kind: ServiceAccount
metadata: {name: tuist-macos-sandboxd, namespace: tuist-sandboxes}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata: {name: tuist-tuist-macos-sandbox-reader, namespace: tuist-sandboxes}
rules: [{apiGroups: [""], resources: ["configmaps"], verbs: ["get"]}]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: tuist-tuist-macos-sandbox-reader, namespace: tuist-sandboxes}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: tuist-tuist-macos-sandbox-reader}
subjects: [{kind: ServiceAccount, name: tuist-macos-sandboxd, namespace: tuist-sandboxes}]
---
apiVersion: apps/v1
kind: DaemonSet
metadata: {name: tuist-macos-sandboxd-runners, namespace: tuist-sandboxes}
spec:
  selector: {matchLabels: {app: sandboxd}}
  template:
    metadata: {labels: {app: sandboxd}}
    spec: {serviceAccountName: tuist-macos-sandboxd, containers: [{name: sandboxd, image: sandboxd}]}
EOF

# The identities GitHub OIDC gives each workflow (clusterclass-tuist.yaml).
ci_identity() { client "$1" "github-actions:server-k8s-staging:$1.yml" github-actions "github-actions:workflow:$1.yml"; }
declare -A scoped=(
  [pulse-deployment]=observability [pulse-metric-split]=observability [slack-deployment]=slack
  [noora-storybook-deployment]=noora [typesense-deployment]=typesense [mdm-deployment]=mdm
  [tuist-ops-deployment]=tuist-ops [luft-server-deployment]=luft
  [vm-registry-deployment]=vm-image-registry
  [luft-git-deployment]=luft [symptoms-deployment]=symptoms-staging)
for wf in "${!scoped[@]}" staging-sandbox-ownership server-deployment ci-deployers-apply cluster-maintenance; do ci_identity "$wf"; done
ci_identity pulse-rebalance
check "retired Pulse rebalance cannot create pods" no "$(can pulse-rebalance create pods -n observability)"
ci_identity runner-image-base-announce
ci_identity macos-xcode-image
ci_identity runner-image-release

# Symptoms reads only the Pulse CA's CertificateRequests in observability.
wf=symptoms-deployment
check "symptoms: list CertificateRequests in observability" yes "$(can "$wf" list certificaterequests.cert-manager.io -n observability)"
check "symptoms: cannot change CertificateRequests" no "$(can "$wf" create certificaterequests.cert-manager.io -n observability)"
check "symptoms: cannot read Secrets in observability" no "$(can "$wf" get secrets -n observability)"
check "symptoms: cannot read Certificates in observability" no "$(can "$wf" get certificates.cert-manager.io -n observability)"
check "symptoms: no CertificateRequests elsewhere" no "$(can "$wf" list certificaterequests.cert-manager.io -n tuist-staging)"

# Its chart's two ClusterRoles and their bindings, and nothing else cluster-wide.
cr() { # cr <file> <name> <rules-json> [labels-json]
  local labels='{}'
  [[ $# -lt 4 ]] || labels="$4"
  printf '{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRole","metadata":{"name":"%s","labels":%s},"rules":%s}' \
    "$2" "$labels" "$3" >"$work/$1"
}
crb() { # crb <file> <name> <role> <subject-json>
  printf '{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRoleBinding","metadata":{"name":"%s"},"roleRef":{"apiGroup":"rbac.authorization.k8s.io","kind":"ClusterRole","name":"%s"},"subjects":[%s]}' \
    "$2" "$3" "$4" >"$work/$1"
}
events='[{"apiGroups":["","events.k8s.io"],"resources":["events"],"verbs":["get","list","watch"]}]'
reader=symptoms-symptoms-staging-events-reader
sa='{"kind":"ServiceAccount","name":"symptoms","namespace":"symptoms-staging"}'
cr own-cr.json "$reader" "$events"
cr wider-cr.json "$reader" '[{"apiGroups":[""],"resources":["secrets"],"verbs":["get"]}]'
cr other-cr.json symptoms-other "$events"
cr aggregate-cr.json "$reader" "$events" '{"rbac.authorization.k8s.io/aggregate-to-edit":"true"}'
check "symptoms: its events ClusterRole" yes "$(admits "$wf" "$work/own-cr.json")"
check "symptoms: a ClusterRole with permissions it lacks" no "$(admits "$wf" "$work/wider-cr.json")"
check "symptoms: a ClusterRole under another name" no "$(admits "$wf" "$work/other-cr.json")"
check "symptoms: a ClusterRole aggregating into edit" no "$(admits "$wf" "$work/aggregate-cr.json")"
kc admin apply -f "$work/own-cr.json" >/dev/null
crb own-crb.json "$reader" "$reader" "$sa"
crb other-subject.json "$reader" "$reader" '{"kind":"User","name":"attacker","apiGroup":"rbac.authorization.k8s.io"}'
crb admin-crb.json "$reader" cluster-admin "$sa"
check "symptoms: bind its ClusterRole to its ServiceAccount" yes "$(admits "$wf" "$work/own-crb.json")"
check "symptoms: bind its ClusterRole to someone else" no "$(admits "$wf" "$work/other-subject.json")"
check "symptoms: bind cluster-admin" no "$(admits "$wf" "$work/admin-crb.json")"
check "symptoms: list and watch ClusterRoleBindings for helm --wait" yesyes "$(can "$wf" list clusterrolebindings)$(can "$wf" watch clusterrolebindings)"
check "symptoms: update its ClusterRole" yes "$(can "$wf" update "clusterroles/$reader")"
check "symptoms: delete another ClusterRole" no "$(can "$wf" delete clusterroles/cluster-admin)"
check "symptoms: update another ClusterRoleBinding" no "$(can "$wf" update clusterrolebindings/tuist-ci-cluster-admin)"

# Base publication is independent of runner-release readiness. Its OIDC
# identity may announce immutable bases, never mark runners ready or launch
# workloads. Test actual API authorization rather than just the YAML shape.
wf=runner-image-base-announce
# The announcements live next to the RunnerPools, in tuist-runners.
check "base announcer: read RunnerPools" yes "$(can "$wf" list runnerpools.tuist.dev -A)"
check "base announcer: create base ConfigMap" yes "$(can "$wf" create configmaps -n tuist-runners)"
check "base announcer: patch its base announcement" yes "$(can "$wf" patch configmap/tuist-upcoming-runner-bases -n tuist-runners)"
check "base announcer: cannot edit runner readiness" no "$(can "$wf" patch configmap/tuist-upcoming-runner-images -n tuist-runners)"
check "base announcer: cannot change RunnerPools" no "$(can "$wf" patch runnerpools.tuist.dev -n tuist-runners)"
check "base announcer: cannot create Pods" no "$(can "$wf" create pods -n tuist-runners)"
check "base announcer: cannot read Secrets" no "$(can "$wf" get secrets -n tuist-runners)"
check "base announcer: cannot mint tokens" no "$(can "$wf" create serviceaccounts --subresource=token -n tuist-runners)"
check "base announcer: cannot write RBAC" no "$(can "$wf" create rolebindings.rbac.authorization.k8s.io -n tuist-runners)"

# A Layer 1 bundle build reads only the simulators CI uses on it.
wf=macos-xcode-image
check "image build: get the warm simulators" yes "$(can "$wf" get configmap/tuist-runner-warm-simulators -n tuist-runners)"
check "image build: cannot change them" no "$(can "$wf" patch configmap/tuist-runner-warm-simulators -n tuist-runners)"
check "image build: cannot read other ConfigMaps" no "$(can "$wf" get configmap/tuist-upcoming-runner-images -n tuist-runners)"
check "image build: cannot list ConfigMaps" no "$(can "$wf" list configmaps -n tuist-runners)"
check "image build: cannot read Secrets" no "$(can "$wf" get secrets -n tuist-runners)"

# The release announces upcoming images and runs the staging gate, which
# lists the announcement and golden-budget ConfigMaps in tuist-runners.
wf=runner-image-release
check "runner announcer: read RunnerPools and nodes" yesyes "$(can "$wf" list runnerpools.tuist.dev -A)$(can "$wf" list nodes)"
check "runner announcer: list ConfigMaps in tuist-runners" yes "$(can "$wf" list configmaps -n tuist-runners)"
check "runner announcer: create its announcement" yes "$(can "$wf" create configmaps -n tuist-runners)"
check "runner announcer: patch its announcement" yes "$(can "$wf" patch configmap/tuist-upcoming-runner-images -n tuist-runners)"
check "runner announcer: cannot edit base announcements" no "$(can "$wf" patch configmap/tuist-upcoming-runner-bases -n tuist-runners)"
check "runner announcer: no ConfigMaps in the server namespace" no "$(can "$wf" list configmaps -n tuist-staging)"
check "runner announcer: cannot list ConfigMaps cluster-wide" no "$(can "$wf" list configmaps -A)"
check "runner announcer: cannot read Secrets" no "$(can "$wf" get secrets -n tuist-runners)"
check "runner announcer: cannot change RunnerPools" no "$(can "$wf" patch runnerpools.tuist.dev -n tuist-runners)"

# --- Announcers write only their own announcement ----------------------------------
# RBAC cannot limit `create` by name, so the announcers' create would otherwise
# reach every ConfigMap: in the server's namespace the optional
# `<release>-clickhouse-tls-revert` ConfigMap ClickHouse merges last into
# config.d (TLS off, executable UDFs), and anywhere tart-kubelet or the staging
# gate select by label (`tuist.dev/runner-golden-budgets`, the announcement
# labels). An admission policy pins each identity to its name and label.
cm() { # cm <file> <namespace> <name> <labels-json>
  printf '{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"%s","namespace":"%s","labels":%s},"data":{"k":"v"}}' \
    "$3" "$2" "$4" >"$work/$1"
}
cm revert.json tuist-staging tuist-tuist-clickhouse-tls-revert '{}'
cm budget-server.json tuist-staging x '{"tuist.dev/runner-golden-budgets":"true"}'
cm budget-runners.json tuist-runners x '{"tuist.dev/runner-golden-budgets":"true"}'
cm bases.json tuist-runners tuist-upcoming-runner-bases '{"tuist.dev/upcoming-runner-bases":"true"}'
cm bases-budget.json tuist-runners tuist-upcoming-runner-bases '{"tuist.dev/upcoming-runner-bases":"true","tuist.dev/runner-golden-budgets":"true"}'
cm bases-as-images.json tuist-runners tuist-upcoming-runner-bases '{"tuist.dev/upcoming-runner-images":"true"}'
cm images.json tuist-runners tuist-upcoming-runner-images '{"tuist.dev/upcoming-runner-images":"true"}'
cm images-budget.json tuist-runners tuist-upcoming-runner-images '{"tuist.dev/upcoming-runner-images":"true","tuist.dev/runner-golden-budgets":"true"}'
cm other-runners.json tuist-runners tuist-runner-image-candidates '{"tuist.dev/runner-image-candidates":"true"}'
for wf in runner-image-base-announce runner-image-release; do
  check "$wf: cannot create the ClickHouse TLS revert ConfigMap" no "$(admits "$wf" "$work/revert.json")"
  check "$wf: cannot create a golden budget in the server namespace" no "$(admits "$wf" "$work/budget-server.json")"
  check "$wf: cannot create a golden budget in tuist-runners" no "$(admits "$wf" "$work/budget-runners.json")"
  check "$wf: cannot create another ConfigMap in tuist-runners" no "$(admits "$wf" "$work/other-runners.json")"
done
check "base announcer: create its announcement" yes "$(admits runner-image-base-announce "$work/bases.json")"
check "base announcer: cannot label its announcement a golden budget" no "$(admits runner-image-base-announce "$work/bases-budget.json")"
check "base announcer: cannot label its announcement as runner images" no "$(admits runner-image-base-announce "$work/bases-as-images.json")"
check "base announcer: cannot create the runner image announcement" no "$(admits runner-image-base-announce "$work/images.json")"
check "runner image announcer: create its announcement" yes "$(admits runner-image-release "$work/images.json")"
check "runner image announcer: cannot label its announcement a golden budget" no "$(admits runner-image-release "$work/images-budget.json")"
check "runner image announcer: cannot create the base announcement" no "$(admits runner-image-release "$work/bases.json")"
# Updates go through the same policy: patching its own ConfigMap must not add a label.
kc admin create -f "$work/bases.json" >/dev/null
relabels() { # relabels <identity> <label>: may it add the label to its existing announcement?
  if kc "$1" -n tuist-runners patch configmap tuist-upcoming-runner-bases --type merge --dry-run=server \
      -p "{\"metadata\":{\"labels\":{\"$2\":\"true\"}}}" >"$work/out" 2>&1; then echo yes; else echo no; fi
}
check "base announcer: patch its announcement's data" yes "$(if kc runner-image-base-announce -n tuist-runners patch configmap \
  tuist-upcoming-runner-bases --type merge --dry-run=server -p '{"data":{"27.2.stacked":"x"}}' >"$work/out" 2>&1; then echo yes; else echo no; fi)"
check "base announcer: cannot relabel its announcement a golden budget" no "$(relabels runner-image-base-announce tuist.dev/runner-golden-budgets)"

# --- Bound roles are explicit ------------------------------------------------------
# This API server runs no aggregation controller, so an aggregated role would
# look empty here while granting `admin` on a real cluster. Fail on the shape.
kc admin get clusterroles,roles,clusterrolebindings,rolebindings -A -o json >"$work/rbac.json"
check "roles bound to GitHub Actions groups: none aggregates, none is a built-in other than cluster-admin" "" "$(jq -r '
  (.items | map(select(.kind == "ClusterRole" or .kind == "Role")
    | {key: (.kind + "/" + (.metadata.namespace // "") + "/" + .metadata.name), value: (.aggregationRule != null)})
    | from_entries) as $aggregated
  | .items[] | select(.kind == "ClusterRoleBinding" or .kind == "RoleBinding")
  | select(any(.subjects[]?; .kind == "Group" and (.name | startswith("github-actions:"))))
  | (if .roleRef.kind == "ClusterRole" then "ClusterRole//" else "Role/" + .metadata.namespace + "/" end + .roleRef.name) as $role
  | select((.roleRef.kind == "ClusterRole" and (.roleRef.name | IN("admin", "edit", "view")))
      or $aggregated[$role] == true or (.roleRef.name == "cluster-admin" and .metadata.name != "tuist-ci-cluster-admin"))
  | .metadata.name + " -> " + $role' "$work/rbac.json")"

# --- No deployer below cluster-admin can take on another identity -----------------
for wf in "${!scoped[@]}" staging-sandbox-ownership; do
  ns="${scoped[$wf]:-tuist-sandboxes}"
  check "$wf: impersonate ServiceAccounts in $ns" no "$(can "$wf" impersonate serviceaccounts -n "$ns")"
  check "$wf: mint ServiceAccount tokens in $ns" no "$(can "$wf" create serviceaccounts --subresource=token -n "$ns")"
  check "$wf: add ephemeral containers in $ns" no "$(can "$wf" patch pods --subresource=ephemeralcontainers -n "$ns")"
  check "$wf: create SecretStores in $ns" no "$(can "$wf" create secretstores.external-secrets.io -n "$ns")"
  check "$wf: change SecretStore provider in $ns" no "$(can "$wf" patch secretstores.external-secrets.io/onepassword -n "$ns")"
  check "$wf: create PushSecrets in $ns" no "$(can "$wf" create pushsecrets.external-secrets.io -n "$ns")"
  check "$wf: write RoleBindings in $ns" no "$(can "$wf" create rolebindings.rbac.authorization.k8s.io -n "$ns")"
  # Symptoms may create its chart's bindings; the admission checks above hold it.
  [[ "$wf" == symptoms-deployment ]] ||
    check "$wf: write ClusterRoleBindings" no "$(can "$wf" create clusterrolebindings.rbac.authorization.k8s.io)"
  check "$wf: read Secrets outside its namespace" no "$(can "$wf" get secrets -n kube-sensitive)"
done

# The proven escalation: impersonate the operator and bind cluster-admin.
if kc pulse-deployment --as system:serviceaccount:observability:k8s-monitoring-alloy-operator \
    create clusterrolebinding escalate --clusterrole cluster-admin --user attacker --dry-run=server >/dev/null 2>&1; then
  check "pulse-deployment: bind cluster-admin as alloy-operator" denied admitted
else
  check "pulse-deployment: bind cluster-admin as alloy-operator" denied denied
fi
if kc pulse-deployment -n observability patch pod pulse-0 --subresource ephemeralcontainers --type merge \
    -p '{"spec":{"ephemeralContainers":[{"name":"x","image":"busybox","securityContext":{"privileged":true}}]}}' \
    --dry-run=server >/dev/null 2>&1; then
  check "pulse-deployment: privileged ephemeral container in pulse-0" denied admitted
else
  check "pulse-deployment: privileged ephemeral container in pulse-0" denied denied
fi

# --- The deployers can still deploy their charts ------------------------------------
for wf in "${!scoped[@]}"; do
  ns="${scoped[$wf]}"
  for r in deployments.apps statefulsets.apps cronjobs.batch jobs.batch secrets configmaps services \
      serviceaccounts persistentvolumeclaims ingresses.networking.k8s.io networkpolicies.networking.k8s.io \
      poddisruptionbudgets.policy externalsecrets.external-secrets.io certificates.cert-manager.io \
      clusters.postgresql.cnpg.io objectstores.barmancloud.cnpg.io ciliumnetworkpolicies.cilium.io; do
    check "$wf: create $r in $ns" yes "$(can "$wf" create "$r" -n "$ns")"
  done
  check "$wf: read pod logs in $ns" yes "$(can "$wf" get pods --subresource=log -n "$ns")"
done
check "server-deployment: cluster-admin" yes "$(can server-deployment '*' '*')"
check "ci-deployers-apply: cluster-admin" yes "$(can ci-deployers-apply '*' '*')"

# --- Secrets: readable only where the namespace holds nothing else -------------------
# observability also holds k8s-monitoring's Secrets (its Helm release state);
# Pulse keeps its own release state in ConfigMaps and may only create Secrets.
# The VM image registry does the same, so its deployer never reads the bucket key.
for wf in "${!scoped[@]}"; do
  ns="${scoped[$wf]}"
  if [[ "$ns" == observability || "$ns" == vm-image-registry ]]; then want=no; else want=yes; fi
  for verb in get list watch; do
    check "$wf: $verb Secrets in $ns" "$want" "$(can "$wf" "$verb" secrets -n "$ns")"
  done
done
check "tuist-ci-namespace-secrets is never bound in observability" "" "$(jq -r '.items[]
  | select(.kind == "RoleBinding" and .metadata.namespace == "observability" and .roleRef.name == "tuist-ci-namespace-secrets")
  | .metadata.name' "$work/rbac.json")"
# A 1Password token opens a whole vault and outlives the job, so no scoped
# deployer may reach the namespace a store keeps its token in: not by reading
# the Secret, and not by mounting it in a pod.
# shellcheck disable=SC2016 # $s is a yq variable, not a shell variable.
stores="$(yq -N '(select(.kind != "List"), .items[]?)
  | select(.kind == "SecretStore" or .kind == "ClusterSecretStore") | . as $s
  | .spec.provider.onepasswordSDK.auth.serviceAccountSecretRef
  | $s.metadata.name + " " + (.namespace // $s.metadata.namespace) + " " + .name' \
  "$ROOT"/infra/k8s/mgmt/bootstrap/*onepassword*.yaml "$ROOT"/infra/k8s/mgmt/app-secret-stores*.yaml)"
check "the 1Password stores" "onepassword onepassword-luft onepassword-mdm onepassword-observability onepassword-slack onepassword-tuist-ops onepassword-typesense" "$(cut -d' ' -f1 <<<"$stores" | sort | paste -sd' ')"
while read -r store ns name; do
  check "$store: token lives outside app namespaces" onepassword "$ns"
  kc admin create namespace "$ns" --dry-run=client -o yaml | kc admin apply -f - >/dev/null 2>&1
  kc admin -n "$ns" create secret generic "$name" --from-literal=token=synthetic >/dev/null
  for wf in "${!scoped[@]}"; do
    check "$wf: read the token of store $store" no "$(can "$wf" get "secrets/$name" -n "$ns")"
    check "$wf: create pods next to the token of store $store" no "$(can "$wf" create pods -n "$ns")"
    check "$wf: actual token GET for $store" denied "$(if kc "$wf" -n "$ns" get secret "$name" >"$work/out" 2>&1; then echo admitted; elif grep -q Forbidden "$work/out"; then echo denied; else echo error; fi)"
  done
done <<<"$stores"
pod() { # pod <file> <name> <pod-spec-json>
  printf '{"apiVersion":"v1","kind":"Pod","metadata":{"name":"%s","namespace":"observability"},"spec":%s}' "$2" "$3" >"$work/$1"
}
c='"containers":[{"name":"c","image":"busybox"'
pod own.json pulse-probe "{$c}],\"volumes\":[{\"name\":\"a\",\"secret\":{\"secretName\":\"pulse-auth\"}}]}"
pod helm-volume.json pulse-probe "{$c}],\"volumes\":[{\"name\":\"a\",\"secret\":{\"secretName\":\"sh.helm.release.v1.k8s-monitoring.v1\"}}]}"
pod projected.json pulse-probe "{$c}],\"volumes\":[{\"name\":\"a\",\"projected\":{\"sources\":[{\"secret\":{\"name\":\"alloy-credentials\"}}]}}]}"
pod env.json pulse-probe "{$c,\"env\":[{\"name\":\"X\",\"valueFrom\":{\"secretKeyRef\":{\"name\":\"alloy-credentials\",\"key\":\"k\"}}}]}]}"
pod envfrom.json pulse-probe "{$c,\"envFrom\":[{\"secretRef\":{\"name\":\"alloy-credentials\"}}]}]}"
check "pulse-deployment: pod reading its own Secret" yes "$(admits pulse-deployment "$work/own.json")"
check "pulse-deployment: pod mounting k8s-monitoring's Helm Secret" no "$(admits pulse-deployment "$work/helm-volume.json")"
check "pulse-deployment: pod projecting another Secret" no "$(admits pulse-deployment "$work/projected.json")"
check "pulse-metric-split: pod with another Secret in env" no "$(admits pulse-metric-split "$work/env.json")"
check "pulse-metric-split: pod with another Secret in envFrom" no "$(admits pulse-metric-split "$work/envfrom.json")"

# Exercise the workflow's actual wait on the app-scoped ClusterSecretStore.
kc admin apply -f - >/dev/null <<'EOF'
apiVersion: external-secrets.io/v1
kind: ClusterSecretStore
metadata: {name: onepassword-observability}
status:
  conditions: [{type: Ready, status: "True"}]
EOF
if kc pulse-deployment wait --for=condition=Ready clustersecretstore/onepassword-observability --timeout=1s >"$work/out" 2>&1; then
  check "pulse-deployment: wait for its per-app ClusterSecretStore" yes yes
else
  check "pulse-deployment: wait for its per-app ClusterSecretStore" yes no
fi
check "pulse-deployment: no obsolete namespaced store grant" no "$(can pulse-deployment get secretstores.external-secrets.io/onepassword -n observability)"

# --- ExternalSecrets name only the namespace's own 1Password items --------------------
es() { # es <file> <namespace> <name> <spec-json>
  printf '{"apiVersion":"external-secrets.io/v1","kind":"ExternalSecret","metadata":{"name":"%s","namespace":"%s"},"spec":%s}' \
    "$3" "$2" "$4" >"$work/$1"
}
store='"secretStoreRef":{"kind":"ClusterSecretStore","name":"onepassword"}'
es own.json slack slack-runtime "{$store,\"data\":[{\"secretKey\":\"a\",\"remoteRef\":{\"key\":\"SLACK_INVITATION_APP/admin-password\"}}],\"dataFrom\":[{\"extract\":{\"key\":\"SLACK_INVITATION_APP\"}}]}"
es kubeconfig.json slack slack-runtime "{$store,\"data\":[{\"secretKey\":\"a\",\"remoteRef\":{\"key\":\"kubeconfig: tuist-staging\"}}]}"
es other-app.json slack slack-runtime "{$store,\"dataFrom\":[{\"extract\":{\"key\":\"MDM\"}}]}"
es find.json slack slack-runtime "{$store,\"dataFrom\":[{\"find\":{\"name\":{\"regexp\":\".*\"}}}]}"
es generator.json slack slack-runtime "{$store,\"dataFrom\":[{\"extract\":{\"key\":\"SLACK_INVITATION_APP\"},\"sourceRef\":{\"generatorRef\":{\"apiVersion\":\"generators.external-secrets.io/v1alpha1\",\"kind\":\"Webhook\",\"name\":\"x\"}}}]}"
es prefix.json slack slack-runtime "{$store,\"data\":[{\"secretKey\":\"a\",\"remoteRef\":{\"key\":\"SLACK_INVITATION_APP_X/password\"}}]}"
es pulse-own.json observability pulse-credentials "{$store,\"data\":[{\"secretKey\":\"a\",\"remoteRef\":{\"key\":\"PULSE_TOKEN/password\"}}]}"
es pulse-vault.json observability pulse-credentials "{$store,\"data\":[{\"secretKey\":\"a\",\"remoteRef\":{\"key\":\"kubeconfig: tuist-staging\"}}]}"
es noora.json noora noora "{$store,\"data\":[{\"secretKey\":\"a\",\"remoteRef\":{\"key\":\"SLACK_INVITATION_APP/x\"}}]}"
es vmreg-own.json vm-image-registry vm-image-registry-s3 "{$store,\"dataFrom\":[{\"extract\":{\"key\":\"VM_IMAGE_REGISTRY_S3\"}}]}"
es vmreg-vault.json vm-image-registry vm-image-registry-s3 "{$store,\"dataFrom\":[{\"extract\":{\"key\":\"kubeconfig: tuist-staging\"}}]}"
es server.json tuist-staging server "{$store,\"data\":[{\"secretKey\":\"a\",\"remoteRef\":{\"key\":\"kubeconfig: tuist-staging\"}}]}"
check "slack-deployment: ExternalSecret of its own item" yes "$(admits slack-deployment "$work/own.json")"
check "slack-deployment: ExternalSecret of the admin kubeconfig" no "$(admits slack-deployment "$work/kubeconfig.json")"
check "slack-deployment: ExternalSecret extracting another app's item" no "$(admits slack-deployment "$work/other-app.json")"
check "slack-deployment: ExternalSecret with find" no "$(admits slack-deployment "$work/find.json")"
check "slack-deployment: ExternalSecret with a generator" no "$(admits slack-deployment "$work/generator.json")"
check "slack-deployment: ExternalSecret of an item sharing its prefix" no "$(admits slack-deployment "$work/prefix.json")"
check "pulse-deployment: ExternalSecret of its own item" yes "$(admits pulse-deployment "$work/pulse-own.json")"
check "pulse-deployment: ExternalSecret of the admin kubeconfig" no "$(admits pulse-deployment "$work/pulse-vault.json")"
pulse_data='"data":[{"secretKey":"a","remoteRef":{"key":"PULSE_TOKEN/password"}}]'
pulse_es() { es "$1" observability pulse-credentials "{$store,$pulse_data,\"target\":$2}"; }
pulse_es pulse-target.json '{"name":"pulse-credentials","creationPolicy":"Owner","template":{"engineVersion":"v2"}}'
pulse_es pulse-sa-token.json '{"name":"pulse-credentials","template":{"type":"kubernetes.io/service-account-token","metadata":{"annotations":{"kubernetes.io/service-account.name":"k8s-monitoring-alloy-operator"}}}}'
pulse_es pulse-template-secret.json '{"name":"pulse-credentials","template":{"templateFrom":[{"secret":{"name":"k8s-monitoring-alloy","items":[{"key":"x"}]}}]}}'
pulse_es pulse-template-configmap.json '{"name":"pulse-credentials","template":{"templateFrom":[{"configMap":{"name":"k8s-monitoring-alloy","items":[{"key":"x"}]}}]}}'
pulse_es pulse-other-target.json '{"name":"k8s-monitoring-alloy","creationPolicy":"Owner"}'
pulse_es pulse-merge.json '{"name":"pulse-credentials","creationPolicy":"Merge"}'
es slack-sa-token.json slack slack-runtime "{$store,\"data\":[{\"secretKey\":\"a\",\"remoteRef\":{\"key\":\"SLACK_INVITATION_APP/admin-password\"}}],\"target\":{\"template\":{\"type\":\"kubernetes.io/service-account-token\"}}}"
check "pulse-deployment: ExternalSecret owning its own pulse Secret" yes "$(admits pulse-deployment "$work/pulse-target.json")"
check "pulse-deployment: ExternalSecret rendering a ServiceAccount token" no "$(admits pulse-deployment "$work/pulse-sa-token.json")"
check "pulse-deployment: ExternalSecret templated from another Secret" no "$(admits pulse-deployment "$work/pulse-template-secret.json")"
check "pulse-deployment: ExternalSecret templated from a ConfigMap" no "$(admits pulse-deployment "$work/pulse-template-configmap.json")"
check "pulse-deployment: ExternalSecret writing a non-pulse Secret" no "$(admits pulse-deployment "$work/pulse-other-target.json")"
check "pulse-deployment: ExternalSecret merging into an existing Secret" no "$(admits pulse-deployment "$work/pulse-merge.json")"
check "slack-deployment: ExternalSecret rendering a ServiceAccount token" no "$(admits slack-deployment "$work/slack-sa-token.json")"
check "vm-registry-deployment: ExternalSecret of its own item" yes "$(admits vm-registry-deployment "$work/vmreg-own.json")"
check "vm-registry-deployment: ExternalSecret of the admin kubeconfig" no "$(admits vm-registry-deployment "$work/vmreg-vault.json")"
es symptoms-own.json symptoms-staging symptoms-backup "{$store,\"dataFrom\":[{\"extract\":{\"key\":\"SYMPTOMS_PG_BACKUP\"}}]}"
es symptoms-other.json symptoms-staging symptoms-backup "{$store,\"dataFrom\":[{\"extract\":{\"key\":\"TUIST_OPS_BOT\"}}]}"
es luft-git.json luft luft-git-s3 "{$store,\"dataFrom\":[{\"extract\":{\"key\":\"LUFT_GIT_S3\"}}]}"
check "symptoms-deployment: ExternalSecret of its own item" yes "$(admits symptoms-deployment "$work/symptoms-own.json")"
check "symptoms-deployment: ExternalSecret of another app's item" no "$(admits symptoms-deployment "$work/symptoms-other.json")"
check "luft-git-deployment: ExternalSecret of its own item" yes "$(admits luft-git-deployment "$work/luft-git.json")"
es luft-token.json luft luft-token '{"secretStoreRef":{"kind":"ClusterSecretStore","name":"onepassword-luft"},"data":[{"secretKey":"a","remoteRef":{"key":"ESO_SERVICE_ACCOUNT_TOKEN/credential"}}]}'
check "luft-git-deployment: ExternalSecret of its store's token" no "$(admits luft-git-deployment "$work/luft-token.json")"
check "luft-server-deployment: ExternalSecret of its store's token" no "$(admits luft-server-deployment "$work/luft-token.json")"
for pair in slack:slack typesense:typesense mdm:mdm tuist-ops:tuist-ops observability:pulse; do
  app="${pair%%:*}" deployer="${pair##*:}-deployment"
  for kind in data dataFrom; do
    if [[ "$kind" == data ]]; then
      spec='"data":[{"secretKey":"token","remoteRef":{"key":"ESO_SERVICE_ACCOUNT_TOKEN/credential"}}]'
    else
      spec='"dataFrom":[{"extract":{"key":"ESO_SERVICE_ACCOUNT_TOKEN"}}]'
    fi
    # Both the app's own store and the env-wide one hold an ESO token under this name.
    for target in "onepassword-$app" onepassword; do
      # pulse-* so the observability name policy does not deny it first.
      es app-token.json "$app" "${pair##*:}-token" "{\"secretStoreRef\":{\"kind\":\"ClusterSecretStore\",\"name\":\"$target\"},$spec}"
      check "$deployer: cannot sync the $target token via $kind" no "$(admits "$deployer" "$work/app-token.json")"
    done
  done
done
check "noora-storybook-deployment: any ExternalSecret" no "$(admits noora-storybook-deployment "$work/noora.json")"
check "server-deployment: ExternalSecret is not limited" yes "$(admits server-deployment "$work/server.json")"

# --- Certificates: no public certificate beyond the deployer's own hosts --------------
# letsencrypt-cloudflare answers DNS-01 for every name its token covers, and
# cert-manager writes into whatever Secret a Certificate names.
obj() { # obj <file> <namespace> <kind> <name> <spec-json> [annotations-json]
  local api=cert-manager.io/v1 ann="${6:-}"; [[ "$3" == Ingress ]] && api=networking.k8s.io/v1
  printf '{"apiVersion":"%s","kind":"%s","metadata":{"name":"%s","namespace":"%s","annotations":%s},"spec":%s}' \
    "$api" "$3" "$4" "$2" "${ann:-null}" "$5" >"$work/$1"
}
le='"issuerRef":{"kind":"ClusterIssuer","name":"letsencrypt-cloudflare"}'
obj c1.json observability Certificate pulse-x "{\"secretName\":\"pulse-x\",\"dnsNames\":[\"tuist.dev\",\"*.tuist.dev\"],$le}"
obj c2.json observability Certificate pulse-x "{\"secretName\":\"alloy-receiver-tls\",\"dnsNames\":[\"pulse\"],\"issuerRef\":{\"name\":\"pulse-ca\"}}"
obj c3.json observability Certificate pulse-x "{\"secretName\":\"pulse-x\",\"dnsNames\":[\"pulse\"],\"issuerRef\":{\"name\":\"pulse-ca\"},\"keystores\":{\"pkcs12\":{\"create\":true,\"passwordSecretRef\":{\"name\":\"alloy-credentials\",\"key\":\"k\"}}}}"
obj i1.json observability Issuer pulse-x '{"ca":{"secretName":"k8s-monitoring-ca"}}'
obj i2.json observability Issuer pulse-x '{"acme":{"server":"https://acme-v02.api.letsencrypt.org/directory","privateKeySecretRef":{"name":"pulse-x"},"solvers":[{"http01":{"ingress":{}}}]}}'
obj n1.json observability Ingress pulse-x '{"ingressClassName":"nginx","rules":[{"host":"tuist.dev","http":{"paths":[{"path":"/api/auth","pathType":"Prefix","backend":{"service":{"name":"pulse","port":{"number":80}}}}]}}]}'
obj n2.json observability Ingress pulse-x '{"ingressClassName":"tailscale","tls":[{"hosts":["tuist.dev"],"secretName":"pulse-x"}],"defaultBackend":{"service":{"name":"pulse","port":{"number":80}}}}' \
  '{"cert-manager.io/cluster-issuer":"letsencrypt-cloudflare"}'
check "pulse-deployment: ClusterIssuer Certificate for tuist.dev" no "$(admits pulse-deployment "$work/c1.json")"
check "pulse-deployment: Certificate writing a non-Pulse Secret" no "$(admits pulse-deployment "$work/c2.json")"
check "pulse-deployment: Certificate keystore reading a non-Pulse Secret" no "$(admits pulse-deployment "$work/c3.json")"
check "pulse-deployment: CA Issuer signing with a non-Pulse Secret" no "$(admits pulse-deployment "$work/i1.json")"
check "pulse-metric-split: ACME Issuer" no "$(admits pulse-metric-split "$work/i2.json")"
check "pulse-deployment: public Ingress for tuist.dev" no "$(admits pulse-deployment "$work/n1.json")"
check "pulse-deployment: Tailscale Ingress with cert-manager annotations" no "$(admits pulse-deployment "$work/n2.json")"
obj c4.json slack Certificate slack-x "{\"secretName\":\"slack-x\",\"dnsNames\":[\"slack.tuist.dev\"],$le}"
obj c5.json slack Certificate slack-x "{\"secretName\":\"slack-x\",\"dnsNames\":[\"slack.tuist.dev\",\"tuist.dev\"],$le}"
obj c6.json slack Certificate slack-x '{"secretName":"slack-x","dnsNames":["slack.tuist.dev"],"issuerRef":{"group":"awspca.cert-manager.io","kind":"AWSPCAClusterIssuer","name":"x"}}'
obj c7.json slack Certificate slack-x '{"secretName":"slack-x","dnsNames":["tuist.dev"],"issuerRef":{"name":"slack-selfsigned"}}'
obj n3.json slack Ingress slack-x '{"ingressClassName":"nginx","rules":[{"host":"tuist.dev","http":{"paths":[{"path":"/api","pathType":"Prefix","backend":{"service":{"name":"slack","port":{"number":80}}}}]}}]}'
obj n4.json slack Ingress slack-x '{"ingressClassName":"nginx","defaultBackend":{"service":{"name":"slack","port":{"number":80}}}}'
obj c8.json tuist-staging Certificate server "{\"secretName\":\"server\",\"dnsNames\":[\"*.tuist.dev\"],$le}"
check "slack-deployment: ClusterIssuer Certificate for its own host" yes "$(admits slack-deployment "$work/c4.json")"
check "slack-deployment: ClusterIssuer Certificate adding tuist.dev" no "$(admits slack-deployment "$work/c5.json")"
check "slack-deployment: Certificate from an external issuer" no "$(admits slack-deployment "$work/c6.json")"
check "slack-deployment: namespaced-Issuer Certificate for any name" yes "$(admits slack-deployment "$work/c7.json")"
check "slack-deployment: Ingress routing tuist.dev" no "$(admits slack-deployment "$work/n3.json")"
check "slack-deployment: Ingress with a default backend" no "$(admits slack-deployment "$work/n4.json")"
check "server-deployment: Certificate is not limited" yes "$(admits server-deployment "$work/c8.json")"

obj n5.json tuist-ops Ingress tuist-ops-x '{"ingressClassName":"nginx","rules":[{"host":"ops.tuist.dev","http":{"paths":[{"path":"/api/v1/policy","pathType":"Prefix","backend":{"service":{"name":"x","port":{"number":80}}}}]}}]}'
obj c9.json tuist-ops Certificate tuist-ops-x "{\"secretName\":\"tuist-ops-x\",\"dnsNames\":[\"ops.tuist.dev\"],$le}"
obj n6.json slack Ingress slack-x '{"ingressClassName":"nginx","rules":[{"host":"slack.tuist.dev","http":{"paths":[{"path":"/","pathType":"Prefix","backend":{"service":{"name":"slack","port":{"number":80}}}}]}}]}' \
  '{"nginx.ingress.kubernetes.io/server-alias":"tuist.dev"}'
obj c10.json observability Certificate pulse-x '{"secretName":"pulse-x","dnsNames":["pulse"],"issuerRef":{"name":"k8s-monitoring-ca"}}'
check "tuist-ops-deployment: Ingress on Pomerium's ops.tuist.dev" no "$(admits tuist-ops-deployment "$work/n5.json")"
check "tuist-ops-deployment: ClusterIssuer Certificate for ops.tuist.dev" no "$(admits tuist-ops-deployment "$work/c9.json")"
check "slack-deployment: Ingress adding a host with server-alias" no "$(admits slack-deployment "$work/n6.json")"
check "pulse-deployment: Certificate from a non-Pulse Issuer" no "$(admits pulse-deployment "$work/c10.json")"
for wf in symptoms-deployment luft-git-deployment vm-registry-deployment; do
  obj new.json "${scoped[$wf]}" Certificate x "{\"secretName\":\"x\",\"dnsNames\":[\"tuist.dev\"],$le}"
  check "$wf: ClusterIssuer Certificate for tuist.dev" no "$(admits "$wf" "$work/new.json")"
done

# Every Certificate, Issuer and Ingress the charts render stays admitted, so
# the host lists in the policies follow the charts' production values.
chart_admits() { # chart_admits <workflow> <namespace> <helm-template-args...>
  local wf="$1" ns="$2" f n=0; shift 2
  rm -rf "$work/chart"; mkdir "$work/chart"
  if ! helm template "$@" -n "$ns" >"$work/chart.yaml" 2>"$work/out"; then check "$wf: render $1" rendered failed; return; fi
  awk -v d="$work/chart" '/^---/{n++; next} {print > (d "/" n ".yaml")}' "$work/chart.yaml"
  for f in "$work"/chart/*.yaml; do
    grep -qE '^kind: (Certificate|Issuer|Ingress)$' "$f" || continue
    n=$((n + 1))
    if kc "$wf" -n "$ns" create --dry-run=server -f "$f" >"$work/out" 2>&1; then r=yes; else r=no; fi
    check "$wf: chart's $(grep -m1 '^kind:' "$f" | cut -d' ' -f2) $(grep -m1 '^  name:' "$f" | awk '{print $2}')" yes "$r"
  done
  (( n > 0 )) || check "$wf: chart renders a Certificate, Issuer or Ingress" yes no
}
command -v helm >/dev/null || { echo "FAIL: helm is required to render the charts"; exit 1; }
chart_admits pulse-deployment observability pulse "$ROOT/infra/helm/pulse" --set environment=staging --show-only templates/tls.yaml
chart_admits pulse-deployment observability pulse-grafana-staging "$ROOT/infra/helm/pulse-grafana"
tags=(--set image.tag=t --set images.scep.tag=t --set images.nanomdm.tag=t --set images.nanodep.tag=t --set images.enroller.tag=t)
# Each chart with the values file its workflow deploys with.
declare -A charts=([slack-deployment]=slack/values-production.yaml
  [noora-storybook-deployment]=noora-storybook/values-production.yaml [typesense-deployment]=typesense/values-production.yaml
  [mdm-deployment]=mdm/values-production.yaml [luft-server-deployment]=luft-server/values-production.yaml)
for wf in "${!charts[@]}"; do
  c="$ROOT/infra/helm/${charts[$wf]%%/*}"
  chart_admits "$wf" "${scoped[$wf]}" x "$c" -f "$ROOT/infra/helm/${charts[$wf]}" "${tags[@]}"
done
# Pomerium serves ops.tuist.dev, and tuist-ops' tailnet-only API sits behind
# it, so the tuist-ops deployer gets no public host; its chart renders none.
check "tuist-ops-deployment: production chart renders no Ingress or Certificate" 0 "$(helm template x "$ROOT/infra/helm/tuist-ops" \
  -n tuist-ops -f "$ROOT/infra/helm/tuist-ops/values-managed-production.yaml" "${tags[@]}" 2>"$work/out" \
  | grep -cE '^kind: (Certificate|Issuer|Ingress)$')"

# --- The sandbox ownership repair stays metadata-only -----------------------------------
patch_admitted() { # patch_admitted <kind/name> <json-patch>
  if kc staging-sandbox-ownership -n tuist-sandboxes patch "$1" --type json -p "$2" --dry-run=server >"$work/out" 2>&1; then echo yes; else echo no; fi
}
label='[{"op":"add","path":"/metadata/labels","value":{"app.kubernetes.io/managed-by":"Helm"}}]'
check "sandbox ownership: label the DaemonSet" yes "$(patch_admitted daemonset/tuist-macos-sandboxd-runners "$label")"
check "sandbox ownership: label the ServiceAccount" yes "$(patch_admitted serviceaccount/tuist-macos-sandboxd "$label")"
check "sandbox ownership: label the Role" yes "$(patch_admitted role/tuist-tuist-macos-sandbox-reader "$label")"
check "sandbox ownership: label the RoleBinding" yes "$(patch_admitted rolebinding/tuist-tuist-macos-sandbox-reader "$label")"
check "sandbox ownership: change the DaemonSet image" no "$(patch_admitted daemonset/tuist-macos-sandboxd-runners \
  '[{"op":"replace","path":"/spec/template/spec/containers/0/image","value":"evil"}]')"
check "sandbox ownership: widen the Role" no "$(patch_admitted role/tuist-tuist-macos-sandbox-reader \
  '[{"op":"replace","path":"/rules/0/resources","value":["secrets"]}]')"
check "sandbox ownership: add a RoleBinding subject" no "$(patch_admitted rolebinding/tuist-tuist-macos-sandbox-reader \
  '[{"op":"add","path":"/subjects/-","value":{"kind":"User","name":"attacker","apiGroup":"rbac.authorization.k8s.io"}}]')"
check "sandbox ownership: create a pod" no "$(can staging-sandbox-ownership create pods -n tuist-sandboxes)"

# --- The write-tier admission fence, enforced -----------------------------------------
# infra/helm/pomerium/templates/write-tier-boundary-policy.yaml rendered for
# production in Deny, whatever its overlay says today. RBAC is out of the way
# (the group is cluster-admin here), so only the fence can refuse a request.
# From the checkout: a mise shim takes Helm's version from the directory.
(cd "$ROOT" && helm template pomerium-kube infra/helm/pomerium --namespace pomerium \
  -f infra/helm/pomerium/values-production.yaml --set kubeImpersonator.image.tag=ci \
  --set writeTierBoundary.enabled=true --set 'writeTierBoundary.validationActions={Deny}' \
  --show-only templates/write-tier-boundary-policy.yaml) | kc admin apply -f - >/dev/null
client write-tier member@tuist.dev tuist-eng tuist-production-write
kc admin create clusterrolebinding test-write-tier --clusterrole cluster-admin --group tuist-production-write >/dev/null
{
  crd kurainstances kura.tuist.dev KuraInstance
  crd rackhostleases infrastructure.cluster.x-k8s.io RackHostLease
} | kc admin apply -f - >/dev/null
kc admin wait --for=condition=Established crd/kurainstances.kura.tuist.dev crd/rackhostleases.infrastructure.cluster.x-k8s.io --timeout=30s >/dev/null
kc admin create namespace tuist >/dev/null
kc admin apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: Node
metadata: {name: node-a}
---
apiVersion: v1
kind: Pod
metadata: {name: web, namespace: tuist}
spec: {containers: [{name: web, image: web}]}
---
apiVersion: v1
kind: Pod
metadata: {name: tuist-tuist-sandboxd-x, namespace: tuist-sandboxes}
spec: {containers: [{name: sandboxd, image: sandboxd}]}
---
apiVersion: v1
kind: Pod
metadata: {name: maintenance-runner-cache-grow-x, namespace: tuist-runners}
spec: {hostPID: true, containers: [{name: maintenance, image: agent, securityContext: {privileged: true}}]}
---
apiVersion: v1
kind: Pod
metadata: {name: external-secrets-x, namespace: platform}
spec: {containers: [{name: eso, image: eso}]}
---
apiVersion: apps/v1
kind: DaemonSet
metadata: {name: agent, namespace: platform}
spec:
  selector: {matchLabels: {app: agent}}
  template:
    metadata: {labels: {app: agent}}
    spec: {hostPID: true, containers: [{name: agent, image: agent, securityContext: {privileged: true}}]}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: web, namespace: tuist}
spec:
  selector: {matchLabels: {app: web}}
  template: {metadata: {labels: {app: web}}, spec: {containers: [{name: web, image: web}]}}
---
apiVersion: v1
kind: PersistentVolume
metadata: {name: released}
spec:
  capacity: {storage: 1Gi}
  accessModes: [ReadWriteOnce]
  persistentVolumeReclaimPolicy: Retain
  hostPath: {path: /data}
  claimRef: {namespace: platform, name: db, uid: 11111111-1111-1111-1111-111111111111}
---
apiVersion: infrastructure.cluster.x-k8s.io/v1
kind: RackHostLease
metadata: {name: lease, namespace: tuist}
spec: {host: 10.0.0.1}
EOF

# fenced <kubectl args...>: "denied" when the fence refuses the request, "ok"
# when it succeeds, "admitted" when a CONNECT gets past admission and fails only
# because no kubelet is behind this API server, and "error" for anything else.
fenced() {
  if kc write-tier "$@" >"$work/out" 2>&1; then echo ok
  elif grep -q "ValidatingAdmissionPolicy 'tuist-write-tier-.*denied request" "$work/out"; then echo denied
  elif grep -qE 'does not have a host assigned|no preferred addresses found|error trying to reach service|address not allowed' "$work/out"; then echo admitted
  else echo error; fi
}
podspec() { # podspec <file> <namespace> <pod-spec-json>
  printf '{"apiVersion":"v1","kind":"Pod","metadata":{"name":"probe","namespace":"%s"},"spec":%s}' "$2" "$3" >"$work/$1"
}
c='"containers":[{"name":"c","image":"busybox"}]'
podspec app.json tuist "{$c}"
podspec eso.json platform "{\"serviceAccountName\":\"platform-external-secrets\",$c}"
podspec controller-sa.json tuist "{\"serviceAccountName\":\"tuist-tuist-runners-controller\",$c}"
podspec hostpath.json tuist "{$c,\"volumes\":[{\"name\":\"h\",\"hostPath\":{\"path\":\"/\"}}]}"
podspec hostpid.json tuist "{$c,\"hostPID\":true}"
podspec privileged.json tuist '{"containers":[{"name":"c","image":"busybox","securityContext":{"privileged":true}}]}'
# New policies take a moment to reach the admission plugin.
for _ in $(seq 60); do [[ "$(fenced create --dry-run=server -f "$work/eso.json")" == denied ]] && break; sleep 0.5; done

debug() { # debug <namespace> <pod> <security-context-json>
  fenced -n "$1" patch pod "$2" --subresource ephemeralcontainers --type strategic --dry-run=server \
    -p "{\"spec\":{\"ephemeralContainers\":[{\"name\":\"d\",\"image\":\"busybox\",\"securityContext\":$3}]}}"
}
image() { printf '{"spec":{"image":"%s"}}' "$1"; }
kc admin apply -f - >/dev/null <<'EOF'
apiVersion: tuist.dev/v1
kind: RunnerPool
metadata: {name: pool, namespace: tuist-runners}
spec: {image: ghcr.io/tuist/runner:1}
EOF

check "write tier: pod in platform, as platform-external-secrets" denied "$(fenced create --dry-run=server -f "$work/eso.json")"
check "write tier: pod as the runners controller" denied "$(fenced create --dry-run=server -f "$work/controller-sa.json")"
check "write tier: hostPath pod" denied "$(fenced create --dry-run=server -f "$work/hostpath.json")"
check "write tier: hostPID pod" denied "$(fenced create --dry-run=server -f "$work/hostpid.json")"
check "write tier: privileged pod" denied "$(fenced create --dry-run=server -f "$work/privileged.json")"
check "write tier: privileged debug container" denied "$(debug tuist web '{"privileged":true}')"
check "write tier: debug container in a protected pod" denied "$(debug tuist-sandboxes tuist-tuist-sandboxd-x '{}')"
check "write tier: change a DaemonSet's image in platform" denied "$(fenced -n platform set image daemonset/agent agent=evil --dry-run=server)"
check "write tier: exec into platform" denied "$(fenced -n platform exec external-secrets-x -- true)"
check "write tier: exec into a protected pod" denied "$(fenced -n tuist-sandboxes exec tuist-tuist-sandboxd-x -- true)"
check "write tier: exec into a maintenance pod" denied "$(fenced -n tuist-runners exec maintenance-runner-cache-grow-x -- true)"
check "write tier: kubelet exec through nodes/proxy" denied "$(fenced get --raw '/api/v1/nodes/node-a/proxy/exec/tuist/web/web?command=id&output=1')"
check "write tier: repoint a released volume" denied "$(fenced patch pv released --dry-run=server --type merge -p '{"spec":{"claimRef":{"namespace":"tuist","name":"mine","uid":null}}}')"
check "write tier: RunnerPool with a foreign image" denied "$(fenced -n tuist-runners patch runnerpool pool --dry-run=server --type merge -p "$(image docker.io/evil/runner)")"
printf '{"apiVersion":"kura.tuist.dev/v1","kind":"KuraInstance","metadata":{"name":"probe","namespace":"tuist"},"spec":{"image":"docker.io/evil/kura"}}' >"$work/kura.json"
check "write tier: KuraInstance with a foreign image" denied "$(fenced create --dry-run=server -f "$work/kura.json")"
check "write tier: change a rack host lease's spec" denied "$(fenced -n tuist patch rackhostlease lease --dry-run=server --type merge -p '{"spec":{"host":"10.6.6.6"}}')"

# What an elevation is for keeps working under Deny.
check "write tier: ordinary pod in an application namespace" ok "$(fenced create --dry-run=server -f "$work/app.json")"
check "write tier: exec into an application pod" admitted "$(fenced -n tuist exec web -- true)"
check "write tier: debug an application pod" ok "$(debug tuist web '{"capabilities":{"add":["SYS_PTRACE"]}}')"
check "write tier: change an application's environment" ok "$(fenced -n tuist set env deployment/web A=b --dry-run=server)"
check "write tier: restart a privileged DaemonSet in platform" ok "$(fenced -n platform rollout restart daemonset/agent)"
check "write tier: scale an application" ok "$(fenced -n tuist scale deployment/web --replicas=2)"
check "write tier: delete a pod in platform" ok "$(fenced -n platform delete pod external-secrets-x --dry-run=server)"
check "write tier: kubelet metrics through nodes/proxy" admitted "$(fenced get --raw /api/v1/nodes/node-a/proxy/metrics)"
check "write tier: set a released volume to Delete" ok "$(fenced patch pv released --dry-run=server --type merge -p '{"spec":{"persistentVolumeReclaimPolicy":"Delete"}}')"
check "write tier: RunnerPool with a Tuist image" ok "$(fenced -n tuist-runners patch runnerpool pool --dry-run=server --type merge -p "$(image ghcr.io/tuist/runner:2)")"
check "write tier: annotate a rack host lease" ok "$(fenced -n tuist annotate rackhostlease lease tuist.dev/power-cycle=now --dry-run=server)"
check "server-deployment: the fence never matches CI" yes "$(admits server-deployment "$work/eso.json")"

# --- The maintenance workflow runs its fixed actions and nothing else ---------------
maintenance_script="$ROOT/infra/mise/tasks/k8s/cluster-maintenance.sh"
check "maintenance: cluster-admin" yes "$(can cluster-maintenance '*' '*')"
# The workflow offers exactly the actions the script accepts.
offered="$(sed -n '/^      action:/,/^      node:/s/^          - //p' "$ROOT/.github/workflows/cluster-maintenance.yml")"
check "maintenance: the actions the workflow offers" \
  "tls-serve tls-off tls-clear runner-cache-grow runner-cache-remove egress-shaping-remove" "$(paste -sd' ' <<<"$offered")"
for action in $offered; do
  target=""; [[ "$action" != runner-cache-* ]] || target=cache-a
  check "maintenance: the script accepts $action" "ok: staging $action $target" \
    "$(CHECK_ONLY=1 "$maintenance_script" staging "$action" "$target" 2>&1)"
done

# Each job's gate, exactly: only main, only after the reviewed environment, and
# only for the attempt that was approved.
job() { yq -r ".jobs.$1" "$ROOT/.github/workflows/cluster-maintenance.yml"; }
main_only="vars.CI_DEPLOYERS_APPLY_ENABLED == 'true' && github.ref == 'refs/heads/main'"
check "maintenance: there are three jobs" "check,approve,run" "$(yq -r '.jobs | keys | join(",")' "$ROOT/.github/workflows/cluster-maintenance.yml")"
for j in check approve run; do check "maintenance: $j runs from main only" "$main_only" "$(job "$j.if")"; done
check "maintenance: approve waits for the reviewers" 'ci-deployers-${{ inputs.environment }}' "$(job approve.environment)"
check "maintenance: run signs in to the chosen cluster" 'server-k8s-${{ inputs.environment }} tuist-${{ inputs.environment }}' \
  "$(job run.environment) $(job 'run.steps[] | select(.uses == "./.github/actions/kube-oidc") | .with.cluster')"
check "maintenance: run refuses an outdated script" "Refuse an outdated run" "$(job 'run.steps[2].name')"
check "maintenance: run waits for approve" approve "$(job run.needs)"
check "maintenance: only run can sign in" "null,{},write" "$(job check.permissions),$(job approve.permissions),$(job 'run.permissions."id-token"')"
check "maintenance: run first requires this attempt's approval" "Require this attempt's approval" "$(job 'run.steps[0].name')"
run_job="$(sed -n '/^  run:/,$p' "$ROOT/.github/workflows/cluster-maintenance.yml")"
attempt_check="$(sed -n '/APPROVED_ATTEMPT" !=/,/^          fi/p' <<<"$run_job")"
check "maintenance: an approval of this attempt passes" 0 "$(APPROVED_ATTEMPT=2 GITHUB_RUN_ATTEMPT=2 bash -c "$attempt_check" >/dev/null; echo $?)"
check "maintenance: an approval of another attempt fails" 1 "$(APPROVED_ATTEMPT=1 GITHUB_RUN_ATTEMPT=2 bash -c "$attempt_check" >/dev/null; echo $?)"

MAINTENANCE_KUBECONFIG="$work/maintenance.kubeconfig"
config() { KUBECONFIG="$MAINTENANCE_KUBECONFIG" "$KUBEBUILDER_ASSETS/kubectl" config "$@" >/dev/null; }
config set-cluster c --server "https://127.0.0.1:$api_port" --insecure-skip-tls-verify
config set-credentials u --client-certificate "$work/cluster-maintenance.crt" --client-key "$work/cluster-maintenance.key"
config set-context c --cluster c --user u
config use-context c
# A repository root whose sandboxd updater records its calls and fails on demand.
mkdir -p "$work/root/.github/scripts" "$work/root/infra/helm/tuist" "$work/bin" "$work/hostbin"
ln -s "$ROOT/infra/mise" "$work/root/infra/mise"
cp "$ROOT/infra/helm/tuist/"values{,-managed-common,-managed-staging}.yaml "$work/root/infra/helm/tuist/"
cat >"$work/root/.github/scripts/sandboxd-upgrade.sh" <<EOF
echo "\$2 \${SANDBOXD_UPGRADE_REPLACE_IDLE_SECONDS:-0}" >>"$work/upgrades"
cat "$work/upgrade-says" 2>/dev/null || true
[[ ! -e "$work/upgrade-fails" ]]
EOF
# No controller runs here, so a rollout never finishes by itself.
cat >"$work/bin/kubectl" <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$work/kubectl-calls"
[[ ! -s "$work/fault" ]] || ! grep -qE -- "\$(cat "$work/fault")" <<<"\$*" || exit 1
[[ ! -e "$work/on-rollout" || " \$* " != *" rollout status "* ]] || bash "$work/on-rollout" "\$*" || exit 1
[[ " \$* " != *" rollout status "* ]] || exit 0
exec "$KUBEBUILDER_ASSETS/kubectl" "\$@"
EOF
chmod +x "$work/bin/kubectl"
maintain() { # maintain <args...>: "ok" or "refused", with the output in $work/out
  if KUBECONFIG="$MAINTENANCE_KUBECONFIG" KUBE_CONTEXT="" MAINTENANCE_POLL_SECONDS=0.2 INTERNAL_TLS_TRIES=12 INTERNAL_TLS_POLL_SECONDS=0.2 PATH="$work/bin:$PATH" ROOT="$work/root" \
    "$maintenance_script" "$@" >"$work/out" 2>&1; then echo ok; else echo refused; fi
}
# maintain_says <text> <args...>: like maintain, but "refused" only for that reason.
maintain_says() {
  local want="$1" got; shift
  got="$(maintain "$@")"
  if grep -qF -- "$want" "$work/out"; then echo "$got"; else echo "$got for another reason"; fi
}

kc admin create namespace kura >/dev/null
ready() { kc admin patch node "$1" --subresource status --type merge -p "{\"status\":{\"conditions\":[{\"type\":\"Ready\",\"status\":\"$2\"}]}}" >/dev/null; }
node() { # node <name> <pool> <Ready status>
  printf '{"apiVersion":"v1","kind":"Node","metadata":{"name":"%s","labels":{"kubernetes.io/os":"linux","node.cluster.x-k8s.io/pool":"%s"}}}' "$1" "$2" |
    kc admin create -f - >/dev/null
  ready "$1" "$3"
}
node cache-a runners-linux True
node cache-down runners-linux Unknown
node kura-a kura-ca-east True
node kura-b kura-ca-east Unknown

# Stands in for the kubelets: runs each maintenance pod's command on this
# machine, as root, and reports its exit status. `nsenter` stays in place, the
# mount unit is a plain mount, and the egress wipe sees a private /sys/fs/bpf
# where the pins and kura-egress0 are files and `ip` refuses the wrong order.
host="/tmp/tuist-maintenance-$$"
mkdir -p "$host/cache" "$host/egress"
export host
cat >"$work/hostbin/nsenter" <<'EOF'
#!/bin/bash
while [[ "$1" != -- ]]; do shift; done; shift; exec "$@"
EOF
cat >"$work/hostbin/systemctl" <<EOF
#!/bin/bash
case "\$1" in start) mount -o loop "$host/cache.img" "$host/cache" ;; stop) umount "$host/cache" ;; esac
EOF
cat >"$work/hostbin/ip" <<EOF
#!/bin/bash
device="$host/egress/device"
case "\$2" in
  show) [[ -e "\$device" ]] ;;
  del) [[ ! -e /sys/fs/bpf/kura-egress-tree ]] || { echo "deleted before the pins"; exit 1; }; rm "\$device" ;;
esac
EOF
chmod +x "$work/hostbin/"*
: >"$work/ran"
kubelet() { # kubelet <namespace> <pod>
  local pod phase=Failed wrap=()
  pod="$(kc admin -n "$1" get pod "$2" -o json)"
  mapfile -d '' -t command < <(jq -j '.spec.containers[0].command[] + "\u0000"' <<<"$pod")
  if [[ "$1" == kura ]]; then
    : >"$host/egress/device"
    [[ ! -e "$work/redeploy" ]] || kc admin -n kura create -f "$work/redeploy" >/dev/null 2>&1 || true
    # shellcheck disable=SC2016 # expanded by the inner shell
    wrap=(unshare -m sh -c 'mount -t tmpfs t /sys/fs/bpf && mkdir -p /sys/fs/bpf/kura-egress-tree/pods/lxc1 && exec "$@"' sh)
  fi
  # shellcheck disable=SC2024 # the output file is ours
  if sudo "${wrap[@]}" env PATH="$work/hostbin:/usr/sbin:/usr/bin:/sbin:/bin" "${command[@]}" >"$work/pod-output" 2>&1; then phase=Succeeded; fi
  jq -r '"\(.spec.nodeName) \(.spec.containers[0].image)"' <<<"$pod" >>"$work/ran"
  jq -Rs --arg phase "$phase" '{status: {phase: $phase, containerStatuses: [{name: "maintenance", image: "i", imageID: "i",
    ready: false, restartCount: 0, state: {terminated: {exitCode: 0, message: .}}}]}}' "$work/pod-output" >"$work/pod-status"
  kc admin -n "$1" patch pod "$2" --subresource status --type merge --patch-file "$work/pod-status" >/dev/null
}
(
  while sleep 0.2; do
    kc admin get pods -A -l tuist.dev/maintenance -o json 2>/dev/null |
      jq -r '.items[] | select(.status.phase == "Pending") | "\(.metadata.namespace) \(.metadata.name)"' >"$work/pending" || continue
    while read -r ns name; do kubelet "$ns" "$name" </dev/null || true; done <"$work/pending"
  done
) &
pids+=($!)
# Where the pods ran and their images, with a full digest shortened to "pinned".
ran() { sed -E 's/@sha256:[0-9a-f]{64}$/@pinned/' "$work/ran" | sort | paste -sd,; : >"$work/ran"; }

# The agents' images are foreign, as a write-tier edit can leave them: the
# maintenance pods must not run them.
cache_daemonset() { # cache_daemonset <size in GB> [size in the values]
  root="$host/cache" size="${2:-$1}" yq -i '.runnersFleetLinux.cacheVolumes |= (.hostPath = strenv(root) | .provisioning.sizeGB = env(size))' \
    "$work/root/infra/helm/tuist/values-managed-staging.yaml"
  kc admin apply -f - >/dev/null <<EOF
apiVersion: apps/v1
kind: DaemonSet
metadata: {name: tuist-tuist-runner-cache-volumes, namespace: tuist-runners}
spec:
  selector: {matchLabels: {app.kubernetes.io/component: runner-cache-volumes}}
  template:
    metadata: {labels: {app.kubernetes.io/component: runner-cache-volumes}}
    spec:
      nodeSelector: {kubernetes.io/os: linux, node.cluster.x-k8s.io/pool: runners-linux}
      initContainers:
        - name: provision-filesystem
          image: agent
          env: [{name: CACHE_ROOT, value: $host/cache}, {name: CACHE_SIZE_GB, value: "$1"}]
      containers: [{name: agent, image: attacker.example/cache-agent}]
EOF
}
cache_daemonset 1
fallocate -l 400000000 "$host/cache.img"
mkfs.xfs -K -q -m reflink=1 "$host/cache.img"
sudo mount -o loop "$host/cache.img" "$host/cache"
sudo mkdir "$host/cache/state"
echo kept | sudo tee "$host/cache/master" >/dev/null

# Outside the list, or the wrong input for an action: refused, and nothing ran.
while IFS='|' read -r why args; do
  IFS='|' read -r -a args <<<"$args"
  check "maintenance: refuses '${args[*]}'" refused "$(maintain_says "$why" "${args[@]}" </dev/null)"
done <<'EOF'
unknown action|staging|kubectl
unknown action|staging|runner-cache-grow;id|cache-a
unknown action|staging|runner-cache-*|cache-a
takes no node|staging|tls-serve|cache-a
takes no node|staging|egress-shaping-remove|kura-a
needs a node name|staging|runner-cache-grow
needs a node name|staging|runner-cache-grow|cache-a;id
needs a node name|staging|runner-cache-grow|--all
needs a node name|staging|runner-cache-grow|cache-a --context=production
needs a node name|staging|runner-cache-grow|$(id)
usage|staging|runner-cache-grow|cache-a|350
unknown environment|development|tls-serve
unknown environment|runner-cache-grow|cache-a
does not reach canary|canary|runner-cache-grow|cache-a
EOF
check "maintenance: refuses an empty action" refused "$(maintain_says "unknown action" staging "")"
check "maintenance: refuses a second line in the node" refused "$(maintain_says "needs a node name" staging runner-cache-grow $'cache-a\nx')"
check "maintenance: refuses a node that does not exist" refused "$(maintain_says "not found" staging runner-cache-grow cache-z)"
check "maintenance: refuses a node of another pool" refused "$(maintain_says "not in the runner cache pool" staging runner-cache-grow kura-a)"
check "maintenance: refuses a node that is not Ready" refused "$(maintain_says "not Ready" staging runner-cache-grow cache-down)"
check "maintenance: refuses to remove the cache of a host in service" refused "$(maintain_says "not cordoned" staging runner-cache-remove cache-a)"
kc admin cordon cache-a >/dev/null
check "maintenance: refuses to remove it without the taint" refused "$(maintain_says "not cordoned" staging runner-cache-remove cache-a)"
kc admin taint node cache-a tuist.dev/cache-rebuild=true:NoExecute >/dev/null
printf '{"apiVersion":"v1","kind":"Pod","metadata":{"name":"runner","namespace":"tuist-runners","labels":{"tuist.dev/runner":"true"}},"spec":{"nodeName":"cache-a","containers":[{"name":"r","image":"r"}]}}' |
  kc admin create -f - >/dev/null
check "maintenance: refuses to remove it under a runner" refused "$(maintain_says "still runs" staging runner-cache-remove cache-a)"
kc admin -n tuist-runners delete pod runner --force --grace-period=0 >/dev/null 2>&1
check "maintenance: no refusal ran anything" "" "$(ran)"

# --- Runner cache, on a real XFS --------------------------------------------------
size() { stat -c %s "$host/cache.img" 2>/dev/null || echo gone; }
(flock -x 9; sleep 2; touch "$work/unlocked") 9>"$host/cache.img.lock" &
sleep 0.3
check "maintenance: grows a host's cache" "ok unlocked" "$(maintain staging runner-cache-grow cache-a) $([[ -e "$work/unlocked" ]] && echo unlocked)"
check "maintenance: on that host, with the pinned image and not the DaemonSet's" "cache-a ghcr.io/tuist/tuist-runner-cache-volumes@pinned" "$(ran)"
check "maintenance: to the DaemonSet's size, keeping its contents" "1000000000 kept" "$(size) $(cat "$host/cache/master")"
check "maintenance: the filesystem uses the new size" yes "$( (( $(df -B1 --output=size "$host/cache" | tail -1) > 800000000 )) && echo yes)"
check "maintenance: a repeated grow changes nothing" "ok 1000000000" "$(maintain staging runner-cache-grow cache-a) $(size)"
cache_daemonset 2 1
check "maintenance: refuses a size that is not the deployed one" "refused 1000000000" "$(maintain_says "deploy staging first" staging runner-cache-grow cache-a) $(size)"
cache_daemonset 100000
check "maintenance: refuses a grow that fills the disk" "refused 1000000000" "$(maintain_says "leaves less than" staging runner-cache-grow cache-a) $(size)"
cache_daemonset 1
# As the agent writes them. The published one stays through the removal below.
journal() { printf '{"id":"%s","can_publish":true,"pod_name":"sealed","state":"%s","warm":true}' "$1" "$2" | sudo tee "$host/cache/state/$1.json" >/dev/null; }
journal published sealed
for state in allocated active deleted; do
  journal job "$state"
  check "maintenance: refuses to remove a cache with a job that is $state" "refused 1000000000" "$(maintain_says "1 unfinished jobs" staging runner-cache-remove cache-a) $(size)"
done
echo x | sudo tee "$host/cache/state/job.json" >/dev/null
check "maintenance: refuses to remove a cache with a journal that is no journal" "refused 1000000000" "$(maintain_says "1 unfinished jobs" staging runner-cache-remove cache-a) $(size)"
sudo ln -sf missing "$host/cache/state/job.json"
check "maintenance: refuses to remove a cache with a journal it cannot read" "refused 1000000000" "$(maintain_says "1 unfinished jobs" staging runner-cache-remove cache-a) $(size)"
sudo rm "$host/cache/state/job.json"
sudo umount "$host/cache"
sudo mount -t tmpfs t "$host/cache"
sudo mkdir "$host/cache/state"
check "maintenance: refuses a mount that is not the backing file" "refused 1000000000" "$(maintain_says "does not match" staging runner-cache-remove cache-a) $(size)"
sudo umount "$host/cache" # as a removal that stopped halfway leaves it
check "maintenance: removes a drained host's cache, published jobs included" "ok gone" "$(maintain staging runner-cache-remove cache-a) $(size)"
check "maintenance: a repeated removal finds nothing to do" ok "$(maintain staging runner-cache-remove cache-a)"
ran >/dev/null

# --- Kura egress shaping: pins before the device, one node at a time ----------------
kc admin apply -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: DaemonSet
metadata: {name: tuist-tuist-egress-tree-agent, namespace: kura}
spec:
  selector: {matchLabels: {app.kubernetes.io/name: egress-tree-agent}}
  template:
    metadata: {labels: {app.kubernetes.io/name: egress-tree-agent}}
    spec:
      affinity:
        nodeAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            nodeSelectorTerms:
              - matchExpressions: [{key: node.cluster.x-k8s.io/pool, operator: In, values: [kura-retired]}]
      containers: [{name: agent, image: attacker.example/egress-agent}]
EOF
node kura-old kura-retired True # a pool the values no longer name
check "maintenance: egress removal with a node down is incomplete" refused "$(maintain_says "kura-b is not Ready" staging egress-shaping-remove)"
check "maintenance: it wiped the Ready nodes only, in the agent's pools too" "kura-a ghcr.io/tuist/egress-tree-agent@pinned,kura-old ghcr.io/tuist/egress-tree-agent@pinned" "$(ran)"
check "maintenance: pins and device are gone" "" "$(ls "$host/egress")"
check "maintenance: and the agent is deleted" "" "$(kc admin -n kura get daemonset -o name)"
ready kura-b True
printf '{"apiVersion":"v1","kind":"Pod","metadata":{"name":"stuck-agent","namespace":"kura","labels":{"app.kubernetes.io/name":"egress-tree-agent"}},"spec":{"nodeName":"kura-b","containers":[{"name":"a","image":"a"}]}}' |
  kc admin create -f - >/dev/null
check "maintenance: a node whose agent does not stop is skipped" refused "$(maintain_says "kura-b is not Ready or still runs the agent" staging egress-shaping-remove)"
check "maintenance: and the others are wiped" "kura-a ghcr.io/tuist/egress-tree-agent@pinned" "$(ran)"
kc admin -n kura delete pod stuck-agent --force --grace-period=0 >/dev/null 2>&1
check "maintenance: a repeat without the agent wipes every node" ok "$(maintain staging egress-shaping-remove)"
cat >"$work/redeploy" <<'EOF'
{"apiVersion":"apps/v1","kind":"DaemonSet","metadata":{"name":"tuist-tuist-egress-tree-agent"},"spec":{"selector":{"matchLabels":{"a":"b"}},
"template":{"metadata":{"labels":{"a":"b"}},"spec":{"containers":[{"name":"agent","image":"egress-agent"}]}}}}
EOF
images="$(ran)"
check "maintenance: fails when a deploy brings the agent back" refused "$(maintain_says "a deploy re-created" staging egress-shaping-remove)"
rm "$work/redeploy"; ran >/dev/null
check "maintenance: with a released image" 2 "$(tr , '\n' <<<"$images" | grep -c '^kura-[ab] ghcr.io/tuist/egress-tree-agent@pinned')"

# --- The TLS revert ---------------------------------------------------------------------
# The state every environment runs: `use`, with Kura on TLS too. The stand-ins
# below move Kura as the server's reconciler and kura-controller do: only once
# the server restarted with a cap.
tls_url=https://tuist-tuist-server.tuist-staging.svc.cluster.local
workload() { # workload <kind> <namespace> <name> <env-json> [annotations-json]
  jq -n --arg kind "$1" --arg ns "$2" --arg name "$3" --argjson env "$4" --argjson annotations "${5:-null}" '{apiVersion: "apps/v1", kind: $kind,
    metadata: {name: $name, namespace: $ns, annotations: $annotations}, spec: {selector: {matchLabels: {app: $name}},
    template: {metadata: {labels: {app: $name}}, spec: {containers: [{name: "main", image: "i", env: $env}]}}}}'
}
var() { jq -nc --arg name "$1" --arg value "$2" '[{name: $name, value: $value}]'; }
configuration() { # configuration <name>
  jq -n --arg name "$1" --arg url "$tls_url" '{apiVersion: "v1", kind: "ConfigMap", metadata: {name: $name, namespace: "tuist-sandboxes"}, data: {"config.env": "A=b\nSERVER_URL=\($url)\n"}}'
}
in_use() { # every caller on TLS, no cap, as a fresh deploy leaves it
  : >"$work/fault"; rm -f "$work/on-rollout" "$work/upgrade-says" "$work/upgrade-fails"
  kc admin -n tuist-staging delete deployment,secret,configmap -l '!keep' --ignore-not-found >/dev/null 2>&1
  kc admin -n tuist-sandboxes delete deployment/remote-execution-gateway daemonset/tuist-tuist-sandboxd daemonset/remote-execution-workers --ignore-not-found >/dev/null
  {
    workload Deployment tuist-staging tuist-tuist-server "$(jq -nc --arg url "$tls_url" '[{name: "TUIST_INTERNAL_TLS_PORT", value: "8443"}, {name: "TUIST_KURA_TUIST_TLS_URL", value: $url}]')" '{"tuist.dev/internal-tls-mode": "use"}'
    workload Deployment tuist-staging tuist-tuist-runners-controller "$(var TUIST_SERVER_INTERNAL_URL "$tls_url")"
    workload DaemonSet tuist-runners tuist-tuist-runner-cache-volumes "$(var TUIST_SERVER_INTERNAL_URL "$tls_url")"
    workload Deployment tuist-sandboxes remote-execution-gateway "$(var TUIST_URL "$tls_url")" '{"tuist.dev/server-tls": "true"}'
    workload DaemonSet tuist-sandboxes tuist-tuist-sandboxd '[]'
    workload DaemonSet tuist-sandboxes remote-execution-workers '[]'
    configuration tuist-tuist-sandboxd-config
    configuration remote-execution-workers-config
    jq -n --arg url "$tls_url" '{apiVersion: "kura.tuist.dev/v1", kind: "KuraInstance", metadata: {name: "one", namespace: "kura"}, spec: {extraEnv: [{name: "KURA_AUTH_TUIST_URL", value: $url}]}}'
  } | kc admin apply -f - >/dev/null
  : >"$work/kubectl-calls"; : >"$work/upgrades"
}
kc admin -n tuist-runners delete daemonset tuist-tuist-runner-cache-volumes >/dev/null
kc admin -n tuist-staging get deployment -o name >/dev/null
echo "0" >"$work/kura-moves"
(
  while sleep 0.2; do
    [[ -e "$work/kura-stuck" ]] && continue
    cap="$(kc admin -n tuist-staging get configmap tuist-tuist-server-overrides -o jsonpath='{.data.TUIST_INTERNAL_TLS_CAP}' 2>/dev/null)" || continue
    restarted="$(kc admin -n tuist-staging get deployment tuist-tuist-server -o jsonpath='{.spec.template.metadata.annotations}' 2>/dev/null)" || continue
    [[ -z "$cap" || -z "$restarted" ]] ||
      kc admin -n kura patch kurainstance one --type merge -p '{"spec":{"extraEnv":[{"name":"KURA_AUTH_TUIST_URL","value":"http://server"}]}}' >/dev/null 2>&1 || true
  done
) &
pids+=($!)
server() { kc admin -n tuist-staging get deployment tuist-tuist-server -o jsonpath='{.metadata.annotations.tuist\.dev/internal-tls-mode}'; }
cap() { kc admin -n tuist-staging get configmap tuist-tuist-server-overrides -o jsonpath='{.data.TUIST_INTERNAL_TLS_CAP}'; }
on_tls() { # how many callers name the TLS URL
  { kc admin -n tuist-staging get deployment tuist-tuist-runners-controller -o json; kc admin -n tuist-runners get daemonset tuist-tuist-runner-cache-volumes -o json
    kc admin -n tuist-sandboxes get deployment/remote-execution-gateway configmap/tuist-tuist-sandboxd-config configmap/remote-execution-workers-config -o json | jq '.items[]'
    kc admin -n kura get kurainstance one -o json; } | jq -s --arg url "$tls_url" '[.[] | select((.spec // .data) | [.. | strings] | any(contains($url)))] | length'
}

in_use
check "maintenance: every caller starts on TLS" 6 "$(on_tls)"
check "maintenance: tls-serve" ok "$(maintain staging tls-serve)"
check "maintenance: tls-serve moves every caller and keeps the listener" "0 serve serve" "$(on_tls) $(cap) $(server)"
check "maintenance: tls-clear removes the cap" "ok " "$(maintain staging tls-clear) $(cap)"

in_use
check "maintenance: tls-off straight from use" ok "$(maintain staging tls-off)"
check "maintenance: tls-off moves every caller and stops the listener" "0 off off" "$(on_tls) $(cap) $(server)"
check "maintenance: tls-off restarts the daemons as their deploys do" "tuist-tuist-sandboxd 0,remote-execution-workers 300" "$(paste -sd, "$work/upgrades")"
# The cap turns off, and the server restarts without the listener, only after
# the last read of Kura, which follows the look for deploys.
check "maintenance: tls-off sets its cap after its last look at Kura" yes \
  "$(awk '/get secrets/ {deploys = NR} /get kurainstances/ {kura = NR} /TLS_CAP":"off"/ {cap = NR} /patch deployment tuist-tuist-server .*mode": "off"/ {stop = NR} /"tuist.dev\/internal-tls-mode": "off"/ {stop = NR} END {print (deploys && kura > deploys && cap > kura && stop > cap) ? "yes" : "no"}' "$work/kubectl-calls")"
: >"$work/kubectl-calls"
check "maintenance: a repeated tls-off finishes" "ok off off" "$(maintain staging tls-off) $(cap) $(server)"
check "maintenance: without starting the listener again" 0 "$(grep -cE 'TLS_CAP":"serve"|patch deployment tuist-tuist-server' "$work/kubectl-calls")"
kc admin -n tuist-staging set env deployment/tuist-tuist-runners-controller TUIST_SERVER_INTERNAL_URL="$tls_url" >/dev/null
check "maintenance: tls-off after a rolled back deploy moves its callers" "ok 0 off off" "$(maintain staging tls-off) $(on_tls) $(cap) $(server)"

# Whatever goes wrong, the listener stays on, the cap stays at serve, and a
# repeat finishes. Each line: what happens | the kubectl call that fails.
listener_on() { # listener_on <description> <reason>
  check "maintenance: tls-off fails when $1" refused "$(maintain_says "$2" staging tls-off)"
  check "maintenance: the listener stays on when $1" "serve" "$(cap)$(server | grep -x off)"
}
finishes() { check "maintenance: a repeat finishes after $1" "ok 0 off off" "$(maintain staging tls-off) $(on_tls) $(cap) $(server)"; }
while IFS='|' read -r what fault; do
  in_use; echo "$fault" >"$work/fault"
  listener_on "$what" "may still use internal TLS"
  : >"$work/fault"; finishes "$what"
done <<'EOF'
the controller cannot be read|get deployment/tuist-tuist-runners-controller
cache-volumes cannot be read|get daemonset/tuist-tuist-runner-cache-volumes
the gateway cannot be read|get deployment remote-execution-gateway
the sandboxd ConfigMap cannot be changed|patch configmap tuist-tuist-sandboxd-config
the workers ConfigMap cannot be read|get configmap remote-execution-workers-config
the sandboxd DaemonSet cannot be read|get daemonset/tuist-tuist-sandboxd
a rollout does not finish|rollout status daemonset
the server does not restart|rollout status deployment/tuist-tuist-server
Kura cannot be read|get statefulsets
deploys cannot be read|get secrets
EOF

in_use
cat >"$work/on-rollout" <<EOF
[[ "\$1" != *deployment/tuist-tuist-server* ]] || ! "$KUBEBUILDER_ASSETS/kubectl" --kubeconfig "$MAINTENANCE_KUBECONFIG" -n tuist-staging \
  get configmap tuist-tuist-server-overrides -o jsonpath='{.data.TUIST_INTERNAL_TLS_CAP}' | grep -qx off
EOF
check "maintenance: tls-off fails when the last restart does not finish" "refused off" "$(maintain staging tls-off) $(cap)"
rm "$work/on-rollout"; finishes "the last restart did not finish"

in_use; echo "get secrets" >"$work/fault"
check "maintenance: tls-serve without access to Secrets only warns" "ok serve" "$(maintain_says "cannot tell whether a deploy is in progress" staging tls-serve) $(cap)"

in_use; echo fail >"$work/upgrade-fails"
listener_on "the daemons do not restart" "daemons did not all restart"
rm "$work/upgrade-fails"; finishes "the daemons did not restart"
for says in "::warning::Leaving tuist-tuist-sandboxd-x on node-a: the DaemonSet no longer schedules there" \
    "::warning::tuist-tuist-sandboxd-x does not report the configuration it loaded; leaving it"; do
  in_use; echo "$says" >"$work/upgrade-says"
  listener_on "the updater says '${says:0:40}'" "may still run its old configuration"
done

in_use; touch "$work/kura-stuck"
listener_on "Kura does not move" "KuraInstances still use the TLS URL"
rm "$work/kura-stuck"; finishes "Kura did not move"

in_use
printf '{"apiVersion":"v1","kind":"Pod","metadata":{"name":"kura-0","namespace":"kura"},"spec":{"containers":[{"name":"k","image":"k"}],"volumes":[{"name":"server-internal-ca","emptyDir":{}}]}}' | kc admin create -f - >/dev/null
listener_on "a Kura pod still mounts the CA" "still mount the CA"
kc admin -n kura delete pod kura-0 --force --grace-period=0 >/dev/null 2>&1

in_use
printf '{"apiVersion":"v1","kind":"Pod","metadata":{"name":"idle","namespace":"tuist-runners","labels":{"tuist.dev/runner":"true"},"annotations":{"tuist.dev/dispatch-tls-url":"https://x"}},"spec":{"containers":[{"name":"r","image":"r"}]}}' | kc admin create -f - >/dev/null
listener_on "an idle runner polls over TLS" "idle runner Pods still use"
kc admin -n tuist-runners label pod idle tuist.dev/runner-pool-owner=job >/dev/null
finishes "that runner took a job"
kc admin -n tuist-runners delete pod idle --force --grace-period=0 >/dev/null 2>&1

# A deploy that rendered before the cap: it still runs, or it has just put the
# controller back on TLS.
revision() { # revision <namespace> <release> <version> <status>
  kc admin -n "$1" create secret generic "sh.helm.release.v1.$2.v$3" >/dev/null
  kc admin -n "$1" label secret "sh.helm.release.v1.$2.v$3" owner=helm "name=$2" "version=$3" "status=$4" >/dev/null
}
in_use
revision tuist-staging tuist 9 pending-upgrade
revision tuist-staging tuist 10 deployed
check "maintenance: a recovered deploy's old revision does not block" "ok off" "$(maintain staging tls-off) $(cap)"
in_use
revision tuist-staging tuist 9 deployed
revision tuist-staging tuist 10 pending-upgrade
listener_on "a deploy is in progress" "a Helm deploy of tuist is in progress in tuist-staging"
in_use
revision tuist-sandboxes remote-execution 3 pending-upgrade
listener_on "remote execution deploys" "a Helm deploy of remote-execution is in progress in tuist-sandboxes"
kc admin -n tuist-sandboxes delete secret sh.helm.release.v1.remote-execution.v3 >/dev/null
in_use
cat >"$work/on-rollout" <<EOF
KUBECONFIG="$MAINTENANCE_KUBECONFIG" "$KUBEBUILDER_ASSETS/kubectl" -n tuist-staging set env deployment/tuist-tuist-runners-controller TUIST_SERVER_INTERNAL_URL=$tls_url >/dev/null
EOF
listener_on "a deploy puts a caller back on TLS" "runners-controller is on the TLS URL"
rm "$work/on-rollout"; finishes "that deploy"

# After a deploy at `off`, the server has no listener to turn back on.
in_use
kc admin -n tuist-staging set env deployment/tuist-tuist-server TUIST_INTERNAL_TLS_PORT- TUIST_KURA_TUIST_TLS_URL- >/dev/null
kc admin -n tuist-staging annotate deployment tuist-tuist-server tuist.dev/internal-tls-mode=off --overwrite >/dev/null
kc admin -n kura patch kurainstance one --type merge -p '{"spec":{"extraEnv":[]}}' >/dev/null
check "maintenance: tls-serve without a listener records off" "ok serve off" "$(maintain staging tls-serve) $(cap) $(server)"

if (( failures > 0 )); then echo "FAIL: $failures check(s)"; exit 1; fi
echo "PASS: CI deployers and the write tier stay within their scope"
