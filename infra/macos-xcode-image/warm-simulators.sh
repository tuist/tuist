#!/bin/bash
# Boots the iOS simulators customer jobs use most once, waits until the
# guest's first-boot work settles, and shuts each down again, so a job's first
# boot of one of them is a warm boot (seconds, not 40 to 60 s, and about half
# the CPU). Devices ship shut down: an unused one costs only its disk.
#
# The set: on each iOS runtime of the newest iOS major in the image, the
# default-created device named `iPhone <N> Pro` with the highest N, and the one
# named `iPhone <N>` with the highest N; a runtime holding a single device (an
# iPhone Duo-only runtime) warms that one. CI usage of Xcode 27 (accounts per
# destination) puts exactly these first. WARM_DEVICES replaces the rule: entries
# `<runtime>|<device name>`, separated by newlines or `;`, where the runtime is
# its id or the end of it, such as `iOS-26-5|iPhone 17 Pro`.
#
# Runs as admin at the end of a Layer 1 build. infra/runner-image moves the
# device set into runner's home. Devices already warmed (by an earlier build of
# the same bundle) are skipped. One at a time: a first boot alone fills every
# core, so booting several together is slower (measured, see AGENTS.md).
set -euo pipefail
JQ=/opt/homebrew/bin/jq
DEVICES="$HOME/Library/Developer/CoreSimulator/Devices"

# Simulator processes only, so host activity does not hold the settle wait.
simcpu() { ps -A -o %cpu=,comm= | awk '/CoreSimulator/ {s+=$1} END {printf "%d", s}'; }

list=$(xcrun simctl list devices available -j)
if [ -z "${WARM_DEVICES:-}" ]; then
  WARM_DEVICES=$(echo "$list" | $JQ -r '
    .devices | to_entries
    | map(select(.key | test("SimRuntime\\.iOS-[0-9]+-")))
    | (map(.key | capture("iOS-(?<m>[0-9]+)-").m | tonumber) | max) as $major
    | map(select(.key | test("SimRuntime\\.iOS-\($major)-")))[]
    | .key as $rt | .value as $devs
    | if ($devs | length) == 1 then "\($rt)|\($devs[0].name)"
      else
        ([$devs[] | select(.name | test("^iPhone [0-9]+ Pro$"))] | max_by(.name | capture("(?<n>[0-9]+)").n | tonumber) | select(. != null) | "\($rt)|\(.name)"),
        ([$devs[] | select(.name | test("^iPhone [0-9]+$"))] | max_by(.name | capture("(?<n>[0-9]+)").n | tonumber) | select(. != null) | "\($rt)|\(.name)")
      end')
fi
WARM_DEVICES=$(printf '%s' "$WARM_DEVICES" | tr ';' '\n')
[ -n "$WARM_DEVICES" ] || { echo 'warm-simulators: no iOS simulators to warm' >&2; exit 1; }

start=$(date +%s)
while IFS= read -r spec; do
  [ -n "$spec" ] || continue
  rt=${spec%%|*} name=${spec#*|}
  udid=$(echo "$list" | $JQ -r --arg rt "$rt" --arg n "$name" '.devices | to_entries[] | select(.key == $rt or (.key | endswith(".SimRuntime." + $rt))) | .value[] | select(.name == $n) | .udid' | head -n1)
  [ -n "$udid" ] || { echo "warm-simulators: no $name on $rt" >&2; exit 1; }
  # A never-booted device's data is about 18 MB; a warmed one is about 2 GB.
  if [ "$(du -sk "$DEVICES/$udid/data" | cut -f1)" -gt 512000 ]; then echo "warm-simulators: $name ($rt) already warm"; continue; fi
  t0=$(date +%s)
  xcrun simctl bootstatus "$udid" -b >/dev/null
  t1=$(date +%s)
  quiet=0 i=0
  while [ "$quiet" -lt 3 ] && [ "$i" -lt 120 ]; do
    sleep 5; i=$((i + 1))
    if [ "$(simcpu)" -lt 60 ]; then quiet=$((quiet + 1)); else quiet=0; fi
  done
  xcrun simctl shutdown "$udid"
  echo "warm-simulators: $name ($rt, $udid) booted in $((t1 - t0)) s, settled in $(($(date +%s) - t1)) s, data $(du -sh "$DEVICES/$udid/data" | cut -f1)"
done <<< "$WARM_DEVICES"

xcrun simctl shutdown all 2>/dev/null || true
booted=$(xcrun simctl list devices -j | $JQ '[.devices[][] | select(.state != "Shutdown")] | length')
[ "$booted" = 0 ] || { echo "warm-simulators: $booted simulators still booted" >&2; exit 1; }
echo "warm-simulators: done in $(($(date +%s) - start)) s, device set $(du -sh "$HOME/Library/Developer/CoreSimulator" | cut -f1)"
