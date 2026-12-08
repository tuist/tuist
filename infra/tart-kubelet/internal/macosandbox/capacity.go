package macosandbox

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"hash/fnv"
	"log/slog"
	"time"

	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/kubernetes"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/nodeagent"
)

const (
	RoleLabel            = "tuist.dev/macos-sandbox-role"
	IDLabel              = "tuist.dev/sandbox-id"
	NodeUIDAnnotation    = "tuist.dev/sandbox-node-uid"
	GrantAnnotation      = "tuist.dev/macos-sandbox-grant"
	ReservationFinalizer = "tuist.dev/macos-sandbox-fence"
)

type Grant struct {
	CPUMilli    int64     `json:"cpu_milli"`
	MemoryBytes int64     `json:"memory_bytes"`
	Slots       int       `json:"slots"`
	NodeUID     string    `json:"node_uid"`
	ControlUID  string    `json:"control_uid"`
	ObservedAt  time.Time `json:"observed_at"`
	Allow       bool      `json:"allow"`
}
type KubeCapacity struct {
	Kube                                 kubernetes.Interface
	Node, NodeUID, Namespace, ControlUID string
	MaxSlots                             int
	// CIWait bounds how long Reserve waits for CI to give up a slot the
	// grant offered (ciWait when zero).
	CIWait time.Duration
	// APITimeout bounds each API request Reserve makes (apiTimeout when zero).
	APITimeout time.Duration
}

// ciWait is how long a reservation waits for CI to retire the idle runner
// the grant counted as reclaimable before refusing with ErrCapacity, which
// the server answers by trying the next host. Without a bound the wait ran
// to the command's 2-minute deadline, which is also the server's, so the
// server gave up a few milliseconds before the host's answer and recorded
// "node did not answer in time" (4 creates on 2026-12-01/02, on ber1 b05,
// b10, b13 and larch a03, each 120.01 s in Reserve). A cold create's boot
// takes about 20 s, so 45 s leaves room for a second host inside the
// server's 120 s.
const ciWait = 45 * time.Second

func (k *KubeCapacity) Allow(ctx context.Context, r *Record) error {
	node, err := k.Kube.CoreV1().Nodes().Get(ctx, k.Node, metav1.GetOptions{})
	if err != nil {
		return err
	}
	if string(node.UID) != k.NodeUID || r.NodeUID != k.NodeUID || node.Spec.Unschedulable {
		return ErrCapacity
	}
	var grant Grant
	if json.Unmarshal([]byte(node.Annotations[GrantAnnotation]), &grant) != nil {
		return ErrCapacity
	}
	age := time.Since(grant.ObservedAt)
	if !grant.Allow || grant.CPUMilli < int64(r.VCPUs)*1000 || grant.MemoryBytes < int64(r.MemoryMB)*1024*1024 || grant.Slots < 1 || grant.NodeUID != k.NodeUID || grant.ControlUID != k.ControlUID || age < -time.Second || age >= 15*time.Second {
		return ErrCapacity
	}
	ready := false
	for _, taint := range node.Spec.Taints {
		if taint.Key == "tuist.dev/power-budget" || taint.Key == "tuist.dev/reserved-for" {
			return ErrCapacity
		}
	}
	for _, condition := range node.Status.Conditions {
		if condition.Type == corev1.NodeReady && condition.Status == corev1.ConditionTrue {
			ready = true
		}
		if condition.Type == corev1.NodeReady && condition.Status != corev1.ConditionTrue {
			return ErrCapacity
		}
		if (condition.Type == corev1.NodeMemoryPressure || condition.Type == corev1.NodeDiskPressure || condition.Type == corev1.NodePIDPressure) && condition.Status != corev1.ConditionFalse {
			return ErrCapacity
		}
	}
	if !ready {
		return ErrCapacity
	}
	return nil
}
func (k *KubeCapacity) Reserve(ctx context.Context, r *Record) error {
	if err := k.call(ctx, func(ctx context.Context) error { return k.Allow(ctx, r) }); err != nil {
		return refuseOnTimeout(err)
	}
	// A Hold cut short may have created the reservation; the caller releases
	// it on a refusal.
	if err := k.call(ctx, func(ctx context.Context) error { return k.Hold(ctx, r) }); err != nil {
		return refuseOnTimeout(err)
	}
	wait := k.CIWait
	if wait == 0 {
		wait = ciWait
	}
	deadline := time.Now().Add(wait)
	for attempt := 1; ; attempt++ {
		if err := k.call(ctx, k.Fits); err == nil {
			// More than one attempt means the create waited for CI to retire
			// a runner from the slot.
			if attempt > 1 {
				slog.Info("macOS sandbox waited for a CI slot", "sandbox_id", r.SandboxID, "fits_attempts", attempt)
			}
			return nil
		} else if !errors.Is(err, ErrCapacity) && !errors.Is(err, errAPITimeout) {
			return err
		}
		if err := k.call(ctx, func(ctx context.Context) error { return k.Allow(ctx, r) }); err != nil && !errors.Is(err, errAPITimeout) {
			return err
		}
		if !time.Now().Before(deadline) {
			return ErrCapacity
		}
		// CI gives the slot up by retiring an idle runner; notice it soon.
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(200 * time.Millisecond):
		}
	}
}

// apiTimeout bounds each API request a reservation makes. ciWait is only
// checked between requests, which ran on the command's 2-minute context, so
// one request that hung (a dead connection to the API server) outlasted the
// server's own 2 minutes: on 2026-12-02 ber1 b11's Node Get ran the whole
// 2m0.01s ("node did not answer in time"), with the gate held and 17
// delete_disks queued behind it. A request cut short is retried inside
// ciWait (the lease path redials a dead connection), and refuses the create
// once that runs out, which the server answers by trying the next host.
const apiTimeout = 10 * time.Second

// releaseTimeout bounds Release, a few requests, for the same reason.
const releaseTimeout = 20 * time.Second

var errAPITimeout = errors.New("macOS sandbox API request timed out")

// call runs f with its own deadline and stops waiting for it at that
// deadline even if f does not honor its context.
func (k *KubeCapacity) call(ctx context.Context, f func(context.Context) error) error {
	timeout := k.APITimeout
	if timeout == 0 {
		timeout = apiTimeout
	}
	return bounded(ctx, timeout, f)
}

func bounded(ctx context.Context, timeout time.Duration, f func(context.Context) error) error {
	callCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	done := make(chan error, 1)
	go func() { done <- f(callCtx) }()
	select {
	case err := <-done:
		if err != nil && ctx.Err() == nil && callCtx.Err() != nil {
			return fmt.Errorf("%w: %v", errAPITimeout, err)
		}
		return err
	case <-callCtx.Done():
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return errAPITimeout
	}
}

func refuseOnTimeout(err error) error {
	if errors.Is(err, errAPITimeout) {
		return ErrCapacity
	}
	return err
}

// reservationName names a sandbox's reservation on node. Two Macs can hold
// the same sandbox at once: when its first host stops answering mid-create,
// the server creates it on another Mac (a restore or the template) while the
// first keeps its reservation until it deletes the incomplete create. Named
// after the sandbox alone, the second Mac found the first's Pod and refused
// with "execution reservation ownership changed", so the fallback always
// failed (2026-12-01).
func reservationName(sandboxID, node string) string {
	h := fnv.New32a()
	h.Write([]byte(node))
	return fmt.Sprintf("macos-sbx-%s-%08x", sandboxID, h.Sum32())
}

// legacyReservationName is the name reservations had before reservationName;
// a Mac keeps using its own until the sandbox leaves it.
func legacyReservationName(sandboxID string) string { return "macos-sbx-" + sandboxID }

// Hold recovers an existing durable charge even while CI has revoked admission.
func (k *KubeCapacity) Hold(ctx context.Context, r *Record) error {
	no := false
	name := reservationName(r.SandboxID, k.Node)
	if legacy, err := k.Kube.CoreV1().Pods(k.Namespace).Get(ctx, legacyReservationName(r.SandboxID), metav1.GetOptions{}); err == nil && legacy.Spec.NodeName == k.Node {
		name = legacy.Name
	} else if err != nil && !apierrors.IsNotFound(err) {
		return err
	}
	resources := corev1.ResourceList{corev1.ResourceCPU: resource.MustParse(fmt.Sprint(r.VCPUs)), corev1.ResourceMemory: resource.MustParse(fmt.Sprintf("%dMi", r.MemoryMB))}
	// One VM slot, so the scheduler never binds a CI runner into the seat
	// this sandbox holds (nodeagent.MacosVMResource). Hold compares only CPU
	// and memory, so a reservation created before this keeps its charge.
	resources[nodeagent.MacosVMResource] = *resource.NewQuantity(1, resource.DecimalSI)
	pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: k.Namespace, Labels: map[string]string{RoleLabel: "execution", IDLabel: r.SandboxID}, Annotations: map[string]string{NodeUIDAnnotation: k.NodeUID}, Finalizers: []string{ReservationFinalizer}}, Spec: corev1.PodSpec{NodeName: k.Node, RestartPolicy: corev1.RestartPolicyNever, AutomountServiceAccountToken: &no, Containers: []corev1.Container{{Name: "sandbox", Image: "tuist-macos-sandbox-reservation", Resources: corev1.ResourceRequirements{Requests: resources, Limits: resources}}}}}
	existing, err := k.Kube.CoreV1().Pods(k.Namespace).Create(ctx, pod, metav1.CreateOptions{})
	if apierrors.IsAlreadyExists(err) {
		existing, err = k.Kube.CoreV1().Pods(k.Namespace).Get(ctx, name, metav1.GetOptions{})
	}
	if err != nil {
		return err
	}
	if existing.Spec.NodeName != k.Node || existing.Annotations[NodeUIDAnnotation] != k.NodeUID || existing.Labels[IDLabel] != r.SandboxID || existing.Labels[RoleLabel] != "execution" || existing.Status.Phase == corev1.PodSucceeded || existing.Status.Phase == corev1.PodFailed || !existing.DeletionTimestamp.IsZero() {
		return errors.New("execution reservation ownership changed")
	}
	if len(existing.Spec.Containers) != 1 || existing.Spec.Containers[0].Resources.Requests.Cpu().Cmp(resources[corev1.ResourceCPU]) != 0 || existing.Spec.Containers[0].Resources.Requests.Memory().Cmp(resources[corev1.ResourceMemory]) != 0 {
		return errors.New("execution reservation shape changed")
	}
	foundFence := false
	for _, f := range existing.Finalizers {
		if f == ReservationFinalizer {
			foundFence = true
		}
	}
	if !foundFence {
		existing.Finalizers = append(existing.Finalizers, ReservationFinalizer)
		if _, err = k.Kube.CoreV1().Pods(k.Namespace).Update(ctx, existing, metav1.UpdateOptions{}); err != nil {
			return err
		}
	}
	return nil
}

// Fits reads all bound Pods, including Pending and Terminating ones. It is
// called with the host launch gate held by both CI and sandbox launches.
func (k *KubeCapacity) Fits(ctx context.Context) error {
	node, err := k.Kube.CoreV1().Nodes().Get(ctx, k.Node, metav1.GetOptions{})
	if err != nil {
		return err
	}
	if string(node.UID) != k.NodeUID {
		return ErrCapacity
	}
	pods, err := k.Kube.CoreV1().Pods("").List(ctx, metav1.ListOptions{FieldSelector: "spec.nodeName=" + k.Node})
	if err != nil {
		return err
	}
	var cpu, memory int64
	slots := 0
	for _, pod := range pods.Items {
		if pod.Status.Phase == corev1.PodSucceeded || pod.Status.Phase == corev1.PodFailed || pod.Labels[RoleLabel] == "control" {
			continue
		}
		// Mirrors the Pod shape tart-kubelet can execute; system DaemonSets with
		// init/ephemeral containers never become VMs on these Nodes.
		if len(pod.Spec.Containers) != 1 || len(pod.Spec.InitContainers) != 0 || len(pod.Spec.EphemeralContainers) != 0 {
			continue
		}
		slots++
		c := pod.Spec.Containers[0]
		cpu += max(c.Resources.Requests.Cpu().MilliValue(), c.Resources.Limits.Cpu().MilliValue())
		memory += max(c.Resources.Requests.Memory().Value(), c.Resources.Limits.Memory().Value())
	}
	maxSlots := k.MaxSlots
	if maxSlots == 0 {
		maxSlots = 2
	}
	if slots > maxSlots || cpu > node.Status.Allocatable.Cpu().MilliValue() || memory > node.Status.Allocatable.Memory().Value() {
		return ErrCapacity
	}
	return nil
}
func (k *KubeCapacity) Transfer(ctx context.Context, r *Record, namespace, name string, uid types.UID) error {
	if err := k.Hold(ctx, r); err != nil {
		return err
	}
	pod, err := k.Kube.CoreV1().Pods(namespace).Get(ctx, name, metav1.GetOptions{})
	if apierrors.IsNotFound(err) || (err == nil && pod.UID != uid) {
		return nil
	}
	if err != nil {
		return err
	}
	finalizers := []string{}
	for _, f := range pod.Finalizers {
		if f != WarmFinalizer {
			finalizers = append(finalizers, f)
		}
	}
	patch, _ := json.Marshal(map[string]any{"metadata": map[string]any{"resourceVersion": pod.ResourceVersion, "uid": pod.UID, "finalizers": finalizers}})
	if _, err = k.Kube.CoreV1().Pods(namespace).Patch(ctx, name, types.MergePatchType, patch, metav1.PatchOptions{}); err != nil {
		return err
	}
	// The VM now belongs to the sandbox; nothing is left for this Pod to stop.
	zero := int64(0)
	err = k.Kube.CoreV1().Pods(namespace).Delete(ctx, name, metav1.DeleteOptions{GracePeriodSeconds: &zero, Preconditions: &metav1.Preconditions{UID: &uid}})
	if apierrors.IsNotFound(err) {
		return nil
	}
	return err
}
func (k *KubeCapacity) Release(ctx context.Context, r *Record) error {
	return bounded(ctx, releaseTimeout, func(ctx context.Context) error { return k.releaseAll(ctx, r) })
}

func (k *KubeCapacity) releaseAll(ctx context.Context, r *Record) error {
	for _, name := range []string{reservationName(r.SandboxID, k.Node), legacyReservationName(r.SandboxID)} {
		if err := k.release(ctx, r, name); err != nil {
			return err
		}
	}
	return nil
}

func (k *KubeCapacity) release(ctx context.Context, r *Record, name string) error {
	pod, err := k.Kube.CoreV1().Pods(k.Namespace).Get(ctx, name, metav1.GetOptions{})
	if apierrors.IsNotFound(err) {
		return nil
	}
	if err != nil {
		return err
	}
	// A legacy reservation is named after the sandbox alone, so another Mac
	// holding the same sandbox (a restore it took after this one refused it)
	// may own it. This Mac holds nothing to release; refusing would strand its
	// record, whose next Hold fails the CI launch guard.
	if pod.Spec.NodeName != k.Node {
		return nil
	}
	if pod.Annotations[NodeUIDAnnotation] != r.NodeUID || pod.Labels[IDLabel] != r.SandboxID {
		return errors.New("refusing to release another owner's Pod")
	}
	// ResourceVersion and UID prevent a stale release from deleting a recreated
	// reservation with the same name.
	finalizers := []string{}
	for _, f := range pod.Finalizers {
		if f != ReservationFinalizer {
			finalizers = append(finalizers, f)
		}
	}
	patch, _ := json.Marshal(map[string]any{"metadata": map[string]any{"resourceVersion": pod.ResourceVersion, "uid": pod.UID, "finalizers": finalizers}})
	if _, err = k.Kube.CoreV1().Pods(k.Namespace).Patch(ctx, name, types.MergePatchType, patch, metav1.PatchOptions{}); err != nil {
		return err
	}
	// The caller has already fenced the VM. No ordinary kubelet services this
	// reservation, so a graceful API delete would leave it Terminating forever.
	zero := int64(0)
	err = k.Kube.CoreV1().Pods(k.Namespace).Delete(ctx, name, metav1.DeleteOptions{GracePeriodSeconds: &zero, Preconditions: &metav1.Preconditions{UID: &pod.UID}})
	if apierrors.IsNotFound(err) {
		return nil
	}
	return err
}
