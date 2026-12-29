#!/usr/bin/env bash
# Execute the production diff step against a disposable history, without GitHub.
set -euo pipefail
root=$(git rev-parse --show-toplevel)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
yq -r '.jobs.check-releases.steps[] | select(.id == "deployable") | .run' \
  "$root/.github/workflows/server-production-deployment.yml" > "$work/step"
git init -q "$work/history"
cd "$work/history"
git config user.name test
git config user.email test@example.org
mkdir -p .github/workflows
cp "$root/.github/workflows/server-deployment.yml" .github/workflows/
git add . && git commit -qm base
BASE=$(git rev-parse HEAD)
export BASE
export EVENT_NAME=push RUN_ID=2 REPO=test/repo GITHUB_OUTPUT="$work/out"
gh() {
  case "$2" in
    */runs\?*) echo "1 $BASE" ;;
    */runs/1/jobs\?*) echo true ;;
    *) return 1 ;;
  esac
}
export -f gh

check() {
  local path=$1 expected=$2
  git checkout -q --detach "$BASE"
  mkdir -p "$(dirname "$path")"
  echo change >> "$path"
  git add . && git commit -qm change
  : > "$GITHUB_OUTPUT"
  HEAD_SHA=$(git rev-parse HEAD) bash "$work/step" >/dev/null
  local actual
  actual=$(awk -F= '{v[$1]=$2} END {print v["deployable-changed"],v["platform-changed"],v["observability-changed"],v["tailscale-operator-changed"]}' "$GITHUB_OUTPUT")
  [[ "$actual" == "$expected" ]] || { echo "$path: expected $expected, got $actual"; exit 1; }
}

check infra/helm/tailscale-operator/values.yaml 'true false false true'
check infra/helm/rack-cache-gateways/templates/service.yaml 'true true false false'
check infra/mise/tasks/k8s/install-platform.sh 'true true false false'
check infra/mise/tasks/k8s/origin-certificate-keys.sh 'true true false false'
check infra/helm/k8s-monitoring/values.yaml 'true false true false'
check infra/helm/k8s-monitoring/README.md 'false false false false'
check infra/helm/k8s-monitoring/alerts.json 'false false false false'
check infra/helm/mdm/values.yaml 'false false false false'
check server/lib/tuist.ex 'true false false false'
