// Package tart drives the local `tart` CLI on the Mac mini this
// tart-kubelet instance is running on.
//
// The kubelet runs as root via launchd and shells out directly. No SSH:
// the agent owns the host. Pods scheduled to this Node become VMs
// managed here.
package tart

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// Client wraps the local `tart` binary.
type Client struct {
	// Binary is the path to the `tart` CLI on this Mac mini.
	// Defaults to /usr/local/bin/tart, the wrapper script the
	// CAPI provider's bootstrap step writes around the pinned
	// tart.app bundle at /usr/local/lib/tart/<version>.
	Binary string

	// HomeDir overrides TART_HOME for an isolated VM store. Empty inherits the
	// process environment. Sandbox experiments must not share the kubelet's
	// store: its orphan collector owns all non-Pod VMs there.
	HomeDir string
	// ExtraEnv is host-owned runtime configuration; never put guest credentials here.
	ExtraEnv []string
	// LaunchGuard serializes the final CI start against native sandbox admission.
	// It must return quickly; slow reclamation belongs to the sandbox worker.
	LaunchGuard func(context.Context, string) (func(), error)

	// UserDataDir is the host directory where per-VM env files live.
	// Defaults to /var/lib/tart-userdata. The kubelet stages
	// /var/lib/tart-userdata/<vm>/tuist.env before `tart run` and
	// shares the directory into the guest as `env`.
	UserDataDir string

	// LogDir is where per-VM `tart run` stdout/stderr is redirected.
	// Defaults to /var/log/tart-vms.
	LogDir string

	// EnsureGUISession runs before each `tart run` to verify the
	// calling user holds a live Aqua launchd session — required
	// for VZ HostKey creation on macOS guests. `New()` wires this
	// to EnsureRealGUISession; tests construct Client directly and
	// leave it nil to skip the check.
	EnsureGUISession func(ctx context.Context) error

	// BackgroundPull is the command a background pull (InBackground) runs
	// under, ahead of `tart`. New() sets macOS's `taskpolicy -b`, which runs
	// the pull at background QoS, so the host schedules running VMs' CPU and
	// disk I/O first. Empty runs it like any other pull.
	BackgroundPull []string
	// PullTimeout overrides the normal CI pull deadline for isolated stores.
	// Zero keeps the default; callers still bound the parent context.
	PullTimeout time.Duration
}

// New returns a Client with sensible defaults.
//
// It turns off Tart's auto-prune, as the macOS sandbox store does. Before a
// pull, Tart compares the image's virtual disk size, not what the pull
// writes, against free space and deletes cached images, oldest first, until
// it fits (`Prune.reclaimIfNeeded`). Disks are sparse: an Xcode bundle's
// runner image is 240 to 290 GB virtual on a host with 330 to 560 GiB free,
// so Tart would delete images the GC keeps on purpose, such as a pool's
// previous release, kept as its rollback target. The GC and staging's
// roomToPull own the host's image space instead.
func New() *Client {
	return &Client{
		Binary:           "/usr/local/bin/tart",
		UserDataDir:      "/var/lib/tart-userdata",
		LogDir:           "/var/log/tart-vms",
		EnsureGUISession: EnsureRealGUISession,
		BackgroundPull:   []string{"/usr/sbin/taskpolicy", "-b"},
		ExtraEnv:         []string{"TART_NO_AUTO_PRUNE=1"},
	}
}

// VM is the subset of `tart get` / `tart list` JSON we care about.
//
// `tart list` returns Name in the JSON; `tart get` doesn't (it's
// implicit in the path argument). Get() therefore stamps Name from
// the caller after Unmarshal.
type VM struct {
	Name   string `json:"Name,omitempty"`
	Source string `json:"Source"`
	State  string `json:"State"`
	CPU    int    `json:"CPU"`
	Memory int    `json:"Memory"`
	Size   vmSize `json:"Size"`
	Disk   vmSize `json:"Disk"`
}

// vmSize tolerates Tart's inconsistent Size encoding across subcommands:
// `tart list --format json` emits an integer (72), while `tart get
// --format json` emits a quoted decimal string ("72.660"). A plain int64
// field unmarshals the former but errors on the latter — and because Get()
// surfaces that error, ensureGolden's warm-path probe (`tart get <golden>`)
// failed on EVERY call, fell through to the cold path, and re-pulled the
// golden each recycle instead of cloning from it. The GC/label path was
// unaffected because it reads `tart list`. Size isn't load-bearing; this
// type just keeps VM unmarshal from failing on either form.
type vmSize int64

func (s *vmSize) UnmarshalJSON(b []byte) error {
	str := strings.Trim(string(b), `"`)
	if str == "" || str == "null" {
		return nil
	}
	f, err := strconv.ParseFloat(str, 64)
	if err != nil {
		return nil
	}
	*s = vmSize(f)
	return nil
}

// Per-operation timeouts bound how long a single `tart` invocation may
// run before exec.CommandContext kills it. A hung `tart` call (observed
// in prod stalling a node's VM provisioning for minutes — pod stuck
// Pending, zero events) would otherwise block the single-concurrency
// reconcile worker indefinitely; with a deadline the caller gets an
// error and retries on its normal cadence, so a wedged op self-heals
// instead of stranding the Pod. Package-level vars (not consts) so
// tests can shrink them.
//
// A pull's deadline is the slowest link a golden can still arrive over,
// because a killed pull starts again from nothing: it unlocks its
// temporary directory, and the next `tart` command other than pull or
// clone (tart-kubelet runs `tart list` and `tart get` all the time)
// garbage-collects it. Golden pulls run outside the reconcile, one per
// host, so a hung pull holds only that host's golden queue. Evidence: on
// 2026-11-21 larch's ten minis pulled 55 to 62 GB images from ghcr.io at
// about 220 Mbit/s each (2.2 Gbit/s for the site). Each needed about 37
// minutes, so with a 20 minute deadline 133 of 159 staged pulls failed
// and runner Pods waited on pulls for up to 50 minutes. An hour finishes
// such a pull down to about 140 Mbit/s and matches the prewarm and follow
// bounds (podagent's defaultPrewarmTimeout).
//
// A background pull (InBackground) stages an image ahead of the Pods that
// need it, at half Tart's network concurrency, so it is slower, and the
// deploy's staging gate is what waits on it: it gets backgroundPullTimeout.
// The host pulls one image at a time, so a Pod that needs another image it
// lacks waits behind such a pull for as long as it runs.
// On 2026-12-03 canary's only Mac pulled two stacked bundle images in 32 and
// 39 minutes, and bundle-26's failed at the hour, so the gate held every
// canary deploy.
var (
	pullTimeout           = time.Hour
	backgroundPullTimeout = 3 * time.Hour
	cloneTimeout          = 5 * time.Minute
	setTimeout            = 1 * time.Minute
	deleteTimeout         = 5 * time.Minute
	queryTimeout          = 30 * time.Second
	// runWaitDelay bounds how long Wait blocks for the I/O pipes to
	// close after the timeout context kills the process (see run).
	runWaitDelay = 2 * time.Second
)

// Pull invokes `tart pull <image>`. Idempotent — Tart skips re-download
// when the image is already cached.
func (c *Client) Pull(ctx context.Context, image string) error {
	return c.PullFrom(ctx, image, false)
}

// PullFrom is Pull with `--insecure` when insecure is set, which makes Tart
// speak plain HTTP to the registry the reference names. Tart has no other
// notion of a mirror: a rack's image cache is reached by naming it in the
// reference.
func (c *Client) PullFrom(ctx context.Context, image string, insecure bool) error {
	name, args := c.Binary, withInsecure([]string{"pull"}, insecure, image)
	if IsInBackground(ctx) {
		name, args = c.backgroundPull(args)
	}
	timeout := c.PullTimeout
	if timeout <= 0 && IsInBackground(ctx) {
		timeout = backgroundPullTimeout
	}
	if timeout <= 0 {
		timeout = pullTimeout
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	_, err := c.run(ctx, name, args...)
	if err != nil && ctx.Err() != nil {
		return fmt.Errorf("pull %s: %w", image, ctx.Err())
	}
	return err
}

// backgroundPull is the command and arguments that run the `tart` arguments
// args as a background pull: at backgroundPullConcurrency, under
// BackgroundPull.
func (c *Client) backgroundPull(args []string) (string, []string) {
	args = append(args, "--concurrency", strconv.Itoa(backgroundPullConcurrency))
	if len(c.BackgroundPull) == 0 {
		return c.Binary, args
	}
	return c.BackgroundPull[0], append(append(append([]string{}, c.BackgroundPull[1:]...), c.Binary), args...)
}

// StartPull starts `tart pull image` (with `--insecure` when insecure is
// set, as PullFrom) as a background pull in a session of
// its own, so it outlives this process as a VM's `tart run` does (Start):
// tart-kubelet restarts on every host with each release, and a pull it runs
// as its child dies with it. A shell around the pull appends its output to
// dir/output and, once it exits, writes its exit status to dir/status. The
// shell's process ID, returned, is also its process group's. exited closes
// when the pull exits while this process lives. The pull has no deadline;
// the caller kills the group when it runs too long.
func (c *Client) StartPull(image string, insecure bool, dir string) (pid int, exited <-chan struct{}, err error) {
	name, args := c.backgroundPull(withInsecure([]string{"pull"}, insecure, image))
	const script = `"$@" >>"$0/output" 2>&1; echo $? >"$0/status.tmp" && mv "$0/status.tmp" "$0/status"`
	cmd := exec.Command("/bin/sh", append([]string{"-c", script, dir, name}, args...)...)
	cmd.Env = c.environment()
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err := cmd.Start(); err != nil {
		return 0, nil, err
	}
	done := make(chan struct{})
	go func() {
		_ = cmd.Wait()
		close(done)
	}()
	return cmd.Process.Pid, done, nil
}

// backgroundPullConcurrency is the network concurrency of a background pull,
// half of Tart's default of 4, so it leaves running VMs most of the host's
// link.
const backgroundPullConcurrency = 2

type backgroundPullKey struct{}

// InBackground marks the pulls made with ctx as background work: an image
// pulled ahead of the Pods that will clone it, which must not slow the jobs
// the host is running. They run under BackgroundPull with
// backgroundPullConcurrency.
func InBackground(ctx context.Context) context.Context {
	return context.WithValue(ctx, backgroundPullKey{}, true)
}

// IsInBackground reports whether ctx was marked with InBackground.
func IsInBackground(ctx context.Context) bool {
	background, _ := ctx.Value(backgroundPullKey{}).(bool)
	return background
}

// Clone invokes `tart clone <source> <name>`.
func (c *Client) Clone(ctx context.Context, source, name string) error {
	return c.CloneFrom(ctx, source, name, false)
}

// CloneFrom is Clone with `--insecure` when insecure is set, for a source
// pulled over plain HTTP: should the local copy be gone, Tart pulls it again
// from the registry the reference names.
//
// Callers clone only once they have found no usable VM under name, so a
// directory still there is a leftover and is replaced, as every Tart before
// 2.40.1 did. From 2.40.1 Tart refuses to clone over any existing directory
// without `--overwrite`, including one too incomplete for `tart delete` to
// recognize, which would wedge that name for good. The flag is passed only
// after that refusal because older Tart rejects it. Tart still refuses to
// replace a running VM, with or without it.
func (c *Client) CloneFrom(ctx context.Context, source, name string, insecure bool) error {
	ctx, cancel := context.WithTimeout(ctx, cloneTimeout)
	defer cancel()
	_, err := c.run(ctx, c.Binary, withInsecure([]string{"clone"}, insecure, source, name)...)
	if isAlreadyExists(err) {
		_, err = c.run(ctx, c.Binary, withInsecure([]string{"clone", "--overwrite"}, insecure, source, name)...)
	}
	return err
}

func withInsecure(command []string, insecure bool, args ...string) []string {
	if insecure {
		command = append(command, "--insecure")
	}
	return append(command, args...)
}

// Set configures cpu/memory for a cloned VM. Pass 0 to leave a
// parameter at the image default.
func (c *Client) Set(ctx context.Context, name string, cpu, memoryMB int) error {
	args := []string{"set", name}
	if cpu > 0 {
		args = append(args, "--cpu", fmt.Sprintf("%d", cpu))
	}
	if memoryMB > 0 {
		args = append(args, "--memory", fmt.Sprintf("%d", memoryMB))
	}
	if len(args) == 2 {
		return nil
	}
	ctx, cancel := context.WithTimeout(ctx, setTimeout)
	defer cancel()
	_, err := c.run(ctx, c.Binary, args...)
	return err
}

// ResizeDisk grows a stopped VM's disk to sizeGB decimal gigabytes (`tart set
// --disk-size`). Tart only grows a disk and treats the current size as a
// no-op, so a re-run on the same clone is safe. A stacked clone grows its
// writable overlay, which needs macOS 27 and a size aligned to the stack's
// block size. The guest still has to grow its APFS container into the space.
func (c *Client) ResizeDisk(ctx context.Context, name string, sizeGB int) error {
	ctx, cancel := context.WithTimeout(ctx, setTimeout)
	defer cancel()
	_, err := c.run(ctx, c.Binary, "set", name, "--disk-size", fmt.Sprintf("%d", sizeGB))
	return err
}

// SetDisplay sets a stopped VM's display (`tart set --display`), such as
// "2560x1600px@220". The @PPI suffix needs the macOS sandbox runtime's Tart
// (macosandbox/runtime/tart.patch backports it); upstream 2.42.0 rejects it.
func (c *Client) SetDisplay(ctx context.Context, name, display string) error {
	ctx, cancel := context.WithTimeout(ctx, setTimeout)
	defer cancel()
	_, err := c.run(ctx, c.Binary, "set", name, "--display", display)
	return err
}

// RegenerateIdentity gives a freshly-cloned macOS VM its own device identity.
// `tart clone` copies the source VM's ECID (VZMacMachineIdentifier) verbatim,
// so every clone off one golden base presents the SAME serial + IOPlatformUUID
// to Apple. Concurrent clones then collide at Apple's MobileAsset
// personalization: the signed asset catalog fails to verify on a fraction of
// them (mobileassetd CSSMERR_CSP_VERIFY_FAILED), which surfaces as the
// intermittent `xcodebuild -downloadComponent MetalToolchain` exit-70 failure.
// `tart set --random-serial` mints a fresh VZMacMachineIdentifier (arm64 only);
// the serial and IOPlatformUUID derive from it, so each clone becomes a distinct
// device. Must run while the VM is stopped — i.e. right after clone, before run.
func (c *Client) RegenerateIdentity(ctx context.Context, name string) error {
	ctx, cancel := context.WithTimeout(ctx, setTimeout)
	defer cancel()
	_, err := c.run(ctx, c.Binary, "set", name, "--random-serial")
	return err
}

// RegenerateMAC gives a stopped VM a new MAC. Guests on the host's bridge may
// have learned the one it ran with, and its DHCP lease outlives the run.
func (c *Client) RegenerateMAC(ctx context.Context, name string) error {
	ctx, cancel := context.WithTimeout(ctx, setTimeout)
	defer cancel()
	_, err := c.run(ctx, c.Binary, "set", name, "--random-mac")
	return err
}

// RunHandle exposes the lifecycle of a backgrounded `tart run`
// process. The reconciler stashes one in its Store entry alongside
// the VM name so it can detect the process exiting without depending
// on the IP poll alone.
type RunHandle struct {
	// Name is the Tart VM name the process was started for.
	Name string

	// LogPath is where the process's stdout/stderr was redirected.
	// Surfaced in error messages so operators can `tail` it.
	LogPath string

	done         chan struct{}
	exitErr      error
	exitedAt     time.Time
	vncReady     chan struct{}
	vncReadyOnce sync.Once
	vncMu        sync.RWMutex
	vncInfo      *VNCInfo
}

// Done returns a channel that is closed once the process exits.
// Useful for callers that want to block; Exited() is the
// non-blocking variant.
func (h *RunHandle) Done() <-chan struct{} { return h.done }

// Exited reports whether the `tart run` process has terminated. The
// returned error is whatever cmd.Wait observed — a nil err with
// ok=true means a clean exit (rare for a long-lived VM process,
// usually a sign of an internal Tart shutdown). Safe for concurrent
// use: writes to exitErr happen-before close(done) in the launcher
// goroutine, and reads happen after the receive on done returns.
func (h *RunHandle) Exited() (err error, ok bool) {
	select {
	case <-h.done:
		return h.exitErr, true
	default:
		return nil, false
	}
}

// ExitedAt returns when the `tart run` process actually terminated, and
// whether it has. Zero time with ok=false while the VM is still up.
// Safe for concurrent use on the same happens-before as Exited.
func (h *RunHandle) ExitedAt() (at time.Time, ok bool) {
	select {
	case <-h.done:
		return h.exitedAt, true
	default:
		return time.Time{}, false
	}
}

// VNCInfo is Tart's generated host-local VNC endpoint. The password is
// sensitive host/control-plane data; do not publish it to Pod annotations,
// guest env, or normal logs.
type VNCInfo struct {
	Host     string
	Port     int
	Password string
}

// URL returns a VNC URL containing Tart's generated password.
func (i VNCInfo) URL() string {
	return vncURL(i.Host, i.Port, i.Password)
}

// RedactedURL returns a VNC URL safe for logs.
func (i VNCInfo) RedactedURL() string {
	return vncURL(i.Host, i.Port, "REDACTED")
}

// VNCInfo returns the parsed VNC endpoint when Tart has printed it.
func (h *RunHandle) VNCInfo() (VNCInfo, bool) {
	h.vncMu.RLock()
	defer h.vncMu.RUnlock()
	if h.vncInfo == nil {
		return VNCInfo{}, false
	}
	return *h.vncInfo, true
}

// WaitVNCInfo blocks until Tart prints the generated VNC endpoint, the run
// process exits, or ctx is cancelled.
func (h *RunHandle) WaitVNCInfo(ctx context.Context) (VNCInfo, error) {
	select {
	case <-h.vncReady:
		if info, ok := h.VNCInfo(); ok {
			return info, nil
		}
		return VNCInfo{}, fmt.Errorf("tart run exited before VNC endpoint was observed")
	case <-ctx.Done():
		return VNCInfo{}, ctx.Err()
	}
}

func (h *RunHandle) setVNCInfo(info VNCInfo) {
	h.vncMu.Lock()
	if h.vncInfo == nil {
		h.vncInfo = &info
	}
	h.vncMu.Unlock()
	h.vncReadyOnce.Do(func() { close(h.vncReady) })
}

func (h *RunHandle) closeVNCInfo() {
	h.vncReadyOnce.Do(func() { close(h.vncReady) })
}

// RunOptions controls how Tart boots a VM.
type RunOptions struct {
	// DetachedLogs gives persistent sandbox processes regular-file stdout/stderr
	// so a kubelet restart cannot break their pipes. Incompatible with VNC.
	DetachedLogs bool
	// Suspendable selects the device configuration required by Apple's save/restore
	// API. Keep this and all disk/share attachments identical across resumptions.
	Suspendable bool

	// Nested exposes virtualization extensions to a Linux guest (`tart run
	// --nested`, Apple Silicon M3 or later on macOS 15 or later), so the guest
	// gets /dev/kvm. Apple offers it to Linux guests only.
	Nested bool

	// SharedDirs are Tart --dir mounts, for example env:/path:ro.
	SharedDirs []string

	// Disks are additional block devices attached via `tart run --disk
	// <path>`, on top of the VM's root disk. The list is plural
	// from day one so generic user-declared volumes (spec #69) compose
	// without a wrapper change; v1 passes at most one.
	Disks []string

	// USBDiskRequests, when set, is the host-only directory a Tart built from
	// infra/tart-build reads USB disk hot-plug requests from
	// (`--usb-disk-requests`, see podagent.BlockVolumes).
	USBDiskRequests string

	// VNC enables Tart's host-owned experimental VNC server while keeping
	// the VM headless. Tart prints a one-time password; Run captures it
	// into RunHandle and redacts it from the VM log.
	VNC bool
}

// StartWithOptions launches a VM in the background and returns a handle as
// soon as the `tart run` process has started. It does not wait for the guest:
// a returned handle is NOT admission or readiness evidence. The caller must
// keep the capacity charged, watch Done, and wait for the guest (Tart.IP or
// WaitReady) outside the kubelet's reconcile worker. Cancellation never kills
// a VM started successfully. A VM's lifetime is bound by its Pod's, not by an
// in-process timeout: a slow guest stays alive across reconciles.
//
// Tart quirks accommodated here:
//   - `tart run` is foreground-only. We start it directly from Go with
//     `Setsid: true` so it gets its own session and process group.
//     Earlier we wrapped it in `sh -c 'tart … &'` — that left tart
//     in the same pgid as tart-kubelet, so `launchctl bootout`
//     during a kubelet upgrade signalled the whole group and killed
//     the running VM. Setsid puts the VM out of reach of those
//     signals; the tart-kubelet's startup state-recovery pass then
//     re-binds it on the next reconcile.
//   - We deliberately do NOT use `nohup` — it requires a controlling
//     TTY to detach from, and launchd-spawned processes don't have
//     one. With Setsid we don't need it.
func (c *Client) StartWithOptions(ctx context.Context, name string, opts RunOptions) (*RunHandle, error) {
	if opts.DetachedLogs && opts.VNC {
		return nil, errors.New("detached logs cannot expose VNC credentials")
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if err := os.MkdirAll(c.LogDir, 0o755); err != nil {
		return nil, fmt.Errorf("mkdir log dir: %w", err)
	}

	// VZ HostKey creation needs a live Aqua session; without it
	// `tart run` exits in <1s with `VZErrorDomain Code=-9 / Failed
	// to create new HostKey` and the Pod stalls in
	// TartCreateFailed. Verify (and reanimate) the session here
	// rather than after the fact — the runner's immediate-exit check
	// would otherwise just observe the exit on every retry forever.
	if c.EnsureGUISession != nil {
		if err := c.EnsureGUISession(ctx); err != nil {
			return nil, fmt.Errorf("ensure gui session: %w", err)
		}
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}

	// Host-cache the VM's disk-image reads. Tart's default (caching=automatic)
	// leaves read throughput on the table for our read/page-in-heavy build
	// workload (compilers + dylibs paged in per task). An on-host A/B on a
	// runner Mac mini measured ~1.8x faster warm reads with caching=cached
	// (7.7 vs 4.2 GB/s) and no durability tradeoff — these VMs are ephemeral
	// (cloned per Pod, discarded on exit), so host caching is pure upside.
	args := []string{"run", name}
	if opts.Suspendable {
		args = append(args, "--suspendable")
	}
	if opts.Nested {
		args = append(args, "--nested")
	}
	if opts.VNC {
		// Keep Tart's generated-password VNC server, but attach the VM view so
		// Virtualization.framework has a real display surface to mirror after
		// the macOS guest auto-login session starts.
		args = append(args, "--vnc-experimental", "--graphics")
	} else {
		args = append(args, "--no-graphics")
	}
	// Without --no-audio (and without --suspendable, which implies it), Tart
	// bridges the guest's Apple Virtual Sound Device to the host's CoreAudio:
	// VZHostAudioInputStreamSource (the host microphone) and
	// VZHostAudioOutputStreamSink. On fleet hosts that made the guest's
	// AVAudioPlayer.prepareToPlay() block ~270 s in
	// HALC_ProxyIOContext::_TellServerAboutStreamUsage, while the same image
	// with Tart's null speaker (sandboxes) prepares in under 0.1 s. Nobody
	// listens to a datacenter Mac mini, so keep only the null speaker.
	args = append(args, "--no-audio")
	args = append(args, "--root-disk-opts", "caching=cached")
	for _, dir := range opts.SharedDirs {
		args = append(args, "--dir", dir)
	}
	// Additional block devices.
	// Attached plainly: unlike the root disk (whose caching is set via the
	// dedicated --root-disk-opts flag), tart 2.32's `--disk` takes a bare
	// path (with only `:ro`-style flags), so a `:caching=cached` suffix here
	// is parsed as part of the path and fails the attach. The branch is a
	// CoW clone, as ephemeral as the VM, so default caching is fine.
	for _, disk := range opts.Disks {
		args = append(args, "--disk", disk)
	}
	if opts.USBDiskRequests != "" {
		args = append(args, "--usb-disk-requests", opts.USBDiskRequests)
	}

	if c.LaunchGuard != nil {
		release, err := c.LaunchGuard(ctx, name)
		if err != nil {
			return nil, err
		}
		defer release()
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	logPath := filepath.Join(c.LogDir, name+".log")
	logFile, err := os.OpenFile(logPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
	if err != nil {
		return nil, fmt.Errorf("open vm log: %w", err)
	}

	// Bare exec.Command (NOT CommandContext) so the parent ctx
	// cancelling — kubelet shutdown, reconcile timeout — doesn't
	// SIGKILL the VM. Setsid + cmd.Start (no Wait) leaves tart
	// running independently.
	cmd := exec.Command(c.Binary, args...)
	cmd.Env = c.environment()
	if opts.VNC {
		// Tart otherwise opens the VNC URL via NSWorkspace when --graphics is
		// present. CI=1 keeps the URL on stdout where copyTartOutput can parse
		// and redact the generated password.
		cmd.Env = append(cmd.Env, "CI=1")
	}
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}

	var stdout, stderr io.ReadCloser
	if opts.DetachedLogs {
		cmd.Stdout, cmd.Stderr = logFile, logFile
	} else {
		stdout, err = cmd.StdoutPipe()
		if err != nil {
			_ = logFile.Close()
			return nil, fmt.Errorf("open tart stdout pipe: %w", err)
		}
		stderr, err = cmd.StderrPipe()
		if err != nil {
			_ = logFile.Close()
			return nil, fmt.Errorf("open tart stderr pipe: %w", err)
		}
	}

	handle := &RunHandle{
		Name:     name,
		LogPath:  logPath,
		done:     make(chan struct{}),
		vncReady: make(chan struct{}),
	}

	if err := cmd.Start(); err != nil {
		_ = logFile.Close()
		return nil, fmt.Errorf("start tart run: %w", err)
	}

	var outputWG sync.WaitGroup
	var logMu sync.Mutex
	if !opts.DetachedLogs {
		outputWG.Add(2)
		go copyTartOutput(stdout, logFile, &logMu, handle, &outputWG)
		go copyTartOutput(stderr, logFile, &logMu, handle, &outputWG)
	}

	// Single launcher goroutine owns cmd.Wait for the lifetime of
	// the process. Writing exitErr before close(done) gives readers
	// of Exited() a happens-before relationship on the field — no
	// extra mutex needed.
	go func() {
		handle.exitErr = cmd.Wait()
		// Stamped here, next to Wait, because this is the only moment
		// the real exit time is observable. The reconciler notices the
		// stop on its next poll, up to a poll interval plus teardown
		// later, so a timestamp taken there would date the billing
		// session from when we looked rather than from when the process
		// ended. Same happens-before as exitErr: written before
		// close(done), read only after a receive on it.
		handle.exitedAt = time.Now()
		outputWG.Wait()
		_ = logFile.Close()
		handle.closeVNCInfo()
		close(handle.done)
	}()

	return handle, nil
}

// LogTail returns the last n lines of the process's Tart log, best-effort.
func (h *RunHandle) LogTail(n int) string { return tailFile(h.LogPath, n) }

// tailFile returns the last n non-empty lines of a file, best-effort.
// Used to surface the tail of a VM's tart log in an error when the VM
// exits immediately, since the log path itself is host-local and not
// reachable from wherever the Pod status is read.
func tailFile(path string, n int) string {
	data, err := os.ReadFile(path)
	if err != nil {
		return fmt.Sprintf("(could not read %s: %v)", path, err)
	}
	lines := strings.Split(strings.TrimRight(string(data), "\n"), "\n")
	if len(lines) > n {
		lines = lines[len(lines)-n:]
	}
	return strings.Join(lines, "\n")
}

var vncURLPattern = regexp.MustCompile(`vnc://\S+`)

func copyTartOutput(r io.Reader, logFile *os.File, logMu *sync.Mutex, handle *RunHandle, wg *sync.WaitGroup) {
	defer wg.Done()

	scanner := bufio.NewScanner(r)
	for scanner.Scan() {
		line := scanner.Text()
		redacted := vncURLPattern.ReplaceAllStringFunc(line, func(raw string) string {
			suffix := ""
			trimmed := strings.TrimRight(raw, ".,)")
			suffix = strings.TrimPrefix(raw, trimmed)
			info, err := parseTartVNCURL(trimmed)
			if err != nil {
				return raw
			}
			handle.setVNCInfo(info)
			return info.RedactedURL() + suffix
		})
		logMu.Lock()
		_, _ = fmt.Fprintln(logFile, redacted)
		logMu.Unlock()
	}
}

func parseTartVNCURL(raw string) (VNCInfo, error) {
	u, err := url.Parse(raw)
	if err != nil {
		return VNCInfo{}, err
	}
	if u.Scheme != "vnc" {
		return VNCInfo{}, fmt.Errorf("not a VNC URL: %s", raw)
	}
	host := u.Hostname()
	if host == "" {
		return VNCInfo{}, fmt.Errorf("VNC URL missing host: %s", raw)
	}
	port, err := strconv.Atoi(u.Port())
	if err != nil || port <= 0 || port > 65535 {
		return VNCInfo{}, fmt.Errorf("VNC URL missing valid port: %s", raw)
	}
	password, ok := u.User.Password()
	if !ok || password == "" {
		return VNCInfo{}, fmt.Errorf("VNC URL missing generated password: %s", raw)
	}
	return VNCInfo{Host: host, Port: port, Password: password}, nil
}

func vncURL(host string, port int, password string) string {
	return (&url.URL{
		Scheme: "vnc",
		User:   url.UserPassword("", password),
		Host:   net.JoinHostPort(host, strconv.Itoa(port)),
	}).String()
}

// Stop gracefully halts a VM.
func (c *Client) Stop(ctx context.Context, name string, gracePeriod time.Duration) error {
	args := []string{"stop", name}
	if gracePeriod > 0 {
		args = append(args, "--timeout", fmt.Sprintf("%d", int(gracePeriod.Seconds())))
	}
	to := 2 * time.Minute
	if gracePeriod > 0 && gracePeriod+30*time.Second > to {
		to = gracePeriod + 30*time.Second
	}
	ctx, cancel := context.WithTimeout(ctx, to)
	defer cancel()
	_, err := c.run(ctx, c.Binary, args...)
	if isAlreadyStopped(err) {
		return nil
	}
	return err
}

// isAlreadyStopped recognizes a `tart stop` that failed only because the VM
// had already exited. Tart before 2.42.0 SIGKILLs the PID it last saw once the
// grace period ends and fails with ESRCH ("No such process") when the VM shut
// down in between, which a VM that honors the SIGINT within about the grace
// period does; a VM that exited before the stop reads "is not running".
func isAlreadyStopped(err error) bool {
	if err == nil {
		return false
	}
	msg := err.Error()
	return strings.Contains(msg, "No such process") || strings.Contains(msg, "is not running")
}

// Delete removes a VM's filesystem.
func (c *Client) Delete(ctx context.Context, name string) error {
	ctx, cancel := context.WithTimeout(ctx, deleteTimeout)
	defer cancel()
	_, err := c.run(ctx, c.Binary, "delete", name)
	return err
}

// CollectContent removes the files in Tart's content store that no VM or
// cached image references any more: the read-only bases and overlays stacked
// images share. Deleting a cached image collects them, deleting a local VM
// does not, so a reaped stacked golden frees its base only after this.
func (c *Client) CollectContent(ctx context.Context) error {
	ctx, cancel := context.WithTimeout(ctx, deleteTimeout)
	defer cancel()
	_, err := c.run(ctx, c.Binary, "prune", "--gc")
	return err
}

// Get returns one VM's metadata, or (nil, nil) if it doesn't exist.
func (c *Client) Get(ctx context.Context, name string) (*VM, error) {
	ctx, cancel := context.WithTimeout(ctx, queryTimeout)
	defer cancel()
	out, err := c.run(ctx, c.Binary, "get", name, "--format", "json")
	if err != nil {
		if isNotFound(err) {
			return nil, nil
		}
		return nil, err
	}
	var vm VM
	if err := json.Unmarshal(out, &vm); err != nil {
		return nil, fmt.Errorf("parse tart get %s: %w", name, err)
	}
	vm.Name = name
	return &vm, nil
}

// List returns every VM Tart knows about on this host.
func (c *Client) List(ctx context.Context) ([]VM, error) {
	return c.list(ctx, "list", "--format", "json")
}

// ListLocal is List without the OCI cache. Prefer it on paths that run often:
// listing a cached plain-ASIF image (the macOS 27 Xcode bases) runs `diskutil
// image info` on it, and on macOS 27 every such call leaks a few APFS
// containers of kernel wired memory, which took the image builders to 94%
// wired and broke their VMs.
func (c *Client) ListLocal(ctx context.Context) ([]VM, error) {
	return c.list(ctx, "list", "--source", "local", "--format", "json")
}

func (c *Client) list(ctx context.Context, args ...string) ([]VM, error) {
	ctx, cancel := context.WithTimeout(ctx, queryTimeout)
	defer cancel()
	out, err := c.run(ctx, c.Binary, args...)
	if err != nil {
		return nil, err
	}
	var vms []VM
	if err := json.Unmarshal(out, &vms); err != nil {
		return nil, fmt.Errorf("parse tart list: %w", err)
	}
	return vms, nil
}

// IP blocks up to 30s for the VM to obtain a primary IPv4 address.
func (c *Client) IP(ctx context.Context, name string) (string, error) {
	out, err := c.run(ctx, c.Binary, "ip", name, "--wait", "30")
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(string(out)), nil
}

// GuestDiskUsagePercent runs `df` inside the guest VM and returns the
// percent-used (0-100) of its root filesystem. Requires the Tart guest
// agent, which the Cirrus Labs base images ship — the same agent
// `tart exec` relies on. The root volume is the one a workload's scratch
// data fills (e.g. the xcresult processor's attachment exports), so its
// capacity is the DiskPressure signal that matters; the host's own disk
// stays near-empty even when a guest is full.
func (c *Client) GuestDiskUsagePercent(ctx context.Context, name string) (int, error) {
	out, err := c.run(ctx, c.Binary, "exec", name, "/bin/df", "-k", "/")
	if err != nil {
		return 0, err
	}
	return parseDFCapacityPercent(out)
}

// parseDFCapacityPercent reads the block Capacity column from a
// single-filesystem `df` report. macOS df columns are:
//
//	Filesystem 1024-blocks Used Available Capacity iused ifree %iused Mounted-on
//
// The first field ending in '%' on the data line is the block Capacity
// (the later '%iused' is inode usage, which we don't want), so we return
// on the first match.
func parseDFCapacityPercent(out []byte) (int, error) {
	lines := strings.Split(strings.TrimSpace(string(out)), "\n")
	if len(lines) < 2 {
		return 0, fmt.Errorf("unexpected df output: %q", string(out))
	}
	fields := strings.Fields(lines[len(lines)-1])
	for _, f := range fields {
		if !strings.HasSuffix(f, "%") {
			continue
		}
		n, err := strconv.Atoi(strings.TrimSuffix(f, "%"))
		if err != nil {
			return 0, fmt.Errorf("parse df capacity %q: %w", f, err)
		}
		return n, nil
	}
	return 0, fmt.Errorf("no capacity column in df output: %q", string(out))
}

// IsRunning checks whether a `tart run <name>` process is currently
// executing on this host. Used as the canonical liveness signal —
// `tart ip` keeps returning the last-leased address even after the
// VM halts, and `tart list`'s State field is unreliable for
// backgrounded VMs (the on-disk state file isn't updated on exit).
// pgrep against the actual command line is the only reading that
// flips the moment the VM exits.
//
// The name is anchored to an argument boundary: pgrep -f does an
// unanchored regex match over the whole command line, so a bare
// `tart run <name>` query would also match a running `tart run <name>-2`
// (both are valid VMNameForPod outputs) — reporting a stopped VM as live
// and, in the GC, keeping its disk pinned forever. A running VM's command
// line is `tart run <name>[ <flags>…]`, so the name is followed by
// end-of-line or a space; `($| )` pins exactly that. QuoteMeta keeps a
// name containing a regex metacharacter (e.g. a '.') literal.
//
// Returns false (no error) when no matching process exists; returns
// an error only on unexpected pgrep failures.
func (c *Client) IsRunning(ctx context.Context, name string) (bool, error) {
	pattern := fmt.Sprintf(`tart run %s($| )`, regexp.QuoteMeta(name))
	cmd := exec.CommandContext(ctx, "pgrep", "-f", pattern)
	if err := cmd.Run(); err != nil {
		if exitErr, ok := err.(*exec.ExitError); ok && exitErr.ExitCode() == 1 {
			return false, nil
		}
		return false, fmt.Errorf("pgrep %q: %w", pattern, err)
	}
	return true, nil
}

// MACs returns the MAC address of every VM in this client's store, by name,
// from the VMs' own configuration, which no guest can write.
func (c *Client) MACs() (map[string]string, error) {
	home := c.HomeDir
	if home == "" {
		home = os.Getenv("TART_HOME")
	}
	if home == "" {
		user, err := os.UserHomeDir()
		if err != nil {
			return nil, err
		}
		home = filepath.Join(user, ".tart")
	}
	paths, err := filepath.Glob(filepath.Join(home, "vms", "*", "config.json"))
	if err != nil {
		return nil, err
	}
	macs := map[string]string{}
	for _, path := range paths {
		var config struct {
			MACAddress string `json:"macAddress"`
		}
		// A VM being cloned or deleted has no readable config yet, or no longer.
		if data, err := os.ReadFile(path); err != nil || json.Unmarshal(data, &config) != nil || config.MACAddress == "" {
			continue
		}
		macs[filepath.Base(filepath.Dir(path))] = config.MACAddress
	}
	return macs, nil
}

// StageEnvFile writes a Pod's resolved env into
// <UserDataDir>/<vm>/tuist.env, ready to be shared into the guest as
// the `env` directory. The directory is created with 0o700; the file
// 0o600.
func (c *Client) StageEnvFile(name string, env map[string]string) (string, error) {
	dir := filepath.Join(c.UserDataDir, name)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", fmt.Errorf("mkdir userdata: %w", err)
	}
	var b strings.Builder
	for k, v := range env {
		// Resolved values may contain newlines; escape them so the env
		// file stays parseable by the launchd shim that consumes it.
		fmt.Fprintf(&b, "%s=%s\n", k, escapeEnvValue(v))
	}
	path := filepath.Join(dir, "tuist.env")
	if err := os.WriteFile(path, []byte(b.String()), 0o600); err != nil {
		return "", fmt.Errorf("write env: %w", err)
	}
	return dir, nil
}

// StageServiceAccountToken writes a projected ServiceAccount token
// to <UserDataDir>/<vm>/sa_token (0o600). The same directory the
// env file lives in, so a single `tart run --dir env:<dir>:ro`
// mount makes both available to the guest at
// `/Volumes/My Shared Files/env/{tuist.env,sa_token}`.
//
// The VM's dispatch-poll script reads sa_token and uses it as the
// Bearer credential against the Tuist server's dispatch endpoint,
// which validates it via the Kubernetes TokenReview API.
func (c *Client) StageServiceAccountToken(name, token string) error {
	dir := filepath.Join(c.UserDataDir, name)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("mkdir userdata: %w", err)
	}
	path := filepath.Join(dir, "sa_token")
	if err := os.WriteFile(path, []byte(token), 0o600); err != nil {
		return fmt.Errorf("write sa_token: %w", err)
	}
	return nil
}

// StatusDir creates and returns the per-VM writable status directory
// (<UserDataDir>/<vm>/status), shared into the guest rw so the guest can
// report the cache dirty marker back to the host. World-writable because the
// virtiofs share is consumed by the guest's unprivileged `runner` user; it
// holds only the guest's own tiny marker file and is torn down with the VM.
func (c *Client) StatusDir(name string) (string, error) {
	dir := filepath.Join(c.UserDataDir, name, "status")
	if err := os.MkdirAll(dir, 0o777); err != nil {
		return "", fmt.Errorf("mkdir status dir: %w", err)
	}
	// MkdirAll honours umask; force the mode so the guest can write.
	if err := os.Chmod(dir, 0o777); err != nil {
		return "", fmt.Errorf("chmod status dir: %w", err)
	}
	return dir, nil
}

// CleanupVMUserData removes <UserDataDir>/<vm>. Best-effort.
func (c *Client) CleanupVMUserData(name string) error {
	return os.RemoveAll(filepath.Join(c.UserDataDir, name))
}

// === helpers ================================================================

func (c *Client) run(ctx context.Context, name string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Env = c.environment()
	// Bound how long Wait blocks after the timeout context kills the
	// process. A hung `tart` that spawned children which inherited the
	// stdout/stderr pipe would otherwise keep Wait — and the single
	// reconcile worker — blocked until those children close it (the
	// exact wedge the per-op timeout is meant to prevent). WaitDelay
	// force-closes the pipes and returns shortly after the kill.
	cmd.WaitDelay = runWaitDelay
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		return stdout.Bytes(), fmt.Errorf("%s %s: %w (stderr: %s)",
			name, strings.Join(args, " "), err, stderr.String())
	}
	return stdout.Bytes(), nil
}

func (c *Client) environment() []string {
	env := os.Environ()
	if c.HomeDir != "" {
		env = append(env, "TART_HOME="+c.HomeDir)
	}
	return append(env, c.ExtraEnv...)
}

// isNotFound recognizes Tart's absent-VM error strings. `tart get` on a VM
// Tart doesn't know about exits non-zero with a stderr line reading
// `the specified VM "x" does not exist`; older builds phrase it
// "VM not found". Both are matched case-insensitively against the stderr
// that run() wraps into the error.
//
// Callers treat a miss here as a genuine probe failure, which costs a
// multi-GB re-pull on the golden path, so a phrasing this misses is
// expensive rather than merely noisy.
func isNotFound(err error) bool {
	if err == nil {
		return false
	}
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "does not exist") || strings.Contains(msg, "not found")
}

// isAlreadyExists recognizes Tart's refusal to clone over an existing
// directory: `VM "x" already exists, use --overwrite to replace it`.
func isAlreadyExists(err error) bool {
	return err != nil && strings.Contains(err.Error(), "already exists, use --overwrite")
}

// Version returns the version `tart --version` prints.
func (c *Client) Version(ctx context.Context) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, queryTimeout)
	defer cancel()
	out, err := c.run(ctx, c.Binary, "--version")
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(string(out)), nil
}

func shellJoin(parts []string) string {
	out := make([]string, len(parts))
	for i, p := range parts {
		out[i] = shellEscape(p)
	}
	return strings.Join(out, " ")
}

func shellEscape(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

// escapeEnvValue collapses control characters that would corrupt a
// `KEY=value` env file. Resolved Secret values can in theory contain
// any bytes; in practice we expect URLs and tokens. Replace newline
// and CR with literal `\n` / `\r` so the launchd consumer sees a
// well-formed file.
func escapeEnvValue(v string) string {
	v = strings.ReplaceAll(v, "\n", `\n`)
	v = strings.ReplaceAll(v, "\r", `\r`)
	return v
}
