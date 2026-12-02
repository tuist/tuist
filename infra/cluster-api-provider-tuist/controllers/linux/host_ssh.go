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
// arguments: none of them can run a command, write a file or print one. GNU
// du can print one (`--files0-from` echoes each name it cannot open, so
// `--files0-from=/etc/shadow` prints the file), so du is held by a regular
// expression to short options and absolute paths. ctr has write subcommands
// and is pinned to exact listings. There is no content reader as root: the
// host holds kubelet credentials.
//
// sshd copies its config into every connection it serves, so the drop-in
// must pass `sshd -t` and `sshd -T` must show both directives before sshd is
// reloaded. A failure removes the CA and principals file, which sshd reads
// at each login, so certificate login is off at once even without a reload,
// and exits hostSSHRejectedStatus. A reload keeps established sessions.
//
// Without a CA key it removes the drop-in, CA, principals file and sudo
// allowlist. The account stays; without a certificate it cannot log in.
func renderHostSSHScript(caKey, machine string) string {
	if caKey == "" {
		return fmt.Sprintf(`#!/usr/bin/env bash
set -euo pipefail
sudo bash -s <<'TUIST_ROOT'
set -euo pipefail
rm -f %[1]s %[2]s %[3]s/%[4]s %[5]s %[5]s.tmp
if systemctl is-active --quiet ssh.service; then systemctl reload ssh.service; fi
TUIST_ROOT
`, hostSSHDropIn, hostSSHCAFile, hostSSHPrincipalsDir, hostSSHUser, hostSSHSudoers)
	}

	return fmt.Sprintf(`#!/usr/bin/env bash
set -euo pipefail
sudo bash -s <<'TUIST_ROOT'
set -euo pipefail
CA_KEY=%[1]s
MACHINE=%[2]s
DIAG_USER=%[3]s
DIAG_UID=%[4]d
DIAG_HOME=%[5]s
DROPIN=%[6]s
CA_FILE=%[7]s
PRINCIPALS_DIR=%[8]s
SUDOERS=%[9]s

fail() {
  rm -f "$DROPIN" "$CA_FILE" "$PRINCIPALS_DIR/$DIAG_USER" "$SUDOERS.tmp"
  echo "host ssh: $1; certificate login is off on this host" >&2
  exit %[10]d
}

case "$MACHINE" in
  ''|*[!a-z0-9-]*) fail "$MACHINE is not a Machine name" ;;
esac

# The user: a system account with no password (not locked, which sshd
# refuses), no authorized_keys and no privileged group.
if ! getent passwd "$DIAG_USER" >/dev/null; then
  if getent passwd "$DIAG_UID" >/dev/null; then
    fail "UID $DIAG_UID belongs to another account"
  fi
  useradd --system --uid "$DIAG_UID" --user-group --home-dir "$DIAG_HOME" \
    --shell /bin/bash --comment "Tuist diagnostics" "$DIAG_USER"
fi
usermod -p '*' "$DIAG_USER"
install -d -m 0700 -o "$DIAG_USER" -g "$DIAG_USER" "$DIAG_HOME"
rm -f "$DIAG_HOME/.ssh/authorized_keys" "$DIAG_HOME/.ssh/authorized_keys2"
for group in $(id -nG "$DIAG_USER"); do
  case "$group" in
    "$DIAG_USER") ;;
    *) fail "$DIAG_USER is in group $group" ;;
  esac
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

# The CA, this host's principal, then the drop-in that turns them on.
install -d -m 0755 -o root -g root "$PRINCIPALS_DIR" "$(dirname "$DROPIN")"
printf '%%s\n' "$CA_KEY" >"$CA_FILE"
printf 'diag@%%s\n' "$MACHINE" >"$PRINCIPALS_DIR/$DIAG_USER"
printf '# Managed by cluster-api-provider-tuist (host_ssh.go).\nTrustedUserCAKeys %%s\nAuthorizedPrincipalsFile %%s/%%%%u\n' \
  "$CA_FILE" "$PRINCIPALS_DIR" >"$DROPIN"
chown root:root "$CA_FILE" "$PRINCIPALS_DIR/$DIAG_USER" "$DROPIN"
chmod 0644 "$CA_FILE" "$PRINCIPALS_DIR/$DIAG_USER" "$DROPIN"

/usr/sbin/sshd -t || fail "sshd -t rejected the drop-in"
EFFECTIVE="$(/usr/sbin/sshd -T -C "user=$DIAG_USER,host=$MACHINE,addr=%[11]s")" || fail "sshd -T failed"
if ! printf '%%s\n' "$EFFECTIVE" | grep -qxF "trustedusercakeys $CA_FILE" ||
  ! printf '%%s\n' "$EFFECTIVE" | grep -qxF "authorizedprincipalsfile $PRINCIPALS_DIR/%%u"; then
  EFFECTIVE_SET="$(printf '%%s\n' "$EFFECTIVE" | grep -E '^(trustedusercakeys|authorizedprincipalsfile) ' | tr '\n' ';' || true)"
  CONFIG_LINES="$(grep -nIiE '^[[:space:]]*(include|match|trustedusercakeys|authorizedprincipalsfile)[[:space:]]' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | tr '\n' ';' || true)"
  fail "sshd does not apply $DROPIN (effective: ${EFFECTIVE_SET:-none}; config: ${CONFIG_LINES:-none})"
fi
if printf '%%s\n' "$EFFECTIVE" | grep -qE '^(allowusers|allowgroups) '; then
  fail "sshd_config limits logins with AllowUsers or AllowGroups"
fi

# Socket-activated sshd may not be running; the next connection starts it
# with this config.
if systemctl is-active --quiet ssh.service; then
  systemctl reload ssh.service
fi
TUIST_ROOT
`,
		shellSingleQuote(caKey), shellSingleQuote(machine), hostSSHUser, hostSSHUID, hostSSHHome,
		hostSSHDropIn, hostSSHCAFile, hostSSHPrincipalsDir, hostSSHSudoers, hostSSHRejectedStatus, hostSSHProbeAddress)
}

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
