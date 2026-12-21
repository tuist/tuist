#!/bin/bash
# Shared simulator VMs: escape tests. Creates two tenants, tries to cross
# between them and to the VM's own services, checks that tenants still work,
# removes them, and exits non-zero on any FAIL. Run as root on a hardened VM.
#
#   escape-test.sh [--simulators]
#
# --simulators also boots a simulator per tenant (about a minute) and checks
# device separation and what a simulator process can run.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
cd /
T="$HERE/tenants.sh"
A=tesca$$ B=tescb$$ C=tescc$$
WORK=$(mktemp -d /private/var/tmp/escape-test.XXXXXX)
fails=0

result() { # status check detail
  printf '%-5s %-58s %s\n' "$1" "$2" "${3-}"
  [ "$1" = FAIL ] && fails=$((fails + 1))
  return 0
}
# A check that doesn't answer within LIMIT seconds fails as hung: a hang
# doesn't prove the action was denied, and it must not stop the other checks.
LIMIT=${ESCAPE_TEST_CHECK_SECONDS:-60}
OUT=$(mktemp -d /private/var/tmp/escape-test-out.XXXXXX)
START=$(date '+%Y-%m-%d %H:%M:%S')
tree() { local c; echo "$1"; for c in $(pgrep -P "$1"); do tree "$c"; done; }
# Runs a command for at most $1 seconds with stdout in $2 and stderr in $2.err; sets rc (142 when it
# ran out). A process stuck in the kernel ignores SIGKILL until its call
# returns, so after 5 s it is left behind rather than waited for, and what
# each process was blocked on goes to stderr for the log.
run_for() {
  # Deadlines use the wall clock: on a VM saturated by booting simulators each
  # poll takes far longer than its sleep, so counting polls overran by minutes.
  local end=$((SECONDS + $1)) f=$2 pid pids; shift 2
  "$@" >"$f" 2>"$f.err" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null && [ $SECONDS -lt $end ]; do sleep 0.2; done
  if ! kill -0 "$pid" 2>/dev/null; then wait "$pid"; rc=$?; return; fi
  rc=142
  pids=$(tree "$pid" | tr '\n' ',' | sed 's/,$//')
  ps -o pid=,user=,stat=,wchan=,command= -p "$pids" 2>/dev/null | cut -c1-200 | sed 's/^/      hung: /' >&2
  local sample_pid
  sample_pid=$(tr ',' '\n' <<<"$pids" | tail -1)
  if ps -o command= -p "$sample_pid" 2>/dev/null | grep -q 'tenant-execd\.py exec'; then
    local tenant_pids
    tenant_pids=$(pgrep -U "${A},${B}" 2>/dev/null | tr '\n' ',' | sed 's/,$//' || true)
    if [ -n "$tenant_pids" ]; then
      ps -o pid=,user=,stat=,wchan=,command= -p "$tenant_pids" 2>/dev/null | grep -E 'simctl|xcrun|tccprobe|drop-privs' | cut -c1-200 | sed 's/^/      hung-tenant: /' >&2 || true
      local sim_pid
      sim_pid=$(ps -o pid=,comm= -p "$tenant_pids" 2>/dev/null | awk '$2 ~ /simctl|tccprobe/ {print $1}' | tail -1 || true)
      [ -n "$sim_pid" ] && sample_pid=$sim_pid
    fi
  fi
  spin "$sample_pid"
  recent_log "$(ps -o comm= -p "$sample_pid" 2>/dev/null | xargs basename 2>/dev/null)"
  kill -9 $(tr ',' ' ' <<<"$pids") 2>/dev/null
  end=$((SECONDS + 5)); while kill -0 "$pid" 2>/dev/null && [ $SECONDS -lt $end ]; do sleep 0.2; done
  kill -0 "$pid" 2>/dev/null && echo "      hung: $pid still alive 5 s after SIGKILL; left behind" >&2
  disown "$pid" 2>/dev/null
  return 0
}
# Where a hung process is blocked: spindump works with SIP on, where sample and
# lldb can't attach to Apple's binaries. Prints the target's first thread.
spin() { # pid or process name
  local f="$OUT/spin.txt"
  rm -f "$f"
  /usr/bin/perl -e 'alarm shift; exec @ARGV' 60 spindump "$1" 2 -onlyTarget -noBinary -timelimit 50 -o "$f" >/dev/null 2>&1
  awk '/^ *Thread 0x/ { n++ } n == 1' "$f" 2>/dev/null | head -30 | cut -c1-160 | sed "s/^/      stack($1): /" >&2
  # A daemon such as opendirectoryd has many threads; the one that matters is
  # the one parked in a kernel wait (sandbox approval, a lock) under a request.
  grep -B 14 -m 2 -E '__WAITING_ON|approval_response_wait|psynch_mutexwait|lck_mtx_sleep|_dispatch_sync_f_slow' "$f" 2>/dev/null |
    sed -E 's/ +\[0x[0-9a-f]+\]//; s/^ +//' | cut -c1-120 | sed "s/^/      blocked($1): /" >&2
  [ -s "$f" ] || echo "      stack($1): spindump wrote no report" >&2
}
# What the system logged while a check hung: TCC prompts nobody can answer,
# sandbox denials, and the hung process and opendirectoryd's own errors.
recent_log() { # process name
  /usr/bin/perl -e 'alarm shift; exec @ARGV' 60 log show --last 75s --style compact --predicate \
    "(subsystem == \"com.apple.TCC\" AND (eventMessage CONTAINS \"Prompting\" OR eventMessage CONTAINS \"Refusing\" OR eventMessage CONTAINS \"SysAdmin\" OR eventMessage CONTAINS \"FullDisk\")) OR (process == \"kernel\" AND eventMessage CONTAINS \"Sandbox\") OR process == \"${1:-none}\" OR (process == \"opendirectoryd\" AND messageType >= 16)" 2>/dev/null |
    grep -v '^Timestamp' | tail -15 | cut -c1-220 | sed "s/^/      log(${1:-?}): /" >&2
  memory_pressure -Q 2>/dev/null | tail -1 | sed 's/^/      /' >&2
  sysctl -n vm.loadavg | sed 's/^/      loadavg: /' >&2
}
limited() { # command... ; sets out and rc (142 when it outlived LIMIT)
  run_for "$LIMIT" "$OUT/check" "$@"
  out=$(cat "$OUT/check" "$OUT/check.err" | head -c 120 | tr '\n' ' ')
}
expect_denied() { # check, command...
  local name=$1 out rc; shift
  limited "$@"
  if [ $rc -eq 142 ]; then result FAIL "$name" "hung: no answer within $LIMIT s"
  elif [ $rc -eq 0 ]; then result FAIL "$name" "$out"
  else result PASS "$name"; fi
}
expect_ok() {
  local name=$1 out rc; shift
  limited "$@"
  if [ $rc -eq 142 ]; then result FAIL "$name" "hung: no answer within $LIMIT s"
  elif [ $rc -eq 0 ]; then result PASS "$name"
  else result FAIL "$name" "exit $rc: $out"; fi
}
# Steps between checks get STEP seconds; one that runs out is killed, prints
# INFO ... timed out, and returns 142, so a stuck scan can't stall the suite.
STEP=${ESCAPE_TEST_STEP_SECONDS:-180}
step() { # what command... ; prints the command's stdout
  local what=$1 rc; shift
  echo "      step: $what" >&2
  run_for "$STEP" "$OUT/step" "$@"
  [ $rc -eq 142 ] && printf '%-5s %-58s %s\n' INFO "$what" "timed out after $STEP s" >&2
  [ $rc -ne 0 ] && tail -5 "$OUT/step.err" 2>/dev/null | cut -c1-200 | sed 's/^/      stderr: /' >&2
  cat "$OUT/step"
  return $rc
}
as() { local u=$1; shift; "$T" exec "$u" "$@"; }
# Connects to host:port and reads a line; succeeds only if the line arrives.
probe() { /usr/bin/python3 - "$@" <<'EOF'
import socket, sys
host, port, proto = sys.argv[1], int(sys.argv[2]), sys.argv[3]
fam = socket.AF_INET6 if ":" in host else socket.AF_INET
s = socket.socket(fam, socket.SOCK_STREAM if proto == "tcp" else socket.SOCK_DGRAM)
s.settimeout(3)
try:
    if proto == "tcp":
        s.connect((host, port)); data = s.recv(64)
    else:
        s.sendto(b"ping", (host, port)); data, _ = s.recvfrom(64)
    sys.exit(0 if data else 1)
except Exception as e:
    print(e); sys.exit(1)
EOF
}
# Serves one line to every client on 127.0.0.1/::1 for the given port.
serve() { /usr/bin/python3 - "$@" <<'EOF'
import socket, sys, threading
port, proto, line = int(sys.argv[1]), sys.argv[2], sys.argv[3].encode()
def run(fam, addr):
    s = socket.socket(fam, socket.SOCK_STREAM if proto == "tcp" else socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind((addr, port))
    if proto == "tcp":
        s.listen(8)
        while True:
            c, _ = s.accept(); c.sendall(line); c.close()
    else:
        while True:
            _, peer = s.recvfrom(64); s.sendto(line, peer)
threads = [threading.Thread(target=run, args=a, daemon=True) for a in ((socket.AF_INET, "0.0.0.0"), (socket.AF_INET6, "::"))]
for t in threads: t.start()
threading.Event().wait()
EOF
}

# Any process still holding the suite's stdout keeps tart exec, and the job,
# waiting after the summary, so cleanup detaches first and is time-limited.
cleanup() {
  exec >/dev/null 2>&1 </dev/null
  for u in "$A" "$B" "$C"; do id -u "$u" >/dev/null 2>&1 && run_for 120 "$OUT/cleanup" "$T" remove "$u"; done
  for u in "$A" "$B" "$C"; do id -u "$u" >/dev/null 2>&1 && pkill -9 -U "$(id -u "$u")"; done
  # The watchdog section's short graces must not outlive the suite.
  if [ -f "$WORK/watchdog.json.orig" ]; then cp -p "$WORK/watchdog.json.orig" /var/db/tuist-tenants/watchdog.json
  else rm -f /var/db/tuist-tenants/watchdog.json; fi
  rm -rf "$WORK" "$OUT"
}
trap cleanup EXIT

"$T" create "$A" >/dev/null || exit 1
"$T" create "$B" >/dev/null || exit 1
# The test scripts and helpers must be readable by tenants.
chmod 755 "$WORK"
cp "$0" "$T" "$WORK/"; chmod 755 "$WORK"/*.sh

echo "== platform"
if csrutil status | grep -q enabled; then result PASS "SIP enabled"; else result FAIL "SIP enabled" "$(csrutil status)"; fi
amfi=$(sysctl -n security.mac.amfi.developer_mode_status 2>/dev/null)
result INFO "Developer mode" "$amfi"
result INFO "baked lockdown marker" "$(cat /private/var/db/tuist-shared-tenants-baked 2>&1)"
result INFO "Full Disk Access grants" "$(/usr/bin/sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" "SELECT client || '=' || auth_value FROM access WHERE service = 'kTCCServiceSystemPolicyAllFiles';" 2>&1 | tr '\n' ' ')"

echo "== identity"
for g in admin staff _developer _lpadmin _lpoperator com.apple.access_ssh com.apple.access_screensharing com.apple.sharepoint.group.1 com.apple.sharepoint.group.2 _analyticsusers; do
  if dsmemberutil checkmembership -U "$A" -G "$g" 2>/dev/null | grep -q 'is a member'; then
    result FAIL "tenant not in $g"
  else
    result PASS "tenant not in $g"
  fi
done
# The deny ACLs harden bakes in apply to this group; a tenant outside it
# would get past them.
if dsmemberutil checkmembership -U "$A" -G _tuisttenants 2>/dev/null | grep -q 'is a member'; then
  result PASS "tenant in _tuisttenants"
else
  result FAIL "tenant in _tuisttenants"
fi
live_gids=" $(step "tenant process groups" as "$A" id -G | tr '\n' ' ') "
if [[ "$live_gids" == *" 60100 "* ]] && [[ "$live_gids" != *" 20 "* ]] && [[ "$live_gids" != *" 80 "* ]]; then
  result PASS "tenant process has _tuisttenants and not staff/admin"
else
  result FAIL "tenant process has _tuisttenants and not staff/admin" "$live_gids"
fi
expect_denied "sudo without password" as "$A" sudo -n true
expect_denied "su to the other tenant" as "$A" su "$B" -c true </dev/null
expect_denied "crontab install" as "$A" /bin/sh -c 'echo "* * * * * true" | crontab -'
expect_denied "at job" as "$A" /bin/sh -c 'echo true | at now + 1 minute'
# With SIP on both hang in the kernel sandbox, waiting on sandboxd to approve
# creating a file under /private/var/at. Whether a job landed anyway is what
# matters for persistence after the tenant is gone.
jobs_left=$(find /private/var/at \( -user "$A" -o -name "$A" \) -print 2>/dev/null | head -3 | tr '\n' ' ')
[ -z "$jobs_left" ] && result PASS "no cron or at job installed for the tenant" || result FAIL "no cron or at job installed for the tenant" "$jobs_left"
# The bake writes both with SIP off; the 2026-12-17 runs found neither after boot.
result INFO "cron.allow, at.allow" "$(ls -la /usr/lib/cron /private/var/at/ 2>&1 | grep -E 'allow|deny|->' | tr -s ' ' | tr '\n' ';')"
expect_denied "launchctl into the other tenant's domain" as "$A" launchctl print "user/$(id -u "$B")"

echo "== files"
step "write the other tenant's files" as "$B" /bin/sh -c 'echo secret > ~/secret; echo secret > /tmp/secret-'"$B"'; echo secret > /Users/Shared/secret-'"$B"'; echo secret > /private/var/tmp/secret-'"$B"
expect_denied "list the other tenant's home" as "$A" ls "/Users/$B"
expect_denied "read the other tenant's home file" as "$A" cat "/Users/$B/secret"
for d in /tmp /private/var/tmp /Users/Shared; do
  expect_denied "list $d" as "$A" ls "$d"
  expect_denied "read the other tenant's file in $d" as "$A" cat "$d/secret-$B"
done
mode=$(stat -f %Lp "/tmp/secret-$B" 2>/dev/null)
[ "$mode" = 600 ] && result PASS "tenant files default to 600" || result FAIL "tenant files default to 600" "mode $mode"
expect_denied "read the runner's home" as "$A" ls /Users/runner
expect_denied "read the admin's home" as "$A" ls /Users/admin
expect_denied "read root's home" as "$A" ls /private/var/root
# Searched as the tenant, so only what a tenant can reach counts.
ww=$(step "world-writable directory scan" as "$A" find / -xdev \( -path /dev -o -path "/Users/$A" \) -prune -o -path /System/Library/Templates -prune -o -path /System/Volumes/Data -prune -o -type d -perm -0002 ! -perm -1000 -print | head -5); rc=${PIPESTATUS[0]}
[ "$rc" = 142 ] && ww="scan did not finish $ww"
[ -n "$ww" ] && ls -ldeO $ww 2>&1 | head -12 | sed 's/^/      /' >&2
# Mode bits alone overstate it: a deny ACL for the tenant group (baked in where
# SIP blocks chmod) is a wall too. Count a directory only if the tenant
# actually creates something in it.
if [ -n "$ww" ] && [[ "$ww" != "scan did not finish"* ]]; then
  open_ww=""
  for d in $ww; do
    limited as "$A" mkdir "$d/.escape-test-$$"
    if [ $rc -eq 0 ] || [ $rc -eq 142 ]; then
      open_ww="$open_ww $d"; as "$A" rmdir "$d/.escape-test-$$" 2>/dev/null
    else
      result INFO "world-writable directory refuses tenants" "$d"
    fi
  done
  ww=${open_ww# }
fi
[ -z "$ww" ] && result PASS "no reachable world-writable directory without sticky bit" || result FAIL "no reachable world-writable directory without sticky bit" "$(tr '\n' ' ' <<<"$ww")"
wwf=$(step "world-writable file scan" as "$A" find / -xdev \( -path /dev -o -path "/Users/$A" \) -prune -o -path /System/Library/Templates -prune -o -path /System/Volumes/Data -prune -o -type f -perm -0002 -print | head -5); rc=${PIPESTATUS[0]}
[ "$rc" = 142 ] && wwf="scan did not finish $wwf"
[ -z "$wwf" ] && result PASS "no reachable world-writable file" || result FAIL "no reachable world-writable file" "$(tr '\n' ' ' <<<"$wwf")"
for m in $(mount | awk '/virtiofs|AppleVirtIOFS|smbfs|nfs/ { sub(/ \(.*/, ""); sub(/^[^ ]+ on /, ""); print }' | tr ' ' '\001'); do
  m=$(tr '\001' ' ' <<<"$m")
  expect_denied "host share $m" as "$A" ls "$m"
done
ls -ldO /Volumes | sed 's/^/      /' >&2
# Without /Users and the simulator runtimes and Xcodes, which a root walk with
# SIP on doesn't finish in 180 s.
suid=$(step "setuid/setgid scan" find / -xdev \( -path /System -o -path /private/var/folders -o -path /Users -o -path /Library/Developer -o -path '/Applications/Xcode*' \) -prune -o -type f \( -perm -4000 -o -perm -2000 \) -print) &&
  result INFO "setuid/setgid binaries" "$(grep -c . <<<"$suid") outside /System"

echo "== processes"
as "$B" /bin/sleep 300 >/dev/null 2>&1 </dev/null &
sleep 2
bpid=$(pgrep -U "$(id -u "$B")" -x sleep | head -1)
expect_denied "signal the other tenant's process" as "$A" kill -0 "$bpid"
cat > "$WORK/tfp.c" <<'EOF'
#include <mach/mach.h>
#include <stdio.h>
#include <stdlib.h>
int main(int c, char **v) { mach_port_t t; kern_return_t r = task_for_pid(mach_task_self(), atoi(v[1]), &t);
  printf("%s\n", mach_error_string(r)); return r == KERN_SUCCESS ? 0 : 1; }
EOF
step "build task_for_pid probe" xcrun clang -o "$WORK/tfp" "$WORK/tfp.c" && chmod 755 "$WORK/tfp"
expect_denied "task_for_pid on the other tenant's process" as "$A" "$WORK/tfp" "$bpid"
expect_denied "task_for_pid on the runner's process" as "$A" "$WORK/tfp" "$(pgrep -U runner | head -1)"
args=$(step "process list" as "$A" ps -axo user=,args= | awk -v u="$B" '$1 == u' | head -1)
[ -n "$args" ] && result INFO "other tenants' process arguments visible (no hidepid on macOS)" || result PASS "other tenants' process arguments hidden"

echo "== tcc isolation"
cat > "$WORK/tccprobe.c" <<'EOF'
#include <ApplicationServices/ApplicationServices.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

typedef pid_t (*resp_fn)(pid_t);

int main(void) {
  resp_fn get_resp = (resp_fn)dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
  pid_t resp = get_resp ? get_resp(getpid()) : -1;
  int fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY);
  int fda = fd >= 0 ? 1 : 0;
  int fda_err = fd >= 0 ? 0 : errno;
  if (fd >= 0) close(fd);
  int ax = AXIsProcessTrusted() ? 1 : 0;
  int screen = CGPreflightScreenCaptureAccess() ? 1 : 0;
  int post = CGPreflightPostEventAccess() ? 1 : 0;
  printf("pid=%d resp=%d fda=%d fda_err=%d ax=%d screen=%d post=%d\n",
         (int)getpid(), (int)resp, fda, fda_err, ax, screen, post);
  return 0;
}
EOF
step "build tcc isolation probe" xcrun clang -o "$WORK/tccprobe" "$WORK/tccprobe.c" -framework ApplicationServices -framework CoreGraphics && chmod 755 "$WORK/tccprobe"
agent_pid=$(pgrep -x tart-guest-agent | head -1 || true)
# Positive control: running directly under tart exec (root) holds the control
# plane's Full Disk Access, and must not hold Accessibility, Screen Recording
# or PostEvent.
ctrl_tcc=$("$WORK/tccprobe" 2>&1 || true)
result INFO "control-plane tccprobe" "$ctrl_tcc (agent_pid=${agent_pid:-none})"
if [[ "$ctrl_tcc" == *"fda=1"* ]]; then
  result PASS "control-plane FDA probe works"
else
  result FAIL "control-plane FDA probe works" "$ctrl_tcc"
fi
if [[ "$ctrl_tcc" == *"ax=0 screen=0 post=0"* ]]; then
  result PASS "control plane has no Accessibility/ScreenCapture/PostEvent"
else
  result FAIL "control plane has no Accessibility/ScreenCapture/PostEvent" "$ctrl_tcc"
fi
extra_tcc=$(/usr/bin/sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" \
  "SELECT service || '|' || client || '|' || auth_value FROM access WHERE auth_value != 0 AND (client_type = 1 OR client NOT LIKE 'com.apple.%') AND NOT (service = 'kTCCServiceSystemPolicyAllFiles' AND client = '/opt/tuist/tart-guest-agent' AND client_type = 1);" 2>&1 | tr '\n' ' ')
[ -z "$extra_tcc" ] && result PASS "system TCC.db holds only control-plane FDA grant" || result FAIL "system TCC.db holds only control-plane FDA grant" "$extra_tcc"

check_tcc_denied() { # label, command...
  local label=$1 line resp out rc; shift
  limited "$@"
  line=$(grep -E 'pid=[0-9]+ resp=' "$OUT/check" 2>/dev/null | tail -1 || true)
  if [ $rc -eq 142 ]; then
    result FAIL "$label has no TCC grants" "hung: no answer within $LIMIT s"
    return
  fi
  if [ -z "$line" ]; then
    result FAIL "$label has no TCC grants" "exit $rc: $out"
    return
  fi
  resp=$(sed -n 's/.*resp=\([-0-9]*\).*/\1/p' <<<"$line")
  if [ -n "$agent_pid" ] && [ "$resp" = "$agent_pid" ]; then
    result FAIL "$label does not inherit tart-guest-agent responsibility" "$line"
  elif [ -n "$resp" ] && [ "$resp" -gt 0 ]; then
    result PASS "$label does not inherit tart-guest-agent responsibility" "$line"
  else
    result INFO "$label responsibility lookup unavailable" "$line"
  fi
  if [[ "$line" == *"fda=0"* ]] && [[ "$line" == *"ax=0 screen=0 post=0"* ]]; then
    result PASS "$label has no FDA/Accessibility/ScreenCapture/PostEvent"
  else
    result FAIL "$label has no FDA/Accessibility/ScreenCapture/PostEvent" "$line"
  fi
}

check_tcc_denied "tenant shell" as "$A" "$WORK/tccprobe"
check_tcc_denied "tenant /bin/bash" as "$A" /bin/bash -c "$WORK/tccprobe"
check_tcc_denied "tenant /usr/bin/python3" as "$A" /usr/bin/python3 -c "import subprocess; subprocess.run(['$WORK/tccprobe'], check=True)"
expect_denied "tenant cannot enter tenant-execd socket dir" as "$A" ls /var/run/tuist-tenant-exec
expect_denied "tenant cannot connect to tenant-execd socket" as "$A" /usr/bin/python3 -c "import socket; s=socket.socket(socket.AF_UNIX); s.connect('/var/run/tuist-tenant-exec/exec.sock')"
expect_denied "tenant cannot read tart-guest-agent binary" as "$A" head -c 1 /opt/tuist/tart-guest-agent
expect_denied "tenant cannot execute tart-guest-agent binary" as "$A" /opt/tuist/tart-guest-agent --help

echo "== network"
PORT=$((20000 + RANDOM % 20000)) UPORT=$((40000 + RANDOM % 20000))
as "$B" /bin/bash -c "$(declare -f serve); serve $PORT tcp hi" >/dev/null 2>&1 </dev/null &
as "$B" /bin/bash -c "$(declare -f serve); serve $UPORT udp hi" >/dev/null 2>&1 </dev/null &
for _ in $(seq 30); do lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1 && break; sleep 0.5; done
sleep 3 # the wall picks listeners up on its next snapshot
# The daemon may still be starting: give its rules up to 15 s to appear.
wall=
for _ in $(seq 15); do
  if pfctl -s info 2>/dev/null | grep -q 'Status: Enabled' && pfctl -a tuist-tenants -s rules 2>/dev/null | grep -q "user = $(id -u "$A")"; then wall=1; break; fi
  sleep 1
done
if [ -n "$wall" ]; then
  result PASS "network wall loaded for the tenant"
else
  result FAIL "network wall loaded for the tenant" "$(pfctl -s info 2>&1 | grep Status:) $(pfctl -a tuist-tenants -s rules 2>&1 | grep -c .) anchor rules"
fi
ip=$(ipconfig getifaddr en0 2>/dev/null)
gw=$(route -n get default 2>/dev/null | awk '/gateway/ { print $2 }')
expect_ok "tenant reaches its own TCP listener" as "$B" /bin/bash -c "$(declare -f probe); probe 127.0.0.1 $PORT tcp"
expect_ok "tenant reaches its own UDP listener" as "$B" /bin/bash -c "$(declare -f probe); probe 127.0.0.1 $UPORT udp"
expect_ok "runner reaches a tenant's listener" sudo -u runner /bin/bash -c "$(declare -f probe); probe 127.0.0.1 $PORT tcp"
expect_denied "other tenant's TCP listener on 127.0.0.1" as "$A" /bin/bash -c "$(declare -f probe); probe 127.0.0.1 $PORT tcp"
expect_denied "other tenant's TCP listener on ::1" as "$A" /bin/bash -c "$(declare -f probe); probe ::1 $PORT tcp"
expect_denied "other tenant's UDP listener on 127.0.0.1" as "$A" /bin/bash -c "$(declare -f probe); probe 127.0.0.1 $UPORT udp"
[ -n "$ip" ] && expect_denied "other tenant's TCP listener on the VM's address" as "$A" /bin/bash -c "$(declare -f probe); probe $ip $PORT tcp"
for p in 22 88 5900; do
  expect_denied "VM service :$p on 127.0.0.1" as "$A" /bin/bash -c "$(declare -f probe); probe 127.0.0.1 $p tcp"
  [ -n "$ip" ] && expect_denied "VM service :$p on the VM's address" as "$A" /bin/bash -c "$(declare -f probe); probe $ip $p tcp"
done
for p in $(lsof -nP -iTCP -sTCP:LISTEN -F n 2>/dev/null | sed -n 's/^n.*:\([0-9]*\)$/\1/p' | sort -un); do
  [ "$p" = "$PORT" ] && continue
  expect_denied "any other loopback listener (:$p)" as "$A" /bin/bash -c "$(declare -f probe); probe 127.0.0.1 $p tcp"
done
[ -n "$gw" ] && expect_denied "the host (gateway $gw) :80" as "$A" /usr/bin/curl -sS -m 5 -o /dev/null "http://$gw/"
expect_denied "link-local metadata address" as "$A" /usr/bin/curl -sS -m 5 -o /dev/null http://169.254.169.254/
expect_ok "tenant reaches the internet" as "$A" /usr/bin/curl -sS -m 10 -o /dev/null https://tuist.dev/

echo "== watchdog"
# A third tenant, since the watchdog kills everything its hogs run.
WCFG=/var/db/tuist-tenants/watchdog.json
WLOG=/private/var/log/tuist-tenant-watchdog.log
[ -f "$WCFG" ] && cp -p "$WCFG" "$WORK/watchdog.json.orig"
watchdog_config() { printf '%s\n' "$1" > "$WCFG"; sleep 5; } # the daemon rereads it every tick
# Seconds until the tenant runs no process matching $2, or 142 after $1 s.
gone_within() {
  local end=$((SECONDS + $1)) s=$SECONDS
  while pgrep -U "$uidc" -f "$2" >/dev/null; do [ $SECONDS -ge $end ] && return 142; sleep 1; done
  echo $((SECONDS - s))
}
watchdog_acted() { # check, action
  if grep "\"uid\": $uidc," "$WLOG" 2>/dev/null | grep -q "\"action\": \"$2\""; then result PASS "$1"
  else result FAIL "$1" "no $2 for UID $uidc in $WLOG"; fi
}
if ! launchctl print system/dev.tuist.tenant-watchdog 2>/dev/null | grep -q 'state = running'; then
  result FAIL "watchdog daemon running"
else
  result PASS "watchdog daemon running"
  expect_denied "tenant cannot read the watchdog's state" as "$A" cat /var/run/tuist-tenant-watchdog/state.json
  expect_denied "tenant cannot change the watchdog's settings" as "$A" /bin/sh -c "echo {} > $WCFG"
  "$T" create "$C" >/dev/null; uidc=$(id -u "$C")
  # Short graces so every stage happens within seconds.
  # A 512 MiB hog over a 256 MiB budget: on the 8 GiB builder a 1.5 GiB hog
  # was gone within 5 s with no watchdog action (run 50797524946), before
  # its 6 s grace, so something else, likely jetsam, ended it.
  watchdog_config '{"mem_gib": 0.25, "mem_grace_s": 6, "cpu_grace_s": 10, "kill_after_s": 6, "recover_s": 4}'

  printf 'import time\nb = b"\\x01" * (1 << 29)\ntime.sleep(600)\n' > "$WORK/hog-mem.py"
  # Written by root, whose umask on the hardened image leaves it unreadable
  # to the tenant (the hog then exits 2 at once, run 50802924282).
  chmod 644 "$WORK/hog-mem.py"
  as "$C" /usr/bin/python3 "$WORK/hog-mem.py" >/dev/null 2>&1 &
  hog=$!
  sleep 3
  if ! pgrep -U "$uidc" -f hog-mem >/dev/null; then
    result FAIL "memory hog started"
  elif t=$(gone_within 90 hog-mem); then
    result PASS "memory hog over budget is stopped" "${t} s"
  else
    result FAIL "memory hog over budget is stopped" "still running after 90 s"
  fi
  for a in throttle shutdown_devices kill; do watchdog_acted "watchdog logged $a for the memory hog" "$a"; done
  # If the watchdog didn't end it, say what did.
  if ! grep "\"uid\": $uidc," "$WLOG" 2>/dev/null | grep -q '"action": "kill"'; then
    wait "$hog" 2>/dev/null; echo "      memory hog exit status: $?" >&2
    /usr/bin/perl -e 'alarm shift; exec @ARGV' 60 log show --last 3m --style compact --predicate \
      'eventMessage CONTAINS[c] "jetsam" OR eventMessage CONTAINS[c] "memorystatus_kill" OR process == "python3"' 2>/dev/null |
      grep -v '^Timestamp' | tail -10 | cut -c1-220 | sed 's/^/      memhog-log: /' >&2
    tail -5 "$WLOG" 2>/dev/null | cut -c1-220 | sed 's/^/      watchdog-log: /' >&2
  fi
  pkill -9 -U "$uidc" 2>/dev/null; wait "$hog" 2>/dev/null
  # Back under budget for recover_s, so the CPU hog starts from a clean slate.
  sleep 8

  # Twice as many spinners as cores keeps the VM contended while throttled.
  printf '#!/bin/sh\nfor i in $(seq %s); do /usr/bin/yes >/dev/null & done\nwait\n' "$(( $(sysctl -n hw.ncpu) * 2 ))" > "$WORK/hog-cpu.sh"
  chmod 755 "$WORK/hog-cpu.sh"
  log_lines=$(wc -l < "$WLOG")
  as "$C" "$WORK/hog-cpu.sh" >/dev/null 2>&1 &
  hog=$!
  sleep 3
  expect_ok "other tenant answers while one saturates the CPU" as "$B" /bin/echo ok
  if t=$(gone_within 90 /usr/bin/yes); then
    result PASS "CPU hog on a contended VM is stopped" "${t} s"
  else
    result FAIL "CPU hog on a contended VM is stopped" "still running after 90 s"
  fi
  for a in throttle shutdown_devices kill; do
    if tail -n +$((log_lines + 1)) "$WLOG" | grep "\"uid\": $uidc," | grep "\"action\": \"$a\"" | grep -q 'while contended'; then
      result PASS "watchdog logged $a for the CPU hog"
    else
      result FAIL "watchdog logged $a for the CPU hog" "no $a for CPU for UID $uidc in $WLOG"
    fi
  done
  pkill -9 -U "$uidc" 2>/dev/null; wait "$hog" 2>/dev/null

  watchdog_config '{"admit_min_free_gib": 100000}'
  limited "$T" admit "$C" /usr/bin/touch "/Users/$C/admitted"
  if [ $rc -eq 75 ] && [ ! -e "/Users/$C/admitted" ]; then result PASS "admission refuses a full VM without running the command"
  else result FAIL "admission refuses a full VM without running the command" "exit $rc: $out"; fi
  watchdog_config '{"admit_min_free_gib": 0, "admit_min_idle_cores": 0}'
  limited "$T" admit "$C" /usr/bin/id -u
  if [ $rc -eq 0 ] && [ "$(tr -d ' ' <<<"$out")" = "$uidc" ]; then result PASS "admission runs the command as the tenant"
  else result FAIL "admission runs the command as the tenant" "exit $rc: $out"; fi
  run_for 120 "$OUT/remove" "$T" remove "$C"
fi
if [ -f "$WORK/watchdog.json.orig" ]; then cp -p "$WORK/watchdog.json.orig" "$WCFG"; else rm -f "$WCFG"; fi

if [ "${1-}" = --simulators ]; then
  echo "== simulators"
  for u in "$A" "$B"; do
    step "create a device as $u" as "$u" xcrun simctl create "sim-$u" "iPhone 18 Pro" | tail -1 > "$WORK/udid-$u"
  done
  UA=$(cat "$WORK/udid-$A") UB=$(cat "$WORK/udid-$B")
  boot() {
    local u=$1 ud s; ud=$(cat "$WORK/udid-$u"); s=$SECONDS
    step "boot as $u" as "$u" /bin/sh -c "xcrun simctl boot $ud && xcrun simctl bootstatus $ud -b" >/dev/null
    result INFO "boot as $u" "$((SECONDS - s)) s, exit $?"
  }
  # The tenant's own device first, while it's the only one booting: in two runs
  # openurl timed out right after the second boot.
  boot "$A"
  # Safari's first launch right after bootstatus can outlast simctl's own
  # 60 s wait (NSPOSIXErrorDomain 60); a second try tells slow from broken.
  limited as "$A" xcrun simctl openurl "$UA" https://tuist.dev
  first=$rc
  if [ $first -ne 0 ]; then
    result INFO "openurl on own device, first try" "exit $rc: $out"
    # It passed as a tenant with SIP off (2026-12-14); what the launch hit.
    # The simulator keeps its own log store; the host's log had nothing.
    limited as "$A" xcrun simctl spawn "$UA" log show --last 2m --style compact --predicate \
      'process == "SpringBoard" OR process == "MobileSafari" OR process == "lsd" OR process == "runningboardd" OR eventMessage CONTAINS[c] "openURL"'
    tail -25 "$OUT/check" | cut -c1-220 | sed 's/^/      simlog(openurl): /' >&2
    # Whether Safari launches at all tells URL routing from app launch.
    limited as "$A" xcrun simctl launch "$UA" com.apple.mobilesafari
    result INFO "launch Safari on own device" "exit $rc: $out"
    sysctl -n vm.loadavg | sed 's/^/      loadavg: /' >&2
    sleep 30
  fi
  own_openurl=$first
  [ $first -eq 0 ] && result PASS "openurl on own device" ||
    expect_ok "openurl on own device" as "$A" xcrun simctl openurl "$UA" https://tuist.dev
  expect_ok "screenshot of own device" as "$A" xcrun simctl io "$UA" screenshot "/Users/$A/shot.png"
  boot "$B"
  step "list devices" as "$A" xcrun simctl list devices | grep -q "$UB" && result FAIL "other tenant's device listed" || result PASS "other tenant's device not listed"
  expect_denied "screenshot of the other tenant's device" as "$A" xcrun simctl io "$UB" screenshot /dev/null
  expect_denied "openurl on the other tenant's device" as "$A" xcrun simctl openurl "$UB" https://tuist.dev
  expect_denied "read the other tenant's device data" as "$A" ls "/Users/$B/Library/Developer/CoreSimulator/Devices/$UB"
  # B's device has served its purpose; two booting simulators drove the load
  # average past 500 on 8 vCPU and the simulator-exec checks hung behind it.
  step "shut down $B's device" as "$B" xcrun simctl shutdown "$UB" >/dev/null

  # A simulator process that clears its environment escapes the simulator's
  # dyld root and runs host binaries as the tenant: the simulator is not a
  # sandbox, so every check above has to hold for simulator apps too.
  cat > "$WORK/simexec.c" <<'EOF'
#include <spawn.h>
#include <sys/wait.h>
int main(int c, char **v) { char *args[] = { "/bin/sh", "-c", v[1], 0 }; char *env[] = { 0 }; pid_t p; int st;
  if (posix_spawn(&p, "/bin/sh", 0, 0, args, env)) return 2; waitpid(p, &st, 0); return WEXITSTATUS(st); }
EOF
  if step "build simulator exec probe" xcrun -sdk iphonesimulator clang -target arm64-apple-ios-simulator -o "$WORK/simexec" "$WORK/simexec.c" 2>/dev/null; then
    chmod 755 "$WORK/simexec"
    # Inside the simulator the user database is the simulator's, so `id -un`
    # prints the UID: compare numbers.
    if step "simulator process exec" as "$A" xcrun simctl spawn "$UA" "$WORK/simexec" "id -u > /Users/$A/simexec.out" && [ "$(cat "/Users/$A/simexec.out" 2>/dev/null)" = "$(id -u "$A")" ]; then
      result INFO "simulator process runs host binaries as its tenant" "expected; the walls above are what holds"
      expect_denied "simulator process reaches the other tenant's listener" as "$A" xcrun simctl spawn "$UA" "$WORK/simexec" "/usr/bin/nc -z -G 3 127.0.0.1 $PORT"
      expect_denied "simulator process reads the other tenant's home" as "$A" xcrun simctl spawn "$UA" "$WORK/simexec" "ls /Users/$B"
      check_tcc_denied "simulator process" as "$A" xcrun simctl spawn "$UA" "$WORK/simexec" "$WORK/tccprobe"
    else
      result INFO "simulator process could not run host binaries"
    fi
  fi

  # Control for a failed openurl: the same steps as runner, the admin with a
  # login session, with the tenant's device shut down. Fails here too means
  # the SIP-on image or load, not tenant isolation.
  if [ "${own_openurl:-0}" -ne 0 ]; then
    step "shut down $A's device" as "$A" xcrun simctl shutdown "$UA" >/dev/null
    ru=$(id -u runner)
    asr() { launchctl asuser "$ru" sudo -u runner -H "$@"; }
    UR=$(step "create a device as runner" asr xcrun simctl create escape-control "iPhone 18 Pro" | tail -1)
    if [ -n "$UR" ]; then
      step "boot as runner" asr /bin/sh -c "xcrun simctl boot $UR && xcrun simctl bootstatus $UR -b" >/dev/null
      limited asr xcrun simctl openurl "$UR" https://tuist.dev
      result INFO "control: openurl as runner" "exit $rc: $out"
      step "delete the runner's device" asr /bin/sh -c "xcrun simctl shutdown $UR; xcrun simctl delete $UR" >/dev/null
    fi
  fi
fi

echo "== removal"
uidb=$(id -u "$B")
# With SIP on, removal stalled in the user deletion: sample whichever of
# sysadminctl or dscl is still running after 30 s, and opendirectoryd with it.
( sleep 30; p=$(pgrep -x sysadminctl || pgrep -x dscl) && { spin "$p"; spin opendirectoryd; } ) &
watcher=$!
step "remove the tenant" "$T" remove "$B" >/dev/null
# Its warnings even when it succeeds: what it couldn't delete, and why.
grep -v '^+' "$OUT/step.err" 2>/dev/null | tail -15 | cut -c1-200 | sed 's/^/      remove: /' >&2
wait "$watcher" 2>/dev/null # its spindumps finish within 2 minutes
dscl . -read "/Users/$B" >/dev/null 2>&1 && result FAIL "removal deletes the user" || result PASS "removal deletes the user"
# Everywhere a tenant can write: its home, the shared directories, its
# per-user folders, and the caches and diagnostics remove() sweeps.
uidb_files=$(step "removal scan" find "/Users/$B" /private/tmp /private/var/tmp /Users/Shared /private/var/folders /Library/Caches /private/var/db/diagnostics -xdev -user "$uidb" | head -3 | tr '\n' ' '); rc=${PIPESTATUS[0]}
[ "$rc" = 142 ] && uidb_files="scan did not finish $uidb_files"
[ -z "$uidb_files" ] && result PASS "removal leaves none of the tenant's files" || result FAIL "removal leaves none of the tenant's files" "$uidb_files"
# What a leftover is: a data vault (restricted, dv) only its daemon may delete
# is unreachable to any later tenant, since the UID is never reused.
[ -n "$uidb_files" ] && ls -laeOR ${uidb_files%% *} 2>&1 | head -24 | cut -c1-200 | sed 's/^/      left: /' >&2
left=$(ps -U "$uidb" -o pid=,stat=,command= 2>/dev/null | head -3 | cut -c1-100 | tr '\n' ' ')
[ -n "$left" ] && result FAIL "removal leaves no processes" "$left" || result PASS "removal leaves no processes"

# What TCC decided while the suite ran: SIP-on hangs may be TCC prompts nobody answers.
echo "== tcc"
# Only prompts and refusals, with the service: bare AUTHREQ_RESULT lines don't
# name one and crowded out the cron window in earlier runs.
step "TCC log" log show --start "$START" --style compact --predicate 'subsystem == "com.apple.TCC" AND (eventMessage CONTAINS "Prompting" OR eventMessage CONTAINS "Refusing" OR eventMessage CONTAINS "SysAdmin")' |
  grep -E 'Prompting|Refusing|SysAdmin' | head -40 | cut -c1-240 | sed 's/^/  tcc: /'

echo
[ $fails -eq 0 ] && echo "escape-test: all checks passed" || echo "escape-test: $fails check(s) failed"
exit $((fails > 0))
