package linux

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	corev1 "k8s.io/api/core/v1"
)

// The whole point of the drop-in is that QEMU is launched without the
// vhost-net backend, so the setup must write disable_vhost_net = true under
// [hypervisor.qemu] into the config.d directory Kata merges. A drop-in that set
// it false, or omitted the hypervisor section, would leave vhost-net on.
func TestKataDisableVhostNetDropIn(t *testing.T) {
	for _, want := range []string{"[hypervisor.qemu]", "disable_vhost_net = true"} {
		if !strings.Contains(kataDisableVhostNetDropIn, want) {
			t.Errorf("drop-in is missing %q", want)
		}
	}
	if strings.Contains(kataDisableVhostNetDropIn, "disable_vhost_net = false") {
		t.Fatal("drop-in must not leave vhost-net enabled")
	}
	if !strings.HasPrefix(kataDisableVhostNetDropInPath, "/opt/kata/share/defaults/kata-containers/config.d/") {
		t.Errorf("drop-in must land in Kata's config.d, got %q", kataDisableVhostNetDropInPath)
	}
}

// Existing Kata hosts converge through the host-config repair, not a reboot, so
// the drop-in has to be part of the configuration revision. If it were left
// out, a host that already reported the current revision would never be sent
// the mitigation.
func TestKataHostConfigRevisionCoversDisableVhostNet(t *testing.T) {
	node := &corev1.Node{}
	node.Status.NodeInfo.BootID = "boot"
	before := kataHostConfigRevision(node)

	original := kataDisableVhostNetDropIn
	t.Cleanup(func() { kataDisableVhostNetDropIn = original })
	kataDisableVhostNetDropIn += "# changed\n"
	if kataHostConfigRevision(node) == before {
		t.Fatal("changing the disable-vhost-net drop-in must re-run the repair on existing hosts")
	}
}

// The in-place host-config repair is what reaches a box that joined before this
// landed. Both it and the bootstrap stop at the first failing step, so the
// drop-in must come before the shared-memory step, the first of the others.
func TestKataSetupInstallsDisableVhostNetFirst(t *testing.T) {
	for name, script := range map[string]string{
		"repair":    renderKataHostConfigRepairScript(linuxCloudInitOptions{BootstrapUser: "ubuntu"}),
		"bootstrap": kataSetup("sudo ", "sudo -E ", true, true, true),
	} {
		dropIn := strings.Index(script, kataDisableVhostNetDropIn)
		sharedMemory := strings.Index(script, kataSharedMemoryScript)
		if dropIn < 0 || sharedMemory < 0 || dropIn > sharedMemory {
			t.Errorf("%s must write the vhost-net drop-in before the other steps (drop-in=%d shared memory=%d)", name, dropIn, sharedMemory)
		}
	}
}

// Run the generated setup against a temporary root and confirm it writes the
// exact file Kata reads, so a shell-quoting regression in the heredoc is caught
// rather than shipping a config.d file Kata cannot parse.
func TestKataDisableVhostNetSetupWritesDropIn(t *testing.T) {
	dir := t.TempDir()
	script := strings.ReplaceAll(kataDisableVhostNetSetup(""), "/opt/kata", filepath.Join(dir, "kata"))

	cmd := exec.Command("/bin/bash", "-s")
	cmd.Stdin = strings.NewReader(script)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("setup failed: %v\n%s", err, out)
	}

	written, err := os.ReadFile(filepath.Join(dir, strings.TrimPrefix(kataDisableVhostNetDropInPath, "/opt/")))
	if err != nil {
		t.Fatalf("drop-in not written: %v", err)
	}
	if string(written) != kataDisableVhostNetDropIn {
		t.Fatalf("drop-in = %q, want %q", written, kataDisableVhostNetDropIn)
	}
}
