#!/usr/bin/env bash
# Proves every pair of Cilium nodes can exchange UDP on WireGuard's port
# (51871) in both directions before WireGuard is turned on. Once both ends of
# a pair publish keys, Cilium sends their pod traffic only over that port, so
# a provider firewall that drops it would cut those pods off until a rollback.
#
# Runs a temporary hostNetwork DaemonSet on the Ready Linux nodes Cilium runs
# on (the agent's own placement: no `cilium.io/no-schedule=true`). Each pod
# binds 51871/udp, sends a tagged datagram to every other node's address
# (InternalIP, else ExternalIP: the address Cilium uses as the WireGuard
# endpoint) every two seconds, and logs each sender it hears from. Prints
# every "<from> -> <to>" pair that never arrived and exits 1 if there is any,
# or if a probe never finished on a node. A node that is not Ready is
# skipped: it is already broken, and says nothing about the port. The
# DaemonSet is always deleted.
#
# Only valid while WireGuard is off: Cilium's own cilium_wg0 holds the port
# once it is on. Used by .github/workflows/cilium-apply.yml.
#
# `cilium-wg-preflight.sh analyze <dir>` runs only the analysis, over
# <dir>/nodes.txt ("<node> <ip>" lines) and <dir>/log-<node>.txt; it is
# tested offline by cilium-wg-preflight.test.sh.
set -euo pipefail

analyze() {
  local dir="$1" status=0 node ip from to
  while read -r node ip; do
    if [ -z "$ip" ]; then
      echo "$node: no IPv4 InternalIP or ExternalIP to probe"
      status=1
    elif ! grep -qx 'DONE' "$dir/log-$node.txt" 2>/dev/null; then
      echo "$node: probe did not finish (see: kubectl -n kube-system describe pod -l app=cilium-wg-preflight)"
      status=1
    fi
  done < "$dir/nodes.txt"
  # Pairs are only judged between two nodes whose probes both finished;
  # a node that did not is already reported above.
  while read -r to _; do
    grep -qx 'DONE' "$dir/log-$to.txt" 2>/dev/null || continue
    while read -r from _; do
      [ "$from" != "$to" ] || continue
      grep -qx 'DONE' "$dir/log-$from.txt" 2>/dev/null || continue
      grep -qx "HEARD $from" "$dir/log-$to.txt" || { echo "$from -> $to"; status=1; }
    done < "$dir/nodes.txt"
  done < "$dir/nodes.txt"
  return "$status"
}

if [ "${1:-}" = "analyze" ]; then
  analyze "$2"
  exit
fi

PROBE_SECONDS="${PROBE_SECONDS:-60}"
NAME=cilium-wg-preflight
# The pinned image infra/helm/shard-storage-rustfs already pulls.
IMAGE=python:3.13.9-alpine3.22@sha256:e5fa639e49b85986c4481e28faa2564b45aa8021413f31026c3856e5911618b1
work="$(mktemp -d)"
cleanup() {
  kubectl -n kube-system delete daemonset "$NAME" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

kubectl get nodes -o json | jq -r '
  .items[]
  | select(.metadata.labels["kubernetes.io/os"] == "linux")
  | select((.metadata.labels["cilium.io/no-schedule"] // "") != "true")
  | select(any(.status.conditions[]?; .type == "Ready" and .status == "True"))
  | (.status.addresses // []) as $a
  | ([$a[] | select(.type == "InternalIP" and (.address | test("^[0-9.]+$")))][0].address
     // [$a[] | select(.type == "ExternalIP" and (.address | test("^[0-9.]+$")))][0].address
     // "") as $ip
  | "\(.metadata.name) \($ip)"' | sort > "$work/nodes.txt"
if [ ! -s "$work/nodes.txt" ]; then
  echo "ERROR: found no Ready Linux nodes to probe" >&2
  exit 1
fi
PEERS="$(awk 'NF == 2' "$work/nodes.txt" | tr '\n' ';')"
echo "Probing 51871/udp between $(wc -l < "$work/nodes.txt") Ready nodes for ${PROBE_SECONDS}s"

cat > "$work/probe.py" <<'EOF'
import os, socket, time
me = os.environ["NODE"]
peers = [p.split() for p in os.environ["PEERS"].split(";") if p.strip()]
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("0.0.0.0", 51871))
s.settimeout(0.5)
heard, end = set(), time.time() + int(os.environ["PROBE_SECONDS"])
while time.time() < end:
    for name, ip in peers:
        if name != me:
            try:
                s.sendto(("tuist-wg-preflight " + me).encode(), (ip, 51871))
            except OSError:
                pass
    stop = time.time() + 2
    while time.time() < stop:
        try:
            data, _ = s.recvfrom(256)
        except socket.timeout:
            continue
        parts = data.decode(errors="ignore").split()
        if len(parts) == 2 and parts[0] == "tuist-wg-preflight" and parts[1] not in heard:
            heard.add(parts[1])
            print("HEARD", parts[1], flush=True)
print("DONE", flush=True)
time.sleep(86400)
EOF

kubectl -n kube-system delete daemonset "$NAME" --ignore-not-found --wait=true >/dev/null
jq -n --arg name "$NAME" --arg image "$IMAGE" --arg peers "$PEERS" \
  --arg seconds "$PROBE_SECONDS" --rawfile script "$work/probe.py" '{
  apiVersion: "apps/v1", kind: "DaemonSet",
  metadata: {name: $name, namespace: "kube-system", labels: {app: $name}},
  spec: {
    selector: {matchLabels: {app: $name}},
    template: {
      metadata: {labels: {app: $name}},
      spec: {
        hostNetwork: true,
        terminationGracePeriodSeconds: 1,
        tolerations: [{operator: "Exists"}],
        affinity: {nodeAffinity: {requiredDuringSchedulingIgnoredDuringExecution: {nodeSelectorTerms: [{matchExpressions: [
          {key: "kubernetes.io/os", operator: "In", values: ["linux"]},
          {key: "cilium.io/no-schedule", operator: "NotIn", values: ["true"]}
        ]}]}}},
        containers: [{
          name: "probe", image: $image,
          command: ["python3", "-u", "-c", $script],
          env: [
            {name: "NODE", valueFrom: {fieldRef: {fieldPath: "spec.nodeName"}}},
            {name: "PEERS", value: $peers},
            {name: "PROBE_SECONDS", value: $seconds}
          ],
          resources: {requests: {cpu: "10m", memory: "32Mi"}, limits: {memory: "64Mi"}}
        }]
      }
    }
  }
}' | kubectl apply -f - >/dev/null

# Wait, bounded, until the probe on every node in nodes.txt has finished. A
# probe that never runs (image pull, scheduling) is reported by the analysis
# rather than waited on forever.
deadline=$((SECONDS + 240 + PROBE_SECONDS))
while :; do
  kubectl -n kube-system get pod -l "app=$NAME" \
    -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.nodeName}{"\n"}{end}' > "$work/pods.txt"
  while read -r pod node; do
    [ -n "$node" ] && [ -n "$pod" ] || continue
    # Replace a node's log only on a successful read, so a failed read never
    # erases a probe that already finished.
    if timeout 20 kubectl -n kube-system logs "$pod" > "$work/tmp.txt" 2>/dev/null; then
      mv "$work/tmp.txt" "$work/log-$node.txt"
    fi
  done < "$work/pods.txt"
  done_count=0
  while read -r node _; do
    if grep -qx 'DONE' "$work/log-$node.txt" 2>/dev/null; then done_count=$((done_count + 1)); fi
  done < "$work/nodes.txt"
  [ "$done_count" -lt "$(wc -l < "$work/nodes.txt")" ] || break
  [ "$SECONDS" -lt "$deadline" ] || break
  sleep 10
done

analyze "$work"
