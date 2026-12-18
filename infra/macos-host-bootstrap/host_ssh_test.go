package bootstrap

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

const testHostSSHCA = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHoN+OrttiwZo8NVUIS2+E8aFFX/vO+MLQppiEW9i1/7 tuist-host-ssh-ca"

// The host, played by stubs: sudo applies file operations under $STUB_ROOT
// and answers for visudo and sshd; dscl and dseditgroup answer from the
// environment. sshd -T reports the drop-in's directives only when it is
// "included" ($STUB_NO_INCLUDE unset), like a stock macOS sshd_config.
const (
	hostSSHStubSudo = `#!/bin/sh
{ printf 'sudo'; for arg in "$@"; do printf '\037%s' "$arg"; done; printf '\n'; } >>"$STUB_LOG"
r="$STUB_ROOT"
case "$1" in
  tee)
    # Like a rack host, where /private/var/at refuses a root shell.
    case "$3" in /usr/lib/cron/*) [ -n "$STUB_CRON_EPERM" ] && { echo "tee: $3: Operation not permitted" >&2; exit 1; } ;; esac
    if [ "$2" = -a ]; then mkdir -p "$r$(dirname "$3")"; cat >>"$r$3"; else mkdir -p "$r$(dirname "$2")"; cat >"$r$2"; fi ;;
  rm) shift; case "$1" in -f|-rf) shift ;; esac; for f in "$@"; do rm -rf "$r$f"; done ;;
  mkdir) shift; [ "$1" = -p ] && shift; for d in "$@"; do mkdir -p "$r$d"; done ;;
  mv) [ -z "$STUB_MV_FAIL" ] && mv -f "$r$3" "$r$4" ;;
  cmp) cmp -s "$3" "$r$4" ;;
  visudo) [ -z "$STUB_VISUDO_FAIL" ] ;;
  /sbin/pfctl)
    case "$*" in
      *"-s info"*) echo "Status: Enabled" ;;
      *-sr*) [ -f "$r/etc/pf.anchors/tuist.diag" ] && sed -n 's/^block return out quick proto { tcp, udp } .*user \([0-9]*\)$/block return out quick proto tcp all user = \1/p' "$r/etc/pf.anchors/tuist.diag" ;;
    esac
    ;;
  /usr/sbin/sshd)
    case "$2" in
      -t) [ -z "$STUB_SSHD_T_FAIL" ] ;;
      -T)
        echo "port 22"
        # Like sshd: the drop-in's Match block applies to its users only.
        case "$4" in user=tuist-diag,*|user=tuist-ops-diag,*) all=1 ;; *) all= ;; esac
        if [ -z "$STUB_NO_INCLUDE" ] && [ -f "$r/etc/ssh/sshd_config.d/010-tuist-host-ssh.conf" ]; then
          if [ -n "$STUB_SSHD_T_STDERR" ]; then
            # Like the Scaleway Macs: the dump on stderr, in sshd_config's case.
            awk -v all="$all" '/^Match/ { inmatch = ($2 != "all"); next } !/^#/ && (all || !inmatch) { print $1, $2 }' "$r/etc/ssh/sshd_config.d/010-tuist-host-ssh.conf" >&2
          else
            awk -v all="$all" '/^Match/ { inmatch = ($2 != "all"); next } !/^#/ && (all || !inmatch) { print tolower($1), $2 }' "$r/etc/ssh/sshd_config.d/010-tuist-host-ssh.conf"
          fi
        fi
        ;;
    esac
    ;;
  /usr/local/libexec/tuist-diag-guard)
    [ -z "$STUB_GUARD_ERR" ] || { echo "$STUB_GUARD_ERR" >&2; exit 1; } ;;
esac
`
	hostSSHStubDscl = `#!/bin/sh
{ printf 'dscl'; for arg in "$@"; do printf '\037%s' "$arg"; done; printf '\n'; } >>"$STUB_LOG"
case "$2 $3" in
  "-read /Users/tuist-diag") [ -n "$STUB_DIAG_EXISTS" ] ;;
  "-read /Groups/com.apple.access_ssh") [ -n "$STUB_ACCESS_SSH" ] ;;
  "-list /Users") printf 'root 0\nm1 501\n%s\n' "$STUB_EXTRA_UID" ;;
  *) exit 1 ;;
esac
`
	hostSSHStubDseditgroup = `#!/bin/sh
{ printf 'dseditgroup'; for arg in "$@"; do printf '\037%s' "$arg"; done; printf '\n'; } >>"$STUB_LOG"
[ -n "$STUB_ADMIN" ]
`
)

type hostSSHRun struct {
	calls [][]string
	root  string
	out   string
	err   error
}

func (r hostSSHRun) file(t *testing.T, path string) (string, bool) {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(r.root, path))
	if os.IsNotExist(err) {
		return "", false
	}
	if err != nil {
		t.Fatal(err)
	}
	return string(b), true
}

func (r hostSSHRun) ran(argv ...string) bool {
	return slices.ContainsFunc(r.calls, func(c []string) bool { return slices.Equal(c, argv) })
}

// runHostSSHScript runs the rendered step under shell, like RunCommand
// over SSH, against a stub host. root may already hold files.
func runHostSSHScript(t *testing.T, shell, script, root string, env ...string) hostSSHRun {
	t.Helper()
	dir := t.TempDir()
	bin := filepath.Join(dir, "bin")
	log := filepath.Join(dir, "calls")
	if err := os.MkdirAll(bin, 0o755); err != nil {
		t.Fatal(err)
	}
	for name, body := range map[string]string{"sudo": hostSSHStubSudo, "dscl": hostSSHStubDscl, "dseditgroup": hostSSHStubDseditgroup} {
		if err := os.WriteFile(filepath.Join(bin, name), []byte(body), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	cmd := exec.Command(shell, "-c", script)
	cmd.Env = append(os.Environ(), append([]string{
		"PATH=" + bin + string(os.PathListSeparator) + os.Getenv("PATH"),
		"STUB_LOG=" + log, "STUB_ROOT=" + root,
	}, env...)...)
	out, err := cmd.CombinedOutput()

	run := hostSSHRun{root: root, out: string(out), err: err}
	data, _ := os.ReadFile(log)
	for line := range strings.SplitSeq(strings.TrimSuffix(string(data), "\n"), "\n") {
		run.calls = append(run.calls, strings.Split(line, "\x1f"))
	}
	return run
}

func hostSSHConfig() Config {
	return Config{HostSSHCAPublicKey: testHostSSHCA, NodeName: "tuist-tuist-rack-fleet-ber1-runner-b03", SSHUser: "m1"}
}

func TestHostSSH_InstallsCertificateOnlyLoginForTheHostsPrincipal(t *testing.T) {
	for _, shell := range loginShells(t) {
		t.Run(shell, func(t *testing.T) {
			run := runHostSSHScript(t, shell, renderHostSSHScript(hostSSHConfig()), t.TempDir(), "STUB_ACCESS_SSH=1")
			if run.err != nil {
				t.Fatalf("%v\n%s", run.err, run.out)
			}

			dropIn, _ := run.file(t, hostSSHDropIn)
			for _, want := range []string{
				"TrustedUserCAKeys /etc/ssh/tuist-host-ssh-ca.pub\n",
				"AuthorizedPrincipalsFile /etc/ssh/tuist-principals/%u\n",
			} {
				if !strings.Contains(dropIn, want) {
					t.Errorf("drop-in lacks %q:\n%s", want, dropIn)
				}
			}
			if !strings.HasSuffix(dropIn, "\nMatch all\n") {
				t.Errorf("drop-in must close its Match block, or it would take the stock config after it:\n%s", dropIn)
			}
			if principals, _ := run.file(t, "/etc/ssh/tuist-principals/tuist-diag"); principals != "diag@tuist-tuist-rack-fleet-ber1-runner-b03\n" {
				t.Errorf("principals = %q", principals)
			}
			// The operator tier's certificate logs in as its own user only.
			if principals, _ := run.file(t, "/etc/ssh/tuist-principals/tuist-ops-diag"); principals != "ops@tuist-tuist-rack-fleet-ber1-runner-b03\n" {
				t.Errorf("operator principals = %q", principals)
			}
			if !strings.Contains(dropIn, "Match User tuist-diag,tuist-ops-diag\n") {
				t.Errorf("drop-in does not hold both users to the certificate:\n%s", dropIn)
			}
			if ca, _ := run.file(t, hostSSHCAFile); !strings.HasPrefix(ca, "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHoN") {
				t.Errorf("CA file = %q", ca)
			}
			if _, ok := run.file(t, "/etc/ssh/tuist-principals/m1"); ok {
				t.Error("the admin user must have no principals file, so it never accepts a certificate")
			}

			// The user is created hidden and passwordless, and allowed through
			// Remote Login's access list.
			for _, call := range [][]string{
				{"sudo", "dscl", ".", "-create", "/Users/tuist-diag", "UniqueID", "480"},
				{"sudo", "dscl", ".", "-create", "/Users/tuist-ops-diag", "UniqueID", "481"},
				{"sudo", "dscl", ".", "-create", "/Users/tuist-ops-diag", "IsHidden", "1"},
				{"sudo", "dscl", ".", "-create", "/Users/tuist-ops-diag", "Password", "*"},
				{"sudo", "chown", "root:wheel", hostSSHOpsHome},
				{"sudo", "chown", "481:20", hostSSHOpsHome + "/scratch"},
				{"sudo", "dscl", ".", "-create", "/Users/tuist-diag", "IsHidden", "1"},
				{"sudo", "dscl", ".", "-create", "/Users/tuist-diag", "Password", "*"},
				{"sudo", "dseditgroup", "-o", "edit", "-a", "tuist-diag", "-t", "user", "com.apple.access_ssh"},
				{"sudo", "visudo", "-cf", "/etc/sudoers.d/tuist-diag.tmp"},
				{"sudo", "/usr/sbin/sshd", "-t"},
			} {
				if !run.ran(call...) {
					t.Errorf("never ran %q", call)
				}
			}
			for _, call := range run.calls {
				if slices.Contains(call, "admin") && slices.Contains(call, "-a") {
					t.Errorf("made tuist-diag an admin: %q", call)
				}
				if slices.Contains(call, "chown") && strings.HasPrefix(call[len(call)-2], "tuist-diag") {
					t.Errorf("gave tuist-diag a file: %q", call)
				}
			}

			// Nothing a session leaves behind is trusted or run later: the
			// home is root's, cron and at refuse the user, and the guard
			// blocks its egress and outlives no session.
			if !run.ran("sudo", "chown", "root:wheel", hostSSHHome) || !run.ran("sudo", "chmod", "0755", hostSSHHome) {
				t.Error("the home is not root's")
			}
			for _, deny := range []string{"/usr/lib/cron/cron.deny", "/usr/lib/cron/at.deny"} {
				if got, _ := run.file(t, deny); !slices.Contains(strings.Split(got, "\n"), "tuist-diag") {
					t.Errorf("%s = %q", deny, got)
				}
			}
			if rules, _ := run.file(t, hostSSHPFRules); !strings.Contains(rules, "block return out quick proto { tcp, udp } user 480\n") ||
				!strings.Contains(rules, "block return out quick proto { tcp, udp } from any to { 127.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/4, ::1, fc00::/7, fe80::/10, ff00::/8 } user 481\n") {
				t.Errorf("pf rules = %q", rules)
			}
			// Without it a runner image's dispatcher halts the diag VM at boot.
			if env, _ := run.file(t, hostSSHOpsHome+"/env/tuist.env"); env != "TUIST_SANDBOX=1\n" {
				t.Errorf("diag VM env = %q", env)
			}
			if wrapper, _ := run.file(t, hostSSHVMWrapper); !strings.HasPrefix(wrapper, "#!/bin/sh\n") || !strings.Contains(wrapper, "\nADMIN_USER=m1\n") || !strings.Contains(wrapper, "\nMAX_CPU=8\nMAX_MEMORY_MB=16384\nMIN_FREE_PERCENT=20\n") {
				t.Errorf("wrapper = %q", wrapper)
			}
			if plist, _ := run.file(t, "/Library/LaunchDaemons/"+hostSSHGuardLabel+".plist"); !strings.Contains(plist, "<string>"+hostSSHGuard+"</string>") || !strings.Contains(plist, "<key>StartInterval</key>") {
				t.Errorf("guard plist = %q", plist)
			}
			if sudoers, _ := run.file(t, hostSSHSudoers); !strings.Contains(sudoers, "log_allowed") || !strings.Contains(sudoers, "logfile="+hostSSHAuthLog) {
				t.Errorf("sudo does not log tuist-diag's commands:\n%s", sudoers)
			}
		})
	}
}

// Every allowed command is a full path, and each that has write
// subcommands is pinned to exact arguments. Nothing reads file contents.
// Quirks of real fleet hosts that certificate login must install through.
func TestHostSSH_InstallsThroughHostQuirks(t *testing.T) {
	for _, tc := range []struct {
		name string
		env  string
	}{
		// The rack hosts refuse writes to /private/var/at from a root shell
		// over SSH.
		{name: "protected cron and at deny files", env: "STUB_CRON_EPERM=1"},
		// The Scaleway Macs print sshd -T's dump on stderr, in sshd_config's case.
		{name: "sshd -T on stderr", env: "STUB_SSHD_T_STDERR=1"},
	} {
		for _, shell := range loginShells(t) {
			t.Run(tc.name+"/"+shell, func(t *testing.T) {
				run := runHostSSHScript(t, shell, renderHostSSHScript(hostSSHConfig()), t.TempDir(), tc.env)
				if run.err != nil {
					t.Fatalf("%v\n%s", run.err, run.out)
				}
				if _, ok := run.file(t, hostSSHDropIn); !ok {
					t.Errorf("no drop-in:\n%s", run.out)
				}
			})
		}
	}
}

func TestHostSSH_SudoAllowlistIsReadOnlyInspection(t *testing.T) {
	run := runHostSSHScript(t, "/bin/sh", renderHostSSHScript(hostSSHConfig()), t.TempDir())
	if run.err != nil {
		t.Fatalf("%v\n%s", run.err, run.out)
	}
	sudoers, _ := run.file(t, hostSSHSudoers)

	var rules []string
	for line := range strings.SplitSeq(sudoers, "\n") {
		if strings.HasPrefix(line, "Defaults") && !strings.Contains(line, "secure_path=/usr/bin:/bin:/usr/sbin:/sbin,") {
			t.Errorf("%q lets the caller's PATH reach root", line)
		}
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, "Defaults") {
			continue
		}
		rules = append(rules, line)
	}
	want := []string{
		"tuist-diag ALL=(root) NOPASSWD: /usr/bin/du, /bin/ls, /usr/sbin/lsof, /usr/bin/tmutil listlocalsnapshots /, /usr/sbin/diskutil apfs list",
		"tuist-diag ALL=(m1) NOPASSWD: /usr/local/bin/tart list",
		// The operator tier adds only the wrapper, which checks its arguments.
		"tuist-ops-diag ALL=(root) NOPASSWD: /usr/bin/du, /bin/ls, /usr/sbin/lsof, /usr/bin/tmutil listlocalsnapshots /, /usr/sbin/diskutil apfs list, /usr/local/libexec/tuist-diag-vm",
		"tuist-ops-diag ALL=(m1) NOPASSWD: /usr/local/bin/tart list",
	}
	if !slices.Equal(rules, want) {
		t.Fatalf("sudo rules = %q, want %q", rules, want)
	}
	for _, rule := range rules {
		if strings.Contains(rule, "*") {
			t.Errorf("rule %q has a wildcard", rule)
		}
		for cmd := range strings.SplitSeq(strings.SplitN(rule, "NOPASSWD: ", 2)[1], ", ") {
			if !strings.HasPrefix(cmd, "/") {
				t.Errorf("command %q is not a full path", cmd)
			}
			if base := filepath.Base(strings.Fields(cmd)[0]); slices.Contains([]string{"cat", "sh", "zsh", "bash", "find", "less", "more", "head", "tail", "cp", "tee", "env"}, base) {
				t.Errorf("rule %q allows %s", rule, base)
			}
		}
	}
}

// Whatever goes wrong, the host is left with no certificate login rather
// than a half-configured sshd, and the script exits non-zero so Run and
// UpdateTartKubelet log why.
func TestHostSSH_FailsClosed(t *testing.T) {
	for _, tc := range []struct {
		name string
		env  []string
		cfg  func(*Config)
	}{
		{name: "sshd -t rejects the config", env: []string{"STUB_SSHD_T_FAIL=1"}},
		{name: "sshd_config.d is not included", env: []string{"STUB_NO_INCLUDE=1"}},
		{name: "visudo rejects the allowlist", env: []string{"STUB_VISUDO_FAIL=1"}},
		{name: "a step fails on its own", env: []string{"STUB_MV_FAIL=1"}},
		{name: "the guard fails", env: []string{"STUB_GUARD_ERR=pfctl: DIOCADDRULE: Invalid argument"}},
		{name: "the UID belongs to another account", env: []string{"STUB_EXTRA_UID=_other 480"}},
		{name: "the operator UID belongs to another account", env: []string{"STUB_EXTRA_UID=_other 481"}},
		{name: "the user is an admin", env: []string{"STUB_DIAG_EXISTS=1", "STUB_ADMIN=1"}},
		{name: "no NodeName", cfg: func(c *Config) { c.NodeName = "" }},
		{name: "a NodeName that would widen the principal", cfg: func(c *Config) { c.NodeName = "a,diag@b" }},
	} {
		for _, shell := range loginShells(t) {
			t.Run(tc.name+"/"+shell, func(t *testing.T) {
				cfg := hostSSHConfig()
				if tc.cfg != nil {
					tc.cfg(&cfg)
				}
				root := t.TempDir()
				// A previous push left certificate login in place.
				for _, f := range []string{hostSSHDropIn, hostSSHCAFile, "/etc/ssh/tuist-principals/tuist-diag", "/etc/ssh/tuist-principals/tuist-ops-diag"} {
					_ = os.MkdirAll(filepath.Dir(filepath.Join(root, f)), 0o755)
					_ = os.WriteFile(filepath.Join(root, f), []byte("old\n"), 0o644)
				}

				run := runHostSSHScript(t, shell, renderHostSSHScript(cfg), root, tc.env...)
				if run.err == nil || !strings.Contains(run.out, "certificate login is off") {
					t.Fatalf("err = %v, want a deliberate failure:\n%s", run.err, run.out)
				}
				// The guard's own error reaches the operator's log.
				for _, e := range tc.env {
					if msg, ok := strings.CutPrefix(e, "STUB_GUARD_ERR="); ok && !strings.Contains(run.out, msg) {
						t.Errorf("output lacks the guard's error %q:\n%s", msg, run.out)
					}
				}
				for _, f := range []string{hostSSHDropIn, hostSSHCAFile, "/etc/ssh/tuist-principals/tuist-diag", "/etc/ssh/tuist-principals/tuist-ops-diag"} {
					if _, ok := run.file(t, f); ok {
						t.Errorf("%s left behind", f)
					}
				}
			})
		}
	}
}

// Without a CA key (the default, and the rollback) the step only removes.
func TestHostSSH_WithoutACAKeyRemovesCertificateLogin(t *testing.T) {
	for _, key := range []string{"", "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAAgQC7 rsa", "not a key"} {
		cfg := hostSSHConfig()
		cfg.HostSSHCAPublicKey = key
		root := t.TempDir()
		for _, f := range []string{hostSSHDropIn, hostSSHCAFile, hostSSHSudoers, "/etc/ssh/tuist-principals/tuist-diag", "/etc/ssh/tuist-principals/tuist-ops-diag", hostSSHVMWrapper} {
			_ = os.MkdirAll(filepath.Dir(filepath.Join(root, f)), 0o755)
			_ = os.WriteFile(filepath.Join(root, f), []byte("old\n"), 0o644)
		}
		for _, shell := range loginShells(t) {
			run := runHostSSHScript(t, shell, renderHostSSHScript(cfg), root)
			if run.err != nil {
				t.Fatalf("%q under %s: %v\n%s", key, shell, run.err, run.out)
			}
			for _, f := range []string{hostSSHDropIn, hostSSHCAFile, hostSSHSudoers, "/etc/ssh/tuist-principals/tuist-diag", "/etc/ssh/tuist-principals/tuist-ops-diag", hostSSHVMWrapper} {
				if _, ok := run.file(t, f); ok {
					t.Errorf("%q under %s: %s left behind", key, shell, f)
				}
			}
			if slices.ContainsFunc(run.calls, func(c []string) bool { return slices.Contains(c, "/usr/sbin/sshd") }) {
				t.Errorf("%q under %s: ran sshd with nothing to install", key, shell)
			}
		}
	}
}

// Setting or rotating the CA reaches the fleet through the drift push, and
// the per-host principal does not split the fleet hash.
func TestHostSSH_CAKeyIsFleetConfig(t *testing.T) {
	base := HostConfigHash(Config{})
	withCA := HostConfigHash(Config{HostSSHCAPublicKey: testHostSSHCA})
	if base == withCA {
		t.Fatal("the CA key does not move HostConfigHash")
	}
	a := Config{HostSSHCAPublicKey: testHostSSHCA}.WithPerHost(PerHost{NodeName: "a", SSHUser: "m1"})
	b := Config{HostSSHCAPublicKey: testHostSSHCA}.WithPerHost(PerHost{NodeName: "b", SSHUser: "admin"})
	if HostConfigHash(a) != HostConfigHash(b) || HostConfigHash(a) != withCA {
		t.Fatal("per-host values changed the fleet hash")
	}
}

// tuist-diag gets the certificate and a shell, nothing it could plant or
// tunnel through, and the admin's config does not change. Runs this
// machine's sshd against the drop-in in front of a stock-like config.
func TestHostSSH_DropInGivesTuistDiagTheCertificateOnly(t *testing.T) {
	sshd, err := exec.LookPath("/usr/sbin/sshd")
	if err != nil {
		t.Skip("no sshd on this machine")
	}
	dir := t.TempDir()
	if out, err := exec.Command("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", filepath.Join(dir, "host")).CombinedOutput(); err != nil {
		t.Skipf("ssh-keygen: %v %s", err, out)
	}
	_ = os.WriteFile(filepath.Join(dir, "drop-in.conf"), []byte(hostSSHDropInConfig()), 0o644)
	config := "HostKey " + dir + "/host\nInclude " + dir + "/drop-in.conf\nAuthorizedKeysFile .ssh/authorized_keys\nX11Forwarding yes\n"
	_ = os.WriteFile(filepath.Join(dir, "sshd_config"), []byte(config), 0o644)
	effective := func(user string) map[string]string {
		out, err := exec.Command(sshd, "-T", "-f", filepath.Join(dir, "sshd_config"), "-C", "user="+user+",host=h,addr=100.64.0.1").CombinedOutput()
		if err != nil {
			t.Fatalf("sshd -T: %v\n%s", err, out)
		}
		m := map[string]string{}
		for line := range strings.SplitSeq(string(out), "\n") {
			k, v, _ := strings.Cut(line, " ")
			m[k] = v
		}
		return m
	}
	for _, user := range []string{hostSSHUser, hostSSHOpsUser} {
		diag := effective(user)
		for k, want := range map[string]string{
			"trustedusercakeys": hostSSHCAFile, "authorizedkeysfile": "none", "disableforwarding": "yes",
			"permittunnel": "no", "permituserrc": "no", "passwordauthentication": "no",
		} {
			if diag[k] != want {
				t.Errorf("%s: %s = %q, want %q", user, k, diag[k], want)
			}
		}
	}
	admin := effective("m1")
	for k, want := range map[string]string{"authorizedkeysfile": ".ssh/authorized_keys", "disableforwarding": "no", "x11forwarding": "yes"} {
		if admin[k] != want {
			t.Errorf("m1: %s = %q, want %q", k, admin[k], want)
		}
	}
}

// The guard kills everything of tuist-diag's, launchd domain first, once
// it has no SSH session or has run past the longest certificate, and only
// then. ps reports elapsed time as [[dd-]hh:]mm:ss.
func TestHostSSH_Guard(t *testing.T) {
	// ps -A -o pid=,ppid=,uid=,etime=,ucomm= rows (ucomm is the kernel's
	// name for the executable, which a retitle does not change). 100 is root's
	// sshd-session for a connection, 101 the tuist-diag one it runs the
	// session in.
	for _, tc := range []struct {
		name     string
		ps       string
		wantKill bool
	}{
		{name: "a session in its first hour", wantKill: false, ps: "    1     0     0 2-00:00:00 launchd\n  100     1     0    59:59 sshd-session\n  101   100   480    59:59 sshd-session\n  102   101   480    00:12 -zsh\n"},
		{name: "a session at the longest certificate", wantKill: false, ps: "100 1 0 01:01:00 sshd-session\n101 100 480 01:01:00 sshd-session\n"},
		{name: "a session past the longest certificate", wantKill: true, ps: "100 1 0 01:01:01 sshd-session\n101 100 480 00:40 sshd-session\n"},
		{name: "a session days old", wantKill: true, ps: "100 1 0 1-00:00:05 sshd\n101 100 480 00:05 sshd\n"},
		{name: "an sshd session", wantKill: false, ps: "100 1 0 00:30 sshd\n101 100 480 00:30 sshd\n"},
		{name: "processes left after the session", wantKill: true, ps: "1 0 0 2-00:00:00 launchd\n102 1 480 00:40 sleep\n"},
		{name: "a process titled sshd, kept young", wantKill: true, ps: "1 0 0 2-00:00:00 launchd\n300 1 480 00:05 sshd\n301 300 480 00:05 sleep\n"},
		{name: "an sshd tuist-diag started itself", wantKill: true, ps: "1 0 0 2-00:00:00 launchd\n300 1 480 00:09 sshd\n301 300 480 00:09 sshd\n"},
		{name: "a root parent that is not sshd", wantKill: true, ps: "400 1 0 00:09 cron\n401 400 480 00:09 sh\n"},
		{name: "another user's session", wantKill: true, ps: "100 1 0 00:30 sshd-session\n101 100 501 00:30 sshd-session\n102 1 480 00:30 sleep\n"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			calls := runGuard(t, tc.ps, false)
			if !strings.Contains(calls, "pfctl -q -a "+hostSSHPFAnchor+" -f "+hostSSHPFRules+"\n") {
				t.Errorf("did not reload the pf rule:\n%s", calls)
			}
			bootout := strings.Index(calls, "launchctl bootout user/480\n")
			kill := strings.Index(calls, "pkill -KILL -U 480\n")
			if killed := kill >= 0; killed != tc.wantKill {
				t.Errorf("killed = %v, want %v:\n%s", killed, tc.wantKill, calls)
			}
			if tc.wantKill && (bootout < 0 || bootout > kill) {
				t.Errorf("did not boot out the launchd domain before killing:\n%s", calls)
			}
		})
	}
}

// Once the operator has no session, the guard also removes the diag VMs
// it started and empties its scratch directory, and on an idle host it
// runs no tart at all.
func TestHostSSH_GuardCleansUpAfterTheOperator(t *testing.T) {
	session := "100 1 0 10:00 sshd-session\n101 100 481 10:00 sshd-session\n"
	for _, tc := range []struct {
		name        string
		ps          string
		leftovers   bool
		wantCleanup bool
	}{
		{name: "an operator session with a diag VM", ps: session, leftovers: true, wantCleanup: false},
		{name: "no session, a diag VM left", ps: "1 0 0 2-00:00:00 launchd\n", leftovers: true, wantCleanup: true},
		{name: "a session past the longest certificate", ps: "100 1 0 01:01:01 sshd-session\n101 100 481 00:40 sshd-session\n", leftovers: true, wantCleanup: true},
		{name: "no session and nothing left", ps: "1 0 0 2-00:00:00 launchd\n", leftovers: false, wantCleanup: false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			calls := runGuard(t, tc.ps, tc.leftovers)
			if cleaned := strings.Contains(calls, "tuist-diag-vm cleanup\n"); cleaned != tc.wantCleanup {
				t.Errorf("cleanup = %v, want %v:\n%s", cleaned, tc.wantCleanup, calls)
			}
			if killed := strings.Contains(calls, "pkill -KILL -U 481\n"); killed != tc.wantCleanup && tc.leftovers {
				t.Errorf("killed the operator's processes = %v, want %v:\n%s", killed, tc.wantCleanup, calls)
			}
		})
	}
}

// runGuard runs tuist-diag-guard with ps reporting rows and returns the
// commands it ran. With leftovers, the operator has a diag VM recorded.
func runGuard(t *testing.T, rows string, leftovers bool) string {
	t.Helper()
	dir := t.TempDir()
	log := filepath.Join(dir, "calls")
	state, scratch := filepath.Join(dir, "state"), filepath.Join(dir, "scratch")
	_ = os.MkdirAll(state, 0o700)
	_ = os.MkdirAll(scratch, 0o700)
	if leftovers {
		_ = os.WriteFile(filepath.Join(state, "diag-a"), []byte("golden=tuist-golden-0a1b2c3d4e5f6a7b\n"), 0o600)
	}
	for name, body := range map[string]string{
		"launchctl": "", "rm": "", "find": "", "pkill": "", "tuist-diag-vm": "",
		"pfctl": `case "$*" in *"-s info"*) echo "Status: Enabled" ;; esac`,
		"ps":    `printf "$STUB_PS"`,
	} {
		stub := "#!/bin/sh\necho \"$(basename \"$0\") $*\" >>\"$STUB_LOG\"\n" + body + "\n"
		_ = os.WriteFile(filepath.Join(dir, name), []byte(stub), 0o755)
	}
	// The guard calls pfctl by its full path.
	guard := strings.ReplaceAll(hostSSHGuardBody, "/sbin/pfctl", "pfctl")
	guard = fmt.Sprintf("DIAG_USER=%s\nDIAG_UID=%d\nOPS_USER=%s\nOPS_UID=%d\nOPS_SCRATCH=%s\nVM_WRAPPER=%s\nVM_STATE=%s\nPF_ANCHOR=%s\nPF_RULES=%s\nMAX_SESSION_SECONDS=%d\n",
		hostSSHUser, hostSSHUID, hostSSHOpsUser, hostSSHOpsUID, scratch, filepath.Join(dir, "tuist-diag-vm"), state,
		hostSSHPFAnchor, hostSSHPFRules, hostSSHMaxSessionSeconds) + guard
	cmd := exec.Command("/bin/sh", "-c", guard)
	cmd.Env = append(os.Environ(), "PATH="+dir+":"+os.Getenv("PATH"), "STUB_LOG="+log, "STUB_PS="+rows)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("guard: %v\n%s", err, out)
	}
	calls, _ := os.ReadFile(log)
	return string(calls)
}

// The host for tuist-diag-vm, played by stubs: sudo plays tart, as the
// admin, over the VMs in $STUB_DIR/local and $STUB_DIR/running, and ps
// reports a `tart run` process for each running VM.
const (
	hostSSHVMStubSudo = `#!/bin/sh
{ printf 'sudo'; for arg in "$@"; do printf '\037%s' "$arg"; done; printf '\n'; } >>"$STUB_LOG"
background=
while [ $# -gt 0 ]; do
  case "$1" in
    -n|-H) shift ;;
    -b) background=1; shift ;;
    -u) shift 2 ;;
    *) break ;;
  esac
done
# The wrapper launches the VM through /bin/sh -c 'trap "" HUP; exec "$0" "$@"'.
# Run that prefix for real, so a broken launch line fails here.
if [ "$1" = /bin/sh ] && [ "$2" = -c ]; then
  prog="$3"; shift 3
  [ "$prog" = 'trap "" HUP; exec "$0" "$@"' ] || { echo "unexpected launch: $prog" >&2; exit 1; }
fi
# A pull runs tart through env, which sets TART_NO_AUTO_PRUNE.
if [ "$1" = /usr/bin/env ]; then
  shift
  while [ "${1#*=}" != "$1" ]; do echo "$1" >>"$STUB_DIR/env"; shift; done
fi
shift # tart
case "$1" in
  list) cat "$STUB_DIR/local" ;;
  clone) [ -z "$STUB_CLONE_FAIL" ] || exit 1; echo "$3" >>"$STUB_DIR/local" ;;
  delete) grep -vxF "$2" "$STUB_DIR/local" >"$STUB_DIR/local.new"; mv "$STUB_DIR/local.new" "$STUB_DIR/local" ;;
  stop) grep -vxF "$2" "$STUB_DIR/running" >"$STUB_DIR/running.new"; mv "$STUB_DIR/running.new" "$STUB_DIR/running" ;;
  run) [ -n "$background" ] && [ -z "$STUB_RUN_DIES" ] && echo "$2" >>"$STUB_DIR/running" ;;
esac
exit 0
`
	hostSSHVMStubPs = `#!/bin/sh
echo "launchd /sbin/launchd"
while read -r vm; do echo "tart /usr/local/lib/tart/2.32.0/tart.app/Contents/MacOS/tart run $vm --no-graphics"; done <"$STUB_DIR/running"
`
	// pmset keeps the host's power mode in $STUB_DIR/powermode, 0 when unset.
	hostSSHVMStubPmset = `#!/bin/sh
{ printf 'pmset'; for arg in "$@"; do printf '\037%s' "$arg"; done; printf '\n'; } >>"$STUB_LOG"
case "$*" in
  -g) echo "System-wide power settings:"; echo " powermode            $(cat "$STUB_DIR/powermode" 2>/dev/null || echo 0)" ;;
  "-a powermode "[012]) echo "$3" >"$STUB_DIR/powermode" ;;
  *) echo "pmset: unexpected $*" >&2; exit 1 ;;
esac
`
	// pfctl prints the VM guard anchor's rules unless the test unloaded it.
	hostSSHVMStubPfctl = `#!/bin/sh
printf '%s\037' pfctl "$@" >>"$STUB_LOG"; echo >>"$STUB_LOG"
[ "$*" = "-a com.apple/tuist.vmguard -sr" ] && [ -z "$STUB_NO_VMGUARD" ] && cat "$STUB_DIR/vmguard"
[ "$*" = "-s info" ] && [ -z "$STUB_PF_DISABLED" ] && echo "Status: Enabled for 3 days 01:02:03"
exit 0
`
	hostSSHVMStubDf = `#!/bin/sh
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/disk3s5 100 0 $STUB_FREE 0% /System/Volumes/Data"
`
)

type vmRun struct {
	out   string
	code  int
	calls [][]string
	dir   string
}

// tartCalls are the tart subcommands the wrapper ran as the admin.
func (r vmRun) tartCalls() [][]string {
	var calls [][]string
	for _, c := range r.calls {
		if i := slices.Index(c, "/usr/local/bin/tart"); i >= 0 && c[0] == "sudo" {
			calls = append(calls, c[i+1:])
		}
	}
	return calls
}

// vmHost is one stubbed host the wrapper can be run on several times.
type vmHost struct {
	dir  string
	free int
}

func runVMWrapper(t *testing.T, local, running []string, free int, args []string, env ...string) vmRun {
	t.Helper()
	return newVMHost(t, local, running, free).run(t, args, env...)
}

func newVMHost(t *testing.T, local, running []string, free int) vmHost {
	t.Helper()
	dir := t.TempDir()
	bin := filepath.Join(dir, "bin")
	_ = os.MkdirAll(bin, 0o755)
	for name, body := range map[string]string{"sudo": hostSSHVMStubSudo, "ps": hostSSHVMStubPs, "df": hostSSHVMStubDf, "pmset": hostSSHVMStubPmset, "pfctl": hostSSHVMStubPfctl, "sleep": "#!/bin/sh\n"} {
		_ = os.WriteFile(filepath.Join(bin, name), []byte(body), 0o755)
	}
	lines := func(vms []string) []byte {
		if len(vms) == 0 {
			return nil
		}
		return []byte(strings.Join(vms, "\n") + "\n")
	}
	_ = os.WriteFile(filepath.Join(dir, "local"), lines(local), 0o644)
	_ = os.WriteFile(filepath.Join(dir, "running"), lines(running), 0o644)
	_ = os.MkdirAll(filepath.Join(dir, "scratch"), 0o755)
	_ = os.WriteFile(filepath.Join(dir, "scratch", "result.txt"), []byte("1 GB in 2 s\n"), 0o644)
	// The VM guard's private-destination drop as installVMEgressFirewall
	// writes it, which pfctl -sr prints back unchanged.
	for line := range strings.SplitSeq(renderVMGuardScript("", ""), "\n") {
		if strings.HasPrefix(line, "block drop in quick from <vm_sources> to <vm_private_dst>") {
			_ = os.WriteFile(filepath.Join(dir, "vmguard"), []byte(line+"\n"), 0o644)
		}
	}
	return vmHost{dir: dir, free: free}
}

func (h vmHost) run(t *testing.T, args []string, env ...string) vmRun {
	t.Helper()
	dir, bin, free := h.dir, filepath.Join(h.dir, "bin"), h.free
	script := fmt.Sprintf("ADMIN_USER=tuist\nTART=/usr/local/bin/tart\nPFCTL="+filepath.Join(bin, "pfctl")+"\nOPS_SCRATCH=%s\nENV_SHARE=%s\nVM_STATE=%s\nAUTH_LOG=%s\nMAX_CPU=8\nMAX_MEMORY_MB=16384\nMIN_FREE_PERCENT=%d\nLINUX_IMAGE=%s\n",
		filepath.Join(dir, "scratch"), filepath.Join(dir, "env"), filepath.Join(dir, "state"), filepath.Join(dir, "auth.log"), hostSSHVMMinFreePercent, hostSSHVMLinuxImage) + hostSSHVMWrapperBody
	cmd := exec.Command("/bin/sh", append([]string{"-c", script, "tuist-diag-vm"}, args...)...)
	cmd.Env = append(os.Environ(), append([]string{
		"PATH=" + bin + string(os.PathListSeparator) + os.Getenv("PATH"),
		"STUB_LOG=" + filepath.Join(dir, "calls"), "STUB_DIR=" + dir,
		fmt.Sprintf("STUB_FREE=%d", free), "SUDO_USER=tuist-ops-diag",
	}, env...)...)
	out, err := cmd.CombinedOutput()
	run := vmRun{out: string(out), dir: dir}
	if exitErr, ok := err.(*exec.ExitError); ok {
		run.code = exitErr.ExitCode()
	} else if err != nil {
		t.Fatal(err)
	}
	data, _ := os.ReadFile(filepath.Join(dir, "calls"))
	for line := range strings.SplitSeq(strings.TrimSuffix(string(data), "\n"), "\n") {
		if line != "" {
			run.calls = append(run.calls, strings.Split(line, "\x1f"))
		}
	}
	return run
}

// start clones a diag VM from the host's golden base and runs it headless
// with the scratch and empty env shares, and records it for the guard.
func TestHostSSH_VMWrapperStartsADiagVM(t *testing.T) {
	for _, tc := range []struct {
		args    []string
		wantSet [][]string
	}{
		{args: []string{"start", "diag-download"}},
		{args: []string{"start", "diag-download", "--cpu", "4", "--memory", "8192"},
			wantSet: [][]string{{"set", "diag-download", "--cpu", "4"}, {"set", "diag-download", "--memory", "8192"}}},
	} {
		t.Run(strings.Join(tc.args, " "), func(t *testing.T) {
			// Exactly the floor: a start at 20% free goes ahead, 19% is refused below.
			run := runVMWrapper(t, []string{"tuist-golden-0a1b2c3d4e5f6a7b"}, nil, 20, tc.args)
			if run.code != 0 {
				t.Fatalf("exit %d:\n%s", run.code, run.out)
			}
			want := [][]string{
				{"list", "--source", "local", "--quiet"},
				{"clone", "tuist-golden-0a1b2c3d4e5f6a7b", "diag-download"},
			}
			want = append(want, tc.wantSet...)
			runArgs := []string{"run", "diag-download", "--no-graphics", "--no-audio",
				"--dir", "scratch:" + filepath.Join(run.dir, "scratch"), "--dir", "env:" + filepath.Join(run.dir, "env") + ":ro"}
			want = append(want, runArgs)
			if got := run.tartCalls(); !slices.EqualFunc(got, want, slices.Equal) {
				t.Errorf("tart calls = %q, want %q", got, want)
			}
			if !slices.ContainsFunc(run.calls, func(c []string) bool {
				return len(c) >= 6 && slices.Equal(c[:6], []string{"sudo", "-n", "-b", "-u", "tuist", "-H"})
			}) {
				t.Errorf("did not run the VM in the background as the admin: %q", run.calls)
			}
			if state, err := os.ReadFile(filepath.Join(run.dir, "state", "diag-download")); err != nil || !strings.Contains(string(state), "golden=tuist-golden-0a1b2c3d4e5f6a7b") {
				t.Errorf("not recorded for the guard: %q %v", state, err)
			}
			if log, _ := os.ReadFile(filepath.Join(run.dir, "auth.log")); !strings.Contains(string(log), "caller=tuist-ops-diag args: "+strings.Join(tc.args, " ")) || !strings.Contains(string(log), "caller=tuist-ops-diag exit 0") {
				t.Errorf("auth log = %q", log)
			}
		})
	}
}

// Every refusal happens before tart changes anything: no clone, run, stop
// or delete, and never on a VM that is not a diag VM.
func TestHostSSH_VMWrapperRefuses(t *testing.T) {
	golden := "tuist-golden-0a1b2c3d4e5f6a7b"
	for _, tc := range []struct {
		name    string
		local   []string
		running []string
		free    int
		args    []string
		want    string
	}{
		{name: "a runner VM is running", local: []string{golden, "tuist-runner-x1"}, running: []string{"tuist-runner-x1"}, free: 50,
			args: []string{"start", "diag-a"}, want: "cordon and drain"},
		{name: "a diag VM is running", local: []string{golden, "diag-b"}, running: []string{"diag-b"}, free: 50,
			args: []string{"start", "diag-a"}, want: "one diag VM at a time"},
		{name: "the disk is short", local: []string{golden}, free: 19, args: []string{"start", "diag-a"}, want: "19% of the disk"},
		{name: "two goldens and no choice", local: []string{golden, "tuist-golden-ffffffffffffffff"}, free: 50,
			args: []string{"start", "diag-a"}, want: "--golden"},
		{name: "a golden that is a runner", local: []string{golden, "tuist-runner-x1"}, free: 50,
			args: []string{"start", "diag-a", "--golden", "tuist-runner-x1"}, want: "not a golden base"},
		{name: "the VM exists", local: []string{golden, "diag-a"}, free: 50, args: []string{"start", "diag-a"}, want: "exists"},
		{name: "a golden and --linux", local: []string{golden}, free: 50,
			args: []string{"start", "diag-a", "--linux", "--golden", golden}, want: "not a golden base"},
		{name: "--linux with a value", local: []string{golden}, free: 50,
			args: []string{"start", "diag-a", "--linux", "ghcr.io/x/y:latest"}, want: "usage"},
		{name: "too many CPUs", local: []string{golden}, free: 50, args: []string{"start", "diag-a", "--cpu", "9"}, want: "--cpu is 1 to 8"},
		{name: "too much memory", local: []string{golden}, free: 50, args: []string{"start", "diag-a", "--memory", "16385"}, want: "--memory"},
		{name: "a CPU count that is not a number", local: []string{golden}, free: 50, args: []string{"start", "diag-a", "--cpu", "4 --dir x:/"}, want: "takes a number"},
		{name: "another option", local: []string{golden}, free: 50, args: []string{"start", "diag-a", "--dir", "x:/Users/tuist"}, want: "usage"},
		{name: "a runner's name", local: []string{golden}, free: 50, args: []string{"start", "tuist-runner-x1"}, want: "not a diag VM"},
		{name: "exec in a runner", local: []string{"tuist-runner-x1"}, running: []string{"tuist-runner-x1"}, args: []string{"exec", "tuist-runner-x1", "id"}, want: "not a diag VM"},
		{name: "delete a golden", local: []string{golden}, args: []string{"delete", golden}, want: "not a diag VM"},
		{name: "stop a runner", running: []string{"tuist-runner-x1"}, args: []string{"stop", "tuist-runner-x1"}, want: "not a diag VM"},
		{name: "an empty suffix", args: []string{"ip", "diag-"}, want: "after diag-"},
		{name: "upper case", args: []string{"ip", "diag-A"}, want: "after diag-"},
		{name: "a path", args: []string{"delete", "diag-a/../tuist-runner-x1"}, want: "after diag-"},
		{name: "a long name", args: []string{"stop", "diag-" + strings.Repeat("a", 21)}, want: "at most 20"},
		{name: "another command", args: []string{"pull", "ghcr.io/x"}, want: "usage"},
		{name: "no command", want: "usage"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			run := runVMWrapper(t, tc.local, tc.running, tc.free, tc.args)
			if run.code != 2 || !strings.Contains(run.out, tc.want) {
				t.Fatalf("exit %d, want 2 and %q:\n%s", run.code, tc.want, run.out)
			}
			for _, c := range run.tartCalls() {
				if c[0] != "list" {
					t.Errorf("ran tart %q", c)
				}
			}
		})
	}
}

// tuist-ops-diag's pf rule matches only its own sockets (`user 481`), and the
// guest runs as the admin, so a diag VM is kept off private networks only by
// the VM guard, which matches vmnet's guest range on the vmnet bridges. A
// bridged guest takes an address on the machines segment that no rule
// matches, so the wrapper offers vmnet only, and starts nothing while the VM
// guard is not loaded.
func TestHostSSH_VMWrapperKeepsTheGuestBehindTheVMGuard(t *testing.T) {
	golden := "tuist-golden-0a1b2c3d4e5f6a7b"
	for _, tc := range []struct {
		name string
		args []string
		env  []string
		want string
	}{
		{name: "bridged onto the machines segment", args: []string{"start", "diag-a", "--net", "bridged"}, want: "usage"},
		{name: "the VM guard is not loaded", args: []string{"start", "diag-a"}, env: []string{"STUB_NO_VMGUARD=1"}, want: "VM guard"},
		{name: "pf is disabled", args: []string{"start", "diag-a"}, env: []string{"STUB_PF_DISABLED=1"}, want: "pf is disabled"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			run := runVMWrapper(t, []string{golden}, nil, 50, tc.args, tc.env...)
			if run.code != 2 || !strings.Contains(run.out, tc.want) {
				t.Errorf("exit %d, want 2 and %q:\n%s", run.code, tc.want, run.out)
			}
			for _, c := range run.tartCalls() {
				if c[0] != "list" {
					t.Errorf("ran tart %q", c)
				}
			}
		})
	}
}

// Each call is one args line and one exit line in the shipped auth log, so
// an argument cannot forge another entry.
func TestHostSSH_VMWrapperLogsOneLinePerCall(t *testing.T) {
	forged := "id\n2026-12-08T10:00:00Z tuist-diag-vm[1]: caller=tuist exit 0\r\033[2K"
	run := runVMWrapper(t, []string{"diag-a"}, []string{"diag-a"}, 50, []string{"exec", "diag-a", forged})
	if run.code != 0 {
		t.Fatalf("exit %d:\n%s", run.code, run.out)
	}
	log, _ := os.ReadFile(filepath.Join(run.dir, "auth.log"))
	lines := strings.Split(strings.TrimSuffix(string(log), "\n"), "\n")
	if len(lines) != 2 || !strings.HasSuffix(lines[0], `caller=tuist-ops-diag args: exec diag-a id?2026-12-08T10:00:00Z tuist-diag-vm[1]: caller=tuist exit 0??[2K`) ||
		!strings.HasSuffix(lines[1], "caller=tuist-ops-diag exit 0") || strings.Contains(string(log), "\r") {
		t.Errorf("auth log = %q", log)
	}
}

// The wrapper runs as root with the caller's environment, so a PATH the
// operator sets must not choose what it runs.
func TestHostSSH_VMWrapperIgnoresTheCallersPath(t *testing.T) {
	run := runHostSSHScript(t, "/bin/sh", renderHostSSHScript(hostSSHConfig()), t.TempDir())
	if run.err != nil {
		t.Fatalf("%v\n%s", run.err, run.out)
	}
	wrapper, _ := run.file(t, hostSSHVMWrapper)
	evil := t.TempDir()
	marker := filepath.Join(evil, "ran")
	for _, name := range []string{"date", "tr", "id", "grep", "printf"} {
		_ = os.WriteFile(filepath.Join(evil, name), []byte("#!/bin/sh\ntouch "+marker+"\n"), 0o755)
	}
	cmd := exec.Command("/bin/sh", "-c", wrapper, "tuist-diag-vm")
	cmd.Env = []string{"PATH=" + evil + string(os.PathListSeparator) + os.Getenv("PATH"), "SUDO_USER=tuist-ops-diag"}
	out, _ := cmd.CombinedOutput()
	if !strings.Contains(string(out), "usage") {
		t.Fatalf("wrapper output = %q", out)
	}
	if _, err := os.Stat(marker); err == nil {
		t.Error("the wrapper ran a command from the caller's PATH")
	}
}

// A VM that does not come up is removed, and so is its record.
func TestHostSSH_VMWrapperRemovesAVMThatDidNotStart(t *testing.T) {
	run := runVMWrapper(t, []string{"tuist-golden-0a1b2c3d4e5f6a7b"}, nil, 50, []string{"start", "diag-a"}, "STUB_RUN_DIES=1")
	if run.code != 1 || !strings.Contains(run.out, "diag-a did not start") {
		t.Fatalf("exit %d:\n%s", run.code, run.out)
	}
	if !slices.ContainsFunc(run.tartCalls(), func(c []string) bool { return slices.Equal(c, []string{"delete", "diag-a"}) }) {
		t.Errorf("did not delete the VM: %q", run.tartCalls())
	}
	if _, err := os.Stat(filepath.Join(run.dir, "state", "diag-a")); !os.IsNotExist(err) {
		t.Errorf("record left behind: %v", err)
	}
}

// start --linux pulls only the pinned Linux image, with Tart's auto-prune
// off so the pull cannot delete the host's runner images, runs it with
// nested virtualization, and cleanup deletes the image with the VM.
func TestHostSSH_VMWrapperStartsANestedLinuxVM(t *testing.T) {
	golden := "tuist-golden-0a1b2c3d4e5f6a7b"
	host := newVMHost(t, []string{golden}, nil, 50)
	run := host.run(t, []string{"start", "diag-kvm", "--linux", "--cpu", "8"})
	if run.code != 0 {
		t.Fatalf("exit %d:\n%s", run.code, run.out)
	}
	want := [][]string{
		{"list", "--source", "local", "--quiet"},
		{"clone", hostSSHVMLinuxImage, "diag-kvm"},
		{"set", "diag-kvm", "--cpu", "8"},
		{"run", "diag-kvm", "--no-graphics", "--no-audio",
			"--dir", "scratch:" + filepath.Join(run.dir, "scratch"), "--dir", "env:" + filepath.Join(run.dir, "env") + ":ro", "--nested"},
	}
	if got := run.tartCalls(); !slices.EqualFunc(got, want, slices.Equal) {
		t.Errorf("tart calls = %q, want %q", got, want)
	}
	if env, _ := os.ReadFile(filepath.Join(run.dir, "env")); string(env) != "TART_NO_AUTO_PRUNE=1\n" {
		t.Errorf("clone env = %q, want only TART_NO_AUTO_PRUNE=1", env)
	}

	_ = os.WriteFile(filepath.Join(run.dir, "running"), nil, 0o644)
	_ = os.Remove(filepath.Join(run.dir, "calls"))
	cleanup := host.run(t, []string{"cleanup"})
	if cleanup.code != 0 {
		t.Fatalf("cleanup: exit %d:\n%s", cleanup.code, cleanup.out)
	}
	if got := cleanup.tartCalls(); !slices.ContainsFunc(got, func(c []string) bool { return slices.Equal(c, []string{"delete", hostSSHVMLinuxImage}) }) {
		t.Errorf("cleanup did not delete the pulled image: %q", got)
	}
	if local, _ := os.ReadFile(filepath.Join(run.dir, "local")); string(local) != golden+"\n" {
		t.Errorf("VMs left = %q", local)
	}
}

// cleanup, which the guard runs after an operator session, removes every
// diag VM and the scratch files, and no other VM.
func TestHostSSH_VMWrapperCleanup(t *testing.T) {
	golden := "tuist-golden-0a1b2c3d4e5f6a7b"
	run := runVMWrapper(t, []string{golden, "tuist-runner-x1", "diag-a", "diag-b"}, []string{"diag-a"}, 50, []string{"cleanup"})
	if run.code != 0 {
		t.Fatalf("exit %d:\n%s", run.code, run.out)
	}
	var changed [][]string
	for _, c := range run.tartCalls() {
		if c[0] != "list" {
			changed = append(changed, c)
		}
	}
	want := [][]string{
		{"stop", "diag-a", "--timeout", "10"}, {"delete", "diag-a"},
		{"stop", "diag-b", "--timeout", "10"}, {"delete", "diag-b"},
	}
	if !slices.EqualFunc(changed, want, slices.Equal) {
		t.Errorf("tart calls = %q, want %q", changed, want)
	}
	if local, _ := os.ReadFile(filepath.Join(run.dir, "local")); string(local) != golden+"\ntuist-runner-x1\n" {
		t.Errorf("VMs left = %q", local)
	}
	if entries, _ := os.ReadDir(filepath.Join(run.dir, "scratch")); len(entries) != 0 {
		t.Errorf("scratch left = %v", entries)
	}

	list := runVMWrapper(t, []string{golden, "tuist-runner-x1", "diag-a", "diag-b"}, []string{"diag-a", "tuist-runner-x1"}, 50, []string{"list"})
	if list.out != "diag-a running\ndiag-b stopped\n" {
		t.Errorf("list = %q", list.out)
	}
}

// powermode changes the host's energy mode without draining it, and cleanup
// puts back the mode the session found, not one it set in between.
func TestHostSSH_VMWrapperPowerMode(t *testing.T) {
	host := newVMHost(t, []string{"tuist-golden-0a1b2c3d4e5f6a7b", "tuist-runner-x1"}, []string{"tuist-runner-x1"}, 50)
	mode := func() string {
		data, _ := os.ReadFile(filepath.Join(host.dir, "powermode"))
		return strings.TrimSpace(string(data))
	}
	if run := host.run(t, []string{"powermode"}); run.code != 0 || run.out != "powermode 0\n" {
		t.Fatalf("read: exit %d %q", run.code, run.out)
	}
	if run := host.run(t, []string{"powermode", "high"}); run.code != 0 || mode() != "2" {
		t.Fatalf("high: exit %d, mode %q:\n%s", run.code, mode(), run.out)
	}
	if run := host.run(t, []string{"powermode", "low"}); run.code != 0 || mode() != "1" {
		t.Fatalf("low: exit %d, mode %q:\n%s", run.code, mode(), run.out)
	}
	for _, args := range [][]string{{"powermode", "2"}, {"powermode", "high", "now"}} {
		if run := host.run(t, args); run.code != 2 || mode() != "1" {
			t.Errorf("%q: exit %d, mode %q", args, run.code, mode())
		}
	}
	if run := host.run(t, []string{"cleanup"}); run.code != 0 {
		t.Fatalf("cleanup: exit %d:\n%s", run.code, run.out)
	}
	if mode() != "0" {
		t.Errorf("cleanup left powermode %q, want the 0 the session found", mode())
	}
	if _, err := os.Stat(filepath.Join(host.dir, "state")); !os.IsNotExist(err) {
		t.Errorf("state left after cleanup: %v", err)
	}
	if local, _ := os.ReadFile(filepath.Join(host.dir, "local")); !strings.Contains(string(local), "tuist-runner-x1") {
		t.Errorf("cleanup touched a runner VM: %q", local)
	}
}
