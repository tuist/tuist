package linux

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
)

const (
	testHostSSHCA      = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHoN+OrttiwZo8NVUIS2+E8aFFX/vO+MLQppiEW9i1/7 tuist-host-ssh-ca"
	testHostSSHRotated = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMzQ/0pIfaRLJ+yN8u8XOu7a+rVXNIXS6vCEt+3kAS7x tuist-host-ssh-ca"
)

// Root may run only commands that can neither run another command, write,
// nor print a file's contents. An argument-free entry is only safe for
// binaries without such options; GNU du has --files0-from, which prints the
// file it reads, so it must stay behind its argument pattern.
func TestHostSSHSudoAllowlist(t *testing.T) {
	script := renderHostSSHScript(hostSSHCAKey(testHostSSHCA), "tuist-tuist-ovh-fleet-runners-linux-abcde-fghij")
	free := map[string]bool{"/usr/bin/ls": true, "/usr/bin/df": true, "/usr/bin/lsof": true}
	var entries int
	for _, line := range strings.Split(script, "\n") {
		_, commands, ok := strings.Cut(line, "NOPASSWD: ")
		if !ok {
			continue
		}
		if !strings.HasPrefix(line, "tuist-diag ALL=(root) ") {
			t.Fatalf("sudo rule for another user or runas: %q", line)
		}
		for _, command := range strings.Split(commands, ", ") {
			entries++
			binary, args, _ := strings.Cut(command, " ")
			switch {
			case args == "" && !free[binary]:
				t.Errorf("%s may run as root with any arguments", binary)
			case binary == "/usr/bin/du" && args != `^(-[A-Za-z0-9]+ )*/[^ ]*( /[^ ]*)*$`:
				t.Errorf("du allows %q", args)
			case binary == "/usr/bin/ctr" && !strings.HasSuffix(args, " ls"):
				t.Errorf("ctr allows %q", args)
			}
		}
	}
	if entries == 0 {
		t.Fatalf("no sudo allowlist in:\n%s", script)
	}
}

func TestReconcileHostSSH(t *testing.T) {
	machine := &infrav1.OVHDedicatedMachine{ObjectMeta: metav1.ObjectMeta{Name: "tuist-tuist-ovh-fleet-runners-linux-abcde-fghij", Namespace: "tuist"}}
	node := &corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: machine.Name}}
	c := fake.NewClientBuilder().WithScheme(releaseScheme(t)).WithObjects(node).Build()

	var scripts []string
	var result error
	r := &OVHDedicatedMachineReconciler{Client: c, HostSSHRunScript: func(_ context.Context, _ *infrav1.OVHDedicatedMachine, script string) error {
		scripts = append(scripts, script)
		return result
	}}
	reconcile := func(ca string) (ran bool, annotations map[string]string) {
		t.Helper()
		before := len(scripts)
		r.HostSSHCAPublicKey = ca
		current := &corev1.Node{}
		if err := c.Get(context.Background(), types.NamespacedName{Name: node.Name}, current); err != nil {
			t.Fatal(err)
		}
		r.reconcileHostSSH(context.Background(), machine, current)
		if err := c.Get(context.Background(), types.NamespacedName{Name: node.Name}, current); err != nil {
			t.Fatal(err)
		}
		return len(scripts) > before, current.Annotations
	}

	if ran, _ := reconcile(""); ran {
		t.Fatal("dialled a host that never had host SSH while the CA is unset")
	}
	// An RSA key is not a CA we install, which is the same as none.
	if ran, _ := reconcile("ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAAgQC7 x"); ran {
		t.Fatal("installed a non-Ed25519 CA")
	}

	result = errors.New("dial tcp: i/o timeout")
	if ran, got := reconcile(testHostSSHCA); !ran || got[hostSSHAnnotation] != "" || got[hostSSHFailedAnnotation] != "" {
		t.Fatalf("unreachable host: ran=%v annotations=%v", ran, got)
	}
	if ran, _ := reconcile(testHostSSHCA); !ran {
		t.Fatal("an unreachable host must be retried on the next resync")
	}

	result = exitStatusError(hostSSHRejectedStatus)
	if ran, got := reconcile(testHostSSHCA); !ran || got[hostSSHFailedAnnotation] == "" || got[hostSSHAnnotation] != "" {
		t.Fatalf("rejected script: ran=%v annotations=%v", ran, got)
	}
	if ran, _ := reconcile(testHostSSHCA); ran {
		t.Fatal("a host that rejected this script must not be dialled again until it changes")
	}

	result = nil
	ran, got := reconcile(testHostSSHRotated)
	if !ran || got[hostSSHAnnotation] == "" || got[hostSSHFailedAnnotation] != "" {
		t.Fatalf("changed CA: ran=%v annotations=%v", ran, got)
	}
	if !strings.Contains(scripts[len(scripts)-1], "AAAAIMzQ/0pIfaRLJ+yN8u8XOu7a+rVXNIXS6vCEt+3kAS7x") ||
		!strings.Contains(scripts[len(scripts)-1], "MACHINE='"+machine.Name+"'") {
		t.Fatalf("script does not carry the CA and this host's name:\n%s", scripts[len(scripts)-1])
	}
	if ran, _ := reconcile(testHostSSHRotated); ran {
		t.Fatal("a converged host must not be dialled")
	}

	ran, got = reconcile("")
	if !ran || got[hostSSHAnnotation] != "" {
		t.Fatalf("unset CA on an installed host: ran=%v annotations=%v", ran, got)
	}
	if removal := scripts[len(scripts)-1]; strings.Contains(removal, "TrustedUserCAKeys") ||
		!strings.Contains(removal, "DROPIN="+hostSSHDropIn+"\n") || !strings.Contains(removal, `rm -f "$DROPIN"`) {
		t.Fatalf("removal script:\n%s", removal)
	}
	if ran, _ := reconcile(""); ran {
		t.Fatal("dialled again after removing host SSH")
	}
}

// effectiveSSHDConfig runs the host's sshd in test mode against config,
// which is placed in front of a typical sshd_config the way the drop-in is,
// and returns `sshd -T` for user.
func effectiveSSHDConfig(t *testing.T, dropIn, user string) map[string]string {
	t.Helper()
	sshd, err := exec.LookPath("/usr/sbin/sshd")
	if err != nil {
		t.Skip("no sshd on this machine")
	}
	dir := t.TempDir()
	if out, err := exec.Command("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", filepath.Join(dir, "host")).CombinedOutput(); err != nil {
		t.Skipf("ssh-keygen: %v %s", err, out)
	}
	if err := os.WriteFile(filepath.Join(dir, "drop-in.conf"), []byte(dropIn), 0o644); err != nil {
		t.Fatal(err)
	}
	config := fmt.Sprintf("HostKey %[1]s/host\nInclude %[1]s/drop-in.conf\nX11Forwarding yes\nPasswordAuthentication yes\n", dir)
	if err := os.WriteFile(filepath.Join(dir, "sshd_config"), []byte(config), 0o644); err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command(sshd, "-T", "-f", filepath.Join(dir, "sshd_config"), "-C", "user="+user+",host=h,addr="+hostSSHProbeAddress).CombinedOutput()
	if err != nil {
		t.Fatalf("sshd -T: %v\n%s", err, out)
	}
	effective := map[string]string{}
	for _, line := range strings.Split(string(out), "\n") {
		key, value, _ := strings.Cut(line, " ")
		effective[key] = value
	}
	return effective
}

// tuist-diag gets the certificate and a shell, nothing it could plant or
// tunnel through, and nobody else's config changes.
func TestHostSSHDropInConfig(t *testing.T) {
	diag := effectiveSSHDConfig(t, hostSSHDropInConfig(), hostSSHUser)
	for key, want := range map[string]string{
		"trustedusercakeys":        hostSSHCAFile,
		"authorizedprincipalsfile": hostSSHPrincipalsDir + "/%u",
		"authorizedkeysfile":       "none",
		"disableforwarding":        "yes",
		"permittunnel":             "no",
		"permituserrc":             "no",
		"passwordauthentication":   "no",
	} {
		if diag[key] != want {
			t.Errorf("tuist-diag: %s = %q, want %q", key, diag[key], want)
		}
	}
	other := effectiveSSHDConfig(t, hostSSHDropInConfig(), "ubuntu")
	for key, want := range map[string]string{
		"authorizedkeysfile":     ".ssh/authorized_keys .ssh/authorized_keys2",
		"disableforwarding":      "no",
		"x11forwarding":          "yes",
		"passwordauthentication": "yes",
	} {
		if other[key] != want {
			t.Errorf("ubuntu: %s = %q, want %q", key, other[key], want)
		}
	}
}

// The guard kills everything of tuist-diag's once it has no SSH session or
// has run past the longest certificate, and only then.
func TestHostSSHGuard(t *testing.T) {
	// ps -e -o pid=,ppid=,uid=,etimes=,comm= rows. 100 is root's sshd for a
	// connection, 101 the tuist-diag process sshd runs the session in.
	const max = hostSSHMaxSessionSeconds
	for _, tc := range []struct {
		name     string
		ps       string
		wantKill bool
	}{
		{name: "a session in its first hour", wantKill: false, ps: "1 0 0 9000 systemd\n100 1 0 3600 sshd\n101 100 480 3600 sshd\n102 101 480 12 bash\n"},
		{name: "a session at the longest certificate", wantKill: false, ps: fmt.Sprintf("100 1 0 %[1]d sshd\n101 100 480 %[1]d sshd\n", max)},
		{name: "a session past the longest certificate", wantKill: true, ps: fmt.Sprintf("100 1 0 %d sshd\n101 100 480 40 sshd\n", max+1)},
		{name: "a later session beside one past the longest certificate", wantKill: true, ps: fmt.Sprintf("100 1 0 %d sshd\n101 100 480 40 sshd\n200 1 0 30 sshd\n201 200 480 30 sshd\n", max+1)},
		{name: "an sshd-session session", wantKill: false, ps: "100 1 0 30 sshd-session\n101 100 480 30 sshd-session\n"},
		{name: "processes left after the session", wantKill: true, ps: "1 0 0 9000 systemd\n102 1 480 40 bash\n"},
		{name: "a process titled sshd, kept young", wantKill: true, ps: "1 0 0 9000 systemd\n300 1 480 5 sshd\n301 300 480 5 sleep\n"},
		{name: "an sshd tuist-diag started itself", wantKill: true, ps: "1 0 0 9000 systemd\n300 1 480 9 sshd\n301 300 480 9 sshd\n"},
		{name: "a root parent that is not sshd", wantKill: true, ps: "400 1 0 9 cron\n401 400 480 9 sh\n"},
		{name: "another user's session", wantKill: true, ps: "100 1 0 30 sshd\n101 100 1000 30 sshd\n102 1 480 30 sleep\n"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			log := filepath.Join(dir, "calls")
			for name, body := range map[string]string{
				"nft": "", "loginctl": "", "rm": "", "find": "", "pkill": "",
				"ps": `printf "$STUB_PS"`,
			} {
				stub := "#!/bin/sh\necho \"$(basename \"$0\") $*\" >>\"$STUB_LOG\"\n" + body + "\n"
				if err := os.WriteFile(filepath.Join(dir, name), []byte(stub), 0o755); err != nil {
					t.Fatal(err)
				}
			}
			guard := fmt.Sprintf("DIAG_USER=%s\nDIAG_UID=%d\nEGRESS_RULES=%s\nMAX_SESSION_SECONDS=%d\n",
				hostSSHUser, hostSSHUID, hostSSHEgressRules, hostSSHMaxSessionSeconds) + hostSSHGuardBody
			cmd := exec.Command("bash", "-c", guard)
			cmd.Env = append(os.Environ(), "PATH="+dir+":"+os.Getenv("PATH"), "STUB_LOG="+log, "STUB_PS="+tc.ps)
			if out, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("guard: %v\n%s", err, out)
			}
			calls, _ := os.ReadFile(log)
			if !strings.Contains(string(calls), "nft -f "+hostSSHEgressRules+"\n") {
				t.Errorf("did not reload the egress rule:\n%s", calls)
			}
			if killed := strings.Contains(string(calls), "pkill -KILL -u 480\n"); killed != tc.wantKill {
				t.Errorf("killed = %v, want %v:\n%s", killed, tc.wantKill, calls)
			}
		})
	}
}
