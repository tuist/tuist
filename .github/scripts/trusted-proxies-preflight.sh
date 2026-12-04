#!/usr/bin/env bash
# Refuses a server deploy whose trusted proxies the cluster cannot resolve.
#
# The server believes forwarding headers only from `server.trustedProxies`
# (TUIST_TRUSTED_PROXIES). An in-cluster Service name there that resolves to
# nothing makes it trust no proxy, so every request through the ingress counts
# as coming from an ingress Pod and every client shares one rate-limit budget:
# sign-in stops for everyone within minutes. The Service lives in the platform
# chart, so restoring an older platform revision (`staging_platform_revision`,
# a manual `helm rollback platform`) can remove it before this deploy runs.
#
# Usage: trusted-proxies-preflight.sh <values.yaml>...
# Merges the values files in order (later wins) and checks every entry of the
# form <service>.<namespace>.svc.cluster.local has at least one endpoint
# address. Addresses and CIDRs need no check; other names are reported and
# left alone, since they cannot be resolved from here.

set -euo pipefail

[ "$#" -gt 0 ] || { echo "usage: $0 <values.yaml>..." >&2; exit 2; }

entries="$(yq ea -o=json '. as $i ireduce ({}; . * $i) | .server.trustedProxies // []' "$@" | jq -r '.[]')"

if [ -z "$entries" ]; then
  echo "No trusted proxies configured; the server trusts every private peer."
  exit 0
fi

failed=0
while IFS= read -r entry; do
  name="${entry%.}"
  if [[ "$name" =~ ^([a-z0-9-]+)\.([a-z0-9-]+)\.svc\.cluster\.local$ ]]; then
    service="${BASH_REMATCH[1]}"
    namespace="${BASH_REMATCH[2]}"
    if ! addresses="$(kubectl --request-timeout=20s -n "$namespace" get endpointslices \
      -l "kubernetes.io/service-name=$service" -o json | jq '[.items[].endpoints[]?.addresses[]?] | length')"; then
      echo "::error::Could not read the endpoints of trusted proxy Service $namespace/$service."
      failed=1
    elif [ "$addresses" -eq 0 ]; then
      echo "::error::Trusted proxy Service $namespace/$service has no endpoints (or does not exist). Deploy the platform chart that creates it first; without it the server trusts no proxy and every client shares one rate-limit budget."
      failed=1
    else
      echo "Trusted proxy $namespace/$service: $addresses address(es)."
    fi
  elif [[ "$name" =~ ^[0-9a-fA-F:.]+(/[0-9]+)?$ ]]; then
    echo "Trusted proxy $entry: literal address."
  else
    echo "::warning::Trusted proxy $entry is not an in-cluster Service name; not checked."
  fi
done <<< "$entries"

exit "$failed"
