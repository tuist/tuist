#!/bin/bash
# Standing TCC approvals for the `runner` account.
#
#   tcc-approvals.sh wait    wait for runner's login session to create its TCC.db
#   tcc-approvals.sh seed    write the approvals into it and read them back
#   tcc-approvals.sh check   list missing approvals; exit 1 when any are
#   tcc-approvals.sh guest-agent [base-path]  preserve the base agent's grants (root)
#   tcc-approvals.sh screen-capture        grant Screen Recording to the job agents (root)
#   tcc-approvals.sh screen-capture-check  list missing Screen Recording grants (root)
#
# The image build runs `wait` and `seed` while `runner` is logged in, and
# `check` after a further reboot. dispatch-poll.sh runs `check` at boot.
# See infra/runner-image/AGENTS.md for why each row has the shape it has.

set -uo pipefail

# Tahoe keeps runner's database in its Library. macOS 27 moves it to
# /private/var/containers/Data/ProtectedSystem/<id>/Data/Library/Application
# Support/com.apple.TCC/TCC.db, so the database is the one runner's tccd has
# open, and the Library path while that cannot be read (no tccd yet, or
# lsof denied).
TAHOE_DB="/Users/runner/Library/Application Support/com.apple.TCC/TCC.db"
FINDER_REQUIREMENT="X'fade0c000000002c00000001000000060000000200000010636f6d2e6170706c652e66696e64657200000003'"
FINDER_CLIENTS="/Users/runner/actions-runner/bin/Runner.Listener /bin/bash"
SIMULATOR_CLIENT=com.apple.CoreSimulator.SimulatorTrampoline
# Screen Recording is decided by the system database (SIP is off on these
# guests), and replayd alerts on a client's first capture unless runner's
# ScreenCaptureApprovals has already alerted it. The clients are the same
# responsible processes as the Finder rows.
SYSTEM_DB="${TUIST_SYSTEM_TCC_DB:-/Library/Application Support/com.apple.TCC/TCC.db}"
SCREEN_CAPTURE_APPROVALS="${TUIST_SCREEN_CAPTURE_APPROVALS:-/Users/runner/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist}"

resolve_database() {
  local pid path
  if [ -n "${TUIST_TCC_DB:-}" ]; then
    DB="${TUIST_TCC_DB}"
    return
  fi
  for pid in $(/usr/bin/pgrep -u runner -x tccd 2>/dev/null); do
    path="$(/usr/sbin/lsof -Fn -p "${pid}" 2>/dev/null | /usr/bin/sed -n 's/^n//p' | /usr/bin/grep '/com\.apple\.TCC/TCC\.db$' | /usr/bin/head -n1)"
    if [ -n "${path}" ]; then
      DB="${path}"
      return
    fi
  done
  DB="${TAHOE_DB}"
}

wait_for_database() {
  local waited=0
  while [ "${waited}" -lt 300 ]; do
    resolve_database
    if [ "$(stat -f %Su /dev/console)" = runner ] && [ -f "${DB}" ]; then
      echo "tcc-approvals: runner's database is ${DB}"
      return 0
    fi
    sleep 2
    waited=$((waited + 2))
  done
  echo "tcc-approvals: ${DB} did not appear within ${waited}s of runner's login, and runner's tccd has no TCC.db open; macOS may have moved the user TCC database" >&2
  return 1
}

seed() {
  local client
  for client in ${FINDER_CLIENTS}; do
    /usr/bin/sqlite3 -cmd '.timeout 10000' "${DB}" \
      "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, csreq, indirect_object_identifier_type, indirect_object_identifier, indirect_object_code_identity, flags, last_modified) VALUES ('kTCCServiceAppleEvents', '${client}', 1, 2, 3, 1, NULL, 0, 'com.apple.finder', ${FINDER_REQUIREMENT}, 0, CAST(strftime('%s','now') AS INTEGER));" || return 1
  done
  /usr/bin/sqlite3 -cmd '.timeout 10000' "${DB}" \
    "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, csreq, indirect_object_identifier_type, indirect_object_identifier, indirect_object_code_identity, flags, last_modified) VALUES ('kTCCServiceMicrophone', '${SIMULATOR_CLIENT}', 0, 2, 3, 1, NULL, NULL, 'UNUSED', NULL, 0, CAST(strftime('%s','now') AS INTEGER));" || return 1
  check
}

granted() {
  [ "$(/usr/bin/sqlite3 -readonly -cmd '.timeout 5000' "${DB}" "$1" 2>/dev/null)" = 1 ]
}

check() {
  local client missing=""
  [ -f "${DB}" ] || {
    echo "tcc-approvals: ${DB} missing"
    return 1
  }
  for client in ${FINDER_CLIENTS}; do
    granted "SELECT count(*) FROM access WHERE service = 'kTCCServiceAppleEvents' AND client = '${client}' AND client_type = 1 AND auth_value = 2 AND indirect_object_identifier = 'com.apple.finder' AND indirect_object_code_identity IS NOT NULL;" ||
      missing="${missing} finder:${client}"
  done
  granted "SELECT count(*) FROM access WHERE service = 'kTCCServiceMicrophone' AND client = '${SIMULATOR_CLIENT}' AND client_type = 0 AND auth_value = 2;" ||
    missing="${missing} microphone:${SIMULATOR_CLIENT}"
  if [ -n "${missing}" ]; then
    echo "tcc-approvals: missing${missing}"
    return 1
  fi
  echo "tcc-approvals: all approvals present"
}

screen_capture() {
  local client attempt as_runner=()
  for client in ${FINDER_CLIENTS}; do
    # The system tccd can hold the database while the build provisions;
    # sqlite3 then fails with "in prepare, database is locked (5)" despite
    # .timeout (seen in a release build), so retry the write.
    for attempt in 1 2 3 4 5 6; do
      /usr/bin/sqlite3 -cmd '.timeout 10000' "${SYSTEM_DB}" \
        "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, csreq, indirect_object_identifier_type, indirect_object_identifier, indirect_object_code_identity, flags, last_modified) VALUES ('kTCCServiceScreenCapture', '${client}', 1, 2, 4, 1, NULL, 0, 'UNUSED', NULL, 0, CAST(strftime('%s','now') AS INTEGER));" && break
      [ "${attempt}" -lt 6 ] || return 1
      echo "tcc-approvals: system TCC database busy; retrying (${attempt}/6)" >&2
      sleep 5
    done
  done
  # replayd's container appears with its first capture; making it ourselves
  # would skip containermanagerd. replayd rewrites the file from memory, so
  # stop it before editing.
  [ -d "$(dirname "${SCREEN_CAPTURE_APPROVALS}")" ] || {
    echo "tcc-approvals: $(dirname "${SCREEN_CAPTURE_APPROVALS}") missing; capture the screen once first"
    return 1
  }
  /usr/bin/pkill -u runner -x replayd 2>/dev/null || true
  if [ "$(id -u)" = 0 ] && id runner >/dev/null 2>&1; then
    as_runner=(sudo -u runner)
  fi
  # A first capture alerts unless the client was alerted within the hint
  # policy; an alert dated far ahead keeps every capture silent (macOS 27,
  # checked on a runner VM: a date in the past alerted again).
  ${as_runner[@]+"${as_runner[@]}"} /usr/bin/python3 - "${SCREEN_CAPTURE_APPROVALS}" ${FINDER_CLIENTS} <<'PY' || return 1
import datetime
import os
import plistlib
import sys

path, clients = sys.argv[1], sys.argv[2:]
approvals = {}
if os.path.exists(path):
    with open(path, 'rb') as file:
        approvals = plistlib.load(file)
alerted = datetime.datetime(2100, 1, 1)
for client in clients:
    approvals[client] = {
        'kScreenCaptureAlertableUsageCount': 1,
        'kScreenCaptureApprovalLastAlerted': alerted,
        'kScreenCaptureApprovalLastUsed': alerted,
        'kScreenCapturePrivacyHintDate': alerted + datetime.timedelta(days=30),
        'kScreenCapturePrivacyHintPolicy': 2592000,
    }
with open(path, 'wb') as file:
    plistlib.dump(approvals, file, fmt=plistlib.FMT_BINARY)
PY
  screen_capture_check
}

screen_capture_check() {
  local client missing=""
  for client in ${FINDER_CLIENTS}; do
    [ "$(/usr/bin/sqlite3 -readonly -cmd '.timeout 5000' "${SYSTEM_DB}" "SELECT count(*) FROM access WHERE service = 'kTCCServiceScreenCapture' AND client = '${client}' AND client_type = 1 AND auth_value = 2;" 2>/dev/null)" = 1 ] ||
      missing="${missing} screen-capture:${client}"
  done
  missing="${missing}$(/usr/bin/python3 - "${SCREEN_CAPTURE_APPROVALS}" ${FINDER_CLIENTS} <<'PY'
import datetime
import plistlib
import sys

path, clients = sys.argv[1], sys.argv[2:]
try:
    with open(path, 'rb') as file:
        approvals = plistlib.load(file)
except (OSError, plistlib.InvalidFileException):
    approvals = {}
# plistlib dates are naive UTC.
now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
for client in clients:
    hint = approvals.get(client, {}).get('kScreenCapturePrivacyHintDate')
    if not isinstance(hint, datetime.datetime) or hint <= now:
        print(' screen-capture-alert:' + client, end='')
PY
)"
  if [ -n "${missing}" ]; then
    echo "tcc-approvals: missing${missing}"
    return 1
  fi
  echo "tcc-approvals: Screen Recording granted"
}

guest_agent() {
  /usr/bin/python3 - "$1" <<'PY'
import os
import re
import sqlite3
import subprocess
import sys
import tempfile
import time

original = os.path.realpath(sys.argv[1])
replacement = '/opt/tuist/tart-guest-agent'
signature = subprocess.run(['/usr/bin/codesign', '-dr', '-', replacement],
                           capture_output=True, text=True, check=True)
requirement = re.search(r'(?:# )?designated => (.+)', signature.stdout + signature.stderr).group(1)
with tempfile.TemporaryDirectory() as directory:
    path = os.path.join(directory, 'requirement.bin')
    subprocess.run(['/usr/bin/csreq', '-r', '=' + requirement, '-b', path], check=True)
    with open(path, 'rb') as file:
        csreq = file.read()

# Keep exactly the permissions the base image already gave its agent, but
# bind them to the replacement's actual code signature rather than its signer.
with sqlite3.connect('/Library/Application Support/com.apple.TCC/TCC.db', timeout=10) as db:
    db.row_factory = sqlite3.Row
    rows = db.execute('SELECT * FROM access WHERE client = ? AND client_type = 1 AND auth_value = 2',
                      (original,)).fetchall()
    if not rows:
        raise RuntimeError('The base guest agent has no privacy grants to preserve')
    for row in rows:
        values = dict(row)
        values.update(client=replacement, csreq=csreq, last_modified=int(time.time()))
        columns = ','.join('"' + column + '"' for column in values)
        placeholders = ','.join('?' for _ in values)
        db.execute('INSERT OR REPLACE INTO access (' + columns + ') VALUES (' + placeholders + ')',
                   tuple(values.values()))
        print('tcc-approvals: preserved ' + values['service'] + ' for ' + replacement)
PY
}

case "${1:-}" in
  wait) wait_for_database ;;
  seed) resolve_database && seed ;;
  check) resolve_database && check ;;
  guest-agent) guest_agent "${2:-/opt/homebrew/bin/tart-guest-agent}" ;;
  screen-capture) screen_capture ;;
  screen-capture-check) screen_capture_check ;;
  *)
    echo "usage: $0 wait|seed|check|guest-agent|screen-capture|screen-capture-check" >&2
    exit 64
    ;;
esac
