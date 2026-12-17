// Command tuist-runners-controller reconciles RunnerPool CRDs into
// Pod + ServiceAccount pairs that the Tuist server's dispatch
// endpoint can authenticate via the Kubernetes TokenReview API.
//
// Runs as one Deployment in the chart's release namespace. Uses
// controller-runtime's leader election so multiple replicas don't
// race on Pod creation.
package main

import (
	"context"
	"flag"
	"os"
	"strconv"
	"time"

	authorizationv1 "k8s.io/api/authorization/v1"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/labels"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/client-go/kubernetes"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	"k8s.io/client-go/rest"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/cache"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/healthz"
	"sigs.k8s.io/controller-runtime/pkg/log/zap"
	"sigs.k8s.io/controller-runtime/pkg/manager"
	metricsserver "sigs.k8s.io/controller-runtime/pkg/metrics/server"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/controllers"
	"github.com/tuist/tuist/infra/runners-controller/internal/scaling"
	"github.com/tuist/tuist/infra/runners-controller/internal/sessions"
)

var (
	scheme   = runtime.NewScheme()
	setupLog = ctrl.Log.WithName("setup")
)

func init() {
	_ = clientgoscheme.AddToScheme(scheme)
	_ = tuistv1.AddToScheme(scheme)
}

func main() {
	var (
		metricsAddr         string
		probeAddr           string
		dispatchURL         string
		dispatchInternalURL string
		scalingSignalsURL   string
		sessionsURL         string
		watchedNS           string
		dindImage           string
		sidecarImage        string
		registryMirror      string
		executionEndpoint   string
		clusterDNSIP        string
		clusterDomain       string
		sandboxesNS         string
		encryptionRollout   string
		macOSStoreRollout   string
		executionFloorSlots int
		executionMaxLearned int
	)
	flag.StringVar(&metricsAddr, "metrics-bind-address", ":8080", "Prometheus metrics endpoint")
	flag.StringVar(&probeAddr, "health-probe-bind-address", ":8081", "Liveness/readiness probe endpoint")
	flag.StringVar(&dispatchURL, "dispatch-url", envOr("TUIST_RUNNER_DISPATCH_URL", ""),
		"Externally-reachable dispatch URL the runner Pod's VM polls for its JIT config. Used by macOS Tart VMs (bypass CNI via vmnet). Required.")
	flag.StringVar(&dispatchInternalURL, "dispatch-internal-url", envOr("TUIST_RUNNER_DISPATCH_INTERNAL_URL", ""),
		"In-cluster (Service-based) dispatch URL injected into Linux pool Pods. Linux Pods can't reach the public ingress IP from inside the cluster (Hetzner Cloud LB has no hairpin). Optional; falls back to --dispatch-url when empty.")
	flag.StringVar(&scalingSignalsURL, "scaling-signals-url", envOr("TUIST_SCALING_SIGNALS_URL", ""),
		"URL the autoscaler reconciler GETs for fleet load signals (`?fleet=<name>` appended). Optional; if empty, autoscaling is silently disabled (existing macOS pools work unchanged).")
	flag.StringVar(&sessionsURL, "sessions-url", envOr("TUIST_RUNNER_SESSIONS_URL", ""),
		"URL prefix the pod-lifecycle reconciler POSTs Pod terminal-phase events to (`/pods/stopped` is appended). Required for billing; until configured, the server falls back to its safety clamp.")
	flag.StringVar(&watchedNS, "namespace", envOr("TUIST_RUNNERS_NAMESPACE", "tuist-runners"),
		"Namespace the controller watches. Defaults to tuist-runners.")
	flag.StringVar(&dindImage, "dind-image", envOr("TUIST_RUNNER_DIND_IMAGE", ""),
		"OCI ref for the dockerd sidecar image stamped on Linux runner Pods (e.g. docker:28-dind@sha256:...). Required when any RunnerPool has spec.os=linux.")
	// Env, not a chart-passed flag, so a chart that sets it never crashes an
	// older controller binary whose flag.Parse would reject the flag.
	flag.StringVar(&sidecarImage, "sidecar-image", envOr("TUIST_RUNNER_SIDECAR_IMAGE", ""),
		"OCI ref of the Tuist-owned image the poller, metrics and shell sidecars of Linux runner Pods run. They hold the dispatch token, so they never run the job's image. Empty runs them on the pool's image.")
	flag.StringVar(&registryMirror, "registry-mirror-url", envOr("TUIST_RUNNER_REGISTRY_MIRROR_URL", ""),
		"In-cluster Docker Hub pull-through cache URL stamped into the dind dockerd's --registry-mirror (with a matching --insecure-registry, since it's http in-cluster). Optional; empty leaves dockerd pulling docker.io directly.")
	flag.StringVar(&clusterDNSIP, "cluster-dns-ip", envOr("TUIST_RUNNER_CLUSTER_DNS_IP", ""),
		"kube-dns ClusterIP injected into macOS pool Pods as TUIST_CLUSTER_DNS_IP. dispatch-poll.sh inside the Tart VM writes /etc/resolver/<cluster-domain> from it so the dispatch-provided cache_endpoint_url (*.svc.cluster.local) resolves in the VM. Optional; empty skips the injection (macOS runners then never receive a resolvable in-cluster cache URL — pair with the server's TUIST_RUNNERS_CLUSTER_NETWORK_PLATFORMS gate).")
	flag.StringVar(&clusterDomain, "cluster-domain", envOr("TUIST_RUNNER_CLUSTER_DOMAIN", "cluster.local"),
		"Cluster DNS suffix paired with --cluster-dns-ip (TUIST_CLUSTER_DOMAIN in macOS pool Pods; names the /etc/resolver file in the VM).")
	// Env, not a chart-passed flag, for the same reason as --sidecar-image.
	flag.StringVar(&executionEndpoint, "execution-endpoint", envOr("TUIST_RUNNER_EXECUTION_ENDPOINT", ""),
		"In-cluster remote execution gateway (grpc://host:port) set as TUIST_EXECUTION_ENDPOINT in Linux runner containers. Optional; empty leaves clients on the endpoint the server advertises.")
	flag.StringVar(&sandboxesNS, "sandboxes-namespace", envOr("TUIST_SANDBOXES_NAMESPACE", ""),
		"Namespace of the sandbox daemons sharing the Linux fleet's nodes, whose memory the autoscaler keeps out of the fleet budget. Optional; empty when no sandboxes run.")

	flag.IntVar(&executionFloorSlots, "remote-execution-floor-slots", envInt("TUIST_REMOTE_EXECUTION_FLOOR_SLOTS", 0),
		"Fleet-wide floor of remote execution VM slots the compute allocator keeps on shared Linux hosts, ahead of runner warm stock. 0 leaves remote execution workers out of the allocator.")
	flag.IntVar(&executionMaxLearned, "remote-execution-max-learned-floor-slots", envInt("TUIST_REMOTE_EXECUTION_MAX_LEARNED_FLOOR_SLOTS", 0),
		"Cap on the remote execution floor the server learns from accounts' recent builds, which raises the floor above --remote-execution-floor-slots while builds run. 0 ignores the learned floor.")

	flag.StringVar(&encryptionRollout, "sandbox-encryption-rollout-label", envOr("TUIST_SANDBOX_ENCRYPTION_ROLLOUT_LABEL", ""),
		"Node label (encryptedData.nodeLabel) the sandbox encryption rollout sets on each node it encrypts, one at a time. Empty leaves the rollout off.")
	flag.StringVar(&macOSStoreRollout, "sandbox-encryption-rollout-macos-label", envOr("TUIST_SANDBOX_ENCRYPTION_ROLLOUT_MACOS_LABEL", ""),
		"With the sandbox encryption rollout, also move macOS sandbox hosts onto the encrypted store, opting each one in with this Node label. Empty leaves them alone.")

	opts := zap.Options{Development: false}
	opts.BindFlags(flag.CommandLine)
	flag.Parse()
	ctrl.SetLogger(zap.New(zap.UseFlagOptions(&opts)))

	if dispatchURL == "" {
		setupLog.Error(nil, "--dispatch-url required")
		os.Exit(1)
	}

	cfg := ctrl.GetConfigOrDie()
	reservationsNS := watchableReservations(cfg, sandboxesNS)

	mgr, err := ctrl.NewManager(cfg, manager.Options{
		Scheme:                 scheme,
		Metrics:                metricsserver.Options{BindAddress: metricsAddr},
		HealthProbeBindAddress: probeAddr,
		LeaderElection:         true,
		LeaderElectionID:       "runners-controller.tuist.dev",
		// Watch only the runners namespace. The controller has no
		// reason to inspect Pods / SAs anywhere else, and
		// narrowing the cache cuts memory + apiserver load.
		Cache: cacheOptions(watchedNS, reservationsNS),
	})
	if err != nil {
		setupLog.Error(err, "create manager")
		os.Exit(1)
	}

	// One sessions client for both reconcilers: the pool reconciler
	// closes a Pod's session immediately before reaping it, and the
	// pod-lifecycle reconciler reports the earlier terminal transition.
	// nil when unconfigured, which disables reporting on both.
	var sessionsClient *sessions.Client
	if sessionsURL != "" {
		sessionsClient = sessions.NewClient(sessionsURL)
	}

	// Shared by the autoscaler and the pool reconciler's placement preferences.
	// Cache just under the poll interval so the fleet-aware pass (which fetches
	// every sibling shape's signals each reconcile) collapses an N-shape fleet's
	// N² requests down to ~N per cycle.
	var signalsClient *scaling.Client
	if scalingSignalsURL != "" {
		signalsClient = scaling.NewClient(scalingSignalsURL)
		signalsClient.CacheTTL = 4 * time.Second
	}

	if err := (&controllers.RunnerPoolReconciler{
		Client:              mgr.GetClient(),
		APIReader:           mgr.GetAPIReader(),
		SandboxesNamespace:  sandboxesNS,
		Scheme:              mgr.GetScheme(),
		SessionsClient:      sessionsClient,
		DispatchURL:         dispatchURL,
		DispatchInternalURL: dispatchInternalURL,
		// Env, not flags, so a chart that sets them never crashes an older binary.
		DispatchTLSURL:      os.Getenv("TUIST_RUNNER_DISPATCH_TLS_URL"),
		DispatchCAConfigMap: os.Getenv("TUIST_RUNNER_DISPATCH_CA_CONFIGMAP"),
		DindImage:           dindImage,
		SidecarImage:        sidecarImage,
		// Env, not a flag, so a chart that sets it never crashes an older binary.
		MacosVMResource: os.Getenv("TUIST_RUNNER_MACOS_VM_RESOURCE") == "true",
		RegistryMirror:  registryMirror,
		// Env, not a flag, so a chart that sets it never crashes an older binary.
		AccountImagePullSecret: os.Getenv("TUIST_ACCOUNT_IMAGE_PULL_SECRET"),
		ExecutionEndpoint:      executionEndpoint,
		ClusterDNSIP:           clusterDNSIP,
		ClusterDomain:          clusterDomain,
		Recorder:               mgr.GetEventRecorderFor("runnerpool-controller"),
		SignalsClient:          signalsClient,
	}).SetupWithManager(mgr); err != nil {
		setupLog.Error(err, "setup RunnerPool reconciler")
		os.Exit(1)
	}

	// Autoscaler reconciler runs alongside the primary one. When
	// the scaling URL isn't configured (the v1 macOS-only chart
	// shape) we skip wiring it up — autoscaling pools fail open
	// (no scaling-driven changes), static pools work as before.
	if signalsClient != nil {
		if err := (&controllers.AutoscalerReconciler{
			Client:                        mgr.GetClient(),
			Scheme:                        mgr.GetScheme(),
			SignalsClient:                 signalsClient,
			SandboxesNamespace:            sandboxesNS,
			ImageBuildsNamespace:          os.Getenv("TUIST_IMAGE_BUILDS_NAMESPACE"),
			ReservationsNamespace:         reservationsNS,
			ExecutionFloorSlots:           int32(executionFloorSlots),
			ExecutionMaxLearnedFloorSlots: int32(executionMaxLearned),
			APIReader:                     mgr.GetAPIReader(),
		}).SetupWithManager(mgr); err != nil {
			setupLog.Error(err, "setup Autoscaler reconciler")
			os.Exit(1)
		}
	}

	// Pod-lifecycle reconciler watches runner Pods for terminal-
	// phase transitions and reports them to the Tuist server so
	// billing sessions close off K8s-authoritative timestamps
	// rather than the flaky `workflow_job.completed` webhook. When
	// the URL isn't configured we skip wiring it up — the server
	// keeps its max-lifetime safety clamp, which bounds the
	// over-bill while we get the controller plumbed in.
	if sessionsURL != "" {
		// Typed clientset for the `pods/log` subresource: the cached
		// controller-runtime client can't read container logs, and the
		// PodLifecycle reconciler re-emits an abnormally-ended runner's
		// log before the reap deletes it.
		clientset, err := kubernetes.NewForConfig(cfg)
		if err != nil {
			setupLog.Error(err, "build clientset for log capture")
			os.Exit(1)
		}
		if err := (&controllers.PodLifecycleReconciler{
			Client:         mgr.GetClient(),
			Scheme:         mgr.GetScheme(),
			SessionsClient: sessionsClient,
			Logs:           clientset,
		}).SetupWithManager(mgr); err != nil {
			setupLog.Error(err, "setup PodLifecycle reconciler")
			os.Exit(1)
		}
	}

	if encryptionRollout != "" {
		if signalsClient == nil || sandboxesNS == "" {
			setupLog.Error(nil, "the sandbox encryption rollout needs --scaling-signals-url and --sandboxes-namespace")
			os.Exit(1)
		}
		if err := mgr.Add(&controllers.SandboxEncryptionRollout{
			Client:             mgr.GetClient(),
			Reader:             mgr.GetAPIReader(),
			Server:             controllers.ScalingDrainServer{Client: signalsClient},
			SandboxesNamespace: sandboxesNS,
			NodeLabel:          encryptionRollout,
			MacOSStoreLabel:    macOSStoreRollout,
			Interval:           30 * time.Second,
			DrainTimeout:       6 * time.Hour,
			StepTimeout:        15 * time.Minute,
			Settle:             10 * time.Minute,
		}); err != nil {
			setupLog.Error(err, "set up sandbox encryption rollout")
			os.Exit(1)
		}
	}

	if err := mgr.AddHealthzCheck("healthz", healthz.Ping); err != nil {
		setupLog.Error(err, "set up health check")
		os.Exit(1)
	}
	if err := mgr.AddReadyzCheck("readyz", healthz.Ping); err != nil {
		setupLog.Error(err, "set up readiness check")
		os.Exit(1)
	}

	setupLog.Info("starting runners-controller", "namespace", watchedNS)
	if err := mgr.Start(ctrl.SetupSignalHandler()); err != nil {
		setupLog.Error(err, "manager exited")
		os.Exit(1)
	}
}

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

// Compile-time check that we're not accidentally pulling unused
// imports if the GC reconciler wires move around. The previous
// form dereferenced a nil *RunnerPoolReconciler at package-init
// time and segfaulted before main() ran; these versions are
// type-only (no value evaluation, no nil deref).
var (
	_ client.Client = (client.Client)(nil)
	_               = controllers.RunnerPoolReconciler{}
	_               = controllers.AutoscalerReconciler{}
	_               = corev1.Pod{}
)

// watchableReservations returns the sandboxes namespace when this controller
// may watch its Pods. A controller rolled out ahead of the chart's RBAC keeps
// polling instead: an informer it cannot run would block every reconciler.
func watchableReservations(cfg *rest.Config, sandboxesNS string) string {
	if sandboxesNS == "" {
		return ""
	}
	clientset, err := kubernetes.NewForConfig(cfg)
	if err == nil {
		var review *authorizationv1.SelfSubjectAccessReview
		review, err = clientset.AuthorizationV1().SelfSubjectAccessReviews().Create(context.Background(), &authorizationv1.SelfSubjectAccessReview{Spec: authorizationv1.SelfSubjectAccessReviewSpec{
			ResourceAttributes: &authorizationv1.ResourceAttributes{Namespace: sandboxesNS, Verb: "watch", Resource: "pods"},
		}}, metav1.CreateOptions{})
		if err == nil && review.Status.Allowed {
			return sandboxesNS
		}
	}
	setupLog.Info("not watching macOS sandbox reservations; sandbox preemption follows the poll", "namespace", sandboxesNS, "error", err)
	return ""
}

// cacheOptions caches the runners namespace and, when sandboxes are enabled,
// only the macOS sandbox reservation Pods of the sandboxes namespace: the
// autoscaler watches those so a waiting sandbox retires an idle CI runner at
// once instead of on its next poll.
func cacheOptions(watchedNS, sandboxesNS string) cache.Options {
	options := cache.Options{DefaultNamespaces: map[string]cache.Config{watchedNS: {}}}
	if sandboxesNS != "" && sandboxesNS != watchedNS {
		options.ByObject = map[client.Object]cache.ByObject{&corev1.Pod{}: {Namespaces: map[string]cache.Config{
			watchedNS:   {},
			sandboxesNS: {LabelSelector: labels.SelectorFromSet(labels.Set{controllers.MacosSandboxRoleLabel: "execution"})},
		}}}
	}
	return options
}

func envInt(key string, fallback int) int {
	if v, err := strconv.Atoi(os.Getenv(key)); err == nil {
		return v
	}
	return fallback
}
