package bootstrap

import (
	"context"
	"fmt"
	"strings"

	"golang.org/x/crypto/ssh"
)

// Host SSH for Amp orbs: a hidden, non-admin `tuist-diag` user that accepts
// only certificates from Tuist's host SSH CA, for this host's principal.
//
// tuist-ops signs those certificates after a person approves an agent's
// `request_host_ssh` call in Atlas: principal `diag@<machine>`, a KeyID
// naming the approver, thread and approval, `source-address 100.64.0.0/10`
// and `permit-pty` only. The orb reaches :22 through the kube-impersonator's
// `/orb-ssh/<machine>` tunnel, which arrives over the tailnet. Nothing here
// holds a credential: the CA's public half is fleet config, and the
// principal is the host's NodeName (PerHost).
const (
	hostSSHUser = "tuist-diag"
	// hostSSHUID is fixed so a reinstall gets the same owner for the home
	// directory. Below 500 with the system accounts, and the script refuses
	// it when another account already holds it.
	hostSSHUID           = 480
	hostSSHDropIn        = "/etc/ssh/sshd_config.d/010-tuist-host-ssh.conf"
	hostSSHCAFile        = "/etc/ssh/tuist-host-ssh-ca.pub"
	hostSSHPrincipalsDir = "/etc/ssh/tuist-principals"
	hostSSHSudoers       = "/etc/sudoers.d/tuist-diag"
	hostSSHHome          = "/private/var/tuist-diag"
)

// hostSSHCAKey returns cfg.HostSSHCAPublicKey as one `ssh-ed25519 …` line,
// or "" when it is unset or not an Ed25519 public key.
func hostSSHCAKey(cfg Config) string {
	if strings.TrimSpace(cfg.HostSSHCAPublicKey) == "" {
		return ""
	}
	key, _, _, _, err := ssh.ParseAuthorizedKey([]byte(cfg.HostSSHCAPublicKey))
	if err != nil || key.Type() != ssh.KeyAlgoED25519 {
		return ""
	}
	return strings.TrimSpace(string(ssh.MarshalAuthorizedKey(key)))
}

// ValidateHostSSHCAPublicKey reports whether a configured CA key will be
// installed; an empty key is valid and leaves certificate login off.
func ValidateHostSSHCAPublicKey(key string) error {
	if strings.TrimSpace(key) != "" && hostSSHCAKey(Config{HostSSHCAPublicKey: key}) == "" {
		return fmt.Errorf("host SSH CA public key is not one ssh-ed25519 public key")
	}
	return nil
}

func installHostSSH(ctx context.Context, client *ssh.Client, cfg Config) error {
	return RunCommand(ctx, client, renderHostSSHScript(cfg))
}

// renderHostSSHScript installs or removes certificate login for tuist-diag.
//
// With a CA key it:
//
//   - creates tuist-diag: hidden, not an admin, no password, no
//     authorized_keys, so a certificate is the only way in;
//   - gives it a NOPASSWD sudo allowlist of read-only inspection, pinned to
//     full paths. du, ls and lsof take any arguments: none of them can run
//     a command or write a file. tmutil, diskutil and tart have write
//     subcommands, so each is allowed with its exact arguments only. There
//     is no cat or other content reader as root: the host holds kubelet
//     and Tailscale credentials. `always_set_home` makes `tart list` read
//     the admin user's ~/.tart;
//   - writes the CA's public key, a principals file holding only
//     `diag@<NodeName>` for tuist-diag, and an sshd_config.d drop-in with
//     TrustedUserCAKeys and AuthorizedPrincipalsFile. Other users have no
//     principals file, so the fleet admin never accepts a certificate.
//
// sshd is spawned per connection by launchd, so the next login reads the
// drop-in and a broken config would lock out every new session, the
// operator's included. The drop-in therefore has to pass `sshd -t`, and
// `sshd -T` has to show both directives in effect, which also proves the
// stock `Include /etc/ssh/sshd_config.d/*` is there and nothing earlier
// overrides them. Any failure removes the drop-in, CA key and principals
// file and fails the step: the host is left with no certificate login,
// never a half-configured sshd.
//
// Without a CA key (the default) it removes all of that, which is also the
// rollback. The tuist-diag account stays: without a certificate it cannot
// log in.
//
// The CA key is fleet config and in HostConfigHash, so setting or rotating
// it reaches every host on the next drift push. NodeName and SSHUser are
// per-host; the hash renders them empty, and the script refuses to run
// without them.
func renderHostSSHScript(cfg Config) string {
	caKey := hostSSHCAKey(cfg)
	if caKey == "" {
		return fmt.Sprintf(`set -eu
# Certificate login is off: no CA key is configured.
sudo rm -f %[1]s %[2]s %[3]s/%[4]s %[5]s %[5]s.tmp
`, hostSSHDropIn, hostSSHCAFile, hostSSHPrincipalsDir, hostSSHUser, hostSSHSudoers)
	}

	return fmt.Sprintf(`set -eu
CA_KEY=%[1]s
MACHINE=%[2]s
ADMIN_USER=%[3]s
DIAG_USER=%[4]s
DIAG_UID=%[5]d
DIAG_HOME=%[6]s
DROPIN=%[7]s
CA_FILE=%[8]s
PRINCIPALS_DIR=%[9]s
SUDOERS=%[10]s

remove_cert_login() {
  sudo rm -f "$DROPIN" "$CA_FILE" "$PRINCIPALS_DIR/$DIAG_USER"
}
fail() {
  remove_cert_login
  echo "host ssh: $1; certificate login is off on this host" >&2
  exit 1
}

case "$MACHINE" in
  ''|*[!a-z0-9-]*) fail "NodeName $MACHINE is not a Machine name" ;;
esac
case "$ADMIN_USER" in
  ''|*[!A-Za-z0-9._-]*) fail "SSH user $ADMIN_USER is not a user name" ;;
esac

# The user: hidden, not an admin, and no password or authorized_keys.
if ! dscl . -read "/Users/$DIAG_USER" UniqueID >/dev/null 2>&1; then
  if dscl . -list /Users UniqueID | awk -v uid="$DIAG_UID" '$2 == uid { found = 1 } END { exit !found }'; then
    fail "UID $DIAG_UID belongs to another account"
  fi
  sudo dscl . -create "/Users/$DIAG_USER"
  sudo dscl . -create "/Users/$DIAG_USER" UniqueID "$DIAG_UID"
  sudo dscl . -create "/Users/$DIAG_USER" PrimaryGroupID 20
  sudo dscl . -create "/Users/$DIAG_USER" UserShell /bin/zsh
  sudo dscl . -create "/Users/$DIAG_USER" RealName "Tuist diagnostics"
  sudo dscl . -create "/Users/$DIAG_USER" NFSHomeDirectory "$DIAG_HOME"
  sudo dscl . -create "/Users/$DIAG_USER" IsHidden 1
  sudo dscl . -create "/Users/$DIAG_USER" Password '*'
fi
sudo mkdir -p "$DIAG_HOME"
sudo chown "${DIAG_USER}:staff" "$DIAG_HOME"
sudo chmod 0700 "$DIAG_HOME"
if dseditgroup -o checkmember -m "$DIAG_USER" admin >/dev/null 2>&1; then
  fail "$DIAG_USER is an admin"
fi
# With Remote Login limited to listed users, this group is the list.
if dscl . -read /Groups/com.apple.access_ssh >/dev/null 2>&1; then
  sudo dseditgroup -o edit -a "$DIAG_USER" -t user com.apple.access_ssh
fi

# The sudo allowlist, checked by visudo before it replaces the live file.
sudo tee "$SUDOERS.tmp" >/dev/null <<SUDOERS
# Managed by macos-host-bootstrap (installHostSSH). Read-only inspection
# for the certificate-only $DIAG_USER user. Full paths only; commands with
# write subcommands are allowed with their exact arguments only.
Defaults:$DIAG_USER always_set_home
$DIAG_USER ALL=(root) NOPASSWD: /usr/bin/du, /bin/ls, /usr/sbin/lsof, /usr/bin/tmutil listlocalsnapshots /, /usr/sbin/diskutil apfs list
$DIAG_USER ALL=($ADMIN_USER) NOPASSWD: /usr/local/bin/tart list
SUDOERS
sudo chown root:wheel "$SUDOERS.tmp"
sudo chmod 0440 "$SUDOERS.tmp"
if ! sudo visudo -cf "$SUDOERS.tmp" >/dev/null; then
  sudo rm -f "$SUDOERS.tmp"
  fail "visudo rejected the sudo allowlist"
fi
sudo mv -f "$SUDOERS.tmp" "$SUDOERS"

# The CA, this host's principal, then the drop-in that turns them on.
printf '%%s\n' "$CA_KEY" | sudo tee "$CA_FILE" >/dev/null
sudo chown root:wheel "$CA_FILE"
sudo chmod 0644 "$CA_FILE"
sudo mkdir -p "$PRINCIPALS_DIR"
sudo chown root:wheel "$PRINCIPALS_DIR"
sudo chmod 0755 "$PRINCIPALS_DIR"
printf 'diag@%%s\n' "$MACHINE" | sudo tee "$PRINCIPALS_DIR/$DIAG_USER" >/dev/null
sudo chown root:wheel "$PRINCIPALS_DIR/$DIAG_USER"
sudo chmod 0644 "$PRINCIPALS_DIR/$DIAG_USER"
sudo mkdir -p "$(dirname "$DROPIN")"
printf '# Managed by macos-host-bootstrap (installHostSSH).\nTrustedUserCAKeys %%s\nAuthorizedPrincipalsFile %%s/%%%%u\n' "$CA_FILE" "$PRINCIPALS_DIR" | sudo tee "$DROPIN" >/dev/null
sudo chown root:wheel "$DROPIN"
sudo chmod 0644 "$DROPIN"

if ! sudo /usr/sbin/sshd -t; then
  fail "sshd -t rejected the drop-in"
fi
EFFECTIVE="$(sudo /usr/sbin/sshd -T -C "user=$DIAG_USER,host=$MACHINE,addr=100.64.0.1" 2>/dev/null)" ||
  fail "sshd -T failed"
if ! printf '%%s\n' "$EFFECTIVE" | grep -qxF "trustedusercakeys $CA_FILE" ||
  ! printf '%%s\n' "$EFFECTIVE" | grep -qxF "authorizedprincipalsfile $PRINCIPALS_DIR/%%u"; then
  # What decides it, for the operator's event: the effective values and the
  # config lines that include files, open Match blocks or set either option.
  EFFECTIVE_SET="$(printf '%%s\n' "$EFFECTIVE" | grep -E '^(trustedusercakeys|authorizedprincipalsfile) ' | tr '\n' ';' || true)"
  CONFIG_LINES="$(sudo grep -nIiE '^[[:space:]]*(include|match|trustedusercakeys|authorizedprincipalsfile)[[:space:]]' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/* 2>/dev/null | tr '\n' ';' || true)"
  fail "sshd does not apply $DROPIN (effective: ${EFFECTIVE_SET:-none}; config: ${CONFIG_LINES:-none})"
fi
`,
		shellQuote(caKey), shellQuote(cfg.NodeName), shellQuote(cfg.SSHUser),
		hostSSHUser, hostSSHUID, hostSSHHome, hostSSHDropIn, hostSSHCAFile, hostSSHPrincipalsDir, hostSSHSudoers)
}
