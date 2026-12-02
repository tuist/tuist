package linux

import (
	"context"
	"errors"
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
	if removal := scripts[len(scripts)-1]; strings.Contains(removal, "TrustedUserCAKeys") || !strings.Contains(removal, "rm -f "+hostSSHDropIn) {
		t.Fatalf("removal script:\n%s", removal)
	}
	if ran, _ := reconcile(""); ran {
		t.Fatal("dialled again after removing host SSH")
	}
}
