#!/usr/bin/env bash
# Does a Diff pause keep memory the guest freed? On a disposable GitHub-hosted
# KVM runner (sandbox-orbs-validation.yml, diff_freed_pages input).
#
# Hypothesis: free page reporting drops a freed range with discard_range,
# which marks nothing dirty, so a Diff snapshot merged onto the old image
# never overwrites it and the image (and every archive of it) keeps the stale
# bytes as non-zero chunks. A Full snapshot writes those pages as zeros, which
# the pause punches out.
#
# Each mode (DIFF_SNAPSHOTS true, then false) runs one 4 GiB guest with the
# free-page-reporting balloon:
#   1. fill 2 GiB of /dev/shm with random data, pause: the image holds it;
#   2. resume, delete the file, drop caches and compact, wait for the
#      balloon's reports, pause again;
#   3. count the non-zero 2 MiB chunks of the jail's mem (what an archive
#      stores) and the guest's MemFree before the second pause;
#   4. resume, which restores the guest from that image, and check that a
#      512 MiB file written before the fill kept its checksum and that the
#      guest can fill and read back 2 GiB again over the freed memory.
# PASS prints both counts; the hypothesis holds when Diff keeps about 1024
# more chunks than Full after the free.
#
# STOCK_FIRECRACKER names the unmodified release binary for the Diff and Full
# controls. The patched run uses the production image's binary, without a mount.
# An upgrade run also restores a stock snapshot with the shipped patched binary.
# A UFFD run repeats the patched lifecycle with sandboxd's userfaultfd resumes.
# Guest snippets expand variables inside the VM, not in this host shell.
# shellcheck disable=SC2016
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || {
  echo 'Run this only on a disposable GitHub-hosted Linux runner.' >&2
  exit 1
}
[[ $(uname -sm) == 'Linux x86_64' ]]
test -c /dev/kvm
stock=${STOCK_FIRECRACKER:?path to the unmodified Firecracker release binary}
test -x "$stock"
template_image=${TEMPLATE_IMAGE:-sandbox-orbs-template:validation}
daemon_image=${DAEMON_IMAGE:-sandbox-orbs-daemon:validation}
repo=$(git rev-parse --show-toplevel)
work=$(mktemp -d "${RUNNER_TEMP:?}/diff-freed.XXXXXX")
evidence=${EVIDENCE_DIR:-$RUNNER_TEMP/diff-freed-evidence}
mkdir -p "$evidence" "$work/data"
run="${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:-1}"
daemon=''
loop=''
stop_daemon() {
  [[ -n "$daemon" ]] || return 0
  docker logs "$daemon" > "$evidence/$daemon.log" 2>&1 || true
  docker rm -f "$daemon" >/dev/null 2>&1 || true
  daemon=''
}
cleanup() {
  local rc=$?
  trap - EXIT
  stop_daemon
  if mountpoint -q "$work/data"; then sudo umount "$work/data" || rc=1; fi
  if [[ -n "$loop" ]] && ! mountpoint -q "$work/data"; then sudo losetup -d "$loop" || rc=1; fi
  if ! mountpoint -q "$work/data"; then sudo rm -rf "$work"; fi
  exit "$rc"
}
trap cleanup EXIT
exec > >(tee "$evidence/diff-freed.log") 2>&1

truncate -s 40G "$work/data.xfs"
loop=$(sudo losetup --find --show "$work/data.xfs")
sudo mkfs.xfs -q -m reflink=1 "$loop"
sudo mount "$loop" "$work/data"

api() {
  local method=$1 path=$2
  shift 2
  curl --silent --show-error --fail-with-body --max-time 600 \
    -H 'content-type: application/json' -X "$method" "http://127.0.0.1:9471$path" "$@"
}
guest() {
  local response
  response=$(printf '%s' "$2" | jq -Rsc '{cmd:["/bin/bash","-euc",.],timeout_ms:300000}' \
    | api POST "/v1/sandboxes/$1/exec" --data-binary @-)
  jq -e '.exit_code == 0' <<< "$response" >/dev/null || { jq . <<< "$response"; return 1; }
  jq -r '.stdout' <<< "$response"
}
# chunks DIR ID: non-zero 2 MiB chunks of the sandbox's memory image.
chunks() {
  sudo python3 -I "$repo/infra/sandboxd/validation/count-chunks.py" \
    "$1/jail/firecracker/$2/root/mem"
}

start_daemon() {
  daemon="diff-freed-$mode-$run"
  docker run -d --name "$daemon" --privileged --cgroupns=host --dns 1.1.1.1 --dns 8.8.8.8 \
    -v "$dir:/data/sandboxes" -p 127.0.0.1:9471:9471 \
    -e ADMIN_ADDR=:9471 -e TEMPLATE_TAG=validation -e BOOT_TIMEOUT=120s -e TEMPLATE_BOOT_TIMEOUT=300s \
    -e UFFD_RESUMES="$uffd" \
    -e BALLOON_FREE_PAGE_REPORTING=true -e DIFF_SNAPSHOTS="$diff" "${extra[@]}" \
    "$daemon_image" >/dev/null
  for _ in {1..60}; do curl --silent --fail http://127.0.0.1:9471/healthz >/dev/null && break; sleep 1; done
}

declare -A after_fill after_free
for mode in diff full patched upgrade uffd; do
  diff=true; [[ $mode != full ]] || diff=false
  uffd=false; [[ $mode != uffd ]] || uffd=true
  extra=()
  [[ $mode == patched || $mode == uffd ]] || extra=(-v "$stock:/usr/local/bin/firecracker:ro")
  dir="$work/data/$mode"
  sudo mkdir -p "$dir"
  docker run --rm -v "$dir:/host" -e TEMPLATE_TAG=validation "$template_image" >/dev/null
  start_daemon
  id="freed-$mode"
  echo "== $mode (DIFF_SNAPSHOTS=$diff)"
  docker exec "$daemon" /usr/local/bin/firecracker --version | sed -n 1p
  api POST /v1/sandboxes --data "{\"id\":\"$id\",\"template\":\"default\",\"vcpus\":2,\"memory_mb\":4096,\"workspace_gb\":1}" \
    | tee "$evidence/create-$mode.json"; echo
  guest "$id" 'mount -o remount,size=3g /dev/shm; head -c 512M /dev/urandom > /dev/shm/keep; sha256sum /dev/shm/keep > /dev/shm/keep.sha256; head -c 2G /dev/urandom > /dev/shm/fill; grep -E "MemFree|^Shmem:" /proc/meminfo'
  api POST "/v1/sandboxes/$id/pause" --data '{"sync_disks":true}' | tee "$evidence/pause1-$mode.json"; echo
  after_fill[$mode]=$(chunks "$dir" "$id")
  echo "after fill: ${after_fill[$mode]} non-zero chunks"
  if [[ $mode == upgrade ]]; then
    stop_daemon
    extra=()
    start_daemon
    echo 'upgrading a stock snapshot to the shipped patched Firecracker'
  fi
  api POST "/v1/sandboxes/$id/resume" --data '{}' > "$evidence/resume-$mode.json"
  guest "$id" 'rm /dev/shm/fill; sync; echo 3 > /proc/sys/vm/drop_caches; echo 1 > /proc/sys/vm/compact_memory; sleep 15; grep -E "MemFree|^Shmem:" /proc/meminfo' \
    | tee "$evidence/meminfo-freed-$mode.txt"
  api POST "/v1/sandboxes/$id/pause" --data '{"sync_disks":true}' | tee "$evidence/pause2-$mode.json"; echo
  after_free[$mode]=$(chunks "$dir" "$id")
  echo "after free: ${after_free[$mode]} non-zero chunks"
  api POST "/v1/sandboxes/$id/resume" --data '{}' > "$evidence/resume2-$mode.json"
  guest "$id" 'sha256sum -c /dev/shm/keep.sha256; head -c 2G /dev/urandom | tee /dev/shm/fill | sha256sum > /dev/shm/fill.sha256; sed -i "s|-\$|/dev/shm/fill|" /dev/shm/fill.sha256; sha256sum -c /dev/shm/fill.sha256' \
    | tee "$evidence/restore-$mode.txt"
  echo "restored from the image after the free: data intact, 2 GiB refilled"
  if [[ $mode == patched || $mode == upgrade || $mode == uffd ]]; then
    api POST "/v1/sandboxes/$id/pause" --data '{"sync_disks":true}' > "$evidence/pause3-$mode.json"
    api POST "/v1/sandboxes/$id/resume" --data '{}' > "$evidence/resume3-$mode.json"
    guest "$id" 'sha256sum -c /dev/shm/keep.sha256; sha256sum -c /dev/shm/fill.sha256' \
      | tee "$evidence/rewritten-restore-$mode.txt"
  fi
  if [[ $mode == uffd ]]; then
    docker logs "$daemon" > "$evidence/uffd-path.log" 2>&1
    grep -q 'sandbox memory loaded from its image' "$evidence/uffd-path.log"
    sudo jq -e '.memory_anonymous == true' "$dir/jail/firecracker/$id/root/metadata.json" >/dev/null
  fi
  docker logs "$daemon" 2>&1 | grep -E '"sandbox paused"|punched the memory|dropped the guest' | cut -c1-300 || true
  stop_daemon
done

echo "RESULT Diff: ${after_fill[diff]} chunks after fill, ${after_free[diff]} after free"
echo "RESULT Full: ${after_fill[full]} chunks after fill, ${after_free[full]} after free"
kept=$(( after_free[diff] - after_free[full] ))
echo "RESULT Diff keeps $kept more non-zero chunks than Full after the guest freed 1024 chunks' worth"
(( kept > 512 )) || { echo 'FAIL: stock Diff pauses no longer keep freed memory; the control did not reproduce'; exit 1; }
for mode in patched upgrade uffd; do
  echo "RESULT $mode Diff: ${after_fill[$mode]} chunks after fill, ${after_free[$mode]} after free"
  extra_kept=$(( after_free[$mode] - after_free[full] ))
  (( extra_kept <= 64 )) || { echo "FAIL: $mode Diff still keeps $extra_kept more chunks than Full"; exit 1; }
done
echo "PASS: the shipped patched Firecracker reclaims freed memory and restores both stock and patched snapshots"
