#!/usr/bin/env bash
# On a disposable GitHub-hosted KVM VM: does a disk snapshot saved with its
# source's memory (`save_disks {memory: true}`) fork running sandboxes?
#
# A source sandbox starts a server on its loopback and writes a token only to
# /dev/shm, which lives in guest memory. It is paused with synced disks and
# saved twice: with memory and, for comparison, disks only. Then the source
# resumes and REPS forks are created from each snapshot.
#
# Checked in every memory fork: the create says it restored memory, the
# server answers with the source's token, the RAM-only file is there, the
# workspace file written before the save is there, the guest has its own
# hostname, and its kernel random generator was reseeded (two forks read
# different bytes from /dev/urandom). A fork then pauses and resumes. A
# create of another shape cold boots. Measured: boot_ms of memory forks
# against disk-only clones. Runs once on the default configuration and once
# as production runs (Diff snapshots, userfaultfd resumes, balloon).
# shellcheck disable=SC2016
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || {
  echo 'Run this only on a disposable GitHub-hosted Linux runner.' >&2
  exit 1
}
[[ $(uname -sm) == 'Linux x86_64' ]]
test -c /dev/kvm
reps=${REPS:-5}
work=$(mktemp -d "${RUNNER_TEMP:?}/memory-snapshot.XXXXXX")
evidence="$RUNNER_TEMP/memory-snapshot-evidence"
mkdir -p "$evidence" "$work/data"
daemon="memory-snapshot-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:-1}"
loop=''
cleanup() {
  local rc=$?
  trap - EXIT
  docker logs "$daemon" >> "$evidence/sandboxd.log" 2>&1 || true
  docker rm -f "$daemon" >/dev/null 2>&1 || true
  if mountpoint -q "$work/data"; then sudo umount "$work/data" || rc=1; fi
  if [[ -n "$loop" ]] && ! mountpoint -q "$work/data"; then sudo losetup -d "$loop" || rc=1; fi
  if ! mountpoint -q "$work/data"; then sudo rm -rf "$work"; fi
  exit "$rc"
}
trap cleanup EXIT
exec > >(tee "$evidence/memory-snapshot.log") 2>&1

# Production's FICLONE path: jails and snapshots share one XFS.
truncate -s 60G "$work/data.xfs"
loop=$(sudo losetup --find --show "$work/data.xfs")
sudo mkfs.xfs -q -m reflink=1 "$loop"
sudo mount "$loop" "$work/data"
docker run --rm -v "$work/data:/host" -e TEMPLATE_TAG=validation sandbox-orbs-template:validation

start_daemon() { # EXTRA_ENV...
  docker rm -f "$daemon" >/dev/null 2>&1 || true
  local env=()
  for kv in "$@"; do env+=(-e "$kv"); done
  docker run -d --name "$daemon" --privileged --cgroupns=host --dns 1.1.1.1 --dns 8.8.8.8 \
    -v "$work/data:/data/sandboxes" -p 127.0.0.1:9471:9471 \
    -e ADMIN_ADDR=:9471 -e TEMPLATE_TAG=validation \
    -e BOOT_TIMEOUT=120s -e TEMPLATE_BOOT_TIMEOUT=180s -e SHUTDOWN_TIMEOUT=60s \
    "${env[@]}" sandbox-orbs-daemon:validation >/dev/null
  for _ in {1..60}; do
    curl --silent --fail http://127.0.0.1:9471/healthz >/dev/null && return 0
    sleep 1
  done
  docker logs "$daemon"
  return 1
}
stop_daemon() {
  docker stop -t 90 "$daemon" >/dev/null
  docker logs "$daemon" >> "$evidence/sandboxd.log" 2>&1 || true
  docker rm "$daemon" >/dev/null
}
api() {
  local method=$1 path=$2 body
  shift 2
  # A failure's body names the error; callers capture stdout, so it goes to stderr.
  if ! body=$(curl --silent --show-error --fail-with-body --max-time 600 \
    -H 'content-type: application/json' -X "$method" "http://127.0.0.1:9471$path" "$@"); then
    echo "$method $path failed: $body" >&2
    return 1
  fi
  printf '%s\n' "$body"
}
guest() { # ID SCRIPT: runs as root, prints stdout, fails on a non-zero exit.
  local response
  response=$(printf '%s' "$2" | jq -Rsc '{cmd:["/bin/bash","-euc",.],timeout_ms:120000}' \
    | api POST "/v1/sandboxes/$1/exec" --data-binary @-)
  if ! jq -e '.exit_code == 0' <<< "$response" >/dev/null; then
    jq . <<< "$response"
    return 1
  fi
  jq -r '.stdout' <<< "$response"
}
field() { awk -v k="$1" '$1 == k { $1 = ""; sub(/^ /, ""); print }' <<< "$2"; }
shape='"template":"default","vcpus":2,"memory_mb":4096,"workspace_gb":2'
# sandboxd names a network namespace by the first 12 characters of the ID,
# so IDs here differ within them.

# A server holding a token only in its own memory, the same token in tmpfs,
# and a file on the workspace disk. setsid detaches it from the exec.
start_source='token=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d " \n")
echo "$token" > /dev/shm/token
echo workspace-file > /workspace/file && sync
setsid node -e "require(\"http\").createServer((q, s) => s.end(\"$token\")).listen(8080, \"127.0.0.1\")" < /dev/null > /dev/null 2>&1 &
for _ in $(seq 50); do curl -sf http://127.0.0.1:8080 >/dev/null && break; sleep 0.1; done
echo "token $token"'
# What a fork kept, and the facts it must have of its own.
fork_check='echo "served $(curl -sf --max-time 5 http://127.0.0.1:8080 || echo none)"
echo "shm $(cat /dev/shm/token 2>/dev/null || echo none)"
echo "file $(cat /workspace/file 2>/dev/null || echo none)"
echo "workspace $(findmnt -n -o SOURCE /workspace)"
echo "hostname $(hostname)"
echo "random $(head -c 16 /dev/urandom | od -An -tx1 | tr -d " \n")"
echo "reseed $(dmesg | grep -ci "crng reseeded due to virtual machine fork\|vmgenid" || true)"'

run_case() { # NAME DAEMON_ENV...
  local name=$1
  shift
  start_daemon "$@"
  api POST /v1/templates/default/validation/build --data '{"vcpus":2,"memory_mb":4096}' >/dev/null
  api POST /v1/sandboxes --data "{\"id\":\"src-$name\",$shape}" >/dev/null
  local out token
  out=$(guest "src-$name" "$start_source")
  token=$(field token "$out")
  [[ -n "$token" ]]
  api POST "/v1/sandboxes/src-$name/pause" --data '{"sync_disks":true}' > "$evidence/$name-pause.json"
  api POST "/v1/sandboxes/src-$name/save_disks" --data "{\"snapshot_id\":\"mem-$name\",\"memory\":true}" | tee "$evidence/$name-save-memory.json"
  echo
  api POST "/v1/sandboxes/src-$name/save_disks" --data "{\"snapshot_id\":\"disk-$name\"}" > "$evidence/$name-save-disks.json"
  # The source carries on with its server.
  api POST "/v1/sandboxes/src-$name/resume" --data '{}' >/dev/null
  [[ $(field served "$(guest "src-$name" "$fork_check")") == "$token" ]] || { echo "source $name lost its server"; exit 1; }

  local randoms=()
  for i in $(seq "$reps"); do
    local id="f-$name-$i" start response
    start=$(date +%s%N)
    response=$(api POST /v1/sandboxes --data "{\"id\":\"$id\",$shape,\"hostname\":\"$id\",\"from_disk_snapshot\":\"mem-$name\"}")
    echo "$name memory $(jq -r .boot_ms <<< "$response") $(( ($(date +%s%N) - start) / 1000000 ))" | tee -a "$evidence/creates.txt"
    jq -e '.memory_restored' <<< "$response" >/dev/null || { echo "$id did not restore memory: $response"; exit 1; }
    out=$(guest "$id" "$fork_check")
    echo "$out" > "$evidence/$id.txt"
    [[ $(field served "$out") == "$token" ]] || { echo "$id lost the source's server"; echo "$out"; exit 1; }
    [[ $(field shm "$out") == "$token" ]] || { echo "$id lost the source's memory-only file"; echo "$out"; exit 1; }
    [[ $(field file "$out") == workspace-file ]] || { echo "$id lost the workspace file"; echo "$out"; exit 1; }
    [[ $(field workspace "$out") == /dev/vdb ]] || { echo "$id has no workspace mount"; echo "$out"; exit 1; }
    [[ $(field hostname "$out") == "$id" ]] || { echo "$id kept another hostname"; echo "$out"; exit 1; }
    randoms+=("$(field random "$out")")
    # The runner's memory holds a few guests; fork 1 stays for the pause below.
    [[ $i == 1 ]] || api POST "/v1/sandboxes/$id/delete" >/dev/null
  done
  # Forks that read the same bytes share their kernel generator's state.
  local distinct
  distinct=$(printf '%s\n' "${randoms[@]}" | sort -u | wc -l)
  echo "$name distinct_random $distinct of $reps" | tee -a "$evidence/rng.txt"

  # A fork's own pause and resume.
  api POST "/v1/sandboxes/f-$name-1/pause" --data '{}' >/dev/null
  api POST "/v1/sandboxes/f-$name-1/resume" --data '{}' >/dev/null
  [[ $(field served "$(guest "f-$name-1" "$fork_check")") == "$token" ]] || { echo "f-$name-1 lost its server across a pause"; exit 1; }

  for i in $(seq "$reps"); do
    local id="c-$name-$i" start response
    start=$(date +%s%N)
    response=$(api POST /v1/sandboxes --data "{\"id\":\"$id\",$shape,\"from_disk_snapshot\":\"disk-$name\"}")
    echo "$name disk $(jq -r .boot_ms <<< "$response") $(( ($(date +%s%N) - start) / 1000000 ))" | tee -a "$evidence/creates.txt"
    out=$(guest "$id" "$fork_check")
    [[ $(field shm "$out") == none && $(field file "$out") == workspace-file ]] || { echo "$id is not a cold boot of the disks"; echo "$out"; exit 1; }
    api POST "/v1/sandboxes/$id/delete" >/dev/null
  done

  # Another shape cannot load the image: its disks cold boot.
  response=$(api POST /v1/sandboxes --data "{\"id\":\"other-$name\",\"template\":\"default\",\"vcpus\":4,\"memory_mb\":8192,\"workspace_gb\":2,\"from_disk_snapshot\":\"mem-$name\"}")
  jq -e '.memory_restored | not' <<< "$response" >/dev/null || { echo "another shape restored memory: $response"; exit 1; }
  [[ $(field shm "$(guest "other-$name" "$fork_check")") == none ]]

  api GET /v1/sandboxes > "$evidence/$name-sandboxes.json"
  for id in $(jq -r '.sandboxes[].id' "$evidence/$name-sandboxes.json"); do api POST "/v1/sandboxes/$id/delete" >/dev/null; done
  stop_daemon
}

run_case plain
run_case served DIFF_SNAPSHOTS=true UFFD_RESUMES=true BALLOON_FREE_PAGE_REPORTING=true

median() { sort -n | awk '{ a[NR] = $1 } END { print (NR % 2 ? a[(NR + 1) / 2] : (a[NR / 2] + a[NR / 2 + 1]) / 2) }'; }
summary=$(for c in plain served; do
  for kind in memory disk; do
    boot=$(awk -v c="$c" -v k="$kind" '$1 == c && $2 == k { print $3 }' "$evidence/creates.txt" | median)
    wall=$(awk -v c="$c" -v k="$kind" '$1 == c && $2 == k { print $4 }' "$evidence/creates.txt" | median)
    jq -n --arg c "$c" --arg k "$kind" --argjson boot "$boot" --argjson wall "$wall" \
      '{config: $c, from: $k, median_boot_ms: $boot, median_create_wall_ms: $wall}'
  done
done | jq -s .)
jq -n --argjson cases "$summary" --arg reps "$reps" --arg rng "$(cat "$evidence/rng.txt")" \
  '{reps: $reps, cases: $cases, rng: $rng}' | tee "$evidence/summary.json"
# Every fork read its own random bytes.
if grep -qv "distinct_random $reps of $reps" "$evidence/rng.txt"; then
  echo 'Forks share their kernel random generator state.'
  exit 1
fi
