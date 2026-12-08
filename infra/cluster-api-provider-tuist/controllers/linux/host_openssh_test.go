package linux

import (
	"archive/tar"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
)

const testOpenSSHVersion = "1:10.2p1-2ubuntu3.8~24.04.1tuist1"

func writeOpenSSHBackport(t *testing.T, version string, packages ...string) string {
	t.Helper()
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "VERSION"), []byte(version+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	for _, name := range packages {
		if err := os.WriteFile(filepath.Join(dir, name), []byte("deb "+name), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return dir
}

func TestLoadOpenSSHBackport(t *testing.T) {
	all := []string{
		"openssh-client_10.2p1-2ubuntu3.8~24.04.1tuist1_amd64.deb",
		"openssh-server_10.2p1-2ubuntu3.8~24.04.1tuist1_amd64.deb",
		"openssh-sftp-server_10.2p1-2ubuntu3.8~24.04.1tuist1_amd64.deb",
	}
	backport, err := LoadOpenSSHBackport(writeOpenSSHBackport(t, testOpenSSHVersion, append(all, "openssh-tests_10.2p1-2ubuntu3.8~24.04.1tuist1_amd64.deb")...))
	if err != nil {
		t.Fatal(err)
	}
	if backport.Version != testOpenSSHVersion {
		t.Fatalf("version %q", backport.Version)
	}
	// The tarball holds the three packages and sums that match them, which
	// the host checks before installing anything.
	files := map[string][]byte{}
	tr := tar.NewReader(bytes.NewReader(backport.tarball))
	for {
		h, err := tr.Next()
		if errors.Is(err, io.EOF) {
			break
		} else if err != nil {
			t.Fatal(err)
		}
		files[h.Name], _ = io.ReadAll(tr)
	}
	if len(files) != 4 {
		t.Fatalf("tarball holds %d files, want the three packages and SHA256SUMS", len(files))
	}
	for _, name := range all {
		sum := sha256.Sum256(files[name])
		if !strings.Contains(string(files["SHA256SUMS"]), hex.EncodeToString(sum[:])+"  "+name+"\n") {
			t.Errorf("SHA256SUMS lacks %s:\n%s", name, files["SHA256SUMS"])
		}
	}

	for name, dir := range map[string]string{
		"a missing package":  writeOpenSSHBackport(t, testOpenSSHVersion, all[:2]...),
		"another version":    writeOpenSSHBackport(t, testOpenSSHVersion, all[0], all[1], "openssh-sftp-server_9.6p1-3ubuntu13.20_amd64.deb"),
		"not a Tuist build":  writeOpenSSHBackport(t, "1:10.2p1-2ubuntu3.8", "openssh-client_10.2p1-2ubuntu3.8_amd64.deb", "openssh-server_10.2p1-2ubuntu3.8_amd64.deb", "openssh-sftp-server_10.2p1-2ubuntu3.8_amd64.deb"),
		"no packages at all": t.TempDir(),
	} {
		if _, err := LoadOpenSSHBackport(dir); err == nil {
			t.Errorf("%s: loaded", name)
		}
	}
}

// The rendered script must reach the host's bash intact: the packages and
// the switch sit in heredocs inside the root heredoc, so a delimiter clash
// would cut it short.
func TestHostOpenSSHScriptParses(t *testing.T) {
	backport, err := LoadOpenSSHBackport(writeOpenSSHBackport(t, testOpenSSHVersion,
		"openssh-client_10.2p1-2ubuntu3.8~24.04.1tuist1_amd64.deb",
		"openssh-server_10.2p1-2ubuntu3.8~24.04.1tuist1_amd64.deb",
		"openssh-sftp-server_10.2p1-2ubuntu3.8~24.04.1tuist1_amd64.deb"))
	if err != nil {
		t.Fatal(err)
	}
	for _, mode := range []string{OpenSSHBackport, OpenSSHStock} {
		script := renderHostOpenSSHScript(mode, backport)
		// The outer script hands everything to `sudo bash -s` in one heredoc;
		// check the root script it delivers, and the switch inside it.
		_, root, ok := strings.Cut(script, "<<'TUIST_ROOT'\n")
		if !ok || !strings.HasSuffix(root, "\nTUIST_ROOT\n") {
			t.Fatalf("%s: no root heredoc", mode)
		}
		root = strings.TrimSuffix(root, "TUIST_ROOT\n")
		for name, body := range map[string]string{"outer": script, "root": root, "switch": hostOpenSSHSwitch} {
			if out, err := exec.Command("bash", "-n", "-c", body).CombinedOutput(); err != nil {
				t.Errorf("%s %s script: %v\n%s", mode, name, err, out)
			}
		}
		if strings.Count(root, "\nSWITCH\n") != 1 || !strings.Contains(root, hostOpenSSHSwitch) {
			t.Errorf("%s: the switch is not delivered whole", mode)
		}
		if got := strings.Contains(root, "<<'PACKAGES'"); got != (mode == OpenSSHBackport) {
			t.Errorf("%s: carries packages = %v", mode, got)
		}
		if !strings.Contains(root, "MODE='"+mode+"'\n") {
			t.Errorf("%s: mode not set", mode)
		}
	}
}

// On a staging host, a 9.6 listener that systemd had stopped tracking
// survived the switch's KillMode=process restarts and kept accepting beside
// the new 10.2 listener. It re-exec'd /usr/sbin/sshd -R, which 10.2 refuses
// ("-R not supported here"), so a third of connections reset, the provider's
// among them. The restart must stop such listeners and leave the unit's main
// listener and every session alone.
func TestHostOpenSSHStopsStrayListeners(t *testing.T) {
	sleep, err := exec.LookPath("sleep")
	if err != nil {
		t.Skip("no sleep binary")
	}
	start := func(title string) *exec.Cmd {
		cmd := &exec.Cmd{Path: sleep, Args: []string{title, "60"}}
		if err := cmd.Start(); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = cmd.Process.Kill(); _ = cmd.Wait() })
		return cmd
	}
	main := start("sshd: /usr/sbin/sshd -D [listener] 0 of 10-100 startups")
	stray := start("sshd: /usr/sbin/sshd -D [listener] 0 of 10-100 startups")
	session := start("sshd: ubuntu@notty")
	strayDone := make(chan struct{})
	go func() { _, _ = stray.Process.Wait(); close(strayDone) }()

	dir := t.TempDir()
	procs := filepath.Join(dir, "cgroup.procs")
	pids := strings.Join([]string{
		strconv.Itoa(main.Process.Pid), strconv.Itoa(stray.Process.Pid), strconv.Itoa(session.Process.Pid),
	}, "\n") + "\n"
	if err := os.WriteFile(procs, []byte(pids), 0o644); err != nil {
		t.Fatal(err)
	}
	systemctl := "#!/bin/sh\ncase \"$*\" in *MainPID*) echo \"$MAIN_PID\" ;; esac\n"
	if err := os.WriteFile(filepath.Join(dir, "systemctl"), []byte(systemctl), 0o755); err != nil {
		t.Fatal(err)
	}
	script := filepath.Join(dir, "host_openssh.sh")
	if err := os.WriteFile(script, []byte(hostOpenSSHSwitch), 0o644); err != nil {
		t.Fatal(err)
	}

	cmd := exec.Command("bash", "-c", `HOST_OPENSSH_FUNCTIONS_ONLY=1; . "$1"; stop_stray_listeners`, "test", script)
	cmd.Env = append(os.Environ(),
		"PATH="+dir+string(os.PathListSeparator)+os.Getenv("PATH"),
		"SSH_CGROUP_PROCS="+procs,
		"MAIN_PID="+strconv.Itoa(main.Process.Pid))
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("stop_stray_listeners: %v\n%s", err, out)
	}
	if !strings.Contains(string(out), "stopping stray sshd listener "+strconv.Itoa(stray.Process.Pid)) {
		t.Errorf("no log of the stray listener:\n%s", out)
	}
	select {
	case <-strayDone:
	case <-time.After(2 * time.Second):
		t.Errorf("the stray listener %d still runs", stray.Process.Pid)
	}
	for name, c := range map[string]*exec.Cmd{"main listener": main, "session": session} {
		if err := c.Process.Signal(syscall.Signal(0)); err != nil {
			t.Errorf("the %s %d was stopped: %v", name, c.Process.Pid, err)
		}
	}
}

// The exemptions reach sshd as one PerSourcePenaltyExemptList value, and
// only on the backport: noble's sshd rejects the option.
func TestHostOpenSSHPenaltyExempt(t *testing.T) {
	backport, err := LoadOpenSSHBackport(writeOpenSSHBackport(t, testOpenSSHVersion,
		"openssh-client_10.2p1-2ubuntu3.8~24.04.1tuist1_amd64.deb",
		"openssh-server_10.2p1-2ubuntu3.8~24.04.1tuist1_amd64.deb",
		"openssh-sftp-server_10.2p1-2ubuntu3.8~24.04.1tuist1_amd64.deb"))
	if err != nil {
		t.Fatal(err)
	}
	before := renderHostOpenSSHScript(OpenSSHBackport, backport)
	// kubeadm's pod subnet and --ssh-ingress-allow-cidrs, as main passes them.
	if err := backport.SetOpenSSHPenaltyExempt([]string{"192.168.0.0/16", " 78.47.186.71/32", "78.47.186.71", "192.168.4.0/16", ""}); err != nil {
		t.Fatal(err)
	}
	if want := []string{"192.168.0.0/16", "78.47.186.71/32"}; !slices.Equal(backport.PenaltyExempt, want) {
		t.Fatalf("exempt = %v, want %v", backport.PenaltyExempt, want)
	}
	script := renderHostOpenSSHScript(OpenSSHBackport, backport)
	if !strings.Contains(script, "PENALTY_EXEMPT='192.168.0.0/16,78.47.186.71/32'\n") {
		t.Fatal("the backport switch does not carry the exemptions")
	}
	if script == before {
		t.Fatal("changing the exemptions must change the switch, so converged hosts get them")
	}
	if !strings.Contains(renderHostOpenSSHScript(OpenSSHStock, backport), "PENALTY_EXEMPT=''\n") {
		t.Fatal("the stock switch must carry no exemptions")
	}
	for _, bad := range []string{"192.168.0.0/33", "not-a-network", "1.2.3.4/8; rm -rf /"} {
		if err := backport.SetOpenSSHPenaltyExempt([]string{bad}); err == nil {
			t.Errorf("accepted %q", bad)
		}
	}
}

func TestReconcileHostOpenSSH(t *testing.T) {
	backport, err := LoadOpenSSHBackport(writeOpenSSHBackport(t, testOpenSSHVersion,
		"openssh-client_10.2p1-2ubuntu3.8~24.04.1tuist1_amd64.deb",
		"openssh-server_10.2p1-2ubuntu3.8~24.04.1tuist1_amd64.deb",
		"openssh-sftp-server_10.2p1-2ubuntu3.8~24.04.1tuist1_amd64.deb"))
	if err != nil {
		t.Fatal(err)
	}
	machine := &infrav1.OVHDedicatedMachine{ObjectMeta: metav1.ObjectMeta{Name: "tuist-tuist-ovh-fleet-gzntw-s4ld7", Namespace: "tuist-staging"}}
	node := &corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: machine.Name}}
	c := fake.NewClientBuilder().WithScheme(releaseScheme(t)).WithObjects(node).Build()

	var scripts []string
	var result error
	r := &OVHDedicatedMachineReconciler{Client: c, OpenSSHRunScript: func(_ context.Context, _ *infrav1.OVHDedicatedMachine, script string) error {
		scripts = append(scripts, script)
		return result
	}}
	reconcile := func(mode string, carried *OpenSSHBackportPackages) (ran bool, annotations map[string]string) {
		t.Helper()
		before := len(scripts)
		machine.Annotations = map[string]string{}
		if mode != "" {
			machine.Annotations[OpenSSHAnnotation] = mode
		}
		r.OpenSSHBackport = carried
		current := &corev1.Node{}
		if err := c.Get(context.Background(), types.NamespacedName{Name: node.Name}, current); err != nil {
			t.Fatal(err)
		}
		reconcileHostOpenSSH(context.Background(), r.Client, nil, machine, current, r.OpenSSHBackport, func(ctx context.Context, script string) error {
			return r.OpenSSHRunScript(ctx, machine, script)
		})
		if err := c.Get(context.Background(), types.NamespacedName{Name: node.Name}, current); err != nil {
			t.Fatal(err)
		}
		return len(scripts) > before, current.Annotations
	}

	// Dark: no annotation, an unknown one, or a backport the image does not
	// carry never dials the host.
	for _, tc := range []struct {
		mode    string
		carried *OpenSSHBackportPackages
	}{{"", backport}, {"10.2", backport}, {OpenSSHBackport, nil}} {
		if ran, _ := reconcile(tc.mode, tc.carried); ran {
			t.Fatalf("mode %q (carried %v) dialled the host", tc.mode, tc.carried != nil)
		}
	}

	result = errors.New("dial tcp: i/o timeout")
	if ran, got := reconcile(OpenSSHBackport, backport); !ran || got[openSSHAppliedAnnotation] != "" || got[openSSHFailedAnnotation] != "" {
		t.Fatalf("unreachable host: ran=%v annotations=%v", ran, got)
	}
	if ran, _ := reconcile(OpenSSHBackport, backport); !ran {
		t.Fatal("an unreachable host must be retried on the next resync")
	}

	result = exitStatusError(openSSHRejectedStatus)
	if ran, got := reconcile(OpenSSHBackport, backport); !ran || !strings.HasPrefix(got[openSSHFailedAnnotation], OpenSSHBackport+":") || got[openSSHAppliedAnnotation] != "" {
		t.Fatalf("refused switch: ran=%v annotations=%v", ran, got)
	}
	if ran, _ := reconcile(OpenSSHBackport, backport); ran {
		t.Fatal("a host that refused this switch must not be dialled again until it changes")
	}

	// The revert is a different switch, so it runs even on a host that
	// refused the backport, and carries no packages.
	result = nil
	ran, got := reconcile(OpenSSHStock, backport)
	if !ran || !strings.HasPrefix(got[openSSHAppliedAnnotation], OpenSSHStock+":") || got[openSSHFailedAnnotation] != "" {
		t.Fatalf("stock: ran=%v annotations=%v", ran, got)
	}
	if strings.Contains(scripts[len(scripts)-1], "<<'PACKAGES'") {
		t.Fatal("the stock switch carries the backport's packages")
	}
	if ran, _ := reconcile(OpenSSHStock, backport); ran {
		t.Fatal("a converged host must not be dialled")
	}

	if ran, got = reconcile(OpenSSHBackport, backport); !ran || !strings.HasPrefix(got[openSSHAppliedAnnotation], OpenSSHBackport+":") {
		t.Fatalf("backport after stock: ran=%v annotations=%v", ran, got)
	}
	if ran, _ := reconcile(OpenSSHBackport, backport); ran {
		t.Fatal("a converged host must not be dialled")
	}
	// Removing the annotation leaves the host where it is.
	if ran, got = reconcile("", backport); ran || !strings.HasPrefix(got[openSSHAppliedAnnotation], OpenSSHBackport+":") {
		t.Fatalf("no annotation: ran=%v annotations=%v", ran, got)
	}

	// A failed rollback is stamped too: the host needs a person, not a
	// retry every resync.
	result = exitStatusError(openSSHRollbackFailed)
	if ran, got = reconcile(OpenSSHStock, backport); !ran || !strings.HasPrefix(got[openSSHFailedAnnotation], OpenSSHStock+":") {
		t.Fatalf("failed rollback: ran=%v annotations=%v", ran, got)
	}
}
