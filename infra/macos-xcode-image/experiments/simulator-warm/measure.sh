#!/bin/bash
# Experiment: in a clone with a new serial, times booting each named simulator
# as the given user: when bootstatus finished, when the guest went quiet
# (simulator processes under 60% CPU for 15 s), and the CPU-seconds until then,
# both for the whole VM and for simulator processes alone. Before measuring,
# boots and deletes a throwaway device on each runtime, so per-runtime first-use
# work is not charged to whichever device comes first. Lines start with SIMWARM.
# Usage: measure.sh <label> '<runtime id>|<device name>'...
set -uo pipefail
JQ=/opt/homebrew/bin/jq
LABEL=$1; shift
now() { perl -MTime::HiRes=time -e 'printf "%.1f", time'; }
cpu() { ps -A -o %cpu= | awk '{s+=$1} END {printf "%d", s}'; }
# Simulator processes only (host CoreSimulator services and runtime processes).
simcpu() { ps -A -o %cpu=,comm= | awk '/CoreSimulator/ {s+=$1} END {printf "%d", s}'; }
udid_of() { xcrun simctl list devices -j | $JQ -r --arg rt "$1" --arg n "$2" '.devices[$rt][]? | select(.name == $n) | .udid' | head -n1; }

# Boots a device and waits until simulator CPU stays under 60% for 15 s (at
# most 360 s). Sets BOOT, QUIET, CS (whole VM) and SCS (simulator only).
run_boot() {
  local u=$1 s c sc quiet=0 i=0
  rm -f /tmp/simwarm-booted
  s=$(now)
  ( xcrun simctl bootstatus "$u" -b >/dev/null 2>&1; now > /tmp/simwarm-booted ) &
  CS=0; SCS=0
  while [ "$quiet" -lt 3 ] && [ "$i" -lt 72 ]; do
    sleep 5; i=$((i + 1)); c=$(cpu); sc=$(simcpu)
    CS=$((CS + c * 5 / 100)); SCS=$((SCS + sc * 5 / 100))
    if [ -f /tmp/simwarm-booted ] && [ "$sc" -lt 60 ]; then quiet=$((quiet + 1)); else quiet=0; fi
  done
  wait
  BOOT=$(perl -e "printf '%.1f', $(cat /tmp/simwarm-booted 2>/dev/null || echo 0) - $s")
  QUIET=$(perl -e "printf '%.1f', $(now) - $s - 15")
  PB=$(xcrun simctl spawn "$u" launchctl print-disabled system 2>/dev/null | grep -c 'PosterBoard" => disabled')
  xcrun simctl shutdown "$u" 2>/dev/null
  sleep 10
}

echo "SIMWARM $LABEL serial $(ioreg -rd1 -c IOPlatformExpertDevice | awk -F'"' '/IOPlatformSerialNumber/{print $4}') user $(id -un)"
# Let the boot settle and the runtimes mount before the first measurement.
sleep 60
xcrun simctl runtime list -j | $JQ -r --arg l "$LABEL" '.[] | "SIMWARM \($l) runtime \(.runtimeIdentifier) \(.kind) \(.mountPath)"'

# One throwaway device per runtime, of the first measured device's type there.
seen=" "
for spec in "$@"; do
  rt=${spec%%|*}
  case "$seen" in *" $rt "*) continue ;; esac
  seen="$seen$rt "
  src=$(udid_of "$rt" "${spec#*|}")
  [ -n "$src" ] || continue
  type=$(xcrun simctl list devices -j | $JQ -r --arg u "$src" '.devices[][] | select(.udid == $u) | .deviceTypeIdentifier')
  tmp=$(xcrun simctl create "preboot-$RANDOM" "$type" "$rt")
  run_boot "$tmp"
  echo "SIMWARM $LABEL preboot $rt ($type): boot ${BOOT}s, quiet at ${QUIET}s, cpu-seconds $CS, sim cpu-seconds $SCS"
  xcrun simctl delete "$tmp"
done

for spec in "$@"; do
  rt=${spec%%|*}
  name=${spec#*|}
  udid=$(udid_of "$rt" "$name")
  [ -n "$udid" ] || { echo "SIMWARM $LABEL missing: $name on $rt"; continue; }
  before=$(du -sh "$HOME/Library/Developer/CoreSimulator/Devices/$udid/data" 2>/dev/null | cut -f1)
  run_boot "$udid"
  echo "SIMWARM $LABEL $name ($rt): data before $before, boot ${BOOT}s, quiet at ${QUIET}s, cpu-seconds $CS, sim cpu-seconds $SCS, PosterBoard disabled $PB"
done
