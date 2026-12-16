#!/usr/bin/env bash
# Tests cilium-health-pairs.sh against a fake `kubectl`: no cluster needed.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

# The fake lists the agents in pods.txt ("<pod> <node>" lines) and answers
# `exec <pod> ... cilium-health status` with health-<pod>.json. A missing file
# fails the exec; a file named hang-<pod> makes it sleep instead.
cat > "$work/bin/kubectl" <<'EOF'
#!/usr/bin/env bash
dir="$FAKE_KUBECTL_DIR"
case " $* " in
  *" get pod "*) cat "$dir/pods.txt" ;;
  *" exec "*)
    pod="$(echo "$*" | sed -E 's/.* exec ([^ ]+) .*/\1/')"
    if [ -e "$dir/hang-$pod" ]; then sleep 30; fi
    cat "$dir/health-$pod.json" 2>/dev/null || exit 1 ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$work/bin/kubectl"

probe() { # <status or ""> <lastProbed>
  if [ -n "$1" ]; then
    echo "{\"status\":\"$1\",\"lastProbed\":\"$2\"}"
  else
    echo "{\"lastProbed\":\"$2\"}"
  fi
}
peer() { # <name> <http status> <icmp status> <lastProbed>
  echo "{\"name\":\"$1\",\"health-endpoint\":{\"primary-address\":{\"http\":$(probe "$2" "$4"),\"icmp\":$(probe "$3" "$4"),\"ip\":\"10.0.0.1\"}}}"
}

fail=0
check() { # <name> <expected output>
  local got
  got="$(PATH="$work/bin:$PATH" FAKE_KUBECTL_DIR="$work" EXEC_TIMEOUT=2 \
    PROBED_AFTER="${PROBED_AFTER:-}" bash "$here/cilium-health-pairs.sh")"
  if [ "$got" = "$2" ]; then
    echo "ok - $1"
  else
    echo "not ok - $1"
    echo "  got:  $(echo "$got" | tr '\n' '|')"
    echo "  want: $(echo "$2" | tr '\n' '|')"
    fail=1
  fi
}
reset() { rm -f "$work"/*.txt "$work"/*.json "$work"/hang-*; }

T=2026-12-03T10:00:00Z

reset
printf 'p1 a\np2 b\n' > "$work/pods.txt"
echo "{\"nodes\":[$(peer a "" "" $T),$(peer b "" "" $T)]}" > "$work/health-p1.json"
echo "{\"nodes\":[$(peer b "" "" $T),$(peer a "" "" $T)]}" > "$work/health-p2.json"
check "healthy cluster prints nothing" ""

echo "{\"nodes\":[$(peer a "" "" $T),$(peer b "connection refused" "" $T)]}" > "$work/health-p1.json"
check "a failing HTTP probe is reported" "a -> b"

echo "{\"nodes\":[$(peer a "" "" $T),$(peer b "" "timeout" $T)]}" > "$work/health-p1.json"
check "a failing ICMP probe is reported" "a -> b"

echo '{"nodes":null}' > "$work/health-p1.json"
check "a just-started agent with null nodes is unknown, not a crash" "a -> ?"

echo '{}' > "$work/health-p1.json"
check "an agent with no nodes field is unknown" "a -> ?"

echo 'not json' > "$work/health-p1.json"
check "unparseable output is unknown, not a crash" "a -> ?"

rm "$work/health-p1.json"
check "a failing exec is unknown" "a -> ?"

echo "{\"nodes\":[$(peer a "" "" $T),$(peer b "" "" $T)]}" > "$work/health-p1.json"
touch "$work/hang-p1"
check "a hung exec times out as unknown" "a -> ?"
rm "$work/hang-p1"

echo "{\"nodes\":[$(peer a "" "" $T),{\"name\":\"b\",\"health-endpoint\":{\"primary-address\":null}}]}" > "$work/health-p1.json"
check "a peer with no result yet is pending" "a -> b pending"

echo "{\"nodes\":[$(peer a "" "" $T),$(peer b "" "" 2026-12-03T09:59:59Z)]}" > "$work/health-p1.json"
PROBED_AFTER=2026-12-03T10:00:00 check "a result older than PROBED_AFTER is pending" "a -> b pending"

echo "{\"nodes\":[$(peer a "" "" $T),$(peer b "" "" 2026-12-03T10:00:05.123Z)]}" > "$work/health-p1.json"
PROBED_AFTER=2026-12-03T10:00:00 check "a result newer than PROBED_AFTER passes" ""

echo "{\"nodes\":[$(peer a "" "" $T),$(peer b "timeout" "" 2026-12-03T09:00:00Z)]}" > "$work/health-p1.json"
PROBED_AFTER=2026-12-03T10:00:00 check "a stale failure is still a failure" "a -> b"

printf 'p1 a\np2 b\np3 c\n' > "$work/pods.txt"
echo "{\"nodes\":[$(peer c "" "" $T),$(peer a "timeout" "" $T),$(peer b "timeout" "" $T)]}" > "$work/health-p3.json"
echo "{\"nodes\":[$(peer a "" "" $T),$(peer b "" "" $T),$(peer c "timeout" "" $T)]}" > "$work/health-p1.json"
check "output is sorted across agents" "$(printf 'a -> c\nc -> a\nc -> b')"

exit "$fail"
