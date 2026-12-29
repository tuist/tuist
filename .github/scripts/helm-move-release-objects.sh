#!/usr/bin/env bash
# Hands rendered objects that another release in the same namespace still owns
# to this release, by rewriting Helm's ownership annotations, so a chart can
# take over an object another chart rendered before. Helm refuses to adopt an
# object annotated for another release. The previous owner must already have
# stopped rendering the object and kept it (helm.sh/resource-policy: keep).
# Objects that are absent, already owned by this release, or owned by any other
# release stay untouched. Idempotent.
# Usage: helm-move-release-objects.sh <rendered-json-array> <from-release> <to-release> <namespace>
set -euo pipefail
render="${1:?rendered JSON array required}"
from="${2:?previous release required}"
to="${3:?release required}"
namespace="${4:?namespace required}"

objects="$(jq -c --arg ns "$namespace" '
  .[] | select(.metadata.name != null) | {
    resource: "\(.kind).\(.apiVersion | split("/") | if length == 2 then "\(.[1]).\(.[0])" else "\(.[0])." end)",
    namespace: (.metadata.namespace // $ns),
    name: .metadata.name
  }
' "$render")"

lookups="$(mktemp -d)"
trap 'rm -rf "$lookups"' EXIT
export MOVE_LOOKUPS="$lookups" MOVE_FROM="$from" MOVE_NAMESPACE="$namespace"
index=0
while IFS= read -r object; do
  [[ -n "$object" ]] || continue
  index=$((index + 1))
  printf '%s\n' "$object" > "$lookups/$index.object"
done <<< "$objects"

# Probe up to eight objects in parallel; annotate/label mutations stay
# sequential, and any lookup error still fails the script.
# shellcheck disable=SC2016 # expanded by the worker shell
find "$lookups" -name '*.object' -printf '%f\n' | sed 's/\.object$//' |
  xargs -r -P 8 -n 1 bash -c '
    set -euo pipefail
    index=$0
    object="$(cat "$MOVE_LOOKUPS/$index.object")"
    resource="$(jq -r ".resource" <<< "$object")"
    object_namespace="$(jq -r ".namespace" <<< "$object")"
    name="$(jq -r ".name" <<< "$object")"
    if ! live="$(kubectl --request-timeout=30s -n "$object_namespace" get "$resource" "$name" --ignore-not-found -o json)"; then
      touch "$MOVE_LOOKUPS/$index.failed"
      exit 0
    fi
    [[ -n "$live" ]] || exit 0
    owned="$(jq -r --arg from "$MOVE_FROM" --arg ns "$MOVE_NAMESPACE" "
      .metadata.annotations[\"meta.helm.sh/release-name\"] == \$from and
        .metadata.annotations[\"meta.helm.sh/release-namespace\"] == \$ns
    " <<< "$live")"
    [[ "$owned" == true ]] || exit 0
    printf "%s %s %s\n" "$resource" "$object_namespace" "$name" > "$MOVE_LOOKUPS/$index.move"
  '
if compgen -G "$lookups/*.failed" > /dev/null; then
  echo "Could not look up some rendered objects; see the kubectl errors above." >&2
  exit 1
fi
find "$lookups" -name '*.move' -exec cat {} + | while read -r resource object_namespace name; do
  [[ -n "$resource" ]] || continue
  echo "Moving $resource/$name from release $from to $to."
  kubectl --request-timeout=30s -n "$object_namespace" annotate --overwrite "$resource" "$name" \
    "meta.helm.sh/release-name=$to" "meta.helm.sh/release-namespace=$namespace"
  kubectl --request-timeout=30s -n "$object_namespace" label --overwrite "$resource" "$name" app.kubernetes.io/managed-by=Helm
done
