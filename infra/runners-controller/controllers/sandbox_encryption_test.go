package controllers

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
)

const encryptionTestLabel = "tuist.dev/sandbox-data-encryption"

type fakeDrainServer struct {
	drains map[string]SandboxEncryptionDrain
	calls  []string
}

func (f *fakeDrainServer) EncryptionDrain(_ context.Context, node string) (*SandboxEncryptionDrain, error) {
	f.calls = append(f.calls, node)
	d, ok := f.drains[node]
	if !ok {
		d = SandboxEncryptionDrain{ArchiveTier: true, Connected: true, Empty: true}
	}
	return &d, nil
}

func encryptionNode(name string) *corev1.Node {
	return &corev1.Node{
		ObjectMeta: metav1.ObjectMeta{Name: name, Labels: map[string]string{}},
		Status:     corev1.NodeStatus{Conditions: []corev1.NodeCondition{{Type: corev1.NodeReady, Status: corev1.ConditionTrue}}},
	}
}

func readyPod(name, node, component string, labels map[string]string, created time.Time) *corev1.Pod {
	l := map[string]string{"app.kubernetes.io/component": component}
	for k, v := range labels {
		l[k] = v
	}
	return &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "tuist-sandboxes", Labels: l,
			UID: types.UID(name), CreationTimestamp: metav1.NewTime(created)},
		Spec:   corev1.PodSpec{NodeName: node},
		Status: corev1.PodStatus{Conditions: []corev1.PodCondition{{Type: corev1.PodReady, Status: corev1.ConditionTrue}}},
	}
}

func daemonPod(name, node string, created time.Time) *corev1.Pod {
	return readyPod(name, node, "sandboxd", map[string]string{sandboxdLabel: "true"}, created)
}

func newRollout(t *testing.T, server *fakeDrainServer, now *time.Time, objs ...client.Object) (*SandboxEncryptionRollout, client.Client) {
	t.Helper()
	c := fake.NewClientBuilder().WithScheme(mustScheme(t)).WithObjects(objs...).Build()
	return &SandboxEncryptionRollout{
		Client: c, Reader: c, Server: server, SandboxesNamespace: "tuist-sandboxes",
		NodeLabel: encryptionTestLabel, DrainTimeout: time.Hour, StepTimeout: 15 * time.Minute,
		Settle: 10 * time.Minute, Now: func() time.Time { return *now },
	}, c
}

func getNode(t *testing.T, c client.Client, name string) *corev1.Node {
	t.Helper()
	var n corev1.Node
	if err := c.Get(context.Background(), types.NamespacedName{Name: name}, &n); err != nil {
		t.Fatal(err)
	}
	return &n
}

func step(t *testing.T, r *SandboxEncryptionRollout) {
	t.Helper()
	if err := r.Step(context.Background()); err != nil {
		t.Fatal(err)
	}
}

// One node goes through every phase, the other is untouched until the first
// is done and the settle time passed; the next node then starts.
func TestSandboxEncryptionRollout_EncryptsOneNodeAtATime(t *testing.T) {
	ctx := context.Background()
	now := time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)
	start := now.Add(-time.Hour)
	// b holds more, so a is picked first.
	server := &fakeDrainServer{drains: map[string]SandboxEncryptionDrain{
		"a": {ArchiveTier: true, Connected: true, Blocking: []string{"sandbox y paused"}},
		"b": {ArchiveTier: true, Connected: true, Blocking: []string{"one", "two"}},
	}}
	r, c := newRollout(t, server, &now,
		encryptionNode("a"), encryptionNode("b"),
		daemonPod("sandboxd-a", "a", start), daemonPod("sandboxd-b", "b", start),
		readyPod("template-a", "a", sandboxTemplateComponent, nil, start))

	step(t, r)
	a := getNode(t, c, "a")
	if a.Annotations[sandboxEncryptionPhaseAnnotation] != phaseDraining || !hasSandboxMaintenance(a) {
		t.Fatalf("a should be draining under maintenance, got %v", a.Annotations)
	}
	if getNode(t, c, "b").Annotations[sandboxEncryptionPhaseAnnotation] != "" {
		t.Fatal("b must wait while a rolls")
	}

	// Still holding a sandbox: nothing moves, the daemon is not touched.
	now = now.Add(time.Minute)
	step(t, r)
	if getNode(t, c, "a").Labels[encryptionTestLabel] == "true" {
		t.Fatal("a must not be opted in before it is empty")
	}

	server.drains["a"] = SandboxEncryptionDrain{ArchiveTier: true, Connected: true, Empty: true}
	now = now.Add(time.Minute)
	step(t, r)
	a = getNode(t, c, "a")
	if a.Labels[encryptionTestLabel] != "true" || a.Annotations[sandboxEncryptionPhaseAnnotation] != phaseEncrypting {
		t.Fatalf("a should be labeled and encrypting, got %v %v", a.Labels, a.Annotations)
	}
	if !a.Spec.Unschedulable || a.Annotations[sandboxEncryptionCordonedAnnotation] != "true" {
		t.Fatal("a should be cordoned before its daemon is restarted, so CI cannot take its room")
	}
	var p corev1.Pod
	if err := c.Get(ctx, types.NamespacedName{Namespace: "tuist-sandboxes", Name: "sandboxd-a"}, &p); err == nil {
		t.Fatal("a's daemon Pod should have been deleted")
	}
	if err := c.Get(ctx, types.NamespacedName{Namespace: "tuist-sandboxes", Name: "sandboxd-b"}, &p); err != nil {
		t.Fatal("b's daemon Pod must stay")
	}

	// The DaemonSet recreates the Pod. Its data-key init container is still
	// clearing the plaintext directory: the installer must not restart yet,
	// or it would seed that directory again.
	now = now.Add(time.Minute)
	daemon := daemonPod("sandboxd-a2", "a", now)
	daemon.Status.Conditions = nil
	daemon.Status.InitContainerStatuses = []corev1.ContainerStatus{{Name: dataKeyContainer,
		State: corev1.ContainerState{Running: &corev1.ContainerStateRunning{}}}}
	if err := c.Create(ctx, daemon); err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	step(t, r)
	if err := c.Get(ctx, types.NamespacedName{Namespace: "tuist-sandboxes", Name: "template-a"}, &p); err != nil {
		t.Fatal("a's template Pod must stay until the volume is mounted")
	}

	// The volume is mounted, but the daemon exits without a template: the
	// installer that seeded the plaintext directory restarts, and a new
	// one started after the mount stays.
	mounted := now
	daemon.Status.InitContainerStatuses[0].State = corev1.ContainerState{Terminated: &corev1.ContainerStateTerminated{
		ExitCode: 0, FinishedAt: metav1.NewTime(mounted)}}
	if err := c.Status().Update(ctx, daemon); err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	step(t, r)
	if err := c.Get(ctx, types.NamespacedName{Namespace: "tuist-sandboxes", Name: "template-a"}, &p); err == nil {
		t.Fatal("a's template Pod should have been deleted once the volume was mounted, before the daemon is Ready")
	}
	if got := getNode(t, c, "a").Annotations[sandboxEncryptionPhaseAnnotation]; got != phaseEncrypting {
		t.Fatalf("a must stay encrypting until its daemon is Ready, got %q", got)
	}
	if err := c.Create(ctx, readyPod("template-a2", "a", sandboxTemplateComponent, nil, now)); err != nil {
		t.Fatal(err)
	}

	// Seeded: the daemon is Ready.
	if err := c.Get(ctx, types.NamespacedName{Namespace: "tuist-sandboxes", Name: "sandboxd-a2"}, daemon); err != nil {
		t.Fatal(err)
	}
	daemon.Status.Conditions = []corev1.PodCondition{{Type: corev1.PodReady, Status: corev1.ConditionTrue}}
	if err := c.Status().Update(ctx, daemon); err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	step(t, r)
	if got := getNode(t, c, "a").Annotations[sandboxEncryptionPhaseAnnotation]; got != phaseVerifying {
		t.Fatalf("a should be verifying, got %q", got)
	}
	if err := c.Get(ctx, types.NamespacedName{Namespace: "tuist-sandboxes", Name: "template-a2"}, &p); err != nil {
		t.Fatal("the template Pod started after the mount must stay")
	}
	if !getNode(t, c, "a").Spec.Unschedulable {
		t.Fatal("a must stay cordoned while verifying")
	}

	// Not done until the node reconnects with a ready template.
	now = now.Add(time.Minute)
	step(t, r)
	if getNode(t, c, "a").Annotations[sandboxEncryptionPhaseAnnotation] != phaseVerifying {
		t.Fatal("a must stay verifying until its template is ready")
	}
	server.drains["a"] = SandboxEncryptionDrain{ArchiveTier: true, Connected: true, Empty: true, TemplateReady: true}
	step(t, r)
	a = getNode(t, c, "a")
	if a.Annotations[sandboxEncryptionPhaseAnnotation] != phaseDone || hasSandboxMaintenance(a) {
		t.Fatalf("a should be done and back in service, got %v", a.Annotations)
	}
	step(t, r)
	if a = getNode(t, c, "a"); a.Spec.Unschedulable || a.Annotations[sandboxEncryptionCordonedAnnotation] != "" {
		t.Fatalf("a's cordon should be lifted once it is done, got %v", a.Annotations)
	}

	// Settle: b waits ten minutes after a finished.
	now = now.Add(5 * time.Minute)
	step(t, r)
	if getNode(t, c, "b").Annotations[sandboxEncryptionPhaseAnnotation] != "" {
		t.Fatal("b must wait out the settle time")
	}
	now = now.Add(6 * time.Minute)
	step(t, r)
	if getNode(t, c, "b").Annotations[sandboxEncryptionPhaseAnnotation] != phaseDraining {
		t.Fatal("b should start after the settle time")
	}
}

// A drain that never empties fails the node, keeps it under maintenance and
// stops every later node; an errored row counts as blocking.
func TestSandboxEncryptionRollout_StopsOnATimedOutDrain(t *testing.T) {
	now := time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)
	server := &fakeDrainServer{drains: map[string]SandboxEncryptionDrain{
		"a": {ArchiveTier: true, Connected: true, Blocking: []string{"sandbox z error"}},
		"b": {ArchiveTier: true, Connected: true, Blocking: []string{"one", "two"}},
	}}
	r, c := newRollout(t, server, &now, encryptionNode("a"), encryptionNode("b"),
		daemonPod("sandboxd-a", "a", now.Add(-time.Hour)), daemonPod("sandboxd-b", "b", now.Add(-time.Hour)))

	step(t, r)
	now = now.Add(2 * time.Hour)
	step(t, r)
	a := getNode(t, c, "a")
	if a.Annotations[sandboxEncryptionPhaseAnnotation] != phaseFailed || !hasSandboxMaintenance(a) || a.Labels[encryptionTestLabel] == "true" {
		t.Fatalf("a should have failed without being opted in, got %v %v", a.Annotations, a.Labels)
	}
	for i := 0; i < 3; i++ {
		now = now.Add(time.Hour)
		step(t, r)
	}
	if getNode(t, c, "b").Annotations[sandboxEncryptionPhaseAnnotation] != "" {
		t.Fatal("a failed node must stop the rollout")
	}
}

// Nothing starts without the archive tier, or when it would leave no other
// healthy sandbox node.
func TestSandboxEncryptionRollout_RefusesToStartUnsafely(t *testing.T) {
	now := time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)
	cordoned := encryptionNode("b")
	cordoned.Spec.Unschedulable = true
	r, c := newRollout(t, &fakeDrainServer{}, &now, encryptionNode("a"), cordoned,
		daemonPod("sandboxd-a", "a", now), daemonPod("sandboxd-b", "b", now))
	step(t, r)
	if getNode(t, c, "a").Annotations[sandboxEncryptionPhaseAnnotation] != "" {
		t.Fatal("must not take the only healthy sandbox node")
	}

	server := &fakeDrainServer{drains: map[string]SandboxEncryptionDrain{"a": {ArchiveTier: false}, "b": {ArchiveTier: false}}}
	r, c = newRollout(t, server, &now, encryptionNode("a"), encryptionNode("b"),
		daemonPod("sandboxd-a", "a", now), daemonPod("sandboxd-b", "b", now))
	step(t, r)
	if getNode(t, c, "a").Annotations[sandboxEncryptionPhaseAnnotation] != "" || getNode(t, c, "b").Annotations[sandboxEncryptionPhaseAnnotation] != "" {
		t.Fatal("must not start while paused sandboxes cannot be archived")
	}
}

// Maintenance reclaims the agent daemon's grant only: CI keeps the node
// schedulable and the remote execution worker keeps its grant.
func TestPlanSandboxAllocation_MaintenanceReclaimsAgentDaemonOnly(t *testing.T) {
	node := encryptionNode("a")
	node.Annotations = map[string]string{sandboxEncryptionMaintenance: "true"}
	node.Status.Allocatable = corev1.ResourceList{
		corev1.ResourceMemory: resource.MustParse("100Gi"),
		corev1.ResourceCPU:    resource.MustParse("32"),
	}
	fleet := &fleetAllocation{}
	agent := planSandboxAllocation(node, sandboxDaemon{name: "sandboxd-a", node: "a"}, nil, fleet)
	worker := planSandboxAllocation(node, sandboxDaemon{name: "re-a", node: "a", execution: true}, nil, fleet)
	if !agent.Reclaim {
		t.Fatal("the agent daemon's grant should ask for a reclaim")
	}
	if worker.Reclaim {
		t.Fatal("the remote execution worker must keep its grant")
	}
	if node.Spec.Unschedulable {
		t.Fatal("maintenance must not cordon the node")
	}
}

// A large-shape host reclaims agent sandboxes like maintenance does, and
// leaves a remote execution worker's grant alone.
func TestPlanSandboxAllocation_LargeShapeHostReclaimsAgentDaemonOnly(t *testing.T) {
	node := encryptionNode("a")
	node.Labels[podtemplate.LargeShapeHostLabel] = "true"
	node.Status.Allocatable = corev1.ResourceList{
		corev1.ResourceMemory: resource.MustParse("100Gi"),
		corev1.ResourceCPU:    resource.MustParse("32"),
	}
	fleet := &fleetAllocation{}
	if !planSandboxAllocation(node, sandboxDaemon{name: "sandboxd-a", node: "a"}, nil, fleet).Reclaim {
		t.Fatal("the agent daemon on a large-shape host should be reclaimed")
	}
	if planSandboxAllocation(node, sandboxDaemon{name: "re-a", node: "a", execution: true}, nil, fleet).Reclaim {
		t.Fatal("the remote execution worker must keep its grant")
	}
	delete(node.Labels, podtemplate.LargeShapeHostLabel)
	if planSandboxAllocation(node, sandboxDaemon{name: "sandboxd-a", node: "a"}, nil, fleet).Reclaim {
		t.Fatal("an unlabelled host keeps its agent sandboxes")
	}
}

// A draining node whose daemon a DaemonSet rollout replaced is cordoned until
// the new daemon is Ready, so a queued CI runner cannot take its room; a
// cordon the rollout did not set is never lifted.
func TestSandboxEncryptionRollout_HoldsRoomForAReplacedDaemon(t *testing.T) {
	ctx := context.Background()
	now := time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)
	server := &fakeDrainServer{drains: map[string]SandboxEncryptionDrain{
		"a": {ArchiveTier: true, Connected: true, Blocking: []string{"sandbox y paused"}},
		"b": {ArchiveTier: true, Connected: true, Blocking: []string{"one", "two"}},
	}}
	r, c := newRollout(t, server, &now, encryptionNode("a"), encryptionNode("b"),
		daemonPod("sandboxd-a", "a", now.Add(-time.Hour)), daemonPod("sandboxd-b", "b", now.Add(-time.Hour)))

	step(t, r)
	if getNode(t, c, "a").Spec.Unschedulable {
		t.Fatal("draining with a Ready daemon must leave CI on the node")
	}

	if err := c.Delete(ctx, daemonPod("sandboxd-a", "a", now)); err != nil {
		t.Fatal(err)
	}
	server.drains["a"] = SandboxEncryptionDrain{ArchiveTier: true, Blocking: []string{"node not connected"}}
	now = now.Add(time.Minute)
	step(t, r)
	a := getNode(t, c, "a")
	if !a.Spec.Unschedulable || a.Annotations[sandboxEncryptionCordonedAnnotation] != "true" {
		t.Fatalf("a should be cordoned while its daemon is away, got %v", a.Annotations)
	}

	// The replacement is bound but not Ready yet: still held.
	pending := daemonPod("sandboxd-a2", "a", now)
	pending.Status.Conditions = nil
	if err := c.Create(ctx, pending); err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	step(t, r)
	if !getNode(t, c, "a").Spec.Unschedulable {
		t.Fatal("a must stay cordoned until its new daemon is Ready")
	}

	pending.Status.Conditions = []corev1.PodCondition{{Type: corev1.PodReady, Status: corev1.ConditionTrue}}
	if err := c.Status().Update(ctx, pending); err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	step(t, r)
	if a = getNode(t, c, "a"); a.Spec.Unschedulable || a.Annotations[sandboxEncryptionCordonedAnnotation] != "" {
		t.Fatalf("a should be uncordoned once its daemon is back, got %v", a.Annotations)
	}
	if a.Annotations[sandboxEncryptionPhaseAnnotation] != phaseDraining || a.Labels[encryptionTestLabel] == "true" {
		t.Fatal("holding room must not move the rollout on")
	}

	// A person cordons the node: the rollout neither marks nor lifts it.
	a.Spec.Unschedulable = true
	if err := c.Update(ctx, a); err != nil {
		t.Fatal(err)
	}
	if err := c.Delete(ctx, pending); err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	step(t, r)
	if err := c.Create(ctx, daemonPod("sandboxd-a3", "a", now)); err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	step(t, r)
	if a = getNode(t, c, "a"); !a.Spec.Unschedulable || a.Annotations[sandboxEncryptionCordonedAnnotation] != "" {
		t.Fatalf("a person's cordon must stay and stay unmarked, got %v", a.Annotations)
	}
}

const macOSStoreTestLabel = "sandboxes.tuist.dev/macos-store"

func darwinNode(name string) *corev1.Node {
	n := encryptionNode(name)
	n.Labels[corev1.LabelOSStable] = "darwin"
	return n
}

func controlPod(name, node string, created time.Time) *corev1.Pod {
	return readyPod(name, node, "macos-sandbox-control", map[string]string{macosSandboxRole: "control"}, created)
}

// A macOS host converts in place: it drains under maintenance without a
// cordon, gets the store label, has its warm sandbox Pods deleted, and is done
// once tart-kubelet advertises the encrypted store. Its control Pod and CI
// are never touched, and Linux nodes still use their own label.
func TestSandboxEncryptionRollout_ConvertsAMacOSHostInPlace(t *testing.T) {
	ctx := context.Background()
	now := time.Date(2026, 12, 8, 12, 0, 0, 0, time.UTC)
	start := now.Add(-time.Hour)
	server := &fakeDrainServer{drains: map[string]SandboxEncryptionDrain{
		"mac-a": {ArchiveTier: true, Connected: true, Blocking: []string{"sandbox x paused"}},
		"mac-b": {ArchiveTier: true, Connected: true, Blocking: []string{"one", "two"}},
	}}
	warm := readyPod("warm-a", "mac-a", "runner", map[string]string{"tuist.dev/macos-sandbox-warm": "true"}, start)
	warm.Namespace = "tuist-runners"
	ci := readyPod("ci-a", "mac-a", "runner", nil, start)
	ci.Namespace = "tuist-runners"
	r, c := newRollout(t, server, &now, darwinNode("mac-a"), darwinNode("mac-b"),
		controlPod("control-a", "mac-a", start), controlPod("control-b", "mac-b", start), warm, ci)
	r.MacOSStoreLabel = macOSStoreTestLabel

	step(t, r)
	a := getNode(t, c, "mac-a")
	if a.Annotations[sandboxEncryptionPhaseAnnotation] != phaseDraining || !hasSandboxMaintenance(a) || a.Spec.Unschedulable {
		t.Fatalf("mac-a should drain under maintenance without a cordon: %v unschedulable=%v", a.Annotations, a.Spec.Unschedulable)
	}

	server.drains["mac-a"] = SandboxEncryptionDrain{ArchiveTier: true, Connected: true, Empty: true}
	now = now.Add(time.Minute)
	step(t, r)
	a = getNode(t, c, "mac-a")
	if a.Labels[macOSStoreTestLabel] != "encrypted" || a.Labels[encryptionTestLabel] != "" || a.Spec.Unschedulable {
		t.Fatalf("mac-a should carry only the macOS store label, uncordoned: %v", a.Labels)
	}

	now = now.Add(time.Minute)
	step(t, r)
	var pod corev1.Pod
	if err := c.Get(ctx, types.NamespacedName{Namespace: "tuist-runners", Name: "warm-a"}, &pod); err == nil {
		t.Fatal("the warm sandbox Pod should be deleted so the host can convert")
	}
	for _, name := range []types.NamespacedName{{Namespace: "tuist-runners", Name: "ci-a"}, {Namespace: "tuist-sandboxes", Name: "control-a"}} {
		if err := c.Get(ctx, name, &pod); err != nil {
			t.Fatalf("%s must be left alone: %v", name.Name, err)
		}
	}
	if getNode(t, c, "mac-a").Annotations[sandboxEncryptionPhaseAnnotation] != phaseEncrypting {
		t.Fatal("mac-a must wait for tart-kubelet to convert")
	}

	a = getNode(t, c, "mac-a")
	a.Labels[macOSStoreEncryptedLabel] = "true"
	if err := c.Update(ctx, a); err != nil {
		t.Fatal(err)
	}
	server.drains["mac-a"] = SandboxEncryptionDrain{ArchiveTier: true, Connected: true, TemplateReady: true, Empty: true}
	now = now.Add(time.Minute)
	step(t, r)
	now = now.Add(time.Minute)
	step(t, r)
	a = getNode(t, c, "mac-a")
	if a.Annotations[sandboxEncryptionPhaseAnnotation] != phaseDone || hasSandboxMaintenance(a) {
		t.Fatalf("mac-a should be done and out of maintenance: %v", a.Annotations)
	}
}

// Without the macOS label the rollout leaves macOS hosts alone, and a single
// macOS host is not drained even when the Linux fleet has room.
func TestSandboxEncryptionRollout_MacOSNeedsItsLabelAndAnotherHost(t *testing.T) {
	now := time.Date(2026, 12, 8, 12, 0, 0, 0, time.UTC)
	start := now.Add(-time.Hour)
	objs := []client.Object{darwinNode("mac-a"), darwinNode("mac-b"), controlPod("control-a", "mac-a", start), controlPod("control-b", "mac-b", start)}
	r, c := newRollout(t, &fakeDrainServer{}, &now, objs...)
	step(t, r)
	for _, n := range []string{"mac-a", "mac-b"} {
		if getNode(t, c, n).Annotations[sandboxEncryptionPhaseAnnotation] != "" {
			t.Fatalf("%s was started without the macOS label", n)
		}
	}

	lone := []client.Object{darwinNode("mac-a"), controlPod("control-a", "mac-a", start),
		encryptionNode("x"), encryptionNode("y"), daemonPod("sandboxd-x", "x", start), daemonPod("sandboxd-y", "y", start)}
	x := lone[2].(*corev1.Node)
	x.Labels[encryptionTestLabel] = "true"
	y := lone[3].(*corev1.Node)
	y.Labels[encryptionTestLabel] = "true"
	r, c = newRollout(t, &fakeDrainServer{}, &now, lone...)
	r.MacOSStoreLabel = macOSStoreTestLabel
	step(t, r)
	if getNode(t, c, "mac-a").Annotations[sandboxEncryptionPhaseAnnotation] != "" {
		t.Fatal("the only macOS host was drained")
	}
}

// A macOS host in sandbox maintenance gets a denied grant, so the server
// places nothing there and moves its paused sandboxes off.
func TestMacosGrantDeniedUnderSandboxMaintenance(t *testing.T) {
	node := linuxNodeWithResources("mac", "", 16, 48*1024)
	node.Labels = map[string]string{macosFleetLabel: "rack", corev1.LabelOSStable: macosNodeOSDarwin}
	control := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: "control", Namespace: "tuist-sandboxes"}, Spec: corev1.PodSpec{NodeName: "mac"}}
	fleet := &fleetAllocation{members: map[string]fleetMember{}}
	allowed := func() bool {
		var grant struct {
			Allow bool `json:"allow"`
		}
		if err := json.Unmarshal([]byte(macosGrant(node, control, nil, fleet, time.Now())), &grant); err != nil {
			t.Fatal(err)
		}
		return grant.Allow
	}
	if !allowed() {
		t.Fatal("a healthy host should be allowed")
	}
	node.Annotations = map[string]string{sandboxEncryptionMaintenance: "true"}
	if allowed() {
		t.Fatal("a host in sandbox maintenance must be denied")
	}
}
