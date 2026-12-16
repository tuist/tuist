// egress-tree-agent keeps a per-node shared HTB tree that enforces the kura
// per-tenant egress floors (egress_guaranteed_mbps), ceilings
// (egress_burst_mbps), and the node's box cap (tuist.dev/egress-mbps).
// See infra/egress-tree-agent/AGENTS.md for the architecture and the lab
// evidence behind it.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/collectors"
	"github.com/prometheus/client_golang/prometheus/promhttp"
	"github.com/vishvananda/netlink"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/informers"
	"k8s.io/client-go/kubernetes"
	listersv1 "k8s.io/client-go/listers/core/v1"
	"k8s.io/client-go/rest"
	"k8s.io/client-go/tools/cache"
	"k8s.io/client-go/tools/clientcmd"

	"github.com/tuist/tuist/infra/egress-tree-agent/internal/agent"
	"github.com/tuist/tuist/infra/egress-tree-agent/internal/load"
)

const (
	// debounceWindow batches the event burst behind a trigger before
	// reconciling, so one converge covers a whole pod churn (and a pod's
	// Running event has a moment for its Cilium endpoint to appear).
	debounceWindow = time.Second
	// retryDelay is the requeue delay for the conditions no watch event
	// reports: a Running pod whose Cilium endpoint (lxc* device) does not
	// exist yet, and a return program that failed to attach.
	retryDelay = 2 * time.Second
	// resubscribeDelay paces netlink subscription retries.
	resubscribeDelay = 5 * time.Second
	// cycleTimeout bounds one reconcile (API cache reads, tc/ip shell-outs,
	// BPF attach) independently of the backstop interval.
	cycleTimeout = time.Minute
)

func main() {
	level, levelErr := levelEnv("LOG_LEVEL", slog.LevelInfo)
	logger := slog.New(slog.NewJSONHandler(os.Stderr, &slog.HandlerOptions{Level: level}))
	if levelErr != nil {
		logger.Error("invalid log level", "env", "LOG_LEVEL", "value", os.Getenv("LOG_LEVEL"), "error", levelErr)
		os.Exit(1)
	}

	nodeName := os.Getenv("NODE_NAME")
	if nodeName == "" {
		logger.Error("NODE_NAME is required (downward API)")
		os.Exit(1)
	}
	interval := durationEnv(logger, "RECONCILE_INTERVAL", 2*time.Minute)
	if interval < time.Second || interval > 24*time.Hour {
		logger.Error("RECONCILE_INTERVAL must be between 1s and 24h", "value", interval)
		os.Exit(1)
	}
	metricsAddr := envOr("METRICS_ADDR", ":9469")
	trampolineDev := envOr("TRAMPOLINE_DEV", "kura-egress0")
	returnDev := envOr("RETURN_DEV", "kura-egress1")
	ciliumSock := envOr("CILIUM_SOCK", "/var/run/cilium/cilium.sock")
	pinRoot := envOr("BPF_PIN_ROOT", "/sys/fs/bpf/kura-egress-tree")
	defaultNodeMbps := int64Env(logger, "DEFAULT_NODE_EGRESS_MBPS", 0)
	privateNetworkMbps := int64Env(logger, "PRIVATE_NETWORK_MBPS", 0)
	if privateNetworkMbps < 0 {
		logger.Error("PRIVATE_NETWORK_MBPS must not be negative", "value", privateNetworkMbps)
		os.Exit(1)
	}
	// PUBLISH_EGRESS_LOAD writes the box's recent per-account egress onto its
	// Node every LOAD_PUBLISH_INTERVAL, for kura-controller's primary
	// placement. Off by default: it needs the chart's node patch grant.
	publishLoad := os.Getenv("PUBLISH_EGRESS_LOAD") == "true"
	loadInterval := durationEnv(logger, "LOAD_PUBLISH_INTERVAL", time.Minute)
	if loadInterval < 10*time.Second || loadInterval > 10*time.Minute {
		logger.Error("LOAD_PUBLISH_INTERVAL must be between 10s and 10m", "value", loadInterval)
		os.Exit(1)
	}
	returnDetachAfter := intEnv(logger, "RETURN_ATTACH_MAX_FAILURES", 3)
	if returnDetachAfter < 1 || returnDetachAfter > 1000 {
		logger.Error("RETURN_ATTACH_MAX_FAILURES must be between 1 and 1000", "value", returnDetachAfter)
		os.Exit(1)
	}

	client, err := kubernetesClient()
	if err != nil {
		logger.Error("building kubernetes client", "error", err)
		os.Exit(1)
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	// trigger is the edge-triggered reconcile signal: informer events and
	// requeues coalesce into at most one pending cycle.
	trigger := make(chan struct{}, 1)
	kick := func() {
		select {
		case trigger <- struct{}{}:
		default:
		}
	}

	// Both informers are field-selected server-side, so this node's agent
	// watches only its own pods and its own Node object. The informers
	// carry no resync period: the backstop ticker below owns periodic
	// repair, and a watch failure relists automatically.
	podFactory := informers.NewSharedInformerFactoryWithOptions(client, 0,
		informers.WithTweakListOptions(func(options *metav1.ListOptions) {
			options.FieldSelector = "spec.nodeName=" + nodeName
		}))
	nodeFactory := informers.NewSharedInformerFactoryWithOptions(client, 0,
		informers.WithTweakListOptions(func(options *metav1.ListOptions) {
			options.FieldSelector = "metadata.name=" + nodeName
		}))
	podInformer := podFactory.Core().V1().Pods()
	nodeInformer := nodeFactory.Core().V1().Nodes()

	if _, err := podInformer.Informer().AddEventHandler(cache.ResourceEventHandlerFuncs{
		AddFunc: func(obj any) {
			if isShapedPod(obj) {
				kick()
			}
		},
		UpdateFunc: func(oldObj, newObj any) {
			// Either side annotated matters: annotation added, removed, or
			// a phase/IP change on a shaped pod.
			if isShapedPod(oldObj) || isShapedPod(newObj) {
				kick()
			}
		},
		DeleteFunc: func(obj any) {
			if isShapedPod(obj) {
				kick()
			}
		},
	}); err != nil {
		logger.Error("registering pod event handler", "error", err)
		os.Exit(1)
	}
	if _, err := nodeInformer.Informer().AddEventHandler(cache.ResourceEventHandlerFuncs{
		AddFunc: func(any) { kick() },
		UpdateFunc: func(oldObj, newObj any) {
			// Node status updates are frequent (heartbeats, conditions);
			// only the advertised egress budget matters here.
			if nodeEgressCapacity(oldObj) != nodeEgressCapacity(newObj) ||
				nodePrivateNetwork(oldObj) != nodePrivateNetwork(newObj) {
				kick()
			}
		},
	}); err != nil {
		logger.Error("registering node event handler", "error", err)
		os.Exit(1)
	}

	// The private-network peers: every node carrying the network label, so
	// their pod CIDRs can be stamped with the private class. Only watched
	// when the class is configured; membership or pod CIDR changes kick.
	synced := []cache.InformerSynced{podInformer.Informer().HasSynced, nodeInformer.Informer().HasSynced}
	var privateNodes listersv1.NodeLister
	if privateNetworkMbps > 0 {
		privateFactory := informers.NewSharedInformerFactoryWithOptions(client, 0,
			informers.WithTweakListOptions(func(options *metav1.ListOptions) {
				options.LabelSelector = agent.PrivateNetworkLabel
			}))
		privateInformer := privateFactory.Core().V1().Nodes()
		if _, err := privateInformer.Informer().AddEventHandler(cache.ResourceEventHandlerFuncs{
			AddFunc: func(any) { kick() },
			UpdateFunc: func(oldObj, newObj any) {
				if nodePrivateNetwork(oldObj) != nodePrivateNetwork(newObj) {
					kick()
				}
			},
			DeleteFunc: func(any) { kick() },
		}); err != nil {
			logger.Error("registering private-network node event handler", "error", err)
			os.Exit(1)
		}
		privateNodes = privateInformer.Lister()
		synced = append(synced, privateInformer.Informer().HasSynced)
		privateFactory.Start(ctx.Done())
	}

	podFactory.Start(ctx.Done())
	nodeFactory.Start(ctx.Done())
	if !cache.WaitForCacheSync(ctx.Done(), synced...) {
		logger.Error("informer caches never synced (shutdown during startup)")
		return
	}

	// The informers cannot see the trampoline pair, and a deleted or downed
	// trampoline drops shaped traffic until repaired — too important to wait
	// out the backstop interval. A netlink link watch closes that gap.
	go watchTrampolineLinks(ctx, logger,
		map[string]bool{trampolineDev: true, returnDev: true}, kick)

	registry := prometheus.NewRegistry()
	registry.MustRegister(collectors.NewGoCollector())
	metrics := agent.NewMetrics(registry)

	a := &agent.Agent{
		NodeName:           nodeName,
		DefaultNodeMbps:    defaultNodeMbps,
		ReturnDetachAfter:  returnDetachAfter,
		PrivateNetworkMbps: privateNetworkMbps,
		PrivateNodes:       privateNodes,
		Pods:               podInformer.Lister(),
		Nodes:              nodeInformer.Lister(),
		Endpoints:          agent.NewEndpointResolver(ciliumSock),
		Tree:               agent.Tree{TrampolineDev: trampolineDev, ReturnDev: returnDev, Log: logger},
		Attacher:           agent.Attacher{PinRoot: pinRoot, Log: logger, Metrics: metrics},
		Metrics:            metrics,
		Log:                logger,
	}

	mux := http.NewServeMux()
	mux.Handle("/metrics", promhttp.HandlerFor(registry, promhttp.HandlerOpts{}))
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	})
	server := &http.Server{Addr: metricsAddr, Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	go func() {
		if err := server.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			logger.Error("metrics server", "error", err)
			os.Exit(1)
		}
	}()

	// Events drive convergence; the ticker is the backstop that repairs
	// what no event reports (a stripped tcx link, a deleted trampoline
	// device, a stale pin).
	backstop := time.NewTicker(interval)
	defer backstop.Stop()
	// The load publish runs on this goroutine, between reconciles, because it
	// reads the classes the last reconcile applied. A nil channel never fires.
	var loadTick <-chan time.Time
	tracker := &load.Tracker{Window: 5 * time.Minute}
	if publishLoad {
		ticker := time.NewTicker(loadInterval)
		defer ticker.Stop()
		loadTick = ticker.C
	}
	kick() // initial convergence from the freshly synced caches
	for {
		select {
		case <-ctx.Done():
			// Deliberately no teardown: the pinned links keep enforcing
			// across agent restarts and upgrades. Removing shaping is an
			// explicit operator action (see AGENTS.md).
			_ = server.Close()
			return
		case now := <-loadTick:
			publishEgressLoad(ctx, logger, client, nodeName, a, tracker, now)
			continue
		case <-trigger:
			if !settle(ctx, trigger) {
				_ = server.Close()
				return
			}
		case <-backstop.C:
		}
		cycle, cancel := context.WithTimeout(ctx, cycleTimeout)
		requeue, err := a.Reconcile(cycle)
		cancel()
		if err != nil {
			logger.Error("reconcile", "error", err)
		}
		if requeue {
			time.AfterFunc(retryDelay, kick)
		}
	}
}

// publishEgressLoad samples the tree's class counters and, once the tracker
// spans enough history, writes the report onto the Node. Failures are logged
// and skipped: a missing or stale reading makes kura-controller keep its
// ordinary primary choice, so nothing here may block shaping.
func publishEgressLoad(ctx context.Context, logger *slog.Logger, client kubernetes.Interface, nodeName string, a *agent.Agent, tracker *load.Tracker, now time.Time) {
	cycle, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	counters, budget, err := a.LoadCounters(cycle)
	if err != nil {
		logger.Error("reading class counters for the load report", "error", err)
		return
	}
	if budget <= 0 {
		return
	}
	tracker.Observe(now, counters)
	report, ok := tracker.Report(budget)
	if !ok {
		return
	}
	value, err := report.Encode()
	if err != nil {
		logger.Error("encoding the load report", "error", err)
		return
	}
	patch, err := json.Marshal(map[string]any{
		"metadata": map[string]any{"annotations": map[string]string{load.Annotation: value}},
	})
	if err != nil {
		logger.Error("encoding the load patch", "error", err)
		return
	}
	if _, err := client.CoreV1().Nodes().Patch(cycle, nodeName, types.MergePatchType, patch, metav1.PatchOptions{}); err != nil {
		logger.Error("publishing the load report on the node", "error", err)
	}
}

// watchTrampolineLinks kicks a reconcile on any link event for the
// trampoline pair. Reconcile is idempotent and debounced, so over-triggering
// is harmless; a no-op `ip link set up` on an unchanged device emits no
// netlink event, so steady-state cycles do not self-trigger.
func watchTrampolineLinks(ctx context.Context, logger *slog.Logger, devices map[string]bool, kick func()) {
	for ctx.Err() == nil {
		err := func() error {
			updates := make(chan netlink.LinkUpdate)
			done := make(chan struct{})
			defer close(done)
			if err := netlink.LinkSubscribe(updates, done); err != nil {
				return err
			}
			for {
				select {
				case <-ctx.Done():
					return nil
				case update, ok := <-updates:
					if !ok {
						return errors.New("netlink update channel closed")
					}
					if devices[update.Link.Attrs().Name] {
						kick()
					}
				}
			}
		}()
		if ctx.Err() != nil {
			return
		}
		logger.Error("trampoline link watch failed; repair falls back to the backstop interval until it resubscribes",
			"error", err)
		select {
		case <-ctx.Done():
			return
		case <-time.After(resubscribeDelay):
		}
	}
}

// settle absorbs further triggers for debounceWindow after the first one, so
// a burst of pod events becomes one reconcile. Returns false on shutdown.
func settle(ctx context.Context, trigger <-chan struct{}) bool {
	timer := time.NewTimer(debounceWindow)
	defer timer.Stop()
	for {
		select {
		case <-ctx.Done():
			return false
		case <-trigger:
		case <-timer.C:
			return true
		}
	}
}

// isShapedPod reports whether an informer event object is a pod carrying the
// egress-class annotation, unwrapping delete tombstones.
func isShapedPod(obj any) bool {
	if tombstone, ok := obj.(cache.DeletedFinalStateUnknown); ok {
		obj = tombstone.Obj
	}
	pod, ok := obj.(*corev1.Pod)
	if !ok {
		return false
	}
	_, ok = pod.Annotations[agent.EgressClassAnnotation]
	return ok
}

func nodeEgressCapacity(obj any) string {
	node, ok := obj.(*corev1.Node)
	if !ok {
		return ""
	}
	quantity := node.Status.Capacity[corev1.ResourceName(agent.NodeEgressResource)]
	return quantity.String()
}

// nodePrivateNetwork fingerprints what decides a node's private-network
// destinations: its network, its route membership and its pod CIDRs.
func nodePrivateNetwork(obj any) string {
	if tombstone, ok := obj.(cache.DeletedFinalStateUnknown); ok {
		obj = tombstone.Obj
	}
	node, ok := obj.(*corev1.Node)
	if !ok {
		return ""
	}
	return node.Labels[agent.PrivateNetworkLabel] + "|" +
		node.Annotations[agent.PrivateNetworkMembersAnnotation] + "|" +
		strings.Join(node.Spec.PodCIDRs, ",")
}

func kubernetesClient() (kubernetes.Interface, error) {
	config, err := rest.InClusterConfig()
	if err != nil {
		kubeconfig := os.Getenv("KUBECONFIG")
		config, err = clientcmd.BuildConfigFromFlags("", kubeconfig)
		if err != nil {
			return nil, err
		}
	}
	return kubernetes.NewForConfig(config)
}

// levelEnv parses a slog level name ("debug", "info", "warn", "error",
// case-insensitive, offsets like "info+2" included) from the environment.
func levelEnv(key string, fallback slog.Level) (slog.Level, error) {
	value := os.Getenv(key)
	if value == "" {
		return fallback, nil
	}
	var level slog.Level
	if err := level.UnmarshalText([]byte(value)); err != nil {
		return fallback, err
	}
	return level, nil
}

func envOr(key, fallback string) string {
	if value := os.Getenv(key); value != "" {
		return value
	}
	return fallback
}

func durationEnv(logger *slog.Logger, key string, fallback time.Duration) time.Duration {
	value := os.Getenv(key)
	if value == "" {
		return fallback
	}
	parsed, err := time.ParseDuration(value)
	if err != nil {
		logger.Error("invalid duration", "env", key, "value", value)
		os.Exit(1)
	}
	return parsed
}

func int64Env(logger *slog.Logger, key string, fallback int64) int64 {
	value := os.Getenv(key)
	if value == "" {
		return fallback
	}
	parsed, err := strconv.ParseInt(value, 10, 64)
	if err != nil {
		logger.Error("invalid integer", "env", key, "value", value)
		os.Exit(1)
	}
	return parsed
}

func intEnv(logger *slog.Logger, key string, fallback int) int {
	value := os.Getenv(key)
	if value == "" {
		return fallback
	}
	parsed, err := strconv.Atoi(value)
	if err != nil {
		logger.Error("invalid integer", "env", key, "value", value)
		os.Exit(1)
	}
	return parsed
}
