#!/usr/bin/env bash
set -euo pipefail

# Rolls the sandboxd DaemonSet's Pods once `sandboxes.vmm.inPlaceUpgrades`
# makes it OnDelete (step 2b of seamless daemon restarts).
#
# A Pod whose spec differs from the DaemonSet's only in the sandboxd
# container's image is upgraded in place: the updater arms a handover
# (an annotation naming the running container, see
# infra/sandboxd/cmd/sandboxd/handover.go), waits for the daemon to confirm
# it with the new configuration, and patches the container's image. The
# kubelet restarts only that container; the VMs stay in the vmm container and
# the new daemon re-attaches them. Any other difference (vmm's image, volumes,
# a first rollout) replaces the Pod, which pauses its sandboxes as before.
# A Pod on the current revision whose daemon loaded an older ConfigMap
# (`sandboxd_config_info`) restarts the same way: the kubelet refreshes the
# mounted file, but the daemon reads it only at startup. Its patch names the
# same image another way (`<tag>@<digest>` and `<tag>` or, when the DaemonSet
# pins a digest, `<repository>@<digest>`), so the kubelet restarts the
# container for a spec change. A daemon that exited
# instead (a SIGTERM) would be restarted under the kubelet's crash back-off,
# which holds the second restart within ten minutes for 10 s or more.
#
# Pods are replaced, like they are upgraded in place, only once no restore
# still streams its disks or memory from the archive: such a sandbox cannot
# pause, and a daemon stopped under it leaves it in error. A Pod with such a
# restore rolls after the others instead of holding them up.
#
# Pods roll SANDBOXD_UPGRADE_PARALLEL (3) at a time, one per node.
#
# Remote execution workers (SANDBOXD_UPGRADE_REPLACE_IDLE_SECONDS) also wait
# before a replacement until the worker holds no VM, which happens about a
# minute after its last action: a replaced worker fails the actions it runs,
# and Bazel retries them. Past that wait it is replaced anyway. An in-place
# upgrade does not wait: its VMs survive, but an action executing in one
# fails as with a replacement (`exec` ends with the daemon's connection).
#
# Usage: sandboxd-upgrade.sh <namespace> <daemonset>
namespace=$1
daemonset=$2
container=sandboxd
annotation=sandboxes.tuist.dev/handover
# How long the updater waits for restores to stop receiving their disks or
# memory before it upgrades anyway (those sandboxes then pause and resume).
lazy_wait_seconds=${SANDBOXD_UPGRADE_LAZY_WAIT_SECONDS:-600}
# How long a replacement waits for the Pod to hold no sandbox; 0 does not.
idle_wait_seconds=${SANDBOXD_UPGRADE_REPLACE_IDLE_SECONDS:-0}
# How long a replacement may take to be scheduled and ready. On a host runner
# Pods fill, it waits for a job there to end: its priority never preempts.
ready_wait_seconds=${SANDBOXD_UPGRADE_REPLACE_READY_SECONDS:-600}
kubectl=${KUBECTL:-kubectl}
sleep_step=${SANDBOXD_UPGRADE_SLEEP:-5}
# How many Pods roll at once. Each restart pauses only its own node's
# sandboxes (an in-place upgrade keeps its VMs; a replacement fails the
# actions a remote execution worker runs, which Bazel retries), so three of
# fifteen nodes at a time keep most capacity serving.
parallel=${SANDBOXD_UPGRADE_PARALLEL:-3}

k() { "$kubectl" -n "$namespace" "$@"; }

ds=$(k get daemonset "$daemonset" -o json)
selector=$(jq -r '.spec.selector.matchLabels | to_entries | map("\(.key)=\(.value)") | join(",")' <<< "$ds")
want_image=$(jq -r --arg c "$container" '.spec.template.spec.containers[] | select(.name == $c) | .image' <<< "$ds")
tolerations=$(jq -c '.spec.template.spec.tolerations // []' <<< "$ds")
node_selector=$(jq -c '.spec.template.spec.nodeSelector // {}' <<< "$ds")
uid=$(jq -r '.metadata.uid' <<< "$ds")
# The newest ControllerRevision is the DaemonSet's current template.
revisions=$(k get controllerrevisions -o json)
current=$(jq -c --arg uid "$uid" '
  [.items[] | select(any(.metadata.ownerReferences[]?; .uid == $uid))]
  | max_by(.revision)' <<< "$revisions")
current_hash=$(jq -r '.metadata.labels."controller-revision-hash"' <<< "$current")
config_map=$(jq -r '.spec.template.spec.volumes[] | select(.name == "config") | .configMap.name' <<< "$ds")
want_config=$(k get configmap "$config_map" -o json | jq -j '.data."config.env"' | sha256sum | cut -d' ' -f1)

# A template without the sandboxd container's image and the DaemonSet's
# bookkeeping: equal for two revisions an in-place upgrade can move between.
# Init containers, and volumes only they mount, are left out too: they ran
# when the Pod started, so a change to them (encrypting a node's
# /data/sandboxes) waits for that Pod's next start instead of replacing it.
# NoSchedule tolerations are left out the same way: they only decide where a
# new Pod may start, so a running Pod needs no restart to gain one, and
# replacing every Pod for one would pause every sandbox in the fleet.
# So is the digest after another container's tag (vmm): naming the digest a
# Pod already runs is no change. same_template checks what it runs.
normalize='del(."$patch") | del(.metadata.labels."controller-revision-hash")
  | .spec.containers |= map(if .name == $c then del(.image)
      else .image |= sub("(?<tag>:[^:/@]+)@sha256:[0-9a-f]{64}$"; .tag) end)
  | [.spec.containers[].volumeMounts[]?.name] as $mounted
  | del(.spec.initContainers)
  | .spec.tolerations = [.spec.tolerations[]? | select(.effect != "NoSchedule")]
  | if .spec.tolerations == [] then del(.spec.tolerations) else . end
  | if .spec.volumes then .spec.volumes |= map(select(.name as $n | any($mounted[]; . == $n))) else . end'
# The digests the DaemonSet pins for the other containers, by name.
want_pins=$(jq -c --arg c "$container" '[.spec.template.spec.containers[]
  | select(.name != $c and (.image | test("@sha256:"))) | {key: .name, value: (.image | split("@")[1])}] | from_entries' <<< "$ds")
want_spec=$(jq -cS --arg c "$container" ".spec.template | $normalize" <<< "$ds")

metrics() {
  k exec "$1" -c "$container" -- sh -c 'curl -fsS "http://$METRICS_ADDR/metrics"' 2>/dev/null || true
}

loaded_config() {
  metrics "$1" | sed -n 's/^sandboxd_config_info{sha256="\([0-9a-f]*\)"} .*/\1/p'
}

log_lines() { k logs "$1" -c "$container" --since="${2:-10m}" 2>/dev/null || true; }

# A Pod's image without the digest a config-only restart appended to its tag.
bare_image() {
  local ref=${1%@sha256:*}
  if [ "$ref" != "$1" ] && [[ ${ref##*/} == *:* ]]; then echo "$ref"; else echo "$1"; fi
}

# <repository>@<digest> of an image pinned by digest.
digest_image() {
  local ref=${1%@sha256:*}
  if [[ ${ref##*/} == *:* ]]; then ref=${ref%:*}; fi
  echo "$ref@${1##*@}"
}

# runs_wanted <Pod's image> <image ID it runs>: whether the Pod runs the
# DaemonSet's image, however either names it. Against a pinned digest, a Pod
# that names only the tag counts by the digest it runs, so the first deploy
# that pins one restarts no daemon.
runs_wanted() {
  local image=$1 image_id=$2
  if [[ $want_image != *@sha256:* ]]; then
    [ "$(bare_image "$image")" = "$want_image" ]
  elif [[ $image == *@sha256:* ]]; then
    [ "$(digest_image "$image")" = "$(digest_image "$want_image")" ]
  else
    [ "$image" = "$(bare_image "$want_image")" ] && [ "${image_id##*@}" = "${want_image##*@}" ]
  fi
}

lazy_count() {
  metrics "$1" | awk '/^sandboxd_handover_blocked\{reason="(lazy_disks|memory_loading)"\}/ {n += $2} END {print n + 0}'
}

wait_lazy() {
  local pod=$1 lazy
  for _ in $(seq 1 $((lazy_wait_seconds / sleep_step))); do
    lazy=$(lazy_count "$pod")
    [ "${lazy:-0}" = 0 ] && return 0
    echo "$pod: $lazy sandboxes still receive their disks or memory; waiting"
    sleep "$sleep_step"
  done
}

# Three reads in a row without a sandbox, so one between two actions does
# not count. A daemon that reports none (unreachable) counts as busy.
wait_idle() {
  local pod=$1 held quiet=0
  [ "$idle_wait_seconds" -gt 0 ] || return 0
  for _ in $(seq 1 $((idle_wait_seconds / sleep_step))); do
    held=$(metrics "$pod" | awk '/^sandboxd_sandboxes\{/ {n += $2; seen = 1} END {if (seen) print n + 0}')
    if [ "$held" = 0 ]; then
      quiet=$((quiet + 1))
      [ "$quiet" -ge 3 ] && { echo "$pod holds no sandboxes"; return 0; }
    else
      quiet=0
      echo "$pod holds ${held:-unknown} sandboxes; waiting for it to drain"
    fi
    sleep "$sleep_step"
  done
  echo "::warning::$pod did not drain within ${idle_wait_seconds}s; replacing it anyway (its actions fail and are retried)"
}

wait_ready() {
  local pod=$1 old_id=$2
  for _ in $(seq 1 120); do
    status=$(k get pod "$pod" -o json | jq -c --arg c "$container" '.status.containerStatuses[]? | select(.name == $c)')
    id=$(jq -r '.containerID // ""' <<< "$status")
    if [ -n "$id" ] && [ "$id" != "$old_id" ] && [ "$(jq -r '.ready' <<< "$status")" = true ]; then
      return 0
    fi
    sleep "$sleep_step"
  done
  return 1
}

# Why the DaemonSet no longer schedules onto a node, or nothing: a NoSchedule
# or NoExecute taint its Pods do not tolerate (such as a hold someone put on a
# node with disk trouble) or a label its nodeSelector wants that the node lost.
# The DaemonSet leaves its Pod there but never replaces it. The taints the
# DaemonSet controller tolerates on its own (a cordon, node pressure) do not
# count. A node it cannot read counts as scheduled.
unscheduled_reason() {
  { k get node "$1" -o json 2>/dev/null || true; } | jq -r --argjson tols "$tolerations" --argjson sel "$node_selector" '
    . as $n
    | ([.spec.taints[]? | select(.effect == "NoSchedule" or .effect == "NoExecute")
        | select(.key | IN("node.kubernetes.io/unschedulable", "node.kubernetes.io/disk-pressure",
            "node.kubernetes.io/memory-pressure", "node.kubernetes.io/pid-pressure",
            "node.kubernetes.io/not-ready", "node.kubernetes.io/unreachable") | not)
        | . as $t
        | select(any($tols[]; (.effect // "") as $e | ($e == "" or $e == $t.effect)
            and (if .operator == "Exists" then (.key // "") == "" or .key == $t.key
                 else .key == $t.key and (.value // "") == ($t.value // "") end)) | not)
        | "taint \(.key)=\(.value // ""):\(.effect)"]
      + [$sel | to_entries[] | select($n.metadata.labels[.key] != .value) | "no label \(.key)=\(.value)"])
    | join(", ")'
}

replace() {
  local pod=$1 node=$2 reason
  reason=$(unscheduled_reason "$node")
  if [ -n "$reason" ]; then
    echo "::warning::Leaving $pod on $node: the DaemonSet no longer schedules there ($reason), so it would not replace it"
    return 0
  fi
  wait_lazy "$pod"
  wait_idle "$pod"
  echo "Replacing $pod on $node (its sandboxes pause and resume)"
  k delete pod "$pod" --wait=true --timeout=180s
  # Wait in steps of at most a minute and look up the node's replacement
  # again before each: the kubelet can reject or evict one (under
  # DiskPressure, for instance), and the DaemonSet then creates another.
  local deadline=$((SECONDS + ready_wait_seconds)) new seen="" left
  while [ "$SECONDS" -lt "$deadline" ]; do
    new=$(replacement_on "$node" "$pod")
    if [ -z "$new" ]; then
      sleep "$sleep_step"
      continue
    fi
    if [ -n "$seen" ] && [ "$new" != "$seen" ]; then
      echo "::warning::$seen on $node is gone or failed; waiting for $new instead"
    fi
    seen=$new
    left=$((deadline - SECONDS))
    [ "$left" -le 60 ] || left=60
    [ "$left" -ge 1 ] || left=1
    k wait --for=condition=Ready "pod/$new" --timeout="${left}s" && return 0
    sleep "$sleep_step"
  done
  if [ -z "$seen" ]; then
    echo "::error::No replacement sandboxd Pod on $node within ${ready_wait_seconds}s"
  else
    echo "::error::$seen on $node was not ready within ${ready_wait_seconds}s: $(k get pod "$seen" \
      -o jsonpath='{.status.conditions[?(@.type=="PodScheduled")].message}' 2>/dev/null || true)"
  fi
  return 1
}

# The DaemonSet's Pod for a node other than <old pod>, or nothing. The
# DaemonSet pins it to the node by affinity, so it has no nodeName until the
# scheduler finds room for it. A Pod the kubelet rejected or evicted (Failed)
# or one being deleted does not count: the DaemonSet replaces it.
replacement_on() {
  k get pods -l "$selector" -o json | jq -r --arg n "$1" --arg p "$2" '
    [.items[] | select(.metadata.name != $p and .status.phase != "Failed" and .metadata.deletionTimestamp == null)
      | select(.spec.nodeName == $n or any(
          .spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[]?.matchFields[]?;
          .key == "metadata.name" and any(.values[]; . == $n)))
      | .metadata.name][0] // ""'
}

# upgrade_in_place <pod> <node> <container id> <image to patch in | "" to SIGTERM>
upgrade_in_place() {
  local pod=$1 node=$2 old_id=$3 image=$4
  wait_lazy "$pod"
  nonce=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
  until=$(date -u -d "+5 minutes" +%Y-%m-%dT%H:%M:%SZ)
  marker=$(jq -cn --arg c "$old_id" --arg u "$until" --arg n "$nonce" '{container: $c, until: $u, nonce: $n}')
  k annotate pod "$pod" --overwrite "$annotation=$marker" >/dev/null
  # The kubelet refreshes the annotation and the ConfigMap files on its own
  # schedule (about a minute); patch only once the daemon has both.
  armed=false
  for _ in $(seq 1 $((180 / sleep_step))); do
    if log_lines "$pod" 5m | jq -Rre --arg n "$nonce" --arg sum "$want_config" \
      'fromjson? | select(.msg == "handover armed" and .nonce == $n and .config_sha256 == $sum)' >/dev/null; then
      armed=true
      break
    fi
    sleep "$sleep_step"
  done
  if [ "$armed" != true ]; then
    echo "::warning::$pod did not arm its handover; replacing it instead"
    k annotate pod "$pod" "$annotation-" >/dev/null || true
    replace "$pod" "$node"
    return
  fi
  if [ -n "$image" ]; then
    k patch pod "$pod" --type=strategic -p "$(jq -cn --arg c "$container" --arg i "$image" --arg h "$current_hash" \
      '{metadata: {labels: {"controller-revision-hash": $h}}, spec: {containers: [{name: $c, image: $i}]}}')" >/dev/null
  else
    # Only when the image cannot carry a digest; see the header.
    # The Pod shares one PID namespace, so PID 1 is the pause container.
    k exec "$pod" -c "$container" -- sh -c 'kill -TERM $(pidof sandboxd)' >/dev/null
  fi
  if ! wait_ready "$pod" "$old_id"; then
    echo "::error::$pod's sandboxd did not come back ready on $want_image"
    k logs "$pod" -c "$container" --tail=80 || true
    return 1
  fi
  k annotate pod "$pod" "$annotation-" >/dev/null || true
  log=$(log_lines "$pod" 5m)
  attached=$(jq -Rr 'fromjson? | select(.msg == "sandbox re-attached") | .sandbox' <<< "$log" | wc -l)
  lost=$(jq -Rr 'fromjson? | select(.msg | test("handed-over|re-attaching")) | .sandbox' <<< "$log" | wc -l)
  echo "$pod: $attached sandboxes re-attached, $lost cold boot"
  if [ "$lost" -gt 0 ]; then
    echo "::warning::$pod: $lost handed-over sandboxes could not be re-attached and cold boot on their next resume"
  fi
}

# have_spec <revision hash>: that revision's template, normalized.
have_spec() {
  jq -cS --arg c "$container" --arg h "$1" \
    ".items[] | select(.metadata.labels.\"controller-revision-hash\" == \$h) | .data.spec.template | $normalize" <<< "$revisions" | head -n1
}

# same_template <revision hash> <containers to replace the Pod for>: whether a
# Pod of that revision differs from the DaemonSet's only in what an in-place
# upgrade can change.
same_template() {
  # The newest revision can still be the previous template's, right after Helm.
  [ "$(have_spec "$1")" = "$want_spec" ] || return 1
  [ "$1" = "$current_hash" ] || [ -z "$2" ]
}

# Up to $parallel Pods roll at once, each on its own node. The first failure
# stops new ones from starting; those already rolling finish.
declare -A running=()
failed=0
reap() {
  local pid status=0
  wait -n -p pid "${!running[@]}" || status=$?
  unset "running[$pid]"
  [ "$status" = 0 ] || failed=1
}
start() {
  "$@" < /dev/null &
  running[$!]=1
}

pods=$(k get pods -l "$selector" -o json)
# The containers' images in each revision's template, by revision and name.
revision_images=$(jq -c '[.items[] | {key: (.metadata.labels."controller-revision-hash" // ""),
  value: ([.data.spec.template.spec.containers[]? | {key: .name, value: .image}] | from_entries)}] | from_entries' <<< "$revisions")
# The last field names the other containers that run another digest than the
# one the DaemonSet pins, or that never started because an image of the Pod
# (init containers too) cannot be pulled, so hold no VMs. A replacement pauses the node's sandboxes, so it needs
# proof of a change: one without a reported digest is not named, nor one whose
# revision already pinned this digest, since the kubelet can report another
# digest of the same image.
mapfile -t lines < <(jq -r --arg c "$container" --argjson pins "$want_pins" --argjson had "$revision_images" '.items[]
  | ($had[.metadata.labels."controller-revision-hash" // ""] // {}) as $revision
  | any(.status | (.initContainerStatuses[]?, .containerStatuses[]?);
      (.containerID // "") == "" and ((.state.waiting.reason // "") | test("Image"))) as $unpulled
  | [.metadata.name, .spec.nodeName, .metadata.labels."controller-revision-hash",
     ([.status.containerStatuses[]? | select(.name == $c) | .containerID][0] // ""),
     ([.spec.containers[] | select(.name == $c) | .image][0]),
     ([.status.containerStatuses[]? | select(.name == $c) | .imageID][0] // ""),
     ([.status.containerStatuses[]? | select(.name != $c and (((.containerID // "") == "" and $unpulled)
        or ($pins[.name] != null and (($revision[.name] // "") | split("@")[1]) != $pins[.name] and ((.imageID // "") | test("@sha256:"))
          and (.imageID | split("@")[1]) != $pins[.name]))) | .name] | join(","))]
  | join("|")' <<< "$pods")
# Pre-fetch loaded config hashes in parallel for Pods that will be checked
# against $want_config (those already running the wanted daemon image on the
# current revision, or adoptable into it). Avoids serial kubectl-exec round
# trips across the whole runner fleet on deploys where sandboxd did not change.
config_cache=$(mktemp -d)
trap 'rm -rf "$config_cache"' EXIT
probe_pods=()
for line in "${lines[@]}"; do
  IFS='|' read -r pod _node hash _old_id image image_id replace_for <<< "$line"
  [ -n "$pod" ] || continue
  if runs_wanted "$image" "$image_id" && { [ "$hash" = "$current_hash" ] || same_template "$hash" "$replace_for"; }; then
    probe_pods+=("$pod")
  fi
done
if [ "${#probe_pods[@]}" -gt 0 ]; then
  probe_pids=()
  for pod in "${probe_pods[@]}"; do
    while [ "${#probe_pids[@]}" -ge 8 ]; do
      wait -n "${probe_pids[@]}" || true
      next_pids=()
      for pid in "${probe_pids[@]}"; do
        kill -0 "$pid" 2>/dev/null && next_pids+=("$pid")
      done
      probe_pids=("${next_pids[@]}")
    done
    ( loaded_config "$pod" > "$config_cache/$pod" ) </dev/null &
    probe_pids+=("$!")
  done
  for pid in "${probe_pids[@]}"; do
    wait "$pid" || true
  done
fi

deferred=()
rolled=0
for pass in first deferred; do
  if [ "$pass" = first ]; then queue=("${lines[@]}"); else queue=("${deferred[@]}"); fi
  for i in "${!queue[@]}"; do
    [ "$failed" = 0 ] || break 2
    IFS='|' read -r pod node hash old_id image image_id replace_for <<< "${queue[$i]}"
    [ -n "$pod" ] || continue
    # Same daemon image and a template that differs only in init containers,
    # NoSchedule tolerations or how it names the vmm image: nothing to
    # restart, so the Pod only moves to the current revision.
    if [ "$hash" != "$current_hash" ] && runs_wanted "$image" "$image_id" && same_template "$hash" "$replace_for"; then
      echo "Adopting $pod on $node into revision $current_hash: nothing its running containers use differs"
      k patch pod "$pod" --type=merge -p "$(jq -cn --arg h "$current_hash" '{metadata: {labels: {"controller-revision-hash": $h}}}')" >/dev/null
      hash=$current_hash
    fi
    if [ "$hash" = "$current_hash" ] && runs_wanted "$image" "$image_id"; then
      if [ "$pass" = first ] && [ -e "$config_cache/$pod" ]; then
        loaded=$(cat "$config_cache/$pod")
      else
        loaded=$(loaded_config "$pod")
      fi
      if [ -z "$loaded" ]; then
        echo "::warning::$pod does not report the configuration it loaded; leaving it"
        continue
      fi
      [ "$loaded" != "$want_config" ] && [ -n "$old_id" ] || continue
      message="Restarting $pod's daemon on $node in place for its new configuration"
      digest=${image_id##*@}
      if [ "$image" != "$want_image" ]; then
        restart_image=$want_image
      elif [[ $want_image == *@sha256:* ]]; then
        restart_image=$(digest_image "$want_image")
      elif [[ $digest == sha256:* ]]; then
        restart_image=$want_image@$digest
      else
        restart_image=""
      fi
      action=(upgrade_in_place "$pod" "$node" "$old_id" "$restart_image")
    else
      if same_template "$hash" "$replace_for" && [ -n "$old_id" ]; then
        message="Upgrading $pod on $node in place to $want_image"
        action=(upgrade_in_place "$pod" "$node" "$old_id" "$want_image")
      else
        message=""
        action=(replace "$pod" "$node")
      fi
    fi
    while [ "${#running[@]}" -ge "$parallel" ]; do reap; done
    [ "$failed" = 0 ] || break 2
    # A Pod with restores still streaming would hold its slot until they end
    # (minutes): roll it after the others, when they likely have. The last
    # Pod has nothing to go after.
    if [ "$pass" = first ] && [ "$i" -lt $((${#queue[@]} - 1)) ]; then
      lazy=$(lazy_count "$pod")
      if [ "${lazy:-0}" != 0 ]; then
        echo "$pod: $lazy sandboxes still receive their disks or memory; rolling it after the others"
        deferred+=("$pod|$node|$hash|$old_id|$image|$image_id|$replace_for")
        continue
      fi
    fi
    rolled=$((rolled + 1))
    [ -z "$message" ] || echo "$message"
    start "${action[@]}"
  done
done
while [ "${#running[@]}" -gt 0 ]; do reap; done
if [ "$failed" != 0 ]; then
  echo "::error::A sandboxd Pod failed to roll; stopped before the remaining Pods"
  exit 1
fi
echo "Rolled $rolled sandboxd Pods to revision $current_hash"
