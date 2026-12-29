package linux

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
)

// avicHost fakes a host's kvm_amd: avic is what a read reports, busy whether
// a VM still holds the module, and reloads counts the reloads that ran.
type avicHost struct {
	avic    string
	busy    bool
	fail    bool
	reads   int
	reloads int
}

func avicHarness(t *testing.T, mode, avic string) (*kataHarness, *avicHost) {
	t.Helper()
	h := newKataHarness(t, true, map[string]string{KataRuntimeSelectorLabel: "true"})
	node := h.liveNode()
	node.Status.NodeInfo.BootID = "boot-1"
	if err := h.client.Status().Update(context.Background(), node); err != nil {
		t.Fatal(err)
	}
	host := &avicHost{avic: avic}
	h.r.KataAVIC = mode
	h.r.KataAVICRunScript = func(_ context.Context, _ *infrav1.OVHDedicatedMachine, _ *corev1.Node, script string) (string, error) {
		if strings.Contains(script, "[ 1 != 1 ]") { // a reload
			if host.fail {
				return "", errors.New("kvm_amd lost nested virtualization")
			}
			if host.busy {
				return "tuist-kata-avic: busy (kvm_amd refcnt 3)\n", nil
			}
			host.reloads++
			host.avic = kataAVICWant(mode)
		} else {
			host.reads++
		}
		return "tuist-kata-avic: " + host.avic + "\n", nil
	}
	return h, host
}

func (h *kataHarness) reconcileAVIC(t *testing.T) time.Duration {
	t.Helper()
	recheck, err := h.r.reconcileKataAVIC(context.Background(), h.machine, h.liveNode())
	if err != nil {
		t.Fatal(err)
	}
	return recheck
}

func TestKataAVICReloadsADrainedHostAndUncordonsIt(t *testing.T) {
	h, host := avicHarness(t, KataAVICOn, "N")
	if h.reconcileAVIC(t) == 0 || !h.liveNode().Spec.Unschedulable {
		t.Fatal("a host on avic=N was not cordoned to reload it")
	}
	host.busy = true
	h.reconcileAVIC(t)
	if !h.liveNode().Spec.Unschedulable || host.reloads != 0 {
		t.Fatal("a host whose VMs still hold kvm_amd was uncordoned or reloaded")
	}
	host.busy = false
	if h.reconcileAVIC(t) != 0 {
		t.Fatal("rechecking after the reload finished")
	}
	node := h.liveNode()
	if node.Spec.Unschedulable || node.Annotations[kataAVICDrainingAnnotation] != "" {
		t.Fatalf("reloaded host still cordoned or holding its slot: %v", node.Annotations)
	}
	if node.Annotations[kataAVICAnnotation] != "Y@boot-1" || host.reloads != 1 {
		t.Fatalf("record = %q, reloads = %d", node.Annotations[kataAVICAnnotation], host.reloads)
	}
	reads := host.reads
	h.reconcileAVIC(t)
	if host.reads != reads {
		t.Fatal("a converged host is read again on the same boot")
	}
}

func TestKataAVICLeavesAConvergedHostInService(t *testing.T) {
	h, host := avicHarness(t, KataAVICOn, "Y")
	h.reconcileAVIC(t)
	if h.liveNode().Spec.Unschedulable || host.reloads != 0 {
		t.Fatal("a host already on avic=Y was cordoned or reloaded")
	}
	// A reboot starts a new boot, which is read again.
	node := h.liveNode()
	node.Status.NodeInfo.BootID = "boot-2"
	if err := h.client.Status().Update(context.Background(), node); err != nil {
		t.Fatal(err)
	}
	h.reconcileAVIC(t)
	if host.reads != 2 || h.liveNode().Annotations[kataAVICAnnotation] != "Y@boot-2" {
		t.Fatalf("reads = %d, record = %q", host.reads, h.liveNode().Annotations[kataAVICAnnotation])
	}
}

func TestKataAVICWaitsForARolloutSlot(t *testing.T) {
	h, _ := avicHarness(t, KataAVICOn, "N")
	h.r.KataBlockRootfsMaxConverting = 1
	other := &corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: "other", Annotations: map[string]string{kubeletConfigDrainingAnnotation: kataBlockRootfsCordonedByUs}}}
	if err := h.client.Create(context.Background(), other); err != nil {
		t.Fatal(err)
	}
	if h.reconcileAVIC(t) == 0 {
		t.Fatal("a host waiting for a slot is not looked at again soon")
	}
	if h.liveNode().Spec.Unschedulable {
		t.Fatal("cordoned past the rollout's limit")
	}
}

func TestKataAVICPauseGivesTheSlotBack(t *testing.T) {
	h, host := avicHarness(t, KataAVICOn, "N")
	h.reconcileAVIC(t)
	h.r.KataAVIC = ""
	h.reconcileAVIC(t)
	node := h.liveNode()
	if node.Spec.Unschedulable || node.Annotations[kataAVICDrainingAnnotation] != "" || host.reloads != 0 {
		t.Fatal("pausing the rollout left the host cordoned, holding its slot, or reloaded it")
	}
}

func TestKataAVICGivesUpOnAHostThatDoesNotEmpty(t *testing.T) {
	h, host := avicHarness(t, KataAVICOn, "N")
	h.reconcileAVIC(t)
	node := h.liveNode()
	node.Annotations[kataAVICDrainingAnnotation] = kataBlockRootfsCordonedByUs + " " + time.Now().Add(-kataAVICDrainTimeout-time.Minute).UTC().Format(time.RFC3339)
	if err := h.client.Update(context.Background(), node); err != nil {
		t.Fatal(err)
	}
	host.busy = true
	h.reconcileAVIC(t)
	node = h.liveNode()
	if node.Spec.Unschedulable || node.Annotations[kataAVICAnnotation] != "skipped-Y@boot-1" {
		t.Fatalf("timed-out host: unschedulable=%v record=%q", node.Spec.Unschedulable, node.Annotations[kataAVICAnnotation])
	}
	reads := host.reads
	h.reconcileAVIC(t)
	if h.liveNode().Spec.Unschedulable || host.reads != reads {
		t.Fatal("a skipped host is drained again on the same boot")
	}
}

func TestKataAVICKeepsSomeoneElsesCordon(t *testing.T) {
	h, _ := avicHarness(t, KataAVICOn, "N")
	node := h.liveNode()
	node.Spec.Unschedulable = true
	if err := h.client.Update(context.Background(), node); err != nil {
		t.Fatal(err)
	}
	h.reconcileAVIC(t)
	h.reconcileAVIC(t)
	if !h.liveNode().Spec.Unschedulable {
		t.Fatal("uncordoned a host someone else cordoned")
	}
}

func TestKataAVICFailedReloadKeepsTheHostOut(t *testing.T) {
	h, host := avicHarness(t, KataAVICOn, "N")
	h.reconcileAVIC(t)
	host.fail = true
	if _, err := h.r.reconcileKataAVIC(context.Background(), h.machine, h.liveNode()); err == nil {
		t.Fatal("a failed reload reported success")
	}
	node := h.liveNode()
	if !node.Spec.Unschedulable || node.Annotations[kataAVICDrainingAnnotation] == "" {
		t.Fatal("a host whose reload failed went back into service")
	}
}

func TestKataAVICRollsBack(t *testing.T) {
	h, host := avicHarness(t, KataAVICOff, "Y")
	h.reconcileAVIC(t)
	h.reconcileAVIC(t)
	if host.avic != "N" || h.liveNode().Spec.Unschedulable {
		t.Fatalf("avic=%s unschedulable=%v after rolling back", host.avic, h.liveNode().Spec.Unschedulable)
	}
}

// Deploying the rollout must not make every host re-verify KVM, which drops
// its kata-kvm label (and so every runner) for a minute: "on" renders what
// the provider already installs. Rolling back does change it, so a rebooted
// host comes up off.
func TestKataAVICModeAndTheKVMRevision(t *testing.T) {
	node := &corev1.Node{Status: corev1.NodeStatus{NodeInfo: corev1.NodeSystemInfo{BootID: "b"}}}
	if kataKVMRevision(node, nil, KataAVICOn) != kataKVMRevision(node, nil, "") {
		t.Fatal("turning the AVIC rollout on changes the KVM revision")
	}
	if kataKVMRevision(node, nil, KataAVICOff) == kataKVMRevision(node, nil, KataAVICOn) {
		t.Fatal("rolling AVIC back leaves the boot-time option on")
	}
	if !strings.Contains(renderKataKVMRepairScript(linuxCloudInitOptions{KataAVIC: KataAVICOff}), "options kvm_amd avic=0") {
		t.Fatal("off does not write avic=0")
	}
}

func TestKataAVICScriptParses(t *testing.T) {
	for _, reload := range []bool{false, true} {
		for _, user := range []string{"root", "ubuntu"} {
			cmd := exec.Command("/bin/bash", "-n")
			cmd.Stdin = strings.NewReader(renderKataAVICScript(user, "Y", reload))
			if out, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("invalid script: %v: %s", err, out)
			}
		}
	}
}

// A host joins on --kata-avic: the join reloads kvm_amd before the kubelet
// starts, so reconcileKataAVIC has nothing to drain. A module something holds
// is left as it is without failing the join.
func TestKataAVICJoinReloadsKVMBeforeTheKubelet(t *testing.T) {
	join := renderLinuxBootstrapScript(linuxCloudInitOptions{NodeName: "n", KubeconfigYAML: "x\n", K8sMinor: "v1.36", KataRuntime: true, KataAVIC: KataAVICOn})
	step := kataAVICJoinSetup("", true, KataAVICOn)
	at, guard, kubelet := strings.Index(join, step), strings.Index(join, "already joined as"), strings.Index(join, "systemctl enable --now kubelet")
	if at < 0 || at < guard || at > kubelet {
		t.Fatalf("the AVIC step must run after the joined guard (%d) and before the kubelet starts (%d); it is at %d", guard, kubelet, at)
	}
	for _, opts := range []linuxCloudInitOptions{{KataRuntime: true}, {KataAVIC: KataAVICOn}} {
		if kataAVICJoinSetup("", opts.KataRuntime, opts.KataAVIC) != "" {
			t.Fatalf("%+v rendered an AVIC step", opts)
		}
	}

	for _, tc := range []struct {
		name, mode, before string
		busy               bool
		want               string
	}{
		{"off to on", KataAVICOn, "N", false, "Y"},
		{"on to off", KataAVICOff, "Y", false, "N"},
		{"already on", KataAVICOn, "Y", false, "Y"},
		{"held by a VM", KataAVICOn, "N", true, "N"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			params, conf, bin := dir+"/params", dir+"/modprobe.d", dir+"/bin"
			for _, d := range []string{params, conf, bin} {
				if err := os.MkdirAll(d, 0o755); err != nil {
					t.Fatal(err)
				}
			}
			if err := os.WriteFile(params+"/avic", []byte(tc.before+"\n"), 0o644); err != nil {
				t.Fatal(err)
			}
			busy := "0"
			if tc.busy {
				busy = "1"
			}
			// The fake modprobe loads kvm_amd with what the conf file says.
			fake := "#!/bin/bash\nif [ \"$1\" = -r ]; then [ " + busy + " = 0 ] && echo unloaded > " + dir + "/state; exit " + busy + "; fi\n" +
				"[ \"$(cat " + dir + "/state)\" = unloaded ] || exit 1\n" +
				"case \"$(cat " + conf + "/tuist-kvm-amd.conf)\" in *avic=1) echo Y ;; *) echo N ;; esac > " + params + "/avic\n"
			if err := os.WriteFile(bin+"/modprobe", []byte(fake), 0o755); err != nil {
				t.Fatal(err)
			}
			script := strings.NewReplacer("/sys/module/kvm_amd/parameters", params, "/etc/modprobe.d", conf).Replace(kataAVICJoinSetup("", true, tc.mode))
			cmd := exec.Command("/bin/bash", "-c", "set -euo pipefail\n"+script)
			cmd.Env = append(os.Environ(), "PATH="+bin+":"+os.Getenv("PATH"))
			if out, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("join step failed: %v: %s", err, out)
			}
			got, _ := os.ReadFile(params + "/avic")
			if strings.TrimSpace(string(got)) != tc.want {
				t.Fatalf("avic = %q, want %q", strings.TrimSpace(string(got)), tc.want)
			}
		})
	}
}
