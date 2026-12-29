package linux

import (
	"context"
	"fmt"
	"path"
	"regexp"
	"strconv"
	"strings"
	"time"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"

	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/sshd"
)

// linuxCloudInitOptions parameterizes the self-join bootstrap across the Linux
// machine kinds. The zero value renders a root-user join; a non-root
// BootstrapUser (OVH's "ubuntu") makes the rendered script escalate with sudo.
type linuxCloudInitOptions struct {
	// NodeName is the kubelet --hostname-override so the Node name matches
	// the Machine.
	NodeName string

	// KubeconfigYAML is the rendered kubelet kubeconfig (token-based, from
	// kubeconfig.Builder). Empty with NodeCertificates.
	KubeconfigYAML string

	// NodeCertificates joins the kubelet as system:node:<NodeName> with a
	// client certificate it requests with BootstrapKubeconfigYAML (a one-hour
	// kubeadm bootstrap token) and rotates, instead of a ServiceAccount bound
	// to system:node. The Node authorizer and NodeRestriction scope only that
	// identity; a ServiceAccount bound to system:node reads every Secret.
	NodeCertificates        bool
	BootstrapKubeconfigYAML string

	// ClusterCAPEM is the cluster CA bundle (PEM). When set, the bootstrap
	// writes it to kubeletClientCAPath and points the kubelet's
	// authentication.x509.clientCAFile at it, so the kubelet trusts the
	// apiserver's --kubelet-client-certificate when it dials :10250 for
	// /containerLogs, /exec, and /port-forward. Without it the apiserver's
	// client cert can't be verified, the request authenticates as anonymous,
	// and (anonymous disabled) those streaming endpoints 401 — so kubectl logs
	// / exec against the node fail even once the address + serving cert are
	// right. These are the same bytes the kubeconfig embeds as
	// certificate-authority-data; the kubelet needs them as an on-disk file.
	ClusterCAPEM []byte

	// K8sMinor is the pkgs.k8s.io channel (e.g. "v1.34"). The kubelet config
	// is rendered for it: from v1.36 it carries `memoryReservationPolicy:
	// TieredReservation` (kubeletMemoryGovernanceBlock), and Kata runner hosts
	// also run the pod-level resource managers (podLevelResourceManagers).
	K8sMinor string

	// Taints are rendered into kubelet's --register-with-taints.
	Taints []corev1.Taint

	// KuraLVM is an explicit install-time opt-in, independent of cache taints.
	KuraLVM bool

	// KataRuntime installs kata-static, registers the kata-qemu handler with
	// containerd, and labels the node for the kata-qemu RuntimeClass. Off for
	// cache fleets, which run ordinary runc Pods and should not pay the
	// download. See kataSetup for why this is safe to append to the distro
	// containerd's config rather than replacing the runtime.
	KataRuntime bool

	// KataBlockRootfs gives kata-qemu containers a devmapper rootfs over
	// virtio-blk instead of virtiofs. Bootstrap-time only; see
	// kataBlockRootfsSetup.
	KataBlockRootfs bool

	// KataExtraEnableAnnotations adds Kata hypervisor annotations Pods may
	// set, beyond the nested-virtualization drop-in's base list
	// (kataKVMDropInContent). Empty everywhere but staging.
	KataExtraEnableAnnotations []string
	// KataAVIC is the manager's --kata-avic: KataAVICOn, KataAVICOff or
	// empty (kata_avic.go).
	KataAVIC string

	// BootstrapUser is the OS login user the install lands on. Empty (the
	// Instance default) means the bootstrap runs directly as root with no
	// privilege-escalation prefix. A non-root value (OVH's "ubuntu")
	// prefixes every privileged command with sudo, since the bare-metal
	// Ubuntu install logs in as that user.
	BootstrapUser string

	// ClusterDNS is the workload cluster's kube-dns ClusterIP, set as the
	// kubelet's clusterDNS so pods resolve in-cluster Services (e.g. the kura
	// peer mesh). Empty omits the setting, leaving kubelet to log
	// MissingClusterDNS and fall back to host DNS.
	ClusterDNS string

	// InstanceType is the value of the node's
	// node.cluster.x-k8s.io/instance-type kubelet label. Empty defaults to
	// "scaleway" so the Scaleway kinds render byte-identically; the OVH kind
	// passes "ovh" so a bare-metal OVH node isn't mislabelled as Scaleway.
	InstanceType string

	// SudoPassword, when set on a non-root BootstrapUser, is the install-set
	// password the self-join uses once (via `sudo -S`) to drop a NOPASSWD sudoers
	// file before any other sudo. It makes passwordless sudo self-established by
	// the bootstrap, so it survives reinstalls with no post-install step. Empty
	// (the default) assumes the user already has NOPASSWD (root, or a fleet whose
	// install grants it).
	SudoPassword string
}

const (
	modulesLoadContent = `overlay
br_netfilter
`
	sysctlContent = `net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
net.mptcp.enabled                   = 0
`

	// kernelHardeningSysctlContent turns a silent kernel lockup into an
	// auto-rebooting panic instead of an indefinite freeze. A frozen bare-metal
	// box otherwise sits Node NotReady forever (the default kernel.panic=0 never
	// reboots), which strands its observability node-exporter DaemonSet pod below
	// full availability, times out the observability chart's `helm --wait`, and
	// wedges every deploy. The soft/hard lockup detectors panic on a stuck CPU;
	// panic_on_oops promotes an oops to a panic; kernel.panic=10 reboots 10s after
	// any panic. io_uring_disabled=1 limits io_uring to processes with
	// CAP_SYS_ADMIN: io_uring operations bypass seccomp, and Firecracker's
	// filter allows io_uring_setup, so a hijacked jailed VMM (an unprivileged
	// slot uid) could otherwise reach files and syscalls its filter denies.
	// sandboxd's VMs use the Sync block engine, and Kata's QEMU runs as root.
	// Applied to kernelHardeningSysctlPath by the self-join, and on running
	// hosts by the kubelet config re-push, whose hash covers it.
	kernelHardeningSysctlPath    = "/etc/sysctl.d/99-tuist-hardening.conf"
	kernelHardeningSysctlContent = `kernel.softlockup_panic = 1
kernel.hardlockup_panic = 1
kernel.panic_on_oops = 1
kernel.panic = 10
kernel.io_uring_disabled = 1
`

	// watchdogDropInContent arms systemd's hardware watchdog: systemd pings
	// /dev/watchdog every RuntimeWatchdogSec, so if PID 1 itself wedges (a total
	// freeze that starves even the kernel lockup detectors the panic sysctls rely
	// on) the hardware watchdog fires and resets the box. This is the backstop the
	// panic sysctls can't provide. Boxes with no watchdog device just log and
	// ignore it. Written to /etc/systemd/system.conf.d/10-tuist-watchdog.conf.
	watchdogDropInContent = `[Manager]
RuntimeWatchdogSec=30s
RebootWatchdogSec=5min
`

	// The sshd start-limit drop-ins (internal/sshd), which rack hosts' installs
	// and converges write too.
	sshServiceDropInPath    = sshd.ServiceDropInPath
	sshServiceDropInContent = sshd.ServiceDropInContent
	sshSocketDropInPath     = sshd.SocketDropInPath
	sshSocketDropInContent  = sshd.SocketDropInContent

	// sshNoPasswordsDropInPath turns password and keyboard-interactive login
	// off for every user. The fleet logs in with keys and tuist-diag with a
	// certificate, but the OVH and Vultr installs leave the stock global
	// config, and the OVH bootstrap user may hold a password (the fleet sudo
	// password). sshd takes the first value it reads and Ubuntu includes
	// sshd_config.d before the rest of sshd_config, so 001 wins over
	// cloud-init's 50-cloud-init.conf.
	sshNoPasswordsDropInPath    = "/etc/ssh/sshd_config.d/001-tuist-no-passwords.conf"
	sshNoPasswordsDropInContent = `# Managed by cluster-api-provider-tuist (linux_cloudinit.go).
PasswordAuthentication no
KbdInteractiveAuthentication no
`

	// dockerHubMirrorHostsContent is the containerd registry-host config that
	// routes docker.io pulls through mirror.gcr.io, sidestepping Docker Hub's
	// anonymous pull rate limit. Written to
	// /etc/containerd/certs.d/docker.io/hosts.toml, which containerd reads
	// because bootstrapBody sets the CRI registry config_path to
	// /etc/containerd/certs.d.
	dockerHubMirrorHostsContent = `[host."https://mirror.gcr.io"]
  capabilities = ["pull", "resolve"]
`

	// kubeletClientCAPath is where the self-join drops the cluster CA so the
	// kubelet's authentication.x509.clientCAFile can verify the apiserver's
	// --kubelet-client-certificate. Kept under /var/lib/kubelet so it rides the
	// same /data bind-mount as the kubeconfig on separate-/data boxes (OVH),
	// rather than a path the mount would shadow.
	kubeletClientCAPath = "/var/lib/kubelet/ca.crt"
)

// kubeletImageGCBlock sets imageMaximumGCAge, which removes an image no
// container on the node has used for a day, whatever the disk level. Without it the kubelet only collects images at
// imageGCHighThresholdPercent (85% by default), which is also where
// imagefs.available<15% starts evicting, so every runner image release stayed
// on every box until the disk was full: on 2026-11-04 the Gravelines runners
// held 51 linux-runner versions each, about 300 GB unpacked, and one crossed
// the eviction threshold. A day matches tart-kubelet's idle retention for
// macOS goldens. Kura cache boxes keep the default percentage thresholds because
// they run /data near 80% by design: a lower threshold would empty their image
// store on every GC pass. Kata hosts override them in kubeletConfig. The kubelet keeps
// last-use times in memory, so a restart (including this config's re-push)
// starts every unused image's day over.
// kubeletConfigContent writes it ahead of the reservations, where it sat before
// they were split out, so non-Kata configs stay byte-identical.
const kubeletImageGCBlock = `imageMaximumGCAge: 24h
`

// kubeletMemoryGovernanceBlock is the memory half of the self-join kubelet
// config: how much of the box is held back from Pods, when the kubelet steps in
// as memory runs out, and how a Pod's request is protected while it does.
//
// Reservations. system/kube-reserved carve the daemons that live OUTSIDE any
// Pod (kubelet, containerd, systemd, kernel) out of allocatable. Without them
// allocatable equals capacity and the scheduler can promise Pods the whole box.
// They are flat daemon costs, so they do not scale with box size; the eviction
// threshold is a percentage so that headroom does. Deliberately lighter than the
// runner pool's 2Gi+2Gi/10% (see infra/k8s/clusters/bare-metal.yaml): these
// boxes are a quarter the size and run a handful of cache instances rather than
// dozens of microVMs whose guest RAM is their request.
//
// evictionHard REPLACES the kubelet's defaults wholesale rather than merging
// (mergeDefaultEvictionSettings defaults to false, and an omitted signal is set
// to 0 rather than left at its default), so all five disk and memory signals are
// restated. imagefs is its own filesystem on these boxes — bootstrapBody points
// containerd's root at /data wherever /data is a separate mount — so
// imagefs.inodesFree is not covered by the nodefs signals on /.
//
// Only memory.available moves off its default: 100Mi on a 31GiB box is thin
// enough that the
// kernel OOM killer usually wins the race, turning contention into a SIGKILL
// mid-transfer instead of an evicted Pod with an event. The signal subtracts
// inactive_file, so a cache node's reclaimable artifact page cache does not
// count toward it and a percentage threshold is safe on a file-serving box.
//
// MemoryQoS maps a Pod's request onto cgroup v2 memory.min/memory.low. Without
// it a request never reaches the kernel at all, so reclaim takes from whoever
// the LRU picks rather than from whoever is furthest above their own
// reservation — which is the whole premise of running cache Pods with a memory
// ceiling above their floor (see the kura-controller's memory profile). The
// feature is alpha and off by default; it is enabled here deliberately.
//
// memoryThrottlingFactor is pinned to 1.0, which sets memory.high to the limit
// and disables early throttling, keeping only the memory.min/memory.low
// protection. The default 0.9 would put memory.high at
// requests + 0.9*(limits-requests), and memory.high triggers on memory.current,
// which counts clean page cache. A warm Kura node holds clean artifact pages at
// its hard watermark as normal steady state (Kura's own shedding deliberately
// excludes them, keying off pressure_bytes instead), so early throttling would
// stall a perfectly healthy cache node reclaiming cache it is supposed to hold.
//
// The reservations themselves are written just before this block, from
// kubeletReservationBlock, because their CPU half differs on Kata runner hosts.
//
// v1.36 splits the protection out into memoryReservationPolicy, which defaults
// to None: without TieredReservation MemoryQoS sets no memory.min or
// memory.low at all there. TieredReservation gives Guaranteed Pods memory.min
// and Burstable Pods the softer memory.low. The field is only rendered for
// v1.36 and later, so older nodes keep their config byte for byte.
//
// podLevelResourceManagers adds its feature gate here because featureGates is
// one map. A kubelet that does not know a gate panics at startup (v1.34 does
// on PodLevelResourceManagers), so the gate is never rendered below v1.36.
func kubeletMemoryGovernanceBlock(k8sMinor string, podLevelResourceManagers bool) string {
	block := `evictionHard:
  memory.available: 5%
  nodefs.available: 10%
  nodefs.inodesFree: 5%
  imagefs.available: 15%
  imagefs.inodesFree: 5%
featureGates:
  MemoryQoS: true
`
	if podLevelResourceManagers {
		// InPlacePodLevelResourcesVerticalScaling (beta, on by default in
		// v1.36) has the kubelet report a Pod-level budget in status.resources
		// and status.allocatedResources from the Pod's cgroup, which already
		// holds the RuntimeClass overhead. The scheduler takes the larger of
		// spec and status and then adds the overhead again (component-helpers
		// resource.PodRequests), so every running Kata runner with a Pod-level
		// budget held its overhead twice: a 2 vCPU / 8 GiB runner counted
		// 16 GiB, not 12. Nothing resizes Pod-level budgets here (sandboxd
		// resizes containers), so the kubelet leaves those fields unset and
		// the scheduler counts spec plus overhead once.
		block += "  PodLevelResourceManagers: true\n  InPlacePodLevelResourcesVerticalScaling: false\n"
	}
	block += "memoryThrottlingFactor: 1.0\n"
	if kubeletMinorAtLeast(k8sMinor, 36) {
		block += "memoryReservationPolicy: TieredReservation\n"
	}
	return block
}

// kubeletMinorAtLeast reports whether a pkgs.k8s.io channel or kubelet version
// ("v1.36", "v1.36.6") is v1.<minor> or newer. Anything it cannot parse counts
// as older, so a missing version renders the config every node has today.
func kubeletMinorAtLeast(version string, minor int) bool {
	m := kubeletMinorPattern.FindStringSubmatch(version)
	if m == nil {
		return false
	}
	got, err := strconv.Atoi(m[1])
	return err == nil && got >= minor
}

var kubeletMinorPattern = regexp.MustCompile(`^v1\.(\d+)(\.|$)`)

// kubeletMinor turns a kubelet or Machine version ("v1.36.6") into its
// pkgs.k8s.io channel ("v1.36"), or returns fallback when it cannot.
func kubeletMinor(version, fallback string) string {
	if _, minor, ok := parseControlPlaneVersion(version); ok {
		return minor
	}
	return fallback
}

// podLevelResourceManagers reports whether a host runs the kubelet's pod-level
// resource managers: Kata runner hosts on v1.36 or later. There a Guaranteed
// Pod's `.spec.resources` budget gets one exclusive set of whole cores that the
// runner and its dind sidecar share (docs/exclusive-runner-cpus.md).
func podLevelResourceManagers(k8sMinor string, kata bool) bool {
	return kata && kubeletMinorAtLeast(k8sMinor, 36)
}

// kubeletReservationBlock holds daemon CPU and memory back from allocatable.
//
// On Kata runner hosts (exclusiveCPUs) the kubelet runs the static CPU manager,
// which gives each integer CPU request of a Guaranteed Pod its own cores and
// keeps every other container on the shared pool. full-pcpus-only makes those
// cores whole physical cores, so a runner never shares a hyperthread sibling,
// and rejects a request that is not a multiple of the SMT level. The daemon CPU
// reservation is cpu0 alone instead of 500m + 500m spread across the box, and
// kubeletCPUManagerSetup pins system.slice to cpu0's whole core so kubelet,
// containerd and sshd stay off the cores Pods get. The kubelet keeps cpu0's
// sibling out of exclusive assignment too (it counts every core with a
// reserved thread as reserved), so the sibling stays in the shared pool:
// allocatable is 31 of 32 and exclusive Pods can take the other 15 whole
// cores, which is what a 16 vCPU runner with 15 dedicated cores needs.
// Reserving the whole core made allocatable 30, one CPU short of 15 cores
// beside the shared Pods.
//
// podLevelResourceManagers adds the Topology Manager with pod scope, which is
// what makes the CPU manager allocate a Pod's `.spec.resources` as one set
// shared by its containers rather than per container. best-effort never
// rejects a Pod for NUMA alignment, and these runner boxes have one NUMA node.
// The Memory Manager stays at None: with one NUMA node it has nothing to
// align, and its Static policy would need reservedMemory to match the
// percentage eviction threshold to the byte on every box.
func kubeletReservationBlock(exclusiveCPUs, podLevelResourceManagers bool) string {
	if !exclusiveCPUs {
		return `systemReserved:
  cpu: 500m
  memory: 1Gi
kubeReserved:
  cpu: 500m
  memory: 1Gi
`
	}
	block := `systemReserved:
  memory: 1Gi
kubeReserved:
  memory: 1Gi
reservedSystemCPUs: "0"
cpuManagerPolicy: static
cpuManagerPolicyOptions:
  full-pcpus-only: "true"
`
	if podLevelResourceManagers {
		// A Ryzen 9900X/9950X has two L3 caches, one per half of its cores.
		// Packed allocation hands a runner cores from both halves once the
		// first fills, and on staging those runners ran PostHog lint and the
		// Redis build 10-16% slower than runners within one half. GA in v1.36,
		// best-effort: a Pod that cannot fit one L3 is still admitted packed.
		block += `  prefer-align-cpus-by-uncorecache: "true"
topologyManagerPolicy: best-effort
topologyManagerScope: pod
`
	}
	return block
}

// kubeletCPUStatePath is the CPU manager checkpoint. The kubelet refuses to
// start when it names a different policy than its config.
const kubeletCPUStatePath = "/var/lib/kubelet/cpu_manager_state"

// kubeletCPUManagerSetup finishes the static CPU manager config written to
// /var/lib/kubelet/config.yaml just before it: it pins system.slice to cpu0's
// whole core, read from the host's topology (cpu0's sibling is cpu16 on a
// 16-core Ryzen, cpu1 elsewhere). It runs after the
// self-join's config write and after the drift loop's re-push.
//
// The checkpoint guard is what makes the re-push safe on nodes that joined
// under the default policy. Their checkpoint says "none", and a kubelet whose
// config says "static" exits until someone drains the node and deletes the
// file. The re-push restarts kubelet on every Kata node at once, so instead of
// taking the Linux fleet down the guard writes sharedConfig (the same config
// with the old CPU reservation and no CPU manager) and leaves the node as it
// was. Moving such a node over is a human step: drain it, delete the
// checkpoint, and clear its tuist.dev/kubelet-config-hash annotation so the
// next re-push finds no checkpoint (docs/exclusive-runner-cpus.md).
func kubeletCPUManagerSetup(sudo, sharedConfig string) string {
	return fmt.Sprintf(`%[1]sbash -s <<'TUIST_KUBELET_CPUS'
set -euo pipefail
config=/var/lib/kubelet/config.yaml
state=%[2]s
if [ -e "$state" ] && ! grep -q '"policyName":"static"' "$state"; then
  echo "tuist: $state was written by another CPU manager policy; keeping shared CPUs until the node is drained and the file removed" >&2
  cat > "$config" <<'TUIST_KUBELET_SHARED_CPUS'
%[3]sTUIST_KUBELET_SHARED_CPUS
  exit 0
fi
core="$(cat /sys/devices/system/cpu/cpu0/topology/thread_siblings_list)"
case "$core" in
  ''|*[!0-9,-]*) echo "tuist: unexpected cpu0 siblings '$core'" >&2; exit 1 ;;
esac
systemctl set-property system.slice AllowedCPUs="$core"
TUIST_KUBELET_CPUS
`, sudo, kubeletCPUStatePath, ensureTrailingNewline(sharedConfig))
}

// kubeletCPUSetupFor renders kubeletCPUManagerSetup for hosts that run the
// static CPU manager, and nothing for the rest.
func kubeletCPUSetupFor(sudo string, opts linuxCloudInitOptions) string {
	if !opts.KataRuntime {
		return ""
	}
	return kubeletCPUManagerSetup(sudo, opts.kubeletConfig(opts.ClusterDNS, false))
}

// kubeletConfigContent renders the KubeletConfiguration for the self-join
// kubelet.
//
// Two fields deliberately differ from the kubeadm ClusterClass kubelet config
// the Hetzner nodes run, because the self-join kubelet authenticates as an
// operator-minted ServiceAccount, not a system:node:<name> identity:
//
//   - x509.clientCAFile is set (when clientCAFile != "") to the cluster CA the
//     bootstrap drops on disk, so the kubelet trusts the apiserver's
//     --kubelet-client-certificate for /containerLogs, /exec, and
//     /port-forward. Without it those requests authenticate as anonymous and,
//     with anonymous disabled, 401. The ClusterClass sets the same field for
//     the same reason.
//   - serverTLSBootstrap is intentionally NOT set (defaults to false), so the
//     kubelet serves a self-signed :10250 cert instead of requesting a
//     CA-signed one via CSR. serverTLSBootstrap would leave this kubelet with
//     no serving cert at all: the built-in serving-CSR approver only approves
//     when the requesting identity equals the CSR CN (system:node:<name>), and
//     a ServiceAccount requester never matches, so the CSR stays pending and
//     every :10250 dial fails `tls: internal error`. Nothing in the cluster
//     verifies kubelet serving certs (the apiserver sets no
//     --kubelet-certificate-authority; metrics-server runs --kubelet-insecure-tls),
//     so the self-signed cert is accepted — which is the whole point.
//
// clusterDNS, when non-empty, is appended as the kubelet's clusterDNS (a
// single-entry list) so pods resolve in-cluster Services; empty omits it
// (kubelet then logs MissingClusterDNS and falls back to host DNS).
//
// exclusiveCPUs selects the static CPU manager (kubeletReservationBlock). Kata
// runner hosts pass true; every other fleet renders byte-identically to before.
// k8sMinor is the kubelet's minor ("v1.36"); the settings that only a newer
// kubelet accepts are rendered from it (kubeletMemoryGovernanceBlock).
func kubeletConfigContent(clusterDNS, clientCAFile, k8sMinor string, exclusiveCPUs bool) string {
	podLevel := podLevelResourceManagers(k8sMinor, exclusiveCPUs)
	x509Block := ""
	if clientCAFile != "" {
		x509Block = fmt.Sprintf("  x509:\n    clientCAFile: %s\n", clientCAFile)
	}
	config := `apiVersion: kubelet.config.k8s.io/v1beta1
kind: KubeletConfiguration
cgroupDriver: systemd
authentication:
  anonymous:
    enabled: false
  webhook:
    enabled: true
` + x509Block + `authorization:
  mode: Webhook
clusterDomain: cluster.local
runtimeRequestTimeout: 5m
` + kubeletImageGCBlock + kubeletReservationBlock(exclusiveCPUs, podLevel) + kubeletMemoryGovernanceBlock(k8sMinor, podLevel)
	if clusterDNS != "" {
		config += fmt.Sprintf("clusterDNS:\n  - %s\n", clusterDNS)
	}
	return config
}

// clientCAFilePath returns the on-disk clientCAFile path when the options carry
// a cluster CA to write, or "" when they don't (keeping the kubelet config
// clientCAFile-free and rendering byte-identical to the pre-CA form).
func clientCAFilePath(opts linuxCloudInitOptions) string {
	if len(opts.ClusterCAPEM) == 0 {
		return ""
	}
	return kubeletClientCAPath
}

// kubeletConfig renders config.yaml for these options. With NodeCertificates
// the kubelet rotates its client certificate; every writer of config.yaml goes
// through here, so none drops the rotation and lets the certificate lapse.
func (opts linuxCloudInitOptions) kubeletConfig(clusterDNS string, exclusiveCPUs bool) string {
	config := kubeletConfigContent(clusterDNS, clientCAFilePath(opts), opts.K8sMinor, exclusiveCPUs) + kubeletIdentityConfig(opts.NodeCertificates)
	if opts.KataRuntime {
		// Reclaim unused images before the host's disk guard holds admission at
		// 80% used (cleared at 75%). Age-based GC alone cannot do this after a
		// kubelet restart resets last-use times. Keep this on legacy shared-CPU
		// Kata hosts too: CPU policy does not change their disk consumers.
		// The runner-cache image, the Kata pool and sandbox data hold these
		// hosts at 55-75% on their own. At 70/65 GC could never reach its
		// target, so every 5-minute pass deleted every idle runner image, and
		// the next runner on the host pulled it again (2026-12-07). 77/74 keeps
		// them cached until the guard is close.
		config += "imageGCHighThresholdPercent: 77\nimageGCLowThresholdPercent: 74\n"
		// Superseded images go by age instead. Sandbox placement stops near
		// 70% used (25% free after a sandbox's ceiling), below 77%, so the
		// thresholds never run here, and a day's age kept every release in that
		// window: on 2026-12-14 containerd grew from about 30 GB to 78 GB per
		// host (one held five runner digests and seven sandbox template tags),
		// which stopped Orb placements fleet-wide. Each runner image is about
		// 2 GB compressed plus its unpacked overlayfs copy. Every default runner
		// shape runs one digest and the template installer keeps its own
		// image in use, so six hours drops superseded ones without re-pulling
		// what the host runs.
		config = strings.Replace(config, kubeletImageGCBlock, "imageMaximumGCAge: 6h\n", 1)
	}
	return config
}

func kubeletIdentityConfig(certificates bool) string {
	if !certificates {
		return ""
	}
	return "rotateCertificates: true\n"
}

// kubeletBootstrapKubeconfigPath is where a certificate-joined kubelet finds
// the bootstrap token it requests its first client certificate with.
const kubeletBootstrapKubeconfigPath = "/var/lib/kubelet/bootstrap-kubeconfig"

// kubeletUnitContent renders the kubelet systemd unit with the node's
// hostname-override, any register-with-taints argument, and the
// node.cluster.x-k8s.io/instance-type label (provider-specific).
func kubeletUnitContent(nodeName, taintArg, instanceType, extraNodeLabels string, certificates bool) string {
	bootstrapArg := ""
	if certificates {
		bootstrapArg = "  --bootstrap-kubeconfig=" + kubeletBootstrapKubeconfigPath + " \\\n"
	}
	return fmt.Sprintf(`[Unit]
Description=kubelet (tuist runner-cache node)
After=containerd.service network-online.target
Wants=containerd.service network-online.target
[Service]
ExecStart=/usr/bin/kubelet \
  --kubeconfig=/var/lib/kubelet/kubeconfig \
%[5]s  --config=/var/lib/kubelet/config.yaml \
  --container-runtime-endpoint=unix:///run/containerd/containerd.sock \
  --hostname-override=%[1]s \
  %[2]s--node-labels=node.cluster.x-k8s.io/instance-type=%[3]s%[4]s
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
`, nodeName, taintArg, instanceType, extraNodeLabels, bootstrapArg)
}

// instanceTypeOrDefault keeps the Scaleway kinds rendering the original
// `instance-type=scaleway` label when InstanceType is unset.
func instanceTypeOrDefault(t string) string {
	if t == "" {
		return "scaleway"
	}
	return t
}

// bootstrapBody renders the post-write_files bootstrap steps (swap off, kernel
// modules, containerd, kubelet install + enable), shared by the cloud-init and
// SSH-script forms. sudo/sudoE are the privilege-escalation prefixes (empty for
// root), and writeFile redirects into root-owned paths. The leading indent
// prefix is supplied by the caller so it nests correctly under cloud-init's YAML
// block or stands alone in a bare script.
func bootstrapBody(k8sMinor, sudo, sudoE string, writeFile func(producer, path string) string, kataSetup, containerdQuota, kubeletCPUs string) string {
	// Pipe `containerd config default` through sed so the rendered config sets
	// the CRI registry config_path to /etc/containerd/certs.d. containerd v2
	// emits an empty `[plugins."io.containerd.grpc.v1.cri".registry]` table, so
	// append config_path under it; containerd then reads per-registry hosts.toml
	// files from that directory (the docker.io mirror below).
	containerdConfig := writeFile(
		`containerd config default | sed '/\[plugins."io.containerd.grpc.v1.cri".registry\]/a\    config_path = "/etc/containerd/certs.d"'`,
		"/etc/containerd/config.toml",
	)
	mirrorHosts := writeFile(
		"printf '%s' "+shellSingleQuote(dockerHubMirrorHostsContent),
		"/etc/containerd/certs.d/docker.io/hosts.toml",
	)
	aptSource := writeFile(
		fmt.Sprintf(`echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/%s/deb/ /"`, k8sMinor),
		"/etc/apt/sources.list.d/kubernetes.list",
	)
	hardeningSysctl := writeFile(
		"printf '%s' "+shellSingleQuote(kernelHardeningSysctlContent),
		kernelHardeningSysctlPath,
	)
	watchdogDropIn := writeFile(
		"printf '%s' "+shellSingleQuote(watchdogDropInContent),
		"/etc/systemd/system.conf.d/10-tuist-watchdog.conf",
	)
	return fmt.Sprintf(`%[2]sswapoff -a
%[2]ssed -ri '/\sswap\s/s/^/#/' /etc/fstab
%[2]smodprobe overlay
%[2]smodprobe br_netfilter
# Remove stale CNI sysctl drop-ins a prior join left behind: they set rp_filter
# on now-absent cilium interfaces, so sysctl --system errors with cannot-stat and
# aborts the self-join on a re-adopted box (-e does not suppress that). Cilium
# recreates its own drop-ins after the node rejoins.
%[2]srm -f /etc/sysctl.d/*cilium* /etc/sysctl.d/*-cilium.conf
%[2]ssysctl --system
# Bare-metal lockup hardening: turn a silent kernel freeze into an auto-reboot so
# a hung box self-heals instead of sitting Node NotReady forever, which drops the
# observability node-exporter DaemonSet below full availability and wedges every
# deploy. The panic sysctls reboot on a detected lockup/oops; the systemd hardware
# watchdog resets the box if PID 1 itself wedges. Both are applied tolerantly (a
# missing knob or absent watchdog device must never abort the self-join).
%[2]smkdir -p /etc/sysctl.d /etc/systemd/system.conf.d
%[7]s
%[2]ssysctl -p /etc/sysctl.d/99-tuist-hardening.conf 2>/dev/null || true
%[8]s
%[11]s%[2]ssystemctl daemon-reexec || true
export DEBIAN_FRONTEND=noninteractive
%[13]s
apt_retry %[3]sapt-get update
apt_retry %[3]sapt-get install -y apt-transport-https ca-certificates curl gpg containerd xfsprogs lvm2
%[2]smkdir -p /etc/containerd /etc/containerd/certs.d/docker.io
%[4]s
%[6]s
%[2]ssed -ri 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
# Bare-metal boxes (e.g. OVH) ship a small root partition plus a
# large separate /data. Point containerd's image store at /data so image pulls
# land on the big disk, not the ~20G root. (The kubelet root is bind-mounted to
# /data earlier, before its config is written, so the mount can't shadow it.)
# Wrapped so it can never abort the join: a no-op where /data is not its own
# mounted filesystem (single-partition Elastic Metal), and the trailing 'true'
# keeps set -e happy regardless.
%[2]ssh -c 'mountpoint -q /data && [ "$(findmnt -no SOURCE /data)" != "$(findmnt -no SOURCE /)" ] && { mkdir -p /data/containerd; sed -ri "s#^root = .*#root = \"/data/containerd\"#" /etc/containerd/config.toml; }; true'
%[9]s# The kura cache PVCs use a local-path StorageClass that carves each PV as a
# directory under /opt/local-path-provisioner. Bind that onto /data too, so the
# cache volumes land on the big disk rather than the ~20G root: without it two
# co-located replicas (replicas>=2 on a single box) fill the root and the second
# wedges on ENOSPC mid-bootstrap. Persisted via fstab (nofail) so it survives a
# reboot. Same guard as containerd above: a no-op where /data is not its own
# mounted filesystem, trailing 'true' keeps set -e happy.
%[2]ssh -c 'mountpoint -q /data && [ "$(findmnt -no SOURCE /data)" != "$(findmnt -no SOURCE /)" ] && { mkdir -p /data/local-path-provisioner /opt/local-path-provisioner; mountpoint -q /opt/local-path-provisioner || { grep -q " /opt/local-path-provisioner " /etc/fstab || echo "/data/local-path-provisioner /opt/local-path-provisioner none bind,nofail 0 0" >> /etc/fstab; mount --bind /data/local-path-provisioner /opt/local-path-provisioner; }; }; true'
%[10]s%[2]ssystemctl restart containerd
%[2]ssystemctl enable containerd
%[2]smkdir -p /etc/apt/keyrings
curl -fsSL https://pkgs.k8s.io/core:/stable:/%[1]s/deb/Release.key | %[2]sgpg --batch --yes --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
%[5]s
apt_retry %[3]sapt-get update
apt_retry %[3]sapt-get install -y kubelet
apt_retry %[2]sapt-mark hold kubelet
%[12]s%[2]ssystemctl daemon-reload
%[2]ssystemctl enable --now kubelet`,
		k8sMinor, sudo, sudoE, containerdConfig, aptSource, mirrorHosts, hardeningSysctl, watchdogDropIn,
		containerdQuota, kataSetup, sshStartLimitDropIns(sudo, writeFile)+sshNoPasswordsDropIn(sudo, writeFile), kubeletCPUs, aptRetry)
}

// aptRetry defines apt_retry, which every apt call in the bootstrap and the Kata
// runtime repair runs through. unattended-upgrades starts on a fresh box soon
// after first boot and holds apt's locks while it upgrades. apt-get update and
// apt-mark hold then exit 100 at once: DPkg::Lock::Timeout makes apt-get install
// wait for the dpkg frontend lock, but not apt-get update for the package lists
// lock or the dpkg run behind apt-mark. Both production runner hosts converted
// to v1.36 failed their first join with exit 100 as unattended-upgrades
// started. Ten minutes of retries also ride out a transient mirror error.
const aptRetry = `apt_retry() { local attempt; for attempt in $(seq 60); do "$@" && return 0; [ "$attempt" -lt 60 ] || return 1; echo "tuist: apt is busy or failing; retrying in 10s" >&2; sleep 10; done; }`

// sshStartLimitDropIns writes the sshd start-limit drop-ins. The caller reloads
// systemd afterwards. Shared by the self-join and the kubelet config re-push,
// which is how nodes joined before the drop-ins existed receive them.
func sshStartLimitDropIns(sudo string, writeFile func(producer, path string) string) string {
	return fmt.Sprintf("%[1]smkdir -p %[2]s %[3]s\n%[4]s\n%[5]s\n",
		sudo, path.Dir(sshServiceDropInPath), path.Dir(sshSocketDropInPath),
		writeFile("printf '%s' "+shellSingleQuote(sshServiceDropInContent), sshServiceDropInPath),
		writeFile("printf '%s' "+shellSingleQuote(sshSocketDropInContent), sshSocketDropInPath),
	)
}

// sshNoPasswordsDropIn writes the drop-in that turns password login off
// host-wide, checks sshd accepts it and applies it to root and to an
// ordinary user, then reloads sshd. Shared by the self-join and the kubelet
// config re-push, which is how nodes joined before it receive it. A reload
// keeps established sessions, including the one running this, and
// ssh.service runs `sshd -t` again before it signals sshd. If sshd rejects
// the config, the drop-in is removed and the script fails, so the node is
// not stamped and a later push retries.
func sshNoPasswordsDropIn(sudo string, writeFile func(producer, path string) string) string {
	return fmt.Sprintf(`%[1]smkdir -p %[2]s
%[3]s
if ! %[1]s/usr/sbin/sshd -t; then
  %[1]srm -f %[4]s
  echo "tuist: sshd rejects its config with %[4]s; removed it" >&2
  exit 1
fi
for tuist_ssh_user in root nobody; do
  tuist_sshd_config="$(%[1]s/usr/sbin/sshd -T -C "user=$tuist_ssh_user,host=localhost,addr=127.0.0.1")"
  for tuist_want in "passwordauthentication no" "kbdinteractiveauthentication no"; do
    grep -qxF "$tuist_want" <<<"$tuist_sshd_config" || { echo "tuist: sshd does not apply \"$tuist_want\" to $tuist_ssh_user" >&2; exit 1; }
  done
done
if systemctl is-active --quiet ssh.service; then %[1]ssystemctl reload ssh.service; fi
`, sudo, path.Dir(sshNoPasswordsDropInPath),
		writeFile("printf '%s' "+shellSingleQuote(sshNoPasswordsDropInContent), sshNoPasswordsDropInPath),
		sshNoPasswordsDropInPath)
}

// escalation returns the (sudo, sudoE) prefixes for the bootstrap commands.
// Empty for root (the Instance kind, byte-identical to the original); "sudo "
// and "sudo -E " for a non-root install user (OVH's "ubuntu").
func escalation(bootstrapUser string) (sudo, sudoE string) {
	if bootstrapUser != "" && bootstrapUser != "root" {
		return "sudo ", "sudo -E "
	}
	return "", ""
}

// writeFileFunc returns a redirect-into-a-root-owned-path renderer. Under root
// the plain `producer > path` redirect works; under sudo the redirect itself
// runs as the unprivileged user (the file open happens before sudo), so route
// the producer's stdout through `sudo tee` instead.
func writeFileFunc(sudo string) func(producer, path string) string {
	return func(producer, path string) string {
		if sudo == "" {
			return producer + " > " + path
		}
		return producer + " | sudo tee " + path + " > /dev/null"
	}
}

// renderLinuxCloudInit builds the cloud-init user-data that joins a Scaleway
// Linux Instance to the externally-managed (Hetzner/caph) cluster WITHOUT
// kubeadm — mirroring how the Apple Silicon kind bootstraps kubelet directly,
// but as cloud-init instead of SSH. The kubelet authenticates with the
// operator-minted token kubeconfig and self-registers; the controller stamps
// the providerID + pn-ipv4 label afterwards, and CAPI propagates the pool
// label once Machine↔Node is linked.
//
// kubeconfigYAML is the rendered kubelet kubeconfig (token-based, from
// kubeconfig.Builder). k8sMinor is the pkgs.k8s.io channel (e.g. "v1.34").
// nodeName is the --hostname-override so the Node name matches the Machine.
//
// This is the Instance-kind entry point and is byte-for-byte unchanged: it
// delegates to renderLinuxCloudInitWithOptions with the root-user defaults.
func renderLinuxCloudInit(nodeName, kubeconfigYAML, k8sMinor string, taints []corev1.Taint) string {
	return renderLinuxCloudInitWithOptions(linuxCloudInitOptions{
		NodeName:       nodeName,
		KubeconfigYAML: kubeconfigYAML,
		K8sMinor:       k8sMinor,
		Taints:         taints,
	})
}

// renderLinuxCloudInitWithOptions is the parameterized cloud-init renderer both
// Linux kinds can use. The Instance kind passes the zero value for
// BootstrapUser, which reproduces the original root-user output. (The
// bare-metal kinds have no cloud-init user-data channel, so they use
// renderLinuxBootstrapScript over SSH instead — but the parameterization lives
// here so both forms share one source of truth.)
func renderLinuxCloudInitWithOptions(opts linuxCloudInitOptions) string {
	kubelet := indent(opts.KubeconfigYAML, "      ")
	taintArg := taintArgFor(opts.Taints)
	sudo, sudoE := escalation(opts.BootstrapUser)
	writeFile := writeFileFunc(sudo)
	podLevel := podLevelResourceManagers(opts.K8sMinor, opts.KataRuntime)
	body := indent(bootstrapBody(opts.K8sMinor, sudo, sudoE, writeFile, kataSetup(sudo, sudoE, opts.KataRuntime, podLevel, opts.KataBlockRootfs), containerdQuotaSetup(sudo, writeFile, hostsKuraCacheVolumes(opts.Taints)), kubeletCPUSetupFor(sudo, opts)), "      ")

	// Optional cluster-CA write_files entry: written so the kubelet's
	// clientCAFile can verify the apiserver's client cert (see
	// kubeletConfigContent). Empty (no leading entry) when no CA is supplied,
	// leaving the rendered output byte-identical to the pre-CA form.
	caEntry := ""
	if len(opts.ClusterCAPEM) > 0 {
		caEntry = fmt.Sprintf("  - path: %s\n    permissions: '0644'\n    content: |\n%s\n",
			kubeletClientCAPath, indent(string(opts.ClusterCAPEM), "      "))
	}

	return fmt.Sprintf(`#cloud-config
write_files:
  - path: /var/lib/kubelet/kubeconfig
    permissions: '0600'
    content: |
%[1]s
%[7]s  - path: /etc/modules-load.d/k8s.conf
    content: |
%[2]s
  - path: /etc/sysctl.d/99-k8s.conf
    content: |
%[3]s
  - path: /etc/systemd/system/kubelet.service
    permissions: '0644'
    content: |
%[4]s
  - path: /var/lib/kubelet/config.yaml
    permissions: '0644'
    content: |
%[5]s
  - path: /opt/bootstrap-node.sh
    permissions: '0755'
    content: |
      #!/usr/bin/env bash
      # cloud-init runs runcmd entries under dash, which rejects pipefail with
      # an "Illegal option" error and aborts the whole bootstrap. Keep the
      # bootstrap in a script invoked under bash so pipefail and the curl|gpg
      # pipe fail fast.
      set -euxo pipefail
%[6]s
runcmd:
  - [bash, /opt/bootstrap-node.sh]
`,
		kubelet,
		indent(modulesLoadContent, "      "),
		indent(sysctlContent, "      "),
		indent(kubeletUnitContent(opts.NodeName, taintArg, instanceTypeOrDefault(opts.InstanceType), kataNodeLabelsArg(opts.KataRuntime, podLevel), opts.NodeCertificates), "      "),
		indent(opts.kubeletConfig(opts.ClusterDNS, opts.KataRuntime), "      "),
		body,
		caEntry,
	)
}

// renderLinuxBootstrapScript renders the same self-join as a standalone bash
// script for delivery over SSH (the bare-metal kinds have no cloud-init
// user-data channel). It writes the identical files via heredocs and then runs the shared
// bootstrap body. The script is meant to be piped to `bash` on the host as the
// install user; commands escalate with sudo per BootstrapUser.
func renderLinuxBootstrapScript(opts linuxCloudInitOptions) string {
	taintArg := taintArgFor(opts.Taints)
	sudo, sudoE := escalation(opts.BootstrapUser)
	writeFile := writeFileFunc(sudo)
	podLevel := podLevelResourceManagers(opts.K8sMinor, opts.KataRuntime)
	body := bootstrapBody(opts.K8sMinor, sudo, sudoE, writeFile, kataSetup(sudo, sudoE, opts.KataRuntime, podLevel, opts.KataBlockRootfs), containerdQuotaSetup(sudo, writeFile, hostsKuraCacheVolumes(opts.Taints)), kubeletCPUSetupFor(sudo, opts))

	heredoc := func(path, content string) string {
		// `<<'EOF'` keeps the body literal (no shell expansion of $ or `).
		writer := sudo + "tee " + path + " > /dev/null"
		return fmt.Sprintf("%s <<'TUIST_EOF'\n%sTUIST_EOF", writer, ensureTrailingNewline(content))
	}

	// Optional cluster-CA heredoc, dropped alongside the kubeconfig so the
	// kubelet's clientCAFile can verify the apiserver's client cert (see
	// kubeletConfigContent). Trailing newline so the next heredoc stays on its
	// own line; empty when no CA is supplied.
	caWrite := ""
	if len(opts.ClusterCAPEM) > 0 {
		caWrite = heredoc(kubeletClientCAPath, string(opts.ClusterCAPEM)) + "\n"
	}

	return fmt.Sprintf(`#!/usr/bin/env bash
set -euxo pipefail
%[8]s%[12]s%[1]smkdir -p /var/lib/kubelet /etc/modules-load.d /etc/sysctl.d /etc/systemd/system /opt
# Turn project quotas on for /data before anything mounts off it: XFS only takes
# quota accounting at mount time, and the bind below would pin the filesystem
# busy. Aborts the join on a box whose /data cannot carry per-account quotas.
%[14]s%[11]s
# Bring up the kubelet root's /data bind-mount BEFORE writing its config below, so
# a box with a separate /data disk doesn't shadow config.yaml + kubeconfig once
# the mount lands (which left the kubelet crash-looping on a missing config).
%[9]s
%[2]s
%[10]s%[3]s
%[4]s
%[5]s
%[6]s
%[16]s%[7]s
%[15]s%[13]s`,
		sudo,
		kubeletCredentialWrite(sudo, opts, heredoc),
		heredoc("/etc/modules-load.d/k8s.conf", modulesLoadContent),
		heredoc("/etc/sysctl.d/99-k8s.conf", sysctlContent),
		heredoc("/etc/systemd/system/kubelet.service", kubeletUnitContent(opts.NodeName, taintArg, instanceTypeOrDefault(opts.InstanceType), kataNodeLabelsArg(opts.KataRuntime, podLevel), opts.NodeCertificates)),
		heredoc("/var/lib/kubelet/config.yaml", opts.kubeletConfig(opts.ClusterDNS, opts.KataRuntime)),
		body,
		nopasswdSetup(opts.BootstrapUser, opts.SudoPassword),
		dataKubeletMount(sudo),
		caWrite,
		dataProjectQuotaSetup(sudo, writeFile),
		joinedGuard(sudo, opts.NodeName),
		joinedMarker(sudo, opts.NodeName),
		kuraLVMSetup(sudo, opts.KuraLVM && hostsKuraLVMVolumes(opts.Taints)),
		kubeletCertificateWait(sudo, opts.NodeCertificates),
		kataAVICJoinSetup(sudo, opts.KataRuntime, opts.KataAVIC),
	)
}

// kubeletCredentialWrite writes what a joining kubelet authenticates with:
// the operator's ServiceAccount kubeconfig, or with NodeCertificates the
// bootstrap kubeconfig. A certificate join drops whatever identity the box
// holds unless it already joined under this name: a ServiceAccount kubeconfig
// (the kubelet would keep using it) or a certificate for another node name (a
// box re-adopted without a wipe, which NodeRestriction would refuse), with
// the serving certificate it generated for that name.
func kubeletCredentialWrite(sudo string, opts linuxCloudInitOptions, heredoc func(path, content string) string) string {
	if !opts.NodeCertificates {
		return heredoc("/var/lib/kubelet/kubeconfig", opts.KubeconfigYAML) + "\n" + sudo + "chmod 0600 /var/lib/kubelet/kubeconfig"
	}
	return fmt.Sprintf(`if [ "$(%[1]scat %[4]s 2>/dev/null || true)" != %[5]s ]; then
  %[1]ssh -c 'rm -f /var/lib/kubelet/kubeconfig /var/lib/kubelet/pki/kubelet-client-* /var/lib/kubelet/pki/kubelet.crt /var/lib/kubelet/pki/kubelet.key'
elif %[1]stest -f /var/lib/kubelet/kubeconfig && ! %[1]sgrep -q client-certificate /var/lib/kubelet/kubeconfig; then
  %[1]srm -f /var/lib/kubelet/kubeconfig
fi
%[2]s
%[1]schmod 0600 %[3]s`, sudo, heredoc(kubeletBootstrapKubeconfigPath, opts.BootstrapKubeconfigYAML), kubeletBootstrapKubeconfigPath,
		joinedMarkerPath, shellSingleQuote(opts.NodeName))
}

// kubeletCertificateWait holds the script until the kubelet holds its client
// certificate and runs on it, so the caller can delete the bootstrap token
// right after, and fails the script with kubeletNoCertificateExit when none
// came in two minutes (no CSR approval).
func kubeletCertificateWait(sudo string, certificates bool) string {
	if !certificates {
		return ""
	}
	return fmt.Sprintf(`tuist_certified() { %[1]stest -s /var/lib/kubelet/pki/kubelet-client-current.pem && %[1]sgrep -qs client-certificate /var/lib/kubelet/kubeconfig; }
for _ in $(seq 1 60); do tuist_certified && break; sleep 2; done
if ! tuist_certified; then
  echo "the kubelet got no client certificate; is its CSR approved?" >&2
  exit %[3]d
fi
%[1]srm -f %[2]s
`, sudo, kubeletBootstrapKubeconfigPath, kubeletNoCertificateExit)
}

// kubeletNoCertificateExit is the script's exit status when the kubelet got
// no certificate, which the drift loop backs off on; any other failure, such
// as a dropped SSH session, retries at the next resync.
const kubeletNoCertificateExit = 75

// joinedMarkerPath records the node name a completed self-join registered as.
const joinedMarkerPath = "/var/lib/tuist/joined-node"

// joinedGuard makes the SSH self-join a no-op on a host that already joined as
// this node. A controller only records a successful bootstrap in the Machine's
// status patch, so a manager restart between the SSH run and that patch makes
// the next reconcile dial the host again. Re-running the join on a live node
// deletes Cilium's sysctl overrides, re-applies the distribution's rp_filter
// defaults, and restarts containerd under the running pods. The marker is
// keyed by node name, so a box re-adopted under a new Machine still joins, and
// a run that failed before the marker was written still retries in full.
func joinedGuard(sudo, nodeName string) string {
	return fmt.Sprintf(`if [ "$(%[1]scat %[2]s 2>/dev/null || true)" = %[3]s ] && systemctl is-active --quiet kubelet; then
  echo "already joined as "%[3]s"; skipping the self-join"
  exit 0
fi
`, sudo, joinedMarkerPath, shellSingleQuote(nodeName))
}

// joinedMarker writes the marker joinedGuard reads, as the last step of a
// successful self-join.
func joinedMarker(sudo, nodeName string) string {
	return fmt.Sprintf("%[1]smkdir -p %[2]s\nprintf '%%s\\n' %[3]s | %[1]stee %[4]s > /dev/null\n",
		sudo, path.Dir(joinedMarkerPath), shellSingleQuote(nodeName), joinedMarkerPath)
}

// dataProjectQuotaPath is where the self-join drops the script that turns
// project quotas on for /data. Kept on disk (rather than inlined) because it is
// also the recovery step an operator runs by hand after changing /etc/fstab.
const dataProjectQuotaPath = "/usr/local/sbin/tuist-data-prjquota.sh"

// dataProjectQuotaScript makes /data carry XFS project quotas, or refuses to let
// the box join.
//
// Every Kura cache directory on these boxes is a local-path PV: a directory on
// /data. A directory has no size, so nothing in Kubernetes bounds what one
// account's instance writes. The pod's ephemeral-storage request is scheduler
// admission at placement time, and an ephemeral-storage LIMIT would be enforced
// against the pod's writable layer, logs and emptyDir, none of which is where
// the cache lives. XFS project quotas are the only real boundary, and they are
// what the provisioner's per-volume hooks set. One instance filling the box
// crosses kubelet's eviction line and takes down every tenant on it, not just
// the account that filled it.
//
// Two things make this a hard failure rather than a warning. Quota accounting is
// a mount-time decision on XFS (`mount -o remount` cannot add it), so the
// remount has to happen here, before anything binds onto /data, or not until the
// next reboot. And a box that joins without it looks completely healthy while
// being the one thing this change exists to prevent: unbounded, shared, and
// only visibly wrong once a tenant has already taken the box down. Failing the
// join surfaces that as a Machine that never goes Ready.
//
// A box with no separate /data (a single-filesystem install) is
// left alone: it has no /data for cache directories to land on, so there is
// nothing here to enforce.
const dataProjectQuotaScript = `#!/usr/bin/env bash
set -euo pipefail

data=/data

mountpoint -q "$data" || exit 0
[ "$(findmnt -no SOURCE "$data")" != "$(findmnt -no SOURCE /)" ] || exit 0

fstype="$(findmnt -no FSTYPE "$data")"
if [ "$fstype" != xfs ]; then
  echo "tuist: $data is $fstype, but per-account cache quotas need xfs project quotas." >&2
  echo "tuist: this box predates the xfs /data layout and cannot grow one in place; reinstall it (mise run baremetal:prep-ovh) before it can rejoin." >&2
  exit 1
fi

has_project_quota() {
  case ",$(findmnt -no OPTIONS "$data")," in
    *,prjquota,*|*,pquota,*) return 0 ;;
  esac
  return 1
}

if ! has_project_quota; then
  if ! grep -qE "^[^#]+[[:space:]]+/data[[:space:]]" /etc/fstab; then
    echo "tuist: $data is mounted but has no /etc/fstab entry to add prjquota to." >&2
    exit 1
  fi
  # Rewrite only the /data options field; awk leaves every other line byte-identical
  # because it only rebuilds a record whose fields it assigned. Written back through
  # cat so /etc/fstab keeps its own inode and permissions.
  awk '$1 !~ /^#/ && $2 == "/data" && $4 !~ /(^|,)(prjquota|pquota)(,|$)/ { $4 = $4 ",prjquota" } { print }' /etc/fstab > /tmp/fstab.tuist
  cat /tmp/fstab.tuist > /etc/fstab
  rm -f /tmp/fstab.tuist
  # Safe at this point in the join: nothing has bind-mounted off /data yet, so
  # the cycle cannot hit EBUSY and no running workload sees it disappear.
  umount "$data"
  mount "$data"
fi

if ! has_project_quota; then
  echo "tuist: $data remounted without project quotas active; refusing to join an unbounded cache box." >&2
  exit 1
fi
`

// kuraCacheTaintKey marks a box as a Kura cache region. Every cache fleet
// template hardcodes it (ovh-fleet.yaml and ovh-fleets.yaml's default); a pool that is not a cache region overrides nodeTaints
// with its own, which is already what keeps it out of the cache-only surfaces
// keyed off that map. Reusing it here keeps one source of truth for "is this a
// cache box" rather than adding a second that can drift from the taint.
const kuraCacheTaintKey = "tuist.dev/kura-cache"

// hostsKuraCacheVolumes reports whether tenant cache volumes land on this box's
// /data, which is the only thing the image-store quota exists to protect.
//
// Absence of the taint means no quota. The two ways to be wrong here are
// asymmetric: quota-ing a box that has no tenants buys nothing and costs a hard
// ENOSPC ceiling that no GC can clear (image GC keys on the filesystem, which is
// nowhere near full), while skipping a box that does have tenants only returns
// it to the defence-in-depth it had before the quota existed.
func hostsKuraCacheVolumes(taints []corev1.Taint) bool {
	for _, taint := range taints {
		if taint.Key == kuraCacheTaintKey {
			return true
		}
	}
	return false
}

// containerdProjectID is the reserved XFS project for the image store. Volume
// projects are hashed into [1000, 16000999] by the provisioner hook, so a small
// fixed id below that range cannot collide with one.
const containerdProjectID = 100

// containerdQuotaBytes caps the image store at 64 GiB. The number is chosen to
// sit several times above the fleet's real image footprint and still be a small
// share of a cache box, because the two ways to get it wrong are asymmetric.
//
// Too low and containerd hits ENOSPC on a pull while the filesystem still has
// room, which the kubelet cannot resolve: image GC triggers on the FILESYSTEM's
// available space, not on a project's, so nothing would reclaim anything and
// the node would simply stop being able to start pods. Too high and it stops
// being a bound. So this is deliberately a backstop against unbounded growth
// rather than a tight fit, and it is worth revisiting against what the exporter
// reports for project 100 once there is fleet data.
const containerdQuotaBytes = 64 * 1024 * 1024 * 1024

// containerdQuotaPath is where the self-join drops the image-store quota script.
const containerdQuotaPath = "/usr/local/sbin/tuist-containerd-quota.sh"

// containerdQuotaScript gives the relocated image store its own project quota.
//
// Tenant volumes are each bounded by their own project, but they all draw from
// one pool, and the image store draws from the same pool without being anyone's
// tenant. A per-volume quota is a ceiling, not a reservation, so a tenant that
// stays inside its own ceiling can still be denied space that something else
// took first. Nothing else bounds containerd here: the kubelet's image GC keys
// on the filesystem's available space, so it only reclaims once the whole box is
// nearly full, by which point tenants have already been squeezed.
//
// Unlike dataProjectQuotaScript this does NOT fail the join. A box that reaches
// this point has already proven it can enforce, and every tenant on it is
// bounded either way; what is lost is defence in depth on the shared pool, which
// is the state the box was in before. Refusing to join over it would trade a
// real outage for a theoretical one. Its absence is visible instead: the usage
// exporter reads /etc/projects, so a missing project 100 shows up as the image
// store dropping out of the report.
//
// Bytes only, no inode ceiling. Image layers are inode-heavy and the failure
// mode of a wrong inode bound is the same unrecoverable pull failure described
// on containerdQuotaBytes, with none of the pool protection.
var containerdQuotaScript = fmt.Sprintf(`#!/usr/bin/env bash
set -euo pipefail

data=/data
dir=/data/containerd
projid=%[1]d
bytes=%[2]d

mountpoint -q "$data" || exit 0
[ "$(findmnt -no SOURCE "$data")" != "$(findmnt -no SOURCE /)" ] || exit 0
[ "$(findmnt -no FSTYPE "$data")" = xfs ] || exit 0
case ",$(findmnt -no OPTIONS "$data")," in
  *,prjquota,*|*,pquota,*) ;;
  *) exit 0 ;;
esac

exec 9>/var/lock/tuist-kura-quota.lock
flock 9

mkdir -p "$dir"

# Idempotent: the path is a fixed literal, so a plain filter is enough to drop a
# previous entry before re-adding it.
if [ -f /etc/projects ]; then
  grep -v ":$dir$" /etc/projects > /etc/projects.tuist || true
  cat /etc/projects.tuist > /etc/projects
  rm -f /etc/projects.tuist
fi
printf '%%s:%%s\n' "$projid" "$dir" >> /etc/projects

xfs_quota -x -c "project -s -p $dir $projid" "$data" >/dev/null
xfs_quota -x -c "limit -p bhard=$bytes $projid" "$data"
`, containerdProjectID, containerdQuotaBytes)

// containerdQuotaSetup installs and runs containerdQuotaScript. It has to come
// after the image store has been relocated onto /data (the directory has to
// exist to carry a project) and after apt has installed xfsprogs, which is why
// it lives in bootstrapBody rather than beside the /data mount setup.
func containerdQuotaSetup(sudo string, writeFile func(producer, path string) string, cacheVolumes bool) string {
	if !cacheVolumes {
		return ""
	}
	return strings.Join([]string{
		"# Bound the image store's share of /data. It is the one consumer on that",
		"# filesystem that is not a tenant, and nothing else caps it: image GC keys on",
		"# the FILESYSTEM being 85% full, so on a box whose tenants are light containerd",
		"# can grow into the headroom their quotas were written against and starve them",
		"# below their own ceilings. Tolerated on failure (see containerdQuotaScript).",
		writeFile("printf '%s' "+shellSingleQuote(containerdQuotaScript), containerdQuotaPath),
		sudo + "chmod 0755 " + containerdQuotaPath,
		sudo + "bash " + containerdQuotaPath + " || echo 'tuist: could not bound the containerd image store; continuing' >&2",
		"",
	}, "\n")
}

// dataProjectQuotaSetup installs and runs dataProjectQuotaScript. It has to run
// before ANY bind-mount off /data: enabling quota accounting means a real
// unmount/mount cycle, and the kubelet-root bind two lines later would pin the
// filesystem busy.
func dataProjectQuotaSetup(sudo string, writeFile func(producer, path string) string) string {
	return strings.Join([]string{
		writeFile("printf '%s' "+shellSingleQuote(dataProjectQuotaScript), dataProjectQuotaPath),
		sudo + "chmod 0755 " + dataProjectQuotaPath,
		sudo + "bash " + dataProjectQuotaPath,
	}, "\n")
}

// dataKubeletMount brings up the /data bind-mount for the kubelet root. The
// SSH-script form runs it BEFORE writing the kubelet config so that on a box with
// a separate /data disk (OVH: small root + large /data) the mount
// doesn't shadow the freshly-written config.yaml + kubeconfig — the bug that left
// the kubelet crash-looping on a missing config file. A no-op (the trailing `true`
// keeps set -e happy) where /data is not its own filesystem (a
// single-partition install). containerd's /data root is still set later, in bootstrapBody.
func dataKubeletMount(sudo string) string {
	return sudo + `sh -c 'mountpoint -q /data && [ "$(findmnt -no SOURCE /data)" != "$(findmnt -no SOURCE /)" ] && { mkdir -p /data/kubelet /var/lib/kubelet; mountpoint -q /var/lib/kubelet || { grep -q " /var/lib/kubelet " /etc/fstab || echo "/data/kubelet /var/lib/kubelet none bind,nofail 0 0" >> /etc/fstab; mount --bind /data/kubelet /var/lib/kubelet; }; }; true'`
}

// kataVersion is the kata-containers release installed when KataRuntime is set.
// Pinned and bumped deliberately: kata releases have historically shipped
// install-script regressions, and the guest kernel/image pairing is what runner
// Pods actually boot. Keep it in lockstep with the Hetzner bare-metal worker
// (`infra/k8s/clusters/bare-metal.yaml`), which pre-bakes the same version, so a
// job behaves the same whichever fleet it lands on.
//
// From 4.0 the release's kata-static tarball carries only the Rust runtime
// (runtime-rs); the Go runtime, which every drop-in here configures, ships as
// kata-go-static with 3.x's layout (/opt/kata/bin/containerd-shim-kata-v2,
// configuration-qemu.toml). 4.x is needed for the guest kernel: 3.x's 6.18.15
// oopses when a virtiofs submount is unmounted with FUSE releases in flight
// (CVE-2026-53381, fixed in 6.18.37), which wedged runner teardown on staging.
const kataVersion = "4.4.0"

// kataStaticSHA256 is the SHA-256 of kataVersion's kata-go-static amd64
// archive, checked before it is unpacked into / as root, so a replaced release
// asset cannot write files outside /opt/kata. It must equal KATA_SHA256 in
// infra/kata-kvm-kernel/release.env, which the kernel workflow checks against
// the real download (TestKataStaticSHA256MatchesKataKVMKernelRelease).
const kataStaticSHA256 = "240723fd052e538acf2c95a0126abda77d41078702a65783ebc2967f4829a0d6"

// kataVersionStampPath records which kata release the box has unpacked, so the
// install block above is a no-op on a box that already carries it.
const kataVersionStampPath = "/opt/kata/.tuist-kata-version"

// kataSetup installs kata-static and registers the kata-qemu handler with
// containerd. Empty (a no-op) unless the fleet asked for it, so cache boxes
// neither download it nor carry the runtime block.
//
// This APPENDS to the distro containerd's config rather than replacing
// containerd the way the Hetzner worker template does. That template installs
// containerd 2.x from upstream because Ubuntu Noble shipped 1.7.x, which only
// understands `version = 2` / `io.containerd.grpc.v1.cri` and would silently
// fail to register a handler written in the v3 syntax below. Noble has since
// moved to containerd 2.x (2.2.1 as of this writing, emitting `version = 3`),
// so the apt package the bootstrap already installs parses this block. The
// guard below is what keeps that from being a silent assumption: on a box whose
// containerd is too old to emit a v3 config, the join fails loudly here rather
// than coming up with every kata Pod stuck in creation.
//
// Ordering matters: this runs after the config is generated and after the
// SystemdCgroup rewrite, but before containerd restarts, so the handler is
// registered by the time kubelet first talks to it.
//
// staticSandboxSizing adds the static-sizing drop-in that hosts running the
// pod-level resource managers need (kataStaticSandboxSetup).
//
// blockRootfs moves the handler's container rootfs from virtiofs to a
// devmapper thin device (kataBlockRootfsSetup).
func kataSetup(sudo, sudoE string, enabled, staticSandboxSizing, blockRootfs bool) string {
	if !enabled {
		return ""
	}
	dropIns := kataDisableVhostNetSetup(sudo) + kataSharedMemorySetup(sudo) + kataVirtiofsSetup(sudo) + kataSandboxCgroupSetup(sudo) + kataGuestEmptyDirSetup(sudo) + kataNeedrestartSetup(sudo)
	if staticSandboxSizing {
		dropIns += kataStaticSandboxSetup(sudo)
	}
	if blockRootfs {
		dropIns += "apt_retry " + sudoE + "apt-get install -y thin-provisioning-tools\n" + kataBlockRootfsSetup(sudo)
	}
	return fmt.Sprintf(`# ---- Kata Containers %[3]s (runner fleets only) ----
# Fail loud if containerd predates the v3 config syntax the handler below is
# written in: registering it against a v2 config is silently ignored, and the
# node then reports Ready while every runtimeClassName=kata-qemu Pod hangs.
%[1]sgrep -q '^version = 3' /etc/containerd/config.toml || { echo "tuist: containerd config is not version 3; the kata-qemu handler would be ignored. Refusing to join a runner node that cannot run microVM Pods." >&2; exit 1; }
%[5]s
apt_retry %[2]sapt-get install -y zstd
# kata-go-static expands with a top-level opt/, so extracting at / lands the shim
# and its bundled qemu under /opt/kata/{bin,libexec,share}. Guarded on a version
# stamp so a re-run costs nothing: the repair loop re-runs this block on every
# retry against a box whose verification keeps failing, and an unguarded pull
# would drag ~1.3 GiB off GitHub each time. Stamping the version (rather than
# just testing for the shim) keeps a kataVersion bump reinstalling.
if [ "$(cat %[4]s 2>/dev/null)" != "%[3]s" ]; then
  curl -fsSL -o /tmp/kata.tar.zst "https://github.com/kata-containers/kata-containers/releases/download/%[3]s/kata-go-static-%[3]s-amd64.tar.zst"
  echo "%[7]s  /tmp/kata.tar.zst" | sha256sum -c -
  %[1]star --zstd -xf /tmp/kata.tar.zst -C /
  rm -f /tmp/kata.tar.zst
  printf '%%s' "%[3]s" | %[1]stee %[4]s > /dev/null
fi
# Idempotent: a re-bootstrap of an already-kata box must not append twice.
%[1]ssh -c 'grep -q "runtimes.kata-qemu" /etc/containerd/config.toml || cat >> /etc/containerd/config.toml' <<'TUIST_KATA_EOF'

[plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.kata-qemu]
runtime_type = "io.containerd.kata-qemu.v2"
runtime_path = "/opt/kata/bin/containerd-shim-kata-v2"
privileged_without_host_devices = true
pod_annotations = ["io.katacontainers.*"]
%[6]s[plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.kata-qemu.options]
ConfigPath = "/opt/kata/share/defaults/kata-containers/configuration-qemu.toml"
# SystemdCgroup is set on the handler itself to match kubelet's
# cgroupDriver: systemd, since the SystemdCgroup rewrite above only touches
# what the generated default emitted. It does not stop the shim from leaking
# cgroups at the root; sandbox_cgroup_only does (kataSandboxCgroupSetup).
SystemdCgroup = true
TUIST_KATA_EOF
`, sudo, sudoE, kataVersion, kataVersionStampPath, dropIns, kataHandlerSnapshotter(blockRootfs), kataStaticSHA256)
}

// kataNodeLabels are appended to the kubelet's --node-labels when the fleet runs
// kata, and are the same labels the repair loop patches onto a node that joined
// without them. `katacontainers.io/kata-runtime` is what the kata-qemu
// RuntimeClass selects on, so without it a runner Pod never schedules here;
// `tuist.dev/kata-runtime` mirrors the Hetzner workers so anything keying off our
// own label sees both fleets alike. Both sit outside the kubernetes.io/k8s.io
// namespaces the NodeRestriction admission plugin reserves, so a kubelet may
// self-apply them.
//
// An ordered slice, not a map: it renders into the kubelet unit, and a map's
// iteration order would churn that unit's content between reconciles.
var kataNodeLabels = []struct{ Key, Value string }{
	{KataRuntimeSelectorLabel, "true"},
	{"tuist.dev/kata-runtime", "true"},
}

// PodLevelResourceManagersLabel marks a Kata runner node that runs the
// pod-level resource managers and sizes VMs statically. Only there may a runner
// Pod carry a Pod-level budget: elsewhere Kata would size its VM from every
// container's copy of that budget.
const PodLevelResourceManagersLabel = "tuist.dev/pod-level-resource-managers"

func kataNodeLabelsArg(enabled, podLevelResourceManagers bool) string {
	if !enabled {
		return ""
	}
	var arg strings.Builder
	for _, label := range kataNodeLabels {
		arg.WriteString("," + label.Key + "=" + label.Value)
	}
	if podLevelResourceManagers {
		arg.WriteString("," + PodLevelResourceManagersLabel + "=true")
	}
	return arg.String()
}

// nopasswdSetup renders the one-time passwordless-sudo bootstrap: it uses the
// install-set sudo password once (via `sudo -S`) to drop a NOPASSWD sudoers file,
// so every later `sudo` in the script runs non-interactively even on a box whose
// install left the user on password sudo. `set +x` around it keeps the password
// out of the traced output the operator logs on a bootstrap failure; `set -e`
// still aborts the join if the password is wrong. Empty (a no-op) for the
// root/no-password case, which never sudo's.
func nopasswdSetup(bootstrapUser, sudoPassword string) string {
	if sudoPassword == "" || bootstrapUser == "" || bootstrapUser == "root" {
		return ""
	}
	path := fmt.Sprintf("/etc/sudoers.d/90-%s-nopasswd", bootstrapUser)
	inner := fmt.Sprintf(`printf "%%s\n" "%s ALL=(ALL) NOPASSWD:ALL" > %s && chmod 440 %s`, bootstrapUser, path, path)
	return fmt.Sprintf("set +x\necho %s | sudo -S sh -c %s\nset -x\n",
		shellSingleQuote(sudoPassword), shellSingleQuote(inner))
}

// taintArgFor renders the --register-with-taints argument (with a trailing
// space so it slots into the kubelet ExecStart line), or "" when there are no
// taints.
func taintArgFor(taints []corev1.Taint) string {
	registerTaints := formatTaints(taints)
	if registerTaints == "" {
		return ""
	}
	return "--register-with-taints=" + registerTaints + " "
}

// formatTaints renders []corev1.Taint as kubelet's --register-with-taints
// value: comma-separated key=value:Effect.
func formatTaints(taints []corev1.Taint) string {
	parts := make([]string, 0, len(taints))
	for _, t := range taints {
		parts = append(parts, fmt.Sprintf("%s=%s:%s", t.Key, t.Value, t.Effect))
	}
	return strings.Join(parts, ",")
}

func indent(s, prefix string) string {
	lines := strings.Split(strings.TrimRight(s, "\n"), "\n")
	for i, l := range lines {
		lines[i] = prefix + l
	}
	return strings.Join(lines, "\n")
}

func ensureTrailingNewline(s string) string {
	if strings.HasSuffix(s, "\n") {
		return s
	}
	return s + "\n"
}

// shellSingleQuote wraps s in single quotes so it survives as a literal shell
// argument (newlines included), escaping any embedded single quotes via the
// '\” idiom.
func shellSingleQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

// discoverClusterDNS reads the kube-dns Service ClusterIP from kube-system so
// the self-join can set the kubelet's clusterDNS. It is best-effort: if the
// Service can't be read (RBAC, not found, transient), it returns "" and logs,
// rather than failing the reconcile — an empty clusterDNS just leaves the
// kubelet on host DNS, same as before.
//
// It takes a client.Reader so callers can pass the uncached APIReader: the
// manager's cached client scopes its Services informer to the egress namespace
// (see main.go), so a cached Get of kube-system/kube-dns never resolves.
func discoverClusterDNS(ctx context.Context, r client.Reader) string {
	// Bound the read: the reconcile context has no deadline of its own, so a
	// slow/unreachable read here would block the controller's (single) worker
	// indefinitely and silently stall every subsequent reconcile. On timeout we
	// fall through to an unset clusterDNS, the same best-effort behaviour as any
	// other read failure.
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	svc := &corev1.Service{}
	if err := r.Get(ctx, types.NamespacedName{Namespace: "kube-system", Name: "kube-dns"}, svc); err != nil {
		log.FromContext(ctx).Info("could not resolve kube-dns ClusterIP; kubelet clusterDNS will be unset", "err", err.Error())
		return ""
	}
	return svc.Spec.ClusterIP
}
