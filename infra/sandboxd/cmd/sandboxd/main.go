// sandboxd runs Firecracker microVM sandboxes on a bare-metal node for
// coding-agent sessions. See infra/sandboxd/AGENTS.md for the protocol and
// the node layout.
package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/collectors"
	"github.com/prometheus/client_golang/prometheus/promhttp"

	"github.com/tuist/tuist/infra/sandboxd/internal/admin"
	"github.com/tuist/tuist/infra/sandboxd/internal/blobcache"
	"github.com/tuist/tuist/infra/sandboxd/internal/checkout"
	"github.com/tuist/tuist/infra/sandboxd/internal/direct"
	"github.com/tuist/tuist/infra/sandboxd/internal/diskusage"
	"github.com/tuist/tuist/infra/sandboxd/internal/egress"
	"github.com/tuist/tuist/infra/sandboxd/internal/egressproxy"
	"github.com/tuist/tuist/infra/sandboxd/internal/envfile"
	"github.com/tuist/tuist/infra/sandboxd/internal/firecracker"
	"github.com/tuist/tuist/infra/sandboxd/internal/hostinfo"
	"github.com/tuist/tuist/infra/sandboxd/internal/network"
	"github.com/tuist/tuist/infra/sandboxd/internal/sandbox"
	"github.com/tuist/tuist/infra/sandboxd/internal/template"
	"github.com/tuist/tuist/infra/sandboxd/internal/vm"
	"github.com/tuist/tuist/infra/sandboxd/internal/vsock"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
	"github.com/tuist/tuist/infra/sandboxd/pkg/server"
)

// version is set with -ldflags "-X main.version=...".
var version = "dev"

func main() {
	// Deploy-varying configuration, LOG_LEVEL included, comes from a mounted
	// ConfigMap, so a change to it does not change the Pod's spec; the Pod's
	// own variables win.
	configSum, configErr := envfile.Load(os.Getenv("SANDBOXD_CONFIG"))
	level, levelErr := levelEnv("LOG_LEVEL", slog.LevelInfo)
	logger := slog.New(slog.NewJSONHandler(os.Stderr, &slog.HandlerOptions{Level: level}))
	if configErr != nil {
		logger.Error("loading the config file", "error", configErr)
		os.Exit(1)
	}
	if levelErr != nil {
		logger.Error("invalid log level", "env", "LOG_LEVEL", "value", os.Getenv("LOG_LEVEL"), "error", levelErr)
		os.Exit(1)
	}

	nodeName := os.Getenv("NODE_NAME")
	serverURL := os.Getenv("SERVER_URL")
	tokenPath := envOr("TOKEN_PATH", "/var/run/secrets/tuist/token")
	dataDir := envOr("DATA_DIR", "/data/sandboxes")
	templateName := envOr("TEMPLATE_NAME", "default")
	templateTag := os.Getenv("TEMPLATE_TAG")
	templateImageRepository := os.Getenv("TEMPLATE_IMAGE_REPOSITORY")
	installables, err := template.ParseInstallables(os.Getenv("INSTALLABLE_TEMPLATES"))
	if err != nil {
		logger.Error("invalid INSTALLABLE_TEMPLATES", "error", err)
		os.Exit(1)
	}
	firecrackerBin := envOr("FIRECRACKER_BIN", "/usr/local/bin/firecracker")
	jailerBin := envOr("JAILER_BIN", "/usr/local/bin/jailer")
	jailerEnabled := boolEnv(logger, "JAILER_ENABLED", true)
	uidBase := intEnv(logger, "JAIL_UID_BASE", 10000)
	metricsAddr := envOr("METRICS_ADDR", ":9470")
	adminAddr := os.Getenv("ADMIN_ADDR")
	directExecAddr := os.Getenv("DIRECT_EXEC_ADDR")
	portRelayAddr := os.Getenv("PORT_RELAY_ADDR")
	bootTimeout := durationEnv(logger, "BOOT_TIMEOUT", sandbox.DefaultBootTimeout)
	templateBootTimeout := durationEnv(logger, "TEMPLATE_BOOT_TIMEOUT", template.DefaultBootTimeout)
	shutdownTimeout := durationEnv(logger, "SHUTDOWN_TIMEOUT", 60*time.Second)
	templateWorkspaceGB := intEnv(logger, "TEMPLATE_WORKSPACE_GB", template.DefaultWorkspaceGB)
	memoryFloorGiB := intEnv(logger, "MEMORY_FLOOR_GIB", 0)
	executionSlots := intEnv(logger, "EXECUTION_SLOTS", 0)
	memoryCeilingGiB := intEnv(logger, "MEMORY_CEILING_GIB", 0)
	cpuFloorMilli := intEnv(logger, "CPU_FLOOR_MILLI", 0)
	cpuCeilingMilli := intEnv(logger, "CPU_CEILING_MILLI", 0)
	if memoryFloorGiB < 0 || memoryCeilingGiB < 0 || cpuFloorMilli < 0 || cpuCeilingMilli < 0 {
		logger.Error("MEMORY_FLOOR_GIB, MEMORY_CEILING_GIB, CPU_FLOOR_MILLI and CPU_CEILING_MILLI must not be negative",
			"memory_floor", memoryFloorGiB, "memory_ceiling", memoryCeilingGiB, "cpu_floor", cpuFloorMilli, "cpu_ceiling", cpuCeilingMilli)
		os.Exit(1)
	}
	elastic := protocol.Elastic{
		PodName:            os.Getenv("POD_NAME"),
		MemoryFloorBytes:   uint64(memoryFloorGiB) << 30,   //nolint:gosec // Checked non-negative above.
		MemoryCeilingBytes: uint64(memoryCeilingGiB) << 30, //nolint:gosec // Checked non-negative above.
		CPUFloorMilli:      uint64(cpuFloorMilli),          //nolint:gosec // Checked non-negative above.
		CPUCeilingMilli:    uint64(cpuCeilingMilli),        //nolint:gosec // Checked non-negative above.
	}
	// Each VM gets its own cgroup, weighted by its guarantee, so one busy
	// sandbox cannot take another's guaranteed CPU. Without them (no cgroup
	// v2, a read-only hierarchy) every VM shares the daemon's cgroup as
	// before, and hello does not offer cpu_guarantees.
	var vmCgroups *hostinfo.VMCgroups
	// With a vmm container the VMs are spawned there and sit in its cgroup,
	// which the server resizes, instead of this container's.
	vmmSocket := os.Getenv("VMM_SOCKET")
	var vmmGone <-chan struct{}
	var vmmInfo vm.VMMInfo
	if vmmSocket != "" {
		ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
		var err error
		vmmInfo, vmmGone, err = vm.VMMHello(ctx, vmmSocket)
		cancel()
		if err != nil {
			logger.Error("reaching the vmm container", "error", err)
			os.Exit(1)
		}
		base := vmmInfo.Cgroup
		if vmCgroups, err = hostinfo.AdoptVMCgroups(base); err != nil {
			logger.Warn("per-VM cgroups are off; every VM shares the vmm container's", "error", err)
			vmCgroups = nil
			hostinfo.UseContainerCgroup(base)
		}
	} else if boolEnv(logger, "VM_CGROUPS", true) {
		daemonWeight := elastic.CPUFloorMilli
		if daemonWeight == 0 {
			daemonWeight = protocol.DefaultCPUGuaranteeMilli
		}
		var err error
		if vmCgroups, err = hostinfo.SetupVMCgroups(daemonWeight); err != nil {
			logger.Warn("per-VM cgroups are off; every VM shares the daemon's", "error", err)
			vmCgroups = nil
		}
	}
	diskBudgetGiB := intEnv(logger, "DISK_BUDGET_GIB", 0)
	if diskBudgetGiB < 0 {
		logger.Error("DISK_BUDGET_GIB must not be negative", "value", diskBudgetGiB)
		os.Exit(1)
	}
	blobCacheGiB := intEnv(logger, "BLOB_CACHE_GIB", 0)
	if blobCacheGiB < 0 {
		logger.Error("BLOB_CACHE_GIB must not be negative", "value", blobCacheGiB)
		os.Exit(1)
	}
	checkoutWorkspacesGiB := intEnv(logger, "CHECKOUT_WORKSPACES_GIB", 0)
	if checkoutWorkspacesGiB < 0 {
		logger.Error("CHECKOUT_WORKSPACES_GIB must not be negative", "value", checkoutWorkspacesGiB)
		os.Exit(1)
	}
	cacheImagesGiB := intEnv(logger, "CACHE_IMAGES_GIB", 0)
	if cacheImagesGiB < 0 {
		logger.Error("CACHE_IMAGES_GIB must not be negative", "value", cacheImagesGiB)
		os.Exit(1)
	}
	// The blob cache, the prepared checkout workspaces and the copied cache
	// images come out of the disk budget: the server places sandboxes against
	// the budget the daemon reports, so it never counts on the bytes they may
	// hold.
	sandboxBudgetGiB := diskBudgetGiB
	if reserved := blobCacheGiB + checkoutWorkspacesGiB + cacheImagesGiB; diskBudgetGiB > 0 && reserved > 0 {
		if reserved >= diskBudgetGiB {
			logger.Error("BLOB_CACHE_GIB, CHECKOUT_WORKSPACES_GIB and CACHE_IMAGES_GIB must stay below DISK_BUDGET_GIB",
				"blob_cache_gib", blobCacheGiB, "checkout_workspaces_gib", checkoutWorkspacesGiB, "cache_images_gib", cacheImagesGiB, "disk_budget_gib", diskBudgetGiB)
			os.Exit(1)
		}
		sandboxBudgetGiB -= reserved
	}
	prebuild, err := template.ParseShapes(os.Getenv("PREBUILD_SHAPES"))
	if err != nil {
		logger.Error("invalid PREBUILD_SHAPES", "error", err)
		os.Exit(1)
	}
	allowedShapes, err := template.ParseShapes(os.Getenv("ALLOWED_SHAPES"))
	if err != nil {
		logger.Error("invalid ALLOWED_SHAPES", "error", err)
		os.Exit(1)
	}
	for _, shape := range prebuild {
		if len(allowedShapes) > 0 && !slices.Contains(allowedShapes, shape) {
			logger.Error("PREBUILD_SHAPES lists a shape ALLOWED_SHAPES does not offer", "shape", shape.String())
			os.Exit(1)
		}
	}
	if serverURL != "" && nodeName == "" {
		logger.Error("NODE_NAME is required when SERVER_URL is set (downward API)")
		os.Exit(1)
	}
	if serverURL == "" && adminAddr == "" {
		logger.Error("neither SERVER_URL nor ADMIN_ADDR is set; nothing would drive the daemon")
		os.Exit(1)
	}
	if uidBase < 1000 {
		logger.Error("JAIL_UID_BASE must be at least 1000", "value", uidBase)
		os.Exit(1)
	}

	if err := vm.SetChildSubreaper(); err != nil {
		logger.Error("setting child subreaper", "error", err)
		os.Exit(1)
	}

	dns := hostinfo.Resolvers()
	if len(dns) == 0 {
		logger.Warn("no resolvers found in /etc/resolv.conf; guests get no DNS")
	}
	// Startup discards template shapes and memory images another version
	// wrote, so a daemon that cannot tell its own version must not start:
	// guessing would throw away every snapshot on the node.
	// The VMs run vmm's Firecracker when it names one, not this image's.
	fcVersion := vmmInfo.FirecrackerVersion
	if fcVersion == "" {
		fcVersion, err = firecracker.BinaryVersion(context.Background(), firecrackerBin)
		if err != nil {
			logger.Error("reading the firecracker version", "bin", firecrackerBin, "error", err)
			os.Exit(1)
		}
	}
	snapshotCompat := hostinfo.SnapshotCompat(fcVersion)

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	// A vmm that stopped took its VMs along, and a restarted one has another
	// cgroup: stop as on SIGTERM and let the kubelet restart the daemon.
	var vmmStopped atomic.Bool
	go func() {
		select {
		case <-vmmGone:
			logger.Error("the vmm container stopped; restarting the daemon")
			vmmStopped.Store(true)
			stop()
		case <-ctx.Done():
		}
	}()
	// Only VMs the vmm container holds can outlive this process.
	var handover *handoverArm
	if vmmSocket != "" {
		handover = newHandoverArm(logger, os.Getenv("HANDOVER_FILE"), os.Getenv("SANDBOXD_CONFIG"))
	}
	if handover != nil {
		go handover.watch(ctx)
	}
	defer stop()

	registry := prometheus.NewRegistry()
	registry.MustRegister(collectors.NewGoCollector())
	// The configuration this process runs with: the in-place updater
	// restarts the daemon when the ConfigMap moved on (step 2b).
	registry.MustRegister(prometheus.NewGaugeFunc(prometheus.GaugeOpts{
		Name: "sandboxd_config_info", Help: "SHA-256 of the configuration file the daemon loaded at startup.",
		ConstLabels: prometheus.Labels{"sha256": configSum},
	}, func() float64 { return 1 }))
	metrics := sandbox.NewMetrics(registry)
	var blobs *blobcache.Cache
	if blobCacheGiB > 0 {
		if blobs, err = blobcache.New(filepath.Join(dataDir, "blobs"), int64(blobCacheGiB)<<30, logger, blobcache.NewMetrics(registry)); err != nil {
			logger.Error("creating the blob cache", "error", err)
			os.Exit(1)
		}
	}

	netManager := network.NewManager(logger)
	netManager.UIDBase = uidBase
	netManager.PodInterface = os.Getenv("POD_INTERFACE")
	netManager.DaemonOnlyTCPPorts = tcpPortsEnv(logger, "DAEMON_ONLY_TCP_PORTS")
	// The single-port variable an older chart sets.
	if port := intEnv(logger, "DAEMON_ONLY_TCP_PORT", 0); port > 0 {
		netManager.DaemonOnlyTCPPorts = append(netManager.DaemonOnlyTCPPorts, port)
	}
	// Guests reach the Tuist API through its public URL. The in-cluster
	// server is the daemon's control channel, so the guests are kept off
	// its Service address unless the deployment needs them to reach it.
	if serverURL != "" && !boolEnv(logger, "GUESTS_REACH_SERVER", false) {
		endpoints, err := serviceEndpoints(ctx, serverURL)
		if err != nil {
			logger.Error("resolving SERVER_URL to keep the guests off it", "error", err)
			os.Exit(1)
		}
		netManager.DaemonOnlyEndpoints = endpoints
	}
	// The Kubernetes API is the daemon Pod's alone (the encrypted-data init
	// container mints its token there). The kubelet names its Service in
	// every container; guests reach nothing there legitimately.
	if endpoint, ok := kubeAPIServiceEndpoint(); ok && !boolEnv(logger, "GUESTS_REACH_KUBE_API", false) {
		netManager.DaemonOnlyEndpoints = append(netManager.DaemonOnlyEndpoints, endpoint)
	}
	switch backend := os.Getenv("NETWORK_BACKEND"); backend {
	case "", "iproute2":
	case "netlink":
		if err := netManager.UseNetlink(); err != nil {
			logger.Error("network backend", "error", err)
			os.Exit(1)
		}
	default:
		logger.Error("unknown NETWORK_BACKEND", "backend", backend)
		os.Exit(1)
	}
	// Restricted guests resolve through the daemon's DNS filter, which asks
	// the Pod's resolvers for the names their policy allows.
	traffic := &egress.Log{}
	dnsFilter := &egress.Filter{Upstream: dns, Rules: netManager, Log: logger, Traffic: traffic}
	netManager.DNSFilter = dnsFilter
	// Their web connections go through a proxy each, beside the VMs, whose
	// volume and cgroup outlive a restart of this container.
	proxyBin, err := exec.LookPath(envOr("EGRESS_PROXY_BIN", "/usr/local/bin/egress-proxy"))
	if err != nil {
		logger.Error("egress proxy", "error", err)
		os.Exit(1)
	}
	proxyDir := filepath.Join(os.TempDir(), "sandboxd-egress")
	if vmmSocket != "" {
		proxyDir = filepath.Join(filepath.Dir(vmmSocket), "egress")
	}
	proxyCgroups, err := vmCgroups.Proxies(egressproxy.MaxMemory, egressproxy.MaxProxyMemory)
	if err != nil {
		logger.Warn("nothing limits the egress proxies' memory", "error", err)
	}
	proxy := &egressproxy.Client{Dir: proxyDir, Command: []string{proxyBin}, Cgroups: proxyCgroups, Upstream: dns, Log: logger}
	go proxy.Relieve()
	netManager.WebProxy = proxy
	traffic.Proxy = proxy.Drain
	netManager.Traffic = traffic
	netManager.DNSFilterPort = intEnv(logger, "EGRESS_DNS_PORT", egress.DefaultPort)
	go func() {
		if err := dnsFilter.Serve(ctx, fmt.Sprintf("0.0.0.0:%d", netManager.DNSFilterPort)); err != nil {
			logger.Error("egress DNS filter stopped", "error", err)
			stop()
		}
	}()
	if err := netManager.EnsurePodNAT(ctx); err != nil {
		logger.Error("pod NAT setup", "error", err)
		os.Exit(1)
	}

	jailBase := filepath.Join(dataDir, "jail")
	snapshotDir := filepath.Join(dataDir, "snapshots")
	if err := os.MkdirAll(snapshotDir, 0o700); err != nil {
		logger.Error("creating the disk snapshot directory", "error", err)
		os.Exit(1)
	}
	// Experimental: only meaningful with CACHE_IMAGE_DIR. Changing it makes
	// startup remove shape snapshots built the other way, which the next
	// create rebuilds.
	cacheDriveInTemplate := os.Getenv("CACHE_IMAGE_DIR") != "" && os.Getenv("CACHE_DRIVE_IN_TEMPLATE") == "true"
	// Experimental too: guests boot with a free-page-reporting balloon and
	// return the memory they free. Changing it rebuilds shape snapshots the
	// same way.
	balloon := os.Getenv("BALLOON_FREE_PAGE_REPORTING") == "true"
	// Experimental: new sandboxes of a template that carries an initramfs and
	// a tools drive boot through them, running the guest binaries from the
	// drive. Changing it rebuilds those templates' shape snapshots; existing
	// sandboxes keep how they were created.
	toolsDrive := os.Getenv("TOOLS_DRIVE") == "true"
	// Experimental too, with TOOLS_DRIVE: the drive is a read-only
	// virtio-pmem device the guest mounts with DAX, for templates whose
	// initramfs takes one. Changing it rebuilds those shape snapshots.
	toolsPmem := toolsDrive && os.Getenv("TOOLS_PMEM") == "true"
	// Remote execution only: template snapshots boot the guest agent in
	// embedded executor mode. Changing it rebuilds the shape snapshots.
	embeddedExecutor := os.Getenv("EMBEDDED_EXECUTOR") == "true"
	store := &template.Store{Dir: filepath.Join(dataDir, "templates")}
	if err := store.CleanPartialBuilds(fcVersion, templateWorkspaceGB, cacheDriveInTemplate, balloon, toolsDrive, toolsPmem, embeddedExecutor); err != nil {
		logger.Error("cleaning partial template builds", "error", err)
		os.Exit(1)
	}
	// A Pod on a freshly provisioned data filesystem can start before the
	// template installer DaemonSet has seeded it. Exiting then crash-looped
	// the daemon under the kubelet's back-off (11 production Pods, Dec 5-7).
	waitCtx, stopWait := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	_, err = waitForTemplates(waitCtx, logger, store, templateWaitTimeout, templateWaitInterval)
	stopWait()
	if err != nil {
		logger.Error("waiting for templates under data dir; the template installer must seed vmlinux and rootfs.ext4", "dir", store.Dir, "error", err)
		os.Exit(1)
	}
	// With TEMPLATE_TAG set the daemon runs that tag until it restarts.
	// Without it, it follows the tag the template installer DaemonSet
	// completed last (the template's current file), so a template upgrade
	// reaches the node without restarting the daemon and its VMs.
	followCurrent := templateTag == ""
	// keepTag is the tag pruning keeps besides the ones in use; empty while
	// nothing names one, which keeps every tag.
	keepTag := templateTag
	startTag := templateTag
	if followCurrent {
		if keepTag, err = store.CurrentTag(templateName); err != nil {
			logger.Error("reading the current template tag", "template", templateName, "error", err)
			os.Exit(1)
		}
		startTag = keepTag
		if startTag == "" {
			// No installer has run on this node yet: the tag the last
			// template init container installed (it rewrote that tag's
			// metadata.json), or the only one on disk.
			if startTag, err = store.PreviousTag(templateName, ""); err != nil {
				logger.Error("finding the newest template tag", "template", templateName, "error", err)
				os.Exit(1)
			}
		}
	}
	defaultTemplate, err := store.Resolve(templateName, startTag)
	if err != nil {
		logger.Error("resolving default template", "error", err)
		os.Exit(1)
	}
	logger.Info("default template", "name", defaultTemplate.Name, "tag", defaultTemplate.Tag, "ready_shapes", defaultTemplate.ReadyShapes())

	// events fans daemon events out to the server connection once it
	// exists.
	var serverClient *server.Client
	events := func(event protocol.Event) {
		if serverClient != nil {
			serverClient.Emit(event)
		}
	}
	slots := network.NewSlots(network.MaxSlots)
	var launcher vm.Launcher = &vm.FirecrackerLauncher{Log: logger}
	if vmmSocket != "" {
		launcher = &vm.VMMLauncher{Socket: vmmSocket, Log: logger}
	}
	agent := func(path string) vsock.Agent { return vsock.NewUDSClient(path, firecracker.AgentPort) }
	builder := &template.Builder{
		Store: store, Launcher: launcher, Network: netManager, Slots: slots, Agent: agent,
		JailBase: jailBase, FirecrackerBin: firecrackerBin, JailerBin: jailerBin, JailerEnabled: jailerEnabled,
		UIDBase: uidBase, DNS: dns, FirecrackerVersion: fcVersion, WorkspaceGB: templateWorkspaceGB,
		BootTimeout: templateBootTimeout, Log: logger, Events: events,
		CacheDrive:       cacheDriveInTemplate,
		Balloon:          balloon,
		ToolsDrive:       toolsDrive,
		ToolsPmem:        toolsPmem,
		EmbeddedExecutor: embeddedExecutor,
		Observe: func(shape template.Shape, elapsed time.Duration, err error) {
			if err == nil {
				metrics.TemplateBuild.WithLabelValues(shape.String()).Observe(elapsed.Seconds())
			}
		},
	}
	// Each build gets its own capped cgroup, so a build the container has
	// no room for fails alone instead of OOMing every VM with it.
	if vmCgroups != nil {
		builder.Cgroups = vmCgroups
	}
	// The node's runner-cache agent seeds workers' repositories from its
	// checkout masters and takes their exports. It authorizes this Pod by
	// name and address; without either, workers clone as before.
	var checkouts checkout.Agent
	// The same agent copies runner-cache masters for cache grants, when
	// CACHE_IMAGE_DIR and CACHE_IMAGES_GIB are set.
	var cacheImages sandbox.CacheImageSource
	if agentURL := os.Getenv("CHECKOUT_AGENT_URL"); agentURL != "" {
		if elastic.PodName == "" {
			logger.Warn("CHECKOUT_AGENT_URL is set without POD_NAME; checkouts stay off")
		} else {
			client := &checkout.Client{URL: agentURL, PodName: elastic.PodName, HTTP: checkout.NewHTTPClient()}
			checkouts = client
			if cacheImagesGiB > 0 {
				cacheImages = client
			}
		}
	}
	// Prepared workspaces let a fresh sandbox start from the node's last seed
	// of its repository instead of copying the tree into the guest again.
	var workspaces *checkout.Workspaces
	if checkouts != nil && checkoutWorkspacesGiB > 0 {
		workspaces = &checkout.Workspaces{
			Dir: filepath.Join(dataDir, "checkouts"), MaxBytes: int64(checkoutWorkspacesGiB) << 30,
			TTL: durationEnv(logger, "CHECKOUT_WORKSPACES_TTL", 6*time.Hour), Log: logger,
		}
		if err := workspaces.Clean(); err != nil {
			logger.Error("preparing the checkout workspaces directory", "error", err)
			os.Exit(1)
		}
		workspaces.Expire()
		go func() {
			for range time.Tick(10 * time.Minute) {
				workspaces.Expire()
			}
		}()
	}
	// Templates other than the default can be installed on demand from this
	// repository (OpInstallTemplate) instead of by the installer DaemonSet on
	// every node.
	// With ACCOUNT_IMAGES, also templates from converted account images
	// (protocol.InstallTemplateArgs.Artifact).
	var installer *template.Installer
	accountImages := os.Getenv("ACCOUNT_IMAGES") == "true"
	if (templateImageRepository != "" && len(installables) > 0) || accountImages {
		installer = &template.Installer{
			Store: store, StagingDir: filepath.Join(dataDir, "template-staging"),
			HTTP: &http.Client{Transport: http.DefaultTransport}, Repository: templateImageRepository, Names: map[string]bool{},
			AccountImages: accountImages,
			Installed: func() {
				if serverClient != nil {
					serverClient.ReportNow()
				}
			},
		}
	}
	for _, t := range installables {
		if installer != nil {
			installer.Names[t.Name] = true
		}
	}
	manager := sandbox.New(sandbox.Config{
		JailBase: jailBase, FirecrackerBin: firecrackerBin, JailerBin: jailerBin, JailerEnabled: jailerEnabled,
		UIDBase: uidBase, DNS: dns, DefaultTemplate: templateName, DefaultTemplateTag: defaultTemplate.Tag, ToolsDrive: toolsDrive, ReportRootfsSource: executionSlots > 0, BootTimeout: bootTimeout,
		AllowedShapes: allowedShapes,
		SnapshotDir:   snapshotDir, FirecrackerVersion: fcVersion, SnapshotCompat: snapshotCompat,
		// Cache images must share the data filesystem so attaching one is a reflink.
		CacheImageDir: os.Getenv("CACHE_IMAGE_DIR"), CacheImagesBytes: int64(cacheImagesGiB) << 30,
		CacheImagesTTL: durationEnv(logger, "CACHE_IMAGES_TTL", 24*time.Hour),
		DiffSnapshots:  os.Getenv("DIFF_SNAPSHOTS") == "true",
		UffdResumes:    os.Getenv("UFFD_RESUMES") == "true",
		// 17 GiB, a median Orb archive, in about three minutes.
		BackgroundArchiveBytesPerSecond: int64(intEnv(logger, "BACKGROUND_ARCHIVE_MIB_PER_SECOND", 100)) << 20,
	}, sandbox.Deps{
		Store: store, Builder: builder, Launcher: launcher, Network: netManager, Slots: slots, Agent: agent,
		Metrics: metrics, Events: events, Log: logger,
		Blobs: blobs, Checkouts: checkouts, Workspaces: workspaces, CacheImages: cacheImages, Cgroups: vmCgroups, Installer: installer,
	})
	// installable names the on-demand templates at the default template's
	// current tag, which their images share with a suffix.
	templateDigests := &template.ImageDigests{
		Path: filepath.Join(filepath.Dir(os.Getenv("SANDBOXD_CONFIG")), "template-digests"),
		// In the staging directory, which provision-sandbox-filesystem.sh
		// clears before it encrypts a node; it refuses files it does not know.
		StatePath: filepath.Join(dataDir, "template-staging", "template-digests"),
	}
	installable := func() []protocol.InstallTemplateArgs {
		if installer == nil {
			return nil
		}
		tag := manager.DefaultTemplateTag()
		out := make([]protocol.InstallTemplateArgs, 0, len(installables))
		for _, t := range installables {
			out = append(out, protocol.InstallTemplateArgs{
				Name: t.Name, Tag: tag, Image: templateDigests.Pin(templateImageRepository, tag+t.TagSuffix), RootfsBytes: t.RootfsBytes,
			})
		}
		return out
	}
	// The in-place updater waits for both to reach zero before it restarts
	// the daemon: restores whose disks or memory still arrive pause. Daemons
	// that served a warm restore's memory for its VM's whole life reported
	// it as memory_served, which the updater does not wait on.
	for reason, count := range map[string]func(lazy, loading int) int{
		"lazy_disks":     func(lazy, _ int) int { return lazy },
		"memory_loading": func(_, loading int) int { return loading },
	} {
		registry.MustRegister(prometheus.NewGaugeFunc(prometheus.GaugeOpts{
			Name: "sandboxd_handover_blocked", Help: "Running sandboxes an in-place daemon upgrade would pause, by reason.",
			ConstLabels: prometheus.Labels{"reason": reason},
		}, func() float64 { return float64(count(manager.HandoverBlocked())) }))
	}
	if err := manager.Recover(ctx); err != nil {
		logger.Error("recovering sandboxes", "error", err)
		os.Exit(1)
	}
	proxy.Sweep()
	if cacheImages != nil {
		manager.ExpireCacheImages()
		go func() {
			for range time.Tick(10 * time.Minute) {
				manager.ExpireCacheImages()
			}
		}()
	}
	// Remote-execution daemons also keep the tag they ran before this one:
	// the server places executions on the tag most nodes are configured
	// with, so a node that dropped it during an OnDelete rollout would take
	// no work until most nodes rolled. Older tags serve nothing; keeping
	// every one filled runner disks past the blob cache's free-space floor.
	pruneTemplateTags := func(name, current string) {
		if current == "" {
			return
		}
		inUse := map[string]bool{}
		if executionSlots > 0 && name == templateName {
			previous, err := store.PreviousTag(name, current)
			if err != nil {
				// Keep every tag rather than drop the one a rollout still needs.
				logger.Warn("finding the previous template tag", "template", name, "error", err)
				return
			}
			if previous != "" {
				inUse[previous] = true
			}
		}
		for _, sb := range manager.List() {
			if sb.Template == name {
				inUse[sb.TemplateTag] = true
			}
		}
		for _, snap := range manager.DiskSnapshots() {
			if snap.Template == name {
				inUse[snap.TemplateTag] = true
			}
		}
		// An on-demand install renames its tag into place before it names
		// it in the current file.
		installing := func(tag string) bool { return installer != nil && installer.Installing(name, tag) }
		removed, err := store.RemoveStaleTags(name, current, func(tag string) bool { return inUse[tag] || installing(tag) })
		if err != nil {
			logger.Warn("removing stale template tags", "template", name, "removed", removed, "error", err)
		} else if len(removed) > 0 {
			logger.Info("removed stale template tags", "template", name, "tags", removed)
		}
	}
	pruneTemplateTags(templateName, keepTag)
	// Templates other than the default (the CI-parity `ci` template) are
	// installed beside it by the same installer, which names each one's
	// current tag. Creates that name one without a tag get that tag
	// (template.Store.Resolve), so its older tags serve only the sandboxes
	// and disk snapshots that still record them. A template no installer
	// manages (no current file) is left alone.
	imagePruner := &template.AccountImagePruner{Store: store, Grace: accountImageGrace}
	pruneOtherTemplates := func() {
		removed, err := imagePruner.Prune(time.Now(), func(name, tag string) bool {
			if installer != nil && installer.Installing(name, tag) {
				return true
			}
			for _, sb := range manager.List() {
				if sb.Template == name {
					return true
				}
			}
			for _, snap := range manager.DiskSnapshots() {
				if snap.Template == name {
					return true
				}
			}
			return false
		})
		if err != nil {
			logger.Warn("removing unused account images", "removed", removed, "error", err)
		} else if len(removed) > 0 {
			logger.Info("removed unused account images", "templates", removed)
		}
		templates, err := store.List()
		if err != nil {
			logger.Warn("listing templates", "error", err)
			return
		}
		seen := map[string]bool{templateName: true}
		for _, tmpl := range templates {
			if seen[tmpl.Name] {
				continue
			}
			seen[tmpl.Name] = true
			current, err := store.CurrentTag(tmpl.Name)
			if err != nil {
				logger.Warn("reading the current template tag", "template", tmpl.Name, "error", err)
				continue
			}
			// An on-demand template whose tag the default has moved past is
			// installed again by the next create that needs it, so every tag
			// nothing on the node uses goes now: a node that stopped running
			// the template gives its disk back.
			if installer != nil && installer.Names[tmpl.Name] && current != "" && current != manager.DefaultTemplateTag() &&
				!installer.Installing(tmpl.Name, current) {
				pruneTemplateTags(tmpl.Name, manager.DefaultTemplateTag())
				if _, err := store.Get(tmpl.Name, current); err != nil {
					if err := store.ClearCurrent(tmpl.Name, current); err != nil {
						logger.Warn("clearing a stale template's current tag", "template", tmpl.Name, "error", err)
					}
				}
				continue
			}
			pruneTemplateTags(tmpl.Name, current)
		}
	}
	pruneOtherTemplates()

	// memoryGrew wakes prebuildTemplate when the server grows the VMs'
	// container, so shapes it had no room for are built then.
	memoryGrew := make(chan struct{}, 1)
	go prebuildTemplate(ctx, logger, builder, prebuild, memoryGrew, func() (template.Template, error) {
		return store.Get(templateName, manager.DefaultTemplateTag())
	})

	disk := diskusage.Accounter{
		DataDir: dataDir, TemplatesDir: store.Dir, SnapshotsDir: snapshotDir, JailDir: jailBase,
		BlobCacheDir: filepath.Join(dataDir, "blobs"), CheckoutsDir: filepath.Join(dataDir, "checkouts"), CacheImagesDir: os.Getenv("CACHE_IMAGE_DIR"), HostDataDir: os.Getenv("HOST_DATA_DIR"), BudgetBytes: uint64(sandboxBudgetGiB) << 30, //nolint:gosec // Checked non-negative above.
	}
	diskReport := func() protocol.DiskReport {
		report, err := disk.Report()
		if err != nil {
			logger.Warn("measuring disk usage", "error", err)
		}
		metrics.DiskSandboxesBytes.Set(float64(report.SandboxesBytes))
		metrics.DiskAvailableBytes.Set(float64(report.AvailableBytes))
		return report
	}
	// Measure before /metrics serves: the first report to the server comes
	// a report interval after connecting, and until then every restart
	// exported 0 bytes available (production, 2026-12-15). The hello's
	// report walks the jails moments later; free space is one statfs.
	if _, available, err := diskusage.Filesystem(dataDir); err == nil {
		metrics.DiskAvailableBytes.Set(float64(available))
	}
	metrics.MemoryUsedBytes.Set(float64(hostinfo.MemoryUsed()))

	mux := http.NewServeMux()
	mux.Handle("/metrics", promhttp.HandlerFor(registry, promhttp.HandlerOpts{}))
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusOK) })
	metricsServer := &http.Server{Addr: metricsAddr, Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	go func() {
		if err := metricsServer.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			logger.Error("metrics server", "error", err)
			os.Exit(1)
		}
	}()

	var adminServer *http.Server
	if adminAddr != "" {
		adminServer = &http.Server{Addr: adminAddr, Handler: admin.NewHandler(manager, logger), ReadHeaderTimeout: 5 * time.Second}
		go func() {
			logger.Info("admin API listening (unauthenticated)", "addr", adminAddr)
			if err := adminServer.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
				logger.Error("admin server", "error", err)
				os.Exit(1)
			}
		}()
	}

	var directExecServer *http.Server
	directExecEndpoint := ""
	if directExecAddr != "" {
		directExecEndpoint = "http://" + directExecAddr
		directExecServer = &http.Server{Addr: directExecAddr, Handler: direct.NewHandler(manager.Claims(), manager), ReadHeaderTimeout: 5 * time.Second}
		go func() {
			logger.Info("direct exec claims listening", "addr", directExecAddr)
			if err := directExecServer.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
				logger.Error("direct exec server", "error", err)
				os.Exit(1)
			}
		}()
	}

	if portRelayAddr != "" {
		relay, err := net.Listen("tcp", portRelayAddr)
		if err != nil {
			logger.Error("port relay", "error", err)
			os.Exit(1)
		}
		go func() {
			logger.Info("port relay listening", "addr", portRelayAddr)
			if err := direct.ServePortRelay(ctx, relay, manager, logger); err != nil {
				logger.Error("port relay", "error", err)
				os.Exit(1)
			}
		}()
	}

	// Each sandbox carries its jail's share of the disk report. The list is
	// taken before the measurement, so a sandbox listed as paused was
	// measured after its pause wrote its memory image.
	withDisk := func(infos []protocol.SandboxInfo, report protocol.DiskReport) []protocol.SandboxInfo {
		for i := range infos {
			infos[i].DiskBytes = report.Jails[infos[i].ID]
		}
		return infos
	}
	capacity := hostinfo.Capacity()
	metrics.MemoryBudgetBytes.Set(float64(capacity.MemoryBytes))
	metrics.DiskBudgetBytes.Set(float64(disk.BudgetBytes))
	logger.Info("capacity", "memory_bytes", capacity.MemoryBytes, "cpus", capacity.CPUs, "disk_budget_bytes", disk.BudgetBytes)

	serverDone := make(chan struct{})
	if serverURL != "" {
		serverClient = server.New(server.Config{
			URL: serverURL, NodeName: nodeName, TokenPath: tokenPath, Log: logger,
			EgressLog: func() *protocol.EgressLog { return manager.EgressLog(traffic) },
			Hello: func() protocol.Hello {
				sandboxes := manager.List()
				disk := diskReport()
				return protocol.Hello{
					ExecutionDeadlines:     true,
					Egress:                 true,
					EgressChanges:          true,
					ExecutionSlots:         executionSlots,
					DirectExecEndpoint:     directExecEndpoint,
					PortRelayEndpoint:      portRelayAddr,
					SnapshotCompat:         snapshotCompat,
					LazyDisks:              true,
					LazyDiskSnapshots:      true,
					SealedArchives:         true,
					MemorySnapshots:        true,
					CPUGuarantees:          vmCgroups != nil,
					CacheGrants:            cacheImages != nil,
					CacheDriveInTemplate:   cacheDriveInTemplate,
					CacheGrantsFromArchive: cacheImages != nil,
					InstallableTemplates:   installable(),
					AccountImages:          accountImages,
					DefaultTemplate:        templateName,
					DefaultTemplateTag:     manager.DefaultTemplateTag(),
					DaemonVersion:          version, FirecrackerVersion: fcVersion, Capacity: hostinfo.Capacity(), Elastic: elastic, Disk: disk,
					Templates: manager.Templates(), Sandboxes: withDisk(sandboxes, disk), DiskSnapshots: manager.DiskSnapshots(),
				}
			},
			Report: func() protocol.Report {
				used := hostinfo.MemoryUsed()
				sandboxes := manager.List()
				report := diskReport()
				metrics.MemoryUsedBytes.Set(float64(used))
				metrics.ObserveVMs(sandboxes)
				out := protocol.Report{Capacity: hostinfo.Capacity(), Sandboxes: withDisk(sandboxes, report), DiskSnapshots: manager.DiskSnapshots(), Memory: protocol.MemoryReport{UsedBytes: used}, Disk: report}
				// Installs add templates between hellos.
				out.InstallableTemplates = installable()
				if followCurrent || installer != nil {
					out.Templates = manager.Templates()
					out.DefaultTemplate = templateName
					out.DefaultTemplateTag = manager.DefaultTemplateTag()
				}
				return out
			},
			Handler: func(ctx context.Context, cmd protocol.Command, stream func(protocol.Stream)) protocol.Result {
				return sandbox.Dispatch(ctx, manager, cmd, stream)
			},
		})
		go func() {
			serverClient.Run(ctx)
			close(serverDone)
		}()
		lastLimit := capacity.MemoryBytes
		go watchCapacity(ctx, capacity, serverClient.ReportNow, func(limit uint64) {
			metrics.MemoryBudgetBytes.Set(float64(limit))
			logger.Info("memory limit changed", "memory_bytes", limit)
			serverClient.ReportNow()
			if limit > lastLimit {
				select {
				case memoryGrew <- struct{}{}:
				default:
				}
			}
			lastLimit = limit
		})
	} else {
		close(serverDone)
		logger.Info("SERVER_URL not set; running admin-only")
	}

	// A burst short of memory reports its use now, so the server grows the
	// carve-out within seconds instead of at the next report.
	burstPressed := throttle(2*time.Second, func() {
		if serverClient != nil {
			serverClient.ReportNow()
		}
	})
	go manager.HoldBalloons(ctx, burstPressed)
	go manager.CapBursts(ctx, burstPressed)
	if followCurrent {
		go followTemplate(ctx, logger, store, builder, manager, templateName, prebuild, keepTag != "", func(current string) { pruneTemplateTags(templateName, current) }, func() {
			if serverClient != nil {
				serverClient.ReportNow()
			}
		})
		// The other templates' installers upgrade them on their own; the
		// 30 s report carries their new tags to the server.
		go func() {
			ticker := time.NewTicker(templateFollowInterval)
			defer ticker.Stop()
			for {
				select {
				case <-ctx.Done():
					return
				case <-ticker.C:
					pruneOtherTemplates()
				}
			}
		}()
	}

	logger.Info("sandboxd started", "version", version, "node", nodeName, "firecracker", fcVersion, "jailer", jailerEnabled, "data_dir", dataDir, "dns", dns)
	<-ctx.Done()
	stop()
	var marker handoverMarker
	handingOver := false
	if handover != nil && !vmmStopped.Load() {
		marker, handingOver = handover.armed()
	}
	if handingOver {
		logger.Info("shutting down: handing the running sandboxes over to the next daemon", "nonce", marker.Nonce, "timeout", shutdownTimeout)
	} else {
		logger.Info("shutting down: pausing idle sandboxes", "timeout", shutdownTimeout)
	}
	// What the proxies record after the last log is the next daemon's to send.
	proxy.Leave()
	// Stop taking commands first: the server connection closes and its
	// in-flight lifecycle ops finish on their own detached contexts.
	<-serverDone
	if adminServer != nil {
		_ = adminServer.Close()
	}
	if directExecServer != nil {
		_ = directExecServer.Close()
	}
	shutdownCtx, cancel := context.WithTimeout(context.Background(), shutdownTimeout)
	defer cancel()
	if handingOver {
		manager.Handover(shutdownCtx)
	} else {
		manager.Shutdown(shutdownCtx)
	}
	_ = metricsServer.Close()
	logger.Info("sandboxd stopped")
}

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

func boolEnv(logger *slog.Logger, key string, fallback bool) bool {
	value := os.Getenv(key)
	if value == "" {
		return fallback
	}
	parsed, err := strconv.ParseBool(value)
	if err != nil {
		logger.Error("invalid boolean", "env", key, "value", value)
		os.Exit(1)
	}
	return parsed
}

func tcpPortsEnv(logger *slog.Logger, key string) []int {
	var ports []int
	for _, field := range strings.Split(os.Getenv(key), ",") {
		field = strings.TrimSpace(field)
		if field == "" {
			continue
		}
		port, err := strconv.Atoi(field)
		if err != nil || port < 1 || port > 65535 {
			logger.Error("invalid TCP port", "env", key, "value", field)
			os.Exit(1)
		}
		ports = append(ports, port)
	}
	return ports
}

// kubeAPIServiceEndpoint is the kubernetes Service's address, which the
// kubelet sets in every container as KUBERNETES_SERVICE_HOST and _PORT.
func kubeAPIServiceEndpoint() (netip.AddrPort, bool) {
	addr, err := netip.ParseAddr(os.Getenv("KUBERNETES_SERVICE_HOST"))
	if err != nil || !addr.Is4() {
		return netip.AddrPort{}, false
	}
	port, err := strconv.Atoi(os.Getenv("KUBERNETES_SERVICE_PORT"))
	if err != nil || port < 1 || port > 65535 {
		return netip.AddrPort{}, false
	}
	return netip.AddrPortFrom(addr, uint16(port)), true
}

// serviceEndpoints resolves a URL's host to its IPv4 addresses and port.
// Cluster DNS can lag a Pod's start, so a failed lookup is retried for
// about a minute before startup gives up.
func serviceEndpoints(ctx context.Context, rawURL string) ([]netip.AddrPort, error) {
	u, err := url.Parse(rawURL)
	if err != nil || u.Hostname() == "" {
		return nil, fmt.Errorf("parsing %q: no host", rawURL)
	}
	port := 80
	if u.Scheme == "https" {
		port = 443
	}
	if u.Port() != "" {
		if port, err = strconv.Atoi(u.Port()); err != nil {
			return nil, fmt.Errorf("parsing the port of %q: %w", rawURL, err)
		}
	}
	var addrs []netip.Addr
	for attempt := 1; ; attempt++ {
		lookupCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
		addrs, err = net.DefaultResolver.LookupNetIP(lookupCtx, "ip4", u.Hostname())
		cancel()
		if err == nil || attempt == 12 || ctx.Err() != nil {
			break
		}
		time.Sleep(5 * time.Second)
	}
	if err != nil {
		return nil, err
	}
	endpoints := make([]netip.AddrPort, 0, len(addrs))
	for _, addr := range addrs {
		endpoints = append(endpoints, netip.AddrPortFrom(addr.Unmap(), uint16(port)))
	}
	return endpoints, nil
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

// capacityPollInterval is how often the daemon rereads its cgroup's
// memory limit and the cores it may run on. The server resizes the Pod in
// place and waits for the new limit to be reported before it places a guest
// into it, and fits remote execution VMs in the reported cores, which grow
// as the runners controller retires exclusive-CPU runners for a CPU growth.
const capacityPollInterval = 250 * time.Millisecond

// watchCapacity calls memoryChanged whenever the cgroup's memory limit
// moves away from the last value seen, and cpusChanged whenever only the
// count of cores does.
func watchCapacity(ctx context.Context, initial protocol.Capacity, cpusChanged func(), memoryChanged func(uint64)) {
	ticker := time.NewTicker(capacityPollInterval)
	defer ticker.Stop()
	last := initial
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			current := hostinfo.Capacity()
			switch {
			case current.MemoryBytes != last.MemoryBytes:
				memoryChanged(current.MemoryBytes)
			case current.CPUs != last.CPUs:
				cpusChanged()
			}
			last = current
		}
	}
}

// prebuildTemplate builds the default template's prebuilt shapes
// (PREBUILD_SHAPES) at startup, and again each time grew fires. A shape the
// VMs' container has no room for (Builder.Prebuild) is skipped and tried
// again on the next growth: a remote execution worker without floor slots
// starts at 1 GiB and builds its shapes once the server grows it for warm
// slots, rather than in the first action that needs one. Shapes already
// built are skipped without a build.
func prebuildTemplate(ctx context.Context, logger *slog.Logger, builder *template.Builder, shapes []template.Shape,
	grew <-chan struct{}, current func() (template.Template, error),
) {
	for {
		tmpl, err := current()
		if err != nil {
			logger.Warn("resolving the default template to prebuild", "error", err)
		}
		for _, shape := range shapes {
			if err != nil || ctx.Err() != nil {
				break
			}
			if _, buildErr := builder.Prebuild(ctx, tmpl, shape); buildErr != nil {
				logger.Error("prebuilding template shape", "shape", shape.String(), "error", buildErr)
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-grew:
		}
	}
}

// templateFollowInterval is how often a daemon without TEMPLATE_TAG checks
// its template's current file, and templateRetryAfter how long it waits
// before building a tag whose shapes failed to build again.
var (
	templateFollowInterval = 30 * time.Second
	templateRetryAfter     = 10 * time.Minute
)

// accountImageGrace is how long an account image stays on the node after
// nothing on it last used it.
const accountImageGrace = time.Hour

// followTemplate moves the daemon's default template to the tag the
// installer completed last. The prebuilt shapes are built first, so the
// first sandbox on the new tag does not wait for a template boot, and the
// switch happens only once they are ready; until then creates keep using the
// previous tag. A shape the VMs' container has no room to build
// (Builder.Prebuild) does not hold the switch back: the first create that
// needs it builds it. Sandboxes already created keep their own tag. Tags nothing
// uses any longer are removed after each switch, and report announces the
// new default to the server.
func followTemplate(ctx context.Context, logger *slog.Logger, store *template.Store, builder *template.Builder, manager *sandbox.Manager,
	name string, prebuild []template.Shape, pruned bool, prune func(current string), report func(),
) {
	var failedTag string
	var failedAt time.Time
	ticker := time.NewTicker(templateFollowInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
		tag, err := store.CurrentTag(name)
		if err != nil {
			logger.Warn("reading the current template tag", "template", name, "error", err)
			continue
		}
		if tag == "" {
			continue
		}
		if tag == manager.DefaultTemplateTag() {
			// The daemon started before the installer first named its tag.
			if !pruned {
				prune(tag)
				pruned = true
			}
			continue
		}
		if tag == failedTag && time.Since(failedAt) < templateRetryAfter {
			continue
		}
		tmpl, err := store.Get(name, tag)
		if err == nil {
			for _, shape := range prebuild {
				// A shape the container has no room for is left to its
				// first create on the new tag.
				if _, err = builder.Prebuild(ctx, tmpl, shape); err != nil {
					break
				}
			}
		}
		if err != nil {
			if ctx.Err() == nil {
				logger.Error("preparing the current template tag; creates keep the previous one", "template", name, "tag", tag, "error", err)
				failedTag, failedAt = tag, time.Now()
			}
			continue
		}
		previous := manager.DefaultTemplateTag()
		manager.SetDefaultTemplateTag(tag)
		logger.Info("default template tag changed", "template", name, "from", previous, "to", tag)
		prune(tag)
		pruned = true
		report()
	}
}

// throttle returns fn run at most once per interval; calls in between are
// dropped.
func throttle(interval time.Duration, fn func()) func() {
	var mu sync.Mutex
	var last time.Time
	return func() {
		mu.Lock()
		if time.Since(last) < interval {
			mu.Unlock()
			return
		}
		last = time.Now()
		mu.Unlock()
		fn()
	}
}
