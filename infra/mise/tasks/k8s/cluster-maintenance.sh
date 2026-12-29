#!/usr/bin/env bash
#MISE description="Run one of the fixed maintenance actions the write tier cannot run: revert internal TLS, resize a runner host's cache, remove Kura egress shaping"
#USAGE arg "<env>" help="staging | canary | production"
#USAGE arg "<action>" help="tls-serve | tls-off | tls-clear | runner-cache-grow | runner-cache-remove | egress-shaping-remove"
#USAGE arg "[node]" help="Node name, for the runner-cache actions only"
set -euo pipefail

# The maintenance steps an elevation cannot run once the write-tier fence
# denies (infra/helm/pomerium/templates/write-tier-boundary-policy.yaml): they
# change workloads that hold more than the tier, or need a privileged pod on a
# node. .github/workflows/cluster-maintenance.yml runs this file after a
# reviewer approves; with GitHub down, run it with the admin kubeconfig.
#
#   tls-serve, tls-off, tls-clear  infra/mise/tasks/k8s/internal-tls-cap.sh
#   runner-cache-grow <node>       Grow the host's cache to the deployed size,
#   runner-cache-remove <node>     or delete a drained host's
#                                  cache so the agent builds it again
#                                  (infra/runners-controller/cache-volumes.md)
#   egress-shaping-remove          infra/egress-tree-agent/TROUBLESHOOTING.md
#
# The caller chooses an action and, for the cache, a node. Everything else
# (images, sizes, paths, pools) comes from this file or the chart's values. The
# write tier can change the live DaemonSets, so they never choose what a
# privileged pod runs.
# Every action can run again after it failed halfway.
#
# CHECK_ONLY=1 validates the arguments without reading the cluster. The context
# defaults to tuist-k8s-<env>; KUBE_CONTEXT="" uses the kubeconfig's current one.

fail() { echo "::error::$*" >&2; exit 1; }
[[ $# -ge 2 && $# -le 3 ]] || fail "usage: cluster-maintenance.sh <env> <action> [node]"
env=$1 action=$2 node=${3:-}

case "$env" in
  staging) namespace=tuist-staging ;;
  canary) namespace=tuist-canary ;;
  production) namespace=tuist ;;
  *) fail "unknown environment" ;;
esac
case "$action" in
  runner-cache-grow | runner-cache-remove)
    [[ $node =~ ^[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?$ ]] || fail "$action needs a node name" ;;
  tls-serve | tls-off | tls-clear | egress-shaping-remove)
    [[ -z $node ]] || fail "$action takes no node" ;;
  *) fail "unknown action" ;;
esac
[[ -z ${CHECK_ONLY:-} ]] || { echo "ok: $env $action $node"; exit 0; }

ROOT="${ROOT:-$(git rev-parse --show-toplevel)}"
context=${KUBE_CONTEXT-tuist-k8s-$env}
kubectl_args=()
[[ -z $context ]] || kubectl_args=(--context "$context")
k() { kubectl "${kubectl_args[@]}" "$@"; }
poll=${MAINTENANCE_POLL_SECONDS:-5}
# Each cluster has only its own server namespace, so this ties <env> to it.
k get namespace "$namespace" >/dev/null || fail "this kubeconfig does not reach $env"

# The images of the privileged pods, public and pinned by digest. Any release
# works: they need only a shell with nsenter, and a shell with iproute2.
cache_image=ghcr.io/tuist/tuist-runner-cache-volumes@sha256:36208253b51969d8aa39ae4d84adc2be9d37ec4c4af713d52a7b29756aaf1106 # 0.115.0
egress_image=ghcr.io/tuist/egress-tree-agent@sha256:1a44459c187254988b569bc635fb25faaf50b53a3bb5c63f16019e5c4b36ebce # 0.6.1

# run_on_node <namespace> <image> <node> <pod-spec json> <command...>
# runs the command in a privileged pod on the node and fails when it fails. The
# output comes back in the pod's status: logs and exec do not reach every Kura
# node.
run_on_node() {
  local ns=$1 image=$2 target=$3 extra=$4 pod status phase
  shift 4
  # shellcheck disable=SC2016 # expanded by the pod's shell
  pod=$(jq -n --arg image "$image" --argjson extra "$extra" --arg node "$target" --arg action "$action" '{
      apiVersion: "v1", kind: "Pod",
      metadata: {generateName: "maintenance-\($action)-", labels: {"tuist.dev/maintenance": $action}},
      spec: ({
        nodeName: $node, restartPolicy: "Never", activeDeadlineSeconds: 1200,
        automountServiceAccountToken: false, tolerations: [{operator: "Exists"}],
        containers: [{
          name: "maintenance", image: $image,
          command: (["/bin/sh", "-c",
            "out=$(\"$@\" 2>&1); rc=$?; echo \"$out\"; echo \"$out\" | tail -c 3000 > /dev/termination-log; exit $rc",
            "maintenance"] + $ARGS.positional),
          securityContext: {privileged: true, runAsUser: 0}
        } + ($extra.container // {})]
      } + ($extra.pod // {}))
    }' --args -- "$@" | k -n "$ns" create -f - -o jsonpath='{.metadata.name}') || return 1
  for _ in $(seq 1 260); do
    # One failed read is not a result; the pod's own deadline ends it.
    status=$(k -n "$ns" get pod "$pod" -o json || true)
    phase=$(jq -r '.status.phase // ""' <<< "${status:-null}")
    [[ $phase == Succeeded || $phase == Failed ]] && break
    sleep "$poll"
  done
  # A pod that still runs is left alone: deleting it could stop it halfway.
  [[ ${phase:-} == Succeeded || ${phase:-} == Failed ]] || { echo "$target: $ns/$pod did not finish (${phase:-unknown})"; return 1; }
  jq -r --arg n "$target" '"\($n): \(.status.phase) \(.status.reason // "")",
    (.status.containerStatuses[]?.state.terminated.message // empty)' <<< "$status"
  k -n "$ns" delete pod "$pod" --wait=false >/dev/null
  [[ $phase == Succeeded ]]
}

ready='any(.status.conditions[]?; .type == "Ready" and .status == "True")'

# --- Internal TLS -------------------------------------------------------------
tls() {
  local cap=$1 want=$1 live
  [[ $cap != clear ]] || want=""
  KUBE_CONTEXT=$context bash "$ROOT/infra/mise/tasks/k8s/internal-tls-cap.sh" "$env" "$cap"
  live=$(k -n "$namespace" get configmap tuist-tuist-server-overrides --ignore-not-found -o jsonpath='{.data.TUIST_INTERNAL_TLS_CAP}')
  [[ $live == "$want" ]] || fail "the cap is '$live' after $action"
}

# --- Runner cache ---------------------------------------------------------------
# Both host scripts take the provisioning script's lock and refuse a mount that
# is not this backing file (infra/runners-controller/scripts/provision-cache-filesystem.sh).
# shellcheck disable=SC2016 # expanded on the host
cache_prelude='set -euo pipefail
root=$1 size=$2 img=$1.img
if [[ $0 == runner-cache-remove && ! -e $img ]] && ! findmnt --mountpoint "$root" >/dev/null; then echo "$img is already removed"; exit 0; fi
[[ -f $img && ! -L $img ]] || { echo "no cache backing file at $img"; exit 1; }
exec 9>"$img.lock"; flock -w 600 -x 9
unit=$(systemd-escape --path --suffix=mount "$root")
device() {
  dev=$(losetup --noheadings --output NAME -j "$img")
  [[ -n $dev && $(findmnt -n -o SOURCE --mountpoint "$root") == "$dev" ]] || { echo "the mount at $root does not match $img"; exit 1; }
}
'
# Grows online. Kubelet evicts below 15% free on /data, so 22.5% stays free:
# 200 GB on the 889 GB production hosts. A rerun finishes a grow that stopped
# after fallocate, whose bytes are already taken from /data.
# shellcheck disable=SC2016
cache_grow=$cache_prelude'device
old=$(stat -c %s "$img")
(( old <= size )) || { echo "the cache has $old bytes, more than the configured $size; shrinking needs runner-cache-remove"; exit 1; }
read -r total avail < <(df -B1 --output=size,avail "$(dirname "$img")" | tail -1)
keep=$(( total * 225 / 1000 ))
(( old == size || avail - (size - old) >= keep )) || { echo "growing $old to $size bytes leaves less than $keep of $avail free"; exit 1; }
(( old == size )) || fallocate -l "$size" "$img"
losetup -c "$dev"
xfs_growfs "$root" | tail -1
df -B1G --output=size,avail "$root" | tail -1
df -B1G --output=size,avail "$(dirname "$img")" | tail -1'
# A journal is "sealed" once the server accepted the job's version or refused it for
# good. The agent never uploads it again, and keeps the journal while the version is
# current. Any other journal, or one that cannot be read, may be a job it still has to
# publish. Only the mounted filesystem shows them, so a host whose earlier removal
# stopped halfway is mounted again.
# shellcheck disable=SC2016
cache_remove=$cache_prelude'findmnt --mountpoint "$root" >/dev/null || systemctl start "$unit"
device
[[ -d $root/state ]] || { echo "no $root/state to check for unpublished jobs"; exit 1; }
journals=$(find "$root/state" -name "*.json" ! -exec grep -qF "\"state\":\"sealed\"" {} \; -print | wc -l)
(( journals == 0 )) || { echo "$journals unfinished jobs; remove the taint, let the agent finish and try again"; exit 1; }
systemctl stop "$unit"
! findmnt --mountpoint "$root" >/dev/null || { echo "$root is still mounted"; exit 1; }
# A pod the taint evicted may hold a private copy of the mount while it exits.
for _ in {1..30}; do [[ -n $(losetup -j "$img") ]] || break; sleep 5; done
[[ -z $(losetup -j "$img") ]] || { echo "$img is still attached: a pod on the host holds the mount. Try again once it is gone"; exit 1; }
[[ -z $(find "$root" -mindepth 1 -print -quit) ]] || { echo "$root is not empty under the mount"; exit 1; }
rm "$img"
echo "removed $img"'

runner_cache() {
  local ns=tuist-runners chart=$ROOT/infra/helm/tuist fleet object pool root size deployed script
  # shellcheck disable=SC2016 # yq's variable
  fleet=$(yq eval-all -o=json -I=0 '. as $file ireduce ({}; . * $file) | .runnersFleetLinux' \
    "$chart/values.yaml" "$chart/values-managed-common.yaml" "$chart/values-managed-$env.yaml")
  pool=$(jq -r '.name // "runners-linux"' <<< "$fleet")
  root=$(jq -r '.cacheVolumes.hostPath' <<< "$fleet")
  size=$(jq -r '.cacheVolumes.provisioning.sizeGB' <<< "$fleet")
  [[ $root =~ ^/[a-zA-Z0-9/_-]+$ && $size =~ ^[1-9][0-9]*$ ]] || fail "the values of $env name no cache path and size"
  # The agent must already expect this path and size: a change that is not
  # deployed yet, or a DaemonSet someone edited, stops here.
  deployed=$(k -n "$ns" get daemonset tuist-tuist-runner-cache-volumes -o json |
    jq -r '[.spec.template.spec.initContainers[]? | select(.name == "provision-filesystem").env[]? | {(.name): .value}] | add | "\(.CACHE_ROOT) \(.CACHE_SIZE_GB)"')
  [[ $deployed == "$root $size" ]] || fail "the DaemonSet has cache path and size '$deployed', the values of $env '$root $size'; deploy $env first"
  object=$(k get node "$node" -o json)
  jq -e --arg pool "$pool" '.metadata.labels["node.cluster.x-k8s.io/pool"] == $pool' <<< "$object" >/dev/null ||
    fail "$node is not in the runner cache pool"
  jq -e "$ready" <<< "$object" >/dev/null || fail "$node is not Ready"
  script=$cache_grow
  if [[ $action == runner-cache-remove ]]; then
    script=$cache_remove
    # The operator drained the host first: cache-volumes.md, "Shrinking".
    jq -e '.spec.unschedulable == true and any(.spec.taints[]?; .key == "tuist.dev/cache-rebuild" and .effect == "NoExecute")' <<< "$object" >/dev/null ||
      fail "$node is not cordoned with the tuist.dev/cache-rebuild:NoExecute taint"
    local pods
    pods=$(k get pods -A --field-selector "spec.nodeName=$node" -o json | jq -r '.items[]
      | select(.status.phase != "Succeeded" and .status.phase != "Failed")
      | select(.metadata.labels["tuist.dev/runner"] == "true" or .metadata.labels["app.kubernetes.io/component"] == "runner-cache-volumes")
      | "\(.metadata.namespace)/\(.metadata.name)"')
    [[ -z $pods ]] || fail "$node still runs" $pods
  fi
  run_on_node "$ns" "$cache_image" "$node" '{"pod": {"hostPID": true}}' \
    nsenter --target 1 --mount --root --wd -- /bin/bash -c "$script" "$action" "$root" "${size}000000000" ||
    fail "$action failed on $node"
}

# --- Kura egress shaping ----------------------------------------------------------
# The order matters: a pod program that outlives kura-egress0 drops that pod's
# traffic, so the pins go first.
# shellcheck disable=SC2016 # expanded in the pod
egress_wipe='set -eu
pin=/sys/fs/bpf/kura-egress-tree
rm -rf "$pin/pods"
rm -rf "$pin"
[ ! -e "$pin" ]
if ip link show kura-egress0 >/dev/null 2>&1; then ip link del kura-egress0; fi
if ip link show kura-egress0 >/dev/null 2>&1; then echo "kura-egress0 still present"; exit 1; fi
echo "no egress shaping left"'

egress_shaping_remove() {
  local ns=kura name=tuist-tuist-egress-tree-agent ds pools nodes busy target is_ready pid incomplete=0
  # The pools come from the values and not the DaemonSet, which a deploy or an
  # earlier run may have deleted while a node was down and kept its shaping.
  pools=$(yq -o=json -I=0 '.egressTreeAgent.nodePools // []' "$ROOT/infra/helm/tuist/values-managed-$env.yaml")
  [[ $pools != "[]" ]] || fail "egressTreeAgent.nodePools is empty in values-managed-$env.yaml"
  ds=$(k -n "$ns" get daemonset "$name" -o json --ignore-not-found)
  if [[ -n $ds ]]; then
    # Also a pool the values no longer name but the agent still runs on.
    pools=$(jq -c --argjson pools "$pools" '$pools + [.spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[]?.matchExpressions[]?
      | select(.key == "node.cluster.x-k8s.io/pool" and .operator == "In").values[]] | unique' <<< "$ds")
    k -n "$ns" delete daemonset "$name" >/dev/null
  fi
  # Every node of the pools, with whether it is Ready.
  nodes=$(k get nodes -o json | jq -r --argjson pools "$pools" ".items[]
    | select(.metadata.labels[\"node.cluster.x-k8s.io/pool\"] | IN(\$pools[])) | \"\(.metadata.name) \($ready)\"")
  [[ -n $nodes ]] || fail "no node is in $pools"

  # A running agent attaches the programs again. One that does not stop holds
  # up only its own node.
  for _ in $(seq 1 60); do
    busy=$(k -n "$ns" get pods -l app.kubernetes.io/name=egress-tree-agent -o json |
      jq -r --arg nodes "$nodes" '($nodes | split("\n") | map(select(endswith(" true")) | split(" ")[0])) as $ready
        | .items[].spec.nodeName | select(IN($ready[]))')
    [[ -n $busy ]] || break
    sleep "$poll"
  done

  local -a pids=()
  while read -r target is_ready; do
    if [[ $is_ready != true ]] || grep -qxF "$target" <<< "$busy"; then
      echo "::warning::$target is not Ready or still runs the agent; skipped"
      incomplete=1
      continue
    fi
    run_on_node "$ns" "$egress_image" "$target" '{
      "pod": {"hostNetwork": true, "volumes": [{"name": "bpffs", "hostPath": {"path": "/sys/fs/bpf", "type": "Directory"}}]},
      "container": {"volumeMounts": [{"name": "bpffs", "mountPath": "/sys/fs/bpf"}]}
    }' /bin/sh -c "$egress_wipe" < /dev/null &
    pids+=($!)
  done <<< "$nodes"
  for pid in "${pids[@]}"; do wait "$pid" || incomplete=1; done
  # A deploy that ran meanwhile brings the agent back, and it shapes again.
  [[ -z $(k -n "$ns" get daemonset "$name" -o name --ignore-not-found) ]] ||
    fail "a deploy re-created $ns/$name; let it finish and run this again"
  echo "Set egressTreeAgent.enabled: false before the next deploy of $env, or the shaping comes back."
  [[ $incomplete == 0 ]] || fail "some nodes keep their shaping; run this again once they are Ready"
}

case "$action" in
  tls-*) tls "${action#tls-}" ;;
  runner-cache-*) runner_cache ;;
  egress-shaping-remove) egress_shaping_remove ;;
esac
