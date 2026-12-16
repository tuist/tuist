#!/usr/bin/env bash
# Sends UDP between every pair of Ready Cilium nodes and prints each
# "<from> -> <to>" pair whose datagrams never arrived. Exits 1 if there is
# any, or if the probe could not run on a node. Only those results go to
# stdout, which callers compare across runs; progress goes to stderr.
# Two modes:
#
#   wg-port    Host network, port 51871, 512-byte datagrams. Proves WireGuard's
#              port is open between every pair, in both directions, before
#              WireGuard is turned on: once both ends of a pair publish keys,
#              Cilium sends their pod traffic only over that port. Only valid
#              while WireGuard is off, because cilium_wg0 holds the port once
#              it is on. Also fails a node whose VXLAN (8472/udp) leaves
#              from an address other than its InternalIP after the host's
#              own NAT (the rack hosts' SNAT, rack_linux_converge.go), read
#              from conntrack (procfs, or netlink on hosts without it), or
#              the route's source without an entry: a
#              WireGuard peer drops that tunnel.
#   full-size  Pod network, the largest datagram the sending pod's route
#              allows, with Don't Fragment set. Catches an underlay that
#              passes small packets but drops full-size ones once WireGuard
#              (or any encapsulation) adds its overhead, which cilium-health's
#              small probes miss.
#
# A temporary DaemonSet in kube-system runs one listener per node Cilium runs
# on (the agent's placement: Linux, no `cilium.io/no-schedule=true`). Once
# every listener has an address, each pod is exec'd to send five tagged
# datagrams to every other pod, a second apart. A node that is not Ready is
# skipped: it is already broken and says nothing about the network. The
# DaemonSet is always deleted.
#
# `cilium-udp-probe.sh analyze <dir>` runs only the analysis, over
# <dir>/nodes.txt ("<node> <ip>" lines) and <dir>/log-<node>.txt (the
# listener's "HEARD <node>" lines, then "DONE" once that node's sender
# finished) and, when present, <dir>/send-<node>.txt (the sender's
# "VXLANSRC <peer> <address> <conntrack|route>" lines);
# cilium-udp-probe.test.sh tests it offline.
#
# Used by .github/workflows/cilium-apply.yml.
set -euo pipefail
export LC_ALL=C

analyze() {
  local dir="$1" status=0 node ip from to
  while read -r node ip; do
    if [ -z "$ip" ]; then
      echo "$node: probe pod never got an address (see: kubectl -n kube-system describe pod -l app=cilium-udp-probe)"
      status=1
    elif ! grep -qx 'DONE' "$dir/log-$node.txt" 2>/dev/null; then
      echo "$node: probe did not finish (see: kubectl -n kube-system describe pod -l app=cilium-udp-probe)"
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
  # wg-port's sender also reports the source its VXLAN leaves with
  # (VXLANSRC). Once WireGuard is on, Cilium hands the tunnel packet to
  # cilium_wg0 as it is, and the peer accepts it only from the InternalIP,
  # so a node whose tunnel leaves from any other address loses every pair.
  while read -r node ip; do
    if [ -z "$ip" ] || [ ! -f "$dir/send-$node.txt" ]; then continue; fi
    from="$(awk -v ip="$ip" '$1 == "VXLANSRC" && $3 != ip { print $3 " (" $4 ")" }' "$dir/send-$node.txt" | sort -u | paste -sd, - | sed "s/,/, /g")"
    if [ -n "$from" ]; then
      echo "$node: sends VXLAN from $from, not its InternalIP $ip"
      status=1
    fi
  done < "$dir/nodes.txt"
  return "$status"
}

MODE="${1:-}"
case "$MODE" in
  analyze) analyze "$2"; exit ;;
  wg-port) HOST_NETWORK=true; PORT=51871 ;;
  full-size) HOST_NETWORK=false; PORT=4799 ;;
  *) echo "usage: $0 wg-port|full-size|analyze <dir>" >&2; exit 2 ;;
esac

NAME=cilium-udp-probe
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
  | .metadata.name' | sort > "$work/ready.txt"
if [ ! -s "$work/ready.txt" ]; then
  echo "ERROR: found no Ready Linux nodes to probe" >&2
  exit 1
fi

# Logs only datagrams whose length matches the size they claim, so a
# truncated or fragmented-then-partial delivery never counts.
LISTENER='
import socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("0.0.0.0", int(sys.argv[1])))
heard = set()
while True:
    data, _ = s.recvfrom(65535)
    parts = data[:200].decode(errors="ignore").split()
    if len(parts) >= 3 and parts[0] == "tuist-udp-probe" and parts[2].isdigit() \
            and int(parts[2]) == len(data) and parts[1] not in heard:
        heard.add(parts[1])
        print("HEARD", parts[1], flush=True)
'
# argv: <me> <port> <full-size|wg-port> then "<name> <ip>" peers.
# full-size sends at the route MTU the kernel reports for each peer, with
# Don't Fragment, so nothing on this host splits it.
SENDER='
import socket, sys, time
me, port, mode = sys.argv[1], int(sys.argv[2]), sys.argv[3]
peers = [p.split() for p in sys.argv[4:]]
socks = []
for name, ip in peers:
    if name == me:
        continue
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    size = 512  # room for the header with any node name (at most 253 bytes)
    # A peer this host has no route to (EHOSTUNREACH) is that pair failing,
    # not the whole probe: say so and keep probing the others.
    try:
        if mode == "full-size":
            s.setsockopt(socket.IPPROTO_IP, 10, 2)  # IP_MTU_DISCOVER = IP_PMTUDISC_DO
            s.connect((ip, port))
            size = min(s.getsockopt(socket.IPPROTO_IP, 14) - 28, 65507)  # IP_MTU minus IPv4 and UDP headers
        else:
            s.connect((ip, port))
    except OSError as e:
        print("SENDFAIL", name, ip, e, flush=True)
        continue
    head = ("tuist-udp-probe %s %d " % (me, size)).encode()
    socks.append((name, s, head + b"x" * (size - len(head))))
    print("SIZE", name, size, flush=True)
    print("SRC", name, s.getsockname()[0], flush=True)
for _ in range(5):
    for name, s, payload in socks:
        try:
            s.send(payload)
        except OSError as e:
            print("SENDFAIL", name, e, flush=True)
    time.sleep(1)
if mode != "wg-port":
    sys.exit(0)
# The source VXLAN leaves with, after the host NAT: once WireGuard is on, a
# peer accepts the tunnel only from the InternalIP. One empty datagram to
# 8472 on each peer, whose conntrack entry names the translated source in
# its reply tuple; without an entry, the route source is all there is.
vx = []
for name, ip in peers:
    if name == me:
        continue
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect((ip, 8472))
        s.send(b"")
        vx.append((name, ip) + s.getsockname())
    except OSError as e:
        print("SENDFAIL", name, ip, "8472:", e, flush=True)
time.sleep(1)
nat = {}
# Hosts built without CONFIG_NF_CONNTRACK_PROCFS (the rack Linux hosts) have
# no /proc/net/nf_conntrack: dump the same table over ctnetlink, which needs
# the NET_ADMIN the wg-port DaemonSet adds.
def ct_dump():
    import os, struct
    def attrs(b):
        a, i = {}, 0
        while i + 4 <= len(b):
            n, t = struct.unpack_from("=HH", b, i)
            if n < 4:
                break
            a[t & 0x3fff] = b[i + 4:i + n]
            i += (n + 3) & ~3
        return a
    def tup(b):
        t = attrs(b)
        ip, pr = attrs(t.get(1, b"")), attrs(t.get(2, b""))
        if pr.get(1) != bytes([17]) or 1 not in ip or 2 not in ip:
            return None
        port = lambda k: struct.unpack(">H", pr.get(k, bytes(2)))[0]
        return socket.inet_ntoa(ip[1]), socket.inet_ntoa(ip[2]), port(2), port(3)
    out = {}
    s = socket.socket(socket.AF_NETLINK, socket.SOCK_RAW, 12)  # NETLINK_NETFILTER
    s.settimeout(10)
    # IPCTNL_MSG_CT_GET of NFNL_SUBSYS_CTNETLINK, NLM_F_REQUEST | NLM_F_DUMP
    s.send(struct.pack("=IHHII", 20, (1 << 8) | 1, 0x301, 1, 0) + struct.pack("=BBH", socket.AF_INET, 0, 0))
    while True:
        buf, i = s.recv(1 << 20), 0
        while i + 16 <= len(buf):
            n, typ = struct.unpack_from("=IH", buf, i)
            if typ == 3:  # NLMSG_DONE
                return out
            if typ == 2:  # NLMSG_ERROR
                err = struct.unpack_from("=i", buf, i + 16)[0]
                if err:
                    raise OSError(-err, os.strerror(-err))
                return out
            a = attrs(buf[i + 20:i + n])
            o, r = tup(a.get(1, b"")), tup(a.get(2, b""))
            if o and r and o[3] == 8472:
                out[(o[0], o[1], str(o[2]))] = r[1]
            if n < 16:
                return out
            i += (n + 3) & ~3
try:
    with open("/proc/net/nf_conntrack") as f:
        for line in f:
            if " udp " not in line or "dport=8472 " not in line:
                continue
            kv = {}
            for t in line.split():
                k, eq, v = t.partition("=")
                if eq:
                    kv.setdefault(k, []).append(v)
            if len(kv.get("dst", [])) >= 2 and kv.get("dport", [""])[0] == "8472":
                nat[(kv["src"][0], kv["dst"][0], kv["sport"][0])] = kv["dst"][1]
except FileNotFoundError:
    try:
        nat = ct_dump()
    except OSError as e:
        print("CTFAIL", e, flush=True)
except OSError:
    pass
for name, ip, src, sport in vx:
    out = nat.get((src, ip, str(sport)))
    print("VXLANSRC", name, out or src, "conntrack" if out else "route", flush=True)
'

kubectl -n kube-system delete daemonset "$NAME" --ignore-not-found --wait=true >/dev/null
jq -n --arg name "$NAME" --arg image "$IMAGE" --arg listener "$LISTENER" \
  --arg port "$PORT" --argjson hostNetwork "$HOST_NETWORK" '{
  apiVersion: "apps/v1", kind: "DaemonSet",
  metadata: {name: $name, namespace: "kube-system", labels: {app: $name}},
  spec: {
    selector: {matchLabels: {app: $name}},
    template: {
      metadata: {labels: {app: $name}},
      spec: {
        hostNetwork: $hostNetwork,
        terminationGracePeriodSeconds: 1,
        tolerations: [{operator: "Exists"}],
        affinity: {nodeAffinity: {requiredDuringSchedulingIgnoredDuringExecution: {nodeSelectorTerms: [{matchExpressions: [
          {key: "kubernetes.io/os", operator: "In", values: ["linux"]},
          {key: "cilium.io/no-schedule", operator: "NotIn", values: ["true"]}
        ]}]}}},
        containers: [{
          name: "probe", image: $image,
          command: ["python3", "-u", "-c", $listener, $port],
          # wg-port reads the host conntrack table over netlink.
          securityContext: (if $hostNetwork then {capabilities: {add: ["NET_ADMIN"]}} else {} end),
          # No CPU request: runner nodes have every CPU requested, so even
          # 10m left the probe Pending there and the preflight failed
          # without testing the port. It sleeps almost the whole time.
          resources: {requests: {memory: "32Mi"}, limits: {memory: "64Mi"}}
        }]
      }
    }
  }
}' | kubectl apply -f - >/dev/null

# Wait, bounded, until a running listener on every Ready node has an
# address. A node whose listener never does is reported by the analysis
# rather than waited on forever.
deadline=$((SECONDS + 240))
while :; do
  kubectl -n kube-system get pod -l "app=$NAME" -o json | jq -r '
    .items[] | select(.status.phase == "Running" and (.status.podIP // "") != "")
    | "\(.spec.nodeName) \(.metadata.name) \(.status.podIP)"' | sort > "$work/pods.txt"
  join "$work/ready.txt" "$work/pods.txt" > "$work/joined.txt"
  [ "$(wc -l < "$work/joined.txt")" -lt "$(wc -l < "$work/ready.txt")" ] || break
  [ "$SECONDS" -lt "$deadline" ] || break
  sleep 5
done
# nodes.txt: every Ready node, with its listener's address or none.
join -a 1 "$work/ready.txt" "$work/joined.txt" | awk '{ print $1, $3 }' > "$work/nodes.txt"
mapfile -t PEERS < <(awk '{ print $1, $3 }' "$work/joined.txt")
echo "Probing $MODE UDP between $(wc -l < "$work/joined.txt") of $(wc -l < "$work/ready.txt") Ready nodes" >&2

while read -r node pod _; do
  timeout 60 kubectl -n kube-system exec "$pod" -- \
    python3 -u -c "$SENDER" "$node" "$PORT" "$MODE" "${PEERS[@]}" < /dev/null > "$work/send-$node.txt" 2>&1 \
    && touch "$work/sent-$node" &
done < "$work/joined.txt"
wait
sleep 3

while read -r node pod _; do
  if [ -e "$work/sent-$node" ] && timeout 20 kubectl -n kube-system logs "$pod" < /dev/null > "$work/log-$node.txt" 2>/dev/null; then
    echo DONE >> "$work/log-$node.txt"
  else
    echo "$node: sender failed:" >&2
    cat "$work/send-$node.txt" >&2 || true
  fi
done < "$work/joined.txt"
# A send the local host refused (EPERM from an output filter) or one from
# an address other than the node's own explains a node that reaches nobody,
# so show each.
while read -r node _ ip; do
  [ -f "$work/send-$node.txt" ] || continue
  awk -v n="$node" '$1 == "SENDFAIL" { $1 = ""; $2 = ""; print n ": send failed:" $0 }' "$work/send-$node.txt" | sort -u | head -3 >&2
  awk -v n="$node" -v ip="$ip" '$1 == "SRC" && $3 != ip { print n ": sends from " $3 ", not " ip }' "$work/send-$node.txt" | sort -u | head -3 >&2
done < "$work/joined.txt"
if [ "$MODE" = "full-size" ]; then
  echo "Datagram sizes sent (route MTU minus 28):" >&2
  cat "$work"/send-*.txt | awk '$1 == "SIZE" { print $3 }' | sort -n | uniq -c >&2
fi

analyze "$work"
