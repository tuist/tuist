#!/bin/bash
# Joins this Tart VM to the Tailscale tailnet at boot and pins the
# pooler proxy hostname into /etc/hosts so the BEAM that runs next
# resolves it without MagicDNS.
#
# tart-cri's CNI sets up vmnet shared-NAT only; the VM has no path
# to the cluster overlay or to tailnet CGNAT addresses through the
# host. Installing tailscaled inside the VM gives each VM its own
# first-class tailnet identity — analogous to how Linux runner
# microVMs get a first-class K8s overlay identity through Kata's
# CNI integration. The Mac mini host's tailscaled stays as-is
# (advertises host metrics on :9100); the VM's tailscaled is
# independent.
#
# MagicDNS quirk: the open-source `tailscaled` variant on macOS
# (the only headless option — the App Store variant is GUI-only)
# can't reliably push DNS into `scutil`, so `--accept-dns=true`
# is a no-op for the BEAM's `gethostbyname`. We walk the netmap
# from `tailscale status --json` and write the names we need
# straight into /etc/hosts instead; the BEAM's resolver picks
# them up the same way it'd pick up MagicDNS records.
#
# Sourced from the xcresult-processor launchd plist, after
# /opt/tuist/inject-env.sh has materialized the env file but
# before `tuist start` runs.

set -euo pipefail

if [ -z "${TAILSCALE_AUTH_KEY:-}" ]; then
  echo "tailscale-up: TAILSCALE_AUTH_KEY not set; refusing to start without tailnet identity" >&2
  exit 1
fi

# The image carries each Tailscale release it may run under
# /opt/tuist/tailscale/<version>/ and boots the one named in
# /opt/tuist/tailscale/default as the system daemon. TAILSCALE_VERSION
# (xcresultProcessor.tailscale.version) switches this boot to another
# carried release before it joins, so an environment moves its VMs by a
# Pod roll rather than an image rebuild, and back the same way. A release
# the image lacks is ignored, so a typo cannot keep the processor off
# the tailnet. The switch runs before `tailscale up`, while the VM has no
# tailnet session to lose; on a launchd restart the daemon already
# matches and nothing is reinstalled. TAILSCALE_VERSION_OVERRIDE, from a
# ConfigMap no chart renders, wins over both, so an operator moves or rolls
# back an environment's VMs with kubectl and a Pod roll, without a deploy.
TAILSCALE_RELEASES=/opt/tuist/tailscale
TAILSCALE_DEFAULT="$(cat "${TAILSCALE_RELEASES}/default")"
TAILSCALE_RELEASE="${TAILSCALE_VERSION_OVERRIDE:-${TAILSCALE_VERSION:-${TAILSCALE_DEFAULT}}}"
if [ ! -x "${TAILSCALE_RELEASES}/${TAILSCALE_RELEASE}/tailscaled" ]; then
  echo "tailscale-up: this image carries no Tailscale ${TAILSCALE_RELEASE} ($(ls "${TAILSCALE_RELEASES}" | tr '\n' ' ')); running ${TAILSCALE_DEFAULT}" >&2
  TAILSCALE_RELEASE="${TAILSCALE_DEFAULT}"
fi
TAILSCALE="${TAILSCALE_RELEASES}/${TAILSCALE_RELEASE}/tailscale"
if ! cmp -s "${TAILSCALE_RELEASES}/${TAILSCALE_RELEASE}/tailscaled" /usr/local/bin/tailscaled; then
  echo "tailscale-up: switching tailscaled to ${TAILSCALE_RELEASE}"
  sudo "${TAILSCALE_RELEASES}/${TAILSCALE_RELEASE}/tailscaled" install-system-daemon
  sudo ln -sf "${TAILSCALE}" /usr/local/bin/tailscale
  for i in $(seq 1 30); do
    ${TAILSCALE} status --json >/dev/null 2>&1 && break
    sleep 1
  done
fi
echo "tailscale-up: running Tailscale $(${TAILSCALE} version | head -1)"

# Idempotency: launchd's KeepAlive restarts the wrapper every time
# the BEAM exits, and `tailscale up --reset` on each restart
# re-authenticates the device (tearing down the previous
# registration) — `tailscale ip -4` returns empty for tens of
# seconds during the reset window, and a 30s wait races and
# usually loses, putting the wrapper in a 2000+-iter crash loop.
# Only call `tailscale up` when we're not already on the tailnet.
EXISTING_IP="$(${TAILSCALE} ip -4 2>/dev/null | head -1 || true)"
if [ -n "${EXISTING_IP}" ]; then
  echo "tailscale-up: already on tailnet at ${EXISTING_IP} (launchd restart); skipping tailscale up"
  TAILNET_IP="${EXISTING_IP}"
else
  HOSTNAME_FLAG=""
  if [ -n "${TAILSCALE_HOSTNAME:-}" ]; then
    HOSTNAME_FLAG="--hostname=${TAILSCALE_HOSTNAME}"
  fi
  TAGS_FLAG=""
  if [ -n "${TAILSCALE_TAGS:-}" ]; then
    TAGS_FLAG="--advertise-tags=${TAILSCALE_TAGS}"
  fi

  # TAILSCALE_AUTH_KEY carries an OAuth client secret, which Tailscale
  # accepts wherever an auth key goes and turns into a freshly minted
  # key for this join. OAuth clients never expire; pre-auth keys are
  # capped at 90 days, and that cap took the whole `:process_xcresult`
  # queue offline for ~13h on 2026-08-12. Unlike the Mac mini hosts,
  # which join once, every Pod roll here boots a fresh VM that has to
  # join again, so the credential is on the critical path of every boot.
  #
  # `preauthorized=true` because the minted key defaults to false, and a
  # device parked in manual-approval limbo wedges this chain exactly
  # like an expired key. Not a property to leave to its default.
  #
  # `ephemeral=true` so a dead VM's registration goes with it. Tailscale
  # deletes an ephemeral device 30 to 60 minutes after it was last seen,
  # however long it had been online. Its docs also say an ephemeral
  # device present for four hours "will count as a standard tagged
  # device", but that sentence is about billing (it stops drawing on the
  # ephemeral minutes allowance), not about removal. TAILSCALE_HOSTNAME
  # is the Pod name, so every roll registers a new device, and the old
  # one leaves the netmap within the hour. Giving the device a stable
  # name would not change that: identity is the node key, and an
  # image-booted VM has no persisted state to carry one across boots.
  # Ephemeral is already the default for an OAuth-minted key; it is
  # spelled out so the property does not rest on that default.
  #
  # An OAuth-minted key is always tagged and carries no default tag, so
  # the join can't work without TAILSCALE_TAGS; refuse here rather than
  # letting `tailscale up` fail 60s later with a message that reads like
  # a network fault.
  #
  # The prefix test keeps a pre-auth key working unchanged: appending
  # these parameters to one would corrupt it, and this image has to boot
  # against either credential while the fleet migrates. Such a key joins
  # with whatever ephemerality it was created with; a device it leaves
  # behind is what the tailscale-device-reaper CronJob in
  # infra/helm/tuist/templates/tailscale-device-reaper.yaml sweeps.
  AUTH_KEY="${TAILSCALE_AUTH_KEY}"
  case "${AUTH_KEY}" in
    tskey-client-*)
      if [ -z "${TAILSCALE_TAGS:-}" ]; then
        echo "tailscale-up: TAILSCALE_AUTH_KEY is an OAuth client secret but TAILSCALE_TAGS is empty; OAuth-minted keys must be tagged at join time" >&2
        exit 1
      fi
      AUTH_KEY="${AUTH_KEY}?ephemeral=true&preauthorized=true"
      ;;
  esac

  # --timeout is load-bearing: without it `tailscale up` blocks
  # indefinitely when tailscaled can't reach the control plane (e.g.
  # the 2026-06-26 incident, where a clobbered host VM-NAT left the
  # VM unable to complete a TCP handshake to control — SYN_SENT
  # forever). A hung `up` wedges this whole launchd chain before
  # `exec tuist start`, so the release never boots, yet the pod still
  # shows Running/Ready (tart-kubelet has no container probe). Bound
  # it instead: on timeout `up` exits non-zero, we exit 1, and
  # launchd's KeepAlive restarts the chain — so once NAT/control
  # recovers a retry succeeds and the BEAM comes up on its own,
  # rather than stranding the VM until a manual recycle.
  if ! ${TAILSCALE} up \
      --timeout=60s \
      --authkey="${AUTH_KEY}" \
      --reset \
      --ssh=true \
      --accept-dns=true \
      ${HOSTNAME_FLAG} ${TAGS_FLAG}; then
    echo "tailscale-up: tailscale up did not reach Running within timeout (control unreachable?); exiting so launchd retries" >&2
    exit 1
  fi
  TAILNET_IP=""
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    TAILNET_IP="$(${TAILSCALE} ip -4 2>/dev/null | head -1 || true)"
    if [ -n "${TAILNET_IP}" ]; then
      break
    fi
    sleep 2
  done
  if [ -z "${TAILNET_IP}" ]; then
    echo "tailscale-up: timed out waiting for tailscale ip -4 after fresh tailscale up" >&2
    exit 1
  fi
  echo "tailscale-up: joined tailnet at ${TAILNET_IP}"
fi

# Resolve `.ts.net` names live through MagicDNS, the same scoped
# resolver infra/macos-host-bootstrap installs on the hosts. The
# open-source tailscaled only writes a search-only
# /etc/resolver/search.tailscale, which resolves nothing, so without
# this file every full tailnet name is NXDOMAIN. The /etc/hosts block
# below cannot stand in for it: it is a snapshot of peers taken at
# boot, so it never contains a Tailscale Service, which is not a peer,
# and it keeps an old address after a name moves to another device.
sudo /bin/mkdir -p /etc/resolver
printf 'nameserver 100.100.100.100\n' | sudo /usr/bin/tee /etc/resolver/ts.net >/dev/null
sudo /bin/chmod 0644 /etc/resolver/ts.net
sudo /usr/bin/dscacheutil -flushcache || true

# Pin every peer's tailnet IPv4 + hostname into /etc/hosts so the
# BEAM's libc resolver finds the pooler proxy without MagicDNS.
# The BEGIN/END markers let us strip + rewrite on every boot — a
# peer that's been deleted from the tailnet stops appearing in
# `tailscale status` and falls out of /etc/hosts the next time
# the loop runs.
#
# Plain `tailscale status` (no --json) is one IPv4 + hostname per
# peer-line — awk picks both off without depending on jq (not in
# the macOS base image) or python's JSON parser (which also
# returns user-device display names like "Marek's MacBook" that
# embed whitespace and aren't valid /etc/hosts entries).
HOSTS_BEGIN="# BEGIN tailscale-up tailnet peers"
HOSTS_END="# END tailscale-up tailnet peers"
HOSTS_BLOCK=$(${TAILSCALE} status 2>/dev/null \
  | /usr/bin/awk '/^[0-9]/ && NF >= 2 { printf "%s\t%s\n", $1, $2 }' \
  || true)

if [ -n "${HOSTS_BLOCK}" ]; then
  sudo /usr/bin/sed -i.bak "/^${HOSTS_BEGIN}$/,/^${HOSTS_END}$/d" /etc/hosts
  sudo /bin/rm -f /etc/hosts.bak
  printf '%s\n%s\n%s\n' "${HOSTS_BEGIN}" "${HOSTS_BLOCK}" "${HOSTS_END}" | sudo /usr/bin/tee -a /etc/hosts >/dev/null
  echo "tailscale-up: wrote $(echo "${HOSTS_BLOCK}" | wc -l | tr -d ' ') tailnet peer(s) to /etc/hosts"
fi

# Diagnostic dump — captured in /var/log/xcresult-processor/stdout.log
# alongside the BEAM's own stdout. tart-kubelet doesn't proxy
# `kubectl logs` through the K8s API (the apiserver can't
# DNS-resolve Mac mini hostnames), so an operator on the tailnet
# uses `tailscale ssh admin@<vm-tailnet-ip>` and reads
# /var/log/xcresult-processor/{stdout,stderr,diagnostics}.log.
# The dump is non-fatal: if `tailscale netcheck` hangs or any
# probe errors, the BEAM still boots.
DIAG_FILE=/var/log/xcresult-processor/diagnostics.log
sudo mkdir -p "$(dirname "${DIAG_FILE}")"
sudo chown admin:staff "$(dirname "${DIAG_FILE}")"
{
  echo "==== tailscale-up: diagnostics ($(date)) ===="
  echo "-- tailscale status --"
  ${TAILSCALE} status 2>&1 || true
  echo "-- /etc/hosts (tail) --"
  /usr/bin/tail -50 /etc/hosts || true
  echo "-- DATABASE_URL host probe --"
  if [ -n "${DATABASE_URL:-}" ]; then
    HOSTPORT=$(echo "${DATABASE_URL}" | /usr/bin/sed -E 's|^[a-z]+://[^@]+@([^/]+).*|\1|')
    HOST=$(echo "${HOSTPORT}" | /usr/bin/sed -E 's|:.*||')
    PORT=$(echo "${HOSTPORT}" | /usr/bin/sed -E 's|.*:||')
    echo "URL host=${HOST} port=${PORT}"
    echo "-- /usr/bin/dscacheutil -q host -a name ${HOST} --"
    /usr/bin/dscacheutil -q host -a name "${HOST}" 2>&1 | /usr/bin/head -10 || true
    echo "-- nc -vz ${HOST} ${PORT} (10s) --"
    /usr/bin/nc -vz -w 10 "${HOST}" "${PORT}" 2>&1 || true
  else
    echo "DATABASE_URL not set"
  fi
  echo "-- in-cluster ClickHouse host probe --"
  if [ -n "${TUIST_CLICKHOUSE_URL:-}" ]; then
    CH_HOST=$(echo "${TUIST_CLICKHOUSE_URL}" | /usr/bin/sed -E 's|^[a-z]+://([^@]+@)?([^:/]+).*|\2|')
    echo "URL host=${CH_HOST}"
    /usr/bin/dscacheutil -q host -a name "${CH_HOST}" 2>&1 | /usr/bin/head -10 || true
    /usr/bin/nc -vz -w 10 "${CH_HOST}" 8123 2>&1 || true
  else
    echo "TUIST_CLICKHOUSE_URL not set"
  fi
} > "${DIAG_FILE}" 2>&1 || true
