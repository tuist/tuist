#!/usr/bin/env bash
# Switches a running environment's CNPG operand image without a deploy:
#
#   cnpg-operand-switch.sh <kube-context> <namespace> <tag>   # e.g. 16.16-standard-bookworm
#   cnpg-operand-switch.sh <kube-context> <namespace> clear
#
# It records the tag as TUIST_CNPG_IMAGE_TAG in the `tuist-tuist-server-overrides`
# ConfigMap, which the chart reads with `lookup` and never owns, so the next
# deploy renders the same image. Then it patches the Cluster's imageName, and
# CNPG rolls the replicas first and switches over to one of them. Use it only
# within one PostgreSQL major: a different major is an in-place upgrade.
#
# `clear` only removes the switch; the next deploy follows the overlay again.
# Canary and production writes need a cluster elevation first.
set -euo pipefail

[ "$#" -eq 3 ] || { sed -n '2,14p' "$0" >&2; exit 64; }
context="$1" namespace="$2" tag="$3"
k() { kubectl --context "$context" -n "$namespace" --request-timeout=30s "$@"; }
switches=tuist-tuist-server-overrides
key=TUIST_CNPG_IMAGE_TAG
cluster=tuist-tuist-pg

if [ "$tag" = clear ]; then
  if k get configmap "$switches" >/dev/null 2>&1; then
    k patch configmap "$switches" --type=json -p "[{\"op\":\"remove\",\"path\":\"/data/$key\"}]" 2>/dev/null || true
  fi
  echo "Cleared $key; the next deploy uses the overlay's operand."
  exit 0
fi

current="$(k get cluster.postgresql.cnpg.io "$cluster" -o jsonpath='{.spec.imageName}')"
repository="${current%:*}"
major() { echo "${1%%.*}"; }
[ "$(major "${current##*:}")" = "$(major "$tag")" ] ||
  { echo "$current -> $tag changes the PostgreSQL major; refusing." >&2; exit 1; }

k create configmap "$switches" --dry-run=client -o json |
  jq --arg key "$key" --arg tag "$tag" '.data[$key] = $tag' |
  k apply --server-side --field-manager=rollout-switch -f - >/dev/null
echo "Set $switches/$key=$tag"

started="$(date +%s)"
k patch cluster.postgresql.cnpg.io "$cluster" --type=merge -p "{\"spec\":{\"imageName\":\"$repository:$tag\"}}" >/dev/null
# Wait for the operator to pick the change up, then for every instance on it.
sleep 15
until [ "$(k get cluster.postgresql.cnpg.io "$cluster" -o jsonpath='{.status.phase}')" = "Cluster in healthy state" ] &&
  [ -z "$(k get pods -l "cnpg.io/cluster=$cluster" -o jsonpath="{range .items[?(@.metadata.labels.cnpg\.io/instanceName)]}{.spec.containers[0].image}{\"\n\"}{end}" | grep -v ":$tag\$")" ]; do
  [ $(($(date +%s) - started)) -lt 1200 ] || { echo "Not healthy on $tag after 20 minutes." >&2; exit 1; }
  sleep 5
done
echo "$cluster on $repository:$tag, primary $(k get cluster.postgresql.cnpg.io "$cluster" -o jsonpath='{.status.currentPrimary}'), after $(($(date +%s) - started))s"
