package linux

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"

	"golang.org/x/crypto/ssh"
	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/cluster-api/util/patch"
	"sigs.k8s.io/controller-runtime/pkg/log"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
)

// Host SSH for Amp orbs on OVH Linux hosts: the Linux side of
// macos-host-bootstrap's installHostSSH. A hidden, non-admin `tuist-diag`
// user accepts only certificates from Tuist's host SSH CA, for this host's
// principal `diag@<machine>`, with a NOPASSWD sudo allowlist of read-only
// inspection.
//
// tuist-ops signs the certificates after a person approves an agent's
// `request_host_ssh` call in Atlas. The orb reaches :22 through the
// kube-impersonator's `/orb-ssh/<machine>` tunnel, which for these hosts dials
// the Node's InternalIP from the Pomerium pod, so sshd sees a pod address in
// the cluster's 192.168.0.0/16 (the certificate's source-address).
const (
	hostSSHUser           = "tuist-diag"
	hostSSHUID            = 480
	hostSSHHome           = "/var/lib/tuist-diag"
	hostSSHDropIn         = "/etc/ssh/sshd_config.d/010-tuist-host-ssh.conf"
	hostSSHCAFile         = "/etc/ssh/tuist-host-ssh-ca.pub"
	hostSSHPrincipalsDir  = "/etc/ssh/tuist-principals"
	hostSSHSudoers        = "/etc/sudoers.d/tuist-diag"
	hostSSHProbeAddress   = "192.168.0.1"
	hostSSHRejectedStatus = 3
	hostSSHGuard          = "/usr/local/sbin/tuist-diag-guard"
	hostSSHGuardUnit      = "tuist-diag-guard"
	hostSSHEgressRules    = "/etc/tuist/tuist-diag-egress.nft"
	// hostSSHMaxSessionSeconds bounds how long anything of tuist-diag's
	// runs: tuist-ops' longest certificate (an hour) plus its clock skew.
	// sshd checks a certificate's expiry only at login.
	hostSSHMaxSessionSeconds = 60*60 + 60

	// hostSSHAnnotation holds, on the Node, the hash of the host SSH script
	// that last ran there to completion. hostSSHFailedAnnotation holds the
	// hash of one the host rejected, which is not retried until the script
	// changes; an unreachable host is retried on the next resync.
	hostSSHAnnotation       = "tuist.dev/host-ssh"
	hostSSHFailedAnnotation = "tuist.dev/host-ssh-failed"
)

// hostSSHCAKey returns key as one `ssh-ed25519 …` line, or "" when it is
// unset or not an Ed25519 public key.
func hostSSHCAKey(key string) string {
	if strings.TrimSpace(key) == "" {
		return ""
	}
	parsed, _, _, _, err := ssh.ParseAuthorizedKey([]byte(key))
	if err != nil || parsed.Type() != ssh.KeyAlgoED25519 {
		return ""
	}
	return strings.TrimSpace(string(ssh.MarshalAuthorizedKey(parsed)))
}

// renderHostSSHScript installs (caKey set) or removes certificate login for
// tuist-diag. Everything runs in one root shell: the script arrives as the
// install user, and a per-line sudo does not cover redirections.
//
// The sudo allowlist is pinned to full paths. ls, df and lsof take any
// arguments: none of them can run a command, write a file or print one
// (Ubuntu's lsof is built without the `-D` device cache, the one option
// that writes a file). GNU du can print one (`--files0-from` echoes each
// name it cannot open, so `--files0-from=/etc/shadow` prints the file), so
// du is held by a regular expression to short options and absolute paths.
// ctr has write subcommands and is pinned to exact listings. There is no
// content reader as root: the host holds kubelet credentials.
//
// Nothing a session does may outlive it, since the grant is what an
// approver signed off on:
//
//   - sshd takes only the certificate for tuist-diag (hostSSHDropInConfig:
//     no authorized_keys, no forwarding), and its home is root's and empty,
//     so a session cannot plant a key, a shell startup file or a systemd
//     user unit there;
//   - cron and at refuse the user;
//   - tuist-diag-guard runs every 30 seconds as a systemd timer: it reloads
//     an nftables rule that rejects every packet a tuist-diag socket sends,
//     so the shell cannot reach the cluster with the node's identity, drops
//     any linger, crontab or at job, and kills every tuist-diag process once
//     the user has no SSH session or its oldest process is older than the
//     longest certificate (sshd checks a certificate's expiry only at
//     login).
//
// sshd copies its config into every connection it serves, so the drop-in
// must pass `sshd -t` and `sshd -T` must show it in effect for tuist-diag,
// and not for another user, before sshd is reloaded. A failure removes the
// CA and principals file, which sshd reads at each login, so certificate
// login is off at once even without a reload, and exits
// hostSSHRejectedStatus. A reload keeps established sessions.
//
// Without a CA key it removes the drop-in, CA, principals file, sudo
// allowlist and guard, and kills tuist-diag's processes. The account stays;
// without a certificate it cannot log in.
func renderHostSSHScript(caKey, machine string) string {
	vars := fmt.Sprintf(`DIAG_USER=%s
DIAG_UID=%d
DIAG_HOME=%s
DROPIN=%s
CA_FILE=%s
PRINCIPALS_DIR=%s
SUDOERS=%s
GUARD=%s
GUARD_UNIT=%s
EGRESS_RULES=%s
MAX_SESSION_SECONDS=%d
PROBE_ADDRESS=%s
REJECTED=%d
`, hostSSHUser, hostSSHUID, hostSSHHome, hostSSHDropIn, hostSSHCAFile, hostSSHPrincipalsDir, hostSSHSudoers,
		hostSSHGuard, hostSSHGuardUnit, hostSSHEgressRules, hostSSHMaxSessionSeconds, hostSSHProbeAddress, hostSSHRejectedStatus)
	body := hostSSHRemoveScript
	if caKey != "" {
		vars = fmt.Sprintf("CA_KEY=%s\nMACHINE=%s\n", shellSingleQuote(caKey), shellSingleQuote(machine)) + vars
		body = strings.NewReplacer("@DROPIN_CONFIG@\n", hostSSHDropInConfig(), "@GUARD_BODY@\n", hostSSHGuardBody).Replace(hostSSHInstallScript)
	}
	return "#!/usr/bin/env bash\nset -euo pipefail\nsudo bash -s <<'TUIST_ROOT'\nset -euo pipefail\n" + vars + body + "TUIST_ROOT\n"
}

// hostSSHDropInConfig is the sshd_config.d drop-in: the CA and principals
// for certificate login, then tuist-diag's own rules. OpenSSH (9.6 and
// 10.3 checked) ends a Match block with the included file, and `Match all`
// closes it regardless, so the sshd_config lines after the Include apply to
// every user as before; the install checks that with `sshd -T`.
func hostSSHDropInConfig() string {
	return fmt.Sprintf(`# Managed by cluster-api-provider-tuist (host_ssh.go).
TrustedUserCAKeys %s
AuthorizedPrincipalsFile %s/%%u
# tuist-diag logs in with a tuist-ops certificate and nothing else, and
# gets a shell and nothing else: no port, socket or agent forwarding, no
# tunnel and no ~/.ssh/rc.
Match User %s
	AuthorizedKeysFile none
	PasswordAuthentication no
	KbdInteractiveAuthentication no
	HostbasedAuthentication no
	DisableForwarding yes
	PermitTunnel no
	PermitUserRC no
Match all
`, hostSSHCAFile, hostSSHPrincipalsDir, hostSSHUser)
}

const hostSSHRemoveScript = `pkill -KILL -u "$DIAG_UID" 2>/dev/null || true
rm -f "$DROPIN" "$CA_FILE" "$PRINCIPALS_DIR/$DIAG_USER" "$SUDOERS" "$SUDOERS.tmp"
systemctl disable --now "$GUARD_UNIT.timer" "$GUARD_UNIT.service" >/dev/null 2>&1 || true
rm -f "/etc/systemd/system/$GUARD_UNIT.timer" "/etc/systemd/system/$GUARD_UNIT.service" "$GUARD" "$GUARD.tmp" "$EGRESS_RULES" "$EGRESS_RULES.tmp"
systemctl daemon-reload || true
nft delete table inet tuist_diag 2>/dev/null || true
if systemctl is-active --quiet ssh.service; then systemctl reload ssh.service; fi
`

const hostSSHInstallScript = `fail() {
  echo "host ssh: $1" >&2
  exit "$REJECTED"
}
# However the script stops short, by fail or any other failing command,
# certificate login is off: the previous install stays in force otherwise.
# Every failure counts as a rejection, retried only when the script changes.
cert_login_off() {
  rc=$?
  trap - EXIT
  [ "$rc" -eq 0 ] && exit 0
  rm -f "$DROPIN" "$CA_FILE" "$PRINCIPALS_DIR/$DIAG_USER" "$SUDOERS.tmp"
  pkill -KILL -u "$DIAG_UID" 2>/dev/null || true
  echo "host ssh: certificate login is off on this host" >&2
  exit "$REJECTED"
}
trap cert_login_off EXIT
trap 'exit 1' HUP INT TERM

case "$MACHINE" in
  ''|*[!a-z0-9-]*) fail "$MACHINE is not a Machine name" ;;
esac
command -v nft >/dev/null || fail "nft is not installed, so tuist-diag's egress cannot be blocked"

# The user: a system account with no password (not locked, which sshd
# refuses) and no privileged group.
if ! getent passwd "$DIAG_USER" >/dev/null; then
  if getent passwd "$DIAG_UID" >/dev/null; then
    fail "UID $DIAG_UID belongs to another account"
  fi
  useradd --system --uid "$DIAG_UID" --user-group --home-dir "$DIAG_HOME" \
    --shell /bin/bash --comment "Tuist diagnostics" "$DIAG_USER"
fi
[ "$(id -u "$DIAG_USER")" = "$DIAG_UID" ] || fail "$DIAG_USER is not UID $DIAG_UID"
usermod -p '*' "$DIAG_USER"
# The home is root's and empty. Recreating it also drops whatever a session
# wrote there while the user owned it (authorized_keys, rc files).
rm -rf "$DIAG_HOME"
install -d -m 0755 -o root -g root "$DIAG_HOME"
for group in $(id -nG "$DIAG_USER"); do
  case "$group" in
    "$DIAG_USER") ;;
    *) fail "$DIAG_USER is in group $group" ;;
  esac
done
# No scheduled jobs. cron and at read the deny files only when there is no
# allow file, and an allow file without the user refuses it as well.
for deny in /etc/cron.deny /etc/at.deny; do
  touch "$deny"
  grep -qxF "$DIAG_USER" "$deny" || printf '%s\n' "$DIAG_USER" >>"$deny"
done

# The sudo allowlist, checked by visudo before it replaces the live file.
cat >"$SUDOERS.tmp" <<'SUDOERS'
# Managed by cluster-api-provider-tuist (host_ssh.go). Read-only inspection
# for the certificate-only tuist-diag user. du takes short options and
# absolute paths only: GNU du's --files0-from prints the file it reads.
Defaults:tuist-diag always_set_home
tuist-diag ALL=(root) NOPASSWD: /usr/bin/ls, /usr/bin/df, /usr/bin/lsof
tuist-diag ALL=(root) NOPASSWD: /usr/bin/du ^(-[A-Za-z0-9]+ )*/[^ ]*( /[^ ]*)*$
tuist-diag ALL=(root) NOPASSWD: /usr/bin/ctr -n k8s.io images ls, /usr/bin/ctr -n k8s.io containers ls, /usr/bin/ctr -n k8s.io tasks ls
SUDOERS
chown root:root "$SUDOERS.tmp"
chmod 0440 "$SUDOERS.tmp"
visudo -cf "$SUDOERS.tmp" >/dev/null || fail "visudo rejected the sudo allowlist"
mv -f "$SUDOERS.tmp" "$SUDOERS"

# The guard: tuist-diag's egress rule, and nothing of its own outliving its
# session or the longest certificate.
install -d -m 0755 -o root -g root "$(dirname "$EGRESS_RULES")"
# Written aside and renamed: the timer may load the file at any moment, and
# a partial one can apply its delete table without the rule.
cat >"$EGRESS_RULES.tmp" <<NFT
# Managed by cluster-api-provider-tuist (host_ssh.go). Nothing tuist-diag
# runs may open a connection, to the network or to this host.
table inet tuist_diag
delete table inet tuist_diag
table inet tuist_diag {
	chain output {
		type filter hook output priority filter; policy accept;
		meta skuid $DIAG_UID counter reject
	}
}
NFT
chown root:root "$EGRESS_RULES.tmp"
chmod 0644 "$EGRESS_RULES.tmp"
mv -f "$EGRESS_RULES.tmp" "$EGRESS_RULES"
{
  printf '#!/bin/bash\n# Managed by cluster-api-provider-tuist (host_ssh.go).\n'
  printf 'DIAG_USER=%s\nDIAG_UID=%s\nEGRESS_RULES=%s\nMAX_SESSION_SECONDS=%s\n' \
    "$DIAG_USER" "$DIAG_UID" "$EGRESS_RULES" "$MAX_SESSION_SECONDS"
  cat <<'GUARD'
@GUARD_BODY@
GUARD
} >"$GUARD.tmp"
chown root:root "$GUARD.tmp"
chmod 0755 "$GUARD.tmp"
mv -f "$GUARD.tmp" "$GUARD"
cat >"/etc/systemd/system/$GUARD_UNIT.service" <<UNIT
# Managed by cluster-api-provider-tuist (host_ssh.go).
[Unit]
Description=Tuist diagnostics user guard

[Service]
Type=oneshot
ExecStart=$GUARD

[Install]
WantedBy=multi-user.target
UNIT
cat >"/etc/systemd/system/$GUARD_UNIT.timer" <<UNIT
# Managed by cluster-api-provider-tuist (host_ssh.go).
[Unit]
Description=Run the Tuist diagnostics user guard every 30 seconds

[Timer]
OnActiveSec=30s
OnUnitActiveSec=30s
AccuracySec=5s

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload || fail "systemctl daemon-reload failed"
systemctl enable "$GUARD_UNIT.service" "$GUARD_UNIT.timer" >/dev/null 2>&1 || fail "could not enable $GUARD_UNIT"
systemctl restart "$GUARD_UNIT.timer" || fail "could not start $GUARD_UNIT.timer"
"$GUARD" || fail "$GUARD failed"
nft -n list table inet tuist_diag 2>/dev/null | grep -qE "skuid $DIAG_UID .*reject" ||
  fail "nftables does not reject tuist-diag's egress"

# The CA, this host's principal, then the drop-in that turns them on. Apart
# from the CA and principals, the drop-in must leave every other user's
# config as it was.
other_config() {
  /usr/sbin/sshd -T -C "user=nobody,host=$MACHINE,addr=$PROBE_ADDRESS" | grep -vE '^(trustedusercakeys|authorizedprincipalsfile) '
}
OTHER_BEFORE="$(other_config)" || fail "sshd -T failed before the drop-in"
install -d -m 0755 -o root -g root "$PRINCIPALS_DIR" "$(dirname "$DROPIN")"
printf '%s\n' "$CA_KEY" >"$CA_FILE"
printf 'diag@%s\n' "$MACHINE" >"$PRINCIPALS_DIR/$DIAG_USER"
cat >"$DROPIN" <<'DROPIN'
@DROPIN_CONFIG@
DROPIN
chown root:root "$CA_FILE" "$PRINCIPALS_DIR/$DIAG_USER" "$DROPIN"
chmod 0644 "$CA_FILE" "$PRINCIPALS_DIR/$DIAG_USER" "$DROPIN"

/usr/sbin/sshd -t || fail "sshd -t rejected the drop-in"
EFFECTIVE="$(/usr/sbin/sshd -T -C "user=$DIAG_USER,host=$MACHINE,addr=$PROBE_ADDRESS")" || fail "sshd -T failed"
for want in "trustedusercakeys $CA_FILE" "authorizedprincipalsfile $PRINCIPALS_DIR/%u" \
  "authorizedkeysfile none" "disableforwarding yes" "permituserrc no"; do
  if ! printf '%s\n' "$EFFECTIVE" | grep -qxF "$want"; then
    CONFIG_LINES="$(grep -nIiE '^[[:space:]]*(include|match|trustedusercakeys|authorizedprincipalsfile|authorizedkeysfile|disableforwarding)[[:space:]]' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | tr '\n' ';' || true)"
    fail "sshd does not apply \"$want\" from $DROPIN to $DIAG_USER (config: ${CONFIG_LINES:-none})"
  fi
done
if printf '%s\n' "$EFFECTIVE" | grep -qE '^(allowusers|allowgroups) '; then
  fail "sshd_config limits logins with AllowUsers or AllowGroups"
fi
OTHER_AFTER="$(other_config)" || fail "sshd -T failed"
if [ "$OTHER_BEFORE" != "$OTHER_AFTER" ]; then
  fail "$DROPIN changes sshd's config for other users: $(diff <(printf '%s\n' "$OTHER_BEFORE") <(printf '%s\n' "$OTHER_AFTER") | grep '^[<>]' | tr '\n' ';')"
fi

# Socket-activated sshd may not be running; the next connection starts it
# with this config.
if systemctl is-active --quiet ssh.service; then
  systemctl reload ssh.service
fi
`

func hostSSHScriptHash(script string) string {
	sum := sha256.Sum256([]byte(script))
	return hex.EncodeToString(sum[:8])
}

// reconcileHostSSH converges a Ready OVH host onto the configured host SSH
// CA. It is best-effort and never a return path: diagnostic access must not
// hold any other repair. A converged Node is one annotation compare; a host
// that rejected the current script is not dialled again until it changes.
func (r *OVHDedicatedMachineReconciler) reconcileHostSSH(ctx context.Context, machine *infrav1.OVHDedicatedMachine, node *corev1.Node) {
	logger := log.FromContext(ctx)
	caKey := hostSSHCAKey(r.HostSSHCAPublicKey)
	applied, installed := node.Annotations[hostSSHAnnotation]
	if caKey == "" && !installed {
		return
	}
	script := renderHostSSHScript(caKey, machine.Name)
	hash := hostSSHScriptHash(script)
	if applied == hash || node.Annotations[hostSSHFailedAnnotation] == hash {
		return
	}

	run := r.HostSSHRunScript
	if run == nil {
		run = func(ctx context.Context, machine *infrav1.OVHDedicatedMachine, script string) error {
			return r.runPinnedHostScript(ctx, machine, "host ssh", script)
		}
	}
	runErr := run(ctx, machine, script)
	var exit interface{ ExitStatus() int }
	rejected := errors.As(runErr, &exit) && exit.ExitStatus() == hostSSHRejectedStatus
	if runErr != nil && !rejected {
		logger.Error(runErr, "host ssh not installed; will retry", "node", node.Name)
		return
	}

	helper, err := patch.NewHelper(node, r.Client)
	if err != nil {
		logger.Error(err, "stamp host ssh", "node", node.Name)
		return
	}
	if node.Annotations == nil {
		node.Annotations = map[string]string{}
	}
	switch {
	case rejected:
		node.Annotations[hostSSHFailedAnnotation] = hash
		logger.Error(runErr, "host ssh not installed; certificate login is off on this host", "node", node.Name)
		r.event(machine, "HostSSHNotInstalled", "host ssh not installed; certificate login is off: %v", runErr)
	case caKey == "":
		delete(node.Annotations, hostSSHAnnotation)
		delete(node.Annotations, hostSSHFailedAnnotation)
		logger.Info("removed host ssh certificate login", "node", node.Name)
	default:
		node.Annotations[hostSSHAnnotation] = hash
		delete(node.Annotations, hostSSHFailedAnnotation)
		logger.Info("installed host ssh certificate login", "node", node.Name)
	}
	if err := helper.Patch(ctx, node); err != nil {
		logger.Error(err, "stamp host ssh", "node", node.Name)
	}
}

// hostSSHGuardBody is tuist-diag-guard after its variables (see the install
// script), run every 30 seconds as root.
const hostSSHGuardBody = `set -u
status=0
# Reloaded every pass, so a flushed ruleset is back within the interval.
nft -f "$EGRESS_RULES" || status=1
loginctl disable-linger "$DIAG_USER" 2>/dev/null || true
rm -f "/var/lib/systemd/linger/$DIAG_USER" "/var/spool/cron/crontabs/$DIAG_USER"
find /var/spool/cron/atjobs -maxdepth 1 -type f -user "$DIAG_UID" -delete 2>/dev/null || true
# A session is a tuist-diag process whose parent is root's sshd for that
# connection ("sshd: tuist-diag [priv]"), and the session is as old as that
# parent. Titles and ages of tuist-diag's own processes prove nothing: it can
# name a process sshd and respawn it. It cannot give one a root sshd parent:
# an orphan goes to PID 1, sudo runs only root commands, and an sshd it
# starts itself runs as tuist-diag. sshd checks a certificate's expiry only
# at login, so a session ends at the longest certificate's lifetime here,
# and anything it started ends with it.
live="$(ps -e -o pid=,ppid=,uid=,etimes=,comm= | awk -v uid="$DIAG_UID" -v max="$MAX_SESSION_SECONDS" '
  { ppid[$1] = $2; user[$1] = $3; age[$1] = $4; comm[$1] = $5 }
  END {
    live = 0; old = 0
    for (pid in user) {
      if (user[pid] != uid) continue
      parent = ppid[pid]
      if (!(parent in user) || user[parent] != 0 || comm[parent] !~ /(^|\/)sshd(-session)?$/) continue
      live = 1
      if (age[parent] + 0 > max) old = 1
    }
    print (live && !old) ? 1 : 0
  }')"
if [ "$live" != 1 ]; then
  pkill -KILL -u "$DIAG_UID" || true
fi
exit "$status"
`
