#!/usr/bin/env bash
# Prints one sorted line per node pair whose pod-network health probe
# (cilium-health: ICMP and HTTP from one node to the other node's health
# endpoint) is not known to be passing. That probe crosses the same overlay
# as pod traffic, so a pair that starts appearing after a Cilium change is a
# pair whose pods lost each other.
#
#   "<src> -> <dst>"          the probe fails
#   "<src> -> <dst> pending"  no result yet, or only one older than
#                             PROBED_AFTER (UTC, YYYY-MM-DDTHH:MM:SS)
#   "<src> -> ?"              the agent on <src> could not be asked, or has no
#                             results yet (a just-started agent reports
#                             `"nodes": null` until its first probe cycle)
#
# Used by .github/workflows/cilium-apply.yml; tested offline by
# cilium-health-pairs.test.sh.
set -euo pipefail

PROBED_AFTER="${PROBED_AFTER:-}"
EXEC_TIMEOUT="${EXEC_TIMEOUT:-20}"

kubectl -n kube-system get pod -l k8s-app=cilium \
  -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.nodeName}{"\n"}{end}' |
  while read -r pod node; do
    [ -n "$pod" ] || continue
    # An agent that hangs on exec must not hang the job: a job timeout is a
    # cancellation, and a cancelled run never rolls back.
    if ! status="$(timeout "$EXEC_TIMEOUT" kubectl -n kube-system exec "$pod" -c cilium-agent -- \
      cilium-health status -o json 2>/dev/null)"; then
      echo "$node -> ?"
      continue
    fi
    if ! echo "$status" | jq -r --arg src "$node" --arg after "$PROBED_AFTER" '
      if (.nodes // null) == null then "\($src) -> ?"
      else
        .nodes[]
        | select(.name != $src)
        | (.["health-endpoint"]["primary-address"] // {}) as $ep
        | if (($ep.http.status // "") != "") or (($ep.icmp.status // "") != "") then
            "\($src) -> \(.name)"
          elif ($ep.http == null) or ($ep.icmp == null)
            or (($ep.http.lastProbed // "")[0:19] < $after)
            or (($ep.icmp.lastProbed // "")[0:19] < $after) then
            "\($src) -> \(.name) pending"
          else empty end
      end'; then
      echo "$node -> ?"
    fi
  done | sort -u
