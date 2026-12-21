#!/usr/bin/env bash
#MISE description="Revert server.internalTLS at runtime, without a deploy: move its callers back to plaintext and cap the mode on later deploys"
#USAGE arg "<env>" help="staging | canary | production"
#USAGE arg "<cap>" help="serve (callers back to plaintext) | off (also stop the TLS listener) | clear (remove the cap)"
set -euo pipefail

# The runtime revert of server.internalTLS (infra/helm/tuist/README.md,
# "Internal API"). It never needs a push, an image or a deploy:
#
#   serve  The runners controller, the Linux cache-volumes agent, sandboxd,
#          remote execution, Kura (server.internalTLS.kura) and new Linux
#          runner Pods (server.internalTLS.runnerDispatch) call the
#          server's plaintext port again. The server keeps serving TLS, so
#          callers that have not moved yet keep working.
#   off    serve, then the server pods restart without the TLS listener.
#   clear  Deletes the cap. The next deploy renders the overlay's mode again
#          (the chart refuses `use` from a capped `off`: cap `serve` first).
#
# The cap is the TUIST_INTERNAL_TLS_CAP key of the operator-owned ConfigMap
# <release>-server-overrides, shared with the other runtime switches
# (server.runtimeOverrides); this script touches only its own key. Helm never
# renders it; the server reads it through envFrom, the tuist chart with `lookup`
# and renders the capped mode, and the remote-execution chart renders
# serverTLS off while it exists, so every later deploy keeps the revert.
# The script also sets the live server Deployment's mode annotation to the cap
# and drops the gateway's server-tls annotation, so the charts' step guards
# compare the next deploy with what actually runs.

env=$1
cap=$2
case "$env" in
  staging) namespace=tuist-staging ;;
  canary) namespace=tuist-canary ;;
  production) namespace=tuist ;;
  *) echo "unknown env $env" >&2; exit 2 ;;
esac
case "$cap" in serve | off | clear) ;; *) echo "cap must be serve, off or clear" >&2; exit 2 ;; esac

ROOT="${ROOT:-$(git rev-parse --show-toplevel)}"
release=${RELEASE:-tuist}
sandboxes=${SANDBOXES_NAMESPACE:-tuist-sandboxes}
runners=${RUNNERS_NAMESPACE:-tuist-runners}
remote_execution=${REMOTE_EXECUTION_RELEASE:-remote-execution}
context=${KUBE_CONTEXT-tuist-k8s-$env}
kubectl_args=()
[ -n "$context" ] && kubectl_args=(--context "$context")
k() { kubectl "${kubectl_args[@]}" "$@"; }
# sandboxd-upgrade.sh runs "$KUBECTL" as one word: give it the context in a wrapper.
wrapper=$(mktemp)
trap 'rm -f "$wrapper"' EXIT
printf '#!/bin/sh\nexec kubectl %s "$@"\n' "${context:+--context $context}" > "$wrapper"
chmod +x "$wrapper"
export KUBECTL="$wrapper"

server="$release-$release-server"
override="$server-overrides"
plain="http://$server.$namespace.svc.cluster.local:80"
started=$(date +%s)
say() { echo "[$(($(date +%s) - started))s] $*"; }

if [ "$cap" = clear ]; then
  k -n "$namespace" patch configmap "$override" --type json -p '[{"op":"remove","path":"/data/TUIST_INTERNAL_TLS_CAP"}]' >/dev/null 2>&1 || true
  say "cap removed; the next deploy renders server.internalTLS.mode from the overlay"
  exit 0
fi

previous=$(k -n "$namespace" get configmap "$override" -o jsonpath='{.data.TUIST_INTERNAL_TLS_CAP}' 2>/dev/null || true)
# The cap first: a deploy that starts now already renders it. Merge only this
# key: other switches share the ConfigMap.
k -n "$namespace" get configmap "$override" >/dev/null 2>&1 || k -n "$namespace" create configmap "$override" >/dev/null
k -n "$namespace" patch configmap "$override" --type merge -p "{\"data\":{\"TUIST_INTERNAL_TLS_CAP\":\"$cap\"}}" >/dev/null
say "cap $cap set in $namespace/$override"

# Callers back to plaintext. The controller and cache-volumes read the URL
# from TUIST_SERVER_INTERNAL_URL (their arguments refer to it).
for object in "$namespace deployment/$release-$release-runners-controller" "$runners daemonset/$release-$release-runner-cache-volumes"; do
  read -r ns name <<< "$object"
  if k -n "$ns" get "$name" -o jsonpath='{.spec.template.spec.containers[0].env[*].name}' 2>/dev/null | grep -qw TUIST_SERVER_INTERNAL_URL; then
    k -n "$ns" set env "$name" -c "$(k -n "$ns" get "$name" -o jsonpath='{.spec.template.spec.containers[0].name}')" TUIST_SERVER_INTERNAL_URL="$plain" >/dev/null
    say "$ns/$name rolls onto $plain"
  fi
done

# sandboxd and remote-execution workers read SERVER_URL from their ConfigMap
# at startup; the in-place updater restarts each daemon whose ConfigMap moved.
set_server_url() { # <namespace> <configmap>
  local body
  body=$(k -n "$1" get configmap "$2" -o json 2>/dev/null) || return 1
  jq -e '.data["config.env"] | test("(?m)^SERVER_URL=https://")' <<< "$body" >/dev/null || return 1
  jq --arg url "$plain" '{data: {"config.env": (.data["config.env"] | gsub("(?m)^SERVER_URL=https://[^\n]*"; "SERVER_URL=" + $url))}}' <<< "$body" |
    k -n "$1" patch configmap "$2" --type merge --patch-file /dev/stdin >/dev/null
  say "$1/$2 SERVER_URL -> $plain"
}
daemonsets=()
set_server_url "$sandboxes" "$release-$release-sandboxd-config" && daemonsets+=("$release-$release-sandboxd")
set_server_url "$sandboxes" "$remote_execution-workers-config" && daemonsets+=("$remote_execution-workers")

gateway="$remote_execution-gateway"
if [ "$(k -n "$sandboxes" get deployment "$gateway" -o jsonpath='{.metadata.annotations.tuist\.dev/server-tls}' 2>/dev/null)" = true ]; then
  k -n "$sandboxes" set env "deployment/$gateway" TUIST_URL="$plain" >/dev/null
  k -n "$sandboxes" annotate deployment "$gateway" tuist.dev/server-tls- >/dev/null
  say "$sandboxes/$gateway rolls onto $plain"
fi

wait_rollouts() {
  k -n "$namespace" rollout status "deployment/$release-$release-runners-controller" --timeout=10m >/dev/null 2>&1 || true
  k -n "$runners" rollout status "daemonset/$release-$release-runner-cache-volumes" --timeout=30m >/dev/null 2>&1 || true
  k -n "$sandboxes" rollout status "deployment/$gateway" --timeout=10m >/dev/null 2>&1 || true
}
wait_rollouts
say "controller, cache-volumes and gateway rolled out"
for ds in "${daemonsets[@]}"; do
  k -n "$sandboxes" get daemonset "$ds" >/dev/null 2>&1 || continue
  bash "$ROOT/.github/scripts/sandboxd-upgrade.sh" "$sandboxes" "$ds"
  say "$sandboxes/$ds daemons restarted in place"
done

# Linux runner Pods' sidecars (server.internalTLS.runnerDispatch): the
# controller, now on plaintext, rolls idle Pods built with the TLS URL. Before
# the listener stops, wait until none is left. Pods running a job keep it:
# their metrics and interactive shell stop reaching the server at `off` until
# the job ends; the job itself reports over plaintext.
tls_runners() { # <claimed: true|false>
  k -n "$runners" get pods -l tuist.dev/runner=true -o json 2>/dev/null |
    jq --argjson claimed "$1" '[.items[] | select(.metadata.deletionTimestamp == null
      and ((.metadata.annotations // {})["tuist.dev/dispatch-tls-url"] // "" | startswith("https://"))
      and (((.metadata.labels // {})["tuist.dev/runner-pool-owner"] // "") != "") == $claimed)] | length'
}
if [ "$cap" = off ]; then
  for _ in $(seq 1 90); do [ "$(tls_runners false)" = 0 ] && break; sleep 10; done
fi
say "runner Pods on the TLS dispatch URL: $(tls_runners false) idle, $(tls_runners true) running a job"

# The server: the annotation the step guards read, then the listener.
k -n "$namespace" annotate deployment "$server" tuist.dev/internal-tls-mode="$cap" --overwrite >/dev/null
# Kura takes its control-plane URL from the server (TUIST_KURA_TUIST_TLS_URL
# unless the cap is set), so moving it back needs server pods that read the cap.
kura_tls=$(k -n "$namespace" get deployment "$server" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="TUIST_KURA_TUIST_TLS_URL")].value}' 2>/dev/null || true)
if [ "$cap" = off ] || [ "$previous" = off ] || [ -n "$kura_tls" ]; then
  # TUIST_INTERNAL_TLS_CAP reaches the server through envFrom (needs
  # server.runtimeOverrides.enabled); it applies at a pod's start.
  k -n "$namespace" rollout restart "deployment/$server" >/dev/null
  k -n "$namespace" rollout status "deployment/$server" --timeout=30m >/dev/null
  say "server pods restarted with the TLS listener $([ "$cap" = off ] && echo off || echo on)"
fi
if [ -n "$kura_tls" ]; then
  # The reconciler re-applies every instance within a few ticks (200 a
  # minute); the controller then rolls each one behind its primary handoff.
  kura_namespace=${KURA_NAMESPACE:-kura}
  https_instances() {
    k -n "$kura_namespace" get kurainstances -o json |
      jq --arg url "$kura_tls" '[.items[] | select(any(.spec.extraEnv[]?; .name == "KURA_CONTROL_PLANE_URL" and .value == $url))] | length'
  }
  for _ in $(seq 1 60); do [ "$(https_instances)" = 0 ] && break; sleep 10; done
  say "KuraInstances on $kura_tls: $(https_instances)"
  # Done when no template and no pod mounts the CA. Not when every StatefulSet
  # is Ready: an instance held for an unrelated reason (a replica that cannot
  # schedule) never is, and its pods that predate the move never had the CA.
  for _ in $(seq 1 180); do
    templates=$(k -n "$kura_namespace" get statefulsets -o json | jq '[.items[] | select(.spec.template.spec.volumes // [] | any(.name == "server-internal-ca"))] | length')
    pods=$(k -n "$kura_namespace" get pods -o json | jq '[.items[] | select(.metadata.deletionTimestamp == null and (.spec.volumes // [] | any(.name == "server-internal-ca")))] | length')
    pending=$((templates + pods))
    [ "$pending" = 0 ] && break
    sleep 10
  done
  say "Kura StatefulSets or pods still mounting the CA: $pending"
fi
say "done: internal TLS capped at $cap in $env"
