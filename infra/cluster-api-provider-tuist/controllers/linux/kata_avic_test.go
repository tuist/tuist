package linux

import (
	"context"
	"errors"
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
