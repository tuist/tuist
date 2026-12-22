package v1alpha1

import metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

// RunnerPoolSpec is the operator-facing declarative shape for a
// fleet of runners (macOS on Scaleway Mac minis, or Linux on
// Hetzner Cloud). The chart renders one RunnerPool CR per entry in
// `runnersFleet.pools` / `runnersFleetLinux.pools`; the controller
// maintains `Replicas` Pods + per-Pod ServiceAccounts on hosts
// matching `FleetSelector`.
//
// Multiple RunnerPools coexist in the same namespace so different
// runner images (e.g. Xcode versions, base macOS releases, Linux
// distros) can be surfaced as distinct fleets. Customers route to
// a fleet by putting its `DispatchLabel` in their workflow's
// `runs-on`; the Tuist server's webhook handler matches the
// workflow_job's labels against every pool's `DispatchLabel` and
// enqueues against the matching fleet. `RunnerLabels` carry the
// OS/arch triple stamped on the GitHub runner at JIT mint time.
//
// No customer fields here — customers are not modeled on the K8s
// side. Runner availability is gated server-side by the `:runners`
// feature flag.
type RunnerPoolSpec struct {
	// Linux cache volumes require a dedicated host filesystem and a node-local agent.
	// Empty disables the feature. Never expose CacheVolumeRoot without SubPathExpr.
	// +optional
	CacheVolumeRoot string `json:"cacheVolumeRoot,omitempty"`
	// +optional
	CacheVolumeURL string `json:"cacheVolumeURL,omitempty"`
	// DockerCache moves each job's dockerd onto its repository's Docker cache
	// volume. It needs cache volumes. The dind sidecar then runs a supervisor
	// that owns dockerd and the mount socket, so turning it on replaces the
	// pool's Pods.
	// +optional
	DockerCache bool `json:"dockerCache,omitempty"`

	// Labels are stamped on the Pods + SAs the controller creates;
	// not the GitHub Actions runner labels (those come from
	// `DispatchLabel` at JIT-mint time).
	// +optional
	Labels []string `json:"labels,omitempty"`

	// Replicas is the count of Pods the controller maintains. The
	// chart's `runnersFleet.pools[].replicas` flows straight into
	// this field. Across all pools in a namespace, the sum should fit
	// within the host fleet's guest capacity — which is NOT the host
	// count on a mixed-SKU fleet: a Mac mini admits
	// `allocatable memory / podMemoryMB` guests, so one M2-L
	// contributes one slot and one M4-XL contributes two. Apple's SLA
	// caps any single host at two.
	// +kubebuilder:default=0
	Replicas int32 `json:"replicas,omitempty"`

	// Image is the OCI ref of the runner Tart image, digest-pinned.
	Image string `json:"image"`

	// AgentImage is the OCI ref of Tuist's runner agent bundle
	// (/opt/tuist-agent in the Linux runner image's `sidecar` target),
	// digest-pinned. Set it when Image is
	// a job image Tuist did not build: an init container copies the bundle
	// into a volume the runner container mounts at /opt/tuist, the runner
	// starts from there, and the dind sidecar's externals come from this
	// image rather than from Image. Linux only, and it requires the
	// controller's separate sidecar image so the dispatch token never runs
	// in Image. Empty runs Image as Tuist's runner image.
	// +optional
	AgentImage string `json:"agentImage,omitempty"`

	// ImagePool makes the pool run account images: each runner Pod runs the
	// image of one queued job (the server's per-image demand,
	// `scaling.Signals.Images`) with the agent bundle from AgentImage, and
	// takes only jobs of that image. Image is then unused by its Pods and
	// never makes them stale. Linux only; requires AgentImage.
	// +optional
	ImagePool bool `json:"imagePool,omitempty"`

	// FleetSelector is the value of `tuist.dev/fleet=<name>` Pods
	// in this pool pin to via nodeSelector. Multiple RunnerPools
	// can share a node fleet (bin-pack different images on the
	// same Mac mini hosts) or split (dedicated capacity per image).
	FleetSelector string `json:"fleetSelector"`

	// Site, when set, pins the pool's Pods to the rack site's Nodes
	// (`node.cluster.x-k8s.io/rack-site=<site>`) within its fleet. A rack
	// fleet spans every site whose runners are on, so a pool that must run
	// at one site, such as a smoke pool testing that rack, names it. Empty
	// places the pool anywhere in its fleet.
	// +optional
	Site string `json:"site,omitempty"`

	// DispatchLabel is the GitHub Actions runner label customers
	// put in `runs-on` to target this fleet. The webhook handler
	// matches `workflow_job.labels` against every pool's
	// DispatchLabel; the dispatch endpoint includes it in the JIT
	// mint so the resulting runner registers with the label and
	// GitHub binds the workflow_job to it.
	//
	// One-per-fleet is enforced by the server-side webhook (two
	// pools with the same label would non-deterministically route).
	DispatchLabel string `json:"dispatchLabel"`

	// RunnerLabels are stamped on the GitHub Actions runner at
	// JIT-mint time, in addition to DispatchLabel which is always
	// appended. Conventionally `["self-hosted", "<os>", "<arch>"]`
	// (e.g. macOS pool: `["self-hosted", "macOS", "ARM64"]`; Linux
	// pool: `["self-hosted", "Linux", "X64"]`). The chart renders
	// this field for every pool (per-OS defaults applied in the
	// helm template), so the server treats absent/empty as a chart
	// bug rather than substituting a default.
	RunnerLabels []string `json:"runnerLabels"`

	// OS is the host OS for this pool's Pods. Drives nodeSelector
	// and tolerations on the controller side. `darwin` (default,
	// for backward compat with v1 macOS pools) targets Mac mini
	// nodes running tart-kubelet; `linux` targets standard Linux
	// nodes on the Hetzner Cloud fleet.
	// +kubebuilder:default=darwin
	// +optional
	OS string `json:"os,omitempty"`

	// PodCPUMilli + PodMemoryMB shape the runner Pod's
	// resources.requests. For macOS pools the values are tied to
	// Mac mini host capacity minus VZ overhead so tart-kubelet's
	// `tart set` lines up with the host budget. For Linux pools
	// the values are standard cgroup requests against the bare-metal
	// host's vCPU/RAM (or per-microVM allocations when running
	// behind a Kata + Firecracker `RuntimeClass`).
	// +kubebuilder:default=8000
	PodCPUMilli int32 `json:"podCPUMilli,omitempty"`
	// +kubebuilder:default=14336
	PodMemoryMB int32 `json:"podMemoryMB,omitempty"`

	// PodDiskGB grows a macOS runner VM's disk to this many decimal GB
	// before it boots (tart-kubelet's `tart set --disk-size`, from the
	// Pod's `tuist.dev/guest-disk-gb` annotation); the guest grows its
	// APFS container into the space. Zero keeps the image's disk. It can
	// only grow the image's, and costs the host disk only as a job writes.
	// Ignored for Linux pools.
	// +kubebuilder:validation:Minimum=0
	// +optional
	PodDiskGB int32 `json:"podDiskGB,omitempty"`

	// RuntimeClass, when set, is stamped on the runner Pod's
	// `spec.runtimeClassName`. The chart's `kata-qemu` RuntimeClass
	// wraps each Pod in a microVM with its own kernel — required on
	// Linux pools because the controller attaches a privileged
	// docker:dind sidecar to every Linux runner Pod. The microVM
	// keeps the sidecar's privileged surface off the bare-metal
	// host.
	// +optional
	RuntimeClass string `json:"runtimeClass,omitempty"`

	// NestedVirtualization gives the runner container a usable /dev/kvm,
	// so a job can run hardware-accelerated guests of its own, such as
	// x86_64 Android emulators. Linux `kata-qemu` pools only. The Pod
	// boots the KVM-enabled guest kernel the CAPI provider installs on
	// every Kata host, lands only on hosts labelled
	// `tuist.dev/kata-kvm=true` (the provider's proof that the kernel is
	// installed and the host runs KVM with nesting on), and requests one
	// `devices.tuist.dev/kvm` from the kvm-device-plugin DaemonSet, which
	// is what injects the device node into the unprivileged runner
	// container. The microVM stays the isolation boundary; what the pool
	// adds is the host's nested-virtualization code path, reachable from
	// the guest kernel.
	// +optional
	NestedVirtualization bool `json:"nestedVirtualization,omitempty"`

	// LargeShapeHosts lets a Linux pool use the hosts labelled
	// tuist.dev/large-shape-host=true, and prefer them. Pools without it
	// never schedule there, and agent sandboxes are reclaimed from them, so
	// those hosts stay free for shapes that need nearly a whole host (16
	// vCPU on a RISE-L). Such a pool still runs on the rest of the fleet.
	// +optional
	LargeShapeHosts bool `json:"largeShapeHosts,omitempty"`

	// BorrowLargeShapeHosts lets a Linux pool without largeShapeHosts
	// reserve a large-shape host whose only runner is an idle warm one of a
	// large shape, once its queued Pods have been refused for capacity for
	// a minute. The reservation retires that runner and labels the host
	// (podtemplate.LargeShapeLentLabel) so this pool's Pods may seat there
	// until it releases. A host is lent only while another idle warm
	// large-shape runner stays on the large-shape hosts beyond their own
	// queued jobs.
	// +optional
	BorrowLargeShapeHosts bool `json:"borrowLargeShapeHosts,omitempty"`

	// PairOnHost steers a Linux pool's Pods onto hosts that already run a
	// Pod of the same shape, so a shape that takes half a host (8 vCPU on a
	// RISE-L) fills hosts two at a time instead of leaving the other half to
	// small runners. Other Linux pools prefer hosts without such a Pod. The
	// match is by shape (CPU and memory), so a rollout's `-candidate` pool
	// pairs with its line's pool. Preferences only: a Pod still lands
	// wherever it fits.
	// +optional
	PairOnHost bool `json:"pairOnHost,omitempty"`

	// ExclusiveCPUs gives each runner Pod whole physical cores to itself.
	// The Pod carries one Guaranteed Pod-level budget (`spec.resources`,
	// requests equal to limits at podCPUMilli and podMemoryMB) instead of
	// container-level CPU and memory, so the runner, dind and the other
	// sidecars share one exclusive CPU set. It lands only on hosts labelled
	// `tuist.dev/pod-level-resource-managers=true`, which the CAPI provider
	// writes on Kata hosts whose kubelet runs the pod-level resource
	// managers and Kata's static sandbox sizing. Linux `kata-qemu` pools
	// only, and podCPUMilli must be a whole, even number of CPUs, because
	// those hosts allocate whole physical cores of two threads each.
	// +optional
	ExclusiveCPUs bool `json:"exclusiveCPUs,omitempty"`

	// GuestVCPUs caps how many CPUs an exclusive-CPU runner's guest brings
	// online (`maxcpus=` on the Kata guest kernel command line). The host
	// counts SMT threads as CPUs, so an exclusive Pod of podCPUMilli 8000 is
	// four whole cores of two threads each; with GuestVCPUs 4 the guest runs
	// one vCPU per core and the sibling threads stay idle, which gives the
	// job four cores of throughput instead of two. Requires ExclusiveCPUs and
	// at most podCPUMilli/1000. Zero leaves every CPU online.
	// +optional
	GuestVCPUs int32 `json:"guestVCPUs,omitempty"`

	// Provisioning bounds how many Linux Kata sandboxes may be starting at
	// once across pools that share this pool's FleetSelector, and how long a
	// bound Pod may take to start its dispatch poller. The bound is
	// maxConcurrentPerNode times the fleet's healthy node count, using the
	// lowest per-node value configured by sibling pools so a mismatched pool
	// cannot weaken the shared safety boundary.
	//
	// Linux only. macOS runner Pods use the Tart host lifecycle and do not
	// participate in this admission gate.
	// +optional
	Provisioning *RunnerPoolProvisioning `json:"provisioning,omitempty"`

	// IdleTimeoutSeconds bounds how long a runner that has registered
	// with GitHub but has not been handed a job stays alive. The runner
	// image's watchdog reads it as `TUIST_RUNNER_IDLE_TIMEOUT_SECONDS`:
	// if no `ACTIONS_RUNNER_HOOK_JOB_STARTED` marker appears within the
	// window, it terminates the runner so the Pod completes and the
	// reconciler recycles it. A runner executing a job has written the
	// marker and is never terminated. 0 disables the watchdog.
	//
	// The bound is necessary because GitHub assigns a queued job to any
	// label-eligible runner, independently of which one the server
	// minted for it. A runner whose job GitHub placed on a sibling
	// otherwise waits indefinitely, holding warm-pool capacity that
	// reads as busy — the Pod's owner label is stamped at claim, not at
	// execution, so the reconciler cannot tell it apart from a runner
	// mid-job. The in-Pod marker is the only signal that distinguishes
	// them.
	//
	// This bounds only the post-claim window between registering and
	// being handed work (normally seconds); a Pod still polling for a
	// claim has no runner container yet and is unaffected.
	// +optional
	IdleTimeoutSeconds int32 `json:"idleTimeoutSeconds,omitempty"`

	// Autoscaling is the optional queue-depth-driven autoscaling
	// config for this pool. When `Enabled` is true the
	// runners-controller patches `spec.replicas` on a 5 s cadence
	// using the Tuist server's desired-replicas endpoint. Disabled
	// pools stay at a static `Replicas` value (the v1 macOS shape).
	// +optional
	Autoscaling *RunnerPoolAutoscaling `json:"autoscaling,omitempty"`

	// Rollout bounds how aggressively Pods with a stale image or
	// RuntimeClass revision are replaced. An image roll can make each
	// affected node pull a large image before it can boot a replacement;
	// a RuntimeClass roll changes admission-time sandbox accounting.
	// The controller caps unavailable serving capacity and only retires
	// more stale Pods as current-template Pods become warm. Absent block
	// means the built-in default (5%, minimum 1).
	// +optional
	Rollout *RunnerPoolRollout `json:"rollout,omitempty"`
}

// RunnerPoolAutoscaling carries the autoscaling knobs. Lives in
// its own struct so an absent block (the v1 default) keeps
// `RunnerPoolSpec` byte-identical to its pre-autoscaling shape on
// the wire — no `autoscaling: null` noise on every macOS pool.
// CRD defaults for the two optional fields whose zero value is
// meaningful. Kept in sync with the `default:` markers in
// crds/tuist.dev_runnerpools.yaml; the accessors below apply them when a
// field is unset so the apiserver default and the in-process default
// never disagree.
const (
	defaultMinWarmPoolFloor         int32 = 1
	defaultScaleDownCooldownSeconds int32 = 300
)

// A field here may keep the plain `int32` + `omitempty` only when its
// CRD default equals its Go zero value; `enabled` (default false) and
// `maxReplicas` (default 0) qualify. The two fields whose default is
// non-zero use `*int32` instead: `omitempty` on a plain `int32` drops a
// deliberate 0, which the apiserver cannot tell from "unset" and so
// replaces with the CRD default — and the controller serializes the
// whole spec whenever it adds the drain finalizer
// (runnerpool_controller.go). A pointer keeps the distinction: nil
// serializes to nothing (so the apiserver default applies, and a typed
// client that never set the field gets it), while a non-nil 0 serializes
// as 0 (so a deliberate zero survives the round-trip). Read them through
// the OrDefault accessors, never the raw pointer.
type RunnerPoolAutoscaling struct {
	// Enabled flips the autoscaling reconciler on for this pool.
	// When false, the controller leaves `spec.replicas` alone.
	// +optional
	Enabled bool `json:"enabled,omitempty"`

	// MinWarmPoolFloor is the preferred lower bound (target) for the
	// desired warm pool size; the server's rolling 95th percentile of
	// occupied runner sessions can lift the effective target higher. It
	// is a target, not a hard floor: in a shared Linux fleet (multiple
	// shape pools bin-packing on one bare-metal node pool), the fleet
	// allocator can
	// squeeze an idle pool's desired below this value under memory
	// contention to admit another shape's real queued work. macOS pools
	// and uncontended Linux pools honor it as a floor; real load
	// (occupied runners + queued jobs) is always funded above it.
	//
	// Pointer so a deliberate 0 ("this pool holds no warm capacity")
	// survives serialization; nil means unset and defaults to 1. Read
	// via MinWarmPoolFloorOrDefault.
	// +optional
	MinWarmPoolFloor *int32 `json:"minWarmPoolFloor,omitempty"`

	// MaxLearnedWarmPoolFloor caps the warm floor the server learns from
	// the pool's own jobs: the burst its jobs arrive in, kept idle above
	// the pool's load while the pool has had a job in the last day. 0
	// turns the learned floor off, leaving only MinWarmPoolFloor.
	// +optional
	MaxLearnedWarmPoolFloor int32 `json:"maxLearnedWarmPoolFloor,omitempty"`

	// MinLearnedWarmPoolFloor raises the learned floor to at least this
	// many while the pool is in use (work now or a job in the last hour),
	// still capped by MaxLearnedWarmPoolFloor. For a pool where one
	// account's fan-outs are larger than the pool's 90th percentile burst.
	// 0, the default, keeps the learned value.
	// +optional
	MinLearnedWarmPoolFloor int32 `json:"minLearnedWarmPoolFloor,omitempty"`

	// LearnedSpareHoldMinutes counts the pool as in use, for its learned
	// floor, for this many minutes after it last had work
	// (status.lastDemandAt, stamped every ten minutes), instead of only the
	// hour the server's p95 looks back. For a pool whose bursts come a few
	// hours apart. 0, the default, keeps the one hour.
	// +optional
	LearnedSpareHoldMinutes int32 `json:"learnedSpareHoldMinutes,omitempty"`

	// LearnedSpareFromHourUTC and LearnedSpareUntilHourUTC count the pool
	// as in use, for its learned floor, every day from the first hour
	// (inclusive) until the second (exclusive), UTC, so the day's first
	// burst lands on warm runners. Off unless From is below Until.
	// +optional
	LearnedSpareFromHourUTC int32 `json:"learnedSpareFromHourUTC,omitempty"`
	// +optional
	LearnedSpareUntilHourUTC int32 `json:"learnedSpareUntilHourUTC,omitempty"`

	// ProtectFloorFromSandboxes keeps the pool's MinWarmPoolFloor idle
	// runners on Linux from being reclaimed by sandbox carve-outs: they are
	// not reported as reclaimable CPU or memory and are never retired for a
	// carve-out's growth. A runner that fills a whole host then holds that
	// host whole, so the shape always has seats for its floor. Each floor
	// seat no idle runner holds yet marks a host for the server to place new
	// sandbox work on last (annotation tuist.dev/sandbox-avoid-for) until a
	// runner seats. Warm runners above the floor stay reclaimable.
	// +optional
	ProtectFloorFromSandboxes bool `json:"protectFloorFromSandboxes,omitempty"`

	// DedicatedHosts keeps this many Linux hosts for the pool against other
	// pools' queued jobs. Hosts marked for its protected floor
	// (ProtectFloorFromSandboxes) normally lose their taint when queued jobs
	// need their CPU; up to DedicatedHosts less the hosts its runners
	// already hold, busy or idle, keep it. Past that the floor yields as
	// before, so a busy pool does not take ever more hosts. It acts only
	// through the floor's hosts, so a pool with MinWarmPoolFloor 0 keeps
	// none. 0, the default, lets every floor host yield.
	// +optional
	DedicatedHosts int32 `json:"dedicatedHosts,omitempty"`

	// MaxReplicas is the hard ceiling on the autoscaler-driven
	// `spec.replicas` value. 0 disables autoscaling-driven scale
	// changes (the static `spec.replicas` still applies).
	// +optional
	MaxReplicas int32 `json:"maxReplicas,omitempty"`

	// ScaleDownCooldownSeconds is the minimum time the controller
	// waits between successive scale-down actions for this pool.
	// Anti-thrash guard.
	//
	// Pointer so a deliberate 0 ("scale down as soon as demand drops")
	// survives serialization; nil means unset and defaults to 300. Read
	// via ScaleDownCooldownSecondsOrDefault.
	// +optional
	ScaleDownCooldownSeconds *int32 `json:"scaleDownCooldownSeconds,omitempty"`

	// HoldRecentPeak keeps the pool sized to the server's 95th percentile
	// of concurrent runners over the last hour after load falls. False
	// sizes it to current load plus minWarmPoolFloor, for pools whose jobs
	// arrive in one-off bursts the last hour does not predict.
	//
	// Pointer so a deliberate false survives serialization; nil means
	// unset and defaults to true. Read via HoldRecentPeakOrDefault.
	// +optional
	HoldRecentPeak *bool `json:"holdRecentPeak,omitempty"`
}

const (
	defaultMaxConcurrentProvisioningPerNode int32 = 6
	defaultProvisioningStartTimeoutSeconds  int32 = 300
)

// RunnerPoolProvisioning carries the Linux Kata sandbox admission knobs.
// Pointer fields preserve a deliberate zero for startTimeoutSeconds while
// allowing the custom-resource defaults to distinguish an omitted value.
type RunnerPoolProvisioning struct {
	// MaxConcurrentPerNode is the maximum number of Linux runner Pods that
	// may be waiting for their dispatch poller to start per healthy fleet
	// node, across all sibling pools sharing the same operating system and
	// FleetSelector. The controller multiplies it by the node count to get
	// the shared fleet ceiling, and uses the lowest sibling value so one
	// mismatched pool cannot weaken the fleet boundary. Default 6.
	// +kubebuilder:default=6
	// +kubebuilder:validation:Minimum=1
	// +optional
	MaxConcurrentPerNode *int32 `json:"maxConcurrentPerNode,omitempty"`

	// StartTimeoutSeconds bounds how long a Linux runner Pod that has been
	// assigned to a node may wait for its dispatch poller to start. Timed-out
	// Pods are reaped so failed Kata sandboxes release their admission slot.
	// Unscheduled Pods are not timed out. Default 300; 0 disables the timeout.
	// +kubebuilder:default=300
	// +kubebuilder:validation:Minimum=0
	// +optional
	StartTimeoutSeconds *int32 `json:"startTimeoutSeconds,omitempty"`
}

func (p *RunnerPoolProvisioning) MaxConcurrentPerNodeOrDefault() int32 {
	// The custom-resource schema rejects 0. Keep the non-positive fallback
	// defensive for typed test clients and clusters whose schema has not yet
	// been upgraded; unlike StartTimeoutSeconds, zero never disables this cap.
	if p == nil || p.MaxConcurrentPerNode == nil || *p.MaxConcurrentPerNode <= 0 {
		return defaultMaxConcurrentProvisioningPerNode
	}
	return *p.MaxConcurrentPerNode
}

func (p *RunnerPoolProvisioning) StartTimeoutSecondsOrDefault() int32 {
	if p == nil || p.StartTimeoutSeconds == nil {
		return defaultProvisioningStartTimeoutSeconds
	}
	return *p.StartTimeoutSeconds
}

// MinWarmPoolFloorOrDefault returns the configured floor, or the CRD
// default when the field is unset (nil). The apiserver normally fills
// the default in on admission, so nil is the belt-and-suspenders path —
// but reading through this accessor means a nil never reaches the
// allocator as a 0 and silently zeroes a pool's warm floor.
func (a *RunnerPoolAutoscaling) MinWarmPoolFloorOrDefault() int32 {
	if a == nil || a.MinWarmPoolFloor == nil {
		return defaultMinWarmPoolFloor
	}
	return *a.MinWarmPoolFloor
}

// ScaleDownCooldownSecondsOrDefault returns the configured cooldown, or
// the CRD default when unset (nil).
func (a *RunnerPoolAutoscaling) ScaleDownCooldownSecondsOrDefault() int32 {
	if a == nil || a.ScaleDownCooldownSeconds == nil {
		return defaultScaleDownCooldownSeconds
	}
	return *a.ScaleDownCooldownSeconds
}

// HoldRecentPeakOrDefault returns the configured value, or the CRD
// default (true) when unset.
func (a *RunnerPoolAutoscaling) HoldRecentPeakOrDefault() bool {
	if a == nil || a.HoldRecentPeak == nil {
		return true
	}
	return *a.HoldRecentPeak
}

// RunnerPoolRollout carries the Pod-template rollout throttle knob.
// Its own pointer struct keeps the spec wire-identical for pools that
// do not override the default.
type RunnerPoolRollout struct {
	// MaxConcurrentPercent caps unavailable serving capacity during a
	// rollout, as a percentage of the pool's replica count, floored,
	// with a hard minimum of 1 so a rollout always makes progress.
	// Lower keeps more of the warm pool serving during a rollout at the
	// cost of slower replacement. Default 5.
	// +kubebuilder:default=5
	// +kubebuilder:validation:Minimum=1
	// +kubebuilder:validation:Maximum=100
	// +optional
	MaxConcurrentPercent int32 `json:"maxConcurrentPercent,omitempty"`
}

// RunnerPoolStatus is the observed state of the pool.
type RunnerPoolStatus struct {
	// ObservedReplicas is the count of Pods the controller
	// currently owns.
	// +optional
	ObservedReplicas int32 `json:"observedReplicas,omitempty"`

	// LastReconcile is the timestamp of the last successful
	// reconcile pass for this pool.
	// +optional
	LastReconcile metav1.Time `json:"lastReconcile,omitempty"`

	// LastScaleDownAt is the timestamp of the last autoscaler
	// scale-down action. The controller's cooldown gate reads
	// this to avoid scaling down twice in quick succession.
	// +optional
	LastScaleDownAt *metav1.Time `json:"lastScaleDownAt,omitempty"`

	// ObservedImage is the `spec.image` value the controller last
	// recorded an `ImageRolledAt` for. The reconciler updates this
	// (and bumps `ImageRolledAt`) on every reconcile where it differs
	// from the live spec, including the very first reconcile of a
	// freshly-created pool.
	// +optional
	ObservedImage string `json:"observedImage,omitempty"`

	// PreviousImage is the `spec.image` the pool ran before
	// ObservedImage. tart-kubelet reads it to pull the current image on
	// hosts that hold the previous one before its GC reaps that golden,
	// so a release costs those hosts only what changed.
	// +optional
	PreviousImage string `json:"previousImage,omitempty"`

	// ImageRolledAt is when the controller most recently observed
	// `spec.image` changing. The server-side dispatch endpoint reads
	// this to stagger stale-Pod drains across a rolling window —
	// without it, every idle warm Pod would receive HTTP 410 on the
	// same poll tick and the warm pool would briefly drop to zero
	// before replacements boot. Each Pod's slot is a deterministic
	// hash of its name, so the schedule is stateless across server
	// replicas and survives a restart mid-rollout.
	// +optional
	ImageRolledAt metav1.Time `json:"imageRolledAt,omitempty"`

	// UnplaceableSince is when this pool most recently began holding
	// demand the scheduler could not place, and has held continuously
	// since. Nil means the pool is placing everything it wants.
	//
	// It lives on the pool rather than being derived from Pod ages
	// because the reaper deletes an unplaced Pod at
	// `provisioning.startTimeoutSeconds` (300s by default) and the pool
	// immediately recreates it. A starvation clock read from
	// `pod.CreationTimestamp` therefore restarts every five minutes and
	// can never measure a starvation longer than one reap cycle — which
	// is exactly the window a node reservation needs to converge. The
	// reservation state machine reads this to decide both when a pool
	// has waited long enough to be worth draining a host for, and which
	// of several starved pools on a fleet goes first.
	// +optional
	UnplaceableSince *metav1.Time `json:"unplaceableSince,omitempty"`

	// LastDemandAt is when the autoscaler last saw the pool with real work
	// (occupied, queued or held at an account's limit), stamped at most
	// every demandStampInterval. tart-kubelet ranks the images it keeps
	// within a host's golden budget by it, so the images in use stay on
	// every host and the idle ones give way.
	// +optional
	LastDemandAt *metav1.Time `json:"lastDemandAt,omitempty"`
}

// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:resource:path=runnerpools,scope=Namespaced,shortName=rpool
// +kubebuilder:printcolumn:name="Replicas",type=integer,JSONPath=".spec.replicas"
// +kubebuilder:printcolumn:name="Observed",type=integer,JSONPath=".status.observedReplicas"
// +kubebuilder:printcolumn:name="DispatchLabel",type=string,JSONPath=".spec.dispatchLabel"
// +kubebuilder:printcolumn:name="Age",type="date",JSONPath=".metadata.creationTimestamp"

// RunnerPool declares one Mac mini fleet's worth of runners.
type RunnerPool struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   RunnerPoolSpec   `json:"spec,omitempty"`
	Status RunnerPoolStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true

// RunnerPoolList is a list of RunnerPool.
type RunnerPoolList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []RunnerPool `json:"items"`
}

func init() {
	SchemeBuilder.Register(&RunnerPool{}, &RunnerPoolList{})
}
