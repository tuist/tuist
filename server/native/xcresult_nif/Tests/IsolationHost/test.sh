#!/bin/bash
# Proves that a worker taken over by a malicious bundle stays in its job's directory. Needs root,
# as the processor has, and creates hidden accounts, so run it on a machine that is thrown away.
set -euo pipefail

PACKAGE_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
sudo -n true || { echo "needs passwordless sudo" >&2; exit 1; }

# Not under TMPDIR: that folder is private to one account, and the isolated ones could not enter it.
ROOT="$(sudo mktemp -d /private/var/tmp/tuist-isolation.XXXXXX)"
trap 'sudo rm -rf "$ROOT"' EXIT
sudo chmod 0755 "$ROOT"
sudo mkdir -m 0755 "$ROOT/bin" "$ROOT/job" "$ROOT/other"
PROBE="$ROOT/bin/probe"

swiftc -parse-as-library \
    "$PACKAGE_DIR/Sources/XCResultWorker/Isolation.swift" \
    "$PACKAGE_DIR/Tests/IsolationHost/Probe.swift" \
    -o "${TMPDIR:-/tmp}/tuist-isolation-probe"
sudo install -m 0755 "${TMPDIR:-/tmp}/tuist-isolation-probe" "$PROBE"

# Readable by everyone, so that only the sandbox stands between the attack and both files.
echo "secret" | sudo tee "$ROOT/secret" "$ROOT/other/file" >/dev/null
sudo chmod 0644 "$ROOT/secret" "$ROOT/other/file"

failures=0
expect() { # name, expected, output
    local actual
    actual="$(sed -n "s/^$1=//p" <<<"$3")"
    if [ "$actual" = "$2" ]; then echo "ok    $1=$actual"; else echo "FAIL  $1: expected '$2', got '$actual'"; failures=$((failures + 1)); fi
}

# Runs a job and prints what the isolated command printed.
isolated() { # job, seconds, command...
    local job="$1" status=0
    sudo DECOY_VARIABLE=decoy "$PROBE" isolate "$@" || status=$?
    sudo cat "$job/xcresult-worker.log"
    echo "status=$status"
}
survivors() { echo "survivors=$(pgrep -f "$PROBE" | wc -l | tr -d ' ')"; }

echo "== escape attempts"
output="$(isolated "$ROOT/job" 60 attack "$ROOT/job" "$ROOT/secret" "$ROOT/other" "$ROOT/outside")"
expect status 0 "$output"
expect uid 480 "$output"
expect write_job true "$output"
# CoreFoundation sets the last one itself, in every process that uses it.
expect environment "CFFIXED_USER_HOME,DEVELOPER_DIR,HOME,LANG,PATH,TMPDIR,__CF_USER_TEXT_ENCODING" "$output"
expect open_descriptors 0 "$output"
for attempt in regain_root in_admin_or_wheel read_secret read_secret_through_data_volume read_other_job read_accounts \
    write_outside hardlink_secret run_sudo run_su run_shell run_curl connect_local connect_internet signal_parent_root; do
    expect "$attempt" false "$output"
done

echo "== the job's directory belongs to the caller afterwards"
expect owner root "owner=$(sudo stat -f %Su "$ROOT/job/written")"
output="$(isolated "$ROOT/job" 60 poison "$ROOT/job")"
expect poisoned true "$output"
expect moved_job false "$output"
expect nested "true
true" "$output"
expect status 0 "$output"
expect links 0 "links=$(sudo find "$ROOT/job" -type l | wc -l | tr -d ' ')"
expect immutable kept "immutable=$(sudo cat "$ROOT/job/immutable")"
expect setuid -rw------- "setuid=$(sudo stat -f %Sp "$ROOT/job/setuid")"
expect deletable true "deletable=$(sudo rm -rf "$ROOT/job" && echo true)"
sudo mkdir -m 0755 "$ROOT/job"

echo "== nothing of it reaches the account's next job"
output="$(isolated "$ROOT/job" 60 poisoned)"
expect uid 480 "$output"
expect found_note false "$output"
expect widened false "$output"
expect temporary_writable true "$output"

echo "== a supervisor killed while it empties the account's folders leaves the account usable"
sudo "$PROBE" isolate "$ROOT/job" 120 fill & supervisor=$!
until sudo grep -q filled=true "$ROOT/job/xcresult-worker.log" 2>/dev/null; do sleep 0.05; done
sleep 0.3
sudo pkill -KILL -f "^$PROBE isolate"
wait "$supervisor" || true
sudo rm -rf "$ROOT/job" && sudo mkdir -m 0755 "$ROOT/job"
output="$(isolated "$ROOT/job" 60 poisoned)"
expect uid 480 "$output"
expect temporary_writable true "$output"

echo "== nothing outlives the job"
output="$(isolated "$ROOT/job" 60 linger "$ROOT/job")"
expect left_behind true "$output"
expect survivors 0 "$(survivors)"
output="$(isolated "$ROOT/job" 3 multiply)"
expect status 124 "$output"
expect survivors 0 "$(survivors)"
sudo "$PROBE" isolate "$ROOT/job" 60 multiply & supervisor=$!
sleep 2
sudo pkill -TERM -f "^$PROBE isolate"
wait "$supervisor" || true
expect survivors 0 "$(survivors)"
output="$(isolated "$ROOT/job" 60 poisoned)"
expect uid 480 "$output"

echo "== jobs running at once get accounts of their own"
sudo mkdir -m 0755 "$ROOT/a" "$ROOT/b"
isolated "$ROOT/a" 60 hold >"${TMPDIR:-/tmp}/hold-a" & first=$!
isolated "$ROOT/b" 60 hold >"${TMPDIR:-/tmp}/hold-b" & second=$!
wait "$first" "$second"
accounts="$(grep -h account= "${TMPDIR:-/tmp}/hold-a" "${TMPDIR:-/tmp}/hold-b" | sort -u | tr '\n' ' ')"
expect accounts "account=480 account=481 " "accounts=$accounts"

[ "$failures" = 0 ] || { echo "$failures checks failed" >&2; exit 1; }
echo "all checks passed"
