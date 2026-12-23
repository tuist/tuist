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
# Needs helm on PATH.
# Never point this at a real cluster: it uses no kubeconfig but its own.
#
#   KUBEBUILDER_ASSETS="$(setup-envtest use 1.36.0 -p path)" \
#     infra/mise/tasks/k8s/test-ci-deployers.sh

set -euo pipefail

: "${KUBEBUILDER_ASSETS:?set KUBEBUILDER_ASSETS to envtest binaries (setup-envtest use 1.36.0 -p path)}"
ROOT="$(git rev-parse --show-toplevel)"
work="$(mktemp -d)"
pids=()
cleanup() { for p in "${pids[@]}"; do kill -9 "$p" 2>/dev/null || true; done; wait 2>/dev/null || true; rm -rf "$work"; }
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
crd() { # crd <plural> <group> <Kind>
  printf 'apiVersion: apiextensions.k8s.io/v1\nkind: CustomResourceDefinition\nmetadata: {name: %s.%s}\nspec:\n  group: %s\n  scope: Namespaced\n  names: {kind: %s, plural: %s}\n  versions: [{name: v1, served: true, storage: true, schema: {openAPIV3Schema: {type: object, x-kubernetes-preserve-unknown-fields: true}}}]\n---\n' \
    "$1" "$2" "$2" "$3" "$1"
}
{
  crd externalsecrets external-secrets.io ExternalSecret
  crd secretstores external-secrets.io SecretStore
  crd pushsecrets external-secrets.io PushSecret
  crd certificates cert-manager.io Certificate
  crd certificaterequests cert-manager.io CertificateRequest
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
  [vm-registry-deployment]=vm-image-registry [pulse-rebalance]=observability
  [luft-git-deployment]=luft [symptoms-deployment]=symptoms-staging)
for wf in "${!scoped[@]}" staging-sandbox-ownership server-deployment ci-deployers-apply; do ci_identity "$wf"; done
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
check "vm-registry-deployment: ExternalSecret of its own item" yes "$(admits vm-registry-deployment "$work/vmreg-own.json")"
check "vm-registry-deployment: ExternalSecret of the admin kubeconfig" no "$(admits vm-registry-deployment "$work/vmreg-vault.json")"
es symptoms-own.json symptoms-staging symptoms-backup "{$store,\"dataFrom\":[{\"extract\":{\"key\":\"SYMPTOMS_PG_BACKUP\"}}]}"
es symptoms-other.json symptoms-staging symptoms-backup "{$store,\"dataFrom\":[{\"extract\":{\"key\":\"TUIST_OPS_BOT\"}}]}"
es luft-git.json luft luft-git-s3 "{$store,\"dataFrom\":[{\"extract\":{\"key\":\"LUFT_GIT_S3\"}}]}"
check "symptoms-deployment: ExternalSecret of its own item" yes "$(admits symptoms-deployment "$work/symptoms-own.json")"
check "symptoms-deployment: ExternalSecret of another app's item" no "$(admits symptoms-deployment "$work/symptoms-other.json")"
check "luft-git-deployment: ExternalSecret of its own item" yes "$(admits luft-git-deployment "$work/luft-git.json")"
check "noora-storybook-deployment: any ExternalSecret" no "$(admits noora-storybook-deployment "$work/noora.json")"
check "server-deployment: ExternalSecret is not limited" yes "$(admits server-deployment "$work/server.json")"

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

if (( failures > 0 )); then echo "FAIL: $failures check(s)"; exit 1; fi
echo "PASS: CI deployers and the write tier stay within their scope"
