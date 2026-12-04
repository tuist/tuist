#!/usr/bin/env bash
#MISE description="Revert a server TLS mode at runtime through the server-overrides ConfigMap, without a deploy"
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
Usage: server-runtime-switch.sh CONTEXT NAMESPACE distribution MODE|clear
       server-runtime-switch.sh CONTEXT NAMESPACE redis serve|clear
       server-runtime-switch.sh CONTEXT NAMESPACE status

Reverts a TLS link the values file moved forward, without a deploy. It writes
the key into the server-overrides ConfigMap (server.runtimeOverrides), which
beats the chart's server-defaults on every later deploy, and rolls the server.

  distribution MODE  pins TUIST_CLUSTER_DISTRIBUTION_TLS to MODE (off accept on
                     only). MODE must be one step from what the pods run and no
                     later than the values file's server.cluster.tls.mode.
  redis serve        points the server back at the plaintext Valkey while the
                     values file's redis.embedded.tls.mode is use.
  clear              removes the override, so pods return to the values file.

Moves one step at a time and only after the previous rollout finished, so a
roll mixes two neighbouring modes, which still cluster. While an override is
set the chart refuses a deploy that moves that mode. Needs write access to the
namespace. Set RELEASE_PREFIX if resources are not named tuist-tuist-*.
EOF
  exit 2
}

[[ $# -ge 3 ]] || usage
context=$1 namespace=$2 link=$3 target=${4:-}
[[ "$namespace" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] || usage
prefix=${RELEASE_PREFIX:-tuist-tuist}
overrides=$prefix-server-overrides server=$prefix-server
k() { kubectl --context "$context" -n "$namespace" "$@"; }

# The value of KEY in the overrides ConfigMap or, decoded, Secret; the Secret
# comes later in envFrom, so it wins.
override() {
  local value
  value=$(k get secret "$overrides" -o json --ignore-not-found | jq -r --arg key "$1" '.data[$key] // empty | @base64d')
  [[ -n $value ]] || value=$(k get configmap "$overrides" -o json --ignore-not-found | jq -r --arg key "$1" '.data[$key] // empty')
  printf '%s' "$value"
}

deployment=$(k get deployment "$server" -o json)
annotation() { jq -r --arg key "$1" '.metadata.annotations[$key] // empty' <<< "$deployment"; }
applied() { jq -r --arg key "$1" '.spec.template.metadata.annotations[$key] // empty' <<< "$deployment"; }

if [[ $link == status ]]; then
  echo "distribution: values file $(annotation tuist.dev/distribution-tls-mode), override '$(override TUIST_CLUSTER_DISTRIBUTION_TLS)', rolled out '$(applied tuist.dev/distribution-tls-override)'"
  redis_override=$(override TUIST_REDIS_URL)
  echo "redis: values file $(annotation tuist.dev/redis-tls-mode), override ${redis_override:+serve (plaintext Valkey)}, rolled out '$(applied tuist.dev/redis-tls-override)'"
  exit 0
fi
[[ -n $target ]] || usage

case "$link" in
  distribution)
    modes=(off accept on only) key=TUIST_CLUSTER_DISTRIBUTION_TLS
    overlay=$(annotation tuist.dev/distribution-tls-mode)
    pinned=$(override $key)
    current=${pinned:-$overlay}
    [[ $target == clear ]] && target=$overlay
    value=$target
    ;;
  redis)
    modes=(off serve use only) key=TUIST_REDIS_URL
    overlay=$(annotation tuist.dev/redis-tls-mode)
    pinned=$(override $key)
    [[ -n $pinned ]] && pinned=serve
    current=${pinned:-$overlay}
    [[ $target == clear ]] && target=$overlay
    if [[ $target == serve && $overlay != serve ]]; then
      [[ $overlay == use ]] || { echo "redis serve needs redis.embedded.tls.mode=use in the values file (it is $overlay): only then does the plaintext Valkey still run." >&2; exit 1; }
      value=redis://$prefix-redis:6379
    elif [[ $target != "$overlay" ]]; then
      echo "redis takes serve or clear." >&2; exit 2
    fi
    ;;
  *) usage ;;
esac
[[ -n $overlay ]] || { echo "$server has no tuist.dev/$link-tls-mode annotation. Deploy the chart first." >&2; exit 1; }

index() { local i; for i in "${!modes[@]}"; do [[ ${modes[$i]} == "$1" ]] && { echo "$i"; return; }; done; echo -1; }
to=$(index "$target") from=$(index "$current") top=$(index "$overlay")
[[ $to -ge 0 ]] || { echo "$link must be one of: ${modes[*]} or clear." >&2; exit 2; }
if [[ $to -gt $top ]]; then
  echo "Refusing $link $current -> $target: later than the values file's $overlay. Move forward with a deploy." >&2
  exit 1
fi
if [[ $to -eq $from ]]; then
  [[ $target == "$overlay" && -n $pinned ]] || { echo "$link already runs $current."; exit 0; }
fi
distance=$(( to > from ? to - from : from - to ))
if [[ $distance -gt 1 ]]; then
  echo "Refusing $link $current -> $target: more than one step, so old and new pods could not reach each other. Go to ${modes[$(( to > from ? from + 1 : from - 1 ))]} first." >&2
  exit 1
fi

# A deploy that rendered before this patch could roll pods on top of it.
if k get secret -l owner=helm,status=pending-upgrade -o name | grep -q .; then
  echo "A Helm upgrade is in progress in $namespace. Wait for it to finish, then run this again." >&2
  exit 1
fi
# Every pod must run the current mode, so the roll below only mixes it with
# the target, one step away.
jq -e '(.status.observedGeneration >= .metadata.generation)
  and (.status.updatedReplicas == .status.replicas)
  and (.status.availableReplicas == .status.replicas)' <<< "$deployment" > /dev/null || {
  echo "The server's previous rollout has not finished. Wait for it (kubectl rollout status deployment/$server) and run this again." >&2
  exit 1
}
if [[ "$(applied "tuist.dev/$link-tls-override")" != "$pinned" ]]; then
  echo "$overrides holds $link '$pinned' but the pods rolled out with '$(applied "tuist.dev/$link-tls-override")': it was changed without this task. Set it back, or roll the server, before switching." >&2
  exit 1
fi
if [[ $link == redis ]]; then
  valkey=$prefix-redis-tls
  [[ $target == serve ]] && valkey=$prefix-redis
  [[ $(k get deployment "$valkey" -o jsonpath='{.status.availableReplicas}') -ge 1 ]] 2>/dev/null || {
    echo "$valkey is not available, so the server cannot move to it." >&2; exit 1; }
fi

started=$SECONDS
echo "$link: $current -> $target"
k get configmap "$overrides" > /dev/null 2>&1 || k create configmap "$overrides" > /dev/null
if [[ $target == "$overlay" ]]; then
  k patch configmap "$overrides" --type json -p "[{\"op\":\"remove\",\"path\":\"/data/$key\"}]" > /dev/null
  recorded=""
else
  k patch configmap "$overrides" --type merge -p "{\"data\":{\"$key\":\"$value\"}}" > /dev/null
  recorded=$target
fi
# Rolls the server, like kubectl rollout restart, and records what it read.
k patch deployment "$server" --type merge \
  -p "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"tuist.dev/$link-tls-override\":\"$recorded\"}}}}}" > /dev/null
k rollout status deployment "$server" --timeout=15m
echo "$link runs $target on every server pod after $((SECONDS - started))s${recorded:+, held against deploys until cleared}."
