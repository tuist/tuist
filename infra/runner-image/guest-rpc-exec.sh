#!/bin/sh
# RPC can listen before login, but its commands need the user's bootstrap and
# audit session once Aqua exists (screen capture cannot run in System's session).
# launchctl needs root to enter that session; the command itself remains runner.
exec /usr/bin/sudo -n -E /bin/launchctl asuser "$(/usr/bin/id -u)" \
  /usr/bin/sudo -n -E -u runner -- "$@"
