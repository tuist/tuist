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
#   off    serve, then, once a last look finds no caller on TLS, the server
#          pods restart without the TLS listener.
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
# TLS, or when it could not read one. `off` then does not stop the listener, and
# leaves the cap at `serve`, so pods that start meanwhile keep serving TLS.
# Seeing a Helm deploy in progress needs `list secrets`, which only
# cluster-admin has: without it `serve` warns and `off` refuses.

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

tls="https://$server."
kura=${KURA_NAMESPACE:-kura}
# wait_zero <tries> <function>: until the function prints 0, ten seconds apart.
wait_zero() {
  local tries=${INTERNAL_TLS_TRIES:-$1}
  while [ "$("$2" || true)" != 0 ]; do
    tries=$((tries - 1))
    [ "$tries" -gt 0 ] || return 1
    sleep "${INTERNAL_TLS_POLL_SECONDS:-10}"
  done
}
# exists <namespace> <object>: a failed read is not an absent object.
exists() {
  local found
  found=$(k -n "$1" get "$2" --ignore-not-found -o name) || { unfinished "cannot read $1/$2"; return 1; }
  [ -n "$found" ]
}
set_cap() { k -n "$namespace" patch configmap "$override" --type merge -p "{\"data\":{\"TUIST_INTERNAL_TLS_CAP\":\"$1\"}}" >/dev/null; }
# restart_server <mode>: one patch restarts the pods, which read the cap at
# start through envFrom (server.runtimeOverrides.enabled), and records the mode
# for the charts' step guards, so a repeat never sees only one of them.
restart_server() {
  k -n "$namespace" patch deployment "$server" --type merge -p "$(jq -n --arg mode "$1" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{
    metadata: {annotations: {"tuist.dev/internal-tls-mode": $mode}},
    spec: {template: {metadata: {annotations: {"kubectl.kubernetes.io/restartedAt": $now}}}}}')" >/dev/null
}
finish() { # exits unless every step so far finished
  [ "$incomplete" = 0 ] && return 0
  echo "::error::some callers in $env may still use internal TLS, so this run did not stop its listener. See the warnings and run this again."
  exit 1
}

# The cap first, so a deploy that starts now already renders it. `serve` for
# `off` too: under `off`, any server pod that starts has no listener, and
# callers still use it. Merge only this key: other switches share the ConfigMap.
exists "$namespace" "configmap/$override" || [ "$incomplete" != 0 ] || k -n "$namespace" create configmap "$override" >/dev/null
# A finished `off` stays as it is: going through `serve` would start the
# listener again only to stop it.
live_cap=$(k -n "$namespace" get configmap "$override" -o jsonpath='{.data.TUIST_INTERNAL_TLS_CAP}')
live_mode=$(k -n "$namespace" get deployment "$server" -o jsonpath='{.metadata.annotations.tuist\.dev/internal-tls-mode}')
stopped=false
if [ "$cap" = off ] && [ "$live_cap" = off ] && [ "$live_mode" = off ]; then
  stopped=true
  say "the listener is already off; checking its callers"
else
  set_cap serve
  say "cap serve set in $namespace/$override"
fi
live_mode=${live_mode:-off}

# Callers back to plaintext. The controller and cache-volumes read the URL
# from TUIST_SERVER_INTERNAL_URL (their arguments refer to it).
for object in "$namespace deployment/$release-$release-runners-controller" "$runners daemonset/$release-$release-runner-cache-volumes"; do
  read -r ns name <<< "$object"
  body=$(k -n "$ns" get "$name" --ignore-not-found -o json) || { unfinished "cannot read $ns/$name"; continue; }
  if jq -e 'any(.spec.template.spec.containers[0].env[]?; .name == "TUIST_SERVER_INTERNAL_URL")' <<< "${body:-null}" >/dev/null; then
    k -n "$ns" set env "$name" -c "$(jq -r '.spec.template.spec.containers[0].name' <<< "$body")" TUIST_SERVER_INTERNAL_URL="$plain" >/dev/null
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
gateway_tls=$(k -n "$sandboxes" get deployment "$gateway" --ignore-not-found -o jsonpath='{.metadata.annotations.tuist\.dev/server-tls}') ||
  unfinished "cannot read $sandboxes/$gateway"
if [ "$gateway_tls" = true ]; then
  k -n "$sandboxes" set env "deployment/$gateway" TUIST_URL="$plain" >/dev/null
  k -n "$sandboxes" annotate deployment "$gateway" tuist.dev/server-tls- >/dev/null
  say "$sandboxes/$gateway rolls onto $plain"
fi

wait_rollout() { # <namespace> <object> <timeout>
  exists "$1" "$2" || return 0
  k -n "$1" rollout status "$2" --timeout="$3" >/dev/null || unfinished "$1/$2 did not finish rolling out"
}
wait_rollout "$namespace" "deployment/$release-$release-runners-controller" 10m
wait_rollout "$runners" "daemonset/$release-$release-runner-cache-volumes" 30m
wait_rollout "$sandboxes" "deployment/$gateway" 10m
say "waited for the controller, cache-volumes and gateway"
# Also when the URL was already plaintext: a run that stopped here left daemons
# on the old one. The updater skips a daemon that loaded the current ConfigMap,
# and only warns about one it leaves on another.
restart_daemons() { # <daemonset>
  exists "$sandboxes" "daemonset/$1" || return 0
  if ! bash "$ROOT/.github/scripts/sandboxd-upgrade.sh" "$sandboxes" "$1" | tee "$upgrade_log"; then
    unfinished "the $sandboxes/$1 daemons did not all restart"
  elif grep -qE '::warning::Leaving |does not report the configuration it loaded' "$upgrade_log"; then
    unfinished "a $sandboxes/$1 daemon may still run its old configuration"
  else
    say "$sandboxes/$1 daemons restarted"
  fi
}
restart_daemons "$release-$release-sandboxd"
# As remote-execution-deployment.yml rolls them.
SANDBOXD_UPGRADE_REPLACE_IDLE_SECONDS=300 SANDBOXD_UPGRADE_REPLACE_READY_SECONDS=2700 restart_daemons "$remote_execution-workers"

# The server keeps its listener here. Kura takes its control-plane and
# authorization URL from it (TUIST_KURA_TUIST_TLS_URL unless a cap is set), so
# moving Kura needs server pods that started with the cap.
body=$(k -n "$namespace" get deployment "$server" -o json)
has_env() { jq -e --arg name "$1" 'any(.spec.template.spec.containers[0].env[]?; .name == $name and (.value // "") != "")' <<< "$body" >/dev/null; }
# A deploy at `off` renders no listener port, and a restart cannot add one. The
# recorded mode then stays `off`, or the charts would allow `use` too early.
mode=serve
if [ "$stopped" = false ] && ! has_env TUIST_INTERNAL_TLS_PORT; then
  mode=off
  say "the server was deployed without a TLS listener; a deploy at serve adds it"
fi
if [ "$stopped" = true ]; then
  :
elif has_env TUIST_KURA_TUIST_TLS_URL || { [ "$cap" = serve ] && [ "$live_mode" = off ]; }; then
  restart_server "$mode"
elif [ "$live_mode" != off ]; then
  k -n "$namespace" annotate deployment "$server" tuist.dev/internal-tls-mode="$mode" --overwrite >/dev/null
fi
# A repeat may find a restart the previous run did not see finish.
wait_rollout "$namespace" "deployment/$server" 30m

# The reconciler re-applies every instance within a few ticks (200 a minute);
# the controller then rolls each one behind its primary handoff.
https_instances() {
  k -n "$kura" get kurainstances -o json |
    jq --arg tls "$tls" '[.items[] | select(any(.spec.extraEnv[]?; (.value // "") | startswith($tls)))] | length'
}
# Done when no template and no pod mounts the CA. Not when every StatefulSet
# is Ready: an instance held for an unrelated reason (a replica that cannot
# schedule) never is, and its pods that predate the move never had the CA.
kura_with_ca() {
  local templates pods
  templates=$(k -n "$kura" get statefulsets -o json) && pods=$(k -n "$kura" get pods -o json) || return 1
  jq -n --argjson pods "$(jq '[.items[] | select(.metadata.deletionTimestamp == null and (.spec.volumes // [] | any(.name == "server-internal-ca")))] | length' <<< "$pods")" \
    --argjson templates "$(jq '[.items[] | select(.spec.template.spec.volumes // [] | any(.name == "server-internal-ca"))] | length' <<< "$templates")" '$pods + $templates'
}
wait_zero 60 https_instances || unfinished "KuraInstances still use the TLS URL"
wait_zero 180 kura_with_ca || unfinished "Kura StatefulSets or pods still mount the CA"
say "waited for Kura"

# Linux runner Pods' sidecars (server.internalTLS.runnerDispatch): the
# controller, now on plaintext, rolls idle Pods built with the TLS URL. Before
# the listener stops, wait until none is left. Pods running a job keep it:
# their metrics and interactive shell stop reaching the server at `off` until
# the job ends; the job itself reports over plaintext.
tls_runners() { # <claimed: true|false>
  k -n "$runners" get pods -l tuist.dev/runner=true -o json |
    jq --argjson claimed "$1" '[.items[] | select(.metadata.deletionTimestamp == null
      and ((.metadata.annotations // {})["tuist.dev/dispatch-tls-url"] // "" | startswith("https://"))
      and (((.metadata.labels // {})["tuist.dev/runner-pool-owner"] // "") != "") == $claimed)] | length'
}
idle_tls_runners() { tls_runners false; }
if [ "$cap" = off ]; then
  wait_zero 90 idle_tls_runners || unfinished "idle runner Pods still use the TLS dispatch URL"
fi

# A last look. A Helm deploy that rendered before the cap can put a caller back
# on TLS until it ends; one that starts from here on renders the cap. So first
# that no deploy is in progress, then every caller's live URL. Only a release's
# newest revision counts: a recovered deploy leaves its own at pending-upgrade.
# (A deploy that fails later and rolls back restores the TLS URLs all the same,
# which nothing here can prevent: README.md, "Internal API".)
for ns in "$namespace" "$sandboxes"; do
  if ! revisions=$(k -n "$ns" get secrets -l owner=helm -o jsonpath='{range .items[*]}{.metadata.labels.name}{" "}{.metadata.labels.version}{" "}{.metadata.labels.status}{"\n"}{end}'); then
    warning="cannot tell whether a deploy is in progress in $ns; one could put callers back on TLS"
    if [ "$cap" = off ]; then unfinished "$warning"; else echo "::warning::$warning"; fi
    continue
  fi
  deploys=$(sort -k1,1 -k2,2n <<< "$revisions" | awk '{status[$1] = $3} END {for (r in status) if (status[r] ~ /^pending-/) printf "%s ", r}')
  [ -z "$deploys" ] || unfinished "a Helm deploy of ${deploys% } is in progress in $ns; run this again once it ends, or recover the release if it was cancelled"
done
for object in "$namespace deployment/$release-$release-runners-controller" "$runners daemonset/$release-$release-runner-cache-volumes" \
  "$sandboxes deployment/$gateway" "$sandboxes configmap/$release-$release-sandboxd-config" "$sandboxes configmap/$remote_execution-workers-config"; do
  read -r ns name <<< "$object"
  body=$(k -n "$ns" get "$name" --ignore-not-found -o json) || { unfinished "cannot read $ns/$name"; continue; }
  ! jq -e --arg tls "$tls" 'any((.spec // .data // {}) | .. | strings; contains($tls))' <<< "${body:-null}" >/dev/null ||
    unfinished "$ns/$name is on the TLS URL"
done
INTERNAL_TLS_TRIES=1 wait_zero 1 https_instances || unfinished "KuraInstances are on the TLS URL"
finish

if [ "$cap" = off ]; then
  say "no caller is on TLS; runner Pods that run a job and used it: $(tls_runners true || echo unknown)"
  if [ "$stopped" = false ]; then
    set_cap off
    restart_server off
  fi
  k -n "$namespace" rollout status "deployment/$server" --timeout=30m >/dev/null
fi
say "done: internal TLS capped at $cap in $env"
