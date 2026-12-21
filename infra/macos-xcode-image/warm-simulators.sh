#!/bin/bash
# Boots the iOS simulators customer jobs use most once, waits until the
# guest's first-boot work settles, and shuts each down again, so a job's first
# boot of one of them is a warm boot (seconds, not 40 to 60 s, and about half
# the CPU). Devices ship shut down: an unused one costs only its disk.
#
# The set, as `<runtime>|<device name>` entries separated by newlines or `;`,
# where the runtime is its id or the end of it (`iOS-26-5`); an id also matches
# its variants (`iOS-27-2` matches `iOS-27-2-iPhone19-4`), the exact one first:
#
# - WARM_DEVICES, when set, is the whole set, and a device the image lacks
#   fails the build.
# - Otherwise the default rule's devices on the newest iOS runtime, then
#   WARM_USAGE, the devices CI used on this bundle most-used first (the
#   server's `tuist-runner-warm-simulators` ConfigMap, see
#   Tuist.Runners.WarmSimulators), then the rest of the default rule's devices,
#   warming the first WARM_LIMIT (0: all) the image holds. Devices the image
#   lacks are skipped, so a list from usage never fails the build.
#
# The default rule: on each iOS runtime of the newest iOS major in the image,
# the default-created device named `iPhone <N> Pro` with the highest N, and the
# one named `iPhone <N>` with the highest N; a runtime holding a single device
# (an iPhone Duo-only runtime) warms that one.
#
# Runs as admin at the end of a Layer 1 build. infra/runner-image moves the
# device set into runner's home. Devices already warmed (by an earlier build of
# the same bundle) are skipped and count toward the limit. One at a time: a
# first boot alone fills every core, so booting several together is slower
# (measured, see AGENTS.md).
set -euo pipefail
JQ=/opt/homebrew/bin/jq
DEVICES="$HOME/Library/Developer/CoreSimulator/Devices"
LIMIT=${WARM_LIMIT:-0}

# Simulator processes only, so host activity does not hold the settle wait.
simcpu() { ps -A -o %cpu=,comm= | awk '/CoreSimulator/ {s+=$1} END {printf "%d", s}'; }

list=$(xcrun simctl list devices available -j)
if [ -n "${WARM_DEVICES:-}" ]; then
  strict=true LIMIT=0
else
  strict=false
  # Each default device, tagged 1 when its runtime is the image's newest iOS
  # (the one a `name=` destination and a sandbox's boot resolve to).
  defaults=$(echo "$list" | $JQ -r '
    def ver: capture("iOS-(?<a>[0-9]+)-(?<b>[0-9]+)") | (.a | tonumber) * 1000 + (.b | tonumber);
    .devices | to_entries
    | map(select(.key | test("SimRuntime\\.iOS-[0-9]+-")))
    | (map(.key | capture("iOS-(?<m>[0-9]+)-").m | tonumber) | max) as $major
    | map(select(.key | test("SimRuntime\\.iOS-\($major)-")))
    | (map(.key | ver) | max) as $newest
    | .[]
    | .key as $rt | .value as $devs | (if ($rt | ver) == $newest then 1 else 0 end) as $n
    | if ($devs | length) == 1 then "\($n)\t\($rt)|\($devs[0].name)"
      else
        ([$devs[] | select(.name | test("^iPhone [0-9]+ Pro$"))] | max_by(.name | capture("(?<n>[0-9]+)").n | tonumber) | select(. != null) | "\($n)\t\($rt)|\(.name)"),
        ([$devs[] | select(.name | test("^iPhone [0-9]+$"))] | max_by(.name | capture("(?<n>[0-9]+)").n | tonumber) | select(. != null) | "\($n)\t\($rt)|\(.name)")
      end')
  # The newest runtime's devices go first, ahead of usage: a runtime that just
  # joined the bundle has no usage yet, so the usage list filled the limit with
  # older runtimes' devices and left it cold (iOS 27.3 on bundle-27, 2026-12).
  WARM_DEVICES="$(printf '%s\n' "$defaults" | awk -F'\t' '$1 == 1 {print $2}')
${WARM_USAGE:-}
$(printf '%s\n' "$defaults" | awk -F'\t' '$1 == 0 {print $2}')"
fi
WARM_DEVICES=$(printf '%s' "$WARM_DEVICES" | tr ';' '\n')
[ -n "$(printf '%s' "$WARM_DEVICES" | tr -d '[:space:]')" ] || { echo 'warm-simulators: no iOS simulators to warm' >&2; exit 1; }

start=$(date +%s)
warmed=" "
while IFS= read -r spec; do
  [ -n "$spec" ] || continue
  if [ "$LIMIT" -gt 0 ] && [ "$(echo $warmed | wc -w)" -ge "$LIMIT" ]; then break; fi
  rt=${spec%%|*} name=${spec#*|}
  udid=$(echo "$list" | $JQ -r --arg rt "$rt" --arg n "$name" '
    [.devices | to_entries[]
     | (.key | sub("^.*\\.SimRuntime\\."; "")) as $id
     | select(.key == $rt or $id == $rt or ($id | startswith($rt + "-")))
     | (.key == $rt or $id == $rt) as $exact
     | .value[] | select(.name == $n) | {exact: $exact, udid}]
    | sort_by(.exact | not) | .[0].udid // empty')
  if [ -z "$udid" ]; then
    if $strict; then echo "warm-simulators: no $name on $rt" >&2; exit 1; fi
    echo "warm-simulators: skipping $name on $rt, which this image does not hold"; continue
  fi
  case "$warmed" in *" $udid "*) continue ;; esac
  warmed="$warmed$udid "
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
