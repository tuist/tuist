package controllers

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"hash/fnv"
	"math/big"
	"net"
	"net/http"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	discoveryv1 "k8s.io/api/discovery/v1"
	networkingv1 "k8s.io/api/networking/v1"
	policyv1 "k8s.io/api/policy/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	k8slabels "k8s.io/apimachinery/pkg/labels"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/apimachinery/pkg/util/intstr"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/builder"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/controller"
	"sigs.k8s.io/controller-runtime/pkg/controller/controllerutil"
	"sigs.k8s.io/controller-runtime/pkg/event"
	"sigs.k8s.io/controller-runtime/pkg/handler"
	"sigs.k8s.io/controller-runtime/pkg/log"
	"sigs.k8s.io/controller-runtime/pkg/predicate"
	"sigs.k8s.io/controller-runtime/pkg/reconcile"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
)

const (
	KuraInstanceFinalizer = "kurainstances.kura.tuist.dev/finalizer"

	// httpPort is the single cache port: Kura co-hosts the HTTP cache API
	// and REAPI gRPC (h2c) on one listener (KURA_PORT).
	httpPort int32 = 4000
	// gatewayGRPCPort serves only REAPI gRPC (KURA_GATEWAY_GRPC_PORT). The
	// regional ingress routes gRPC here; direct clients keep httpPort.
	gatewayGRPCPort int32 = 4001
	peerPort        int32 = 7443

	// drainCompletionTimeoutMs and preStopDelaySeconds together set how
	// long a Kura pod is given to bleed connections off before SIGTERM.
	// preStop sends SIGUSR1 to start the runtime drain and then sleeps
	// for preStopDelaySeconds so endpoint propagation removes the pod
	// from the Service before it stops accepting new work.
	drainCompletionTimeoutMs int64 = 240_000
	preStopDelaySeconds      int64 = 20
	terminationGraceExtra    int64 = 15
	// teardownTerminationGraceSeconds stops the pods of a deleted instance.
	// Every path that deletes a KuraInstance has already moved its traffic
	// away and deletes its data with it, so there is nothing to drain, and an
	// instance recreated under the same name waits for the old claims.
	teardownTerminationGraceSeconds int64 = 5
	// A liveness failure means the serving process is already unable to make
	// progress. It must not inherit the rollout drain budget: Kubernetes runs
	// preStop for liveness restarts too, so this gives the hook time to remove
	// the endpoint while bounding an otherwise unbounded cache outage.
	livenessTerminationGraceSeconds int64 = 30
	// The bootstrap /up listener starts before store recovery. This budget
	// covers reaching that listener; recovery itself is supervised by the
	// runtime's progress watchdog while readiness stays false. Keep this
	// aligned with kura/ops/helm/kura/templates/statefulset.yaml.
	startupBudgetSeconds int32 = 300
	// readinessFailureBudgetSeconds is how long /ready may keep failing before
	// a serving pod leaves its Service. The public Service pins one pod, so
	// this is also how long a briefly slow /ready is tolerated before the
	// account has no endpoint at all.
	readinessFailureBudgetSeconds int32 = 30
	fastProbePeriodSeconds        int32 = 1
	legacyProbePeriodSeconds      int32 = 10

	// podNameLabel is the per-pod label the StatefulSet controller stamps
	// on every pod (<statefulset>-<ordinal>). The public backend Service
	// selects a single pod through it so steady-state cache traffic for a
	// region lands on one node, giving read-after-write consistency
	// without fanning the read path across the eventually-consistent mesh.
	podNameLabel = "statefulset.kubernetes.io/pod-name"

	// minPrimaryPodAge gives a restarted pod time to bootstrap from peers
	// before the public Services can route cache reads to it.
	minPrimaryPodAge = 10 * time.Minute

	sharedSecretsName                           = "kura-shared-secrets"
	overridesConfigMapName                      = "kura-overrides"
	overridesHashAnnotation                     = "kura.tuist.dev/overrides-hash"
	otlpTracesEndpointEnvVar                    = "KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT"
	environmentEnvVar                           = "KURA_OTEL_DEPLOYMENT_ENVIRONMENT"
	snapshotCacheMaxBytesEnvVar                 = "KURA_SNAPSHOT_CACHE_MAX_BYTES"
	manifestCacheMaxBytesEnvVar                 = "KURA_MANIFEST_CACHE_MAX_BYTES"
	metadataStoreReadCacheBytesEnvVar           = "KURA_METADATA_STORE_READ_CACHE_BYTES"
	sharedSecretsRVAnnotation                   = "kura.tuist.dev/shared-secrets-resource-version"
	externalDNSHostnameAnnotation               = "external-dns.alpha.kubernetes.io/hostname"
	legacyPeerHostAnnotation                    = "kura.tuist.dev/legacy-peer-host"
	legacyPeerMigrationAnnotation               = "kura.tuist.dev/legacy-peer-migration-phase"
	legacyPeerOldAddressesAnnotation            = "kura.tuist.dev/legacy-peer-old-addresses"
	legacyPeerTargetAddressesAnnotation         = "kura.tuist.dev/legacy-peer-target-addresses"
	legacyPeerRetireAfterAnnotation             = "kura.tuist.dev/legacy-peer-retire-after"
	legacyPeerFallbackRepublishAnnotation       = "kura.tuist.dev/legacy-peer-fallback-republish-requested-at"
	legacyPeerFallbackObservedAnnotation        = "kura.tuist.dev/legacy-peer-fallback-observed-at"
	unreadyPodsReplacedForImageAnnotation       = "kura.tuist.dev/unready-pods-replaced-for-image"
	legacyPeerPhaseRepairing                    = "repairing-fallback"
	legacyPeerPhaseCutoverRequested             = "cutover-requested"
	legacyPeerPhaseDraining                     = "draining"
	peerDNSRecordTTLSeconds               int64 = 300
	legacyPeerRetirementDelay                   = 2 * time.Duration(peerDNSRecordTTLSeconds) * time.Second
	hetznerNodeSelectorAnnotation               = "load-balancer.hetzner.cloud/node-selector"

	peerTLSVolumeName = "peer-tls"
	peerTLSMountPath  = "/etc/kura/peer-tls"
	peerTLSCAFile     = "ca.pem"
	peerTLSCertFile   = "tls.crt"
	peerTLSKeyFile    = "tls.key"
	peerCACertFile    = "ca.pem"
	peerCAKeyFile     = "ca-key.pem"
)

type KuraInstanceReconciler struct {
	client.Client
	// APIReader reads straight from the apiserver, bypassing the informer
	// cache. The egress classid allocation scan must see every claim already
	// written — a cached List can lag a just-completed Update and hand two
	// accounts the same minor.
	APIReader   client.Reader
	StableDNS   StableDNSProvider
	StableProbe StableHostProber
	StableDrain time.Duration
	stableDNSMu sync.Mutex
	Scheme      *runtime.Scheme

	// egressClassMu serializes egress classid allocation across concurrent
	// reconciles; see reconcileEgressClassID.
	egressClassMu sync.Mutex

	// SecretRestartBudget caps how many instances a kura-shared-secrets change
	// may restart at once; see paceSecretRestart. Zero paces nothing.
	SecretRestartBudget int
	restartBudgetMu     sync.Mutex
	restartAdmitted     map[string]restartAdmission

	// GRPCClusterIssuer, when non-empty, is the ClusterIssuer backing the
	// per-instance public-host Certificate. It only applies to instances the
	// shared wildcard in PublicTLSSecretName does not cover. The name is
	// historical; there is no longer a separate gRPC certificate.
	GRPCClusterIssuer string

	// PublicTLSSecretName is the shared wildcard TLS Secret, in the watched
	// namespace, that every public Ingress terminates on. While it holds a
	// certificate no per-instance Certificate is requested, so onboarding an
	// account issues nothing against the ACME per-registered-domain limit.
	PublicTLSSecretName string

	OTLPTracesEndpoint string
	Environment        string
	PrivateReplication bool
	// EgressAwarePrimary ends a primary handoff rollout on the pod whose box
	// has the most egress headroom (primary_placement.go).
	EgressAwarePrimary bool
	// ManagedCredentials gives each pod a tenant-bound control-plane
	// credential and no reference to kura-shared-secrets (managed_credential.go).
	// Off until every server replica, rollback targets included, verifies them.
	ManagedCredentials bool
	// EgressTreeNodePools are the node pools infra/egress-tree-agent shapes.
	// Pods scheduled there drop the Cilium egress-bandwidth annotation; see
	// configurePodEgressBandwidth.
	EgressTreeNodePools []string
	// SchedulerName is the scheduler Kura pods ask for; empty is the default
	// scheduler. See templateSchedulerName for when a template adopts it.
	SchedulerName       string
	RuntimeStatusClient RuntimeStatusClient
	// NodeLocalRuntimeStatusClient samples the pods of instances with
	// spec.nodeLocalNetwork, whose pod IPs the controller cannot reach.
	NodeLocalRuntimeStatusClient RuntimeStatusClient
	PeerDNSResolver              PeerDNSResolver
	PeerPathProber               PeerPathProber
	PublicConnectionRetirer      PublicConnectionRetirer

	// MetricsClient sources the readings behind requests.cpu. Nil leaves
	// every instance on the cold-start constant.
	MetricsClient                    PodMetricsClient
	ConnectivityDiagnosticsInstances []string
	ConnectivityDiagnosticsExpiresAt time.Time
	ConnectivityDiagnosticsPrepare   bool
	// PeerDialPolicy is the KURA_PEER_DIAL_POLICY ("", audit or enforce)
	// managed pods adopt on their next image change (TUIST-X8-06).
	PeerDialPolicy string
	// ServerCAConfigMap names the ConfigMap (key ca.crt) with the server's
	// internal CA. Instances whose control-plane URL is https in the cluster
	// mount it; empty leaves every instance on its system roots.
	ServerCAConfigMap string
	gatewayCacheMu    sync.Mutex
	gatewayCache      map[string]gatewaySnapshot
	clientDNSCache    map[string]clientDNSObservation

	// podSamples holds the last-known /status/rollout report per pod, keyed
	// by instance. It exists for the rollout-health aggregate: a pod that
	// temporarily stops answering keeps contributing its last report (with
	// its old timestamp, so staleness is visible), and the monotone counters
	// survive pod restarts through reset clamping. In-memory only — a
	// controller restart starts the accumulation over, which the consumer
	// tolerates by treating counter decreases as no growth.
	podSamplesMu sync.Mutex
	podSamples   map[types.NamespacedName]map[string]*podRuntimeSample

	// heldRebuilds is the reason each held data volume rebuild was last
	// reported with, keyed by instance and claim, so a hold that lasts as long
	// as a region has one host is logged when it starts or changes rather
	// than on every reconcile. In-memory only: a restart reports it once more.
	heldRebuildsMu sync.Mutex
	heldRebuilds   map[types.NamespacedName]map[string]string
	// stalledMoves names, per instance, the reason its storage work is held
	// whenever every pending volume replacement is held, so the resize path
	// makes no progress and the requested image waits on a node that can take
	// the move (publishResizeStatus).
	stalledMoves map[types.NamespacedName]string

	// landingLeases holds the one replica move in flight per pool; see
	// landing_lease.go.
	landingLeasesMu sync.Mutex
	landingLeases   map[string]landingLease
}

type RuntimeStatusClient interface {
	Status(ctx context.Context, pod corev1.Pod) (runtimeStatus, error)
}

type PeerDNSResolver interface {
	LookupHost(ctx context.Context, host string) ([]string, error)
}

type PeerPathProber interface {
	Probe(ctx context.Context, address string, serverName string, tlsData map[string][]byte) error
}

type netPeerDNSResolver struct{}

func (netPeerDNSResolver) LookupHost(ctx context.Context, host string) ([]string, error) {
	return net.DefaultResolver.LookupHost(ctx, host)
}

type tlsPeerPathProber struct{}

func (tlsPeerPathProber) Probe(ctx context.Context, address string, serverName string, tlsData map[string][]byte) error {
	certificate, err := tls.X509KeyPair(tlsData[peerTLSCertFile], tlsData[peerTLSKeyFile])
	if err != nil {
		return fmt.Errorf("loading peer client certificate: %w", err)
	}
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(tlsData[peerTLSCAFile]) {
		return fmt.Errorf("loading peer certificate authority")
	}
	dialer := &tls.Dialer{
		NetDialer: &net.Dialer{Timeout: 5 * time.Second},
		Config: &tls.Config{
			Certificates: []tls.Certificate{certificate},
			RootCAs:      roots,
			ServerName:   serverName,
			MinVersion:   tls.VersionTLS12,
		},
	}
	connection, err := dialer.DialContext(ctx, "tcp", net.JoinHostPort(address, strconv.Itoa(int(peerPort))))
	if err != nil {
		return err
	}
	return connection.Close()
}

type runtimeStatus struct {
	ConnectionIncarnation string `json:"connection_incarnation"`
	// DemotedConnectionRetirement reports a release that serves
	// /_internal/connections/retire-demoted.
	DemotedConnectionRetirement bool `json:"demoted_connection_retirement"`
	invalidObservation          bool
	Ready                       bool   `json:"ready"`
	State                       string `json:"state"`
	RingMembers                 int    `json:"ring_members"`
	RingFingerprint             string `json:"ring_fingerprint"`
	WriterLockOwned             bool   `json:"writer_lock_owned"`
	Generation                  uint64 `json:"generation"`
	BackfillingPeers            int64  `json:"backfill_backfilling_peers"`
	MemoryPressureState         int64  `json:"memory_pressure_state"`
	FDTimeoutCount              uint64 `json:"fd_timeout_count"`
	PeerConnectionFailureCount  uint64 `json:"peer_connection_failure_count"`
	// BackfillInitialCycle reports whether a pod's initial peer catch-up has
	// settled. Primary selection deliberately does NOT consume it (see
	// primaryPodHealth): a rolling deploy has to promote a caught-up standby
	// immediately to stay gapless, and readiness plus ring membership is the
	// right gate there. Node evacuation does consume it, because moving a
	// replica destroys the peer the next one would refill from, so "ready" is
	// not enough to justify the next move.
	BackfillInitialCycle string `json:"backfill_initial_cycle"`
	// BackfillBudgetExhaustedRealPeers counts peers whose backfill passes are
	// blocked by real failures, as opposed to the benign capability variant.
	// With the cycle mode it says backfill is in TROUBLE rather than merely
	// in flight, which is what the rollout gate needs: a rollout restarts
	// every pod, so backfill running afterwards is expected work.
	BackfillBudgetExhaustedRealPeers int64 `json:"backfill_budget_exhausted_real_peers"`
	// GatewayGRPCPort is the gRPC-only listener the process has bound, zero
	// when it has none. It is the evidence the gRPC Ingress switches on.
	GatewayGRPCPort int32 `json:"gateway_grpc_port"`
	// The floor-derived admission pool and the peak foreground demand on it
	// over the last one to two minutes, which memory autosizing learns the
	// floor from. Nil from a release that predates them: no reading, never
	// a reading of zero.
	FloorPoolCapacityBytes          *uint64 `json:"floor_pool_capacity_bytes"`
	FloorPoolRecentPeakDemandBytes  *uint64 `json:"floor_pool_recent_peak_demand_bytes"`
	FloorPoolAdmissionTimeoutsTotal *uint64 `json:"floor_pool_admission_timeouts_total"`
}

// podRuntimeSample is one pod's last observed /status/rollout report plus
// the reset-clamped counter accumulation. clampedFDTimeouts/clampedPeerFailures
// are the values published upward: base + the pod's current reading, where
// the base absorbs everything a previous incarnation of the pod's counter
// had reached before a restart reset it.
type podRuntimeSample struct {
	status    runtimeStatus
	sampledAt time.Time
	// podUID is the pod incarnation the status came from. A recreated pod
	// keeps its name, so the UID is what tells a stale report from a current one.
	podUID types.UID

	fdTimeoutBase   uint64
	peerFailureBase uint64
}

func (s *podRuntimeSample) observe(status runtimeStatus, now time.Time) {
	if status.FDTimeoutCount < s.status.FDTimeoutCount {
		s.fdTimeoutBase += s.status.FDTimeoutCount
	}
	if status.PeerConnectionFailureCount < s.status.PeerConnectionFailureCount {
		s.peerFailureBase += s.status.PeerConnectionFailureCount
	}
	s.status = status
	s.sampledAt = now
}

func (s *podRuntimeSample) clampedFDTimeouts() uint64 {
	return s.fdTimeoutBase + s.status.FDTimeoutCount
}

func (s *podRuntimeSample) clampedPeerFailures() uint64 {
	return s.peerFailureBase + s.status.PeerConnectionFailureCount
}

type httpRuntimeStatusClient struct {
	client *http.Client
}

func certificateGVK() schema.GroupVersionKind {
	return schema.GroupVersionKind{Group: "cert-manager.io", Version: "v1", Kind: "Certificate"}
}

func grpcTLSSecretName(instance *kurav1alpha1.KuraInstance) string {
	return instance.Name + "-grpc-tls"
}

func publicTLSSecretName(instance *kurav1alpha1.KuraInstance) string {
	return instance.Name + "-public-tls"
}

// sharedPublicTLSCovers gates the switch onto the shared wildcard. An Ingress
// pointed at a Secret without a leaf, or at one whose leaf does not span the
// host, makes ingress-nginx serve its self-signed default. Coverage is checked
// rather than presence because an ACME wildcard matches exactly one label.
//
// A private gateway is asked the same question about its own hostname. Minting
// a certificate per instance spends the ACME per-registered-domain allowance,
// which is shared across everything under tuist.dev and is what stranded six
// instances for a day when eleven were ordered at once; a host the wildcard
// already spans needs no certificate of its own. A private host the wildcard
// does not span still gets one, which is the only way to serve a hostname
// outside the zone.
func (r *KuraInstanceReconciler) sharedPublicTLSCovers(ctx context.Context, instance *kurav1alpha1.KuraInstance) bool {
	hosts := clientHosts(instance)
	if len(hosts) == 0 {
		return false
	}
	for _, host := range hosts {
		if !r.sharedTLSCoversHost(ctx, instance, host) {
			return false
		}
	}
	return true
}

func (r *KuraInstanceReconciler) sharedTLSCoversHost(ctx context.Context, instance *kurav1alpha1.KuraInstance, host string) bool {
	if r.PublicTLSSecretName == "" || host == "" {
		return false
	}
	secret := &corev1.Secret{}
	if err := r.Get(ctx, types.NamespacedName{Name: r.PublicTLSSecretName, Namespace: instance.Namespace}, secret); err != nil {
		return false
	}
	block, _ := pem.Decode(secret.Data[corev1.TLSCertKey])
	if block == nil {
		return false
	}
	leaf, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		return false
	}
	return leaf.VerifyHostname(host) == nil && time.Now().Before(leaf.NotAfter) && time.Now().After(leaf.NotBefore)
}

func (r *KuraInstanceReconciler) sharedTLSCoversAllHosts(ctx context.Context, instance *kurav1alpha1.KuraInstance) bool {
	for _, host := range stableClientHosts(instance) {
		if !r.sharedTLSCoversHost(ctx, instance, host) {
			return false
		}
	}
	return true
}

func (r *KuraInstanceReconciler) publicIngressTLSSecretName(ctx context.Context, instance *kurav1alpha1.KuraInstance) string {
	if r.sharedPublicTLSCovers(ctx, instance) {
		return r.PublicTLSSecretName
	}
	return publicTLSSecretName(instance)
}

func peerTLSSecretName(instance *kurav1alpha1.KuraInstance) string {
	if instance.Spec.PeerTLSSecretName != "" {
		return instance.Spec.PeerTLSSecretName
	}
	return instance.Name + "-peer-tls"
}

func grpcServiceName(instance *kurav1alpha1.KuraInstance) string {
	return instance.Name + "-grpc"
}

func peerServiceName(instance *kurav1alpha1.KuraInstance) string {
	return instance.Name + "-peer"
}

func externalServiceName(instance *kurav1alpha1.KuraInstance) string {
	return instance.Name + "-external"
}

func crossRegionRuntimeEnabled(instance *kurav1alpha1.KuraInstance) bool {
	return instance.Spec.Mesh || instance.Spec.PeerTLSSecretName != ""
}

// meshManagedPeerTLS is true when the controller owns peer TLS for this
// instance: Mesh is on and no external secret was supplied. In that mode
// the controller maintains the per-account CA and signs the instance leaf.
func meshManagedPeerTLS(instance *kurav1alpha1.KuraInstance) bool {
	return instance.Spec.Mesh && instance.Spec.PeerTLSSecretName == ""
}

func accountPeerCASecretName(instance *kurav1alpha1.KuraInstance) string {
	name := "kura-" + instance.Spec.AccountHandle + "-peer-ca"
	if len(name) <= 63 {
		return name
	}

	hash := fnv.New32a()
	_, _ = hash.Write([]byte(instance.Spec.AccountHandle))
	suffix := fmt.Sprintf("-%x", hash.Sum32())
	return strings.TrimRight(name[:63-len(suffix)], "-") + suffix
}

func terminationGracePeriodSeconds() int64 {
	return preStopDelaySeconds + drainCompletionTimeoutMs/1000 + terminationGraceExtra
}

// +kubebuilder:rbac:groups=kura.tuist.dev,resources=kurainstances,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups=kura.tuist.dev,resources=kurainstances/status,verbs=get;update;patch
// +kubebuilder:rbac:groups=kura.tuist.dev,resources=kurainstances/finalizers,verbs=update
// +kubebuilder:rbac:groups=apps,resources=statefulsets,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups="",resources=services;configmaps,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups="",resources=secrets,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups="",resources=pods,verbs=get;list;watch;delete;patch
// +kubebuilder:rbac:groups="",resources=pods/resize,verbs=patch
// +kubebuilder:rbac:groups=apps,resources=controllerrevisions,verbs=get
// +kubebuilder:rbac:groups="",resources=pods/portforward,verbs=create
// +kubebuilder:rbac:groups=discovery.k8s.io,resources=endpointslices,verbs=get;list;watch
// +kubebuilder:rbac:groups="",resources=endpoints,verbs=get;list;watch
// +kubebuilder:rbac:groups="",resources=nodes,verbs=get;list;watch
// +kubebuilder:rbac:groups=metrics.k8s.io,resources=pods,verbs=get;list
// +kubebuilder:rbac:groups="",resources=persistentvolumeclaims,verbs=get;list;watch;update;patch;delete
// +kubebuilder:rbac:groups="",resources=persistentvolumes,verbs=get;list;watch;update;patch
// +kubebuilder:rbac:groups=networking.k8s.io,resources=ingresses;networkpolicies,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups=policy,resources=poddisruptionbudgets,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups=cert-manager.io,resources=certificates,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups=externaldns.k8s.io,resources=dnsendpoints,verbs=get;list;watch;create;update;patch;delete

func (r *KuraInstanceReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	logger := log.FromContext(ctx).WithValues("kurainstance", req.NamespacedName)
	ctx, timings := withReconcileTimings(ctx)

	instance := &kurav1alpha1.KuraInstance{}
	if err := r.Get(ctx, req.NamespacedName, instance); err != nil {
		if apierrors.IsNotFound(err) {
			return ctrl.Result{}, nil
		}
		return ctrl.Result{}, err
	}

	if !instance.DeletionTimestamp.IsZero() {
		done, err := r.withdrawStableEndpoint(ctx, instance)
		if err != nil {
			return ctrl.Result{}, err
		}
		if !done {
			return ctrl.Result{RequeueAfter: 10 * time.Second}, nil
		}
		// The pre-instance public peer Service has no owner reference. Remove it
		// with the last matching account/region instance so its load balancer and
		// public record cannot outlive the cache. A surviving move sibling keeps
		// the fallback and finishes the migration from its normal reconcile path.
		if err := r.cleanupLegacyAccountPublicPeerService(ctx, instance); err != nil {
			return ctrl.Result{}, err
		}
		if err := r.cleanupAccountPeerService(ctx, instance); err != nil {
			return ctrl.Result{}, err
		}
		// The StatefulSet's Delete retention policy drops the data PVCs when the
		// StatefulSet is garbage-collected with the instance, but the default
		// hcloud-volumes StorageClass retains the underlying Hetzner volume. Flip
		// the bound PVs to Delete first so the CSI driver reaps the block storage
		// instead of stranding it. Must run before the finalizer is removed, while
		// the PVCs still exist to resolve their PVs.
		if err := r.reclaimDataVolumes(ctx, instance); err != nil {
			return ctrl.Result{}, err
		}
		if err := r.releaseWorkload(ctx, instance); err != nil {
			return ctrl.Result{}, err
		}
		r.forgetPodSamples(instance)
		r.reportHeldRebuilds(ctx, instance, nil)
		controllerutil.RemoveFinalizer(instance, KuraInstanceFinalizer)
		return ctrl.Result{}, r.Update(ctx, instance)
	}

	if !controllerutil.ContainsFinalizer(instance, KuraInstanceFinalizer) {
		controllerutil.AddFinalizer(instance, KuraInstanceFinalizer)
		if err := r.Update(ctx, instance); err != nil {
			return ctrl.Result{}, err
		}
	}

	if instance.Status.StableEndpoint != nil && !stableAdvertising(instance) {
		done, err := r.withdrawStableEndpoint(ctx, instance)
		if err != nil {
			logger.Error(err, "withdraw stable DNS advertisement")
		}
		if !done && (instance.Spec.Private || instance.Spec.PublicHost == "") {
			return ctrl.Result{RequeueAfter: 10 * time.Second}, err
		}
	}

	// Roles, and the Services that carry them, resolve BEFORE the storage
	// lifecycle below. Both storage paths rebuild a volume by deleting a pod and
	// then short-circuiting the rest of the reconcile until the replacement is
	// serving again — one ordinal per pass, a full cold bootstrap each — so
	// whatever is left underneath them is frozen for the length of the rebuild.
	// A Service pinned to one pod is only correct while it keeps naming a live
	// one, and the pod a rebuild takes down is exactly the one a frozen pin
	// still names. That is tolerable for a pin that recovers on the next pass
	// and not for one that cannot: the public peer Service follows the gateway,
	// which on a two-replica region is the ordinal the primary is not, so
	// whichever of the two the rebuild starts with, one of the two pins is left
	// pointing at a deleted pod for the whole rebuild. Nothing in this block
	// touches a PVC or the StatefulSet, so the storage paths keep the priority
	// their own triggers assume.
	pods, err := r.instancePods(ctx, instance)
	if err != nil {
		return ctrl.Result{}, err
	}
	seedCPURequest(instance, pods)
	samples := r.sampleRuntimeStatuses(ctx, instance, pods)
	r.observeSteadyCPUUsage(ctx, instance, pods, samples)
	applyScheduleCap(instance, pods, time.Now())
	r.observeMemoryDemand(ctx, instance, pods, samples, time.Now())
	applyMemoryScheduleCap(instance, pods, time.Now())
	// A single-copy LVM migration runs a temporary standby (lvm_standby.go).
	// Roles and the storage lifecycle count it; spec and status writes keep the
	// declared instance.
	served, err := r.lvmMigrationServed(ctx, instance)
	if err != nil {
		return ctrl.Result{}, err
	}
	primaryPod, evacuating, err := r.selectPrimaryPod(ctx, served, pods, samples)
	if err != nil {
		return ctrl.Result{}, err
	}
	gatewayPod, err := r.selectGatewayPod(ctx, served, pods, samples, primaryPod, evacuating)
	if err != nil {
		return ctrl.Result{}, err
	}
	stableProbe := r.startStableProbe(ctx, instance, primaryPod, pods, samples)
	defer stableProbe.stop()
	// The public peer plane follows the gateway, and the gateway is derived
	// from the primary, so both reconcile only once the roles are settled.
	if err := r.reconcileInstancePublicPeerService(ctx, instance, gatewayPod); err != nil {
		return ctrl.Result{}, err
	}
	// The gRPC Ingress follows the pods' evidence for the gRPC-only port. It
	// reconciles before the Service so a move back to the co-hosted port lands
	// before the Service can select a pod without the gRPC-only listener.
	if err := r.reconcileGRPCIngress(ctx, instance, pods, r.retainedRuntimeStatuses(instance, pods), primaryPod); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.markDemotedPrimary(ctx, instance, pods, primaryPod); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcileService(ctx, instance, primaryPod); err != nil {
		return ctrl.Result{}, err
	}
	demotionPending := r.retireDemotedPrimaryConnections(ctx, instance, pods, primaryPod, samples)
	if err := r.reconcileGRPCService(ctx, instance, primaryPod); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcilePeerService(ctx, instance, primaryPod); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcileExternalService(ctx, instance, primaryPod); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcilePublicIngress(ctx, instance); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcilePublicDNSEndpoint(ctx, instance, primaryPod); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcileGatewayEntrances(ctx, instance, pods, r.retainedRuntimeStatuses(instance, pods), primaryPod); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcilePublicCertificate(ctx, instance); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.retireLegacyGRPCCertificate(ctx, instance); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcileStableEndpoint(ctx, instance, primaryPod, pods, samples, stableProbe); err != nil {
		// A DNS control-plane outage must not block repairs to the cache workload.
		// The failed observation clears readiness; the periodic pass retries it.
		logger.Error(err, "reconcile stable DNS advertisement")
	}
	if err := r.observePrivateEndpoint(ctx, instance, primaryPod, pods, samples); err != nil {
		return ctrl.Result{}, err
	}

	// A node-local data volume is pinned to the box it was carved on, so a
	// bare-metal fleet node reprovisioned out from under a node-local PV leaves
	// the instance with a claim that can never bind and nothing to self-heal it.
	// It is already broken, so recreate the StatefulSet, dropping its PVCs via
	// the Delete retention policy, and let it provision fresh volumes on the
	// current node. Requeue while the cleanup is in flight so the recreated
	// StatefulSet never re-adopts a stale PVC.
	if inProgress, err := r.reconcileStaleDataStorage(ctx, served); err != nil {
		return ctrl.Result{}, err
	} else if inProgress {
		return ctrl.Result{RequeueAfter: 10 * time.Second}, r.publishPeerRoles(ctx, served, pods, primaryPod, gatewayPod)
	}

	// A grown claim or a changed storage class reaches the same immutability
	// (volumeClaimTemplates and bound claims cannot change in place), but from a
	// healthy instance that is still serving, so it is not recreated wholesale:
	// re-template the StatefulSet without disturbing what it runs, then replace
	// the volumes one replica at a time behind the standby. Requeue between
	// replicas so each rebuilt pod is serving again before the next is taken.
	// The StatefulSet is held on OnDelete meanwhile, so its template keeps
	// following the instance without a rolling update restarting the replica
	// that is still serving.
	//
	// Enrolling a region into LVM changes every instance's desired storage at
	// once, but only the selected source node's claims may move. The others keep
	// reconciling against the storage their template already has.
	// A source node unselected before its source was demoted pauses the move;
	// that source stops verifying every write on its destination.
	if err := r.abortUnselectedLVMHandoffs(ctx, served); err != nil {
		logger.Error(err, "abort unselected thin migration handoff")
	}
	desired := served
	lvmHeld := false
	if inProgress, err := r.reconcileDataStorageResize(ctx, served); err != nil {
		return ctrl.Result{}, err
	} else if inProgress {
		if lvmHeld, err = r.lvmMigrationTemplateHeld(ctx, served); err != nil {
			return ctrl.Result{}, err
		}
		sts := &appsv1.StatefulSet{}
		if lvmHeld {
			err = r.Get(ctx, client.ObjectKeyFromObject(instance), sts)
			if err != nil && !apierrors.IsNotFound(err) {
				return ctrl.Result{}, err
			}
		}
		if !lvmHeld || err != nil {
			if err := r.reconcileStatefulSetDuringResize(ctx, served); err != nil {
				return ctrl.Result{}, err
			}
			return ctrl.Result{RequeueAfter: 10 * time.Second}, r.publishResizeStatus(ctx, served, pods, primaryPod, gatewayPod)
		}
		desired = lvmHeldTemplate(served, sts)
	}

	if err := r.reconcileHeadlessService(ctx, instance); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcileAccountPeerService(ctx, instance); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcilePeerDNSEndpoint(ctx, instance); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.retireLegacyAccountPublicPeerService(ctx, instance, time.Now().UTC()); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcilePeerTLSSecret(ctx, instance); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcileNetworkPolicy(ctx, instance); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcilePodDisruptionBudget(ctx, served); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcileEgressClassID(ctx, instance); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcileStatefulSet(ctx, desired); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.reconcileCPUResizeHold(ctx, desired, time.Now()); err != nil {
		return ctrl.Result{}, err
	}
	// A partly migrated instance stays on the resize hold until its remaining
	// legacy claims can move; a rolling update would restart them on hosts
	// without LVM capacity.
	if !lvmHeld {
		if err := r.releaseResizeRolloutHold(ctx, served); err != nil {
			return ctrl.Result{}, err
		}
	}
	handoffRollout, err := r.reconcilePrimaryHandoffRollout(ctx, desired, primaryPod)
	if err != nil {
		return ctrl.Result{}, err
	}
	if err := r.replacePendingPodsForStorageDecrease(ctx, desired); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.replaceUnreadyPodsForImageChange(ctx, instance); err != nil {
		return ctrl.Result{}, err
	}
	// Retiring a cache box means abandoning node-local volumes and refilling
	// them from a peer, so the moves are sequenced rather than done at once.
	// Paced by this reconciler's requeue below.
	if err := r.evacuateMarkedNodes(ctx, desired); err != nil {
		return ctrl.Result{}, err
	}

	rollout, err := r.rolloutStatus(ctx, desired)
	if err != nil {
		return ctrl.Result{}, err
	}
	external, err := r.externalEndpoint(ctx, instance, primaryPod)
	if err != nil {
		return ctrl.Result{}, err
	}
	now := metav1.NewTime(time.Now().UTC())
	instance.Status.Phase = rollout.phase
	instance.Status.PublicURL = publicURL(instance)
	instance.Status.GRPCPublicURL = grpcPublicURL(instance)
	instance.Status.ObservedImage = rollout.observedImage
	instance.Status.ReadyReplicas = rollout.readyReplicas
	instance.Status.Message = rollout.message
	instance.Status.ImageHold = rollout.imageHold
	if rollout.phase == "Pending" && rollout.imageHold == "" && instance.Spec.ReplicaSpreadTopologyKey != "" {
		nodes := &corev1.NodeList{}
		if err := r.List(ctx, nodes); err != nil {
			return ctrl.Result{}, err
		}
		if spreadUnplaceable(instance, nodes.Items) {
			instance.Status.ImageHold = imageHoldSpreadUnplaceable
			instance.Status.Message = fmt.Sprintf("%s; %d replicas need distinct %s values but the selected nodes offer fewer, so a replica stays Pending until a host joins or the spread is dropped", rollout.message, replicas(instance), instance.Spec.ReplicaSpreadTopologyKey)
		}
	}
	instance.Status.NodeAddress = external.nodeAddress
	instance.Status.NodePortCache = external.nodePortCache
	instance.Status.LastReconciledAt = &now
	instance.Status.RolloutHealth = r.aggregateRolloutHealth(served, pods)
	instance.Status.PeerRoles = peerRoles(served, pods, primaryPod, gatewayPod)

	written := time.Now()
	err = r.Status().Update(ctx, instance)
	timeCall(ctx, statusWriteTiming, written)
	if err != nil {
		return ctrl.Result{}, err
	}

	// Optional diagnostics cannot delay routing, recovery or status publication.
	if err := r.reconcileConnectivityDiagnostics(ctx, instance, pods); err != nil {
		logger.Error(err, "update optional connectivity diagnostics")
	}

	logger.Info("reconciled Kura instance", append([]any{"phase", rollout.phase, "readyReplicas", rollout.readyReplicas}, timings.logValues()...)...)
	// A held rollout advances on runtime catch-up and endpoint changes, which
	// raise no pod event, so it is polled rather than left to the resync. A
	// demoted primary's retirement waits on the same endpoint change.
	if handoffRollout || demotionPending {
		return ctrl.Result{RequeueAfter: 3 * time.Second}, nil
	}
	return ctrl.Result{RequeueAfter: 30 * time.Second}, nil
}

func (r *KuraInstanceReconciler) reconcileHeadlessService(ctx context.Context, instance *kurav1alpha1.KuraInstance) error {
	service := &corev1.Service{ObjectMeta: metav1.ObjectMeta{Name: headlessServiceName(instance), Namespace: instance.Namespace}}
	_, err := controllerutil.CreateOrUpdate(ctx, r.Client, service, func() error {
		if err := controllerutil.SetControllerReference(instance, service, r.Scheme); err != nil {
			return err
		}
		service.Labels = labels(instance)
		service.Spec.ClusterIP = corev1.ClusterIPNone
		service.Spec.PublishNotReadyAddresses = true
		service.Spec.Selector = selectorLabels(instance)
		service.Spec.Ports = ports()
		return nil
	})
	return err
}

func (r *KuraInstanceReconciler) reconcileAccountPeerService(ctx context.Context, instance *kurav1alpha1.KuraInstance) error {
	if !crossRegionRuntimeEnabled(instance) {
		return nil
	}

	service := &corev1.Service{ObjectMeta: metav1.ObjectMeta{Name: accountPeerServiceName(instance), Namespace: instance.Namespace}}
	_, err := controllerutil.CreateOrUpdate(ctx, r.Client, service, func() error {
		service.Labels = map[string]string{
			"app.kubernetes.io/name":       "kura",
			"app.kubernetes.io/managed-by": "kura-controller",
			"tuist.dev/account":            instance.Spec.AccountHandle,
		}
		service.Spec.ClusterIP = corev1.ClusterIPNone
		service.Spec.PublishNotReadyAddresses = true
		service.Spec.Selector = map[string]string{
			"app.kubernetes.io/name": "kura",
			"tuist.dev/account":      instance.Spec.AccountHandle,
		}
		service.Spec.Ports = []corev1.ServicePort{
			{Name: "peer", Port: peerPort, TargetPort: intstr.FromString("peer")},
		}
		return nil
	})
	return err
}

// reconcileInstancePublicPeerService exposes this region's peer plane to the
// internet so a customer's self-hosted Kura node can dial in for replication.
// It is a plain L4 LoadBalancer: the peer connection is end-to-end mTLS, so
// nothing terminates TLS here. external-dns publishes the region's
// MeshPublicPeerHost to the assigned address. One Service per instance (region)
// so the host, cert, and selected pods stay aligned across a multi-region
// account. Only created when the controller owns the account CA
// (meshManagedPeerTLS) and a public host is requested. It selects the gateway
// pod only: a self-hosted node that dials in is a non-gateway of this region,
// and non-gateways pull from their gateway (kura/docs/replication-design.md
// §2).
func (r *KuraInstanceReconciler) reconcileInstancePublicPeerService(ctx context.Context, instance *kurav1alpha1.KuraInstance, gatewayPod string) error {
	service := &corev1.Service{ObjectMeta: metav1.ObjectMeta{Name: instancePublicPeerServiceName(instance), Namespace: instance.Namespace}}
	if !meshManagedPeerTLS(instance) || instance.Spec.MeshPublicPeerHost == "" {
		// No public peer plane requested (a non-mesh region, or the host was
		// cleared). Tear down any LoadBalancer + external-dns record created
		// earlier so an internet-facing Service does not linger, mirroring the
		// other public resources in this controller.
		if err := r.Delete(ctx, service); err != nil && !apierrors.IsNotFound(err) {
			return err
		}
		return nil
	}

	_, err := controllerutil.CreateOrUpdate(ctx, r.Client, service, func() error {
		service.Labels = map[string]string{
			"app.kubernetes.io/name":       "kura",
			"app.kubernetes.io/instance":   instance.Name,
			"app.kubernetes.io/managed-by": "kura-controller",
			"tuist.dev/account":            instance.Spec.AccountHandle,
		}
		if instance.Spec.MeshPeerHostNetwork {
			// Bare-metal region: no cloud LoadBalancer. This Service is the
			// ClusterIP backend the regional host-network SNI demux (:7443) routes
			// to; DNS is published by a DNSEndpoint to the failover IP, not an LB
			// annotation. Clear any LB-era annotation/policy in case the region was
			// migrated off the LB path.
			service.Annotations = nil
			service.Spec.Type = corev1.ServiceTypeClusterIP
			service.Spec.ExternalTrafficPolicy = ""
		} else {
			if service.Annotations == nil {
				service.Annotations = map[string]string{}
			}
			for k, v := range instance.Spec.MeshPublicPeerLoadBalancerAnnotations {
				service.Annotations[k] = v
			}
			service.Annotations[externalDNSHostnameAnnotation] = instance.Spec.MeshPublicPeerHost
			service.Spec.Type = corev1.ServiceTypeLoadBalancer
			// Local routes the LoadBalancer straight to a node that hosts a peer pod
			// instead of round-robining across every node and SNAT-hopping to the
			// pod, which intermittently reset long-lived bootstrap connections.
			service.Spec.ExternalTrafficPolicy = corev1.ServiceExternalTrafficPolicyTypeLocal
		}
		// The selector doubles as the persisted gateway designation that
		// selectGatewayPod reads back, which is what keeps the role sticky
		// across reconciles and controller restarts. It keeps the instance
		// labels because MeshPublicPeerHost and the peer cert SAN are
		// region-scoped: an account-scoped selector would route one region's
		// hostname to another region's pods and mismatch the cert.
		service.Spec.Selector = gatewayServiceSelector(instance, gatewayPod)
		service.Spec.Ports = []corev1.ServicePort{
			{Name: "peer", Port: peerPort, TargetPort: intstr.FromString("peer")},
		}
		// Owner-referenced so it is garbage-collected with the instance; per-region
		// scoping makes single ownership safe (no sibling shares this Service).
		return controllerutil.SetControllerReference(instance, service, r.Scheme)
	})
	return err
}

func instancePublicPeerServiceName(instance *kurav1alpha1.KuraInstance) string {
	name := instance.Name + "-peers-public"
	if len(name) <= 63 {
		return name
	}
	hash := fnv.New32a()
	_, _ = hash.Write([]byte(instance.Name))
	suffix := fmt.Sprintf("-%x", hash.Sum32())
	return strings.TrimRight(name[:63-len(suffix)], "-") + suffix
}

// dnsEndpointGVK is the external-dns CRD we emit to publish a host-network
// region's public peer host. external-dns must run with the `crd` source.
var dnsEndpointGVK = schema.GroupVersionKind{Group: "externaldns.k8s.io", Version: "v1alpha1", Kind: "DNSEndpoint"}

// reconcilePeerDNSEndpoint publishes the region's public peer host on
// host-network (bare-metal) regions, where there is no LoadBalancer for
// external-dns to source a record from. It points the host at the region's
// failover IP when one is provisioned (kept routed to a healthy box by the CAPI
// provider — the multi-box HA path), and otherwise at the box the account's pods
// run on, so self-hosted peering resolves on a single box without an
// operator-provisioned failover IP. The regional SNI demux on :7443 forwards the
// connection to the right account's pod. Only touches the API on host-network
// regions (a region never flips host-network state, so the LoadBalancer path
// needs no DNSEndpoint cleanup here).
func (r *KuraInstanceReconciler) reconcilePeerDNSEndpoint(ctx context.Context, instance *kurav1alpha1.KuraInstance) error {
	// Only host-network regions ever get a peer DNSEndpoint (LB regions publish
	// DNS off the public peer Service). Never touching the DNSEndpoint API for
	// non-host-network regions keeps the common reconcile path free of it.
	if !instance.Spec.MeshPeerHostNetwork {
		return nil
	}

	endpoint := &unstructured.Unstructured{}
	endpoint.SetGroupVersionKind(dnsEndpointGVK)
	endpoint.SetNamespace(instance.Namespace)
	endpoint.SetName(instance.Name + "-peer-dns")

	// Target priority: the region's failover IP if provisioned (stable, survives
	// box reassignment, the multi-box HA path), else the IP of the box the
	// account's pods run on. The account is pinned to one box per region
	// (co-location), so the box IP is a valid per-account target and self-hosted
	// peering resolves on a single box without an operator-provisioned failover
	// IP. On bare-metal regions the node InternalIP is the box's public IP.
	target := instance.Spec.MeshPeerFailoverIP
	if target == "" {
		ip, err := r.instanceNodeIP(ctx, instance, "")
		if err != nil {
			return err
		}
		target = ip
	}

	// No public host: tear down any DNSEndpoint created earlier so external-dns
	// stops publishing it, mirroring reconcileInstancePublicPeerService.
	if instance.Spec.MeshPublicPeerHost == "" {
		if err := r.Delete(ctx, endpoint); err != nil && !apierrors.IsNotFound(err) {
			return err
		}
		return nil
	}
	// No routable target yet (failover IP unset and no pod scheduled): an
	// existing record keeps its last target until a replacement is known, as
	// reconcilePublicDNSEndpoint does.
	if target == "" {
		return nil
	}

	_, err := controllerutil.CreateOrUpdate(ctx, r.Client, endpoint, func() error {
		endpoint.SetLabels(map[string]string{
			"app.kubernetes.io/name":       "kura",
			"app.kubernetes.io/instance":   instance.Name,
			"app.kubernetes.io/managed-by": "kura-controller",
			"tuist.dev/account":            instance.Spec.AccountHandle,
		})
		if err := unstructured.SetNestedSlice(endpoint.Object, []interface{}{
			map[string]interface{}{
				"dnsName":    instance.Spec.MeshPublicPeerHost,
				"recordType": "A",
				"recordTTL":  peerDNSRecordTTLSeconds,
				"targets":    []interface{}{target},
			},
		}, "spec", "endpoints"); err != nil {
			return err
		}
		return controllerutil.SetControllerReference(instance, endpoint, r.Scheme)
	})
	return err
}

// retireLegacyAccountPublicPeerService migrates a host-network region from the
// old account-wide LoadBalancer Service to the per-instance address object. Its
// phase is persisted on the ownerless legacy Service, so every transition is
// restart-safe:
//
//  1. Repair the old LoadBalancer as a Cluster-routed fallback while it still
//     owns public DNS.
//  2. Verify the exact replacement Service, demultiplexer rollout, and both
//     public TLS paths before removing the legacy DNS annotation.
//  3. Observe public DNS returning only the replacement address.
//  4. Retain the repaired fallback for two DNS cache lifetimes, then delete it.
func (r *KuraInstanceReconciler) retireLegacyAccountPublicPeerService(
	ctx context.Context,
	instance *kurav1alpha1.KuraInstance,
	now time.Time,
) error {
	if !meshManagedPeerTLS(instance) || !instance.Spec.MeshPeerHostNetwork || instance.Spec.MeshPublicPeerHost == "" {
		return nil
	}

	legacyName := legacyAccountPublicPeerServiceName(instance)
	if legacyName == instancePublicPeerServiceName(instance) {
		return nil
	}

	ownsRoute, err := r.ownsPeerDemuxRoute(ctx, instance)
	if err != nil {
		return err
	}
	if !ownsRoute {
		return nil
	}

	service := &corev1.Service{}
	if err := r.Get(ctx, types.NamespacedName{Name: legacyName, Namespace: instance.Namespace}, service); err != nil {
		if apierrors.IsNotFound(err) {
			return nil
		}
		return err
	}
	if !legacyAccountPublicPeerService(instance, service) {
		return nil
	}

	annotations := service.GetAnnotations()
	if annotations == nil {
		annotations = map[string]string{}
	}
	phase := annotations[legacyPeerMigrationAnnotation]
	if phase != "" && annotations[legacyPeerHostAnnotation] != instance.Spec.MeshPublicPeerHost {
		return nil
	}

	state, ready, err := r.peerAddressCutoverReady(ctx, instance)
	if err != nil {
		return err
	}
	storedTargets, storedTargetsValid := decodePeerAddresses(annotations[legacyPeerTargetAddressesAnnotation])
	targetChanged := len(state.targetAddresses) > 0 &&
		(!storedTargetsValid || !stringSlicesEqual(storedTargets, normalizePeerAddresses(state.targetAddresses)))

	switch phase {
	case "":
		if annotations[externalDNSHostnameAnnotation] != instance.Spec.MeshPublicPeerHost {
			return nil
		}
		if !ready {
			return nil
		}
		oldAddresses := legacyPeerServiceAddresses(service)
		if len(oldAddresses) == 0 {
			return nil
		}

		annotations[legacyPeerMigrationAnnotation] = legacyPeerPhaseRepairing
		annotations[legacyPeerHostAnnotation] = instance.Spec.MeshPublicPeerHost
		annotations[legacyPeerOldAddressesAnnotation] = encodePeerAddresses(oldAddresses)
		annotations[legacyPeerTargetAddressesAnnotation] = encodePeerAddresses(state.targetAddresses)
		service.SetAnnotations(annotations)
		repairLegacyPeerFallback(service, instance)
		return r.Update(ctx, service)

	case legacyPeerPhaseRepairing:
		if annotations[externalDNSHostnameAnnotation] != instance.Spec.MeshPublicPeerHost {
			return nil
		}
		if !legacyPeerFallbackRepaired(service, instance) {
			repairLegacyPeerFallback(service, instance)
			return r.Update(ctx, service)
		}
		if targetChanged {
			annotations[legacyPeerTargetAddressesAnnotation] = encodePeerAddresses(state.targetAddresses)
			service.SetAnnotations(annotations)
			return r.Update(ctx, service)
		}
		if !ready {
			return nil
		}
		oldAddresses, targetAddresses, valid := legacyPeerMigrationAddresses(annotations, state.targetAddresses)
		if !valid {
			return r.restartLegacyPeerCutover(ctx, service, instance, annotations, state.targetAddresses, now)
		}
		pathsReady, err := r.peerPublicPathsReady(ctx, instance, append(oldAddresses, targetAddresses...))
		if err != nil {
			return err
		}
		if !pathsReady {
			return nil
		}
		if annotations[legacyPeerFallbackRepublishAnnotation] != "" {
			if !r.peerPublicDNSFallbackObserved(ctx, instance.Spec.MeshPublicPeerHost, oldAddresses) {
				if _, observed := annotations[legacyPeerFallbackObservedAnnotation]; observed {
					delete(annotations, legacyPeerFallbackObservedAnnotation)
					service.SetAnnotations(annotations)
					return r.Update(ctx, service)
				}
				return nil
			}
			observedAt, err := time.Parse(time.RFC3339, annotations[legacyPeerFallbackObservedAnnotation])
			if err != nil {
				annotations[legacyPeerFallbackObservedAnnotation] = now.Format(time.RFC3339)
				service.SetAnnotations(annotations)
				return r.Update(ctx, service)
			}
			if now.Before(observedAt.Add(time.Duration(peerDNSRecordTTLSeconds) * time.Second)) {
				return nil
			}
			delete(annotations, legacyPeerFallbackRepublishAnnotation)
			delete(annotations, legacyPeerFallbackObservedAnnotation)
		}

		delete(annotations, externalDNSHostnameAnnotation)
		annotations[legacyPeerMigrationAnnotation] = legacyPeerPhaseCutoverRequested
		service.SetAnnotations(annotations)
		return r.Update(ctx, service)

	case legacyPeerPhaseCutoverRequested:
		if targetChanged {
			return r.restartLegacyPeerCutover(ctx, service, instance, annotations, state.targetAddresses, now)
		}
		if !ready {
			return r.restartLegacyPeerCutover(ctx, service, instance, annotations, state.targetAddresses, now)
		}
		oldAddresses, targetAddresses, valid := legacyPeerMigrationAddresses(annotations, state.targetAddresses)
		if !valid {
			return r.restartLegacyPeerCutover(ctx, service, instance, annotations, state.targetAddresses, now)
		}
		pathReady, err := r.peerPublicPathsReady(ctx, instance, targetAddresses)
		if err != nil {
			return err
		}
		if !pathReady {
			return r.restartLegacyPeerCutover(ctx, service, instance, annotations, state.targetAddresses, now)
		}
		if !r.peerPublicDNSCutoverObserved(ctx, instance.Spec.MeshPublicPeerHost, oldAddresses, targetAddresses) {
			return nil
		}

		annotations[legacyPeerMigrationAnnotation] = legacyPeerPhaseDraining
		annotations[legacyPeerRetireAfterAnnotation] = now.Add(legacyPeerRetirementDelay).Format(time.RFC3339)
		service.SetAnnotations(annotations)
		return r.Update(ctx, service)

	case legacyPeerPhaseDraining:
		if targetChanged {
			return r.restartLegacyPeerCutover(ctx, service, instance, annotations, state.targetAddresses, now)
		}
		oldAddresses, targetAddresses, valid := legacyPeerMigrationAddresses(annotations, state.targetAddresses)
		if !valid {
			return r.restartLegacyPeerCutover(ctx, service, instance, annotations, state.targetAddresses, now)
		}
		pathReady, err := r.peerPublicPathsReady(ctx, instance, targetAddresses)
		if err != nil {
			return err
		}
		if !pathReady || !r.peerPublicDNSCutoverObserved(ctx, instance.Spec.MeshPublicPeerHost, oldAddresses, targetAddresses) {
			return r.restartLegacyPeerCutover(ctx, service, instance, annotations, state.targetAddresses, now)
		}
		if !ready {
			if annotations[legacyPeerRetireAfterAnnotation] == "" {
				return nil
			}
			delete(annotations, legacyPeerRetireAfterAnnotation)
			service.SetAnnotations(annotations)
			return r.Update(ctx, service)
		}
		if annotations[legacyPeerRetireAfterAnnotation] == "" {
			annotations[legacyPeerRetireAfterAnnotation] = now.Add(legacyPeerRetirementDelay).Format(time.RFC3339)
			service.SetAnnotations(annotations)
			return r.Update(ctx, service)
		}

		retireAfter, err := time.Parse(time.RFC3339, annotations[legacyPeerRetireAfterAnnotation])
		if err != nil {
			return r.restartLegacyPeerCutover(ctx, service, instance, annotations, state.targetAddresses, now)
		}
		if now.Before(retireAfter) {
			return nil
		}
		return r.Delete(ctx, service)

	default:
		return nil
	}
}

func (r *KuraInstanceReconciler) ownsPeerDemuxRoute(
	ctx context.Context,
	instance *kurav1alpha1.KuraInstance,
) (bool, error) {
	instances := &kurav1alpha1.KuraInstanceList{}
	if err := r.List(ctx, instances, client.InNamespace(instance.Namespace)); err != nil {
		return false, err
	}

	routes, _, _, _ := peerDemuxDesiredState(instance.Spec.Region, instance.Namespace, instances.Items)
	wantBackend := fmt.Sprintf(
		"%s.%s.svc.cluster.local:%d",
		instancePublicPeerServiceName(instance),
		instance.Namespace,
		peerPort,
	)
	for _, route := range routes {
		if route.host == instance.Spec.MeshPublicPeerHost {
			return route.backend == wantBackend, nil
		}
	}
	return false, nil
}

func (r *KuraInstanceReconciler) restartLegacyPeerCutover(
	ctx context.Context,
	service *corev1.Service,
	instance *kurav1alpha1.KuraInstance,
	annotations map[string]string,
	targetAddresses []string,
	now time.Time,
) error {
	annotations[externalDNSHostnameAnnotation] = instance.Spec.MeshPublicPeerHost
	annotations[legacyPeerMigrationAnnotation] = legacyPeerPhaseRepairing
	annotations[legacyPeerFallbackRepublishAnnotation] = now.Format(time.RFC3339)
	delete(annotations, legacyPeerRetireAfterAnnotation)
	delete(annotations, legacyPeerFallbackObservedAnnotation)
	if _, valid := decodePeerAddresses(annotations[legacyPeerOldAddressesAnnotation]); !valid {
		if oldAddresses := legacyPeerServiceAddresses(service); len(oldAddresses) > 0 {
			annotations[legacyPeerOldAddressesAnnotation] = encodePeerAddresses(oldAddresses)
		}
	}
	if len(targetAddresses) > 0 {
		annotations[legacyPeerTargetAddressesAnnotation] = encodePeerAddresses(targetAddresses)
	}
	service.SetAnnotations(annotations)
	repairLegacyPeerFallback(service, instance)
	return r.Update(ctx, service)
}

type peerAddressCutoverState struct {
	targetAddresses []string
}

func (r *KuraInstanceReconciler) peerAddressCutoverReady(
	ctx context.Context,
	instance *kurav1alpha1.KuraInstance,
) (peerAddressCutoverState, bool, error) {
	state := peerAddressCutoverState{}
	endpoint := &unstructured.Unstructured{}
	endpoint.SetGroupVersionKind(dnsEndpointGVK)
	if err := r.Get(ctx, types.NamespacedName{Name: instance.Name + "-peer-dns", Namespace: instance.Namespace}, endpoint); err != nil {
		if apierrors.IsNotFound(err) {
			return state, false, nil
		}
		return state, false, err
	}
	targetAddresses, found := dnsEndpointTargets(endpoint, instance.Spec.MeshPublicPeerHost)
	if !found {
		return state, false, nil
	}
	state.targetAddresses = targetAddresses
	observedGeneration, observed, err := unstructured.NestedInt64(endpoint.Object, "status", "observedGeneration")
	if err != nil || !observed || observedGeneration != endpoint.GetGeneration() {
		return state, false, err
	}

	serviceName := instancePublicPeerServiceName(instance)
	service := &corev1.Service{}
	if err := r.Get(ctx, types.NamespacedName{Name: serviceName, Namespace: instance.Namespace}, service); err != nil {
		if apierrors.IsNotFound(err) {
			return state, false, nil
		}
		return state, false, err
	}
	if service.Spec.Type != corev1.ServiceTypeClusterIP || !gatewayServiceSelectorMatches(instance, service.Spec.Selector) {
		return state, false, nil
	}
	endpointSlices := &discoveryv1.EndpointSliceList{}
	if err := r.List(
		ctx,
		endpointSlices,
		client.InNamespace(instance.Namespace),
		client.MatchingLabels{discoveryv1.LabelServiceName: serviceName},
	); err != nil {
		return state, false, err
	}
	if !peerEndpointSliceReady(endpointSlices.Items) {
		return state, false, nil
	}

	demuxName := peerDemuxName(instance.Spec.Region)
	configMap := &corev1.ConfigMap{}
	if err := r.Get(ctx, types.NamespacedName{Name: demuxName, Namespace: instance.Namespace}, configMap); err != nil {
		if apierrors.IsNotFound(err) {
			return state, false, nil
		}
		return state, false, err
	}
	config := configMap.Data["nginx.conf"]
	wantRoute := peerDemuxRoute{
		host: instance.Spec.MeshPublicPeerHost,
		backend: fmt.Sprintf("%s.%s.svc.cluster.local:%d",
			serviceName, instance.Namespace, peerPort),
	}
	if !peerDemuxConfigHasRoute(config, wantRoute) {
		return state, false, nil
	}

	demux := &appsv1.DaemonSet{}
	if err := r.Get(ctx, types.NamespacedName{Name: demuxName, Namespace: instance.Namespace}, demux); err != nil {
		if apierrors.IsNotFound(err) {
			return state, false, nil
		}
		return state, false, err
	}
	configHash := fmt.Sprintf("%x", sha256.Sum256([]byte(config)))
	if demux.Spec.Template.Annotations[peerDemuxConfigHashAnnotation] != configHash {
		return state, false, nil
	}
	ready := demux.Status.ObservedGeneration >= demux.Generation &&
		demux.Status.DesiredNumberScheduled > 0 &&
		demux.Status.UpdatedNumberScheduled == demux.Status.DesiredNumberScheduled &&
		demux.Status.NumberReady == demux.Status.DesiredNumberScheduled &&
		demux.Status.NumberAvailable == demux.Status.DesiredNumberScheduled &&
		demux.Status.NumberUnavailable == 0
	return state, ready, nil
}

func dnsEndpointTargets(endpoint *unstructured.Unstructured, host string) ([]string, bool) {
	endpoints, found, err := unstructured.NestedSlice(endpoint.Object, "spec", "endpoints")
	if err != nil || !found {
		return nil, false
	}
	for _, value := range endpoints {
		record, ok := value.(map[string]interface{})
		if !ok || record["dnsName"] != host || record["recordType"] != "A" {
			continue
		}
		targets, found, err := unstructured.NestedStringSlice(record, "targets")
		if err == nil && found && len(targets) > 0 {
			return normalizePeerAddresses(targets), true
		}
	}
	return nil, false
}

func peerEndpointSliceReady(slices []discoveryv1.EndpointSlice) bool {
	for _, slice := range slices {
		portReady := false
		for _, port := range slice.Ports {
			if port.Port != nil && *port.Port == peerPort {
				portReady = true
				break
			}
		}
		if !portReady {
			continue
		}
		for _, endpoint := range slice.Endpoints {
			if endpoint.Conditions.Ready != nil && *endpoint.Conditions.Ready && len(endpoint.Addresses) > 0 {
				return true
			}
		}
	}
	return false
}

func peerDemuxConfigHasRoute(config string, route peerDemuxRoute) bool {
	want := route.host + " " + route.backend + ";"
	for _, line := range strings.Split(config, "\n") {
		if strings.TrimSpace(line) == want {
			return true
		}
	}
	return false
}

func repairLegacyPeerFallback(service *corev1.Service, instance *kurav1alpha1.KuraInstance) {
	annotations := service.GetAnnotations()
	delete(annotations, hetznerNodeSelectorAnnotation)
	service.SetAnnotations(annotations)
	service.Spec.Selector = selectorLabels(instance)
	service.Spec.ExternalTrafficPolicy = corev1.ServiceExternalTrafficPolicyTypeCluster
	service.Spec.HealthCheckNodePort = 0
}

func legacyPeerFallbackRepaired(service *corev1.Service, instance *kurav1alpha1.KuraInstance) bool {
	_, hasStaleNodeSelector := service.GetAnnotations()[hetznerNodeSelectorAnnotation]
	return !hasStaleNodeSelector &&
		stringMapEqual(service.Spec.Selector, selectorLabels(instance)) &&
		service.Spec.ExternalTrafficPolicy == corev1.ServiceExternalTrafficPolicyTypeCluster &&
		service.Spec.HealthCheckNodePort == 0
}

func legacyPeerServiceAddresses(service *corev1.Service) []string {
	addresses := make([]string, 0, len(service.Status.LoadBalancer.Ingress))
	for _, ingress := range service.Status.LoadBalancer.Ingress {
		if ingress.IP != "" {
			addresses = append(addresses, ingress.IP)
		}
		if ingress.Hostname != "" {
			addresses = append(addresses, ingress.Hostname)
		}
	}
	return normalizePeerAddresses(addresses)
}

func encodePeerAddresses(addresses []string) string {
	encoded, _ := json.Marshal(normalizePeerAddresses(addresses))
	return string(encoded)
}

func decodePeerAddresses(value string) ([]string, bool) {
	var addresses []string
	if value == "" || json.Unmarshal([]byte(value), &addresses) != nil || len(addresses) == 0 {
		return nil, false
	}
	return normalizePeerAddresses(addresses), true
}

func normalizePeerAddresses(addresses []string) []string {
	unique := map[string]struct{}{}
	for _, address := range addresses {
		address = strings.TrimSpace(strings.ToLower(address))
		if address != "" {
			unique[address] = struct{}{}
		}
	}
	result := make([]string, 0, len(unique))
	for address := range unique {
		result = append(result, address)
	}
	sort.Strings(result)
	return result
}

func legacyPeerMigrationAddresses(
	annotations map[string]string,
	currentTargets []string,
) ([]string, []string, bool) {
	oldAddresses, oldValid := decodePeerAddresses(annotations[legacyPeerOldAddressesAnnotation])
	targetAddresses, targetValid := decodePeerAddresses(annotations[legacyPeerTargetAddressesAnnotation])
	if !oldValid || !targetValid || !stringSlicesEqual(targetAddresses, normalizePeerAddresses(currentTargets)) {
		return nil, nil, false
	}
	return oldAddresses, targetAddresses, true
}

func (r *KuraInstanceReconciler) peerPublicPathsReady(
	ctx context.Context,
	instance *kurav1alpha1.KuraInstance,
	addresses []string,
) (bool, error) {
	secret := &corev1.Secret{}
	if err := r.Get(ctx, types.NamespacedName{Name: peerTLSSecretName(instance), Namespace: instance.Namespace}, secret); err != nil {
		if apierrors.IsNotFound(err) {
			return false, nil
		}
		return false, err
	}
	prober := r.PeerPathProber
	if prober == nil {
		prober = tlsPeerPathProber{}
	}
	logger := log.FromContext(ctx)
	for _, address := range normalizePeerAddresses(addresses) {
		if err := prober.Probe(ctx, address, instance.Spec.MeshPublicPeerHost, secret.Data); err != nil {
			logger.Info("Kura peer public path is not ready", "host", instance.Spec.MeshPublicPeerHost, "address", address, "error", err.Error())
			return false, nil
		}
	}
	return len(addresses) > 0, nil
}

func (r *KuraInstanceReconciler) peerPublicDNSCutoverObserved(
	ctx context.Context,
	host string,
	oldAddresses []string,
	targetAddresses []string,
) bool {
	resolver := r.PeerDNSResolver
	if resolver == nil {
		resolver = netPeerDNSResolver{}
	}
	resolved, err := resolver.LookupHost(ctx, host)
	if err != nil {
		log.FromContext(ctx).Info("Kura peer public DNS cutover is not observable yet", "host", host, "error", err.Error())
		return false
	}
	resolved = normalizePeerAddresses(resolved)
	targets := normalizePeerAddresses(targetAddresses)
	if len(resolved) == 0 || len(targets) == 0 {
		return false
	}
	targetSet := stringSet(targets)
	oldSet := stringSet(normalizePeerAddresses(oldAddresses))
	for _, address := range resolved {
		if _, expected := targetSet[address]; !expected {
			return false
		}
		if _, old := oldSet[address]; old {
			if _, alsoTarget := targetSet[address]; !alsoTarget {
				return false
			}
		}
	}
	for _, target := range targets {
		if _, found := stringSet(resolved)[target]; !found {
			return false
		}
	}
	return true
}

func (r *KuraInstanceReconciler) peerPublicDNSFallbackObserved(
	ctx context.Context,
	host string,
	oldAddresses []string,
) bool {
	resolver := r.PeerDNSResolver
	if resolver == nil {
		resolver = netPeerDNSResolver{}
	}
	resolved, err := resolver.LookupHost(ctx, host)
	if err != nil {
		log.FromContext(ctx).Info("Kura peer public DNS fallback is not observable yet", "host", host, "error", err.Error())
		return false
	}
	resolvedSet := stringSet(normalizePeerAddresses(resolved))
	oldAddresses = normalizePeerAddresses(oldAddresses)
	if len(resolvedSet) == 0 || len(oldAddresses) == 0 {
		return false
	}
	for _, address := range oldAddresses {
		if _, found := resolvedSet[address]; !found {
			return false
		}
	}
	return true
}

func stringSet(values []string) map[string]struct{} {
	result := make(map[string]struct{}, len(values))
	for _, value := range values {
		result[value] = struct{}{}
	}
	return result
}

func stringSlicesEqual(left, right []string) bool {
	if len(left) != len(right) {
		return false
	}
	for i := range left {
		if left[i] != right[i] {
			return false
		}
	}
	return true
}

func stringMapEqual(left, right map[string]string) bool {
	if len(left) != len(right) {
		return false
	}
	for key, value := range left {
		if right[key] != value {
			return false
		}
	}
	return true
}

func legacyAccountPublicPeerService(instance *kurav1alpha1.KuraInstance, service *corev1.Service) bool {
	labels := service.GetLabels()
	return len(service.OwnerReferences) == 0 &&
		labels["app.kubernetes.io/managed-by"] == "kura-controller" &&
		labels["tuist.dev/account"] == instance.Spec.AccountHandle &&
		labels["app.kubernetes.io/instance"] == ""
}

func (r *KuraInstanceReconciler) cleanupLegacyAccountPublicPeerService(
	ctx context.Context,
	instance *kurav1alpha1.KuraInstance,
) error {
	legacyName := legacyAccountPublicPeerServiceName(instance)
	service := &corev1.Service{}
	if err := r.Get(ctx, types.NamespacedName{Name: legacyName, Namespace: instance.Namespace}, service); err != nil {
		if apierrors.IsNotFound(err) {
			return nil
		}
		return err
	}
	if !legacyAccountPublicPeerService(instance, service) || !legacyPeerServiceMatchesHost(service, instance.Spec.MeshPublicPeerHost) {
		return nil
	}

	instances := &kurav1alpha1.KuraInstanceList{}
	if err := r.List(ctx, instances, client.InNamespace(instance.Namespace)); err != nil {
		return err
	}
	for i := range instances.Items {
		sibling := &instances.Items[i]
		if sibling.Name != instance.Name && sibling.DeletionTimestamp.IsZero() &&
			sibling.Spec.AccountHandle == instance.Spec.AccountHandle &&
			sibling.Spec.MeshPublicPeerHost == instance.Spec.MeshPublicPeerHost {
			return nil
		}
	}

	return r.Delete(ctx, service)
}

// cleanupAccountPeerService deletes the account's headless peer Service with
// the account's last instance. Every region of an account shares it, so it has
// no owner reference, and without this it outlives the account forever. A
// sibling created after the list re-creates it on its own reconcile.
func (r *KuraInstanceReconciler) cleanupAccountPeerService(
	ctx context.Context,
	instance *kurav1alpha1.KuraInstance,
) error {
	name := accountPeerServiceName(instance)
	service := &corev1.Service{}
	if err := r.Get(ctx, types.NamespacedName{Name: name, Namespace: instance.Namespace}, service); err != nil {
		if apierrors.IsNotFound(err) {
			return nil
		}
		return err
	}
	labels := service.GetLabels()
	if labels["app.kubernetes.io/managed-by"] != "kura-controller" || labels["tuist.dev/account"] != instance.Spec.AccountHandle {
		return nil
	}

	instances := &kurav1alpha1.KuraInstanceList{}
	if err := r.List(ctx, instances, client.InNamespace(instance.Namespace)); err != nil {
		return err
	}
	for i := range instances.Items {
		sibling := &instances.Items[i]
		if sibling.Name != instance.Name && sibling.DeletionTimestamp.IsZero() && accountPeerServiceName(sibling) == name {
			return nil
		}
	}

	if err := r.Delete(ctx, service, client.Preconditions{UID: &service.UID}); err != nil && !apierrors.IsNotFound(err) {
		return err
	}
	return nil
}

func legacyPeerServiceMatchesHost(service *corev1.Service, host string) bool {
	if host == "" {
		return false
	}
	annotations := service.GetAnnotations()
	recordedHost := annotations[legacyPeerHostAnnotation]
	if recordedHost != "" {
		return recordedHost == host
	}
	return annotations[externalDNSHostnameAnnotation] == host
}

func legacyAccountPublicPeerServiceName(instance *kurav1alpha1.KuraInstance) string {
	name := "kura-" + instance.Spec.AccountHandle + "-peers-public"
	if len(name) <= 63 {
		return name
	}
	hash := fnv.New32a()
	_, _ = hash.Write([]byte(instance.Spec.AccountHandle))
	suffix := fmt.Sprintf("-%x", hash.Sum32())
	return strings.TrimRight(name[:63-len(suffix)], "-") + suffix
}

// reconcilePublicDNSEndpoint publishes the client hostname for host-network
// gateways. Public instances follow the primary's public InternalIP; private
// instances retain a healthy gateway's PN address. The historical resource name is retained for both paths.
// The gateway routes through the primary Service even when pods span hosts.
// LB-backed regions continue to publish DNS from their Service/Ingress.
func (r *KuraInstanceReconciler) reconcilePublicDNSEndpoint(ctx context.Context, instance *kurav1alpha1.KuraInstance, primaryPod string) error {
	// Legacy private and LB-backed instances do not need a DNSEndpoint.
	if !instance.Spec.PublicHostNetwork {
		return nil
	}

	endpoint := &unstructured.Unstructured{}
	endpoint.SetGroupVersionKind(dnsEndpointGVK)
	endpoint.SetNamespace(instance.Namespace)
	endpoint.SetName(instance.Name + "-public-dns")

	var target string
	var err error
	if instance.Spec.Private {
		target, err = r.privateGatewayTarget(ctx, instance)
	} else {
		target, err = r.instanceNodeIP(ctx, instance, primaryPod)
	}
	if err != nil {
		return err
	}

	// No client host: tear down any DNSEndpoint created earlier so external-dns
	// stops publishing it, mirroring reconcilePublicIngress.
	if clientHost(instance) == "" {
		if err := r.Delete(ctx, endpoint); err != nil && !apierrors.IsNotFound(err) {
			return err
		}
		return nil
	}
	// No pod is scheduled. An existing record keeps its last target until a
	// replacement is known: every pod is between being deleted and being
	// scheduled again, as in a storage rebuild or a node evacuation, and deleting
	// the record would have external-dns unpublish a host clients are using, and
	// resolvers cache the NXDOMAIN for the zone's negative TTL. A new instance's
	// record is published now, at a box of the region, and follows the primary
	// once one is scheduled: the record takes seconds to propagate once
	// external-dns writes it, and starting that while volumes are provisioned and
	// pods start, rather than after, is most of how soon a new instance can be
	// handed out.
	if target == "" {
		existing := &unstructured.Unstructured{}
		existing.SetGroupVersionKind(dnsEndpointGVK)
		err := r.Get(ctx, types.NamespacedName{Namespace: endpoint.GetNamespace(), Name: endpoint.GetName()}, existing)
		switch {
		case err == nil:
			return r.pruneClientDNSAliases(ctx, instance, existing)
		case !apierrors.IsNotFound(err):
			return err
		}
		if instance.Spec.Private {
			return nil
		}
		target, err = r.regionBoxIP(ctx, instance)
		if err != nil {
			return err
		}
	}
	if target == "" {
		return nil
	}

	_, err = controllerutil.CreateOrUpdate(ctx, r.Client, endpoint, func() error {
		endpoint.SetLabels(map[string]string{
			"app.kubernetes.io/name":       "kura",
			"app.kubernetes.io/instance":   instance.Name,
			"app.kubernetes.io/managed-by": "kura-controller",
			"tuist.dev/account":            instance.Spec.AccountHandle,
		})
		records := make([]interface{}, 0, len(clientHosts(instance)))
		for _, host := range clientHosts(instance) {
			records = append(records, map[string]interface{}{
				"dnsName": host, "recordType": "A", "recordTTL": int64(60), "targets": []interface{}{target},
			})
		}
		if err := unstructured.SetNestedSlice(endpoint.Object, records, "spec", "endpoints"); err != nil {
			return err
		}
		return controllerutil.SetControllerReference(instance, endpoint, r.Scheme)
	})
	return err
}

// Retiring a hostname must not depend on a healthy gateway. Preserve the last
// targets of still-desired records while removing aliases absent from the spec.
func (r *KuraInstanceReconciler) pruneClientDNSAliases(ctx context.Context, instance *kurav1alpha1.KuraInstance, endpoint *unstructured.Unstructured) error {
	records, _, err := unstructured.NestedSlice(endpoint.Object, "spec", "endpoints")
	if err != nil {
		return err
	}
	hosts := map[string]bool{}
	for _, host := range clientHosts(instance) {
		hosts[host] = true
	}
	retained := make([]interface{}, 0, len(records))
	for _, record := range records {
		fields, ok := record.(map[string]interface{})
		if !ok {
			return fmt.Errorf("invalid client DNS record for %s", instance.Name)
		}
		host, _ := fields["dnsName"].(string)
		if hosts[host] {
			retained = append(retained, record)
		}
	}
	if len(retained) == len(records) {
		return nil
	}
	if err := unstructured.SetNestedSlice(endpoint.Object, retained, "spec", "endpoints"); err != nil {
		return err
	}
	return r.Update(ctx, endpoint)
}

// regionBoxIP returns the InternalIP of a box the instance's pods could be
// placed on, or "" when there is none: a Ready node matching the instance's
// node selector that is not being evacuated, the first by name so the answer is
// stable across reconciles. On a host-network region every such box runs the
// regional gateway, which forwards to the instance's pods wherever they are.
// An instance with no node selector names no pool, and so no box.
func (r *KuraInstanceReconciler) regionBoxIP(ctx context.Context, instance *kurav1alpha1.KuraInstance) (string, error) {
	if len(instance.Spec.NodeSelector) == 0 {
		return "", nil
	}
	nodes := &corev1.NodeList{}
	if err := r.List(ctx, nodes, client.MatchingLabels(instance.Spec.NodeSelector)); err != nil {
		return "", err
	}
	items := nodes.Items
	sort.Slice(items, func(i, j int) bool { return items[i].Name < items[j].Name })
	for i := range items {
		node := &items[i]
		if _, evacuating := node.Annotations[EvacuateNodeAnnotation]; evacuating || !nodeReady(node) || node.Spec.Unschedulable {
			continue
		}
		for _, address := range node.Status.Addresses {
			if address.Type == corev1.NodeInternalIP && address.Address != "" {
				return address.Address, nil
			}
		}
	}
	return "", nil
}

// instanceNodeIP returns the InternalIP of a node running one of the instance's
// pods, or "" when none is scheduled yet. On bare-metal regions the node
// InternalIP is the box's public IP, which is what both the peer host
// (self-hosted dial-in) and the customer host (per-account public DNSEndpoint)
// must resolve to.
//
// preferredPod wins when it is named and scheduled. Callers publishing a record
// for a Service that pins one pod pass that pod, so the record names the box
// actually serving the account. The replicas are usually on one box, since the
// pod affinity prefers co-location, and then every pod resolves to the same
// address; but that is a preference, not a guarantee, and for a split account
// the two answers are different boxes.
//
// The remaining order is by pod name rather than List order so the answer is
// stable across reconciles. Returning whichever pod came back first let a split
// account's record flip between boxes every reconcile.
func (r *KuraInstanceReconciler) instanceNodeIP(ctx context.Context, instance *kurav1alpha1.KuraInstance, preferredPod string) (string, error) {
	var pods corev1.PodList
	if err := r.List(ctx, &pods, client.InNamespace(instance.Namespace), client.MatchingLabels(selectorLabels(instance))); err != nil {
		return "", err
	}
	items := pods.Items
	sort.Slice(items, func(i, j int) bool { return items[i].Name < items[j].Name })

	nodeIP := func(pod *corev1.Pod) (string, error) {
		if pod.Spec.NodeName == "" {
			return "", nil
		}
		var node corev1.Node
		if err := r.Get(ctx, types.NamespacedName{Name: pod.Spec.NodeName}, &node); err != nil {
			if apierrors.IsNotFound(err) {
				return "", nil
			}
			return "", err
		}
		for _, addr := range node.Status.Addresses {
			if addr.Type == corev1.NodeInternalIP && addr.Address != "" {
				return addr.Address, nil
			}
		}
		return "", nil
	}

	if preferredPod != "" {
		for i := range items {
			if items[i].Name != preferredPod {
				continue
			}
			ip, err := nodeIP(&items[i])
			if err != nil {
				return "", err
			}
			if ip != "" {
				return ip, nil
			}
			break
		}
	}
	for i := range items {
		ip, err := nodeIP(&items[i])
		if err != nil {
			return "", err
		}
		if ip != "" {
			return ip, nil
		}
	}
	return "", nil
}

func (r *KuraInstanceReconciler) reconcileService(ctx context.Context, instance *kurav1alpha1.KuraInstance, primaryPod string) error {
	service := &corev1.Service{ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace}}
	_, err := controllerutil.CreateOrUpdate(ctx, r.Client, service, func() error {
		if err := controllerutil.SetControllerReference(instance, service, r.Scheme); err != nil {
			return err
		}
		service.Labels = labels(instance)
		service.Spec.Selector = primaryServiceSelector(instance, primaryPod)
		service.Annotations = nil
		service.Spec.Type = corev1.ServiceTypeClusterIP
		service.Spec.ExternalTrafficPolicy = ""
		service.Spec.Ports = ports()
		return nil
	})
	return err
}

// reconcileExternalService publishes the co-hosted cache port on a
// NodePort Service for clients that share a network with the node pool
// but not the pod network (see KuraInstanceSpec.ExposeNodePort).
// externalTrafficPolicy
// Local both preserves the client source IP (so ClientCIDRs NetworkPolicy
// rules can match it) and refuses traffic on nodes not hosting the
// primary pod — dispatch always pairs the port with status.NodeAddress.
func (r *KuraInstanceReconciler) reconcileExternalService(ctx context.Context, instance *kurav1alpha1.KuraInstance, primaryPod string) error {
	if !instance.Spec.ExposeNodePort {
		return r.deleteLegacyServiceIfExists(ctx, externalServiceName(instance), instance.Namespace)
	}
	service := &corev1.Service{ObjectMeta: metav1.ObjectMeta{Name: externalServiceName(instance), Namespace: instance.Namespace}}
	_, err := controllerutil.CreateOrUpdate(ctx, r.Client, service, func() error {
		if err := controllerutil.SetControllerReference(instance, service, r.Scheme); err != nil {
			return err
		}
		// Keep the NodePorts the API server already allocated:
		// rewriting ports with nodePort 0 re-allocates them, which
		// would invalidate every endpoint dispatch handed out.
		allocated := map[string]int32{}
		for _, port := range service.Spec.Ports {
			allocated[port.Name] = port.NodePort
		}
		ports := externalPorts()
		for i := range ports {
			ports[i].NodePort = allocated[ports[i].Name]
		}
		service.Labels = labels(instance)
		service.Spec.Selector = primaryServiceSelector(instance, primaryPod)
		service.Spec.Type = corev1.ServiceTypeNodePort
		service.Spec.ExternalTrafficPolicy = corev1.ServiceExternalTrafficPolicyLocal
		service.Spec.Ports = ports
		return nil
	})
	return err
}

type externalEndpoint struct {
	nodeAddress   string
	nodePortCache int32
}

// externalEndpoint resolves what NodePort clients dial: the allocated
// ports plus the Private-Network address (`tuist.dev/pn-ipv4` node
// label) of the node hosting the primary pod. Any missing link —
// unplaced pod, unlabeled node, unallocated Service — yields empty
// fields rather than an error: dispatch withholds the endpoint until
// the whole chain is up, the same contract as an unprovisioned
// instance.
func (r *KuraInstanceReconciler) externalEndpoint(ctx context.Context, instance *kurav1alpha1.KuraInstance, primaryPod string) (externalEndpoint, error) {
	if !instance.Spec.ExposeNodePort {
		return externalEndpoint{}, nil
	}

	endpoint := externalEndpoint{}
	service := &corev1.Service{}
	switch err := r.Get(ctx, types.NamespacedName{Name: externalServiceName(instance), Namespace: instance.Namespace}, service); {
	case err == nil:
		for _, port := range service.Spec.Ports {
			if port.Name == "http" {
				endpoint.nodePortCache = port.NodePort
			}
		}
	case apierrors.IsNotFound(err):
		return externalEndpoint{}, nil
	default:
		return externalEndpoint{}, err
	}

	if primaryPod == "" {
		return endpoint, nil
	}
	pod := &corev1.Pod{}
	switch err := r.Get(ctx, types.NamespacedName{Name: primaryPod, Namespace: instance.Namespace}, pod); {
	case err == nil:
	case apierrors.IsNotFound(err):
		return endpoint, nil
	default:
		return externalEndpoint{}, err
	}
	if pod.Spec.NodeName == "" {
		return endpoint, nil
	}
	node := &corev1.Node{}
	switch err := r.Get(ctx, types.NamespacedName{Name: pod.Spec.NodeName}, node); {
	case err == nil:
		endpoint.nodeAddress = node.Labels["tuist.dev/pn-ipv4"]
	case apierrors.IsNotFound(err):
	default:
		return externalEndpoint{}, err
	}
	return endpoint, nil
}

func (r *KuraInstanceReconciler) reconcileGRPCService(ctx context.Context, instance *kurav1alpha1.KuraInstance, primaryPod string) error {
	return r.deleteLegacyServiceIfExists(ctx, grpcServiceName(instance), instance.Namespace)
}

func (r *KuraInstanceReconciler) reconcilePeerService(ctx context.Context, instance *kurav1alpha1.KuraInstance, primaryPod string) error {
	return r.deleteLegacyServiceIfExists(ctx, peerServiceName(instance), instance.Namespace)
}

func (r *KuraInstanceReconciler) deleteLegacyServiceIfExists(ctx context.Context, name string, namespace string) error {
	service := &corev1.Service{}
	if err := r.Get(ctx, types.NamespacedName{Name: name, Namespace: namespace}, service); err != nil {
		if apierrors.IsNotFound(err) {
			return nil
		}
		return err
	}
	return r.Delete(ctx, service)
}

func (r *KuraInstanceReconciler) reconcilePublicIngress(ctx context.Context, instance *kurav1alpha1.KuraInstance) error {
	ingress := &networkingv1.Ingress{ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace}}
	if clientHost(instance) == "" {
		if err := r.Delete(ctx, ingress); err != nil && !apierrors.IsNotFound(err) {
			return err
		}
		return nil
	}

	_, err := controllerutil.CreateOrUpdate(ctx, r.Client, ingress, func() error {
		if err := controllerutil.SetControllerReference(instance, ingress, r.Scheme); err != nil {
			return err
		}
		ingress.Labels = labels(instance)
		ingress.Annotations = clientIngressAnnotations(instance, publicIngressAnnotations())
		ingress.Spec.IngressClassName = ptr(ingressClassName(instance))
		ingress.Spec.TLS = []networkingv1.IngressTLS{{
			Hosts:      clientHosts(instance),
			SecretName: r.publicIngressTLSSecretName(ctx, instance),
		}}

		for _, host := range stableClientHosts(instance)[len(clientHosts(instance)):] {
			secret := publicTLSSecretName(instance)
			if r.sharedTLSCoversHost(ctx, instance, host) {
				secret = r.PublicTLSSecretName
			}
			ingress.Spec.TLS = append(ingress.Spec.TLS, networkingv1.IngressTLS{Hosts: []string{host}, SecretName: secret})
		}
		ingress.Spec.Rules = []networkingv1.IngressRule{{
			Host: clientHost(instance),
			IngressRuleValue: networkingv1.IngressRuleValue{HTTP: &networkingv1.HTTPIngressRuleValue{
				Paths: []networkingv1.HTTPIngressPath{{
					Path:     "/",
					PathType: ptr(networkingv1.PathTypePrefix),
					Backend:  ingressBackend(instance.Name, "http"),
				}},
			}},
		}}
		for _, host := range stableClientHosts(instance)[1:] {
			rule := *ingress.Spec.Rules[0].DeepCopy()
			rule.Host = host
			ingress.Spec.Rules = append(ingress.Spec.Rules, rule)
		}
		return nil
	})
	return err
}

// grpcPublicPathPrefixes are the disjoint, stable URL prefixes of the gRPC
// services Kura serves on the public host: the Bazel Remote Execution and Asset APIs,
// ByteStream, and the Build Event Protocol (PublishBuildEvent). Paired with
// the use-regex annotation (see grpcIngressAnnotations) they are rendered by
// ingress-nginx as anchored regex locations
// (`location ~* "^/build\.bazel\.remote\.execution\.v2\."`), so a real method
// path such as /build.bazel.remote.execution.v2.Capabilities/GetCapabilities
// routes to the gRPC backend. A plain Prefix/ImplementationSpecific path
// would render as `location /build.bazel.remote.execution.v2./` plus an
// exact `= /build.bazel.remote.execution.v2.`, and the method path (no `/`
// after the package prefix) matches neither, falling through to the HTTP
// `/` location. Verified against ingress-nginx v1.11.8 and v1.15.1. Since
// v1.13.7 the controller escapes backslashes inside the quoted location
// (`"^/build\\.bazel\\.remote\\.execution\\.v2\\."`), which nginx unescapes
// to the same regex.
//
// The values must start with `/` (the Kubernetes Ingress API rejects a path
// that does not begin with a slash); ingress-nginx adds the leading `^`
// anchor itself when use-regex is set, so it is not — and must not be —
// included here.
//
// The Build Event Protocol prefix `/google\.devtools\.build\.v1\.` covers
// both PublishLifecycleEvent (unary) and PublishBuildToolEventStream (bidi
// streaming). Without it BEP falls through to the HTTP `/` location and
// ingress-nginx forwards h2 gRPC frames as HTTP/1 to Kura, which returns a
// 200 response with no gRPC trailers — Bazel then aborts with
// "unexpected EOS on empty DATA frame from server" and no build/test/cache
// insight events land in the analytics pipeline.
//
// Note: no gRPC health or reflection service is registered by Kura, so
// `/grpc\.` intentionally falls to the HTTP backend; add it here if Kura
// ever serves them.
var grpcPublicPathPrefixes = []string{
	`/build\.bazel\.remote\.asset\.v1\.`,
	`/build\.bazel\.remote\.execution\.v2\.`,
	`/google\.bytestream\.`,
	`/google\.devtools\.build\.v1\.`,
}

// reconcileGRPCIngress co-hosts the gRPC (Bazel REAPI) backend on the public
// host, split from the REST cache by path. ingress-nginx applies the
// backend-protocol annotation per location when two Ingresses share a host,
// so this object keeps backend-protocol: GRPC (grpc_pass/h2c) while the
// public Ingress keeps backend-protocol: HTTP (proxy_pass) on `/`. The
// public Ingress terminates TLS for the host, so this object declares no TLS
// of its own. Host equals PublicHost (not GRPCPublicHost) so existing CRs
// that still carry a legacy grpc.<host> in grpcPublicHost converge onto the
// single host as soon as this controller rolls out.
func (r *KuraInstanceReconciler) reconcileGRPCIngress(ctx context.Context, instance *kurav1alpha1.KuraInstance, pods []corev1.Pod, observed map[string]runtimeStatus, primaryPod string) error {
	ingress := &networkingv1.Ingress{ObjectMeta: metav1.ObjectMeta{Name: grpcServiceName(instance), Namespace: instance.Namespace}}
	// PrivateHost opts into the same gateway path. Without it, private
	// instances have no ingress. For gateway instances, gRPC
	// co-hosts on the client hostname, so an empty host has nowhere to
	// route — delete rather than emit an Ingress
	// with an empty host, even when the legacy GRPCPublicHost is set.
	if clientHost(instance) == "" {
		if err := r.Delete(ctx, ingress); err != nil && !apierrors.IsNotFound(err) {
			return err
		}
		return nil
	}

	_, err := controllerutil.CreateOrUpdate(ctx, r.Client, ingress, func() error {
		if err := controllerutil.SetControllerReference(instance, ingress, r.Scheme); err != nil {
			return err
		}
		ingress.Labels = labels(instance)
		ingress.Annotations = clientIngressAnnotations(instance, grpcIngressAnnotations())
		ingress.Spec.IngressClassName = ptr(ingressClassName(instance))
		ingress.Spec.TLS = nil
		// This Ingress exists so ingress-nginx renders these paths with
		// grpc_pass (backend-protocol: GRPC) instead of proxy_pass.
		servicePort := grpcIngressServicePort(pods, observed, primaryPod)
		// With no pod ready nothing is routed, so there is no evidence to act
		// on and no traffic a stale port could misroute. Keeping the port an
		// existing Ingress already names spares an instance whose pods are all
		// restarting two nginx reloads, which the regional gateway rate-limits
		// and which would otherwise delay the moment its endpoint is routable
		// again.
		if current := grpcIngressBackendPort(ingress); current != "" && !anyPodReady(pods) {
			servicePort = current
		}
		paths := make([]networkingv1.HTTPIngressPath, 0, len(grpcPublicPathPrefixes))
		for _, prefix := range grpcPublicPathPrefixes {
			paths = append(paths, networkingv1.HTTPIngressPath{
				Path:     prefix,
				PathType: ptr(networkingv1.PathTypeImplementationSpecific),
				Backend:  ingressBackend(instance.Name, servicePort),
			})
		}
		ingress.Spec.Rules = []networkingv1.IngressRule{{
			Host: clientHost(instance),
			IngressRuleValue: networkingv1.IngressRuleValue{HTTP: &networkingv1.HTTPIngressRuleValue{
				Paths: paths,
			}},
		}}
		for _, host := range stableClientHosts(instance)[1:] {
			rule := *ingress.Spec.Rules[0].DeepCopy()
			rule.Host = host
			ingress.Spec.Rules = append(ingress.Spec.Rules, rule)
		}
		return nil
	})
	return err
}

const gatewayGRPCPortEnvVar = "KURA_GATEWAY_GRPC_PORT"

// grpcIngressServicePort routes gRPC to the gRPC-only port only on evidence from
// the pods: every ready pod declares it, every ready pod with a status report
// from its current incarnation reports serving it, and the primary has such a
// report. ingress-nginx reuses pooled upstream connections by address alone, so
// gRPC and HTTP/1.1 sent to one pod port would be handed each other's
// connections. A pod's image and env are fixed for its lifetime, so a missed
// probe keeps its last report instead of reading as "does not serve the port";
// only a pod that contradicts it, or a primary never observed serving it, moves
// gRPC back to the co-hosted port, which every Kura image serves.
func grpcIngressServicePort(pods []corev1.Pod, observed map[string]runtimeStatus, primaryPod string) string {
	primaryServes := false
	for i := range pods {
		pod := &pods[i]
		if !podReady(pod) {
			continue
		}
		if !podDeclaresContainerPort(pod, "grpc", gatewayGRPCPort) {
			return "http"
		}
		status, ok := observed[pod.Name]
		if !ok {
			continue
		}
		if status.GatewayGRPCPort != gatewayGRPCPort {
			return "http"
		}
		if pod.Name == primaryPod {
			primaryServes = true
		}
	}
	if !primaryServes {
		return "http"
	}
	return "grpc"
}

func grpcIngressBackendPort(ingress *networkingv1.Ingress) string {
	for _, rule := range ingress.Spec.Rules {
		if rule.HTTP == nil {
			continue
		}
		for _, path := range rule.HTTP.Paths {
			if path.Backend.Service != nil && path.Backend.Service.Port.Name != "" {
				return path.Backend.Service.Port.Name
			}
		}
	}
	return ""
}

func anyPodReady(pods []corev1.Pod) bool {
	for i := range pods {
		if podReady(&pods[i]) {
			return true
		}
	}
	return false
}

func podDeclaresContainerPort(pod *corev1.Pod, name string, port int32) bool {
	for _, container := range pod.Spec.Containers {
		if container.Name != kuraContainerName {
			continue
		}
		for _, containerPort := range container.Ports {
			if containerPort.Name == name && containerPort.ContainerPort == port {
				return true
			}
		}
	}
	return false
}

// templateServesGatewayGRPC decides whether the pod template carries the
// gateway gRPC env var and port. Adding them changes the template, which
// restarts every pod, so they are only added alongside a change that restarts
// the pods anyway (a new StatefulSet or a new image) and kept once present.
func templateServesGatewayGRPC(existing *corev1.PodTemplateSpec, instance *kurav1alpha1.KuraInstance) bool {
	for _, container := range existing.Spec.Containers {
		if container.Name != kuraContainerName {
			continue
		}
		if container.Image != instance.Spec.Image {
			return true
		}
		for _, env := range container.Env {
			if env.Name == gatewayGRPCPortEnvVar {
				return true
			}
		}
		return false
	}
	return true
}

func ingressBackend(serviceName string, servicePortName string) networkingv1.IngressBackend {
	return networkingv1.IngressBackend{Service: &networkingv1.IngressServiceBackend{
		Name: serviceName,
		Port: networkingv1.ServiceBackendPort{Name: servicePortName},
	}}
}

func ingressClassName(instance *kurav1alpha1.KuraInstance) string {
	if strings.TrimSpace(instance.Spec.IngressClassName) != "" {
		return strings.TrimSpace(instance.Spec.IngressClassName)
	}
	return "nginx"
}

// primaryServiceSelector pins a public Service to a single pod by adding
// the StatefulSet per-pod label to the instance selector. The headless
// Service keeps the broad selector so peer replication still reaches
// every pod.
func primaryServiceSelector(instance *kurav1alpha1.KuraInstance, primaryPod string) map[string]string {
	selector := selectorLabels(instance)
	selector[podNameLabel] = primaryPod
	return selector
}

// gatewayServiceSelector pins the public peer Service to the gateway pod the
// way the public Services pin to the primary.
func gatewayServiceSelector(instance *kurav1alpha1.KuraInstance, gatewayPod string) map[string]string {
	selector := selectorLabels(instance)
	selector[podNameLabel] = gatewayPod
	return selector
}

// gatewayServiceSelectorMatches reports whether selector has the shape
// gatewayServiceSelector renders, whichever pod it names.
func gatewayServiceSelectorMatches(instance *kurav1alpha1.KuraInstance, selector map[string]string) bool {
	gatewayPod := selector[podNameLabel]
	return gatewayPod != "" && stringMapEqual(selector, gatewayServiceSelector(instance, gatewayPod))
}

// selectPrimaryPod resolves which pod the public Services should route
// to. The currently routed pod is read back from the existing Service
// selector so the choice is sticky across reconciles and survives a
// controller restart without a dedicated status field.
//
// It also returns the pods sitting on nodes marked for evacuation, so the
// gateway derivation demotes the same set rather than re-deriving it from a
// second node listing that could disagree.
func (r *KuraInstanceReconciler) selectPrimaryPod(
	ctx context.Context,
	instance *kurav1alpha1.KuraInstance,
	pods []corev1.Pod,
	samples map[string]runtimeStatus,
) (string, map[string]bool, error) {
	current := ""
	service := &corev1.Service{}
	switch err := r.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, service); {
	case err == nil:
		current = service.Spec.Selector[podNameLabel]
	case apierrors.IsNotFound(err):
	default:
		return "", nil, err
	}

	health, caughtUp := primaryPodHealthFromSamples(instance, pods, samples, time.Now())

	// A pod on a box being retired must not hold the primary role: evacuation
	// deletes it, and a Service still pointing at it has no endpoint until the
	// next reconcile repoints the selector. Demoting it here, BEFORE the
	// Services are reconciled in this same pass, is what makes the handover
	// ordered rather than a race.
	//
	// Only when something else can actually serve. If every pod is on the way
	// out there is no better primary, and dropping the role would replace a
	// short gap with no endpoint at all.
	evacuating, err := r.evacuatingPodNames(ctx, pods)
	if err != nil {
		return "", nil, err
	}
	// Prefer a fully joined member, but if every sibling is absent or
	// restarting, keep routing to a Ready serving process. Ring completeness
	// must not pin the Service to a dead primary while a survivor can serve.
	anyJoined := false
	for _, healthy := range health {
		anyJoined = anyJoined || healthy
	}
	if !anyJoined {
		for i := range pods {
			if status, fresh := samples[pods[i].Name]; fresh && podReady(&pods[i]) && runtimeStatusServing(status) {
				health[pods[i].Name] = true
			}
		}
	}
	if diskResource(instance) == kuraDiskResource {
		if evacuating == nil {
			evacuating = map[string]bool{}
		}
		for i := range pods {
			if pods[i].Annotations[lvmRebuildAnnotation] != "" {
				evacuating[pods[i].Name] = true
			}
		}
	}

	for _, pod := range pods {
		if pod.Annotations[lvmRebuildAnnotation] == "" || pod.Annotations[lvmWriteTargetAnnotation] == "" {
			continue
		}
		var intent lvmWriteTarget
		if err := json.Unmarshal([]byte(pod.Annotations[lvmWriteTargetAnnotation]), &intent); err != nil {
			return "", nil, err
		}
		if health[intent.Pod] && samples[intent.Pod].ConnectionIncarnation == intent.Target.Incarnation {
			return intent.Pod, evacuating, nil
		}
		// Do not substitute an unverified destination during a storage handoff.
		return current, evacuating, nil
	}
	// A held rollout replaces the routed primary last, and only after both
	// roles have moved to an updated, caught-up replica.
	sts := &appsv1.StatefulSet{}
	var placement map[string]bool
	switch err := r.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts); {
	case err == nil:
		for name := range primaryHandoffDemotions(sts, pods) {
			if evacuating == nil {
				evacuating = map[string]bool{}
			}
			evacuating[name] = true
		}
		placement = primaryPlacementDemotions(sts, pods)
	case !apierrors.IsNotFound(err):
		return "", nil, err
	}
	demoteEvacuatingPods(pods, health, caughtUp, evacuating)
	// An egress placement moves only the primary, under the same caught-up
	// gate, and never onto a pod evacuation just stepped off.
	demoteEvacuatingPods(pods, health, caughtUp, placement)
	return choosePrimaryPod(current, instance.Name, pods, health), evacuating, nil
}

// selectGatewayPod resolves which pod carries the region's cross-region
// replication: the Ready, non-draining pod that is not the primary, or the
// primary itself when there is none (kura/docs/replication-design.md §2.1).
// As with the primary, the current holder is read back from the selector of
// the Service that routes to it, so the role is sticky without a dedicated
// status field.
func (r *KuraInstanceReconciler) selectGatewayPod(
	ctx context.Context,
	instance *kurav1alpha1.KuraInstance,
	pods []corev1.Pod,
	samples map[string]runtimeStatus,
	primaryPod string,
	evacuating map[string]bool,
) (string, error) {
	current := ""
	service := &corev1.Service{}
	switch err := r.Get(ctx, types.NamespacedName{Name: instancePublicPeerServiceName(instance), Namespace: instance.Namespace}, service); {
	case err == nil:
		current = service.Spec.Selector[podNameLabel]
	case apierrors.IsNotFound(err):
	default:
		return "", err
	}
	return chooseGatewayPod(current, primaryPod, pods, gatewayEligibleFromSamples(pods, samples, evacuating)), nil
}

// gatewayEligibleFromSamples marks the pods that may hold the gateway role:
// Ready, not reported draining by the runtime, and not on a node marked for
// evacuation. Readiness alone is not enough because the drain overlap keeps a
// pod Ready while it hands off, and a role given to it evaporates seconds
// later. A pod that could not be sampled has only its readiness as evidence.
//
// A pod on an evacuating node is Ready, not draining and has no deletion
// timestamp right up until this same reconcile pass deletes it, so nothing in
// the runtime report distinguishes it — but it is precisely the pod primary
// selection has just stepped off, which under the complement rule makes it the
// obvious gateway. Designating it violates INV-5 the same way a draining pod
// does (kura/docs/replication-design.md §7), only over minutes rather than
// seconds.
//
// Unlike the primary's demotion this is unconditional, with no "only when
// something else can serve" gate. The gateway has a fallback the primary does
// not: chooseGatewayPod names the primary when nothing else is eligible, so
// excluding every evacuating pod still publishes a gateway (INV-3) and lands
// the role on the replica that leaves last. Gating it would instead deadlock
// the evacuation sequence, because the standby that has to move first is
// exactly the pod the complement rule names.
func gatewayEligibleFromSamples(pods []corev1.Pod, samples map[string]runtimeStatus, evacuating map[string]bool) map[string]bool {
	eligible := map[string]bool{}
	for i := range pods {
		if !podReady(&pods[i]) {
			continue
		}
		if evacuating[pods[i].Name] {
			continue
		}
		if status, ok := samples[pods[i].Name]; ok && status.State == "draining" {
			continue
		}
		eligible[pods[i].Name] = true
	}
	return eligible
}

func (r *KuraInstanceReconciler) instancePods(ctx context.Context, instance *kurav1alpha1.KuraInstance) ([]corev1.Pod, error) {
	pods := &corev1.PodList{}
	if err := r.List(ctx, pods, client.InNamespace(instance.Namespace), client.MatchingLabels(selectorLabels(instance))); err != nil {
		return nil, err
	}
	return pods.Items, nil
}

// evacuatingPodNames lists the instance's pods sitting on nodes annotated for
// evacuation.
//
// Both role derivations read it, from one node listing, so the primary and the
// gateway demote the same pods. Deriving them separately is what let the
// gateway land on exactly the pod the primary had just stepped off.
func (r *KuraInstanceReconciler) evacuatingPodNames(ctx context.Context, pods []corev1.Pod) (map[string]bool, error) {
	scheduled := false
	for i := range pods {
		if pods[i].Spec.NodeName != "" {
			scheduled = true
			break
		}
	}
	if !scheduled {
		return nil, nil
	}

	nodes := &corev1.NodeList{}
	if err := r.List(ctx, nodes); err != nil {
		return nil, err
	}
	leaving := map[string]bool{}
	for i := range nodes.Items {
		if _, marked := nodes.Items[i].Annotations[EvacuateNodeAnnotation]; marked {
			leaving[nodes.Items[i].Name] = true
		}
	}
	if len(leaving) == 0 {
		return nil, nil
	}

	evacuating := map[string]bool{}
	for i := range pods {
		if leaving[pods[i].Spec.NodeName] {
			evacuating[pods[i].Name] = true
		}
	}
	return evacuating, nil
}

// demoteEvacuatingPods marks pods on nodes annotated for evacuation as
// unroutable, so primary selection hands the role to a pod that is staying.
// A no-op unless some pod outside the evacuating set is healthy enough to take
// over.
func demoteEvacuatingPods(pods []corev1.Pod, health, caughtUp, evacuating map[string]bool) {
	if len(evacuating) == 0 {
		return
	}

	// A successor has to be able to serve AND have the content to serve. Moving
	// the role to a pod that is still filling gives the account a cold cache
	// with none of the outage a bad handover would cause, which is the failure
	// that looks like success and so is worth gating on explicitly.
	staying := false
	for i := range pods {
		name := pods[i].Name
		if health[name] && caughtUp[name] && !evacuating[name] {
			staying = true
			break
		}
	}
	if !staying {
		return
	}
	for name := range evacuating {
		delete(health, name)
	}
}

// sampleRuntimeStatuses polls /status/rollout on every pod backing the
// instance — including not-ready ones, since the endpoint keeps answering
// while a pod bootstraps or drains and a sick standby is exactly what the
// rollout-health aggregate exists to surface. Fresh reports are folded into
// the per-pod sample cache (reset-clamping the monotone counters) and
// returned; pods that could not be sampled this tick keep their cached
// last-known report for the aggregate, with its old timestamp.
func (r *KuraInstanceReconciler) sampleRuntimeStatuses(
	ctx context.Context,
	instance *kurav1alpha1.KuraInstance,
	pods []corev1.Pod,
) map[string]runtimeStatus {
	statusClient := r.runtimeStatusClient(instance)

	// Each poll is a round trip to the pod's region, so they run together.
	type poll struct {
		status runtimeStatus
		err    error
	}
	polls := make([]poll, len(pods))
	var polling sync.WaitGroup
	for i := range pods {
		polling.Go(func() {
			polls[i].status, polls[i].err = statusClient.Status(ctx, pods[i])
		})
	}
	waited := time.Now()
	polling.Wait()
	timeCall(ctx, statusPollWaitTiming, waited)

	fresh := map[string]runtimeStatus{}
	uids := map[string]types.UID{}
	for i := range pods {
		status, err := polls[i].status, polls[i].err
		if err != nil {
			log.FromContext(ctx).V(1).Info("failed to read Kura pod rollout status", "pod", pods[i].Name, "error", err)
		}
		observation, observed := observedRuntimeStatus(status, err)
		if !observed {
			continue
		}
		fresh[pods[i].Name] = observation
		uids[pods[i].Name] = pods[i].UID
	}

	now := time.Now()

	r.podSamplesMu.Lock()
	defer r.podSamplesMu.Unlock()
	if r.podSamples == nil {
		r.podSamples = map[types.NamespacedName]map[string]*podRuntimeSample{}
	}
	key := types.NamespacedName{Namespace: instance.Namespace, Name: instance.Name}
	samples := r.podSamples[key]
	if samples == nil {
		samples = map[string]*podRuntimeSample{}
		r.podSamples[key] = samples
	}
	for name, status := range fresh {
		if status.invalidObservation {
			continue
		}
		sample := samples[name]
		if sample == nil {
			sample = &podRuntimeSample{}
			samples[name] = sample
		}
		sample.observe(status, now)
		sample.podUID = uids[name]
	}
	// A pod that no longer exists stops contributing: its counters leave the
	// aggregate (the consumer clamps decreases to no-growth) and its stale
	// timestamp stops pinning SampledAt.
	current := map[string]bool{}
	for i := range pods {
		current[pods[i].Name] = true
	}
	for name := range samples {
		if !current[name] {
			delete(samples, name)
		}
	}

	return fresh
}

// retainedRuntimeStatuses returns each pod's latest status report from its
// current incarnation, whether or not the probe answered this pass.
func (r *KuraInstanceReconciler) retainedRuntimeStatuses(instance *kurav1alpha1.KuraInstance, pods []corev1.Pod) map[string]runtimeStatus {
	r.podSamplesMu.Lock()
	defer r.podSamplesMu.Unlock()
	samples := r.podSamples[types.NamespacedName{Namespace: instance.Namespace, Name: instance.Name}]
	retained := map[string]runtimeStatus{}
	for i := range pods {
		if sample := samples[pods[i].Name]; sample != nil && sample.podUID == pods[i].UID {
			retained[pods[i].Name] = sample.status
		}
	}
	return retained
}

func (r *KuraInstanceReconciler) forgetPodSamples(instance *kurav1alpha1.KuraInstance) {
	r.podSamplesMu.Lock()
	defer r.podSamplesMu.Unlock()
	delete(r.podSamples, types.NamespacedName{Namespace: instance.Namespace, Name: instance.Name})
}

// primaryPodHealth samples the runtime statuses and derives routability in
// one call. The reconcile loop instead samples once via
// sampleRuntimeStatuses and reuses the result for both primary selection and
// the rollout-health aggregate.
func (r *KuraInstanceReconciler) primaryPodHealth(
	ctx context.Context,
	instance *kurav1alpha1.KuraInstance,
	pods []corev1.Pod,
) (map[string]bool, map[string]bool) {
	return primaryPodHealthFromSamples(instance, pods, r.sampleRuntimeStatuses(ctx, instance, pods), time.Now())
}

// Age-gated Kubernetes readiness is only the FALLBACK, used when the runtime
// status endpoint is unreachable for every pod: without the runtime's own
// catch-up signal we keep the minPrimaryPodAge buffer so a pod that is still
// filling isn't promoted. When the runtime status IS reachable it supersedes
// this, and the runtime-confirmed path does NOT age-gate — which is what lets
// a freshly-rolled but caught-up standby be promoted immediately, making a
// rolling deploy gapless instead of waiting out the 10-minute age with no
// eligible primary. The runtime status is therefore probed for every Ready
// pod, not just the age-eligible ones.
//
// Note that Ready+serving is NOT proof of a completed catch-up. It once was
// (is_serving required bootstrapped_peers == known_peers), but readiness now
// latches at a ring-fullness threshold or when the initial backfill cycle
// settles, and a cycle settles even when a peer stays unreachable. A pod that
// reports serving can therefore still be filling, or be cold on an empty
// volume whose only peer is down. Ring members and the writer lock below are
// what this gate actually rests on; `backfill_initial_cycle` on
// /status/rollout is the completeness signal, and it is deliberately not
// consumed for routability (see the region-move note in kura/README.md); it
// is reported separately as caughtUp for the callers that need it.
func primaryPodHealthFromSamples(
	instance *kurav1alpha1.KuraInstance,
	pods []corev1.Pod,
	samples map[string]runtimeStatus,
	now time.Time,
) (map[string]bool, map[string]bool) {
	fallbackReady := map[string]bool{}
	runtimeHealthy := map[string]bool{}
	// caughtUp is reported separately from routability because they answer
	// different questions. Routable means a pod can serve; caught up means it
	// has the content to serve WELL. Primary selection rightly moves on the
	// first, since a rolling deploy has to promote quickly; handing traffic to a
	// pod during an evacuation additionally wants the second, or the handover is
	// warm in name only.
	caughtUp := map[string]bool{}
	runtimeStatuses := 0
	for i := range pods {
		if !podReady(&pods[i]) {
			continue
		}
		if podOldEnoughForPrimary(&pods[i], now, replicas(instance)) {
			fallbackReady[pods[i].Name] = true
		}
		status, ok := samples[pods[i].Name]
		if !ok || status.invalidObservation {
			continue
		}
		runtimeStatuses++
		runtimeHealthy[pods[i].Name] = runtimeStatusRoutable(status, replicas(instance))
		caughtUp[pods[i].Name] = status.BackfillInitialCycle == backfillCycleComplete
	}

	if runtimeStatuses == 0 {
		// No runtime status anywhere means no catch-up evidence either, and a
		// guess is not evidence: leave caughtUp empty so demotion holds.
		return fallbackReady, map[string]bool{}
	}
	return runtimeHealthy, caughtUp
}

// peerRoles publishes the resolved roles keyed by the KURA_NODE_URL each pod
// registers with the server: one entry per expected ordinal plus any surplus
// pod still present, so the server can hand every node its own role and its
// peers' from one document (kura/docs/replication-design.md §2.2). Expected
// ordinals are listed even before their pod exists because the primary
// defaults to ordinal 0 before any pod is routable.
func peerRoles(instance *kurav1alpha1.KuraInstance, pods []corev1.Pod, primaryPod, gatewayPod string) []kurav1alpha1.KuraInstancePeerRole {
	names := map[string]bool{}
	for ordinal := int32(0); ordinal < replicas(instance); ordinal++ {
		names[fmt.Sprintf("%s-%d", instance.Name, ordinal)] = true
	}
	for i := range pods {
		names[pods[i].Name] = true
	}
	ordered := make([]string, 0, len(names))
	for name := range names {
		ordered = append(ordered, name)
	}
	sort.Slice(ordered, func(i, j int) bool {
		left, _ := podOrdinalSuffix(ordered[i])
		right, _ := podOrdinalSuffix(ordered[j])
		if left != right {
			return left < right
		}
		return ordered[i] < ordered[j]
	})
	scheduled := make(map[string]string, len(pods))
	for i := range pods {
		scheduled[pods[i].Name] = pods[i].Spec.NodeName
	}
	roles := make([]kurav1alpha1.KuraInstancePeerRole, 0, len(ordered))
	for _, name := range ordered {
		roles = append(roles, kurav1alpha1.KuraInstancePeerRole{
			NodeURL: podNodeURL(instance, name),
			Gateway: name == gatewayPod,
			Primary: name == primaryPod,
			Node:    scheduled[name],
		})
	}
	return roles
}

// publishPeerRoles writes status.peerRoles on a pass that returns before the
// full status update at the end of Reconcile.
//
// The storage-lifecycle paths hold the reconcile for as long as each ordinal
// takes to rebuild and bootstrap, and the server hands every node its own role
// and its peers' from this document. Left at its pre-rebuild answer it names a
// pod the same pass has deleted, so nodes address replication at an address
// that is gone for the length of the rebuild rather than for a requeue.
//
// Only the roles are republished: phase, message and the rollout aggregate are
// reported from a full pass and a rebuild is not one.
func (r *KuraInstanceReconciler) publishPeerRoles(
	ctx context.Context,
	instance *kurav1alpha1.KuraInstance,
	pods []corev1.Pod,
	primaryPod, gatewayPod string,
) error {
	roles := peerRoles(instance, pods, primaryPod, gatewayPod)
	if peerRolesEqual(instance.Status.PeerRoles, roles) {
		return nil
	}
	instance.Status.PeerRoles = roles
	return r.Status().Update(ctx, instance)
}

// publishResizeStatus is publishPeerRoles for the resize path's early return,
// which skips the full status write. While every replacement the resize needs
// is held (a colocated standby with no host that has room for it), the resize
// stays in flight indefinitely and a requested image never reaches the pods:
// that is an image waiting on an operator, like SpreadUnplaceable, so it is
// published as ReplicaMoveHeld and the rollout gate leaves the server out of
// convergence instead of pausing the fleet at the wave deadline. The hold is
// set only while no other hold applies, and cleared once the move proceeds or
// the image is observed. An operator's pause stops the resize here too, so
// OperatorHold is published and withdrawn on this path as on a full pass.
func (r *KuraInstanceReconciler) publishResizeStatus(
	ctx context.Context,
	instance *kurav1alpha1.KuraInstance,
	pods []corev1.Pod,
	primaryPod, gatewayPod string,
) error {
	key := types.NamespacedName{Namespace: instance.Namespace, Name: instance.Name}
	r.heldRebuildsMu.Lock()
	reason, stalled := r.stalledMoves[key]
	r.heldRebuildsMu.Unlock()

	sts := &appsv1.StatefulSet{}
	if err := r.Get(ctx, key, sts); err != nil && !apierrors.IsNotFound(err) {
		return err
	}

	hold, message := instance.Status.ImageHold, instance.Status.Message
	if hold == imageHoldOperator {
		hold = ""
	}
	imagePending := instance.Status.ObservedImage != instance.Spec.Image
	waiting := stalled && imagePending
	switch {
	case imagePending && operatorImageHeld(sts):
		hold = imageHoldOperator
		message = fmt.Sprintf("Requested image %s waits on an operator's pause", instance.Spec.Image)
	case waiting && (hold == "" || hold == imageHoldReplicaMoveHeld):
		hold = imageHoldReplicaMoveHeld
		message = fmt.Sprintf("Requested image %s waits on a held replica move (%s); a host in the pool needs room for the standby, or the spread must be dropped", instance.Spec.Image, reason)
	case !waiting && hold == imageHoldReplicaMoveHeld:
		hold = ""
	}

	roles := peerRoles(instance, pods, primaryPod, gatewayPod)
	if peerRolesEqual(instance.Status.PeerRoles, roles) && hold == instance.Status.ImageHold && message == instance.Status.Message {
		return nil
	}
	instance.Status.PeerRoles = roles
	instance.Status.ImageHold = hold
	instance.Status.Message = message
	return r.Status().Update(ctx, instance)
}

func peerRolesEqual(left, right []kurav1alpha1.KuraInstancePeerRole) bool {
	if len(left) != len(right) {
		return false
	}
	for i := range left {
		if left[i] != right[i] {
			return false
		}
	}
	return true
}

// aggregateRolloutHealth folds the per-pod sample cache into the status
// aggregate. Per-field semantics are documented on the API type. Pods that
// answered a previous reconcile but not this one contribute their last-known
// report with its old timestamp, so the oldest-sample rule surfaces them as
// stale instead of dropping them from the conjunctions.
func (r *KuraInstanceReconciler) aggregateRolloutHealth(
	instance *kurav1alpha1.KuraInstance,
	pods []corev1.Pod,
) *kurav1alpha1.KuraInstanceRolloutHealth {
	expected := replicas(instance)

	r.podSamplesMu.Lock()
	defer r.podSamplesMu.Unlock()
	samples := r.podSamples[types.NamespacedName{Namespace: instance.Namespace, Name: instance.Name}]

	health := &kurav1alpha1.KuraInstanceRolloutHealth{ExpectedPods: expected}
	var oldest time.Time
	var ringMembers int
	var ringFingerprints []string
	ringConsistent := true
	backfillDegraded := false
	allReady := true
	allServing := true
	for i := range pods {
		sample := samples[pods[i].Name]
		if sample == nil {
			continue
		}
		// The runtime's generation is a process-local change counter, so
		// absolute values never agree across pods. The ring fingerprint (a
		// digest of the sorted member identities) is the comparable
		// mesh-view signal: equal ring sizes alone cannot prove the views
		// match — three pods can each see two members from different peer
		// subsets. Runtimes predating the fingerprint contribute only the
		// size comparison until the fleet catches up.
		if sample.status.RingFingerprint != "" {
			ringFingerprints = append(ringFingerprints, sample.status.RingFingerprint)
		}
		if health.SampledPods == 0 {
			ringMembers = sample.status.RingMembers
		} else if sample.status.RingMembers != ringMembers {
			ringConsistent = false
		}
		health.SampledPods++
		allReady = allReady && sample.status.Ready
		allServing = allServing && sample.status.State == "serving"
		health.BackfillingPeers += sample.status.BackfillingPeers
		health.BackfillBudgetExhaustedPeers += sample.status.BackfillBudgetExhaustedRealPeers
		if sample.status.BackfillInitialCycle == backfillCycleDegraded {
			backfillDegraded = true
		}
		health.FDTimeoutCount += int64(sample.clampedFDTimeouts())
		health.PeerConnectionFailures += int64(sample.clampedPeerFailures())
		if sample.status.MemoryPressureState > health.MemoryPressureState {
			health.MemoryPressureState = sample.status.MemoryPressureState
		}
		if oldest.IsZero() || sample.sampledAt.Before(oldest) {
			oldest = sample.sampledAt
		}
	}
	// A mismatch between any two fingerprinted pods is a true
	// inconsistency, whatever the rest of the fleet reports.
	for i := 1; i < len(ringFingerprints); i++ {
		if ringFingerprints[i] != ringFingerprints[0] {
			ringConsistent = false
			break
		}
	}
	// The conjunctions require every expected pod to have a report: a pod
	// that exists but cannot be sampled, or a replica that never came up,
	// reads as unhealthy rather than silently narrowing the aggregate to
	// the pods that happened to answer. `>=` rather than `==` because a
	// scale-down leaves the retired ordinal answering /status/rollout for a
	// while, and counting more reports than replicas is not a reason to call
	// a healthy instance unready — which is how the Elixir gate would read
	// it, resetting the soak clock for the whole drain window. It also
	// matches how that gate writes the same comparison.
	sampledAll := health.SampledPods >= expected
	health.Ready = sampledAll && allReady
	health.Serving = sampledAll && allServing
	health.RingConsistent = sampledAll && ringConsistent
	health.BackfillDegraded = backfillDegraded
	if !oldest.IsZero() {
		t := metav1.NewTime(oldest.UTC())
		health.SampledAt = &t
	}
	return health
}

func defaultRuntimeStatusClient() RuntimeStatusClient {
	return &httpRuntimeStatusClient{client: &http.Client{Timeout: runtimeStatusTimeout}}
}

// runtimeStatusClient picks how an instance's pods are sampled: by pod IP,
// or through the API server for pods on a node-local network the controller
// cannot route to.
func (r *KuraInstanceReconciler) runtimeStatusClient(instance *kurav1alpha1.KuraInstance) RuntimeStatusClient {
	if instance.Spec.NodeLocalNetwork != nil {
		if r.NodeLocalRuntimeStatusClient != nil {
			return timedRuntimeStatusClient{r.NodeLocalRuntimeStatusClient}
		}
		return unavailableRuntimeStatusClient{reason: "no API server port-forward client is configured for node-local instances"}
	}
	if r.RuntimeStatusClient != nil {
		return timedRuntimeStatusClient{r.RuntimeStatusClient}
	}
	return timedRuntimeStatusClient{defaultRuntimeStatusClient()}
}

func (c *httpRuntimeStatusClient) Status(ctx context.Context, pod corev1.Pod) (runtimeStatus, error) {
	if pod.Status.PodIP == "" {
		return runtimeStatus{}, fmt.Errorf("pod has no IP")
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, fmt.Sprintf("http://%s:%d/status/rollout", pod.Status.PodIP, httpPort), nil)
	if err != nil {
		return runtimeStatus{}, err
	}
	response, err := c.client.Do(request)
	if err != nil {
		return runtimeStatus{}, err
	}
	return decodeRuntimeStatus(response)
}

func runtimeStatusServing(status runtimeStatus) bool {
	return status.Ready && status.State == "serving" && status.WriterLockOwned
}

func runtimeStatusRoutable(status runtimeStatus, replicas int32) bool {
	return runtimeStatusServing(status) && status.RingMembers >= requiredPrimaryRingMembers(replicas)
}

func requiredPrimaryRingMembers(replicas int32) int {
	if replicas <= 1 {
		return 1
	}
	return 2
}

// choosePrimaryPod picks the pod the public Services route to. It is
// sticky: the current primary is kept while it stays routable so a
// recovered lower-ordinal pod does not steal traffic back, because every
// handoff costs a brief read-after-write inconsistency window during
// async replication catch-up and we want to minimise them. Otherwise it
// falls to the lowest-ordinal routable pod, and before any pod is
// routable it defaults to ordinal 0 so the Service has a stable selector.
func choosePrimaryPod(current, instanceName string, pods []corev1.Pod, routable map[string]bool) string {
	if routable == nil {
		routable = map[string]bool{}
		for i := range pods {
			if podReady(&pods[i]) {
				routable[pods[i].Name] = true
			}
		}
	}

	if current != "" && routable[current] {
		return current
	}

	best := ""
	bestOrdinal := -1
	for name, ok := range routable {
		if !ok {
			continue
		}
		ordinal, ok := podOrdinal(name, instanceName)
		if !ok {
			continue
		}
		if best == "" || ordinal < bestOrdinal {
			best = name
			bestOrdinal = ordinal
		}
	}
	if best != "" {
		return best
	}

	if current != "" {
		return current
	}
	return fmt.Sprintf("%s-0", instanceName)
}

// chooseGatewayPod derives the gateway from the primary instead of keeping a
// second designation: the lowest-ordinal eligible pod that is not the
// primary, else the primary itself so the region never loses the role. It is
// sticky the way choosePrimaryPod is — the current holder keeps the role
// while it stays eligible and is not the primary, so a recovered
// lower-ordinal pod does not take it back — but it moves off the primary as
// soon as a standby is eligible, since carrying cross-region work off the
// node that serves clients is the point of the role.
func chooseGatewayPod(current, primary string, pods []corev1.Pod, eligible map[string]bool) string {
	if current != "" && current != primary && eligible[current] {
		return current
	}

	best := ""
	bestOrdinal := -1
	for i := range pods {
		name := pods[i].Name
		if name == primary || !eligible[name] {
			continue
		}
		ordinal, ok := podOrdinalSuffix(name)
		if !ok {
			continue
		}
		if best == "" || ordinal < bestOrdinal {
			best = name
			bestOrdinal = ordinal
		}
	}
	if best != "" {
		return best
	}
	return primary
}

// podOrdinalSuffix parses the StatefulSet ordinal off a pod name without the
// instance name, which the role derivation does not carry.
func podOrdinalSuffix(podName string) (int, bool) {
	index := strings.LastIndex(podName, "-")
	if index < 0 {
		return 0, false
	}
	ordinal, err := strconv.Atoi(podName[index+1:])
	if err != nil {
		return 0, false
	}
	return ordinal, true
}

func podReady(pod *corev1.Pod) bool {
	if pod.DeletionTimestamp != nil {
		return false
	}
	for _, condition := range pod.Status.Conditions {
		if condition.Type == corev1.PodReady {
			return condition.Status == corev1.ConditionTrue
		}
	}
	return false
}

func podOldEnoughForPrimary(pod *corev1.Pod, now time.Time, replicas int32) bool {
	if replicas <= 1 || pod.CreationTimestamp.IsZero() {
		return true
	}
	return now.Sub(pod.CreationTimestamp.Time) >= minPrimaryPodAge
}

func podOrdinal(podName, instanceName string) (int, bool) {
	prefix := instanceName + "-"
	if !strings.HasPrefix(podName, prefix) {
		return 0, false
	}
	ordinal, err := strconv.Atoi(strings.TrimPrefix(podName, prefix))
	if err != nil {
		return 0, false
	}
	return ordinal, true
}

// publicIngressServesSharedTLS reads back the live Ingress. The per-instance
// certificate is retired against this rather than against the write issued
// earlier in the same pass, so the Secret ingress-nginx is serving is never
// the one deleted.
func (r *KuraInstanceReconciler) publicIngressServesSharedTLS(ctx context.Context, instance *kurav1alpha1.KuraInstance) bool {
	if !r.sharedTLSCoversAllHosts(ctx, instance) {
		return false
	}
	ingress := &networkingv1.Ingress{}
	if err := r.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, ingress); err != nil {
		return false
	}
	for _, tls := range ingress.Spec.TLS {
		if tls.SecretName == r.PublicTLSSecretName {
			return true
		}
	}
	return false
}

// reconcilePublicCertificate provisions a cert-manager Certificate for
// the regional Kura ingress that terminates public HTTPS. Deletes any
// existing Certificate when no client host is configured or GRPCClusterIssuer
// is unset, so a public→private flip without a private gateway does
// not leak the Certificate (and the cert-manager-rotated leaf Secret)
// after the matching Ingress is torn down.
//
// An instance whose Ingress has moved onto the shared wildcard has its
// Certificate deleted, which stops the renewal it would otherwise spend
// against the ACME per-registered-domain limit every 60 days. Its issued
// Secret is deliberately left in place: nothing references it, ingress-nginx
// watches Ingresses and Secrets independently so deleting it races that
// controller's own view of the cutover, and keeping it is what makes the
// cutover reversible. Recreating the Certificate over a still-valid Secret
// adopts it rather than ordering again.
// cert-manager must be installed in the cluster before --grpc-cluster-issuer is set.
func (r *KuraInstanceReconciler) reconcilePublicCertificate(ctx context.Context, instance *kurav1alpha1.KuraInstance) error {
	cert := &unstructured.Unstructured{}
	cert.SetGroupVersionKind(certificateGVK())
	cert.SetName(publicTLSSecretName(instance))
	cert.SetNamespace(instance.Namespace)

	if r.publicIngressServesSharedTLS(ctx, instance) {
		return r.deleteIfExists(ctx, cert)
	}

	if r.GRPCClusterIssuer == "" || clientHost(instance) == "" {
		if err := r.Delete(ctx, cert); err != nil && !apierrors.IsNotFound(err) {
			return client.IgnoreNotFound(err)
		}
		return nil
	}

	// The Ingress write from this same pass may not have reached the cache the
	// retire above reads, so issuance is gated on the wildcard itself. Reusing
	// the read-back there would order a certificate for a host the wildcard
	// already covers.
	if r.sharedTLSCoversAllHosts(ctx, instance) {
		return nil
	}

	_, err := controllerutil.CreateOrUpdate(ctx, r.Client, cert, func() error {
		if err := controllerutil.SetControllerReference(instance, cert, r.Scheme); err != nil {
			return err
		}
		cert.SetLabels(labels(instance))
		spec := map[string]any{
			"secretName": publicTLSSecretName(instance),
			"dnsNames":   dnsNames(stableClientHosts(instance)...),
			"issuerRef": map[string]any{
				"name": r.GRPCClusterIssuer,
				"kind": "ClusterIssuer",
			},
			"privateKey": map[string]any{
				"algorithm":      "ECDSA",
				"size":           int64(256),
				"rotationPolicy": "Always",
			},
		}
		return unstructured.SetNestedField(cert.Object, spec, "spec")
	})
	return err
}

// retireLegacyGRPCCertificate removes the dedicated per-host gRPC
// certificate left over from before the single-host migration. gRPC now
// co-hosts on the public host (see reconcileGRPCIngress), so the public
// Certificate/Secret already covers it and no dedicated <name>-grpc-tls
// certificate is provisioned. cert-manager does not garbage-collect the
// issued Secret when its Certificate is deleted, so the Secret is removed
// explicitly. Get-before-Delete keeps a converged reconcile read-only
// (the Gets are served from the controller-runtime cache) instead of
// issuing DELETE writes on every loop forever.
//
// TODO(kura single-host migration): once every environment has converged
// (no <name>-grpc-tls Certificate or Secret remains anywhere), drop the
// call from Reconcile and delete this function.
func (r *KuraInstanceReconciler) retireLegacyGRPCCertificate(ctx context.Context, instance *kurav1alpha1.KuraInstance) error {
	cert := &unstructured.Unstructured{}
	cert.SetGroupVersionKind(certificateGVK())
	cert.SetName(grpcTLSSecretName(instance))
	cert.SetNamespace(instance.Namespace)
	if err := r.deleteIfExists(ctx, cert); err != nil {
		return err
	}

	secret := &corev1.Secret{ObjectMeta: metav1.ObjectMeta{Name: grpcTLSSecretName(instance), Namespace: instance.Namespace}}
	return r.deleteIfExists(ctx, secret)
}

// deleteIfExists deletes obj when present, treating a missing object (on
// either the cache read or the delete) as success.
func (r *KuraInstanceReconciler) deleteIfExists(ctx context.Context, obj client.Object) error {
	if err := r.Get(ctx, client.ObjectKeyFromObject(obj), obj); err != nil {
		return client.IgnoreNotFound(err)
	}
	if err := r.Delete(ctx, obj); err != nil {
		return client.IgnoreNotFound(err)
	}
	return nil
}

func (r *KuraInstanceReconciler) reconcilePeerTLSSecret(ctx context.Context, instance *kurav1alpha1.KuraInstance) error {
	// An externally supplied secret is owned outside the controller.
	if instance.Spec.PeerTLSSecretName != "" {
		return nil
	}

	// The pod always mounts a peer TLS secret for the internal mTLS port.
	// Mesh instances are signed by the shared per-account CA so the
	// account's pods authenticate each other across regions; non-mesh
	// instances keep a self-signed per-instance CA that only secures
	// peering among their own replicas.
	var caCert *x509.Certificate
	var caKey *ecdsa.PrivateKey
	var caCertPEM []byte
	if meshManagedPeerTLS(instance) {
		var err error
		caCert, caKey, caCertPEM, err = r.reconcileAccountPeerCA(ctx, instance)
		if err != nil {
			return err
		}
	}

	secret := &corev1.Secret{ObjectMeta: metav1.ObjectMeta{Name: peerTLSSecretName(instance), Namespace: instance.Namespace}}
	_, err := controllerutil.CreateOrUpdate(ctx, r.Client, secret, func() error {
		if err := controllerutil.SetControllerReference(instance, secret, r.Scheme); err != nil {
			return err
		}
		secret.Labels = labels(instance)
		secret.Type = corev1.SecretTypeOpaque
		if peerTLSSecretDataValid(secret.Data, instance, caCertPEM) {
			return nil
		}
		var data map[string][]byte
		var genErr error
		if caCertPEM != nil {
			data, genErr = generatePeerLeafSecretData(instance, caCert, caKey, caCertPEM)
		} else {
			data, genErr = generateSelfSignedPeerTLSSecretData(instance)
		}
		if genErr != nil {
			return genErr
		}
		secret.Data = data
		return nil
	})
	return err
}

// reconcileAccountPeerCA ensures the per-account peer CA secret exists and
// returns the parsed CA. The CA is shared by every instance of the account,
// so an account's pods can mutually authenticate while a leaf signed by a
// different account's CA fails the handshake. It carries no owner reference:
// deleting one instance must never revoke the CA the account's other
// instances depend on.
func (r *KuraInstanceReconciler) reconcileAccountPeerCA(ctx context.Context, instance *kurav1alpha1.KuraInstance) (*x509.Certificate, *ecdsa.PrivateKey, []byte, error) {
	secret := &corev1.Secret{ObjectMeta: metav1.ObjectMeta{Name: accountPeerCASecretName(instance), Namespace: instance.Namespace}}
	_, err := controllerutil.CreateOrUpdate(ctx, r.Client, secret, func() error {
		secret.Labels = map[string]string{
			"app.kubernetes.io/name":       "kura",
			"app.kubernetes.io/managed-by": "kura-controller",
			"tuist.dev/account":            instance.Spec.AccountHandle,
		}
		secret.Type = corev1.SecretTypeOpaque
		if accountPeerCADataValid(secret.Data) {
			return nil
		}
		data, err := generateAccountPeerCAData(instance)
		if err != nil {
			return err
		}
		secret.Data = data
		return nil
	})
	if err != nil {
		return nil, nil, nil, err
	}
	return parseAccountPeerCA(secret.Data)
}

func accountPeerCADataValid(data map[string][]byte) bool {
	if len(data[peerCACertFile]) == 0 || len(data[peerCAKeyFile]) == 0 {
		return false
	}
	cert, key, _, err := parseAccountPeerCA(data)
	if err != nil {
		return false
	}
	return cert.IsCA && key != nil && time.Now().UTC().Before(cert.NotAfter)
}

func parseAccountPeerCA(data map[string][]byte) (*x509.Certificate, *ecdsa.PrivateKey, []byte, error) {
	caCertPEM := data[peerCACertFile]
	certBlock, _ := pem.Decode(caCertPEM)
	if certBlock == nil || certBlock.Type != "CERTIFICATE" {
		return nil, nil, nil, fmt.Errorf("account peer CA certificate is not valid PEM")
	}
	caCert, err := x509.ParseCertificate(certBlock.Bytes)
	if err != nil {
		return nil, nil, nil, fmt.Errorf("parse account peer CA certificate: %w", err)
	}
	keyBlock, _ := pem.Decode(data[peerCAKeyFile])
	if keyBlock == nil {
		return nil, nil, nil, fmt.Errorf("account peer CA key is not valid PEM")
	}
	parsedKey, err := x509.ParsePKCS8PrivateKey(keyBlock.Bytes)
	if err != nil {
		return nil, nil, nil, fmt.Errorf("parse account peer CA key: %w", err)
	}
	caKey, ok := parsedKey.(*ecdsa.PrivateKey)
	if !ok {
		return nil, nil, nil, fmt.Errorf("account peer CA key is not an ECDSA key")
	}
	return caCert, caKey, caCertPEM, nil
}

func generateAccountPeerCAData(instance *kurav1alpha1.KuraInstance) (map[string][]byte, error) {
	caKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, fmt.Errorf("generate account peer CA key: %w", err)
	}
	now := time.Now().UTC()
	caTemplate := &x509.Certificate{
		SerialNumber:          randomSerialNumber(),
		Subject:               pkix.Name{CommonName: "kura " + instance.Spec.AccountHandle + " peer CA"},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.AddDate(10, 0, 0),
		KeyUsage:              x509.KeyUsageCertSign | x509.KeyUsageCRLSign,
		BasicConstraintsValid: true,
		IsCA:                  true,
	}
	caDER, err := x509.CreateCertificate(rand.Reader, caTemplate, caTemplate, &caKey.PublicKey, caKey)
	if err != nil {
		return nil, fmt.Errorf("generate account peer CA certificate: %w", err)
	}
	caKeyPKCS8, err := x509.MarshalPKCS8PrivateKey(caKey)
	if err != nil {
		return nil, fmt.Errorf("marshal account peer CA key: %w", err)
	}
	return map[string][]byte{
		peerCACertFile: pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: caDER}),
		peerCAKeyFile:  pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: caKeyPKCS8}),
	}, nil
}

// peerTLSSecretDataValid checks the stored leaf is usable. When caCertPEM is
// non-nil (mesh mode) the embedded CA must be the live account CA, so rotating
// it reissues every instance leaf, and the leaf must cover the account peer
// Service (the SNI replication clients verify against). When caCertPEM is nil
// (self-signed mode) the leaf only needs to cover the instance's own pods.
func peerTLSSecretDataValid(data map[string][]byte, instance *kurav1alpha1.KuraInstance, caCertPEM []byte) bool {
	if len(data[peerTLSCAFile]) == 0 || len(data[peerTLSCertFile]) == 0 || len(data[peerTLSKeyFile]) == 0 {
		return false
	}
	if caCertPEM != nil && !bytes.Equal(data[peerTLSCAFile], caCertPEM) {
		return false
	}

	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(data[peerTLSCAFile]) {
		return false
	}
	if _, err := tls.X509KeyPair(data[peerTLSCertFile], data[peerTLSKeyFile]); err != nil {
		return false
	}
	block, _ := pem.Decode(data[peerTLSCertFile])
	if block == nil || block.Type != "CERTIFICATE" {
		return false
	}
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		return false
	}
	dnsName := firstPodDNSName(instance)
	if caCertPEM != nil {
		dnsName = accountPeerServiceDNSName(instance)
	}
	if _, err := cert.Verify(x509.VerifyOptions{
		DNSName:   dnsName,
		Roots:     roots,
		KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}); err != nil {
		return false
	}
	// In mesh mode the stored leaf must also cover the public peer host so
	// external nodes can verify it; a leaf predating MeshPublicPeerHost is
	// reissued rather than served.
	if caCertPEM != nil && instance.Spec.MeshPublicPeerHost != "" {
		if _, err := cert.Verify(x509.VerifyOptions{
			DNSName:   instance.Spec.MeshPublicPeerHost,
			Roots:     roots,
			KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		}); err != nil {
			return false
		}
	}
	return hasExtKeyUsage(cert, x509.ExtKeyUsageClientAuth)
}

func generateSelfSignedPeerTLSSecretData(instance *kurav1alpha1.KuraInstance) (map[string][]byte, error) {
	caKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, fmt.Errorf("generate peer CA key: %w", err)
	}
	now := time.Now().UTC()
	caTemplate := &x509.Certificate{
		SerialNumber:          randomSerialNumber(),
		Subject:               pkix.Name{CommonName: instance.Name + " peer CA"},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.AddDate(10, 0, 0),
		KeyUsage:              x509.KeyUsageCertSign | x509.KeyUsageCRLSign,
		BasicConstraintsValid: true,
		IsCA:                  true,
	}
	caDER, err := x509.CreateCertificate(rand.Reader, caTemplate, caTemplate, &caKey.PublicKey, caKey)
	if err != nil {
		return nil, fmt.Errorf("generate peer CA certificate: %w", err)
	}
	caCertPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: caDER})

	caCert, err := x509.ParseCertificate(caDER)
	if err != nil {
		return nil, fmt.Errorf("parse generated peer CA certificate: %w", err)
	}
	return generatePeerLeafSecretData(instance, caCert, caKey, caCertPEM)
}

func generatePeerLeafSecretData(instance *kurav1alpha1.KuraInstance, caCert *x509.Certificate, caKey *ecdsa.PrivateKey, caCertPEM []byte) (map[string][]byte, error) {
	leafKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, fmt.Errorf("generate peer certificate key: %w", err)
	}

	now := time.Now().UTC()
	leafTemplate := &x509.Certificate{
		SerialNumber: randomSerialNumber(),
		Subject:      pkix.Name{CommonName: instance.Name + " peer"},
		DNSNames:     peerTLSDNSNames(instance),
		NotBefore:    now.Add(-time.Hour),
		NotAfter:     now.AddDate(2, 0, 0),
		KeyUsage:     x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth, x509.ExtKeyUsageClientAuth},
	}
	leafDER, err := x509.CreateCertificate(rand.Reader, leafTemplate, caCert, &leafKey.PublicKey, caKey)
	if err != nil {
		return nil, fmt.Errorf("generate peer certificate: %w", err)
	}

	leafPKCS8, err := x509.MarshalPKCS8PrivateKey(leafKey)
	if err != nil {
		return nil, fmt.Errorf("marshal peer private key: %w", err)
	}

	return map[string][]byte{
		peerTLSCAFile:   caCertPEM,
		peerTLSCertFile: pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: leafDER}),
		peerTLSKeyFile:  pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: leafPKCS8}),
	}, nil
}

func randomSerialNumber() *big.Int {
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
	if err != nil {
		return big.NewInt(time.Now().UnixNano())
	}
	return serial
}

func hasExtKeyUsage(cert *x509.Certificate, usage x509.ExtKeyUsage) bool {
	for _, certUsage := range cert.ExtKeyUsage {
		if certUsage == usage {
			return true
		}
	}
	return false
}

func peerTLSDNSNames(instance *kurav1alpha1.KuraInstance) []string {
	headless := headlessServiceName(instance)
	account := accountPeerServiceName(instance)
	namespace := instance.Namespace
	names := []string{
		fmt.Sprintf("*.%s.%s.svc.cluster.local", headless, namespace),
		fmt.Sprintf("*.%s.%s.svc", headless, namespace),
		fmt.Sprintf("*.%s.%s", headless, namespace),
		headless,
		fmt.Sprintf("%s.%s", headless, namespace),
		fmt.Sprintf("%s.%s.svc", headless, namespace),
		fmt.Sprintf("%s.%s.svc.cluster.local", headless, namespace),
		// The account peer Service is the SNI the replication client
		// verifies the server cert against: KURA_GLOBAL_DISCOVERY_DNS_NAME
		// resolves here, and reqwest keeps that host as the TLS name while
		// dialing the resolved pod address.
		account,
		fmt.Sprintf("%s.%s", account, namespace),
		fmt.Sprintf("%s.%s.svc", account, namespace),
		fmt.Sprintf("%s.%s.svc.cluster.local", account, namespace),
		fmt.Sprintf("*.%s.%s.svc.cluster.local", account, namespace),
	}
	// The public peer host is the SNI a self-hosted node verifies the
	// managed peers against when dialing in over the internet, so the leaf
	// must cover it too.
	if instance.Spec.MeshPublicPeerHost != "" {
		names = append(names, instance.Spec.MeshPublicPeerHost)
	}
	return names
}

func firstPodDNSName(instance *kurav1alpha1.KuraInstance) string {
	return fmt.Sprintf("%s-0.%s.%s.svc.cluster.local", instance.Name, headlessServiceName(instance), instance.Namespace)
}

func dnsNames(names ...string) []any {
	seen := map[string]bool{}
	result := make([]any, 0, len(names))
	for _, name := range names {
		if name == "" || seen[name] {
			continue
		}
		seen[name] = true
		result = append(result, name)
	}
	return result
}

func (r *KuraInstanceReconciler) reconcilePodDisruptionBudget(ctx context.Context, instance *kurav1alpha1.KuraInstance) error {
	pdb := &policyv1.PodDisruptionBudget{ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace}}
	if replicas(instance) <= 1 {
		if err := r.Delete(ctx, pdb); err != nil && !apierrors.IsNotFound(err) {
			return err
		}
		return nil
	}

	_, err := controllerutil.CreateOrUpdate(ctx, r.Client, pdb, func() error {
		if err := controllerutil.SetControllerReference(instance, pdb, r.Scheme); err != nil {
			return err
		}
		pdb.Labels = labels(instance)
		pdb.Spec.MinAvailable = ptr(intstr.FromInt32(replicas(instance) - 1))
		pdb.Spec.Selector = &metav1.LabelSelector{MatchLabels: selectorLabels(instance)}
		return nil
	})
	return err
}

func (r *KuraInstanceReconciler) reconcileStatefulSet(ctx context.Context, instance *kurav1alpha1.KuraInstance) error {
	return r.applyStatefulSet(ctx, instance, false)
}

// applyStatefulSet creates or updates the instance's StatefulSet. With
// createHeld, a StatefulSet it creates starts on the resize's rollout hold.
func (r *KuraInstanceReconciler) applyStatefulSet(ctx context.Context, instance *kurav1alpha1.KuraInstance, createHeld bool) error {
	sts := &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace}}
	sharedSecretsResourceVersion, err := r.sharedSecretsResourceVersion(ctx, instance.Namespace)
	if err != nil {
		return err
	}
	overrides, err := r.overridesEnv(ctx, instance.Namespace)
	if err != nil {
		return err
	}
	credentialsDigest := ""
	if r.ManagedCredentials {
		if credentialsDigest, err = r.reconcileManagedCredentials(ctx, instance); err != nil {
			return err
		}
	}
	_, err = controllerutil.CreateOrUpdate(ctx, r.Client, sts, func() error {
		existingVolumeClaimTemplates := sts.Spec.VolumeClaimTemplates
		tolerations := nodeLocalTolerations(instance, sts)
		fastProbes := templateUsesFastProbes(sts, instance)
		schedulerName := templateSchedulerName(sts, instance, r.SchedulerName)
		if err := controllerutil.SetControllerReference(instance, sts, r.Scheme); err != nil {
			return err
		}
		if createHeld && sts.ResourceVersion == "" {
			holdNewStatefulSetForResize(sts)
		}
		sts.Labels = labels(instance)
		sts.Spec.ServiceName = headlessServiceName(instance)
		sts.Spec.Replicas = ptr(replicas(instance))
		sts.Spec.PodManagementPolicy = appsv1.ParallelPodManagement
		sts.Spec.Selector = &metav1.LabelSelector{MatchLabels: selectorLabels(instance)}
		binPackCeiling, err := r.ceilingBudgetAdvertised(ctx, instance)
		if err != nil {
			return err
		}
		gatewayGRPC := templateServesGatewayGRPC(&sts.Spec.Template, instance)
		disk, err := r.templateDiskReservation(ctx, instance, sts)
		if err != nil {
			return err
		}
		previousTemplate := sts.Spec.Template.DeepCopy()
		sts.Spec.Template = podTemplate(instance, r.OTLPTracesEndpoint, r.Environment, sharedSecretsResourceVersion, binPackCeiling, gatewayGRPC, fastProbes)
		applyOverrides(&sts.Spec.Template, overrides)
		applyManagedCredentials(&sts.Spec.Template, instance, credentialsDigest)
		adoptCredentialsDigest(sts, previousTemplate)
		if err := r.paceSecretRestart(ctx, instance, sts, previousTemplate); err != nil {
			return err
		}
		setKuraDiskReservation(&sts.Spec.Template.Spec, instance, disk)
		sts.Spec.Template.Spec.SchedulerName = schedulerName
		sts.Spec.Template.Spec.Tolerations = tolerations
		configurePodEgressBandwidth(instance, &sts.Spec.Template, previousTemplate, r.EgressTreeNodePools)
		r.configureConnectivityDiagnostics(instance, &sts.Spec.Template, previousTemplate)
		r.configurePeerDialPolicy(instance, &sts.Spec.Template, previousTemplate)
		r.configureServerCA(instance, &sts.Spec.Template)
		if err := r.configurePrivateReplication(ctx, instance, &sts.Spec.Template, previousTemplate); err != nil {
			return err
		}
		if len(existingVolumeClaimTemplates) > 0 {
			sts.Spec.VolumeClaimTemplates = existingVolumeClaimTemplates
		} else {
			sts.Spec.VolumeClaimTemplates = []corev1.PersistentVolumeClaim{dataVolumeClaim(instance)}
		}
		// Drop the PVC when the StatefulSet itself is deleted (server
		// destroy), but keep it around when scaling down so a replica
		// can rejoin with its existing cache.
		sts.Spec.PersistentVolumeClaimRetentionPolicy = &appsv1.StatefulSetPersistentVolumeClaimRetentionPolicy{
			WhenDeleted: appsv1.DeletePersistentVolumeClaimRetentionPolicyType,
			WhenScaled:  appsv1.RetainPersistentVolumeClaimRetentionPolicyType,
		}
		holdCPURequestChange(sts, previousTemplate, time.Now())
		holdTemplateChangeForPrimaryHandoff(instance, sts)
		return nil
	})
	if err != nil {
		r.forgetSecretRestart(instance)
	}
	return err
}

// replaceUnreadyPodsForImageChange lets a new Kura image escape a rollout that
// the ordinary StatefulSet readiness gate cannot advance. Ready pods keep
// serving and roll through the normal ordered path. Pods that are not ready and
// still run the previous image are deleted in parallel so the StatefulSet
// recreates them directly on the desired image.
//
// The handled image is recorded on the KuraInstance only after every deletion
// succeeds. If the controller stops midway, the next pass retries only the
// remaining old-image pods and ignores pods already recreated on the desired
// image. This makes the operation safe across retries without repeatedly
// restarting a new pod that is still bootstrapping.
func (r *KuraInstanceReconciler) replaceUnreadyPodsForImageChange(ctx context.Context, instance *kurav1alpha1.KuraInstance) error {
	if instance.Annotations[unreadyPodsReplacedForImageAnnotation] == instance.Spec.Image {
		return nil
	}
	sts := &appsv1.StatefulSet{}
	if err := r.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts); err != nil {
		if apierrors.IsNotFound(err) {
			return nil
		}
		return err
	}
	if rolloutPausedByOperator(sts) {
		return nil
	}
	// Do not bypass an incident pause or replace pods from an old template
	// while the informer has not observed the desired image yet.
	if podKuraImage(&corev1.Pod{Spec: sts.Spec.Template.Spec}) != instance.Spec.Image {
		return nil
	}

	pods := &corev1.PodList{}
	if err := r.List(ctx, pods, client.InNamespace(instance.Namespace), client.MatchingLabels(selectorLabels(instance))); err != nil {
		return err
	}

	for i := range pods.Items {
		pod := &pods.Items[i]
		if pod.DeletionTimestamp != nil || podReady(pod) || podKuraImage(pod) == instance.Spec.Image {
			continue
		}
		if err := r.Delete(ctx, pod, client.Preconditions{UID: &pod.UID, ResourceVersion: &pod.ResourceVersion}); err != nil && !apierrors.IsNotFound(err) {
			return err
		}
		log.FromContext(ctx).Info(
			"replacing unready Kura pod on image change",
			"pod",
			pod.Name,
			"previousImage",
			podKuraImage(pod),
			"desiredImage",
			instance.Spec.Image,
		)
	}

	before := instance.DeepCopy()
	if instance.Annotations == nil {
		instance.Annotations = map[string]string{}
	}
	instance.Annotations[unreadyPodsReplacedForImageAnnotation] = instance.Spec.Image
	return r.Patch(ctx, instance, client.MergeFrom(before))
}

func podKuraImage(pod *corev1.Pod) string {
	for _, container := range pod.Spec.Containers {
		if container.Name == "kura" {
			return container.Image
		}
	}
	return ""
}

// reconcileDataStorageResize moves an instance's data volumes onto the claim it
// declares, one replica at a time, so the account keeps serving throughout: a
// volume below the declared size is grown, and one on a storage class other
// than the declared one is moved to it. It reports true while a resize is in
// flight.
//
// Neither half of a StatefulSet's storage can be changed in place: the fleet's
// storage classes are allowVolumeExpansion: false and a bound claim's class is
// immutable, so patching a bound claim is rejected outright, and
// volumeClaimTemplates are immutable on a live StatefulSet. The way through is
// to re-template the StatefulSet without disturbing what it runs, then replace
// the volumes ordinal by ordinal.
//
// The standby replica is what makes that safe, and it is what these pods are
// co-located for in the first place (see instancePodAffinity: "the standby
// exists for gapless rolling deploys"). While one ordinal is rebuilt the other
// keeps the endpoint up, and the rebuilt pod refills its ring from that sibling
// over the peer mesh rather than from cold. Dropping the whole StatefulSet
// instead -- which is what the stale-storage path does for a wedged volume --
// would take the account's cache offline and discard both copies of it at once,
// and a customer sees that as failed requests rather than as cache misses.
//
// A single-replica instance has no sibling to serve or to refill from, so there
// it is an interruption. Nothing short of the warm handoff avoids that; an LVM
// migration provides one by running a temporary standby (lvm_standby.go).
//
// A replica that is not serving is rebuilt before any that is. It may be stuck
// on exactly the volume being replaced: a pod recreated at the grown
// disk request stays pinned by its old local PV to a box that may
// not fit it, and only a new volume unpins it. Waiting for it to serve before
// rebuilding its sibling deadlocked a two-replica resize (an eu-east
// instance, 2026-10-06).
//
// Size alone only grows. A volume larger than the declared claim already holds
// the ring it is told to budget and evicts down into it, so it is left alone
// unless its class is also wrong, in which case it is replaced at the declared
// size.
func (r *KuraInstanceReconciler) reconcileDataStorageResize(ctx context.Context, instance *kurav1alpha1.KuraInstance) (bool, error) {
	if held, err := r.lvmMigrationTemplateHeld(ctx, instance); err != nil || held {
		return true, err
	}
	desired := storageQuantity(instance)
	if desired.IsZero() {
		return false, nil
	}
	desiredClass := instance.Spec.StorageClassName

	sts := &appsv1.StatefulSet{}
	if err := r.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts); err != nil {
		if !apierrors.IsNotFound(err) {
			return false, err
		}
		// Claims the declared storage no longer fits outliving their StatefulSet
		// are the re-template below, and reconcileStatefulSetDuringResize
		// recreates it held. Without them there is nothing to replace, and
		// reconcileStatefulSet builds one at the declared claim on this same pass.
		replacements, deleting, err := r.dataVolumesToReplace(ctx, instance, desired)
		if err != nil {
			return false, err
		}
		return deleting || len(replacements) > 0, nil
	}
	if sts.DeletionTimestamp != nil {
		return true, nil
	}

	// A claim still terminating is a rebuild in flight, and the re-template
	// below waits for it: a terminating claim under an absent StatefulSet is
	// what reconcileStaleDataStorage reads as its own teardown.
	replacements, deleting, err := r.dataVolumesToReplace(ctx, instance, desired)
	if err != nil {
		return false, err
	}
	r.reportHeldRebuilds(ctx, instance, replacements)
	if deleting {
		return true, nil
	}

	// A migration must respect an operator's pause before deleting either the
	// StatefulSet or a claim. The controller's own resize hold is not a pause.
	if len(replacements) > 0 && rolloutPausedByOperator(sts) {
		return true, nil
	}
	// A single live copy cannot be rebuilt without an outage. Its migration
	// standby (lvm_standby.go) is counted here once the source is selected; a
	// single copy without one holds.
	if len(replacements) > 0 && diskResource(instance) == kuraDiskResource && replicas(instance) < 2 {
		return true, nil
	}

	// Re-template by replacing the StatefulSet, orphaning its pods and PVCs.
	// Orphan propagation strips owner references instead of collecting the
	// dependents, so the instance goes on serving the volumes it already has
	// while the object is replaced under it; the next pass recreates it from the
	// current spec and adopts them back. The pod template can change too, since
	// the disk request follows the claim, so the StatefulSet is
	// recreated already on the resize's hold: on the default RollingUpdate it
	// would replace the highest ordinal at the grown request on its old volume,
	// pinned to a box that may not fit it.
	templateSize := templateStorage(sts)
	templateClass, hasTemplate := templateStorageClass(sts)
	sizeChanged := !templateSize.IsZero() && templateSize.Cmp(desired) != 0
	classChanged := hasTemplate && desiredClass != "" && templateClass != desiredClass
	// The recreated StatefulSet starts on the resize's hold, which would replace
	// pods under an operator's pause, so a paused one keeps its claim template.
	if (sizeChanged || classChanged) && !rolloutPausedByOperator(sts) {
		log.FromContext(ctx).Info(
			"re-templating Kura StatefulSet for a changed claim",
			"fromSize", templateSize.String(), "toSize", desired.String(),
			"fromClass", templateClass, "toClass", desiredClass,
		)
		if err := r.Delete(ctx, sts, client.PropagationPolicy(metav1.DeletePropagationOrphan)); err != nil && !apierrors.IsNotFound(err) {
			return false, err
		}
		return true, nil
	}

	if len(replacements) == 0 {
		return r.retireLVMMigrationStandby(ctx, instance)
	}

	// Hold and update the disk reservation before deleting a claim, including
	// a same-class file-to-LVM migration. Otherwise RollingUpdate can restart
	// the donor on its old PV with an unsatisfiable extended resource request.
	if diskResource(instance) == kuraDiskResource {
		held, err := r.holdRolloutForResize(ctx, instance)
		if err != nil || !held {
			return true, err
		}
		desiredDisk, err := r.templateDiskReservation(ctx, instance, sts)
		if err != nil {
			return true, err
		}
		request := kuraDiskRequest(sts.Spec.Template.Spec, kuraDiskResource)
		if request.Cmp(desiredDisk) != 0 {
			return true, r.applyStatefulSet(ctx, instance, true)
		}
	}
	pods := &corev1.PodList{}
	if err := r.List(ctx, pods, client.InNamespace(instance.Namespace), client.MatchingLabels(selectorLabels(instance))); err != nil {
		return false, err
	}
	settled := map[int32]bool{}
	if diskResource(instance) == kuraDiskResource {
		fresh := r.sampleRuntimeStatuses(ctx, instance, pods.Items)
		for i := range pods.Items {
			pod := &pods.Items[i]
			status, observed := fresh[pod.Name]
			ordinal, ok := podOrdinal(pod.Name, instance.Name)
			if ok && pod.DeletionTimestamp == nil && podReady(pod) && observed && !status.invalidObservation && status.Ready && status.BackfillInitialCycle == backfillCycleComplete && status.BackfillBudgetExhaustedRealPeers == 0 {
				settled[int32(ordinal)] = true
			}
		}
	}
	serving := map[int32]bool{}

	for i := range pods.Items {
		if ordinal, ok := podOrdinal(pods.Items[i].Name, instance.Name); ok && podReady(&pods.Items[i]) {
			serving[int32(ordinal)] = true
		}
	}
	awaitingRebuild := map[int32]bool{}
	for _, volume := range replacements {
		awaitingRebuild[volume.ordinal] = true
	}
	othersSettled := func(ordinal int32, tolerateAwaitingRebuild bool) bool {
		for other := int32(0); other < replicas(instance); other++ {
			if diskResource(instance) == kuraDiskResource && other != ordinal && !settled[other] {
				return false
			}
			if other == ordinal || serving[other] || (tolerateAwaitingRebuild && awaitingRebuild[other]) {
				continue
			}
			return false
		}
		return true
	}

	// A replica that is not serving goes first and needs no serving sibling,
	// since taking it down takes nothing out of service. It still waits for a
	// replica already rebuilt and coming back, or with nothing serving a second
	// rebuild would discard the copy that could have recovered first.
	for _, volume := range replacements {
		if volume.held {
			continue
		}
		if !serving[volume.ordinal] && othersSettled(volume.ordinal, true) {
			allowed, err := r.lvmMigrationAllowed(ctx, instance, volume)
			if err != nil {
				return true, err
			}
			if !allowed {
				continue
			}
			return true, r.rebuildLandingVolume(ctx, instance, volume, false)
		}
	}
	// Never take a serving replica down while another is already down. Waiting
	// here is what keeps the rebuild rolling rather than wholesale, and it is
	// also what makes a rebuilt pod's backfill worth anything: it has a serving
	// sibling to read from.
	for _, volume := range replacements {
		if !volume.held && serving[volume.ordinal] && othersSettled(volume.ordinal, false) {
			allowed, err := r.lvmMigrationAllowed(ctx, instance, volume)
			if err != nil {
				return true, err
			}
			if !allowed {
				continue
			}
			if waiting, reason := r.siblingsCatchingUp(ctx, instance, pods.Items, volume.ordinal); waiting {
				log.FromContext(ctx).Info("waiting for a rebuilt Kura replica to catch up before rebuilding its sibling", "reason", reason)
				return true, nil
			}
			return true, r.rebuildLandingVolume(ctx, instance, volume, true)
		}
	}
	return true, nil
}

// reportHeldRebuilds logs each held rebuild among replacements when its hold
// starts or its reason changes, and forgets holds that have ended so a later
// one is reported again.
func (r *KuraInstanceReconciler) reportHeldRebuilds(ctx context.Context, instance *kurav1alpha1.KuraInstance, replacements []dataVolumeReplacement) {
	held := map[string]string{}
	for _, volume := range replacements {
		if volume.held {
			held[volume.claim.Name] = volume.reason
		}
	}
	key := types.NamespacedName{Namespace: instance.Namespace, Name: instance.Name}
	r.heldRebuildsMu.Lock()
	defer r.heldRebuildsMu.Unlock()
	if len(held) > 0 && len(held) == len(replacements) {
		if r.stalledMoves == nil {
			r.stalledMoves = map[types.NamespacedName]string{}
		}
		r.stalledMoves[key] = replacements[0].reason
	} else {
		delete(r.stalledMoves, key)
	}
	previous := r.heldRebuilds[key]
	for claim, reason := range held {
		if previous[claim] != reason {
			log.FromContext(ctx).Info("holding a Kura data volume rebuild until a node can take it", "pvc", claim, "reason", reason)
		}
	}
	if len(held) == 0 {
		delete(r.heldRebuilds, key)
		return
	}
	if r.heldRebuilds == nil {
		r.heldRebuilds = map[types.NamespacedName]map[string]string{}
	}
	r.heldRebuilds[key] = held
}

// siblingsCatchingUp reports whether any replica other than ordinal has yet to
// finish its initial catch-up, and why.
//
// Ready is not enough to take its sibling down. A rebuilt pod turns Ready once
// its ring is a fifth full, minutes before its pull from the sibling settles,
// and rebuilding the sibling then leaves both serving that fifth (a us-east and
// a us-central instance, 2026-11-02, both stuck at 23% of the grown ring). An
// unreadable status is not evidence of a finished catch-up either.
func (r *KuraInstanceReconciler) siblingsCatchingUp(ctx context.Context, instance *kurav1alpha1.KuraInstance, pods []corev1.Pod, ordinal int32) (bool, string) {
	statusClient := r.runtimeStatusClient(instance)
	for i := range pods {
		pod := &pods[i]
		if other, ok := podOrdinal(pod.Name, instance.Name); !ok || int32(other) == ordinal {
			continue
		}
		status, err := statusClient.Status(ctx, *pod)
		if err != nil {
			return true, fmt.Sprintf("pod %s rollout status unreadable: %v", pod.Name, err)
		}
		if status.BackfillInitialCycle != backfillCycleComplete {
			return true, fmt.Sprintf("pod %s has not finished catching up (backfill_initial_cycle=%q)", pod.Name, status.BackfillInitialCycle)
		}
	}
	return false, ""
}

type dataVolumeReplacement struct {
	ordinal int32
	claim   *corev1.PersistentVolumeClaim
	reason  string
	// held keeps the resize in flight, and so the rollout on OnDelete,
	// without rebuilding this volume yet.
	held bool
	// moves marks a rebuild whose replacement must land on another host, so
	// it takes its pool's landing lease (landing_lease.go).
	moves bool
}

// A shrunk claim's volume is rebuilt only when the surplus is worth emptying a
// replica for: at least 8 GiB and a quarter of the declared claim, so a 48Gi
// volume under a 30Gi claim is rebuilt and an 8Gi one under a 6Gi claim is not.
const (
	shrinkRebuildMinSurplusBytes   = int64(8 << 30)
	shrinkRebuildMinSurplusPercent = int64(25)
)

// oversizedClaim reports whether a bound claim exceeds the declared one by
// enough to rebuild it at the declared size.
func oversizedClaim(bound, desired resource.Quantity) bool {
	surplus := bound.Value() - desired.Value()
	return surplus >= shrinkRebuildMinSurplusBytes && surplus*100 >= desired.Value()*shrinkRebuildMinSurplusPercent
}

// dataVolumesToReplace returns, in ordinal order, the instance's data claims
// the declared storage no longer fits: below the declared size, on a storage
// class other than the declared one, or on `tuist.dev/kura-disk` far enough
// above the declared size to be worth handing back. It also reports whether
// any claim is already being deleted, which is a rebuild still in flight.
//
// A shrink reaches the volumes only on kura-disk, where a bound volume holds
// real disk past the shrink: a thin volume keeps the shared template reserving
// its old ceiling (templateDiskReservation), and an LVM volume keeps its full
// size in the node's volume group. Legacy local-path volumes hold only their
// quota, and their pods already reserve the spec. A rebuild empties one
// replica, so a single live replica keeps its volume.
func (r *KuraInstanceReconciler) dataVolumesToReplace(ctx context.Context, instance *kurav1alpha1.KuraInstance, desired resource.Quantity) ([]dataVolumeReplacement, bool, error) {
	desiredClass := instance.Spec.StorageClassName
	shrinkRebuilds := diskResource(instance) == kuraDiskResource && replicas(instance) >= 2
	var replacements []dataVolumeReplacement
	for ordinal := int32(0); ordinal < replicas(instance); ordinal++ {
		pvc := &corev1.PersistentVolumeClaim{}
		if err := r.Get(ctx, types.NamespacedName{Name: fmt.Sprintf("data-%s-%d", instance.Name, ordinal), Namespace: instance.Namespace}, pvc); err != nil {
			// Absent: the StatefulSet creates it from the current template.
			if apierrors.IsNotFound(err) {
				continue
			}
			return nil, false, err
		}
		if pvc.DeletionTimestamp != nil {
			return nil, true, nil
		}
		if class := pvcStorageClassName(pvc); desiredClass != "" && class != desiredClass {
			replacements = append(replacements, dataVolumeReplacement{
				ordinal: ordinal, claim: pvc,
				reason: fmt.Sprintf("storage class %q, declared %q", class, desiredClass),
			})
			continue
		}
		if diskResource(instance) == kuraDiskResource && pvc.Spec.VolumeName != "" {
			pv := &corev1.PersistentVolume{}
			if err := r.Get(ctx, types.NamespacedName{Name: pvc.Spec.VolumeName}, pv); err != nil {
				return nil, false, err
			}
			if !verifiedStorageBacking(instance, pv) {
				replacements = append(replacements, dataVolumeReplacement{
					ordinal: ordinal, claim: pvc, reason: "volume has no verified LVM backing",
				})
				continue
			}
		}
		bound, ok := pvc.Spec.Resources.Requests[corev1.ResourceStorage]
		if ok && (bound.Cmp(desired) < 0 || (shrinkRebuilds && oversizedClaim(bound, desired))) {
			replacements = append(replacements, dataVolumeReplacement{
				ordinal: ordinal, claim: pvc,
				reason: fmt.Sprintf("size %s, declared %s", bound.String(), desired.String()),
			})
		}
	}
	colocated, err := r.colocatedVolumes(ctx, instance)
	if err != nil {
		return nil, false, err
	}
	unselected, err := r.unselectedVolumes(ctx, instance)
	if err != nil {
		return nil, false, err
	}
	for _, volume := range append(unselected, colocated...) {
		listed := false
		for _, replacement := range replacements {
			listed = listed || replacement.ordinal == volume.ordinal
		}
		if !listed {
			replacements = append(replacements, volume)
		}
	}
	sort.Slice(replacements, func(i, j int) bool { return replacements[i].ordinal < replacements[j].ordinal })
	return replacements, false, nil
}

// colocatedVolumes returns the data claims to rebuild so that no two replicas
// share a value of spec.replicaSpreadTopologyKey. A bound local volume cannot
// move, so a replica placed beside a sibling before spreading was required
// stays there, and the required anti-affinity would strand its next pod;
// rebuilding its volume lets the scheduler place it apart. The primary's
// volume is kept, so the copy serving clients is never the one emptied;
// without a known primary the lowest ordinal's is. A claim whose node is gone
// is the stale-storage path's.
func (r *KuraInstanceReconciler) colocatedVolumes(ctx context.Context, instance *kurav1alpha1.KuraInstance) ([]dataVolumeReplacement, error) {
	key := instance.Spec.ReplicaSpreadTopologyKey
	if key == "" || replicas(instance) < 2 {
		return nil, nil
	}
	primary := ""
	service := &corev1.Service{}
	switch err := r.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, service); {
	case err == nil:
		primary = service.Spec.Selector[podNameLabel]
	case !apierrors.IsNotFound(err):
		return nil, err
	}
	type placed struct {
		ordinal int32
		claim   *corev1.PersistentVolumeClaim
	}
	byValue := map[string][]placed{}
	var values []string
	for ordinal := int32(0); ordinal < replicas(instance); ordinal++ {
		claim := &corev1.PersistentVolumeClaim{}
		if err := r.Get(ctx, types.NamespacedName{Name: fmt.Sprintf("data-%s-%d", instance.Name, ordinal), Namespace: instance.Namespace}, claim); err != nil {
			if apierrors.IsNotFound(err) {
				continue
			}
			return nil, err
		}
		if claim.DeletionTimestamp != nil || claim.Spec.VolumeName == "" {
			continue
		}
		pv := &corev1.PersistentVolume{}
		if err := r.Get(ctx, types.NamespacedName{Name: claim.Spec.VolumeName}, pv); err != nil {
			if apierrors.IsNotFound(err) {
				continue
			}
			return nil, err
		}
		hosts := pvRequiredHostnames(pv)
		if len(hosts) != 1 {
			continue
		}
		node := &corev1.Node{}
		if err := r.Get(ctx, types.NamespacedName{Name: hosts[0]}, node); err != nil {
			if apierrors.IsNotFound(err) {
				continue
			}
			return nil, err
		}
		value, ok := node.Labels[key]
		if !ok {
			continue
		}
		if _, seen := byValue[value]; !seen {
			values = append(values, value)
		}
		byValue[value] = append(byValue[value], placed{ordinal: ordinal, claim: claim})
	}
	// A standby moves only where it can land: a Ready, schedulable node that
	// matches the instance's selector and holds a value of the label no
	// replica occupies. Otherwise emptying it leaves its replacement Pending
	// beside the primary's volume, and a one-host region loses its standby.
	// The move is still reported, held, so the resize keeps the StatefulSet on
	// OnDelete: rolling either pod onto the template's required spread would
	// strand it Pending beside its sibling just the same.
	nodes := &corev1.NodeList{}
	if err := r.List(ctx, nodes); err != nil {
		return nil, err
	}
	occupied := map[string]bool{}
	for i := range nodes.Items {
		node := &nodes.Items[i]
		value, ok := node.Labels[key]
		_, taken := byValue[value]
		_, evacuating := node.Annotations[EvacuateNodeAnnotation]
		if !ok || taken || evacuating {
			occupied[node.Name] = true
		}
	}
	if err := r.occupyNodesWithoutDisk(ctx, instance, nodes.Items, occupied); err != nil {
		return nil, err
	}
	held := !hasLandingNode(nodes.Items, occupied, nodeSelector(instance))
	var colocated []dataVolumeReplacement
	for _, value := range values {
		group := byValue[value]
		if len(group) < 2 {
			continue
		}
		keep := group[0].ordinal
		for _, member := range group {
			if fmt.Sprintf("%s-%d", instance.Name, member.ordinal) == primary {
				keep = member.ordinal
			}
		}
		for _, member := range group {
			if member.ordinal != keep {
				colocated = append(colocated, dataVolumeReplacement{
					ordinal: member.ordinal, claim: member.claim,
					reason: fmt.Sprintf("shares %s=%s with a sibling while spread is required", key, value),
					held:   held,
					moves:  true,
				})
			}
		}
	}
	return colocated, nil
}

// unselectedVolumes returns the data claims bound to a node the instance's node
// selector no longer matches, as after a region's pool changes or a host leaves
// it. The pod already there keeps running, since a selector is checked only at
// scheduling, but its next one must land beside the volume and cannot: the
// rollout would strand it Pending and leave one copy. Rebuilding the volume
// lets the scheduler place it on a selected node. Without one to land on, the
// rebuild is reported held. A claim whose node is gone is the stale-storage
// path's, and an instance without a selector names no pool to leave.
func (r *KuraInstanceReconciler) unselectedVolumes(ctx context.Context, instance *kurav1alpha1.KuraInstance) ([]dataVolumeReplacement, error) {
	if len(instance.Spec.NodeSelector) == 0 || replicas(instance) < 2 {
		return nil, nil
	}
	selector := k8slabels.SelectorFromSet(nodeSelector(instance))
	key := instance.Spec.ReplicaSpreadTopologyKey
	siblingValues := map[string]bool{}
	var unselected []dataVolumeReplacement
	for ordinal := int32(0); ordinal < replicas(instance); ordinal++ {
		claim := &corev1.PersistentVolumeClaim{}
		if err := r.Get(ctx, types.NamespacedName{Name: fmt.Sprintf("data-%s-%d", instance.Name, ordinal), Namespace: instance.Namespace}, claim); err != nil {
			if apierrors.IsNotFound(err) {
				continue
			}
			return nil, err
		}
		if claim.DeletionTimestamp != nil || claim.Spec.VolumeName == "" {
			continue
		}
		pv := &corev1.PersistentVolume{}
		if err := r.Get(ctx, types.NamespacedName{Name: claim.Spec.VolumeName}, pv); err != nil {
			if apierrors.IsNotFound(err) {
				continue
			}
			return nil, err
		}
		hosts := pvRequiredHostnames(pv)
		if len(hosts) != 1 {
			continue
		}
		node := &corev1.Node{}
		if err := r.Get(ctx, types.NamespacedName{Name: hosts[0]}, node); err != nil {
			if apierrors.IsNotFound(err) {
				continue
			}
			return nil, err
		}
		if selector.Matches(k8slabels.Set(node.Labels)) {
			if value, ok := node.Labels[key]; key != "" && ok {
				siblingValues[value] = true
			}
			continue
		}
		unselected = append(unselected, dataVolumeReplacement{
			ordinal: ordinal, claim: claim,
			reason: fmt.Sprintf("bound to node %s, which the node selector no longer matches", node.Name),
			moves:  true,
		})
	}
	if len(unselected) == 0 {
		return nil, nil
	}
	// A rebuilt replica lands on a Ready, schedulable, selected node that is
	// not being evacuated and, under a required spread, holds a label value no
	// sibling on a selected node occupies.
	nodes := &corev1.NodeList{}
	if err := r.List(ctx, nodes); err != nil {
		return nil, err
	}
	occupied := map[string]bool{}
	for i := range nodes.Items {
		node := &nodes.Items[i]
		_, evacuating := node.Annotations[EvacuateNodeAnnotation]
		value, ok := node.Labels[key]
		if evacuating || (key != "" && (!ok || siblingValues[value])) {
			occupied[node.Name] = true
		}
	}
	if err := r.occupyNodesWithoutDisk(ctx, instance, nodes.Items, occupied); err != nil {
		return nil, err
	}
	held := !hasLandingNode(nodes.Items, occupied, nodeSelector(instance))
	for i := range unselected {
		unselected[i].held = held
	}
	return unselected, nil
}

// occupyNodesWithoutDisk marks every node whose unreserved tuist.dev/kura-disk
// cannot hold one of the instance's replicas, so a rebuild never empties a warm
// volume for a replacement the scheduler cannot place. Only Kura pods request
// that resource, so the instance's namespace holds every reservation the
// scheduler counts. Instances on ephemeral-storage keep the check they had:
// system pods outside the watched namespace share that resource.
func (r *KuraInstanceReconciler) occupyNodesWithoutDisk(ctx context.Context, instance *kurav1alpha1.KuraInstance, nodes []corev1.Node, occupied map[string]bool) error {
	if diskResource(instance) != kuraDiskResource {
		return nil
	}
	need := diskReservation(instance)
	sts := &appsv1.StatefulSet{}
	switch err := r.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts); {
	case err == nil:
		if current := kuraDiskRequest(sts.Spec.Template.Spec, kuraDiskResource); current.Cmp(need) > 0 {
			need = current
		}
	case !apierrors.IsNotFound(err):
		return err
	}
	pods := &corev1.PodList{}
	if err := r.List(ctx, pods, client.InNamespace(instance.Namespace)); err != nil {
		return err
	}
	reserved := map[string]*resource.Quantity{}
	for i := range pods.Items {
		pod := &pods.Items[i]
		if pod.Spec.NodeName == "" || pod.Status.Phase == corev1.PodSucceeded || pod.Status.Phase == corev1.PodFailed {
			continue
		}
		for _, container := range pod.Spec.Containers {
			request, ok := container.Resources.Requests[kuraDiskResource]
			if !ok {
				continue
			}
			if reserved[pod.Spec.NodeName] == nil {
				reserved[pod.Spec.NodeName] = &resource.Quantity{}
			}
			reserved[pod.Spec.NodeName].Add(request)
		}
	}
	for i := range nodes {
		free := nodes[i].Status.Allocatable[kuraDiskResource]
		if used := reserved[nodes[i].Name]; used != nil {
			free.Sub(*used)
		}
		if free.Cmp(need) < 0 {
			occupied[nodes[i].Name] = true
		}
	}
	return nil
}

func (r *KuraInstanceReconciler) rebuildDataVolume(ctx context.Context, instance *kurav1alpha1.KuraInstance, volume dataVolumeReplacement, serving bool) error {
	if diskResource(instance) == kuraDiskResource {
		ready, err := r.lvmHandoverReady(ctx, instance, volume.ordinal)
		if err != nil || !ready {
			return err
		}
	}
	log.FromContext(ctx).Info(
		"rebuilding one Kura data volume",
		"pvc", volume.claim.Name, "reason", volume.reason, "serving", serving,
	)
	if err := r.reclaimDataVolume(ctx, volume.claim); err != nil {
		return err
	}
	// The claim first: it is held by the pod-protection finalizer until the
	// pod using it goes away, so deleting the pod second is what releases it.
	if err := r.Delete(ctx, volume.claim); err != nil && !apierrors.IsNotFound(err) {
		return err
	}
	pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{
		Name:      fmt.Sprintf("%s-%d", instance.Name, volume.ordinal),
		Namespace: instance.Namespace,
	}}
	if err := r.Delete(ctx, pod); err != nil && !apierrors.IsNotFound(err) {
		return err
	}
	return nil
}

// templateStorage is the claim size the StatefulSet's data volumeClaimTemplate
// carries, which is what its next PVC would be created at.
func templateStorage(sts *appsv1.StatefulSet) resource.Quantity {
	for i := range sts.Spec.VolumeClaimTemplates {
		if sts.Spec.VolumeClaimTemplates[i].Name != "data" {
			continue
		}
		if quantity, ok := sts.Spec.VolumeClaimTemplates[i].Spec.Resources.Requests[corev1.ResourceStorage]; ok {
			return quantity
		}
	}
	return resource.Quantity{}
}

// templateStorageClass is the storage class the StatefulSet's data
// volumeClaimTemplate carries, and whether the StatefulSet has one at all.
func templateStorageClass(sts *appsv1.StatefulSet) (string, bool) {
	for i := range sts.Spec.VolumeClaimTemplates {
		if sts.Spec.VolumeClaimTemplates[i].Name != "data" {
			continue
		}
		if class := sts.Spec.VolumeClaimTemplates[i].Spec.StorageClassName; class != nil {
			return *class, true
		}
		return "", true
	}
	return "", false
}

// reclaimDataVolume flips one PVC's bound PersistentVolume to reclaimPolicy
// Delete, so the CSI driver reaps the underlying volume when the claim is
// removed. Same reasoning as reclaimDataVolumes below, scoped to the single
// claim a rolling resize is replacing.
func (r *KuraInstanceReconciler) reclaimDataVolume(ctx context.Context, pvc *corev1.PersistentVolumeClaim) error {
	if pvc.Spec.VolumeName == "" {
		return nil
	}
	pv := &corev1.PersistentVolume{}
	if err := r.Get(ctx, types.NamespacedName{Name: pvc.Spec.VolumeName}, pv); err != nil {
		if apierrors.IsNotFound(err) {
			return nil
		}
		return err
	}
	if pv.Spec.PersistentVolumeReclaimPolicy == corev1.PersistentVolumeReclaimDelete {
		return nil
	}
	before := pv.DeepCopy()
	pv.Spec.PersistentVolumeReclaimPolicy = corev1.PersistentVolumeReclaimDelete
	return r.Patch(ctx, pv, client.MergeFrom(before))
}

// reclaimDataVolumes flips the bound PersistentVolume of each of the instance's
// data PVCs to reclaimPolicy Delete, so the CSI driver reaps the underlying
// volume when the PVC is later removed. The cluster-default hcloud-volumes
// StorageClass provisions PVs with reclaimPolicy Retain (a deliberately
// conservative default that expects the owning operator to garbage-collect
// explicitly). Without this, every operator-driven teardown of a data PVC — on
// instance deletion and on a stale-storage recreate — orphans a Hetzner block
// volume that keeps billing forever. Kura data is a regenerable cache, so
// reclaiming the volume is safe. Node-local PVs (scw-local-nvme and
// kura-encrypted-nvme) are already Delete, so the patch is a no-op there.
func (r *KuraInstanceReconciler) reclaimDataVolumes(ctx context.Context, instance *kurav1alpha1.KuraInstance) error {
	pvcs := &corev1.PersistentVolumeClaimList{}
	if err := r.List(ctx, pvcs, client.InNamespace(instance.Namespace), client.MatchingLabels(selectorLabels(instance))); err != nil {
		return err
	}
	dataPrefix := fmt.Sprintf("data-%s-", instance.Name)
	for i := range pvcs.Items {
		pvc := &pvcs.Items[i]
		if !strings.HasPrefix(pvc.Name, dataPrefix) || pvc.Spec.VolumeName == "" {
			continue
		}
		pv := &corev1.PersistentVolume{}
		if err := r.Get(ctx, types.NamespacedName{Name: pvc.Spec.VolumeName}, pv); err != nil {
			if apierrors.IsNotFound(err) {
				continue
			}
			return err
		}
		if pv.Spec.PersistentVolumeReclaimPolicy == corev1.PersistentVolumeReclaimDelete {
			continue
		}
		before := pv.DeepCopy()
		pv.Spec.PersistentVolumeReclaimPolicy = corev1.PersistentVolumeReclaimDelete
		if err := r.Patch(ctx, pv, client.MergeFrom(before)); err != nil {
			return err
		}
	}
	return nil
}

// releaseWorkload stops a deleted instance's pods on the teardown grace rather
// than the rollout drain budget garbage collection would give them. The
// StatefulSet goes first so it cannot replace them.
func (r *KuraInstanceReconciler) releaseWorkload(ctx context.Context, instance *kurav1alpha1.KuraInstance) error {
	sts := &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace}}
	if err := r.Delete(ctx, sts, client.PropagationPolicy(metav1.DeletePropagationBackground)); err != nil && !apierrors.IsNotFound(err) {
		return err
	}
	pods := &corev1.PodList{}
	if err := r.List(ctx, pods, client.InNamespace(instance.Namespace), client.MatchingLabels(selectorLabels(instance))); err != nil {
		return err
	}
	for i := range pods.Items {
		if err := r.Delete(ctx, &pods.Items[i], client.GracePeriodSeconds(teardownTerminationGraceSeconds)); err != nil && !apierrors.IsNotFound(err) {
			return err
		}
	}
	return nil
}

func (r *KuraInstanceReconciler) reconcileStaleDataStorage(ctx context.Context, instance *kurav1alpha1.KuraInstance) (bool, error) {
	reason, err := r.staleDataStorageReason(ctx, instance)
	if err != nil || reason == "" {
		return false, err
	}
	// A replica on a host that is gone, beside a sibling whose host is not, is
	// one lost copy rather than a broken instance: replace that one replica and
	// let it refill from the survivor, which keeps serving throughout.
	lost, survivor, err := r.replicasOnMissingNodes(ctx, instance)
	if err != nil {
		return false, err
	}
	if len(lost) > 0 && survivor {
		for _, volume := range lost {
			log.FromContext(ctx).Info("replacing a Kura replica whose node is gone", "pvc", volume.claim.Name, "reason", volume.reason)
			if err := r.reclaimDataVolume(ctx, volume.claim); err != nil {
				return false, err
			}
			if err := r.Delete(ctx, volume.claim); err != nil && !apierrors.IsNotFound(err) {
				return false, err
			}
			pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{
				Name:      fmt.Sprintf("%s-%d", instance.Name, volume.ordinal),
				Namespace: instance.Namespace,
			}}
			if err := r.Delete(ctx, pod); err != nil && !apierrors.IsNotFound(err) {
				return false, err
			}
		}
		return true, nil
	}
	log.FromContext(ctx).Info("recreating Kura StatefulSet for stale data storage", "reason", reason)

	// Reap the backing volumes rather than strand them: the default
	// hcloud-volumes StorageClass retains the Hetzner volume when its PVC is
	// deleted, so flip each bound PV to Delete first. This must run BEFORE the
	// StatefulSet delete: whenDeleted: Delete owner-references the PVCs to the
	// StatefulSet, so a foreground delete can garbage-collect the PVCs (and
	// release their PVs under Retain) before reclaimDataVolumes lists them,
	// which would strand exactly the volumes this is meant to reclaim. Flipping
	// while the PVCs are still Bound guarantees the CSI driver deletes the
	// Hetzner volume once the PVC is removed.
	if err := r.reclaimDataVolumes(ctx, instance); err != nil {
		return false, err
	}
	// Delete the StatefulSet so it stops backing the stale PVCs, then the PVCs
	// themselves, then the pods that hold them. All three deletions are
	// idempotent; staleDataStorageReason keeps returning a reason (so the caller
	// keeps requeuing) until the objects are gone, which is what stops the
	// recreated StatefulSet from adopting them.
	sts := &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace}}
	if err := r.Delete(ctx, sts, client.PropagationPolicy(metav1.DeletePropagationForeground)); err != nil && !apierrors.IsNotFound(err) {
		return false, err
	}
	for ordinal := int32(0); ordinal < replicas(instance); ordinal++ {
		pvc := &corev1.PersistentVolumeClaim{ObjectMeta: metav1.ObjectMeta{
			Name:      fmt.Sprintf("data-%s-%d", instance.Name, ordinal),
			Namespace: instance.Namespace,
		}}
		if err := r.Delete(ctx, pvc); err != nil && !apierrors.IsNotFound(err) {
			return false, err
		}
		// The pod as well, rather than trusting the foreground delete above to
		// collect it. A pod this StatefulSet no longer owns is not a dependent,
		// so nothing cascades to it -- and one whose ownership was stripped by
		// the resize path's Orphan re-template is exactly the pod most likely to
		// be standing here. It holds the claim open through the pvc-protection
		// finalizer, so leaving it running leaves a PVC that can never finish
		// terminating, and above that a reason that can never clear. This path
		// is taking the instance down by design; the pod is going either way.
		pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{
			Name:      fmt.Sprintf("%s-%d", instance.Name, ordinal),
			Namespace: instance.Namespace,
		}}
		if err := r.Delete(ctx, pod); err != nil && !apierrors.IsNotFound(err) {
			return false, err
		}
	}
	return true, nil
}

// statefulSetAbsent reports whether the instance's StatefulSet is gone or on its
// way out. Only reconcileStaleDataStorage removes it and leaves it removed:
// every other pass that reaches reconcileStatefulSet builds it back, and the
// resize path's Orphan re-template is followed by that same rebuild. So its
// absence is the signal that a teardown is the thing in flight.
func (r *KuraInstanceReconciler) statefulSetAbsent(ctx context.Context, instance *kurav1alpha1.KuraInstance) (bool, error) {
	sts := &appsv1.StatefulSet{}
	if err := r.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts); err != nil {
		if apierrors.IsNotFound(err) {
			return true, nil
		}
		return false, err
	}
	return sts.DeletionTimestamp != nil, nil
}

// staleDataStorageReason returns a non-empty reason when a data PVC can never
// serve spec as written and the StatefulSet must be recreated: it is still
// terminating from an earlier pass, or it is Bound to a volume pinned to a node
// that no longer exists (a bare-metal fleet node was reprovisioned). A
// still-present stale PVC keeps returning a reason so the caller waits for
// deletion to finish before the StatefulSet is recreated.
//
// A changed claim, in size or in storage class, is deliberately not in that
// list. It is reached the same way -- neither the bound claim nor the
// volumeClaimTemplate can be changed in place -- but it does not need the
// instance taken down to get there, and `reconcileDataStorageResize` replaces
// the volumes one replica at a time instead.
//
// Termination alone is deliberately not a reason either. Deleting a data PVC is
// the ordinary first step of that one-replica-at-a-time replacement, so reading
// any DeletionTimestamp as evidence of a prior recreate let the resize path trip
// this one within the same second and escalate a rolling rebuild into a full
// teardown. What survives is the narrower claim the check was there to make:
// once this function has decided to recreate, the StatefulSet is gone, and a PVC
// still terminating under that absence is cleanup this path is waiting on rather
// than cleanup another path is doing. The substantive reasons below need no such
// guard, because a PVC terminating for one of them still carries it -- a wrong
// storage class and a missing pinned node are both readable until the object is.
func (r *KuraInstanceReconciler) staleDataStorageReason(ctx context.Context, instance *kurav1alpha1.KuraInstance) (string, error) {
	stsGone, err := r.statefulSetAbsent(ctx, instance)
	if err != nil {
		return "", err
	}
	for ordinal := int32(0); ordinal < replicas(instance); ordinal++ {
		name := fmt.Sprintf("data-%s-%d", instance.Name, ordinal)
		pvc := &corev1.PersistentVolumeClaim{}
		if err := r.Get(ctx, types.NamespacedName{Name: name, Namespace: instance.Namespace}, pvc); err != nil {
			if apierrors.IsNotFound(err) {
				continue
			}
			return "", err
		}
		if pvc.DeletionTimestamp != nil && stsGone {
			return fmt.Sprintf("data PVC %s is still terminating from a prior recreate", name), nil
		}
		if pvc.Status.Phase == corev1.ClaimBound && pvc.Spec.VolumeName != "" {
			node, err := r.pvMissingPinnedNode(ctx, pvc.Spec.VolumeName)
			if err != nil {
				return "", err
			}
			if node != "" {
				return fmt.Sprintf("data PVC %s is bound to a volume pinned to missing node %q", name, node), nil
			}
		}
	}
	return "", nil
}

// replicasOnMissingNodes returns the bound data claims whose volume is pinned
// to a node that no longer exists, and whether another replica's claim is bound
// to a node that still does and is not being deleted. A lost claim stays lost
// while it terminates, so the passes that wait for its pod to go keep the
// one-replica replacement instead of reading it as a whole-instance teardown.
func (r *KuraInstanceReconciler) replicasOnMissingNodes(ctx context.Context, instance *kurav1alpha1.KuraInstance) ([]dataVolumeReplacement, bool, error) {
	var lost []dataVolumeReplacement
	survivor := false
	for ordinal := int32(0); ordinal < replicas(instance); ordinal++ {
		claim := &corev1.PersistentVolumeClaim{}
		if err := r.Get(ctx, types.NamespacedName{Name: fmt.Sprintf("data-%s-%d", instance.Name, ordinal), Namespace: instance.Namespace}, claim); err != nil {
			if apierrors.IsNotFound(err) {
				continue
			}
			return nil, false, err
		}
		if claim.Status.Phase != corev1.ClaimBound || claim.Spec.VolumeName == "" {
			continue
		}
		missing, err := r.pvMissingPinnedNode(ctx, claim.Spec.VolumeName)
		if err != nil {
			return nil, false, err
		}
		switch {
		case missing != "":
			lost = append(lost, dataVolumeReplacement{ordinal: ordinal, claim: claim, reason: fmt.Sprintf("node %q is gone", missing)})
		case claim.DeletionTimestamp == nil:
			survivor = true
		}
	}
	return lost, survivor, nil
}

// pvMissingPinnedNode returns the hostname a PV's required node affinity pins it
// to when that node no longer exists, or "" when the PV isn't hostname-pinned or
// its node is still present. A node-local PV keeps a hostname affinity that
// outlives the node it was carved on.
func (r *KuraInstanceReconciler) pvMissingPinnedNode(ctx context.Context, pvName string) (string, error) {
	pv := &corev1.PersistentVolume{}
	if err := r.Get(ctx, types.NamespacedName{Name: pvName}, pv); err != nil {
		if apierrors.IsNotFound(err) {
			return "", nil
		}
		return "", err
	}
	for _, hostname := range pvRequiredHostnames(pv) {
		node := &corev1.Node{}
		err := r.Get(ctx, types.NamespacedName{Name: hostname}, node)
		if apierrors.IsNotFound(err) {
			return hostname, nil
		}
		if err != nil {
			return "", err
		}
	}
	return "", nil
}

func pvcStorageClassName(pvc *corev1.PersistentVolumeClaim) string {
	if pvc.Spec.StorageClassName != nil {
		return *pvc.Spec.StorageClassName
	}
	return ""
}

// pvRequiredHostnames returns the node names a PV's required node affinity
// restricts it to: kubernetes.io/hostname for local-path PVs, and the CSI
// driver's node topology key for encrypted ones.
func pvRequiredHostnames(pv *corev1.PersistentVolume) []string {
	if pv.Spec.NodeAffinity == nil || pv.Spec.NodeAffinity.Required == nil {
		return nil
	}
	var hostnames []string
	for _, term := range pv.Spec.NodeAffinity.Required.NodeSelectorTerms {
		for _, expr := range term.MatchExpressions {
			if (expr.Key == corev1.LabelHostname || expr.Key == encryptedLocalTopologyKey) && expr.Operator == corev1.NodeSelectorOpIn {
				hostnames = append(hostnames, expr.Values...)
			}
		}
	}
	return hostnames
}

func (r *KuraInstanceReconciler) sharedSecretsResourceVersion(ctx context.Context, namespace string) (string, error) {
	secret := &corev1.Secret{}
	if err := r.Get(ctx, types.NamespacedName{Name: sharedSecretsName, Namespace: namespace}, secret); err != nil {
		if apierrors.IsNotFound(err) {
			return "", nil
		}
		return "", err
	}
	return secret.ResourceVersion, nil
}

// overrideKeys are the only kura-overrides keys a Kura pod receives. The
// ConfigMap is writable by anyone with ConfigMap write in the namespace, so an
// open envFrom would let that write shadow kura-shared-secrets (signing and
// grant keys, DSNs). Add a key here only if overriding it cannot widen access.
var overrideKeys = map[string]bool{
	"KURA_SENTRY_PULSE_TLS_OVERRIDE": true,
}

// overridesEnv returns the allow-listed keys of the operator-owned
// kura-overrides ConfigMap in namespace, sorted by name; nil when there is no
// ConfigMap or it holds none of them. Every other key is ignored.
func (r *KuraInstanceReconciler) overridesEnv(ctx context.Context, namespace string) ([]corev1.EnvVar, error) {
	configMap := &corev1.ConfigMap{}
	if err := r.Get(ctx, types.NamespacedName{Name: overridesConfigMapName, Namespace: namespace}, configMap); err != nil {
		if apierrors.IsNotFound(err) {
			return nil, nil
		}
		return nil, err
	}
	var env []corev1.EnvVar
	for key, value := range configMap.Data {
		if overrideKeys[key] {
			env = append(env, corev1.EnvVar{Name: key, Value: value})
		}
	}
	sort.Slice(env, func(i, j int) bool { return env[i].Name < env[j].Name })
	return env, nil
}

// applyOverrides lets an operator set allow-listed Kura environment variables
// without a deploy, from the kura-overrides ConfigMap, which nothing renders
// and which the write tier can edit (unlike kura-shared-secrets). The values
// are copied into env, which beats the Secret's envFrom, and their hash is a
// template annotation, so a change to them rolls every instance in the
// namespace. Without allow-listed keys the template is left as it was, so
// neither shipping this controller nor writing other keys rolls a pod.
func applyOverrides(template *corev1.PodTemplateSpec, overrides []corev1.EnvVar) {
	if len(overrides) == 0 {
		return
	}
	container := &template.Spec.Containers[0]
	hash := sha256.New()
	for _, variable := range overrides {
		container.Env = append(container.Env, variable)
		fmt.Fprintf(hash, "%s=%s\n", variable.Name, variable.Value)
	}
	if template.Annotations == nil {
		template.Annotations = map[string]string{}
	}
	template.Annotations[overridesHashAnnotation] = fmt.Sprintf("%x", hash.Sum(nil))[:16]
}

type rolloutState struct {
	phase         string
	observedImage string
	readyReplicas int32
	message       string
	imageHold     string
}

func (r *KuraInstanceReconciler) rolloutStatus(ctx context.Context, instance *kurav1alpha1.KuraInstance) (rolloutState, error) {
	sts := &appsv1.StatefulSet{}
	err := r.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts)
	if apierrors.IsNotFound(err) {
		return rolloutState{
			phase:         "Pending",
			observedImage: instance.Status.ObservedImage,
			readyReplicas: 0,
			message:       fmt.Sprintf("StatefulSet %s has not been created yet", instance.Name),
		}, nil
	}
	if err != nil {
		return rolloutState{}, err
	}
	return rolloutStatusFromStatefulSet(instance, sts), nil
}

func rolloutStatusFromStatefulSet(instance *kurav1alpha1.KuraInstance, sts *appsv1.StatefulSet) rolloutState {
	replicas := replicas(instance)
	readyReplicas := sts.Status.ReadyReplicas
	updatedReplicas := sts.Status.UpdatedReplicas
	observedImage := instance.Status.ObservedImage
	observedGeneration := sts.Status.ObservedGeneration >= sts.Generation
	revisionsMatch := sts.Status.UpdateRevision != "" && sts.Status.CurrentRevision == sts.Status.UpdateRevision
	// Kubernetes advances currentRevision only for RollingUpdate. Under OnDelete,
	// manually replaced pods can all be ready on updateRevision while currentRevision
	// still names the original template. Require the complete replica set to be updated.
	revisionReady := revisionsMatch
	if sts.Spec.UpdateStrategy.Type == appsv1.OnDeleteStatefulSetStrategyType {
		revisionReady = sts.Status.UpdateRevision != "" && sts.Status.Replicas == replicas && updatedReplicas == replicas
	}

	// The StatefulSet is read from the informer cache right after this reconcile
	// wrote the new template, so it can still be the previous object, internally
	// consistent and complete for the previous image. Its status only describes
	// the desired image when its template does.
	templateCurrent := statefulSetTemplateImage(sts) == instance.Spec.Image

	if templateCurrent && observedGeneration && revisionReady && readyReplicas >= replicas && updatedReplicas >= replicas {
		observedImage = instance.Spec.Image

		return rolloutState{
			phase:         "Ready",
			observedImage: observedImage,
			readyReplicas: readyReplicas,
			message:       fmt.Sprintf("%d/%d replicas ready on revision %s", readyReplicas, replicas, sts.Status.UpdateRevision),
		}
	}

	imageHold := ""
	if operatorImageHeld(sts) {
		imageHold = imageHoldOperator
	}
	return rolloutState{
		phase:         "Pending",
		observedImage: observedImage,
		readyReplicas: readyReplicas,
		imageHold:     imageHold,
		message: fmt.Sprintf(
			"%d/%d replicas ready, %d/%d updated, observedGeneration=%t, revisionsMatch=%t",
			readyReplicas,
			replicas,
			updatedReplicas,
			replicas,
			observedGeneration,
			revisionsMatch,
		),
	}
}

func statefulSetTemplateImage(sts *appsv1.StatefulSet) string {
	for _, container := range sts.Spec.Template.Spec.Containers {
		if container.Name == kuraContainerName {
			return container.Image
		}
	}
	return ""
}

// ceilingBudgetAdvertised reports whether a node this instance can land on
// actually publishes tuist.dev/memory-ceiling-mib.
//
// The spec flag states the server's intent; this checks it against reality. The
// CAPI provider that advertises the budget rolls to the management cluster on
// its own cadence, so the server can ask for the resource before any node
// offers it, and a pod requesting an extended resource no node advertises stays
// Pending forever. Resolving it here makes the ordering a property of the
// system rather than a runbook step, in both directions: the request appears
// within a reconcile of the provider rolling, and disappears within a reconcile
// of a node ceasing to advertise, which is what lets a provider rollback
// un-wedge Pending pods without a server deploy.
//
// Allocatable, not Capacity: that is the field the scheduler fits against. The
// kubelet mirrors externally patched extended-resource capacity into it.
func (r *KuraInstanceReconciler) ceilingBudgetAdvertised(ctx context.Context, instance *kurav1alpha1.KuraInstance) (bool, error) {
	if !instance.Spec.MemoryCeilingBinPacked {
		return false, nil
	}
	nodes := &corev1.NodeList{}
	var opts []client.ListOption
	if len(instance.Spec.NodeSelector) > 0 {
		opts = append(opts, client.MatchingLabels(instance.Spec.NodeSelector))
	}
	if err := r.List(ctx, nodes, opts...); err != nil {
		return false, err
	}
	for i := range nodes.Items {
		if quantity, ok := nodes.Items[i].Status.Allocatable[memoryCeilingResource]; ok && !quantity.IsZero() {
			return true, nil
		}
	}
	log.FromContext(ctx).Info("memory ceiling bin-packing requested but no node advertises the budget; omitting the request",
		"instance", instance.Name, "resource", memoryCeilingResource)
	return false, nil
}

func podTemplate(instance *kurav1alpha1.KuraInstance, otlpTracesEndpoint string, environment string, sharedSecretsResourceVersion string, binPackCeiling bool, gatewayGRPC bool, fastProbes bool) corev1.PodTemplateSpec {
	template := corev1.PodTemplateSpec{
		ObjectMeta: metav1.ObjectMeta{
			Labels:      labels(instance),
			Annotations: podAnnotations(instance, sharedSecretsResourceVersion),
		},
		Spec: corev1.PodSpec{
			EnableServiceLinks:            ptr(false),
			TerminationGracePeriodSeconds: ptr(terminationGracePeriodSeconds()),
			NodeSelector:                  nodeSelector(instance),
			Tolerations:                   instance.Spec.Tolerations,
			Affinity:                      instancePodAffinity(instance),
			Containers: []corev1.Container{{
				Name:            kuraContainerName,
				Image:           instance.Spec.Image,
				ImagePullPolicy: corev1.PullIfNotPresent,
				Ports:           containerPorts(instance, gatewayGRPC),
				Env:             podEnv(instance, otlpTracesEndpoint, environment, gatewayGRPC),
				EnvFrom:         sharedSecretsEnvFrom(),
				Resources:       defaultResources(instance, binPackCeiling),
				VolumeMounts:    volumeMounts(instance),
				Lifecycle:       preStopLifecycle(),
				ReadinessProbe:  readinessProbe(fastProbes),
				LivenessProbe:   livenessProbe(),
				StartupProbe:    startupProbe(fastProbes),
			}},
			Volumes: volumes(instance),
		},
	}
	applyPodDNS(instance, &template.Spec)
	return template
}

// clusterDNSOptions keep cluster DNS lookups short for pods outside the provider
// that hosts CoreDNS, where every query crosses the internet. The peer discovery
// name has four dots, so under the default ndots:5 it walks three search domains
// first: eight queries per lookup instead of two. glibc fails the whole lookup
// when one query exhausts its attempts; three two-second attempts survive more
// loss than the default two five-second ones.
var clusterDNSOptions = []corev1.PodDNSConfigOption{
	{Name: "ndots", Value: ptr("2")},
	{Name: "timeout", Value: ptr("2")},
	{Name: "attempts", Value: ptr("3")},
}

// applyPodDNS points the pods of a node-local instance at resolvers their node
// can reach, since cluster DNS is not one of them. With no search domains,
// ndots:1 sends every name straight to the nameservers as given. Every other
// instance keeps cluster DNS with clusterDNSOptions.
func applyPodDNS(instance *kurav1alpha1.KuraInstance, spec *corev1.PodSpec) {
	if instance.Spec.NodeLocalNetwork == nil {
		spec.DNSConfig = &corev1.PodDNSConfig{
			Options: append([]corev1.PodDNSConfigOption(nil), clusterDNSOptions...),
		}
		return
	}
	spec.DNSPolicy = corev1.DNSNone
	spec.DNSConfig = &corev1.PodDNSConfig{
		Nameservers: append([]string(nil), instance.Spec.NodeLocalNetwork.Nameservers...),
		Options:     []corev1.PodDNSConfigOption{{Name: "ndots", Value: ptr("1")}},
	}
}

// podAnnotations exposes Kura's Prometheus metrics to the managed
// clusters' Alloy annotation autodiscovery pipeline. Keep this aligned
// with kura/ops/helm/kura/values.yaml so controller-managed Kura pods
// publish the same telemetry surface as chart-managed ones.
func podAnnotations(instance *kurav1alpha1.KuraInstance, sharedSecretsResourceVersion string) map[string]string {
	annotations := map[string]string{}
	for key, value := range instance.Spec.PodAnnotations {
		if key != connectivityAnnotation {
			annotations[key] = value
		}
	}
	annotations["prometheus.io/scrape"] = "true"
	annotations["prometheus.io/port-name"] = "http"
	annotations["prometheus.io/path"] = "/metrics"
	if value, ok := egressClassPodAnnotation(instance); ok {
		annotations[egressClassAnnotation] = value
	}
	if sharedSecretsResourceVersion != "" {
		annotations[sharedSecretsRVAnnotation] = sharedSecretsResourceVersion
	}
	return annotations
}

// preStopLifecycle sends SIGUSR1 to the kura process so it begins
// draining, then sleeps so endpoint propagation removes the pod from
// the Service before SIGTERM lands. Mirrors the in-tree Helm chart
// behaviour at kura/ops/helm/kura/templates/statefulset.yaml.
func preStopLifecycle() *corev1.Lifecycle {
	return &corev1.Lifecycle{
		PreStop: &corev1.LifecycleHandler{
			Exec: &corev1.ExecAction{
				Command: []string{
					"/bin/sh",
					"-c",
					"KURA_PID=\"$(tr ' ' '\\n' </proc/1/task/1/children | head -n1)\" && " +
						"if [ -n \"$KURA_PID\" ]; then kill -USR1 \"$KURA_PID\"; fi && " +
						"sleep " + strconv.FormatInt(preStopDelaySeconds, 10),
				},
			},
		},
	}
}

// sharedSecretsEnvFrom mounts the kura-shared-secrets Secret if it
// exists. The Tuist control plane and operator drop authorization material
// such as KURA_AUTH_JWT_PUBLIC_KEY into this Secret so it
// stays out of the KuraInstance spec (which is readable by anyone with
// list/watch on the CR).
func sharedSecretsEnvFrom() []corev1.EnvFromSource {
	return []corev1.EnvFromSource{{
		SecretRef: &corev1.SecretEnvSource{
			LocalObjectReference: corev1.LocalObjectReference{Name: sharedSecretsName},
			Optional:             ptr(true),
		},
	}}
}

// egressBandwidthAnnotation is the standard per-pod egress annotation the
// server's reconciler renders from a region's egress_burst_mbps ("<n>M").
// Cilium's bandwidth manager paces the wire-bound leg from it; here it is
// also the source of the tenant's ceiling in the shared per-node tree.
const egressBandwidthAnnotation = "kubernetes.io/egress-bandwidth"

// egressClassIDAnnotation persists an account's shared-tree HTB classid on
// its KuraInstances ("1:<hex minor>"). The id must never change for a live
// account — the egress-tree-agent's per-node class and every pod's stamp key
// off it — so it is allocated once and carried as CR metadata rather than
// derived on the fly.
const egressClassIDAnnotation = "kura.tuist.dev/egress-class-id"

// egressClassAnnotation is the pod annotation infra/egress-tree-agent
// consumes: JSON {"classid","floor_mbps","burst_mbps"}. Inert until an agent
// runs on the pod's node.
const egressClassAnnotation = "tuist.dev/egress-class"

// Minor range for tenant classes in the shared tree. Starts well above the
// tree's structural classes (root qdisc handle 1:, root class 1:1) and stays
// under the 0xFFFF handle ceiling.
const (
	egressClassIDMinorMin uint16 = 0x100
	egressClassIDMinorMax uint16 = 0xFFFE
)

// egressBurstMbpsValue parses the egress-bandwidth annotation's integer
// Mbit/s. The bool is false when the annotation is absent or does not parse;
// the value is machine-rendered by the server, so a malformed one simply
// yields no ceiling (the tenant class then caps at the node budget).
func egressBurstMbpsValue(instance *kurav1alpha1.KuraInstance) (int64, bool) {
	raw, ok := instance.Spec.PodAnnotations[egressBandwidthAnnotation]
	if !ok {
		return 0, false
	}
	digits, hadSuffix := strings.CutSuffix(raw, "M")
	if !hadSuffix {
		return 0, false
	}
	parsed, err := strconv.ParseInt(digits, 10, 64)
	if err != nil || parsed <= 0 {
		return 0, false
	}
	return parsed, true
}

// instanceNeedsEgressClass mirrors "this instance's traffic is shaped":
// either a per-pod ceiling (the egress-bandwidth annotation) or a floor is
// configured. Cloud regions with neither never get a class.
func instanceNeedsEgressClass(instance *kurav1alpha1.KuraInstance) bool {
	_, shaped := instance.Spec.PodAnnotations[egressBandwidthAnnotation]
	return shaped || instance.Spec.EgressGuaranteedMbps > 0
}

func parseEgressClassID(value string) (uint16, bool) {
	rest, ok := strings.CutPrefix(value, "1:")
	if !ok {
		return 0, false
	}
	minor, err := strconv.ParseUint(rest, 16, 16)
	if err != nil || uint16(minor) < egressClassIDMinorMin || uint16(minor) > egressClassIDMinorMax {
		return 0, false
	}
	return uint16(minor), true
}

func formatEgressClassID(minor uint16) string {
	return fmt.Sprintf("1:%x", minor)
}

// egressClassIDCandidate is the deterministic starting point of an account's
// id probe, so re-allocation lands on the same id as long as it is free.
func egressClassIDCandidate(account string) uint16 {
	hash := fnv.New32a()
	_, _ = hash.Write([]byte(account))
	span := uint32(egressClassIDMinorMax-egressClassIDMinorMin) + 1
	return egressClassIDMinorMin + uint16(hash.Sum32()%span)
}

// allocateEgressClassID linearly probes from the account's hash candidate to
// the first unclaimed minor.
func allocateEgressClassID(account string, used map[uint16]bool) (uint16, error) {
	span := uint32(egressClassIDMinorMax-egressClassIDMinorMin) + 1
	candidate := uint32(egressClassIDCandidate(account) - egressClassIDMinorMin)
	for i := uint32(0); i < span; i++ {
		minor := egressClassIDMinorMin + uint16((candidate+i)%span)
		if !used[minor] {
			return minor, nil
		}
	}
	return 0, fmt.Errorf("egress classid space exhausted for account %s", account)
}

// reconcileEgressClassID gives a shaped instance its account's stable class
// id. All instances of an account share one id (the id keys the tenant's
// class on every node), so allocation looks across the namespace's
// KuraInstances: adopt the account's existing claim if any, else probe from
// the account-hash candidate.
//
// The decision is first taken from the informer cache, which is what every
// reconcile of an already-allocated instance ends on and costs no apiserver
// read. Only a change is decided again, under egressClassMu, from a list read
// through APIReader: the informer cache updates asynchronously after Update,
// so a cached List during a back-to-back allocation burst could miss another
// reconcile's fresh claim and duplicate its minor. A quorum read always sees
// the completed Update, and the mutex keeps concurrent reconciles from
// deciding against the same read. The deterministic duplicate rule (smallest
// account handle keeps a doubly-claimed id, smallest minor wins within an
// account) still makes any duplicate from outside this loop — say a
// hand-edited annotation — self-heal instead of flapping.
func (r *KuraInstanceReconciler) reconcileEgressClassID(ctx context.Context, instance *kurav1alpha1.KuraInstance) error {
	if !instanceNeedsEgressClass(instance) {
		return nil
	}

	cached := &kurav1alpha1.KuraInstanceList{}
	if err := r.List(ctx, cached, client.InNamespace(instance.Namespace)); err != nil {
		return err
	}
	desired, err := desiredEgressClassID(instance.Spec.AccountHandle, cached.Items)
	if err != nil {
		return err
	}
	if instance.Annotations[egressClassIDAnnotation] == formatEgressClassID(desired) {
		return nil
	}

	r.egressClassMu.Lock()
	defer r.egressClassMu.Unlock()
	live := &kurav1alpha1.KuraInstanceList{}
	if err := r.APIReader.List(ctx, live, client.InNamespace(instance.Namespace)); err != nil {
		return err
	}
	desired, err = desiredEgressClassID(instance.Spec.AccountHandle, live.Items)
	if err != nil {
		return err
	}
	if instance.Annotations[egressClassIDAnnotation] == formatEgressClassID(desired) {
		return nil
	}
	if instance.Annotations == nil {
		instance.Annotations = map[string]string{}
	}
	instance.Annotations[egressClassIDAnnotation] = formatEgressClassID(desired)
	return r.Update(ctx, instance)
}

func desiredEgressClassID(account string, instances []kurav1alpha1.KuraInstance) (uint16, error) {
	used := map[uint16]bool{}
	owner := map[uint16]string{}
	for i := range instances {
		other := &instances[i]
		minor, ok := parseEgressClassID(other.Annotations[egressClassIDAnnotation])
		if !ok {
			continue
		}
		used[minor] = true
		if current, taken := owner[minor]; !taken || other.Spec.AccountHandle < current {
			owner[minor] = other.Spec.AccountHandle
		}
	}

	var desired uint16
	for minor, owningAccount := range owner {
		if owningAccount == account && (desired == 0 || minor < desired) {
			desired = minor
		}
	}
	if desired != 0 {
		return desired, nil
	}
	return allocateEgressClassID(account, used)
}

// egressClassPodAnnotation renders the agent's pod annotation. Absent until
// the class id is allocated (the reconcile order guarantees allocation runs
// first) and on unshaped instances. Burst 0 means "no per-tenant ceiling":
// the agent then caps the class at the node budget only.
func egressClassPodAnnotation(instance *kurav1alpha1.KuraInstance) (string, bool) {
	if !instanceNeedsEgressClass(instance) {
		return "", false
	}
	minor, ok := parseEgressClassID(instance.Annotations[egressClassIDAnnotation])
	if !ok {
		return "", false
	}
	burst, _ := egressBurstMbpsValue(instance)
	payload := struct {
		ClassID   string `json:"classid"`
		FloorMbps int64  `json:"floor_mbps"`
		BurstMbps int64  `json:"burst_mbps"`
	}{
		ClassID:   formatEgressClassID(minor),
		FloorMbps: int64(instance.Spec.EgressGuaranteedMbps),
		BurstMbps: burst,
	}
	encoded, _ := json.Marshal(payload)
	return string(encoded), true
}

// configurePodEgressBandwidth drops the Cilium egress-bandwidth annotation from
// pods the egress-tree agent shapes. The agent's HTB class already enforces the
// same ceiling (egressClassPodAnnotation carries it), and Cilium's per-pod pacing
// on top of it stalls a busy cache: its EDT program keeps one departure time per
// pod, every BBR-paced packet with a later timestamp moves it forward, and so the
// slowest connection sets the departure time for all of them. A remote-execution build
// measured input fetches at 23 s through one such pod and 1.1 s with only the
// annotation removed. Pods elsewhere keep it, since there it is the only cap.
//
// Dropping it changes the template, so it lands only with a change that
// restarts the pods anyway (a new StatefulSet or a new image) and stays dropped
// once a template no longer carries it.
func configurePodEgressBandwidth(instance *kurav1alpha1.KuraInstance, template, previous *corev1.PodTemplateSpec, egressTreePools []string) {
	if _, ok := template.Annotations[egressBandwidthAnnotation]; !ok {
		return
	}
	if _, ok := template.Annotations[egressClassAnnotation]; !ok {
		return
	}
	if !slices.Contains(egressTreePools, template.Spec.NodeSelector[nodePoolLabel]) {
		return
	}
	_, retained := previous.Annotations[egressBandwidthAnnotation]
	imageChanged := false
	for _, container := range previous.Spec.Containers {
		if container.Name == kuraContainerName && container.Image != instance.Spec.Image {
			imageChanged = true
		}
	}
	if retained && !imageChanged {
		return
	}
	delete(template.Annotations, egressBandwidthAnnotation)
}

// egressMbpsResource is the integer extended resource a shared bare-metal node
// advertises as capacity (the CAPI provider patches it from the box's egress
// budget) and a cache pod reserves as a request==limit. It lets the scheduler
// bin-pack instances against the box's egress budget. See
// KuraInstanceSpec.EgressGuaranteedMbps.
const egressMbpsResource corev1.ResourceName = "tuist.dev/egress-mbps"

// memoryCeilingResource is the integer extended resource a shared bare-metal
// node advertises so the scheduler can bin-pack memory *ceilings*, which
// oversubscribe the box by design and are therefore invisible to the native
// requests.memory bin-pack. The CAPI provider advertises the matching capacity
// as a multiple of node allocatable. See KuraInstanceSpec.MemoryCeilingMib.
const memoryCeilingResource corev1.ResourceName = "tuist.dev/memory-ceiling-mib"

// kuraContainerName is the pod's Kura container. The Downward API's
// resourceFieldRef names it explicitly, and a name that does not match a
// container in the pod fails admission, so both sites read this.
const kuraContainerName = "kura"

// Applied when an instance carries no explicit profile, which keeps a CR
// written before the memory profile existed on the shape it already had.
//
// The ceiling is twice the floor. Below 2x the memory-ceiling bin-pack never
// binds, because the native requests.memory pack is the tighter of the two, so
// the extra resource buys nothing. The 60% soft watermark also has to clear a
// real burst by more than the runtime's 0.9x recovery hysteresis: at a 1.5x
// ceiling the recovery threshold lands under the largest burst already
// observed, so a single trip into shedding would last the whole burst.
const (
	defaultMemoryFloorMib   int32 = 2048
	defaultMemoryCeilingMib int32 = 4096
)

// Memory floor and ceiling are deliberately different. Kura sizes every
// admission pool from the cgroup limit at startup (soft limit 60%, hard limit
// 85% of it; the public response-stream pool is half the remaining 15%), and
// those pools are semaphores, not allocations — a higher ceiling costs nothing
// until a burst arrives. The floor is the standing reservation, and the shared
// bare-metal boxes reserve several times the working set the fleet actually
// peaks at, so raising it in step would exhaust a box's schedulable memory
// without serving a single extra byte.
func defaultResources(instance *kurav1alpha1.KuraInstance, binPackCeiling bool) corev1.ResourceRequirements {
	// The plan's profile, raised where the instance's admission pool demand
	// has outgrown it (see memory_autosize.go).
	floorMib, ceilingMib := memoryProfileMib(instance)

	// The request is observed per instance (see cpu_autosize.go); the ceiling
	// is the plan's, and bounds it because the API rejects a limit under its
	// request.
	cpuMilli := cpuRequestMilli(instance)
	cpuCeilingMilli := instance.Spec.CPUCeilingMilli
	if cpuCeilingMilli > 0 && cpuCeilingMilli < cpuRequestBands[0] {
		cpuCeilingMilli = cpuRequestBands[0]
	}
	if cpuCeilingMilli > 0 && cpuMilli > cpuCeilingMilli {
		cpuMilli = cpuCeilingMilli
	}

	r := corev1.ResourceRequirements{
		Requests: corev1.ResourceList{
			corev1.ResourceCPU:    *resource.NewMilliQuantity(int64(cpuMilli), resource.DecimalSI),
			corev1.ResourceMemory: mibQuantity(floorMib),
		},
		Limits: corev1.ResourceList{
			corev1.ResourceMemory: mibQuantity(ceilingMib),
		},
	}
	if cpuCeilingMilli > 0 {
		r.Limits[corev1.ResourceCPU] = *resource.NewMilliQuantity(int64(cpuCeilingMilli), resource.DecimalSI)
	}
	// Ceiling bin-packing is opt-in per region, for the same reason the egress
	// floor is: a pod that requests an extended resource its node does not
	// advertise never schedules. The caller resolves this against the live node
	// budget rather than trusting the spec alone.
	if binPackCeiling {
		q := *resource.NewQuantity(int64(ceilingMib), resource.DecimalSI)
		r.Requests[memoryCeilingResource] = q
		r.Limits[memoryCeilingResource] = q
	}
	// LVM capacity is independent of kubelet's filesystem. Extended resources
	// require equal requests and limits; legacy disk requests have no limit
	// because ephemeral-storage eviction measures logs, layers and emptyDir.
	if storage := diskReservation(instance); !storage.IsZero() {
		disk := diskResource(instance)
		r.Requests[disk] = storage
		if disk == kuraDiskResource {
			r.Limits[disk] = storage
		}
	}
	// Egress floor: reserve the region's guaranteed Mbps as the
	// tuist.dev/egress-mbps extended resource (request == limit; extended
	// resources are integer and non-overcommittable) so the scheduler bin-packs
	// cache pods against the node's advertised egress budget. Unset on cloud
	// regions whose NIC isn't shared.
	if mbps := instance.Spec.EgressGuaranteedMbps; mbps > 0 {
		q := *resource.NewQuantity(int64(mbps), resource.DecimalSI)
		r.Requests[egressMbpsResource] = q
		r.Limits[egressMbpsResource] = q
	}
	return r
}

func mibQuantity(mib int32) resource.Quantity {
	return *resource.NewQuantity(int64(mib)*1024*1024, resource.BinarySI)
}

func publicIngressAnnotations() map[string]string {
	return streamingIngressAnnotations("HTTP")
}

func grpcIngressAnnotations() map[string]string {
	annotations := streamingIngressAnnotations("GRPC")
	// The gRPC service paths are anchored regexes (see grpcPublicPathPrefixes);
	// use-regex makes ingress-nginx render them as `location ~* ...` so real
	// REAPI/ByteStream/BEP method paths match.
	//
	// The whole path-split scheme (use-regex + per-location backend-protocol on
	// a host shared with the public Ingress) is ingress-nginx specific. A
	// non-nginx controller (Traefik/Contour/HAProxy/Cilium) ignores these
	// nginx.ingress.kubernetes.io/* annotations and routes gRPC to the HTTP
	// backend, so the IngressClass the Kura Ingress targets must be served by
	// ingress-nginx.
	annotations["nginx.ingress.kubernetes.io/use-regex"] = "true"
	return annotations
}

// customerRecordTTLSeconds is how long a resolver may keep pointing a
// customer at a region.
//
// A cache client resolves a name once and then holds the connection, so when a
// region stops serving a name the client depends on DNS handing it another
// one. The gateways refuse names they do not serve (ssl-reject-handshake in
// infra/helm/platform), which turns that into a retry rather than a silent
// failure, and this bounds how long the retrying lasts. The provider default
// is 300s; these names are resolved once per connection, so a shorter one
// costs little and 60s is the floor the DNS provider accepts.
const customerRecordTTLSeconds = "60"

func streamingIngressAnnotations(backendProtocol string) map[string]string {
	return map[string]string{
		"external-dns.alpha.kubernetes.io/ttl":                customerRecordTTLSeconds,
		"nginx.ingress.kubernetes.io/backend-protocol":        backendProtocol,
		"nginx.ingress.kubernetes.io/proxy-body-size":         "0",
		"nginx.ingress.kubernetes.io/proxy-buffering":         "off",
		"nginx.ingress.kubernetes.io/proxy-request-buffering": "off",
		"nginx.ingress.kubernetes.io/proxy-read-timeout":      "3600",
		"nginx.ingress.kubernetes.io/proxy-send-timeout":      "3600",
	}
}

// reconcileNetworkPolicy keeps inter-tenant traffic off the Kura pods on
// the shared kura node pool. Selector traffic is allowed only between
// pods of the same KuraInstance, from same-account Kura peers, and from
// in-cluster Services such as the regional Kura ingress. Egress is left
// default-allow because the runtime needs to reach the Tuist API for
// license/JWT validation and the OTLP collector.
func (r *KuraInstanceReconciler) reconcileNetworkPolicy(ctx context.Context, instance *kurav1alpha1.KuraInstance) error {
	policy := &networkingv1.NetworkPolicy{ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace}}
	_, err := controllerutil.CreateOrUpdate(ctx, r.Client, policy, func() error {
		if err := controllerutil.SetControllerReference(instance, policy, r.Scheme); err != nil {
			return err
		}
		policy.Labels = labels(instance)
		policy.Spec.PodSelector = metav1.LabelSelector{MatchLabels: selectorLabels(instance)}
		policy.Spec.PolicyTypes = []networkingv1.PolicyType{networkingv1.PolicyTypeIngress}
		ingress := []networkingv1.NetworkPolicyIngressRule{
			{
				// Ingress from this instance's own pods (peer
				// replication, headless DNS bootstrap).
				From: []networkingv1.NetworkPolicyPeer{
					{PodSelector: &metav1.LabelSelector{MatchLabels: selectorLabels(instance)}},
				},
			},
			{
				// Same-account Kura peers in other regions share
				// artifacts through the internal mTLS peer port.
				From: []networkingv1.NetworkPolicyPeer{
					{PodSelector: &metav1.LabelSelector{MatchLabels: accountPeerSelectorLabels(instance)}},
				},
				Ports: []networkingv1.NetworkPolicyPort{
					{Port: ptr(intstr.FromString("peer")), Protocol: ptr(corev1.ProtocolTCP)},
				},
			},
			{
				// Tuist server pod-list calls and internal health
				// checks. Limit the plaintext cache port (co-hosted
				// HTTP + gRPC) to in-cluster peers; the JWT layer in
				// the runtime is the auth boundary.
				//
				// This does NOT cover the regional Kura gateway. That
				// runs host-network, so its traffic carries Cilium's
				// host / remote-node identity rather than a pod one,
				// and no namespaceSelector or ipBlock here can select
				// it. The platform chart grants it separately, in
				// templates/kura-gateway-network-policy.yaml.
				From: []networkingv1.NetworkPolicyPeer{
					{NamespaceSelector: &metav1.LabelSelector{}},
				},
				Ports: []networkingv1.NetworkPolicyPort{
					{Port: ptr(intstr.FromString("http")), Protocol: ptr(corev1.ProtocolTCP)},
					{Port: ptr(intstr.FromString("grpc")), Protocol: ptr(corev1.ProtocolTCP)},
				},
			},
		}
		if len(instance.Spec.ClientCIDRs) > 0 {
			// NodePort clients keep their original source address
			// (externalTrafficPolicy: Local), which no
			// namespaceSelector can match.
			peers := make([]networkingv1.NetworkPolicyPeer, 0, len(instance.Spec.ClientCIDRs))
			for _, cidr := range instance.Spec.ClientCIDRs {
				peers = append(peers, networkingv1.NetworkPolicyPeer{IPBlock: &networkingv1.IPBlock{CIDR: cidr}})
			}
			ingress = append(ingress, networkingv1.NetworkPolicyIngressRule{
				From: peers,
				Ports: []networkingv1.NetworkPolicyPort{
					{Port: ptr(intstr.FromString("http")), Protocol: ptr(corev1.ProtocolTCP)},
				},
			})
		}
		if crossRegionRuntimeEnabled(instance) {
			// Any instance that peers cross-region receives peer connections
			// whose source is SNATed, so no pod/namespace selector can match —
			// allow the peer port from anywhere. Two SNAT paths need this, not
			// just one:
			//   1. off-cluster self-hosted nodes reaching the public peer
			//      LoadBalancer (externalTrafficPolicy: Cluster SNATs to a node IP);
			//   2. same-account peers in another region whose in-cluster
			//      pod-to-pod traffic is SNATed across the CNI/provider boundary
			//      (e.g. a Dedibox region dialing a Scaleway NodePort region).
			// Gating this on MeshPublicPeerHost missed case 2: a mesh region
			// without a public host (e.g. a NodePort runner-cache node) would
			// silently reject cross-provider peers and never finish bootstrap.
			// The mutual-TLS client-cert check against the account CA is the auth
			// boundary; a connection without a valid account-CA leaf fails the
			// handshake, so opening the port by IP grants no access on its own.
			ingress = append(ingress, networkingv1.NetworkPolicyIngressRule{
				From: []networkingv1.NetworkPolicyPeer{
					{IPBlock: &networkingv1.IPBlock{CIDR: "0.0.0.0/0"}},
				},
				Ports: []networkingv1.NetworkPolicyPort{
					{Port: ptr(intstr.FromString("peer")), Protocol: ptr(corev1.ProtocolTCP)},
				},
			})
		}
		policy.Spec.Ingress = ingress
		return nil
	})
	return err
}

// nodePoolLabel names a node's Cluster API pool, which every instance's node
// selector pins.
const nodePoolLabel = "node.cluster.x-k8s.io/pool"

func defaultNodeSelector() map[string]string {
	return map[string]string{nodePoolLabel: "kura"}
}

func nodeSelector(instance *kurav1alpha1.KuraInstance) map[string]string {
	if len(instance.Spec.NodeSelector) == 0 {
		selector := defaultNodeSelector()
		if instance.Spec.StorageClassName == thinLocalStorageClass {
			selector["tuist.dev/kura-thin-ready"] = "true"
		}
		return selector
	}
	selector := make(map[string]string, len(instance.Spec.NodeSelector))
	for key, value := range instance.Spec.NodeSelector {
		selector[key] = value
	}
	if instance.Spec.StorageClassName == thinLocalStorageClass {
		selector["tuist.dev/kura-thin-ready"] = "true"
	}
	return selector
}

// instancePodAffinity co-locates all of an account's Kura pods (an instance's
// primary + warm standby) on a single box. Co-location, not spreading: the
// standby exists for gapless rolling deploys (in-box pod failover), and
// box-level resilience comes from the regenerable cache + cross-region mesh, not
// from a same-box replica. Different accounts still spread across a region's
// boxes via the egress (tuist.dev/egress-mbps) + cpu/memory bin-packing.
//
// Preferred co-location permits placement and evacuation across hosts when a
// single host cannot fit the whole instance. The gateway routes to the primary
// Service regardless of the primary pod's host.
//
// An instance with a ReplicaSpreadTopologyKey spreads instead: its replicas
// may not share a value of that node label, so a region spanning sites keeps
// one replica per site.
func instancePodAffinity(instance *kurav1alpha1.KuraInstance) *corev1.Affinity {
	spread := instance.Spec.ReplicaSpreadTopologyKey
	if spread != "" {
		var terms []corev1.PodAffinityTerm
		if spread == corev1.LabelHostname {
			terms = append(terms, corev1.PodAffinityTerm{TopologyKey: corev1.LabelHostname, LabelSelector: &metav1.LabelSelector{MatchLabels: selectorLabels(instance)}})
		}
		if spread != "" && spread != corev1.LabelHostname {
			terms = append(terms, corev1.PodAffinityTerm{TopologyKey: spread, LabelSelector: &metav1.LabelSelector{MatchLabels: selectorLabels(instance)}})
		}
		return &corev1.Affinity{
			PodAntiAffinity: &corev1.PodAntiAffinity{RequiredDuringSchedulingIgnoredDuringExecution: terms},
		}
	}
	return &corev1.Affinity{
		PodAffinity: &corev1.PodAffinity{
			PreferredDuringSchedulingIgnoredDuringExecution: []corev1.WeightedPodAffinityTerm{{
				Weight: 100,
				PodAffinityTerm: corev1.PodAffinityTerm{
					TopologyKey:   "kubernetes.io/hostname",
					LabelSelector: &metav1.LabelSelector{MatchLabels: selectorLabels(instance)},
				},
			}},
		},
	}
}

// baseEnv carries only the values the controller must set: identity,
// per-pod paths, peer wiring, the drain timeout that has to stay in
// sync with the pod's terminationGracePeriodSeconds, and bounded cache
// budgets for the managed memory profile (see defaultResources). Other
// resource-shaped knobs are derived from the pod's cgroup and rlimit
// at runtime startup. See kura/crates/kura-core/src/config.rs::DerivedRuntimeDefaults.
func baseEnv(instance *kurav1alpha1.KuraInstance, otlpTracesEndpoint string, environment string) []corev1.EnvVar {
	if environment == "" {
		environment = "production"
	}
	// Mesh instances discover ALL of the account's in-cluster pods (every
	// region) as Local-scope peers via the account peer Service, so managed↔
	// managed peers dial each other pod-to-pod directly instead of hairpinning
	// cross-region replication through the public peer gateway. Discovery scope
	// is addressing-only in the runtime (replication policy is unchanged); the
	// off-cluster self-hosted direction still routes through the gateway URL
	// (KURA_PEER_GATEWAY_URL + the ?scope=global status path) and the static
	// KURA_PEERS list, so no global DNS discovery is needed here.
	discoveryDNSName := fmt.Sprintf("%s.$(POD_NAMESPACE).svc.cluster.local", headlessServiceName(instance))
	if crossRegionRuntimeEnabled(instance) {
		discoveryDNSName = accountPeerServiceDNSName(instance)
	}
	// A node-local pod resolves no cluster name, and outside the mesh it has no
	// peer to find, so it is given no peer Service to look up.
	if instance.Spec.NodeLocalNetwork != nil && !instance.Spec.Mesh {
		discoveryDNSName = ""
	}
	env := []corev1.EnvVar{
		{Name: "POD_NAME", ValueFrom: &corev1.EnvVarSource{FieldRef: &corev1.ObjectFieldSelector{FieldPath: "metadata.name"}}},
		{Name: "POD_NAMESPACE", ValueFrom: &corev1.EnvVarSource{FieldRef: &corev1.ObjectFieldSelector{FieldPath: "metadata.namespace"}}},
		{Name: "KURA_PORT", Value: fmt.Sprintf("%d", httpPort)},
		// Transitional no-op for pre-cohosted images only: images at or
		// below the last dedicated-listener release hard-require
		// KURA_GRPC_PORT (required_value) and exit(1) without it, and the
		// controller rewrites every pod template on its reconcile loop —
		// without this a still-pinned instance would crash-loop, taking
		// the HTTP cache down with it. Co-hosted images ignore unknown
		// env. The value is the old default; old images validate it
		// differs from KURA_INTERNAL_PORT/KURA_HTTPS_PORT. Remove once
		// the fleet is fully past the co-hosted floor (tracked in #11654).
		{Name: "KURA_GRPC_PORT", Value: "50051"},
		{Name: "KURA_TENANT_ID", Value: instance.Spec.TenantID},
		{Name: "KURA_REGION", Value: instance.Spec.Region},
		{Name: "KURA_TMP_DIR", Value: "/var/cache/kura/tmp"},
		{Name: "KURA_DATA_DIR", Value: "/var/cache/kura"},
		{Name: "KURA_NODE_URL", Value: renderPodNodeURL(instance, "$(POD_NAME)", "$(POD_NAMESPACE)")},
		{Name: "KURA_DISCOVERY_DNS_NAME", Value: discoveryDNSName},
		{Name: "KURA_INTERNAL_PORT", Value: fmt.Sprintf("%d", peerPort)},
		{Name: "KURA_INTERNAL_TLS_CA_CERT_PATH", Value: peerTLSMountPath + "/" + peerTLSCAFile},
		{Name: "KURA_INTERNAL_TLS_CERT_PATH", Value: peerTLSMountPath + "/" + peerTLSCertFile},
		{Name: "KURA_INTERNAL_TLS_KEY_PATH", Value: peerTLSMountPath + "/" + peerTLSKeyFile},
		{Name: "KURA_DRAIN_COMPLETION_TIMEOUT_MS", Value: strconv.FormatInt(drainCompletionTimeoutMs, 10)},
		{Name: "KURA_OTEL_SERVICE_NAME", Value: "$(POD_NAME)"},
		// Kura reads its ceiling from the cgroup, but requests.memory never
		// reaches the container, and the two answer different questions. The
		// ceiling bounds everything; the floor bounds what Kura may hold in
		// anonymous memory, since anything anonymous above the floor is
		// unprotected and the kernel's only remedy for it is the OOM killer.
		// Publishing the floor lets Kura size its admission budget from what it
		// is guaranteed and leave the floor-to-ceiling gap to page cache and
		// mmap-served segments, which reclaim instead. Divisor 1 yields bytes;
		// resourceFieldRef rounds up to it.
		{Name: "KURA_MEMORY_FLOOR_BYTES", ValueFrom: &corev1.EnvVarSource{ResourceFieldRef: &corev1.ResourceFieldSelector{
			ContainerName: kuraContainerName,
			Resource:      "requests.memory",
			Divisor:       resource.MustParse("1"),
		}}},
	}
	if !hasEnvVar(instance.Spec.ExtraEnv, environmentEnvVar) {
		env = append(env, corev1.EnvVar{Name: environmentEnvVar, Value: environment})
	}
	if otlpTracesEndpoint != "" && !hasEnvVar(instance.Spec.ExtraEnv, otlpTracesEndpointEnvVar) {
		env = append(env, corev1.EnvVar{Name: otlpTracesEndpointEnvVar, Value: otlpTracesEndpoint})
	}
	for _, defaultEnv := range managedCacheEnvDefaults() {
		if !hasEnvVar(instance.Spec.ExtraEnv, defaultEnv.Name) {
			env = append(env, defaultEnv)
		}
	}
	// When the account peer plane is exposed publicly, advertise the public
	// gateway URL so an off-cluster self-hosted node replicates through the
	// gateway instead of the managed pods' in-cluster addresses (which it can't
	// reach). It reaches this node via the `?scope=global` status path, which
	// returns this gateway URL; in-cluster peers use Local-scope discovery
	// (KURA_DISCOVERY_DNS_NAME above) and dial pod-to-pod directly.
	if meshManagedPeerTLS(instance) && instance.Spec.MeshPublicPeerHost != "" {
		env = append(env, corev1.EnvVar{
			Name:  "KURA_PEER_GATEWAY_URL",
			Value: fmt.Sprintf("https://%s:%d", instance.Spec.MeshPublicPeerHost, peerPort),
		})
	}
	// Seed the account's self-hosted nodes as static peers so the managed
	// mesh dials them (the managed->self-hosted replication leg). In-cluster
	// peers are still discovered through the headless Services above; these
	// are additive.
	if len(instance.Spec.MeshExternalPeers) > 0 {
		env = append(env, corev1.EnvVar{Name: "KURA_PEERS", Value: strings.Join(instance.Spec.MeshExternalPeers, ",")})
	}
	return env
}

func podEnv(instance *kurav1alpha1.KuraInstance, otlpTracesEndpoint string, environment string, gatewayGRPC bool) []corev1.EnvVar {
	env := baseEnv(instance, otlpTracesEndpoint, environment)
	if gatewayGRPC {
		env = append(env, corev1.EnvVar{Name: gatewayGRPCPortEnvVar, Value: fmt.Sprintf("%d", gatewayGRPCPort)})
	}
	return append(env, instance.Spec.ExtraEnv...)
}

func managedCacheEnvDefaults() []corev1.EnvVar {
	return []corev1.EnvVar{
		{Name: snapshotCacheMaxBytesEnvVar, Value: "67108864"},
		{Name: manifestCacheMaxBytesEnvVar, Value: "33554432"},
		{Name: metadataStoreReadCacheBytesEnvVar, Value: "33554432"},
	}
}

func hasEnvVar(env []corev1.EnvVar, name string) bool {
	for _, envVar := range env {
		if envVar.Name == name {
			return true
		}
	}
	return false
}

// containerPorts exposes the plain co-hosted cache port (HTTP + h2c gRPC), the
// internal mTLS peer port, and the gRPC-only gateway port on templates that
// carry it. Customer-facing TLS terminates at the regional Kura ingress, not
// inside each Kura runtime pod.
func containerPorts(instance *kurav1alpha1.KuraInstance, gatewayGRPC bool) []corev1.ContainerPort {
	ports := []corev1.ContainerPort{
		{Name: "http", ContainerPort: httpPort},
		{Name: "peer", ContainerPort: peerPort},
	}
	if gatewayGRPC {
		ports = append(ports, corev1.ContainerPort{Name: "grpc", ContainerPort: gatewayGRPCPort})
	}
	return ports
}

func volumeMounts(instance *kurav1alpha1.KuraInstance) []corev1.VolumeMount {
	mounts := []corev1.VolumeMount{
		{Name: "data", MountPath: "/var/cache/kura"},
		{Name: peerTLSVolumeName, MountPath: peerTLSMountPath, ReadOnly: true},
	}
	return mounts
}

func volumes(instance *kurav1alpha1.KuraInstance) []corev1.Volume {
	volumes := []corev1.Volume{{
		Name: peerTLSVolumeName,
		VolumeSource: corev1.VolumeSource{Secret: &corev1.SecretVolumeSource{
			SecretName: peerTLSSecretName(instance),
		}},
	}}
	return volumes
}

func dataVolumeClaim(instance *kurav1alpha1.KuraInstance) corev1.PersistentVolumeClaim {
	storage := storageQuantity(instance)
	pvc := corev1.PersistentVolumeClaim{
		ObjectMeta: metav1.ObjectMeta{Name: "data", Labels: labels(instance)},
		Spec: corev1.PersistentVolumeClaimSpec{
			AccessModes: []corev1.PersistentVolumeAccessMode{corev1.ReadWriteOncePod},
			Resources:   corev1.VolumeResourceRequirements{Requests: corev1.ResourceList{corev1.ResourceStorage: storage}},
		},
	}
	if instance.Spec.StorageClassName != "" {
		pvc.Spec.StorageClassName = &instance.Spec.StorageClassName
	}
	return pvc
}

func storageQuantity(instance *kurav1alpha1.KuraInstance) resource.Quantity {
	if instance.Spec.StorageSize != "" {
		if storage, err := resource.ParseQuantity(instance.Spec.StorageSize); err == nil {
			return storage
		}
	}
	return resource.MustParse("200Gi")
}

func httpProbe(path string, initialDelay, period int32) *corev1.Probe {
	return &corev1.Probe{
		ProbeHandler:        corev1.ProbeHandler{HTTPGet: &corev1.HTTPGetAction{Path: path, Port: intstr.FromString("http")}},
		InitialDelaySeconds: initialDelay,
		PeriodSeconds:       period,
		TimeoutSeconds:      5,
	}
}

// readinessProbe and startupProbe come in two timings with the same budgets.
// The fast timings notice a started pod within a second of it serving, instead
// of after a 10s period (and, for readiness, a 5s initial delay), which is most
// of what a new instance spends between its pods starting and its endpoint
// answering. The legacy timings stay on pods that are not being
// replaced: probes are part of the pod template, so switching every instance
// at once would roll the whole fleet outside the runtime rollout gate. See
// templateUsesFastProbes.
//
// A fast probe times out after its period rather than the legacy 5s. The
// kubelet runs a pod's probes one at a time, so a probe that hangs fails once
// per timeout when that is the longer of the two, and a 5s timeout would stretch
// the startup budget to 25 minutes and the readiness budget to 150 seconds.
func readinessProbe(fast bool) *corev1.Probe {
	if !fast {
		return httpProbe("/ready", 5, legacyProbePeriodSeconds)
	}
	probe := httpProbe("/ready", 0, fastProbePeriodSeconds)
	probe.TimeoutSeconds = fastProbePeriodSeconds
	probe.FailureThreshold = readinessFailureBudgetSeconds / fastProbePeriodSeconds
	return probe
}

func startupProbe(fast bool) *corev1.Probe {
	period := legacyProbePeriodSeconds
	if fast {
		period = fastProbePeriodSeconds
	}
	probe := httpProbe("/up", 0, period)
	if fast {
		probe.TimeoutSeconds = fastProbePeriodSeconds
	}
	probe.FailureThreshold = startupBudgetSeconds / period
	return probe
}

// templateUsesFastProbes reports whether the template about to be written takes
// the fast probe timings. It does when the update lands on pods that are
// created anyway, so adopting them costs no extra roll: a StatefulSet being
// created, or one whose image is changing. A template already on the fast
// timings keeps them.
func templateUsesFastProbes(sts *appsv1.StatefulSet, instance *kurav1alpha1.KuraInstance) bool {
	if sts.ResourceVersion == "" {
		return true
	}
	for _, container := range sts.Spec.Template.Spec.Containers {
		if container.Name != kuraContainerName {
			continue
		}
		if container.Image != instance.Spec.Image {
			return true
		}
		if container.ReadinessProbe != nil && container.ReadinessProbe.PeriodSeconds == fastProbePeriodSeconds {
			return true
		}
	}
	return false
}

// templateSchedulerName returns the scheduler the template about to be written
// names. The configured one is adopted only where the pods are created anyway,
// as with templateUsesFastProbes: a new StatefulSet or an image change. Moving
// a running replica is not free, since its thin volume is node-local and the
// move refills it from a peer, so switching schedulers never rolls an instance
// on its own. Every other template keeps the scheduler it already names, which
// is also why turning the flag off does not move pods back: keep the scheduler
// deployed until they have rolled onto the default on an image change.
func templateSchedulerName(sts *appsv1.StatefulSet, instance *kurav1alpha1.KuraInstance, configured string) string {
	if sts.ResourceVersion == "" {
		return configured
	}
	for _, container := range sts.Spec.Template.Spec.Containers {
		if container.Name == kuraContainerName && container.Image != instance.Spec.Image {
			return configured
		}
	}
	return sts.Spec.Template.Spec.SchedulerName
}

func livenessProbe() *corev1.Probe {
	probe := httpProbe("/up", 20, 20)
	probe.TerminationGracePeriodSeconds = ptr(livenessTerminationGraceSeconds)
	return probe
}

func ports() []corev1.ServicePort {
	return []corev1.ServicePort{
		{Name: "http", Port: httpPort, TargetPort: intstr.FromString("http")},
		{Name: "peer", Port: peerPort, TargetPort: intstr.FromString("peer")},
		{Name: "grpc", Port: gatewayGRPCPort, TargetPort: intstr.FromString("grpc")},
	}
}

// externalPorts deliberately omits peer: replication stays mTLS-only
// between cluster pods, never exposed at the node boundary.
func externalPorts() []corev1.ServicePort {
	return []corev1.ServicePort{
		{Name: "http", Port: httpPort, TargetPort: intstr.FromString("http")},
	}
}

func replicas(instance *kurav1alpha1.KuraInstance) int32 {
	if instance.Spec.Replicas != nil && *instance.Spec.Replicas > 0 {
		return *instance.Spec.Replicas
	}
	return 3
}

func publicURL(instance *kurav1alpha1.KuraInstance) string {
	if instance.Spec.PublicHost == "" {
		return ""
	}
	return "https://" + instance.Spec.PublicHost
}

// grpcPublicURL reports the gRPC endpoint, which co-hosts on the public
// host. It intentionally derives from PublicHost (not GRPCPublicHost) so the
// status reflects the host the gRPC Ingress actually serves, even for CRs
// that still carry a legacy grpc.<host> in grpcPublicHost.
func grpcPublicURL(instance *kurav1alpha1.KuraInstance) string {
	if instance.Spec.PublicHost == "" {
		return ""
	}
	return "grpcs://" + instance.Spec.PublicHost
}

func labels(instance *kurav1alpha1.KuraInstance) map[string]string {
	labels := selectorLabels(instance)
	labels["app.kubernetes.io/managed-by"] = "kura-controller"
	labels["tuist.dev/account"] = instance.Spec.AccountHandle
	labels["tuist.dev/region"] = instance.Spec.Region
	if instance.Spec.Private && instance.Spec.PublicHostNetwork && clientHost(instance) != "" {
		labels["tuist.dev/host-network-gateway"] = "true"
	}
	if instance.Spec.NodeLocalNetwork != nil {
		labels[nodeLocalNetworkLabel] = "true"
	}
	return labels
}

// nodeLocalNetworkLabel marks the pods of an instance on a node-local pod
// network: the cluster's scrapers cannot reach them and leave them to the
// collector on their node.
const nodeLocalNetworkLabel = "tuist.dev/node-local-network"

func accountPeerSelectorLabels(instance *kurav1alpha1.KuraInstance) map[string]string {
	return map[string]string{
		"app.kubernetes.io/name": "kura",
		"tuist.dev/account":      instance.Spec.AccountHandle,
	}
}

func selectorLabels(instance *kurav1alpha1.KuraInstance) map[string]string {
	return map[string]string{
		"app.kubernetes.io/name":     "kura",
		"app.kubernetes.io/instance": instance.Name,
	}
}

func headlessServiceName(instance *kurav1alpha1.KuraInstance) string {
	return instance.Name + "-headless"
}

// podNodeURL is the KURA_NODE_URL a pod runs with: its per-pod DNS name on
// the headless Service, on the peer port. It is the identity the runtime
// registers with the server and status.peerRoles keys roles by it, so the
// pod template renders through the same function and the two cannot drift.
func podNodeURL(instance *kurav1alpha1.KuraInstance, podName string) string {
	return renderPodNodeURL(instance, podName, instance.Namespace)
}

// renderPodNodeURL takes the namespace separately so the pod template can
// keep passing the downward-API placeholders: rendering the literal would
// change every pod template and roll the fleet for nothing.
func renderPodNodeURL(instance *kurav1alpha1.KuraInstance, podName, namespace string) string {
	return fmt.Sprintf("https://%s.%s.%s.svc.cluster.local:%d", podName, headlessServiceName(instance), namespace, peerPort)
}

func accountPeerServiceDNSName(instance *kurav1alpha1.KuraInstance) string {
	return fmt.Sprintf("%s.%s.svc.cluster.local", accountPeerServiceName(instance), instance.Namespace)
}

func accountPeerServiceName(instance *kurav1alpha1.KuraInstance) string {
	name := "kura-" + instance.Spec.AccountHandle + "-peers"
	if len(name) <= 63 {
		return name
	}

	hash := fnv.New32a()
	_, _ = hash.Write([]byte(instance.Spec.AccountHandle))
	suffix := fmt.Sprintf("-%x", hash.Sum32())
	return strings.TrimRight(name[:63-len(suffix)], "-") + suffix
}

func ptr[T any](v T) *T {
	return &v
}

// maxConcurrentReconciles bounds how many instances reconcile at once. A
// reconcile takes roughly 400ms, most of it pod and apiserver round trips, so a
// single worker cycling every instance on its periodic requeue left a new
// instance, a spec change or a pod turning Ready queued behind a full pass of
// the namespace. Reconciles of different instances share no state that is not
// locked or decided by the apiserver's optimistic concurrency.
const maxConcurrentReconciles = 8

// kuraInstanceControllerOptions uses a FIFO queue instead of controller-runtime's
// default priority queue. Every instance requeues itself at the priority it was
// reconciled at, and the startup list enqueues at a lower priority than events,
// so once requeueing instances keep every worker busy, an instance listed at
// startup that no event bumps is never reconciled.
func kuraInstanceControllerOptions() controller.Options {
	return controller.Options{MaxConcurrentReconciles: maxConcurrentReconciles, UsePriorityQueue: ptr(false)}
}

func (r *KuraInstanceReconciler) SetupWithManager(mgr ctrl.Manager) error {
	return ctrl.NewControllerManagedBy(mgr).
		WithOptions(kuraInstanceControllerOptions()).
		For(&kurav1alpha1.KuraInstance{}, builder.WithPredicates(kuraInstanceDesiredStateChangedPredicate())).
		Watches(
			&corev1.Secret{},
			handler.EnqueueRequestsFromMapFunc(r.kuraInstancesForSharedSecret),
			builder.WithPredicates(predicate.NewPredicateFuncs(func(object client.Object) bool {
				return object.GetName() == sharedSecretsName
			})),
		).
		Watches(
			&corev1.ConfigMap{},
			handler.EnqueueRequestsFromMapFunc(r.kuraInstancesForSharedSecret),
			builder.WithPredicates(predicate.NewPredicateFuncs(func(object client.Object) bool {
				return object.GetName() == overridesConfigMapName
			})),
		).
		Watches(
			&corev1.Pod{},
			handler.EnqueueRequestsFromMapFunc(r.kuraInstanceForPod),
			builder.WithPredicates(predicate.And(kuraPodPredicate(), podRoutabilityChangedPredicate())),
		).
		Watches(
			&corev1.Node{},
			handler.EnqueueRequestsFromMapFunc(r.kuraInstancesForNode),
			builder.WithPredicates(predicate.NewPredicateFuncs(func(object client.Object) bool {
				_, marked := object.GetAnnotations()[EvacuateNodeAnnotation]
				return marked
			})),
		).
		Owns(&appsv1.StatefulSet{}).
		Owns(&corev1.Service{}).
		Owns(&corev1.ConfigMap{}).
		Owns(&corev1.Secret{}).
		Owns(&networkingv1.Ingress{}).
		Owns(&networkingv1.NetworkPolicy{}).
		Owns(&policyv1.PodDisruptionBudget{}).
		Complete(r)
}

// kuraInstanceDesiredStateChangedPredicate ignores the status update emitted at
// the end of every reconcile. The explicit periodic requeue remains the
// heartbeat, while specification changes and deletion still reconcile
// immediately. Deletion must be checked separately because setting a deletion
// timestamp does not increment metadata.generation.
func kuraInstanceDesiredStateChangedPredicate() predicate.Predicate {
	return predicate.Funcs{
		CreateFunc:  func(event.CreateEvent) bool { return true },
		DeleteFunc:  func(event.DeleteEvent) bool { return true },
		GenericFunc: func(event.GenericEvent) bool { return false },
		UpdateFunc: func(e event.UpdateEvent) bool {
			oldInstance, ok := e.ObjectOld.(*kurav1alpha1.KuraInstance)
			newInstance, okNew := e.ObjectNew.(*kurav1alpha1.KuraInstance)
			if !ok || !okNew {
				return false
			}
			return oldInstance.Generation != newInstance.Generation ||
				oldInstance.DeletionTimestamp.IsZero() != newInstance.DeletionTimestamp.IsZero()
		},
	}
}

// kuraInstanceForPod maps a Kura pod back to its owning KuraInstance so a
// pod readiness change re-runs primary selection and fails the public
// Services over to a healthy pod.
func (r *KuraInstanceReconciler) kuraInstanceForPod(_ context.Context, object client.Object) []reconcile.Request {
	labels := object.GetLabels()
	instanceName := labels["app.kubernetes.io/instance"]
	if labels["app.kubernetes.io/name"] != "kura" || instanceName == "" {
		return nil
	}
	return []reconcile.Request{{
		NamespacedName: types.NamespacedName{Name: instanceName, Namespace: object.GetNamespace()},
	}}
}

func kuraPodPredicate() predicate.Predicate {
	return predicate.NewPredicateFuncs(func(object client.Object) bool {
		return object.GetLabels()["app.kubernetes.io/name"] == "kura"
	})
}

// podRoutabilityChangedPredicate keeps the controller from re-running on
// every pod heartbeat: it only enqueues when a pod appears, disappears,
// or crosses the Ready/terminating boundary that primary selection cares
// about.
func podRoutabilityChangedPredicate() predicate.Predicate {
	return predicate.Funcs{
		CreateFunc:  func(event.CreateEvent) bool { return true },
		DeleteFunc:  func(event.DeleteEvent) bool { return true },
		GenericFunc: func(event.GenericEvent) bool { return false },
		UpdateFunc: func(e event.UpdateEvent) bool {
			oldPod, ok := e.ObjectOld.(*corev1.Pod)
			newPod, okNew := e.ObjectNew.(*corev1.Pod)
			if !ok || !okNew {
				return false
			}
			return podReady(oldPod) != podReady(newPod)
		},
	}
}

func (r *KuraInstanceReconciler) kuraInstancesForSharedSecret(ctx context.Context, object client.Object) []reconcile.Request {
	instances := &kurav1alpha1.KuraInstanceList{}
	if err := r.List(ctx, instances, client.InNamespace(object.GetNamespace())); err != nil {
		log.FromContext(ctx).Error(err, "list Kura instances for shared secret update", "namespace", object.GetNamespace())
		return nil
	}

	requests := make([]reconcile.Request, 0, len(instances.Items))
	for _, instance := range instances.Items {
		requests = append(requests, reconcile.Request{
			NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace},
		})
	}
	return requests
}
