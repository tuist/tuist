#!/usr/bin/env bash
set -euo pipefail

# Waits until a remote execution worker's daemon has settled every prebuilt
# VM shape (PREBUILD_SHAPES, read from the worker's config ConfigMap) of the
# template tag: built now (`template ready`), already on the host from an
# earlier run (`default template` at startup lists it in ready_shapes), or
# left for its first create because the VMs' container has no room to build
# it. Fails on a template build failure, so a broken image fails the deploy
# instead of the account's actions.
#
# A worker without floor slots (workers.sharedHosts.floorSlots: 0, production)
# starts its VMs' container at 1 GiB, too small for any shape, so its daemon
# defers the shapes not already on the host and builds them once the server
# grows it. Canary keeps a floor slot, so its workers still build the
# template before production.
#
# Without a readable PREBUILD_SHAPES it waits for two ready shapes.
#
# Usage: remote-execution-worker-templates.sh <namespace> <pod> <template tag>
namespace=$1
pod=$2
tag=$3
config=$(kubectl -n "$namespace" get pod "$pod" \
  -o jsonpath='{.spec.volumes[?(@.name=="config")].configMap.name}' 2>/dev/null || true)
shapes=""
if [ -n "$config" ]; then
  shapes=$(kubectl -n "$namespace" get configmap "$config" -o jsonpath='{.data.config\.env}' 2>/dev/null \
    | sed -n 's/^PREBUILD_SHAPES=//p' | tr ',' '\n' | sed '/^$/d' | sort -u || true)
fi
for _ in $(seq 1 120); do
  log=$(kubectl -n "$namespace" logs "$pod" -c sandboxd 2>/dev/null || true)
  failed=$(jq -Rr --arg tag "$tag" \
    'fromjson? | select(.tag == $tag and .msg == "template build failed") | "\(.shape): \(.error)"' <<< "$log")
  if [ -n "$failed" ]; then
    echo "::error::$pod failed to build template $tag: $failed"
    exit 1
  fi
  ready=$(jq -Rr --arg tag "$tag" '
    fromjson? | select(.tag == $tag)
    | if .msg == "template ready" then .shape
      elif .msg == "default template" then (.ready_shapes // [])[] | "\(.VCPUs)x\(.MemoryMB)"
      else empty end' <<< "$log" | sort -u)
  if [ -z "$shapes" ]; then
    if [ "$(grep -c . <<< "$ready" || true)" -ge 2 ]; then
      echo "$pod has its templates ready"
      exit 0
    fi
  else
    deferred=$(jq -Rr --arg tag "$tag" '
      fromjson? | select(.tag == $tag and (.msg | startswith("leaving a template shape for its first create")))
      | .shape' <<< "$log" | sort -u)
    missing=$(comm -23 <(echo "$shapes") <(printf '%s\n%s\n' "$ready" "$deferred" | sed '/^$/d' | sort -u))
    if [ -z "$missing" ]; then
      left=$(comm -23 <(echo "$shapes") <(echo "$ready" | sed '/^$/d'))
      if [ -n "$left" ]; then
        echo "::notice::$pod left $(echo $left) of template $tag for their first create; its VMs' container has no room to build them yet"
      fi
      echo "$pod has its templates ready"
      exit 0
    fi
  fi
  sleep 5
done
echo "::error::$pod did not report its templates ready within ten minutes"
kubectl -n "$namespace" logs "$pod" -c sandboxd --tail=80 || true
exit 1
