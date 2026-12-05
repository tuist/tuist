#!/usr/bin/env bash
# Puts the sandbox data directory on an encrypted filesystem: XFS with reflinks
# (template and snapshot clones need them) on LUKS2 aes-xts on a loop device
# over a sparse file beside the directory. Run it as root in the host's
# mount namespace before sandboxd starts, on every boot: the key is never
# written to the node, so nothing else reopens the volume after a reboot.
#
#   provision-sandbox-filesystem <root> <size GB> [mapping name] < key
#
# The key is the base64 of 32 random bytes, on stdin. It stays in this shell's
# memory and reaches cryptsetup on stdin, never in argv or on disk. The size
# applies only when the volume is created; an existing one keeps its size.
set -euo pipefail
root=${1:-/data/sandboxes}
size_gb=${2:-0}
name=${3:-tuist-sandboxes}
[[ $EUID == 0 ]] || { echo 'Run as root on the sandbox host.' >&2; exit 1; }
[[ "$root" =~ ^/[a-zA-Z0-9/_-]+$ && "$root" != / && "$size_gb" =~ ^[0-9]+$ && "$name" =~ ^[a-z0-9-]+$ ]] || exit 2
for tool in base64 cryptsetup df find findmnt flock losetup mkfs.xfs mount realpath sync truncate; do command -v "$tool" >/dev/null; done
[[ "$(realpath -m "$root")" == "$root" ]] || { echo 'Sandbox path must be canonical, without symlinks.' >&2; exit 1; }

IFS= read -r key_b64 || true
[[ "$(printf '%s' "$key_b64" | base64 -d 2>/dev/null | wc -c)" == 32 ]] ||
  { echo 'Expected the base64 of a 32-byte key on stdin.' >&2; exit 1; }
key() { printf '%s' "$key_b64" | base64 -d; }

image="${root}.img"
mapper="/dev/mapper/$name"
[[ ! -L "$image" ]] || { echo 'Refusing a symlink backing file.' >&2; exit 1; }
exec 9>"${image}.lock"
flock -x 9

backing_loop() { losetup --noheadings --output NAME -j "$image" | head -n 1; }
mapped_device() { cryptsetup status "$name" 2>/dev/null | awk '$1 == "device:" { print $2 }'; }

if findmnt --mountpoint "$root" >/dev/null; then
  loop=$(backing_loop)
  [[ "$(findmnt -n -o SOURCE --mountpoint "$root")" == "$mapper" && -n "$loop" && "$(mapped_device)" == "$loop" ]] ||
    { echo 'Existing mount is not this encrypted sandbox volume.' >&2; exit 1; }
  printf 'Encrypted sandbox filesystem already mounted at %s\n' "$root"
  exit 0
fi

# Anything in the directory while the volume is not mounted was written in
# plaintext: sandboxes from before encryption, or a daemon that started without
# its volume. Drain the node (paused sandboxes archived) and remove it first.
mkdir -p "$root"
# With CLEAR_PLAINTEXT_CACHES=1 (set when the node is opted in), a node that
# has no volume yet first loses what is disposable there: template copies and
# the installer's staging directory (left behind, empty, by every install),
# shape snapshots, the blob cache, prepared checkouts and cache images, which
# the installer and daemon rebuild on the volume. Only when no jail and no
# disk snapshot holds a file and nothing is mounted below the directory:
# those hold sandboxes, which the drain must have archived. Anything else
# still refuses below.
if [[ ! -e "$image" && "${CLEAR_PLAINTEXT_CACHES:-}" == 1 ]] &&
  [[ -z $(find "$root/jail" "$root/snapshots" ! -type d -print -quit 2>/dev/null) ]] &&
  [[ -z $({ findmnt -rn -o TARGET 2>/dev/null || true; } | awk -v r="$root/" 'index($0, r) == 1') ]]; then
  for entry in templates template-staging blobs checkouts cache-images jail snapshots .unencrypted; do
    rm -rf --one-file-system -- "${root:?}/$entry"
  done
fi
[[ -z $(find "$root" -mindepth 1 -maxdepth 1 -print -quit) ]] ||
  { echo 'Sandbox directory must be empty: drain the node and remove its plaintext sandboxes first.' >&2; exit 1; }

if [[ ! -f "$image" ]]; then
  [[ ! -e "$image" && ! -e "$image.new" ]] || { echo 'Existing storage requires inspection.' >&2; exit 1; }
  (( size_gb >= 64 )) || { echo 'Creating the volume needs a size of at least 64 GB.' >&2; exit 2; }
  # The file is sparse, so it reserves nothing and size_gb is only a cap: ask
  # for the host's floor, not the cap. Requiring the cap free refused every
  # production runner (2026-12-04: 237 to 326 GB free, most of it CI's), and
  # sandboxes would not get that room anyway, since the server keeps the
  # kubelet's 15% free at placement as it does on a plaintext directory.
  available=$(df -B1 --output=avail "$(dirname "$root")" | tail -1 | tr -d ' ')
  (( available >= 40 * 1000000000 )) ||
    { echo 'Insufficient space: creating the volume needs 40 GB free on the host.' >&2; exit 1; }
  new_loop=""
  cleanup() {
    cryptsetup close "$name-new" 2>/dev/null || true
    [[ -z "$new_loop" ]] || losetup -d "$new_loop" 2>/dev/null || true
    rm -f "$image.new"
  }
  trap cleanup EXIT
  # Sparse: the host's /data counts only the blocks sandboxes hold, and
  # discards (below) hand deleted ones back. A preallocated file counted all of
  # it, which put staging's runner under the cache agent's disk guard
  # (2026-12-02) and took the node out of CI and sandbox placement. The server's
  # disk budget caps what sandboxes write; the check above leaves the host room
  # for all of it. Whole MiB: LUKS2 with 4096-byte sectors refuses a device that
  # is not a multiple of them, which most decimal GB sizes are not (70 GB is not).
  truncate -s "$((size_gb * 1000000000 / 1048576 * 1048576))" "$image.new"
  chmod 600 "$image.new"
  # 4 KiB loop blocks: with the default 512, direct I/O through the loop to
  # XFS on md cut sequential writes to about 1 GB/s and added ~25 µs to each
  # 4 KiB read on a runner (2026-12-03), with or without LUKS on top. With
  # 4096, LUKS matched the same loop unencrypted.
  new_loop=$(losetup --find --show --direct-io=on --sector-size 4096 "$image.new")
  # The key is already uniformly random, so PBKDF2 at 1000 iterations, as Kura's volumes.
  key | cryptsetup luksFormat -q --type luks2 --pbkdf pbkdf2 --pbkdf-force-iterations 1000 \
    --cipher aes-xts-plain64 --key-size 512 --sector-size 4096 --key-file - "$new_loop"
  key | cryptsetup open --key-file - "$new_loop" "$name-new"
  mkfs.xfs -q -K -m reflink=1 "/dev/mapper/$name-new"
  cryptsetup close "$name-new"
  losetup -d "$new_loop"
  new_loop=""
  sync "$image.new"
  mv "$image.new" "$image"
  trap - EXIT
fi

loop=$(backing_loop)
[[ -n "$loop" ]] || loop=$(losetup --find --show --direct-io=on --sector-size 4096 "$image")
cryptsetup isLuks "$loop" || { echo 'Backing file is not a LUKS volume; refusing to touch it.' >&2; exit 1; }
# Discards pass through dm-crypt and the loop device, which punches them out of
# the backing file. They reveal which blocks are free, never their contents.
if [[ -z "$(mapped_device)" ]]; then
  key | cryptsetup open --allow-discards --key-file - "$loop" "$name" ||
    { echo 'The key does not open this volume.' >&2; exit 1; }
fi
[[ "$(mapped_device)" == "$loop" ]] || { echo "Mapping $name is not backed by this volume." >&2; exit 1; }
mount -t xfs -o nodev,nosuid,noatime,discard "$mapper" "$root"
findmnt --mountpoint "$root" --types xfs >/dev/null
printf 'Encrypted sandbox filesystem ready at %s\n' "$root"
