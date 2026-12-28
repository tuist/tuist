package bootstrap

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"slices"
	"strings"
	"time"

	"golang.org/x/crypto/ssh"
)

// A drift push used to stop tailscaled and run `tailscale up` again on every
// HostConfigHash change, including one that only replaced tart-kubelet. While
// tailscaled restarts the host is off the tailnet, so every connection the
// cluster makes to it through its Tailscale egress Service (sandbox port
// relays, SSH, VNC, metrics) times out for 5 to 15 seconds. installTailscale
// now probes the host first and skips the reinstall only when every part of it
// is already in place and the daemon is online: anything that differs, can't
// be read or looks unhealthy runs the full reinstall, which also repairs a
// broken host.

// tailscaleLayout is where the host keeps what installTailscale manages.
type tailscaleLayout struct {
	// Bin holds the tailscale and tailscaled executables.
	Bin string
	// Plist is tailscaled's launchd job.
	Plist string
	// Marker records the configuration the last successful reinstall applied,
	// for what the running daemon can't report: whether the device joined
	// ephemeral and which credential it joined with.
	Marker string
}

var hostTailscaleLayout = tailscaleLayout{
	Bin:    "/usr/local/bin",
	Plist:  "/Library/LaunchDaemons/com.tailscale.tailscaled.plist",
	Marker: "/etc/tuist/tailscale-applied",
}

// tailscaledPlist is tailscaled's launchd job, written by renderTailscaleScript
// and compared byte for byte by the probe.
const tailscaledPlist = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.tailscale.tailscaled</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/local/bin/tailscaled</string>
    <string>--state=/var/lib/tailscale/tailscaled.state</string>
    <string>--socket=/var/run/tailscaled.socket</string>
    <string>--port=41641</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>/var/log/tailscaled.log</string>
  <key>StandardErrorPath</key><string>/var/log/tailscaled.log</string>
</dict>
</plist>
`

// tailscaleWant is what a converged host holds.
type tailscaleWant struct {
	Tailscale  string // SHA-256 of the tailscale executable
	Tailscaled string // SHA-256 of the tailscaled executable
	Plist      string // SHA-256 of tailscaledPlist
	Marker     string // the marker file's content
}

// tailscaleReinstallScript renders the reinstall installTailscale runs. It is
// a variable so a test can stand in for an edit to the script.
var tailscaleReinstallScript = renderTailscaleScript

// tailscaleProbeTimeout bounds the probe. `tailscale status` and `tailscale
// debug prefs` have no timeout of their own, so a tailscaled that stops
// answering would hold the whole update until its deadline. A probe that
// times out counts as a difference, and the reinstall restarts the daemon.
var tailscaleProbeTimeout = 30 * time.Second

// probeTailscale says why installTailscale has to reinstall, or "" when the
// host already runs exactly what cfg asks for and is online.
func probeTailscale(ctx context.Context, client *ssh.Client, cfg Config, want tailscaleWant) string {
	probeCtx, cancel := context.WithTimeout(ctx, tailscaleProbeTimeout)
	defer cancel()
	probe, err := RunCommandOutput(probeCtx, client, renderTailscaleProbeScript(hostTailscaleLayout), nil)
	switch {
	case err != nil && ctx.Err() != nil:
		// The update's own deadline or cancellation, which can come sooner
		// than the probe's.
		return "the update ended during the probe: " + ctx.Err().Error()
	case errors.Is(err, context.DeadlineExceeded):
		return fmt.Sprintf("the probe did not finish within %s", tailscaleProbeTimeout)
	case err != nil:
		return "the probe failed: " + err.Error()
	}
	return tailscaleRestartReason(cfg, want, probe)
}

func wantTailscale(cfg Config) (tailscaleWant, error) {
	sums, err := tailscaleBinarySums(cfg.TailscaleBinaries)
	if err != nil {
		return tailscaleWant{}, err
	}
	want := tailscaleWant{
		Tailscale:  sums["tailscale"],
		Tailscaled: sums["tailscaled"],
		Plist:      sha256Hex([]byte(tailscaledPlist)),
	}
	tags := slices.Clone(cfg.TailscaleTags)
	slices.Sort(tags)
	// The credential goes in as a digest: the file is root-only, but it
	// never needs the credential itself. The reinstall script goes in as the
	// fleet-wide render HostConfigHash digests, so an edit to it (a new
	// `tailscale up` flag) reaches hosts whose other settings all match.
	applied := strings.Join([]string{
		"script=" + sha256Hex([]byte(tailscaleReinstallScript(cfg.WithPerHost(PerHost{})))),
		"tailscale=" + want.Tailscale,
		"tailscaled=" + want.Tailscaled,
		"plist=" + want.Plist,
		"hostname=" + cfg.NodeName,
		"tags=" + strings.Join(tags, ","),
		fmt.Sprintf("accept-routes=%t", cfg.TailscaleAcceptRoutes),
		fmt.Sprintf("ephemeral=%t", !cfg.TailscalePersistentDevice),
		"credential=" + sha256Hex([]byte(cfg.TailscaleAuthKey)),
	}, "\n")
	want.Marker = "v1 " + sha256Hex([]byte(applied))
	return want, nil
}

// tailscaleBinarySums reads the SHA-256 of the two executables the operator's
// tarball holds at its top level, which renderTailscaleScript extracts.
func tailscaleBinarySums(tarball []byte) (map[string]string, error) {
	gz, err := gzip.NewReader(bytes.NewReader(tarball))
	if err != nil {
		return nil, fmt.Errorf("read tailscale tarball: %w", err)
	}
	tr := tar.NewReader(gz)
	sums := map[string]string{}
	for {
		hdr, err := tr.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return nil, fmt.Errorf("read tailscale tarball: %w", err)
		}
		if hdr.Name != "tailscale" && hdr.Name != "tailscaled" {
			continue
		}
		h := sha256.New()
		if _, err := io.Copy(h, tr); err != nil {
			return nil, fmt.Errorf("read %s from the tailscale tarball: %w", hdr.Name, err)
		}
		sums[hdr.Name] = hex.EncodeToString(h.Sum(nil))
	}
	for _, name := range []string{"tailscale", "tailscaled"} {
		if sums[name] == "" {
			return nil, fmt.Errorf("the tailscale tarball holds no %s", name)
		}
	}
	return sums, nil
}

// renderTailscaleProbeScript prints, one section per "@@" line, what
// tailscaleRestartReason compares. Each header starts on a line of its own, so
// output without a trailing newline cannot swallow the next one. It changes nothing, and anything it can't
// read prints empty, which counts as a difference.
func renderTailscaleProbeScript(l tailscaleLayout) string {
	return fmt.Sprintf(`set -u
ts=%[1]s/tailscale
printf '\n@@launchd\n'
sudo launchctl print system/com.tailscale.tailscaled 2>/dev/null | grep -m 1 -E '^[[:space:]]*state = ' || true
printf '\n@@binaries\n'
for name in tailscale tailscaled; do
  sum="$(sudo shasum -a 256 %[1]s/"$name" 2>/dev/null | cut -d ' ' -f 1)"
  echo "$name ${sum:--}"
done
printf '\n@@plist\n'
sudo shasum -a 256 %[2]s 2>/dev/null | cut -d ' ' -f 1
printf '\n@@marker\n'
sudo cat %[3]s 2>/dev/null
printf '\n@@status\n'
sudo "$ts" status --json 2>/dev/null
printf '\n@@prefs\n'
sudo "$ts" debug prefs 2>/dev/null
exit 0
`, shellQuote(l.Bin), shellQuote(l.Plist), shellQuote(l.Marker))
}

// renderTailscaleMarkerScript records the configuration a successful reinstall
// applied, read from stdin.
func renderTailscaleMarkerScript(l tailscaleLayout) string {
	return fmt.Sprintf(`set -eu
sudo mkdir -p "$(dirname %[1]s)"
sudo tee %[1]s >/dev/null
sudo chmod 0600 %[1]s
`, shellQuote(l.Marker))
}

// tailscaleRestartReason says why installTailscale has to reinstall and
// restart tailscaled, or "" when the host already runs exactly what cfg asks
// for and is online.
func tailscaleRestartReason(cfg Config, want tailscaleWant, probe string) string {
	if cfg.TakeOver {
		return "a takeover logs in afresh"
	}
	s := probeSections(probe)
	if !strings.Contains(s["launchd"], "state = running") {
		return "tailscaled is not running"
	}
	binaries := map[string]string{}
	for _, line := range strings.Split(s["binaries"], "\n") {
		if name, sum, ok := strings.Cut(strings.TrimSpace(line), " "); ok {
			binaries[name] = sum
		}
	}
	if binaries["tailscale"] != want.Tailscale || binaries["tailscaled"] != want.Tailscaled {
		return "the installed tailscale binaries differ"
	}
	if strings.TrimSpace(s["plist"]) != want.Plist {
		return "tailscaled's launchd plist differs"
	}
	if strings.TrimSpace(s["marker"]) != want.Marker {
		return "the applied credential, ephemeral setting or tailnet config differs"
	}

	var status struct {
		BackendState string
		Self         *struct {
			Online       bool
			TailscaleIPs []string
		}
	}
	if err := json.Unmarshal([]byte(s["status"]), &status); err != nil {
		return "tailscale status is unreadable"
	}
	if status.BackendState != "Running" {
		return fmt.Sprintf("tailscale is %q, not Running", status.BackendState)
	}
	if status.Self == nil || !status.Self.Online {
		return "the device is not online"
	}
	if !slices.ContainsFunc(status.Self.TailscaleIPs, func(ip string) bool { return strings.HasPrefix(ip, "100.") }) {
		return "the device has no tailnet IPv4"
	}

	// Besides what the reinstall passes, the prefs `up --reset` puts back
	// when they are not passed: a skip would otherwise keep one someone set
	// on the host by hand, such as shields-up, which refuses every tailnet
	// connection the cluster makes to it. A missing CorpDNS reads as false.
	var prefs struct {
		WantRunning     bool
		LoggedOut       bool
		Hostname        string
		AdvertiseTags   []string
		RouteAll        bool
		RunSSH          bool
		ShieldsUp       bool
		ExitNodeID      string
		ExitNodeIP      string
		AdvertiseRoutes []string
		CorpDNS         bool
	}
	if err := json.Unmarshal([]byte(s["prefs"]), &prefs); err != nil {
		return "tailscale prefs are unreadable"
	}
	tags, wantTags := slices.Clone(prefs.AdvertiseTags), slices.Clone(cfg.TailscaleTags)
	slices.Sort(tags)
	slices.Sort(wantTags)
	switch {
	case !prefs.WantRunning || prefs.LoggedOut:
		return "tailscale is logged out or set to stop"
	case prefs.Hostname != cfg.NodeName:
		return fmt.Sprintf("the tailnet hostname is %q, not %q", prefs.Hostname, cfg.NodeName)
	case !slices.Equal(tags, wantTags):
		return fmt.Sprintf("the advertised tags are %v, not %v", tags, wantTags)
	case prefs.RouteAll != cfg.TailscaleAcceptRoutes:
		return fmt.Sprintf("accept-routes is %t, not %t", prefs.RouteAll, cfg.TailscaleAcceptRoutes)
	case prefs.RunSSH:
		return "Tailscale SSH is on"
	case prefs.ShieldsUp:
		return "shields-up is on"
	case prefs.ExitNodeID != "" || prefs.ExitNodeIP != "":
		return "an exit node is set"
	case len(prefs.AdvertiseRoutes) > 0:
		return fmt.Sprintf("the device advertises routes %v", prefs.AdvertiseRoutes)
	case !prefs.CorpDNS:
		return "tailnet DNS is off"
	}
	return ""
}

// probeSections splits the probe's output into its "@@name" sections.
func probeSections(probe string) map[string]string {
	sections := map[string]string{}
	name := ""
	var body strings.Builder
	flush := func() {
		if name != "" {
			sections[name] = body.String()
		}
		body.Reset()
	}
	for _, line := range strings.SplitAfter(probe, "\n") {
		if header, ok := strings.CutPrefix(strings.TrimRight(line, "\n"), "@@"); ok {
			flush()
			name = header
			continue
		}
		body.WriteString(line)
	}
	flush()
	return sections
}
