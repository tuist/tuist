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
exit 1
