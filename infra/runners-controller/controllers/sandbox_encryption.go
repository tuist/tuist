package controllers

import (
	"context"
	"fmt"
	"sort"
	"strings"
	"time"

	"github.com/go-logr/logr"
	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"
)

// The sandbox encryption rollout moves the Linux fleet's /data/sandboxes onto
// the encrypted volume one node at a time, the runbook operators followed by
// hand (infra/sandboxd/AGENTS.md, encryptedData). It is off unless
// --sandbox-encryption-rollout is set, and it only ever advances: a step it
// cannot confirm marks the node failed and stops the rollout for a person.
//
// Progress lives on the Node, so a restarted or re-elected controller picks
// it up where it was:
//
//	draining   sandboxEncryptionMaintenance is set, so the agent daemon's
//	           grant asks for a reclaim (planSandboxAllocation) and the server
//	           pauses and archives its sandboxes. The node is NOT cordoned:
//	           CI and the remote execution worker keep running there. The
//	           server's encryption drain (Archives.encryption_drain/1) must
//	           report the node empty, errored rows included.
//	           A node whose sandboxd Pod is missing or not Ready meanwhile
//	           (a DaemonSet rollout replaced it) is cordoned until it is
//	           back, as below.
//	encrypting the node is cordoned, the opt-in label set and the node's
//	           sandboxd Pod deleted. In maintenance the daemon holds only its
//	           floor, and nothing counts a Pod that is not bound yet, so
//	           without the cordon a queued CI runner takes the room the
//	           replacement needs and the daemon (which never preempts CI)
//	           waits for that job. DaemonSet Pods tolerate the cordon and
//	           running jobs keep running; the runners-controller retires
//	           the node's idle runners, as for any cordon. The rollout
//	           uncordons only nodes it cordoned
//	           (sandboxEncryptionCordonedAnnotation), once verifying ends.
//	           Its data-key init container clears the plaintext caches,
//	           creates the volume and mounts it. Once it has, the template
//	           installer Pods started before are deleted so a new one seeds
//	           the volume: the daemon exits without a template, so it is
//	           Ready only after that.
//	verifying  the node must reconnect with a ready template.
//	done       the maintenance annotation is removed.
//	failed     a step timed out or found something unexpected. Nothing else
//	           moves until a person resumes it: remove the phase annotation
//	           on a node that is not labeled yet, or set a labeled one back
//	           to encrypting (since now) and delete its sandboxd Pod.
const (
	// dataKeyContainer is sandboxd's init container that mounts the volume.
	dataKeyContainer = "data-key"

	sandboxEncryptionPhaseAnnotation  = "tuist.dev/sandbox-encryption-phase"
	sandboxEncryptionSinceAnnotation  = "tuist.dev/sandbox-encryption-since"
	sandboxEncryptionReasonAnnotation = "tuist.dev/sandbox-encryption-reason"
	// sandboxEncryptionMaintenance keeps agent sandboxes off a node and has
	// the server move the ones it holds, without touching CI or remote
	// execution, unlike a cordon.
	sandboxEncryptionMaintenance = "tuist.dev/sandbox-maintenance"
	// sandboxEncryptionCordonedAnnotation marks a cordon the rollout set, so
	// it never lifts one a person or Cluster API set.
	sandboxEncryptionCordonedAnnotation = "tuist.dev/sandbox-encryption-cordoned"

	phaseDraining   = "draining"
	phaseEncrypting = "encrypting"
	phaseVerifying  = "verifying"
	phaseDone       = "done"
	phaseFailed     = "failed"

	sandboxTemplateComponent = "sandbox-template"
)

// SandboxEncryptionDrain is the server's answer for one node.
type SandboxEncryptionDrain struct {
	Reclaiming    bool     `json:"reclaiming"`
	ArchiveTier   bool     `json:"archive_tier"`
	Connected     bool     `json:"connected"`
	TemplateReady bool     `json:"template_ready"`
	Blocking      []string `json:"blocking"`
	Empty         bool     `json:"empty"`
}

// SandboxEncryptionServer is the slice of the server the rollout needs.
type SandboxEncryptionServer interface {
	EncryptionDrain(ctx context.Context, node string) (*SandboxEncryptionDrain, error)
}

// SandboxEncryptionRollout drives the rollout. Start runs it as a
// leader-elected manager Runnable.
type SandboxEncryptionRollout struct {
	Client client.Client
	// Reader reads uncached: the manager caches only the runners namespace.
	Reader             client.Reader
	Server             SandboxEncryptionServer
	SandboxesNamespace string
	// NodeLabel is encryptedData.nodeLabel: the data-key init container
	// creates the volume only on nodes labeled <NodeLabel>=true.
	NodeLabel string
	// MacOSStoreLabel, when set, adds the macOS hosts serving sandboxes: a
	// host labelled <MacOSStoreLabel>=encrypted moves its sandbox store onto
	// an encrypted APFS volume (infra/tart-kubelet/macos-sandboxes.md).
	MacOSStoreLabel string
	Interval        time.Duration
	// DrainTimeout bounds how long a node may hold sandboxes (a turn that
	// never ends, an errored row) before the rollout stops for a person.
	DrainTimeout time.Duration
	// StepTimeout bounds encrypting and verifying.
	StepTimeout time.Duration
	// Settle is the pause after a node finishes before the next starts.
	Settle time.Duration
	Now    func() time.Time
}

func (r *SandboxEncryptionRollout) NeedLeaderElection() bool { return true }

func (r *SandboxEncryptionRollout) Start(ctx context.Context) error {
	logger := log.FromContext(ctx).WithName("sandbox-encryption")
	ticker := time.NewTicker(r.Interval)
	defer ticker.Stop()
	for {
		if err := r.Step(ctx); err != nil {
			logger.Error(err, "sandbox encryption rollout step")
		}
		select {
		case <-ctx.Done():
			return nil
		case <-ticker.C:
		}
	}
}

func (r *SandboxEncryptionRollout) now() time.Time {
	if r.Now != nil {
		return r.Now()
	}
	return time.Now()
}

// Step advances the rollout by at most one transition.
func (r *SandboxEncryptionRollout) Step(ctx context.Context) error {
	logger := log.FromContext(ctx).WithName("sandbox-encryption")
	if r.NodeLabel == "" || r.SandboxesNamespace == "" {
		return fmt.Errorf("sandbox encryption rollout needs a node label and the sandboxes namespace")
	}
	nodes, daemons, err := r.fleet(ctx)
	if err != nil {
		return err
	}
	var lastDone time.Time
	for _, node := range nodes {
		phase := node.Annotations[sandboxEncryptionPhaseAnnotation]
		active := phase == phaseDraining || phase == phaseEncrypting || phase == phaseVerifying
		if !active && node.Annotations[sandboxEncryptionCordonedAnnotation] == "true" {
			_, err := r.holdRoom(ctx, logger, node, false)
			return err
		}
		switch phase {
		case phaseFailed:
			logger.Info("rollout stopped on a failed node; remove its phase annotation to continue",
				"node", node.Name, "reason", node.Annotations[sandboxEncryptionReasonAnnotation])
			return nil
		case phaseDraining, phaseEncrypting, phaseVerifying:
			daemon := daemons[node.Name]
			// A macOS host converts in place: its CI keeps running and its
			// control Pod is never replaced, so it needs no room held.
			hold := !isDarwin(node) && (phase != phaseDraining || !podReady(daemon))
			if changed, err := r.holdRoom(ctx, logger, node, hold); changed || err != nil {
				return err
			}
			return r.advance(ctx, logger, node, phase, daemon)
		case phaseDone:
			if since, ok := annotationTime(node, sandboxEncryptionSinceAnnotation); ok && since.After(lastDone) {
				lastDone = since
			}
		}
	}
	if !lastDone.IsZero() && r.now().Sub(lastDone) < r.Settle {
		return nil
	}
	return r.begin(ctx, logger, nodes, daemons)
}

// fleet returns the nodes running an agent sandbox daemon, by name, and
// each one's daemon Pod.
func (r *SandboxEncryptionRollout) fleet(ctx context.Context) ([]*corev1.Node, map[string]*corev1.Pod, error) {
	var pods corev1.PodList
	if err := r.Reader.List(ctx, &pods, client.InNamespace(r.SandboxesNamespace), client.MatchingLabels{sandboxdLabel: "true"}); err != nil {
		return nil, nil, err
	}
	if r.MacOSStoreLabel != "" {
		var controls corev1.PodList
		if err := r.Reader.List(ctx, &controls, client.InNamespace(r.SandboxesNamespace), client.MatchingLabels{macosSandboxRole: "control"}); err != nil {
			return nil, nil, err
		}
		pods.Items = append(pods.Items, controls.Items...)
	}
	daemons := map[string]*corev1.Pod{}
	for i := range pods.Items {
		pod := &pods.Items[i]
		if pod.Spec.NodeName != "" && pod.DeletionTimestamp == nil {
			daemons[pod.Spec.NodeName] = pod
		}
	}
	var list corev1.NodeList
	if err := r.Reader.List(ctx, &list); err != nil {
		return nil, nil, err
	}
	var nodes []*corev1.Node
	for i := range list.Items {
		node := &list.Items[i]
		// A node mid-rollout has no daemon while its Pod is recreated.
		if _, ok := daemons[node.Name]; ok || node.Annotations[sandboxEncryptionPhaseAnnotation] != "" {
			nodes = append(nodes, node)
		}
	}
	sort.Slice(nodes, func(i, j int) bool { return nodes[i].Name < nodes[j].Name })
	return nodes, daemons, nil
}

// begin starts the next node: the healthy, unencrypted one the server finds
// holding the least, while at least one other node stays healthy.
func (r *SandboxEncryptionRollout) begin(ctx context.Context, logger logr.Logger, nodes []*corev1.Node, daemons map[string]*corev1.Pod) error {
	healthy := map[bool]int{}
	var candidates []*corev1.Node
	for _, node := range nodes {
		if !encryptionNodeHealthy(node) {
			continue
		}
		healthy[isDarwin(node)]++
		if !r.optedIn(node) && node.Annotations[sandboxEncryptionPhaseAnnotation] == "" && podReady(daemons[node.Name]) {
			candidates = append(candidates, node)
		}
	}
	var best *corev1.Node
	bestBlocking := -1
	for _, node := range candidates {
		// Each platform keeps another healthy node for its sandboxes.
		if healthy[isDarwin(node)] < 2 {
			logger.Info("not starting a node: its platform would have no other healthy sandbox node", "node", node.Name)
			continue
		}
		drain, err := r.Server.EncryptionDrain(ctx, node.Name)
		if err != nil {
			return err
		}
		if !drain.ArchiveTier {
			logger.Info("not starting a node: the server's archive tier is off, so paused sandboxes cannot leave")
			return nil
		}
		if bestBlocking < 0 || len(drain.Blocking) < bestBlocking {
			best, bestBlocking = node, len(drain.Blocking)
		}
	}
	if best == nil {
		return nil
	}
	logger.Info("draining sandboxes off a node to encrypt it", "node", best.Name, "holding", bestBlocking)
	return r.setPhase(ctx, best, phaseDraining, "", map[string]*string{sandboxEncryptionMaintenance: ptrTo("true")}, nil, false)
}

func (r *SandboxEncryptionRollout) advance(ctx context.Context, logger logr.Logger, node *corev1.Node, phase string, daemon *corev1.Pod) error {
	since, _ := annotationTime(node, sandboxEncryptionSinceAnnotation)
	elapsed := r.now().Sub(since)
	switch phase {
	case phaseDraining:
		drain, err := r.Server.EncryptionDrain(ctx, node.Name)
		if err != nil {
			return err
		}
		if !drain.Empty {
			if elapsed > r.DrainTimeout {
				return r.fail(ctx, logger, node, "drain did not finish: "+strings.Join(drain.Blocking, "; "))
			}
			logger.Info("waiting for the node's sandboxes to leave", "node", node.Name, "blocking", drain.Blocking)
			return nil
		}
		if daemon == nil {
			return r.fail(ctx, logger, node, "drained node has no sandboxd Pod")
		}
		if isDarwin(node) {
			logger.Info("host drained; opting its sandbox store in", "node", node.Name)
			return r.setPhase(ctx, node, phaseEncrypting, "", nil, map[string]*string{r.MacOSStoreLabel: ptrTo(macOSStoreEncrypted)}, false)
		}
		logger.Info("node drained; cordoning it, opting it in and restarting its sandbox daemon", "node", node.Name)
		if err := r.setPhase(ctx, node, phaseEncrypting, "", nil, map[string]*string{r.NodeLabel: ptrTo("true")}, true); err != nil {
			return err
		}
		return client.IgnoreNotFound(r.Client.Delete(ctx, daemon, client.Preconditions{UID: &daemon.UID}))
	case phaseEncrypting:
		if isDarwin(node) {
			return r.convertMacOS(ctx, logger, node, elapsed)
		}
		// A daemon created before the label was set must not count.
		if daemon != nil && !daemon.CreationTimestamp.Time.Before(since) {
			// The daemon exits without a template, and the installer seeded
			// the plaintext directory the volume now covers. So once the
			// volume is mounted, restart the installers that started before
			// it; the new one seeds the volume. Not earlier: the installer
			// also starts on a plaintext directory that is not yet empty.
			if mounted, ok := volumeMountedAt(daemon); ok {
				templates, err := r.templatePods(ctx, node.Name)
				if err != nil {
					return err
				}
				for _, pod := range templates {
					if pod.CreationTimestamp.Time.After(mounted) {
						continue
					}
					logger.Info("restarting the template installer so it seeds the encrypted volume", "node", node.Name, "pod", pod.Name)
					if err := client.IgnoreNotFound(r.Client.Delete(ctx, pod, client.Preconditions{UID: &pod.UID})); err != nil {
						return err
					}
				}
			}
		}
		if daemon == nil || daemon.CreationTimestamp.Time.Before(since) || !podReady(daemon) {
			if elapsed > r.StepTimeout {
				return r.fail(ctx, logger, node, "sandbox daemon did not come back on the encrypted volume")
			}
			return nil
		}
		return r.setPhase(ctx, node, phaseVerifying, "", nil, nil, false)
	case phaseVerifying:
		drain, err := r.Server.EncryptionDrain(ctx, node.Name)
		if err != nil {
			return err
		}
		if drain.Connected && drain.TemplateReady && podReady(daemon) {
			logger.Info("node encrypted; returning it to sandboxes", "node", node.Name)
			return r.setPhase(ctx, node, phaseDone, "", map[string]*string{sandboxEncryptionMaintenance: nil}, nil, false)
		}
		if elapsed > r.StepTimeout {
			return r.fail(ctx, logger, node, "node did not reconnect with a ready template")
		}
	}
	return nil
}

func (r *SandboxEncryptionRollout) templatePods(ctx context.Context, nodeName string) ([]*corev1.Pod, error) {
	var pods corev1.PodList
	if err := r.Reader.List(ctx, &pods, client.InNamespace(r.SandboxesNamespace),
		client.MatchingLabels{"app.kubernetes.io/component": sandboxTemplateComponent}); err != nil {
		return nil, err
	}
	var out []*corev1.Pod
	for i := range pods.Items {
		if pods.Items[i].Spec.NodeName == nodeName {
			out = append(out, &pods.Items[i])
		}
	}
	return out, nil
}

func (r *SandboxEncryptionRollout) fail(ctx context.Context, logger logr.Logger, node *corev1.Node, reason string) error {
	logger.Info("sandbox encryption rollout stopped", "node", node.Name, "reason", reason)
	// The maintenance annotation stays: nothing should land on a node in an
	// unknown state.
	return r.setPhase(ctx, node, phaseFailed, reason, nil, nil, false)
}

// setPhase merge-patches the node's phase, its start time and any other
// annotations and labels (nil removes one), conditional on the version read.
// With hold, it also cordons a schedulable node in the same patch.
func (r *SandboxEncryptionRollout) setPhase(ctx context.Context, node *corev1.Node, phase, reason string, annotations, labels map[string]*string, hold bool) error {
	all := map[string]*string{
		sandboxEncryptionPhaseAnnotation: ptrTo(phase),
		sandboxEncryptionSinceAnnotation: ptrTo(r.now().UTC().Format(time.RFC3339)),
	}
	if reason != "" {
		all[sandboxEncryptionReasonAnnotation] = ptrTo(reason)
	}
	for k, v := range annotations {
		all[k] = v
	}
	patched := node.DeepCopy()
	if hold && !node.Spec.Unschedulable {
		patched.Spec.Unschedulable = true
		all[sandboxEncryptionCordonedAnnotation] = ptrTo("true")
	}
	applyStringMap(&patched.Annotations, all)
	applyStringMap(&patched.Labels, labels)
	err := r.Client.Patch(ctx, patched, client.MergeFromWithOptions(node, client.MergeFromWithOptimisticLock{}))
	if apierrors.IsConflict(err) {
		return nil // the next step rereads the node
	}
	return err
}

// holdRoom cordons a schedulable node the rollout needs room on (hold) and
// lifts a cordon it set once it no longer does. It reports whether it
// patched the node, so the caller rereads it before going on.
func (r *SandboxEncryptionRollout) holdRoom(ctx context.Context, logger logr.Logger, node *corev1.Node, hold bool) (bool, error) {
	marked := node.Annotations[sandboxEncryptionCordonedAnnotation] == "true"
	patched := node.DeepCopy()
	switch {
	case hold && !marked && !node.Spec.Unschedulable:
		logger.Info("cordoning the node so its sandbox daemon keeps room to start", "node", node.Name)
		patched.Spec.Unschedulable = true
		applyStringMap(&patched.Annotations, map[string]*string{sandboxEncryptionCordonedAnnotation: ptrTo("true")})
	case !hold && marked:
		logger.Info("lifting the rollout's cordon", "node", node.Name)
		patched.Spec.Unschedulable = false
		applyStringMap(&patched.Annotations, map[string]*string{sandboxEncryptionCordonedAnnotation: nil})
	default:
		return false, nil
	}
	err := r.Client.Patch(ctx, patched, client.MergeFromWithOptions(node, client.MergeFromWithOptimisticLock{}))
	if apierrors.IsConflict(err) {
		return true, nil
	}
	return true, err
}

func applyStringMap(target *map[string]string, values map[string]*string) {
	if len(values) == 0 {
		return
	}
	if *target == nil {
		*target = map[string]string{}
	}
	for k, v := range values {
		if v == nil {
			delete(*target, k)
		} else {
			(*target)[k] = *v
		}
	}
}

func encryptionNodeHealthy(node *corev1.Node) bool {
	if node.Spec.Unschedulable || isReserved(node) || hasDiskGuardTaint(node) {
		return false
	}
	for _, c := range node.Status.Conditions {
		if c.Type == corev1.NodeReady && c.Status != corev1.ConditionTrue {
			return false
		}
		if (c.Type == corev1.NodeDiskPressure || c.Type == corev1.NodeMemoryPressure) && c.Status == corev1.ConditionTrue {
			return false
		}
	}
	return true
}

func hasSandboxMaintenance(node *corev1.Node) bool {
	return node.Annotations[sandboxEncryptionMaintenance] == "true"
}

// volumeMountedAt reports when the daemon's data-key init container, which
// creates or opens the encrypted volume and mounts it, finished successfully.
func volumeMountedAt(pod *corev1.Pod) (time.Time, bool) {
	for _, cs := range pod.Status.InitContainerStatuses {
		if cs.Name == dataKeyContainer && cs.State.Terminated != nil && cs.State.Terminated.ExitCode == 0 {
			return cs.State.Terminated.FinishedAt.Time, true
		}
	}
	return time.Time{}, false
}

func podReady(pod *corev1.Pod) bool {
	if pod == nil || pod.DeletionTimestamp != nil {
		return false
	}
	for _, c := range pod.Status.Conditions {
		if c.Type == corev1.PodReady {
			return c.Status == corev1.ConditionTrue
		}
	}
	return false
}

// macOSStoreEncrypted is the MacOSStoreLabel value that opts a host in, and
// macOSStoreEncryptedLabel the label tart-kubelet advertises once its store is
// the encrypted volume.
const (
	macOSStoreEncrypted      = "encrypted"
	macOSStoreEncryptedLabel = "tuist.dev/macos-sandbox-store-encrypted"
)

func isDarwin(node *corev1.Node) bool { return node.Labels[corev1.LabelOSStable] == "darwin" }

// optedIn reports whether the node already carries its platform's opt-in.
func (r *SandboxEncryptionRollout) optedIn(node *corev1.Node) bool {
	if isDarwin(node) {
		return node.Labels[r.MacOSStoreLabel] == macOSStoreEncrypted
	}
	return node.Labels[r.NodeLabel] == "true"
}

// convertMacOS waits for an opted-in host to convert its store, which it does
// in place once no sandbox or warm VM is left. A host waiting to convert
// takes no new warm VMs, and the server reported its sandboxes gone, so its
// warm Pods are unclaimed: they are deleted, as an idle runner's are.
func (r *SandboxEncryptionRollout) convertMacOS(ctx context.Context, logger logr.Logger, node *corev1.Node, elapsed time.Duration) error {
	if node.Labels[macOSStoreEncryptedLabel] == "true" {
		return r.setPhase(ctx, node, phaseVerifying, "", nil, nil, false)
	}
	if elapsed > r.StepTimeout {
		return r.fail(ctx, logger, node, "host did not convert its sandbox store")
	}
	var pods corev1.PodList
	// The client caches the runners namespace, where warm Pods live.
	if err := r.Client.List(ctx, &pods, client.MatchingLabels{podtemplate.MacosSandboxWarmLabel: "true"}); err != nil {
		return err
	}
	for i := range pods.Items {
		pod := &pods.Items[i]
		if pod.Spec.NodeName != node.Name || pod.DeletionTimestamp != nil {
			continue
		}
		logger.Info("deleting a warm sandbox VM so the host can convert its store", "node", node.Name, "pod", pod.Name)
		if err := client.IgnoreNotFound(r.Client.Delete(ctx, pod, client.Preconditions{UID: &pod.UID})); err != nil {
			return err
		}
	}
	return nil
}

func annotationTime(node *corev1.Node, key string) (time.Time, bool) {
	t, err := time.Parse(time.RFC3339, node.Annotations[key])
	return t, err == nil
}

func ptrTo(s string) *string { return &s }

// ScalingDrainServer adapts the scaling client to SandboxEncryptionServer.
type ScalingDrainServer struct {
	Client interface {
		EncryptionDrain(ctx context.Context, node string, out any) error
	}
}

func (s ScalingDrainServer) EncryptionDrain(ctx context.Context, node string) (*SandboxEncryptionDrain, error) {
	var drain SandboxEncryptionDrain
	if err := s.Client.EncryptionDrain(ctx, node, &drain); err != nil {
		return nil, err
	}
	return &drain, nil
}
