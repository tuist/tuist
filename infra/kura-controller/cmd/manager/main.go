package main

import (
	"context"
	"errors"
	"flag"
	"os"
	"strings"
	"time"

	"k8s.io/apimachinery/pkg/runtime"
	utilruntime "k8s.io/apimachinery/pkg/util/runtime"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/cache"
	"sigs.k8s.io/controller-runtime/pkg/healthz"
	"sigs.k8s.io/controller-runtime/pkg/log/zap"
	metricsserver "sigs.k8s.io/controller-runtime/pkg/metrics/server"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/kura-controller/controllers"
)

var (
	scheme   = runtime.NewScheme()
	setupLog = ctrl.Log.WithName("setup")
)

func init() {
	utilruntime.Must(clientgoscheme.AddToScheme(scheme))
	utilruntime.Must(kurav1alpha1.AddToScheme(scheme))
}

func main() {
	var metricsAddr string
	var probeAddr string
	var enableLeaderElection bool
	var watchNamespace string
	var grpcClusterIssuer string
	var publicTLSSecretName string
	var publicTLSDNSNames string
	var stableZone, stableOwner string
	var stableDrain time.Duration
	var otlpTracesEndpoint string
	var deploymentEnvironment string
	var privateReplication bool
	var egressAwarePrimary bool
	var managedCredentials bool
	var egressTreeNodePools string
	var schedulerName string
	var connectivityDiagnosticsInstances string
	var connectivityDiagnosticsExpiresAt string
	var connectivityDiagnosticsPrepare bool
	var peerDialPolicy string
	var serverCAConfigMap string
	var secretRestartBudget int

	flag.StringVar(&metricsAddr, "metrics-bind-address", ":8080", "Prometheus metrics endpoint")
	flag.StringVar(&probeAddr, "health-probe-bind-address", ":8081", "Liveness/readiness probe endpoint")
	flag.BoolVar(&enableLeaderElection, "leader-elect", true, "Single-leader election")
	flag.StringVar(&watchNamespace, "watch-namespace", "", "Namespace to watch for KuraInstance resources")
	flag.StringVar(&grpcClusterIssuer, "grpc-cluster-issuer", "", "cert-manager ClusterIssuer backing the per-instance public-host certificate (leaves public TLS unprovisioned when empty)")
	flag.StringVar(&publicTLSSecretName, "public-tls-secret-name", "", "Shared wildcard TLS Secret every public Ingress terminates on (falls back to a per-instance certificate when empty or not yet issued)")
	flag.StringVar(&publicTLSDNSNames, "public-tls-dns-names", "", "Comma-separated names for the shared wildcard Certificate the controller maintains (e.g. *.kura.tuist.dev); leave empty to manage that Certificate elsewhere")
	flag.StringVar(&otlpTracesEndpoint, "otlp-traces-endpoint", "", "Default OTLP traces endpoint injected into managed Kura pods when they do not set one explicitly")
	flag.StringVar(&deploymentEnvironment, "deployment-environment", "production", "Deployment environment injected into managed Kura pods for OpenTelemetry and Sentry")
	flag.BoolVar(&managedCredentials, "managed-credentials", false, "Give each Kura pod a tenant-bound control-plane credential instead of kura-shared-secrets (needs a server that verifies them)")
	flag.BoolVar(&privateReplication, "private-replication", false, "Derive OVH peer topology from converged private host routes")
	flag.BoolVar(&egressAwarePrimary, "egress-aware-primary", false, "After a primary handoff rollout, move the primary to the pod whose box has the most egress headroom (reads the egress-tree agent's tuist.dev/kura-egress-load Node annotation)")
	flag.StringVar(&egressTreeNodePools, "egress-tree-node-pools", "", "Comma-separated node pools the egress-tree agent shapes; their Kura pods drop the Cilium egress-bandwidth annotation")
	flag.StringVar(&schedulerName, "scheduler-name", "", "Scheduler that new and re-imaged Kura pods ask for; empty keeps the default scheduler")
	flag.StringVar(&connectivityDiagnosticsInstances, "connectivity-diagnostics-instances", "", "Comma-separated exact KuraInstance names enabling built-in connectivity telemetry in watch-namespace")
	flag.StringVar(&connectivityDiagnosticsExpiresAt, "connectivity-diagnostics-expires-at", "", "Absolute RFC3339 expiry, at most 24 hours ahead; missing or invalid disables diagnostics")
	flag.BoolVar(&connectivityDiagnosticsPrepare, "connectivity-diagnostics-prepare", false, "Prepare restart-free diagnostics on new StatefulSets and normal runtime image changes; requires the compatible controller rollback floor")

	flag.StringVar(&peerDialPolicy, "peer-dial-policy", "", "KURA_PEER_DIAL_POLICY (audit or enforce) managed pods adopt on new StatefulSets and normal runtime image changes; empty leaves it off")

	flag.IntVar(&secretRestartBudget, "secret-restart-budget", 8, "Most instances a kura-shared-secrets change restarts at once; 0 restarts them all in one pass")
	flag.StringVar(&serverCAConfigMap, "server-ca-configmap", "", "ConfigMap in watch-namespace with the server's internal CA (ca.crt), mounted by instances whose control-plane URL is https in the cluster")

	flag.StringVar(&stableZone, "stable-dns-zone-id", "", "Delegated cache.tuist.dev Route53 hosted zone; empty disables stable DNS")
	flag.StringVar(&stableOwner, "stable-dns-owner", "", "Unique cluster identity for shared box health checks")
	flag.DurationVar(&stableDrain, "stable-dns-drain", 3720*time.Second, "Minimum rendering retention after provider-observed DNS withdrawal")

	opts := zap.Options{Development: false}
	opts.BindFlags(flag.CommandLine)
	flag.Parse()

	ctrl.SetLogger(zap.New(zap.UseFlagOptions(&opts)))
	if !controllers.ValidPeerDialPolicy(peerDialPolicy) {
		setupLog.Info("peer dial policy disabled: --peer-dial-policy must be empty, audit or enforce", "value", peerDialPolicy)
		peerDialPolicy = ""
	}
	probeInstances := splitNames(connectivityDiagnosticsInstances)
	probeExpiry, expiryErr := time.Parse(time.RFC3339, connectivityDiagnosticsExpiresAt)
	if len(probeInstances) != 0 {
		remaining := time.Until(probeExpiry)
		if watchNamespace == "" || !controllers.ValidConnectivityProfile(deploymentEnvironment) || expiryErr != nil || remaining <= 0 || remaining > 24*time.Hour {
			setupLog.Info("connectivity diagnostics disabled: require watched namespace, fixed environment and expiry within 24 hours")
			probeInstances = nil
		}
	}

	managerOptions := ctrl.Options{
		Scheme:                        scheme,
		Metrics:                       metricsserver.Options{BindAddress: metricsAddr},
		HealthProbeBindAddress:        probeAddr,
		LeaderElection:                enableLeaderElection,
		LeaderElectionID:              "kura-controller.kura.tuist.dev",
		LeaderElectionReleaseOnCancel: true,
	}
	if watchNamespace != "" {
		managerOptions.Cache = cache.Options{
			DefaultNamespaces: map[string]cache.Config{watchNamespace: {}},
		}
	}

	restConfig := ctrl.GetConfigOrDie()
	// Concurrent reconciles each make a few uncached apiserver calls (the status
	// write, unstructured DNSEndpoint and Certificate reads), which the
	// controller-runtime default of 20 QPS would throttle into a queue of its own.
	restConfig.QPS = 100
	restConfig.Burst = 200

	mgr, err := ctrl.NewManager(restConfig, managerOptions)
	if err != nil {
		setupLog.Error(err, "create manager")
		os.Exit(1)
	}

	metricsClient, err := controllers.NewPodMetricsClient(mgr.GetConfig())
	if err != nil {
		setupLog.Error(err, "build pod metrics client")
		os.Exit(1)
	}

	nodeLocalStatusClient, err := controllers.NewPortForwardRuntimeStatusClient(mgr.GetConfig())
	if err != nil {
		setupLog.Error(err, "build port-forward runtime status client")
		os.Exit(1)
	}

	reconciler := &controllers.KuraInstanceReconciler{
		Client:                           mgr.GetClient(),
		APIReader:                        mgr.GetAPIReader(),
		Scheme:                           mgr.GetScheme(),
		GRPCClusterIssuer:                grpcClusterIssuer,
		PublicTLSSecretName:              publicTLSSecretName,
		OTLPTracesEndpoint:               otlpTracesEndpoint,
		Environment:                      deploymentEnvironment,
		PrivateReplication:               privateReplication,
		EgressAwarePrimary:               egressAwarePrimary,
		ManagedCredentials:               managedCredentials,
		EgressTreeNodePools:              splitNames(egressTreeNodePools),
		SchedulerName:                    schedulerName,
		MetricsClient:                    metricsClient,
		NodeLocalRuntimeStatusClient:     nodeLocalStatusClient,
		PublicConnectionRetirer:          nodeLocalStatusClient,
		ConnectivityDiagnosticsInstances: probeInstances,
		ConnectivityDiagnosticsExpiresAt: probeExpiry,
		ConnectivityDiagnosticsPrepare:   connectivityDiagnosticsPrepare,
		PeerDialPolicy:                   peerDialPolicy,
		ServerCAConfigMap:                serverCAConfigMap,
		SecretRestartBudget:              secretRestartBudget,
	}
	if stableZone != "" {
		if watchNamespace == "" {
			setupLog.Error(errors.New("stable DNS requires watch-namespace"), "invalid configuration")
			os.Exit(1)
		}
		if stableDrain < 120*time.Second {
			setupLog.Error(errors.New("stable DNS drain must cover propagation and record TTL"), "invalid drain")
			os.Exit(1)
		}
		provider, err := controllers.NewRoute53StableDNS(context.Background(), stableZone, stableOwner)
		if err != nil {
			setupLog.Error(err, "create stable DNS provider")
			os.Exit(1)
		}
		reconciler.StableDNS, reconciler.StableDrain = provider, stableDrain
		if err := mgr.Add(&controllers.StableHealthCollector{Reconciler: reconciler, Provider: provider, Namespace: watchNamespace}); err != nil {
			setupLog.Error(err, "add health collector")
			os.Exit(1)
		}
	}
	if err := reconciler.SetupWithManager(mgr); err != nil {
		setupLog.Error(err, "setup KuraInstanceReconciler")
		os.Exit(1)
	}
	if publicTLSDNSNames != "" {
		names := splitNames(publicTLSDNSNames)
		if err := mgr.Add(&controllers.PublicWildcardCertificate{
			Client:        mgr.GetClient(),
			Namespace:     watchNamespace,
			SecretName:    publicTLSSecretName,
			DNSNames:      names,
			ClusterIssuer: grpcClusterIssuer,
		}); err != nil {
			setupLog.Error(err, "setup PublicWildcardCertificate")
			os.Exit(1)
		}
	}

	if err := (&controllers.PeerDemuxReconciler{
		Client:    mgr.GetClient(),
		APIReader: mgr.GetAPIReader(),
		Scheme:    mgr.GetScheme(),
		Image:     os.Getenv("KURA_PEER_DEMUX_IMAGE"),
	}).SetupWithManager(mgr); err != nil {
		setupLog.Error(err, "setup PeerDemuxReconciler")
		os.Exit(1)
	}

	if err := mgr.AddHealthzCheck("healthz", healthz.Ping); err != nil {
		setupLog.Error(err, "set up health check")
		os.Exit(1)
	}
	if err := mgr.AddReadyzCheck("readyz", healthz.Ping); err != nil {
		setupLog.Error(err, "set up ready check")
		os.Exit(1)
	}

	setupLog.Info("starting manager")
	if err := mgr.Start(ctrl.SetupSignalHandler()); err != nil {
		setupLog.Error(err, "manager exited")
		os.Exit(1)
	}
}

func splitNames(value string) []string {
	var names []string
	for _, name := range strings.Split(value, ",") {
		if trimmed := strings.TrimSpace(name); trimmed != "" {
			names = append(names, trimmed)
		}
	}
	return names
}
