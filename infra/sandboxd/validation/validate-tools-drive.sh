#!/usr/bin/env bash
# Guest binaries from the read-only tools drive on real Firecracker guests, on
# a disposable GitHub-hosted KVM VM (sandbox-orbs-validation.yml, tools_drive
# input).
#
# Installs a template (TEMPLATE: default or ci, from TEMPLATE_IMAGE), which
# now carries an initramfs and tools.ext4, then deletes every guest binary
# from its rootfs through a loop mount, so a guest can only run them from the drive.
# Two daemons share copies of that template:
#
#   control  TOOLS_DRIVE off: the template has no init left, so its first
#            create must fail. This proves the deletion took.
#   tools    TOOLS_DRIVE on. Each guest below must show every binary bound
#            read-only from the drive, byte for byte the drive's copy, the
#            drive unmounted from /run, and the cache drive left to configure:
#
#   base      created from the template's shape snapshot, then paused and
#             resumed (warm);
#   cloned    cold booted from base's disk snapshot (save_disks) with a cache
#             image (cache on /dev/vdc, tools drive after it; a template create
#             takes a cache only with CACHE_DRIVE_IN_TEMPLATE);
#   archived  cold booted from that snapshot's archive (archive_disks to a
#             local object store), the way a node without the snapshot
#             restores it.
#
# With TOOLS_PMEM=true the tools daemon attaches the drive as a read-only
# virtio-pmem device, and every guest must find it as /dev/pmem*, with its
# binaries bound from a DAX mount (dax=always), across the same restores.
#
# NOT COVERED: archives with memory (warm restores through uffd; the admin API
# has no endpoint for them), a sandbox created before TOOLS_DRIVE was turned
# on, the server, and S3 (the store is objstore.py).
# Guest snippets expand variables inside the VM, not in this host shell.
# shellcheck disable=SC2016
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || {
  echo 'Run this only on a disposable GitHub-hosted Linux runner.' >&2
  exit 1
}
[[ $(uname -sm) == 'Linux x86_64' ]]
test -c /dev/kvm
template=${TEMPLATE:-default}
template_image=${TEMPLATE_IMAGE:-sandbox-orbs-template:validation}
daemon_image=${DAEMON_IMAGE:-sandbox-orbs-daemon:validation}
rootfs_size=${ROOTFS_SIZE:-20G}
tools_pmem=${TOOLS_PMEM:-false}
case $template in
  default | ci) ;;
  *) echo "TEMPLATE must be default or ci, not $template" >&2; exit 1 ;;
esac
repo=$(git rev-parse --show-toplevel)
work=$(mktemp -d "${RUNNER_TEMP:?}/tools-drive.XXXXXX")
evidence=${EVIDENCE_DIR:-$RUNNER_TEMP/tools-drive-evidence}
mkdir -p "$evidence" "$work/data"
run="${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:-1}"
daemon=''
loop=''
store_pid=''
stop_daemon() {
  [[ -n "$daemon" ]] || return 0
  docker logs "$daemon" > "$evidence/$daemon.log" 2>&1 || true
  docker rm -f "$daemon" >/dev/null 2>&1 || true
  daemon=''
}
cleanup() {
  local rc=$?
  trap - EXIT
  if [[ -n "$store_pid" ]]; then kill "$store_pid" 2>/dev/null || true; fi
  stop_daemon
  sudo find "$work/data" -name firecracker.log -exec grep -h 'sbx-boot:' {} + 2>/dev/null | tee "$evidence/sbx-boot.log" >/dev/null || true
  if mountpoint -q "$work/rootfs"; then sudo umount "$work/rootfs" || rc=1; fi
  if mountpoint -q "$work/data"; then sudo umount "$work/data" || rc=1; fi
  if [[ -n "$loop" ]] && ! mountpoint -q "$work/data"; then sudo losetup -d "$loop" || rc=1; fi
  if ! mountpoint -q "$work/data"; then sudo rm -rf "$work"; fi
  exit "$rc"
}
trap cleanup EXIT
exec > >(tee "$evidence/tools-drive.log") 2>&1

truncate -s 60G "$work/data.xfs"
loop=$(sudo losetup --find --show "$work/data.xfs")
sudo mkfs.xfs -q -m reflink=1 "$loop"
sudo mount "$loop" "$work/data"
sudo mkdir -p "$work/data/tools" "$work/data/control"
docker run --rm -v "$work/data/tools:/host" -e TEMPLATE_NAME="$template" -e TEMPLATE_TAG=validation \
  -e ROOTFS_SIZE="$rootfs_size" "$template_image"
tdir="$work/data/tools/templates/$template/validation"
sudo ls -l "$tdir" | tee "$evidence/template-files.txt"
sudo test -s "$tdir/initrd"
sudo test -s "$tdir/tools.ext4"
[[ $(sudo blkid -s LABEL -o value "$tdir/tools.ext4") == sbx-tools ]]

echo '== the drive carries the guest binaries; delete them from the rootfs'
binaries=(sbin/sbx-init usr/local/bin/sbx-agent usr/local/bin/sbx-worker usr/local/bin/sbx-executor usr/local/bin/sbx-template-prepare usr/local/bin/tuist)
mkdir -p "$work/drive"
for rel in "${binaries[@]}"; do
  out="$work/drive/$(basename "$rel")"
  sudo debugfs -R "dump -p /$rel $out" "$tdir/tools.ext4" 2>/dev/null
  sudo chown "$(id -u)" "$out"
  [[ -s "$out" ]] || { echo "tools.ext4 has no /$rel"; exit 1; }
  printf '%s  %s\n' "$(sha256sum "$out" | cut -d' ' -f1)" "$(basename "$rel")"
done | sort -k2 > "$evidence/drive.sha256"
cat "$evidence/drive.sha256"
# Deleted through a loop mount, so the kernel resolves the image's own
# symlinks (/sbin to usr/sbin) and keeps the filesystem consistent; debugfs's
# rm left an inode in use with its dtime set.
mkdir -p "$work/rootfs"
sudo mount -o loop "$tdir/rootfs.ext4" "$work/rootfs"
for rel in "${binaries[@]}"; do sudo rm -f "$work/rootfs/$rel"; done
left=$(sudo find "$work/rootfs/sbin/" "$work/rootfs/usr/sbin/" "$work/rootfs/usr/local/bin/" -maxdepth 1 \
  \( -name sbx-init -o -name sbx-agent -o -name sbx-worker -o -name sbx-executor -o -name sbx-template-prepare -o -name tuist \))
sudo umount "$work/rootfs"
if [[ -n "$left" ]]; then echo "the rootfs still holds: $left"; exit 1; fi
fsck=$(sudo e2fsck -fn "$tdir/rootfs.ext4" 2>&1) || { echo "$fsck"; exit 1; }
echo "$fsck" > "$evidence/e2fsck.txt"
echo 'rootfs holds no guest binary and checks clean'
sudo cp -a --reflink=always "$work/data/tools/templates" "$work/data/control/"

api() {
  local method=$1 path=$2
  shift 2
  curl --silent --show-error --fail-with-body --max-time "${API_MAX_TIME:-900}" \
    -H 'content-type: application/json' -X "$method" "http://127.0.0.1:9471$path" "$@"
}
start_daemon() {
  local name=$1 dir=$2
  shift 2
  daemon="tools-drive-$name-$run"
  docker run -d --name "$daemon" --privileged --cgroupns=host --dns 1.1.1.1 --dns 8.8.8.8 \
    --add-host objstore:host-gateway \
    -v "$dir:/data/sandboxes" -p 127.0.0.1:9471:9471 \
    -e ADMIN_ADDR=:9471 -e TEMPLATE_NAME="$template" -e TEMPLATE_TAG=validation \
    -e BOOT_TIMEOUT=120s -e SHUTDOWN_TIMEOUT=60s "$@" \
    "$daemon_image" >/dev/null
  for _ in {1..60}; do
    curl --silent --fail http://127.0.0.1:9471/healthz >/dev/null && return 0
    sleep 1
  done
  echo "$daemon never answered /healthz"
  return 1
}
shape="\"template\":\"$template\",\"vcpus\":2,\"memory_mb\":4096,\"workspace_gb\":2"

echo '== control: without TOOLS_DRIVE the stripped template cannot boot'
start_daemon control "$work/data/control" -e TEMPLATE_BOOT_TIMEOUT=60s
if API_MAX_TIME=300 api POST /v1/sandboxes --data "{\"id\":\"control\",$shape}" > "$evidence/create-control.json" 2>&1; then
  cat "$evidence/create-control.json"
  echo 'a guest booted without the tools drive, so its binaries still come from somewhere else'
  exit 1
fi
cat "$evidence/create-control.json"; echo
control_log="$evidence/$daemon.log"
stop_daemon
# The template builder quotes the guest console's tail in its error: the
# kernel found no init, not some unrelated failure.
grep -E 'Requested init /sbin/sbx-init failed|No working init found' "$control_log" "$evidence/create-control.json" \
  | cut -c1-400 | head -3 | tee "$evidence/control-console.txt"
[[ -s "$evidence/control-console.txt" ]] || { echo 'the control failed, but not for lack of an init'; exit 1; }

echo '== tools: TOOLS_DRIVE on'
mkdir -p "$work/volume/data"
printf '{"version":1,"paths":{"~/.cache/tools-drive":"data"}}\n' > "$work/volume/.tuist-paths"
echo "$run" > "$work/volume/data/marker"
sudo chown -R 1000:1000 "$work/volume"
sudo mkdir -p "$work/data/tools/cache-images"
sudo mkfs.ext4 -q -F -d "$work/volume" "$work/data/tools/cache-images/cache" 256M
python3 -I "$repo/infra/sandboxd/validation/objstore.py" "$work/store" 9472 > "$evidence/store.log" 2>&1 &
store_pid=$!
start_daemon tools "$work/data/tools" -e TOOLS_DRIVE=true -e TOOLS_PMEM="$tools_pmem" -e TEMPLATE_BOOT_TIMEOUT=300s \
  -e CACHE_IMAGE_DIR=/data/sandboxes/cache-images

# guest ID SCRIPT: runs as root in the guest, prints stdout, fails on a
# non-zero exit.
guest() {
  local response
  response=$(printf '%s' "$2" | jq -Rsc '{cmd:["/bin/bash","-euc",.],timeout_ms:300000}' \
    | api POST "/v1/sandboxes/$1/exec" --data-binary @-)
  jq -r '.stdout, .stderr' <<< "$response"
  jq -e '.exit_code == 0' <<< "$response" >/dev/null
}
# check ID CACHE: the binaries come from the drive, read-only, and the cache
# drive (CACHE=yes) or no cache (CACHE=no) is what configure mounted.
check() {
  local id=$1 cache=$2 out="$evidence/check-$1-$3.txt"
  guest "$id" "tools=\$(blkid -t LABEL=sbx-tools -o device)
[[ -n \$tools && \$tools != *\$'\n'* ]] || { echo \"want one sbx-tools disk, got: \$tools\"; exit 1; }
echo \"tools drive: \$tools\"
if [[ $tools_pmem == true ]]; then
  [[ \$tools == /dev/pmem* ]] || { echo \"want the tools drive on virtio-pmem, got \$tools\"; exit 1; }
fi
init=\$(readlink -f /sbin/sbx-init)
bins=(\"\$init\" /usr/local/bin/sbx-agent /usr/local/bin/sbx-worker /usr/local/bin/sbx-executor /usr/local/bin/sbx-template-prepare /usr/local/bin/tuist)
for b in \"\${bins[@]}\"; do
  line=\$(findmnt -rn -o TARGET,SOURCE,OPTIONS --target \"\$b\")
  echo \"mount: \$line\"
  read -r target source options <<< \"\$line\"
  [[ \$target == \"\$b\" && \$source == \"\$tools\"* ]] || { echo \"\$b is not bound from \$tools\"; exit 1; }
  [[ ,\$options, == *,ro,* && ,\$options, == *,nosuid,* && ,\$options, == *,nodev,* ]] || { echo \"\$b is not ro,nosuid,nodev\"; exit 1; }
  if [[ $tools_pmem == true && ,\$options, != *,dax=always,* ]]; then echo \"\$b is not bound from a DAX mount\"; exit 1; fi
  if cp /bin/true \"\$b\" 2>/dev/null; then echo \"\$b is writable\"; exit 1; fi
done
for b in \"\${bins[@]}\"; do echo \"sha256: \$(sha256sum \"\$b\" | cut -d' ' -f1)  \$(basename \"\$b\")\"; done
[[ \$(findmnt -n -o FSTYPE /run) == tmpfs ]]
if findmnt -rn -o SOURCE | grep -qx \"\$tools\"; then echo 'tools drive still mounted whole'; exit 1; fi
[[ \$(readlink /proc/1/exe) == \"\$init\" ]] || { echo \"PID 1 runs \$(readlink /proc/1/exe)\"; exit 1; }
pgrep -x sbx-agent >/dev/null
if [[ $cache == yes ]]; then
  [[ \$(findmnt -n -o SOURCE /mnt/tuist-cache) == /dev/vdc && \$tools != /dev/vdc ]]
  home=\$(getent passwd user | cut -d: -f6)
  [[ \$(cat \"\$home/.cache/tools-drive/marker\") == $run ]]
  echo 'cache drive on /dev/vdc, bound into user home'
else
  if findmnt /mnt/tuist-cache >/dev/null; then echo 'the tools drive was taken for a cache'; exit 1; fi
  echo 'no cache drive mounted'
fi
echo \"workspace: \$(findmnt -n -o SOURCE /workspace)\"" | tee "$out"
  grep '^sha256: ' "$out" | sed 's/^sha256: //' | sort -k2 | diff "$evidence/drive.sha256" - \
    || { echo "$id runs binaries that differ from the drive's"; return 1; }
}

# boot_log ID: keeps the cold-booted guest's sbx-boot console lines, which
# go with its jail on delete.
boot_log() {
  sudo find "$work/data/tools" -path "*$1*" -name firecracker.log -exec grep -h 'sbx-boot:' {} + \
    | tee "$evidence/sbx-boot-$1.log"
  if grep -q 'booting without the tools drive' "$evidence/sbx-boot-$1.log"; then return 1; fi
}

echo '== base: from the shape snapshot, then a warm pause and resume'
api POST /v1/sandboxes --data "{\"id\":\"base\",$shape}" | tee "$evidence/create-base.json"; echo
check base no created
guest base "echo $run > /workspace/marker; mkdir -p /root && echo $run > /root/marker; sync" >/dev/null
api POST /v1/sandboxes/base/pause --data '{"sync_disks":true}' > "$evidence/pause.json"
api POST /v1/sandboxes/base/resume --data '{}' > "$evidence/resume.json"
check base no resumed

echo '== cloned: cold boot from a disk snapshot'
api POST /v1/sandboxes/base/pause --data '{"sync_disks":true}' > "$evidence/pause-2.json"
api POST /v1/sandboxes/base/save_disks --data '{"snapshot_id":"tools-snap"}' | tee "$evidence/save.json"; echo
sudo find "$work/data/tools" -maxdepth 4 -path '*tools-snap*' \( -name initrd -o -name tools.ext4 \) | tee "$evidence/snapshot-files.txt"
[[ $(wc -l < "$evidence/snapshot-files.txt") -ge 2 ]] || { echo 'the disk snapshot does not carry the initrd and tools drive'; exit 1; }
api POST /v1/sandboxes/base/delete >/dev/null
api POST /v1/sandboxes --data "{\"id\":\"cloned\",$shape,\"from_disk_snapshot\":\"tools-snap\",\"cache_image\":\"cache\"}" | tee "$evidence/create-cloned.json"; echo
check cloned yes cold
guest cloned "[[ \$(cat /workspace/marker) == $run && \$(cat /root/marker) == $run ]]"
boot_log cloned
api POST /v1/sandboxes/cloned/delete >/dev/null

echo '== archived: cold boot from the snapshot archive alone'
part_urls=$(jq -nc '[range(1; 257) | "http://objstore:9472/archive?partNumber=\(.)"]')
jq -nc --argjson urls "$part_urls" '{part_size: 134217728, part_urls: $urls}' \
  | api POST /v1/disk_snapshots/tools-snap/archive --data-binary @- | tee "$evidence/archive.json"; echo
jq -e '.disks_synced == true and .bytes > 0' "$evidence/archive.json" >/dev/null
jq -c --arg t "$template" '{id: "archived", template: $t, vcpus: 2, memory_mb: 4096, workspace_gb: 2,
  from_archive: {url: "http://objstore:9472/archive", bytes, sha256}}' \
  "$evidence/archive.json" | api POST /v1/sandboxes --data-binary @- | tee "$evidence/create-archived.json"; echo
check archived no cold
guest archived "[[ \$(cat /workspace/marker) == $run && \$(cat /root/marker) == $run ]]"
boot_log archived
api POST /v1/sandboxes/archived/delete >/dev/null
grep -q '"GET /archive HTTP' "$evidence/store.log"

stop_daemon
for id in cloned archived; do
  grep -q "sbx-boot: bound ${#binaries[@]} guest binaries" "$evidence/sbx-boot-$id.log" \
    || { echo "$id's cold boot did not bind the drive's binaries"; exit 1; }
done
[[ $tools_pmem != true ]] || echo "PASS: the tools drive was a DAX-mounted virtio-pmem device in every guest."
echo "PASS: template $template runs every guest binary from the read-only tools drive, with none left in its rootfs, from its shape snapshot, across a warm pause and resume, and cold booted from a disk snapshot (with a cache drive) and from its archive."
