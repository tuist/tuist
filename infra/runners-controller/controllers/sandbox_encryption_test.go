package controllers

import (
	"context"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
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
