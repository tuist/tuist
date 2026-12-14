#!/usr/bin/env bash
# Moves Helm release history from the Secret driver to the ConfigMap driver,
# once per release, so a deployer can run Helm without reading Secrets.
#
#   helm-storage-to-configmap.sh <namespace> <release>...
#
# A release whose history is already in ConfigMaps is left alone without
# touching Secrets, so after the move this needs no Secret access. Each record
# is copied under the same name and labels; the Secret records stay, for a
# rollback to the Secret driver, until a person deletes them. Prints no record
# contents.
set -euo pipefail

namespace="$1"
shift
for release in "$@"; do
  selector="owner=helm,name=$release"
  if [[ -n "$(kubectl -n "$namespace" get configmaps -l "$selector" -o name)" ]]; then
    echo "$release: history already in ConfigMaps"
    continue
  fi
  if ! records="$(kubectl -n "$namespace" get secrets -l "$selector" -o json 2>/dev/null)"; then
    # Without Secret access, a release with live objects has history this
    # identity cannot move; one without any has none to move.
    if kubectl -n "$namespace" get statefulsets,deployments,services,configmaps -o json |
        jq -e --arg r "$release" 'any(.items[]; .metadata.annotations["meta.helm.sh/release-name"] == $r)' >/dev/null; then
      echo "::error::$release: cannot read its Helm Secrets to move them; a person with admin access runs this script once." >&2
      exit 1
    fi
    echo "$release: not installed; the first install starts it in ConfigMaps"
    continue
  fi
  count="$(jq '.items | length' <<<"$records")"
  if [[ "$count" == 0 ]]; then
    echo "$release: no history; the first install starts it in ConfigMaps"
    continue
  fi
  # The Secret driver's `release` value is the ConfigMap driver's, base64
  # encoded once more by the API.
  jq -c '.items[] | {apiVersion: "v1", kind: "ConfigMap",
    metadata: {name: .metadata.name, namespace: .metadata.namespace, labels: .metadata.labels},
    data: {release: (.data.release | @base64d)}}' <<<"$records" |
    kubectl create -f - >/dev/null
  moved="$(HELM_DRIVER=configmap helm history "$release" -n "$namespace" --max 1000 -o json | jq length)"
  if [[ "$moved" != "$count" ]]; then
    echo "::error::$release: Helm reads $moved of $count revisions from ConfigMaps." >&2
    exit 1
  fi
  echo "$release: moved $count revisions to ConfigMaps"
done
