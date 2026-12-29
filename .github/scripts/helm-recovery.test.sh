#!/usr/bin/env bash
# Exercise the workflow's recovery decisions without cluster credentials.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
yq -er '.jobs.deploy.steps[] | select(.name == "Recover interrupted Helm releases") | .run' \
  .github/workflows/server-deployment.yml > "$work/recover"
export HELM_RELEASE_NAME=tuist NAMESPACE=test
helm() {
  case $1 in
    list) [[ $PENDING != unavailable ]] || return 1
          if [[ $PENDING =~ ${!#} ]]; then echo "$PENDING"; fi ;;
    history) echo "$HISTORY" ;;
    rollback) echo "$*" ;;
    *) return 1 ;;
  esac
}
kubectl() { echo "$*"; }
export -f helm kubectl

check() {
  local output rc=0
  output=$(PENDING=$1 HISTORY=$2 bash "$work/recover" 2>"$work/log") || rc=$?
  if [[ $3 == stop ]]; then
    [[ $rc != 0 && $output != *'delete secret'* && $output != *'rollback '* ]] && return 0
  elif [[ $rc == 0 && $output == "$3" ]]; then
    return 0
  fi
  cat "$work/log"
  echo "$1 $2: expected '$3', got '$output' (exit $rc)"
  exit 1
}

first='[{"revision":1,"status":"pending-install"}]'
check unavailable '' stop
check tuist-unrelated "$first" ''
check tuist "$first" stop
check tuist-runner-nodes "$first" '-n test delete secret -l owner=helm,name=tuist-runner-nodes,version=1,status=pending-install'
check tuist-cnpg-cluster '[{"revision":21,"status":"pending-install"}]' stop
check tuist-xcresult-processor '[{"revision":3,"status":"deployed"}]' ''
for state in pending-upgrade pending-rollback; do
  latest="{\"revision\":21,\"status\":\"$state\"}"
  check tuist-cnpg-cluster "[$latest]" stop
  check tuist-rack-nodes "[$latest,{\"revision\":19,\"status\":\"deployed\"},{\"revision\":20,\"status\":\"failed\"}]" \
    'rollback tuist-rack-nodes 19 --namespace test --timeout 5m'
done

# Exercise the installer's actual hook selection, including the target cluster.
sed -n '/^admission_ready() {/,/^fi$/p' infra/mise/tasks/k8s/install-platform.sh > "$work/hooks"
WL_KUBECONFIG="$work/cluster"
log() { :; }
helm() { [[ $KUBECONFIG == "$WL_KUBECONFIG" && $* == 'status platform --namespace platform' && $installed == true ]]; }
kubectl() {
  [[ $KUBECONFIG == "$WL_KUBECONFIG" ]] || return 1
  case $* in
    '-n platform get secret platform-ingress-nginx-admission '*) echo "$bundle" ;;
    'get validatingwebhookconfiguration platform-ingress-nginx-admission -o json') echo "{\"webhooks\":[$hooks]}" ;;
    *) return 1 ;;
  esac
}
check_hooks() {
  local installed=$1 bundle=$2 hooks=$3 HELM_SET_ARGS=()
  source "$work/hooks"
  [[ ${HELM_SET_ARGS[*]} == "$4" ]] || { echo "Unexpected hook decision: $*"; exit 1; }
}
match='{"clientConfig":{"caBundle":"abc"}}'
check_hooks true abc "$match,$match" --no-hooks
check_hooks true abc "$match,{}" ''
check_hooks true abc '' ''
check_hooks true stale "$match" ''
check_hooks true '' "$match" ''
check_hooks false abc "$match" ''
