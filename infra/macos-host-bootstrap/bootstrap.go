// Package bootstrap turns a freshly-provisioned macOS host into a
// tart-kubelet-ready cluster Node.
//
// Provider-agnostic by design: the caller fills in a Config and Run
// does the rest. Anything host-shaped (IP, SSH credentials, the
// SSH user's password used for passwordless-sudoers and
// /etc/kcpassword, the TOFU host-key pin) is an input; everything
// macOS-shaped is the same on every host:
//   - Auto-login (Virtualization.framework requires a live console).
//   - No self-initiated macOS updates and no Setup Assistant panes in
//     the auto-login session.
//   - Hostname = CR name (so tart-kubelet's default --node-name
//     lines up with the inventory resource).
//   - Tart install (the caller-supplied tart.app tarball pinned in
//     the operator image is extracted to /usr/local/lib/tart/<version>
//     with a /usr/local/bin/tart wrapper; see tart.go).
//   - Kubeconfig drop + tart-kubelet binary upload + launchd plist.
//
// Steps, in order, idempotent on retry:
//  1. Wait for SSH (host has just booted from the provider's image).
//  2. Grant the SSH user passwordless sudo using UserPassword, then,
//     with ResetUserPassword, set UserPassword as its password if it has
//     another and no secure token yet (ensureUserPassword).
//  3. Configure GUI auto-login via /etc/kcpassword + autoLoginUser
//     so Virtualization.framework has a live console session. A host
//     still without an Aqua session for the user is restarted once and
//     fails bootstrap if the session does not come up (see
//     ensureGUISession).
//  4. Set the macOS hostname to NodeName.
//  5. Install Tart by extracting the operator-pinned tart.app tarball
//     to /usr/local/lib/tart/<version> + wrapper at /usr/local/bin/tart.
//  6. Install Tailscale's open-source tailscaled (extracted from the
//     operator-baked binaries tarball), register it as a system
//     daemon via `tailscaled install-system-daemon`, and `tailscale
//     up` with the per-fleet auth key — host joins the tailnet
//     before kubelet so the tailnet IP is the only routable address
//     kubelet ever advertises.
//  7. Install node_exporter for host-level (CPU, mem, disk, network,
//     thermal) metrics, scraped over the tailnet on :9100.
//  8. Drop the kubeconfig the controller built for this host.
//  9. Upload the tart-kubelet binary.
//  10. Write the launchd plist with this host's flags + load it.
//  11. Install tuist-log-shipper, which tails the host's log files and
//     pushes them to the in-cluster Alloy receiver over the tailnet.
//     Metrics are pulled; logs are pushed, because nothing in the
//     cluster can tail a file on a macOS host. Last on purpose — see
//     the comment at the call site.
//
// After the last step the agent on the host registers a Node and
// starts reconciling Pods. The provider's MachineReconciler flips
// Machine.Status.Ready when this returns nil.
package bootstrap

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"net/url"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/go-logr/logr"
	"golang.org/x/crypto/ssh"
)

// Config drives the bootstrap.
type Config struct {
	IP      string
	SSHUser string

	// UserPassword is the SSH user's password. Used for three
	// macOS-specific bootstrap steps (passwordless-sudoers entry,
	// setting it on a user that has another and no secure token yet,
	// and /etc/kcpassword for auto-login) and nothing else; the
	// caller is responsible for obtaining it.
	UserPassword string

	SSHPrivateKey []byte

	// NodeName is the cluster Node name tart-kubelet should register.
	// Typically matches the CAPI Machine CR name so `kubectl get
	// nodes` reflects the inventory.
	NodeName string

	// ProviderID is the CAPI machine ID (scw-applesilicon://<zone>/<id>)
	// rendered into tart-kubelet's --provider-id flag so it sets
	// Node.spec.providerID — the field CAPI core matches to bind the
	// Machine to its Node. Empty omits the flag (Node left unbound until
	// patched by hand).
	ProviderID string

	// Kubeconfig is the YAML kubeconfig the controller built for this
	// host (contains a long-lived ServiceAccount token + the API
	// server's external URL + CA bundle). Dropped at
	// /etc/tart-kubelet/kubeconfig.
	Kubeconfig string

	// TartKubeletBinary is the in-memory bytes of the darwin/arm64
	// tart-kubelet binary, baked into the operator image and read at
	// startup. We upload these bytes over SSH to /usr/local/bin on the
	// Mac mini — no external URL, no separate release artifact.
	TartKubeletBinary []byte

	// TartTarball is the gzipped tar of the upstream `tart.app` bundle
	// (the asset published as `tart.tar.gz` on each cirruslabs/tart
	// GitHub release), baked into the operator image at build time and
	// read at startup. We ship the whole `.app` rather than the bare
	// executable inside it because Tart's signature + Virtualization.
	// framework entitlements live on the bundle, not the binary alone.
	// The operator image carries every Tart version the fleet may run;
	// which one a host gets is TartVersion.
	TartTarball []byte

	// TartVersion is the version TartTarball holds, as `tart --version`
	// prints it. Both the first bootstrap and the drift update install it
	// when the host's `tart --version` differs, so changing it upgrades or
	// rolls back Tart in place (see installTart).
	TartVersion string

	// TailscaleBinaries is the gzipped tar of the `tailscale` and
	// `tailscaled` darwin/arm64 binaries cross-compiled from the
	// upstream Go source at the operator-image-pinned version. The
	// open-source "tailscaled" variant (per Tailscale's own docs at
	// https://github.com/tailscale/tailscale/wiki/Tailscaled-on-macOS)
	// is the canonical headless-server install path on macOS — no GUI
	// app, no .pkg postinstall scripts, just two static binaries plus
	// a launchd plist that `tailscaled install-system-daemon` writes
	// itself. Empty disables the Tailscale step entirely — kubelet
	// then falls back to the public interface as NodeIP, which is fine
	// for clusters where the in-cluster scrapers can reach the Mac
	// mini directly (rare). Production deployments always set this.
	TailscaleBinaries []byte

	// TailscaleAuthKey is the per-fleet Tailscale join credential
	// (from 1Password via ESO): an OAuth client secret, which
	// `tailscale up` turns into a freshly minted key per join. It is
	// deliberately not a pre-auth key: those expire after at most 90
	// days, and an expired one is an outage rather than a degraded
	// mode (2026-08-12). See renderTailscaleScript for the properties
	// pinned on the minted key. Empty disables the Tailscale step even
	// when TailscaleBinaries is present, covering chart bring-up where
	// the credential hasn't been provisioned yet.
	TailscaleAuthKey string

	// TailscaleState is tailscaled's state file, restored before the daemon starts
	// on a host that has none. A rack host erased and installed again carries it
	// over, so it rejoins the tailnet as the device it was instead of as a new one
	// that gets a suffixed name next to the old record.
	TailscaleState []byte

	// TailscaleTags are the Tailscale ACL tags advertised on this
	// node at `tailscale up` time. Drives which ACL groups can dial
	// it — e.g. `tag:tuist-macmini-xcresult` is reachable from the
	// cluster's `tag:cluster-scraper` group on :9091 + :9100.
	// Required with an OAuth-client credential, which always mints
	// tagged keys and carries no default tag; empty only works with a
	// legacy pre-auth key, whose own tag binding then applies.
	TailscaleTags []string

	// TailscaleAcceptRoutes adds `--accept-routes` to `tailscale up`,
	// so the host installs subnet routes advertised into the tailnet
	// by the cluster-side Connector (infra/helm/tailscale-operator) —
	// today the cluster's Service CIDR, which is what lets Tart
	// runner VMs on this host reach the in-cluster Kura runner-cache
	// Service (the VM's traffic NATs through the host's routing
	// table, so a host route via the tailnet is a VM route). Off by
	// default: a host that accepts routes will steer 10.128.0.0/12
	// into whichever env's Connector advertises it, and the shared
	// Service CIDR across envs makes that ambiguous unless exactly
	// one env advertises (see the tailscale-operator chart values).
	TailscaleAcceptRoutes bool

	// TailscalePersistentDevice joins the host as a standard tagged device
	// instead of an ephemeral one. The rack kind sets it and the rented
	// fleet does not; renderTailscaleScript has the reasoning. Only an
	// OAuth-client credential is affected: a legacy pre-auth key carries
	// its own ephemerality and takes no parameters.
	TailscalePersistentDevice bool

	// SkipTailscaleInstall skips the installTailscale step in
	// UpdateTartKubelet. It exists for one caller: a drift update that
	// SSHes over the tailnet (the fallback when the mini's public :22 is
	// filtered). installTailscale stops tailscaled to swap its binary, so
	// running it over a tailnet-transported session would drop the very
	// tunnel the session rides — stranding the mini off the tailnet
	// mid-update, before the script re-starts the daemon. First-boot Run
	// (public transport) and public-IP updates leave this false and
	// reinstall Tailscale normally. Transport-only: never set in the
	// canonical config, so it doesn't affect HostConfigHash.
	SkipTailscaleInstall bool

	// ResetUserPassword lets Run set UserPassword as the SSH user's password
	// when the user has another one and no secure token yet
	// (ensureUserPassword). Off, Run leaves the password alone and a
	// mismatch fails at EnableAutoLogin's kcpassword check. The rack
	// provider always sets it, because the fleet MDM enrolls every Mac with
	// a throwaway password; Scaleway hosts leave it off. Transport-only: it
	// changes no rendered output, so it is not in HostConfigHash.
	ResetUserPassword bool

	// TakeOver marks the push that takes a rack host's runtime over from
	// another env. Tailscale logs in afresh (`--force-reauth`), so the device
	// joins with this config's credential and tags rather than keeping the
	// ones it has. Per host, set only on that one push.
	TakeOver bool

	// RuntimeOwner is the env whose operator pushes this config, checked
	// against the host's RuntimeOwnerPath before anything changes (see
	// claimRuntime). Empty on rented hosts, which have one owner for life.
	RuntimeOwner string

	// VMKuraEgressCIDR, when non-empty, carves a Kura allowance out
	// of the VM egress firewall (installVMEgressFirewall): Tart VMs
	// may reach this CIDR — the cluster's Service CIDR, where the
	// per-account runner-cache Kura ClusterIPs live — on TCP 4000
	// (the co-hosted HTTP + gRPC cache port), mirroring the Linux
	// runner namespace's NetworkPolicy egress carve-out.
	// Everything else in
	// the RFC1918 blocklist stays blocked; per-account isolation is
	// the Kura app layer's JWT tenant check, exactly as on Linux.
	// Must parse as an IPv4 CIDR; bootstrap fails closed otherwise.
	VMKuraEgressCIDR string

	// VMClusterDNSIP, when non-empty (requires VMKuraEgressCIDR),
	// additionally allows VM egress to this single IP on port 53
	// (TCP+UDP) — the cluster's kube-dns ClusterIP, so the runner
	// VM's /etc/resolver entry (written by dispatch-poll.sh when the
	// runners-controller stages TUIST_CLUSTER_DNS_IP) can resolve
	// `*.svc.cluster.local` names. Must parse as an IPv4 address.
	VMClusterDNSIP string

	// VMCachePNCIDR, when non-empty, allows VM egress to the Scaleway
	// Private Network subnet where the kura runner-cache node pool
	// publishes per-account NodePort endpoints — the addresses
	// dispatch hands out as `cache_endpoint_url` for macOS fleets on
	// node-port-data-plane regions. Only the Kubernetes NodePort
	// range (30000-32767) is passed; the rest of the RFC1918
	// blocklist stays blocked. Must parse as an IPv4 CIDR; bootstrap
	// fails closed otherwise.
	VMCachePNCIDR string

	// VMCachePNVLAN is the VLAN ID of this server's Private Network
	// attachment (per-host — Scaleway assigns it at attach time; the
	// CAPI provider reads it from the Apple Silicon Private Networks
	// API). When set together with VMCachePNCIDR, bootstrap creates
	// the macOS VLAN interface on en0 and DHCPs it so Scaleway IPAM
	// hands the host its PN address; the VM NAT leg derives the
	// interface from the route this creates. 0 skips interface
	// management (the firewall pass rule still applies if the CIDR
	// is set, for hosts configured out-of-band).
	VMCachePNVLAN uint32

	// VMCacheGatewayCIDRs are the addresses of the rack's runner-cache
	// gateways, which VMs may reach on TCP 443 through the VM egress
	// firewall. A rack gateway sits on the segment the host itself is on,
	// so the traffic leaves on the default route and the VM NAT's general
	// leg translates it. Only the rack fleet sets it. Each entry must parse
	// as an IPv4 CIDR; bootstrap fails closed otherwise.
	VMCacheGatewayCIDRs []string

	// ImageMirrors are the rack's VM image caches, each `<upstream>=<endpoint>`
	// (`ghcr.io=http://10.10.0.11:5000`), which tart-kubelet tries in order
	// before the upstream when it pulls a golden base (`--image-mirror`). The
	// host itself pulls, from the segment it is on, so this opens nothing in
	// the VM egress firewall. Only the rack fleet sets it.
	ImageMirrors []string

	// ImageMirrorOnly keeps tart-kubelet from pulling an image from a
	// registry ImageMirrors serves (`--image-mirror-only`), CI goldens and
	// macOS sandbox templates alike: that registry's Xcode packages are
	// private and the host holds no credential for them. A host without
	// mirrors is unaffected.
	ImageMirrorOnly bool

	// SSHIngressAllowCIDRs are the source ranges, beyond the tailnet
	// and loopback, that may reach the host's :22. Everything else is
	// dropped at the pf edge by installSSHIngressGuard. The operator's
	// own SSH egress belongs here so the public-IP dial path (the one
	// that can still update Tailscale itself) keeps working; the
	// tailnet fallback is allowed unconditionally. Each entry must
	// parse as an IPv4 CIDR and bootstrap fails closed otherwise.
	// Empty installs the guard with just the tailnet and loopback
	// allowances plus the live session's source address.
	//
	// The rack kind appends the host's subnet routers, the source its
	// LAN dial arrives from. A rack host has no public address, so that
	// path is its only way in without its own tailnet identity.
	SSHIngressAllowCIDRs []string

	// NodeExporterBinary is the darwin/arm64 node_exporter binary
	// (cross-compiled in the operator image from
	// github.com/prometheus/node_exporter at build time). Installed
	// at /usr/local/bin/node_exporter under a launchd plist that
	// binds it to the tailnet interface on :9100. Empty disables
	// the host-metrics step — paired with TailscaleBinaries so that a
	// chart without tailnet plumbing doesn't ship node_exporter
	// listening on a public IP.
	NodeExporterBinary []byte

	// HostSensorsBinary is the darwin/arm64 tuist-host-sensors binary
	// (cross-built in the operator image from infra/macos-host-sensors). A
	// launchd job runs it every 30 seconds to write the host's temperatures,
	// fan speeds, power and thermal pressure for node_exporter's textfile
	// collector. The released node_exporter cannot read Apple silicon's
	// temperatures on a healthy host, which is why this exists. Empty, or no
	// NodeExporterBinary to serve the readings, removes the job.
	HostSensorsBinary []byte

	// LogShipperBinary is the darwin/arm64 tuist-log-shipper binary
	// (cross-built in the operator image from infra/macos-log-shipper).
	// Installed at /usr/local/bin/tuist-log-shipper under a launchd
	// plist that tails the host's log files and pushes the lines to
	// LogShipURL.
	//
	// A host-side agent is the only option here, and the reason is
	// structural rather than incidental: tart-kubelet turns a Pod
	// scheduled to this Node into a Tart VM, so a log collector
	// deployed as a DaemonSet lands *inside a virtual machine* with no
	// view of the host filesystem. Nothing in the cluster can tail
	// /var/log/tart-kubelet.log, and that file is where everything the
	// reconciler, node agent and volume manager log ends up.
	//
	// Empty (or an empty LogShipURL / TailscaleAuthKey) disables the
	// step, same shape as NodeExporterBinary.
	LogShipperBinary []byte

	// LogShipURL is the Loki push endpoint the host agent POSTs to,
	// including the /loki/api/v1/push path. In managed envs this is the
	// tailnet hostname of the Tailscale-operator proxy fronting the
	// k8s-monitoring chart's alloy-receiver, which already serves the
	// same endpoint for the xcresult processor's Tart guests.
	//
	// Pushed rather than pulled, and pushed there rather than straight
	// to Pulse, for the same reason those guests do it: the tailnet ACL
	// is the access control, so no Pulse ingest credential ever lands on
	// a Mac mini. Empty disables the step.
	LogShipURL string

	// LogShipEnv is the `env` stream label (staging / canary /
	// production), mirroring the label the server's own Loki handler
	// sets. Empty omits the label.
	LogShipEnv string

	// HostCPU / HostMemoryMB / MaxPods are advertised on the Node.
	HostCPU      int
	HostMemoryMB int
	MaxPods      int

	// MinGoldensKept floors how many golden base VMs tart-kubelet's
	// disk-pressure reclaim may leave on the host
	// (`--min-goldens-kept`). 0 uses tart-kubelet's own default of 1.
	//
	// A host that runs guests from more than one pool wants at least
	// one golden per pool: reclaiming to a single golden under
	// pressure strands the other pool into a full cold image pull
	// (~10 min) on its next job. Only relevant once a host runs more
	// than one guest — a single-guest host has one live pool at a
	// time by construction.
	MinGoldensKept int

	// VNCRelayHost / VNCRelayPort configure the server-facing runner VNC
	// relay coordinates that tart-kubelet advertises after a dashboard
	// session is requested. Managed tailnet clusters set these to the
	// per-Mac Tailscale egress Service DNS name and port.
	VNCRelayHost string
	VNCRelayPort int

	// VNCRelayPortCount is how many contiguous ports from VNCRelayPort
	// tart-kubelet may bind for relays (`--vnc-relay-port-count`). 0 or
	// 1 is the single pinned port.
	//
	// A pinned relay port is a per-host resource but a relay is a
	// per-Pod one, so this must be at least the number of guests the
	// host can run concurrently or the second guest's relay fails to
	// bind and interactive sessions break on that half of the fleet.
	// Every port in the range has to be declared on whatever fronts
	// the host (the per-Mac Tailscale egress Service).
	VNCRelayPortCount int

	// SandboxPortRelayPort is where tart-kubelet listens for macOS sandbox
	// port forwards (`--sandbox-port-relay-port`), advertised under
	// VNCRelayHost like the VNC relay. 0 renders no flag, which leaves
	// forwarding off and the host's config hash unchanged.
	SandboxPortRelayPort int

	// NodeLabels is the set of labels tart-kubelet stamps on the
	// Node it registers. The bootstrap layer is generic — fleet
	// membership is just one entry the caller adds (typically
	// `{"tuist.dev/fleet": <fleetName>}`). Empty map omits the
	// flag entirely; the Node carries no operator-set labels.
	//
	// Why bootstrap-time and not a post-registration patch: the
	// label has to land atomically with kubelet registration, or
	// there's a race window where a Node is `Ready` but unlabeled
	// and Pods with `nodeSelector: tuist.dev/fleet=<name>` fail to
	// schedule on it. Same convention CAPI bootstrap providers
	// follow with `kubeadm`'s `kubeletExtraArgs.node-labels`.
	NodeLabels map[string]string

	// KnownHostFingerprint is the SHA256 fingerprint of the SSH
	// server's host key, persisted by the controller after the first
	// successful bootstrap. When empty (first reconcile, fleet
	// expansion) the SSH client uses TOFU: it accepts the key the
	// host presents on the first dial and the controller persists it
	// for next time. When non-empty every dial verifies against it
	// and refuses to connect on mismatch. Replaces a prior
	// `ssh.InsecureIgnoreHostKey()` that left every bootstrap open
	// to a network MITM (kubeconfig + tart-kubelet binary injection).
	KnownHostFingerprint string

	// ExpectedSerial, when set, is the hardware serial the host must report
	// before anything is pushed to it, and before its host key is pinned. A
	// host we own is dialled at an address its inventory records, and an
	// address answered by the wrong box (a swapped tray, a lease another box
	// still holds) would otherwise be bootstrapped under this host's name and
	// providerID, with its key pinned as this host's. Rented hosts leave it
	// empty: their provider hands out the address with the box.
	ExpectedSerial string

	// GHActionsRunner, when non-nil, installs a GitHub Actions
	// self-hosted runner agent on the host as the final step of
	// bootstrap, after tart-kubelet is up. Used for the bare-metal
	// vm-image-builder fleet; pure Node hosts leave this nil.
	//
	// The runner agent runs as a LaunchAgent under cfg.SSHUser and
	// picks up image-bake workflow jobs from GitHub. No Pods are ever
	// scheduled to builder Nodes (the per-fleet `tuist.dev/fleet`
	// NodeLabel scopes Pod selection away from the builder fleet
	// name). That same property means tart-kubelet's orphan-VM GC
	// would treat the host-baked build VM as collectable and reap it
	// mid-`tart push`, so renderLaunchdPlist passes `--disable-vm-gc`
	// when this is set.
	//
	// The reconciler is responsible for resolving the registration
	// token from a Secret before populating
	// GHActionsRunner.GHRunnerRegistrationToken.
	GHActionsRunner *GHActionsRunnerConfig

	// DisableVMGC passes `--disable-vm-gc` to tart-kubelet when true.
	// It exists so the drift-update path can preserve the flag without
	// re-resolving GHActionsRunner: `Run` always sets GHActionsRunner on
	// builder hosts (and renderLaunchdPlist follows that), but
	// `UpdateTartKubelet` re-renders the plist on every binary roll
	// without re-resolving the runner config — resolving it would mint a
	// fresh registration token on each drift loop for no reason. Without
	// this field the roll renders a flag-less plist and the orphan-VM GC
	// comes back, reaping the in-flight build VM mid-`tart push`. The
	// reconciler sets it from `machine.Spec.GHActionsRunner != nil` on
	// both the bootstrap and update paths.
	DisableVMGC bool

	// RunnerCacheVolumeGiB, when > 0, provisions a dedicated quota-bounded
	// APFS volume (mounted at /Volumes/tuist-runner-cache) that holds the
	// runner cache volumes, and passes `--runner-cache-root` and
	// `--runner-cache-budget-gib` to tart-kubelet so the feature turns on.
	// It is the budget: the space ALL cache volumes on the host may take
	// together, which admission and eviction enforce. The volume's quota is
	// fixed when the volume is created: half the disk, or the budget when that
	// is larger, on a disk of 1 TiB or more, and the budget on a smaller one.
	// It is the filesystem-enforced bound that keeps even a buggy reconciler
	// from taking the disk the golden clones need. The gap between the quota
	// and the budget is what absorbs custom cache volume jobs that write more
	// than admission reserved for them. A budget within an
	// existing volume's quota applies with the next host-config push.
	// 0 (default) leaves cache volumes off.
	RunnerCacheVolumeGiB      int
	CustomCacheURL            string
	CustomCacheNamespace      string
	CustomCacheServiceAccount string
	// ActionsCacheStoreURL is the store holding the host's site's GitHub
	// Actions cache entries. Set with CustomCacheURL, tart-kubelet serves the
	// Actions cache to the host's guests and the VM guard lets them reach it.
	ActionsCacheStoreURL string

	// VMNetworkGuard is tart-kubelet's --vm-network-guard: observe or enforce.
	// Empty leaves it off.
	VMNetworkGuard string

	// RepairMetricsJobs re-signs node_exporter after installing it and
	// re-registers a host sensors job launchd refuses to start. Temporary: it
	// lets chosen rack hosts take the change before every host does.
	RepairMetricsJobs bool

	// HostSSHCAPublicKey is the public half of Tuist's host SSH CA
	// (`ssh-ed25519 …`), whose private half only tuist-ops holds. Set, it
	// lets the hidden tuist-diag user accept certificates for this host's
	// principal (installHostSSH); empty or invalid removes that login. Not a
	// credential, so it is fleet config and hashed.
	HostSSHCAPublicKey string

	// BlockCacheVolumes serves custom cache volumes as USB disks Tart hot-plugs
	// (podagent.BlockVolumes in tart-kubelet). It needs a Tart built from
	// infra/tart-build.
	BlockCacheVolumes bool
}

// Run executes the bootstrap. Idempotent: re-running on a partially-
// bootstrapped host completes the missing steps without redoing the
// finished ones.
//
// Returns the SSH host fingerprint observed during the dial. The
// caller persists it so future reconciles verify the same host
// (TOFU). When cfg.KnownHostFingerprint was already set, the returned
// value equals it and Run rejects any mismatch as an error.
func Run(ctx context.Context, cfg Config) (string, error) {
	signer, err := ssh.ParsePrivateKey(cfg.SSHPrivateKey)
	if err != nil {
		return "", fmt.Errorf("parse ssh key: %w", err)
	}

	hk := NewHostKeyState(cfg.KnownHostFingerprint)

	if err := WaitForSSH(ctx, cfg.IP, cfg.SSHUser, signer, hk); err != nil {
		return "", err
	}

	client, err := Dial(cfg.IP, cfg.SSHUser, signer, hk)
	if err != nil {
		return "", err
	}
	// A closure: ensureGUISession may restart the host and hand back a new client.
	defer func() { client.Close() }()

	// No fingerprint on this path: the key belongs to whichever box answered,
	// and pinning it would refuse the right one when it takes the address.
	if err := verifyHostSerial(ctx, client, cfg.ExpectedSerial); err != nil {
		return "", err
	}
	if err := EnablePasswordlessSudo(ctx, client, cfg.SSHUser, cfg.UserPassword); err != nil {
		return hk.Observed(), fmt.Errorf("passwordless sudo: %w", err)
	}
	// After passwordless sudo, which the claim needs; before anything of the
	// runtime.
	if err := claimRuntime(ctx, client, cfg.RuntimeOwner); err != nil {
		return hk.Observed(), err
	}
	if cfg.ResetUserPassword {
		if err := ensureUserPassword(ctx, client, cfg.SSHUser, cfg.UserPassword); err != nil {
			return hk.Observed(), fmt.Errorf("user password: %w", err)
		}
	}
	if err := EnableAutoLogin(ctx, client, cfg.SSHUser, cfg.UserPassword); err != nil {
		return hk.Observed(), fmt.Errorf("auto-login: %w", err)
	}
	if err := DisableIdleSleep(ctx, client); err != nil {
		return hk.Observed(), fmt.Errorf("disable idle sleep: %w", err)
	}
	if err := installSoftwareUpdatePolicy(ctx, client); err != nil {
		return hk.Observed(), fmt.Errorf("install software update policy: %w", err)
	}
	if err := installSetupAssistantSuppression(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("suppress setup assistant: %w", err)
	}
	// After auto-login and Setup Assistant suppression, which the session a
	// restart brings up depends on, and before anything that would make the
	// host look like a working Node without one.
	guiHost := newSSHGUISessionHost(client, cfg.IP, cfg.SSHUser, signer, hk)
	guiErr := ensureGUISession(ctx, guiHost, cfg.SSHUser, defaultGUISessionWait)
	client = guiHost.client
	if guiErr != nil {
		return hk.Observed(), fmt.Errorf("gui session: %w", guiErr)
	}
	if err := installSSHReachability(ctx, client); err != nil {
		return hk.Observed(), fmt.Errorf("install ssh reachability: %w", err)
	}
	if cfg.NodeName != "" {
		if err := SetHostname(ctx, client, cfg.NodeName); err != nil {
			return hk.Observed(), fmt.Errorf("set hostname: %w", err)
		}
	}
	if err := installTart(ctx, client, cfg.TartVersion, cfg.TartTarball); err != nil {
		return hk.Observed(), fmt.Errorf("install tart: %w", err)
	}
	if err := installRunnerCacheVolume(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("install runner cache volume: %w", err)
	}
	if err := installVMCachePNInterface(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("install vm cache pn interface: %w", err)
	}
	if err := installVMEgressFirewall(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("install vm egress firewall: %w", err)
	}
	if err := installTailscale(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("install tailscale: %w", err)
	}
	// After installTailscale: the resolver points at the daemon this
	// installs, so writing it first would leave a window where `.ts.net`
	// resolves nowhere rather than resolving publicly.
	if err := installTailnetResolver(ctx, client); err != nil {
		return hk.Observed(), fmt.Errorf("install tailnet resolver: %w", err)
	}
	if err := installLocalNetworkAllowlist(ctx, client); err != nil {
		return hk.Observed(), fmt.Errorf("install local network allowlist: %w", err)
	}
	// After installTailscale: the guard's unconditional allowance is the
	// tailnet, so it must not narrow :22 before that path exists.
	if err := installSSHIngressGuard(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("install ssh ingress guard: %w", err)
	}
	if err := installNodeExporter(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("install node_exporter: %w", err)
	}
	if err := writeKubeconfig(ctx, client, cfg.Kubeconfig); err != nil {
		return hk.Observed(), fmt.Errorf("write kubeconfig: %w", err)
	}
	if err := installTartKubelet(ctx, client, cfg.TartKubeletBinary); err != nil {
		return hk.Observed(), fmt.Errorf("install tart-kubelet: %w", err)
	}
	if err := loadTartKubeletLaunchd(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("load launchd job: %w", err)
	}
	// Optional builder-fleet tail: install brew tooling, verify
	// Xcode, set the build-cache env, install + start the GitHub
	// Actions runner agent. Skipped entirely for pure Node hosts
	// (the default fleet).
	if cfg.GHActionsRunner != nil {
		if err := runActionsRunnerInstall(ctx, client, cfg.SSHUser, cfg.NodeName, *cfg.GHActionsRunner); err != nil {
			return hk.Observed(), fmt.Errorf("install gh actions runner: %w", err)
		}
	}
	// Last, and deliberately so on both paths. Nothing else needs the log
	// shipper, and every step above is what makes this host a working Node —
	// so ordering it here means a failure in the observability agent can never
	// be what stops the kubelet from being installed, configured or reloaded.
	// The step is still fatal (a host that silently stops shipping is the
	// failure mode this whole agent exists to end), it just cannot cost
	// anything but itself.
	if err := installLogShipper(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("install log shipper: %w", err)
	}
	// After the log shipper, for the same reason it is last.
	if err := installHostSensors(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("install host sensors: %w", err)
	}
	// Last and best-effort: the tools only enable cached checkouts, so a slow
	// or failed install must never cost the host anything else.
	if err := installCommandLineTools(ctx, client); err != nil {
		return hk.Observed(), fmt.Errorf("install command line tools: %w", err)
	}
	// After everything that makes this a working Node, and best-effort: it is
	// diagnostic access, so it must never be what stops a bootstrap or roll.
	// A failure has already left the host without certificate login.
	if err := installHostSSH(ctx, client, cfg); err != nil {
		logr.FromContextOrDiscard(ctx).Error(err, "host ssh not installed; certificate login is off on this host")
	}
	return hk.Observed(), nil
}

// UpdateTartKubelet rolls a new tart-kubelet binary onto an
// already-bootstrapped Mac mini, plus any operator-managed host
// artifacts whose drift-tracked SHA changed since the last reconcile.
// Today that's tart-kubelet itself and Tailscale; future host-side
// installs hook in here by adding their step + their SHA tracking on
// the Machine status.
//
// Refreshes the kubeconfig (token rotation, server-URL changes, or
// hosts bootstrapped before tart-kubelet existed at all), uploads the
// latest binary, re-runs installTailscale when the host has the
// Tailscale binaries + auth key wired (the install step is itself
// idempotent — it bootouts the running daemon, swaps binaries, and
// re-registers — so re-running is safe; also handles future version
// bumps via the same operator-image-bump → drift-reconcile path),
// and reloads the launchd job.
//
// Skips one-shot host prep (sudo, auto-login, hostname): those
// don't change between updates and re-running them would be wasted
// SSH work. Tart IS re-run: installTart installs the desired version
// beside the one running VMs were started from and leaves those VMs
// alone, so a version change reaches an existing host here instead of
// waiting for Machine replacement. The pf VM-egress firewall IS re-run: its ruleset is now
// config-shaped (the Kura/DNS carve-out CIDRs), the install is
// idempotent, and `pfctl -f` swaps rulesets atomically without
// dropping established states — so a values change reaches existing
// hosts on the next drift roll instead of waiting for
// re-provisioning. The launchd `bootout`+`bootstrap` cycle runs unconditionally
// — it's a ~1-second agent restart and Tart VMs survive
// `nohup`-detached, so workloads are unaffected. The kubelet's startup
// state-recovery pass re-binds them on the new agent.
//
// Returns the observed host fingerprint for the same reason Run does.
// On the update path KnownHostFingerprint is normally already set (the
// bootstrap reconcile populated it), so this is a verification rather
// than a capture.
//
// The whole update is bounded by hostConfigUpdateTimeout. The caller's
// reconcile context has no deadline, and a host can complete the handshake
// and then never answer, which would hold that Machine's reconcile until
// the operator restarts. Session setup and uploads do not watch the context,
// so the deadline closes the client to unblock them.
func UpdateTartKubelet(ctx context.Context, cfg Config) (fingerprint string, err error) {
	ctx, cancel := context.WithTimeout(ctx, hostConfigUpdateTimeout)
	defer cancel()
	defer func() {
		if err != nil && ctx.Err() != nil {
			err = fmt.Errorf("host config update gave up after %s: %w", hostConfigUpdateTimeout, err)
		}
	}()

	signer, err := ssh.ParsePrivateKey(cfg.SSHPrivateKey)
	if err != nil {
		return "", fmt.Errorf("parse ssh key: %w", err)
	}
	hk := NewHostKeyState(cfg.KnownHostFingerprint)
	client, err := Dial(cfg.IP, cfg.SSHUser, signer, hk)
	if err != nil {
		return "", err
	}
	defer client.Close()
	stop := context.AfterFunc(ctx, func() { _ = client.Close() })
	defer stop()

	if err := claimRuntime(ctx, client, cfg.RuntimeOwner); err != nil {
		return hk.Observed(), err
	}
	if err := writeKubeconfig(ctx, client, cfg.Kubeconfig); err != nil {
		return hk.Observed(), fmt.Errorf("refresh kubeconfig: %w", err)
	}
	if err := installSSHReachability(ctx, client); err != nil {
		return hk.Observed(), fmt.Errorf("refresh ssh reachability: %w", err)
	}
	// Before the kubelet reload, so the restarted kubelet reports the Tart it
	// will drive. A no-op when the host already runs cfg.TartVersion.
	if err := installTart(ctx, client, cfg.TartVersion, cfg.TartTarball); err != nil {
		return hk.Observed(), fmt.Errorf("install tart: %w", err)
	}
	if err := installTartKubelet(ctx, client, cfg.TartKubeletBinary); err != nil {
		return hk.Observed(), fmt.Errorf("install tart-kubelet: %w", err)
	}
	// Re-run on the drift path so an already-bootstrapped host provisions the
	// runner-cache volume when a fleet-config change first enables it.
	// Idempotent: the provisioning script skips when the volume is already
	// mounted, so this never resizes a live volume and no-ops on every
	// subsequent roll.
	if err := installRunnerCacheVolume(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("install runner cache volume: %w", err)
	}
	if err := installVMCachePNInterface(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("refresh vm cache pn interface: %w", err)
	}
	if err := installVMEgressFirewall(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("refresh vm egress firewall: %w", err)
	}
	if err := installTailscale(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("install tailscale: %w", err)
	}
	// Re-run on the drift path because the resolver is part of
	// HostConfigHash: without this step a roll converges the stamped hash
	// while the host still has no /etc/resolver/ts.net, so the fleet reads
	// as correct while crane, oras and tart keep getting NXDOMAIN on every
	// tailnet name. Unconditional, unlike installTailscale above: writing
	// the file restarts nothing, so it is safe on the tailnet fallback that
	// sets SkipTailscaleInstall.
	if err := installTailnetResolver(ctx, client); err != nil {
		return hk.Observed(), fmt.Errorf("install tailnet resolver: %w", err)
	}
	// On the drift path as well as first bootstrap, because the fleet
	// predates this setting and a converged hostConfigHash otherwise
	// certifies hosts that cannot build an image. Same mistake the
	// tailnet resolver made.
	if err := installLocalNetworkAllowlist(ctx, client); err != nil {
		return hk.Observed(), fmt.Errorf("install local network allowlist: %w", err)
	}
	if err := installSoftwareUpdatePolicy(ctx, client); err != nil {
		return hk.Observed(), fmt.Errorf("refresh software update policy: %w", err)
	}
	if err := installSetupAssistantSuppression(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("refresh setup assistant suppression: %w", err)
	}
	if err := installSSHIngressGuard(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("refresh ssh ingress guard: %w", err)
	}
	if err := installNodeExporter(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("install node_exporter: %w", err)
	}
	if err := loadTartKubeletLaunchd(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("reload launchd job: %w", err)
	}
	// Re-run on the drift path for the same reason node_exporter does: the
	// binary and the push URL both come from the operator, so an image bump or
	// a values change has to reach already-bootstrapped minis without
	// re-provisioning them.
	//
	// Last, after the kubelet reload, for the reason spelled out at the end of
	// Run: a failure here records an update failure and eventually turns the CR
	// terminal, and ordering it earlier would mean the logging agent could stop
	// a tart-kubelet roll from landing at all.
	if err := installLogShipper(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("install log shipper: %w", err)
	}
	if err := installHostSensors(ctx, client, cfg); err != nil {
		return hk.Observed(), fmt.Errorf("install host sensors: %w", err)
	}
	if err := installCommandLineTools(ctx, client); err != nil {
		return hk.Observed(), fmt.Errorf("install command line tools: %w", err)
	}
	// Best-effort, as in Run.
	if err := installHostSSH(ctx, client, cfg); err != nil {
		logr.FromContextOrDiscard(ctx).Error(err, "host ssh not installed; certificate login is off on this host")
	}
	return hk.Observed(), nil
}

// PerHost carries every Config field whose value belongs to one specific Mac
// mini rather than to the fleet. It exists so that split has exactly one
// definition in the codebase.
//
// It used to have two, written far apart: an assignment list in the operator's
// drift-update path naming the fleet-wide fields, and the zeroing list in
// HostConfigHash naming the per-host ones. Nothing tied them together, so a
// field added to Config and wired into only one of them left the operator
// pushing a config that did not match the hash it then stamped on the host --
// the host was recorded as converged to a config it had never received, and
// the skew stayed invisible until something downstream needed the dropped
// field. node_exporter, the log shipper and the cache-volume flags were each
// lost that way. The fourth, the Tailscale tags, froze the production Mac mini
// fleet on 2026-08-18: once the shared credential became a Tailscale OAuth
// client secret, an untagged join was no longer possible at all.
//
// With one definition the failure cannot recur. WithPerHost applies these
// fields on top of a fleet config, and HostConfigHash strips them by applying
// an empty PerHost, so the two lists are the same list.
type PerHost struct {
	IP                   string
	SSHUser              string
	UserPassword         string
	SSHPrivateKey        []byte
	NodeName             string
	ProviderID           string
	Kubeconfig           string
	TailscaleAuthKey     string
	TailscaleState       []byte
	VNCRelayHost         string
	VMCachePNVLAN        uint32
	KnownHostFingerprint string
	ExpectedSerial       string
	NodeLabels           map[string]string
	GHActionsRunner      *GHActionsRunnerConfig
	// DisableVMGC is a per-host role signal (builder hosts set it); the
	// launchd plist renderer keys --disable-vm-gc off it.
	DisableVMGC bool
	// SkipTailscaleInstall is transport-only: it gates whether
	// installTailscale runs and changes no rendered output.
	SkipTailscaleInstall bool
	// ResetUserPassword is the provider's, not fleet config.
	ResetUserPassword bool
	// TakeOver and RuntimeOwner belong to a handover and an owner, never to
	// the fleet.
	TakeOver     bool
	RuntimeOwner string
}

// WithPerHost returns a copy of c with the per-host fields replaced by p.
// The receiver is a fleet config, identical across the fleet; the result is
// what one host actually receives.
func (c Config) WithPerHost(p PerHost) Config {
	c.IP = p.IP
	c.SSHUser = p.SSHUser
	c.UserPassword = p.UserPassword
	c.SSHPrivateKey = p.SSHPrivateKey
	c.NodeName = p.NodeName
	c.ProviderID = p.ProviderID
	c.Kubeconfig = p.Kubeconfig
	c.TailscaleAuthKey = p.TailscaleAuthKey
	c.TailscaleState = p.TailscaleState
	c.VNCRelayHost = p.VNCRelayHost
	c.VMCachePNVLAN = p.VMCachePNVLAN
	c.KnownHostFingerprint = p.KnownHostFingerprint
	c.ExpectedSerial = p.ExpectedSerial
	c.NodeLabels = p.NodeLabels
	c.GHActionsRunner = p.GHActionsRunner
	c.DisableVMGC = p.DisableVMGC
	c.SkipTailscaleInstall = p.SkipTailscaleInstall
	c.ResetUserPassword = p.ResetUserPassword
	c.TakeOver = p.TakeOver
	c.RuntimeOwner = p.RuntimeOwner
	return c
}

// HostConfigHash is a fleet-wide canonical fingerprint of everything the
// operator pushes to a host: the rendered install scripts (firewall +
// vmnat, PN interface, launchd job + plist, Tailscale, node_exporter,
// log shipper, tart-kubelet install) plus the bytes of every embedded binary. The
// reconciler stamps it on each Machine and re-pushes when it drifts, so
// a change to ANY pushed config — a script tweak, a fleet-config CIDR, or
// a re-baked binary in the operator image — reaches existing hosts on the
// next reconcile rather than only on a tart-kubelet binary roll.
//
// It is computed once at operator startup from a Config that carries
// operator-image + fleet-config inputs. The hash must be identical across
// every host in a fleet or it would falsely drift on each one, so this
// function neutralizes every per-host / volatile field before rendering
// (NodeName, IP, VLAN, kubeconfig, auth key, ...) regardless of what the
// caller passed — the canonical Config built in the manager already
// leaves them empty; zeroing them here makes that a guarantee rather than
// a caller obligation. The renderers are plain string templates, so an
// empty per-host substitution is well-formed; none slice or index a value
// that must be non-empty.
func HostConfigHash(cfg Config) string {
	return sha256Hex([]byte(hostConfigMaterial(cfg)))
}

// hostConfigMaterial is what HostConfigHash digests. The digest lands in
// Machine status, which the read-only tier can see, so this must hold no
// secret: the per-host credentials are stripped below and nothing else
// carries one.
func hostConfigMaterial(cfg Config) string {
	// Strip per-host / volatile fields so the fingerprint is fleet-wide.
	// Fleet-config fields (CIDRs, tags, accept-routes, host CPU/mem/pods)
	// and the embedded binaries are kept. Stripping is an empty overlay
	// rather than its own zeroing list, so the set of per-host fields is
	// defined once, in PerHost, and cannot drift from what callers apply.
	cfg = cfg.WithPerHost(PerHost{})

	var b strings.Builder

	// (a) Rendered scripts, concatenated in a fixed order. A
	// label prefixes each so two scripts can't alias into one
	// another's bytes and hide a change.
	// A malformed canonical CIDR can't render a script. Fold the inputs the
	// renderer rejected instead, so the hash stays deterministic and
	// distinct rather than panicking. The error's text is left out: the
	// material is built from Config values only.
	firewall, err := renderVMEgressFirewallScript(cfg)
	if err != nil {
		firewall = fmt.Sprintf("ERROR:%q", append([]string{cfg.VMKuraEgressCIDR, cfg.VMClusterDNSIP, cfg.VMCachePNCIDR}, cfg.VMCacheGatewayCIDRs...))
	}
	sshGuard, err := renderSSHIngressGuardScript(cfg)
	if err != nil {
		sshGuard = fmt.Sprintf("ERROR:%q", cfg.SSHIngressAllowCIDRs)
	}
	for _, part := range []struct{ name, script string }{
		{"firewall", firewall},
		{"vmnat", renderVMNATScript(cfg)},
		{"pn-interface", renderVMCachePNInterfaceScript(cfg)},
		{"runner-cache-volume", renderRunnerCacheVolumeScript(cfg)},
		{"launchd", renderTartKubeletLaunchdScript(cfg)},
		{"launchd-plist", renderLaunchdPlist(cfg)},
		{"tailscale", renderTailscaleScript(cfg)},
		{"tailscale-probe", renderTailscaleProbeScript(hostTailscaleLayout)},
		{"tailscale-marker", renderTailscaleMarkerScript(hostTailscaleLayout)},
		{"node-exporter", renderNodeExporterScript(cfg)},
		{"tailnet-resolver", renderTailnetResolverScript()},
		{"local-network-allowlist", renderLocalNetworkAllowlistScript()},
		{"software-update-policy", renderSoftwareUpdatePolicyScript()},
		{"command-line-tools", renderCommandLineToolsScript()},
		{"setup-assistant", renderSetupAssistantScript(cfg)},
		{"log-shipper", renderLogShipperScript(cfg)},
		{"host-sensors", renderHostSensorsScript(cfg)},
		{"tart-kubelet-install", renderTartKubeletInstallScript()},
		{"tart-kubelet-probe", renderTartKubeletProbeScript(tartKubeletPath, "")},
		{"tart-install", renderTartInstallScript(hostTartLayout, cfg.TartVersion)},
		{"tart-prune", renderTartPruneScript(hostTartLayout)},
		{"ssh-reachability", renderSSHReachabilityScript()},
		{"ssh-ingress-guard", sshGuard},
		{"host-ssh", renderHostSSHScript(cfg)},
	} {
		b.WriteString(part.name)
		b.WriteByte('\x00')
		b.WriteString(part.script)
		b.WriteByte('\x00')
	}

	// (b) SHA of each embedded binary the drift loop actually re-pushes.
	// The bytes themselves ride SSH stdin (not the scripts), so their
	// drift is only visible to the hash through their content SHA.
	for _, bin := range []struct {
		name  string
		bytes []byte
	}{
		{"tart-kubelet", cfg.TartKubeletBinary},
		{"tart-tarball", cfg.TartTarball},
		{"tailscale-binaries", cfg.TailscaleBinaries},
		{"node-exporter-binary", cfg.NodeExporterBinary},
		{"log-shipper-binary", cfg.LogShipperBinary},
		{"host-sensors-binary", cfg.HostSensorsBinary},
	} {
		b.WriteString(bin.name)
		b.WriteByte('\x00')
		if bin.bytes != nil {
			b.WriteString(sha256Hex(bin.bytes))
		}
		b.WriteByte('\x00')
	}

	return b.String()
}

// SetHostname makes the macOS hostname match the CR name, so
// `os.Hostname()` inside tart-kubelet (the default --node-name) lines
// up with the inventory. The operator passes --node-name explicitly
// regardless; this is belt-and-braces.
func SetHostname(ctx context.Context, client *ssh.Client, name string) error {
	script := fmt.Sprintf(`set -euo pipefail
sudo scutil --set HostName %[1]s
sudo scutil --set LocalHostName %[1]s
sudo scutil --set ComputerName %[1]s
`, shellQuote(name))
	return RunCommand(ctx, client, script)
}

// writeKubeconfig drops the controller-built kubeconfig at the
// well-known path tart-kubelet looks for.
func writeKubeconfig(ctx context.Context, client *ssh.Client, kubeconfig string) error {
	if kubeconfig == "" {
		return fmt.Errorf("empty kubeconfig in bootstrap config")
	}
	script := `set -euo pipefail
sudo mkdir -p /etc/tart-kubelet
sudo tee /etc/tart-kubelet/kubeconfig >/dev/null
sudo chmod 0600 /etc/tart-kubelet/kubeconfig
`
	return RunCommandWithStdin(ctx, client, script, strings.NewReader(kubeconfig))
}

// loadTartKubeletLaunchd writes /Library/LaunchDaemons/dev.tuist.tart-kubelet.plist
// with this host's flags substituted in, fixes ownership on the
// kubelet's writable paths so the SSH user owns them (the launchd job
// runs as that user — see the comment in renderLaunchdPlist), then
// reloads the launchd job and verifies it actually came up. Idempotent
// across reruns.
//
// The reload is the fragile part on a headless Mac, and getting it
// wrong is what strands a fleet Node NotReady:
//
//   - Re-registration churn: every `bootout`+`bootstrap` re-registers
//     the plist with macOS Background Task Management. BTM caps "legacy
//     daemon" notifications and, once exceeded, stops honouring the
//     job's KeepAlive automatic respawn — so a later clean exit never
//     restarts and the Node goes NotReady. We avoid this by only
//     rewriting + bootout/bootstrapping when the plist content actually
//     changed; a binary-only roll (the common drift case) leaves the
//     launchd args identical, so we restart in place with `kickstart -k`
//     instead, which re-execs the new binary without touching BTM.
//
//   - Silent reload failure: `bootout` immediately followed by
//     `bootstrap` can race (or be BTM-throttled) and leave the job
//     booted-out, which KeepAlive cannot recover. The old code returned
//     success regardless, so the reconciler recorded the SHA roll as
//     done and never retried, leaving the Node NotReady indefinitely.
//     We now poll for a live PID, force a `kickstart` if it didn't come
//     up, and exit non-zero if it still won't run — so the caller keeps
//     the drift set and retries instead of recording a roll that never
//     took.
func loadTartKubeletLaunchd(ctx context.Context, client *ssh.Client, cfg Config) error {
	plist := renderLaunchdPlist(cfg)
	return RunCommandWithStdin(ctx, client, renderTartKubeletLaunchdScript(cfg), strings.NewReader(plist))
}

// renderTartKubeletLaunchdScript is the SSH script that installs +
// reloads the launchd job. The plist content rides stdin (see
// renderLaunchdPlist); this script only substitutes the SSH user that
// owns kubelet's writable paths, so it is config-shaped and folds into
// the host config hash.
func renderTartKubeletLaunchdScript(cfg Config) string {
	return fmt.Sprintf(`set -euo pipefail
PLIST=/Library/LaunchDaemons/dev.tuist.tart-kubelet.plist
NEW="$(mktemp)"
trap 'rm -f "$NEW"' EXIT
cat >"$NEW"
# Apple's Virtualization.framework requires the calling process to be
# owned by the user with the live GUI console session — see
# renderLaunchdPlist's UserName field. Hand kubelet-writable paths to
# that user so it can write VM logs / userdata / read its kubeconfig.
sudo mkdir -p /var/log/tart-vms /var/lib/tart-userdata /var/lib/tart-vnc-control /etc/tart-kubelet
sudo touch /var/log/tart-kubelet.log
sudo chown -R %[1]s:staff /var/log/tart-vms /var/lib/tart-vnc-control /var/log/tart-kubelet.log
# The encrypted sandbox store is an APFS volume mounted inside
# /var/lib/tart-userdata. tart-kubelet already owns its files, and root
# cannot chown the volume's .Spotlight-V100, so stay on the Data volume.
sudo find /var/lib/tart-userdata -xdev -exec chown -h %[1]s:staff {} +
sudo chown %[1]s:staff /etc/tart-kubelet/kubeconfig
sudo chmod 0600 /etc/tart-kubelet/kubeconfig
# tart-kubelet replaces its own token in /etc/tart-kubelet/token (written to a
# temporary file there and renamed), so the directory is the user's too.
sudo chown %[1]s:staff /etc/tart-kubelet
sudo chmod 0700 /etc/tart-kubelet

# pid prints the launchd-tracked PID (empty when not running). settled
# waits for a NEW pid (different from the pre-reload one) and confirms it
# is still the same a few seconds later. That rules out two false
# positives: a no-op kickstart that leaves the old process running, and a
# crash-looping launch (e.g. an OS_REASON_CODESIGNING kill) that briefly
# shows a transient pid on each respawn — neither must be mistaken for a
# successful roll into the freshly-uploaded binary.
pid() { sudo launchctl print system/dev.tuist.tart-kubelet 2>/dev/null | awk '/^[[:space:]]*pid = [0-9]+/{print $3; exit}' || true; }
OLD="$(pid)"
settled() {
  for _ in $(seq 1 20); do
    p="$(pid)"
    if [ -n "$p" ] && [ "$p" != "$OLD" ]; then
      sleep 5
      [ "$(pid)" = "$p" ] && return 0 || return 1
    fi
    sleep 1
  done
  return 1
}

# Restart in place when the plist is unchanged and a process is running
# (avoids BTM re-registration churn); otherwise rewrite it and
# bootout+bootstrap to pick up the new args / start it fresh.
if cmp -s "$NEW" "$PLIST" && [ -n "$OLD" ]; then
  sudo launchctl kickstart -k system/dev.tuist.tart-kubelet 2>/dev/null || true
else
  sudo cp "$NEW" "$PLIST"
  sudo chown root:wheel "$PLIST"
  sudo chmod 0644 "$PLIST"
  sudo launchctl bootout system "$PLIST" 2>/dev/null || true
  sudo launchctl bootstrap system "$PLIST" 2>/dev/null || true
fi

# Require a fresh, stable process — then force a kickstart and re-check if
# the reload didn't restart it. Exit non-zero if it never settles so the
# reconciler keeps the drift set and retries instead of recording a roll
# that never took.
settled && exit 0
sudo launchctl kickstart -k system/dev.tuist.tart-kubelet 2>/dev/null || true
settled && exit 0
echo "tart-kubelet did not reach a running state after launchd reload" >&2
exit 1
`, shellQuote(cfg.SSHUser))
}

// defaultMinGoldensKept mirrors tart-kubelet's own default for
// --min-goldens-kept. Kept here so the plist renderer can tell "the
// operator asked for the default" apart from "the operator asked for
// more", and omit the flag in the first case.
const defaultMinGoldensKept = 1

func renderLaunchdPlist(cfg Config) string {
	cpu := cfg.HostCPU
	if cpu == 0 {
		cpu = 8
	}
	mem := cfg.HostMemoryMB
	if mem == 0 {
		mem = 16384
	}
	maxPods := cfg.MaxPods
	if maxPods == 0 {
		// Apple's macOS SLA caps virtualized macOS instances at 2 per
		// bare-metal host (Tart refuses to start a third VM). max-pods
		// is set to 3 (not 2) because it counts every Pod on the Node,
		// not just Tart-VM Pods — host-system DaemonSets like
		// hcloud-csi-node already consume one slot, and the rolling-
		// update surge needs a third for csi(1) + old(1) + new(1).
		// The 2-VM cap is enforced by Tart at the virtualization layer.
		maxPods = 3
	}
	user := cfg.SSHUser
	if user == "" {
		user = "m1"
	}
	// `--node-labels` is rendered conditionally so a host bootstrapped
	// without any labels (or one whose operator wants to retire
	// labels) renders an identical plist. tart-kubelet treats an
	// absent flag as "operator-managed labels = ∅" and drops any
	// labels it previously set, giving us a clean retire path.
	//
	// k=v,k=v,... form (kubelet's --node-labels convention).
	// Sorted for deterministic plist rendering — otherwise map
	// iteration order would dirty the host fingerprint and
	// trigger needless plist rewrites.
	nodeLabelsArg := ""
	if len(cfg.NodeLabels) > 0 {
		keys := make([]string, 0, len(cfg.NodeLabels))
		for k := range cfg.NodeLabels {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		pairs := make([]string, 0, len(keys))
		for _, k := range keys {
			pairs = append(pairs, fmt.Sprintf("%s=%s", k, cfg.NodeLabels[k]))
		}
		nodeLabelsArg = fmt.Sprintf("\n    <string>--node-labels=%s</string>", strings.Join(pairs, ","))
	}
	// Switch tart-kubelet's NodeIP resolution to the Tailscale CLI
	// whenever the operator wired Tailscale into this host. Without
	// the flag kubelet would pick the first non-loopback interface,
	// which on a Scaleway Mac mini is the public IP — Pods' PodIP
	// rewrite would then advertise an unauthenticated host:port to
	// the cluster scrapers, defeating the tailnet boundary. We gate
	// on the auth key (not just the pkg) so a chart bring-up where
	// the key hasn't been provisioned yet falls back cleanly rather
	// than wedging kubelet on a missing `tailscale ip` lookup.
	nodeIPSourceArg := ""
	if len(cfg.TailscaleBinaries) > 0 && cfg.TailscaleAuthKey != "" {
		nodeIPSourceArg = "\n    <string>--node-ip-source=tailscale</string>"
	}
	// providerID binds the Node to its CAPI Machine. Rendered as a flag so
	// freshly-provisioned and re-rolled nodes self-bind without a manual
	// `kubectl patch node ... providerID`. Empty (e.g. before the server
	// is ordered) omits it; tart-kubelet then leaves spec.providerID unset
	// and a later reconcile re-renders the plist once it's known.
	providerIDArg := ""
	if cfg.ProviderID != "" {
		providerIDArg = fmt.Sprintf("\n    <string>--provider-id=%s</string>", cfg.ProviderID)
	}
	// Builder-fleet hosts never have Pods scheduled but bake images with
	// a host-level Packer/`tart` process. tart-kubelet's orphan-VM GC
	// treats every local VM not backed by a Pod as collectable, so it
	// would reap the in-flight build VM mid-`tart push` (the push then
	// fails at the NVRAM layer with `nvram.bin doesn't exist`). Disable
	// the GC there; the image-bake workflow reclaims its own Tart disk.
	//
	// GHActionsRunner != nil identifies a builder on the bootstrap path;
	// DisableVMGC carries the same intent on the drift-update path, which
	// re-renders the plist without re-resolving the runner config (see
	// the field comment). Either is sufficient.
	disableVMGCArg := ""
	if cfg.GHActionsRunner != nil || cfg.DisableVMGC {
		disableVMGCArg = "\n    <string>--disable-vm-gc</string>"
	}
	vncRelayHostArg := ""
	if cfg.VNCRelayHost != "" {
		vncRelayHostArg = fmt.Sprintf("\n    <string>--vnc-relay-host=%s</string>", cfg.VNCRelayHost)
	}
	vncRelayPortArg := ""
	if cfg.VNCRelayPort > 0 {
		vncRelayPortArg = fmt.Sprintf("\n    <string>--vnc-relay-port=%d</string>", cfg.VNCRelayPort)
		// Only rendered above 1 so a single-guest host's plist is
		// byte-identical to what it rendered before the range existed
		// and the fleet doesn't drift for a no-op flag.
		if cfg.VNCRelayPortCount > 1 {
			vncRelayPortArg += fmt.Sprintf("\n    <string>--vnc-relay-port-count=%d</string>", cfg.VNCRelayPortCount)
		}
	}
	if cfg.SandboxPortRelayPort > 0 {
		vncRelayPortArg += fmt.Sprintf("\n    <string>--sandbox-port-relay-port=%d</string>", cfg.SandboxPortRelayPort)
	}
	// Same rule, and the threshold is 1 rather than 0 because that is
	// tart-kubelet's own default: a single-guest host resolves this to
	// 1, and rendering it explicitly would say nothing while changing
	// the fleet-wide config hash — drifting every existing mini to push
	// a flag that does not alter behaviour.
	minGoldensKeptArg := ""
	if cfg.MinGoldensKept > defaultMinGoldensKept {
		minGoldensKeptArg = fmt.Sprintf("\n    <string>--min-goldens-kept=%d</string>", cfg.MinGoldensKept)
	}
	// Turn on cache volumes when the fleet provisioned a runner-cache volume.
	// --runner-cache-root points at the auto-mounted quota volume.
	runnerCacheArg := ""
	if cfg.RunnerCacheVolumeGiB > 0 {
		runnerCacheArg = fmt.Sprintf("\n    <string>--runner-cache-root=%s</string>", runnerCacheMountPoint)
		runnerCacheArg += fmt.Sprintf("\n    <string>--runner-cache-budget-gib=%d</string>", cfg.RunnerCacheVolumeGiB)
		if cfg.CustomCacheURL != "" {
			runnerCacheArg += fmt.Sprintf("\n    <string>--custom-cache-url=%s</string>\n    <string>--custom-cache-namespace=%s</string>\n    <string>--custom-cache-service-account=%s</string>", xmlEscape(cfg.CustomCacheURL), xmlEscape(cfg.CustomCacheNamespace), xmlEscape(cfg.CustomCacheServiceAccount))
			if cfg.ActionsCacheStoreURL != "" {
				runnerCacheArg += fmt.Sprintf("\n    <string>--actions-cache-store=%s</string>", xmlEscape(cfg.ActionsCacheStoreURL))
			}
			if cfg.BlockCacheVolumes {
				runnerCacheArg += "\n    <string>--block-cache-volumes</string>"
			}
		}
	}
	// The guard protects every guest, with or without the caches.
	vmNetworkGuardArg := ""
	if cfg.VMNetworkGuard != "" {
		vmNetworkGuardArg = fmt.Sprintf("\n    <string>--vm-network-guard=%s</string>", xmlEscape(cfg.VMNetworkGuard))
	}
	imageMirrorArgs := ""
	for _, mirror := range cfg.ImageMirrors {
		imageMirrorArgs += fmt.Sprintf("\n    <string>--image-mirror=%s</string>", xmlEscape(mirror))
	}
	if cfg.ImageMirrorOnly && len(cfg.ImageMirrors) > 0 {
		imageMirrorArgs += "\n    <string>--image-mirror-only</string>"
	}
	// Run tart-kubelet as the SSH user (m1). Apple's
	// Virtualization.framework requires the calling process to be the
	// same user that holds the live GUI console session — Tart's
	// "Failed to get current host key" otherwise. The auto-login we
	// configured in `EnableAutoLogin` puts m1 on the console at boot;
	// matching the launchd job's UserName lines tart up with that
	// session.
	return fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>dev.tuist.tart-kubelet</string>
  <key>UserName</key>
  <string>%[5]s</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/local/bin/tart-kubelet</string>
    <string>--node-name=%[1]s</string>
    <string>--kubeconfig=/etc/tart-kubelet/kubeconfig</string>
    <string>--host-cpu=%[2]d</string>
    <string>--host-memory-mb=%[3]d</string>
    <string>--max-pods=%[4]d</string>%[6]s%[7]s%[8]s%[9]s%[10]s%[11]s%[12]s%[13]s%[14]s
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>/var/log/tart-kubelet.log</string>
  <key>StandardErrorPath</key><string>/var/log/tart-kubelet.log</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>HOME</key><string>/Users/%[5]s</string>
    <key>PATH</key><string>/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
</dict>
</plist>
`, cfg.NodeName, cpu, mem, maxPods, user, nodeLabelsArg, nodeIPSourceArg, providerIDArg, disableVMGCArg, vncRelayHostArg, vncRelayPortArg, runnerCacheArg+vmNetworkGuardArg, minGoldensKeptArg, imageMirrorArgs)
}

func shellQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

// HostKeyState wires SSH dials to the persisted-fingerprint TOFU
// flow. The same instance is shared across WaitForSSH retries and the
// real dial: when we capture a fingerprint on a probe dial the real
// dial verifies against it, so an attacker can't inject a different
// host key between the two.
type HostKeyState struct {
	mu       sync.Mutex
	expected string // empty until first observation; persisted by caller
	captured string // SHA256 of the key the host actually presented
}

// ErrHostKeyMismatch is returned by the host-key callback when the host
// presents a key that differs from the operator's pinned fingerprint. Callers
// that adopt boxes from a reinstall-on-release pool match against it (errors.Is)
// to re-TOFU during bootstrap: a freshly-claimed box can be reimaged after its
// key was pinned, legitimately rotating the host key.
var ErrHostKeyMismatch = errors.New("host key fingerprint mismatch")

func NewHostKeyState(known string) *HostKeyState {
	return &HostKeyState{expected: known}
}

// Observed returns the fingerprint the host actually presented during
// the dial, or the expected value if the dial never happened. The
// controller persists this so the next reconcile starts with a known
// host.
func (h *HostKeyState) Observed() string {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.captured != "" {
		return h.captured
	}
	return h.expected
}

func (h *HostKeyState) Callback() ssh.HostKeyCallback {
	return func(_ string, _ net.Addr, key ssh.PublicKey) error {
		got := ssh.FingerprintSHA256(key)
		h.mu.Lock()
		defer h.mu.Unlock()
		// Mid-bootstrap rotation guard: any state that has already
		// observed a key requires every subsequent observation to
		// match it. Without this, two dials in a single bootstrap
		// (probe + real) could see different keys and the second
		// would silently TOFU over the first.
		if h.captured != "" && h.captured != got {
			return fmt.Errorf("host key fingerprint changed mid-bootstrap: previously %s, now %s", h.captured, got)
		}
		// Persisted-fingerprint verification. When the operator
		// already knows what key to expect (Secret carries
		// host-fingerprint from a prior reconcile), refuse anything
		// else regardless of TOFU state.
		if h.expected != "" && got != h.expected {
			return fmt.Errorf("%w: expected %s, got %s", ErrHostKeyMismatch, h.expected, got)
		}
		h.captured = got
		return nil
	}
}

// sshPort is the port every dial targets.
var sshPort = "22"

// sshHandshakeTimeout bounds the SSH version exchange, key exchange and auth
// after the TCP connect.
var sshHandshakeTimeout = 30 * time.Second

// hostConfigUpdateTimeout bounds one UpdateTartKubelet. A full update uploads
// a few binaries and waits at most a couple of minutes on the host, so this
// only ever cuts off a host that has stopped answering.
var hostConfigUpdateTimeout = 15 * time.Minute

func Dial(ip, user string, signer ssh.Signer, hk *HostKeyState) (*ssh.Client, error) {
	return DialAuth(ip, user, []ssh.AuthMethod{ssh.PublicKeys(signer)}, hk)
}

// DialAuth is Dial parameterised over the auth method list. Use it
// when the caller wants something other than a single in-process
// signer, e.g. SSH agent auth where the keys live in 1Password and
// the agent socket signs on demand. Same host-key TOFU semantics as
// Dial.
//
// ClientConfig.Timeout covers only the TCP connect. launchd owns a Mac mini's
// :22 and accepts the connection before sshd runs, so a wedged host completes
// TCP and never sends a banner; the handshake gets its own deadline.
func DialAuth(ip, user string, auth []ssh.AuthMethod, hk *HostKeyState) (*ssh.Client, error) {
	cfg := &ssh.ClientConfig{
		User:            user,
		Auth:            auth,
		HostKeyCallback: hk.Callback(),
		Timeout:         15 * time.Second,
	}
	addr := net.JoinHostPort(ip, sshPort)
	conn, err := net.DialTimeout("tcp", addr, cfg.Timeout)
	if err != nil {
		return nil, err
	}
	if err := conn.SetDeadline(time.Now().Add(sshHandshakeTimeout)); err != nil {
		_ = conn.Close()
		return nil, err
	}
	c, chans, reqs, err := ssh.NewClientConn(conn, addr, cfg)
	if err != nil {
		_ = conn.Close()
		return nil, err
	}
	if err := conn.SetDeadline(time.Time{}); err != nil {
		_ = c.Close()
		return nil, err
	}
	return ssh.NewClient(c, chans, reqs), nil
}

func WaitForSSH(ctx context.Context, ip, user string, signer ssh.Signer, hk *HostKeyState) error {
	return WaitForSSHAuth(ctx, ip, user, []ssh.AuthMethod{ssh.PublicKeys(signer)}, hk)
}

// WaitForSSHAuth is WaitForSSH parameterised over the auth method
// list. Same semantics as DialAuth.
func WaitForSSHAuth(ctx context.Context, ip, user string, auth []ssh.AuthMethod, hk *HostKeyState) error {
	deadline := time.Now().Add(5 * time.Minute)
	for {
		if time.Now().After(deadline) {
			return fmt.Errorf("SSH not available after 5m at %s", ip)
		}
		client, err := DialAuth(ip, user, auth, hk)
		if err == nil {
			client.Close()
			return nil
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(10 * time.Second):
		}
	}
}

// EnablePasswordlessSudo writes a sudoers.d entry for the SSH user. We
// authenticate the initial sudo with the SSH user's password supplied
// by the caller; subsequent sudo calls don't need it.
//
// Pre-ordered hosts that sat in the pool longer than Scaleway's
// password-disclosure window won't have a usable password — for those
// the operator is expected to seed /etc/sudoers.d/<user>-nopasswd by
// hand via the prepare-fleet-host script. With no password to feed sudo,
// hammering `sudo -S` every reconcile would consume PAM failure-tally
// slots and lock the account in a loop the controller can never
// escape (the lockout outlives the controller's retry window because
// every retry re-arms it). When we don't have a password to use,
// bail safely so the lockout can drain naturally and the operator's
// out-of-band prep can land.
//
// File-existence check still short-circuits the common case where
// the operator already staged the sudoers entry before adoption.
func EnablePasswordlessSudo(ctx context.Context, client *ssh.Client, user, password string) error {
	if password == "" {
		// Idempotency-only path: if the sudoers file is there, fine;
		// if not, return without touching PAM so we don't ramp the
		// lockout counter on every reconcile.
		check := fmt.Sprintf(`test -f /etc/sudoers.d/%[1]s-nopasswd`, user)
		return RunCommand(ctx, client, check)
	}
	script := fmt.Sprintf(`set -euo pipefail
if [ -f /etc/sudoers.d/%[1]s-nopasswd ]; then exit 0; fi
echo '%[2]s' | sudo -S tee /etc/sudoers.d/%[1]s-nopasswd > /dev/null <<EOF
%[1]s ALL=(ALL) NOPASSWD: ALL
EOF
sudo chmod 440 /etc/sudoers.d/%[1]s-nopasswd
`, user, password)
	return RunCommand(ctx, client, script)
}

// ensureUserPassword, which Run calls only with ResetUserPassword, gives
// the SSH user the operator's password when its password is a different one
// and macOS lets root replace it, which is only while the user holds no
// secure token. That is the state the fleet MDM
// leaves a Mac in, since it creates the account with a throwaway password
// (infra/mdm/README.md, "Service account password"), so the shared
// password reaches the host over this SSH session instead of in an MDM
// command. The bootstrap pkg's NOPASSWD sudoers entry is what lets the
// session reach root without knowing the old password. A host whose password
// already matches is left alone: every host enrolled while the MDM still
// sent the fleet password, and every host a provider install set up.
//
// It runs before EnableAutoLogin, whose kcpassword is the password the user
// must have, and before any login gives the user a secure token. A host whose
// user has a token and another password is refused: a reset without the old
// password would leave the token on the old one.
//
// The password arrives on stdin; dscl only takes it as an argument, so it is
// in dscl's argv for the moment each call runs, on a host that has no other
// workload yet.
func ensureUserPassword(ctx context.Context, client *ssh.Client, user, password string) error {
	if password == "" {
		return nil
	}
	return RunCommandWithStdin(ctx, client, ensureUserPasswordScript(user), strings.NewReader(password+"\n"))
}

func ensureUserPasswordScript(user string) string {
	return fmt.Sprintf(`set -eu
IFS= read -r pw
if dscl /Local/Default -authonly %[1]s "$pw" >/dev/null 2>&1; then
  exit 0
fi
token="$(sysadminctl -secureTokenStatus %[1]s 2>&1 || true)"
case "$token" in
  *"Secure token is DISABLED"*) ;;
  *)
    echo "the user's password is not the operator's, and macOS cannot reset it without the old one: $token" >&2
    exit 1
    ;;
esac
sudo -n dscl . -passwd /Users/%[1]s "$pw"
if ! dscl /Local/Default -authonly %[1]s "$pw" >/dev/null 2>&1; then
  echo "the user's password still does not match after the reset" >&2
  exit 1
fi
`, shellQuote(user))
}

// EnableAutoLogin sets the macOS auto-login flag so a desktop session
// exists at boot. Tart's Virtualization.framework requires a live
// console session — without this, every `tart run` returns
// "Virtualization is not available because no graphic console is
// available".
//
// macOS implements auto-login via:
//   - /etc/kcpassword (XOR-encoded password with Apple's well-known key)
//   - com.apple.loginwindow.autoLoginUser preference
//
// autoLoginScript renders the auto-login setup. Split out of EnableAutoLogin
// so its content is assertable without an SSH session: the sealed-marker
// check inside it is a hardcoded constant that has to stay in step with
// encodeKCPassword, and it must not reacquire a dependency on Xcode Command
// Line Tools, which a rack host does not have.
func autoLoginScript(user, password string) string {
	encoded := encodeKCPassword(password)
	return fmt.Sprintf(`set -euo pipefail
echo '%[2]s' | base64 -d | sudo tee /etc/kcpassword > /dev/null
sudo chmod 600 /etc/kcpassword
sudo defaults write /Library/Preferences/com.apple.loginwindow autoLoginUser '%[1]s'
sudo launchctl kickstart -k system/com.apple.loginwindow 2>/dev/null || true
# Wait for the Aqua session to come up. loginwindow respawn typically
# takes <2s; 30s is generous. If it still doesn't appear we still
# proceed to the kcpassword verification below before failing — the
# Aqua check is best-effort because launchctl's session inspection
# semantics vary between macOS releases.
session_up=0
for i in $(seq 1 30); do
  if sudo launchctl print "gui/$(id -u '%[1]s')" 2>/dev/null | grep -q 'session = Aqua'; then
    session_up=1
    break
  fi
  sleep 1
done

# Verify /etc/kcpassword wasn't replaced by macOS Tahoe's "<sealed>"
# marker. When the password we wrote doesn't actually match the
# user's, loginwindow rejects the auto-login attempt and overwrites
# /etc/kcpassword with the XOR-encoded literal string "<sealed>"
# (8 bytes + 3 NUL padding = 11 bytes total). Bootstrap silently
# completes but every subsequent reboot fails to bring up an Aqua
# session — Tart can't start guests, all runner pods hit
# TartCreateFailed indefinitely.
#
# Compared as CIPHERTEXT rather than XOR-decoded, which is the same
# test done with tools every macOS has. Apple's key is fixed and so is
# the marker, so "<sealed>" always encodes to these 8 bytes; matching
# them is equivalent to decoding and checking the prefix.
#
# This used to decode with /usr/bin/python3. That is a Command Line
# Tools SHIM, not an interpreter: on a host without Xcode it exits
# non-zero with "xcode-select: error: No developer tools were found",
# which set -e turned into a bootstrap failure that named auto-login
# and said nothing about the real cause. Rented images ship Xcode so
# this never surfaced there; an MDM-provisioned rack host does not, and
# it failed all 8 attempts on the alder prototype (2026-09-09). od is in
# the base system and needs no developer tools.
#
# A match exits 1, which propagates via set -e and fails the bootstrap
# loudly, so the operator fixes the password drift before the host
# ships.
if [ "$(sudo od -An -v -tx1 -N 8 /etc/kcpassword 2>/dev/null | tr -d ' \n')" = "41fa3742bed9b9d4" ]; then
  echo "kcpassword replaced by macOS with the <sealed> marker: the stored password does not match this host's actual password for '%[1]s'" >&2
  exit 1
fi

if [ "$session_up" = "0" ]; then
  echo "WARN: Aqua session for %[1]s did not appear after loginwindow kick; bootstrap restarts the host to apply auto-login"
fi
`, user, encoded)
}

func EnableAutoLogin(ctx context.Context, client *ssh.Client, user, password string) error {
	// No password to XOR into /etc/kcpassword means we'd write a
	// broken kcpassword (just the cipher key with no plaintext under
	// it) and macOS would silently fail to auto-login the user. That
	// path is hit on adopted pool hosts where Scaleway no longer
	// surfaces the bootstrap password; the operator is expected to
	// stage `/etc/kcpassword` + autoLoginUser by hand as part of the
	// prep-script flow. Bail before doing damage.
	if password == "" {
		return nil
	}
	// Stage the binary kcpassword via base64 to avoid TTY issues.
	//
	// Why we kick loginwindow at the end:
	// On headless Apple Silicon Mac minis (Scaleway, AWS EC2 Mac, etc.)
	// macOS's loginwindow at boot does NOT honor the auto-login
	// preference unless a display device is attached — so the system
	// boots, the console stays at the root user, and no Aqua (GUI)
	// session for the auto-login user comes up. Apple's
	// Virtualization.framework refuses to start macOS guests in that
	// state ("Failed to get current host key" / VZErrorDomain Code=-9),
	// which means tart-kubelet's `tart run` fails on every pod even
	// after Tart and the kubelet are correctly installed.
	//
	// `launchctl kickstart -k system/com.apple.loginwindow` is the
	// modern way to do this and handles both cases uniformly:
	//   * loginwindow IS running: SIGTERM the existing instance and
	//     respawn it.
	//   * loginwindow is NOT running: just spawn it.
	// `killall -HUP loginwindow` (the previous approach) exits 1 with
	// "No matching processes were found" when loginwindow is missing,
	// which is the state we land in if the host had loginwindow exit
	// via SIGHUP earlier (launchd's policy is to not auto-respawn
	// after SIGHUP for a console-bound daemon). kickstart talks to
	// launchd's service registry directly so the missing-process case
	// is a clean start, not an error.
	script := autoLoginScript(user, password)
	return RunCommand(ctx, client, script)
}

// DisableIdleSleep stops macOS from tearing the user's Aqua session
// down out from under tart-kubelet. Apple's Virtualization framework
// needs the auto-login user to hold a live console session at the
// moment of `tart run`; if the host idle-sleeps, the screensaver
// triggers an auto-logout, or display-sleep flushes WindowServer,
// the session goes away and every subsequent VM start fails with
// `VZErrorDomain Code=-9 / Failed to create new HostKey` until
// something kicks loginwindow again. tart-kubelet has a runtime
// preflight that re-establishes the session on demand, but
// preventing the teardown in the first place avoids the sub-30s
// reanimation latency on every cold-start Pod and keeps the kubelet
// from spamming sudo against loginwindow under load.
//
// Settings applied:
//   - `pmset -a sleep 0 displaysleep 0 disksleep 0`: disable host
//     idle sleep + display blank-out + disk spindown. These are
//     `-a` (all power sources) because Mac mini servers are AC-only
//     but we don't trust the default profile selection.
//   - `com.apple.screensaver idleTime 0`: disable the screensaver.
//     Without this, even with `displaysleep 0`, the screensaver
//     timer fires and (depending on host policy) can trigger
//     auto-logout.
//   - `com.apple.screensaver askForPassword 0`: don't lock the
//     screen. Locking destroys the GUI/Aqua session in the same way
//     a logout does on Tahoe.
//   - `com.apple.autologout.AutoLogOutDelay 0`: disable auto-logout
//     after inactivity. This is the policy Apple uses for managed
//     fleets; off-by-default on consumer Macs but Scaleway-baked
//     macOS images sometimes ship with it on.
//
// Idempotent: every call writes the same values regardless of prior
// state. Failures here are fatal because there's no point shipping
// a host that will silently fall over an hour after bootstrap.
func DisableIdleSleep(ctx context.Context, client *ssh.Client) error {
	script := `set -euo pipefail
sudo pmset -a sleep 0 displaysleep 0 disksleep 0
sudo defaults write /Library/Preferences/com.apple.screensaver idleTime -int 0
sudo defaults write /Library/Preferences/com.apple.screensaver askForPassword -int 0
sudo defaults write /Library/Preferences/.GlobalPreferences com.apple.autologout.AutoLogOutDelay -int 0
`
	return RunCommand(ctx, client, script)
}

func installCommandLineTools(ctx context.Context, client *ssh.Client) error {
	return RunCommand(ctx, client, renderCommandLineToolsScript())
}

// renderCommandLineToolsScript installs Apple's Command Line Tools when the host
// has no working git. A rack host has none: /usr/bin/git is only a shim there.
// tart-kubelet builds cached checkouts with it and keeps them off without it.
// softwareupdate offers the tools only while the install-on-demand marker
// exists. The step never fails the bootstrap; a host without the tools runs
// jobs exactly as before.
func renderCommandLineToolsScript() string {
	return `set -uo pipefail
# Without the tools, /usr/bin/git is a stub that asks a GUI to install them.
if xcode-select -p >/dev/null 2>&1 && /usr/bin/git --version >/dev/null 2>&1; then
  exit 0
fi
marker=/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress
sudo touch "$marker"
label="$(softwareupdate --list 2>/dev/null | sed -n 's/^\* Label: \(Command Line Tools.*\)$/\1/p' | tail -n 1)"
if [ -n "$label" ]; then
  sudo softwareupdate --install "$label" --agree-to-license >/dev/null 2>&1 || echo "command line tools install failed" >&2
else
  echo "command line tools not offered by softwareupdate" >&2
fi
sudo rm -f "$marker"
exit 0
`
}

func installSoftwareUpdatePolicy(ctx context.Context, client *ssh.Client) error {
	return RunCommand(ctx, client, renderSoftwareUpdatePolicyScript())
}

// renderSoftwareUpdatePolicyScript stops macOS from downloading or installing
// OS updates, Background Security Improvements (SplatEnabled) and critical
// updates on its own. Update checks and system data files (XProtect,
// Gatekeeper) stay on. OS changes happen in operator-run waves.
func renderSoftwareUpdatePolicyScript() string {
	return `set -euo pipefail
sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticCheckEnabled -bool true
sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticDownload -bool false
sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool false
sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate SplatEnabled -bool false
sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate CriticalUpdateInstall -bool false
sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate ConfigDataInstall -bool true
`
}

// setupAssistantSkipItems are the Setup Assistant panes the auto-login user
// never sees. macOS ignores keys it does not know.
var setupAssistantSkipItems = []string{
	"Accessibility", "AppleID", "Appearance", "AppStore", "Biometric",
	"Diagnostics", "FileVault", "iCloudDiagnostics", "iCloudStorage",
	"Intelligence", "Location", "OSShowcase", "Privacy", "ScreenTime", "Siri",
	"SoftwareUpdate", "TermsOfAddress", "TOS", "UnlockWithWatch",
	"UpdateCompleted", "Welcome",
}

var setupAssistantSeenFlags = []string{
	"DidSeeAccessibility", "DidSeeActivationLock", "DidSeeAppStore",
	"DidSeeAppearanceSetup", "DidSeeApplePaySetup", "DidSeeCloudSetup",
	"DidSeeLockdownMode", "DidSeePrivacy", "DidSeeScreenTime",
	"DidSeeSiriSetup", "DidSeeSyncSetup", "DidSeeSyncSetup2",
	"DidSeeTermsOfAddress", "DidSeeTouchIDSetup",
	"DidSeeiCloudLoginForStorageServices",
}

var setupAssistantSeenProductVersions = []string{
	"DidSeeNewFeaturesProductVersion", "LastSeenCloudProductVersion",
	"LastSeenDiagnosticsProductVersion", "LastSeenIntelligenceProductVersion",
	"LastSeenSiriProductVersion", "LastSeenSyncProductVersion",
	"LastSeeniCloudStorageServicesProductVersion",
}

func installSetupAssistantSuppression(ctx context.Context, client *ssh.Client, cfg Config) error {
	return RunCommand(ctx, client, renderSetupAssistantScript(cfg))
}

// renderSetupAssistantScript keeps Setup Assistant out of the auto-login
// session (cfg.SSHUser, see EnableAutoLogin). The seen flags carry the running
// OS version and lapse at the next OS update; SkipSetupItems does not. The
// managed copies are plain files because ManagedClient, not cfprefsd, writes
// /Library/Managed Preferences.
func renderSetupAssistantScript(cfg Config) string {
	var plist strings.Builder
	plist.WriteString(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>SkipSetupItems</key>
  <array>
`)
	for _, item := range setupAssistantSkipItems {
		fmt.Fprintf(&plist, "    <string>%s</string>\n", xmlEscape(item))
	}
	plist.WriteString("  </array>\n</dict>\n</plist>\n")

	return fmt.Sprintf(`set -euo pipefail
AUTOLOGIN_USER=%[1]s
sudo mkdir -p "/Library/Managed Preferences/$AUTOLOGIN_USER"
sudo chmod 755 "/Library/Managed Preferences" "/Library/Managed Preferences/$AUTOLOGIN_USER"
for plist in "/Library/Managed Preferences/com.apple.SetupAssistant.managed.plist" "/Library/Managed Preferences/$AUTOLOGIN_USER/com.apple.SetupAssistant.managed.plist"; do
  sudo tee "$plist" >/dev/null <<'SKIPITEMS'
%[2]sSKIPITEMS
  sudo chown root:wheel "$plist"
  sudo chmod 644 "$plist"
done
sudo defaults write /Library/Preferences/com.apple.SetupAssistant.managed SkipSetupItems -array %[3]s
sudo -u "$AUTOLOGIN_USER" defaults write com.apple.SetupAssistant.managed SkipSetupItems -array %[3]s

PRODUCT_VERSION="$(sw_vers -productVersion)"
BUILD_VERSION="$(sw_vers -buildVersion)"
mark_seen() {
  for key in %[4]s; do
    "$@" "$key" -bool true
  done
  for key in %[5]s; do
    "$@" "$key" -string "$PRODUCT_VERSION"
  done
  "$@" LastSeenBuddyBuildVersion -string "$BUILD_VERSION"
}
mark_seen sudo defaults write /Library/Preferences/com.apple.SetupAssistant
mark_seen sudo -u "$AUTOLOGIN_USER" defaults write com.apple.SetupAssistant
`,
		shellQuote(cfg.SSHUser),
		plist.String(),
		strings.Join(setupAssistantSkipItems, " "),
		strings.Join(setupAssistantSeenFlags, " "),
		strings.Join(setupAssistantSeenProductVersions, " "),
	)
}

// kcpasswordKey is Apple's well-known XOR cipher used to obfuscate
// the auto-login password in /etc/kcpassword. Not security; just
// unicode/locale safety.
var kcpasswordKey = []byte{0x7d, 0x89, 0x52, 0x23, 0xd2, 0xbc, 0xdd, 0xea, 0xa3, 0xb9, 0x1f}

func encodeKCPassword(password string) string {
	src := []byte(password)
	// Pad to next multiple of len(key) with NULs (matches Apple's behavior).
	pad := len(kcpasswordKey) - (len(src) % len(kcpasswordKey))
	for i := 0; i < pad; i++ {
		src = append(src, 0)
	}
	for i := range src {
		src[i] ^= kcpasswordKey[i%len(kcpasswordKey)]
	}
	// base64 for transport via SSH stdin.
	return b64(src)
}

// installVMEgressFirewall configures pfctl rules that drop egress
// from the host's vmnet bridge to cluster-private destinations
// (RFC1918 ranges) while allowing public-internet egress. Tart
// VMs attach to vmnet (Apple's bridged-NAT networking for
// Virtualization.framework) and inherit IPs in the 192.168.64.0/22
// range; without these rules the customer-controlled workload
// inside the VM can reach the K8s Pod/Service network, other
// Mac minis on the same cluster's host network, and any RFC1918
// peer the host can route to.
//
// The runner-namespace NetworkPolicy explicitly cannot help here:
// vmnet bridges packets onto the host's L2 before they touch the
// CNI's iptables chains, so Pod-level policies never see VM
// traffic. The packet filter on the host is the only enforcement
// point.
//
// What the rules allow:
//   - vmnet→public internet egress (DNS, GitHub API, package
//     registries) — the only thing the runner actually needs.
//   - vmnet→vmnet local subnet (one-VM-per-host today; this is
//     a no-op but avoids accidental breakage if we ever bin-pack).
//
// What the rules block:
//   - vmnet→10.0.0.0/8 (typical Pod/Service CIDRs, K8s control
//     plane, intra-VPC peers).
//   - vmnet→172.16.0.0/12 (alt Pod CIDR space, some VPNs).
//   - vmnet→169.254.0.0/16 (cloud metadata endpoints — VMs must
//     never reach the host's IMDS, that's a credential leak).
//
// Why 192.168.0.0/16 isn't blocked wholesale: vmnet itself is on
// 192.168.x. Blocking the entire /16 would also drop intra-VM
// traffic and SSH from the operator network if that ever lives
// on 192.168. Since cluster CIDRs in production are 10.x, the
// blocklist is precise rather than maximal.
//
// One optional carve-out punches through the blocklist: when
// cfg.VMKuraEgressCIDR is set, VMs may reach that CIDR (the
// cluster's Service CIDR, advertised to the host over the tailnet
// by the cluster-side subnet router) on the Kura cache port
// (4000, co-hosted HTTP + gRPC),
// plus — when cfg.VMClusterDNSIP is set — the kube-dns
// ClusterIP on 53 so `*.svc.cluster.local` names resolve inside the
// VM. pf is first-match-wins across `quick` rules, so the pass
// lines render BEFORE the block lines. The inputs are validated as
// CIDR/IP literals before being rendered into the root-owned pf
// anchor (they come from operator flags, but a parse gate keeps a
// chart typo from producing an unparseable — or worse, creative —
// ruleset).
//
// A rack host also passes cfg.VMCacheGatewayCIDRs on 443: the rack's cache
// gateways on its own segment, translated by the VM NAT's default-route leg.
//
// The carve-out needs a second half: NAT. vmnet's built-in NAT only
// translates VM egress toward the default-route interface, so
// packets the host forwards into the tailscale utun keep their
// 192.168.64.x source — pf passes them (observed: pass-rule
// counters increment) but Tailscale's source filtering drops
// foreign-source packets and replies can never route back. A pf
// `nat` rule translates VM→cluster traffic to the host's tailnet
// address. Translation rules must land in pf's translation slot,
// which is ordered before all filter rules — appending a
// `nat-anchor` to /etc/pf.conf would violate that order, so the
// rule is loaded into a `com.apple/tuist.vmnat` sub-anchor instead:
// the stock pf.conf's `nat-anchor "com.apple/*"` line evaluates it
// at the right point. The tailscale utun device number can change
// across daemon restarts, so a small re-arm script re-derives the
// interface from the routing table and reloads the rule; a
// StartInterval LaunchDaemon keeps it converged (the rule load is
// idempotent and pfctl swaps anchor contents atomically).
//
// Idempotent: writes the same anchor file on every call. Enables
// pf if not already enabled. The launchd plist re-loads the
// rules on every boot so a reboot doesn't drop the filter.
func installVMEgressFirewall(ctx context.Context, client *ssh.Client, cfg Config) error {
	script, err := renderVMEgressFirewallScript(cfg)
	if err != nil {
		return err
	}
	if err := RunCommand(ctx, client, script); err != nil {
		return err
	}
	if cfg.VMKuraEgressCIDR == "" && cfg.VMCachePNCIDR == "" && len(cfg.VMCacheGatewayCIDRs) == 0 {
		return nil
	}
	return RunCommand(ctx, client, renderVMNATScript(cfg))
}

// renderVMEgressFirewallScript builds the pf-anchor install script. It
// validates the carve-out CIDRs/IP as IPv4 literals and fails closed on
// a bad value (a chart typo must never produce an unparseable — or
// creative — ruleset), which is why it returns an error. Folded into the
// host config hash so a carve-out values change re-pushes the filter.
func renderVMEgressFirewallScript(cfg Config) (string, error) {
	carveOut := ""
	if cfg.VMKuraEgressCIDR != "" {
		ip, _, err := net.ParseCIDR(cfg.VMKuraEgressCIDR)
		if err != nil || ip.To4() == nil {
			return "", fmt.Errorf("vm kura egress cidr %q is not an IPv4 CIDR: %v", cfg.VMKuraEgressCIDR, err)
		}
		carveOut = fmt.Sprintf(`
# Runner-cache carve-out: VMs may dial the cluster's Kura cache
# Service ClusterIPs (4000, co-hosted HTTP + gRPC) — and, when wired,
# cluster DNS on 53 — through the host's tailnet route. These pass
# rules are evaluated before the block rules below (first 'quick'
# match wins). Per-account isolation is Kura's app-layer JWT tenant
# check, mirroring the Linux runner namespace's NetworkPolicy
# carve-out.
pass out quick proto tcp from <vm_sources> to %s port 4000 keep state
`, cfg.VMKuraEgressCIDR)

		if cfg.VMClusterDNSIP != "" {
			dnsIP := net.ParseIP(cfg.VMClusterDNSIP)
			if dnsIP == nil || dnsIP.To4() == nil {
				return "", fmt.Errorf("vm cluster dns ip %q is not an IPv4 address", cfg.VMClusterDNSIP)
			}
			carveOut += fmt.Sprintf(`pass out quick proto { tcp, udp } from <vm_sources> to %s port 53 keep state
`, cfg.VMClusterDNSIP)
		}
	} else if cfg.VMClusterDNSIP != "" {
		return "", fmt.Errorf("vm cluster dns ip set without vm kura egress cidr; refusing a DNS-only carve-out")
	}

	if cfg.VMCachePNCIDR != "" {
		ip, _, err := net.ParseCIDR(cfg.VMCachePNCIDR)
		if err != nil || ip.To4() == nil {
			return "", fmt.Errorf("vm cache pn cidr %q is not an IPv4 CIDR: %v", cfg.VMCachePNCIDR, err)
		}
		carveOut += fmt.Sprintf(`
# Runner-cache Private Network carve-out: VMs dial the kura node pool on
# the Scaleway Private Network. Dispatch hands out the regional gateway's
# HTTPS hostname, which resolves to its PN address (443), and jobs handed
# the former node-address URL dial per-account NodePorts (30000:32767,
# Kubernetes' default range). The kura-side NetworkPolicies admit only
# this subnet, and Kura's app-layer JWT tenant check is the per-account
# boundary.
pass out quick proto tcp from <vm_sources> to %s port { 443, 30000:32767 } keep state
`, cfg.VMCachePNCIDR)
	}

	if len(cfg.VMCacheGatewayCIDRs) > 0 {
		carveOut += `
# Rack runner-cache gateway carve-out: VMs dial the rack's Kura gateways
# over HTTPS on the segment the host sits on. Kura's app-layer JWT
# tenant check is the per-account boundary.
`
		for _, cidr := range cfg.VMCacheGatewayCIDRs {
			ip, _, err := net.ParseCIDR(cidr)
			if err != nil || ip.To4() == nil {
				return "", fmt.Errorf("vm cache gateway cidr %q is not an IPv4 CIDR: %v", cidr, err)
			}
			carveOut += fmt.Sprintf("pass out quick proto tcp from <vm_sources> to %s port 443 keep state\n", cidr)
		}
	}

	script := `set -euo pipefail

# Idempotent install of the pf anchor file. The anchor namespaces
# our rules under "tuist.runners" so we don't collide with any
# operator-added entries in /etc/pf.conf.
sudo mkdir -p /etc/pf.anchors
sudo tee /etc/pf.anchors/tuist.runners >/dev/null <<'PFCONF'
# Tuist runner VM egress filter.
#
# vmnet places Tart VMs on 192.168.64.0/22 (Apple's documented
# bridged-NAT range). Block customer-workload egress from those
# source IPs to cluster-private destinations; allow everything
# else (public internet is the workload's actual need).
#
# IMPORTANT: rules are evaluated last-match-wins; the explicit
# block lines run AFTER the default pass via the 'quick' keyword.

table <vm_sources> { 192.168.64.0/22 }
table <blocked_dst> { 10.0.0.0/8, 172.16.0.0/12, 169.254.0.0/16 }
@CARVEOUT@
# Drop VM→private destinations at the host edge.
block drop out quick from <vm_sources> to <blocked_dst>

# Belt-and-suspenders: explicitly block the AWS/cloud metadata
# IP even on hosts where the routing table wouldn't normally
# carry it. A static rule survives any future routing changes
# from the cluster operator.
block drop out quick from <vm_sources> to 169.254.169.254
PFCONF

# Manage the anchor block in /etc/pf.conf. Strip-and-append is
# idempotent and convergent, but it has to strip EVERY historical
# form of the block, not just the marker-delimited one.
#
# Hosts provisioned before the markers existed carry a bare,
# un-delimited anchor/load-anchor pair. A marker-only strip left
# that in place and appended a second copy, so loading /etc/pf.conf
# hit "cannot define table vm_sources: Resource busy"
# and rejected the WHOLE ruleset. pf kept serving whatever it had
# loaded before, which no longer carried the stock
# nat-anchor "com.apple/*" line, so the com.apple/tuist.vmnat sub-anchor
# holding the VM NAT rules was never evaluated: cache traffic left
# un-NAT'd with its 192.168.64.x source, the per-instance kura
# NetworkPolicy dropped it at ingress with no RST, and every cache
# request hung until its client timeout. The rules looked perfect in
# the anchor the whole time; nothing consulted them.
#
# Deleting the bare lines as well is safe because the canonical
# block is re-appended immediately below, and this script is folded
# into the host config hash, so editing it re-pushes the filter to
# every host and converges the ones already carrying a duplicate.
sudo sed -i.bak \
  -e '/^# BEGIN tuist.runners$/,/^# END tuist.runners$/d' \
  -e '/^# Tuist runner VM egress filter/d' \
  -e '/^anchor "tuist.runners"$/d' \
  -e '\#^load anchor "tuist.runners" from "/etc/pf.anchors/tuist.runners"$#d' \
  /etc/pf.conf
sudo rm -f /etc/pf.conf.bak
sudo tee -a /etc/pf.conf >/dev/null <<'PFCONFENTRY'
# BEGIN tuist.runners
# Tuist runner VM egress filter — see /etc/pf.anchors/tuist.runners
anchor "tuist.runners"
load anchor "tuist.runners" from "/etc/pf.anchors/tuist.runners"
# END tuist.runners
PFCONFENTRY

# Enable pf (idempotent; -E pins the enable token so an unrelated disable
# can't silently drop the filter), then load the anchor.
#
# Load the tuist.runners anchor DIRECTLY rather than re-running the whole
# /etc/pf.conf. On a live host (pf already enabled), 'pfctl -f /etc/pf.conf'
# collides with macOS's system-managed main ruleset: pfctl warns it would flush
# the system's startup rules and aborts when the embedded 'load anchor'
# re-defines the vm_sources/blocked_dst tables ("cannot define table
# vm_sources: Resource busy"). That aborts the whole firewall install and, on
# the drift-update path, terminal-fails the machine once the retry cap is hit,
# freezing all further host-config updates. An anchor-scoped load applies the
# same rules atomically without touching the system ruleset, so it succeeds at
# bootstrap AND on every reconcile. The 'anchor'/'load anchor' lines written
# into /etc/pf.conf above still re-activate the filter across reboots via the
# pfctl-runners LaunchDaemon's boot-time load, when pf is freshly disabled and
# there is no live ruleset to collide with.
sudo pfctl -E 2>/dev/null || true
sudo pfctl -a tuist.runners -f /etc/pf.anchors/tuist.runners

# launchd job to re-arm pf on every boot. macOS doesn't persist
# the -E enable across reboots in all configurations; an
# explicit RunAtLoad agent makes the filter durable.
sudo tee /Library/LaunchDaemons/dev.tuist.pfctl-runners.plist >/dev/null <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>dev.tuist.pfctl-runners</string>
  <key>ProgramArguments</key>
  <array>
    <string>/sbin/pfctl</string>
    <string>-f</string>
    <string>/etc/pf.conf</string>
    <string>-E</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>StandardErrorPath</key>
  <string>/var/log/tuist-pfctl-runners.log</string>
</dict>
</plist>
PLIST
sudo chown root:wheel /Library/LaunchDaemons/dev.tuist.pfctl-runners.plist
sudo chmod 0644 /Library/LaunchDaemons/dev.tuist.pfctl-runners.plist
sudo launchctl bootout system/dev.tuist.pfctl-runners 2>/dev/null || true
sudo launchctl bootstrap system /Library/LaunchDaemons/dev.tuist.pfctl-runners.plist
`
	script = strings.Replace(script, "@CARVEOUT@", carveOut, 1)
	// tart-kubelet serves the GitHub Actions cache to its guests on the vmnet
	// gateway, the host's own bridge address (podagent.ActionsCacheGuestURL).
	hostIn := ""
	if cfg.ActionsCacheStoreURL != "" {
		hostIn = "pass in quick proto tcp from <vm_sources> to <vm_sources> port 8090 keep state\n"
	}
	return script + renderVMGuardScript(strings.ReplaceAll(carveOut, "pass out quick", "pass in quick"), hostIn), nil
}

// vmPrivateDestinations is everything a guest has no business reaching:
// RFC 1918, the tailnet's CGNAT range, link-local (cloud metadata) and
// multicast. The host's own addresses are blocked separately with `self`.
const vmPrivateDestinations = "10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, 169.254.0.0/16, 224.0.0.0/4"

// renderVMGuardScript installs the VM egress filter where it can see a
// guest's address. The `tuist.runners` rules above are all `out` and keyed on
// the 192.168.64.x source, but the host NATs that source to its own address
// on the default-route interface before pf filters the packet there (pf
// filters translated packets), so on that path they match nothing and the
// guest reaches the host's LAN, its own listeners and, on a rack, every other
// machine on the segment. A guest's packet arrives `in` on the vmnet bridge
// with its own source, before it is routed or translated, which is where the
// SSH ingress guard already filters it (verified from a runner VM on
// ber1-proto-01), so the same filter is applied there.
//
// The guests' DHCP and DNS are the host's, on the vmnet gateway, so those two
// pass first. Every host address (static `self`, re-expanded by the re-arm) is
// dropped next, ahead of the carve-outs, because a carve-out range can hold
// one of them (the host's PN address is in the PN CIDR). The cluster's node
// ports (Cilium VXLAN and WireGuard, cilium-health, kubelet) are dropped to every
// destination: a rack guest leaves through the address the storage node uses
// as its cluster InternalIP, so Cilium would take it for that node. Then the
// carve-outs, the `tuist.runners` ones turned inbound, and a drop for
// everything else private. Public destinations pass.
//
// vmnet also gives every guest a link-local and a ULA IPv6 address, outside
// the IPv4 guest range, and the host's listeners bind both families. pf
// cannot tell a guest's IPv6 source from the host's own, so the IPv6 rules key
// on the vmnet bridges instead: bridge100 and up (bridge0 is Thunderbolt
// Bridge). A rule on a bridge that does not exist yet loads and matches once it
// appears. DNS stays open, because the guest's first resolver is the host's
// link-local address. ICMPv6 is left alone for neighbour discovery.
//
// The host dials its guests too (tart-kubelet's metrics forwarder and VNC
// relays), from its bridge address, which is inside the guest range. Those
// connections match no pass rule on the way out, so they leave no state, and
// the guest's reply would arrive inbound to a host address and hit the drop.
// The outbound pass gives them that state. It only matches the host's own
// packets: a guest's packet is filtered inbound on the bridge first.
//
// Same sub-anchor trick and re-arm as installSSHIngressGuard: a
// `com.apple/` sub-anchor is live the moment it is loaded, and the re-arm
// restores it within a minute of a reboot or a flush.
func renderVMGuardScript(carveOutIn, hostIn string) string {
	return fmt.Sprintf(`
sudo tee /etc/pf.anchors/tuist.vmguard >/dev/null <<'PFCONF'
# Tuist runner VM egress guard, on the vmnet bridge, before NAT.
vm_bridges = "{ bridge100, bridge101, bridge102, bridge103 }"
table <vm_sources> persist { 192.168.64.0/22 }
table <vm_private_dst> persist { %[1]s }
pass out quick from <vm_sources> to <vm_sources> flags any keep state
pass in quick proto udp from <vm_sources> to <vm_sources> port { 53, 67 } keep state
pass in quick proto tcp from <vm_sources> to <vm_sources> port 53 keep state
%[3]sblock drop in quick from <vm_sources> to self
block drop in quick proto udp from <vm_sources> to any port { 8472, 51871 }
block drop in quick proto tcp from <vm_sources> to any port { 4240, 10250 }
%[2]s
block drop in quick from <vm_sources> to <vm_private_dst>
pass in quick on $vm_bridges inet6 proto { tcp, udp } to self port 53 keep state
block drop in quick on $vm_bridges inet6 proto { tcp, udp } to self
block drop in quick on $vm_bridges inet6 proto { tcp, udp } to { fc00::/7, fe80::/10, ff00::/8 }
PFCONF

sudo tee /usr/local/bin/tuist-pf-vmguard >/dev/null <<'VMGUARD'
#!/bin/sh
# Re-loads the VM egress guard into the com.apple/tuist.vmguard pf sub-anchor
# (see renderVMGuardScript in macos-host-bootstrap). Every run re-expands
# 'self' to the host's current addresses, so it reloads even when the file is
# unchanged.
set -u
[ -f /etc/pf.anchors/tuist.vmguard ] || exit 0
pfctl -a "com.apple/tuist.vmguard" -f /etc/pf.anchors/tuist.vmguard
VMGUARD
sudo chmod 0755 /usr/local/bin/tuist-pf-vmguard
sudo pfctl -E 2>/dev/null || true
sudo /usr/local/bin/tuist-pf-vmguard

sudo tee /Library/LaunchDaemons/dev.tuist.pfctl-vmguard.plist >/dev/null <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>dev.tuist.pfctl-vmguard</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/local/bin/tuist-pf-vmguard</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>StartInterval</key>
  <integer>60</integer>
  <key>StandardErrorPath</key>
  <string>/var/log/tuist-pf-vmguard.log</string>
</dict>
</plist>
PLIST
sudo chown root:wheel /Library/LaunchDaemons/dev.tuist.pfctl-vmguard.plist
sudo chmod 0644 /Library/LaunchDaemons/dev.tuist.pfctl-vmguard.plist
sudo launchctl bootout system/dev.tuist.pfctl-vmguard 2>/dev/null || true
sudo launchctl bootstrap system /Library/LaunchDaemons/dev.tuist.pfctl-vmguard.plist
`, vmPrivateDestinations, carveOutIn, hostIn)
}

// renderVMNATScript builds the VM->cache NAT helper + its launchd
// supervisor. Only the configured carve-out CIDRs vary; the derived
// interface is resolved at runtime on the host. Folded into the host
// config hash. Callers gate this on at least one of VMKuraEgressCIDR,
// VMCachePNCIDR or VMCacheGatewayCIDRs being set, matching
// installVMEgressFirewall.
func renderVMNATScript(cfg Config) string {
	return fmt.Sprintf(`set -euo pipefail
sudo tee /usr/local/bin/tuist-pf-vmnat >/dev/null <<'VMNAT'
#!/bin/sh
# Loads the VM->cache NAT rules into the com.apple/tuist.vmnat pf
# sub-anchor (see installVMEgressFirewall in macos-host-bootstrap).
# Three legs, each skipped when unconfigured or its route is absent:
#   - tailnet: VM -> cluster Service CIDR via the tailscale utun.
#     MSS-clamped: the utun MTU (1280) is smaller than the VM's
#     vmnet MTU (1500) and pf-NAT'd flows don't reliably deliver
#     ICMP frag-needed back to the guest, so full-size segments
#     blackhole (tiny /up probes work, bulk cache reads hang).
#     1200 = 1280 - 40 (TCP/IP headers) with margin.
#   - Private Network: VM -> PN subnet via the macOS VLAN
#     interface (installVMCachePNInterface). No clamp: the VLAN
#     runs at the same 1500 MTU as vmnet. Emitted whenever the VLAN
#     device exists, addressed or not — see the leg below for why.
#   - General internet: VM -> public internet via the default-route
#     NIC. vmnet/InternetSharing is *supposed* to own this leg, but on
#     2026-06-26 its en0 NAT silently stopped translating after heavy
#     VM churn — VMs egressed with their 192.168.64.x source, the
#     upstream gateway dropped it, in-VM tailscaled never reached the
#     control plane (SYN_SENT forever), and the release never booted
#     while the pod still showed Ready. We now assert this leg here
#     too, in this proven-enforced anchor, so it survives a churn that
#     clobbers InternetSharing's separate anchor.
# vmnet's built-in NAT only reliably translates toward the
# default-route interface when freshly set up, so all three legs get
# explicit pf NAT here. Idempotent and cheap; re-run on an interval so
# a tailscaled restart (utun renumber), VLAN recreation, or a
# clobbered default-route NAT re-converges within a minute.
CIDR="%s"
PNCIDR="%s"
RULES=""
NL="
"
if [ -n "$CIDR" ]; then
  TSIF=$(route -n get "${CIDR%%%%/*}" 2>/dev/null | awk '/interface/{print $2}')
  case "$TSIF" in
    utun*)
      RULES="${RULES}scrub from 192.168.64.0/22 to $CIDR max-mss 1200${NL}"
      RULES="${RULES}scrub from $CIDR to 192.168.64.0/22 max-mss 1200${NL}"
      RULES="${RULES}nat on $TSIF from 192.168.64.0/22 to $CIDR -> ($TSIF)${NL}"
      ;;
  esac
fi
if [ -n "$PNCIDR" ]; then
  # route-get on the PN network base address ("${PNCIDR%%%%/*}", e.g.
  # 172.16.0.0) resolves to the parent physical NIC (en0), not the macOS VLAN
  # that owns the subnet, so a 'case vlan*' on its output never matched and the
  # NAT was silently skipped — VM traffic then egressed with its 192.168.64.x
  # source, which the kura node can neither reply to nor admit past its
  # NetworkPolicy. Pick the interface directly: the bootstrap creates exactly
  # one PN VLAN (networksetup -createVLAN pn en0), so it is the vlan* device.
  #
  # Key on the device EXISTING, not on it already holding an inet address.
  # Requiring an address made the leg disappear from the ruleset for as long as
  # DHCP had not landed, and a VM that booted into that ruleset ran its whole
  # job un-NAT'd: its packets still reached the kura node once the address (and
  # with it the route) arrived, but with a 192.168.64.x source the per-instance
  # NetworkPolicy admits http only from ipBlock 172.16.0.0/22, so Cilium
  # dropped them at ingress with no RST and every cache request hung until its
  # client-side timeout. '-> ($PNIF)' is a DYNAMIC interface reference: pf
  # re-resolves the address as it changes, so emitting the rule before DHCP
  # lands is correct and the leg simply starts translating when the address
  # arrives. Prefer an addressed vlan when several exist, so a leftover from a
  # re-attachment can't win over the live one.
  PNIF=""
  for IFACE in $(ifconfig -l 2>/dev/null); do
    case "$IFACE" in
      vlan*)
        if ifconfig "$IFACE" 2>/dev/null | grep -q "inet "; then
          PNIF="$IFACE"
          break
        fi
        [ -n "$PNIF" ] || PNIF="$IFACE"
        ;;
    esac
  done
  if [ -n "$PNIF" ]; then
    RULES="${RULES}nat on $PNIF from 192.168.64.0/22 to $PNCIDR -> ($PNIF)${NL}"
  else
    # No PN VLAN at all: installVMCachePNInterface has not run or the
    # attachment is gone. Nothing here can translate cache traffic, so say so
    # in the daemon log rather than leaving a silent cache-less host.
    echo "tuist-pf-vmnat: no vlan* interface for PN $PNCIDR; VM cache traffic will not be NAT'd" >&2
  fi
fi
# General internet leg (see header): NAT VM egress on the default
# route so a VM that lost vmnet's en0 translation still reaches the
# control plane. "to any" on the default NIC only catches
# internet-bound egress — tailnet/PN traffic leaves via utun/vlan and
# is translated by the interface-scoped legs above (pf nat is
# first-match and interface-scoped, so this never shadows them).
DEFIF=$(route -n get default 2>/dev/null | awk '/interface/{print $2}')
if [ -n "$DEFIF" ]; then
  # Carve the PN out of this leg's destination. While the PN route is absent
  # (VLAN down, lease not yet landed) cache traffic falls back to the default
  # route, and "to any" would masquerade it to the host's PUBLIC address — an
  # RFC1918 destination leaving on the public NIC, which upstream drops, and
  # which on any path that does reach the kura node presents a source outside
  # 172.16.0.0/22 that its NetworkPolicy denies. Either way the build hangs
  # with no signal. Excluding the PN keeps cache traffic on the PN leg or
  # nowhere, never silently mis-sourced.
  DEFDST="any"
  [ -n "$PNCIDR" ] && DEFDST="! $PNCIDR"
  RULES="${RULES}nat on $DEFIF from 192.168.64.0/22 to $DEFDST -> ($DEFIF)${NL}"
fi
[ -z "$RULES" ] && exit 0
# pf requires normalization (scrub) before translation (nat) within
# a ruleset load; the legs above append in that order.
#
# Short-circuit only when the desired ruleset is unchanged AND the
# anchor still holds rules. Comparing against the snapshot alone would
# never re-converge after an external flush (precisely the failure
# this leg hardens against) — the snapshot would still match while the
# live anchor sat empty.
if printf '%%s' "$RULES" | cmp -s - /usr/local/etc/tuist-vmnat.loaded 2>/dev/null \
   && pfctl -a "com.apple/tuist.vmnat" -s nat 2>/dev/null | grep -q nat; then
  exit 0
fi
printf '%%s' "$RULES" | pfctl -a "com.apple/tuist.vmnat" -f -
mkdir -p /usr/local/etc
printf '%%s' "$RULES" > /usr/local/etc/tuist-vmnat.loaded
VMNAT
sudo chmod 0755 /usr/local/bin/tuist-pf-vmnat
# Force a reload with the freshly-rendered config on install; the
# cache only short-circuits steady-state interval runs.
sudo rm -f /usr/local/etc/tuist-vmnat.loaded
sudo /usr/local/bin/tuist-pf-vmnat

sudo tee /Library/LaunchDaemons/dev.tuist.pfctl-vmnat.plist >/dev/null <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>dev.tuist.pfctl-vmnat</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/local/bin/tuist-pf-vmnat</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>StartInterval</key>
  <integer>60</integer>
  <key>StandardErrorPath</key>
  <string>/var/log/tuist-pfctl-vmnat.log</string>
</dict>
</plist>
PLIST
sudo chown root:wheel /Library/LaunchDaemons/dev.tuist.pfctl-vmnat.plist
sudo chmod 0644 /Library/LaunchDaemons/dev.tuist.pfctl-vmnat.plist
sudo launchctl bootout system/dev.tuist.pfctl-vmnat 2>/dev/null || true
sudo launchctl bootstrap system /Library/LaunchDaemons/dev.tuist.pfctl-vmnat.plist
`, cfg.VMKuraEgressCIDR, cfg.VMCachePNCIDR)
}

// installVMCachePNInterface materializes the macOS side of the
// server's Scaleway Private Network attachment: a VLAN interface on
// en0 carrying the attachment's VLAN tag, configured for DHCP so
// Scaleway IPAM hands the host its PN address. The VM NAT leg
// (tuist-pf-vmnat) derives the interface from the route this
// creates, and the kura runner-cache NodePort endpoints live behind
// it. Recreates the interface when the tag changed (a re-attachment
// gets a fresh VLAN). No-op unless both the PN CIDR and VLAN are
// configured.
func installVMCachePNInterface(ctx context.Context, client *ssh.Client, cfg Config) error {
	if cfg.VMCachePNCIDR == "" || cfg.VMCachePNVLAN == 0 {
		return nil
	}
	return RunCommand(ctx, client, renderVMCachePNInterfaceScript(cfg))
}

// runnerCacheVolumeName is the APFS volume name (and, via /Volumes/<name>, the
// mount point) of the quota-bounded runner-cache root. Shared between the
// provisioning script and the tart-kubelet launchd flag so the two can't
// drift.
const runnerCacheVolumeName = "tuist-runner-cache"

// runnerCacheMountPoint is where the provisioned APFS volume auto-mounts and
// where tart-kubelet's --runner-cache-root points.
const runnerCacheMountPoint = "/Volumes/" + runnerCacheVolumeName

// installRunnerCacheVolume provisions the quota-bounded APFS volume that holds
// the runner cache volumes. No-op when the fleet hasn't
// opted in (RunnerCacheVolumeGiB == 0). Idempotent: it skips when the volume
// is already mounted, so re-provisioning never grows/shrinks a live volume.
//
// Runs on both the first-boot (Run) and drift-update (UpdateTartKubelet)
// paths so a fleet that opts into cache volumes after its minis are already
// bootstrapped gets the volume on the next drift roll rather than only via
// host replacement. The mounted-check keeps it a one-time host-shaping step:
// APFS cannot change a volume's quota, so a budget above an existing
// volume's quota ships via host replacement or reinstall.
func installRunnerCacheVolume(ctx context.Context, client *ssh.Client, cfg Config) error {
	if cfg.RunnerCacheVolumeGiB <= 0 {
		return nil
	}
	return RunCommand(ctx, client, renderRunnerCacheVolumeScript(cfg))
}

// renderRunnerCacheVolumeScript adds a dedicated APFS volume to the boot
// container with a hard quota. The quota is the filesystem ceiling that fences
// the whole cache subsystem: cache volumes can only ever ENOSPC themselves,
// never the disk the VM images and golden clones need. Additional APFS volumes
// in the boot container auto-mount at /Volumes/<name> on every boot.
func renderRunnerCacheVolumeScript(cfg Config) string {
	return fmt.Sprintf(`set -euo pipefail
VOL=%[1]s
MOUNT=%[2]s
BUDGET_GIB=%[3]d
OWNER=%[4]s
# Provision the volume only if it isn't already mounted. APFS fixes a volume's
# quota when it is created, so on a disk of 1 TiB or more the quota is half the
# disk, or the budget when that is larger, and tart-kubelet's
# --runner-cache-budget-gib bounds the caches below it: a budget change within
# the quota needs no new volume. On a smaller disk the other half does not hold
# the goldens and job VMs, so the quota is the budget.
if ! /usr/sbin/diskutil info "$MOUNT" >/dev/null 2>&1; then
  DISK_GIB=$(/bin/df -P -k /System/Volumes/Data | /usr/bin/awk 'NR==2 {print int($2 / 1048576)}')
  QUOTA_GIB=$BUDGET_GIB
  if [ "$DISK_GIB" -ge 1024 ] && [ $((DISK_GIB / 2)) -gt "$BUDGET_GIB" ]; then
    QUOTA_GIB=$((DISK_GIB / 2))
  fi
  # Resolve the APFS container backing the boot volume; the cache volume shares
  # that container's free space but is capped by its own quota. On modern macOS
  # "/" is a sealed snapshot whose diskutil info labels the container "APFS
  # Container:" (not "... Reference:"), so read the machine-readable plist key
  # off the always-real Data volume; fall back to a text parse for older macOS.
  CONTAINER=$(/usr/sbin/diskutil info -plist /System/Volumes/Data 2>/dev/null | /usr/bin/plutil -extract APFSContainerReference raw -o - - 2>/dev/null || true)
  if [ -z "${CONTAINER:-}" ]; then
    CONTAINER=$(/usr/sbin/diskutil info / | awk -F'[[:space:]]*:[[:space:]]*' '/APFS Container:/{print $2; exit}')
  fi
  if [ -z "${CONTAINER:-}" ]; then
    echo "could not determine APFS container for /System/Volumes/Data" >&2
    exit 1
  fi
  sudo /usr/sbin/diskutil apfs addVolume "$CONTAINER" APFS "$VOL" -quota "${QUOTA_GIB}GiB"
  # addVolume auto-mounts at /Volumes/<name>; confirm before returning so a
  # failed mount fails the bootstrap loudly rather than leaving tart-kubelet to
  # ENOENT on its --runner-cache-root.
  /usr/sbin/diskutil info "$MOUNT" >/dev/null
  echo "provisioned runner-cache volume $VOL (${QUOTA_GIB} GiB quota) at $MOUNT"
fi
# The volume is created and auto-mounted by root, but tart-kubelet runs as
# $OWNER and must create the cache volume directories under the root.
# Without a runner-owned root, the very first branch allocation fails and every
# job silently falls back to a cold cache. Enforce ownership on EVERY run — not
# only at first provision — so a volume left root-owned by an earlier bootstrap
# is repaired rather than skipped by the mounted-volume early return.
# enableOwnership makes the chown authoritative (auto-mounted data volumes can
# otherwise ignore on-disk ownership).
sudo /usr/sbin/diskutil enableOwnership "$MOUNT" >/dev/null 2>&1 || true
sudo /usr/sbin/chown "$OWNER" "$MOUNT"
sudo /bin/chmod 0755 "$MOUNT"
# Verify the runner user can actually write the root before returning, so a
# botched ownership fixup fails the bootstrap loudly instead of degrading every
# job to cold at runtime.
sudo -u "$OWNER" /bin/test -w "$MOUNT"
echo "runner-cache volume at $MOUNT owned by $OWNER"
`, runnerCacheVolumeName, runnerCacheMountPoint, cfg.RunnerCacheVolumeGiB, cfg.SSHUser)
}

// renderVMCachePNInterfaceScript materializes the per-host VLAN
// interface. VMCachePNVLAN is a per-host Scaleway-assigned value;
// HostConfigHash zeroes it before rendering, so the host config hash
// fingerprints this script's template (a fix here re-pushes to existing
// hosts) without the per-host VLAN making the hash host-specific.
func renderVMCachePNInterfaceScript(cfg Config) string {
	return fmt.Sprintf(`set -euo pipefail
VLAN_TAG=%d
CURRENT_TAG=$(networksetup -listVLANs 2>/dev/null | awk '/^VLAN User Defined Name: pn$/{found=1; next} found && /^Tag: /{print $2; exit} found && /^VLAN User Defined Name: /{exit}')
if [ "${CURRENT_TAG:-}" != "$VLAN_TAG" ]; then
  if [ -n "${CURRENT_TAG:-}" ]; then
    sudo networksetup -deleteVLAN pn en0 "$CURRENT_TAG" || true
    sleep 2
  fi
  sudo networksetup -createVLAN pn en0 "$VLAN_TAG"
  sleep 3
fi
# The VLAN surfaces as a network service whose name varies by macOS
# version ("pn Configuration" on Tahoe). Force DHCP either way.
sudo networksetup -setdhcp "pn Configuration" 2>/dev/null || sudo networksetup -setdhcp pn
`, cfg.VMCachePNVLAN)
}

// installTailscale joins the Mac mini to the cluster's tailnet using
// Tailscale's open-source `tailscaled` variant — the canonical
// headless-server install path per
// https://github.com/tailscale/tailscale/wiki/Tailscaled-on-macOS.
// Three stages, each idempotent:
//
//  1. Write the auth key to a chmod-0600 file on the host via a
//     dedicated SSH session whose script body doesn't reference the
//     key. The key flows via stdin; the install script reads it back
//     with `$(sudo cat …)` so the formatted script (and any error
//     wrapping it) never contains the literal key.
//  2. Extract the operator-baked `tailscale`+`tailscaled` darwin/arm64
//     binaries to /usr/local/bin and call `tailscaled
//     install-system-daemon`, which writes its own
//     /Library/LaunchDaemons/com.tailscale.tailscaled.plist and starts
//     the daemon. Direct equivalent of `systemctl enable --now
//     tailscaled` on Linux. Idempotent on re-runs (we bootout the old
//     job first so new binaries aren't held open).
//  3. `tailscale up` with the per-fleet credential. Every Mac mini in
//     the fleet uses the same one. The key it mints is ephemeral on a
//     rented mini and standard on a rack mini; see renderTailscaleScript.
//
// No-op when TailscaleBinaries or TailscaleAuthKey is empty: the
// chart's per-env values gate the tailnet end-to-end, and a partial
// config shouldn't half-bring-up a node.
func installTailscale(ctx context.Context, client *ssh.Client, cfg Config) error {
	// SkipTailscaleInstall short-circuits before touching the client: the
	// caller is updating over the tailnet, where stopping tailscaled to
	// swap its binary would drop this very session. See the field comment.
	if cfg.SkipTailscaleInstall {
		return nil
	}
	if len(cfg.TailscaleBinaries) == 0 || cfg.TailscaleAuthKey == "" {
		return nil
	}

	if err := validateTailscaleCredential(cfg); err != nil {
		return err
	}

	// Leave a host that already runs exactly this configuration, online,
	// alone: restarting tailscaled takes it off the tailnet. A probe that
	// fails is a difference like any other (tailscale_converged.go).
	want, err := wantTailscale(cfg)
	if err != nil {
		return err
	}
	reason := probeTailscale(ctx, client, cfg, want)
	if reason == "" {
		return nil
	}
	if err := ctx.Err(); err != nil {
		// The update is over: a reinstall could not start.
		return err
	}
	logr.FromContextOrDiscard(ctx).Info("reinstalling tailscale, which takes the host off the tailnet", "reason", reason)

	// Stage 1: write the auth key. See function-level comment for the
	// security rationale.
	keyScript := `set -euo pipefail
sudo mkdir -p /etc/tuist
sudo tee /etc/tuist/tailscale-auth-key >/dev/null
sudo chmod 0600 /etc/tuist/tailscale-auth-key`
	if err := RunCommandWithStdin(ctx, client, keyScript, strings.NewReader(cfg.TailscaleAuthKey)); err != nil {
		return fmt.Errorf("stage tailscale auth key: %w", err)
	}
	if len(cfg.TailscaleState) > 0 {
		if err := RunCommandWithStdin(ctx, client, renderTailscaleStateRestoreScript(tailscaleStatePath), bytes.NewReader(cfg.TailscaleState)); err != nil {
			return fmt.Errorf("restore tailscale state: %w", err)
		}
	}

	if err := RunCommandWithStdin(ctx, client, tailscaleReinstallScript(cfg), bytes.NewReader(cfg.TailscaleBinaries)); err != nil {
		return err
	}
	if err := RunCommandWithStdin(ctx, client, renderTailscaleMarkerScript(hostTailscaleLayout), strings.NewReader(want.Marker+"\n")); err != nil {
		return fmt.Errorf("record the applied tailscale config: %w", err)
	}
	return nil
}

// tailscaleStatePath is where the launchd job renderTailscaleScript writes
// points tailscaled's --state.
const tailscaleStatePath = "/var/lib/tailscale/tailscaled.state"

// renderTailscaleStateRestoreScript writes the state from stdin only when the
// host has none, so a host that is already on the tailnet keeps its own.
func renderTailscaleStateRestoreScript(path string) string {
	return fmt.Sprintf(`set -eu
if sudo test -s %[1]s; then
  cat >/dev/null
  exit 0
fi
sudo mkdir -p "$(dirname %[1]s)"
sudo tee %[1]s >/dev/null
sudo chmod 0600 %[1]s
`, shellQuote(path))
}

// validateTailscaleCredential rejects a config the host could only fail on.
//
// A key minted through an OAuth client is always tagged, and the tag has to be
// named at join time, because the credential carries no default to fall back
// on. A legacy pre-auth key carries its own tag binding, so it stays valid
// untagged while envs migrate.
//
// Checked here rather than on the host so the error reaches
// Machine.status.failureMessage instead of surfacing 60s later as a join
// timeout that reads like a network fault, and read off the credential rather
// than the rendered script so it can't perturb HostConfigHash (which
// neutralizes TailscaleAuthKey).
func validateTailscaleCredential(cfg Config) error {
	if strings.HasPrefix(cfg.TailscaleAuthKey, "tskey-client-") && len(cfg.TailscaleTags) == 0 {
		return errors.New("tailscale credential is an OAuth client secret but TailscaleTags is empty; OAuth-minted keys must be tagged at join time")
	}
	return nil
}

// renderTailscaleScript builds the stage-2 SSH script (extract binaries,
// register the daemon, `tailscale up`). The auth key never appears in
// the script — it's read on the host from the stage-1 file — so only the
// fleet-wide tags / accept-routes and the per-host hostname vary. Folded
// into the host config hash; the canonical config leaves NodeName empty,
// so the hostname arg drops out and the hash stays host-independent.
//
// Tailscale removes an ephemeral device 30 to 60 minutes after it was last
// active, however long it had been online. Its docs also say an ephemeral
// device present for four hours "will count as a standard tagged device",
// but that sentence is about billing (it stops drawing on the ephemeral
// minutes allowance), not about removal. Only an explicit ephemeral=false
// makes a device standard, because a key minted from an OAuth client
// defaults to ephemeral=true.
//
// A rented mini joins ephemeral. It is wiped when released, so its record
// should go with it, and it keeps an allow-listed public :22 that a
// re-bootstrap can re-join the tailnet over.
//
// A rack mini joins standard (TailscalePersistentDevice). It is hardware we
// keep and can sit powered off for days, and it has no public address, so
// an ephemeral registration strands it: on 2026-09-18 the alder prototype came
// back from a few days unpowered with its device deleted. Retiring one for
// good means deleting its device by hand.
func renderTailscaleScript(cfg Config) string {
	tagsArg := ""
	if len(cfg.TailscaleTags) > 0 {
		// Tailscale accepts a comma-separated list — auth-key-bound
		// tags must already be allowed by the tailnet's tagOwners
		// ACL, which lives in infra/tailscale/acls.json.
		tagsArg = fmt.Sprintf(" --advertise-tags=%s", shellQuote(strings.Join(cfg.TailscaleTags, ",")))
	}
	hostnameArg := ""
	if cfg.NodeName != "" {
		hostnameArg = fmt.Sprintf(" --hostname=%s", shellQuote(cfg.NodeName))
	}
	acceptRoutesArg := ""
	if cfg.TailscaleAcceptRoutes {
		// Install subnet routes the cluster-side Connector advertises
		// (the Service CIDR for the runner-cache path). Host routes
		// are VM routes: vmnet NATs VM egress through the host's
		// routing table.
		acceptRoutesArg = " --accept-routes"
	}
	ephemeral := "true"
	if cfg.TailscalePersistentDevice {
		ephemeral = "false"
	}
	reauthArg := ""
	if cfg.TakeOver {
		reauthArg = " --force-reauth"
	}

	// Stage 2: extract binaries, register daemon, bring up.
	//
	// NB: explicitly NOT using `set -x` here. `set -x` prints commands
	// after variable expansion, which would echo the `$(sudo cat
	// /etc/tuist/tailscale-auth-key)` substitution as the literal key
	// in the trace — and that trace ends up in the SSH stderr buffer
	// that gets wrapped into the controller's error message, which is
	// in turn written to Machine.status.failureMessage (visible via
	// kubectl) and the controller log stream (which ships to Loki).
	// Per-step diagnostics come from explicit log-file capture on the
	// failure branches below.
	return fmt.Sprintf(`set -euo pipefail
# Always remove the auth key file when this script exits — success
# or failure. Set the trap first thing so a later abort still cleans
# up.
trap 'sudo rm -f /etc/tuist/tailscale-auth-key' EXIT

# The applied-config marker stands for a converged host, so this run removes
# it first: it is written back only after the run succeeds, and a run that
# fails leaves the next push to reinstall.
sudo rm -f %[7]s

# Stop any running tailscaled before swapping binaries — a running
# daemon holds file handles on the old executable and replacing it
# while loaded is undefined behaviour. bootout is idempotent; the
# job may not be loaded yet on a fresh host.
sudo launchctl bootout system/com.tailscale.tailscaled 2>/dev/null || true

# Extract tailscale + tailscaled into /usr/local/bin. The operator
# image's tarball contains exactly these two files at the top
# level. Same shape as how installTartKubelet ships its binary.
sudo tar -xzf - -C /usr/local/bin tailscale tailscaled
sudo chmod 0755 /usr/local/bin/tailscale /usr/local/bin/tailscaled

# Make sure the state + socket directories exist before launchd
# tries to spawn tailscaled. Without /var/lib/tailscale the daemon
# exits with EX_CONFIG (78) before it can even write to its log.
sudo mkdir -p /var/lib/tailscale /var/run

# Write our own launchd plist instead of calling
# 'tailscaled install-system-daemon'. The subcommand writes a
# minimal plist with just the binary path — no flags, no
# StandardErrorPath — so when tailscaled crashes early there's
# nowhere to read what went wrong (we hit this in staging: the
# subcommand-written plist exited with EX_CONFIG and the diagnostic
# block found no log file). Our plist:
#   - explicit --state / --socket / --port flags so the daemon
#     never has to guess defaults
#   - StandardErrorPath + StandardOutPath aimed at
#     /var/log/tailscaled.log so the diagnostic block can always
#     read crash logs on the next reconcile
#   - KeepAlive=true + ThrottleInterval=10 so launchd restarts the
#     daemon if it dies (same shape as our other launchd plists)
# Direct equivalent of writing a systemd unit on Linux: we own the
# unit, we know what it says, idempotent on bootout+bootstrap.
sudo tee /Library/LaunchDaemons/com.tailscale.tailscaled.plist >/dev/null <<'PLIST'
%[6]sPLIST
sudo chown root:wheel /Library/LaunchDaemons/com.tailscale.tailscaled.plist
sudo chmod 0644 /Library/LaunchDaemons/com.tailscale.tailscaled.plist
# Reload via bootout+bootstrap so the new plist is picked up.
sudo launchctl bootout system /Library/LaunchDaemons/com.tailscale.tailscaled.plist 2>/dev/null || true
sudo launchctl bootstrap system /Library/LaunchDaemons/com.tailscale.tailscaled.plist

# Wait for tailscaled to accept IPC before sending it 'up'.
# install-system-daemon returns before the daemon finishes
# initializing — without this wait, 'up' would fail immediately
# with "Tailscale is not running" and set -e would abort the
# script. 30s is generous; in practice the daemon is ready in <2s.
DAEMON_READY=false
for i in $(seq 1 30); do
  if sudo /usr/local/bin/tailscale status --self --json >/dev/null 2>&1; then
    DAEMON_READY=true
    break
  fi
  sleep 1
done
if [ "$DAEMON_READY" != true ]; then
  # tailscaled exists at /usr/local/bin/tailscaled and
  # install-system-daemon returned 0 above, but the daemon never
  # came up enough to answer IPC. Dump the launchd job state and
  # the daemon's own log — the most likely failure modes are
  # binary signature / quarantine rejection by macOS, or a runtime
  # error inside tailscaled that crashes it on start.
  echo "tailscaled never accepted IPC within 30s; diagnostics below:" >&2
  echo "--- launchctl list | grep tailscale ---" >&2
  sudo launchctl list 2>&1 | grep -i tailscale >&2 || echo "(no matching jobs)" >&2
  echo "--- launchctl print system/com.tailscale.tailscaled ---" >&2
  sudo launchctl print system/com.tailscale.tailscaled 2>&1 | head -n 40 >&2 || true
  echo "--- tail -n 80 /var/log/tailscaled.log ---" >&2
  sudo tail -n 80 /var/log/tailscaled.log 2>&1 >&2 || echo "(log file unreadable)" >&2
  echo "--- ls -l /usr/local/bin/tailscaled /Library/LaunchDaemons/com.tailscale.tailscaled.plist ---" >&2
  sudo ls -l /usr/local/bin/tailscaled /Library/LaunchDaemons/com.tailscale.tailscaled.plist 2>&1 >&2 || true
  exit 1
fi

# The credential is an OAuth client secret, which Tailscale accepts
# wherever an auth key goes and turns into a freshly minted key for
# this join. OAuth clients don't expire; pre-auth keys are capped at
# 90 days, which is a scheduled outage nobody can turn off. See the
# chart's macos-fleet-tailscale-external-secrets.yaml.
#
# preauthorized=true because the implicitly minted key defaults to
# false, and a host parked in manual-approval limbo fails this join
# exactly the way an expired credential would.
#
# ephemeral is explicit because the minted key defaults to true. It is
# true on rented minis and false on rack minis, whose device must
# survive the host being powered off (see renderTailscaleScript).
#
# The prefix test leaves a legacy pre-auth key working untouched:
# appending these parameters to one would corrupt it, and bootstrap
# has to succeed against either credential while envs migrate.
TS_AUTH_KEY="$(sudo cat /etc/tuist/tailscale-auth-key)"
case "$TS_AUTH_KEY" in
  tskey-client-*) TS_AUTH_KEY="${TS_AUTH_KEY}?ephemeral=%[4]s&preauthorized=true" ;;
esac

# Capture up's combined stdout+stderr so a failure surfaces
# actionable diagnostics. The auth key is expanded by the remote
# shell from the file Stage 1 wrote; the formatted script body
# sent over SSH never contains the literal key.
TS_UP_LOG=$(mktemp)
trap 'sudo rm -f /etc/tuist/tailscale-auth-key "$TS_UP_LOG"' EXIT
if ! sudo /usr/local/bin/tailscale up \
    --authkey="$TS_AUTH_KEY" \
    --reset \
    --ssh=false%[1]s%[2]s%[3]s%[5]s >"$TS_UP_LOG" 2>&1; then
  echo "tailscale up failed (output below):" >&2
  sudo cat "$TS_UP_LOG" >&2
  exit 1
fi

# Block until the daemon advertises a tailnet IPv4 — the kubelet
# launchd job that boots next reads 'tailscale ip -4' to populate
# its --node-ip. A 'tailscale up' that returned 0 but hasn't
# announced an IP yet would race the kubelet startup.
for i in $(seq 1 30); do
  if sudo /usr/local/bin/tailscale ip -4 2>/dev/null | grep -qE '^100\.'; then
    exit 0
  fi
  sleep 1
done
echo "tailscale up returned but no tailnet IPv4 within 30s; current status:" >&2
sudo /usr/local/bin/tailscale status >&2 || true
exit 1
`, hostnameArg, tagsArg, acceptRoutesArg, ephemeral, reauthArg, tailscaledPlist, shellQuote(hostTailscaleLayout.Marker))
}

// installNodeExporter drops the cross-compiled darwin/arm64 binary,
// binds it to the tailnet IP on :9100, and supervises it via launchd.
//
// Bind interface (not 0.0.0.0): the public interface on a Scaleway
// Mac mini is internet-reachable, and `:9100` is the kind of port
// scanners actively probe. The launchd plist resolves the tailnet
// IP at job-start time via `tailscale ip -4`, identical to how
// tart-kubelet resolves its NodeIP — same fail mode, same recovery.
//
// No-op when either Tailscale isn't wired (NodeExporterBinary empty
// implies the operator didn't ship one) or the auth key is missing
// (no tailnet to bind to). Either case falls through cleanly.
func installNodeExporter(ctx context.Context, client *ssh.Client, cfg Config) error {
	if len(cfg.NodeExporterBinary) == 0 || cfg.TailscaleAuthKey == "" {
		return nil
	}
	return RunCommandWithStdin(ctx, client, renderNodeExporterScript(cfg), bytes.NewReader(cfg.NodeExporterBinary))
}

// logShippingConfigured reports whether the CHART asked for host logs: the
// operator image carries the agent and macosFleet.hostLogs supplied a push URL.
//
// This, not logShippingEnabled, is what the rendered script keys on, because
// HostConfigHash deliberately zeroes TailscaleAuthKey (it is a secret, and the
// hash has to be identical fleet-wide). A render that consulted the auth key
// would therefore see "disabled" on every canonical hash computation, the
// enabled and disabled configs would hash the same, and the drift loop would
// never deliver either state — the flag would move nothing.
func logShippingConfigured(cfg Config) bool {
	return len(cfg.LogShipperBinary) > 0 && cfg.LogShipURL != ""
}

// logShippingEnabled adds the runtime precondition to the chart's intent: a
// tailnet to reach the receiver over.
//
// The gate exists for the mirror-image reason node_exporter has one.
// node_exporter is *pulled*, so without a tailnet it would listen on a public
// interface; the shipper *pushes*, so without a tailnet it has no route to the
// in-cluster receiver at all — that endpoint exists nowhere else. A host in
// that state gets the agent removed rather than left running against an
// unreachable URL.
func logShippingEnabled(cfg Config) bool {
	return logShippingConfigured(cfg) && cfg.TailscaleAuthKey != ""
}

// installLogShipper converges the host onto the desired state: it installs and
// (re)loads the agent when host logging is on, and removes it when host logging
// is off.
//
// The removal half is what makes the chart flag a real switch. Returning early
// when the feature is off only prevents the operator from PUSHING a new
// config; a launchd job that is already loaded keeps running, keeps its old URL
// and env label, and keeps ingesting. Flipping macosFleet.hostLogs.enabled back
// to false would then stop nothing, which is the wrong behaviour for a rollback
// lever whose whole point is to stop ingestion.
//
// This is convergent rather than latched, so the uninstall also runs on hosts
// that never had the agent (one cheap SSH command per drift roll). That is
// deliberate: the operator cannot know what a host is carrying — a host
// bootstrapped by an older operator image, or one whose CR was detached and
// re-adopted, may hold a job this config never installed.
func installLogShipper(ctx context.Context, client *ssh.Client, cfg Config) error {
	if !logShippingEnabled(cfg) {
		return RunCommand(ctx, client, renderLogShipperUninstallScript())
	}
	return RunCommandWithStdin(ctx, client, renderLogShipperInstallScript(cfg), bytes.NewReader(cfg.LogShipperBinary))
}

// installSSHReachability installs the host-side self-heal that keeps the
// operator's only management channel (SSH → tart-kubelet updates) from staying
// wedged. See renderSSHReachabilityScript.
func installSSHReachability(ctx context.Context, client *ssh.Client) error {
	return RunCommand(ctx, client, renderSSHReachabilityScript())
}

// renderSSHReachabilityScript installs a LaunchDaemon that keeps inbound SSH
// (:22) from staying wedged on a runner mini.
//
// Diagnosed from a host shell on a wedged mini: sshd was listening on *:22, the
// macOS application firewall was OFF, pf had no :22 rule, and UseDNS was already
// `no` — yet even 127.0.0.1:22 timed out. `netstat` showed the cause: ~128
// sockets stuck in SYN_RCVD, i.e. the listen backlog is exhausted so the kernel
// drops every new SYN. The runner's PN networking intermittently degrades the
// host resolver (`si_destination_compare send failed`), which slows sshd's
// per-connection name lookups; with the CAPI operator dialing :22 every ~30s
// and each half-open connection lingering, the backlog fills and stays full
// (self-perpetuating). Our other listeners (:8080/:9100/:5900) are unaffected
// because they don't gate on the ssh accept path. It was never a firewall.
//
// The fix is the recovery that worked live: reload the ssh socket
// (bootout+bootstrap) to drain the backlog, made self-healing on the host — a
// minute-interval probe of loopback :22 that reloads the socket whenever it
// stops accepting. It acts only when actually wedged, so a healthy host is
// untouched, and it keeps :22 reachable long enough for the operator to
// converge — after which the drift retries that fill the backlog stop.
// Recreating the mini was the only recovery before.
//
// (An earlier revision also wrote `UseDNS no` here, on the theory that
// reverse-DNS was the slow lookup. UseDNS was already `no` on the minis, so
// that drop-in was a no-op and is dropped; the accept-backlog drain is what
// actually recovers a wedged host.)
func renderSSHReachabilityScript() string {
	return `set -euo pipefail
# On the first-boot bootstrap this runs before installTart, which is the first
# step that creates /usr/local/bin, so on a freshly imaged host the directory
# does not exist yet and the tee below would fail. Create it first (idempotent),
# like every other script that writes into /usr/local/bin.
sudo mkdir -p /usr/local/bin
sudo tee /usr/local/bin/tuist-ssh-reachability >/dev/null <<'SSHREACH'
#!/bin/sh
set -u
# Bounded loopback probe. If sshd's accept path has wedged (backlog full), the
# connect gets no SYN-ACK and times out; reload the ssh LaunchDaemon to recreate
# the listening socket and drain the backlog. Only acts when actually wedged, so
# a healthy host is never disturbed.
if ! /usr/bin/nc -z -G 3 127.0.0.1 22 >/dev/null 2>&1; then
  logger "tuist-ssh-reachability: :22 not accepting; reloading ssh socket to drain backlog"
  launchctl bootout system/com.openssh.sshd 2>/dev/null || true
  launchctl bootstrap system /System/Library/LaunchDaemons/ssh.plist 2>/dev/null || true
fi
SSHREACH
sudo chmod 0755 /usr/local/bin/tuist-ssh-reachability
sudo /usr/local/bin/tuist-ssh-reachability

sudo tee /Library/LaunchDaemons/dev.tuist.ssh-reachability.plist >/dev/null <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>dev.tuist.ssh-reachability</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/local/bin/tuist-ssh-reachability</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>StartInterval</key>
  <integer>60</integer>
  <key>StandardErrorPath</key>
  <string>/var/log/tuist-ssh-reachability.log</string>
</dict>
</plist>
PLIST
sudo chown root:wheel /Library/LaunchDaemons/dev.tuist.ssh-reachability.plist
sudo chmod 0644 /Library/LaunchDaemons/dev.tuist.ssh-reachability.plist
sudo launchctl bootout system/dev.tuist.ssh-reachability 2>/dev/null || true
sudo launchctl bootstrap system /Library/LaunchDaemons/dev.tuist.ssh-reachability.plist
`
}

// installSSHIngressGuard drops inbound :22 from everywhere except the
// tailnet, loopback and cfg.SSHIngressAllowCIDRs, so internet scan
// traffic can't exhaust the ssh listen backlog. See
// renderSSHIngressGuardScript.
//
// No-op when Tailscale isn't wired: without a tailnet there is no
// second path to the host, so a guard whose allow list turned out to be
// wrong would strand it behind VNC with no way back in.
func installSSHIngressGuard(ctx context.Context, client *ssh.Client, cfg Config) error {
	if cfg.TailscaleAuthKey == "" {
		return nil
	}
	script, err := renderSSHIngressGuardScript(cfg)
	if err != nil {
		return err
	}
	return RunCommand(ctx, client, script)
}

// renderSSHIngressGuardScript builds the pf anchor that filters inbound
// SSH.
//
// A Scaleway Mac mini's public interface is internet-facing and its :22
// absorbs continuous brute-force traffic. Observed on a wedged runner:
// several hundred half-open connections from scanner ranges sitting in
// SYN_RCVD, well past SOMAXCONN, so the kernel dropped every new SYN.
// launchd (not sshd) owns that listener and binds it to *:22, so an
// exhausted backlog blocks the tailnet just as hard as the public
// interface, which is how a host stops accepting operator config pushes
// on both paths at once and drifts on a stale tart-kubelet.
//
// The host-side backlog drain (renderSSHReachabilityScript) reloads the
// socket but cannot win: it clears a queue that the flood refills within
// seconds. Filtering the SYNs at the pf edge removes the pressure
// instead of racing it, and lets the existing SYN_RCVD entries age out
// on their own, so a host recovers within a couple of minutes of the
// rules loading.
//
// The allow list is source-based rather than interface-based: the public
// interface name varies across hosts, while the sources we trust
// (tailnet CGNAT, loopback, the operator's egress) are the same
// everywhere. Loopback must stay open or the reachability watchdog's
// 127.0.0.1 probe reads as permanently wedged and reloads ssh every
// minute.
//
// Being interface-agnostic is also what makes the VM carve-out
// mandatory. A Tart VM's egress arrives inbound on the vmnet bridge with
// its 192.168.64.x source before it is routed and NAT'd out, so a bare
// `block drop in quick proto tcp to any port 22` matches it and drops
// every SSH the customer workload makes — private git dependencies,
// ssh:// submodules, deploy steps — silently, as a connect timeout
// rather than a refusal. The `tuist.runners` anchor cannot compensate:
// its VM rules are all `out`, and `com.apple/*` is evaluated ahead of
// anything appended to the end of /etc/pf.conf. So the VM sources get an
// explicit pass, preceded by blocks that still deny them a sibling's :22
// and every one of the host's own addresses.
//
// The vmnet range alone is not enough for the host. A VM that dials the
// host's en0, LAN or tailnet address is routed to the host itself and
// delivered to the same *:22 listener, so the flood the guard exists to
// stop could come from a customer workload. The host block uses pf's
// static `self`, which pfctl expands to the host's addresses on every
// load; the 60s re-arm reloads the file, so a new address is covered
// within a minute. The dynamic `(self)` form looks like the better fit
// and is not: xnu has no interface groups, so it resolves to the `ALL`
// kif, whose table stays empty. It loads cleanly and matches nothing.
//
// The live session's own source address is folded into the table on the
// host at render time, so a roll can never sever the connection
// carrying it. That also makes the guard self-correcting: if the
// operator's egress address changes and the configured list goes stale,
// the public dial is dropped, the drift loop falls back to the tailnet,
// and that push rewrites the table with the new address. It is not
// durable: each push replaces the previous session's source, so a path
// that has to keep working after the host loses its tailnet identity
// must be in cfg.SSHIngressAllowCIDRs.
//
// The rules load into the `com.apple/tuist.sshguard` sub-anchor, the same
// trick renderVMNATScript uses and for the same reason. A top-level
// `anchor "tuist.sshguard"` appended to /etc/pf.conf only enters the live
// ruleset when the whole file is loaded, which happens at boot; on a running
// host `pfctl -a` would populate an anchor nothing evaluates, the drift update
// would stamp HostConfigHash as converged, and the guard would sit inert until
// the next reboot. The stock pf.conf already carries `anchor "com.apple/*"`,
// so a sub-anchor underneath it is attached to the live ruleset from the
// moment it is written, and it lands ahead of anything appended to the end of
// pf.conf. That is also why nothing here edits /etc/pf.conf.
//
// A LaunchDaemon re-loads the anchor on boot and every 60s. The anchor file is
// the source of truth, so the re-arm needs no SSH session and restores the
// rules after a reboot or an external ruleset flush within a minute.
//
// Folded into the host config hash so an allow-list change re-pushes.
func renderSSHIngressGuardScript(cfg Config) (string, error) {
	allow := ""
	for _, cidr := range cfg.SSHIngressAllowCIDRs {
		ip, _, err := net.ParseCIDR(cidr)
		if err != nil || ip.To4() == nil {
			return "", fmt.Errorf("ssh ingress allow cidr %q is not an IPv4 CIDR: %v", cidr, err)
		}
		allow += ", " + cidr
	}

	return fmt.Sprintf(`set -euo pipefail

# Source address of the SSH session running this script, folded into the
# allow table so the roll can't drop the connection it arrived on.
SESSION_SRC="$(printf '%%s\n' "${SSH_CONNECTION:-}" | awk '{print $1}' | grep -E '^[0-9]+(\.[0-9]+){3}$' || true)"
SESSION_ENTRY=""
if [ -n "$SESSION_SRC" ]; then
  SESSION_ENTRY=", $SESSION_SRC"
fi

sudo mkdir -p /etc/pf.anchors
sudo tee /etc/pf.anchors/tuist.sshguard >/dev/null <<PFCONF
# Tuist runner SSH ingress guard.
#
# Keeps internet scan traffic off the host's :22 so it can't exhaust
# launchd's ssh listen backlog and lock the operator out on every
# path at once.
#
# pf is first-match-wins across 'quick' rules, so the pass lines
# MUST stay above the block. They use 'flags any' so a session that
# was already open when pf was enabled gets state instead of hitting
# the block; the default 'flags S/SA' only admits a new SYN.

table <ssh_allowed> persist { 100.64.0.0/10${SESSION_ENTRY}%s }
table <vm_ssh_sources> persist { 192.168.64.0/22 }
table <vm_ssh_private> persist { %s }

# The reachability watchdog probes 127.0.0.1:22 every minute; a
# blocked loopback reads as a permanent wedge to it.
pass in quick on lo0 proto tcp to any port 22 flags any keep state
pass in quick proto tcp from <ssh_allowed> to any port 22 flags any keep state

# A Tart VM's egress arrives inbound on the vmnet bridge before it is
# routed and NAT'd out, so the catch-all block below also swallows every
# SSH the customer workload makes. The guard protects the host's own
# listener, not the workload's outbound reach: VMs keep :22 to the
# internet, but not to a sibling VM or to any of the host's addresses.
# A VM that dials the host's LAN, public or tailnet address reaches the
# same listener as one that dials the bridge. 'self' is expanded on
# every load, and the re-arm reloads this file every minute, so a new
# host address is covered within a minute. The dynamic '(self)' form
# resolves to an empty table on macOS and would match nothing.
block drop in quick proto tcp from <vm_ssh_sources> to <vm_ssh_sources> port 22
block drop in quick proto tcp from <vm_ssh_sources> to self port 22
# Nor to a private network: the VM egress guard drops those too, but the
# pass below is quick, so whichever anchor pf evaluates first decides.
block drop in quick proto tcp from <vm_ssh_sources> to <vm_ssh_private> port 22
pass in quick proto tcp from <vm_ssh_sources> to any port 22 flags any keep state

block drop in quick proto tcp to any port 22
PFCONF

sudo tee /usr/local/bin/tuist-pf-sshguard >/dev/null <<'SSHGUARD'
#!/bin/sh
# Re-loads the SSH ingress guard into the com.apple/tuist.sshguard pf
# sub-anchor (see installSSHIngressGuard in macos-host-bootstrap). The
# anchor file is the source of truth, so this needs no SSH session and
# re-converges after a reboot or an external ruleset flush. pfctl swaps
# anchor contents atomically, so re-running is cheap and never leaves a
# window with no rules. Every run re-expands 'self' in the VM block to
# the host's current addresses, so it must reload even when the file is
# unchanged.
set -u
[ -f /etc/pf.anchors/tuist.sshguard ] || exit 0
pfctl -a "com.apple/tuist.sshguard" -f /etc/pf.anchors/tuist.sshguard
SSHGUARD
sudo chmod 0755 /usr/local/bin/tuist-pf-sshguard
sudo pfctl -E 2>/dev/null || true
sudo /usr/local/bin/tuist-pf-sshguard

sudo tee /Library/LaunchDaemons/dev.tuist.pfctl-sshguard.plist >/dev/null <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>dev.tuist.pfctl-sshguard</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/local/bin/tuist-pf-sshguard</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>StartInterval</key>
  <integer>60</integer>
  <key>StandardErrorPath</key>
  <string>/var/log/tuist-pf-sshguard.log</string>
</dict>
</plist>
PLIST
sudo chown root:wheel /Library/LaunchDaemons/dev.tuist.pfctl-sshguard.plist
sudo chmod 0644 /Library/LaunchDaemons/dev.tuist.pfctl-sshguard.plist
sudo launchctl bootout system/dev.tuist.pfctl-sshguard 2>/dev/null || true
sudo launchctl bootstrap system /Library/LaunchDaemons/dev.tuist.pfctl-sshguard.plist
`, allow, vmPrivateDestinations), nil
}

// renderNodeExporterScript is the static SSH script that installs the
// node_exporter wrapper + launchd job. The binary rides stdin and its
// drift is tracked by its own SHA in the host config hash, so this
// script carries no per-host or per-binary input.
// installTailnetResolver teaches the host OS to resolve `.ts.net` names
// through MagicDNS.
//
// tailscaled is running here, and answers MagicDNS on 100.100.100.100 like
// anywhere else — but the open-source daemon on macOS never rewrites the
// system resolver configuration, so nothing that uses ordinary OS
// resolution can see tailnet names. That is why the log shipper resolves
// through tailscaled itself rather than through the OS, and why a Tart VM
// guest resolves these names while its host does not.
//
// Programs we do not control cannot do that. `crane`, `oras` and `tart`
// all resolve through the OS, so on a builder every tailnet name is
// NXDOMAIN — which is what broke image publishing when the workflows moved
// to the tailnet-hosted registry.
//
// A scoped resolver supplies exactly what the daemon cannot, and nothing
// more: only `.ts.net` is redirected, so public DNS keeps answering for
// everything else, including the rest of tuist.dev.
func installTailnetResolver(ctx context.Context, client *ssh.Client) error {
	return RunCommand(ctx, client, renderTailnetResolverScript())
}

func renderTailnetResolverScript() string {
	return `set -euo pipefail
sudo mkdir -p /etc/resolver
# 100.100.100.100 is Tailscale's fixed MagicDNS address, not a per-host
# value, so this file is identical fleet-wide and stays inside the
# fleet-wide config hash.
sudo tee /etc/resolver/ts.net >/dev/null <<'RESOLVER'
nameserver 100.100.100.100
RESOLVER
sudo chmod 0644 /etc/resolver/ts.net
# macOS caches negative answers, and these names have been NXDOMAIN on
# this host until now, so without a flush the first lookups keep failing
# for as long as the cache holds them.
sudo dscacheutil -flushcache || true
sudo killall -HUP mDNSResponder 2>/dev/null || true
`
}

// installLocalNetworkAllowlist exempts the private address ranges a Tart
// guest can land on from macOS local network privacy.
//
// Since macOS Sequoia, a process must hold the "Local Network" permission
// to open a connection to a LAN address. There is no way to grant it
// without a user answering a dialog, and nothing on a builder runs in
// front of a person: the Actions runner is a LaunchAgent in a headless
// Aqua session. So Packer, which drives the build from the host and has
// to reach the guest it just booted, is denied.
//
// The denial is invisible in every way that matters. The guest boots
// normally, takes a DHCP lease, and listens on :22 — `nc` and `ping` from
// a shell on the same host both succeed, because that shell is a
// different process with a different permission verdict. Only Packer is
// blocked, and the block presents as silence rather than a refusal, so
// the build sits in "Waiting for SSH to become available..." until it
// times out 15 minutes later. A healthy build connects in about 20
// seconds. Nothing in the failure names the cause.
//
// This is why it hid for so long: a host that was already granted the
// permission keeps working indefinitely, so the fleet looked fine while
// every host rebuilt after the requirement arrived came back unable to
// build images at all. Recycling a host through the pool is the
// documented repair for a wedged builder, which means the repair itself
// was breaking image builds.
//
// The allowlist is the workaround the packer-plugin-tart README
// documents. It is written per host and only takes effect on the next
// boot, so a host converged by the drift path carries the setting but
// keeps failing until it restarts.
func installLocalNetworkAllowlist(ctx context.Context, client *ssh.Client) error {
	return RunCommand(ctx, client, renderLocalNetworkAllowlistScript())
}

func renderLocalNetworkAllowlistScript() string {
	// The whole of RFC1918 rather than just 192.168.64.0/24, because the
	// range vmnet hands out is Tart's to choose and has moved before.
	// Widening it costs nothing here: this exempts addresses from a
	// privacy prompt on a single-tenant build host, it does not open a
	// path that was closed.
	return `set -euo pipefail
for key in AllowedEthernetLocalNetworkAddresses AllowedWiFiLocalNetworkAddresses; do
  sudo defaults write com.apple.network.local-network "$key" -array "10.0.0.0/8" "172.16.0.0/12" "192.168.0.0/16"
done
`
}

func renderNodeExporterScript(cfg Config) string {
	resign := ""
	if cfg.RepairMetricsJobs {
		resign = `# Re-sign for the same reason as the log shipper: after an overwrite at the
# same inode, the kernel can kill the next launch as OS_REASON_CODESIGNING.
sudo codesign --force --sign - /usr/local/bin/node_exporter
`
	}
	// The textfile collector serves the readings the host sensors job writes
	// (host_sensors.go). The directory is created here, by the reader, because
	// a missing directory is a scrape error on a host without that job.
	return `set -euo pipefail
sudo mkdir -p /usr/local/bin ` + hostSensorsDir + `
sudo tee /usr/local/bin/node_exporter >/dev/null
sudo chmod 0755 /usr/local/bin/node_exporter
` + resign + `sudo tee /usr/local/bin/tuist-node-exporter-wrapper >/dev/null <<'WRAPPER'
#!/bin/sh
# Resolve the Mac mini's tailnet IPv4 fresh on every (re)start so
# Tailscale daemon restarts that re-allocate the address still leave
# node_exporter bound somewhere useful. Block briefly for the daemon
# to settle if launchd raced us during boot.
for i in 1 2 3 4 5; do
  TAILSCALE_IP="$(/usr/local/bin/tailscale ip -4 2>/dev/null | head -1)"
  if [ -n "$TAILSCALE_IP" ]; then break; fi
  sleep 2
done
if [ -z "$TAILSCALE_IP" ]; then
  echo "tailscale ip -4 returned empty; node_exporter cannot bind safely" >&2
  exit 1
fi
exec /usr/local/bin/node_exporter \
  --web.listen-address="${TAILSCALE_IP}:9100" \
  --collector.disable-defaults \
  --collector.cpu \
  --collector.diskstats \
  --collector.filesystem \
  --collector.loadavg \
  --collector.meminfo \
  --collector.netdev \
  --collector.os \
  --collector.textfile \
  --collector.textfile.directory=` + hostSensorsDir + ` \
  --collector.time \
  --collector.uname
WRAPPER
sudo chmod 0755 /usr/local/bin/tuist-node-exporter-wrapper
sudo tee /Library/LaunchDaemons/dev.tuist.node-exporter.plist >/dev/null <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>dev.tuist.node-exporter</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/local/bin/tuist-node-exporter-wrapper</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>/var/log/tuist-node-exporter.log</string>
  <key>StandardErrorPath</key><string>/var/log/tuist-node-exporter.log</string>
</dict>
</plist>
PLIST
sudo chown root:wheel /Library/LaunchDaemons/dev.tuist.node-exporter.plist
sudo chmod 0644 /Library/LaunchDaemons/dev.tuist.node-exporter.plist
sudo launchctl bootout system /Library/LaunchDaemons/dev.tuist.node-exporter.plist 2>/dev/null || true
sudo launchctl bootstrap system /Library/LaunchDaemons/dev.tuist.node-exporter.plist
`
}

// tartKubeletLogPath is the launchd StandardOut/StandardError sink for the
// tart-kubelet job (see renderLaunchdPlist). It is the file the log shipper
// tails, and the reason this whole agent exists: everything the reconciler,
// node agent and volume manager log lands here and nowhere else.
const tartKubeletLogPath = "/var/log/tart-kubelet.log"

// tartKubeletLogJob is the Loki `job` label the tart-kubelet host log ships
// under. Queries in dashboards and runbooks select on it, so treat it as an
// interface: renaming it orphans every saved query.
const tartKubeletLogJob = "tuist-macos-tart-kubelet"

// renderLogShipperScript is what the host config hash folds in: whichever of
// the two scripts this config would actually push. Turning host logging off
// therefore moves the fleet hash, which is what makes the drift loop deliver
// the uninstall — a disable that did not move the hash would never reach a
// single host.
func renderLogShipperScript(cfg Config) string {
	if !logShippingConfigured(cfg) {
		return renderLogShipperUninstallScript()
	}
	return renderLogShipperInstallScript(cfg)
}

// renderLogShipperUninstallScript removes the agent and the state it owns.
//
// The positions file goes with it, deliberately. It records how far into
// /var/log/tart-kubelet.log the agent had shipped, and that file keeps growing
// while the agent is off — so a re-enable that resumed from the stale offset
// would replay the entire disabled window in one burst, which is the cost the
// feature flag was flipped to avoid. Dropping it makes a re-enable start at the end of the file, the
// same as a first install.
//
// /var/log/tuist-log-shipper.log is left in place: it holds the agent's own
// diagnostics, which are the first thing anyone reads when asking why host
// logging was turned off.
func renderLogShipperUninstallScript() string {
	return `set -euo pipefail
PLIST=/Library/LaunchDaemons/dev.tuist.log-shipper.plist
sudo launchctl bootout system "$PLIST" 2>/dev/null || true
sudo rm -f "$PLIST"
sudo rm -f /usr/local/bin/tuist-log-shipper
sudo rm -rf /var/lib/tuist-log-shipper
`
}

// renderLogShipperInstallScript is the SSH script that installs the
// tuist-log-shipper binary + launchd job. The binary rides stdin and its drift
// is tracked by its own SHA in the host config hash; the push URL, env label
// and node name are substituted here, so this script is config-shaped and
// folds into the hash.
//
// /var/log/tart-kubelet.log is tailed, and with host SSH configured the
// sshd and sudo lines in hostSSHAuthLog. The other host logs (tailscaled,
// node_exporter, the shipper's own) are either already observable by other
// means or are diagnostics for the transport itself — shipping the shipper's
// push failures through the shipper would turn one outage into a loop.
func renderLogShipperInstallScript(cfg Config) string {
	args := []string{
		"/usr/local/bin/tuist-log-shipper",
		"--url=" + cfg.LogShipURL,
		"--file=" + tartKubeletLogJob + "=" + tartKubeletLogPath,
	}
	if hostSSHCAKey(cfg) != "" {
		// Who logged in with which certificate, and what they ran with
		// sudo (installHostSSH streams both into the file).
		args = append(args, "--file="+hostSSHAuthLogJob+"="+hostSSHAuthLog)
	}
	if cfg.NodeName != "" {
		// Explicit rather than relying on the agent's os.Hostname() default,
		// for the same reason tart-kubelet takes --node-name explicitly: macOS
		// will happily let a DHCP lease rename the host out from under the
		// value SetHostname wrote, and an `instance` label that drifts is worse
		// than no label at all.
		args = append(args, "--instance="+cfg.NodeName)
	}
	if cfg.LogShipEnv != "" {
		args = append(args, "--env="+cfg.LogShipEnv)
	}
	var programArgs strings.Builder
	for _, arg := range args {
		programArgs.WriteString("\n    <string>")
		programArgs.WriteString(xmlEscape(arg))
		programArgs.WriteString("</string>")
	}

	// The reload mirrors loadTartKubeletLaunchd's content comparison rather
	// than the unconditional bootout+bootstrap the older install steps use:
	// every re-registration is a Background Task Management event, and BTM
	// stops honouring KeepAlive for a job that churns too often. The common
	// drift case is a binary bump with identical args, which `kickstart -k`
	// handles without touching BTM at all.
	//
	// Unlike loadTartKubeletLaunchd, a job that fails to come up is NOT an
	// error here. A drift roll that failed on the log shipper would block the
	// tart-kubelet and firewall config it also carries — letting the logging
	// path wedge the fleet it is supposed to observe. launchd's KeepAlive
	// retries on its own, and the failure is visible both in
	// /var/log/tuist-log-shipper.log and as this host going quiet in Loki.
	return fmt.Sprintf(`set -euo pipefail
sudo mkdir -p /usr/local/bin /var/lib/tuist-log-shipper
sudo tee /usr/local/bin/tuist-log-shipper >/dev/null
sudo chmod 0755 /usr/local/bin/tuist-log-shipper
# Re-sign in place because
# overwriting the binary at the same inode leaves AMFI validating the new pages
# against the old cdhash, and the kernel kills the next launch as
# OS_REASON_CODESIGNING.
sudo codesign --force --sign - /usr/local/bin/tuist-log-shipper

PLIST=/Library/LaunchDaemons/dev.tuist.log-shipper.plist
NEW="$(mktemp)"
trap 'rm -f "$NEW"' EXIT
cat >"$NEW" <<'LOGSHIPPER_PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>dev.tuist.log-shipper</string>
  <key>ProgramArguments</key>
  <array>%[1]s
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>/var/log/tuist-log-shipper.log</string>
  <key>StandardErrorPath</key><string>/var/log/tuist-log-shipper.log</string>
</dict>
</plist>
LOGSHIPPER_PLIST

if cmp -s "$NEW" "$PLIST" && sudo launchctl print system/dev.tuist.log-shipper >/dev/null 2>&1; then
  sudo launchctl kickstart -k system/dev.tuist.log-shipper 2>/dev/null || true
else
  sudo cp "$NEW" "$PLIST"
  sudo chown root:wheel "$PLIST"
  sudo chmod 0644 "$PLIST"
  sudo launchctl bootout system "$PLIST" 2>/dev/null || true
  sudo launchctl bootstrap system "$PLIST" 2>/dev/null || true
fi
`, programArgs.String())
}

// xmlEscape makes a launchd plist <string> safe for values the operator
// substitutes. A push URL with a query string is the realistic case: a bare `&`
// makes the plist malformed, launchd refuses to load the job, and the host goes
// quiet with no other symptom.
func xmlEscape(s string) string {
	replacer := strings.NewReplacer(
		"&", "&amp;",
		"<", "&lt;",
		">", "&gt;",
		`"`, "&quot;",
		"'", "&apos;",
	)
	return replacer.Replace(s)
}

// === SSH helpers ===========================================================

func RunCommand(ctx context.Context, client *ssh.Client, cmd string) error {
	return RunCommandWithStdin(ctx, client, cmd, nil)
}

// stdin is an io.Reader rather than a string so callers streaming the
// multi-MB bootstrap binaries can pass bytes.NewReader over the
// operator's resident slice — no per-call copy. The reader is read
// once and never mutated, so concurrent reconciles can share the same
// backing slice safely.
func RunCommandWithStdin(ctx context.Context, client *ssh.Client, cmd string, stdin io.Reader) error {
	return runCommand(ctx, client, cmd, stdin, nil)
}

// RunCommandOutput is RunCommandWithStdin returning the command's stdout.
func RunCommandOutput(ctx context.Context, client *ssh.Client, cmd string, stdin io.Reader) (string, error) {
	var stdout bytes.Buffer
	err := runCommand(ctx, client, cmd, stdin, &stdout)
	if err != nil && ctx.Err() != nil {
		// runCommand returned on the context without waiting for the
		// session, which may still be writing to stdout.
		return "", err
	}
	return stdout.String(), err
}

func runCommand(ctx context.Context, client *ssh.Client, cmd string, stdin io.Reader, stdout io.Writer) error {
	session, err := client.NewSession()
	if err != nil {
		return err
	}
	defer session.Close()

	if stdin != nil {
		session.Stdin = stdin
	}
	if stdout != nil {
		session.Stdout = stdout
	}

	var stderr bytes.Buffer
	session.Stderr = &stderr

	done := make(chan error, 1)
	go func() {
		done <- session.Run(cmd)
	}()
	select {
	case <-ctx.Done():
		_ = session.Signal(ssh.SIGTERM)
		return ctx.Err()
	case err := <-done:
		if err != nil {
			return fmt.Errorf("ssh exec %q: %w (stderr: %s)", cmd, err, stderr.String())
		}
		return nil
	}
}

func b64(b []byte) string {
	return base64.StdEncoding.EncodeToString(b)
}

func sha256Hex(b []byte) string {
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}

// ValidateImageMirror checks one ImageMirrors entry against the form
// tart-kubelet's `--image-mirror` accepts, `<upstream>=http(s)://host[:port]`.
// tart-kubelet refuses to start on a malformed flag, so the operator checks
// before it pushes one to every rack host.
func ValidateImageMirror(mirror string) error {
	upstream, endpoint, ok := strings.Cut(mirror, "=")
	if !ok || upstream == "" || strings.ContainsAny(upstream, "/=") {
		return fmt.Errorf("image mirror %q is not <upstream>=<endpoint>", mirror)
	}
	u, err := url.Parse(endpoint)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" || strings.Trim(u.Path, "/") != "" || u.RawQuery != "" {
		return fmt.Errorf("image mirror %q: the endpoint must be http(s)://host[:port]", mirror)
	}
	return nil
}
