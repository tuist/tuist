package linux

import (
	"context"
	"fmt"
	"regexp"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/capiconditions"
	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/tools/clientcmd"
	"k8s.io/client-go/tools/record"
	clusterv1 "sigs.k8s.io/cluster-api/api/core/v1beta1"
	"sigs.k8s.io/cluster-api/util/annotations"
	"sigs.k8s.io/cluster-api/util/patch"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/controller"
	"sigs.k8s.io/controller-runtime/pkg/controller/controllerutil"
	"sigs.k8s.io/controller-runtime/pkg/handler"
	"sigs.k8s.io/controller-runtime/pkg/log"
	"sigs.k8s.io/controller-runtime/pkg/reconcile"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/controllers/shared"
	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/credentials"
	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/racknode"
	bootstrap "github.com/tuist/tuist/infra/macos-host-bootstrap"
)

const (
	RackLinuxMachineFinalizer = "racklinux.cluster.x-k8s.io/finalizer"

	// HostConvergedCondition reports whether the host's last converge
	// succeeded.
	HostConvergedCondition clusterv1.ConditionType = "HostConverged"

	// RackTailnetReadyCondition reports whether the claimed host is reachable
	// on the tailnet.
	RackTailnetReadyCondition clusterv1.ConditionType = "TailnetReady"

	defaultRackConvergeInterval = time.Hour
	rackNotReadyConvergeAfter   = 5 * time.Minute
	rackConvergeTimeout         = 15 * time.Minute
	rackLeaveTimeout            = time.Minute
	// A node agent that reported within rackAgentStale is live; a live one is
	// given rackAgentGrace to apply a new configuration before SSH does.
	rackAgentStale = 15 * time.Minute
	rackAgentGrace = 3 * time.Minute
)

var controlPlaneVersionPattern = regexp.MustCompile(`^v(\d+)\.(\d+)\.(\d+)`)

// RunRackScript runs a script as root on a rack host over SSH.
type RunRackScript func(ctx context.Context, user, host string, privateKey []byte, script string, timeout time.Duration, hk *bootstrap.HostKeyState) (string, error)

func runRackScriptOverSSH(ctx context.Context, user, host string, privateKey []byte, script string, timeout time.Duration, hk *bootstrap.HostKeyState) (string, error) {
	return runOverSSH(ctx, dialRackSSH, user, host, privateKey, "sudo -n bash -s", script, timeout, hk)
}

// RackLinuxMachineReconciler makes the RackLinuxHost a machine is named after
// a node. It renders the node configuration into the machine's status, where
// the host's node agent keeps it applied, and applies it itself over the
// tailnet (rack-node apply over SSH) to join the host, with a one-hour
// bootstrap token so the kubelet gets its own system:node certificate, while
// its Node is not Ready, and when no live agent applied a new configuration.
type RackLinuxMachineReconciler struct {
	client.Client
	APIReader          client.Reader
	Scheme             *runtime.Scheme
	Recorder           record.EventRecorder
	CredentialsManager *credentials.Manager

	// FleetName names the <fleet>-ssh Secret whose key the installs authorize.
	FleetName string

	// APIServerURL is what the kubelet bootstraps against; empty takes the
	// server from kube-public/cluster-info.
	APIServerURL string

	// KubernetesMinor is the minor the kubelet configuration is rendered for;
	// a control plane on another minor holds converges of kubelets on a third
	// minor (see convergeOptions).
	KubernetesMinor string

	// ControlPlaneVersion returns the API server's gitVersion.
	ControlPlaneVersion func(ctx context.Context) (string, error)

	// TailscaleVersion is the Tailscale release every rack node runs; empty
	// leaves each node on the one its install put there. A machine annotated
	// TailscaleVersionAnnotation runs that release instead, when it is the
	// fleet's or one of AllowedTailscaleVersions.
	TailscaleVersion string

	// AllowedTailscaleVersions are the releases a TailscaleVersionAnnotation
	// may pin besides the fleet's. The write tier can set the annotation, and
	// the node agent installs a pin with --allow-downgrades, so an open pin
	// would let it roll a node back to any release Tailscale ever published.
	AllowedTailscaleVersions []string

	EgressNamespace  string
	EgressProxyGroup string
	// EgressProxyTags are the tags the Tailscale operator gives a proxy of its
	// own, such as a host's kubelet proxy.
	EgressProxyTags string

	// AMTProducts are the hardware models, by SMBIOS vendor and product, whose
	// boot NIC is shared with Intel AMT (--rack-linux-amt-products).
	AMTProducts []string

	// EdgeNetdevBudgetSites are the sites whose edges run the doubled softirq
	// budget (--rack-edge-netdev-budget-site, rackEdgeFiles).
	EdgeNetdevBudgetSites []string

	// StoreRingSites are the sites whose storage nodes run their N225P rings
	// at the maximum (--rack-store-ring-site, rackNodeConfig).
	StoreRingSites []string

	ConvergeInterval time.Duration

	// NodeBinary is the rack-node binary (linux/amd64) a converge runs on the
	// host.
	NodeBinary []byte

	// ApplyNode and RunScript are overridden in tests.
	ApplyNode ApplyRackNode
	RunScript RunRackScript
}

// +kubebuilder:rbac:groups=infrastructure.cluster.x-k8s.io,resources=racklinuxmachines,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups=infrastructure.cluster.x-k8s.io,resources=racklinuxmachines/status,verbs=get;update;patch
// +kubebuilder:rbac:groups=infrastructure.cluster.x-k8s.io,resources=racklinuxmachines/finalizers,verbs=update
// +kubebuilder:rbac:groups=cluster.x-k8s.io,resources=machines/status,verbs=get;update;patch

func (r *RackLinuxMachineReconciler) Reconcile(ctx context.Context, req ctrl.Request) (result ctrl.Result, err error) {
	machine := &infrav1.RackLinuxMachine{}
	if getErr := r.Get(ctx, req.NamespacedName, machine); getErr != nil {
		if apierrors.IsNotFound(getErr) {
			return ctrl.Result{}, nil
		}
		return ctrl.Result{}, getErr
	}

	patchHelper, helperErr := patch.NewHelper(machine, r.Client)
	if helperErr != nil {
		return ctrl.Result{}, helperErr
	}
	defer func() {
		if patchErr := patchHelper.Patch(ctx, machine, patch.Clusterv1ConditionsFieldPath{"status", "conditions"}); patchErr != nil && err == nil {
			err = patchErr
		}
	}()

	if !machine.DeletionTimestamp.IsZero() {
		return r.reconcileDelete(ctx, machine)
	}

	ownerMachine, ownerErr := shared.OwnerMachine(ctx, r.Client, machine.ObjectMeta)
	if ownerErr != nil {
		return ctrl.Result{}, fmt.Errorf("get owner Machine: %w", ownerErr)
	}
	if ownerMachine != nil && ownerMachine.Spec.ClusterName != "" {
		cluster := &clusterv1.Cluster{}
		if err := r.Get(ctx, types.NamespacedName{Namespace: machine.Namespace, Name: ownerMachine.Spec.ClusterName}, cluster); err != nil {
			if apierrors.IsNotFound(err) {
				return ctrl.Result{RequeueAfter: 30 * time.Second}, nil
			}
			return ctrl.Result{}, err
		}
		if cluster.Spec.Paused {
			return ctrl.Result{}, nil
		}
	}
	if annotations.HasPaused(machine) {
		return ctrl.Result{}, nil
	}

	if !controllerutil.ContainsFinalizer(machine, RackLinuxMachineFinalizer) {
		controllerutil.AddFinalizer(machine, RackLinuxMachineFinalizer)
	}
	return r.reconcileNormal(ctx, machine)
}

func (r *RackLinuxMachineReconciler) reconcileNormal(ctx context.Context, machine *infrav1.RackLinuxMachine) (ctrl.Result, error) {
	host, result, err := r.hostOf(ctx, machine)
	if host == nil || err != nil {
		return result, err
	}
	nodeName := host.Spec.Hostname

	tn := host.Status.Tailnet
	if tn == nil || tn.Address == "" {
		machine.Status.Phase = "WaitingForTailnet"
		conditions.MarkFalse(machine, RackTailnetReadyCondition, "HostNotOnTailnet", clusterv1.ConditionSeverityInfo,
			"%s is not on the tailnet; it installs itself when it boots its install stick or netboots", nodeName)
		return ctrl.Result{RequeueAfter: time.Minute}, nil
	}
	machine.Status.Addresses = []clusterv1.MachineAddress{
		{Type: clusterv1.MachineInternalIP, Address: tn.Address},
		{Type: clusterv1.MachineHostName, Address: nodeName},
	}

	node := &corev1.Node{}
	if err := r.Get(ctx, types.NamespacedName{Name: nodeName}, node); err != nil {
		if !apierrors.IsNotFound(err) {
			return ctrl.Result{}, err
		}
		node = nil
	}
	defer r.observeNode(machine, node)

	if !tn.Connected {
		conditions.MarkFalse(machine, RackTailnetReadyCondition, "HostDisconnected", clusterv1.ConditionSeverityWarning,
			"%s is not connected to the tailnet", describeTailnet(host))
		return ctrl.Result{RequeueAfter: time.Minute}, nil
	}
	conditions.MarkTrue(machine, RackTailnetReadyCondition)

	if err := r.egress().ensure(ctx, r.Client, host); err != nil {
		return ctrl.Result{}, fmt.Errorf("reconcile egress Service for %s: %w", nodeName, err)
	}
	if err := r.reconcileNodeAddresses(ctx, host, node, clusterAddressApplied(machine)); err != nil {
		return ctrl.Result{}, err
	}

	opts, holdReason, err := r.convergeOptions(ctx, host, node)
	if err != nil {
		return ctrl.Result{}, err
	}
	if holdReason != "" {
		conditions.MarkFalse(machine, HostConvergedCondition, "ConvergeHeld", clusterv1.ConditionSeverityWarning, "%s", holdReason)
		return ctrl.Result{RequeueAfter: 5 * time.Minute}, nil
	}

	opts.TailscaleVersion = r.tailscaleVersion(machine)
	cfg := rackNodeConfig(opts)
	if host.Spec.Role == "edge" && machine.Status.NodeConfig != nil && machine.Status.NodeConfig.Hash != cfg.Hash {
		reason, err := r.siteEdgeRollingOut(ctx, machine, host)
		if err != nil {
			return ctrl.Result{}, err
		}
		if reason != "" {
			conditions.MarkFalse(machine, HostConvergedCondition, "WaitingForSiteEdge", clusterv1.ConditionSeverityInfo,
				"a new configuration waits for the site's other edge: %s", reason)
			return ctrl.Result{RequeueAfter: 30 * time.Second}, nil
		}
	}
	if machine.Status.NodeConfig == nil || machine.Status.NodeConfig.Hash != cfg.Hash {
		published := metav1.Now()
		machine.Status.NodeConfig, machine.Status.NodeConfigTime = &cfg, &published
	}
	renamed := machine.Status.NodeName != "" && machine.Status.NodeName != nodeName
	due, wait := r.convergeDue(machine, host, node, cfg.Hash)
	if !due && !renamed {
		return ctrl.Result{RequeueAfter: wait}, nil
	}
	if renamed {
		if err := r.retireRenamedNode(ctx, machine, host); err != nil {
			return ctrl.Result{}, err
		}
		opts.Rejoin = true
	}
	if err := r.converge(ctx, machine, host, node, opts, cfg); err != nil {
		machine.Status.ConvergeFailures++
		conditions.MarkFalse(machine, HostConvergedCondition, "ConvergeFailed", clusterv1.ConditionSeverityWarning, "%v", err)
		r.Recorder.Eventf(machine, corev1.EventTypeWarning, "ConvergeFailed", "%s: %v", nodeName, err)
		return ctrl.Result{RequeueAfter: convergeBackoff(machine.Status.ConvergeFailures)}, nil
	}
	machine.Status.NodeName = nodeName
	return ctrl.Result{RequeueAfter: 20 * time.Second}, nil
}

// retireRenamedNode deletes the Node the host joined under before its hostname
// changed, when it is still this machine's, so the host joins again under the
// new name, and has the owning Machine forget it: CAPI records a Machine's
// Node once, and drains and deletes that one when the Machine goes, so it
// would otherwise never drain the Node the host joins as next.
func (r *RackLinuxMachineReconciler) retireRenamedNode(ctx context.Context, machine *infrav1.RackLinuxMachine, host *infrav1.RackLinuxHost) error {
	name := machine.Status.NodeName
	old := &corev1.Node{}
	err := r.Get(ctx, types.NamespacedName{Name: name}, old)
	switch {
	case apierrors.IsNotFound(err):
	case err != nil:
		return err
	case old.Spec.ProviderID != "" && old.Spec.ProviderID != rackLinuxProviderID(host):
		return nil
	default:
		if err := r.Delete(ctx, old); err != nil && !apierrors.IsNotFound(err) {
			return fmt.Errorf("delete Node %s, which %s joined under before its rename: %w", name, host.Spec.Hostname, err)
		}
		r.Recorder.Eventf(machine, corev1.EventTypeNormal, "RenamedNodeDeleted",
			"Deleted Node %s: the host is now %s and joins again under that name", name, host.Spec.Hostname)
	}

	owner, err := shared.OwnerMachine(ctx, r.Client, machine.ObjectMeta)
	if err != nil || owner == nil || owner.Status.NodeRef == nil || owner.Status.NodeRef.Name != name {
		return err
	}
	orig := owner.DeepCopy()
	owner.Status.NodeRef = nil
	if err := r.Status().Patch(ctx, owner, client.MergeFrom(orig)); err != nil {
		return fmt.Errorf("have Machine %s forget Node %s, which %s joined under before its rename: %w", owner.Name, name, host.Spec.Hostname, err)
	}
	return nil
}

// observeNode derives readiness from the Node the host registered.
func (r *RackLinuxMachineReconciler) observeNode(machine *infrav1.RackLinuxMachine, node *corev1.Node) {
	switch {
	case node == nil:
		machine.Status.Ready = false
		conditions.MarkFalse(machine, NodeReadyCondition, "NodeNotRegistered", clusterv1.ConditionSeverityInfo, "no Node registered yet")
		if machine.Status.Phase != "WaitingForTailnet" {
			machine.Status.Phase = "Joining"
		}
	case nodeReady(node):
		machine.Status.Ready = true
		machine.Status.Phase = "Ready"
		conditions.MarkTrue(machine, NodeReadyCondition)
	default:
		machine.Status.Ready = false
		machine.Status.Phase = "NotReady"
		conditions.MarkFalse(machine, NodeReadyCondition, "NodeNotReady", clusterv1.ConditionSeverityWarning, "Node %s is not Ready", node.Name)
	}
}

// convergeDue reports whether to converge over SSH now and, when not, how long
// until the next check. A host whose node agent keeps the configuration
// applied is left to it: SSH joins a host, reaches one whose Node is not
// Ready, and applies what a live agent has not applied a few minutes after it
// was published.
func (r *RackLinuxMachineReconciler) convergeDue(machine *infrav1.RackLinuxMachine, host *infrav1.RackLinuxHost, node *corev1.Node, desired string) (bool, time.Duration) {
	now := time.Now()
	if machine.Status.TailnetDeviceID != host.Status.Tailnet.DeviceID {
		return true, 0
	}
	if machine.Status.ConvergeFailures > 0 && machine.Status.LastConvergeAttemptTime != nil {
		backoff := convergeBackoff(machine.Status.ConvergeFailures)
		if elapsed := now.Sub(machine.Status.LastConvergeAttemptTime.Time); elapsed < backoff {
			return false, backoff - elapsed
		}
		return true, 0
	}
	if machine.Status.LastConvergeTime == nil {
		return true, 0
	}
	since := now.Sub(machine.Status.LastConvergeTime.Time)
	if node == nil || !nodeReady(node) {
		if since >= rackNotReadyConvergeAfter {
			return true, 0
		}
		return false, rackNotReadyConvergeAfter - since
	}
	agent := machine.Status.Agent
	live := agent != nil && agent.Error == "" && agent.AppliedAt != nil && now.Sub(agent.AppliedAt.Time) < rackAgentStale
	if live && agent.AppliedHash == desired {
		return false, rackAgentStale
	}
	if machine.Status.HostConfigHash != desired {
		if live && machine.Status.NodeConfigTime != nil {
			if wait := machine.Status.NodeConfigTime.Add(rackAgentGrace).Sub(now); wait > 0 {
				return false, wait
			}
		}
		return true, 0
	}
	interval := r.ConvergeInterval
	if interval <= 0 {
		interval = defaultRackConvergeInterval
	}
	if since >= interval {
		return true, 0
	}
	return false, interval - since
}

// TailscaleVersionAnnotation pins one rack node's Tailscale over the fleet's
// (--rack-linux-tailscale-version). It is how a new release reaches one node
// before the rest, and how one node is rolled back.
const TailscaleVersionAnnotation = "tuist.dev/tailscale-version"

var tailscaleVersionPattern = regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+$`)

// ValidTailscaleVersion reports whether v is a Tailscale release, such as
// 1.106.4, the only form a node configuration accepts.
func ValidTailscaleVersion(v string) bool { return tailscaleVersionPattern.MatchString(v) }

// tailscaleVersion is the Tailscale release a machine's node runs: its
// annotation's, else the fleet's. A pin that is not a version is ignored with
// a warning, since the API refuses a configuration that carries one, and so is
// one the fleet does not allow.
func (r *RackLinuxMachineReconciler) tailscaleVersion(machine *infrav1.RackLinuxMachine) string {
	pinned := machine.Annotations[TailscaleVersionAnnotation]
	if pinned == "" {
		return r.TailscaleVersion
	}
	if !ValidTailscaleVersion(pinned) {
		r.Recorder.Eventf(machine, corev1.EventTypeWarning, "TailscaleVersionInvalid",
			"%s=%q is not a Tailscale version; the node stays on the fleet's", TailscaleVersionAnnotation, pinned)
		return r.TailscaleVersion
	}
	if pinned != r.TailscaleVersion && !slices.Contains(r.AllowedTailscaleVersions, pinned) {
		r.Recorder.Eventf(machine, corev1.EventTypeWarning, "TailscaleVersionNotAllowed",
			"%s=%q is not in rackLinuxFleet.tailscale.allowedVersions; the node stays on the fleet's", TailscaleVersionAnnotation, pinned)
		return r.TailscaleVersion
	}
	return pinned
}

func convergeBackoff(failures int32) time.Duration {
	backoff := time.Minute
	for i := int32(1); i < failures && backoff < 30*time.Minute; i++ {
		backoff *= 2
	}
	if backoff > 30*time.Minute {
		backoff = 30 * time.Minute
	}
	return backoff
}

// convergeOptions renders the desired configuration. A non-empty reason means
// converging has to wait for the cluster rather than the host.
func (r *RackLinuxMachineReconciler) convergeOptions(ctx context.Context, host *infrav1.RackLinuxHost, node *corev1.Node) (rackConvergeOptions, string, error) {
	cpVersion, err := r.ControlPlaneVersion(ctx)
	if err != nil {
		return rackConvergeOptions{}, "", fmt.Errorf("read the control plane version: %w", err)
	}
	kubeletVersion, minor, ok := parseControlPlaneVersion(cpVersion)
	if !ok {
		return rackConvergeOptions{}, fmt.Sprintf("cannot parse the control plane version %q", cpVersion), nil
	}
	// Only a running kubelet waits for the operator's minor: moving it to the
	// control plane's is an upgrade. A host with no Node yet joins at the
	// control plane's version, like the cluster's other fresh joins. A kubelet
	// already on the operator's minor stays at its own version and keeps
	// converging the rest of its configuration (within the kubelet's version
	// skew); only one on a third minor holds.
	if minor != r.KubernetesMinor && node != nil {
		switch nodeKubelet, nodeMinor, _ := parseControlPlaneVersion(node.Status.NodeInfo.KubeletVersion); nodeMinor {
		case minor:
		case r.KubernetesMinor:
			kubeletVersion, minor = nodeKubelet, nodeMinor
		default:
			return rackConvergeOptions{}, fmt.Sprintf("the control plane runs %s, and this operator renders kubelet configuration for %s; roll the operator for %s first",
				cpVersion, r.KubernetesMinor, minor), nil
		}
	}
	clusterDNS := discoverClusterDNS(ctx, r.APIReader)
	if clusterDNS == "" {
		return rackConvergeOptions{}, "waiting for the kube-dns Service to resolve", nil
	}
	server, ca, err := readClusterInfo(ctx, r.APIReader)
	if err != nil {
		return rackConvergeOptions{}, "", err
	}
	if r.APIServerURL != "" {
		server = r.APIServerURL
	}
	nodeIP := host.Status.Tailnet.Address
	if host.Spec.ClusterNetwork != nil {
		nodeIP = host.Spec.ClusterNetwork.PublicAddress
	}
	var forwards []infrav1.RackLinuxHostClusterNetwork
	if host.Spec.Role == "edge" {
		if forwards, err = r.siteClusterNetwork(ctx, host); err != nil {
			return rackConvergeOptions{}, "", err
		}
	}
	// An edge whose install gave it the WAN keeps it while no other edge of
	// its site serves, its only way to the cluster until its rack-edge pod
	// runs. An edge installed through another never takes it.
	var firstEdgeWAN *infrav1.RackLinuxHostEdgeWAN
	if host.Spec.Role == "edge" && host.Spec.Edge != nil && host.Spec.Edge.WAN != nil && host.Status.WANInInstall {
		edges, err := servingEdges(ctx, r.Client, host)
		if err != nil {
			return rackConvergeOptions{}, "", err
		}
		if len(edges) == 0 {
			firstEdgeWAN = host.Spec.Edge.WAN
		}
	}
	managementMAC := ""
	if sharesBootNICWithAMT(host, r.AMTProducts) {
		managementMAC = host.Status.BootMAC
	}
	return rackConvergeOptions{
		NodeName:       host.Spec.Hostname,
		Role:           host.Spec.Role,
		Edge:           host.Spec.Edge,
		FirstEdgeWAN:   firstEdgeWAN,
		NetdevBudget:   slices.Contains(r.EdgeNetdevBudgetSites, host.Spec.Location.Site),
		StoreRings:     slices.Contains(r.StoreRingSites, host.Spec.Location.Site),
		NodeIP:         nodeIP,
		ClusterNetwork: host.Spec.ClusterNetwork,
		Forwards:       forwards,
		ProviderID:     rackLinuxProviderID(host),
		KubeletVersion: kubeletVersion,
		K8sMinor:       minor,
		ClusterCAPEM:   ca,
		ClusterDNS:     clusterDNS,
		NodeLabels:     host.Spec.Node.Labels,
		NodeTaints:     host.Spec.Node.Taints,
		ManagementMAC:  managementMAC,
		APIServerURL:   server,
		KubernetesAPI:  server,
		// Best effort, like the cluster DNS: without it the node keeps no
		// translation for the kubernetes Service, and only in-cluster clients
		// on the node lose the API.
		KubernetesServiceIP: discoverKubernetesService(ctx, r.APIReader),
	}, "", nil
}

// rackEdgeRolloutSettle is how long an edge runs a new configuration before
// the other edge of its site may take one.
const rackEdgeRolloutSettle = time.Minute

// siteEdgeRollingOut says why another edge of host's site is still taking a
// new configuration, or is empty when none is. Applying a changed
// configuration restarts networkd, resolved, containerd and the kubelet on an
// edge, so a site's edges take one in turn: an edge publishes a new
// configuration only once every other edge of its site has applied its own
// without an error, a minute ago or more, and its Node is Ready. An edge
// whose change broke it so holds the other on the configuration it has. The
// edge's first configuration is never held, and it reads the others past the
// cache, so the edge that published a moment ago is seen; machines reconcile
// one at a time, so two edges never publish together.
func (r *RackLinuxMachineReconciler) siteEdgeRollingOut(ctx context.Context, machine *infrav1.RackLinuxMachine, host *infrav1.RackLinuxHost) (string, error) {
	hosts := &infrav1.RackLinuxHostList{}
	if err := r.APIReader.List(ctx, hosts, client.InNamespace(host.Namespace)); err != nil {
		return "", err
	}
	edges := map[string]*infrav1.RackLinuxHost{}
	for i := range hosts.Items {
		h := &hosts.Items[i]
		if h.Name != host.Name && h.Spec.Role == "edge" && h.Spec.Location.Site == host.Spec.Location.Site {
			edges[h.Name] = h
		}
	}
	machines := &infrav1.RackLinuxMachineList{}
	if err := r.APIReader.List(ctx, machines, client.InNamespace(machine.Namespace)); err != nil {
		return "", err
	}
	now := time.Now()
	for i := range machines.Items {
		m := &machines.Items[i]
		edge := edges[m.Spec.Host]
		if edge == nil || m.Name == machine.Name || m.Status.NodeConfig == nil {
			continue
		}
		name := edge.Spec.Hostname
		applied, at := m.Status.HostConfigHash, m.Status.LastConvergeTime
		if a := m.Status.Agent; a != nil && a.AppliedHash != "" {
			if a.Error != "" {
				return fmt.Sprintf("%s's node agent failed its last apply: %s", name, a.Error), nil
			}
			applied, at = a.AppliedHash, a.AppliedAt
		}
		if applied != m.Status.NodeConfig.Hash {
			return fmt.Sprintf("%s has not applied its new configuration yet", name), nil
		}
		if at == nil || now.Sub(at.Time) < rackEdgeRolloutSettle {
			return fmt.Sprintf("%s applied its configuration less than %s ago", name, rackEdgeRolloutSettle), nil
		}
		node := &corev1.Node{}
		if err := r.APIReader.Get(ctx, types.NamespacedName{Name: name}, node); err != nil {
			if apierrors.IsNotFound(err) {
				return fmt.Sprintf("%s has no Node", name), nil
			}
			return "", err
		}
		if !nodeReady(node) {
			return fmt.Sprintf("%s's Node is not Ready", name), nil
		}
	}
	return "", nil
}

// discoverKubernetesService is the kubernetes Service's ClusterIP, or empty
// when it cannot be read.
func discoverKubernetesService(ctx context.Context, reader client.Reader) string {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	svc := &corev1.Service{}
	if err := reader.Get(ctx, types.NamespacedName{Namespace: "default", Name: "kubernetes"}, svc); err != nil {
		log.FromContext(ctx).Info("could not read the kubernetes Service; rack nodes keep no translation for it", "err", err.Error())
		return ""
	}
	return svc.Spec.ClusterIP
}

func parseControlPlaneVersion(v string) (kubelet, minor string, ok bool) {
	m := controlPlaneVersionPattern.FindStringSubmatch(v)
	if m == nil {
		return "", "", false
	}
	return fmt.Sprintf("%s.%s.%s", m[1], m[2], m[3]), fmt.Sprintf("v%s.%s", m[1], m[2]), true
}

// readClusterInfo returns the API server and CA that kubeadm discovery
// publishes in kube-public/cluster-info.
func readClusterInfo(ctx context.Context, reader client.Reader) (string, []byte, error) {
	cm := &corev1.ConfigMap{}
	if err := reader.Get(ctx, types.NamespacedName{Namespace: "kube-public", Name: "cluster-info"}, cm); err != nil {
		return "", nil, fmt.Errorf("read kube-public/cluster-info: %w", err)
	}
	cfg, err := clientcmd.Load([]byte(cm.Data["kubeconfig"]))
	if err != nil {
		return "", nil, fmt.Errorf("parse kube-public/cluster-info: %w", err)
	}
	for _, c := range cfg.Clusters {
		if len(c.CertificateAuthorityData) > 0 {
			return c.Server, c.CertificateAuthorityData, nil
		}
	}
	return "", nil, fmt.Errorf("kube-public/cluster-info carries no cluster CA")
}

// converge applies the node configuration on the host over SSH (rack-node
// apply), minting a bootstrap token and applying it again when the kubelet has
// no identity.
func (r *RackLinuxMachineReconciler) converge(
	ctx context.Context,
	machine *infrav1.RackLinuxMachine,
	host *infrav1.RackLinuxHost,
	node *corev1.Node,
	opts rackConvergeOptions,
	cfg infrav1.RackNodeConfig,
) error {
	logger := log.FromContext(ctx)
	now := metav1.Now()
	machine.Status.LastConvergeAttemptTime = &now
	machine.Status.Phase = "Converging"
	if previous := machine.Status.TailnetDeviceID; previous != host.Status.Tailnet.DeviceID {
		machine.Status.TailnetDeviceID = host.Status.Tailnet.DeviceID
		machine.Status.ConvergeFailures = 0
		if previous != "" {
			r.Recorder.Eventf(machine, corev1.EventTypeNormal, "HostReinstalled",
				"%s is on tailnet device %s, not %s: it was reinstalled, so its SSH host key is pinned afresh",
				host.Spec.Hostname, host.Status.Tailnet.DeviceID, previous)
			if err := r.CredentialsManager.DeleteMachineBootstrap(ctx, rackLinuxPinKey(host.Name, previous)); err != nil {
				logger.Error(err, "delete the previous install's host key pin", "host", host.Name)
			}
		}
	}

	if err := r.checkCiliumExcludesRackNodes(ctx); err != nil {
		return err
	}

	key, err := r.CredentialsManager.ReadFleetSSHKey(ctx, r.FleetName)
	if err != nil {
		return err
	}
	pinKey, known, err := rackHostKnownKey(ctx, r.CredentialsManager, host)
	if err != nil {
		return err
	}
	hk := bootstrap.NewHostKeyState(known)
	defer func() {
		if observed := hk.Observed(); observed != "" && observed != known {
			if err := r.CredentialsManager.SetMachineHostFingerprint(ctx, pinKey, observed); err != nil {
				logger.Error(err, "persist the host key pin; will retry", "host", host.Name)
			}
		}
	}()

	user := firstNonEmpty(host.Spec.SSHUser, "tuist")
	target := r.egress().dialTarget(host)
	apply := r.ApplyNode
	if apply == nil {
		apply = applyRackNodeOverSSH(r.NodeBinary)
	}

	req := racknode.Request{Config: cfg, Rejoin: opts.Rejoin}
	res, err := apply(ctx, user, target, key, hk, req)
	if err != nil {
		return err
	}
	switch {
	case res.ForeignJoin:
		return fmt.Errorf("%s was joined by kubeadm; reinstall it from a stick written by rack:write-install-usb", host.Spec.Hostname)
	case res.NeedsBootstrap:
		if node != nil {
			if node.Spec.ProviderID != "" && node.Spec.ProviderID != opts.ProviderID {
				return fmt.Errorf("node %s belongs to %s, not %s; refusing to replace it", node.Name, node.Spec.ProviderID, opts.ProviderID)
			}
			if err := r.Delete(ctx, node); err != nil && !apierrors.IsNotFound(err) {
				return fmt.Errorf("delete the stale Node %s: %w", node.Name, err)
			}
			r.Recorder.Eventf(machine, corev1.EventTypeNormal, "StaleNodeDeleted",
				"Deleted Node %s: its kubelet has no identity, so it registers afresh", node.Name)
		}
		secretName, token, err := r.CredentialsManager.MintNodeBootstrapToken(ctx, host.Spec.Hostname)
		if err != nil {
			return err
		}
		defer func() {
			if err := r.CredentialsManager.DeleteBootstrapToken(ctx, secretName); err != nil {
				logger.Error(err, "delete the bootstrap token; it expires within the hour", "token", secretName)
			}
		}()
		req.Bootstrap = rackBootstrapKubeconfig(opts.APIServerURL, opts.ClusterCAPEM, token)
		if res, err = apply(ctx, user, target, key, hk, req); err != nil {
			return err
		}
		if res.Applied != cfg.Hash {
			return fmt.Errorf("%s did not join: the node configuration was not applied", host.Spec.Hostname)
		}
		r.Recorder.Eventf(machine, corev1.EventTypeNormal, "Joined", "%s joined the cluster as Node %s", host.Spec.Hostname, opts.NodeName)
	}

	summary := fmt.Sprintf("changed=%s restarted=%s", listOrNone(res.Changed), listOrNone(res.Restarted))
	if len(res.Changed) > 0 || len(res.Restarted) > 0 {
		r.Recorder.Eventf(machine, corev1.EventTypeNormal, "Converged", "%s: %s", host.Spec.Hostname, summary)
	}
	logger.Info("converged rack host", "host", host.Name, "summary", summary)

	machine.Status.HostConfigHash = cfg.Hash
	machine.Status.LastConvergeTime = &now
	machine.Status.ConvergeFailures = 0
	conditions.MarkTrue(machine, HostConvergedCondition)
	return nil
}

func listOrNone(items []string) string {
	if len(items) == 0 {
		return "none"
	}
	return strings.Join(items, ",")
}

// checkCiliumExcludesRackNodes refuses to converge while the cluster's Cilium
// agent would schedule onto a rack node. Every term of its node affinity has
// to exclude the label, since the terms are alternatives.
func (r *RackLinuxMachineReconciler) checkCiliumExcludesRackNodes(ctx context.Context) error {
	ds := &appsv1.DaemonSet{}
	if err := r.APIReader.Get(ctx, types.NamespacedName{Namespace: "kube-system", Name: "cilium"}, ds); err != nil {
		if apierrors.IsNotFound(err) {
			return nil
		}
		return fmt.Errorf("read the Cilium DaemonSet: %w", err)
	}
	var terms []corev1.NodeSelectorTerm
	if a := ds.Spec.Template.Spec.Affinity; a != nil && a.NodeAffinity != nil && a.NodeAffinity.RequiredDuringSchedulingIgnoredDuringExecution != nil {
		terms = a.NodeAffinity.RequiredDuringSchedulingIgnoredDuringExecution.NodeSelectorTerms
	}
	excludes := len(terms) > 0
	for _, term := range terms {
		termExcludes := false
		for _, expr := range term.MatchExpressions {
			if expr.Key == ciliumNoScheduleLabel && expr.Operator == corev1.NodeSelectorOpNotIn && containsString(expr.Values, "true") {
				termExcludes = true
			}
		}
		excludes = excludes && termExcludes
	}
	if !excludes {
		return fmt.Errorf("the Cilium agent would schedule onto rack nodes: kube-system/cilium does not exclude %s=true (infra/k8s/mgmt/bootstrap/cilium-values.yaml)", ciliumNoScheduleLabel)
	}
	return nil
}

func containsString(values []string, want string) bool {
	for _, v := range values {
		if v == want {
			return true
		}
	}
	return false
}

// hostOf reads the RackLinuxHost the machine is and sets the machine's
// providerID from it.
func (r *RackLinuxMachineReconciler) hostOf(ctx context.Context, machine *infrav1.RackLinuxMachine) (*infrav1.RackLinuxHost, ctrl.Result, error) {
	host, err := r.getHost(ctx, machine)
	switch {
	case apierrors.IsNotFound(err):
		machine.Status.Phase = "NoHost"
		conditions.MarkFalse(machine, shared.ProvisionedCondition, "NoHost", clusterv1.ConditionSeverityWarning,
			"no RackLinuxHost %q", machine.Spec.Host)
		return nil, ctrl.Result{RequeueAfter: time.Minute}, nil
	case err != nil:
		return nil, ctrl.Result{}, err
	}
	providerID := rackLinuxProviderID(host)
	machine.Spec.ProviderID = &providerID
	conditions.MarkTrue(machine, shared.ProvisionedCondition)
	return host, ctrl.Result{}, nil
}

// getHost reads the host the machine names. One that names none, such as one
// a pool of the earlier model created, has no host to find.
func (r *RackLinuxMachineReconciler) getHost(ctx context.Context, machine *infrav1.RackLinuxMachine) (*infrav1.RackLinuxHost, error) {
	host := &infrav1.RackLinuxHost{}
	if machine.Spec.Host == "" {
		return host, apierrors.NewNotFound(infrav1.GroupVersion.WithResource("racklinuxhosts").GroupResource(), "")
	}
	return host, r.Get(ctx, types.NamespacedName{Namespace: machine.Namespace, Name: machine.Spec.Host}, host)
}

// reconcileDelete stops the host's kubelet and drops its identity (bounded,
// best effort), then deletes the Node, the egress Service and the host key
// pins. An unreachable host keeps its kubelet.
func (r *RackLinuxMachineReconciler) reconcileDelete(ctx context.Context, machine *infrav1.RackLinuxMachine) (ctrl.Result, error) {
	machine.Status.Phase = "Deleting"
	host, err := r.getHost(ctx, machine)
	switch {
	case err != nil && !apierrors.IsNotFound(err):
		return ctrl.Result{}, err
	case err == nil:
		r.leave(ctx, machine, host)
		for _, name := range []string{machine.Status.NodeName, host.Spec.Hostname} {
			if err := r.deleteNode(ctx, host, name); err != nil {
				return ctrl.Result{}, err
			}
		}
		if err := r.egress().remove(ctx, r.Client, host.Name); err != nil {
			return ctrl.Result{}, err
		}
		for _, device := range []string{machine.Status.TailnetDeviceID, tailnetDeviceID(host)} {
			if device == "" {
				continue
			}
			if err := r.CredentialsManager.DeleteMachineBootstrap(ctx, rackLinuxPinKey(host.Name, device)); err != nil {
				return ctrl.Result{}, err
			}
		}
		r.Recorder.Eventf(machine, corev1.EventTypeNormal, "Left", "%s left the cluster", host.Spec.Hostname)
	}
	controllerutil.RemoveFinalizer(machine, RackLinuxMachineFinalizer)
	return ctrl.Result{}, nil
}

const rackLeaveScript = `set -eu
systemctl disable --now kubelet >/dev/null 2>&1 || true
rm -rf /var/lib/kubelet/pki /var/lib/kubelet/kubeconfig /var/lib/kubelet/bootstrap-kubeconfig /var/lib/tuist/rack-converge.hash
`

func (r *RackLinuxMachineReconciler) leave(ctx context.Context, machine *infrav1.RackLinuxMachine, host *infrav1.RackLinuxHost) {
	if host.Status.Tailnet == nil || !host.Status.Tailnet.Connected {
		r.Recorder.Eventf(machine, corev1.EventTypeWarning, "LeaveSkipped",
			"%s is not on the tailnet, so its kubelet keeps running and re-registers its Node when it returns; reinstall it to retire it", host.Spec.Hostname)
		return
	}
	key, err := r.CredentialsManager.ReadFleetSSHKey(ctx, r.FleetName)
	var known string
	if err == nil {
		_, known, err = rackHostKnownKey(ctx, r.CredentialsManager, host)
	}
	if err == nil {
		run := r.RunScript
		if run == nil {
			run = runRackScriptOverSSH
		}
		_, err = run(ctx, firstNonEmpty(host.Spec.SSHUser, "tuist"), r.egress().dialTarget(host), key, rackLeaveScript, rackLeaveTimeout, bootstrap.NewHostKeyState(known))
	}
	if err != nil {
		r.Recorder.Eventf(machine, corev1.EventTypeWarning, "LeaveFailed",
			"Could not stop %s's kubelet, so it re-registers its Node: %v", host.Spec.Hostname, err)
	}
}

func (r *RackLinuxMachineReconciler) deleteNode(ctx context.Context, host *infrav1.RackLinuxHost, name string) error {
	if name == "" {
		return nil
	}
	node := &corev1.Node{}
	if err := r.Get(ctx, types.NamespacedName{Name: name}, node); err != nil {
		if apierrors.IsNotFound(err) {
			return nil
		}
		return err
	}
	if node.Spec.ProviderID != "" && node.Spec.ProviderID != rackLinuxProviderID(host) {
		return nil
	}
	if err := r.Delete(ctx, node); err != nil && !apierrors.IsNotFound(err) {
		return fmt.Errorf("delete Node %s: %w", node.Name, err)
	}
	return nil
}

func (r *RackLinuxMachineReconciler) egress() rackEgress {
	return rackEgress{Namespace: r.EgressNamespace, ProxyGroup: r.EgressProxyGroup, ProxyTags: r.EgressProxyTags}
}

func rackLinuxProviderID(host *infrav1.RackLinuxHost) string {
	return fmt.Sprintf("rack-linux://%s/%s", host.Spec.Location.Site, host.Name)
}

// rackLinuxPinKey keys the SSH host key pin by host and tailnet device, which
// is one per install: a reinstalled host is trusted on first use again.
func rackLinuxPinKey(hostName, deviceID string) string {
	return "rack-linux-" + hostName + "-" + strings.ToLower(deviceID)
}

func tailnetDeviceID(host *infrav1.RackLinuxHost) string {
	if host.Status.Tailnet == nil {
		return ""
	}
	return host.Status.Tailnet.DeviceID
}

func (r *RackLinuxMachineReconciler) SetupWithManager(mgr ctrl.Manager) error {
	return ctrl.NewControllerManagedBy(mgr).
		For(&infrav1.RackLinuxMachine{}).
		Watches(&clusterv1.Machine{}, handler.EnqueueRequestsFromMapFunc(rackLinuxMachineForCAPIMachine)).
		Watches(&infrav1.RackLinuxHost{}, handler.EnqueueRequestsFromMapFunc(r.machinesForHost)).
		Watches(&corev1.Pod{}, handler.EnqueueRequestsFromMapFunc(r.machineForKubeletProxy)).
		// One at a time: a site's edges take a new configuration in turn
		// (siteEdgeRollingOut), which two concurrent reconciles could both pass.
		WithOptions(controller.Options{MaxConcurrentReconciles: 1}).
		Complete(r)
}

func rackLinuxMachineForCAPIMachine(_ context.Context, o client.Object) []reconcile.Request {
	m, ok := o.(*clusterv1.Machine)
	if !ok || m.Spec.InfrastructureRef.Kind != "RackLinuxMachine" {
		return nil
	}
	return []reconcile.Request{{NamespacedName: types.NamespacedName{
		Namespace: m.Spec.InfrastructureRef.Namespace,
		Name:      m.Spec.InfrastructureRef.Name,
	}}}
}

// machinesForHost wakes a host's machine, which has the host's name, when the
// host changes, and its site's edges, which forward to the site's
// cluster-network hosts.
func (r *RackLinuxMachineReconciler) machinesForHost(ctx context.Context, o client.Object) []reconcile.Request {
	host, ok := o.(*infrav1.RackLinuxHost)
	if !ok {
		return nil
	}
	requests := []reconcile.Request{{NamespacedName: types.NamespacedName{Namespace: host.Namespace, Name: host.Name}}}
	list := &infrav1.RackLinuxHostList{}
	if err := r.List(ctx, list, client.InNamespace(host.Namespace)); err != nil {
		return requests
	}
	for i := range list.Items {
		h := &list.Items[i]
		if h.Name != host.Name && h.Spec.Role == "edge" && h.Spec.Location.Site == host.Spec.Location.Site {
			requests = append(requests, reconcile.Request{NamespacedName: types.NamespacedName{Namespace: h.Namespace, Name: h.Name}})
		}
	}
	return requests
}

// siteClusterNetwork is how the cluster reaches the cluster-network hosts of
// host's site, which the site's edges forward to, in a stable order.
func (r *RackLinuxMachineReconciler) siteClusterNetwork(ctx context.Context, host *infrav1.RackLinuxHost) ([]infrav1.RackLinuxHostClusterNetwork, error) {
	list := &infrav1.RackLinuxHostList{}
	if err := r.List(ctx, list, client.InNamespace(host.Namespace)); err != nil {
		return nil, fmt.Errorf("list the site's hosts: %w", err)
	}
	var forwards []infrav1.RackLinuxHostClusterNetwork
	for i := range list.Items {
		h := &list.Items[i]
		if h.Spec.Location.Site != host.Spec.Location.Site || h.Spec.ClusterNetwork == nil || !h.DeletionTimestamp.IsZero() {
			continue
		}
		forwards = append(forwards, *h.Spec.ClusterNetwork)
	}
	sort.Slice(forwards, func(i, j int) bool { return forwards[i].PublicAddress < forwards[j].PublicAddress })
	return forwards, nil
}
