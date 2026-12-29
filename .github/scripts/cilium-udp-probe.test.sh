#!/usr/bin/env bash
# Tests the analysis in cilium-udp-probe.sh offline: no cluster needed.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail=0
check() { # <name> <expected exit> <expected output>
  local got code=0
  got="$(bash "$here/cilium-udp-probe.sh" analyze "$work/case")" || code=$?
  if [ "$got" != "$3" ] || [ "$code" != "$2" ]; then
    echo "FAIL $1: exit $code, output:"; echo "$got"
    echo "expected exit $2, output:"; echo "$3"
    fail=1
  else
    echo "ok   $1"
  fi
}
reset() { rm -rf "$work/case"; mkdir -p "$work/case"; printf '%s\n' "$@" > "$work/case/nodes.txt"; }
log() { local node="$1"; shift; printf '%s\n' "$@" > "$work/case/log-$node.txt"; }

reset "a 10.0.0.1" "b 10.0.0.2" "c 10.0.0.3"
log a "HEARD b" "HEARD c" DONE
log b "HEARD c" "HEARD a" DONE
log c "HEARD a" "HEARD b" DONE
check "every pair heard" 0 ""

# One direction only: a reaches c, c's traffic never reaches a.
reset "a 10.0.0.1" "b 10.0.0.2" "c 10.0.0.3"
log a "HEARD b" DONE
log b "HEARD a" "HEARD c" DONE
log c "HEARD a" "HEARD b" DONE
check "one-way loss names the direction" 1 "c -> a"

# A probe still running has not proven anything yet.
reset "a 10.0.0.1" "b 10.0.0.2"
log a "HEARD b" DONE
log b "HEARD a"
check "unfinished probe fails, pairs skipped" 1 "b: probe did not finish (see: kubectl -n kube-system describe pod -l app=cilium-udp-probe)"

reset "a 10.0.0.1" "b 10.0.0.2"
log a "HEARD b" DONE
check "missing pod log fails" 1 "b: probe did not finish (see: kubectl -n kube-system describe pod -l app=cilium-udp-probe)"

reset "a 10.0.0.1" "b"
log a DONE
log b "HEARD a" DONE
check "listener without an address fails" 1 "b: probe pod never got an address (see: kubectl -n kube-system describe pod -l app=cilium-udp-probe)
b -> a"

# HEARD must match a whole node name, not a prefix of a longer one.
reset "node-1 10.0.0.1" "node-10 10.0.0.2"
log node-1 "HEARD node-10" DONE
log node-10 "HEARD node-100" DONE
check "names match exactly" 1 "node-1 -> node-10"

# wg-port: a node whose tunnel leaves from its own address rather than its
# InternalIP fails, whether conntrack or the route said so; one whose host
# NAT puts it on the InternalIP (a rack storage node) passes.
reset "store 149.6.170.31" "ovh 51.0.0.2" "plain 10.0.0.3"
log store "HEARD ovh" "HEARD plain" DONE
log ovh "HEARD store" "HEARD plain" DONE
log plain "HEARD store" "HEARD ovh" DONE
printf '%s\n' "SRC ovh 10.10.0.11" "VXLANSRC ovh 149.6.170.31 conntrack" "VXLANSRC plain 149.6.170.31 conntrack" > "$work/case/send-store.txt"
printf '%s\n' "VXLANSRC store 51.0.0.2 route" "VXLANSRC plain 51.0.0.2 conntrack" > "$work/case/send-ovh.txt"
check "tunnel from the InternalIP after NAT passes" 0 ""
printf '%s\n' "VXLANSRC ovh 10.10.0.11 route" "VXLANSRC plain 10.10.0.11 route" > "$work/case/send-store.txt"
printf '%s\n' "VXLANSRC store 10.0.0.9 conntrack" "VXLANSRC plain 51.0.0.2 conntrack" > "$work/case/send-plain.txt"
check "tunnel from another address fails" 1 "store: sends VXLAN from 10.10.0.11 (route), not its InternalIP 149.6.170.31
plain: sends VXLAN from 10.0.0.9 (conntrack), 51.0.0.2 (conntrack), not its InternalIP 10.0.0.3"

# The probe's own sender and listener over loopback, in both modes, from a
# node with a long name (the OVH and Robot nodes' names are 48+ bytes): the
# listener must accept each datagram as the size it claims.
long=tuist-tuist-ovh-fleet-gra-runners-cache-86mxj-ztjxp-with-a-longer-suffix
awk "/^LISTENER='/{f=1;next} f&&/^'\$/{f=0} f" "$here/cilium-udp-probe.sh" > "$work/listener.py"
awk "/^SENDER='/{f=1;next} f&&/^'\$/{f=0} f" "$here/cilium-udp-probe.sh" > "$work/sender.py"
for mode in wg-port full-size; do
  port=$((47000 + RANDOM % 1000))
  python3 -u "$work/listener.py" "$port" > "$work/heard-$mode.txt" 2>&1 &
  pid=$!
  sleep 1
  # "dead" cannot be connected to; the sender must still reach the peer after it.
  python3 "$work/sender.py" "$long" "$port" "$mode" "$long 127.0.0.1" "dead 256.0.0.1" "peer 127.0.0.1" > "$work/sent-$mode.txt" 2>&1 || true
  sleep 1
  kill "$pid" 2>/dev/null || true
  if grep -qx "HEARD $long" "$work/heard-$mode.txt"; then
    echo "ok   $mode datagram from a long node name is accepted"
  else
    echo "FAIL $mode datagram from a long node name is accepted:"; cat "$work/heard-$mode.txt"
    fail=1
  fi
  if grep -q "^SENDFAIL dead 256.0.0.1 " "$work/sent-$mode.txt"; then
    echo "ok   $mode unreachable peer is reported, not fatal"
  else
    echo "FAIL $mode unreachable peer is reported, not fatal:"; cat "$work/sent-$mode.txt"
    fail=1
  fi
  want=0; [ "$mode" = wg-port ] && want=1
  if [ "$(grep -c '^VXLANSRC peer 127\.0\.0\.1 \(conntrack\|route\)$' "$work/sent-$mode.txt")" = "$want" ]; then
    echo "ok   $mode reports the tunnel's source only in wg-port"
  else
    echo "FAIL $mode reports the tunnel's source only in wg-port:"; cat "$work/sent-$mode.txt"
    fail=1
  fi
done

exit "$fail"
