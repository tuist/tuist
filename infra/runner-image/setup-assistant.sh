#!/usr/bin/env bash
# Run as root after runner's first auto-login, before the final image reboot.
set -euo pipefail

runner_uid=$(id -u runner)
if [ "$(stat -f %Su /dev/console)" != runner ]; then
  echo 'The runner user does not own the desktop' >&2
  exit 1
fi

# Let loginwindow finish starting the session first. While MiniBuddyLaunch is
# set it launches Setup Assistant itself, and a launch racing ours SIGTERMed
# `open` 1.5 s in (macOS 27, guest RPC ready 7 s earlier).
for ((attempt = 0; attempt < 60; attempt++)); do
  pgrep -u "$runner_uid" -x Finder >/dev/null && break
  sleep 1
done
sleep 10

stop_setup_assistant() {
  pgrep -u "$runner_uid" -x 'Setup Assistant' >/dev/null || return 0
  pkill -u "$runner_uid" -x 'Setup Assistant'
  for ((attempt = 0; attempt < 20; attempt++)); do
    pgrep -u "$runner_uid" -x 'Setup Assistant' >/dev/null || return 0
    sleep 1
  done
  echo 'Setup Assistant did not stop' >&2
  exit 1
}

# Stop any already-running assistant before replacing its cached skip list.
# It writes preferences on exit, so do not race that write with provisioning.
stop_setup_assistant

# These VMs are unmanaged: macOS removes hand-written managed preferences
# at login. Restore the staged skip list for this one provisioning run, then
# let Setup Assistant persist its own completion state before taking the image.
for directory in '/Library/Managed Preferences' '/Library/Managed Preferences/runner'; do
  install -d -m 0755 "$directory"
  install -m 0644 /Library/Preferences/com.apple.SetupAssistant.managed.plist \
    "$directory/com.apple.SetupAssistant.managed.plist"
done

run_setup_assistant() {
  launchctl asuser "$runner_uid" sudo -u runner -H open -W \
    '/System/Library/CoreServices/Setup Assistant.app' \
    --args -MiniBuddyYes -PostUserCreation &
  setup_pid=$!
  trap 'kill "$setup_pid" 2>/dev/null || true' EXIT
  for ((attempt = 0; attempt < 120; attempt++)); do
    kill -0 "$setup_pid" 2>/dev/null || break
    sleep 1
  done
  if kill -0 "$setup_pid" 2>/dev/null; then
    echo 'Setup Assistant did not finish unattended within 120 seconds' >&2
    exit 1
  fi
  local status=0
  wait "$setup_pid" || status=$?
  trap - EXIT
  return "$status"
}

# A signal (exit status above 128) means something else ended our launch,
# such as loginwindow's own; any other failure is real.
status=0
run_setup_assistant || status=$?
if [ "$status" -gt 128 ]; then
  echo "Setup Assistant launch ended by signal $((status - 128)); retrying once"
  stop_setup_assistant
  sleep 5
  status=0
  run_setup_assistant || status=$?
fi
if [ "$status" -ne 0 ]; then
  echo "Setup Assistant exited with status $status" >&2
  exit "$status"
fi
if pgrep -u "$runner_uid" -x 'Setup Assistant' >/dev/null; then
  echo 'Setup Assistant is still running' >&2
  exit 1
fi

# shutdown does not log out through loginwindow. Its saved session can still
# name Setup Assistant after it exits, reopening onboarding on the next boot.
# Clear both storage formats before cloning this provisioning session.
sudo -u runner -H defaults -currentHost write com.apple.loginwindow TALAppsToRelaunchAtLogin -array
rm -f '/Users/runner/Library/Group Containers/group.com.apple.loginwindow.persistent-apps/persistantApps'

# loginwindow launches Setup Assistant at every login while a MiniBuddyLaunch
# preference is set (macOS 27 reopened it on the Apple Account pane). Its domain
# is not documented, so clear it from every preferences file that carries it.
while IFS= read -r -d '' plist; do
  plutil -extract MiniBuddyLaunch raw "$plist" >/dev/null 2>&1 || continue
  echo "Clearing MiniBuddyLaunch in $plist"
  sudo -u "$(stat -f %Su "$plist")" defaults delete "${plist%.plist}" MiniBuddyLaunch
done < <(find /Library/Preferences /Users/runner/Library/Preferences /private/var/root/Library/Preferences \
  -name '*.plist' -print0 2>/dev/null)
echo 'PASS: Setup Assistant completed unattended'
