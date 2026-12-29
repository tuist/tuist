#!/usr/bin/env bash
# Runs provision-sandbox-filesystem.sh against fake host tools. Run as root
# (the script refuses otherwise), in a container or a disposable machine.
set -euo pipefail
[[ $EUID == 0 ]] || { echo 'Run as root, in a disposable container.' >&2; exit 1; }
script=$(realpath "$(dirname "$0")/provision-sandbox-filesystem.sh")
scratch=$(mktemp -d /tmp/tuist-sandbox-provision-XXXXXX)
export PROVISION_TEST_ROOT="$scratch"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/bin" "$scratch/state"
touch "$scratch/calls"
cat > "$scratch/bin/tool" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
s=$PROVISION_TEST_ROOT/state
name=${0##*/}
printf '%s\n' "$name $*" >> "$PROVISION_TEST_ROOT/calls"
case "$name" in
  df) printf 'Avail\n%s\n' "${PROVISION_TEST_AVAILABLE:-500000000000}" ;;
  truncate) : > "${@: -1}" ;;
  mkfs.xfs) touch "$s/formatted" ;;
  losetup)
    case "$1" in
      --noheadings) [[ -f "$s/loop" ]] && cat "$s/loop" || true ;;
      --find) printf '%s\n' "${@: -1}" > "$s/loop-file"; echo /dev/loop7 | tee "$s/loop" ;;
      -d) rm -f "$s/loop" ;;
    esac ;;
  cryptsetup)
    case "$1" in
      luksFormat) cat > "$s/luks-key"; [[ ! -f "$s/loop-file" ]] || printf 'LUKS\n' > "$(cat "$s/loop-file")" ;;
      isLuks) [[ "$(head -c 4 "$(cat "$s/loop-file")" 2>/dev/null)" == LUKS ]] ;;
      open) cat > "$s/open-key"; cmp -s "$s/open-key" "$s/luks-key" || exit 2; echo "${@: -2:1}" > "$s/mapped-${@: -1}" ;;
      close) rm -f "$s/mapped-$2" ;;
      status) [[ -f "$s/mapped-$2" ]] || exit 4; echo "  device:  $(cat "$s/mapped-$2")" ;;
    esac ;;
  mount) echo "${@: -2:1}" > "$s/mounted" ;;
  findmnt)
    [[ -f "$s/mounted" ]] || exit 1
    [[ " $* " != *' SOURCE '* ]] || cat "$s/mounted" ;;
esac
SH
chmod +x "$scratch/bin/tool"
for tool in df truncate mkfs.xfs losetup cryptsetup mount findmnt; do ln -s tool "$scratch/bin/$tool"; done
export PATH="$scratch/bin:$PATH"

root="$scratch/sandboxes"
key=$(head -c 32 /dev/urandom | base64)
other=$(head -c 32 /dev/urandom | base64)
run() { printf '%s\n' "$1" | bash "$script" "$root" "${2:-100}" > "$scratch/output" 2>&1; }
reject() { if run "$@"; then echo "Expected refusal: $3" >&2; cat "$scratch/output"; exit 1; fi; }

reject "not-a-key" 100 'malformed key'
reject "$(head -c 16 /dev/urandom | base64)" 100 'short key'
[[ ! -e "$root.img" ]]

mkdir -p "$root"; echo plaintext > "$root/leftover"
reject "$key" 100 'plaintext data in the directory'
[[ $(cat "$root/leftover") == plaintext && ! -e "$root.img" ]]
rm "$root/leftover"

# Clearing caches never touches a jail or snapshot that holds a file, nor
# anything it does not know.
mkdir -p "$root/templates/default/sha-1" "$root/template-staging" "$root/blobs" "$root/jail/firecracker/sbx1" "$root/snapshots"
touch "$root/templates/default/sha-1/rootfs.ext4" "$root/blobs/b" "$root/.unencrypted" "$root/jail/firecracker/sbx1/workspace.ext4"
CLEAR_PLAINTEXT_CACHES=1 reject "$key" 100 'a jail holding a sandbox'
[[ -f "$root/jail/firecracker/sbx1/workspace.ext4" && -f "$root/blobs/b" && ! -e "$root.img" ]]
rm "$root/jail/firecracker/sbx1/workspace.ext4"; touch "$root/unknown"
CLEAR_PLAINTEXT_CACHES=1 reject "$key" 100 'an unknown entry'
[[ -f "$root/unknown" && ! -e "$root/templates" && ! -e "$root/template-staging" && ! -e "$root/jail" && ! -e "$root.img" ]]
rm "$root/unknown"; mkdir -p "$root/blobs"; touch "$root/blobs/b"
reject "$key" 100 'caches without CLEAR_PLAINTEXT_CACHES'
[[ -f "$root/blobs/b" ]]; rm -r "$root/blobs"

reject "$key" 10 'size below 64 GB'
PROVISION_TEST_AVAILABLE=39000000000 reject "$key" 100 'less than the host floor of 40 GB free'
[[ ! -e "$root.img" && ! -e "$root.img.new" ]]

# Sparse: less free space than the cap is enough, as long as the host floor is.
# The installer's empty staging directory, on every node that ever installed a
# template, is cleared rather than refused (rdtw5, 2026-12-04).
mkdir -p "$root/template-staging"
touch "$root/template-staging/template-digests"
CLEAR_PLAINTEXT_CACHES=1 PROVISION_TEST_AVAILABLE=60000000000 run "$key" || { cat "$scratch/output"; exit 1; }
[[ -f "$root.img" && ! -e "$root.img.new" && $(stat -c %a "$root.img") == 600 ]]
[[ $(grep -c '^cryptsetup luksFormat ' "$scratch/calls") == 1 && $(grep -c '^mkfs.xfs ' "$scratch/calls") == 1 ]]
grep -q '^cryptsetup luksFormat .*--cipher aes-xts-plain64 --key-size 512' "$scratch/calls"
grep -q '^mkfs.xfs -q -K -m reflink=1 /dev/mapper/tuist-sandboxes-new$' "$scratch/calls"
# Sparse, never preallocated, and discards reach it so deleted sandboxes free host space.
grep -q "^truncate -s [0-9]* $root.img.new\$" "$scratch/calls"
! grep -q '^fallocate ' "$scratch/calls"
grep -q "^cryptsetup open --allow-discards --key-file - /dev/loop7 tuist-sandboxes\$" "$scratch/calls"
grep -q '^losetup --find --show --direct-io=on --sector-size 4096 ' "$scratch/calls"
! grep -q '^losetup --find --show --direct-io=on /' "$scratch/calls"
grep -q "^mount -t xfs -o nodev,nosuid,noatime,discard /dev/mapper/tuist-sandboxes $root\$" "$scratch/calls"
# The key reached cryptsetup on stdin as 32 raw bytes, never in argv.
[[ $(stat -c %s "$scratch/state/luks-key") == 32 ]]
cmp -s "$scratch/state/luks-key" <(printf '%s' "$key" | base64 -d)
! grep -qF "$key" "$scratch/calls"

# Already mounted: nothing is formatted, opened or mounted again.
run "$key" || { cat "$scratch/output"; exit 1; }
grep -q 'already mounted' "$scratch/output"
[[ $(grep -c '^cryptsetup luksFormat ' "$scratch/calls") == 1 && $(grep -c '^mount ' "$scratch/calls") == 1 ]]

# After a reboot (no loop, mapping or mount), it reopens without formatting.
rm -f "$scratch/state/mounted" "$scratch/state/loop" "$scratch/state"/mapped-*
run "$key" || { cat "$scratch/output"; exit 1; }
[[ $(grep -c '^cryptsetup luksFormat ' "$scratch/calls") == 1 && $(grep -c '^mkfs.xfs ' "$scratch/calls") == 1 ]]
[[ $(grep -c '^mount ' "$scratch/calls") == 2 ]]

# The wrong key opens nothing and mounts nothing.
rm -f "$scratch/state/mounted" "$scratch/state/loop" "$scratch/state"/mapped-*
reject "$other" 100 'wrong key'
[[ ! -f "$scratch/state/mounted" && $(grep -c '^cryptsetup luksFormat ' "$scratch/calls") == 1 ]]

# A foreign filesystem at the path is refused.
echo /dev/sdz1 > "$scratch/state/mounted"
reject "$key" 100 'foreign mount'
rm "$scratch/state/mounted"

# A backing file that is not LUKS is never formatted over.
printf 'XFS!' > "$root.img"
reject "$key" 100 'backing file without a LUKS header'
[[ $(head -c 4 "$root.img") == 'XFS!' && $(grep -c '^cryptsetup luksFormat ' "$scratch/calls") == 1 ]]

# A symlinked backing file is refused.
mv "$root.img" "$scratch/elsewhere.img"; ln -s "$scratch/elsewhere.img" "$root.img"
reject "$key" 100 'symlink backing file'
echo 'Sandbox provisioning checks passed: key checks, plaintext leftovers, cache clearing, size and space, create, key on stdin only, already mounted, reboot reopen, wrong key, foreign mount, non-LUKS backing file, symlink.'
