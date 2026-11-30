package v1alpha1

import (
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

type KuraInstanceSpec struct {
	PlannedHandover *PlannedHandoverRequest `json:"plannedHandover,omitempty"`

	ServingMode      string                   `json:"servingMode,omitempty"`
	PrimaryPromotion *PrimaryPromotionRequest `json:"primaryPromotion,omitempty"`
	// ReplicaRecovery authorizes exactly one permanently lost, positively fenced replica.
	ReplicaRecovery *ReplicaRecoveryRequest `json:"replicaRecovery,omitempty"`

	// StableHost is rendered independently from its regional DNS advertisement.
	StableHost      string `json:"stableHost,omitempty"`
	StableAdvertise bool   `json:"stableAdvertise,omitempty"`
	StableAWSRegion string `json:"stableAWSRegion,omitempty"`
	AccountHandle   string `json:"accountHandle"`
	TenantID        string `json:"tenantID"`
	Region          string `json:"region"`
	Image           string `json:"image"`
	Replicas        *int32 `json:"replicas,omitempty"`
	PublicHost      string `json:"publicHost,omitempty"`
	// ClientHostAliases retain renamed client endpoints on the same backend.
	// They affect DNS, ingress and public TLS only, never workload or peer identity.
	ClientHostAliases []string `json:"clientHostAliases,omitempty"`
	// Deprecated: the value is ignored. gRPC co-hosts on PublicHost (see
	// reconcileGRPCIngress), and PublicHost alone enables the gRPC Ingress.
	// Retained for backward compatibility.
	// See https://github.com/tuist/tuist/issues/11390.
	GRPCPublicHost   string `json:"grpcPublicHost,omitempty"`
	IngressClassName string `json:"ingressClassName,omitempty"`

	// PublicHostNetwork marks a region whose customer gateway is a host-network
	// DaemonSet (bare-metal regions, which have no cloud LoadBalancer) rather
	// than an LB-fronted controller. When true the controller publishes the
	// account's PublicHost with a per-account DNSEndpoint targeting the box the
	// account's pods run on, so each account resolves to its own box across a
	// multi-box region (and the gateway stops feeding external-dns the ambiguous
	// all-nodes address). On an LB region (false) DNS is sourced from the gateway
	// Service/Ingress as before. This is the customer-plane analog of
	// MeshPeerHostNetwork. Private instances publish PrivateHost to the node PN
	// address through the same mechanism.
	PublicHostNetwork bool `json:"publicHostNetwork,omitempty"`

	PeerTLSSecretName string `json:"peerTLSSecretName,omitempty"`
	StorageClassName  string `json:"storageClassName,omitempty"`
	StorageSize       string `json:"storageSize,omitempty"`
	// DiskResource is what each replica requests for its claim so the scheduler
	// bin-packs it against node disk. Empty reserves ephemeral-storage, for
	// volumes on the node's /data; "tuist.dev/kura-disk" reserves the room the
	// kura-volumes driver advertises for a node's volume group.
	// +kubebuilder:validation:Enum="";tuist.dev/kura-disk
	DiskResource string            `json:"diskResource,omitempty"`
	NodeSelector map[string]string `json:"nodeSelector,omitempty"`
	// ReplicaSpreadTopologyKey is a node label whose values the instance's
	// replicas must not share: at most one replica per value, required rather
	// than preferred. Set for a region whose node selector spans sites (the
	// rack sites' runner cache, one storage node per site), so each site holds
	// one replica and a rollout or a dark site leaves the other serving. Empty
	// keeps the default co-location preference.
	ReplicaSpreadTopologyKey string `json:"replicaSpreadTopologyKey,omitempty"`
	// Tolerations let the runtime pod schedule onto tainted nodes. Preview
	// environments use this to colocate Kura on the generic preview pool
	// (which carries role=preview:NoSchedule) instead of pinning to a
	// dedicated Kura node pool, so the preview lifecycle does not depend on
	// Kura-specific capacity.
	Tolerations []corev1.Toleration `json:"tolerations,omitempty"`
	ExtraEnv    []corev1.EnvVar     `json:"extraEnv,omitempty"`

	// Private restricts client access to the cluster and ClientCIDRs. PrivateHost
	// opts into the shared regional gateway; otherwise no Ingress is created.
	Private bool `json:"private,omitempty"`
	// PrivateHost uses the same ingress/TLS/primary Service as PublicHost, with
	// DNS targeting the node's tuist.dev/pn-ipv4 address. Requires a host-network
	// ingress class and nonempty ClientCIDRs. PublicHost is ignored when private.
	PrivateHost string `json:"privateHost,omitempty"`

	// ExposeNodePort additionally publishes the co-hosted cache port
	// (HTTP + gRPC) through a NodePort Service (`<instance>-external`)
	// pinned to the primary pod with externalTrafficPolicy: Local.
	// This is the data plane for runner fleets that share an L2/L3
	// network with the instance's node pool but are NOT on the
	// cluster's pod network — the macOS Tart VMs reach the pool over
	// a cloud Private Network, where ClusterIP DNS doesn't resolve
	// and isn't routed. Traffic must enter on the node hosting the
	// pod; status.NodeAddress + status.NodePortCache describe that legacy URL.
	// Gateway regions retain this Service during migration to PrivateHost.
	ExposeNodePort bool `json:"exposeNodePort,omitempty"`

	// ClientCIDRs are source ranges allowed to reach the cache port in
	// addition to in-cluster namespaces. NodePort clients arrive with
	// their original source IP (externalTrafficPolicy: Local), which
	// no namespaceSelector matches — without an ipBlock rule the
	// instance NetworkPolicy drops them.
	ClientCIDRs []string `json:"clientCIDRs,omitempty"`

	// GatewayEntrances publish a private instance on other sites' gateways, so
	// a site whose own node for the account is missing or not serving can read
	// this one through its local gateway. Each entrance gets its own Ingresses
	// and DNS record and is observed on its own (status.gatewayEntrances); the
	// instance's PrivateHost and its readiness never depend on one.
	GatewayEntrances []GatewayEntrance `json:"gatewayEntrances,omitempty"`

	// PodAnnotations are merged into the pod template (controller-owned
	// annotations win). Used per region for traffic shaping, e.g.
	// `kubernetes.io/egress-bandwidth` on pools whose node NIC is
	// shared by many tenants.
	PodAnnotations map[string]string `json:"podAnnotations,omitempty"`

	// EgressGuaranteedMbps is the per-tenant egress floor, in Mbps, this
	// instance reserves on a shared bare-metal box. When set, the pod requests
	// it as the `tuist.dev/egress-mbps` extended resource (request == limit;
	// extended resources are integer and non-overcommittable), so the scheduler
	// bin-packs instances against the node's advertised egress budget (the CAPI
	// provider patches matching node capacity from the box's EgressBudgetMbps).
	// Pairs with the `kubernetes.io/egress-bandwidth` PodAnnotation, which is the
	// burst ceiling. Zero on cloud regions whose NIC isn't shared.
	EgressGuaranteedMbps int32 `json:"egressGuaranteedMbps,omitempty"`

	// MemoryFloorMib is the memory, in MiB, this instance reserves as its
	// `requests.memory`. It is the standing reservation the scheduler bin-packs
	// against node allocatable, and — once the kubelet runs with MemoryQoS — the
	// value it writes to the container's cgroup `memory.min`, making the floor
	// unreclaimable rather than advisory. Size it from the instance's idle
	// footprint, not its peak: over-reserving here is what exhausts a box's
	// schedulable memory. Zero falls back to defaultMemoryFloorMib.
	//
	// The CRD constrains this to 0 or >= 176 MiB. Kura fits its anon caches
	// inside the floor at startup and refuses a floor that cannot also hold its
	// process baseline and a minimum admission reserve, so a smaller value
	// crash-loops the pod instead of running it small.
	MemoryFloorMib int32 `json:"memoryFloorMib,omitempty"`

	// MemoryCeilingMib is the memory, in MiB, this instance may reach at peak.
	// It becomes `limits.memory`, which is the number that matters most to the
	// runtime: Kura derives every admission pool from its cgroup limit at
	// startup, so this sets how large a client burst the instance absorbs before
	// it sheds with 503. Those pools are semaphores rather than allocations, so
	// headroom here is only consumed under load.
	//
	// The ceiling is deliberately allowed to exceed the floor, which means the
	// ceilings on a shared box oversubscribe its memory. Floors are guaranteed
	// by the sum(requests) <= allocatable invariant; everything above a floor is
	// best-effort, arbitrated by kernel reclaim. MemoryCeilingBinPacked is what
	// bounds that oversubscription.
	//
	// Zero falls back to defaultMemoryCeilingMib. Values below the floor are
	// clamped up to it, since a limit under the request is rejected by the API.
	MemoryCeilingMib int32 `json:"memoryCeilingMib,omitempty"`

	// MemoryFloorMaxMib lets the controller raise the floor above
	// MemoryFloorMib, up to this value, when the instance's foreground
	// requests outgrow the admission pool Kura derives from the floor (see
	// memory_autosize.go). MemoryFloorMib becomes the minimum. A raised floor
	// raises the ceiling by four times as much, since the pool cannot exceed a
	// quarter of the ceiling. Zero, or a value not above the floor, keeps the
	// floor fixed at MemoryFloorMib.
	MemoryFloorMaxMib int32 `json:"memoryFloorMaxMib,omitempty"`

	// CPUCeilingMilli is the CPU, in millicores, this instance may reach at
	// peak. It becomes `limits.cpu`. There is no matching floor field because
	// `requests.cpu` is observed per instance rather than granted per plan
	// (see cpu_autosize.go), so this is the burst bound only.
	//
	// A request above it is clamped down to it, since a limit under the
	// request is rejected by the API. Zero sets no CPU limit at all, which is
	// what a region that sizes every instance alike wants.
	//
	// Deliberately not bin-packed. A CPU-ceiling extended resource would put
	// the burst bound back into the scheduler's arithmetic, which is the
	// over-reservation this sizing exists to remove.
	CPUCeilingMilli int32 `json:"cpuCeilingMilli,omitempty"`

	// MemoryCeilingBinPacked makes the pod additionally request its ceiling as
	// the `tuist.dev/memory-ceiling-mib` extended resource (request == limit;
	// extended resources are integer and non-overcommittable), so the scheduler
	// packs ceilings against a node budget the CAPI provider advertises as a
	// bounded multiple of allocatable. Without it the sum of ceilings on a box
	// is unbounded and a dense enough node hands the kernel more to reclaim than
	// it can, turning a burst into an OOM kill.
	//
	// It is separate from MemoryCeilingMib because a pod that requests an
	// extended resource its node does not advertise never schedules: only the
	// node pools the CAPI provider patches can turn this on, while every region
	// still wants a right-sized ceiling.
	MemoryCeilingBinPacked bool `json:"memoryCeilingBinPacked,omitempty"`

	// Mesh enables controller-managed cross-region peering for this
	// instance. The controller maintains a per-account CA
	// (`kura-<account>-peer-ca`) and signs a leaf for the instance whose
	// SANs cover the account peer Service, so every one of an account's
	// instances mutually authenticates while another account's leaf
	// (signed by a different CA) is rejected at the TLS layer. Each
	// account's pods then discover and replicate to each other directly
	// pod-to-pod through the account peer Service
	// (`KURA_DISCOVERY_DNS_NAME`, Local scope — no LB hairpin).
	// `PeerTLSSecretName` takes precedence when set (externally managed
	// peer TLS); Mesh is the in-cluster, controller-issued path.
	Mesh bool `json:"mesh,omitempty"`

	// MeshPublicPeerHost is the public hostname the account peer plane is
	// reachable at from outside the cluster, so a customer's self-hosted Kura
	// node can dial into the managed mesh over the internet and verify the
	// managed peers against the shared account CA. When set (Mesh mode) the host
	// is added to every managed instance's peer-cert SAN; how it is served
	// depends on the region: a TLS-passthrough LoadBalancer Service on cloud
	// regions, or (MeshPeerHostNetwork) a host-network SNI-passthrough demux on
	// the box NIC behind a failover IP on bare-metal regions. Either way the peer
	// connection is end-to-end mTLS — nothing terminates TLS. The reverse leg
	// (managed dialing the self-hosted nodes) is `MeshExternalPeers`.
	MeshPublicPeerHost string `json:"meshPublicPeerHost,omitempty"`

	// MeshExternalPeers are peer URLs of the account's self-hosted Kura
	// nodes, injected into every managed pod's `KURA_PEERS` so the managed
	// mesh dials them for replication (the managed->self-hosted leg of
	// two-way cross-mesh replication). The self-hosted->managed leg is
	// seeded server-side through the enrollment peer list. Requires Mesh.
	MeshExternalPeers []string `json:"meshExternalPeers,omitempty"`

	// MeshPublicPeerLoadBalancerAnnotations are provider-specific annotations
	// applied to the public peer LoadBalancer Service. They are infra/region
	// specific (e.g. the hcloud `location` and a `node-selector` restricting the
	// LB's targets to the account's node pool — without the latter the cloud
	// controller targets every node, including ones that can't route to the
	// account's pods), so the control plane supplies them.
	MeshPublicPeerLoadBalancerAnnotations map[string]string `json:"meshPublicPeerLoadBalancerAnnotations,omitempty"`

	// MeshPeerHostNetwork makes the public peer plane host-network instead of a
	// cloud LoadBalancer (bare-metal regions, which have no LB). The per-instance
	// peer Service becomes ClusterIP, a regional host-network SNI-passthrough
	// demux on :7443 (PeerDemuxReconciler) fronts it on the box NIC, and DNS is
	// published by a DNSEndpoint to MeshPeerFailoverIP instead of an LB
	// external-dns annotation.
	MeshPeerHostNetwork bool `json:"meshPeerHostNetwork,omitempty"`

	// MeshPeerFailoverIP is the region's stable public peer IP that the
	// host-network peer DNSEndpoint targets (the CAPI provider keeps it routed to
	// a healthy box of the region's pool). Only used when MeshPeerHostNetwork.
	MeshPeerFailoverIP string `json:"meshPeerFailoverIp,omitempty"`

	// NodeLocalNetwork marks an instance whose pods run on nodes with a pod
	// network the rest of the cluster cannot route to, such as rack nodes
	// with a bridge-only CNI. Their pods cannot reach cluster DNS, so they
	// resolve through Nameservers instead, and the controller reads their
	// /status/rollout through the API server's pod port-forward rather than
	// the pod IP.
	NodeLocalNetwork *NodeLocalNetwork `json:"nodeLocalNetwork,omitempty"`
}

// NodeLocalNetwork configures an instance whose pod network is local to its
// node.
type NodeLocalNetwork struct {
	// Nameservers the pods resolve through instead of cluster DNS.
	// +kubebuilder:validation:MinItems=1
	Nameservers []string `json:"nameservers"`
}

// KuraInstanceRolloutHealth aggregates the per-pod `/status/rollout` reports
// with explicit per-field semantics, because no single worst-of rule
// reproduces the standalone rollout gate:
//   - Ready and Serving are conjunctions across the expected pods, so a sick
//     or unsampled standby drags the aggregate down,
//   - RingConsistent is an explicit all-pods-agree flag over the ring-member
//     count. The runtime's `generation` is a process-local change counter
//     (each pod increments its own and resets on restart), so absolute
//     values are never comparable across pods; the ring size the pods have
//     converged on is,
//   - BackfillingPeers is a sum,
//   - FDTimeoutCount and PeerConnectionFailures are sums with per-pod reset
//     clamping, so a pod restart never makes the published counter go
//     backwards,
//   - MemoryPressureState is the maximum,
//   - SampledAt is the OLDEST per-pod sample, so a pod whose report is a
//     frozen snapshot reads as stale instead of silently passing.
type KuraInstanceRolloutHealth struct {
	Ready            bool  `json:"ready"`
	Serving          bool  `json:"serving"`
	RingConsistent   bool  `json:"ringConsistent"`
	BackfillingPeers int64 `json:"backfillingPeers"`
	// BackfillDegraded is true when any pod reports its initial backfill
	// cycle as degraded, and BackfillBudgetExhaustedPeers sums the peers
	// blocked by real failures. Backfill merely being in flight is expected
	// after a rollout restarts a pod, so these — not BackfillingPeers — are
	// what says catch-up is failing to progress.
	BackfillDegraded             bool         `json:"backfillDegraded"`
	BackfillBudgetExhaustedPeers int64        `json:"backfillBudgetExhaustedPeers"`
	FDTimeoutCount               int64        `json:"fdTimeoutCount"`
	PeerConnectionFailures       int64        `json:"peerConnectionFailures"`
	MemoryPressureState          int64        `json:"memoryPressureState"`
	SampledPods                  int32        `json:"sampledPods"`
	ExpectedPods                 int32        `json:"expectedPods"`
	SampledAt                    *metav1.Time `json:"sampledAt,omitempty"`
}

// KuraInstancePeerRole is one pod's replication role as the controller
// resolves it (kura/docs/replication-design.md §2.1). NodeURL is the pod's
// KURA_NODE_URL — the identity the runtime registers with the server — so
// the server can match roles to registered peers without translating names.
type KuraInstancePeerRole struct {
	NodeURL string `json:"nodeURL"`
	Gateway bool   `json:"gateway"`
	Primary bool   `json:"primary"`

	// Node is the box the pod is scheduled on, empty when it is not
	// scheduled or does not exist yet. On host-network regions the primary's
	// box is the one the account's customer DNS record targets and the only
	// one whose gateway serves it without a cross-box hop, so this is what
	// makes "is the record pointing at a box that can serve" a single read.
	//
	// An account's replicas can report different boxes. The pod affinity only
	// prefers co-location and the StatefulSet uses Parallel pod management, so
	// a region with more than one box can place them apart, and a cache PV is
	// a local-path directory with hard node affinity, so it then holds for the
	// life of those volumes. That is not a fault and is deliberately not
	// reconverged: see the placement note in AGENTS.md.
	Node string `json:"node,omitempty"`
}

// GatewayEntrance is one other site's way in to a private instance: its
// gateway serves Host, admits ClientCIDRs, and proxies to the instance's
// primary Service over the cluster network.
type GatewayEntrance struct {
	// Site is the rack site whose gateway serves the entrance. It names the
	// entrance's objects, so it is unique within an instance.
	// +kubebuilder:validation:Pattern=`^[a-z0-9]([a-z0-9-]*[a-z0-9])?$`
	Site string `json:"site"`
	// Host is the entrance's client hostname. It is served with the shared
	// wildcard certificate only: an entrance mints no certificate of its own.
	Host string `json:"host"`
	// IngressClassName is the site gateway's host-network ingress class.
	IngressClassName string `json:"ingressClassName"`
	// ClientCIDRs are the site's runner networks the gateway admits.
	ClientCIDRs []string `json:"clientCIDRs"`
	// NodeSelector picks the site's gateway nodes; DNS targets one of their
	// tuist.dev/pn-ipv4 addresses.
	NodeSelector map[string]string `json:"nodeSelector"`
	// RateLimitKBps bounds the send rate of each response through the
	// entrance, in kilobytes per second. Zero sets no limit.
	RateLimitKBps int32 `json:"rateLimitKBps,omitempty"`
	// ConnectionLimit bounds the concurrent connections one client address may
	// hold through the entrance. Zero sets no limit. ingress-nginx counts each
	// concurrent HTTP/2 request as a connection, so for gRPC and h2 clients it
	// bounds requests in flight, and the excess gets an HTML 503.
	ConnectionLimit int32 `json:"connectionLimit,omitempty"`
}

type GatewayEntranceStatus struct {
	Site               string       `json:"site"`
	URL                string       `json:"url,omitempty"`
	Reason             string       `json:"reason,omitempty"`
	Message            string       `json:"message,omitempty"`
	LastCheckedAt      *metav1.Time `json:"lastCheckedAt,omitempty"`
	ObservedGeneration int64        `json:"observedGeneration,omitempty"`
}

type KuraInstanceStatus struct {
	ReplicaRecovery *ReplicaRecoveryStatus `json:"replicaRecovery,omitempty"`

	StableEndpoint *StableEndpointStatus `json:"stableEndpoint,omitempty"`
	// PrivateURL is published only after the private gateway, DNS, certificate,
	// and primary have been observed ready for EndpointObservedGeneration.
	EndpointLastCheckedAt      *metav1.Time `json:"endpointLastCheckedAt,omitempty"`
	EndpointReason             string       `json:"endpointReason,omitempty"`
	EndpointMessage            string       `json:"endpointMessage,omitempty"`
	PrivateURL                 string       `json:"privateURL,omitempty"`
	EndpointObservedGeneration int64        `json:"endpointObservedGeneration,omitempty"`
	// GatewayEntrances report each spec entrance's observation, like
	// PrivateURL does for PrivateHost: URL is set only while the entrance's
	// gateway, certificate, DNS and the serving primary are ready.
	GatewayEntrances []GatewayEntranceStatus `json:"gatewayEntrances,omitempty"`
	Phase            string                  `json:"phase,omitempty"`
	PublicURL        string                  `json:"publicURL,omitempty"`
	GRPCPublicURL    string                  `json:"grpcPublicURL,omitempty"`
	ObservedImage    string                  `json:"observedImage,omitempty"`
	ReadyReplicas    int32                   `json:"readyReplicas,omitempty"`
	Message          string                  `json:"message,omitempty"`
	LastReconciledAt *metav1.Time            `json:"lastReconciledAt,omitempty"`

	// ImageHold names the operator procedure a requested image waits on
	// (FencedImagePin, FencedReplacement, RecoveryRolloutHold,
	// SpreadUnplaceable), empty when
	// the controller converges it alone. The rollout gate does not wait for
	// held instances.
	ImageHold string `json:"imageHold,omitempty"`

	// RolloutHealth is the aggregate of the per-pod `/status/rollout`
	// reports, published for the control plane's health-gated progressive
	// rollout. Absent until at least one reconcile has sampled the pods.
	RolloutHealth *KuraInstanceRolloutHealth `json:"rolloutHealth,omitempty"`

	// PeerRoles lists every pod of the StatefulSet with the roles the
	// controller resolved for it: Primary is the pod the public Services
	// route to, Gateway the pod that carries the region's cross-region
	// replication — the Ready, non-draining complement of the primary, or
	// the primary itself when there is none. The server reads it to publish
	// roles in the mesh peer list.
	PeerRoles []KuraInstancePeerRole `json:"peerRoles,omitempty"`

	// CPUAutosize carries the CPU observation behind requests.cpu. It is
	// status because nothing outside the controller sets it, and it has to
	// outlive a controller restart.
	CPUAutosize *KuraInstanceCPUAutosize `json:"cpuAutosize,omitempty"`

	// MemoryAutosize carries the floor-pool observation behind a floor
	// raised above spec.memoryFloorMib. Status for the same reasons as
	// CPUAutosize.
	MemoryAutosize *KuraInstanceMemoryAutosize `json:"memoryAutosize,omitempty"`

	// NodePort exposure (spec.exposeNodePort): the address clients
	// outside the pod network dial. NodeAddress is the
	// `tuist.dev/pn-ipv4` label of the node hosting the primary pod —
	// its Private-Network address, not a public one — and moves when
	// the pod reschedules. Empty until the Service has allocated
	// ports and the primary pod is placed on a labeled node.
	NodeAddress   string `json:"nodeAddress,omitempty"`
	NodePortCache int32  `json:"nodePortCache,omitempty"`
}

// StableEndpointStatus retains the routing identity until DNS withdrawal and
// the drain have completed, including when intent is removed or the CR deleted.
type StableEndpointStatus struct {
	Host               string `json:"host"`
	SetIdentifier      string `json:"setIdentifier"`
	AWSRegion          string `json:"awsRegion"`
	Target             string `json:"target,omitempty"`
	HealthCheckID      string `json:"healthCheckID,omitempty"`
	Ready              bool   `json:"ready"`
	ObservedGeneration int64  `json:"observedGeneration"`
	LastCheckedAt      string `json:"lastCheckedAt,omitempty"`
	WithdrawnAt        string `json:"withdrawnAt,omitempty"`
}

// KuraInstanceCPUAutosize retains the highest ten-minute mean CPU in each of a
// ring of fixed-length windows, oldest first, with BucketStartedAt the start
// of the last. A window that closed with no reading holds -1, which is not
// the same as a reading of zero. The peak is taken across the instance's pods
// rather than per pod: the pod template is shared, and primary selection can
// hand the role to either replica.
//
// ScheduleCapMilli bounds the template request at what the scheduler has
// shown it will admit, and expires so a box that has since freed up is
// retried.
type KuraInstanceCPUAutosize struct {
	// SamplesMilli contains up to ten consecutive minute observations of the
	// busiest replica. Missing minutes restart this short window. SampledAt
	// also distinguishes sustained history from legacy instantaneous peaks.
	// +kubebuilder:validation:MaxItems=10
	SamplesMilli     []int32      `json:"samplesMilli,omitempty"`
	SampledAt        *metav1.Time `json:"sampledAt,omitempty"`
	RequestMilli     int32        `json:"requestMilli,omitempty"`
	PeakMilli        int32        `json:"peakMilli,omitempty"`
	BucketStartedAt  *metav1.Time `json:"bucketStartedAt,omitempty"`
	BucketPeaksMilli []int32      `json:"bucketPeaksMilli,omitempty"`
	ScheduleCapMilli int32        `json:"scheduleCapMilli,omitempty"`
	ScheduleCapSetAt *metav1.Time `json:"scheduleCapSetAt,omitempty"`
}

// KuraInstanceMemoryAutosize retains, for each of a ring of fixed-length
// windows (oldest first, BucketStartedAt the start of the last), the largest
// floor any replica's admission pool demand asked for. A window that closed
// with no reading holds -1. FloorMib is the floor the ring justifies, before
// the spec's bounds and ScheduleCapMib apply.
//
// BucketWantedMib and BucketTimeouts accumulate the current window: its
// largest requested floor counts only once the window has shed enough
// requests. PodTimeouts holds each pod's last admission-timeout counter, so
// the window's count survives a controller restart.
//
// ScheduleCapMib bounds the floor at what the scheduler has shown it will
// admit, and expires so a box that has since freed up is retried.
type KuraInstanceMemoryAutosize struct {
	FloorMib        int32        `json:"floorMib,omitempty"`
	BucketStartedAt *metav1.Time `json:"bucketStartedAt,omitempty"`
	// +kubebuilder:validation:MaxItems=28
	BucketFloorsMib  []int32                        `json:"bucketFloorsMib,omitempty"`
	BucketWantedMib  int32                          `json:"bucketWantedMib,omitempty"`
	BucketTimeouts   int64                          `json:"bucketTimeouts,omitempty"`
	PodTimeouts      []KuraInstanceMemoryPodCounter `json:"podTimeouts,omitempty"`
	ScheduleCapMib   int32                          `json:"scheduleCapMib,omitempty"`
	ScheduleCapSetAt *metav1.Time                   `json:"scheduleCapSetAt,omitempty"`
}

// KuraInstanceMemoryPodCounter is a pod's last observed
// floor_pool_admission_timeouts_total.
type KuraInstanceMemoryPodCounter struct {
	Pod      string `json:"pod"`
	Timeouts int64  `json:"timeouts"`
}

// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:resource:path=kurainstances,scope=Namespaced,shortName=kura
// +kubebuilder:printcolumn:name="Phase",type=string,JSONPath=".status.phase"
// +kubebuilder:printcolumn:name="Host",type=string,JSONPath=".spec.publicHost"
// +kubebuilder:printcolumn:name="Ready",type=integer,JSONPath=".status.readyReplicas"
// +kubebuilder:printcolumn:name="Age",type="date",JSONPath=".metadata.creationTimestamp"
type KuraInstance struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   KuraInstanceSpec   `json:"spec,omitempty"`
	Status KuraInstanceStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true
type KuraInstanceList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []KuraInstance `json:"items"`
}

func init() {
	SchemeBuilder.Register(&KuraInstance{}, &KuraInstanceList{})
}

// ReplicaRecoveryRequest is an operator declaration, never inferred from NodeReady
// or a missing Node. FenceEvidence must identify a verified power/storage fence.
// The old host must remain fenced until its obsolete pod is removed locally.
type ReplicaRecoveryRequest struct {
	ID            string `json:"id"`
	PodName       string `json:"podName"`
	PodUID        string `json:"podUID"`
	PVCUID        string `json:"pvcUID"`
	PVUID         string `json:"pvUID"`
	HostName      string `json:"hostName"`
	FenceEvidence string `json:"fenceEvidence"`
}

type ReplicaRecoveryStatus struct {
	// TargetPodUID records the exact original or unscheduled replacement pod to delete.
	TargetPodUID      string                 `json:"targetPodUID,omitempty"`
	SourceIncarnation string                 `json:"sourceIncarnation"`
	Request           ReplicaRecoveryRequest `json:"request"`
	Phase             string                 `json:"phase"`
	SourcePod         string                 `json:"sourcePod"`
	SourceUID         string                 `json:"sourceUID"`
	PVCName           string                 `json:"pvcName"`
	PVName            string                 `json:"pvName"`
	StartedAt         string                 `json:"startedAt"`
	VerifiedAt        string                 `json:"verifiedAt,omitempty"`
	Message           string                 `json:"message,omitempty"`
}

// PrimaryPromotionRequest records positive external fencing of an exact old
// holder. A timeout, Node deletion or a Service change is not fencing evidence.
type PrimaryPromotionRequest struct {
	PreviousEpoch       uint64 `json:"previousEpoch"`
	PreviousPodUID      string `json:"previousPodUID"`
	PreviousIncarnation string `json:"previousIncarnation"`
	PreviousHost        string `json:"previousHost"`
	FenceEvidence       string `json:"fenceEvidence"`
	PodName             string `json:"podName"`
	PodUID              string `json:"podUID"`
	Incarnation         string `json:"incarnation"`
}

type PlannedHandoverRequest struct {
	ID          string `json:"id"`
	PodName     string `json:"podName"`
	PodUID      string `json:"podUID"`
	Incarnation string `json:"incarnation"`
}
