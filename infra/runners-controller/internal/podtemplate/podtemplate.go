// Package podtemplate builds the runner Pod manifest from a
// RunnerPool spec. The Pod is single-shot: it polls the Tuist
// server's dispatch endpoint with the projected, audience-scoped
// ServiceAccount token as a Bearer token, gets a JIT runner config
// back when a queue entry is claimed, registers the GitHub Actions
// runner against that JIT, runs one job, and exits.
//
// On Linux the Pod is split into two containers for credential
// isolation (see Build): a `poller` init container that holds the
// token and stages the minted JIT, and a `runner` main container
// that holds no token and runs the (untrusted) workflow under only
// the job-scoped JIT. On macOS the whole flow runs inside a single
// Tart VM — the VM is the isolation boundary and tart-kubelet
// projects the token into it separately.
//
// At boot the Pod has no customer binding — the SA carries
// `tuist.dev/runner-pool=<pool>` only. The server stamps
// `tuist.dev/runner-pool-owner=<account>` onto the Pod's labels
// at the moment it claims a queue entry (so subsequent
// `max_concurrent` counts include this Pod).
package podtemplate

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
)

const (
	// RackSiteNodeLabel carries a rack host's site on its Node. A pool with
	// `spec.site` selects it within its fleet.
	//
	// CONTRACT: must match cluster-api-provider-tuist's
	// `v1alpha1.RackSiteNodeLabel`.
	RackSiteNodeLabel = "node.cluster.x-k8s.io/rack-site"

	// RuntimeClassRevisionAnnotation is the deterministic revision Helm
	// derives from the Linux RuntimeClass name and fixed overhead. The
	// RunnerPool carries the desired revision and each Pod records the
	// revision used at creation so the controller can roll old admission
	// accounting without inspecting mutable cluster state.
	RuntimeClassRevisionAnnotation = "tuist.dev/runtime-class-revision"

	// GuestDiskGBAnnotation carries RunnerPoolSpec.PodDiskGB to
	// tart-kubelet, which grows the macOS VM's disk to it before boot.
	GuestDiskGBAnnotation = "tuist.dev/guest-disk-gb"

	// ReservationTaintKey is the taint the controller puts on a node it
	// is draining to make room for a pool whose Pods no node can seat
	// right now. Its value is the pool the node is being held for, and
	// every runner Pod tolerates that key at its OWN pool's value — so a
	// reserved node stops admitting everyone else's Pods while the seat
	// it is clearing accumulates, and admits the reserved pool's Pod the
	// moment it fits.
	//
	// NoSchedule, never NoExecute: the Pods already on the node are
	// running customer jobs and must finish. The controller retires the
	// IDLE ones itself, which is the only eviction a reservation does.
	//
	// A dedicated taint rather than a cordon. Cordoning would make the
	// node indistinguishable from one Cluster API is replacing, and
	// `reapIdlePodsOnCordonedNodes` would then retire the reserved pool's
	// own Pod the moment it landed and was still warm-polling — the
	// reservation would eat its own result.
	ReservationTaintKey = "tuist.dev/reserved-for"

	// FloorTaintKey is the taint the controller puts on a host it keeps
	// whole for a pool's protected warm floor (protectFloorFromSandboxes).
	// Like the reservation it is NoSchedule and its value is the pool,
	// which alone tolerates it, so other pools' runners stop packing onto
	// the host while its jobs finish. Unlike a reservation it does not
	// reclaim sandboxes and has no timeout: it lifts once the floor seats.
	FloorTaintKey = "tuist.dev/floor-for"

	// LargeShapeHostLabel marks a Linux host kept for whole-host shapes:
	// only pools with spec.largeShapeHosts schedule there, and agent
	// sandboxes are reclaimed from it. A label rather than a taint, so the
	// host DaemonSets (KVM plugins, cache volumes, sandboxd for its
	// reclaim) keep running on it. An operator sets it by hand.
	LargeShapeHostLabel = "tuist.dev/large-shape-host"

	// LargeShapeLentLabel is on a large-shape host while a pool with
	// spec.borrowLargeShapeHosts holds its reservation. Its value is the
	// pool's ReservationValue, and that pool's Pods may seat there. The
	// reservation taint alone cannot say so: node affinity matches labels.
	LargeShapeLentLabel = "tuist.dev/large-shape-lent-to"

	// RemoteExecutionHostLabel marks a Linux host that runs a remote
	// execution worker (the remote-execution chart's sharedHosts selector).
	// Pools with spec.largeShapeHosts never seat there: a whole-host runner
	// would take the CPU the worker grows its VMs into.
	RemoteExecutionHostLabel = "tuist.dev/remote-execution-host"

	// ShardStorageSiteLabel names the site whose shard store a Linux host's
	// jobs download from. That store is reachable only over the private
	// network, so the host takes runners once it also has
	// PrivateNetworkLabel, which the CAPI provider sets when every peer
	// routes to it. Hosts without a site need neither.
	ShardStorageSiteLabel = "node.cluster.x-k8s.io/shard-storage-site"
	PrivateNetworkLabel   = "tuist.dev/private-network"

	// PairShapeLabel marks the Pods of a pool with spec.pairOnHost with its
	// shape (pairShape), which the same shape's Pods prefer to sit beside
	// and every other Linux runner prefers to avoid.
	PairShapeLabel = "tuist.dev/pair-shape"

	// KVMNodeLabel marks a Kata host the CAPI provider has proven can run
	// nested guests: the KVM-enabled guest kernel is installed, the Kata
	// configuration accepts it per Pod, and host KVM runs with nesting on.
	//
	// CONTRACT: the provider (`kataKVMNodeLabel` in
	// infra/cluster-api-provider-tuist/controllers/linux) writes this label
	// and the kvm-device-plugin DaemonSet selects on it; the three live in
	// separate modules, so they are coupled by this convention.
	KVMNodeLabel = "tuist.dev/kata-kvm"

	// PodLevelResourceManagersNodeLabel marks a Kata host whose kubelet runs
	// the pod-level resource managers and whose Kata sizes VMs from the
	// Pod-level budget. Only there may a runner Pod carry one: elsewhere
	// Kata would boot a VM from every container's copy of the budget.
	//
	// CONTRACT: the provider (`PodLevelResourceManagersLabel` in
	// infra/cluster-api-provider-tuist/controllers/linux) writes it.
	PodLevelResourceManagersNodeLabel = "tuist.dev/pod-level-resource-managers"

	// KVMResourceName is the extended resource kvm-device-plugin
	// advertises. Allocating it is what puts /dev/kvm into the runner
	// container's OCI spec; the Kata agent then creates the node inside
	// the guest, where it resolves to the guest kernel's own KVM device.
	KVMResourceName corev1.ResourceName = "devices.tuist.dev/kvm"

	// MacosVMResource is the extended resource a macOS host advertises one of
	// per VM slot it can run (two). A darwin runner Pod requests one, and so
	// does the sandbox service's reservation, so the scheduler never binds a
	// runner into a seat a sandbox holds.
	//
	// CONTRACT: tart-kubelet (`nodeagent.MacosVMResource`) advertises it.
	MacosVMResource corev1.ResourceName = "tuist.dev/macos-vm"

	// KVMContainersAnnotation names, comma-separated, the containers
	// kvm-nri-plugin gives /dev/kvm to (internal/kvmnri). Exclusive-CPU
	// pools use it instead of KVMResourceName.
	KVMContainersAnnotation = "tuist.dev/kvm-containers"

	// KVMGuestKernelPath is the stable path the CAPI provider points at the
	// installed KVM-enabled guest kernel (`kataKVMKernelLink` there).
	KVMGuestKernelPath = "/opt/kata/share/kata-containers/vmlinux-tuist-kvm.container"

	// KataHypervisorAnnotationPrefix marks RunnerPool annotations Build
	// copies onto a Kata pool's Pods.
	KataHypervisorAnnotationPrefix = "io.katacontainers.config.hypervisor."

	// kataKernelAnnotation selects the guest kernel per Pod. Honoured only
	// because the provider's Kata drop-in adds `kernel` to the hypervisor's
	// enable_annotations.
	kataKernelAnnotation = "io.katacontainers.config.hypervisor.kernel"

	// KataKernelParamsAnnotation appends to the Kata guest kernel command
	// line (KataKernelParams).
	KataKernelParamsAnnotation = "io.katacontainers.config.hypervisor.kernel_params"

	// CRIRuntimeHandlerAnnotation tells containerd which runtime handler's
	// snapshotter a Pod's image pulls unpack into. KataRuntimeHandler is the
	// handler behind every Kata RuntimeClass the chart renders.
	CRIRuntimeHandlerAnnotation = "io.containerd.cri.runtime-handler"
	KataRuntimeHandler          = "kata-qemu"

	// jitMountPath is where the JIT-handoff emptyDir is mounted in
	// both the poller (rw) and runner (ro) containers. Deliberately
	// not under /var/run — the dind sidecar owns that mount in the
	// runner container.
	jitMountPath = "/var/lib/tuist-runner"
	// jitFilePath is the file the poller writes the minted JIT to and
	// the runner reads it from.
	jitFilePath = jitMountPath + "/jit"

	// dindReportMountPath is where the metrics sidecar reads the dind
	// sidecar's /var/run on cache-volume pools.
	dindReportMountPath = "/var/run/tuist-dind"
	// workPath is the runner's work directory. It must match the
	// `work_folder` the server mints into the JIT config (`mint_jit`
	// in `Tuist.Runners`, `/home/runner/work` on Linux to mirror
	// GitHub-hosted's layout), NOT the runner's own default
	// of `<runner root>/_work`: the runner honors the JIT's absolute
	// path and never touches the default. Mounting the shared volume
	// anywhere else leaves the real work directory container-local,
	// which is invisible to dockerd in the dind sidecar and breaks
	// every `jobs.<id>.container` job.
	workPath = "/home/runner/work"
	// shellSocketPath sits on its own volume rather than under
	// workPath: the runner bind-mounts the whole work directory into
	// a job container as /__w, and the socket is the runner
	// container's PTY entry point — it has no business inside the
	// tree a workflow reads and writes.
	shellSocketMountPath = "/var/lib/tuist-runner-shell"
	shellSocketPath      = shellSocketMountPath + "/shell.sock"
	// externalsPath is the runner's `externals` directory — the node
	// runtimes the runner bind-mounts into a job container as /__e.
	// dockerd resolves that mount in the dind sidecar's namespace, so
	// the directory has to exist there under the same path. Unlike
	// the work directory this one is fixed by the runner image
	// layout, not by the JIT.
	externalsPath = "/home/runner/actions-runner/externals"
	// externalsStagePath is where the staging container mounts the
	// shared externals volume. Deliberately not externalsPath, which
	// would shadow the source being copied.
	externalsStagePath = "/mnt/dind-externals"
	// agentRoot is where a pool with `agentImage` mounts Tuist's runner
	// agent in the runner container (TUIST_AGENT_ROOT): bin, share, state
	// and the actions runner, copied from agentImageRoot in the agent image.
	// agentStagePath is where the copying init container mounts that volume.
	agentRoot      = "/opt/tuist"
	agentImageRoot = "/opt/tuist-agent"
	agentStagePath = "/mnt/tuist-agent"
	// externalsStagedMarker is written into the shared externals volume
	// once the whole copy is in place. The poller waits for it before its
	// first claim, so a job never starts against a partial copy.
	externalsStagedMarker = ".tuist-externals-staged"
	// agentStagedMarker is the same for the agent bundle's volume.
	agentStagedMarker = ".tuist-agent-staged"
	// externalsStageTimeoutTicks bounds that wait in 0.1 s ticks (120 s).
	// Past it the poller exits non-zero and the Pod fails, as it did
	// when the copy was a blocking init container.
	externalsStageTimeoutTicks = 1200
)

// Build returns the Pod manifest the controller stamps on the API
// server. `dispatchURL` is the externally-reachable dispatch URL
// the Pod uses (`/api/internal/runners/dispatch`); macOS Tart VMs
// bypass cluster networking via vmnet and need this public path.
// `dispatchInternalURL`, when non-empty, overrides for `linux`
// pools — those Pods live on the cluster's CNI and hit Hetzner
// Cloud LB hairpin when they try to reach the public ingress IP
// from inside the cluster, so they must use the in-cluster
// Service URL instead.
//
// `dindImage` is the OCI ref of the dockerd sidecar baked into
// every Linux runner Pod (k8s 1.29+ native sidecar). Empty skips
// the sidecar, which is fine for macOS-only installs.
//
// `sidecarImage` is the Tuist-owned image the poller, metrics and shell
// sidecars run. They hold the pool's dispatch token, so they must not run
// the job's image, which a custom image may replace. Empty keeps them on
// `pool.Spec.Image`, for installs that publish no separate sidecar image.
//
// `clusterDNSIP` + `clusterDomain`, when set, ride to macOS Pods as
// TUIST_CLUSTER_DNS_IP / TUIST_CLUSTER_DOMAIN: tart-kubelet stages
// the Pod env into the VM's /etc/tuist.env, and dispatch-poll.sh
// writes an /etc/resolver/<domain> entry from them so the
// dispatch-provided `cache_endpoint_url` (`*.svc.cluster.local`)
// resolves inside the VM. Linux Pods are on the CNI's DNS already
// and don't get them.
//
// Returns an error (fails closed) when a Linux pool would get the
// privileged dind sidecar without `spec.runtimeClass == kata-qemu`.
// The sidecar runs `privileged: true`; that's only safe because the
// kata-qemu microVM is the isolation boundary. Without the runtime
// class the Pod falls back to runc on the host kernel and the
// privileged container escapes onto the bare-metal host — so refuse
// to build it rather than ship an unbounded privileged container.
func Build(pool *tuistv1.RunnerPool, podName, saName, dispatchURL, dispatchInternalURL, dindImage, sidecarImage, registryMirror, clusterDNSIP, clusterDomain, executionEndpoint string) (*corev1.Pod, error) {
	cpu := resource.NewMilliQuantity(int64(pool.Spec.PodCPUMilli), resource.DecimalSI)
	injectAgent := pool.Spec.AgentImage != ""
	// A job image Tuist did not build must never run a container that holds
	// the dispatch token, so the sidecars need their own image here.
	if injectAgent && (pool.Spec.OS != "linux" || sidecarImage == "") {
		return nil, fmt.Errorf("refusing to build runner Pod with agentImage: pool %q needs os linux and the controller's sidecar image", pool.Name)
	}
	if pool.Spec.ImagePool && !injectAgent {
		return nil, fmt.Errorf("refusing to build runner Pod for image pool %q without agentImage", pool.Name)
	}
	if sidecarImage == "" {
		sidecarImage = pool.Spec.Image
	}
	mem := resource.NewQuantity(int64(pool.Spec.PodMemoryMB)*1024*1024, resource.BinarySI)

	if pool.Spec.OS == "linux" && dindImage != "" && !IsKataRuntimeClass(pool.Spec.RuntimeClass) {
		return nil, fmt.Errorf("refusing to build Linux runner Pod with privileged dind sidecar: pool %q has runtimeClass %q, want kata-qemu", pool.Name, pool.Spec.RuntimeClass)
	}
	// Under runc, /dev/kvm would be the host's own device rather than the
	// guest's, so nested virtualization is only offered inside the microVM.
	if pool.Spec.NestedVirtualization && (pool.Spec.OS != "linux" || !IsKataRuntimeClass(pool.Spec.RuntimeClass)) {
		return nil, fmt.Errorf("refusing to build runner Pod with nested virtualization: pool %q needs os linux and runtimeClass kata-qemu", pool.Name)
	}

	// A Pod-level budget rules out the devices.tuist.dev/kvm device plugin:
	// pod-level admission skips device allocation, and concurrent KVM
	// allocations at container start can panic the kubelet
	// (https://github.com/kubernetes/kubernetes/issues/143490). Those Pods get
	// /dev/kvm from the kvm-nri-plugin DaemonSet instead (internal/kvmnri).
	kvmThroughNRI := pool.Spec.NestedVirtualization && pool.Spec.ExclusiveCPUs

	if pool.Spec.ExclusiveCPUs {
		if pool.Spec.OS != "linux" || !IsKataRuntimeClass(pool.Spec.RuntimeClass) {
			return nil, fmt.Errorf("refusing to build runner Pod with exclusive CPUs: pool %q needs os linux and runtimeClass kata-qemu", pool.Name)
		}
		// The static CPU manager pins only whole CPUs, and full-pcpus-only
		// rejects a count that does not fill whole two-thread cores.
		if pool.Spec.PodCPUMilli <= 0 || pool.Spec.PodCPUMilli%2000 != 0 {
			return nil, fmt.Errorf("refusing to build runner Pod with exclusive CPUs: pool %q asks for %dm CPU, want a whole, even number of CPUs", pool.Name, pool.Spec.PodCPUMilli)
		}
	}
	if pool.Spec.GuestVCPUs != 0 && (!pool.Spec.ExclusiveCPUs || pool.Spec.GuestVCPUs < 0 || pool.Spec.GuestVCPUs > pool.Spec.PodCPUMilli/1000) {
		return nil, fmt.Errorf("refusing to build runner Pod with guestVCPUs %d: pool %q needs exclusiveCPUs and at most podCPUMilli/1000 (%d)", pool.Spec.GuestVCPUs, pool.Name, pool.Spec.PodCPUMilli/1000)
	}

	nodeSelector, tolerations := schedulingFor(pool)

	effectiveDispatchURL := dispatchURL
	if pool.Spec.OS == "linux" && dispatchInternalURL != "" {
		effectiveDispatchURL = dispatchInternalURL
	}

	linuxPod := pool.Spec.OS == "linux"
	cacheVolumes := pool.Spec.CacheVolumeRoot != ""
	if pool.Spec.DockerCache && !cacheVolumes {
		return nil, fmt.Errorf("pool %q enables the Docker cache without cache volumes", pool.Name)
	}
	if cacheVolumes && (!linuxPod || !IsKataRuntimeClass(pool.Spec.RuntimeClass) || !filepath.IsAbs(pool.Spec.CacheVolumeRoot) || filepath.Clean(pool.Spec.CacheVolumeRoot) == "/" || pool.Spec.CacheVolumeURL == "" || dindImage == "") {
		return nil, fmt.Errorf("cache volumes require a Linux Kata pool, dind, an absolute dedicated root and an agent URL")
	}

	// Env consumed by the dispatch poll loop. On macOS the loop runs
	// inside the Tart VM, so this is the runner container's env. On
	// Linux it runs in the dedicated poller init container.
	dispatchEnv := []corev1.EnvVar{
		{Name: "TUIST_RUNNER_DISPATCH_URL", Value: effectiveDispatchURL},
		{Name: "TUIST_RUNNER_POOL", Value: pool.Name},
		{
			Name: "TUIST_RUNNER_POD_NAME",
			ValueFrom: &corev1.EnvVarSource{
				FieldRef: &corev1.ObjectFieldSelector{FieldPath: "metadata.name"},
			},
		},
		{
			// dispatch-poll.sh keys claim de-dup on (pool, pod_uid)
			// so a recreated-same-name Pod gets a fresh slot. With
			// set -u, the script bails before its first poll if this
			// env is missing.
			Name: "TUIST_RUNNER_POD_UID",
			ValueFrom: &corev1.EnvVarSource{
				FieldRef: &corev1.ObjectFieldSelector{FieldPath: "metadata.uid"},
			},
		},
	}

	if !linuxPod && clusterDNSIP != "" {
		// In-VM cluster DNS for the runner-cache path (macOS only:
		// Linux Pods resolve cluster names via the CNI's DNS).
		// dispatch-poll.sh writes /etc/resolver/<domain> from these
		// before its first poll.
		dispatchEnv = append(dispatchEnv,
			corev1.EnvVar{Name: "TUIST_CLUSTER_DNS_IP", Value: clusterDNSIP},
			corev1.EnvVar{Name: "TUIST_CLUSTER_DOMAIN", Value: clusterDomain},
		)
	}

	resources := corev1.ResourceRequirements{
		Requests: corev1.ResourceList{
			corev1.ResourceCPU:    *cpu,
			corev1.ResourceMemory: *mem,
		},
		// kata sizes the microVM from container limits (default 2 GiB
		// without). Setting limit == request gives the VM the budget
		// the chart asks for.
		Limits: corev1.ResourceList{
			corev1.ResourceCPU:    *cpu,
			corev1.ResourceMemory: *mem,
		},
	}
	// With exclusive CPUs the budget moves to the Pod, so every container
	// shares the one exclusive CPU set and dind's Docker containers count
	// against the job's budget. A container keeping its own CPU and memory
	// would get an exclusive slice of its own and leave the sidecars none.
	var podResources *corev1.ResourceRequirements
	if pool.Spec.ExclusiveCPUs {
		podResources = &corev1.ResourceRequirements{Requests: resources.Requests, Limits: resources.Limits}
		resources = corev1.ResourceRequirements{Requests: corev1.ResourceList{}, Limits: corev1.ResourceList{}}
	}
	if pool.Spec.NestedVirtualization && !kvmThroughNRI {
		resources.Requests[KVMResourceName] = resource.MustParse("1")
		resources.Limits[KVMResourceName] = resource.MustParse("1")
	}

	// Defaults are the macOS shape: a single runner container running
	// the poll loop inside the Tart VM, with the default automount
	// (tart-kubelet projects the audience-scoped token into the VM
	// separately). The Linux branch below overrides all of these.
	automount := true
	runnerEnv := dispatchEnv
	var runnerCommand []string
	// The runner's externals directory, and the image and path the dind
	// sidecar's copy of it comes from: the job image's own runner, or the
	// agent bundle when the job image is not Tuist's.
	runnerExternals, externalsSourceImage, externalsSource := externalsPath, pool.Spec.Image, externalsPath
	if injectAgent {
		runnerExternals = agentRoot + "/actions-runner/externals"
		externalsSourceImage = pool.Spec.AgentImage
		externalsSource = agentImageRoot + "/actions-runner/externals"
	}
	var runnerMounts []corev1.VolumeMount
	var volumes []corev1.Volume
	var initContainers []corev1.Container

	if linuxPod {
		// Token isolation (credential split). The dispatch SA token
		// is the one credential a warm Pod holds that can claim a
		// pending workflow_job — it's pool-scoped, not job-scoped, so
		// a Pod that reads it could race the warm pool to claim other
		// tenants' jobs. Untrusted fork workflow code runs in the
		// runner container, so that container must never see it.
		//
		// Split the Pod in two:
		//   * poller (init container) — mounts the token, runs the
		//     dispatch poll loop, and on a claim stages the minted,
		//     job-scoped JIT config onto a shared emptyDir.
		//   * runner (main container) — holds no token. kubelet won't
		//     start it until the poller init container exits, so it
		//     starts only once a JIT is staged, reads it, and runs the
		//     one job. The JIT binds the runner to a single workflow
		//     run, so leaking it post-claim grants nothing the runner
		//     isn't already entitled to.
		//
		// A warm-standby Pod therefore sits in Init (poller polling)
		// rather than Running until a job is claimed.
		automount = false

		volumes = append(volumes,
			// JIT handoff. emptyDir scoped to this single-tenant Pod:
			// the poller (running as root) writes the JIT here, the
			// runner reads it. Unlike the token, the worst a leak
			// yields is the single-job JIT the runner already runs
			// under.
			corev1.Volume{Name: "tuist-runner-jit", VolumeSource: corev1.VolumeSource{EmptyDir: &corev1.EmptyDirVolumeSource{}}},
			// Audience-scoped projected token (audience=
			// tuist-runners-dispatch). Default automount is off, so
			// this is the only SA token in the Pod, and it is mounted
			// into the poller alone. Even exfiltrated it is useless
			// against the kube-apiserver (wrong audience, 1h TTL, SA
			// GC'd on Pod exit).
			corev1.Volume{
				Name: "tuist-runner-token",
				VolumeSource: corev1.VolumeSource{
					Projected: &corev1.ProjectedVolumeSource{
						DefaultMode: ptr(int32(0o400)),
						Sources: []corev1.VolumeProjection{{
							ServiceAccountToken: &corev1.ServiceAccountTokenProjection{
								Audience:          "tuist-runners-dispatch",
								ExpirationSeconds: ptr(int64(3600)),
								Path:              "token",
							},
						}},
					},
				},
			},
		)

		pollerEnv := append(append([]corev1.EnvVar{}, dispatchEnv...),
			corev1.EnvVar{Name: "TUIST_RUNNER_JIT_OUTPUT_PATH", Value: jitFilePath},
		)

		// The runner container starts the local PTY socket server and
		// then runs run-job.sh: read the staged JIT and exec ./run.sh
		// under it. It carries no dispatch env and no token mount; the
		// shell sidecar connects to the local socket only after the
		// server has authorized a terminal session for this job.
		runnerCommand = []string{
			"sh",
			"-c",
			"TUIST_RUNNER_SHELL_PTY_SERVER=1 /usr/local/bin/runner-shell-agent & exec /usr/local/bin/run-job.sh",
		}
		runnerEnv = []corev1.EnvVar{
			{Name: "TUIST_RUNNER_JIT_PATH", Value: jitFilePath},
			{Name: "TUIST_RUNNER_SHELL_SOCKET", Value: shellSocketPath},
			{Name: "TUIST_RUNNER_SHELL_WORKDIR", Value: workPath},
		}
		// The in-cluster remote execution gateway. Struo connects there
		// directly instead of through the advertised public endpoint's
		// load balancer, which can sit in another data center.
		if executionEndpoint != "" {
			runnerEnv = append(runnerEnv, corev1.EnvVar{Name: "TUIST_EXECUTION_ENDPOINT", Value: executionEndpoint})
		}
		volumes = append(volumes,
			corev1.Volume{Name: "work", VolumeSource: corev1.VolumeSource{EmptyDir: &corev1.EmptyDirVolumeSource{}}},
			corev1.Volume{Name: "shell-sock", VolumeSource: corev1.VolumeSource{EmptyDir: &corev1.EmptyDirVolumeSource{}}},
		)
		runnerMounts = []corev1.VolumeMount{
			{Name: "tuist-runner-jit", MountPath: jitMountPath, ReadOnly: true},
			{Name: "work", MountPath: workPath},
			{Name: "shell-sock", MountPath: shellSocketMountPath},
		}
		if injectAgent {
			// The job image is not Tuist's: copy the agent bundle into a volume
			// and start the runner from it, leaving the image itself unchanged.
			// The copy runs as root to write the root-owned emptyDir and hands
			// the runner the directories it writes (its root and state).
			//
			// A native sidecar with a marker, like dind-externals below, so the
			// VM starts dockerd while it runs. With dind the runner mounts that
			// sidecar's copy of the externals, most of the bundle, instead of
			// getting a second one: only a self-update writes there, and
			// run-job.sh starts the runner with --disableupdate.
			runnerCommand = []string{
				"sh",
				"-c",
				"TUIST_RUNNER_SHELL_PTY_SERVER=1 " + agentRoot + "/bin/runner-shell-agent & exec " + agentRoot + "/bin/run-job.sh",
			}
			runnerEnv = append(runnerEnv, corev1.EnvVar{Name: "TUIST_AGENT_ROOT", Value: agentRoot})
			volumes = append(volumes, corev1.Volume{Name: "tuist-agent", VolumeSource: corev1.VolumeSource{EmptyDir: &corev1.EmptyDirVolumeSource{}}})
			runnerMounts = append(runnerMounts, corev1.VolumeMount{Name: "tuist-agent", MountPath: agentRoot})
			agentCopy := "cp -a " + agentImageRoot + "/. " + agentStagePath + "/; "
			if dindImage != "" {
				runnerMounts = append(runnerMounts, corev1.VolumeMount{Name: "dind-externals", MountPath: runnerExternals, ReadOnly: true})
				agentCopy = "mkdir -p " + agentStagePath + "/actions-runner/externals; " +
					"for f in " + agentImageRoot + "/* " + agentImageRoot + "/actions-runner/* " + agentImageRoot + "/actions-runner/.[!.]*; do " +
					"[ -e \"$f\" ] || continue; " +
					"case \"$f\" in " + agentImageRoot + "/actions-runner|" + externalsSource + ") continue;; esac; " +
					"d=\"${f%/*}\"; cp -a \"$f\" \"" + agentStagePath + "${d#" + agentImageRoot + "}/\"; done; "
			}
			initContainers = append(initContainers, corev1.Container{
				Name:    "agent",
				Image:   pool.Spec.AgentImage,
				Command: []string{"sh", "-c"},
				Args: []string{"set -e; if [ ! -e " + agentStagePath + "/" + agentStagedMarker + " ]; then " +
					agentCopy +
					"chown -R 1000:1000 " + agentStagePath + "/actions-runner " + agentStagePath + "/state; " +
					"touch " + agentStagePath + "/" + agentStagedMarker + "; fi; " +
					"trap 'exit 0' TERM; sleep infinity & wait"},
				VolumeMounts:    []corev1.VolumeMount{{Name: "tuist-agent", MountPath: agentStagePath}},
				RestartPolicy:   ptr(corev1.ContainerRestartPolicyAlways),
				SecurityContext: &corev1.SecurityContext{RunAsUser: ptr(int64(0))},
			})
		}

		// Linux pods get a dockerd sidecar (k8s 1.29+ native sidecar:
		// initContainer with restartPolicy=Always). The runner stays
		// unprivileged; only the sidecar is privileged, bounded by the
		// Pod's kata-qemu microVM. The startupProbe blocks the rest of
		// the Pod (poller init, then runner) from starting until
		// `docker info` succeeds.
		if dindImage != "" {
			// When a pull-through cache URL is configured, point the
			// sidecar's dockerd at it so the job's docker.io pulls go
			// through the in-cluster cache instead of hitting Docker Hub
			// from the host's shared egress IP. --insecure-registry is
			// required because the cache is plain http in-cluster.
			dockerdMirrorFlags := ""
			if registryMirror != "" {
				mirrorHost := strings.TrimPrefix(strings.TrimPrefix(registryMirror, "https://"), "http://")
				dockerdMirrorFlags = " --registry-mirror=" + registryMirror + " --insecure-registry=" + mirrorHost
			}
			dockerd := "dockerd --host=unix:///var/run/docker.sock --group=123 --default-ulimit nofile=1048576:1048576" + dockerdMirrorFlags
			start := "exec " + dockerd
			probeCommand := []string{"docker", "info"}
			if cacheVolumes {
				// The existing privileged sidecar brokers descriptor-based mounts inside
				// this Kata guest; workflows retain their unprivileged container shape.
				probeCommand = []string{"sh", "-c", "test -S " + workPath + "/.tuist-cache-mount.sock && docker info"}
				start = "rm -f " + workPath + "/.tuist-cache-mount.sock && (" + runnerExternals + "/tuist-cache-volume mount-server " + workPath + "/.tuist-cache-mount.sock " + workPath + "/_tuist_cache &); " + start
				if pool.Spec.DockerCache {
					// The supervisor owns dockerd and the mount socket, so the job-start
					// hook can move dockerd onto the repository's Docker cache volume and
					// the teardown can clean and unmount it. More concurrent layer
					// downloads shorten the pulls of jobs that start without one.
					start = "exec " + runnerExternals + "/tuist-cache-volume dind " + workPath + "/.tuist-cache-mount.sock " + workPath + "/_tuist_cache /mnt/dind-disk/disk.img -- " + dockerd + " --max-concurrent-downloads=8"
				}
				// The externals sidecar stages this binary ahead of the rest of
				// the copy, which still runs while dockerd starts.
				start = "until [ -x " + runnerExternals + "/tuist-cache-volume ]; do sleep 0.1; done && " + start
			}
			if pool.Spec.NestedVirtualization {
				// CDI, or kvm-nri-plugin for exclusive-CPU pools, supplies /dev/kvm
				// to the runner, not this sidecar's /dev.
				// Both containers use the same Kata guest kernel, so create its
				// KVM device here before dockerd resolves --device /dev/kvm.
				// Keep one allocation per Pod: a second sidecar allocation would
				// halve the fleet's effective KVM capacity. Build requires Kata.
				start = "(test -c /dev/kvm || mknod /dev/kvm c 10 232) && chmod 0666 /dev/kvm && { " + start + "; }"
			}
			volumes = append(volumes,
				corev1.Volume{Name: "dind-sock", VolumeSource: corev1.VolumeSource{EmptyDir: &corev1.EmptyDirVolumeSource{}}},
				// Staging area for the runner image's externals
				// directory, filled by the dind-externals init
				// container below and mounted into the sidecar at
				// the runner's own path.
				corev1.Volume{Name: "dind-externals", VolumeSource: corev1.VolumeSource{EmptyDir: &corev1.EmptyDirVolumeSource{}}},
				// Node-disk emptyDir holding a sparse disk.img file.
				// The dind sidecar loop-mounts that file as an ext4
				// filesystem onto /var/lib/docker so dockerd's
				// overlay2 driver sees a kernel-native fs (real
				// trusted.* xattr support) rather than virtio-fs.
				// Per upstream kata docs (how-to-run-docker-with-
				// kata.md), virtio-fs can't be an overlayfs upper
				// layer — overlay's trusted.overlay.* xattrs trip
				// the host kernel's CAP_SYS_ADMIN gate that
				// virtiofsd can't bypass. tmpfs medium:Memory or a
				// loop-mounted disk image are the only two
				// recommended workarounds; we pick loop-mounted
				// because the disk.img is sparse on virtio-fs and
				// only consumes node-disk bytes as written (no pod-
				// memory tax of tmpfs medium:Memory). Volume name
				// kept as `dind-storage` for consistency with the
				// earlier shape; mount path moved off /var/lib/docker
				// so the dind entrypoint can loop-mount over it.
				corev1.Volume{Name: "dind-storage", VolumeSource: corev1.VolumeSource{EmptyDir: &corev1.EmptyDirVolumeSource{}}},
			)
			runnerMounts = append(runnerMounts,
				corev1.VolumeMount{Name: "dind-sock", MountPath: "/var/run"},
			)
			runnerEnv = append(runnerEnv, corev1.EnvVar{Name: "DOCKER_HOST", Value: "unix:///var/run/docker.sock"})
			// A job that declares `jobs.<id>.container` (or a
			// container action) doesn't run in the runner container:
			// the runner asks dockerd to create a container and
			// bind-mounts its own directories into it — the work
			// directory as /__w, then _temp, _actions and _tool
			// under it, _temp/_github_home as /github/home,
			// _temp/_github_workflow as /github/workflow, and
			// `externals` (the node runtimes every JS action runs
			// under) as /__e. Docker resolves those source paths in
			// the sidecar's mount namespace, not the runner's, and
			// silently creates an empty directory for any that are
			// missing there.
			//
			// Everything but externals hangs off the work directory,
			// which the `work` volume shares with the sidecar at
			// workPath. externals ships in the runner image alone, so
			// stage it into a volume both sides mount, the way ARC's
			// dind mode does (init-dind-externals).
			//
			// A native sidecar rather than a blocking init container:
			// the copy takes 3-6 s on a booting host, and the containers
			// after it start while it runs. tuist-cache-volume goes
			// first, renamed into place, because the dind sidecar
			// executes it; the rest follows, then the marker the
			// poller waits for. A restart keeps a finished copy.
			stage := "if [ ! -e " + externalsStagePath + "/" + externalsStagedMarker + " ]; then " +
				"test -d " + externalsSource + "; " +
				"if [ -e " + externalsSource + "/tuist-cache-volume ]; then " +
				"cp -a " + externalsSource + "/tuist-cache-volume " + externalsStagePath + "/.tuist-cache-volume.partial; " +
				"mv " + externalsStagePath + "/.tuist-cache-volume.partial " + externalsStagePath + "/tuist-cache-volume; fi; " +
				"for f in " + externalsSource + "/* " + externalsSource + "/.[!.]*; do " +
				"[ -e \"$f\" ] || continue; [ \"${f##*/}\" != tuist-cache-volume ] || continue; " +
				"cp -a \"$f\" " + externalsStagePath + "/; done; " +
				"touch " + externalsStagePath + "/" + externalsStagedMarker + "; fi"
			initContainers = append(initContainers, corev1.Container{
				Name:    "dind-externals",
				Image:   externalsSourceImage,
				Command: []string{"sh", "-c"},
				Args:    []string{"set -e; " + stage + "; trap 'exit 0' TERM; sleep infinity & wait"},
				VolumeMounts: []corev1.VolumeMount{
					{Name: "dind-externals", MountPath: externalsStagePath},
				},
				RestartPolicy: ptr(corev1.ContainerRestartPolicyAlways),
				// Root only to write the root-owned emptyDir; it runs
				// our copy, never customer code.
				SecurityContext: &corev1.SecurityContext{RunAsUser: ptr(int64(0))},
			})
			// The linux-runner-image `dind` target ships these packages. The
			// install covers an image without them (upstream docker:dind) and
			// costs every boot a package download.
			dindPackages, dindHasPackages := "e2fsprogs", "command -v mkfs.ext4 >/dev/null"
			if pool.Spec.DockerCache {
				dindPackages += " coreutils"
				dindHasPackages += " && cp --version 2>/dev/null | grep -q coreutils"
			}
			initContainers = append(initContainers, corev1.Container{
				Name:  "dind",
				Image: dindImage,
				// Entrypoint stages, in order:
				//   1. lift nofile rlimit (kata kernel default
				//      1024 starves dockerd + buildkit on heavy
				//      node_modules trees), then do the cgroup v2
				//      nesting of docker:dind's entrypoint, which
				//      this command replaces: move the sidecar's
				//      processes into /init and delegate every
				//      controller. Left in the cgroup root, runc
				//      turns /docker threaded on the first container
				//      and refuses any with a memory or CPU limit.
				//   2. install e2fsprogs if the image lacks it
				//      (Alpine docker:*-dind ships without mkfs.ext4)
				//   3. truncate a sparse 100 GiB disk.img on the
				//      virtio-fs-backed dind-storage volume —
				//      sparse, only consumes node-disk bytes as
				//      written, so this is a ceiling, not an
				//      allocation. Large enough to fit the full
				//      server-build working set (base image, mix
				//      deps, npm tree, swift toolchain, buildkit
				//      caches) with room to spare.
				//   4. mkfs.ext4 + loop-mount it onto /var/lib/
				//      docker — dockerd now sees real ext4 with
				//      trusted.* xattrs and overlay2 initializes
				//      normally (no vfs fallback, no buildkit
				//      runc-native).
				//   5. exec dockerd with --default-ulimit nofile=
				//      so containers it spawns (incl. buildx's
				//      docker-container buildkit container)
				//      inherit the high cap.
				// --group pins the docker.sock GID so the runner
				// user (member of `docker` group, GID 123) can
				// reach it.
				Command: []string{"sh", "-c"},
				Args: []string{
					"set -e && " +
						"ulimit -n 1048576 && " +
						"mkdir -p /sys/fs/cgroup/init && " +
						"(xargs -rn1 < /sys/fs/cgroup/cgroup.procs > /sys/fs/cgroup/init/cgroup.procs || :) && " +
						"sed -e 's/ / +/g' -e 's/^/+/' < /sys/fs/cgroup/cgroup.controllers > /sys/fs/cgroup/cgroup.subtree_control && " +
						"{ { " + dindHasPackages + "; } || apk add --no-cache " + dindPackages + " >/dev/null; } && " +
						"mkdir -p /mnt/dind-disk && " +
						"truncate -s 100G /mnt/dind-disk/disk.img && " +
						"mkfs.ext4 -q -F /mnt/dind-disk/disk.img && " +
						"mkdir -p /var/lib/docker && " +
						"mount -o loop /mnt/dind-disk/disk.img /var/lib/docker && " +
						start,
				},
				SecurityContext: &corev1.SecurityContext{
					Privileged: ptr(true),
				},
				RestartPolicy: ptr(corev1.ContainerRestartPolicyAlways),
				StartupProbe: &corev1.Probe{
					ProbeHandler: corev1.ProbeHandler{Exec: &corev1.ExecAction{Command: probeCommand}},
					// dockerd is up about a second after the container
					// starts, and every container after this one waits
					// for the probe to see it, so probe every second.
					PeriodSeconds: 1,
					// A 120 s ceiling, so a slow package mirror during
					// apk add doesn't trip the restart.
					FailureThreshold: 120,
				},
				VolumeMounts: []corev1.VolumeMount{
					{Name: "dind-sock", MountPath: "/var/run"},
					{Name: "work", MountPath: workPath},
					{Name: "dind-externals", MountPath: runnerExternals},
					{Name: "dind-storage", MountPath: "/mnt/dind-disk"},
				},
			})
		}

		// Machine-metrics sampler: a native sidecar (restartPolicy=
		// Always) that samples the microVM's CPU/memory/network/disk and
		// POSTs them to the server for the job detail page's Metrics tab.
		// It holds the dispatch token (trusted code, like the poller —
		// never the customer container) and reads VM-wide /proc plus the
		// JIT emptyDir's backing filesystem for disk. It idles until the
		// poller stages the JIT (i.e. a job is claimed), so warm-standby
		// Pods don't sample. No startupProbe, so it never blocks the
		// poller/runner from starting; kubelet stops it when the runner
		// container exits.
		metricsEnv := append(append([]corev1.EnvVar{}, dispatchEnv...),
			corev1.EnvVar{Name: "TUIST_RUNNER_JIT_PATH", Value: jitFilePath},
		)
		initContainers = append(initContainers, corev1.Container{
			Name:          "metrics",
			Image:         sidecarImage,
			Command:       []string{"/usr/local/bin/metrics-sampler.sh"},
			Env:           metricsEnv,
			RestartPolicy: ptr(corev1.ContainerRestartPolicyAlways),
			VolumeMounts: []corev1.VolumeMount{
				{Name: "tuist-runner-token", MountPath: "/var/run/secrets/tuist-runner", ReadOnly: true},
				{Name: "tuist-runner-jit", MountPath: jitMountPath, ReadOnly: true},
			},
			// Root only to read the token mount and run our trusted
			// sampling script — never customer code.
			SecurityContext: &corev1.SecurityContext{RunAsUser: ptr(int64(0))},
		})

		// Interactive shell bridge: a trusted native sidecar that
		// holds the dispatch token, waits for a claimed job, polls the
		// server for authorized shell sessions, and brokers the server-
		// owned WebSocket tunnel to the runner container's local PTY
		// socket. The user-facing shell is spawned inside the runner
		// container, while the dispatch token remains mounted only here.
		shellEnv := append(append([]corev1.EnvVar{}, dispatchEnv...),
			corev1.EnvVar{Name: "TUIST_RUNNER_JIT_PATH", Value: jitFilePath},
			corev1.EnvVar{Name: "TUIST_RUNNER_TOKEN_PATH", Value: "/var/run/secrets/tuist-runner/token"},
			corev1.EnvVar{Name: "TUIST_RUNNER_SHELL_SOCKET", Value: shellSocketPath},
			corev1.EnvVar{Name: "TUIST_RUNNER_SHELL_WORKDIR", Value: workPath},
		)
		initContainers = append(initContainers, corev1.Container{
			Name:    "shell",
			Image:   sidecarImage,
			Command: []string{"sh", "-c"},
			Args: []string{
				"sed -i '/runner ALL=(ALL) NOPASSWD/d' /etc/sudoers || true; exec /usr/local/bin/runner-shell-agent",
			},
			Env:           shellEnv,
			RestartPolicy: ptr(corev1.ContainerRestartPolicyAlways),
			VolumeMounts: []corev1.VolumeMount{
				{Name: "tuist-runner-token", MountPath: "/var/run/secrets/tuist-runner", ReadOnly: true},
				{Name: "tuist-runner-jit", MountPath: jitMountPath, ReadOnly: true},
				// Only the socket, not the work volume: the PTY runs
				// in the runner container, so this sidecar needs to
				// reach the socket and nothing else.
				{Name: "shell-sock", MountPath: shellSocketMountPath},
			},
			// Root only for the trusted agent: it reads the root-only
			// token and then drops PTY children to the runner user.
			SecurityContext: &corev1.SecurityContext{RunAsUser: ptr(int64(0))},
		})

		// poller runs after the dind sidecar (when present) so it
		// waits on the dind startupProbe exactly as the single runner
		// container did before the split. It also waits for the externals
		// and agent copies before its first claim.
		pollerCommand := []string{"/usr/local/bin/dispatch-poll.sh"}
		pollerMounts := []corev1.VolumeMount{
			{Name: "tuist-runner-token", MountPath: "/var/run/secrets/tuist-runner", ReadOnly: true},
			{Name: "tuist-runner-jit", MountPath: jitMountPath},
		}
		pollerScript := ""
		if kvmThroughNRI {
			// The NRI plugin adds /dev/kvm when containerd creates the
			// container, and nothing does when it is not running. Exit before
			// claiming a job the runner could not run.
			pollerScript += "if [ ! -c /dev/kvm ]; then " +
				"echo \"$(date -u +%FT%TZ) poller: /dev/kvm is missing; is kvm-nri-plugin running? exiting\"; exit 1; fi; "
		}
		var staged []string
		if dindImage != "" {
			staged = append(staged, "[ -e "+externalsStagePath+"/"+externalsStagedMarker+" ]")
			pollerMounts = append(pollerMounts, corev1.VolumeMount{Name: "dind-externals", MountPath: externalsStagePath, ReadOnly: true})
		}
		if injectAgent {
			staged = append(staged, "[ -e "+agentStagePath+"/"+agentStagedMarker+" ]")
			pollerMounts = append(pollerMounts, corev1.VolumeMount{Name: "tuist-agent", MountPath: agentStagePath, ReadOnly: true})
		}
		if len(staged) > 0 {
			pollerScript += "i=0; until " + strings.Join(staged, " && ") + "; do " +
				"i=$((i + 1)); if [ \"$i\" -ge " + strconv.Itoa(externalsStageTimeoutTicks) + " ]; then " +
				"echo \"$(date -u +%FT%TZ) poller: runner files were not staged; exiting\"; exit 1; fi; " +
				"sleep 0.1; done; "
		}
		if pollerScript != "" {
			pollerCommand = []string{"sh", "-c", pollerScript + "exec /usr/local/bin/dispatch-poll.sh"}
		}
		initContainers = append(initContainers, corev1.Container{
			Name:         "poller",
			Image:        sidecarImage,
			Command:      pollerCommand,
			Env:          pollerEnv,
			VolumeMounts: pollerMounts,
			// Runs as root only so it can write the JIT into the
			// root-owned emptyDir; it executes our trusted poll
			// script, never customer code. The runner container that
			// runs the workflow stays non-root (image USER).
			SecurityContext: &corev1.SecurityContext{RunAsUser: ptr(int64(0))},
		})
	}

	// No kata virtiofsd annotation — earlier attempts (`--xattr`
	// alone, then `--xattrmap=:map::user.virtiofs.::`) didn't fix
	// the EMFILE class because virtio-fs can't be an overlayfs
	// upper layer regardless of virtiofsd config (host kernel
	// gates trusted.* writes on CAP_SYS_ADMIN of virtiofsd's
	// effective uid). The loop-mounted ext4 above sidesteps the
	// problem entirely by giving dockerd a real kernel-native
	// filesystem.

	if cacheVolumes {
		// SubPathExpr is resolved by kubelet, not a guest-supplied path. Only this
		// pod's directory crosses virtiofs; slots and other tenants never do.
		//
		// Directory, not DirectoryOrCreate: the cache agent creates pods/ once it
		// has verified the dedicated cache filesystem at the root. On a freshly
		// installed host kubelet otherwise created it on the host disk first,
		// and the provisioning init container then refused the nonempty root
		// forever. Until the agent is up, runner Pods here wait in volume setup.
		volumes = append(volumes, corev1.Volume{Name: "cache-volumes", VolumeSource: corev1.VolumeSource{HostPath: &corev1.HostPathVolumeSource{Path: filepath.Join(pool.Spec.CacheVolumeRoot, "pods"), Type: ptr(corev1.HostPathDirectory)}}})
		mount := corev1.VolumeMount{Name: "cache-volumes", MountPath: workPath + "/_tuist_cache", SubPathExpr: "$(TUIST_CACHE_VOLUME_UID)", MountPropagation: ptr(corev1.MountPropagationHostToContainer)}
		uidEnv := corev1.EnvVar{Name: "TUIST_CACHE_VOLUME_UID", ValueFrom: &corev1.EnvVarSource{FieldRef: &corev1.ObjectFieldSelector{FieldPath: "metadata.uid"}}}
		runnerMounts = append(runnerMounts, mount)
		runnerEnv = append(runnerEnv, uidEnv, corev1.EnvVar{Name: "TUIST_CACHE_VOLUME_URL", Value: pool.Spec.CacheVolumeURL}, corev1.EnvVar{Name: "TUIST_CACHE_VOLUME_POD", Value: podName})
		if pool.Spec.DockerCache {
			// Tells the job-start hook the sidecar can move dockerd onto a volume.
			runnerEnv = append(runnerEnv, corev1.EnvVar{Name: "TUIST_DOCKER_CACHE", Value: "1"})
		}
		for i := range initContainers {
			switch initContainers[i].Name {
			case "dind":
				initContainers[i].VolumeMounts = append(initContainers[i].VolumeMounts, mount)
				initContainers[i].Env = append(initContainers[i].Env, uidEnv)
			case "metrics":
				// The dind sidecar names the process the kernel killed for
				// memory in its /var/run, and the sampler sends it with the
				// job's metrics. Read-only, at its own path: the sampler is
				// trusted code but has no use for the Docker socket beside it.
				initContainers[i].VolumeMounts = append(initContainers[i].VolumeMounts,
					corev1.VolumeMount{Name: "dind-sock", MountPath: dindReportMountPath, ReadOnly: true})
				initContainers[i].Env = append(initContainers[i].Env,
					corev1.EnvVar{Name: "TUIST_RUNNER_DIND_MEMORY_FILE", Value: dindReportMountPath + "/tuist-dind-memory"})
			}
		}
	}

	annotations := map[string]string{}
	if linuxPod {
		annotations["tuist.dev/cache-volume-revision"] = CacheVolumeRevision(pool)
		if injectAgent {
			annotations[AgentImageAnnotation] = pool.Spec.AgentImage
		}
	}
	if !linuxPod && pool.Spec.PodDiskGB > 0 {
		// tart-kubelet grows the VM's disk to this before it boots
		// (guestDiskGBAnnotation in its podagent).
		annotations[GuestDiskGBAnnotation] = strconv.Itoa(int(pool.Spec.PodDiskGB))
	}
	if linuxPod && IsKataRuntimeClass(pool.Spec.RuntimeClass) {
		// A pool's own hypervisor annotations (the chart's
		// `kataAnnotations`, such as a smaller guest base memory) reach
		// its Pods. Kata honours only those its host config lists in
		// enable_annotations; the settings below win over them.
		for key, value := range pool.Annotations {
			if strings.HasPrefix(key, KataHypervisorAnnotationPrefix) {
				annotations[key] = value
			}
		}
		// Enable PSI (/proc/pressure/*) in the kata guest so the runner
		// vitals probe can report CPU/memory pressure. The stock kata
		// kernel ships CONFIG_PSI=y but boots with PSI disabled; `psi=1`
		// on the guest cmdline turns it on. The annotation is honored
		// because the containerd kata runtime whitelists
		// `io.katacontainers.*` pod annotations.
		annotations[KataKernelParamsAnnotation] = KataKernelParams(pool)
		// Every Kata RuntimeClass uses the kata-qemu handler. Naming it makes
		// containerd pull the Pod's images into that handler's snapshotter
		// (devmapper on block-rootfs hosts) instead of overlayfs, so the first
		// container start does not unpack the image a second time.
		annotations[CRIRuntimeHandlerAnnotation] = KataRuntimeHandler
		if pool.Spec.NestedVirtualization {
			annotations[kataKernelAnnotation] = KVMGuestKernelPath
		}
		if kvmThroughNRI {
			annotations[KVMContainersAnnotation] = "poller,runner"
		}
	}
	if linuxPod && pool.Spec.RuntimeClass != "" {
		if revision := pool.Annotations[RuntimeClassRevisionAnnotation]; revision != "" {
			annotations[RuntimeClassRevisionAnnotation] = revision
		}
	}

	// Mirror the actions/runner diagnostic log (_diag) to the runner
	// container's stdout so it reaches Loki through the pod-log pipeline.
	// The runner's ReturnCode enum only spans 0-7 and run-helper.sh folds
	// unknown codes to exit 0, so a runner that terminates abnormally
	// (e.g. the microVM is torn down mid-job) writes no reason to stdout —
	// its _diag log is the only record, and it dies with the reaped Pod.
	// Streaming _diag makes that exit reason durable.
	runnerEnv = append(runnerEnv, corev1.EnvVar{Name: "ACTIONS_RUNNER_PRINT_LOG_TO_STDOUT", Value: "1"})
	runnerEnv = append(runnerEnv, corev1.EnvVar{Name: "TUIST_RUNNER_IMAGE", Value: pool.Spec.Image})

	// Idle-runner reaping: the runner image's idle watchdog terminates a
	// runner that registered but never had a job assigned once this many
	// seconds elapse without an ACTIONS_RUNNER_HOOK_JOB_STARTED marker.
	// Only injected when set (>0); the image treats an absent/0 value as
	// "watchdog disabled". See RunnerPoolSpec.IdleTimeoutSeconds.
	if pool.Spec.IdleTimeoutSeconds > 0 {
		runnerEnv = append(runnerEnv, corev1.EnvVar{
			Name:  "TUIST_RUNNER_IDLE_TIMEOUT_SECONDS",
			Value: strconv.Itoa(int(pool.Spec.IdleTimeoutSeconds)),
		})
	}

	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Name:        podName,
			Namespace:   pool.Namespace,
			Annotations: annotations,
			Labels: map[string]string{
				"app.kubernetes.io/name":      "tuist-runner",
				"app.kubernetes.io/component": "runner",
				// NetworkPolicy in the runners namespace selects on
				// `tuist.dev/runner=true`. Don't drop it.
				"tuist.dev/runner":      "true",
				"tuist.dev/runner-pool": pool.Name,
			},
		},
		Spec: corev1.PodSpec{
			ServiceAccountName: saName,
			Resources:          podResources,
			// macOS: default automount (tart-kubelet projects the
			// audience-scoped token separately into the VM).
			// Linux: disable automount and project the
			// dispatch-audience token explicitly into the poller
			// container only — see the Linux branch above.
			AutomountServiceAccountToken: ptr(automount),
			NodeSelector:                 nodeSelector,
			Affinity:                     runnerAffinity(pool),
			Tolerations:                  tolerations,
			Volumes:                      volumes,
			InitContainers:               initContainers,
			// RuntimeClassName, when set, routes the Pod through a
			// non-default container runtime. Linux bare-metal pools
			// use `kata-fc` (Kata Containers + Firecracker) so each
			// Pod becomes a microVM with its own kernel for real
			// per-tenant isolation. Empty falls back to runc on
			// containerd — fine for macOS (tart-kubelet) and for
			// single-tenant bare-metal during bring-up.
			RuntimeClassName: runtimeClassName(pool),
			// No restart: ephemeral runner. macOS Pods halt the
			// underlying Tart VM via the EXIT trap in dispatch-poll;
			// Linux containers just exit, kubelet flips the Pod to
			// Succeeded, the reconciler reaps it. Same lifecycle,
			// substrate-specific exit mechanics.
			RestartPolicy: corev1.RestartPolicyNever,
			Containers: []corev1.Container{
				{
					Name:         "runner",
					Image:        pool.Spec.Image,
					Command:      runnerCommand,
					Resources:    resources,
					VolumeMounts: runnerMounts,
					Env:          runnerEnv,
				},
			},
		},
	}
	if linuxPod {
		// ClusterFirst's default ndots:5 sends every external name with
		// fewer than five dots through the three cluster search domains
		// first: three NXDOMAIN round trips to CoreDNS before the real
		// query, about 50 ms per new hostname from the OVH runner hosts.
		// Every cluster name runners use is a full `*.svc.cluster.local`
		// name, which ndots:1 still resolves on the first query; only a
		// dotted short name (`svc.namespace`) now tries upstream first.
		pod.Spec.DNSConfig = &corev1.PodDNSConfig{
			Options: []corev1.PodDNSConfigOption{{Name: "ndots", Value: ptr("1")}},
		}
		if pool.Spec.PairOnHost {
			pod.Labels[PairShapeLabel] = pairShape(pool)
		}
	}
	if IsMacosSandboxWarm(pool) {
		// A warm sandbox VM is booted by tart-kubelet's sandbox service,
		// which owns its finalizer, and later handed to a sandbox. It
		// polls no dispatch and must hold no credential.
		pod.Labels[MacosSandboxWarmLabel] = "true"
		pod.Spec.NodeSelector[MacosSandboxWarmHostLabelFor(pool.Spec.PodMemoryMB)] = "v1"
		// A repository's warm pool boots its disk snapshot, which only the
		// hosts holding a copy advertise (tart-kubelet's SnapshotHostLabels).
		if snapshot := pool.Annotations[MacosSandboxSnapshotAnnotation]; snapshot != "" {
			pod.Annotations[MacosSandboxSnapshotAnnotation] = snapshot
			pod.Spec.NodeSelector[MacosSandboxSnapshotHostLabelPrefix+snapshot] = "v1"
		}
		pod.Spec.AutomountServiceAccountToken = ptr(false)
		pod.Spec.Containers[0].Env = nil
	}
	return pod, nil
}

// AgentImageAnnotation records the agent bundle a Pod was built with, so a
// pool whose `agentImage` changes retires its Pods like an image change.
const AgentImageAnnotation = "tuist.dev/agent-image"

// SwitchedImageAnnotation holds the account image the server switched a warm
// Pod's runner container to for the job it claimed (`switch_image/4` in
// server/lib/tuist/runners.ex). Only Pods with an agent bundle are switched.
const SwitchedImageAnnotation = "tuist.dev/switched-image"

const (
	// MacosSandboxWarmLabel marks a darwin RunnerPool, and its Pods, as
	// pre-booted macOS sandbox VMs instead of CI runners.
	MacosSandboxWarmLabel = "tuist.dev/macos-sandbox-warm"
	// MacosSandboxWarmHostLabel is advertised by tart-kubelets that boot
	// warm Pods, so an older kubelet never runs one as a CI VM.
	MacosSandboxWarmHostLabel = "tuist.dev/macos-sandbox-warm-host"
	// MacosSandboxSnapshotAnnotation on a warm pool names the repository disk
	// snapshot its VMs boot from. The server keeps one such pool per ready
	// snapshot in use.
	MacosSandboxSnapshotAnnotation = "tuist.dev/macos-sandbox-snapshot"
	// MacosSandboxSnapshotHostLabelPrefix + <snapshot id> is advertised by
	// tart-kubelets holding that snapshot (macosandbox.SnapshotHostLabelPrefix).
	MacosSandboxSnapshotHostLabelPrefix = "tuist.dev/macos-sandbox-snapshot-"
)

// MacosSandboxImageHostLabelsLabel marks a host whose tart-kubelet
// advertises MacosSandboxImageHostLabel (macosandbox.ImageHostLabelsLabel).
const MacosSandboxImageHostLabelsLabel = "tuist.dev/macos-sandbox-image-labels"

// MacosSandboxImageHostLabel is the label a host advertises while it has
// prepared a sandbox template that boots image: the first 16 hex of
// sha256(image ref), as macosandbox.ImageHostLabel derives it in tart-kubelet,
// a separate Go module.
func MacosSandboxImageHostLabel(image string) string {
	sum := sha256.Sum256([]byte(image))
	return "tuist.dev/macos-sandbox-image-" + hex.EncodeToString(sum[:8])
}

// MacosSandboxWarmHostLabelFor is the host label a warm Pod of memoryMB
// selects. tart-kubelet advertises each shape's label only while its disk has
// room for a VM of that shape (macosandbox.WarmHostLabelFor): 8 GiB keeps the
// original label, the others append their memory.
func MacosSandboxWarmHostLabelFor(memoryMB int32) string {
	if memoryMB == 8192 {
		return MacosSandboxWarmHostLabel
	}
	return fmt.Sprintf("%s-%d", MacosSandboxWarmHostLabel, memoryMB)
}

// IsMacosSandboxWarm reports whether the pool keeps warm sandbox VMs.
func IsMacosSandboxWarm(pool *tuistv1.RunnerPool) bool {
	return pool.Spec.OS == "darwin" && pool.Labels[MacosSandboxWarmLabel] == "true"
}

// BuildServiceAccount returns the per-Pod ServiceAccount manifest.
// Carries `tuist.dev/runner-pool=<name>` so the dispatch endpoint
// can resolve "this SA belongs to which fleet's pool" after
// TokenReview validates the bearer token.
func BuildServiceAccount(pool *tuistv1.RunnerPool, saName string) *corev1.ServiceAccount {
	return &corev1.ServiceAccount{
		ObjectMeta: metav1.ObjectMeta{
			Name:      saName,
			Namespace: pool.Namespace,
			Labels: map[string]string{
				"app.kubernetes.io/name":      "tuist-runner",
				"app.kubernetes.io/component": "runner-sa",
				"tuist.dev/runner-pool":       pool.Name,
			},
		},
		// Disable auto-mount on the SA itself; the Pod opts in via
		// AutomountServiceAccountToken on its spec. Keeping the
		// default false means a stray Pod that references this SA
		// without explicit opt-in doesn't get a token.
		AutomountServiceAccountToken: ptr(false),
	}
}

func ptr[T any](v T) *T {
	return &v
}

// IsKataRuntimeClass reports whether a RuntimeClass runs the Pod in a Kata
// microVM: the chart's kata-qemu, or a kata-qemu-<size> class it renders for
// exclusive-CPU pools with the same handler and a podFixed sized to the guest.
func IsKataRuntimeClass(name string) bool {
	return name == "kata-qemu" || strings.HasPrefix(name, "kata-qemu-")
}

// runtimeClassName returns a non-nil *string to stamp on
// `Pod.spec.runtimeClassName` when the pool has `spec.runtimeClass`
// set, or nil for the cluster default runtime. We never set an empty
// string — kube-apiserver treats empty as "no class specified" but
// downstream tooling sometimes treats an empty pointer differently
// from a nil one. Use nil for cleanliness.
func runtimeClassName(pool *tuistv1.RunnerPool) *string {
	if pool.Spec.RuntimeClass == "" {
		return nil
	}
	rc := pool.Spec.RuntimeClass
	return &rc
}

// goldenNodeLabelPrefix namespaces the per-digest Node labels tart-kubelet
// publishes to advertise which golden base VMs a host already holds.
//
// CONTRACT: this prefix and GoldenNodeAffinityKey's hashing MUST stay in
// lockstep with tart-kubelet's `podagent.goldenNodeLabelPrefix` /
// `goldenVMName` — the two live in separate Go modules, so they're coupled
// by this convention, not shared code. A mismatch silently disables the
// affinity (no node ever carries the key the controller prefers), which
// degrades to today's image-blind placement rather than breaking
// scheduling, so it's failure-safe but worth a test on both sides.
const goldenNodeLabelPrefix = "tuist.dev/golden-"

// GoldenNodeAffinityKey is the Node-label key advertising that a host holds
// the golden base for `image`. The suffix is the same 8-byte SHA-256 prefix
// of the image ref that tart-kubelet embeds in the golden VM name, so both
// sides derive an identical key from the same digest-pinned ref.
func GoldenNodeAffinityKey(image string) string {
	sum := sha256.Sum256([]byte(image))
	return goldenNodeLabelPrefix + hex.EncodeToString(sum[:8])
}

// onEnrolledHosts narrows each term to hosts that have no shard storage site
// or are on its private network. Terms are ORed, so each becomes two.
func onEnrolledHosts(terms []corev1.NodeSelectorTerm) []corev1.NodeSelectorTerm {
	var enrolled []corev1.NodeSelectorTerm
	for _, term := range terms {
		for _, requirement := range []corev1.NodeSelectorRequirement{
			{Key: PrivateNetworkLabel, Operator: corev1.NodeSelectorOpExists},
			{Key: ShardStorageSiteLabel, Operator: corev1.NodeSelectorOpDoesNotExist},
		} {
			expressions := append(append([]corev1.NodeSelectorRequirement{}, term.MatchExpressions...), requirement)
			enrolled = append(enrolled, corev1.NodeSelectorTerm{MatchExpressions: expressions})
		}
	}
	return enrolled
}

// runnerAffinity returns soft node-affinity steering a pool's Pods toward
// hosts that already hold the golden base for its image, so a recycle is a
// local APFS clonefile instead of a multi-GB cold pull. Preferred, not
// required: when no warm host has a free slot the Pod still schedules onto
// a cold host (and pays the one-time materialize) rather than going Pending.
//
// Linux prefers cache-ready hosts but still schedules when provisioning fails.
// Cache availability must never gate jobs that can use job-local directories.
//
// Linux Pods also prefer hosts that already run runner Pods. kube-scheduler's
// default scoring spreads Pods onto the least-allocated host, so a morning of
// 2 and 4 vCPU jobs leaves a few vCPU used on every host and no host with the
// 16.25 CPU a 16 vCPU Pod needs beside the sandbox carve-outs. Packing keeps
// whole hosts free for those shapes; the node reservation remains the
// fallback. Inter-pod affinity scores by the number of matching Pods on a
// host, so the fullest host that still fits wins.
func runnerAffinity(pool *tuistv1.RunnerPool) *corev1.Affinity {
	if pool.Spec.OS == "linux" {
		affinity := &corev1.Affinity{}
		if pool.Spec.PairOnHost {
			// A half-host shape prefers only a host holding one of its
			// own shape, so the second fills the half the first left.
			// With none, every host scores equal here and the scheduler's
			// default least-allocated scoring puts the first on the
			// emptiest host, which keeps room for its pair.
			affinity.PodAffinity = &corev1.PodAffinity{
				PreferredDuringSchedulingIgnoredDuringExecution: []corev1.WeightedPodAffinityTerm{{
					Weight: 100,
					PodAffinityTerm: corev1.PodAffinityTerm{
						LabelSelector: &metav1.LabelSelector{MatchLabels: map[string]string{PairShapeLabel: pairShape(pool)}},
						TopologyKey:   "kubernetes.io/hostname",
					},
				}},
			}
		} else {
			// Pack onto hosts with other runners, but not beside a
			// half-host shape's Pod, whose other half its pair needs.
			affinity.PodAffinity = &corev1.PodAffinity{
				PreferredDuringSchedulingIgnoredDuringExecution: []corev1.WeightedPodAffinityTerm{{
					Weight: 100,
					PodAffinityTerm: corev1.PodAffinityTerm{
						LabelSelector: &metav1.LabelSelector{
							MatchLabels:      map[string]string{"tuist.dev/runner": "true"},
							MatchExpressions: []metav1.LabelSelectorRequirement{{Key: PairShapeLabel, Operator: metav1.LabelSelectorOpDoesNotExist}},
						},
						TopologyKey: "kubernetes.io/hostname",
					},
				}},
			}
			affinity.PodAntiAffinity = &corev1.PodAntiAffinity{
				PreferredDuringSchedulingIgnoredDuringExecution: []corev1.WeightedPodAffinityTerm{{
					Weight: 100,
					PodAffinityTerm: corev1.PodAffinityTerm{
						LabelSelector: &metav1.LabelSelector{MatchExpressions: []metav1.LabelSelectorRequirement{{Key: PairShapeLabel, Operator: metav1.LabelSelectorOpExists}}},
						TopologyKey:   "kubernetes.io/hostname",
					},
				}},
			}
		}
		if pool.Spec.CacheVolumeRoot != "" && pool.Spec.CacheVolumeURL != "" {
			affinity.NodeAffinity = &corev1.NodeAffinity{
				PreferredDuringSchedulingIgnoredDuringExecution: []corev1.PreferredSchedulingTerm{{
					Weight: 100,
					Preference: corev1.NodeSelectorTerm{MatchExpressions: []corev1.NodeSelectorRequirement{{
						Key: "tuist.dev/linux-cache-volumes", Operator: corev1.NodeSelectorOpIn, Values: []string{"local-images-v1"},
					}}},
				}},
			}
		}
		if affinity.NodeAffinity == nil {
			affinity.NodeAffinity = &corev1.NodeAffinity{}
		}
		large := corev1.NodeSelectorRequirement{Key: LargeShapeHostLabel, Operator: corev1.NodeSelectorOpIn, Values: []string{"true"}}
		if pool.Spec.LargeShapeHosts {
			// Above the cache-volume preference: a large shape seats on
			// the rest of the fleet only after a host there drains.
			affinity.NodeAffinity.PreferredDuringSchedulingIgnoredDuringExecution = append(affinity.NodeAffinity.PreferredDuringSchedulingIgnoredDuringExecution,
				corev1.PreferredSchedulingTerm{Weight: 100, Preference: corev1.NodeSelectorTerm{MatchExpressions: []corev1.NodeSelectorRequirement{large}}})
			affinity.NodeAffinity.RequiredDuringSchedulingIgnoredDuringExecution = &corev1.NodeSelector{
				NodeSelectorTerms: onEnrolledHosts([]corev1.NodeSelectorTerm{{MatchExpressions: []corev1.NodeSelectorRequirement{{
					Key: RemoteExecutionHostLabel, Operator: corev1.NodeSelectorOpNotIn, Values: []string{"true"},
				}}}}),
			}
		} else {
			large.Operator = corev1.NodeSelectorOpNotIn
			terms := []corev1.NodeSelectorTerm{{MatchExpressions: []corev1.NodeSelectorRequirement{large}}}
			if pool.Spec.BorrowLargeShapeHosts {
				// Terms are ORed: a large-shape host while it is lent to
				// this pool.
				terms = append(terms, corev1.NodeSelectorTerm{MatchExpressions: []corev1.NodeSelectorRequirement{{
					Key: LargeShapeLentLabel, Operator: corev1.NodeSelectorOpIn, Values: []string{ReservationValue(pool.Name)},
				}}})
			}
			affinity.NodeAffinity.RequiredDuringSchedulingIgnoredDuringExecution = &corev1.NodeSelector{NodeSelectorTerms: onEnrolledHosts(terms)}
		}
		return affinity
	}
	terms := []corev1.PreferredSchedulingTerm{{
		Weight: 100,
		Preference: corev1.NodeSelectorTerm{
			MatchExpressions: []corev1.NodeSelectorRequirement{{
				Key:      GoldenNodeAffinityKey(pool.Spec.Image),
				Operator: corev1.NodeSelectorOpExists,
			}},
		},
	}}
	if IsMacosSandboxWarm(pool) {
		// A warm VM boots only an image the host prepared as a sandbox
		// template, so it requires a host advertising that image. Terms
		// are ORed: a host whose tart-kubelet advertises no image labels
		// yet still takes it, as before they existed.
		return &corev1.Affinity{NodeAffinity: &corev1.NodeAffinity{
			PreferredDuringSchedulingIgnoredDuringExecution: terms,
			RequiredDuringSchedulingIgnoredDuringExecution: &corev1.NodeSelector{NodeSelectorTerms: []corev1.NodeSelectorTerm{
				{MatchExpressions: []corev1.NodeSelectorRequirement{{
					Key: MacosSandboxImageHostLabel(pool.Spec.Image), Operator: corev1.NodeSelectorOpExists,
				}}},
				{MatchExpressions: []corev1.NodeSelectorRequirement{{
					Key: MacosSandboxImageHostLabelsLabel, Operator: corev1.NodeSelectorOpDoesNotExist,
				}}},
			}},
		}}
	}
	// Warm sandbox VMs become sessions themselves, so only CI avoids them.
	terms = append(terms, corev1.PreferredSchedulingTerm{
		Weight: sessionFreePreferenceWeight,
		Preference: corev1.NodeSelectorTerm{
			MatchExpressions: []corev1.NodeSelectorRequirement{{
				Key:      MacosSandboxSessionsLabel,
				Operator: corev1.NodeSelectorOpDoesNotExist,
			}},
		},
	})
	return &corev1.Affinity{NodeAffinity: &corev1.NodeAffinity{PreferredDuringSchedulingIgnoredDuringExecution: terms}}
}

// pairShape names a pool's shape for PairShapeLabel. It names the shape,
// not the pool, so a rollout's `-candidate` copy pairs with its line's Pods.
func pairShape(pool *tuistv1.RunnerPool) string {
	return fmt.Sprintf("%dm-%dMi", pool.Spec.PodCPUMilli, pool.Spec.PodMemoryMB)
}

// MacosSandboxSessionsLabel is advertised by a tart-kubelet whose host holds
// a sandbox session, running or paused. Its saved state is encrypted for that
// Mac, so a CI job filling the host leaves the session waiting or moving to
// another Mac cold.
const MacosSandboxSessionsLabel = "tuist.dev/macos-sandbox-sessions"

// sessionFreePreferenceWeight sits between the golden and the cache volume
// preferences: a host without the golden pulls the image for minutes for
// every job, while a session on a full host waits or loses its processes,
// which costs more than starting a cache volume cold.
const sessionFreePreferenceWeight = 50

// cacheVolumePreferenceWeight keeps the volume preference below the golden
// one: a host without the image pulls it for minutes, while a host without a
// volume only starts that volume cold.
const cacheVolumePreferenceWeight = 20

// PreferCacheVolumeNode adds a soft preference for `nodeName`, a host the
// server picked because it holds the custom cache volumes of the queued job
// this Pod is created for and has cache disk room for them. An empty name
// leaves the Pod alone.
func PreferCacheVolumeNode(pod *corev1.Pod, nodeName string) {
	if nodeName == "" {
		return
	}
	if pod.Spec.Affinity == nil {
		pod.Spec.Affinity = &corev1.Affinity{}
	}
	if pod.Spec.Affinity.NodeAffinity == nil {
		pod.Spec.Affinity.NodeAffinity = &corev1.NodeAffinity{}
	}
	node := pod.Spec.Affinity.NodeAffinity
	node.PreferredDuringSchedulingIgnoredDuringExecution = append(node.PreferredDuringSchedulingIgnoredDuringExecution, corev1.PreferredSchedulingTerm{
		Weight: cacheVolumePreferenceWeight,
		Preference: corev1.NodeSelectorTerm{MatchFields: []corev1.NodeSelectorRequirement{{
			Key: "metadata.name", Operator: corev1.NodeSelectorOpIn, Values: []string{nodeName},
		}}},
	})
}

// schedulingFor returns the nodeSelector + tolerations for a pool's
// substrate.
//
//   - `darwin` (v1 default): Mac mini nodes running tart-kubelet.
//     `tuist.dev/fleet=<value>` is the chart-managed selector; tart-kubelet
//     sets the label itself outside the CAPI label-sync path. Tolerates
//     `tuist.dev/macos:NoSchedule` so only runner Pods land on Mac minis.
//   - `linux`: Hetzner Robot bare-metal hosts joined to the workload
//     cluster as worker Nodes out-of-band (kubeadm join during host
//     bring-up, not CAPI-managed in v1). The hosts are labeled
//     `node.cluster.x-k8s.io/pool=<FleetSelector>` and tainted
//     `tuist.dev/runner-tier=bare-metal:NoSchedule` so that only runner
//     Pods land on them; everything else (server, system DaemonSets,
//     etc.) stays on the elastic Hetzner Cloud `md-0` pool. Pods
//     tolerate the runner-tier taint and select on the pool label.
//
// Anything else falls back to the darwin shape so a misconfigured CR
// still produces a schedulable Pod against the macOS fleet.
func schedulingFor(pool *tuistv1.RunnerPool) (map[string]string, []corev1.Toleration) {
	switch pool.Spec.OS {
	case "linux":
		selector := map[string]string{
			"kubernetes.io/os":           "linux",
			"kubernetes.io/arch":         "amd64",
			"node.cluster.x-k8s.io/pool": pool.Spec.FleetSelector,
		}
		if pool.Spec.NestedVirtualization {
			selector[KVMNodeLabel] = "true"
		}
		if pool.Spec.ExclusiveCPUs {
			selector[PodLevelResourceManagersNodeLabel] = "true"
		}
		return selector, []corev1.Toleration{
			{
				Key:      "tuist.dev/runner-tier",
				Operator: corev1.TolerationOpEqual,
				Value:    "bare-metal",
				Effect:   corev1.TaintEffectNoSchedule,
			},
			reservationToleration(pool),
			{
				Key:      FloorTaintKey,
				Operator: corev1.TolerationOpEqual,
				Value:    ReservationValue(pool.Name),
				Effect:   corev1.TaintEffectNoSchedule,
			},
		}
	default:
		selector := map[string]string{
			"kubernetes.io/os":  "darwin",
			"tuist.dev/runtime": "tart",
			"tuist.dev/fleet":   pool.Spec.FleetSelector,
		}
		if pool.Spec.Site != "" {
			selector[RackSiteNodeLabel] = pool.Spec.Site
		}
		return selector, []corev1.Toleration{
			{
				Key:      "tuist.dev/macos",
				Operator: corev1.TolerationOpExists,
				Effect:   corev1.TaintEffectNoSchedule,
			},
			reservationToleration(pool),
		}
	}
}

// reservationToleration lets a pool's Pods land on a node reserved for
// that same pool, and only that pool. Every runner Pod carries it, on
// both platforms, so the reservation mechanism needs no per-pool opt-in
// and an operator can reserve for any pool without a redeploy.
//
// Pods created before this toleration existed keep scheduling normally;
// they simply cannot use a reservation, and the reservation releases on
// its timeout if one is held for such a Pod.
func reservationToleration(pool *tuistv1.RunnerPool) corev1.Toleration {
	return corev1.Toleration{
		Key:      ReservationTaintKey,
		Operator: corev1.TolerationOpEqual,
		Value:    ReservationValue(pool.Name),
		Effect:   corev1.TaintEffectNoSchedule,
	}
}

// ReservationValue is the taint/toleration value identifying a pool.
// Pool names are readable and almost always short enough to use as-is,
// which keeps `kubectl describe node` self-explanatory; a name too long
// to be a valid label value falls back to a digest so the mechanism
// still works rather than producing a node the apiserver rejects.
func ReservationValue(poolName string) string {
	if len(poolName) <= 63 && labelValue.MatchString(poolName) {
		return poolName
	}
	sum := sha256.Sum256([]byte(poolName))
	return fmt.Sprintf("pool-%x", sum[:8])
}

var labelValue = regexp.MustCompile(`^[A-Za-z0-9]([-A-Za-z0-9_.]*[A-Za-z0-9])?$`)

// KataKernelParams is the guest kernel command line a Linux Kata runner Pod
// appends. `psi=1` turns on /proc/pressure for the vitals probe. With
// GuestVCPUs, `maxcpus=` keeps the remaining vCPUs Kata sizes from the
// Pod-level budget offline, so the guest runs one vCPU per exclusive core.
func KataKernelParams(pool *tuistv1.RunnerPool) string {
	if pool.Spec.GuestVCPUs > 0 {
		return fmt.Sprintf("psi=1 maxcpus=%d", pool.Spec.GuestVCPUs)
	}
	return "psi=1"
}

// CacheVolumeRevision lets the existing bounded idle rollout converge mounts.
func CacheVolumeRevision(pool *tuistv1.RunnerPool) string {
	h := sha256.Sum256([]byte("local-images-bind-v3\n" + pool.Spec.CacheVolumeRoot + "\n" + pool.Spec.CacheVolumeURL))
	return hex.EncodeToString(h[:])
}

// DispatchCAMountPath is where WithDispatchTLS mounts the internal API's CA.
const DispatchCAMountPath = "/var/run/secrets/tuist-server-internal-ca"

// DispatchTLSAnnotation records the TLS URL WithDispatchTLS gave a Pod's
// sidecars, so the controller rolls idle Pods built with another one.
const DispatchTLSAnnotation = "tuist.dev/dispatch-tls-url"

// WithDispatchTLS moves a Linux runner Pod's token-holding sidecars (poller,
// metrics, shell) to the internal API's TLS URL and mounts the CA ConfigMap
// that verifies it. The sidecars read TUIST_RUNNER_DISPATCH_TLS_URL ahead of
// TUIST_RUNNER_DISPATCH_URL, which keeps the plaintext URL: it still names
// the report URL handed to the job, whose image cannot trust the CA, and a
// sidecar image that predates the variable keeps using it. A no-op on Pods
// without those sidecars, or when either argument is empty.
func WithDispatchTLS(pod *corev1.Pod, tlsURL, caConfigMap string) {
	if tlsURL == "" || caConfigMap == "" {
		return
	}
	const volume = "tuist-server-internal-ca"
	mounted := false
	for i := range pod.Spec.InitContainers {
		c := &pod.Spec.InitContainers[i]
		if c.Name != "poller" && c.Name != "metrics" && c.Name != "shell" {
			continue
		}
		mounted = true
		c.Env = append(c.Env,
			corev1.EnvVar{Name: "TUIST_RUNNER_DISPATCH_TLS_URL", Value: tlsURL},
			// curl in the poller and metrics sampler passes it as --cacert.
			corev1.EnvVar{Name: "TUIST_RUNNER_DISPATCH_CA_FILE", Value: DispatchCAMountPath + "/ca.crt"},
		)
		if c.Name == "shell" {
			// Go's system pool in the shell agent, beside the image's
			// SSL_CERT_FILE bundle. Not for curl, which would take an
			// unhashed SSL_CERT_DIR as its only CA path.
			c.Env = append(c.Env, corev1.EnvVar{Name: "SSL_CERT_DIR", Value: DispatchCAMountPath})
		}
		c.VolumeMounts = append(c.VolumeMounts, corev1.VolumeMount{Name: volume, MountPath: DispatchCAMountPath, ReadOnly: true})
	}
	if mounted {
		if pod.Annotations == nil {
			pod.Annotations = map[string]string{}
		}
		pod.Annotations[DispatchTLSAnnotation] = tlsURL
		pod.Spec.Volumes = append(pod.Spec.Volumes, corev1.Volume{Name: volume, VolumeSource: corev1.VolumeSource{
			ConfigMap: &corev1.ConfigMapVolumeSource{LocalObjectReference: corev1.LocalObjectReference{Name: caConfigMap}},
		}})
	}
}
