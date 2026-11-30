#!/usr/bin/env bash
# A guest whose processes fill its memory must still sync before a pause and
# answer after the resume, instead of hanging until sandboxd cold boots it and
# loses what it had not written back (production, 2026-11-25 to 2026-11-30).
# The control sandbox moves its memory hog out of the workload cgroup, as every
# exec ran before the cap, and reports whether the hang reproduces; the capped
# sandbox must pause synced and resume warm. Runs on a disposable GitHub-hosted
# KVM runner (sandbox-orbs-validation.yml, guest_oom input), or on a dedicated
# KVM host that opts in with SANDBOXD_VALIDATION_HOST=dedicated after building
# both images with the tags below.
# Guest snippets expand variables inside the VM, not in this host shell.
# shellcheck disable=SC2016
set -euo pipefail
if [[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]; then
  base=${RUNNER_TEMP:?}
  daemon="guest-oom-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:-1}"
elif [[ "${SANDBOXD_VALIDATION_HOST:-}" == dedicated ]]; then
  base=${VALIDATION_DIR:-/var/tmp}
  daemon="guest-oom-$$"
else
  echo 'Run this only on a disposable GitHub-hosted runner or a dedicated KVM host (SANDBOXD_VALIDATION_HOST=dedicated).' >&2
  exit 1
fi
template_image=${TEMPLATE_IMAGE:-sandbox-orbs-template:validation}
daemon_image=${DAEMON_IMAGE:-sandbox-orbs-daemon:validation}
[[ $(uname -sm) == 'Linux x86_64' ]]
test -c /dev/kvm
work=$(mktemp -d "$base/guest-oom.XXXXXX")
evidence=${EVIDENCE_DIR:-$base/guest-oom-evidence}
mkdir -p "$evidence" "$work/data"
loop=''
cleanup() {
  local rc=$?
  trap - EXIT
  docker logs "$daemon" > "$evidence/sandboxd.log" 2>&1 || true
  for jail in "$work"/data/jail/firecracker/*/root; do
    [[ -f "$jail/firecracker.log" ]] && sudo cp "$jail/firecracker.log" "$evidence/$(basename "$(dirname "$jail")")-firecracker.log" || true
  done
  docker rm -f "$daemon" >/dev/null 2>&1 || true
  if mountpoint -q "$work/data"; then sudo umount "$work/data" || rc=1; fi
  if [[ -n "$loop" ]] && ! mountpoint -q "$work/data"; then sudo losetup -d "$loop" || rc=1; fi
  if ! mountpoint -q "$work/data"; then rm -rf "$work"; fi
  exit "$rc"
}
trap cleanup EXIT
exec > >(tee "$evidence/guest-oom.log") 2>&1

truncate -s 40G "$work/data.xfs"
loop=$(sudo losetup --find --show "$work/data.xfs")
sudo mkfs.xfs -q -m reflink=1 "$loop"
sudo mount "$loop" "$work/data"
docker run --rm -v "$work/data:/host" -e TEMPLATE_TAG=validation "$template_image"

# Production's settings: a 60 s readiness budget and the balloon.
docker run -d --name "$daemon" --privileged --cgroupns=host --dns 1.1.1.1 --dns 8.8.8.8 \
  -v "$work/data:/data/sandboxes" -p 127.0.0.1:9471:9471 \
  -e ADMIN_ADDR=:9471 -e TEMPLATE_TAG=validation \
  -e BOOT_TIMEOUT=60s -e TEMPLATE_BOOT_TIMEOUT=180s -e BALLOON_FREE_PAGE_REPORTING=true \
  "$daemon_image" >/dev/null
for _ in {1..60}; do
  curl --silent --fail http://127.0.0.1:9471/healthz >/dev/null && break
  sleep 1
done
api() {
  local method=$1 path=$2
  shift 2
  curl --silent --show-error --fail-with-body --max-time 300 \
    -H 'content-type: application/json' -X "$method" "http://127.0.0.1:9471$path" "$@"
}
# guest <id> <script>: the script's stdout, or a failure line when the guest
# did not answer or the script failed.
guest() {
  local response
  response=$(curl --silent --max-time 90 -H 'content-type: application/json' -X POST \
    "http://127.0.0.1:9471/v1/sandboxes/$1/exec" \
    --data "$(jq -nc --arg script "$2" '{cmd:["/bin/bash","-euc",$script],timeout_ms:60000}')") || { echo 'NO ANSWER'; return 1; }
  jq -e '.exit_code == 0' <<< "$response" >/dev/null || { echo "FAILED: $response"; return 1; }
  jq -r '.stdout' <<< "$response"
}
logs_of() { docker logs "$daemon" 2>&1 | grep "$1" | cut -c1-500 || true; }

# A hog of anonymous memory, touched page by page, until 120 MiB stay
# available, and a writer keeping the page cache dirty, as the guests of the
# production hangs looked when their pre-pause sync timed out.
hog='import mmap, time
def avail():
    for l in open("/proc/meminfo"):
        if l.startswith("MemAvailable:"): return int(l.split()[1]) * 1024
bufs = []
while avail() > 120 << 20:
    m = mmap.mmap(-1, 32 << 20)
    for i in range(0, 32 << 20, 4096): m[i] = 1
    bufs.append(m)
open("/tmp/hog.ready", "w").write(str(len(bufs)))
while True: time.sleep(60)'

# run_case <id> <escape>: fill the guest, pause with a sync, resume. With
# escape the hog leaves the workload cgroup first, as on the old image.
run_case() {
  local id=$1 escape=$2 started
  api POST /v1/sandboxes --data "{\"id\":\"$id\",\"template\":\"default\",\"vcpus\":2,\"memory_mb\":4096,\"workspace_gb\":4}" | tee "$evidence/$id-create.json"
  echo
  guest "$id" 'echo kept-across-the-pause > /workspace/marker; sync; cat /proc/self/cgroup'
  guest "$id" "printf '%s' '$hog' > /root/hog.py
move=''
if [[ $escape == escape ]]; then move='echo \$\$ > /sys/fs/cgroup/cgroup.procs;'; fi
setsid nohup bash -c \"\$move exec python3 /root/hog.py\" >/root/hog.log 2>&1 </dev/null &
setsid nohup bash -c \"\$move while true; do dd if=/dev/urandom of=/workspace/big bs=1M count=1500 conv=notrunc 2>/dev/null; done\" >/dev/null 2>&1 </dev/null &
echo started" || true
  for _ in {1..12}; do
    sleep 10
    if out=$(guest "$id" 'cat /tmp/hog.ready 2>/dev/null || echo filling; pgrep -f hog.py >/dev/null && echo hog-alive || echo hog-gone'); then
      echo "$out" | tr '\n' ' '; echo
      grep -q -E '^[0-9]+$|hog-gone' <<< "$out" && break
    else
      echo "$out"
    fi
  done
  guest "$id" 'free -m; grep -E "^(Dirty|Writeback):" /proc/meminfo; cat /sys/fs/cgroup/workload/memory.events 2>/dev/null || echo "no workload cgroup"' | tee "$evidence/$id-before-pause.txt" || true

  started=$(date +%s)
  api POST "/v1/sandboxes/$id/pause" --data '{"sync_disks":true}' | tee "$evidence/$id-pause.json" || true
  echo; echo "pause took $(( $(date +%s) - started ))s"
  started=$(date +%s)
  api POST "/v1/sandboxes/$id/resume" | tee "$evidence/$id-resume.json" || true
  echo; echo "resume took $(( $(date +%s) - started ))s"
  logs_of "$id" | grep -E 'guest sync before pause failed|dropping the guest|sandbox paused|guest agent readiness|cold booting|sandbox resumed|spawn failed' || true
}

echo '== control: the hog runs outside the workload cgroup, as every exec did before the cap'
run_case oom-control escape
if logs_of oom-control | grep -q -E 'guest sync before pause failed|cold booting|"outcome":"not_ready"'; then
  echo 'control: REPRODUCED the hang (failed sync, unanswered agent or cold boot)'
else
  echo 'control: did not reproduce the hang on this runner'
fi
api POST /v1/sandboxes/oom-control/delete >/dev/null || true

echo '== capped: the hog runs in the workload cgroup'
run_case oom-capped stay
logs_of oom-capped | grep -q 'guest sync before pause failed' && { echo 'FAIL: the capped guest still failed its pre-pause sync'; exit 1; }
logs_of oom-capped | grep -q 'cold booting' && { echo 'FAIL: the capped guest cold booted'; exit 1; }
logs_of oom-capped | grep -q '"outcome":"not_ready"' && { echo 'FAIL: the capped guest agent did not answer'; exit 1; }
[[ $(guest oom-capped 'cat /workspace/marker') == kept-across-the-pause ]] || { echo 'FAIL: the marker file is gone'; exit 1; }
events=$(guest oom-capped 'cat /sys/fs/cgroup/workload/memory.events')
echo "$events"
grep -q -E '^oom_kill [1-9]' <<< "$events" || { echo 'FAIL: the cap never acted (no OOM kill in the workload cgroup)'; exit 1; }
api POST /v1/sandboxes/oom-capped/delete >/dev/null
echo 'PASS: a guest whose workload fills its memory OOM-kills the workload inside its cgroup, syncs before the pause and resumes warm.'
