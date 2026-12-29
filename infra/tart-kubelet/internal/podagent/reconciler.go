// Package podagent watches Pods scheduled to this Node and translates
// them into Tart VMs. Pod ↔ VM is 1:1; multi-container Pods are
// rejected at admission time (init containers, sidecars, ephemeral
// containers all unsupported on this runtime).
package podagent

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/tools/record"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/builder"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/controller/controllerutil"
	"sigs.k8s.io/controller-runtime/pkg/event"
	"sigs.k8s.io/controller-runtime/pkg/handler"
	"sigs.k8s.io/controller-runtime/pkg/log"
	"sigs.k8s.io/controller-runtime/pkg/predicate"
	"sigs.k8s.io/controller-runtime/pkg/source"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/envresolver"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/macosandbox"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/satoken"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
)

// PodFinalizer blocks API-server deletion of a Pod until tart-kubelet
// has stopped + deleted the underlying Tart VM. Without it, kubectl
// force-delete (gracePeriodSeconds=0) or a reconciler crash mid-Stop
// orphans the VM: kubectl reports the Pod gone while the VM keeps
// running on the host until GC sweeps it. The standard finalizer
// pattern lets us guarantee VM teardown completes before the Pod
// disappears from the API server's perspective.
const (
	PodFinalizer = "tart-kubelet.tuist.dev/vm-cleanup"

	vncSessionIDAnnotation      = "tuist.dev/vnc-session-id"
	vncRelayTokenHashAnnotation = "tuist.dev/vnc-relay-token-hash"
	vncStateAnnotation          = "tuist.dev/vnc-state"
	vncRelayHostAnnotation      = "tuist.dev/vnc-relay-host"
	vncRelayPortAnnotation      = "tuist.dev/vnc-relay-port"
	vncRelayReadyAtAnnotation   = "tuist.dev/vnc-relay-ready-at"

	// Guest liveness, published for the runners-controller: the state
	// dispatch-poll.sh last reported and when it last reported it. The
	// controller reads these to decide whether a darwin Pod is warm
	// capacity it can actually dispatch to — see isWarmCapacity in
	// infra/runners-controller. Their absence is meaningful and must
	// stay that way: see publishRunnerHeartbeat.
	runnerHeartbeatStateAnnotation = "tuist.dev/runner-heartbeat-state"
	runnerHeartbeatAtAnnotation    = "tuist.dev/runner-heartbeat-at"
)

// heartbeatRepublishInterval throttles how often an advancing beat is
// written back to the API server. The guest beats every couple of
// seconds and this reconciler runs every 30, so republishing on every
// observation would mean a Pod write per Pod per reconcile, purely to
// move a timestamp nobody reads at that resolution. A state change is
// always published immediately; only the timestamp is throttled.
//
// The cost is staleness the consumer has to absorb: a healthy Pod's
// published beat can lag the guest's real one by this interval plus a
// reconcile period. The controller's staleness threshold is set well
// above that sum.
const heartbeatRepublishInterval = 60 * time.Second

// Reconciler is the controller-runtime reconciler for Pods on this
// Node. The cached client here is fine: the manager runs a single
// Pods informer that we filter by NodeName.
//
// The Resolver inside is pre-wired with the manager's APIReader so
// Secret/ConfigMap reads bypass the cache (no cluster-wide Secrets
// informer just to read a few refs per Pod).
type Reconciler struct {
	CachedClient client.Client
	NodeName     string
	// NodeIP is the routable address of the Mac mini host. Pods that
	// opt into scraping via the `prometheus.io/scrape` annotation
	// advertise this IP as their PodIP and run a host-side forwarder
	// here on the annotated port — keeping Alloy's existing pod-IP
	// based autodiscovery working without a route into the Tart VM's
	// NAT-private network. Empty when discovery failed at boot; the
	// forwarder + PodIP rewrite both no-op in that case so the rest
	// of the reconciler still functions.
	NodeIP string

	// ScrapeAllowedCIDRs restricts which client addresses the
	// per-Pod host-side forwarders (metrics and VNC relays) accept.
	// NodeIP can in practice be a public IP on Scaleway, so the bind
	// address alone isn't a security boundary; this allowlist is.
	// Empty defers to DefaultScrapeAllowedCIDRs at forwarder construction.
	ScrapeAllowedCIDRs []*net.IPNet

	// VNCControlDir is the host-local control/state directory for
	// interactive access. Creating a legacy operator request file at
	// `requests/<namespace>_<pod>` or stamping the server-owned Pod
	// request annotation opens a relay for that runner Pod; removing both
	// closes the relay. tart-kubelet writes host-control state under
	// `state/` with 0600 permissions and reports server-consumable no-auth
	// relay coordinates through Pod annotations. Empty disables VNC relay
	// control.
	VNCControlDir string
	// VNCRelayHost overrides the host written to server-facing VNC relay
	// annotations. Empty falls back to NodeIP.
	VNCRelayHost string
	// VNCRelayPort pins the host-side VNC relay port. 0 uses an
	// ephemeral port, matching the per-request relay default.
	//
	// When VNCRelayPortCount > 1 this is the BASE of a contiguous
	// range rather than a single port.
	VNCRelayPort int

	// VNCRelayPortCount is how many contiguous ports from VNCRelayPort
	// a relay may bind. 0 or 1 means the single pinned port, which is
	// the historical behaviour.
	//
	// A pinned port is a per-HOST resource but a relay is a per-POD
	// one, so a host running more than one guest needs more than one
	// port or the second guest's relay fails to bind and interactive
	// sessions silently stop working on half the fleet. The range is
	// walked in order and the first port that binds wins; the OS is
	// the authority on what is free, so there is no allocation table
	// to keep in sync with reality across restarts.
	//
	// Callers must declare every port in the range on whatever fronts
	// the host (the per-Mac Tailscale egress Service). Downstream
	// consumers already read the ACTUAL bound port out of the
	// listener (writeVNCState) and republish it on the
	// tuist.dev/vnc-relay-port Pod annotation, so nothing besides the
	// bind needs to know which port a given Pod won.
	//
	// Ignored when VNCRelayPort is 0: an ephemeral relay has the whole
	// ephemeral range and never collides.
	VNCRelayPortCount int

	Tart     *tart.Client
	Resolver *envresolver.Resolver
	Store    *Store

	// TokenMinter mints projected ServiceAccount tokens for Pods
	// whose Spec.AutomountServiceAccountToken is true. Optional —
	// when nil, no token is staged (the env file is the only file
	// shared into the VM).
	TokenMinter satoken.Minter

	// GC reclaims disk when a Tart pull errors with no-space. Optional
	// — when nil, the reconciler just surfaces the error.
	GC *Collector

	CustomVolumes *CustomVolumes
	// ActionsCache tells runner guests this host serves their Actions cache.
	ActionsCache bool
	// Prefetch learns the server's endpoint from runner Pods; nil without custom volumes.
	Prefetch *PrefetchPoller

	// Recorder emits Pod Events (e.g. "CreatingVM") so the
	// Scheduled→Running gap — previously a silent dead zone with no
	// events between the scheduler placing the Pod and the VM getting
	// an IP — is visible in `kubectl describe`. Optional; nil skips
	// event emission.
	Recorder record.EventRecorder

	// Images picks where a golden base's image is pulled from: a rack image
	// cache that holds it (`--image-mirror`), else the image's own registry.
	// Nil pulls every image from its own registry.
	Images *ImageSources

	// HostDisk, when set, records that the host holds a golden, which the
	// prewarm gate reads to tell an erased disk from an idle one.
	HostDisk *HostDisk

	// goldenMu guards the maps below. goldenLocks serializes golden-base
	// materialization per golden so the prewarmer and a Pod's background
	// pull never both run the one-time pull+clone (the second `tart clone`
	// would fail "VM exists"). goldenWaiters are the Pods to re-enqueue when
	// a golden's lock is released, goldenPulled the start of a background
	// pull that landed and that no Pod has cloned from yet, and
	// goldenFailures the last background pull that failed.
	goldenMu       sync.Mutex
	goldenLocks    map[string]*sync.Mutex
	goldenWaiters  map[string]map[types.NamespacedName]struct{}
	goldenPulled   map[string]time.Time
	goldenFailures map[string]goldenFailure

	// pullMu keeps one golden materialization running on the host at a
	// time, as the single reconcile worker did when pulls ran inside it: a
	// golden is tens of GB, and two at once could fill the disk.
	pullMu sync.Mutex

	// now is the clock for the golden retry interval. Nil uses time.Now.
	now func() time.Time

	// accessWaits counts the 403s each Pod met in a row while its node
	// access grant had not landed (nodeAccessRetry).
	accessMu    sync.Mutex
	accessWaits map[types.UID]int

	// requeueEvents re-enqueues a Pod whose readiness probe result changed
	// or whose golden base finished materializing, without waiting for the
	// periodic requeue. Nil outside a manager (tests); sends never block.
	requeueEvents chan event.GenericEvent
}

// goldenFailure is a background golden pull that failed, reported to the
// Pods that wait on it until goldenRetryInterval has passed.
type goldenFailure struct {
	err error
	at  time.Time
}

// MetricsScrapeAnnotation is the pod annotation that tells
// tart-kubelet to expose the Pod's metrics endpoint on the host so
// in-cluster scrapers (Alloy, kube-prometheus-stack, etc.) can reach
// it. Mirrors the convention the rest of the Tuist Helm chart uses
// for Linux Pods, which is also what the Grafana k8s-monitoring
// chart's annotationAutodiscovery is configured to look for.
const MetricsScrapeAnnotation = "prometheus.io/scrape"

// MetricsPortAnnotation is the pod annotation declaring which port
// inside the Pod (= inside the Tart VM) serves /metrics. The
// host-side forwarder listens on the same port number on
// 0.0.0.0:<port>, so a Pod's annotated port doubles as the host
// listen port — at most one VM-pod runs per Mac mini in steady
// state (topologySpread on the Pod), making collisions a non-issue.
const MetricsPortAnnotation = "prometheus.io/port"

// SetupWithManager wires the reconciler with two predicates:
//   - NodeName match: only Pods k8s scheduled here.
//   - Handleable shape: skip multi-container / init / ephemeral Pods.
//     DaemonSets from kube-system land on this Node anyway (they
//     tolerate every taint); we don't want them in our reconcile
//     queue spamming TartCreateFailed events.
func (r *Reconciler) SetupWithManager(mgr ctrl.Manager) error {
	r.requeueEvents = make(chan event.GenericEvent, 64)
	return ctrl.NewControllerManagedBy(mgr).
		For(&corev1.Pod{}, builder.WithPredicates(predicate.NewPredicateFuncs(func(o client.Object) bool {
			pod, ok := o.(*corev1.Pod)
			if !ok || pod.Spec.NodeName != r.NodeName {
				return false
			}
			return podIsHandled(pod)
		}))).
		WatchesRawSource(source.Channel(r.requeueEvents, &handler.EnqueueRequestForObject{})).
		Complete(r)
}

func (r *Reconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	logger := log.FromContext(ctx).WithValues("pod", req.NamespacedName)

	pod := &corev1.Pod{}
	if err := r.CachedClient.Get(ctx, req.NamespacedName, pod); err != nil {
		if apierrors.IsNotFound(err) {
			// API-server already removed the Pod (the only way this
			// fires today is if the Pod was created without our
			// finalizer or someone yanked it manually). Best-effort
			// VM cleanup still runs from the in-memory Store.
			r.deleteByKey(ctx, req.Namespace, req.Name)
			return ctrl.Result{}, nil
		}
		return ctrl.Result{}, err
	}

	// Native sandbox Pods are reconciled by the independent host service. Never
	// turn their control marker or resource reservation into an ordinary CI VM.
	// Warm sandbox VMs are runner-pool Pods the host service boots on the
	// sandbox runtime. Booting one as a CI VM would hand it the runner token.
	if pod.Labels[macosandbox.WarmLabel] == "true" {
		return ctrl.Result{}, nil
	}
	if pod.Labels[macosandbox.RoleLabel] != "" {
		if pod.Namespace != macosandbox.Namespace {
			return ctrl.Result{}, fmt.Errorf("sandbox Pod outside trusted namespace")
		}
		return ctrl.Result{RequeueAfter: 5 * time.Second}, nil
	}
	if !pod.DeletionTimestamp.IsZero() {

		// Pod is being deleted. Run VM teardown, then drop our
		// finalizer and force-complete the API object deletion. Order
		// matters: the Pod must not disappear from kubectl's view
		// while the VM is still running on the host.
		//
		// This branch must run BEFORE the terminal-phase early-return
		// below: when a Pod's VM exits cleanly we publish
		// Phase=Succeeded, and shortly after the owning controller
		// issues a Delete on it. Both conditions (terminal phase AND
		// DeletionTimestamp set) hold simultaneously from that moment
		// on. If the terminal-phase check ran first, the reconciler
		// would short-circuit and never remove the finalizer — Pods
		// would sit forever in `Terminating` with the finalizer
		// holding them open and the runners-controller's reap path
		// (which correctly skips Pods that already have a
		// DeletionTimestamp) unable to do anything about it. We
		// shipped exactly that bug for several days; the fix is the
		// ordering you see here.
		if waiting, err := r.drainPod(ctx, pod); err != nil {
			logger.Error(err, "guest drain failed; keeping the VM")
			return ctrl.Result{RequeueAfter: 5 * time.Second}, nil
		} else if waiting {
			return ctrl.Result{RequeueAfter: time.Second}, nil
		}
		hadVM := r.Store.Get(pod.Namespace, pod.Name) != nil
		teardownStart := time.Now()
		if err := r.deletePod(ctx, pod); err != nil {
			logger.Error(err, "delete failed; will retry")
			return ctrl.Result{RequeueAfter: 30 * time.Second}, nil
		}
		// The host's sandbox capacity check counts a deleted Pod until its
		// finalizer comes off just below, so this is when its VM slot is
		// free. On 2026-12-04 a create on larch b03 was refused 39 s after
		// the warm runner it waited for was retired, and nothing said how
		// long that runner's VM took to go.
		if hadVM {
			logger.Info("pod VM torn down",
				"teardown", time.Since(teardownStart).Round(time.Millisecond).String(),
				"sinceDeletion", time.Since(pod.DeletionTimestamp.Time).Round(time.Millisecond).String())
		}
		if err := r.completePodDeletion(ctx, pod); err != nil {
			if apierrors.IsConflict(err) || apierrors.IsNotFound(err) {
				return ctrl.Result{}, nil
			}
			logger.Error(err, "complete pod deletion; will retry")
			return ctrl.Result{RequeueAfter: 10 * time.Second}, nil
		}
		return ctrl.Result{}, nil
	}

	// Pod already moved to a terminal phase (we marked it Succeeded
	// after the VM exited, or someone else marked it Failed). Do
	// nothing here: re-running createPod would clone+boot a fresh
	// VM for a Pod the workload controller is about to garbage-
	// collect, and the watcher needs the Pod to stay in the
	// terminal phase long enough to observe the transition. Finalizer
	// removal happens via the DeletionTimestamp branch above the
	// moment the owning controller issues a Delete on the Pod.
	if pod.Status.Phase == corev1.PodSucceeded || pod.Status.Phase == corev1.PodFailed {
		return ctrl.Result{}, nil
	}

	// Add our finalizer on the first reconcile after admission so
	// the API server blocks the eventual deletion until our VM
	// teardown finishes. Idempotent — controllerutil.AddFinalizer
	// no-ops if the finalizer is already present.
	if controllerutil.AddFinalizer(pod, PodFinalizer) {
		if err := r.CachedClient.Update(ctx, pod); err != nil {
			if apierrors.IsConflict(err) {
				// Someone else updated the Pod; let the next
				// reconcile pick up the latest version.
				return ctrl.Result{Requeue: true}, nil
			}
			return ctrl.Result{}, fmt.Errorf("add finalizer: %w", err)
		}
		// Patch landed. Requeue explicitly instead of relying solely on
		// the watch to re-fire: a missed or delayed watch event would
		// otherwise leave the Pod Pending with no VM and nothing to
		// re-trigger provisioning until the informer's resync (hours) —
		// the stranded-Pending failure mode seen in prod.
		return ctrl.Result{Requeue: true}, nil
	}

	// If a previous reconcile recorded a RunHandle and the
	// `tart run` process has since exited, surface the right
	// terminal phase here. Two cases:
	//
	//   - `exitErr == nil` is the clean-shutdown path:
	//     dispatch-poll.sh ran a single GitHub Actions job and
	//     issued `shutdown -h now` in the guest, which propagates
	//     back as a zero-status `tart run`. That's a successful
	//     single-shot — PodSucceeded, not Failed. Counting it as
	//     Failed pollutes the failure telemetry and feeds spurious
	//     alerts.
	//   - `exitErr != nil` is the genuine failure path: the guest
	//     crashed 30s into a multi-minute boot, well past Run's 5s
	//     sanity window, or `tart run` itself died. PodFailed so
	//     the owning ReplicaSet schedules a replacement Pod with
	//     a fresh VM.
	//
	// Either way the host-side teardown is the same (delete the
	// Store entry); only the published Phase differs.
	if entry := r.Store.Get(pod.Namespace, pod.Name); entry != nil && entry.Run != nil {
		if exitErr, exited := entry.Run.Exited(); exited && immediateExit(entry) {
			// `tart run` died while starting (a missing Aqua session's
			// HostKey failure exits in under a second): retry the start on
			// the same Pod, keeping the clone, instead of failing the Pod.
			r.Store.Delete(pod.Namespace, pod.Name)
			err := fmt.Errorf("tart run %s exited immediately: %v (see %s)\n--- tart log tail ---\n%s",
				entry.VMName, exitErr, entry.Run.LogPath, entry.Run.LogTail(20))
			logger.Error(err, "create failed; will retry")
			_ = r.publishStatus(ctx, pod, &corev1.PodStatus{
				Phase:   corev1.PodPending,
				Message: err.Error(),
				Reason:  "TartCreateFailed",
			})
			return ctrl.Result{RequeueAfter: 30 * time.Second}, nil
		}
		if exitErr, exited := entry.Run.Exited(); exited {
			// Resolve the runner's exit and the time it happened before
			// deleteByKey, which removes <UserDataDir>/<vm> and takes the
			// status share (and the guest's report in it) with it.
			exitCode, exitReason := r.runnerTermination(entry, exitErr)
			finishedAt := runnerFinishedAt(entry)
			// Re-emit the guest's own log before deleteByKey takes the
			// status share with it. This is tart-kubelet's durable stdout,
			// which the host log shipper already tails, so the trail reaches
			// Loki without the shipper needing to discover per-VM shares.
			// Unconditional: exitCode does not discriminate here (a runner
			// that halted without taking a job reports 0 exactly like a
			// finished one), so gating on it would drop the cases worth
			// keeping.
			if tail := readRunnerLog(entry.StatusDir); tail != "" {
				logger.Info("runner log", "vm", entry.VMName, "runnerLog", tail)
			}
			logJobStart(ctx, entry)
			recordXcodeSelection(pod.Labels["tuist.dev/runner-pool"], entry.StatusDir)
			_ = r.deleteByKey(ctx, pod.Namespace, pod.Name)

			status := &corev1.PodStatus{Reason: "TartRunExited"}
			if exitErr == nil {
				logger.Info("tart run exited cleanly; marking pod succeeded",
					"vm", entry.VMName, "log", entry.Run.LogPath,
					"runnerExitCode", exitCode, "runnerExitReason", exitReason)
				status.Phase = corev1.PodSucceeded
				status.Message = fmt.Sprintf("tart run exited cleanly (see %s)", entry.Run.LogPath)
			} else {
				logger.Info("tart run exited with error; marking pod failed",
					"vm", entry.VMName, "log", entry.Run.LogPath, "err", exitErr,
					"runnerExitCode", exitCode, "runnerExitReason", exitReason)
				status.Phase = corev1.PodFailed
				status.Message = fmt.Sprintf("tart run exited: %v (see %s)", exitErr, entry.Run.LogPath)
			}
			status.StartTime = &entry.StartTS
			status.ContainerStatuses = terminatedContainerStatuses(
				pod, entry.VMName, entry.StartTS, finishedAt, exitCode, exitReason,
			)

			_ = r.publishStatus(ctx, pod, status)
			return ctrl.Result{}, nil
		}
	}

	err := r.createPod(ctx, pod)
	if !apierrors.IsForbidden(err) {
		r.nodeAccessGranted(pod.UID)
	}
	if err != nil {
		reason := "TartCreateFailed"
		switch {
		case errors.Is(err, errGoldenPulling):
			reason = "PullingImage"
			logger.Info("waiting for this host's golden base", "image", pod.Spec.Containers[0].Image)
		case errors.Is(err, errMirrorSyncing):
			reason = "ImageCacheSyncing"
			logger.Info("waiting for the rack image cache", "reason", err.Error())
		case apierrors.IsForbidden(err):
			// The operator grants a host the Secrets, ConfigMaps and
			// ServiceAccount tokens its Pods name once it sees the Pod bound
			// here (node access), which can trail this reconcile by a moment.
			// Ask again soon, backing off while the 403 lasts (the operator
			// is down, or the Pod names something it was not granted).
			retry := r.nodeAccessRetry(pod.UID)
			logger.Info("waiting for this node's access to the Pod's references", "reason", err.Error(), "retryIn", retry)
			_ = r.publishStatus(ctx, pod, &corev1.PodStatus{Phase: corev1.PodPending, Message: err.Error(), Reason: "WaitingForNodeAccess"})
			return ctrl.Result{RequeueAfter: retry}, nil
		default:
			logger.Error(err, "create failed; will retry")
		}
		// Surface the failure to the API server immediately so
		// `kubectl describe pod` shows it.
		_ = r.publishStatus(ctx, pod, &corev1.PodStatus{
			Phase:   corev1.PodPending,
			Message: err.Error(),
			Reason:  reason,
		})
		return ctrl.Result{RequeueAfter: 30 * time.Second}, nil
	}

	status, err := r.podStatus(ctx, pod)
	if err != nil || status == nil {
		return ctrl.Result{RequeueAfter: 10 * time.Second}, nil
	}
	if err := r.publishStatus(ctx, pod, status); err != nil {
		logger.Error(err, "status update")
		return ctrl.Result{RequeueAfter: 10 * time.Second}, nil
	}
	if err := r.publishRunnerHeartbeat(ctx, pod); err != nil {
		logger.Error(err, "publish runner heartbeat; will retry")
	}
	r.stopWedgedGuest(ctx, pod)
	r.logBootTiming(ctx, pod)
	return ctrl.Result{RequeueAfter: 30 * time.Second}, nil
}

// createPod is idempotent. The Store guards against double-creates,
// and the underlying `tart` calls are themselves idempotent (`pull`
// caches, `clone` errors if the VM exists — we detect via Store).
// The SetupWithManager predicate filters Pods that don't fit
// tart-kubelet's contract before they reach this method.
func (r *Reconciler) createPod(ctx context.Context, pod *corev1.Pod) error {
	// A runner Pod carries the server's dispatch URL, which is where the
	// prefetch poller lists the masters to prefetch. Observed before the Store
	// short-circuit so the Pods recoverState adopted after a restart teach it
	// too, not only the next Pod this host provisions.
	r.Prefetch.ObservePod(pod)

	if existing := r.Store.Get(pod.Namespace, pod.Name); existing != nil {
		return nil
	}

	// Mark the start of provisioning so the Scheduled→Running gap is no
	// longer a silent dead zone in `kubectl describe`. k8s aggregates
	// duplicate events, so a retried createPod doesn't spam.
	if r.Recorder != nil {
		r.Recorder.Event(pod, corev1.EventTypeNormal, "CreatingVM", "starting Tart VM provisioning (clone from golden base; pulls only on a new image digest)")
	}

	c := pod.Spec.Containers[0]
	pool := pod.Labels["tuist.dev/runner-pool"]
	if pool == "" {
		pool = "unknown"
	}
	env, err := r.Resolver.Resolve(ctx, pod, c)
	if err != nil {
		return fmt.Errorf("resolve env: %w", err)
	}

	// The runner image's node shim points a job's Actions cache at this host
	// while it answers (ActionsCache).
	if r.ActionsCache && pod.Labels[runnerPodLabel] == "true" {
		env["TUIST_ACTIONS_CACHE_URL"] = ActionsCacheGuestURL
	}

	// A pool can give its guests a bigger disk than the image's
	// (RunnerPoolSpec.PodDiskGB, rendered as this annotation), resized below.
	// TUIST_GUEST_DISK_GROW tells the guest whether to look for that space:
	// the look runs before the first poll and costs seconds of diskutil on a
	// disk the host never grew. The guest still looks when the variable is
	// missing, so an image newer than this host keeps growing its disk.
	diskGB, diskErr := guestDiskGBFromPod(pod)
	env["TUIST_GUEST_DISK_GROW"] = "0"
	if diskErr == nil && diskGB > 0 {
		env["TUIST_GUEST_DISK_GROW"] = "1"
	}

	vmName := VMNameForPod(pod)
	envDir, err := r.Tart.StageEnvFile(vmName, env)
	if err != nil {
		return err
	}

	// Mint + stage a projected SA token alongside the env file when
	// the Pod opts in via AutomountServiceAccountToken. The VM's
	// dispatch-poll script reads it as the Bearer credential for
	// the Tuist server's dispatch endpoint, which validates the
	// token via TokenReview and reads the SA's `tuist.dev/runner-pool`
	// label to resolve which pool to mint a JIT runner for.
	if r.TokenMinter != nil && shouldAutomountSAToken(pod) {
		token, err := r.TokenMinter.Mint(ctx, pod)
		if err != nil {
			return fmt.Errorf("mint sa token: %w", err)
		}
		if err := r.Tart.StageServiceAccountToken(vmName, token); err != nil {
			return fmt.Errorf("stage sa token: %w", err)
		}
	}

	// Reuse an existing local clone if one is on disk. A kubelet restart
	// leaves the cloned image behind — and because `tart run` is
	// Setsid-detached, usually the running VM itself — so we skip the
	// clone cycle and either adopt the running VM (below) or re-run a
	// stopped clone.
	existingClone, _ := r.Tart.Get(ctx, vmName)

	if existingClone == nil {
		// Clone the runner from this host's golden base for the image's
		// digest — a local APFS clonefile (sub-second, zero network),
		// not a fresh OCI pull. The full multi-GB pull runs at most once
		// per digest per host, in the background (readyGolden); back-to-back
		// recycles take only the clonefile path. This is what stops the
		// fleet re-downloading the whole VM image between jobs.
		cloneStart := time.Now()
		base, pulledAt, err := r.readyGolden(ctx, pod, c.Image)
		if err != nil {
			return err
		}
		provisionPath := "warm"
		if !pulledAt.IsZero() {
			provisionPath = "cold"
			cloneStart = pulledAt
			RecordGoldenMaterialized(pool)
		} else {
			RecordGoldenReused(pool)
		}
		if err := r.Tart.Clone(ctx, base, vmName); err != nil {
			// The golden was reaped out from under us (GC race) or is
			// corrupt. Drop it so the next reconcile re-materializes a
			// fresh one, and surface the error to requeue.
			_ = r.Tart.Delete(ctx, base)
			return fmt.Errorf("tart clone from golden: %w", err)
		}
		// `tart clone` copies the golden's ECID, so give each clone a fresh
		// one. Same-identity clones collide at Apple's MobileAsset
		// personalization under concurrency: the signed asset catalog fails to
		// verify (mobileassetd CSSMERR_CSP_VERIFY_FAILED) and downloads like
		// `xcodebuild -downloadComponent MetalToolchain` fail. Best-effort — on
		// error the VM boots on the shared identity rather than failing the job.
		if err := r.Tart.RegenerateIdentity(ctx, vmName); err != nil && r.Recorder != nil {
			r.Recorder.Event(pod, corev1.EventTypeWarning, "IdentityRegenSkipped", fmt.Sprintf("regenerate VM identity: %v", err))
		}
		// Split the on-host provisioning segment (golden probe +
		// pull/clone + runner clone) out from podProvisionDelaySeconds,
		// which also folds in scheduling/queue wait. `path` separates a
		// warm clonefile from a cold re-pull so a slow provision can be
		// attributed to one or the other instead of guessed at.
		RecordVMProvisionWork(pool, provisionPath, time.Since(cloneStart))
	}

	// If the clone is already running — it survived a kubelet restart and
	// recoverState didn't rebind it — adopt it instead of starting it
	// again. A duplicate `tart run` exits immediately with "VM is already
	// running", which loops here and strands the Pod (the failure mode
	// that wedged the xcresult-processor and blocked a prod deploy).
	// Register a Store entry with no RunHandle; podStatus then tracks
	// liveness via IsRunning, exactly like recoverState's recovered
	// entries. BootObserved is set because we didn't witness this boot.
	running, runningErr := r.Tart.IsRunning(ctx, vmName)
	if running {
		entry := &Entry{
			PodName:      pod.Name,
			PodUID:       string(pod.UID),
			VMName:       vmName,
			StartTS:      metav1.Now(),
			BootObserved: true,
			StatusDir:    StatusDirForPod(r.Tart, pod, vmName),
		}
		r.Store.Put(pod.Namespace, pod.Name, entry)
		return nil
	}
	if existingClone != nil {
		// It may have run before, so it starts with a MAC no other guest knows:
		// the network guard trusts the first port a MAC is on.
		if runningErr != nil {
			return fmt.Errorf("check for a running VM: %w", runningErr)
		}
		if err := r.Tart.RegenerateMAC(ctx, vmName); err != nil {
			return fmt.Errorf("regenerate VM MAC: %w", err)
		}
	}

	// Resize the cloned VM to match the Pod's resource requests.
	// The image is built small (~4 vCPU / 8 GB) so it fits on a
	// 16 GB image-builder host; at deploy time the host is bigger
	// and the customer wants the VM to use whatever the Pod
	// requested. `tart set` is a no-op when the VM already matches.
	cpu, memMB := vmResourcesFromPod(c)
	if cpu > 0 || memMB > 0 {
		if err := r.Tart.Set(ctx, vmName, cpu, memMB); err != nil {
			return fmt.Errorf("tart set: %w", err)
		}
	}
	// The guest grows its APFS container into the space at boot, before it
	// polls. Best-effort: on error the VM boots on the image's disk, which is
	// what every guest had before, rather than leaving the Pod stuck.
	err = diskErr
	if err == nil && diskGB > 0 {
		err = r.Tart.ResizeDisk(ctx, vmName, diskGB)
	}
	if err != nil && r.Recorder != nil {
		r.Recorder.Event(pod, corev1.EventTypeWarning, "DiskResizeSkipped", fmt.Sprintf("grow VM disk: %v", err))
	}

	// Record provisioning duration once, on the path that actually starts
	// the VM: Pod creation → here (after pull + clone + set). Recording
	// before the Store entry exists would re-observe on every failed
	// createPod retry and skew the metric toward retry delay; here it
	// fires exactly once per Pod that reaches `tart run`, and captures the
	// pull/clone time the boot histogram (which starts at `tart run`) can't.
	podProvisionDelaySeconds.WithLabelValues(pool).Observe(time.Since(pod.CreationTimestamp.Time).Seconds())

	sharedDirs := []string{"env:" + envDir + ":ro"}
	var usbDiskRequests string
	if r.CustomVolumes != nil && pod.Labels[runnerPodLabel] == "true" {
		if share, e := r.CustomVolumes.Share(pod); e == nil {
			sharedDirs = append(sharedDirs, "custom-cache:"+share)
		}
		if r.CustomVolumes.Disks != nil {
			if dir, e := r.CustomVolumes.Disks.RequestDir(pod); e == nil {
				usbDiskRequests = dir
			}
		}
	}
	statusDir := StatusDirForPod(r.Tart, pod, vmName)
	if pod.Annotations[gracefulDrainAnnotation] == "xcresult-v1" && statusDir == "" {
		return fmt.Errorf("cannot start a processor without its graceful-drain share")
	}
	if statusDir != "" {
		sharedDirs = append(sharedDirs, "status:"+statusDir)
	}

	// Record the Pod ↔ VM mapping before kicking the VM off so the
	// rest of the system (deletePod, GC, recoverState) can keep
	// track of it even if `tart run` exits oddly. Without this an
	// early-exit Run leaves the VM Tart-side without a Store entry,
	// and the GC loop would happily reap it on the next pass —
	// exactly the orphan we used to clean up reactively.
	entry := &Entry{
		PodName:   pod.Name,
		PodUID:    string(pod.UID),
		VMName:    vmName,
		StartTS:   metav1.Now(),
		StatusDir: statusDir,
	}
	r.Store.Put(pod.Namespace, pod.Name, entry)

	// Start without waiting on the guest: the Pod controller has one worker,
	// and every Pod on the host waits behind a reconcile that blocks. watchVM
	// resolves the IP and notices the exit in the background; an exit inside
	// runStartupWindow is retried like a failed create (immediateExit).
	handle, err := r.Tart.StartWithOptions(ctx, vmName, tart.RunOptions{
		SharedDirs:      sharedDirs,
		VNC:             vncCapableRunnerPod(pod),
		USBDiskRequests: usbDiskRequests,
	})
	if err != nil {
		// Roll back the Store entry: the VM never started, so there is no
		// live VM for podStatus to observe and no background process for
		// deletePod to tear down.
		r.Store.Delete(pod.Namespace, pod.Name)
		return fmt.Errorf("tart run: %w", err)
	}
	entry.Run = handle
	entry.runStartedAt = time.Now()
	r.watchVM(types.NamespacedName{Namespace: pod.Namespace, Name: pod.Name}, entry)
	if vncCapableRunnerPod(pod) && r.VNCControlDir != "" {
		go r.captureVNCInfo(ctx, pod.DeepCopy(), entry)
	}

	// Start the metrics forwarder lazily on first podStatus rather
	// than here — the VM hasn't booted yet, IP() returns empty, and
	// the forwarder needs at least an upstream to dial when the
	// scraper hits it.
	return nil
}

// goldenBaseVMPrefix marks a Tart VM as a per-digest golden base: a
// once-materialized, never-run image clone that every runner on this
// host clones from. The prefix lets the GC tell goldens apart from
// per-Pod runner clones (which are namespace-prefixed, e.g.
// `tuist-runners-…`) so it retains them across the no-Pod recycle gap
// instead of reaping them as orphan clones.
const goldenBaseVMPrefix = "tuist-golden-"

// goldenVMName derives the deterministic golden base VM name for an
// image ref string, not the content it resolves to: two refs to the same
// manifest get two goldens. Catalog pools name their image by digest
// (`…/tuist-runner@sha256:…`), so their golden changes only when the
// content does; a pool that pins a tag gets a new golden with every new
// tag. A superseded golden ages out of the GC. An 8-byte SHA-256 prefix
// is collision-safe for the handful of refs a host ever sees and keeps
// the name well inside Tart's 63-char limit.
func goldenVMName(image string) string {
	sum := sha256.Sum256([]byte(image))
	return goldenBaseVMPrefix + hex.EncodeToString(sum[:8])
}

// isGoldenVMName reports whether a Tart VM name is a golden base.
func isGoldenVMName(name string) bool {
	return strings.HasPrefix(name, goldenBaseVMPrefix)
}

// goldenNodeLabelPrefix namespaces the per-digest Node labels that advertise
// which golden bases a host holds. The runners-controller adds soft
// node-affinity toward `goldenNodeLabelPrefix + <digest-hash>` so a pool's
// Pods prefer hosts that can clone its image locally instead of cold-pulling.
//
// CONTRACT: this prefix and the hash (the same 8-byte SHA-256 prefix of the
// image ref that goldenVMName embeds) MUST match the runners-controller's
// `podtemplate.goldenNodeLabelPrefix` / `GoldenNodeAffinityKey`. They live in
// separate Go modules, coupled by convention, not shared code.
const goldenNodeLabelPrefix = "tuist.dev/golden-"

// goldenNodeLabel returns the Node-label key advertising that this host holds
// the golden base named `vmName`, and false when the name isn't a golden.
func goldenNodeLabel(vmName string) (string, bool) {
	if !isGoldenVMName(vmName) {
		return "", false
	}
	return goldenNodeLabelPrefix + strings.TrimPrefix(vmName, goldenBaseVMPrefix), true
}

// GoldenNodeLabels lists this host's golden base VMs and returns the Node
// labels that advertise them, for the node maintainer to publish. Driven off
// `tart list` (the on-disk truth) so the labels self-heal across kubelet
// restarts and GC evictions without any shared in-memory state to keep
// consistent.
func GoldenNodeLabels(ctx context.Context, t *tart.Client) (map[string]string, error) {
	vms, err := t.ListLocal(ctx)
	if err != nil {
		return nil, err
	}
	labels := map[string]string{}
	for _, vm := range vms {
		if vm.Source != "local" {
			continue
		}
		if key, ok := goldenNodeLabel(vm.Name); ok {
			labels[key] = "true"
		}
	}
	return labels, nil
}

// errGoldenPulling reports that the Pod's golden base is being materialized
// in the background. The Pod stays Pending (`PullingImage`) and is
// re-enqueued when the golden's materialization ends.
var errGoldenPulling = errors.New("pulling the runner image into this host's golden base")

// goldenRetryInterval is how long a failed background pull is reported to
// the Pods that wait on it before one of them pulls again, the requeue a
// failed create gets.
const goldenRetryInterval = 30 * time.Second

// readyGolden returns this host's golden base for image without waiting on a
// pull. A cold pull takes minutes (532 s and 562 s on two rack hosts on
// 2026-10-21) and the Pod controller has a single worker, so pulling inside
// the reconcile held the teardown of every finished Pod on the host, and
// their VM slots, for as long. When the golden is missing, readyGolden starts
// materializing it in the background (or joins the materialization already
// running, including the prewarmer's) and returns errGoldenPulling; the Pod
// is re-enqueued when it ends. pulledAt is when the background pull started,
// for the one Pod that clones first from a golden it pulled, and zero for a
// golden that was already there.
func (r *Reconciler) readyGolden(ctx context.Context, pod *corev1.Pod, image string) (name string, pulledAt time.Time, err error) {
	name = goldenVMName(image)
	key := types.NamespacedName{Namespace: pod.Namespace, Name: pod.Name}

	r.goldenMu.Lock()
	lock := r.goldenLockLocked(name)
	if !lock.TryLock() {
		r.waitForGoldenLocked(name, key)
		r.goldenMu.Unlock()
		return "", time.Time{}, errGoldenPulling
	}
	if failure, ok := r.goldenFailures[name]; ok {
		if r.clock().Sub(failure.at) < goldenRetryInterval {
			r.goldenMu.Unlock()
			lock.Unlock()
			return "", time.Time{}, failure.err
		}
		delete(r.goldenFailures, name)
	}
	r.goldenMu.Unlock()

	vm, getErr := r.Tart.Get(ctx, name)
	if getErr == nil && vm != nil {
		r.goldenMu.Lock()
		pulledAt = r.goldenPulled[name]
		delete(r.goldenPulled, name)
		r.goldenMu.Unlock()
		r.releaseGolden(name, lock)
		r.recordGolden(ctx)
		return name, pulledAt, nil
	}
	if getErr != nil {
		// Not the (nil, nil) "not found" case — `tart get` actually
		// errored (timeout, lock contention, parse). The golden may well
		// exist on disk; a run of these lines is the signal that a rising
		// materialized rate is a warm-path miss, not first-sight.
		log.FromContext(ctx).Error(getErr, "golden warm-path probe failed; taking cold path (may re-pull)", "golden", name)
	}

	r.goldenMu.Lock()
	r.waitForGoldenLocked(name, key)
	r.goldenMu.Unlock()
	// The pull outlives this reconcile but not the controller: ctx is the
	// controller's, which controller-runtime cancels only on shutdown.
	go r.pullGoldenInBackground(ctx, image, name, lock, r.clock())
	return "", time.Time{}, errGoldenPulling
}

// pullGoldenInBackground materializes a golden whose lock the caller holds,
// records the outcome for the Pods that wait on it and releases the lock.
func (r *Reconciler) pullGoldenInBackground(ctx context.Context, image, name string, lock *sync.Mutex, started time.Time) {
	err := r.materializeGolden(ctx, image, name)
	r.goldenMu.Lock()
	if err != nil {
		r.goldenFailures = orEmpty(r.goldenFailures)
		r.goldenFailures[name] = goldenFailure{err: err, at: r.clock()}
	} else {
		r.goldenPulled = orEmpty(r.goldenPulled)
		r.goldenPulled[name] = started
	}
	r.goldenMu.Unlock()
	if err != nil && !errors.Is(err, errMirrorSyncing) {
		log.FromContext(ctx).Error(err, "materialize golden base", "golden", name, "image", image)
	}
	r.releaseGolden(name, lock)
}

// ensureGolden materializes this host's golden base VM for `image`
// exactly once and returns its name, waiting for the pull. The prewarmer
// calls it; a Pod goes through readyGolden, which never waits. The first
// call for a digest pays the full `tart pull` + `tart clone` (download +
// extract the multi-GB image into a runnable bundle); every later call
// returns immediately off the on-disk golden, and the runner clones made
// from it are APFS clonefiles that touch the network zero times.
// `materialized` is true only on the cold path so the caller can count real
// pulls.
//
// The golden is never run; it's a stable copy-on-write base. Deleting
// its source OCI cache later is safe — APFS keeps the shared blocks
// alive as long as the golden references them.
func (r *Reconciler) ensureGolden(ctx context.Context, image string) (name string, materialized bool, err error) {
	name = goldenVMName(image)

	r.goldenMu.Lock()
	lock := r.goldenLockLocked(name)
	r.goldenMu.Unlock()
	lock.Lock()
	defer r.releaseGolden(name, lock)

	// Warm path: golden already on disk for this digest — no network.
	vm, getErr := r.Tart.Get(ctx, name)
	if getErr == nil && vm != nil {
		r.recordGolden(ctx)
		return name, false, nil
	}
	if getErr != nil {
		log.FromContext(ctx).Error(getErr, "golden warm-path probe failed; taking cold path (may re-pull)", "golden", name)
	}

	if err := r.materializeGolden(ctx, image, name); err != nil {
		return "", false, err
	}
	return name, true, nil
}

// materializeGolden pulls image and clones it into the golden `name`. The
// caller holds the golden's lock and has found no golden on disk.
func (r *Reconciler) materializeGolden(ctx context.Context, image, name string) error {
	r.pullMu.Lock()
	defer r.pullMu.Unlock()
	pulled, err := r.pullGoldenImage(ctx, image, true)
	if err != nil {
		return err
	}
	if cloneErr := r.Tart.CloneFrom(ctx, pulled.ref, name, pulled.insecure); cloneErr != nil {
		// A half-created golden (clone failed mid-way) would make every
		// later clone-from-golden fail. Best-effort delete so the next
		// provision re-materializes from scratch.
		_ = r.Tart.Delete(ctx, name)
		return fmt.Errorf("materialize golden base: %w", cloneErr)
	}
	r.recordGolden(ctx)
	return nil
}

func (r *Reconciler) recordGolden(ctx context.Context) {
	if r.HostDisk == nil {
		return
	}
	if err := r.HostDisk.Record(); err != nil {
		log.FromContext(ctx).Error(err, "record that the host holds a golden", "marker", r.HostDisk.MarkerPath)
	}
}

// pullGoldenImage pulls image from the first rack image cache that holds it,
// by the digest the cache served, and from image's own registry when none
// does or a cache's pull fails (never, under ImageSources.MirrorOnly). The
// golden keeps the name image gives it, so where the bytes came from changes
// nothing a Pod, a Node label or the GC keys on.
func (r *Reconciler) pullGoldenImage(ctx context.Context, image string, reclaim bool) (imagePull, error) {
	logger := log.FromContext(ctx)
	mirrors, err := r.Images.sources(ctx, image)
	if err != nil {
		return imagePull{}, err
	}
	for _, pull := range mirrors {
		err := r.pullWithReclaim(ctx, pull, reclaim)
		if err == nil {
			return pull, nil
		}
		if IsNoSpaceError(err) {
			return imagePull{}, err
		}
		if !r.Images.upstreamAllowed(image) {
			logger.Error(err, "pull from the image mirror failed", "image", image, "mirror", pull.mirror)
			continue
		}
		logger.Error(err, "pull from the rack image cache failed; pulling from the upstream", "image", image, "mirror", pull.mirror)
	}
	if !r.Images.upstreamAllowed(image) {
		return imagePull{}, fmt.Errorf("%s: %w", image, errUpstreamRefused)
	}
	upstream := imagePull{ref: image}
	if err := r.pullWithReclaim(ctx, upstream, reclaim); err != nil {
		return imagePull{}, err
	}
	return upstream, nil
}

// pullWithReclaim mirrors the disk-pressure handling the per-recycle pull
// used to have: a full host frees space and retries once rather than wedging
// the digest's first provision. RunOnceReclaim is the aggressive variant:
// under genuine no-space it evicts even within-retention unreferenced
// goldens, which a non-aggressive pass would keep.
func (r *Reconciler) pullWithReclaim(ctx context.Context, pull imagePull, reclaim bool) error {
	source := "upstream"
	if pull.mirror != "" {
		source = "mirror"
	}
	start := time.Now()
	err := r.Tart.PullFrom(ctx, pull.ref, pull.insecure)
	recordImagePull(source, err, time.Since(start).Seconds())
	if err == nil {
		return nil
	}
	if !reclaim || r.GC == nil || !IsNoSpaceError(err) {
		return fmt.Errorf("tart pull: %w", err)
	}
	r.GC.RunOnceReclaim(ctx)
	start = time.Now()
	err = r.Tart.PullFrom(ctx, pull.ref, pull.insecure)
	recordImagePull(source, err, time.Since(start).Seconds())
	if err != nil {
		return fmt.Errorf("tart pull (after gc): %w", err)
	}
	return nil
}

// goldenLockLocked returns the per-golden-name mutex, creating it on first
// use (the Reconciler is built as a struct literal, so the map starts nil).
// The caller holds goldenMu.
func (r *Reconciler) goldenLockLocked(name string) *sync.Mutex {
	if r.goldenLocks == nil {
		r.goldenLocks = map[string]*sync.Mutex{}
	}
	m, ok := r.goldenLocks[name]
	if !ok {
		m = &sync.Mutex{}
		r.goldenLocks[name] = m
	}
	return m
}

// waitForGoldenLocked records that the Pod waits on the golden `name`. The
// caller holds goldenMu.
func (r *Reconciler) waitForGoldenLocked(name string, pod types.NamespacedName) {
	if r.goldenWaiters == nil {
		r.goldenWaiters = map[string]map[types.NamespacedName]struct{}{}
	}
	if r.goldenWaiters[name] == nil {
		r.goldenWaiters[name] = map[types.NamespacedName]struct{}{}
	}
	r.goldenWaiters[name][pod] = struct{}{}
}

// releaseGolden unlocks the golden `name` and re-enqueues the Pods that
// waited on it. A waiter that registers after the unlock finds the lock free
// and probes the golden itself, so none is missed.
func (r *Reconciler) releaseGolden(name string, lock *sync.Mutex) {
	lock.Unlock()
	r.goldenMu.Lock()
	waiters := r.goldenWaiters[name]
	delete(r.goldenWaiters, name)
	r.goldenMu.Unlock()
	if r.requeueEvents == nil {
		return
	}
	for pod := range waiters {
		ref := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Namespace: pod.Namespace, Name: pod.Name}}
		select {
		case r.requeueEvents <- event.GenericEvent{Object: ref}:
		default:
			// Queue full; the periodic requeue retries the Pod instead.
		}
	}
}

func (r *Reconciler) clock() time.Time {
	if r.now != nil {
		return r.now()
	}
	return time.Now()
}

func orEmpty[V any](m map[string]V) map[string]V {
	if m == nil {
		return map[string]V{}
	}
	return m
}

// startMetricsForwarder spins up the host-side TCP relay declared by
// the Pod's `prometheus.io/scrape` annotation. Idempotent: a second
// call when the forwarder is already running returns nil. No-op when
// the annotation is absent or NodeIP isn't known.
func (r *Reconciler) startMetricsForwarder(pod *corev1.Pod, entry *Entry) error {
	if entry.MetricsForwarder != nil {
		return nil
	}
	if r.NodeIP == "" {
		return nil
	}
	port, ok := metricsPortFromPod(pod)
	if !ok {
		return nil
	}

	vmName := entry.VMName
	resolve := func() (string, error) {
		ctx, cancel := contextWithTimeout(5 * time.Second)
		defer cancel()
		ip, err := r.Tart.IP(ctx, vmName)
		if err != nil {
			return "", err
		}
		if ip == "" {
			return "", fmt.Errorf("vm %s has no IP yet", vmName)
		}
		return fmt.Sprintf("%s:%d", ip, port), nil
	}

	// Bind to the Node IP rather than 0.0.0.0 so the forwarder is
	// only reachable from the cluster network — anything Alloy can
	// see, but not random clients on the host's other interfaces
	// (BMC, public WAN if any). The Pod also declares a hostPort:9091
	// in its container spec which makes the scheduler enforce
	// uniqueness across Pods on the same Node, so the bind here is
	// guaranteed not to clash with another scrape-opted-in Pod —
	// belt-and-braces, podStatus drops the PodIP rewrite when this
	// errors out so a runtime collision still means "no Alloy traffic
	// to this Pod" rather than "Alloy scrapes the wrong VM."
	listenAddr := fmt.Sprintf("%s:%d", r.NodeIP, port)
	allowed := r.ScrapeAllowedCIDRs
	if len(allowed) == 0 {
		allowed = DefaultScrapeAllowedCIDRs()
	}
	fw, err := NewForwarder(listenAddr, resolve, ForwarderOptions{AllowedCIDRs: allowed})
	if err != nil {
		return fmt.Errorf("start metrics forwarder for %s/%s on %s: %w", pod.Namespace, pod.Name, listenAddr, err)
	}
	entry.MetricsForwarder = fw
	return nil
}

// metricsPortFromPod reads the scrape opt-in + port annotations.
// Returns (port, true) when both are set and the port parses; the
// caller treats false as "Pod does not opt in".
func metricsPortFromPod(pod *corev1.Pod) (int, bool) {
	if pod.Annotations[MetricsScrapeAnnotation] != "true" {
		return 0, false
	}
	raw := pod.Annotations[MetricsPortAnnotation]
	if raw == "" {
		return 0, false
	}
	port, err := strconv.Atoi(raw)
	if err != nil || port <= 0 || port > 65535 {
		return 0, false
	}
	return port, true
}

// syncVNCForwarder opens or closes the VNC relay for a running macOS
// runner Pod. The switch is server/operator controlled:
//   - requests/<namespace>_<pod> present: open the legacy operator relay.
//   - tuist.dev/vnc-session-id present: open the dashboard relay.
//   - both absent: close the relay and remove state.
//
// The Pod, guest, and workflow cannot activate this path.
func (r *Reconciler) syncVNCForwarder(ctx context.Context, pod *corev1.Pod, entry *Entry) error {
	if !vncCapableRunnerPod(pod) || r.VNCControlDir == "" {
		r.stopVNCForwarder(pod.Namespace, pod.Name, entry)
		return nil
	}

	requested, err := r.vncRelayRequested(pod)
	if err != nil {
		return err
	}
	if !requested {
		r.stopVNCForwarder(pod.Namespace, pod.Name, entry)
		if err := r.writeVNCRelayAnnotations(ctx, pod, nil); err != nil {
			return err
		}
		return nil
	}
	return r.startVNCForwarder(ctx, pod, entry)
}

func (r *Reconciler) startVNCForwarder(ctx context.Context, pod *corev1.Pod, entry *Entry) error {
	if r.NodeIP == "" {
		return fmt.Errorf("node IP is empty")
	}

	vncInfo, ok, err := r.readVNCEndpointState(pod.Namespace, pod.Name, entry.VMName)
	if err != nil {
		return err
	}
	if !ok {
		if entry.Run == nil {
			return fmt.Errorf("VNC metadata unavailable for recovered VM %s", entry.VMName)
		}

		vncCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
		defer cancel()
		vncInfo, err = entry.Run.WaitVNCInfo(vncCtx)
		if err != nil {
			return fmt.Errorf("wait for Tart VNC endpoint: %w", err)
		}
		if err := r.writeVNCEndpointState(pod, entry, vncInfo); err != nil {
			return err
		}
	}

	relayTokenHash := strings.TrimSpace(pod.Annotations[vncRelayTokenHashAnnotation])
	if entry.VNCForwarder != nil && entry.VNCRelayTokenHash != relayTokenHash {
		entry.VNCForwarder.Stop()
		entry.VNCForwarder = nil
		entry.VNCRelayTokenHash = ""
	}

	if entry.VNCForwarder == nil {
		target := net.JoinHostPort(vncInfo.Host, strconv.Itoa(vncInfo.Port))
		resolve := func() (string, error) { return target, nil }
		allowed := r.ScrapeAllowedCIDRs
		if len(allowed) == 0 {
			allowed = DefaultScrapeAllowedCIDRs()
		}
		fw, listenAddr, err := r.bindVNCForwarder(resolve, vncInfo.Password, relayTokenHash, allowed)
		if err != nil {
			return fmt.Errorf("start VNC forwarder for %s/%s on %s: %w", pod.Namespace, pod.Name, listenAddr, err)
		}
		entry.VNCForwarder = fw
		entry.VNCRelayTokenHash = relayTokenHash
	}

	return r.writeVNCState(ctx, pod, entry, vncInfo)
}

// bindVNCForwarder starts the host-side relay on the first port of the
// pinned range that is free, or on an ephemeral port when no range is
// pinned. Returns the forwarder and the address it bound (or, on
// failure, the last address attempted, so the caller's error names
// something concrete).
//
// Walking the range instead of tracking allocations ourselves means a
// relay leaked by a crashed process, a port taken by something else on
// the host, and a sibling guest's live relay are all the same case: the
// bind fails and we move on. There is no table that can disagree with
// the kernel.
func (r *Reconciler) bindVNCForwarder(
	resolve func() (string, error),
	password string,
	relayTokenHash string,
	allowed []*net.IPNet,
) (*TCPForwarder, string, error) {
	opts := TCPForwarderOptions{AllowedCIDRs: allowed}

	if r.VNCRelayPort <= 0 {
		listenAddr := net.JoinHostPort(r.NodeIP, "0")
		fw, err := NewVNCForwarder(listenAddr, resolve, password, relayTokenHash, opts)
		return fw, listenAddr, err
	}

	count := r.VNCRelayPortCount
	if count < 1 {
		count = 1
	}

	var (
		lastErr  error
		lastAddr string
	)
	for offset := 0; offset < count; offset++ {
		port := r.VNCRelayPort + offset
		if port > 65535 {
			break
		}
		lastAddr = net.JoinHostPort(r.NodeIP, strconv.Itoa(port))
		fw, err := NewVNCForwarder(lastAddr, resolve, password, relayTokenHash, opts)
		if err == nil {
			return fw, lastAddr, nil
		}
		lastErr = err
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("no port in range %d-%d", r.VNCRelayPort, r.VNCRelayPort+count-1)
	}
	return nil, lastAddr, lastErr
}

func (r *Reconciler) stopVNCForwarder(namespace, name string, entry *Entry) {
	if entry.VNCForwarder != nil {
		entry.VNCForwarder.Stop()
		entry.VNCForwarder = nil
		entry.VNCRelayTokenHash = ""
	}
	if r.VNCControlDir != "" {
		_ = os.Remove(r.vncStatePath(namespace, name))
		_ = os.Remove(r.vncEndpointPath(namespace, name))
	}
}

func (r *Reconciler) vncRelayRequested(pod *corev1.Pod) (bool, error) {
	if pod.Annotations[vncSessionIDAnnotation] != "" {
		return strings.TrimSpace(pod.Annotations[vncRelayTokenHashAnnotation]) != "", nil
	}

	_, err := os.Stat(r.vncRequestPath(pod.Namespace, pod.Name))
	if err == nil {
		return true, nil
	}
	if os.IsNotExist(err) {
		return false, nil
	}
	return false, fmt.Errorf("stat VNC request file: %w", err)
}

type vncRelayState struct {
	Pod       string `json:"pod"`
	VMName    string `json:"vm_name"`
	RelayURL  string `json:"relay_url"`
	RelayHost string `json:"relay_host"`
	RelayPort int    `json:"relay_port"`
	UpdatedAt string `json:"updated_at"`
}

type vncEndpointState struct {
	Pod       string `json:"pod"`
	VMName    string `json:"vm_name"`
	Host      string `json:"host"`
	Port      int    `json:"port"`
	Password  string `json:"password"`
	UpdatedAt string `json:"updated_at"`
}

func (r *Reconciler) captureVNCInfo(ctx context.Context, pod *corev1.Pod, entry *Entry) {
	if !vncCapableRunnerPod(pod) || r.VNCControlDir == "" || entry.Run == nil {
		return
	}

	vncCtx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	if deadline, ok := ctx.Deadline(); ok {
		vncCtx, cancel = context.WithDeadline(context.Background(), deadline.Add(2*time.Minute))
		defer cancel()
	}

	vncInfo, err := entry.Run.WaitVNCInfo(vncCtx)
	if err != nil {
		log.FromContext(ctx).Error(err, "capture VNC endpoint",
			"pod", pod.Namespace+"/"+pod.Name)
		return
	}
	if err := r.writeVNCEndpointState(pod, entry, vncInfo); err != nil {
		log.FromContext(ctx).Error(err, "write VNC endpoint state",
			"pod", pod.Namespace+"/"+pod.Name)
	}
}

func (r *Reconciler) writeVNCEndpointState(pod *corev1.Pod, entry *Entry, vncInfo tart.VNCInfo) error {
	if r.VNCControlDir == "" {
		return nil
	}
	stateDir := filepath.Join(r.VNCControlDir, "state")
	if err := os.MkdirAll(stateDir, 0o700); err != nil {
		return fmt.Errorf("mkdir VNC state dir: %w", err)
	}

	state := vncEndpointState{
		Pod:       pod.Namespace + "/" + pod.Name,
		VMName:    entry.VMName,
		Host:      vncInfo.Host,
		Port:      vncInfo.Port,
		Password:  vncInfo.Password,
		UpdatedAt: time.Now().UTC().Format(time.RFC3339),
	}
	body, err := json.MarshalIndent(state, "", "  ")
	if err != nil {
		return err
	}
	body = append(body, '\n')

	path := r.vncEndpointPath(pod.Namespace, pod.Name)
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, body, 0o600); err != nil {
		return fmt.Errorf("write VNC endpoint file: %w", err)
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return fmt.Errorf("rename VNC endpoint file: %w", err)
	}
	return nil
}

func (r *Reconciler) readVNCEndpointState(namespace, name, vmName string) (tart.VNCInfo, bool, error) {
	if r.VNCControlDir == "" {
		return tart.VNCInfo{}, false, nil
	}
	body, err := os.ReadFile(r.vncEndpointPath(namespace, name))
	if os.IsNotExist(err) {
		return tart.VNCInfo{}, false, nil
	}
	if err != nil {
		return tart.VNCInfo{}, false, fmt.Errorf("read VNC endpoint file: %w", err)
	}

	var state vncEndpointState
	if err := json.Unmarshal(body, &state); err != nil {
		return tart.VNCInfo{}, false, fmt.Errorf("unmarshal VNC endpoint file: %w", err)
	}
	if state.VMName != vmName {
		return tart.VNCInfo{}, false, nil
	}
	if state.Host == "" || state.Port <= 0 || state.Port > 65_535 || state.Password == "" {
		return tart.VNCInfo{}, false, fmt.Errorf("invalid VNC endpoint file for %s/%s", namespace, name)
	}
	return tart.VNCInfo{Host: state.Host, Port: state.Port, Password: state.Password}, true, nil
}

func (r *Reconciler) writeVNCState(ctx context.Context, pod *corev1.Pod, entry *Entry, vncInfo tart.VNCInfo) error {
	tcpAddr, ok := entry.VNCForwarder.Addr().(*net.TCPAddr)
	if !ok {
		return fmt.Errorf("VNC forwarder has non-TCP address %s", entry.VNCForwarder.Addr())
	}

	stateDir := filepath.Join(r.VNCControlDir, "state")
	if err := os.MkdirAll(stateDir, 0o700); err != nil {
		return fmt.Errorf("mkdir VNC state dir: %w", err)
	}

	relayHost := r.advertisedVNCRelayHost()
	state := vncRelayState{
		Pod:       pod.Namespace + "/" + pod.Name,
		VMName:    entry.VMName,
		RelayURL:  vncURL(relayHost, tcpAddr.Port, vncInfo.Password),
		RelayHost: relayHost,
		RelayPort: tcpAddr.Port,
		UpdatedAt: time.Now().UTC().Format(time.RFC3339),
	}
	body, err := json.MarshalIndent(state, "", "  ")
	if err != nil {
		return err
	}
	body = append(body, '\n')

	path := r.vncStatePath(pod.Namespace, pod.Name)
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, body, 0o600); err != nil {
		return fmt.Errorf("write VNC state file: %w", err)
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return fmt.Errorf("rename VNC state file: %w", err)
	}

	return r.writeVNCRelayAnnotations(ctx, pod, &state)
}

func (r *Reconciler) writeVNCRelayAnnotations(ctx context.Context, pod *corev1.Pod, state *vncRelayState) error {
	if r.CachedClient == nil {
		return nil
	}

	patched := pod.DeepCopy()
	annotations := patched.GetAnnotations()
	if annotations == nil {
		annotations = map[string]string{}
	}

	if state == nil {
		delete(annotations, vncStateAnnotation)
		delete(annotations, vncRelayHostAnnotation)
		delete(annotations, vncRelayPortAnnotation)
		delete(annotations, vncRelayReadyAtAnnotation)
	} else if patched.Annotations[vncSessionIDAnnotation] != "" {
		annotations[vncStateAnnotation] = "ready"
		annotations[vncRelayHostAnnotation] = state.RelayHost
		annotations[vncRelayPortAnnotation] = strconv.Itoa(state.RelayPort)
		annotations[vncRelayReadyAtAnnotation] = state.UpdatedAt
	}

	patched.SetAnnotations(annotations)
	if err := r.CachedClient.Patch(ctx, patched, client.MergeFrom(pod)); err != nil {
		return fmt.Errorf("patch VNC relay annotations for %s/%s: %w", pod.Namespace, pod.Name, err)
	}
	return nil
}

func (r *Reconciler) vncRequestPath(namespace, name string) string {
	return filepath.Join(r.VNCControlDir, "requests", vncControlKey(namespace, name))
}

func (r *Reconciler) vncStatePath(namespace, name string) string {
	if r.VNCControlDir == "" {
		return ""
	}
	return filepath.Join(r.VNCControlDir, "state", vncControlKey(namespace, name)+".json")
}

func (r *Reconciler) vncEndpointPath(namespace, name string) string {
	if r.VNCControlDir == "" {
		return ""
	}
	return filepath.Join(r.VNCControlDir, "state", vncControlKey(namespace, name)+".endpoint.json")
}

func vncControlKey(namespace, name string) string {
	return namespace + "_" + name
}

func vncCapableRunnerPod(pod *corev1.Pod) bool {
	return pod.Labels[runnerPodLabel] == "true"
}

func vncURL(host string, port int, password string) string {
	return (&url.URL{
		Scheme: "vnc",
		User:   url.UserPassword("", password),
		Host:   net.JoinHostPort(host, strconv.Itoa(port)),
	}).String()
}

func (r *Reconciler) advertisedVNCRelayHost() string {
	if r.VNCRelayHost != "" {
		return r.VNCRelayHost
	}
	return r.NodeIP
}

// contextWithTimeout is split out so the production resolver can use
// context.Background as the parent (the resolver is invoked from a
// scraper-driven goroutine and must outlive the reconcile that
// started it).
func contextWithTimeout(d time.Duration) (context.Context, context.CancelFunc) {
	return context.WithTimeout(context.Background(), d)
}

func (r *Reconciler) deletePod(ctx context.Context, pod *corev1.Pod) error {
	// VM teardown only. The caller removes the finalizer and force-
	// completes the API object deletion afterward.
	return r.deleteByKey(ctx, pod.Namespace, pod.Name)
}

func (r *Reconciler) completePodDeletion(ctx context.Context, pod *corev1.Pod) error {
	if controllerutil.RemoveFinalizer(pod, PodFinalizer) {
		if err := r.CachedClient.Update(ctx, pod); err != nil {
			return err
		}
	}

	// The API server usually removes a terminating Pod once its
	// finalizers are gone, but a stale object can keep the hostPort and
	// topology slot occupied indefinitely. Make deletion explicit after
	// VM cleanup so rollouts cannot get stuck behind old Pod objects.
	return r.CachedClient.Delete(ctx, pod, client.GracePeriodSeconds(0))
}

func (r *Reconciler) deleteByKey(ctx context.Context, namespace, name string) error {
	entry := r.Store.Get(namespace, name)
	if entry == nil {
		return nil
	}

	if entry.Readiness != nil {
		entry.Readiness.Stop()
		entry.Readiness = nil
	}
	if entry.MetricsForwarder != nil {
		entry.MetricsForwarder.Stop()
		entry.MetricsForwarder = nil
	}
	r.stopVNCForwarder(namespace, name, entry)

	_ = r.Tart.Stop(ctx, entry.VMName, 30*time.Second)
	if err := r.Tart.Delete(ctx, entry.VMName); err != nil {
		return fmt.Errorf("tart delete: %w", err)
	}
	_ = r.Tart.CleanupVMUserData(entry.VMName)
	r.Store.Delete(namespace, name)
	return nil
}

// podStatus reads the underlying VM and translates to a Pod status.
//
// Liveness signal layering:
//   - `tart ip` returns the last-leased address even *after* the VM
//     halts — relying on it alone leaves a halted VM stuck Running
//     forever (the runner image's dispatch-poll exits and shuts the
//     guest down after one job; without a fresh signal the warm
//     pool never refills).
//   - `tart list`'s State field is unreliable for backgrounded VMs
//     under Tart 2.32 — it stays "stopped" while the VM is running.
//   - For a VM this process started, the RunHandle reports the exit
//     (Reconcile publishes it, watchVM re-enqueues the Pod) and watchVM
//     finds the IP. For one it adopted after a restart, `pgrep tart run
//     <name>` is the liveness probe (watchAdoptedVM re-enqueues the Pod
//     when it turns false) and `tart ip` answers at once.
//
// PodSucceeded vs PodFailed: a clean shutdown (the runner image's
// `shutdown -h now` after a successful job) is Succeeded; a `tart
// run` exit with an error is Failed. Both transitions wake the
// watcher; the distinction is reflected in `kubectl describe`.
func (r *Reconciler) podStatus(ctx context.Context, pod *corev1.Pod) (*corev1.PodStatus, error) {
	entry := r.Store.Get(pod.Namespace, pod.Name)
	if entry == nil {
		return nil, nil
	}

	hostIP := r.NodeName
	if r.NodeIP != "" {
		hostIP = r.NodeIP
	}
	status := &corev1.PodStatus{
		StartTime: &entry.StartTS,
		HostIP:    hostIP,
	}

	// A VM this process started reports its own exit, which Reconcile turns
	// into the Pod's end (or a retried start) and watchVM re-enqueues the Pod
	// for. pgrep can see the process gone first, and would publish even a
	// failed start as a clean exit.
	running := true
	if entry.Run != nil {
		if _, exited := entry.Run.Exited(); exited {
			return nil, nil
		}
	} else {
		if !entry.adoptedWatched {
			entry.adoptedWatched = true
			r.watchAdoptedVM(types.NamespacedName{Namespace: pod.Namespace, Name: pod.Name}, entry)
		}
		var err error
		running, err = r.Tart.IsRunning(ctx, entry.VMName)
		if err != nil {
			// pgrep failed unexpectedly — leave the Pod Running on
			// the optimistic read so we don't flap on a transient
			// host hiccup. The next reconcile retries.
			status.Phase = corev1.PodRunning
			return status, nil
		}
	}

	if !running {
		// VM exited cleanly. Read the guest's exit report, and the time it
		// was written, before deleteByKey removes the status share they live in. No
		// `tart run` error is available on this path — the process is
		// simply gone — so the guest's own report is the only exit code
		// and the only exit time there will ever be.
		exitCode, exitReason := r.runnerTermination(entry, nil)
		finishedAt := runnerFinishedAt(entry)
		// Same reason as the terminal path: publish the guest's log while
		// the share still exists. This path has even less to go on — there
		// is no `tart run` error at all — so the log is the whole story.
		if tail := readRunnerLog(entry.StatusDir); tail != "" {
			log.FromContext(ctx).Info("runner log", "vm", entry.VMName, "runnerLog", tail)
		}
		logJobStart(ctx, entry)
		recordXcodeSelection(pod.Labels["tuist.dev/runner-pool"], entry.StatusDir)
		// Tear down the Tart clone + Store entry so the host state mirrors what
		// the API server will see post-update, then mark the Pod Succeeded so
		// the watcher refills the warm pool.
		_ = r.deleteByKey(ctx, pod.Namespace, pod.Name)
		status.Phase = corev1.PodSucceeded
		status.Reason = "TartRunExited"
		status.ContainerStatuses = terminatedContainerStatuses(
			pod, entry.VMName, entry.StartTS, finishedAt, exitCode, exitReason,
		)
		return status, nil
	}

	if ip := r.vmIP(ctx, entry); ip != "" {
		status.Phase = corev1.PodRunning
		// First time we see an IP for this VM is the
		// Pending→Running transition — observe the boot duration
		// once per VM. recoverState-materialised entries set
		// StartTS to "now" rather than the original clone time,
		// so an entry without an original StartTS lookalike
		// (BootObserved already true after recovery) is suppressed
		// — observing a "boot" we never witnessed would skew the
		// histogram toward zero.
		if !entry.BootObserved && !entry.StartTS.IsZero() {
			pool := pod.Labels["tuist.dev/runner-pool"]
			if pool == "" {
				pool = "unknown"
			}
			_, ipAt := entry.watchedIP()
			if ipAt.IsZero() {
				ipAt = time.Now()
			}
			vmBootDurationSeconds.WithLabelValues(pool).Observe(ipAt.Sub(entry.StartTS.Time).Seconds())
			entry.BootObserved = true
			entry.IPAt = ipAt
		}
		// For Pods that opt into scraping we report the host IP as
		// the Pod IP so existing pod-IP-based discovery (Alloy's
		// annotationAutodiscovery, Service endpoints, kube-state-
		// metrics) targets the host-side forwarder rather than the
		// VM's NAT-private address. Spin the forwarder up here too
		// — first podStatus after VM boot is when an upstream IP
		// becomes available. The PodIP rewrite is gated on the
		// forwarder actually starting: a bind failure (eg. another
		// Pod already on this host won the hostPort race) leaves
		// PodIP at the unreachable VM IP so Alloy harmlessly
		// times out instead of mis-scraping the other Pod's VM.
		// The Pod stays Ready because the BEAM is up regardless of
		// scraping plumbing — Oban consumption doesn't depend on it.
		status.PodIP = ip
		if _, scraped := metricsPortFromPod(pod); scraped && r.NodeIP != "" {
			if err := r.startMetricsForwarder(pod, entry); err != nil {
				log.FromContext(ctx).Error(err, "start metrics forwarder; leaving PodIP at VM IP so Alloy doesn't mis-scrape",
					"pod", pod.Namespace+"/"+pod.Name)
			} else {
				status.PodIP = r.NodeIP
			}
		}
		if err := r.syncVNCForwarder(ctx, pod, entry); err != nil {
			log.FromContext(ctx).Error(err, "sync VNC forwarder",
				"pod", pod.Namespace+"/"+pod.Name)
		}
		// Without a readinessProbe, Ready means "the VM process is alive
		// and has an IP", nothing more: a guest whose workload died after
		// boot still reads 1/1 Running. Customer runner Pods declare no
		// probe and stay on that path. With an httpGet or tcpSocket
		// readinessProbe, Ready is the latest result of a prober that runs
		// against the guest IP off this path (see readiness.go). Two
		// xcresult-processor outages had every Kubernetes-level signal
		// green throughout (2026-06-26 host NAT, 2026-08-12 expired
		// Tailscale pre-auth key), which is what the probe closes; the
		// scrape-target and queue-age rules in
		// infra/helm/k8s-monitoring/alerts.md still cover it from outside.
		// A wrong probe holds rollouts and PodDisruptionBudgets, so probes
		// stay opt-in per PodSpec and never gate deletion.
		ready := r.syncReadinessProbe(pod, entry, ip)
		readyCondition := corev1.PodCondition{Type: corev1.PodReady, Status: corev1.ConditionTrue}
		if !ready {
			readyCondition.Status = corev1.ConditionFalse
			readyCondition.Reason = "ReadinessProbeFailed"
			readyCondition.Message = "the guest has not passed its readinessProbe"
		}
		status.Conditions = []corev1.PodCondition{readyCondition}
		// tart-kubelet runs the Pod as a single VM with no per-container
		// CRI, so the API server receives no containerStatuses on its own
		// and `kubectl get pods` reads 0/N READY for a healthy VM. Mirror
		// the Ready condition above into synthesized statuses so the READY
		// column reflects the running workload.
		status.ContainerStatuses = runningContainerStatuses(pod, entry.VMName, entry.StartTS, ready)
	} else {
		// VM process is alive but IP isn't yet available — the
		// guest is still booting. Pending is the right read.
		status.Phase = corev1.PodPending
	}
	return status, nil
}

// runningContainerStatuses synthesizes the per-container statuses for a
// Pod whose Tart VM is up. tart-kubelet has no per-container runtime to
// source them from, so without this a healthy VM reports 0/N READY in
// `kubectl get pods` even though its Pod Ready condition is true. The
// statuses mirror that condition: each container reads Running, and
// Ready matches the Pod's readiness. Pod ↔ VM is 1:1 (multi-container
// Pods are rejected at admission), so this is effectively a single
// status.
func runningContainerStatuses(pod *corev1.Pod, vmName string, startedAt metav1.Time, ready bool) []corev1.ContainerStatus {
	started := true
	statuses := make([]corev1.ContainerStatus, 0, len(pod.Spec.Containers))
	for _, c := range pod.Spec.Containers {
		statuses = append(statuses, corev1.ContainerStatus{
			Name:         c.Name,
			Image:        c.Image,
			ContainerID:  "tart://" + vmName,
			Ready:        ready,
			Started:      &started,
			RestartCount: 0,
			State: corev1.ContainerState{
				Running: &corev1.ContainerStateRunning{StartedAt: startedAt},
			},
		})
	}
	return statuses
}

// Reasons published on a terminated runner container. The pair records
// whether the exit code came from the guest itself or is only tart's
// view of the VM process, because the two answer different questions and
// conflating them is how a runner death becomes unexplainable.
const (
	// The guest's EXIT trap reported its own exit code.
	runnerExitReasonCompleted = "Completed"
	runnerExitReasonError     = "Error"
	// No guest report. `tart run`'s own status is all we have, and it is
	// zero on every path the trap covers, so this is NOT evidence of a
	// clean job — only that the VM process ended without incident.
	runnerExitReasonUnreported = "TartRunExited"
	runnerExitReasonTartFailed = "TartRunFailed"
	// No guest exit report, but the guest reported a wedged logd and the
	// host stopped the VM (stopWedgedGuest).
	runnerExitReasonLogdWedged = "LogdWedged"
)

// terminatedContainerStatuses synthesizes the per-container statuses for
// a Pod whose VM has stopped.
//
// Without these the terminal PodStatus carries no containerStatuses at
// all — the running ones published earlier are replaced, not converted —
// and everything downstream that reads `state.terminated` goes blind on
// macOS. In the runners-controller that is three separate consumers: the
// `runner pod terminated` forensics line (exit code, signal, reason), the
// abnormal-end death-log capture, and the `finishedAt` that dates the
// billing session. All three are keyed on a field only Linux was ever
// filling in.
//
// Pod ↔ VM is 1:1 (multi-container Pods are rejected at admission), so
// this is effectively a single status.
func terminatedContainerStatuses(
	pod *corev1.Pod,
	vmName string,
	startedAt, finishedAt metav1.Time,
	exitCode int32,
	reason string,
) []corev1.ContainerStatus {
	started := false
	statuses := make([]corev1.ContainerStatus, 0, len(pod.Spec.Containers))
	for _, c := range pod.Spec.Containers {
		statuses = append(statuses, corev1.ContainerStatus{
			Name:        c.Name,
			Image:       c.Image,
			ContainerID: "tart://" + vmName,
			Ready:       false,
			Started:     &started,
			State: corev1.ContainerState{
				Terminated: &corev1.ContainerStateTerminated{
					ExitCode:    exitCode,
					Reason:      reason,
					StartedAt:   startedAt,
					FinishedAt:  finishedAt,
					ContainerID: "tart://" + vmName,
				},
			},
		})
	}
	return statuses
}

// runnerTermination resolves the exit code and reason to publish for a
// stopped VM, preferring the guest's own report over tart's.
//
// `runErr` is `tart run`'s exit status where the caller has it, and nil
// where the VM was observed gone without one (a kubelet restart, or the
// process reaped out from under us). Never fabricates: with no guest
// report the tart-level code is published under a reason that says so,
// rather than being dressed up as the runner's own.
func (r *Reconciler) runnerTermination(entry *Entry, runErr error) (int32, string) {
	if code, ok := readRunnerExit(entry.StatusDir); ok {
		if code == 0 {
			return 0, runnerExitReasonCompleted
		}
		return code, runnerExitReasonError
	}
	if readLogdWedged(entry.StatusDir) {
		return 1, runnerExitReasonLogdWedged
	}
	if runErr != nil {
		var exitErr *exec.ExitError
		if errors.As(runErr, &exitErr) && exitErr.ExitCode() > 0 {
			return int32(exitErr.ExitCode()), runnerExitReasonTartFailed
		}
		return 1, runnerExitReasonTartFailed
	}
	return 0, runnerExitReasonUnreported
}

// runnerFinishedAt resolves when the VM actually stopped, preferring
// observed exit times over the reconcile's own clock.
//
// The reconcile that notices a stop runs up to a poll interval (30s)
// plus teardown after the process ended, and this timestamp dates the
// billing session, so falling back to `now` bills that gap. Preference
// order:
//
//  1. The `tart run` handle's own exit stamp, taken beside `cmd.Wait`.
//     Exact, and available whenever the process died under this
//     kubelet.
//  2. The mtime of the guest's exit report, written as it halted. The
//     recovered path (`Run == nil` after a kubelet restart) has no
//     handle, and this is the closest thing to an exit time that
//     survives on disk.
//  3. Now. No evidence either way, so do not invent a bound.
func runnerFinishedAt(entry *Entry) metav1.Time {
	if entry.Run != nil {
		if at, ok := entry.Run.ExitedAt(); ok && !at.IsZero() {
			return metav1.NewTime(at)
		}
	}
	if at, ok := readRunnerExitTime(entry.StatusDir); ok {
		return metav1.NewTime(at)
	}
	return metav1.NewTime(time.Now())
}

// stopWedgedGuest stops the VM of a Pod whose guest reported a wedged logd that
// killing did not bring back. The guest cannot recover or halt itself then, so
// without this a job hangs until its own timeout and the VM holds its host
// after that. The stop runs in the
// background, off the single reconcile worker; the reconcile that sees `tart
// run` exit publishes the runner terminated with runnerExitReasonLogdWedged.
func (r *Reconciler) stopWedgedGuest(ctx context.Context, pod *corev1.Pod) {
	entry := r.Store.Get(pod.Namespace, pod.Name)
	if entry == nil || entry.LogdWedgedStopped || !readLogdWedged(entry.StatusDir) {
		return
	}
	entry.LogdWedgedStopped = true
	logger := log.FromContext(ctx)
	logger.Info("guest reported a wedged logd; stopping the VM", "vm", entry.VMName)
	if r.Recorder != nil {
		r.Recorder.Event(pod, corev1.EventTypeWarning, runnerExitReasonLogdWedged,
			"The guest's logd stopped draining logs, which blocks the job; stopping the VM")
	}
	go func(vm string) {
		if err := r.Tart.Stop(context.WithoutCancel(ctx), vm, time.Second); err != nil {
			logger.Error(err, "stop VM with a wedged logd", "vm", vm)
		}
	}(entry.VMName)
}

func (r *Reconciler) publishStatus(ctx context.Context, pod *corev1.Pod, status *corev1.PodStatus) error {
	// Keep the scheduler's PodScheduled condition: its transition time is the
	// only record of when the Pod bound. The runners-controller protects a
	// macOS Pod still pulling its golden for 20 minutes from that time; with
	// the condition gone it measured from creation, so a Pod that waited for a
	// seat first was retired mid-pull (2026-11-25, 26.5's warm runner on b08:
	// unschedulable 12 minutes, retired 15 minutes into its pull).
	scheduled := slices.IndexFunc(status.Conditions, func(c corev1.PodCondition) bool { return c.Type == corev1.PodScheduled })
	if previous := slices.IndexFunc(pod.Status.Conditions, func(c corev1.PodCondition) bool { return c.Type == corev1.PodScheduled }); scheduled < 0 && previous >= 0 {
		status.Conditions = append([]corev1.PodCondition{pod.Status.Conditions[previous]}, status.Conditions...)
	}
	pod.Status = *status
	return r.CachedClient.Status().Update(ctx, pod)
}

// publishRunnerHeartbeat mirrors the guest's liveness beat onto the Pod so
// the runners-controller can tell a warm runner from a Pod whose guest
// stopped polling. Only the host can see it: the beat is a file in the
// per-VM status share, and nothing off-Node can read that.
//
// Absence is load-bearing, in both directions:
//
//   - A Pod that has never carried these annotations is one this host
//     cannot speak for — no status share, or a runner image from before
//     the guest wrote a beat. The controller treats that as no signal
//     and keeps counting the Pod as capacity, so neither case can strand
//     a fleet by making every Pod look dead.
//   - Once published, they are never withdrawn. Clearing them on a read
//     failure would turn exactly the state worth reporting — a guest that
//     stopped beating — back into "no signal", which is the reading that
//     fails open.
//
// Best-effort: a failed patch leaves the previous beat in place and the
// next reconcile retries. Called after the status update rather than
// before, so this patch cannot invalidate the resourceVersion that update
// still needs.
func (r *Reconciler) publishRunnerHeartbeat(ctx context.Context, pod *corev1.Pod) error {
	if r.CachedClient == nil {
		return nil
	}
	entry := r.Store.Get(pod.Namespace, pod.Name)
	if entry == nil {
		return nil
	}
	state, beatAt, ok := readRunnerHeartbeat(entry.StatusDir)
	if !ok {
		return nil
	}
	// UTC, so the published value is comparable wherever it is read and
	// does not carry whatever offset the Mac host happens to be set to.
	beatAt = beatAt.UTC()
	// A beat dated ahead of the host reads as now. The guest cannot move
	// this file's mtime forward on its own — virtio-fs stamps it host-side
	// — but a clock step on the host can leave one behind, and publishing
	// a future timestamp would make the Pod look fresh for as long as the
	// skew lasts.
	now := time.Now().UTC()
	if beatAt.After(now) {
		beatAt = now
	}

	published := pod.Annotations[runnerHeartbeatAtAnnotation]
	if pod.Annotations[runnerHeartbeatStateAnnotation] == state {
		// Same state: republish only once the timestamp has moved enough
		// to be worth a write. An unparseable value republishes, which is
		// how a hand-edited or truncated annotation heals.
		//
		// The window is bounded at both ends, and the lower bound is the
		// one that is easy to miss. A host clock stepped backwards dates
		// every subsequent beat BEFORE what is already on the Pod, so a
		// bare "advanced less than the interval" test would suppress the
		// write on a negative delta and go on suppressing it for the whole
		// length of the rollback. The Pod would then carry a future-dated
		// beat that the controller compares against its own rolled-back
		// clock, which reads fresh no matter what the guest is doing —
		// precisely the state this signal exists to detect. A backwards
		// beat is new information, so it publishes; one write puts the
		// annotation back on the host's timeline and the throttle resumes.
		if at, err := time.Parse(time.RFC3339, published); err == nil {
			if moved := beatAt.Sub(at); moved >= 0 && moved < heartbeatRepublishInterval {
				return nil
			}
		}
	}

	patched := pod.DeepCopy()
	annotations := patched.GetAnnotations()
	if annotations == nil {
		annotations = map[string]string{}
	}
	annotations[runnerHeartbeatStateAnnotation] = state
	annotations[runnerHeartbeatAtAnnotation] = beatAt.Format(time.RFC3339)
	patched.SetAnnotations(annotations)
	if err := r.CachedClient.Patch(ctx, patched, client.MergeFrom(pod)); err != nil {
		return fmt.Errorf("patch runner heartbeat for %s/%s: %w", pod.Namespace, pod.Name, err)
	}
	return nil
}

// shouldAutomountSAToken mirrors kubelet's automount logic: the
// PodSpec's AutomountServiceAccountToken overrides the SA's
// default, falling back to true when neither is set explicitly
// (the apiserver's behavior). We only stage a token for Pods
// that actually want one — most workloads on tart-kubelet today
// don't, and minting + writing for them is wasted IO.
func shouldAutomountSAToken(pod *corev1.Pod) bool {
	if pod.Spec.AutomountServiceAccountToken != nil {
		return *pod.Spec.AutomountServiceAccountToken
	}
	return false
}

// podIsHandled returns true for Pods that fit tart-kubelet's contract:
// exactly one app container, no init or ephemeral containers. DaemonSets
// from kube-system that tolerate every taint will land on this Node;
// we skip them silently rather than fail-and-event-spam.
func podIsHandled(pod *corev1.Pod) bool {
	if len(pod.Spec.Containers) != 1 {
		return false
	}
	if len(pod.Spec.InitContainers) > 0 {
		return false
	}
	if len(pod.Spec.EphemeralContainers) > 0 {
		return false
	}
	return true
}

// vmResourcesFromPod returns the (cpu_cores, memory_mb) the VM
// should be sized to before `tart run`. Reads the first
// container's resources, preferring `limits` (a hard cap, the
// safer "this is the most we want this VM to consume") and
// falling back to `requests` (used by kube-scheduler for
// placement, often equal to limits in practice).
//
// Returns 0/0 when the Pod doesn't request anything specific —
// the caller skips `tart set` and the VM keeps the image's baked
// defaults. CPU is rounded down (millicores -> integer cores;
// 4000m -> 4); memory is rounded down to whole megabytes
// (Tart's `--memory` flag is integer MB).
func vmResourcesFromPod(c corev1.Container) (cpu int, memoryMB int) {
	cpu = pickIntCPU(c.Resources.Limits, c.Resources.Requests)
	memoryMB = pickIntMemoryMB(c.Resources.Limits, c.Resources.Requests)
	return cpu, memoryMB
}

// guestDiskGBAnnotation sizes the VM's disk in decimal GB (Tart's
// `--disk-size` unit). The runners-controller renders it from
// RunnerPoolSpec.PodDiskGB; keep the name in step with
// internal/podtemplate there.
const guestDiskGBAnnotation = "tuist.dev/guest-disk-gb"

// guestDiskGBFromPod returns the disk size the Pod asks for, 0 when it
// asks for none. A malformed value is an error rather than a silent
// default: the Pod's jobs were sized for the bigger disk.
func guestDiskGBFromPod(pod *corev1.Pod) (int, error) {
	value, ok := pod.Annotations[guestDiskGBAnnotation]
	if !ok {
		return 0, nil
	}
	gb, err := strconv.Atoi(value)
	if err != nil || gb <= 0 {
		return 0, fmt.Errorf("annotation %s=%q is not a positive whole number of GB", guestDiskGBAnnotation, value)
	}
	return gb, nil
}

func pickIntCPU(lists ...corev1.ResourceList) int {
	for _, list := range lists {
		if q, ok := list[corev1.ResourceCPU]; ok {
			// MilliValue() returns millicores as int64; integer
			// division by 1000 truncates toward zero. Quantity.Value()
			// rounds half-up which would over-promise on fractional
			// requests like 3500m -> 4 cores.
			return int(q.MilliValue() / 1000)
		}
	}
	return 0
}

func pickIntMemoryMB(lists ...corev1.ResourceList) int {
	for _, list := range lists {
		if q, ok := list[corev1.ResourceMemory]; ok {
			// Value() returns bytes; convert to MB.
			return int(q.Value() / (1024 * 1024))
		}
	}
	return 0
}

// VMNameForPod produces a Tart-safe VM name. Tart accepts alphanum +
// dashes; Pod names are already DNS-1123 (lowercase alphanum + dashes)
// so we join namespace + name. When the join exceeds Tart's 63-char
// cap we keep the first (max - 9) bytes and append `-` + an 8-char
// SHA-256 prefix of the full namespace/name. Plain truncation would
// collapse two Pods that diverge after byte 63 onto the same VM name;
// the hash suffix preserves uniqueness without making short names ugly.
//
// Exported so the kubelet's startup recovery pass can match running
// Tart VMs back to the Pods that created them after an agent restart.
func VMNameForPod(pod *corev1.Pod) string {
	name := pod.Namespace + "-" + pod.Name
	const max = 63
	if len(name) <= max {
		return name
	}
	sum := sha256.Sum256([]byte(pod.Namespace + "/" + pod.Name))
	suffix := "-" + hex.EncodeToString(sum[:4])
	return name[:max-len(suffix)] + suffix
}

// === In-memory Pod ↔ VM map ================================================

// Entry is the kubelet-side bookkeeping for one running Pod.
//
// Run is the handle to the backgrounded `tart run` process. It is
// nil for entries materialised by recoverState after a kubelet
// restart — those VMs are still running on the host but the
// process is no longer a child of this kubelet, so we can't observe
// its exit. The reconciler treats `Run == nil` as "trust IP probe
// alone" and skips the post-launch exit check.
//
// MetricsForwarder is the host-side TCP relay (host_ip:port →
// vm_ip:port) for Pods that opt into Prometheus scraping via the
// `prometheus.io/scrape` annotation. nil for Pods without the
// annotation and for entries materialised by recoverState — the
// next reconcile-and-restart cycle will set one up.
//
// VNCForwarder is the host-side TCP relay (node_ip:ephemeral_port →
// Tart's host-local VNC endpoint) for requested VNC sessions. Sensitive
// Tart endpoint state lives under Reconciler.VNCControlDir, while Pod
// annotations carry only server-consumable relay readiness metadata.
type Entry struct {
	PodName string
	PodUID  string
	VMName  string
	StartTS metav1.Time
	Run     *tart.RunHandle
	// BootObserved is true after we've recorded
	// `tart_kubelet_vm_boot_duration_seconds` for this VM. The
	// histogram observes once per VM (at the Pending→Running
	// transition), not per reconcile — observing on every
	// podStatus would skew the distribution toward `0` for
	// long-lived VMs that get reconciled hundreds of times.
	BootObserved bool
	// IPAt is when this host first saw the VM's IP; zero for a boot it did not witness.
	IPAt              time.Time
	BootTimingLogged  bool
	MetricsForwarder  *Forwarder
	VNCForwarder      *TCPForwarder
	VNCRelayTokenHash string

	// Readiness runs the Pod's readinessProbe against the guest. Nil for
	// Pods without one and until the guest first has an IP.
	Readiness *readinessProber
	// readinessUnsupportedReported keeps the Warning for a probe this
	// runtime cannot evaluate to one event per VM.
	readinessUnsupportedReported bool

	// StatusDir is the host path of the guest-writable status share; empty for non-runner Pods.
	StatusDir string

	// LogdWedgedStopped is set once stopWedgedGuest has started stopping this VM.
	LogdWedgedStopped bool

	// runStartedAt is when `tart run` started; zero for a VM this process did
	// not start.
	runStartedAt time.Time
	// adoptedWatched is set once watchAdoptedVM follows this VM. Only the
	// reconcile worker reads and writes it.
	adoptedWatched bool
	// ip and ipAt are what watchVM found, guarded by ipMu: it writes them off
	// the reconcile worker.
	ipMu sync.Mutex
	ip   string
	ipAt time.Time
}

func (e *Entry) watchedIP() (string, time.Time) {
	e.ipMu.Lock()
	defer e.ipMu.Unlock()
	return e.ip, e.ipAt
}

func (e *Entry) setWatchedIP(ip string, at time.Time) {
	e.ipMu.Lock()
	defer e.ipMu.Unlock()
	e.ip, e.ipAt = ip, at
}

// Store is a tiny thread-safe map. Backed by in-memory state — on
// kubelet restart it's repopulated by listing Tart VMs and matching
// names to Pods (handled in main.go's reconcile-on-startup pass).
type Store struct {
	mu    sync.RWMutex
	items map[string]*Entry
}

// NewStore returns an empty Store.
func NewStore() *Store { return &Store{items: map[string]*Entry{}} }

func key(namespace, name string) string { return namespace + "/" + name }

// Get returns the entry or nil.
func (s *Store) Get(namespace, name string) *Entry {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.items[key(namespace, name)]
}

// Put records an entry.
func (s *Store) Put(namespace, name string, e *Entry) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.items[key(namespace, name)] = e
}

// Delete drops an entry.
func (s *Store) Delete(namespace, name string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.items, key(namespace, name))
}

// Snapshot returns a copy of the current items.
func (s *Store) Snapshot() map[string]*Entry {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make(map[string]*Entry, len(s.items))
	for k, v := range s.items {
		out[k] = v
	}
	return out
}

// nodeAccessRetry is how long to wait before retrying a Pod whose references
// this host may not read yet: 250 ms, doubling with each 403 in a row, up to
// the usual 30 s. The grant usually lands within a second of the bind, and a
// cold runner's whole boot waits on it, so the first retries are short.
func (r *Reconciler) nodeAccessRetry(uid types.UID) time.Duration {
	r.accessMu.Lock()
	defer r.accessMu.Unlock()
	if r.accessWaits == nil {
		r.accessWaits = map[types.UID]int{}
	}
	n := r.accessWaits[uid]
	r.accessWaits[uid] = n + 1
	retry := 250 * time.Millisecond
	for i := 0; i < n && retry < 30*time.Second; i++ {
		retry *= 2
	}
	return min(retry, 30*time.Second)
}

// runStartupWindow is how soon after `tart run` starts an exit counts as a
// failed start, retried on the same Pod, rather than the end of the Pod's VM.
const runStartupWindow = 5 * time.Second

// immediateExit reports whether the VM's `tart run` exited inside
// runStartupWindow, before the guest had an IP.
func immediateExit(entry *Entry) bool {
	if ip, _ := entry.watchedIP(); ip != "" || entry.runStartedAt.IsZero() {
		return false
	}
	at, ok := entry.Run.ExitedAt()
	return ok && at.Sub(entry.runStartedAt) < runStartupWindow
}

// watchVM follows a VM this process started, off the single reconcile worker,
// and re-enqueues its Pod when the guest gets an IP and when `tart run` exits.
// Without it the reconciler saw both only on the Pod's 30 s requeue, and an
// exited VM held its scheduler slot for up to that long (on 2026-12-18 the
// next Pod bound within 1.4 s of the old one turning Succeeded, but that took
// 1 to 30 s after `tart run` exited). `tart ip --wait` used to run inside the
// reconcile and held every other Pod on the host for up to 30 s per call.
func (r *Reconciler) watchVM(key types.NamespacedName, entry *Entry) {
	done := entry.Run.Done()
	go func() {
		for {
			ctx, cancel := context.WithCancel(context.Background())
			go func() {
				select {
				case <-done:
				case <-ctx.Done():
				}
				cancel()
			}()
			ip, err := r.Tart.IP(ctx, entry.VMName)
			cancel()
			if err == nil && ip != "" {
				entry.setWatchedIP(ip, time.Now())
				r.requeue(key)
				break
			}
			select {
			case <-done:
				r.requeue(key)
				return
			case <-time.After(time.Second):
			}
		}
		<-done
		r.requeue(key)
	}()
}

// adoptedVMPollInterval is how often watchAdoptedVM checks an adopted VM's
// `tart run` process.
const adoptedVMPollInterval = 2 * time.Second

// watchAdoptedVM follows a VM this process adopted instead of started (one
// running across a tart-kubelet restart, from recoverState or createPod), which
// has no RunHandle to report its exit. It polls `pgrep` off the reconcile
// worker and re-enqueues the Pod once the process is gone, so the Pod ends
// within the poll interval instead of on its 30 s requeue. Evidence: on
// 2026-12-21 a warm runner booted before the 13:03 restart on
// larch-runner-b04 read Running for 38 s after `tart run` exited. It stops
// once the Pod's Store entry is no longer this one.
func (r *Reconciler) watchAdoptedVM(key types.NamespacedName, entry *Entry) {
	go func() {
		for r.Store.Get(key.Namespace, key.Name) == entry {
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			running, err := r.Tart.IsRunning(ctx, entry.VMName)
			cancel()
			if err == nil && !running {
				r.requeue(key)
				return
			}
			time.Sleep(adoptedVMPollInterval)
		}
	}()
}

// vmIP returns the guest's IP, or "" while it has none. A VM this process
// started has a watcher; one it adopted after a restart booted long before,
// so `tart ip` answers at once.
func (r *Reconciler) vmIP(ctx context.Context, entry *Entry) string {
	if entry.Run != nil {
		ip, _ := entry.watchedIP()
		return ip
	}
	ip, err := r.Tart.IP(ctx, entry.VMName)
	if err != nil {
		return ""
	}
	return ip
}

// requeue enqueues the Pod now. A queue that stays full leaves it to the
// periodic requeue.
func (r *Reconciler) requeue(key types.NamespacedName) {
	if r.requeueEvents == nil {
		return
	}
	ref := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Namespace: key.Namespace, Name: key.Name}}
	select {
	case r.requeueEvents <- event.GenericEvent{Object: ref}:
	case <-time.After(30 * time.Second):
	}
}

// nodeAccessGranted resets the backoff once the Pod got past its references.
func (r *Reconciler) nodeAccessGranted(uid types.UID) {
	r.accessMu.Lock()
	defer r.accessMu.Unlock()
	delete(r.accessWaits, uid)
}
