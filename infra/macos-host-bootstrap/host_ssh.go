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
//     Pulse (renderLogShipperInstallScript).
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
`, hostSSHUser, hostSSHUID, hostSSHHome, hostSSHDropIn, hostSSHCAFile, hostSSHPrincipalsDir, hostSSHSudoers,
		hostSSHGuard, hostSSHGuardLabel, hostSSHPFAnchor, hostSSHPFRules, hostSSHAuthLog, hostSSHAuthLogLabel, hostSSHMaxSessionSeconds)
	caKey := hostSSHCAKey(cfg)
	if caKey == "" {
		return "set -eu\n# Certificate login is off: no CA key is configured.\n" + vars + hostSSHRemoveScript
	}
	return "set -eu\n" + fmt.Sprintf("CA_KEY=%s\nMACHINE=%s\nADMIN_USER=%s\n", shellQuote(caKey), shellQuote(cfg.NodeName), shellQuote(cfg.SSHUser)) +
		vars + strings.NewReplacer("@DROPIN_CONFIG@\n", hostSSHDropInConfig(), "@GUARD_BODY@\n", hostSSHGuardBody).Replace(hostSSHInstallScript)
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

const hostSSHRemoveScript = `sudo pkill -KILL -U "$DIAG_UID" 2>/dev/null || true
sudo rm -f "$DROPIN" "$CA_FILE" "$PRINCIPALS_DIR/$DIAG_USER" "$SUDOERS" "$SUDOERS.tmp"
for label in "$GUARD_LABEL" "$AUTH_LOG_LABEL"; do
  sudo launchctl bootout "system/$label" 2>/dev/null || true
  sudo rm -f "/Library/LaunchDaemons/$label.plist"
done
sudo rm -f "$GUARD" "$GUARD.tmp" "$PF_RULES" "$PF_RULES.tmp"
sudo /sbin/pfctl -q -a "$PF_ANCHOR" -F all 2>/dev/null || true
`

const hostSSHInstallScript = `
remove_cert_login() {
  sudo rm -f "$DROPIN" "$CA_FILE" "$PRINCIPALS_DIR/$DIAG_USER"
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

# The user: hidden, not an admin, and no password.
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
# The home is root's and empty. Recreating it also drops whatever a session
# wrote there while the user owned it (authorized_keys, rc files).
sudo rm -rf "$DIAG_HOME"
sudo mkdir -p "$DIAG_HOME"
sudo chown root:wheel "$DIAG_HOME"
sudo chmod 0755 "$DIAG_HOME"
if dseditgroup -o checkmember -m "$DIAG_USER" admin >/dev/null 2>&1; then
  fail "$DIAG_USER is an admin"
fi
# With Remote Login limited to listed users, this group is the list.
if dscl . -read /Groups/com.apple.access_ssh >/dev/null 2>&1; then
  sudo dseditgroup -o edit -a "$DIAG_USER" -t user com.apple.access_ssh
fi
# No scheduled jobs: cron and at read their deny files when there is no
# allow file, and an allow file without the user refuses it as well.
# They live in /private/var/at, which macOS protects from a root shell
# without Full Disk Access (as on the rack hosts: "Operation not
# permitted"). Then the deny is skipped: the same protection keeps crontab
# from installing a table, and the guard kills anything cron or at starts
# for tuist-diag, since its parent is not a root sshd.
for deny in /usr/lib/cron/cron.deny /usr/lib/cron/at.deny; do
  if ! grep -qxF "$DIAG_USER" "$deny" 2>/dev/null; then
    printf '%s\n' "$DIAG_USER" | sudo tee -a "$deny" >/dev/null 2>&1 ||
      echo "host ssh: $deny is not writable here; relying on the guard" >&2
  fi
done

# The sudo allowlist, checked by visudo before it replaces the live file.
sudo tee "$SUDOERS.tmp" >/dev/null <<SUDOERS
# Managed by macos-host-bootstrap (installHostSSH). Read-only inspection
# for the certificate-only $DIAG_USER user. Full paths only; commands with
# write subcommands are allowed with their exact arguments only.
Defaults:$DIAG_USER always_set_home, log_allowed, loglinelen=0, logfile=$AUTH_LOG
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
# may open a connection, to the network or to this host.
block return out quick proto { tcp, udp } user $DIAG_UID
PF
{
  printf '#!/bin/sh\n# Managed by macos-host-bootstrap (installHostSSH).\n'
  printf 'DIAG_USER=%s\nDIAG_UID=%s\nPF_ANCHOR=%s\nPF_RULES=%s\nMAX_SESSION_SECONDS=%s\n' \
    "$DIAG_USER" "$DIAG_UID" "$PF_ANCHOR" "$PF_RULES" "$MAX_SESSION_SECONDS"
  cat <<'GUARD'
@GUARD_BODY@
GUARD
} | sudo tee "$GUARD.tmp" >/dev/null
sudo chown root:wheel "$PF_RULES.tmp" "$GUARD.tmp"
sudo chmod 0644 "$PF_RULES.tmp"
sudo chmod 0755 "$GUARD.tmp"
sudo mv -f "$PF_RULES.tmp" "$PF_RULES"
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
sudo /sbin/pfctl -a "$PF_ANCHOR" -sr 2>/dev/null | grep -q "user = $DIAG_UID" ||
  fail "pf does not block tuist-diag's egress"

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
sudo chown root:wheel "$PRINCIPALS_DIR/$DIAG_USER"
sudo chmod 0644 "$PRINCIPALS_DIR/$DIAG_USER"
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
EFFECTIVE="$(sudo /usr/sbin/sshd -T -C "user=$DIAG_USER,host=$MACHINE,addr=100.64.0.1" 2>&1)" ||
  fail "sshd -T failed"
for want in "trustedusercakeys $CA_FILE" "authorizedprincipalsfile $PRINCIPALS_DIR/%u" \
  "authorizedkeysfile none" "disableforwarding yes" "permituserrc no"; do
  if ! printf '%s\n' "$EFFECTIVE" | grep -qixF "$want"; then
    # What decides it, for the operator's event: the config lines that
    # include files, open Match blocks or set these options.
    CONFIG_LINES="$(sudo grep -nIiE '^[[:space:]]*(include|match|trustedusercakeys|authorizedprincipalsfile|authorizedkeysfile|disableforwarding)[[:space:]]' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/* 2>/dev/null | tr '\n' ';' || true)"
    # And what sshd -T printed for them, out of how many lines, and said.
    EFFECTIVE_SET="$(printf '%s\n' "$EFFECTIVE" | grep -iE '^(trustedusercakeys|authorizedprincipalsfile|authorizedkeysfile|disableforwarding|permituserrc) ' | tr '\n' ';' || true)"
    SSHD_STDERR="$(sudo /usr/sbin/sshd -T -C "user=$DIAG_USER,host=$MACHINE,addr=100.64.0.1" 2>&1 >/dev/null | head -n 3 | tr '\n' ';' || true)"
    fail "sshd does not apply \"$want\" from $DROPIN to $DIAG_USER (effective: ${EFFECTIVE_SET:-none} of $(printf '%s\n' "$EFFECTIVE" | wc -l | tr -d ' ') lines; stderr: ${SSHD_STDERR:-none}; config: ${CONFIG_LINES:-none})"
  fi
done
ADMIN_AFTER="$(admin_config)" || fail "sshd -T failed"
if [ "$ADMIN_BEFORE" != "$ADMIN_AFTER" ]; then
  fail "$DROPIN changes sshd's config for $ADMIN_USER"
fi
`

// hostSSHGuardBody is tuist-diag-guard after its variables (see the install
// script), run every 30 seconds as root.
const hostSSHGuardBody = `status=0
# Loaded every pass, so a pf reload that dropped the anchor is back within
# the interval. The stock pf.conf evaluates every com.apple/* anchor.
# pfctl's own errors go to stderr, which the install reports.
/sbin/pfctl -s info 2>/dev/null | grep -q '^Status: Enabled' || /sbin/pfctl -E >/dev/null || status=1
/sbin/pfctl -q -a "$PF_ANCHOR" -f "$PF_RULES" || status=1
rm -f "/private/var/at/tabs/$DIAG_USER"
find /private/var/at/jobs -maxdepth 1 -type f -user "$DIAG_UID" -delete 2>/dev/null
# A session is a tuist-diag process whose parent is root's sshd-session (or
# sshd) for that connection, and the session is as old as that parent.
# Titles and ages of tuist-diag's own processes prove nothing: it can name a
# process sshd and respawn it. It cannot give one a root sshd parent: an
# orphan goes to launchd, sudo runs only root and admin commands, and an
# sshd it starts itself runs as tuist-diag. sshd checks a certificate's
# expiry only at login, so a session ends at the longest certificate's
# lifetime here, and anything it started ends with it.
live="$(ps -A -o pid=,ppid=,uid=,etime=,ucomm= | awk -v uid="$DIAG_UID" -v max="$MAX_SESSION_SECONDS" '
  function seconds(t,   d, i, n, j, p, s) {
    d = 0
    if (i = index(t, "-")) { d = substr(t, 1, i - 1); t = substr(t, i + 1) }
    n = split(t, p, ":"); s = 0
    for (j = 1; j <= n; j++) s = s * 60 + p[j]
    return s + d * 86400
  }
  { ppid[$1] = $2; user[$1] = $3; age[$1] = seconds($4); comm[$1] = $5 }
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
  }')"
# Booting out the user's launchd domain first stops launchd restarting
# what runs there.
if [ "$live" != 1 ]; then
  launchctl bootout "user/$DIAG_UID" 2>/dev/null
  pkill -KILL -U "$DIAG_UID" 2>/dev/null
fi
exit "$status"
`
