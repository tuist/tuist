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
#
# A run that stopped halfway can be repeated: every step looks at what is live,
# not at what an earlier run set. It exits non-zero while a caller may still use
# TLS, and `off` then leaves the listener on.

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
upgrade_log=$(mktemp)
trap 'rm -f "$wrapper" "$upgrade_log"' EXIT
printf '#!/bin/sh\nexec kubectl %s "$@"\n' "${context:+--context $context}" > "$wrapper"
chmod +x "$wrapper"
export KUBECTL="$wrapper"

server="$release-$release-server"
override="$server-overrides"
plain="http://$server.$namespace.svc.cluster.local:80"
started=$(date +%s)
say() { echo "[$(($(date +%s) - started))s] $*"; }
incomplete=0
unfinished() { incomplete=1; echo "::warning::$*"; }

if [ "$cap" = clear ]; then
  k -n "$namespace" patch configmap "$override" --type json -p '[{"op":"remove","path":"/data/TUIST_INTERNAL_TLS_CAP"}]' >/dev/null 2>&1 || true
  say "cap removed; the next deploy renders server.internalTLS.mode from the overlay"
  exit 0
fi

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
  body=$(k -n "$1" get configmap "$2" -o json --ignore-not-found) || { unfinished "cannot read $1/$2"; return 0; }
  jq -e '.data["config.env"] // "" | test("(?m)^SERVER_URL=https://")' <<< "${body:-null}" >/dev/null || return 0
  if jq --arg url "$plain" '{data: {"config.env": (.data["config.env"] | gsub("(?m)^SERVER_URL=https://[^\n]*"; "SERVER_URL=" + $url))}}' <<< "$body" |
    k -n "$1" patch configmap "$2" --type merge --patch-file /dev/stdin >/dev/null; then
    say "$1/$2 SERVER_URL -> $plain"
  else
    unfinished "cannot change SERVER_URL in $1/$2"
  fi
}
set_server_url "$sandboxes" "$release-$release-sandboxd-config"
set_server_url "$sandboxes" "$remote_execution-workers-config"

gateway="$remote_execution-gateway"
if [ "$(k -n "$sandboxes" get deployment "$gateway" -o jsonpath='{.metadata.annotations.tuist\.dev/server-tls}' 2>/dev/null)" = true ]; then
  k -n "$sandboxes" set env "deployment/$gateway" TUIST_URL="$plain" >/dev/null
  k -n "$sandboxes" annotate deployment "$gateway" tuist.dev/server-tls- >/dev/null
  say "$sandboxes/$gateway rolls onto $plain"
fi

wait_rollout() { # <namespace> <object> <timeout>
  k -n "$1" get "$2" >/dev/null 2>&1 || return 0
  k -n "$1" rollout status "$2" --timeout="$3" >/dev/null 2>&1 || unfinished "$1/$2 did not finish rolling out"
}
wait_rollout "$namespace" "deployment/$release-$release-runners-controller" 10m
wait_rollout "$runners" "daemonset/$release-$release-runner-cache-volumes" 30m
wait_rollout "$sandboxes" "deployment/$gateway" 10m
say "waited for the controller, cache-volumes and gateway"
# Also when the URL was already plaintext: a run that stopped here left daemons
# on the old one. The updater skips a daemon that loaded the current ConfigMap.
for ds in "$release-$release-sandboxd" "$remote_execution-workers"; do
  k -n "$sandboxes" get daemonset "$ds" >/dev/null 2>&1 || continue
  bash "$ROOT/.github/scripts/sandboxd-upgrade.sh" "$sandboxes" "$ds" | tee "$upgrade_log"
  ! grep -q "does not report the configuration it loaded" "$upgrade_log" || unfinished "a $sandboxes/$ds daemon may still run its old configuration"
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
  [ "$(tls_runners false)" = 0 ] || unfinished "idle runner Pods still use the TLS dispatch URL"
  if [ "$incomplete" != 0 ]; then
    echo "::error::callers may still use TLS, so its listener stays on. The cap is set; run this again."
    exit 1
  fi
fi
say "runner Pods on the TLS dispatch URL: $(tls_runners false) idle, $(tls_runners true) running a job"

# The server: the annotation the step guards read, and the listener.
live_mode=$(k -n "$namespace" get deployment "$server" -o jsonpath='{.metadata.annotations.tuist\.dev/internal-tls-mode}')
# A deploy at `off` renders no listener port, and a restart cannot add one. The
# recorded mode then stays `off`, or the charts would allow `use` too early.
mode=$cap
if [ "$cap" = serve ] && ! k -n "$namespace" get deployment "$server" -o json |
  jq -e 'any(.spec.template.spec.containers[0].env[]?; .name == "TUIST_INTERNAL_TLS_PORT")' >/dev/null; then
  mode=off
  say "the server was deployed without a TLS listener; the next deploy adds it"
fi
# Kura takes its control-plane URL from the server (TUIST_KURA_TUIST_TLS_URL
# unless the cap is set), so moving it back needs server pods that read the cap.
kura_tls=$(k -n "$namespace" get deployment "$server" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="TUIST_KURA_TUIST_TLS_URL")].value}' 2>/dev/null || true)
if [ "$cap" = off ] || [ "$live_mode" = off ] || [ -n "$kura_tls" ]; then
  # TUIST_INTERNAL_TLS_CAP reaches the server through envFrom (needs
  # server.runtimeOverrides.enabled); it applies at a pod's start. One patch
  # restarts them and records the mode, so a repeat never sees only one.
  k -n "$namespace" patch deployment "$server" --type merge -p "$(jq -n --arg mode "$mode" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{
    metadata: {annotations: {"tuist.dev/internal-tls-mode": $mode}},
    spec: {template: {metadata: {annotations: {"kubectl.kubernetes.io/restartedAt": $now}}}}}')" >/dev/null
else
  k -n "$namespace" annotate deployment "$server" tuist.dev/internal-tls-mode="$mode" --overwrite >/dev/null
fi
# A repeat may find a restart the previous run did not see finish.
k -n "$namespace" rollout status "deployment/$server" --timeout=30m >/dev/null
say "server pods run with the TLS listener $([ "$mode" = off ] && echo off || echo on)"
if [ -n "$kura_tls" ]; then
  # The reconciler re-applies every instance within a few ticks (200 a
  # minute); the controller then rolls each one behind its primary handoff.
  kura_namespace=${KURA_NAMESPACE:-kura}
  https_instances() {
    k -n "$kura_namespace" get kurainstances -o json |
      jq --arg url "$kura_tls" '[.items[] | select(any(.spec.extraEnv[]?; .name == "KURA_CONTROL_PLANE_URL" and .value == $url))] | length'
  }
  for _ in $(seq 1 60); do [ "$(https_instances)" = 0 ] && break; sleep 10; done
  [ "$(https_instances)" = 0 ] || unfinished "KuraInstances still use $kura_tls"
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
  [ "$pending" = 0 ] || unfinished "$pending Kura StatefulSets or pods still mount the CA"
fi
[ "$incomplete" = 0 ] || { echo "::error::internal TLS is capped at $cap in $env, but some callers did not move; see the warnings and run this again."; exit 1; }
say "done: internal TLS capped at $cap in $env"
