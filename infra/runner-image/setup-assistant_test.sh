#!/usr/bin/env bash
# Run as root inside the build VM, after runner has auto-logged in.
# Check the real post-reboot desktop. Explicitly launching Setup Assistant
# with -PostUserCreation replays setup even for users who already finished it.
set -euo pipefail

runner_uid=$(id -u runner)
ready_samples=0
for ((attempt = 0; attempt < 120; attempt++)); do
  if [ "$(stat -f %Su /dev/console)" = runner ] &&
    pgrep -u "$runner_uid" -x Finder >/dev/null &&
    ! pgrep -x 'Setup Assistant' >/dev/null; then
    ready_samples=$((ready_samples + 1))
    if [ "$ready_samples" -ge 5 ]; then
      echo 'PASS: runner desktop is ready without Setup Assistant after reboot'
      exit 0
    fi
  else
    ready_samples=0
  fi
  sleep 1
done

echo 'Runner desktop did not become ready without Setup Assistant within 120 seconds' >&2
echo "Console owner: $(stat -f %Su /dev/console)"
ps -axo pid,ppid,uid,comm | grep -E 'Finder|Setup Assistant|loginwindow' || true
sudo -u runner -H defaults read com.apple.SetupAssistant || true
sudo -u runner -H defaults -currentHost read com.apple.loginwindow TALAppsToRelaunchAtLogin || true
plutil -p '/Users/runner/Library/Group Containers/group.com.apple.loginwindow.persistent-apps/persistantApps' || true
find /Library/Preferences /Users/runner/Library/Preferences /private/var/root/Library/Preferences -name '*.plist' \
  -exec sh -c 'plutil -extract MiniBuddyLaunch raw "$1" >/dev/null 2>&1 && echo "MiniBuddyLaunch set in $1"' _ {} \; 2>/dev/null || true
/usr/bin/log show --last 5m --style compact --info \
  --predicate 'process == "loginwindow" AND (eventMessage CONTAINS[c] "setup" OR eventMessage CONTAINS[c] "restore" OR eventMessage CONTAINS[c] "MiniBuddy")' \
  | tail -n 100 || true
exit 1
