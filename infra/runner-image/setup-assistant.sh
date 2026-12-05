#!/usr/bin/env bash
# Run as root after runner's first auto-login, before the final image reboot.
set -euo pipefail

runner_uid=$(id -u runner)
if [ "$(stat -f %Su /dev/console)" != runner ]; then
  echo 'The runner user does not own the desktop' >&2
  exit 1
fi

# Stop any already-running assistant before replacing its cached skip list.
# It writes preferences on exit, so do not race that write with provisioning.
if pgrep -u "$runner_uid" -x 'Setup Assistant' >/dev/null; then
  pkill -u "$runner_uid" -x 'Setup Assistant'
  for ((attempt = 0; attempt < 20; attempt++)); do
    pgrep -u "$runner_uid" -x 'Setup Assistant' >/dev/null || break
    sleep 1
  done
  if pgrep -u "$runner_uid" -x 'Setup Assistant' >/dev/null; then
    echo 'Setup Assistant did not stop' >&2
    exit 1
  fi
fi

# These VMs are unmanaged: macOS removes hand-written managed preferences
# at login. Restore the staged skip list for this one provisioning run, then
# let Setup Assistant persist its own completion state before taking the image.
for directory in '/Library/Managed Preferences' '/Library/Managed Preferences/runner'; do
  install -d -m 0755 "$directory"
  install -m 0644 /Library/Preferences/com.apple.SetupAssistant.managed.plist \
    "$directory/com.apple.SetupAssistant.managed.plist"
done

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
wait "$setup_pid"
trap - EXIT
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
