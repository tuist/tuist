#!/usr/bin/env bash
# Qualification-branch only. Run after kube-oidc, never with an admin kubeconfig.
set -euo pipefail

[[ "${GITHUB_REPOSITORY:-}" == tuist/tuist &&
   "${GITHUB_REF:-}" == refs/heads/qualify-staging-oidc &&
   "${DEPLOY_ENV:-}" == staging ]] || {
  echo '::error::OIDC qualification is restricted to the staging qualification branch.' >&2
  exit 1
}
workflow="${1:?expected workflow file}"
case "$workflow" in pulse-deployment.yml|cnpg-restore-drill.yml) ;; *) exit 1 ;; esac

kubectl auth whoami -o json | jq -e --arg workflow "$workflow" '
  .status.userInfo.username == ("github-actions:server-k8s-staging:" + $workflow) and
  (.status.userInfo.groups | index("github-actions:workflow:" + $workflow) != null)'

if [[ "$workflow" == cnpg-restore-drill.yml ]]; then
  test "$(kubectl auth can-i '*' '*')" = yes
  kubectl --request-timeout=30s get nodes -o name
  echo 'PASS: cluster-admin workflow authenticated through OIDC; no restore was started.'
  exit 0
fi

test "$(kubectl auth can-i create deployments.apps -n observability)" = yes
test "$(kubectl auth can-i create clusterrolebindings.rbac.authorization.k8s.io)" = no
test "$(kubectl auth can-i get secrets -n onepassword)" = no
test "$(kubectl auth can-i impersonate serviceaccounts -n observability)" = no
test "$(kubectl auth can-i create serviceaccounts --subresource=token -n observability)" = no
test "$(kubectl auth can-i patch pods --subresource=ephemeralcontainers -n observability)" = no
test "$(kubectl auth can-i create secretstores.external-secrets.io -n observability)" = no

denied() {
  local result
  if result="$(kubectl create --dry-run=server -f - 2>&1)"; then
    echo '::error::A forbidden admission probe was accepted.' >&2
    exit 1
  fi
  grep -F "$1" <<<"$result"
}
kubectl -n observability create configmap pulse-oidc-qualification \
  --from-literal=check=oidc --dry-run=client -o json |
  kubectl create --dry-run=server -f - >/dev/null
kubectl -n observability create configmap oidc-must-be-denied \
  --from-literal=check=oidc --dry-run=client -o json |
  denied tuist-ci-observability-pulse-objects
kubectl -n observability run pulse-oidc-host-check \
  --image=registry.k8s.io/pause:3.10 --restart=Never \
  --overrides='{"spec":{"hostNetwork":true}}' --dry-run=client -o json |
  denied tuist-ci-observability-pulse-pods
denied tuist-ci-externalsecret-items <<'EOF'
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata: {name: pulse-oidc-forbidden-item, namespace: observability}
spec:
  secretStoreRef: {kind: ClusterSecretStore, name: onepassword}
  dataFrom:
    - extract: {key: 'kubeconfig: tuist-staging'}
EOF

# A new kubectl process after a sleep does not prove client-go refresh inside
# Helm. Use one Helm invocation with a post-install Job that outlives its first
# signed token. Helm must write the final release state after the Job finishes.
umask 077
work="$(mktemp -d)"
release="pulse-oidc-refresh-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:?}"
export OIDC_ORIGINAL_PLUGIN="${RUNNER_TEMP:?}/kube-oidc/credential.sh"
export OIDC_EXEC_LOG="$work/exec-times"
cleanup() {
  local status=$?
  trap - EXIT
  if ! helm uninstall "$release" -n observability --ignore-not-found --wait --timeout=2m; then status=1; fi
  if ! kubectl -n observability delete job "$release" --ignore-not-found --wait=true --timeout=2m; then status=1; fi
  rm -rf "$work"
  exit "$status"
}
trap cleanup EXIT

expiry="$("$OIDC_ORIGINAL_PLUGIN" tuist-k8s-staging | jq -er '.status.expirationTimestamp')"
# credential.sh returns a cache deadline 60 seconds before the signed expiry.
duration=$(( $(date -u -d "$expiry" +%s) + 60 - $(date +%s) + 120 ))
(( duration > 120 && duration <= 900 )) || {
  echo '::error::Unexpected token lifetime; refusing an unbounded qualification Job.' >&2
  exit 1
}
cat > "$work/credential.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
response="$("$OIDC_ORIGINAL_PLUGIN" "$@")"
expiry="$(jq -er '.status.expirationTimestamp' <<<"$response")"
printf '%s\t%s\n' "$(date +%s)" "$expiry" >> "$OIDC_EXEC_LOG"
printf '%s\n' "$response"
EOF
chmod 700 "$work/credential.sh"
# Read the action's JSON directly: config view redacts the CA by default.
jq -e --arg original "$OIDC_ORIGINAL_PLUGIN" --arg plugin "$work/credential.sh" '
  if (.users | length) == 1 and .users[0].user.exec.command == $original and
     .users[0].user.exec.args == ["tuist-k8s-staging"] then
    .users[0].user.exec.command = $plugin
  else error("Expected the kube-oidc staging exec configuration") end' \
  "${KUBECONFIG:?}" > "$work/config.json"
export KUBECONFIG="$work/config.json"
mkdir -p "$work/chart/templates"
cat > "$work/chart/Chart.yaml" <<'EOF'
apiVersion: v2
name: pulse-oidc-refresh
version: 0.1.0
EOF
cat > "$work/chart/templates/job.yaml" <<'EOF'
apiVersion: batch/v1
kind: Job
metadata:
  name: {{ .Release.Name }}
  annotations:
    helm.sh/hook: post-install,post-upgrade
    helm.sh/hook-delete-policy: before-hook-creation,hook-succeeded,hook-failed
spec:
  activeDeadlineSeconds: {{ add .Values.duration 90 }}
  backoffLimit: 0
  template:
    spec:
      automountServiceAccountToken: false
      restartPolicy: Never
      securityContext:
        runAsNonRoot: true
        runAsUser: 65534
        seccompProfile: {type: RuntimeDefault}
      containers:
        - name: wait
          image: busybox:1.37.0
          command: [sh, -c]
          args: [{{ printf "sleep %v" .Values.duration | quote }}]
          securityContext:
            allowPrivilegeEscalation: false
            capabilities: {drop: [ALL]}
          resources:
            requests: {cpu: 1m, memory: 8Mi}
            limits: {cpu: 50m, memory: 32Mi}
EOF
: > "$OIDC_EXEC_LOG"
helm upgrade --install "$release" "$work/chart" -n observability \
  --set "duration=$duration" --wait --wait-for-jobs --timeout="$((duration + 180))s"
read -r first_call first_expiry < "$OIDC_EXEC_LOG"
last_call="$(tail -1 "$OIDC_EXEC_LOG" | cut -f1)"
(( first_call < last_call && last_call > $(date -u -d "$first_expiry" +%s) + 60 )) || {
  echo '::error::Helm did not demonstrate credential refresh past its first signed token expiry.' >&2
  exit 1
}
kubectl auth whoami -o json | jq -e '
  .status.userInfo.username == "github-actions:server-k8s-staging:pulse-deployment.yml"'
echo 'PASS: scoped OIDC identity, admission denials and refresh in a single Helm process.'
