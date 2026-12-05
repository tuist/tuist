# Switches a host's OpenSSH between Ubuntu 24.04's own packages ("stock") and
# the noble rebuild of Ubuntu 26.04's OpenSSH the operator image carries
# ("backport"), whose sshd offers mlkem768x25519-sha256 to the provider's Go
# SSH client. host_openssh.go renders the variables above this file, then runs
# it as a transient oneshot unit, so a dropped SSH connection cannot stop it
# half way.
#
# A failed switch never leaves the host without a working sshd:
#   - It refuses to start unless ssh.service only kills its listener on a
#     restart (KillMode=process, Ubuntu's default), so sessions survive, and
#     unless the target sshd accepts the host's live config (sshd -t from the
#     unpacked package, before anything is installed).
#   - It keeps the stock packages it replaces under $STATE/stock, so the way
#     back does not depend on the archive.
#   - After installing, sshd -t must pass, the listener is restarted, and a
#     local connection must get through key exchange (with ML-KEM for the
#     backport) to user authentication. Any failure reinstalls the previous
#     packages and restarts again.
# Exit codes: 0 switched or already there; 3 refused or rolled back (the host
# runs what it ran before); 5 the rollback itself failed (look at the host).
set -uo pipefail

PACKAGES="openssh-client openssh-server openssh-sftp-server"
POLICY=/usr/sbin/policy-rc.d
POLICY_MARK="# tuist-openssh-switch"
WORK="$STATE/work"

t0=$(date +%s.%N)
log() { printf 'openssh %6ss: %s\n' "$(awk -v a="$t0" -v b="$(date +%s.%N)" 'BEGIN { printf "%.1f", b - a }')" "$*"; }
refuse() { log "refused: $*"; exit 3; }

installed_version() { dpkg-query -W -f='${Version}' openssh-server 2>/dev/null; }
# pkg_dir VERSION is where the packages of a backport VERSION live. No colon:
# apt reads one in a path argument as an architecture and skips the file.
pkg_dir() { echo "$STATE/packages/${1//:/_}"; }
is_backport() { case "$1" in *tuist*) return 0 ;; *) return 1 ;; esac; }

# Keep dpkg from stopping or restarting sshd itself: the package scripts would
# restart it without checking the config first. Ours is removed on exit.
block_restarts() {
  if [ -e "$POLICY" ] && ! grep -qxF "$POLICY_MARK" "$POLICY"; then
    refuse "$POLICY exists and is not ours"
  fi
  printf '#!/bin/sh\n%s\nexit 101\n' "$POLICY_MARK" >"$POLICY"
  chmod 0755 "$POLICY"
}
allow_restarts() {
  if [ -e "$POLICY" ] && grep -qxF "$POLICY_MARK" "$POLICY"; then rm -f "$POLICY"; fi
}
trap allow_restarts EXIT

# install_debs DIR installs the three packages in DIR, keeping local config,
# and checks dpkg has all three at DIR's version: apt can exit 0 having
# installed nothing.
install_debs() {
  local want p
  want="$(dpkg-deb -f "$1"/openssh-server_*.deb Version)" || return 1
  block_restarts
  DEBIAN_FRONTEND=noninteractive UCF_FORCE_CONFFOLD=1 apt-get install -y -q \
    --no-install-recommends --allow-downgrades \
    -o DPkg::Lock::Timeout=600 -o Dpkg::Options::=--force-confold \
    "$1"/openssh-client_*.deb "$1"/openssh-server_*.deb "$1"/openssh-sftp-server_*.deb
  local rc=$?
  allow_restarts
  [ "$rc" -eq 0 ] || return "$rc"
  for p in $PACKAGES; do
    if [ "$(dpkg-query -W -f='${Version} ${db:Status-Status}' "$p" 2>/dev/null)" != "$want installed" ]; then
      log "$p is not installed at $want after apt"
      return 1
    fi
  done
}

# The address and port a local probe dials: the first ListenAddress, with a
# wildcard replaced by loopback.
probe_target() {
  local listen
  listen="$(/usr/sbin/sshd -T 2>/dev/null | awk '$1 == "listenaddress" { print $2; exit }')"
  case "$listen" in
    ''|0.0.0.0:*) PROBE_HOST=127.0.0.1; PROBE_PORT="${listen##*:}" ;;
    \[::\]:*) PROBE_HOST=::1; PROBE_PORT="${listen##*:}" ;;
    \[*) PROBE_HOST="${listen%%]:*}"; PROBE_HOST="${PROBE_HOST#[}"; PROBE_PORT="${listen##*]:}" ;;
    *) PROBE_HOST="${listen%:*}"; PROBE_PORT="${listen##*:}" ;;
  esac
  [ -n "$PROBE_PORT" ] || PROBE_PORT=22
}

# probe [KEX] connects as a user that does not exist and passes when sshd
# answers with "Permission denied": the key exchange (KEX, when given) and
# sshd's per-connection binaries all worked.
probe() {
  local out attempt
  probe_target
  for attempt in 1 2 3 4 5; do
    out="$(timeout 20 ssh -F /dev/null -o BatchMode=yes -o StrictHostKeyChecking=no \
      -o UserKnownHostsFile=/dev/null -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=10 \
      -o PreferredAuthentications=publickey -o IdentitiesOnly=yes -o IdentityFile=/dev/null \
      ${1:+-o KexAlgorithms=$1} -p "$PROBE_PORT" "tuist-openssh-probe@$PROBE_HOST" true 2>&1)"
    if printf '%s\n' "$out" | grep -q 'Permission denied'; then
      log "probe ${1:-default kex} on $PROBE_HOST:$PROBE_PORT reached user auth"
      return 0
    fi
    sleep 2
  done
  log "probe ${1:-default kex} on $PROBE_HOST:$PROBE_PORT failed: $(printf '%s' "$out" | tail -n 3 | tr '\n' ' ')"
  return 1
}

# The listener re-execs /usr/sbin/sshd (9.6) or runs sshd-session (9.8+) for
# every connection, so it has to restart onto the binaries just installed.
# KillMode=process keeps every established session.
restart_listener() {
  systemctl daemon-reload || true
  if systemctl is-active --quiet ssh.service; then
    systemctl restart ssh.service
  elif systemctl is-active --quiet ssh.socket; then
    # Socket-activated and idle: the next connection starts the new sshd.
    return 0
  else
    systemctl start ssh.socket ssh.service
  fi
}

# activate PROBE_KEX: check, restart, probe.
activate() {
  /usr/sbin/sshd -t || { log "sshd -t rejected the config"; return 1; }
  restart_listener || { log "ssh.service did not restart"; return 1; }
  probe "$1"
}

# preflight_sshd DEB checks the sshd in DEB accepts the live config before
# anything is installed.
preflight_sshd() {
  local tmp
  tmp="$(mktemp -d)"
  dpkg-deb -x "$1" "$tmp" || { rm -rf "$tmp"; return 1; }
  if [ -x "$tmp/usr/lib/openssh/sshd-session" ]; then
    "$tmp/usr/sbin/sshd" -t -o "SshdSessionPath=$tmp/usr/lib/openssh/sshd-session" \
      -o "SshdAuthPath=$tmp/usr/lib/openssh/sshd-auth"
  else
    "$tmp/usr/sbin/sshd" -t
  fi
  local rc=$?
  rm -rf "$tmp"
  return $rc
}

# cache_stock keeps the installed stock packages, the way back.
cache_stock() {
  local version="$1"
  if [ -f "$STATE/stock/VERSION" ] && [ "$(cat "$STATE/stock/VERSION")" = "$version" ]; then return 0; fi
  rm -rf "$STATE/stock.tmp"
  install -d -m 0700 "$STATE/stock.tmp"
  (
    cd "$STATE/stock.tmp" || exit 1
    get() { apt-get download -q -o APT::Sandbox::User=root $(for p in $PACKAGES; do printf '%s=%s ' "$p" "$version"; done); }
    get || { apt-get update -q -o DPkg::Lock::Timeout=600 && get; }
  ) || return 1
  for p in $PACKAGES; do
    [ "$(dpkg-deb -f "$STATE"/stock.tmp/"$p"_*.deb Version 2>/dev/null)" = "$version" ] || return 1
  done
  printf '%s\n' "$version" >"$STATE/stock.tmp/VERSION"
  rm -rf "$STATE/stock"
  mv "$STATE/stock.tmp" "$STATE/stock"
}

# stock_dir echoes a directory holding noble's packages: the cached ones, or
# the archive's newest noble version.
stock_dir() {
  if [ -f "$STATE/stock/VERSION" ]; then echo "$STATE/stock"; return 0; fi
  local version
  apt-get update -q -o DPkg::Lock::Timeout=600 >&2 || true
  version="$(apt-cache madison openssh-server | awk -F'|' '{ gsub(/ /, "", $2); print $2 }' | grep -v tuist | head -n 1)"
  [ -n "$version" ] || return 1
  cache_stock "$version" >&2 && echo "$STATE/stock"
}

# A subshell: os-release sets VERSION and friends.
os="$(. /etc/os-release && echo "${VERSION_CODENAME:-} ${PRETTY_NAME:-}")"
[ "${os%% *}" = noble ] || refuse "this host runs ${os#* }, not Ubuntu 24.04"
[ "$(dpkg --print-architecture)" = amd64 ] || refuse "the backport is built for amd64 only"
kill_mode="$(systemctl show -p KillMode --value ssh.service 2>/dev/null)"
[ "$kill_mode" = process ] || refuse "ssh.service has KillMode=${kill_mode:-unknown}; restarting it would end every session"

current="$(installed_version)"
log "mode $MODE; openssh-server $current installed"

case "$MODE" in
  backport)
    new="$(pkg_dir "$BACKPORT_VERSION")"
    [ -f "$new/SHA256SUMS" ] || refuse "no backport packages in $new"
    if [ "$current" = "$BACKPORT_VERSION" ]; then
      if probe mlkem768x25519-sha256; then log "already on $BACKPORT_VERSION"; exit 0; fi
      activate mlkem768x25519-sha256 && { log "already on $BACKPORT_VERSION; listener restarted"; exit 0; }
      refuse "$BACKPORT_VERSION is installed but its listener does not answer with ML-KEM"
    fi
    preflight_sshd "$new"/openssh-server_*.deb || refuse "sshd $BACKPORT_VERSION rejects this host's sshd config"
    log "sshd $BACKPORT_VERSION accepts the live config"
    if ! is_backport "$current"; then
      cache_stock "$current" || refuse "could not keep stock openssh $current for the way back"
      log "kept stock $current in $STATE/stock"
    fi
    back="$STATE/stock"
    if is_backport "$current"; then back="$(pkg_dir "$current")"; fi
    [ -f "$back/SHA256SUMS" ] || [ -f "$back/VERSION" ] || refuse "no packages to roll back to"
    if install_debs "$new" && log "installed $BACKPORT_VERSION" && activate mlkem768x25519-sha256; then
      log "switched to $BACKPORT_VERSION"
      exit 0
    fi
    log "rolling back to $current"
    if install_debs "$back" && activate ""; then
      log "rolled back to $current"
      exit 3
    fi
    log "ROLLBACK FAILED: sshd may not accept connections"
    exit 5
    ;;
  stock)
    if ! is_backport "$current"; then log "already on stock $current"; exit 0; fi
    stock="$(stock_dir)" || refuse "no stock openssh packages available"
    version="$(cat "$stock/VERSION")"
    preflight_sshd "$stock"/openssh-server_*.deb || refuse "stock sshd $version rejects this host's sshd config"
    log "stock sshd $version accepts the live config"
    if install_debs "$stock" && log "installed $version" && activate ""; then
      log "switched to stock $version"
      exit 0
    fi
    log "rolling forward to $current again"
    if [ -d "$(pkg_dir "$current")" ] && install_debs "$(pkg_dir "$current")" && activate mlkem768x25519-sha256; then
      log "back on $current"
      exit 3
    fi
    log "ROLLBACK FAILED: sshd may not accept connections"
    exit 5
    ;;
  *) refuse "unknown mode $MODE" ;;
esac
