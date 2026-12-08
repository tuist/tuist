// Package nodeagent ensures the tart-kubelet's Mac mini is registered
// as a real `Node` in the cluster and refreshes its status on a
// heartbeat.
//
// The split with the Pod reconciler mirrors real kubelet: one component
// owns the Node object, another reconciles workloads that landed on
// that Node.
package nodeagent

import (
	"context"
	"fmt"
	"strings"
	"time"

	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/util/retry"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/hostdisk"
)

// MacosVMResource is the extended resource every macOS VM on a host takes
// one of: runner Pods and the sandbox service's reservation Pods request
// it, and the Node advertises MacosVMSlots. Without it the scheduler saw
// only CPU and memory, so on 2026-12-04 it bound an 8 vCPU / 24 GiB CI
// runner to larch a03 beside an 8 vCPU / 8 GiB sandbox reservation, into
// the seat the sandbox had just had a warm runner retired for, and the
// host refused the sandbox. The Node's pods capacity cannot do this job:
// it also counts the control Pod and terminating predecessors.
//
// CONTRACT: the runners-controller (`podtemplate.MacosVMResource`) requests
// the same name.
const MacosVMResource corev1.ResourceName = "tuist.dev/macos-vm"

// MacosVMSlots is Apple's cap on simultaneous virtualized macOS instances
// per host, which Tart enforces.
const MacosVMSlots = 2

// Maintainer is a controller-runtime Runnable. Owns the Node object's
// lifecycle on the API server and bumps `LastHeartbeatTime` so the
// node-controller doesn't NotReady-evict workloads.
type Maintainer struct {
	Client   client.Client
	NodeName string
	// ProviderID is the cloud machine ID (scw-applesilicon://<zone>/<id>)
	// the CAPI provider passes at bootstrap. CAPI core binds a Machine to
	// its Node by matching Node.spec.providerID == Machine.spec.providerID;
	// without it the fleet MachineDeployment never reports available.
	// Empty leaves spec.providerID untouched.
	ProviderID string
	// NodeIP is the address advertised as the Node's InternalIP so
	// in-cluster scrapers (alloy-metrics) targeting the Node role
	// (host-level node_exporter at :9100, or any future host-bound
	// endpoint) land on the right host. Same value tart-kubelet
	// rewrites Pod.Status.PodIP to for the per-Pod metrics
	// forwarder; surfacing it on the Node object too lets cluster-
	// wide Node discovery use it without having to peek at a Pod.
	// Empty leaves Node.Status.Addresses untouched.
	NodeIP string
	// NodeLabels are operator-set labels published on the Node at
	// registration time. The chart populates this with at least
	// `tuist.dev/fleet=<name>` so workloads (xcresult-processor,
	// runner Pods) can target a specific fleet via nodeSelector;
	// callers can add arbitrary labels (e.g. instance-type) by
	// passing additional entries.
	//
	// Labels NOT in this map but previously set by us are deleted
	// on the next reconcile, giving operators a clean retire path
	// — flip `--node-labels` and the Node loses the labels next
	// heartbeat.
	NodeLabels map[string]string
	CPU        int
	MemoryMB   int
	MaxPods    int
	Heartbeat  time.Duration
	// DiskPressure, when non-nil, is evaluated each heartbeat to set
	// the Node's DiskPressure condition. A real kubelet always reports
	// this condition; leaving it unset surfaces as Unknown, which hides
	// a full guest disk from the scheduler and from alerting. nil keeps
	// the condition at its False default.
	DiskPressure DiskPressureProbe
	// Host pressure probes refresh conditions the node lifecycle controller
	// otherwise leaves Unknown after a heartbeat gap. Failures report Unknown;
	// native sandbox admission must not reuse a previous healthy reading.
	MemoryPressure DiskPressureProbe
	PIDPressure    DiskPressureProbe

	// DynamicLabels are the agent-owned label sets that change at runtime,
	// each evaluated every heartbeat: the `tuist.dev/golden-<hash>`
	// advertisements of which golden base VMs this host holds, and the
	// `tuist.dev/cache-volume-<scope>` advertisements of which custom cache
	// masters are resident. They're merged alongside NodeLabels and
	// pruned the same way — a key that stops being returned (golden GC'd, or
	// master evicted) is dropped on the next heartbeat.
	//
	// Advertisements are independent: one that errors contributes nothing
	// this round while the others still publish. Each decides for itself
	// whether a probe failure means "no opinion" (mask it, return the last
	// good result) or "genuinely nothing here" — the two advertisements
	// answer that differently, so it belongs with each provider rather than
	// here.
	DynamicLabels []LabelAdvertisement

	// PrewarmGate, when non-nil, holds a Node this process creates out of
	// scheduling until released (see PrewarmGate). nil never taints, and
	// either way a leftover prewarm taint is removed.
	PrewarmGate *PrewarmGate

	// RuntimeVersion, when non-nil, reports the Tart version the host runs.
	// It is published as the Node's container runtime version
	// (`tart://2.41.1`), which is where an in-place Tart upgrade shows it has
	// reached a host. Read every heartbeat, since the operator replaces Tart
	// under a running agent; a failed read keeps the last version read.
	RuntimeVersion func(ctx context.Context) (string, error)

	runtimeVersion string
}

// LabelAdvertisement is one named source of dynamic Node labels. The name is
// only used to attribute a probe failure in the logs, which is the whole
// reason these are a list rather than one merged provider: a single closure
// merging every source has to hand-roll which failures are fatal to the whole
// round, and gets to say so nowhere the reader will look.
type LabelAdvertisement struct {
	Name   string
	Labels DynamicLabelProvider
}

// DynamicLabelProvider returns the agent-owned labels to publish this
// heartbeat. A non-nil error means the probe failed; the maintainer then
// publishes no labels for THAT advertisement this round rather than guessing.
type DynamicLabelProvider func(ctx context.Context) (map[string]string, error)

// DiskPressureProbe reports whether the node is under disk pressure plus
// a human-readable detail for the condition message. A non-nil error
// means the probe itself failed (e.g. a guest agent was unreachable);
// the maintainer then leaves the existing condition untouched rather
// than flapping it to False on a transient failure.
type DiskPressureProbe func(ctx context.Context) (pressured bool, detail string, err error)

// operatorOwnedLabelPrefix is the prefix tart-kubelet treats as
// "I own this label." Labels with this prefix that aren't in the
// current NodeLabels map get pruned. We don't prune all unknown
// labels — kube-system DaemonSets, the cluster admin, and other
// agents may stamp legitimate labels we shouldn't touch.
const operatorOwnedLabelPrefix = "tuist.dev/"

// Start blocks until ctx is cancelled. Conforms to manager.Runnable.
func (m *Maintainer) Start(ctx context.Context) error {
	if err := m.ensureNode(ctx); err != nil {
		return err
	}
	t := time.NewTicker(m.Heartbeat)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return nil
		case <-t.C:
			if err := m.refresh(ctx); err != nil {
				log.FromContext(ctx).Error(err, "node refresh")
			}
		}
	}
}

func (m *Maintainer) ensureNode(ctx context.Context) error {
	node := &corev1.Node{}
	err := m.Client.Get(ctx, types.NamespacedName{Name: m.NodeName}, node)
	if apierrors.IsNotFound(err) {
		m.decidePrewarm(ctx, true)
		node.Name = m.NodeName
		if m.ProviderID != "" {
			node.Spec.ProviderID = m.ProviderID
		}
		m.readRuntimeVersion(ctx)
		m.configureNode(node, m.evalDynamicLabels(ctx))
		m.applyHostPressure(ctx, node)
		return m.Client.Create(ctx, node)
	}
	if err != nil {
		return err
	}
	m.decidePrewarm(ctx, false)
	// Node already exists (kubelet restart). spec.providerID is immutable
	// once set, so only fill it when empty — this binds nodes that
	// registered before tart-kubelet learned to set it. refresh() below
	// writes only the status subresource, so the spec patch has to happen
	// here.
	if m.ProviderID != "" && node.Spec.ProviderID == "" {
		node.Spec.ProviderID = m.ProviderID
		if err := m.Client.Update(ctx, node); err != nil {
			return err
		}
	}
	return m.refresh(ctx)
}

func (m *Maintainer) refresh(ctx context.Context) error {
	// Capacity grants and node-lifecycle status share the Node resource version.
	// A concurrent write is normal, including during startup, not a fatal error.
	return retry.RetryOnConflict(retry.DefaultRetry, func() error {
		return m.refreshOnce(ctx)
	})
}

func (m *Maintainer) refreshOnce(ctx context.Context) error {
	node := &corev1.Node{}
	if err := m.Client.Get(ctx, types.NamespacedName{Name: m.NodeName}, node); err != nil {
		return err
	}

	// configureNode edits labels (metadata) and taints (spec); the
	// Status().Update below writes only the status subresource and the API
	// server drops any metadata/spec it carries. Static labels survive
	// because they're set at Create, but the dynamic golden-base labels
	// first appear here on a heartbeat — without a separate metadata write
	// they'd never reach etcd, so no Node would carry the label and the
	// controller's golden node-affinity would silently match nothing. Patch
	// metadata/spec first (merge patch persists label deletions as null),
	// then update status.
	base := node.DeepCopy()
	m.readRuntimeVersion(ctx)
	m.configureNode(node, m.evalDynamicLabels(ctx))
	// Host/guest pressure probes can take seconds. Run them before the metadata
	// patch returns a fresh resource version, keeping the status write's conflict
	// window short even while capacity grants are being refreshed continuously.
	m.applyDiskPressure(ctx, node)
	m.applyHostPressure(ctx, node)
	for i, c := range node.Status.Conditions {
		if c.Type == corev1.NodeReady {
			node.Status.Conditions[i].LastHeartbeatTime = metav1.Now()
		}
	}

	// configureNode just set this Node's desired status (Ready=True,
	// capacity, node info). client.Patch below replaces the in-memory node
	// — status included — with the API server's response, which carries
	// whatever status the node holds on the server right now. If the
	// node-lifecycle controller has flipped Ready to Unknown (it does that
	// on any heartbeat gap, e.g. during a kubelet restart), the Patch
	// clobbers our Ready=True back to Unknown, and the Status().Update below
	// then re-posts that Unknown with only a fresh LastHeartbeatTime — so
	// the Node is stranded in Unknown forever and the heartbeat can never
	// lift it back to Ready. Snapshot the desired status before the Patch
	// and restore it afterward so the status update actually asserts
	// Ready=True.
	desiredStatus := node.Status.DeepCopy()
	if err := m.Client.Patch(ctx, node, client.MergeFrom(base)); err != nil {
		return err
	}
	node.Status = *desiredStatus
	return m.Client.Status().Update(ctx, node)
}

// evalDynamicLabels merges every advertisement's labels for this heartbeat,
// returning nil when there are none configured. A failing advertisement is
// logged and skipped so its labels retire this round while the rest keep
// publishing — one bad probe must not drop advertisements it has nothing to do
// with, which is what a single merged provider would have to be careful about
// by hand.
func (m *Maintainer) evalDynamicLabels(ctx context.Context) map[string]string {
	if len(m.DynamicLabels) == 0 {
		return nil
	}
	merged := map[string]string{}
	for _, advertisement := range m.DynamicLabels {
		if advertisement.Labels == nil {
			continue
		}
		labels, err := advertisement.Labels(ctx)
		if err != nil {
			log.FromContext(ctx).Error(err, "dynamic node labels", "advertisement", advertisement.Name)
			continue
		}
		for key, value := range labels {
			merged[key] = value
		}
	}
	return merged
}

// applyDiskPressure refreshes the DiskPressure condition from the probe.
// configureNode has already seeded the condition at False, so a nil
// probe leaves it False and a probe error leaves the prior value in
// place (logged, not flapped).
func (m *Maintainer) applyDiskPressure(ctx context.Context, node *corev1.Node) {
	if m.DiskPressure == nil {
		return
	}
	pressured, detail, err := m.DiskPressure(ctx)
	if err != nil {
		log.FromContext(ctx).Error(err, "disk pressure probe")
		return
	}
	if pressured {
		setCondition(&node.Status.Conditions, corev1.NodeDiskPressure, corev1.ConditionTrue, "TartKubeletHasDiskPressure", detail)
	} else {
		setCondition(&node.Status.Conditions, corev1.NodeDiskPressure, corev1.ConditionFalse, "TartKubeletHasSufficientDisk", detail)
	}
}

func (m *Maintainer) applyHostPressure(ctx context.Context, node *corev1.Node) {
	for _, check := range []struct {
		condition corev1.NodeConditionType
		probe     DiskPressureProbe
	}{{corev1.NodeMemoryPressure, m.MemoryPressure}, {corev1.NodePIDPressure, m.PIDPressure}} {
		if check.probe == nil {
			continue
		}
		pressured, detail, err := check.probe(ctx)
		status, reason := corev1.ConditionFalse, "TartKubeletPressureNormal"
		if err != nil {
			status, reason, detail = corev1.ConditionUnknown, "TartKubeletPressureProbeFailed", err.Error()
		} else if pressured {
			status, reason = corev1.ConditionTrue, "TartKubeletHostPressure"
		}
		setCondition(&node.Status.Conditions, check.condition, status, reason, detail)
	}
}

// configureNode sets labels, taints, capacity, and Node info. Mirrors
// what a real kubelet reports — minus cAdvisor metrics, which we
// don't need.
func (m *Maintainer) configureNode(node *corev1.Node, dynamicLabels map[string]string) {
	if node.Labels == nil {
		node.Labels = map[string]string{}
	}
	node.Labels["kubernetes.io/os"] = "darwin"
	node.Labels["kubernetes.io/arch"] = "arm64"
	node.Labels[corev1.LabelHostname] = m.NodeName
	// `tuist.dev/runtime=tart` is intrinsic to a tart-kubelet Node
	// (not operator-tunable), so it's stamped unconditionally and
	// excluded from the prune below.
	node.Labels["tuist.dev/runtime"] = "tart"

	// Effective owned set: operator-set NodeLabels plus the agent-owned
	// dynamic labels (golden advertisements) this heartbeat. Used for
	// both apply and prune so a tuist.dev/* label that's no longer owned
	// — a retired --node-labels entry or a GC'd golden — is dropped on
	// the next heartbeat. The runtime label is excluded from prune
	// (intrinsic, not tunable).
	owned := make(map[string]string, len(m.NodeLabels)+len(dynamicLabels))
	for k, v := range m.NodeLabels {
		owned[k] = v
	}
	for k, v := range dynamicLabels {
		owned[k] = v
	}
	for k, v := range owned {
		node.Labels[k] = v
	}
	for k := range node.Labels {
		if !strings.HasPrefix(k, operatorOwnedLabelPrefix) {
			continue
		}
		if k == "tuist.dev/runtime" {
			continue
		}
		if _, kept := owned[k]; !kept {
			delete(node.Labels, k)
		}
	}

	applyPrewarmTaint(node, m.PrewarmGate.Held())

	// Same NoSchedule taint we used for VK so stray Linux Pods don't
	// land here. Pods that actually want darwin set both the
	// nodeSelector and a matching toleration.
	if !hasTaint(node.Spec.Taints, "tuist.dev/macos") {
		node.Spec.Taints = append(node.Spec.Taints, corev1.Taint{
			Key:    "tuist.dev/macos",
			Value:  "true",
			Effect: corev1.TaintEffectNoSchedule,
		})
	}

	cpu := m.CPU
	mem := m.MemoryMB
	maxPods := m.MaxPods
	if cpu == 0 {
		cpu = 8
	}
	if mem == 0 {
		mem = 16384
	}
	if maxPods == 0 {
		// The Node's Pod ceiling, not the VM ceiling: one guest slot plus one
		// terminating predecessor. The scheduler counts terminated Pods against
		// pods capacity until GC deletes them, so this has to exceed the guest
		// count. Apple's cap of two simultaneous virtualized macOS instances per
		// host is enforced by Tart, independently of this number.
		maxPods = 2
	}
	if node.Status.Capacity == nil {
		node.Status.Capacity = corev1.ResourceList{}
	}
	if node.Status.Allocatable == nil {
		node.Status.Allocatable = corev1.ResourceList{}
	}
	for _, list := range []corev1.ResourceList{node.Status.Capacity, node.Status.Allocatable} {
		list[corev1.ResourceCPU] = resource.MustParse(fmt.Sprintf("%d", cpu))
		list[corev1.ResourceMemory] = resource.MustParse(fmt.Sprintf("%dMi", mem))
		list[corev1.ResourcePods] = resource.MustParse(fmt.Sprintf("%d", maxPods))
		list[MacosVMResource] = *resource.NewQuantity(MacosVMSlots, resource.DecimalSI)
	}

	// Ephemeral storage = the root APFS container that holds every Tart
	// golden base + clone. A real kubelet reports this; without it the
	// host disk is absent from `kubectl describe node` and invisible to
	// ephemeral-storage-aware tooling, so a fill (which silently breaks
	// the operator's SSH config updates) can't be seen at the k8s layer.
	// We report the filesystem size for both capacity and allocatable —
	// tart-kubelet does no ephemeral-storage request accounting, so the
	// dynamic fill signal is the DiskPressure condition (applyDiskPressure),
	// not a shrinking allocatable. A statvfs error just omits the resource
	// this heartbeat rather than failing the whole status update.
	if st, err := hostdisk.Root("/"); err == nil && st.TotalBytes > 0 {
		q := resource.NewQuantity(int64(st.TotalBytes), resource.BinarySI)
		node.Status.Capacity[corev1.ResourceEphemeralStorage] = *q
		node.Status.Allocatable[corev1.ResourceEphemeralStorage] = *q
	}

	now := metav1.Now()
	if !hasCondition(node.Status.Conditions, corev1.NodeReady) {
		node.Status.Conditions = append(node.Status.Conditions, corev1.NodeCondition{
			Type:               corev1.NodeReady,
			Status:             corev1.ConditionTrue,
			Reason:             "TartKubeletReady",
			LastHeartbeatTime:  now,
			LastTransitionTime: now,
		})
	} else {
		setCondition(&node.Status.Conditions, corev1.NodeReady, corev1.ConditionTrue, "TartKubeletReady", "")
	}

	// Seed DiskPressure at False so the node never sits at Unknown (which
	// hides a full guest disk). The heartbeat's probe — see
	// applyDiskPressure — flips it to True when a guest volume fills.
	if !hasCondition(node.Status.Conditions, corev1.NodeDiskPressure) {
		setCondition(&node.Status.Conditions, corev1.NodeDiskPressure, corev1.ConditionFalse, "TartKubeletHasSufficientDisk", "")
	}

	node.Status.NodeInfo.OperatingSystem = "darwin"
	node.Status.NodeInfo.Architecture = "arm64"
	node.Status.NodeInfo.KubeletVersion = "tart-kubelet-v0"
	node.Status.NodeInfo.ContainerRuntimeVersion = "tart"
	if m.runtimeVersion != "" {
		node.Status.NodeInfo.ContainerRuntimeVersion = "tart://" + m.runtimeVersion
	}

	if m.NodeIP != "" {
		// Replace, not merge: a kubelet restart with a new NodeIP
		// (Tailscale daemon reassigns the CGNAT slot, operator flips
		// --node-ip-source, etc.) must overwrite the stale entry so
		// kube-state-metrics + Node-role scrapers don't keep dialing
		// the previous address.
		node.Status.Addresses = []corev1.NodeAddress{
			{Type: corev1.NodeInternalIP, Address: m.NodeIP},
			{Type: corev1.NodeHostName, Address: m.NodeName},
		}
	}
}

func hasTaint(taints []corev1.Taint, key string) bool {
	for _, t := range taints {
		if t.Key == key {
			return true
		}
	}
	return false
}

func hasCondition(conds []corev1.NodeCondition, t corev1.NodeConditionType) bool {
	for _, c := range conds {
		if c.Type == t {
			return true
		}
	}
	return false
}

func setCondition(conds *[]corev1.NodeCondition, t corev1.NodeConditionType, s corev1.ConditionStatus, reason, message string) {
	now := metav1.Now()
	for i, c := range *conds {
		if c.Type == t {
			if c.Status != s {
				(*conds)[i].LastTransitionTime = now
			}
			(*conds)[i].Status = s
			(*conds)[i].Reason = reason
			(*conds)[i].Message = message
			(*conds)[i].LastHeartbeatTime = now
			return
		}
	}
	*conds = append(*conds, corev1.NodeCondition{
		Type:               t,
		Status:             s,
		Reason:             reason,
		Message:            message,
		LastHeartbeatTime:  now,
		LastTransitionTime: now,
	})
}

func (m *Maintainer) decidePrewarm(ctx context.Context, created bool) {
	if m.PrewarmGate != nil {
		m.PrewarmGate.decide(ctx, created)
	}
}

func (m *Maintainer) readRuntimeVersion(ctx context.Context) {
	if m.RuntimeVersion == nil {
		return
	}
	version, err := m.RuntimeVersion(ctx)
	if err != nil {
		log.FromContext(ctx).Error(err, "read tart version")
		return
	}
	m.runtimeVersion = version
}
