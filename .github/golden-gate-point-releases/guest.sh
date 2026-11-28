#!/bin/bash
# Runs in a vanilla macOS guest: writes files into APFS images on the
# custom-cache share (the production cache volume format), into plain files
# on the share and onto the root disk, evicts the guest's cache, and counts
# the files that no longer match. ROUND only labels the output.
round="${1:-idle}"
share="/Volumes/My Shared Files/custom-cache"
ver="$(sw_vers -productVersion) ($(sw_vers -buildVersion))"
sudo_() { printf 'admin\n' | sudo -S -p '' "$@"; }

src=/tmp/gg-src; rm -rf "$src"; mkdir -p "$src"
for i in $(seq 1 400); do head -c $((RANDOM % 6000 + 20)) /dev/urandom > "$src/f$i"; done
(cd "$src" && shasum -a 256 f*) > /tmp/gg-src.sum

check() {
  local bad
  bad=$(cd "$1" && shasum -a 256 -c /tmp/gg-src.sum 2>/dev/null | grep -vc ': OK$')
  echo "RESULT $ver $round | $2: bad=$bad of 400"
}
now() { perl -MTime::HiRes=time -e 'printf "%.2f", time'; }
# fullsync DIR issues F_FULLFSYNC (fcntl 51) on every file in DIR, which also
# flushes the device under the volume: here, the disk image on the share.
fullsync() { perl -e 'for (@ARGV) { open(my $f, "<", $_) or next; fcntl($f, 51, 0) }' "$1"/f*; }
run_into() {
  local d="$1" l="$2" t0
  rm -rf "$d/cp" "$d/pc"; mkdir -p "$d/cp" "$d/pc"
  t0=$(now)
  cp "$src"/f* "$d/cp/"; [ -n "${FULLSYNC:-}" ] && fullsync "$d/cp"; sync
  echo "TIMING $ver $round | $l | cp+flush $(echo "$(now)-$t0" | bc)s"
  sudo_ purge; check "$d/cp" "$l | cp after purge"
  t0=$(now)
  (cd "$src" && ls | xargs -P 16 -I{} cp {} "$d/pc/{}")
  echo "TIMING $ver $round | $l | parallel cp $(echo "$(now)-$t0" | bc)s"
  check "$d/pc" "$l | parallel cp"
  [ -n "${FULLSYNC:-}" ] && fullsync "$d/pc"; sync; sudo_ purge; check "$d/pc" "$l | parallel cp after purge"
}

if [ "${round%%-*}" = pressure ]; then
  memory_pressure -l warn > /tmp/gg-pressure.log 2>&1 &
  pressure=$!; trap 'kill $pressure 2>/dev/null' EXIT; sleep 20
fi

img="$share/x-$round"; mkdir -p "$img"
# FORMATS lists the kinds to try in turn, three of each, interleaved so every
# kind sees the same host load.
formats="${2:-sparse}"
# Every kind is the production sparseimage on the share; only the way the
# guest mounts and flushes it changes:
#   sparse    hdiutil attach as tuist-cache-volume does (the control)
#   nocache   hdiutil attach -nocache
#   sync      attached without mounting, then mounted with -o sync
#   fullsync  hdiutil attach, F_FULLFSYNC on every file before reading back
# After each image is detached, the guest attaches it again read-only and
# checks it (what a later job would see), and keeps it on the share so the
# host can check the file itself (host.sh host_check).
cp /tmp/gg-src.sum "$img/src.sum"
# attach_kind KIND IMAGE MOUNTPOINT mounts IMAGE; on failure it prints the
# tools' own output on stdout, prefixed for the RESULT line.
attach_kind() {
  local out dev
  case "$1" in
    nocache) out=$(hdiutil attach "$2" -nocache -owners off -nobrowse -mountpoint "$3" 2>&1) || { echo "$out"; return 1; } ;;
    sync)
      out=$(hdiutil attach "$2" -nomount -owners off 2>&1) || { echo "$out"; return 1; }
      # The APFS volume is the last device hdiutil lists.
      dev=$(printf '%s\n' "$out" | awk '/^\/dev\/disk/ { d = $1 } END { print d }')
      out="$out | mount $dev: $(sudo_ mount -t apfs -o sync,noowners,nobrowse "$dev" "$3" 2>&1)" \
        && mount | grep -q " $3 " || { echo "$out"; hdiutil detach "${dev%s*}" -force -quiet 2>/dev/null; return 1; } ;;
    *) out=$(hdiutil attach "$2" -owners off -nobrowse -mountpoint "$3" 2>&1) || { echo "$out"; return 1; } ;;
  esac
}
for n in 1 2 3; do
  for kind in $formats; do
    m="/tmp/gg-m-$kind-$n"; mkdir -p "$m"
    f="$img/$kind-$n.sparseimage"
    hdiutil create -size 100g -fs APFS -volname T -type SPARSE -quiet "$f" || { echo "RESULT $ver $round | $kind #$n: create failed"; continue; }
    t0=$(now)
    if err=$(attach_kind "$kind" "$f" "$m"); then
      echo "TIMING $ver $round | $kind #$n attach $(echo "$(now)-$t0" | bc)s"
      if [ "$kind" = fullsync ]; then FULLSYNC=1 run_into "$m" "$kind #$n on share"; else run_into "$m" "$kind #$n on share"; fi
      hdiutil detach "$m" -force -quiet
      sudo_ purge
      if hdiutil attach "$f" -readonly -owners off -nobrowse -mountpoint "$m" -quiet; then
        check "$m/cp" "$kind #$n reattached | cp"; check "$m/pc" "$kind #$n reattached | parallel cp"
        hdiutil detach "$m" -force -quiet
      else
        echo "RESULT $ver $round | $kind #$n: reattach failed"
      fi
    else
      echo "RESULT $ver $round | $kind #$n: attach failed: $(printf '%s' "$err" | tr '\n' ' ' | cut -c1-400)"
    fi
  done
done
# One plain 256 MB file on the share, written by 16 writers at once in 256 KB
# chunks at their own offsets, the way an image's backing file is written.
# No disk image involved. Three ways to start the file:
#   one-new    empty; the writes extend it
#   one-holes  truncated to full size first (all holes)
#   one-dense  filled with zeros first
# Counts the chunks that differ after sync and purge; the host checks the
# same file again (host.sh host_check).
chunks() { perl -MDigest::SHA=sha256_hex -e 'open(F, "<", $ARGV[0]) or exit 1; binmode F; my $i = 0; while (read(F, my $b, 262144)) { print "$i ", sha256_hex($b), "\n"; $i++ }' "$1"; }
big=/tmp/gg-big; [ -f "$big" ] || { head -c 268435456 /dev/urandom > "$big"; chunks "$big" > /tmp/gg-big.ref; }
cp /tmp/gg-big.ref "$img/one-ref.txt"
for n in 1 2 3; do
  for kind in one-new one-holes one-dense; do
    f="$img/$kind-$n.bin"; rm -f "$f"
    case "$kind" in
      one-new) : > "$f" ;;
      one-holes) : > "$f"; perl -e 'truncate($ARGV[0], 268435456) or die' "$f" ;;
      one-dense) head -c 268435456 /dev/zero > "$f" ;;
    esac
    sync; t0=$(now)
    seq 0 1023 | xargs -P 16 -I{} dd if="$big" of="$f" bs=262144 skip={} seek={} count=1 conv=notrunc 2>/dev/null
    echo "TIMING $ver $round | $kind #$n parallel write $(echo "$(now)-$t0" | bc)s"
    bad=$(chunks "$f" | diff /tmp/gg-big.ref - | grep -c '^>')
    echo "RESULT $ver $round | $kind #$n plain file on share | parallel write: bad=$bad of 1024 chunks"
    sync; sudo_ purge
    bad=$(chunks "$f" | diff /tmp/gg-big.ref - | grep -c '^>')
    echo "RESULT $ver $round | $kind #$n plain file on share | after purge: bad=$bad of 1024 chunks"
  done
done
run_into "$img/plain" "plain files on share"
run_into "/tmp/gg-root" "root disk"
rm -rf "$img/plain" /tmp/gg-root
