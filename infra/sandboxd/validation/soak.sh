#!/usr/bin/env bash
# Soaks one Linux sandbox node for hours: N sandboxes loop through create,
# memory burst, pause/resume (one pause cut mid-snapshot), a daemon handover,
# archive with memory, and a warm restore, and every step that must keep a
# guest's memory checks a checksummed buffer the guest holds. Each
# Firecracker's VMA count (/proc/<pid>/maps) is sampled throughout.
#
# The driver is cmd/sandbox-soak. This script builds it, copies it into the
# sandboxd Pod's vmm container (which outlives the daemon's restarts) and
# starts `sandbox-soak run` there against the admin API, with an archive
# store on the Pod's loopback. It then streams the driver's JSON lines and
# performs the handovers the driver asks for, the way
# .github/scripts/sandboxd-upgrade.sh restarts a daemon for a new
# configuration: arm, toggle the sandboxd image between <tag> and
# <tag>@<digest>, wait for the new daemon. Ctrl-C asks the driver to stop
# after its current phase; it deletes its sandboxes on the way out.
#
# The sandboxes are the admin API's, which the server has no rows for, so the
# server neither reserves memory for them nor keeps the carve-out above its
# floor for them. Raise the node's floor (`sandboxes.memoryGiB` in the
# environment's values) to SOAK_MEMORY_GIB for the soak window and lower it
# again after; the script refuses to start below it and grows the vmm
# container to it when the Pod still runs at an older floor.
#
# Usage: infra/sandboxd/validation/soak.sh <kubectl-context> [sandbox-soak run flags]
#   e.g. soak.sh tuist-k8s-staging -sandboxes 4 -duration 6h
# Environment: NAMESPACE (tuist-sandboxes), POD (when the namespace holds
# more than one sandboxd Pod), SOAK_MEMORY_GIB (32), EVIDENCE_DIR.
set -euo pipefail

context=${1:?usage: soak.sh <kubectl-context> [sandbox-soak run flags]}
shift
namespace=${NAMESPACE:-tuist-sandboxes}
need_gib=${SOAK_MEMORY_GIB:-32}
annotation=sandboxes.tuist.dev/handover
run=soak-$(date -u +%Y%m%d%H%M)
evidence=${EVIDENCE_DIR:-$PWD/$run}
here=$(cd "$(dirname "$0")" && pwd)
k() { kubectl --context "$context" -n "$namespace" "$@"; }
log() { echo "$(date -u +%H:%M:%S) $*" >&2; }

mkdir -p "$evidence"
log "building sandbox-soak"
(cd "$here/.." && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 GOWORK=off go build -trimpath -o "$evidence/sandbox-soak" ./cmd/sandbox-soak)

pod=${POD:-}
if [ -z "$pod" ]; then
  pods=$(k get pods -l app.kubernetes.io/name=sandboxd --field-selector=status.phase=Running -o jsonpath='{.items[*].metadata.name}')
  read -ra list <<< "$pods"
  [ "${#list[@]}" = 1 ] || { echo "found sandboxd Pods '$pods'; set POD" >&2; exit 1; }
  pod=${list[0]}
fi
vmm() { k exec "$pod" -c vmm -- "$@"; }
daemon() { k exec "$pod" -c sandboxd -- "$@"; }

config_map=$(k get pod "$pod" -o json | jq -r '.spec.volumes[] | select(.name == "config") | .configMap.name')
config_json=$(k get configmap "$config_map" -o json)
# The hash the daemon logs: of the file, trailing newline and all.
config_sha256=$(jq -j '.data."config.env"' <<< "$config_json" | sha256sum | cut -d' ' -f1)
floor=$(jq -j '.data."config.env"' <<< "$config_json" | sed -n 's/^MEMORY_FLOOR_GIB=//p')
if [ "${floor:-0}" -lt "$need_gib" ]; then
  echo "$pod's memory floor is ${floor:-unknown} GiB; the soak needs $need_gib (sandboxes.memoryGiB in the values, or SOAK_MEMORY_GIB)." >&2
  exit 1
fi

# The vmm container's limit: the first memory.max above its /vmm leaf.
vmm_limit() {
  vmm sh -c 'p=$(sed -n "s/^0:://p" /proc/self/cgroup)
    while [ -n "$p" ] && [ "$p" != / ]; do
      v=$(cat "/sys/fs/cgroup$p/memory.max"); [ "$v" != max ] && { echo "$v"; exit; }; p=$(dirname "$p")
    done; echo max'
}
limit=$(vmm_limit)
if [ "$limit" != max ] && [ "$limit" -lt $((need_gib << 30)) ]; then
  log "growing $pod's vmm container from $((limit >> 20)) MiB to $need_gib GiB"
  k patch pod "$pod" --subresource resize --type=strategic -p "$(jq -cn --arg m "${need_gib}Gi" \
    '{spec: {containers: [{name: "vmm", resources: {requests: {memory: $m}, limits: {memory: $m}}}]}}')" >/dev/null
  for _ in $(seq 1 60); do
    limit=$(vmm_limit)
    [ "$limit" = max ] || [ "$limit" -ge $((need_gib << 30)) ] && break
    sleep 5
  done
  [ "$limit" = max ] || [ "$limit" -ge $((need_gib << 30)) ] || { echo "the resize did not take: $(k get pod "$pod" -o jsonpath='{.status.resize}')" >&2; exit 1; }
fi

admin=$(daemon printenv ADMIN_ADDR) || { echo "$pod has no admin API (sandboxes.admin.enabled)" >&2; exit 1; }
metrics=$(daemon printenv METRICS_ADDR)
dir=/data/sandboxes/soak/$run
vmm mkdir -p "$dir/control"
k cp -c vmm "$evidence/sandbox-soak" "$pod:$dir/sandbox-soak" >/dev/null
flags=""
[ $# -eq 0 ] || flags=$(printf ' %q' "$@")
vmm sh -c "cd $dir && chmod 755 sandbox-soak && touch control/heartbeat || exit 1
  setsid nohup ./sandbox-soak run -admin http://$admin -metrics http://$metrics/metrics -prefix $run \
    -store-dir $dir/store -control-dir $dir/control$flags >run.jsonl 2>run.err </dev/null &
  echo \$! > run.pid"
log "started $run in $pod:$dir; evidence in $evidence"
started=$(date -u +%Y-%m-%dT%H:%M:%SZ)

stop_requested=false
trap 'stop_requested=true; log "asking the driver to stop after its current phase"; vmm touch "$dir/control/stop" || true' INT TERM

metrics_text() { daemon sh -c 'curl -fsS "http://$METRICS_ADDR/metrics"' 2>/dev/null || true; }

# handover <round>: restart the daemon in place; prints the result JSON.
handover() {
  local started_at=$SECONDS status old_id image image_id nonce until marker armed new_id lazy logs attached lost
  for _ in $(seq 1 120); do
    lazy=$(metrics_text | awk '/^sandboxd_handover_blocked\{reason="(lazy_disks|memory_loading)"\}/ {n += $2} END {print n + 0}')
    [ "${lazy:-0}" = 0 ] && break
    sleep 5
  done
  status=$(k get pod "$pod" -o json)
  old_id=$(jq -r '.status.containerStatuses[] | select(.name == "sandboxd") | .containerID' <<< "$status")
  image=$(jq -r '.spec.containers[] | select(.name == "sandboxd") | .image' <<< "$status")
  image_id=$(jq -r '.status.containerStatuses[] | select(.name == "sandboxd") | .imageID' <<< "$status")
  if [[ $image == *@sha256:* ]]; then
    image=${image%@sha256:*}
  elif [[ ${image_id##*@} == sha256:* ]]; then
    image=$image@${image_id##*@}
  else
    jq -cn --arg i "$image_id" '{ok: false, reason: "the running image has no digest to toggle to", image_id: $i}'
    return
  fi
  nonce=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
  until=$(date -u -d "+5 minutes" +%Y-%m-%dT%H:%M:%SZ)
  marker=$(jq -cn --arg c "$old_id" --arg u "$until" --arg n "$nonce" '{container: $c, until: $u, nonce: $n}')
  k annotate pod "$pod" --overwrite "$annotation=$marker" >/dev/null
  armed=false
  for _ in $(seq 1 36); do
    if k logs "$pod" -c sandboxd --since=5m 2>/dev/null | jq -Rre --arg n "$nonce" --arg sum "$config_sha256" \
      'fromjson? | select(.msg == "handover armed" and .nonce == $n and .config_sha256 == $sum)' >/dev/null; then
      armed=true
      break
    fi
    sleep 5
  done
  if [ "$armed" != true ]; then
    k annotate pod "$pod" "$annotation-" >/dev/null || true
    jq -cn '{ok: false, reason: "the daemon did not arm its handover in 3 minutes"}'
    return
  fi
  k patch pod "$pod" --type=strategic -p "$(jq -cn --arg i "$image" '{spec: {containers: [{name: "sandboxd", image: $i}]}}')" >/dev/null
  new_id=""
  for _ in $(seq 1 120); do
    new_id=$(k get pod "$pod" -o json | jq -r --arg old "$old_id" \
      '.status.containerStatuses[] | select(.name == "sandboxd" and .ready and .containerID != $old) | .containerID')
    [ -n "$new_id" ] && break
    sleep 5
  done
  k annotate pod "$pod" "$annotation-" >/dev/null || true
  if [ -z "$new_id" ]; then
    jq -cn '{ok: false, reason: "the daemon did not come back ready in 10 minutes"}'
    return
  fi
  logs=$(k logs "$pod" -c sandboxd --since=10m 2>/dev/null || true)
  attached=$(jq -Rr --arg p "$run-" 'fromjson? | select(.msg == "sandbox re-attached" and (.sandbox // "" | startswith($p))) | .sandbox' <<< "$logs" | wc -l)
  lost=$(jq -Rr --arg p "$run-" 'fromjson? | select((.msg | test("handed-over|re-attaching")) and (.sandbox // "" | startswith($p))) | .sandbox' <<< "$logs" | wc -l)
  jq -cn --argjson a "$attached" --argjson l "$lost" --argjson s $((SECONDS - started_at)) --arg i "$image" \
    '{ok: true, reattached: $a, lost: $l, seconds: $s, image: $i}'
}

# Every 15 s: heartbeat, the driver's new lines, and a handover it asks for.
seen=0
done_rounds=" "
while :; do
  out=$(vmm sh -c "cd $dir && touch control/heartbeat
    alive=0; kill -0 \$(cat run.pid) 2>/dev/null && alive=1
    echo \$alive \$(cat control/handover-request 2>/dev/null || echo 0)
    tail -n +$((seen + 1)) run.jsonl") || { log "kubectl exec failed; retrying"; sleep 15; continue; }
  read -r alive request <<< "$(head -n1 <<< "$out")"
  new=$(tail -n +2 <<< "$out")
  if [ -n "$new" ]; then
    printf '%s\n' "$new" >> "$evidence/run.jsonl"
    seen=$((seen + $(wc -l <<< "$new")))
    jq -r 'select(.event | IN("round", "failure", "handover_result", "stopping", "summary")) |
      "\(.ts[11:19]) \(.event) \(del(.seq, .ts, .event) | tojson)"' <<< "$new" >&2 || true
  fi
  [ "$alive" = 1 ] || break
  if [ "$request" != 0 ] && [[ $done_rounds != *" $request "* ]] && [ "$stop_requested" = false ]; then
    log "handover for round $request"
    k logs "$pod" -c sandboxd --since-time="$started" > "$evidence/sandboxd-until-round-$request.log" 2>/dev/null || true
    result=$(handover)
    log "handover: $result"
    vmm sh -c "printf '%s\n' '$result' > $dir/control/handover-done-$request"
    done_rounds+="$request "
  fi
  sleep 15
done

vmm cat "$dir/run.err" > "$evidence/run.err" 2>/dev/null || true
k logs "$pod" -c sandboxd --since-time="$started" > "$evidence/sandboxd.log" 2>/dev/null || true
summary=$(grep '"event":"summary"' "$evidence/run.jsonl" | tail -n1 || true)
vmm rm -rf "$dir" || true
if [ -z "$summary" ]; then
  log "the driver ended without a summary; see $evidence/run.err"
  exit 1
fi
jq . <<< "$summary"
[ "$(jq -r .ok <<< "$summary")" = true ]
