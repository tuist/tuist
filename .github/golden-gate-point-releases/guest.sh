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
attach_kind() { # kind image mountpoint
  local dev
  case "$1" in
    nocache) hdiutil attach "$2" -nocache -owners off -nobrowse -mountpoint "$3" -quiet ;;
    sync)
      # The APFS volume is the slice with the APFS volume type GUID.
      dev=$(hdiutil attach "$2" -nomount -owners off | awk '/41504653-0000-11AA-AA11-00306543ECAC/ { print $1 }' | tail -1)
      [ -n "$dev" ] && sudo_ mount -t apfs -o sync,noowners,nobrowse "$dev" "$3" ;;
    *) hdiutil attach "$2" -owners off -nobrowse -mountpoint "$3" -quiet ;;
  esac
}
for n in 1 2 3; do
  for kind in $formats; do
    m="/tmp/gg-m-$kind-$n"; mkdir -p "$m"
    f="$img/$kind-$n.sparseimage"
    hdiutil create -size 100g -fs APFS -volname T -type SPARSE -quiet "$f" || { echo "RESULT $ver $round | $kind #$n: create failed"; continue; }
    t0=$(now)
    if attach_kind "$kind" "$f" "$m"; then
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
      echo "RESULT $ver $round | $kind #$n: attach failed"
      mount | grep -i disk | tail -3
    fi
  done
done
run_into "$img/plain" "plain files on share"
run_into "/tmp/gg-root" "root disk"
rm -rf "$img/plain" /tmp/gg-root
