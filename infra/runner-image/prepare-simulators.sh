#!/bin/bash
# Creates and boots once each iPhone a cloud simulator is offered as, on the
# image's newest iOS, and shuts it down, for `Tuist.Sandboxes.Devices` to clone.
# Runs as runner in its desktop session: a device keeps the paths of the user
# and folder it first booted in.
#
# They live in a device set of their own, so jobs do not see them. They boot in
# a folder whose name is as long as a simulator's (a UUID), because the server
# rewrites that path in each clone's LaunchServices database in place. Then the
# set moves, and an empty file blocks the path: other files in a clone keep
# naming it, and must not reach the device the clone came from. Both paths and
# the iPhones must match server/lib/tuist/sandboxes: `@prepared` in devices.ex
# and the iOS `@device_choices` in simulators.ex. Its iPads are left out: a
# device takes about 0.75 GB, and all of them would leave a job under 101 GiB
# free of the 100 the image must keep (release 51328156279 had 112).
set -euo pipefail
SET="$HOME/.tuist/simulator-sessions/prepared-0000-0000-0000-000000000000"
PREPARED="$HOME/.tuist/prepared-simulators"
DEVICES=${PREPARE_DEVICES:-"iPhone 18 Pro
iPhone 18 Pro Max
iPhone Air
iPhone 17 Pro
iPhone 17 Pro Max
iPhone 17
iPhone 17e
iPhone 16 Pro
iPhone 16
iPhone 16e"}

sim() { xcrun simctl --set "$SET" "$@"; }
simcpu() { ps -A -o %cpu=,comm= | awk '/CoreSimulator/ {s+=$1} END {printf "%d", s}'; }
# Runs a simctl command for up to $1 seconds. A device short of CPU can take over
# an hour to shut down (release 51779153699). `set -m` gives simctl a process group
# of its own, and the kill takes all of it: a survivor would hold the output
# Packer waits on, and the build would hang instead of failing.
bounded() {
  local limit=$1 pid start; shift; start=$(date +%s)
  set -m; xcrun simctl --set "$SET" "$@" </dev/null >/dev/null & pid=$!; set +m
  while kill -0 "$pid" 2>/dev/null; do
    [ $(($(date +%s) - start)) -lt "$limit" ] || { kill -9 -- "-$pid" || kill -9 "$pid" || true; echo "prepare-simulators: no end within $limit s: $*" >&2; return 1; }
    sleep 1
  done
  wait "$pid"
}

mkdir -p "$SET"
runtime=$(xcrun simctl list runtimes -j | /opt/homebrew/bin/jq -r '[.runtimes[] | select(.isAvailable and .platform == "iOS") | select(.supportedDeviceTypes | length > 1)]
  | max_by(.version | split(".") | map(tonumber)) | .identifier')
echo "prepare-simulators: $runtime"
while IFS= read -r name; do
  t0=$(date +%s)
  udid=$(sim create "$name" "$name" "$runtime")
  # As in the server's boots: PosterBoard's extensions fill the CPU after a boot.
  state="/private/var/tmp/com.apple.CoreSimulator.SimDevice.$udid"
  mkdir -p "$state"
  /usr/libexec/PlistBuddy -c "Add :com.apple.PosterBoard bool true" "$state/disabled.plist" >/dev/null
  bounded 300 bootstatus "$udid" -b
  t1=$(date +%s) quiet=0
  while [ "$quiet" -lt 3 ] && [ $(($(date +%s) - t1)) -lt 180 ]; do
    sleep 5
    if [ "$(simcpu)" -lt 60 ]; then quiet=$((quiet + 1)); else quiet=0; fi
  done
  t2=$(date +%s)
  bounded 120 shutdown "$udid"
  # Siri and speech assets iOS downloaded, 1.1 of the device's 1.8 GB. The
  # server boots clones without the services that use them.
  rm -rf "$SET/$udid/data/private/var/MobileAsset"
  grep -qas "$SET/$udid" "$SET/$udid"/data/var/db/lsd/com.apple.LaunchServices-*.csstore ||
    { echo "prepare-simulators: $name's LaunchServices database does not name its own folder" >&2; exit 1; }
  echo "prepare-simulators: $name booted in $((t1 - t0)) s, settled in $((t2 - t1)) s, shut down in $(($(date +%s) - t2)) s, data $(du -sh "$SET/$udid/data" | cut -f1)"
done <<< "$DEVICES"

mv "$SET" "$PREPARED"
touch "$SET"
# CoreSimulator still holds the set at its old path.
killall -9 com.apple.CoreSimulator.CoreSimulatorService 2>/dev/null || true
echo "prepare-simulators: $(xcrun simctl --set "$PREPARED" list devices -j | /opt/homebrew/bin/jq '[.devices[][] | select(.isAvailable and .state == "Shutdown")] | length') devices, $(du -sh "$PREPARED" | cut -f1)"
