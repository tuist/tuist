package bootstrap

import (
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
  tee) mkdir -p "$r$(dirname "$2")"; cat >"$r$2" ;;
  rm) shift; [ "$1" = -f ] && shift; for f in "$@"; do rm -f "$r$f"; done ;;
  mkdir) mkdir -p "$r$3" ;;
  mv) mv -f "$r$3" "$r$4" ;;
  visudo) [ -z "$STUB_VISUDO_FAIL" ] ;;
  /usr/sbin/sshd)
    case "$2" in
      -t) [ -z "$STUB_SSHD_T_FAIL" ] ;;
      -T)
        echo "port 22"
        if [ -z "$STUB_NO_INCLUDE" ] && [ -f "$r/etc/ssh/sshd_config.d/010-tuist-host-ssh.conf" ]; then
          awk '!/^#/ { print tolower($1), $2 }' "$r/etc/ssh/sshd_config.d/010-tuist-host-ssh.conf"
        fi
        ;;
    esac
    ;;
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
			if strings.Contains(dropIn, "Match") {
				t.Errorf("drop-in must not open a Match block, which would swallow the stock config after it:\n%s", dropIn)
			}
			if principals, _ := run.file(t, "/etc/ssh/tuist-principals/tuist-diag"); principals != "diag@tuist-tuist-rack-fleet-ber1-runner-b03\n" {
				t.Errorf("principals = %q", principals)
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
			}
		})
	}
}

// Every allowed command is a full path, and each that has write
// subcommands is pinned to exact arguments. Nothing reads file contents.
func TestHostSSH_SudoAllowlistIsReadOnlyInspection(t *testing.T) {
	run := runHostSSHScript(t, "/bin/sh", renderHostSSHScript(hostSSHConfig()), t.TempDir())
	if run.err != nil {
		t.Fatalf("%v\n%s", run.err, run.out)
	}
	sudoers, _ := run.file(t, hostSSHSudoers)

	var rules []string
	for line := range strings.SplitSeq(sudoers, "\n") {
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, "Defaults") {
			continue
		}
		rules = append(rules, line)
	}
	want := []string{
		"tuist-diag ALL=(root) NOPASSWD: /usr/bin/du, /bin/ls, /usr/sbin/lsof, /usr/bin/tmutil listlocalsnapshots /, /usr/sbin/diskutil apfs list",
		"tuist-diag ALL=(m1) NOPASSWD: /usr/local/bin/tart list",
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
		{name: "the UID belongs to another account", env: []string{"STUB_EXTRA_UID=_other 480"}},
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
				for _, f := range []string{hostSSHDropIn, hostSSHCAFile, "/etc/ssh/tuist-principals/tuist-diag"} {
					_ = os.MkdirAll(filepath.Dir(filepath.Join(root, f)), 0o755)
					_ = os.WriteFile(filepath.Join(root, f), []byte("old\n"), 0o644)
				}

				run := runHostSSHScript(t, shell, renderHostSSHScript(cfg), root, tc.env...)
				if run.err == nil || !strings.Contains(run.out, "certificate login is off") {
					t.Fatalf("err = %v, want a deliberate failure:\n%s", run.err, run.out)
				}
				for _, f := range []string{hostSSHDropIn, hostSSHCAFile, "/etc/ssh/tuist-principals/tuist-diag"} {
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
		for _, f := range []string{hostSSHDropIn, hostSSHCAFile, hostSSHSudoers, "/etc/ssh/tuist-principals/tuist-diag"} {
			_ = os.MkdirAll(filepath.Dir(filepath.Join(root, f)), 0o755)
			_ = os.WriteFile(filepath.Join(root, f), []byte("old\n"), 0o644)
		}
		for _, shell := range loginShells(t) {
			run := runHostSSHScript(t, shell, renderHostSSHScript(cfg), root)
			if run.err != nil {
				t.Fatalf("%q under %s: %v\n%s", key, shell, run.err, run.out)
			}
			for _, f := range []string{hostSSHDropIn, hostSSHCAFile, hostSSHSudoers, "/etc/ssh/tuist-principals/tuist-diag"} {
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
