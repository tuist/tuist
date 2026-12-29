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
if pgrep -u "$runner_uid" -x 'Setup Assistant' >/dev/null; then
  echo 'loginwindow already started Setup Assistant; stopping it'
fi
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
  # A hang is the same flaky launch: return so the caller stops it and retries.
  if kill -0 "$setup_pid" 2>/dev/null; then
    echo 'Setup Assistant did not finish unattended within 120 seconds' >&2
    kill "$setup_pid" 2>/dev/null || true
    wait "$setup_pid" 2>/dev/null || true
    trap - EXIT
    return 124
  fi
  local status=0
  wait "$setup_pid" || status=$?
  trap - EXIT
  return "$status"
}

# The launch is flaky on macOS 27 while loginwindow starts the session: one
# build passed, one had `open` SIGTERMed, one got LaunchServices error -600.
# Retry, then carry on: the post-reboot desktop check gates the image.
for ((launch = 1; launch <= 3; launch++)); do
  status=0
  run_setup_assistant || status=$?
  [ "$status" -eq 0 ] && break
  echo "Setup Assistant launch $launch exited with status $status"
  stop_setup_assistant
  sleep 10
done
if [ "$status" -ne 0 ]; then
  echo 'WARNING: Setup Assistant did not complete; the post-reboot check decides'
fi
stop_setup_assistant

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
  owner=$(stat -f %Su "$plist")
  # defaults cannot address a ByHost file by path ("Domain not found");
  # use -currentHost for those, and edit the file directly as a fallback.
  case "$plist" in
    */ByHost/*)
      domain=$(basename "$plist" .plist)
      sudo -u "$owner" -H defaults -currentHost delete "${domain%.*}" MiniBuddyLaunch 2>/dev/null ||
        /usr/libexec/PlistBuddy -c 'Delete :MiniBuddyLaunch' "$plist" || true
      ;;
    *)
      sudo -u "$owner" -H defaults delete "${plist%.plist}" MiniBuddyLaunch 2>/dev/null ||
        /usr/libexec/PlistBuddy -c 'Delete :MiniBuddyLaunch' "$plist" || true
      ;;
  esac
  if plutil -extract MiniBuddyLaunch raw "$plist" >/dev/null 2>&1; then
    echo "WARNING: MiniBuddyLaunch is still set in $plist; the post-reboot check decides"
  fi
done < <(find /Library/Preferences /Users/runner/Library/Preferences /private/var/root/Library/Preferences \
  -name '*.plist' -print0 2>/dev/null)

# Background-item notices ("App Background Activity", "Multiple Extensions
# Added") pile up on the desktop: the build's own agents post three, and every
# boot posts one for Xcode's extensions. backgroundtaskmanagementd delivers
# them through runner's BTM agent; with it disabled the daemon logs that the
# connection failed and posts nothing, while login items still load. Turning
# the sender off in notification settings did not stop them (macOS 27).
# From the build's SSH session the gui domain refuses the disable, even
# through asuser (125: Domain does not support specified action). Then record
# it in launchd's per-user overrides, which it applies at the next boot.
btm_label=com.apple.backgroundtaskmanagement.agent
if ! launchctl disable "gui/$runner_uid/$btm_label" 2>/dev/null; then
  defaults write "/private/var/db/com.apple.xpc.launchd/disabled.$runner_uid" "$btm_label" -bool true
  chown root:wheel "/private/var/db/com.apple.xpc.launchd/disabled.$runner_uid.plist"
  chmod 644 "/private/var/db/com.apple.xpc.launchd/disabled.$runner_uid.plist"
fi
launchctl bootout "gui/$runner_uid/$btm_label" 2>/dev/null || true

# Drop the notices already posted, with usernoted stopped so it cannot keep
# them in memory and write them back.
notifications='/Users/runner/Library/Group Containers/group.com.apple.usernoted/db2/db'
if [ -f "$notifications" ]; then
  pkill -u "$runner_uid" -x NotificationCenter 2>/dev/null || true
  pkill -u "$runner_uid" -x usernoted 2>/dev/null || true
  sudo -u runner sqlite3 -cmd '.timeout 10000' "$notifications" \
    "DELETE FROM record WHERE app_id IN (SELECT app_id FROM app WHERE identifier = 'com.apple.btmnotificationagent');"
fi
echo 'Setup Assistant provisioning finished'
