#!/usr/bin/env bash
#MISE description="Bootstrap protected app-vault stores, or remove their obsolete namespace-local tokens after cutover (people only)"
# Run on a person's Mac with a temporary admin KUBECONFIG, never in an agent.
# See infra/k8s/app-secret-stores.md. Does not rotate or revoke any token.
set -euo pipefail
set +x
unset OP_SERVICE_ACCOUNT_TOKEN OP_CONNECT_HOST OP_CONNECT_TOKEN

env="${1:?usage: bootstrap-app-secret-stores.sh <staging|canary|production> [--cleanup]}"
case "$env" in staging|canary|production) ;; *) echo 'Invalid environment' >&2; exit 64 ;; esac
mode="${2:-}"
case "$mode" in ''|--cleanup) ;; *) echo 'Invalid option' >&2; exit 64 ;; esac
root="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
context="$(kubectl config current-context)"
k() { kubectl --context "$context" "$@"; }
[[ $(k get clustersecretstore onepassword -o jsonpath='{.spec.provider.onepasswordSDK.vault}') == "tuist-k8s-$env" ]] || {
  echo "STOP: $context is not the expected $env cluster" >&2; exit 1;
}
apps=(observability)
[[ $env != production ]] || apps+=(slack typesense mdm tuist-ops)

if [[ $mode == --cleanup ]]; then
  # Require every consumer to have migrated and refreshed before removing the
  # old credential. Do not remove a token-sync object we have not reviewed.
  for app in "${apps[@]}"; do
    consumers="$(k -n "$app" get externalsecrets -o json)"
    jq -e --arg store "onepassword-$app" '
      (.items | length > 0) and all(.items[];
        .spec.secretStoreRef.kind == "ClusterSecretStore" and .spec.secretStoreRef.name == $store)' <<<"$consumers" >/dev/null || {
      echo "STOP: $app still has consumers outside its new store (or none)" >&2; exit 1;
    }
    jq -e 'all(.items[]; (.spec.target.name // .metadata.name) != "onepassword-sa-token")' <<<"$consumers" >/dev/null || {
      echo "STOP: $app still has an old token-sync ExternalSecret" >&2; exit 1;
    }
    while read -r name; do
      before="$(k -n "$app" get externalsecret "$name" -o jsonpath='{.status.refreshTime}')"
      k -n "$app" annotate externalsecret "$name" force-sync="$(date +%s)-$RANDOM" --overwrite >/dev/null
      deadline=$((SECONDS + 180))
      until k -n "$app" get externalsecret "$name" -o json | jq -e --arg before "$before" '
        (.status.refreshTime // "") > $before and
        any(.status.conditions[]?; .type == "Ready" and .status == "True")' >/dev/null; do
        [[ $SECONDS -lt $deadline ]] || { echo "STOP: $app/$name did not refresh" >&2; exit 1; }
        sleep 3
      done
    done < <(jq -r '.items[].metadata.name' <<<"$consumers")
  done
  for app in "${apps[@]}"; do
    k -n "$app" delete secretstore onepassword --ignore-not-found
    k -n "$app" delete secret onepassword-sa-token --ignore-not-found
  done
  echo 'Old app-local stores and tokens removed. Rotate the four production app tokens next.'
  exit 0
fi

# The initial bootstrap saved tokens in Founders. Migrate that copy to the
# app's own vault, matching Luft's self-sync lifecycle. Never replace an
# existing vault item or central Secret during a routine bootstrap rerun.
for app in "${apps[@]}"; do
  vault="tuist-k8s-$env-$app"
  vault_id="$(op vault get "$vault" --account tuist.1password.com --format json | jq -er .id)"
  items="$(op item list --vault "$vault" --account tuist.1password.com --format json)"
  count="$(jq '[.[] | select(.title == "ESO_SERVICE_ACCOUNT_TOKEN")] | length' <<<"$items")"
  if [[ $count == 0 ]]; then
    token="$(op read --account tuist.1password.com "op://Founders/ESO $vault/credential")"
  elif [[ $count == 1 ]]; then
    token="$(op read --account tuist.1password.com "op://$vault/ESO_SERVICE_ACCOUNT_TOKEN/credential")"
  else
    echo "STOP: duplicate token items in $vault" >&2; exit 1
  fi
  [[ $token == ops_?* ]] || { echo "STOP: invalid token for $vault" >&2; exit 1; }
  OP_SERVICE_ACCOUNT_TOKEN="$token" op vault list --format json | jq -e --arg id "$vault_id" '
    length == 1 and .[0].id == $id' >/dev/null || {
    echo "STOP: token must read only $vault" >&2; exit 1;
  }
  if [[ $count == 0 ]]; then
    printf '%s' "$token" | jq -Rs '{title: "ESO_SERVICE_ACCOUNT_TOKEN", category: "API_CREDENTIAL",
      fields: [{id: "credential", label: "credential", type: "CONCEALED", value: .}]}' |
      op item create --vault "$vault" --account tuist.1password.com - >/dev/null
  fi
  if [[ -z $(k -n onepassword get secret "$app-onepassword-sa-token" --ignore-not-found -o name) ]]; then
    printf '%s' "$token" | k -n onepassword create secret generic "$app-onepassword-sa-token" --from-file=token=/dev/stdin
  fi
  unset token
done

sed "s/__ENV__/$env/g" "$root/infra/k8s/mgmt/app-secret-stores.yaml" | k apply -f -
[[ $env != production ]] || k apply -f "$root/infra/k8s/mgmt/app-secret-stores-production.yaml"
for app in "${apps[@]}"; do
  k wait --for=condition=Ready "clustersecretstore/onepassword-$app" --timeout=180s
  k -n onepassword wait --for=condition=Ready "externalsecret/$app-onepassword-sa-token" --timeout=180s
done
echo 'Protected stores are Ready. No consumer, old token or deployment switch was changed.'
