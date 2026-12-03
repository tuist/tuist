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

exit "$fail"
