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
	hostSSHGuard         = "/usr/local/libexec/tuist-diag-guard"
	hostSSHGuardLabel    = "dev.tuist.diag-guard"
	// The stock /etc/pf.conf evaluates every com.apple/* anchor, so the
	// rule needs no pf.conf edit.
	hostSSHPFAnchor = "com.apple/tuist.diag"
	hostSSHPFRules  = "/etc/pf.anchors/tuist.diag"
	// hostSSHAuthLog holds sshd's and sudo's unified log lines; the log
	// shipper sends it as hostSSHAuthLogJob.
	hostSSHAuthLog      = "/var/log/tuist-host-auth.log"
	hostSSHAuthLogLabel = "dev.tuist.host-auth-log"
	hostSSHAuthLogJob   = "tuist-macos-host-auth"
	// hostSSHMaxSessionSeconds bounds how long anything of tuist-diag's
	// runs: tuist-ops' longest certificate (an hour) plus its clock skew.
	hostSSHMaxSessionSeconds = 60*60 + 60

	// The operator tier: tuist-ops-diag logs in with an `ops@<machine>`
	// certificate. It may reach the public internet, never a private
	// network or this host, and its one command as root beyond tuist-diag's
	// is hostSSHVMWrapper.
	hostSSHOpsUser = "tuist-ops-diag"
	hostSSHOpsUID  = 481
	hostSSHOpsHome = "/private/var/tuist-ops-diag"
	// hostSSHVMWrapper checks every argument and runs tart as the admin
	// user, for diag-* VMs only (hostSSHVMWrapperBody).
	hostSSHVMWrapper = "/usr/local/libexec/tuist-diag-vm"
	// hostSSHVMState records the diag VMs the wrapper started, root's and
	// outside the home a reinstall recreates, so the guard removes them
	// once no operator session is left.
	hostSSHVMState = "/private/var/db/tuist-diag-vm"
	// hostSSHVMMinFreePercent is the free disk below which the wrapper
	// starts no VM. Rack hosts run between tart-kubelet's 15% reclaim floor
	// and about 30% free (the image cache fills the rest), and a diag VM is
	// a copy-on-write clone of a golden base, so 20% leaves room for it
	// without blocking most hosts.
	hostSSHVMMinFreePercent = 20
	// hostSSHVMLinuxImage is the one image `start --linux` pulls, pinned by
	// digest: Cirrus Labs' Ubuntu 24.04 arm64, which ships Tart's guest agent
	// for `tart exec`. It runs with nested virtualization, the only way to
	// test /dev/kvm on a Mac (Apple offers it to Linux guests only).
	hostSSHVMLinuxImage = "ghcr.io/cirruslabs/ubuntu@sha256:a7d48cd6b781947ca17d11c32e8477ef9bc1ac2ada166683b6542583177ebd47"
	// hostSSHOpsBlocked is every destination tuist-ops-diag's own
	// connections may not reach: loopback, the machines segments, the
	// tailnet, the pod and VM ranges, link-local and multicast.
	hostSSHOpsBlocked = "127.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/4, ::1, fc00::/7, fe80::/10, ff00::/8"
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
//   - creates tuist-diag: hidden, not an admin, no password, with an empty
//     home that root owns, so a session cannot plant a key or a startup
//     file there for a later login;
//   - gives it a NOPASSWD sudo allowlist of read-only inspection, pinned to
//     full paths. du, ls and lsof take any arguments: none of them can run
//     a command or write a file (macOS's lsof is built without the `-D`
//     device cache, the one option that writes one). tmutil, diskutil and
//     tart have write subcommands, so each is allowed with its exact
//     arguments only. There is no cat or other content reader as root: the
//     host holds kubelet and Tailscale credentials. `always_set_home` makes
//     `tart list` read the admin user's ~/.tart;
//   - writes the CA's public key, a principals file holding only
//     `diag@<NodeName>` for tuist-diag, and an sshd_config.d drop-in
//     (hostSSHDropInConfig) with TrustedUserCAKeys, AuthorizedPrincipalsFile
//     and a Match block that gives tuist-diag the certificate and nothing
//     else: no authorized_keys, no forwarding. Other users have no
//     principals file, so the fleet admin never accepts a certificate;
//   - keeps a session from outliving its grant: cron and at refuse the
//     user, and the dev.tuist.diag-guard LaunchDaemon runs every 30 seconds
//     to reload a pf rule that blocks every connection a tuist-diag process
//     opens (so the shell cannot use the host's tailnet tag), drop any
//     crontab or at job, and boot out the user's launchd domain and kill
//     every tuist-diag process once the user
//     has no SSH session or its oldest process is older than the longest
//     certificate (sshd checks a certificate's expiry only at login);
//   - streams sshd's unified log lines to hostSSHAuthLog, where sudo also
//     logs tuist-diag's commands, and the log shipper sends that file to
//     Pulse (renderLogShipperInstallScript);
//   - does the same for tuist-ops-diag, the operator tier (`ops@<NodeName>`),
//     except that its pf rule blocks only private networks and this host,
//     and its sudo adds hostSSHVMWrapper, which runs diag-* VMs on a host
//     with no other VM running and whose leftovers the guard removes once
//     the session ends.
//
// sshd is spawned per connection by launchd, so the next login reads the
// drop-in and a broken config would lock out every new session, the
// operator's included. The drop-in therefore has to pass `sshd -t`,
// `sshd -T` has to show it in effect for tuist-diag, which also proves the
// stock `Include /etc/ssh/sshd_config.d/*` is there and nothing earlier
// overrides it, and the admin user's `sshd -T` must not change. Any failure
// removes the drop-in, CA key and principals file and fails the step: the
// host is left with no certificate login, never a half-configured sshd.
//
// Without a CA key (the default) it removes all of that, which is also the
// rollback, and kills tuist-diag's processes. The tuist-diag account stays:
// without a certificate it cannot log in.
//
// The CA key is fleet config and in HostConfigHash, so setting or rotating
// it reaches every host on the next drift push. NodeName and SSHUser are
// per-host; the hash renders them empty, and the script refuses to run
// without them.
func renderHostSSHScript(cfg Config) string {
	vars := fmt.Sprintf(`DIAG_USER=%s
DIAG_UID=%d
DIAG_HOME=%s
OPS_USER=%s
OPS_UID=%d
OPS_HOME=%s
VM_WRAPPER=%s
VM_STATE=%s
DROPIN=%s
CA_FILE=%s
PRINCIPALS_DIR=%s
SUDOERS=%s
GUARD=%s
GUARD_LABEL=%s
PF_ANCHOR=%s
PF_RULES=%s
AUTH_LOG=%s
AUTH_LOG_LABEL=%s
MAX_SESSION_SECONDS=%d
`, hostSSHUser, hostSSHUID, hostSSHHome, hostSSHOpsUser, hostSSHOpsUID, hostSSHOpsHome, hostSSHVMWrapper, hostSSHVMState, hostSSHDropIn, hostSSHCAFile, hostSSHPrincipalsDir, hostSSHSudoers,
		hostSSHGuard, hostSSHGuardLabel, hostSSHPFAnchor, hostSSHPFRules, hostSSHAuthLog, hostSSHAuthLogLabel, hostSSHMaxSessionSeconds)
	caKey := hostSSHCAKey(cfg)
	if caKey == "" {
		return "set -eu\n# Certificate login is off: no CA key is configured.\n" + vars + hostSSHRemoveScript
	}
	// A diag VM is at most what tart-kubelet advertises for runners.
	maxCPU, maxMemoryMB := cfg.HostCPU, cfg.HostMemoryMB
	if maxCPU == 0 {
		maxCPU = 8
	}
	if maxMemoryMB == 0 {
		maxMemoryMB = 16384
	}
	return "set -eu\n" + fmt.Sprintf("CA_KEY=%s\nMACHINE=%s\nADMIN_USER=%s\n", shellQuote(caKey), shellQuote(cfg.NodeName), shellQuote(cfg.SSHUser)) +
		vars + fmt.Sprintf("MAX_CPU=%d\nMAX_MEMORY_MB=%d\nMIN_FREE_PERCENT=%d\nLINUX_IMAGE=%s\nOPS_BLOCKED=%s\n", maxCPU, maxMemoryMB, hostSSHVMMinFreePercent, shellQuote(hostSSHVMLinuxImage), shellQuote(hostSSHOpsBlocked)) +
		strings.NewReplacer("@DROPIN_CONFIG@\n", hostSSHDropInConfig(), "@GUARD_BODY@\n", hostSSHGuardBody, "@WRAPPER_BODY@\n", hostSSHVMWrapperBody).Replace(hostSSHInstallScript)
}

// hostSSHDropInConfig is the sshd_config.d drop-in: the CA and principals
// for certificate login, then tuist-diag's own rules. OpenSSH (9.6 and
// 10.3 checked) ends a Match block with the included file, and `Match all`
// closes it regardless, so the sshd_config lines after the Include apply to
// every user as before; the install checks that with `sshd -T`.
func hostSSHDropInConfig() string {
	return fmt.Sprintf(`# Managed by macos-host-bootstrap (installHostSSH).
TrustedUserCAKeys %s
AuthorizedPrincipalsFile %s/%%u
# tuist-diag and tuist-ops-diag log in with a tuist-ops certificate and
# nothing else, and get a shell and nothing else: no port, socket or agent
# forwarding, no tunnel and no ~/.ssh/rc.
Match User %s,%s
	AuthorizedKeysFile none
	PasswordAuthentication no
	KbdInteractiveAuthentication no
	HostbasedAuthentication no
	DisableForwarding yes
	PermitTunnel no
	PermitUserRC no
Match all
`, hostSSHCAFile, hostSSHPrincipalsDir, hostSSHUser, hostSSHOpsUser)
}

const hostSSHRemoveScript = `if [ -x "$VM_WRAPPER" ]; then
  sudo "$VM_WRAPPER" cleanup >/dev/null 2>&1 || true
fi
sudo pkill -KILL -U "$DIAG_UID" 2>/dev/null || true
sudo pkill -KILL -U "$OPS_UID" 2>/dev/null || true
sudo rm -f "$DROPIN" "$CA_FILE" "$PRINCIPALS_DIR/$DIAG_USER" "$PRINCIPALS_DIR/$OPS_USER" "$SUDOERS" "$SUDOERS.tmp"
for label in "$GUARD_LABEL" "$AUTH_LOG_LABEL"; do
  sudo launchctl bootout "system/$label" 2>/dev/null || true
  sudo rm -f "/Library/LaunchDaemons/$label.plist"
done
sudo rm -f "$GUARD" "$GUARD.tmp" "$PF_RULES" "$PF_RULES.tmp" "$VM_WRAPPER" "$VM_WRAPPER.tmp"
sudo /sbin/pfctl -q -a "$PF_ANCHOR" -F all 2>/dev/null || true
`

const hostSSHInstallScript = `
remove_cert_login() {
  sudo rm -f "$DROPIN" "$CA_FILE" "$PRINCIPALS_DIR/$DIAG_USER" "$PRINCIPALS_DIR/$OPS_USER"
}
fail() {
  echo "host ssh: $1" >&2
  exit 1
}
# However the script stops short, by fail or any other failing command,
# certificate login is off: the previous install stays in force otherwise.
# The script runs in the admin user's login shell (zsh on macOS), where
# $status is read-only, so the exit code goes in rc.
cert_login_off() {
  rc=$?
  trap - EXIT
  [ "$rc" -eq 0 ] && exit 0
  remove_cert_login
  sudo pkill -KILL -U "$DIAG_UID" 2>/dev/null || true
  sudo pkill -KILL -U "$OPS_UID" 2>/dev/null || true
  echo "host ssh: certificate login is off on this host" >&2
  exit "$rc"
}
trap cert_login_off EXIT
trap 'exit 1' HUP INT TERM

case "$MACHINE" in
  ''|*[!a-z0-9-]*) fail "NodeName $MACHINE is not a Machine name" ;;
esac
case "$ADMIN_USER" in
  ''|*[!A-Za-z0-9._-]*) fail "SSH user $ADMIN_USER is not a user name" ;;
esac

# The users (tuist-diag, and tuist-ops-diag for the operator tier): hidden,
# not admins, and no password. Each home is root's and empty. Recreating it
# also drops whatever a session wrote there while the user owned it
# (authorized_keys, rc files).
create_user() {
  if ! dscl . -read "/Users/$1" UniqueID >/dev/null 2>&1; then
    if dscl . -list /Users UniqueID | awk -v uid="$2" '$2 == uid { found = 1 } END { exit !found }'; then
      fail "UID $2 belongs to another account"
    fi
    sudo dscl . -create "/Users/$1"
    sudo dscl . -create "/Users/$1" UniqueID "$2"
    sudo dscl . -create "/Users/$1" PrimaryGroupID 20
    sudo dscl . -create "/Users/$1" UserShell /bin/zsh
    sudo dscl . -create "/Users/$1" RealName "$3"
    sudo dscl . -create "/Users/$1" NFSHomeDirectory "$4"
    sudo dscl . -create "/Users/$1" IsHidden 1
    sudo dscl . -create "/Users/$1" Password '*'
  fi
  sudo rm -rf "$4"
  sudo mkdir -p "$4"
  sudo chown root:wheel "$4"
  sudo chmod 0755 "$4"
  if dseditgroup -o checkmember -m "$1" admin >/dev/null 2>&1; then
    fail "$1 is an admin"
  fi
  # With Remote Login limited to listed users, this group is the list.
  if dscl . -read /Groups/com.apple.access_ssh >/dev/null 2>&1; then
    sudo dseditgroup -o edit -a "$1" -t user com.apple.access_ssh
  fi
}
create_user "$DIAG_USER" "$DIAG_UID" "Tuist diagnostics" "$DIAG_HOME"
create_user "$OPS_USER" "$OPS_UID" "Tuist operator diagnostics" "$OPS_HOME"
# The operator's scratch directory, shared into its diag VMs as "scratch":
# its own, and the staff group's, since tart runs as the admin user. The
# "env" share marks the VM a sandbox, as sandboxd does: a runner image
# without it finds no /etc/tuist.env, and dispatch-poll.sh halts the VM.
sudo mkdir -p "$OPS_HOME/scratch" "$OPS_HOME/env"
sudo chown "$OPS_UID:20" "$OPS_HOME/scratch"
sudo chmod 0770 "$OPS_HOME/scratch"
printf 'TUIST_SANDBOX=1\n' | sudo tee "$OPS_HOME/env/tuist.env" >/dev/null
sudo chown root:wheel "$OPS_HOME/env" "$OPS_HOME/env/tuist.env"
sudo chmod 0755 "$OPS_HOME/env"
sudo chmod 0644 "$OPS_HOME/env/tuist.env"
# No scheduled jobs: cron and at read their deny files when there is no
# allow file, and an allow file without the user refuses it as well.
# They live in /private/var/at, which macOS protects from a root shell
# without Full Disk Access (as on the rack hosts: "Operation not
# permitted"). Then the deny is skipped: the same protection keeps crontab
# from installing a table, and the guard kills anything cron or at starts
# for tuist-diag, since its parent is not a root sshd.
for deny in /usr/lib/cron/cron.deny /usr/lib/cron/at.deny; do
  for user in "$DIAG_USER" "$OPS_USER"; do
    if ! grep -qxF "$user" "$deny" 2>/dev/null; then
      printf '%s\n' "$user" | sudo tee -a "$deny" >/dev/null 2>&1 ||
        echo "host ssh: $deny is not writable here; relying on the guard" >&2
    fi
  done
done

# The sudo allowlist, checked by visudo before it replaces the live file.
sudo tee "$SUDOERS.tmp" >/dev/null <<SUDOERS
# Managed by macos-host-bootstrap (installHostSSH). Read-only inspection
# for the certificate-only $DIAG_USER user. Full paths only; commands with
# write subcommands are allowed with their exact arguments only.
Defaults:$DIAG_USER always_set_home, secure_path=/usr/bin:/bin:/usr/sbin:/sbin, log_allowed, loglinelen=0, logfile=$AUTH_LOG
$DIAG_USER ALL=(root) NOPASSWD: /usr/bin/du, /bin/ls, /usr/sbin/lsof, /usr/bin/tmutil listlocalsnapshots /, /usr/sbin/diskutil apfs list
$DIAG_USER ALL=($ADMIN_USER) NOPASSWD: /usr/local/bin/tart list
# The operator tier: the same inspection, and diag VMs through the wrapper,
# which checks its own arguments.
Defaults:$OPS_USER always_set_home, secure_path=/usr/bin:/bin:/usr/sbin:/sbin, log_allowed, loglinelen=0, logfile=$AUTH_LOG
$OPS_USER ALL=(root) NOPASSWD: /usr/bin/du, /bin/ls, /usr/sbin/lsof, /usr/bin/tmutil listlocalsnapshots /, /usr/sbin/diskutil apfs list, $VM_WRAPPER
$OPS_USER ALL=($ADMIN_USER) NOPASSWD: /usr/local/bin/tart list
SUDOERS
sudo chown root:wheel "$SUDOERS.tmp"
sudo chmod 0440 "$SUDOERS.tmp"
if ! sudo visudo -cf "$SUDOERS.tmp" >/dev/null; then
  sudo rm -f "$SUDOERS.tmp"
  fail "visudo rejected the sudo allowlist"
fi
sudo mv -f "$SUDOERS.tmp" "$SUDOERS"

# load_daemon LABEL installs the plist on stdin and (re)loads the job only
# when it changed or is not loaded: every bootstrap is a Background Task
# Management event, which the drift roll should not repeat for nothing.
load_daemon() {
  NEW="$(mktemp)"
  cat >"$NEW"
  PLIST="/Library/LaunchDaemons/$1.plist"
  if ! sudo cmp -s "$NEW" "$PLIST" || ! sudo launchctl print "system/$1" >/dev/null 2>&1; then
    sudo tee "$PLIST" <"$NEW" >/dev/null
    sudo chown root:wheel "$PLIST"
    sudo chmod 0644 "$PLIST"
    sudo launchctl bootout "system/$1" 2>/dev/null || true
    if ! sudo launchctl bootstrap system "$PLIST"; then
      rm -f "$NEW"
      fail "launchd did not load $1"
    fi
  fi
  rm -f "$NEW"
}

# The guard: tuist-diag's egress rule, and nothing of its own outliving its
# session or the longest certificate.
sudo mkdir -p "$(dirname "$PF_RULES")" "$(dirname "$GUARD")"
# Both written aside and renamed: the guard loads the rules, and launchd
# runs the guard (which sh reads as it goes), every 30 seconds.
sudo tee "$PF_RULES.tmp" >/dev/null <<PF
# Managed by macos-host-bootstrap (installHostSSH). Nothing tuist-diag runs
# may open a connection, to the network or to this host, and nothing
# tuist-ops-diag runs may reach a private network or this host.
block return out quick proto { tcp, udp } user $DIAG_UID
block return out quick proto { tcp, udp } from any to { $OPS_BLOCKED } user $OPS_UID
PF
{
  printf '#!/bin/sh\n# Managed by macos-host-bootstrap (installHostSSH).\n'
  printf 'DIAG_USER=%s\nDIAG_UID=%s\nOPS_USER=%s\nOPS_UID=%s\nOPS_SCRATCH=%s\nVM_WRAPPER=%s\nVM_STATE=%s\nPF_ANCHOR=%s\nPF_RULES=%s\nMAX_SESSION_SECONDS=%s\n' \
    "$DIAG_USER" "$DIAG_UID" "$OPS_USER" "$OPS_UID" "$OPS_HOME/scratch" "$VM_WRAPPER" "$VM_STATE" "$PF_ANCHOR" "$PF_RULES" "$MAX_SESSION_SECONDS"
  cat <<'GUARD'
@GUARD_BODY@
GUARD
} | sudo tee "$GUARD.tmp" >/dev/null
# The operator's wrapper, which the guard runs to clean up after a session.
# It runs as root with the caller's environment, which the stock sudoers
# keeps PATH from (secure_path above is the other half), so it sets its own.
{
  printf '#!/bin/sh\n# Managed by macos-host-bootstrap (installHostSSH).\nPATH=/usr/bin:/bin:/usr/sbin:/sbin\nexport PATH\n'
  printf 'ADMIN_USER=%s\nTART=/usr/local/bin/tart\nPFCTL=/sbin/pfctl\nOPS_SCRATCH=%s\nENV_SHARE=%s\nVM_STATE=%s\nAUTH_LOG=%s\nMAX_CPU=%s\nMAX_MEMORY_MB=%s\nMIN_FREE_PERCENT=%s\nLINUX_IMAGE=%s\n' \
    "$ADMIN_USER" "$OPS_HOME/scratch" "$OPS_HOME/env" "$VM_STATE" "$AUTH_LOG" "$MAX_CPU" "$MAX_MEMORY_MB" "$MIN_FREE_PERCENT" "$LINUX_IMAGE"
  cat <<'WRAPPER'
@WRAPPER_BODY@
WRAPPER
} | sudo tee "$VM_WRAPPER.tmp" >/dev/null
sudo chown root:wheel "$PF_RULES.tmp" "$GUARD.tmp" "$VM_WRAPPER.tmp"
sudo chmod 0644 "$PF_RULES.tmp"
sudo chmod 0755 "$GUARD.tmp" "$VM_WRAPPER.tmp"
sudo mv -f "$PF_RULES.tmp" "$PF_RULES"
sudo mv -f "$VM_WRAPPER.tmp" "$VM_WRAPPER"
sudo mv -f "$GUARD.tmp" "$GUARD"
load_daemon "$GUARD_LABEL" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$GUARD_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$GUARD</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>StartInterval</key>
  <integer>30</integer>
</dict>
</plist>
PLIST
GUARD_ERR="$(sudo "$GUARD" 2>&1 >/dev/null)" || fail "$GUARD failed: $(printf '%s' "$GUARD_ERR" | tr '\n' ';')"
sudo /sbin/pfctl -s info 2>/dev/null | grep -q '^Status: Enabled' || fail "pf is not enabled"
for uid in "$DIAG_UID" "$OPS_UID"; do
  sudo /sbin/pfctl -a "$PF_ANCHOR" -sr 2>/dev/null | grep -q "user = $uid" ||
    fail "pf does not limit UID $uid's egress"
done

# sshd's own log lines (who logged in, with which certificate, and who was
# refused), without the libraries' chatter, and through the sudoers logfile
# above every sudo tuist-diag ran or was refused, for the log shipper. The
# stock sudoers sets !log_allowed, so sudo logs no allowed command otherwise.
sudo touch "$AUTH_LOG"
sudo chown root:admin "$AUTH_LOG"
sudo chmod 0640 "$AUTH_LOG"
load_daemon "$AUTH_LOG_LABEL" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$AUTH_LOG_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/log</string>
    <string>stream</string>
    <string>--style</string>
    <string>syslog</string>
    <string>--level</string>
    <string>info</string>
    <string>--predicate</string>
    <string>process BEGINSWITH "sshd" AND (senderImagePath BEGINSWITH "/usr/libexec/sshd" OR senderImagePath == "/usr/sbin/sshd")</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>$AUTH_LOG</string>
</dict>
</plist>
PLIST

# The CA, this host's principal, then the drop-in that turns them on. Apart
# from the CA and principals, the drop-in must leave the admin user's config
# as it was.
admin_config() {
  sudo /usr/sbin/sshd -T -C "user=$ADMIN_USER,host=$MACHINE,addr=100.64.0.1" 2>&1 |
    grep -viE '^(trustedusercakeys|authorizedprincipalsfile) '
}
ADMIN_BEFORE="$(admin_config)" || fail "sshd -T failed before the drop-in"
printf '%s\n' "$CA_KEY" | sudo tee "$CA_FILE" >/dev/null
sudo chown root:wheel "$CA_FILE"
sudo chmod 0644 "$CA_FILE"
sudo mkdir -p "$PRINCIPALS_DIR"
sudo chown root:wheel "$PRINCIPALS_DIR"
sudo chmod 0755 "$PRINCIPALS_DIR"
printf 'diag@%s\n' "$MACHINE" | sudo tee "$PRINCIPALS_DIR/$DIAG_USER" >/dev/null
printf 'ops@%s\n' "$MACHINE" | sudo tee "$PRINCIPALS_DIR/$OPS_USER" >/dev/null
sudo chown root:wheel "$PRINCIPALS_DIR/$DIAG_USER" "$PRINCIPALS_DIR/$OPS_USER"
sudo chmod 0644 "$PRINCIPALS_DIR/$DIAG_USER" "$PRINCIPALS_DIR/$OPS_USER"
sudo mkdir -p "$(dirname "$DROPIN")"
sudo tee "$DROPIN" >/dev/null <<'DROPIN'
@DROPIN_CONFIG@
DROPIN
sudo chown root:wheel "$DROPIN"
sudo chmod 0644 "$DROPIN"

if ! sudo /usr/sbin/sshd -t; then
  fail "sshd -t rejected the drop-in"
fi
# Both streams, matched without case: on the Scaleway Macs (macOS 26.3)
# part of sshd -T's dump arrives on stderr in sshd_config's own case
# ("Port 22"), and TrustedUserCAKeys was never among the stdout lines.
for user in "$DIAG_USER" "$OPS_USER"; do
  EFFECTIVE="$(sudo /usr/sbin/sshd -T -C "user=$user,host=$MACHINE,addr=100.64.0.1" 2>&1)" ||
    fail "sshd -T failed"
  for want in "trustedusercakeys $CA_FILE" "authorizedprincipalsfile $PRINCIPALS_DIR/%u" \
    "authorizedkeysfile none" "disableforwarding yes" "permituserrc no"; do
    if ! printf '%s\n' "$EFFECTIVE" | grep -qixF "$want"; then
      # What decides it, for the operator's event: the config lines that
      # include files, open Match blocks or set these options.
      CONFIG_LINES="$(sudo grep -nIiE '^[[:space:]]*(include|match|trustedusercakeys|authorizedprincipalsfile|authorizedkeysfile|disableforwarding)[[:space:]]' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/* 2>/dev/null | tr '\n' ';' || true)"
      # And what sshd -T printed for them, out of how many lines, and said.
      EFFECTIVE_SET="$(printf '%s\n' "$EFFECTIVE" | grep -iE '^(trustedusercakeys|authorizedprincipalsfile|authorizedkeysfile|disableforwarding|permituserrc) ' | tr '\n' ';' || true)"
      SSHD_STDERR="$(sudo /usr/sbin/sshd -T -C "user=$user,host=$MACHINE,addr=100.64.0.1" 2>&1 >/dev/null | head -n 3 | tr '\n' ';' || true)"
      fail "sshd does not apply \"$want\" from $DROPIN to $user (effective: ${EFFECTIVE_SET:-none} of $(printf '%s\n' "$EFFECTIVE" | wc -l | tr -d ' ') lines; stderr: ${SSHD_STDERR:-none}; config: ${CONFIG_LINES:-none})"
    fi
  done
done
ADMIN_AFTER="$(admin_config)" || fail "sshd -T failed"
if [ "$ADMIN_BEFORE" != "$ADMIN_AFTER" ]; then
  fail "$DROPIN changes sshd's config for $ADMIN_USER"
fi
`

// hostSSHGuardBody is tuist-diag-guard after its variables (see the install
// script), run every 30 seconds as root. It treats tuist-diag and
// tuist-ops-diag alike, and once the operator has no session it also
// removes the diag VMs it started and empties its scratch directory.
const hostSSHGuardBody = `status=0
# Loaded every pass, so a pf reload that dropped the anchor is back within
# the interval. The stock pf.conf evaluates every com.apple/* anchor.
# pfctl's own errors go to stderr, which the install reports.
/sbin/pfctl -s info 2>/dev/null | grep -q '^Status: Enabled' || /sbin/pfctl -E >/dev/null || status=1
/sbin/pfctl -q -a "$PF_ANCHOR" -f "$PF_RULES" || status=1
rm -f "/private/var/at/tabs/$DIAG_USER" "/private/var/at/tabs/$OPS_USER"
find /private/var/at/jobs -maxdepth 1 -type f \( -user "$DIAG_UID" -o -user "$OPS_UID" \) -delete 2>/dev/null
# A session is a process of the user's whose parent is root's sshd-session
# (or sshd) for that connection, and the session is as old as that parent.
# Titles and ages of the user's own processes prove nothing: it can name a
# process sshd and respawn it. It cannot give one a root sshd parent: an
# orphan goes to launchd, sudo runs only root and admin commands, and an
# sshd it starts itself runs as the user. sshd checks a certificate's
# expiry only at login, so a session ends at the longest certificate's
# lifetime here, and anything it started ends with it.
PS_ROWS="$(ps -A -o pid=,ppid=,uid=,etime=,ucomm=)"
session_live() {
  printf '%s\n' "$PS_ROWS" | awk -v uid="$1" -v max="$MAX_SESSION_SECONDS" '
  function seconds(t,   d, i, n, j, p, s) {
    d = 0
    if (i = index(t, "-")) { d = substr(t, 1, i - 1); t = substr(t, i + 1) }
    n = split(t, p, ":"); s = 0
    for (j = 1; j <= n; j++) s = s * 60 + p[j]
    return s + d * 86400
  }
  NF { ppid[$1] = $2; user[$1] = $3; age[$1] = seconds($4); comm[$1] = $5 }
  END {
    live = 0; old = 0
    for (pid in user) {
      if (user[pid] != uid) continue
      parent = ppid[pid]
      if (!(parent in user) || user[parent] != 0 || comm[parent] !~ /(^|\/)sshd(-session)?$/) continue
      live = 1
      if (age[parent] > max) old = 1
    }
    print (live && !old) ? 1 : 0
  }'
}
# Booting out the user's launchd domain first stops launchd restarting
# what runs there.
for uid in "$DIAG_UID" "$OPS_UID"; do
  if [ "$(session_live "$uid")" != 1 ]; then
    launchctl bootout "user/$uid" 2>/dev/null
    pkill -KILL -U "$uid" 2>/dev/null
  fi
done
# The operator's VMs and files outlive its processes until this pass: they
# are the admin's (tart) and the scratch directory's. Checked first, so an
# idle host runs no tart.
if [ "$(session_live "$OPS_UID")" != 1 ] &&
  { [ -n "$(ls -A "$VM_STATE" 2>/dev/null)" ] || [ -n "$(ls -A "$OPS_SCRATCH" 2>/dev/null)" ]; }; then
  "$VM_WRAPPER" cleanup >/dev/null || status=1
fi
exit "$status"
`

// hostSSHVMWrapperBody is tuist-diag-vm after its variables (see the
// install script): the operator tier's one command as root. sudoers cannot
// limit arguments safely (`*` also matches spaces), so every argument is
// checked here before tart runs, as the admin user, and only on VMs named
// diag-*. `start` boots one from a local golden base, or with `--linux`
// from hostSSHVMLinuxImage with nested virtualization on, and only on a host
// that runs no other VM, so the host has to be cordoned and drained first;
// it pulls only that pinned image (cleanup deletes it again) and never
// pushes, resizes, suspends or shares any other directory.
// `powermode` sets the host's energy mode (automatic, low or high) and
// records the mode it found in the VM state directory, so the guard's
// cleanup restores it once the operator's session ends.
// The guest runs as the admin, so tuist-ops-diag's own pf rule (`user`)
// never matches its traffic: the VM guard (renderVMGuardScript) keeps it off
// private networks and this host, by its vmnet source on the vmnet bridges.
// start therefore offers vmnet only, never bridged (whose guest takes an
// address on the machines segment that no rule matches), and refuses while
// the VM guard is not loaded.
// Each call and its exit code go to the host auth log, which is shipped, one
// line each: the arguments' control characters are logged as `?`.
const hostSSHVMWrapperBody = `set -u
CALLER="${SUDO_USER:-$(id -un)}"
log() {
  printf '%s tuist-diag-vm[%s]: caller=%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$$" "$CALLER" "$(printf '%s' "$*" | LC_ALL=C tr -c '[:print:]' '?')" >>"$AUTH_LOG" 2>/dev/null || true
}
log "args: $*"
trap 'rc=$?; log "exit $rc"' EXIT
refuse() {
  echo "tuist-diag-vm: $1" >&2
  exit 2
}
usage() {
  refuse "usage: tuist-diag-vm start <diag-name> [--golden <tuist-golden-name> | --linux] [--cpu N] [--memory MB]
       tuist-diag-vm exec <diag-name> <command...>
       tuist-diag-vm ip|stop|delete <diag-name>
       tuist-diag-vm powermode [automatic|low|high]
       tuist-diag-vm list|cleanup"
}
# The host's energy mode, as pmset numbers it: 0 automatic, 1 low, 2 high.
current_powermode() {
  pmset -g | awk '$1 == "powermode" { print $2; exit }'
}
as_admin() {
  sudo -n -u "$ADMIN_USER" -H "$TART" "$@"
}
# Tart's auto-prune sizes a pull by the image's virtual disk and deletes the
# host's cached runner images until that fits (tart-kubelet/AGENTS.md).
pull_as_admin() {
  sudo -n -u "$ADMIN_USER" -H /usr/bin/env TART_NO_AUTO_PRUNE=1 "$TART" "$@"
}
check_name() {
  case "$1" in
    diag-*) ;;
    *) refuse "$1 is not a diag VM: their names start with diag-" ;;
  esac
  suffix="${1#diag-}"
  case "$suffix" in
    ''|*[!a-z0-9-]*) refuse "$1: after diag-, use a-z, 0-9 and -" ;;
  esac
  [ "${#suffix}" -le 20 ] || refuse "$1: at most 20 characters after diag-"
}
number() {
  case "$2" in
    ''|*[!0-9]*) refuse "$1 takes a number" ;;
  esac
}
local_vms() {
  as_admin list --source local --quiet
}
# A VM runs while a tart process runs it, as tart-kubelet tells: tart list's
# State is not updated when a backgrounded VM exits.
running_vms() {
  ps -A -o ucomm=,args= | awk '$1 == "tart" && $3 == "run" { print $4 }'
}

[ $# -ge 1 ] || usage
command="$1"
shift
case "$command" in
  start)
    [ $# -ge 1 ] || usage
    name="$1"
    shift
    check_name "$name"
    golden= cpu= memory= linux=
    while [ $# -gt 0 ]; do
      if [ "$1" = --linux ]; then
        linux=1
        shift
        continue
      fi
      [ $# -ge 2 ] || usage
      case "$1" in
        --golden) golden="$2" ;;
        --cpu) number "$1" "$2"; cpu="$2" ;;
        --memory) number "$1" "$2"; memory="$2" ;;
        *) usage ;;
      esac
      shift 2
    done
    [ -z "$linux" ] || [ -z "$golden" ] || refuse "--linux boots the pinned Linux image, not a golden base"
    if [ -n "$cpu" ] && { [ "$cpu" -lt 1 ] || [ "$cpu" -gt "$MAX_CPU" ]; }; then
      refuse "--cpu is 1 to $MAX_CPU on this host"
    fi
    if [ -n "$memory" ] && { [ "$memory" -lt 2048 ] || [ "$memory" -gt "$MAX_MEMORY_MB" ]; }; then
      refuse "--memory is 2048 to $MAX_MEMORY_MB MB on this host"
    fi
    # The VM guard's private-destination drop, which keeps the guest off
    # private networks and this host.
    # pfctl lists an anchor's rules while pf is disabled too.
    "$PFCTL" -s info 2>/dev/null | grep -q '^Status: Enabled' &&
      "$PFCTL" -a com.apple/tuist.vmguard -sr 2>/dev/null | grep -qF 'from <vm_sources> to <vm_private_dst>' ||
      refuse "the VM guard (com.apple/tuist.vmguard) is not loaded or pf is disabled: start none"
    for vm in $(running_vms); do
      case "$vm" in
        diag-*) refuse "$vm is running: one diag VM at a time" ;;
        *) refuse "$vm is running: cordon and drain the host first" ;;
      esac
    done
    vms="$(local_vms)" || exit 1
    if printf '%s\n' "$vms" | grep -qxF "$name"; then
      refuse "$name exists: delete it first"
    fi
    goldens="$(printf '%s\n' "$vms" | grep '^tuist-golden-' || true)"
    if [ -n "$linux" ]; then
      golden="$LINUX_IMAGE"
    elif [ -z "$golden" ]; then
      [ -n "$goldens" ] || refuse "this host has no golden base"
      [ "$(printf '%s\n' "$goldens" | wc -l | tr -d ' ')" = 1 ] ||
        refuse "pick a golden base with --golden: $(printf '%s\n' "$goldens" | tr '\n' ' ')"
      golden="$goldens"
    elif ! printf '%s\n' "$goldens" | grep -qxF "$golden"; then
      refuse "$golden is not a golden base on this host"
    fi
    free="$(df -kP "/Users/$ADMIN_USER" | awk 'NR == 2 { print int($4 * 100 / $2) }')"
    [ "${free:-0}" -ge "$MIN_FREE_PERCENT" ] || refuse "only ${free:-0}% of the disk is free; start needs $MIN_FREE_PERCENT%"
    mkdir -p "$VM_STATE"
    chmod 0700 "$VM_STATE"
    # Recorded first, so the guard removes a half-started VM too.
    printf 'golden=%s\n' "$golden" >"$VM_STATE/$name"
    # Clone and run in one call: tart-kubelet's GC reaps a VM that is not
    # a golden base, has no Pod and is not running.
    if [ -n "$linux" ]; then
      # Cleanup deletes the pulled image too, so it leaves no cache behind.
      : >"$VM_STATE/linux-image"
      pull_as_admin clone "$golden" "$name" || exit 1
    else
      as_admin clone "$golden" "$name" || exit 1
    fi
    if [ -n "$cpu" ]; then as_admin set "$name" --cpu "$cpu" || exit 1; fi
    if [ -n "$memory" ]; then as_admin set "$name" --memory "$memory" || exit 1; fi
    set -- run "$name" --no-graphics --no-audio --dir "scratch:$OPS_SCRATCH" --dir "env:$ENV_SHARE:ro"
    # Apple offers nested virtualization only to Linux guests (M3 or newer,
    # macOS 15 or newer); Tart refuses --nested for macOS VMs.
    [ -z "$linux" ] || set -- "$@" --nested
    # Not nohup: macOS's refuses outside a console session ("can't detach
    # from console"). An ignored SIGHUP survives exec, so the VM outlives
    # the SSH connection that started it.
    sudo -n -b -u "$ADMIN_USER" -H /bin/sh -c 'trap "" HUP; exec "$0" "$@"' "$TART" "$@" >"$VM_STATE/$name.log" 2>&1 </dev/null
    sleep 5
    if ! running_vms | grep -qxF "$name"; then
      tail -n 20 "$VM_STATE/$name.log" >&2
      as_admin delete "$name" >/dev/null 2>&1
      rm -f "$VM_STATE/$name" "$VM_STATE/$name.log"
      echo "tuist-diag-vm: $name did not start" >&2
      exit 1
    fi
    echo "$name runs from $golden on vmnet. Its scratch share is $OPS_SCRATCH."
    ;;
  exec)
    [ $# -ge 2 ] || usage
    name="$1"
    shift
    check_name "$name"
    as_admin exec "$name" "$@"
    ;;
  ip)
    [ $# -eq 1 ] || usage
    check_name "$1"
    as_admin ip "$1"
    ;;
  stop)
    [ $# -eq 1 ] || usage
    check_name "$1"
    as_admin stop "$1" --timeout 10
    ;;
  delete)
    [ $# -eq 1 ] || usage
    check_name "$1"
    as_admin stop "$1" --timeout 10 >/dev/null 2>&1
    as_admin delete "$1" || exit 1
    rm -f "$VM_STATE/$1" "$VM_STATE/$1.log"
    ;;
  powermode)
    [ $# -le 1 ] || usage
    current="$(current_powermode)"
    if [ $# -eq 0 ]; then
      echo "powermode ${current:-unknown}"
      exit 0
    fi
    case "$1" in
      automatic) mode=0 ;;
      low) mode=1 ;;
      high) mode=2 ;;
      *) refuse "powermode is automatic, low or high" ;;
    esac
    case "$current" in
      0|1|2) ;;
      *) refuse "this host reports no power mode" ;;
    esac
    mkdir -p "$VM_STATE"
    chmod 0700 "$VM_STATE"
    # The mode the session found, kept across later calls, so cleanup puts
    # back what the host had before the operator changed it.
    [ -e "$VM_STATE/powermode" ] || printf '%s\n' "$current" >"$VM_STATE/powermode"
    pmset -a powermode "$mode" || exit 1
    echo "powermode $(current_powermode); it returns to $(cat "$VM_STATE/powermode") when the session ends."
    ;;
  list)
    [ $# -eq 0 ] || usage
    running="$(running_vms)"
    vms="$(local_vms)" || exit 1
    for vm in $(printf '%s\n' "$vms" | grep '^diag-'); do
      if printf '%s\n' "$running" | grep -qxF "$vm"; then echo "$vm running"; else echo "$vm stopped"; fi
    done
    ;;
  cleanup)
    [ $# -eq 0 ] || usage
    vms="$(local_vms)" || exit 1
    for vm in $(printf '%s\n' "$vms" | grep '^diag-'); do
      as_admin stop "$vm" --timeout 10 >/dev/null 2>&1
      as_admin delete "$vm" || exit 1
    done
    if [ -f "$VM_STATE/linux-image" ]; then
      as_admin delete "$LINUX_IMAGE" >/dev/null 2>&1
    fi
    if [ -f "$VM_STATE/powermode" ]; then
      restore="$(cat "$VM_STATE/powermode")"
      case "$restore" in
        0|1|2) pmset -a powermode "$restore" || exit 1 ;;
      esac
    fi
    rm -rf "$VM_STATE"
    find "$OPS_SCRATCH" -mindepth 1 -delete 2>/dev/null
    exit 0
    ;;
  *) usage ;;
esac
`
