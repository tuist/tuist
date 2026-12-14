#!/usr/bin/env bash
# Switches a running environment's server image between the bookworm and
# trixie builds of the commit it already runs, without a deploy:
#
#   server-debian-suite-switch.sh <kube-context> <namespace> bookworm|trixie
#   server-debian-suite-switch.sh <kube-context> <namespace> clear
#
# It records the suite in the `tuist-tuist-server-overrides` ConfigMap, which the
# chart reads with `lookup` and never owns, so the next deploy renders the
# same suite. Then it points the server, processor and swift-registry-sync
# Deployments at that build and waits for their rollouts. Every deploy builds
# both suites, so the other build of the running commit exists.
#
# `clear` only removes the switch; the next deploy follows the overlay again.
#
# Canary and production writes need a cluster elevation first.
set -euo pipefail

[ "$#" -eq 3 ] || { sed -n '2,15p' "$0" >&2; exit 64; }
context="$1" namespace="$2" suite="$3"
k() { kubectl --context "$context" -n "$namespace" --request-timeout=30s "$@"; }
switches=tuist-tuist-server-overrides
key=TUIST_SERVER_DEBIAN_SUITE

if [ "$suite" = clear ]; then
  if k get configmap "$switches" >/dev/null 2>&1; then
    k patch configmap "$switches" --type=json -p "[{\"op\":\"remove\",\"path\":\"/data/$key\"}]" 2>/dev/null || true
  fi
  echo "Cleared $key; the next deploy uses the overlay's suite."
  exit 0
fi
case "$suite" in bookworm | trixie) ;; *) echo "suite must be bookworm, trixie or clear" >&2; exit 64 ;; esac

release=tuist-tuist
current="$(k get deployment "$release-server" -o jsonpath='{.spec.template.spec.containers[?(@.name=="server")].image}')"
repository="${current%:*}"
tag="${current##*:}"
tag="${tag%-trixie}"
[ "$suite" = trixie ] && tag="$tag-trixie"
image="$repository:$tag"

# Refuse before touching anything if that build doesn't exist.
name="${repository#*/}"
token="$(curl -fsS "https://${repository%%/*}/token?scope=repository:$name:pull" | jq -r .token)"
curl -fsS -o /dev/null -H "Authorization: Bearer $token" \
  -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json' \
  "https://${repository%%/*}/v2/$name/manifests/$tag" ||
  { echo "$image does not exist; nothing changed." >&2; exit 1; }

# The switch first, so a deploy that starts meanwhile renders the same suite.
k create configmap "$switches" --dry-run=client -o json |
  jq --arg key "$key" --arg suite "$suite" '.data[$key] = $suite' |
  k apply --server-side --field-manager=rollout-switch -f - >/dev/null
echo "Set $switches/$key=$suite"

started="$(date +%s)"
deployments=()
# One roll at a time, so a node never carries the surge pods of all three.
for component in server processor swift-registry-sync; do
  if k get deployment "$release-$component" >/dev/null 2>&1; then
    k set image "deployment/$release-$component" "$component=$image" >/dev/null
    k rollout status "deployment/$release-$component" --timeout=20m
    deployments+=("$release-$component")
  fi
done
echo "${deployments[*]} on $image after $(($(date +%s) - started))s"
