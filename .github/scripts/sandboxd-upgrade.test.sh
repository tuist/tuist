#!/usr/bin/env bash
# Tests sandboxd-upgrade.sh against a fake kubectl: which Pods upgrade in
# place, which are replaced, and that a handover only follows an armed
# daemon.

set -euo pipefail

script="$(cd "$(dirname "$0")" && pwd)/sandboxd-upgrade.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

repo=ghcr.io/tuist/sandboxd
old_id=containerd://$(printf 'a%.0s' $(seq 64))
config=$'SERVER_URL=http://server\nLOG_LEVEL=info\n'
config_sum=$(printf '%s' "$config" | sha256sum | cut -d' ' -f1)
digest=sha256:$(printf 'd%.0s' $(seq 64))

# template <daemon tag> <vmm tag> [init container tag: adds an init container
# and a volume only it mounts]
template() {
  jq -cn --arg d "$repo:$1" --arg v "$repo:$2" --arg i "${3:-}" '{
    metadata: {labels: {"app.kubernetes.io/name": "sandboxd"}},
    spec: {
      containers: [{name: "sandboxd", image: $d, volumeMounts: [{name: "config", mountPath: "/etc/sandboxd"}]}, {name: "vmm", image: $v}],
      volumes: [{name: "config", configMap: {name: "sandboxd-config"}}]}}
    | if $i != "" then
        .spec.initContainers = [{name: "data-key", image: ("\($d | split(":")[0]):" + $i), volumeMounts: [{name: "host-data", mountPath: "/data"}]}]
        | .spec.volumes += [{name: "host-data", hostPath: {path: "/data"}}]
      else . end'
}

# scenario <pod's daemon tag> <pod's vmm tag> <arms: yes|no> [loaded config
# sum, default the ConfigMap's]; the
# DaemonSet always wants daemon sha-new and vmm sha-vmm. NODE_TAINTS (a JSON
# array) gives the Pod's node those taints; without it the node is unreadable.
# WANT_IMAGE overrides the DaemonSet's daemon image (its Pod is then on the old
# revision unless POD_HASH says new), POD_IMAGE
# the Pod's daemon image, WANT_VMM the DaemonSet's vmm image, HAVE_VMM the
# Pod's, VMM_ID the vmm image it runs VMM_CONTAINER its
# container ID and VMM_WAITING and INIT_WAITING why it and
# the init container wait, IMAGE_ID the image it runs (default
# $repo@$digest), LAZY how many restores the daemon reports streaming disks
# (one fewer on each read), BUSY how many sandboxes it holds (one fewer on
# each read) and IDLE_WAIT the replacement's wait for none.
scenario() {
  state="$scratch/state"
  rm -rf "$state"
  mkdir -p "$state/bin"
  local want have
  want=$(template sha-new sha-vmm "${WANT_INIT:-}")
  [ -z "${WANT_TOLERATIONS:-}" ] || want=$(jq -c --argjson t "$WANT_TOLERATIONS" '.spec.tolerations = $t' <<< "$want")
  have=$(template "$1" "$2" "${HAVE_INIT:-}")
  [ -z "${HAVE_VMM:-}" ] || have=$(jq -c --arg i "$HAVE_VMM" '.spec.containers[1].image = $i' <<< "$have")
  [ -z "${WANT_VMM:-}" ] || want=$(jq -c --arg i "$WANT_VMM" '.spec.containers[1].image = $i' <<< "$want")
  [ -z "${WANT_IMAGE:-}" ] || want=$(jq -c --arg i "$WANT_IMAGE" '.spec.containers[0].image = $i' <<< "$want")
  jq -n --argjson t "$want" '{metadata: {uid: "ds-uid"}, spec: {selector: {matchLabels: {"app.kubernetes.io/name": "sandboxd"}}, template: $t}}' > "$state/ds.json"
  jq -n --argjson old "$have" --argjson new "$want" '{items: [
    {metadata: {labels: {"controller-revision-hash": "old"}, ownerReferences: [{uid: "ds-uid"}]}, revision: 1, data: {spec: {template: ($old + {"$patch": "replace"})}}},
    {metadata: {labels: {"controller-revision-hash": "new"}, ownerReferences: [{uid: "ds-uid"}]}, revision: 2, data: {spec: {template: ($new + {"$patch": "replace"})}}}]}' > "$state/revisions.json"
  # The controller has not created the new template's revision yet.
  [ -z "${STALE_REVISION:-}" ] || { jq '.items |= .[:1]' "$state/revisions.json" > "$state/r" && mv "$state/r" "$state/revisions.json"; }
  local hash=old
  [ "$1" = sha-new ] && [ "$2" = sha-vmm ] && [ "${WANT_INIT:-}" = "${HAVE_INIT:-}" ] && [ -z "${WANT_TOLERATIONS:-}" ] && hash=new
  [ -z "${WANT_IMAGE:-}${WANT_VMM:-}" ] || hash=${POD_HASH:-old}
  [ -n "${POD_IMAGE:-}" ] && have=$(jq -c --arg i "$POD_IMAGE" '.spec.containers[0].image = $i' <<< "$have")
  jq -n --argjson t "$have" --arg id "$old_id" --arg h "$hash" --arg iid "${IMAGE_ID-$repo@$digest}" --arg vid "${VMM_ID:-}" --arg vcid "${VMM_CONTAINER-containerd://vmm}" --arg vwait "${VMM_WAITING:-}" --arg iwait "${INIT_WAITING:-}" '{items: [
    {metadata: {name: "sandboxd-x", labels: {"controller-revision-hash": $h}}, spec: ($t.spec + {nodeName: "node-1"}),
     status: {initContainerStatuses: [{name: "cache-image-dir", state: {waiting: {reason: $iwait}}}], containerStatuses: [{name: "sandboxd", containerID: $id, ready: true, image: $t.spec.containers[0].image, imageID: $iid},
       {name: "vmm", containerID: $vcid, ready: true, image: $t.spec.containers[1].image, imageID: $vid, state: {waiting: {reason: $vwait}}}]}}]}' > "$state/pods.json"
  echo "${LAZY:-0}" > "$state/lazy"
  echo "${LOADING:-0}" > "$state/loading"
  echo "${BUSY:-0}" > "$state/busy"
  jq -n --arg c "$config" '{data: {"config.env": $c}}' > "$state/cm.json"
  [ -n "${NODE_TAINTS:-}" ] && jq -n --argjson t "$NODE_TAINTS" '{metadata: {name: "node-1", labels: {}}, spec: {taints: $t}}' > "$state/node.json"
  [ "$3" = yes ] && touch "$state/arms"
  [ -n "${EVICT:-}" ] && touch "$state/evict"
  echo "${4:-$config_sum}" > "$state/loaded"
  cat > "$state/bin/kubectl" <<EOF
#!/usr/bin/env bash
state="$state"
config_sum="$config_sum"
repo="$repo"
EOF
  cat >> "$state/bin/kubectl" <<'EOF'
shift 2
echo "$*" >> "$state/calls"
case "$1 $2" in
  "get daemonset") cat "$state/ds.json" ;;
  "get controllerrevisions") cat "$state/revisions.json" ;;
  "get configmap") cat "$state/cm.json" ;;
  "get node") [ -e "$state/node.json" ] && cat "$state/node.json" ;;
  "get pods")
    # After a delete, the DaemonSet's replacement: pinned to the node by
    # affinity and still unscheduled, so without a nodeName.
    # With EVICT, the kubelet evicts that first replacement (it stays
    # listed as Failed) and the DaemonSet creates sandboxd-z.
    if [ -e "$state/evicted" ]; then
      jq -n '{items: [{metadata: {name: "sandboxd-y"}, spec: {nodeName: "node-1"}, status: {phase: "Failed", reason: "Evicted"}},
        {metadata: {name: "sandboxd-z"}, spec: {nodeName: "node-1"}}]}'
    elif [ -e "$state/order" ]; then
      jq -n '{items: [{metadata: {name: "sandboxd-y"}, spec: {affinity: {nodeAffinity: {requiredDuringSchedulingIgnoredDuringExecution: {nodeSelectorTerms: [{matchFields: [{key: "metadata.name", operator: "In", values: ["node-1"]}]}]}}}}}]}'
    else
      cat "$state/pods.json"
    fi ;;
  "get pod")
    if [ -e "$state/patched" ]; then
      jq -n --arg i "$repo:sha-new" '{status: {containerStatuses: [{name: "sandboxd", containerID: "containerd://new", ready: true, image: $i}]}}'
    else
      jq '.items[0]' "$state/pods.json"
    fi ;;
  "annotate pod")
    last="${!#}"
    if [[ "$last" == *=* ]]; then echo "${last#*=}" > "$state/marker"; else rm -f "$state/marker"; fi ;;
  "logs sandboxd-x")
    if [ -e "$state/arms" ] && [ -e "$state/marker" ] && [ ! -e "$state/patched" ]; then
      jq -cn --slurpfile m "$state/marker" --arg s "$config_sum" '{msg: "handover armed", nonce: $m[0].nonce, config_sha256: $s}'
    fi
    if [ -e "$state/patched" ]; then
      echo '{"msg":"sandbox re-attached","sandbox":"sbx-1"}'
    fi ;;
  "patch pod") echo "${!#}" > "$state/patch"; touch "$state/patched" ;;
  "delete pod") echo "$*" >> "$state/order" ;;
  "wait --for=condition=Ready")
    if [ -e "$state/evict" ] && [ "$3" = pod/sandboxd-y ]; then
      touch "$state/evicted"
      exit 1
    fi ;;
  "exec sandboxd-x")
    if [[ "$*" == *kill* ]]; then
      touch "$state/patched" "$state/killed"
      echo "$config_sum" > "$state/loaded"
    else
      lazy=$(cat "$state/lazy")
      echo "sandboxd_handover_blocked{reason=\"lazy_disks\"} $lazy"
      loading=$(cat "$state/loading")
      echo "sandboxd_handover_blocked{reason=\"memory_loading\"} $loading"
      [ "$lazy" = 0 ] && [ "$loading" -gt 0 ] && echo $((loading - 1)) > "$state/loading"
      echo 'sandboxd_handover_blocked{reason="memory_served"} 3'
      [ "$lazy" -gt 0 ] && echo $((lazy - 1)) > "$state/lazy"
      echo "sandboxd_config_info{sha256=\"$(cat "$state/loaded")\"} 1"
      busy=$(cat "$state/busy")
      echo "sandboxd_sandboxes{state=\"running\"} $busy"
      echo 'sandboxd_sandboxes{state="paused"} 0'
      [ "$busy" -gt 0 ] && echo $((busy - 1)) > "$state/busy"
    fi ;;
  *) ;;
esac
EOF
  printf '#!/bin/sh\n' > "$state/bin/sleep"
  chmod +x "$state/bin/kubectl" "$state/bin/sleep"
  PATH="$state/bin:$PATH" KUBECTL="$state/bin/kubectl" SANDBOXD_UPGRADE_SLEEP=1 SANDBOXD_UPGRADE_LAZY_WAIT_SECONDS=3 \
    SANDBOXD_UPGRADE_REPLACE_IDLE_SECONDS="${IDLE_WAIT:-0}" \
    bash "$script" tuist-sandboxes sandboxd > "$state/out" 2>&1 || { echo "script failed:"; cat "$state/out"; return 1; }
}

failures=0
check() {
  if eval "$2"; then
    echo "ok - $1"
  else
    echo "not ok - $1"
    sed 's/^/  /' "$state/out" "$state/calls" 2>/dev/null || true
    failures=$((failures + 1))
  fi
}

scenario sha-old sha-vmm yes
check "a daemon image change patches the Pod in place" \
  '[ -e "$state/patched" ] && ! grep -q "^delete" "$state/calls"'
check "the marker names the running container" \
  'grep -q "annotate pod sandboxd-x --overwrite sandboxes.tuist.dev/handover=.*\"container\":\"$old_id\"" "$state/calls"'
check "the patch sets the new image and revision" \
  'jq -e --arg i "$repo:sha-new" ".spec.containers[0].image == \$i and .metadata.labels.\"controller-revision-hash\" == \"new\"" "$state/patch" >/dev/null'
check "the marker is removed afterwards" '[ ! -e "$state/marker" ]'

scenario sha-old sha-vmm no
check "a daemon that never arms is replaced, not patched" \
  '[ ! -e "$state/patched" ] && grep -q "^delete pod sandboxd-x" "$state/calls" && [ ! -e "$state/marker" ]'

scenario sha-old sha-oldvmm yes
check "a vmm image change replaces the Pod" \
  '[ ! -e "$state/patched" ] && grep -q "^delete pod sandboxd-x" "$state/calls" && ! grep -q "^annotate" "$state/calls"'
check "a replacement still waiting to be scheduled on the node is found and awaited" \
  'grep -q "^wait --for=condition=Ready pod/sandboxd-y --timeout=60s" "$state/calls"'

EVICT=1 scenario sha-old sha-oldvmm yes
check "a replacement the kubelet evicts is followed by the DaemonSet's next one" \
  'grep -q "^wait --for=condition=Ready pod/sandboxd-z" "$state/calls" && grep -q "sandboxd-y on node-1 is gone or failed; waiting for sandboxd-z" "$state/out"'

scenario sha-new sha-vmm yes
check "a current Pod is left alone" \
  '! grep -qE "^(delete|patch|annotate)" "$state/calls"'

stale=$(printf old | sha256sum | cut -d' ' -f1)
scenario sha-new sha-vmm yes "$stale"
check "a config-only change restarts the daemon in place after it armed" \
  'grep -q "^annotate pod sandboxd-x --overwrite" "$state/calls" && [ -e "$state/patched" ] && ! grep -q "^delete" "$state/calls"'
check "a config-only restart patches in the image it runs by digest, not a SIGTERM" \
  '[ ! -e "$state/killed" ] && jq -e --arg i "$repo:sha-new@$digest" ".spec.containers[0].image == \$i" "$state/patch" >/dev/null'

POD_IMAGE=$repo:sha-new@$digest scenario sha-new sha-vmm yes "$stale"
check "the next config-only restart patches the digest away again" \
  '[ ! -e "$state/killed" ] && jq -e --arg i "$repo:sha-new" ".spec.containers[0].image == \$i" "$state/patch" >/dev/null'

POD_IMAGE=$repo:sha-new@$digest scenario sha-new sha-vmm yes
check "a Pod running its image by digest is current" \
  '! grep -qE "^(delete|patch|annotate)" "$state/calls"'

# The DaemonSet pins the digest its deploy verified (WANT_IMAGE).
pinned=$repo:sha-new@$digest
other=sha256:$(printf 'e%.0s' $(seq 64))
WANT_IMAGE=$pinned POD_IMAGE=$repo:sha-new scenario sha-new sha-vmm yes
check "the first deploy that pins the digest a Pod already runs only moves its revision" \
  '! grep -qE "^(delete|annotate)" "$state/calls" && grep -q "^Adopting sandboxd-x" "$state/out"'

WANT_IMAGE=$repo:sha-new@$other POD_IMAGE=$repo:sha-new scenario sha-new sha-vmm yes
check "a Pod whose tag served another image than the pinned one is upgraded in place" \
  '! grep -q "^delete" "$state/calls" && jq -e --arg i "$repo:sha-new@$other" ".spec.containers[0].image == \$i" "$state/patch" >/dev/null'

WANT_IMAGE=$pinned IMAGE_ID="" POD_IMAGE=$repo:sha-new scenario sha-new sha-vmm yes
check "a Pod that does not report its digest is upgraded in place to the pinned one" \
  '! grep -q "^delete" "$state/calls" && jq -e --arg i "$pinned" ".spec.containers[0].image == \$i" "$state/patch" >/dev/null'

WANT_IMAGE=$pinned POD_IMAGE=$repo:sha-old@$other scenario sha-old sha-vmm yes
check "a daemon change between pinned images patches the Pod in place" \
  '! grep -q "^delete" "$state/calls" && jq -e --arg i "$pinned" ".spec.containers[0].image == \$i" "$state/patch" >/dev/null'

WANT_IMAGE=$pinned POD_IMAGE=$pinned POD_HASH=new scenario sha-new sha-vmm yes "$stale"
check "a config-only restart of a pinned Pod drops the tag and keeps the digest" \
  '[ ! -e "$state/killed" ] && jq -e --arg i "$repo@$digest" ".spec.containers[0].image == \$i" "$state/patch" >/dev/null'

WANT_IMAGE=$pinned POD_IMAGE=$repo@$digest POD_HASH=new scenario sha-new sha-vmm yes "$stale"
check "the next config-only restart of a pinned Pod names the tag again" \
  '[ ! -e "$state/killed" ] && jq -e --arg i "$pinned" ".spec.containers[0].image == \$i" "$state/patch" >/dev/null'

WANT_IMAGE=$pinned POD_IMAGE=$repo@$digest POD_HASH=new scenario sha-new sha-vmm yes
check "a pinned Pod running its image without the tag is current" \
  '! grep -qE "^(delete|patch|annotate)" "$state/calls"'

POD_IMAGE=$pinned scenario sha-old sha-vmm yes
check "going back to a DaemonSet without a digest keeps a Pod that runs the same tag" \
  '! grep -qE "^(delete|annotate)" "$state/calls" && grep -q "^Adopting sandboxd-x" "$state/out"'

# The DaemonSet pins vmm's digest (WANT_VMM), which the Pod runs by tag.
vmm_pinned=$repo:sha-vmm@$digest
WANT_VMM=$vmm_pinned VMM_ID=$repo@$digest scenario sha-new sha-vmm yes
check "pinning the vmm digest a Pod already runs only moves its revision" \
  '! grep -qE "^(delete|annotate)" "$state/calls" && grep -q "^Adopting sandboxd-x" "$state/out"'

WANT_VMM=$vmm_pinned VMM_ID=$repo@$digest scenario sha-old sha-vmm yes
check "pinning vmm's digest with a daemon upgrade still upgrades in place" \
  '! grep -q "^delete" "$state/calls" && jq -e --arg i "$repo:sha-new" ".spec.containers[0].image == \$i" "$state/patch" >/dev/null'

WANT_VMM=$vmm_pinned VMM_ID=$repo@$other scenario sha-new sha-vmm yes
check "a Pod that runs another vmm digest than the pinned one is replaced" \
  'grep -q "^delete pod sandboxd-x" "$state/calls" && ! grep -q "^Adopting" "$state/out"'

WANT_VMM=$vmm_pinned scenario sha-new sha-vmm yes
check "a Pod that does not report vmm's digest is not replaced over the pin" \
  '! grep -q "^delete" "$state/calls" && grep -q "^Adopting sandboxd-x" "$state/out"'

HAVE_VMM=$repo:sha-vmm@$other VMM_CONTAINER="" VMM_WAITING=ImagePullBackOff WANT_VMM=$vmm_pinned scenario sha-new sha-vmm yes
check "a Pod whose vmm never started on a wrong digest is replaced" \
  'grep -q "^delete pod sandboxd-x" "$state/calls" && ! grep -q "^Adopting" "$state/out"'

VMM_CONTAINER="" VMM_WAITING=PodInitializing INIT_WAITING=ErrImagePull HAVE_VMM=$repo:sha-vmm@$other WANT_VMM=$vmm_pinned scenario sha-new sha-vmm yes
check "a Pod whose init container cannot pull the vmm image is replaced" \
  'grep -q "^delete pod sandboxd-x" "$state/calls" && ! grep -q "^Adopting" "$state/out"'

INIT_WAITING=ErrImagePull WANT_VMM=$vmm_pinned VMM_ID=$repo@$digest scenario sha-new sha-vmm yes
check "a Pod whose vmm runs is kept whatever its init containers report" \
  '! grep -q "^delete" "$state/calls" && grep -q "^Adopting sandboxd-x" "$state/out"'

VMM_CONTAINER="" VMM_WAITING=ContainerCreating WANT_VMM=$vmm_pinned scenario sha-new sha-vmm yes
check "a Pod whose vmm is still starting is kept" \
  '! grep -q "^delete" "$state/calls" && grep -q "^Adopting sandboxd-x" "$state/out"'

HAVE_VMM=$vmm_pinned WANT_VMM=$vmm_pinned VMM_ID=$repo@$other scenario sha-old sha-vmm yes
check "a Pod already on the pinned digest is kept when the kubelet reports a sibling digest" \
  '! grep -q "^delete" "$state/calls" && [ -e "$state/patched" ]'

STALE_REVISION=1 scenario sha-old sha-oldvmm yes
check "a changed vmm replaces the Pod before the DaemonSet's new revision exists" \
  'grep -q "^delete pod sandboxd-x" "$state/calls" && [ ! -e "$state/patched" ]'

WANT_VMM=$repo:sha-vmm2@$digest VMM_ID=$repo@$other scenario sha-new sha-vmm yes
check "a new pinned vmm tag still replaces the Pod" \
  'grep -q "^delete pod sandboxd-x" "$state/calls" && ! grep -q "^Adopting" "$state/out"'

HAVE_VMM=$vmm_pinned VMM_ID=$repo@$digest WANT_VMM=$repo:sha-vmm scenario sha-new sha-vmm yes
check "going back to vmm's tag alone keeps the Pod" \
  '! grep -qE "^(delete|annotate)" "$state/calls" && grep -q "^Adopting sandboxd-x" "$state/out"'

IMAGE_ID="" scenario sha-new sha-vmm yes "$stale"
check "without the running digest, a config-only change falls back to a SIGTERM" \
  '[ -e "$state/killed" ] && [ ! -e "$state/patch" ]'

scenario sha-new sha-vmm no "$stale"
check "a config-only change replaces a daemon that never arms" \
  '[ ! -e "$state/killed" ] && grep -q "^delete pod sandboxd-x" "$state/calls"'

LAZY=2 scenario sha-old sha-oldvmm yes
check "a replacement waits until no restore streams its disks" \
  'grep -q "2 sandboxes still receive their disks or memory" "$state/out" && [ "$(cat "$state/lazy")" = 0 ] &&
   [ "$(grep -n "still receive" "$state/out" | tail -1 | cut -d: -f1)" -lt "$(grep -n "^Replacing" "$state/out" | cut -d: -f1)" ]'

LAZY=1 LOADING=1 scenario sha-old sha-vmm yes
check "an in-place upgrade waits for memory still loading too, not for an old daemon's served memory" \
  'grep -q "2 sandboxes still receive their disks or memory" "$state/out" && grep -q "1 sandboxes still receive" "$state/out" &&
   [ "$(cat "$state/loading")" = 0 ] && [ -e "$state/patched" ]'

# The lazy-disk wait reads the metrics first, which drops BUSY to 2.
IDLE_WAIT=20 BUSY=3 scenario sha-old sha-oldvmm yes
check "a remote execution worker is replaced only once it holds no sandbox" \
  'grep -q "holds 2 sandboxes" "$state/out" && grep -q "holds 1 sandboxes" "$state/out" && [ "$(cat "$state/busy")" = 0 ] &&
   ! grep -q "did not drain" "$state/out" &&
   [ "$(grep -n "holds 1 sandboxes" "$state/out" | cut -d: -f1)" -lt "$(grep -n "^Replacing" "$state/out" | cut -d: -f1)" ]'

IDLE_WAIT=3 BUSY=9 scenario sha-old sha-oldvmm yes
check "a worker that does not drain in time is replaced anyway" \
  'grep -q "did not drain within 3s" "$state/out" && grep -q "^delete pod sandboxd-x" "$state/calls"'

BUSY=2 scenario sha-old sha-oldvmm yes
check "agent sandbox Pods are replaced without waiting for their sandboxes" \
  '! grep -q "holds" "$state/out" && [ "$(grep -c "^exec" "$state/calls")" = 1 ] && grep -q "^delete pod sandboxd-x" "$state/calls"'

IDLE_WAIT=20 BUSY=2 scenario sha-old sha-vmm yes
check "an in-place upgrade does not wait for the worker to drain" \
  '! grep -q "holds" "$state/out" && [ -e "$state/patched" ]'

WANT_INIT=sha-key scenario sha-new sha-vmm yes
check "a new init container leaves the Pod running and only moves its revision" \
  '! grep -qE "^(delete|annotate)" "$state/calls" && grep -q "^Adopting sandboxd-x" "$state/out" &&
   jq -e "{metadata: {labels: {\"controller-revision-hash\": \"new\"}}} == ." "$state/patch" >/dev/null'

WANT_INIT=sha-key2 HAVE_INIT=sha-key1 scenario sha-old sha-vmm yes
check "an init container change with a daemon upgrade still upgrades in place" \
  '! grep -q "^delete" "$state/calls" && jq -e --arg i "$repo:sha-new" ".spec.containers[0].image == \$i" "$state/patch" >/dev/null'

WANT_TOLERATIONS='[{"key":"tuist.dev/disk-guard","operator":"Exists","effect":"NoSchedule"}]' scenario sha-new sha-vmm yes
check "a new NoSchedule toleration leaves the Pod running and only moves its revision" \
  '! grep -qE "^(delete|annotate)" "$state/calls" && grep -q "^Adopting sandboxd-x" "$state/out"'

WANT_TOLERATIONS='[{"key":"tuist.dev/drain","operator":"Exists","effect":"NoExecute"}]' scenario sha-new sha-vmm yes
check "a new NoExecute toleration still replaces the Pod" \
  'grep -q "^delete pod sandboxd-x" "$state/calls" && ! grep -q "^Adopting" "$state/out"'

WANT_INIT=sha-key scenario sha-new sha-oldvmm yes
check "an init container change does not hide a vmm change" \
  'grep -q "^delete pod sandboxd-x" "$state/calls" && ! grep -q "^Adopting" "$state/out"'

NODE_TAINTS='[{"key":"tuist.dev/disk-hold","value":"true","effect":"NoSchedule"}]' scenario sha-old sha-oldvmm yes
check "a Pod on a node the DaemonSet no longer schedules onto is left, not deleted" \
  '! grep -q "^delete" "$state/calls" && grep -q "Leaving sandboxd-x on node-1: .*taint tuist.dev/disk-hold=true:NoSchedule" "$state/out"'

NODE_TAINTS='[{"key":"node.kubernetes.io/unschedulable","effect":"NoSchedule"},{"key":"node.kubernetes.io/disk-pressure","effect":"NoSchedule"}]' \
  scenario sha-old sha-oldvmm yes
check "a cordoned node under disk pressure still gets its Pod replaced" \
  'grep -q "^delete pod sandboxd-x" "$state/calls" && ! grep -q "Leaving" "$state/out"'

# fleet <Pods> [Pod that streams a restore at first] [Pod whose replacement
# never gets ready]: Pods p1..pN on nodes n1..nN all need a replacement (a vmm
# change). Each replacement takes a second to get ready, so Pods rolling at
# once overlap; the fake records the most at once and the delete order.
fleet() {
  state="$scratch/fleet"
  rm -rf "$state"
  mkdir -p "$state/bin"
  local want have
  want=$(template sha-new sha-vmm)
  have=$(template sha-old sha-oldvmm)
  jq -n --argjson t "$want" '{metadata: {uid: "ds-uid"}, spec: {selector: {matchLabels: {"app.kubernetes.io/name": "sandboxd"}}, template: $t}}' > "$state/ds.json"
  jq -n --argjson old "$have" --argjson new "$want" '{items: [
    {metadata: {labels: {"controller-revision-hash": "old"}, ownerReferences: [{uid: "ds-uid"}]}, revision: 1, data: {spec: {template: $old}}},
    {metadata: {labels: {"controller-revision-hash": "new"}, ownerReferences: [{uid: "ds-uid"}]}, revision: 2, data: {spec: {template: $new}}}]}' > "$state/revisions.json"
  jq -n --argjson t "$have" --argjson n "$1" --arg id "$old_id" '{items: [range(1; $n + 1) | tostring as $i
    | {metadata: {name: "p\($i)", labels: {"controller-revision-hash": "old"}}, spec: ($t.spec + {nodeName: "n\($i)"}),
       status: {containerStatuses: [{name: "sandboxd", containerID: $id, ready: true}]}}]}' > "$state/pods.json"
  jq -n --arg c "$config" '{data: {"config.env": $c}}' > "$state/cm.json"
  [ -n "${2:-}" ] && echo 1 > "$state/lazy-$2"
  echo 0 > "$state/now"
  echo 0 > "$state/max"
  cat > "$state/bin/kubectl" <<EOF
#!/usr/bin/env bash
state="$state"
broken="${3:-}"
EOF
  cat >> "$state/bin/kubectl" <<'EOF'
shift 2
case "$1 $2" in
  "get daemonset") cat "$state/ds.json" ;;
  "get controllerrevisions") cat "$state/revisions.json" ;;
  "get configmap") cat "$state/cm.json" ;;
  "get pods")
    # Each deleted Pod's replacement, scheduled on its node.
    jq --arg d "$(cat "$state/deleted" 2>/dev/null)" '.items += [$d | split("\n")[] | select(. != "")
      | {metadata: {name: "\(.)-new"}, spec: {nodeName: ("n" + ltrimstr("p"))}}]' "$state/pods.json" ;;
  "exec "*)
    f="$state/lazy-$2"
    if [ -e "$f" ]; then
      echo "sandboxd_handover_blocked{reason=\"lazy_disks\"} $(cat "$f")"
      rm "$f"
    fi ;;
  "delete pod")
    echo "$3" >> "$state/deleted"
    flock "$state/lock" sh -c 'n=$(($(cat "$1/now") + 1)); echo $n > "$1/now"; [ $n -gt $(cat "$1/max") ] && echo $n > "$1/max"; true' _ "$state" ;;
  "wait --for=condition=Ready")
    pod=${3#pod/}
    [ "${pod%-new}" = "$broken" ] && exit 1
    /bin/sleep 1
    flock "$state/lock" sh -c 'echo $(($(cat "$1/now") - 1)) > "$1/now"' _ "$state" ;;
  *) ;;
esac
EOF
  printf '#!/bin/sh\n' > "$state/bin/sleep"
  chmod +x "$state/bin/kubectl" "$state/bin/sleep"
  fleet_status=0
  PATH="$state/bin:$PATH" KUBECTL="$state/bin/kubectl" SANDBOXD_UPGRADE_SLEEP=1 SANDBOXD_UPGRADE_LAZY_WAIT_SECONDS=3 \
    SANDBOXD_UPGRADE_REPLACE_READY_SECONDS=2 \
    bash "$script" tuist-sandboxes sandboxd > "$state/out" 2>&1 || fleet_status=$?
}

fleet 7 p2
check "seven Pods roll three at a time" \
  '[ "$fleet_status" = 0 ] && [ "$(cat "$state/max")" = 3 ] && [ "$(wc -l < "$state/deleted")" = 7 ] &&
   grep -q "^Rolled 7 sandboxd Pods" "$state/out"'
check "a Pod still streaming a restore rolls after the others" \
  '[ "$(tail -1 "$state/deleted")" = p2 ] && grep -q "p2: 1 sandboxes still receive their disks or memory; rolling it after the others" "$state/out"'

fleet 12 "" p1
check "a Pod that fails to roll fails the run and stops the rest" \
  '[ "$fleet_status" != 0 ] && grep -q "p1-new on n1 was not ready" "$state/out" &&
   [ "$(wc -l < "$state/deleted")" -lt 12 ] && ! grep -q "^Rolled" "$state/out"'

[ "$failures" -eq 0 ] || { echo "$failures failures"; exit 1; }
