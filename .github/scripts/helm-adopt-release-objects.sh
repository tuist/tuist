#!/usr/bin/env bash
# Labels rendered objects that already claim this release through Helm's
# annotations but lack its managed-by label, typically after a manual
# `kubectl apply`. Helm refuses to adopt such objects and fails the upgrade.
# Objects without the release annotations stay untouched.
# Usage: helm-adopt-release-objects.sh <rendered-json-array> <release> <namespace>
set -euo pipefail
render="${1:?rendered JSON array required}"
release="${2:?release required}"
namespace="${3:?namespace required}"

groups="$(jq -c --arg ns "$namespace" '
  [.[] | select(.metadata.name != null) | {
    resource: "\(.kind).\(.apiVersion | split("/") | if length == 2 then "\(.[1]).\(.[0])" else "\(.[0])." end)",
    namespace: (.metadata.namespace // $ns),
    name: .metadata.name
  }] | group_by([.resource, .namespace])[] | {resource: .[0].resource, namespace: .[0].namespace, names: (map(.name) | unique)}
' "$render")"

# One lookup per resource type and namespace, eight at a time: one after
# another, the ~70 lookups of the tuist release took about 36 seconds of
# every deploy. Each worker writes the orphans it finds; labeling stays
# sequential, and a lookup that fails still fails the script.
lookups="$(mktemp -d)"
trap 'rm -rf "$lookups"' EXIT
export ADOPT_LOOKUPS="$lookups" ADOPT_RELEASE="$release" ADOPT_NAMESPACE="$namespace"
index=0
while IFS= read -r group; do
  [[ -n "$group" ]] || continue
  index=$((index + 1))
  printf '%s\n' "$group" > "$lookups/$index.group"
done <<< "$groups"
# shellcheck disable=SC2016 # expanded by the worker shell
find "$lookups" -name '*.group' -printf '%f\n' | sed 's/\.group$//' |
  xargs -r -P 8 -n 1 bash -c '
    set -euo pipefail
    index=$0
    group="$(cat "$ADOPT_LOOKUPS/$index.group")"
    resource="$(jq -r ".resource" <<< "$group")"
    object_namespace="$(jq -r ".namespace" <<< "$group")"
    mapfile -t names < <(jq -r ".names[]" <<< "$group")
    if ! live="$(kubectl --request-timeout=30s -n "$object_namespace" get "$resource" "${names[@]}" --ignore-not-found -o json)"; then
      touch "$ADOPT_LOOKUPS/$index.failed"
      exit 0
    fi
    [[ -n "$live" ]] || exit 0
    jq -r --arg release "$ADOPT_RELEASE" --arg ns "$ADOPT_NAMESPACE" \
      --arg resource "$resource" --arg object_namespace "$object_namespace" "
      (if .kind == \"List\" then .items else [.] end)[] |
        select(.metadata.annotations[\"meta.helm.sh/release-name\"] == \$release and
          .metadata.annotations[\"meta.helm.sh/release-namespace\"] == \$ns and
          .metadata.labels[\"app.kubernetes.io/managed-by\"] != \"Helm\") |
        \"\(\$resource) \(\$object_namespace) \(.metadata.name)\"
    " <<< "$live" > "$ADOPT_LOOKUPS/$index.orphans"
  '
if compgen -G "$lookups/*.failed" > /dev/null; then
  echo "Could not look up some rendered objects; see the kubectl errors above." >&2
  exit 1
fi
find "$lookups" -name '*.orphans' -exec cat {} + | while read -r resource object_namespace name; do
  echo "Adopting $resource/$name into release $release: adding the missing managed-by label."
  kubectl --request-timeout=30s -n "$object_namespace" label --overwrite "$resource" "$name" app.kubernetes.io/managed-by=Helm
done
