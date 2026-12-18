#!/bin/bash
# Shared simulator VMs: the network wall between tenants. Run as root, as a
# LaunchDaemon. See README.md ("Network wall").
#
# pf can match a packet's user on the way out of lo0 (the connecting socket)
# and on the way in (the receiving socket), never both in one rule. So every
# second this writes one anchor from one snapshot of which tenant listens on
# which port:
#   out on lo0 from tenant T: only to ports T listens on
#   in  on lo0 to tenant T's sockets: only on ports T listens on
# A connection from tenant A to tenant B's socket needs the snapshot to say A
# and B both own the port, which never happens, however stale the snapshot is.
# A tenant's new listener is unreachable, even to itself, until the next
# snapshot (fail closed). Tenants reach the internet but not private, link-local
# or carrier-grade NAT ranges (the host, its services, the rack).
set -euo pipefail

ANCHOR=tuist-tenants
TENANT_UID_MIN=${TENANT_UID_MIN:-600}
TENANT_UID_MAX=${TENANT_UID_MAX:-59999}
INTERVAL=${NETWALL_INTERVAL:-1}
PRIVATE='{ 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10, 224.0.0.0/4, 255.255.255.255/32, fc00::/7, fe80::/10, ff00::/8 }'

[ "$(id -u)" = 0 ] || { echo "netwall.sh: run as root" >&2; exit 1; }

install_anchor() {
  # Evaluate the anchor before Apple's, so no earlier `pass quick` wins.
  if ! grep -q "^anchor \"$ANCHOR\"" /etc/pf.conf; then
    local tmp; tmp=$(mktemp)
    awk -v a="anchor \"$ANCHOR\"" '/^anchor "com.apple\/\*"/ && !done { print a; done=1 } { print }' /etc/pf.conf > "$tmp"
    cat "$tmp" > /etc/pf.conf; rm -f "$tmp"
  fi
  pfctl -q -f /etc/pf.conf
  pfctl -q -E >/dev/null 2>&1 || true
}

tenant_uids() {
  dscl . -list /Users UniqueID | awk -v lo="$TENANT_UID_MIN" -v hi="$TENANT_UID_MAX" '$2 >= lo && $2 <= hi { print $2 }'
}

# "<uid> <tcp|udp> <port>" for every socket bound to a port, from one lsof run.
listeners() {
  lsof -nP -w -iTCP -sTCP:LISTEN -iUDP -F uPn 2>/dev/null | awk '
    /^u/ { uid = substr($0, 2) }
    /^P/ { proto = tolower(substr($0, 2)) }
    /^n/ { n = substr($0, 2); sub(/->.*/, "", n); port = n; sub(/.*:/, "", port)
           if (port ~ /^[0-9]+$/) print uid, proto, port }' | sort -u
}

ruleset() {
  local socks=$1 uid tcp udp
  for uid in $(tenant_uids); do
    tcp=$(awk -v u="$uid" '$1 == u && $2 == "tcp" { printf "%s%s", s, $3; s = ", " }' <<<"$socks")
    udp=$(awk -v u="$uid" '$1 == u && $2 == "udp" { printf "%s%s", s, $3; s = ", " }' <<<"$socks")
    [ -n "$tcp" ] && echo "pass out quick on lo0 proto tcp to port { $tcp } user $uid keep state"
    [ -n "$udp" ] && echo "pass out quick on lo0 proto udp to port { $udp } user $uid keep state"
    echo "block return out quick on lo0 proto { tcp udp } user $uid"
    [ -n "$tcp" ] && echo "pass in quick on lo0 proto tcp to port { $tcp } user $uid keep state"
    [ -n "$udp" ] && echo "pass in quick on lo0 proto udp to port { $udp } user $uid keep state"
    echo "block return in quick on lo0 proto { tcp udp } user $uid"
    echo "block return out quick proto { tcp udp } to $PRIVATE user $uid"
  done
}

# When a snapshot fails to load, tenants lose all TCP and UDP rather than keep
# a ruleset that no longer matches who they are.
closed() {
  echo "block return quick proto { tcp udp } user $TENANT_UID_MIN:$TENANT_UID_MAX"
}

install_anchor
last=
while :; do
  rules=$(ruleset "$(listeners)")
  if [ "$rules" != "$last" ]; then
    # One pfctl load replaces the anchor atomically.
    if printf '%s\n' "$rules" | pfctl -q -a "$ANCHOR" -f - 2>/dev/null; then
      last=$rules
    else
      echo "netwall.sh: snapshot rejected, tenants closed:" >&2
      printf '%s\n' "$rules" | pfctl -n -a "$ANCHOR" -f - 2>&1 | head -5 >&2
      closed | pfctl -q -a "$ANCHOR" -f - || { echo "netwall.sh: cannot close tenants" >&2; exit 1; }
      last=
    fi
  fi
  [ "${1-}" = --once ] && break
  sleep "$INTERVAL"
done
