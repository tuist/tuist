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
      break
    fi
  else
    ready_samples=0
  fi
  sleep 1
done

if [ "$ready_samples" -ge 5 ]; then
  # The desktop must also come up without background-item notices: the
  # agent that delivers them stays disabled, and none survived the build.
  notifications='/Users/runner/Library/Group Containers/group.com.apple.usernoted/db2/db'
  if launchctl print-disabled "gui/$runner_uid" | grep -Eq '"com\.apple\.backgroundtaskmanagement\.agent" => (disabled|true)'; then
    pending=$(sqlite3 -readonly -cmd '.timeout 5000' "$notifications" \
      "SELECT count(*) FROM record r JOIN app a ON a.app_id = r.app_id WHERE a.identifier = 'com.apple.btmnotificationagent';" 2>/dev/null || echo 0)
    if [ "$pending" = 0 ]; then
      echo 'PASS: no background-item notifications on the runner desktop'
      exit 0
    fi
    echo "$pending background-item notifications are on the runner desktop" >&2
  else
    echo 'The background-item notification agent is not disabled for runner' >&2
  fi
  exit 1
fi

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
