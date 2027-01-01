package macos

import (
	"context"
	"testing"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
	bootstrap "github.com/tuist/tuist/infra/macos-host-bootstrap"
)

// leaseResetFixture is a Ready host whose RackHost asks for a lease reset.
func leaseResetFixture(t *testing.T, objs ...runtime.Object) *osUpdateFixture {
	t.Helper()
	machine := updatingMachine("", func(m *infrav1.RackAppleSiliconMachine) { m.Annotations = nil })
	f := newOSUpdateFixture(t, machine, objs...)
	host := getHost(t, f.r, "mini-01")
	base := host.DeepCopy()
	host.Annotations = map[string]string{DHCPLeasesResetAnnotation: "duplicate 192.168.64.3"}
	if err := f.r.Patch(context.Background(), host, client.MergeFrom(base)); err != nil {
		t.Fatal(err)
	}
	f.oc.host = host
	f.host.leaseReset = bootstrap.DHCPLeaseReset{
		State: bootstrap.DHCPLeasesReset, Backup: "/var/db/dhcpd_leases.tuist-20270101T190000Z", Detail: "254 entries, 1 duplicated",
	}
	return f
}

func (f *osUpdateFixture) resetLeases() {
	f.t.Helper()
	if _, err := f.r.reconcileDHCPLeasesReset(context.Background(), f.oc); err != nil {
		f.t.Fatalf("reconcileDHCPLeasesReset: %v", err)
	}
}

func (f *osUpdateFixture) leaseResetRequested() bool {
	_, ok := getHost(f.t, f.r, "mini-01").Annotations[DHCPLeasesResetAnnotation]
	return ok
}

func TestDHCPLeasesResetWaitsForRunnerPodsThenClearsAndUncordons(t *testing.T) {
	pod := runnerPod("runner-1", corev1.PodRunning)
	f := leaseResetFixture(t, updatingNode(), pod)

	f.resetLeases()
	if !f.cordoned() {
		t.Fatal("the Node is not cordoned while the reset waits")
	}
	if f.host.leaseResets != 0 {
		t.Fatal("the list was cleared while a runner Pod was active")
	}

	if err := f.r.Delete(context.Background(), pod); err != nil {
		t.Fatal(err)
	}
	f.resetLeases()
	if f.host.leaseResets != 1 {
		t.Fatalf("lease resets = %d, want 1", f.host.leaseResets)
	}
	if f.cordoned() {
		t.Fatal("the Node stayed cordoned after a reset that worked")
	}
	if f.leaseResetRequested() {
		t.Fatal("the annotation is still on the RackHost")
	}
	if n := eventsWith(drainEvents(f.r.Recorder), "DHCPLeasesReset"); n != 1 {
		t.Fatalf("DHCPLeasesReset events = %d, want 1", n)
	}
}

func TestDHCPLeasesResetKeepsWaitingWhileAVMRuns(t *testing.T) {
	f := leaseResetFixture(t, updatingNode())
	f.host.leaseReset = bootstrap.DHCPLeaseReset{State: bootstrap.DHCPLeasesVMsRunning, Detail: "tuist-sandbox-1"}

	f.resetLeases()
	if !f.cordoned() || !f.leaseResetRequested() {
		t.Fatal("a reset held by a running VM must keep its cordon and its request")
	}
}

func TestDHCPLeasesResetThatFailsLeavesTheNodeCordoned(t *testing.T) {
	f := leaseResetFixture(t, updatingNode())
	f.host.leaseReset = bootstrap.DHCPLeaseReset{State: bootstrap.DHCPLeasesRewritten, Backup: "/var/db/dhcpd_leases.tuist-x", Detail: "bootpd wrote 3 entries back"}

	f.resetLeases()
	if !f.cordoned() {
		t.Fatal("the Node was uncordoned after a failed reset")
	}
	if f.leaseResetRequested() {
		t.Fatal("a failed reset keeps retrying instead of waiting for a person")
	}
}

func TestDHCPLeasesResetKeepsACordonItDidNotPlace(t *testing.T) {
	f := leaseResetFixture(t, updatingNode(func(n *corev1.Node) { n.Spec.Unschedulable = true }))

	f.resetLeases()
	if f.host.leaseResets != 1 {
		t.Fatalf("lease resets = %d, want 1", f.host.leaseResets)
	}
	if !f.cordoned() {
		t.Fatal("the reset lifted a cordon someone else placed")
	}
}

func TestDHCPLeasesResetWaitsForAnOSUpdate(t *testing.T) {
	f := leaseResetFixture(t, updatingNode())
	f.oc.machine.Status.OSUpdate = &infrav1.OSUpdateStatus{Phase: OSUpdatePhaseInstalling}

	f.resetLeases()
	if f.host.dials != 0 || f.cordoned() {
		t.Fatal("the reset touched a host an update owns")
	}
}
