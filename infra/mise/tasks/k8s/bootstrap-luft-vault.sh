#!/usr/bin/env bash
#MISE description="Seed Luft's production 1Password store with the current operator context (people only)"
set -euo pipefail
set +x

manifest="$(dirname "$0")/../../../k8s/mgmt/bootstrap/luft-onepassword.yaml"
context=$(kubectl config current-context)
k() { kubectl --context "$context" -n luft "$@"; }

if [[ $(k get clustersecretstore onepassword -o jsonpath='{.spec.provider.onepasswordSDK.vault}') != tuist-k8s-production ]]; then
  echo "Expected the production cluster, got $context" >&2
  exit 1
fi

# A rebuild needs the initial token before ESO can read its own vault.
# Never replace an existing token during a routine store update.
existing=$(k get secret onepassword-sa-token --ignore-not-found -o name)
if [[ -z $existing ]]; then
  token=$(op read --account tuist.1password.com op://tuist-k8s-production-luft/ESO_SERVICE_ACCOUNT_TOKEN/credential)
  [[ $token == ops_?* ]] || { echo 'Invalid 1Password service account token' >&2; exit 1; }
  printf '%s' "$token" | k create secret generic onepassword-sa-token --from-file=token=/dev/stdin
  unset token
fi

k apply -f "$manifest"
k wait --for=condition=Ready secretstore/onepassword --timeout=2m
k wait --for=condition=Ready externalsecret/onepassword-sa-token --timeout=2m
