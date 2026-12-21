#!/bin/bash
# Shared simulator VMs: locks the system down for tenant users and creates,
# runs commands as, and removes them. Run as root. See README.md.
#
#   tenants.sh harden              system-wide lockdown (image build)
#   tenants.sh create <name>       new tenant with a never-reused UID
#   tenants.sh exec <name> cmd...  run a command as the tenant
#   tenants.sh admit <name> cmd... the same, if the VM has room (simulator
#                                  create, boot, clone); exits 75 if not
#   tenants.sh remove <name>       kill, delete the user and every file it owns
#   tenants.sh lock-volumes        only root and staff may enter /Volumes
#   tenants.sh grant-control-plane Full Disk Access for tart exec (image
#                                  build, SIP off)
set -euo pipefail

TENANT_UID_MIN=${TENANT_UID_MIN:-600}
TENANT_UID_MAX=${TENANT_UID_MAX:-59999}
HERE=$(cd "$(dirname "$0")" && pwd)
STATE_DIR=/var/db/tuist-tenants
# Directories every user can write to. Tenants may create entries but not list
# or read others' (1733); removal sweeps them for the tenant's files.
SHARED_DIRS=(/private/tmp /private/var/tmp /Users/Shared)
# Every tenant is a member, so ACLs baked in with SIP off can wall tenants out
# of SIP-protected paths macOS keeps world-writable. Outside the tenant range.
TENANT_GROUP=_tuisttenants
TENANT_GROUP_ID=60100
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

die() { echo "tenants.sh: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run as root"

valid_name() { [[ "$1" =~ ^t[a-z0-9]{1,15}$ ]] || die "tenant names match ^t[a-z0-9]{1,15}\$: $1"; }
tenant_uid() { dscl . -read "/Users/$1" UniqueID 2>/dev/null | awk '{print $2}'; }
is_tenant() {
  local uid; uid=$(tenant_uid "$1")
  [ -n "$uid" ] && [ "$uid" -ge "$TENANT_UID_MIN" ] && [ "$uid" -le "$TENANT_UID_MAX" ]
}

# With SIP on, some system writes block instead of failing (escape-test runs
# 49841590464 and 49852222844), so harden gives each 10 s and warns.
bounded() { # what, command...
  local what=$1 out; shift
  out=$(/usr/bin/perl -e 'alarm shift; exec @ARGV' "${BOUND:-10}" "$@" </dev/null 2>&1) ||
    echo "tenants.sh: $what failed or did not finish within ${BOUND:-10} s: $(tail -c 300 <<<"$out" | tr '\n' ' ')" >&2
}

harden() {
  mkdir -p "$STATE_DIR"; chmod 700 "$STATE_DIR"

  # Group nesting gives every local user print-operator rights and the Tart and
  # runner share-point groups. _developer nests staff and admin, which tenants
  # are not in (private primary group, see create).
  dseditgroup -o edit -d localaccounts -t group _lpoperator 2>/dev/null || true
  for g in com.apple.sharepoint.group.1 com.apple.sharepoint.group.2; do
    dseditgroup -o edit -d everyone -t group "$g" 2>/dev/null || true
  done

  for d in "${SHARED_DIRS[@]}"; do chmod 1733 "$d"; done

  # Host shares mount under /Volumes (/Volumes/My Shared Files: the env share
  # holds tuist.env on sandboxes). Only root and staff, which runner and admin
  # are in and tenants are not, may enter it. Simulator runtimes mount under
  # /Library/Developer/CoreSimulator, not here.
  lock_volumes

  # macOS ships world-writable directories without the sticky bit (one tenant
  # could replace another's files in /private/var/db/DiagnosticsReporter) and
  # world-writable files (trustd analytics, spindump's UUID map). Searched as
  # nobody, so only what an unprivileged user reaches. Under SIP some paths
  # stay as Apple ships them; the escape test reports those.
  sudo -u nobody find / -xdev \( -path /dev -o -path /Users \) -prune -o \
    -type d -perm -0002 ! -perm -1000 -print0 2>/dev/null | xargs -0 chmod +t 2>&1 | sed 's/^/tenants.sh: /' >&2 || true
  sudo -u nobody find / -xdev \( -path /dev -o -path /Users \) -prune -o \
    -type f -perm -0002 -print0 2>/dev/null | xargs -0 chmod o-w 2>&1 | sed 's/^/tenants.sh: /' >&2 || true

  # macOS creates /System/Library/AssetsV2/downloadDir world-writable without
  # the sticky bit after every boot, under SIP, where chmod gets EPERM. An
  # inheritable deny on AssetsV2, set here with SIP off, reaches every folder
  # created under it later: tenants can't create, delete or rename in any of
  # them. Daemons are not tenants and are unaffected.
  bounded "creating $TENANT_GROUP" /bin/sh -c "dscl . -read /Groups/$TENANT_GROUP >/dev/null 2>&1 || dseditgroup -o create -i $TENANT_GROUP_ID -r 'Tuist tenants' $TENANT_GROUP"
  local d deny="group:$TENANT_GROUP deny add_file,add_subdirectory,delete_child,delete,writeattr,writeextattr,writesecurity,chown,file_inherit,directory_inherit"
  for d in /System/Library/AssetsV2 /System/Library/AssetsV2/*/ /System/Library/AssetsV2/*/*/; do
    [ -d "$d" ] || continue
    ls -led "$d" | grep -q "group:$TENANT_GROUP deny" && continue
    chmod +a "$deny" "$d" 2>&1 | sed 's/^/tenants.sh: /' >&2 || true
  done

  # Default umask for every launchd user domain (applies from the next boot);
  # exec sets it for commands started before then.
  # With SIP on it never returns, which is why runner-image-sip-on.yml runs
  # harden before turning SIP on; tenants also get 077 from exec.
  bounded "launchctl config user umask (tenants get 077 only through exec)" launchctl config user umask 077

  # Only root may use cron and at: both outlive a tenant's session. With SIP
  # on the write to cron.allow blocks, so the image gets it before SIP goes on;
  # the escape test checks crontab and at.
  bounded "writing cron.allow" /bin/sh -c "printf 'root\\n' > /usr/lib/cron/cron.allow && chmod 644 /usr/lib/cron/cron.allow"
  bounded "writing at.allow" /bin/sh -c "printf 'root\\n' > /usr/lib/cron/at.allow && chmod 644 /usr/lib/cron/at.allow"

  # SSH and Screen Sharing already admit only admin; keep it explicit.
  for g in com.apple.access_ssh com.apple.access_screensharing; do
    bounded "creating $g" /bin/sh -c "dseditgroup -o read '$g' >/dev/null 2>&1 || dseditgroup -o create '$g'"
    # Fails when staff is not a member, which is the state wanted.
    bounded "removing staff from $g" /bin/sh -c "dseditgroup -o edit -d staff -t group '$g' 2>/dev/null || true"
  done
}

# Scrub all base/runner privacy grants (Accessibility, Screen Recording,
# Microphone, PostEvent, AppleEvents) from the system TCC.db so neither
# tart-guest-agent nor any interpreter (/bin/bash, osascript, python3) can pass
# them to a tenant. Keep only Full Disk Access for /opt/tuist/tart-guest-agent
# so root control-plane cleanup (tenants.sh remove) works under SIP, and lock
# that binary to root:staff 0750 so tenants can neither read nor execute it.
# Tenant commands run through dev.tuist.tenant-execd (launched by PID 1 launchd
# with zero TCC grants), so they never inherit this FDA grant. Runs with SIP
# off at image build.
grant_control_plane() {
  local db="/Library/Application Support/com.apple.TCC/TCC.db"
  local agent="/opt/tuist/tart-guest-agent"
  [ -x "$agent" ] || die "missing guest agent: $agent"
  echo "tenants.sh: system TCC.db before scrub:" >&2
  /usr/bin/sqlite3 -cmd '.timeout 10000' "$db" \
    "SELECT service, client_type, client, auth_value FROM access ORDER BY service, client;" >&2
  /usr/bin/sqlite3 -cmd '.timeout 10000' "$db" \
    "DELETE FROM access WHERE client_type = 1 OR client NOT LIKE 'com.apple.%';"
  /usr/bin/sqlite3 -cmd '.timeout 10000' "$db" \
    "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, csreq, indirect_object_identifier_type, indirect_object_identifier, indirect_object_code_identity, flags, last_modified) VALUES ('kTCCServiceSystemPolicyAllFiles', '$agent', 1, 2, 4, 1, NULL, NULL, 'UNUSED', NULL, 0, CAST(strftime('%s','now') AS INTEGER));"
  # runner is in staff and executes tart-guest-agent; tenants are not in staff.
  chown root:staff "$agent"
  chmod 0750 "$agent"
  echo "tenants.sh: system TCC.db after scrub:" >&2
  /usr/bin/sqlite3 -cmd '.timeout 10000' "$db" \
    "SELECT service, client_type, client, auth_value FROM access ORDER BY service, client;"
}

# macOS recreates /Volumes as root:wheel 755 at every boot, so
# dev.tuist.tenant-volumes runs this at load and whenever /Volumes changes.
lock_volumes() {
  chown root:staff /Volumes
  chmod 750 /Volumes
}

next_uid() {
  # UIDs are never reused within a VM's life, so a file a removal missed still
  # belongs to no live tenant.
  local f="$STATE_DIR/last-uid" last
  last=$(cat "$f" 2>/dev/null || echo $((TENANT_UID_MIN - 1)))
  last=$((last + 1))
  while dscl . -search /Users UniqueID "$last" | grep -q . || dscl . -search /Groups PrimaryGroupID "$last" | grep -q .; do
    last=$((last + 1))
  done
  [ "$last" -le "$TENANT_UID_MAX" ] || die "tenant UIDs exhausted; recycle the VM"
  echo "$last" > "$f"
  echo "$last"
}

create() {
  local name=$1 uid home
  valid_name "$name"
  dscl . -read "/Users/$name" >/dev/null 2>&1 && die "user exists: $name"
  dscl . -read "/Groups/$name" >/dev/null 2>&1 && die "group exists: $name"
  mkdir -p "$STATE_DIR"; chmod 700 "$STATE_DIR"
  uid=$(next_uid); home=/Users/$name

  # A private primary group keeps the tenant out of staff, and through it out
  # of _developer. No password: tenants never log in, we start their processes.
  dscl . -create "/Groups/$name"
  dscl . -create "/Groups/$name" PrimaryGroupID "$uid"
  dscl . -create "/Groups/$name" RealName "Tuist tenant $name"
  dscl . -create "/Groups/$name" Password '*'
  dscl . -create "/Users/$name"
  dscl . -create "/Users/$name" UniqueID "$uid"
  dscl . -create "/Users/$name" PrimaryGroupID "$uid"
  dscl . -create "/Users/$name" UserShell /bin/zsh
  dscl . -create "/Users/$name" NFSHomeDirectory "$home"
  dscl . -create "/Users/$name" RealName "Tuist tenant $name"
  dscl . -create "/Users/$name" Password '*'
  dscl . -create "/Users/$name" IsHidden 1
  dscl . -append "/Groups/$TENANT_GROUP" GroupMembership "$name"
  createhomedir -c -u "$name" >/dev/null
  chown -R "$name:$name" "$home"
  chmod 700 "$home"
  echo "$uid"
}

exec_as() {
  local name=$1; shift
  is_tenant "$name" || die "not a tenant: $name"
  # Run through dev.tuist.tenant-execd (a root LaunchDaemon spawned by PID 1
  # launchd with zero TCC grants) so tenant processes never inherit
  # tart-guest-agent's TCC responsibility chain. Fails closed if the daemon is
  # unavailable.
  exec /usr/bin/python3 "$HERE/tenant-execd.py" exec "$name" -- "$@"
}

# Simulator creates, boots and clones saturate the VM for a minute or more, so
# the control plane runs them through here: one at a time, and only while the
# VM has room for another rendering simulator (exit 75 otherwise). What a
# tenant starts by itself is policed by dev.tuist.tenant-watchdog instead.
admit_as() {
  local name=$1; shift
  is_tenant "$name" || die "not a tenant: $name"
  exec /usr/bin/python3 "$HERE/tenant-watchdog.py" admit -- \
    /usr/bin/python3 "$HERE/tenant-execd.py" exec "$name" -- "$@"
}

remove() {
  local name=$1 uid
  valid_name "$name"
  is_tenant "$name" || die "not a tenant: $name"
  uid=$(tenant_uid "$name")

  # LaunchServices keeps the tenant's database in a data vault under its
  # /var/folders directory, which root can't empty with SIP on. Its own
  # LaunchServices can, so delete it while the tenant's domain still runs.
  BOUND=30 bounded "lsregister -delete as $name" /usr/bin/python3 "$HERE/tenant-execd.py" exec "$name" -- "$LSREGISTER" -delete

  # Stop everything the tenant runs, then make sure nothing came back.
  launchctl bootout "user/$uid" 2>/dev/null || true
  launchctl bootout "gui/$uid" 2>/dev/null || true
  for _ in 1 2 3 4 5; do
    pkill -9 -U "$uid" 2>/dev/null || true
    pgrep -U "$uid" >/dev/null || break
    sleep 1
  done
  pgrep -U "$uid" >/dev/null && die "processes of $name survived"

  local userdir
  userdir=$(dirname "$(sudo -u "$name" getconf DARWIN_USER_DIR)")
  # dirhelper flags the per-user folders sunlnk (no unlink), which rm can't
  # pass; root may clear it, SIP permitting.
  local f
  for f in "$userdir"/0/com.apple.LaunchServices.dv "$userdir"/0 "$userdir"/C "$userdir"/T "$userdir"/X "$userdir"; do
    [ -e "$f" ] || continue
    chflags nosunlnk,nouchg,noschg "$f" 2>&1 | sed "s|^|tenants.sh: chflags $f: |" >&2 || true
  done
  ls -ldO "$userdir" "$userdir"/* 2>&1 | sed 's/^/tenants.sh: after chflags: /' >&2 || true
  rm -rf "/Users/$name" "$userdir" "/private/var/db/mds/messages/$uid" ||
    echo "tenants.sh: could not delete all of $name's home and folders" >&2
  rm -f "/private/var/db/com.apple.xpc.launchd/disabled.$uid.plist" \
    "/private/var/db/com.apple.xpc.launchd/loginitems.$uid.plist"
  for d in "${SHARED_DIRS[@]}" /private/var/folders /Library/Caches /private/var/db/diagnostics; do
    find "$d" -xdev -user "$uid" -prune -exec rm -rf {} + 2>/dev/null || true
  done
  # Not all of /: with SIP on a root walk of / takes minutes. These are where
  # a tenant can write; the escape test checks the same set.
  local left
  left=$(find "/Users/$name" "${SHARED_DIRS[@]}" /private/var/folders /Library/Caches /private/var/db/diagnostics \
    -xdev -user "$uid" -print -quit 2>/dev/null || true)
  [ -z "$left" ] || echo "tenants.sh: $name still owns $left (UID $uid is never reused)" >&2
  # The record goes last: with SIP on its deletion stalls in opendirectoryd
  # (dscl . -delete didn't return in 180 s), and the tenant's files must be
  # gone either way. sysadminctl first, then a time-limited dscl.
  BOUND=120 bounded "sysadminctl -deleteUser $name" sysadminctl -deleteUser "$name" -keepHome
  if dscl . -read "/Users/$name" >/dev/null 2>&1; then
    BOUND=120 bounded "dscl . -delete /Users/$name" dscl . -delete "/Users/$name"
  fi
  dscl . -read "/Users/$name" >/dev/null 2>&1 && die "could not delete the user $name"
  dscl . -delete "/Groups/$TENANT_GROUP" GroupMembership "$name" 2>/dev/null || true
  dscl . -read "/Groups/$name" >/dev/null 2>&1 &&
    BOUND=60 bounded "dscl . -delete /Groups/$name" dscl . -delete "/Groups/$name"
}

case "${1-}" in
  harden) harden ;;
  create) create "${2:?name}" ;;
  exec) shift; exec_as "${1:?name}" "${@:2}" ;;
  admit) shift; admit_as "${1:?name}" "${@:2}" ;;
  remove) remove "${2:?name}" ;;
  grant-control-plane) grant_control_plane ;;
  lock-volumes) lock_volumes ;;
  *) die "usage: tenants.sh harden | create <name> | exec|admit <name> cmd... | remove <name>" ;;
esac
