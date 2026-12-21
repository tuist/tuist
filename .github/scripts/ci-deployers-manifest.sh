#!/usr/bin/env bash
# Prints the CI deployer RBAC for one workload cluster, as
# infra/k8s/ci-deployers.md applies it by hand. __NAMESPACE__ becomes the
# server namespace and __ENV__ the environment.
# Usage: ci-deployers-manifest.sh <staging|canary|production>
set -euo pipefail

environment="${1:?environment required}"
dir="${CI_DEPLOYERS_DIR:-infra/k8s/mgmt}"

case "$environment" in
  staging) namespace=tuist-staging ;;
  canary) namespace=tuist-canary ;;
  production) namespace=tuist ;;
  *) echo "unknown environment: $environment" >&2; exit 1 ;;
esac

sed -e "s/__NAMESPACE__/$namespace/g" -e "s/__ENV__/$environment/g" "$dir/ci-deployers.yaml"
extra="$dir/ci-deployers-$environment.yaml"
if [ -f "$extra" ]; then
  echo "---"
  cat "$extra"
fi
