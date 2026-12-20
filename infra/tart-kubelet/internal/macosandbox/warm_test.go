package macosandbox

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
)

const warmTestImage = "ghcr.io/tuist/tuist-runner@sha256:warm"

func warmHarness(t *testing.T) (*Service, *Manager, *fakeRuntime, *KubeCapacity) {
	t.Helper()
	k, node, _ := capacityFixture()
	runtime := &fakeRuntime{states: map[string]string{}, memory: map[string]string{}}
	m := &Manager{Root: t.TempDir(), NodeUID: string(node.UID), Templates: NewTemplates(map[string]string{"macos": warmTestImage}), RuntimePath: "/runtime/pinned", ToolsPath: "/tools/pinned", Runtime: runtime, Capacity: k}
	if err := m.Load(context.Background()); err != nil {
		t.Fatal(err)
	}
	return &Service{Kube: k.Kube, Node: node.Name, manager: m, capacity: k, ready: true}, m, runtime, k
}

func warmPod(t *testing.T, s *Service, image, memory string) *corev1.Pod {
	t.Helper()
	resources := corev1.ResourceList{corev1.ResourceCPU: resource.MustParse("8"), corev1.ResourceMemory: resource.MustParse(memory)}
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Name: "warm-" + uuid.NewString()[:8], Namespace: "tuist-runners", Labels: map[string]string{WarmLabel: "true"}},
		Spec:       corev1.PodSpec{NodeName: s.Node, Containers: []corev1.Container{{Name: "runner", Image: image, Resources: corev1.ResourceRequirements{Requests: resources, Limits: resources}}}},
		Status:     corev1.PodStatus{Phase: corev1.PodPending},
	}
	pod.UID = types.UID("uid-" + pod.Name)
	created, err := s.Kube.CoreV1().Pods(pod.Namespace).Create(context.Background(), pod, metav1.CreateOptions{})
	if err != nil {
		t.Fatal(err)
	}
	return created
}

// waitWarmPhase ticks the warm loop until the Pod reaches phase.
func waitWarmPhase(t *testing.T, s *Service, pod *corev1.Pod, phase corev1.PodPhase) *corev1.Pod {
	t.Helper()
	ctx := context.Background()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		_ = s.warmTick(ctx, ctx)
		current, err := s.Kube.CoreV1().Pods(pod.Namespace).Get(ctx, pod.Name, metav1.GetOptions{})
		if err == nil && current.Status.Phase == phase {
			return current
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("warm Pod never reached %s", phase)
	return nil
}

func warmArgs(memoryMB int) protocol.CreateArgs {
	return protocol.CreateArgs{SandboxID: uuid.NewString(), VCPUs: 8, MemoryMB: memoryMB, WorkspaceGB: warmWorkspaceGB, Template: "macos", TemplateTag: warmTestImage}
}

func TestWarmPodBootsAsWarmCapacityAndCreateClaimsIt(t *testing.T) {
	s, m, runtime, k := warmHarness(t)
	ctx := context.Background()
	pod := waitWarmPhase(t, s, warmPod(t, s, warmTestImage, "8Gi"), corev1.PodRunning)
	if len(pod.Finalizers) != 1 || pod.Finalizers[0] != WarmFinalizer {
		t.Fatalf("a booted warm Pod must hold the VM with its finalizer: %v", pod.Finalizers)
	}
	cs := pod.Status.ContainerStatuses
	if len(cs) != 1 || cs[0].State.Running == nil || cs[0].State.Running.StartedAt.IsZero() {
		t.Fatalf("warm capacity needs a running container status with its warm start: %+v", cs)
	}

	a := warmArgs(8192)
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	if runtime.creates != 0 {
		t.Fatal("a matching warm VM was available but the sandbox cold-booted")
	}
	if runtime.claimedVolumeGB != warmWorkspaceGB {
		t.Fatalf("the claim did not receive the warm VM's workspace volume: %d", runtime.claimedVolumeGB)
	}
	if got := m.records[a.SandboxID].VM; got != warmVMPrefix+string(pod.UID) {
		t.Fatalf("claimed record runs on %q", got)
	}
	if !m.onWarmVM(a.SandboxID) {
		t.Fatal("create did not report the warm VM")
	}
	if _, err := k.Kube.CoreV1().Pods(Namespace).Get(ctx, reservationName(a.SandboxID, "mac-1"), metav1.GetOptions{}); err != nil {
		t.Fatalf("the sandbox's execution reservation is missing: %v", err)
	}
	if _, err := k.Kube.CoreV1().Pods(pod.Namespace).Get(ctx, pod.Name, metav1.GetOptions{}); !apierrors.IsNotFound(err) {
		t.Fatalf("the claimed warm Pod still holds a slot: %v", err)
	}
	if len(m.warm) != 0 {
		t.Fatal("a claimed warm VM can be claimed again")
	}
}

func TestCreateColdBootsWhenNoWarmVMMatches(t *testing.T) {
	s, m, runtime, _ := warmHarness(t)
	waitWarmPhase(t, s, warmPod(t, s, warmTestImage, "8Gi"), corev1.PodRunning)
	a := warmArgs(16384)
	if err := m.Create(context.Background(), a); err != nil {
		t.Fatal(err)
	}
	if runtime.creates != 1 || m.records[a.SandboxID].VM != "" || len(m.warm) != 1 {
		t.Fatalf("a 16 GiB sandbox must cold-boot and leave the 8 GiB warm VM: creates=%d vm=%q warm=%d", runtime.creates, m.records[a.SandboxID].VM, len(m.warm))
	}
}

func TestSnapshotWarmVMServesOnlyCreatesFromItsSnapshot(t *testing.T) {
	s, m, runtime, _ := warmHarness(t)
	ctx := context.Background()
	runtime.snapshots = map[string]protocol.DiskSnapshotInfo{
		"snap-a": {ID: "snap-a", Template: "macos-xcode-27.2", TemplateTag: warmTestImage, WorkspaceGB: 60},
		"snap-b": {ID: "snap-b", Template: "macos-xcode-27.2", TemplateTag: warmTestImage, WorkspaceGB: 60},
	}
	pod := warmPod(t, s, warmTestImage, "8Gi")
	pod.Annotations = map[string]string{WarmSnapshotAnnotation: "snap-a"}
	if _, err := s.Kube.CoreV1().Pods(pod.Namespace).Update(ctx, pod, metav1.UpdateOptions{}); err != nil {
		t.Fatal(err)
	}
	waitWarmPhase(t, s, pod, corev1.PodRunning)

	if got := m.warmShapes("macos"); len(got) != 0 {
		t.Fatalf("a snapshot's warm VM was reported for plain creates: %v", got)
	}
	reported := map[string][]string{}
	for _, snapshot := range m.DiskSnapshots() {
		reported[snapshot.ID] = snapshot.Warm
	}
	if fmt.Sprint(reported["snap-a"]) != "[8x8192]" || len(reported["snap-b"]) != 0 {
		t.Fatalf("warm shapes by snapshot %v", reported)
	}

	fromSnapshot := func(id string) protocol.CreateArgs {
		a := warmArgs(8192)
		a.Template, a.FromDiskSnapshot, a.WorkspaceGB = "macos-xcode-27.2", id, 60
		return a
	}
	m.Gate.Lock()
	for _, a := range []protocol.CreateArgs{warmArgs(8192), fromSnapshot("snap-b")} {
		if w := m.claimWarm(a); w != nil {
			t.Fatalf("a create %+v claimed another snapshot's warm VM", a)
		}
	}
	m.Gate.Unlock()
	a := fromSnapshot("snap-a")
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	if runtime.creates != 0 || m.records[a.SandboxID].VM != warmVMPrefix+string(pod.UID) {
		t.Fatalf("the snapshot's create did not claim its warm VM: creates=%d vm=%q", runtime.creates, m.records[a.SandboxID].VM)
	}
	if runtime.claimedVolumeGB != 60 {
		t.Fatalf("the claim must keep the snapshot's workspace, got %d GiB", runtime.claimedVolumeGB)
	}
}

func TestWarmClaimNeedsTheCIFirstGrant(t *testing.T) {
	s, m, _, k := warmHarness(t)
	ctx := context.Background()
	waitWarmPhase(t, s, warmPod(t, s, warmTestImage, "8Gi"), corev1.PodRunning)
	node, _ := k.Kube.CoreV1().Nodes().Get(ctx, k.Node, metav1.GetOptions{})
	node.Spec.Unschedulable = true
	_, _ = k.Kube.CoreV1().Nodes().Update(ctx, node, metav1.UpdateOptions{})
	if err := m.Create(ctx, warmArgs(8192)); !errors.Is(err, ErrCapacity) {
		t.Fatalf("claim admitted without a grant: %v", err)
	}
	if len(m.warm) != 1 {
		t.Fatal("a refused claim lost the warm VM")
	}
}

func TestDeletedWarmPodDeletesItsVM(t *testing.T) {
	s, m, runtime, _ := warmHarness(t)
	ctx := context.Background()
	pod := waitWarmPhase(t, s, warmPod(t, s, warmTestImage, "8Gi"), corev1.PodRunning)
	now := metav1.Now()
	pod.DeletionTimestamp = &now
	if _, err := s.Kube.CoreV1().Pods(pod.Namespace).Update(ctx, pod, metav1.UpdateOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := s.warmTick(ctx, ctx); err != nil {
		t.Fatal(err)
	}
	// No kubelet confirms a warm Pod's termination: the host completes the
	// deletion, or the Pod keeps its slot until the controller reaps it.
	if _, err := s.Kube.CoreV1().Pods(pod.Namespace).Get(ctx, pod.Name, metav1.GetOptions{}); !apierrors.IsNotFound(err) {
		t.Fatalf("the retired warm Pod still holds its host: %v", err)
	}
	runtime.mu.Lock()
	_, left := runtime.states[warmVMPrefix+string(pod.UID)]
	runtime.mu.Unlock()
	if left || len(m.warm) != 0 {
		t.Fatal("a deleted warm Pod left its VM running")
	}
}

func TestWarmPodForAnotherImageFailsInsteadOfBooting(t *testing.T) {
	s, _, runtime, _ := warmHarness(t)
	pod := waitWarmPhase(t, s, warmPod(t, s, "ghcr.io/tuist/tuist-runner@sha256:other", "8Gi"), corev1.PodFailed)
	if pod.Status.Reason != "WarmVMUnsupported" || runtime.warms != 0 {
		t.Fatalf("reason=%q warms=%d", pod.Status.Reason, runtime.warms)
	}
}

// A claim at the warmed size runs no guest command. Any other size replaces
// the volume, because APFS cannot change a quota.
func TestClaimReusesTheWorkspaceVolumeOnlyAtItsSize(t *testing.T) {
	for _, tc := range []struct {
		name          string
		volume, claim int
		replace       bool
	}{
		{"warmed size", 10, 10, false},
		{"other size", 10, 30, true},
		{"no volume yet", 0, 30, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			binary := filepath.Join(dir, "tart")
			if err := os.WriteFile(binary, []byte("#!/bin/sh\n[ \"$1\" = exec ] && printf '%s\\n---\\n' \"$5\" >> \"$TART_HOME/exec.log\"\nexit 0\n"), 0700); err != nil {
				t.Fatal(err)
			}
			runtime := &TartRuntime{Client: &tart.Client{Binary: binary, HomeDir: dir}}
			r := &Record{VM: "sbw-claim", WorkspaceVolumeGB: tc.volume}
			r.SandboxID, r.WorkspaceGB = uuid.NewString(), tc.claim
			vm := runtime.directory(r)
			if err := os.MkdirAll(vm, 0700); err != nil {
				t.Fatal(err)
			}
			ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
			defer cancel()
			go func() { // The runtime answers its status call.
				for ctx.Err() == nil {
					var request struct{ ID string }
					if data, err := os.ReadFile(filepath.Join(vm, "sandbox-request.json")); err == nil && json.Unmarshal(data, &request) == nil {
						reply, _ := json.Marshal(map[string]any{"id": request.ID, "action": "status", "instance": uuid.NewString(), "pid": 1, "state": "running"})
						_ = os.WriteFile(filepath.Join(vm, "sandbox-reply.json"), reply, 0600)
					}
					time.Sleep(10 * time.Millisecond)
				}
			}()
			if err := runtime.Claim(ctx, r); err != nil {
				t.Fatal(err)
			}
			log, _ := os.ReadFile(filepath.Join(dir, "exec.log"))
			commands := string(log)
			if tc.volume == tc.claim {
				if commands != "" {
					t.Fatalf("a claim at the warmed size ran a guest command:\n%s", commands)
				}
				return
			}
			if strings.Count(commands, "---") != 1 || !strings.Contains(commands, fmt.Sprintf("-quota %dg -mountpoint /Users/runner/work", tc.claim)) {
				t.Fatalf("the claim did not add one %d GB workspace volume:\n%s", tc.claim, commands)
			}
			if strings.Contains(commands, "deleteVolume") != tc.replace {
				t.Fatalf("replace the existing volume = %v, script:\n%s", tc.replace, commands)
			}
			if r.WorkspaceVolumeGB != tc.claim {
				t.Fatalf("the record still lists a %d GB volume", r.WorkspaceVolumeGB)
			}
		})
	}
}

// A claim names the guest after the sandbox and selects the Xcode it asked
// for, passing both as arguments rather than splicing them into the scripts,
// and a sandbox that named neither runs no guest command.
func TestClaimNamesTheGuestAndSelectsItsXcode(t *testing.T) {
	for _, tc := range []struct{ hostname, xcode string }{{"sbx-1234abcd", "27.3-beta"}, {"", ""}} {
		hostname, xcode := tc.hostname, tc.xcode
		t.Run("xcode="+xcode, func(t *testing.T) {
			dir := t.TempDir()
			binary := filepath.Join(dir, "tart")
			if err := os.WriteFile(binary, []byte("#!/bin/sh\n[ \"$1\" = exec ] && printf '%s\\n' \"$@\" >> \"$TART_HOME/exec.log\"\nexit 0\n"), 0700); err != nil {
				t.Fatal(err)
			}
			runtime := &TartRuntime{Client: &tart.Client{Binary: binary, HomeDir: dir}}
			r := &Record{VM: "sbw-xcode", WorkspaceVolumeGB: 30}
			r.SandboxID, r.WorkspaceGB, r.XcodeVersion, r.Hostname = uuid.NewString(), 30, xcode, hostname
			vm := runtime.directory(r)
			if err := os.MkdirAll(vm, 0700); err != nil {
				t.Fatal(err)
			}
			ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
			defer cancel()
			go func() { // The runtime answers its status call.
				for ctx.Err() == nil {
					var request struct{ ID string }
					if data, err := os.ReadFile(filepath.Join(vm, "sandbox-request.json")); err == nil && json.Unmarshal(data, &request) == nil {
						reply, _ := json.Marshal(map[string]any{"id": request.ID, "action": "status", "instance": uuid.NewString(), "pid": 1, "state": "running"})
						_ = os.WriteFile(filepath.Join(vm, "sandbox-reply.json"), reply, 0600)
					}
					time.Sleep(10 * time.Millisecond)
				}
			}()
			if err := runtime.Claim(ctx, r); err != nil {
				t.Fatal(err)
			}
			log, _ := os.ReadFile(filepath.Join(dir, "exec.log"))
			if xcode == "" {
				if len(log) != 0 {
					t.Fatalf("a sandbox without a hostname or an Xcode ran a guest command: %s", log)
				}
				return
			}
			args := strings.Split(strings.TrimSuffix(string(log), "\n"), "\n")
			if len(args) != 14 {
				t.Fatalf("the claim did not run two guest commands: %q", args)
			}
			if name := args[:7]; name[2] != "/bin/sh" || !strings.Contains(name[4], `scutil --set "$name" "$1"`) || name[6] != hostname {
				t.Fatalf("the claim did not name the guest %s: %q", hostname, name)
			}
			if sel := args[7:]; sel[2] != "/bin/sh" || !strings.Contains(sel[4], "/opt/tuist/select-xcode.sh select \"$1\"") || sel[6] != xcode {
				t.Fatalf("the claim did not select Xcode %s: %q", xcode, sel)
			}
		})
	}
}

// A host stops advertising itself for warm Pods while its sandbox service is
// not ready or its disk has no room for another VM, so the scheduler places
// them elsewhere instead of on a host that refuses each one.
func TestWarmHostLabelFollowsReadinessAndDiskRoom(t *testing.T) {
	dir := t.TempDir()
	binary := filepath.Join(dir, "tart")
	if err := os.WriteFile(binary, []byte("#!/bin/sh\n[ \"$1\" = list ] && echo '[]'\nexit 0\n"), 0700); err != nil {
		t.Fatal(err)
	}
	runtime := &TartRuntime{Client: &tart.Client{Binary: binary, HomeDir: dir}}
	s := &Service{manager: &Manager{Runtime: runtime}}
	labels, err := s.WarmHostLabels(t.Context())
	if err != nil || len(labels) != 0 {
		t.Fatalf("a host whose sandbox service is not ready advertised warm Pods: %v %v", labels, err)
	}
	s.ready = true
	// A template root disk larger than the filesystem never fits.
	runtime.rootfs.Store(1 << 62)
	labels, err = s.WarmHostLabels(t.Context())
	if err != nil || len(labels) != 0 {
		t.Fatalf("a host without disk room advertised warm Pods: %v %v", labels, err)
	}
}

func TestSessionHostLabelFollowsSessionsThatResumeOnlyHere(t *testing.T) {
	s := &Service{}
	if labels, err := s.SessionHostLabels(t.Context()); err != nil || len(labels) != 0 {
		t.Fatalf("a host without a sandbox store advertised sessions: %v %v", labels, err)
	}
	m := &Manager{records: map[string]*Record{}}
	s.manager = m
	for _, state := range []string{"", "error", "paused", "running"} {
		m.records = map[string]*Record{}
		if state != "" {
			m.records["a"] = &Record{CreateArgs: protocol.CreateArgs{SandboxID: "a"}, State: state}
		}
		m.publish()
		labels, err := s.SessionHostLabels(t.Context())
		want := state == "paused" || state == "running"
		if err != nil || (labels[SessionHostLabel] == "true") != want {
			t.Fatalf("state %q: labels %v %v, want advertised %v", state, labels, err, want)
		}
	}
}

// A host advertises a template's image only once the template is prepared,
// under the key the runners-controller's warm Pods require
// (podtemplate.MacosSandboxImageHostLabel), so a warm Pod for an image no
// host prepared stays Pending instead of failing on every host (2026-12-19).
func TestImageHostLabelsFollowPreparedTemplates(t *testing.T) {
	const image = "ghcr.io/tuist/tuist-runner@sha256:56c56d0fec7123d13ac01be4cbc0e9a8ccaa3e6b8a59bfe59ba7cf97c241d7ce"
	const key = "tuist.dev/macos-sandbox-image-969cf02ce3db6f75"
	s := &Service{}
	labels, err := s.ImageHostLabels(t.Context())
	if err != nil || len(labels) != 1 || labels[ImageHostLabelsLabel] != "v1" {
		t.Fatalf("a host without a sandbox store: %v %v, want only the marker", labels, err)
	}
	m := &Manager{Templates: NewTemplates(nil)}
	s.manager, s.ready = m, true
	if labels, _ := s.ImageHostLabels(t.Context()); labels[key] != "" {
		t.Fatalf("a host advertised a template it has not prepared: %v", labels)
	}
	m.Templates.set("macos-bundle-26-xcode-26-6", image)
	if labels, _ := s.ImageHostLabels(t.Context()); labels[key] != "v1" || labels[ImageHostLabelsLabel] != "v1" {
		t.Fatalf("a host with the template prepared: %v, want %s", labels, key)
	}
	s.ready = false
	if labels, _ := s.ImageHostLabels(t.Context()); labels[key] != "" {
		t.Fatalf("a host whose sandbox service is not ready advertised an image: %v", labels)
	}
}

// Each Xcode is its own template. A warm VM boots the template whose image
// its Pod names, and only a create for that template claims it.
func TestWarmVMServesOnlyItsOwnTemplate(t *testing.T) {
	s, m, runtime, _ := warmHarness(t)
	const xcode27 = "ghcr.io/tuist/tuist-runner@sha256:xcode27"
	m.Templates.set("macos-xcode-27-0", xcode27)
	waitWarmPhase(t, s, warmPod(t, s, xcode27, "8Gi"), corev1.PodRunning)
	if shapes := m.warmShapes("macos"); len(shapes) != 0 {
		t.Fatalf("the default template reports another template's warm VM: %v", shapes)
	}
	if shapes := m.warmShapes("macos-xcode-27-0"); len(shapes) != 1 || shapes[0] != "8x8192" {
		t.Fatalf("warm shapes for macos-xcode-27-0: %v", shapes)
	}

	if err := m.Create(context.Background(), warmArgs(8192)); err != nil {
		t.Fatal(err)
	}
	if runtime.creates != 1 || len(m.warm) != 1 {
		t.Fatalf("a default create claimed the Xcode 27.0 warm VM: creates=%d warm=%d", runtime.creates, len(m.warm))
	}

	a := warmArgs(8192)
	a.Template, a.TemplateTag = "macos-xcode-27-0", ""
	if err := m.Create(context.Background(), a); err != nil {
		t.Fatal(err)
	}
	if runtime.creates != 1 || len(m.warm) != 0 || m.records[a.SandboxID].TemplateTag != xcode27 {
		t.Fatalf("an Xcode 27.0 create did not claim its warm VM: creates=%d warm=%d tag=%q", runtime.creates, len(m.warm), m.records[a.SandboxID].TemplateTag)
	}
}

// Hellos and reports read the warm shapes. A create holds the launch gate
// while it waits for CI and boots, so a report that waited for it went
// silent past the server's idle timeout and the create failed as a node
// disconnect. With the gate held, reports answer the shapes last read.
func TestWarmShapesDoNotWaitForTheLaunchGate(t *testing.T) {
	s, m, _, _ := warmHarness(t)
	waitWarmPhase(t, s, warmPod(t, s, warmTestImage, "8Gi"), corev1.PodRunning)
	if shapes := m.warmShapes("macos"); len(shapes) != 1 || shapes[0] != "8x8192" {
		t.Fatalf("warm shapes: %v", shapes)
	}

	m.Gate.Lock()
	defer m.Gate.Unlock()
	answered := make(chan []string, 1)
	go func() { answered <- m.warmShapes("macos") }()
	select {
	case shapes := <-answered:
		if len(shapes) != 1 || shapes[0] != "8x8192" {
			t.Fatalf("warm shapes while the gate is held: %v, want the last read [8x8192]", shapes)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("warm shapes waited for the launch gate")
	}
}

// `macos` and the default Xcode's own name boot the same image, so a create
// that pins the default by version claims the default's warm VM.
func TestWarmVMServesEveryNameOfItsImage(t *testing.T) {
	s, m, runtime, _ := warmHarness(t)
	m.Templates.set("macos-xcode-26-6", warmTestImage)
	waitWarmPhase(t, s, warmPod(t, s, warmTestImage, "8Gi"), corev1.PodRunning)
	if shapes := m.warmShapes("macos-xcode-26-6"); len(shapes) != 1 {
		t.Fatalf("the pinned default does not report the default's warm VM: %v", shapes)
	}
	a := warmArgs(8192)
	a.Template, a.TemplateTag = "macos-xcode-26-6", ""
	if err := m.Create(context.Background(), a); err != nil {
		t.Fatal(err)
	}
	if runtime.creates != 0 || len(m.warm) != 0 || m.records[a.SandboxID].Template != "macos-xcode-26-6" {
		t.Fatalf("a pinned default create did not claim the warm VM: creates=%d warm=%d template=%q", runtime.creates, len(m.warm), m.records[a.SandboxID].Template)
	}
}
