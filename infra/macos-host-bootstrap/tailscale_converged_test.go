package bootstrap

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"
)

// The stub tailscale CLI answers `status --json` and `debug prefs` with the
// files the test writes beside it, and fails when a file is missing, as the
// real CLI does when tailscaled does not answer.
const stubTailscaleCLI = `#!/bin/sh
dir="$(dirname "$0")"
case "$1 $2" in
  "status --json") exec cat "$dir/status.json" ;;
  "debug prefs") exec cat "$dir/prefs.json" ;;
esac
exit 1
`

const (
	onlineStatus = `{
	"BackendState": "Running",
	"Self": {"Online": true, "TailscaleIPs": ["100.106.254.82", "fd7a:115c:a1e0::1"]}
}`
	matchingPrefs = `{
	"ControlURL": "https://controlplane.tailscale.com",
	"RouteAll": true,
	"RunSSH": false,
	"ShieldsUp": false,
	"ExitNodeID": "",
	"ExitNodeIP": "",
	"AdvertiseRoutes": null,
	"CorpDNS": true,
	"WantRunning": true,
	"LoggedOut": false,
	"AdvertiseTags": ["tag:tuist-macmini-production", "tag:tuist-rack"],
	"Hostname": "tuist-tuist-rack-fleet-larch-runner-a06"
}`
)

// tailscaleTestHost is a converged host laid out under a temp directory, with
// stubs for sudo, launchctl and the tailscale CLI on PATH.
type tailscaleTestHost struct {
	layout tailscaleLayout
	cfg    Config
	want   tailscaleWant
	env    []string
}

func newTailscaleTestHost(t *testing.T) *tailscaleTestHost {
	t.Helper()
	root := t.TempDir()
	h := &tailscaleTestHost{layout: tailscaleLayout{
		Bin:    filepath.Join(root, "bin"),
		Plist:  filepath.Join(root, "LaunchDaemons", "com.tailscale.tailscaled.plist"),
		Marker: filepath.Join(root, "etc", "tuist", "tailscale-applied"),
	}}
	for _, dir := range []string{h.layout.Bin, filepath.Dir(h.layout.Plist)} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	binaries := map[string]string{"tailscale": stubTailscaleCLI, "tailscaled": "#!/bin/sh\nexit 0\n"}
	for name, body := range binaries {
		h.write(t, name, body, 0o755)
	}
	h.write(t, "status.json", onlineStatus, 0o644)
	h.write(t, "prefs.json", matchingPrefs, 0o644)
	if err := os.WriteFile(h.layout.Plist, []byte(tailscaledPlist), 0o644); err != nil {
		t.Fatal(err)
	}

	h.cfg = Config{
		NodeName:                  "tuist-tuist-rack-fleet-larch-runner-a06",
		TailscaleBinaries:         tailscaleTarball(t, binaries),
		TailscaleAuthKey:          "tskey-client-abc123",
		TailscaleTags:             []string{"tag:tuist-rack", "tag:tuist-macmini-production"},
		TailscaleAcceptRoutes:     true,
		TailscalePersistentDevice: true,
	}
	want, err := wantTailscale(h.cfg)
	if err != nil {
		t.Fatal(err)
	}
	h.want = want

	stubs := t.TempDir()
	for name, body := range map[string]string{
		"sudo": "#!/bin/sh\nexec \"$@\"\n",
		// launchctl print reports the job's state; the test flips it with
		// a file.
		"launchctl": "#!/bin/sh\n[ \"$1 $2\" = \"print system/com.tailscale.tailscaled\" ] || exit 1\n" +
			"[ -f \"$LAUNCHD_STATE\" ] || exit 113\nprintf 'system/com.tailscale.tailscaled = {\\n\\tactive count = 1\\n\\tstate = %s\\n}\\n' \"$(cat \"$LAUNCHD_STATE\")\"\n",
	} {
		if err := os.WriteFile(filepath.Join(stubs, name), []byte(body), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	state := filepath.Join(root, "launchd-state")
	if err := os.WriteFile(state, []byte("running"), 0o644); err != nil {
		t.Fatal(err)
	}
	h.env = []string{"PATH=" + stubs + ":" + os.Getenv("PATH"), "LAUNCHD_STATE=" + state}
	return h
}

func (h *tailscaleTestHost) write(t *testing.T, name, body string, mode os.FileMode) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(h.layout.Bin, name), []byte(body), mode); err != nil {
		t.Fatal(err)
	}
}

// recordApplied runs the marker script, as a successful reinstall does.
func (h *tailscaleTestHost) recordApplied(t *testing.T, shell string) {
	t.Helper()
	cmd := exec.Command(shell, "-c", renderTailscaleMarkerScript(h.layout))
	cmd.Stdin = strings.NewReader(h.want.Marker + "\n")
	cmd.Env = append(os.Environ(), h.env...)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("%s: marker script: %v\n%s", shell, err, out)
	}
}

// reason runs the probe on the host under shell and returns what
// installTailscale would decide.
func (h *tailscaleTestHost) reason(t *testing.T, shell string, cfg Config) string {
	t.Helper()
	cmd := exec.Command(shell, "-c", renderTailscaleProbeScript(h.layout))
	cmd.Env = append(os.Environ(), h.env...)
	out, err := cmd.Output()
	if err != nil {
		t.Fatalf("%s: probe: %v", shell, err)
	}
	want, err := wantTailscale(cfg)
	if err != nil {
		t.Fatal(err)
	}
	return tailscaleRestartReason(cfg, want, string(out))
}

func tailscaleTarball(t *testing.T, files map[string]string) []byte {
	t.Helper()
	var buf bytes.Buffer
	gz := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gz)
	for _, name := range []string{"tailscale", "tailscaled"} {
		body, ok := files[name]
		if !ok {
			continue
		}
		if err := tw.WriteHeader(&tar.Header{Name: name, Mode: 0o755, Size: int64(len(body)), Typeflag: tar.TypeReg}); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write([]byte(body)); err != nil {
			t.Fatal(err)
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := gz.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestTailscaleProbe_LeavesAConvergedOnlineHostAlone(t *testing.T) {
	for _, shell := range loginShells(t) {
		h := newTailscaleTestHost(t)
		h.recordApplied(t, shell)
		if got := h.reason(t, shell, h.cfg); got != "" {
			t.Errorf("%s: a converged, online host restarts tailscaled: %s", shell, got)
		}
	}
}

// A takeover's reinstall writes the marker the next ordinary push compares
// against. The script digest leaves out per-host settings such as the
// takeover's --force-reauth, so that push leaves the host alone.
func TestTailscaleProbe_LeavesAHostAloneAfterItsTakeover(t *testing.T) {
	for _, shell := range loginShells(t) {
		h := newTailscaleTestHost(t)
		takeover := h.cfg
		takeover.TakeOver = true
		want, err := wantTailscale(takeover)
		if err != nil {
			t.Fatal(err)
		}
		h.want = want
		h.recordApplied(t, shell)
		if got := h.reason(t, shell, h.cfg); got != "" {
			t.Errorf("%s: the push after a takeover restarts tailscaled: %s", shell, got)
		}
	}
}

// Each case changes one thing a reinstall sets, on the host or in the
// config, and must restart tailscaled.
func TestTailscaleProbe_RestartsWhenAnythingDiffers(t *testing.T) {
	originalReinstallScript := tailscaleReinstallScript
	for _, tc := range []struct {
		name   string
		change func(t *testing.T, h *tailscaleTestHost, cfg *Config)
		want   string
	}{
		// Version: the binaries the operator ships, against what the host runs.
		{"new tailscaled release", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			cfg.TailscaleBinaries = tailscaleTarball(t, map[string]string{"tailscale": stubTailscaleCLI, "tailscaled": "#!/bin/sh\n# 1.98.0\n"})
		}, "binaries differ"},
		{"tailscaled replaced on the host", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "tailscaled", "#!/bin/sh\n# tampered\n", 0o755)
		}, "binaries differ"},
		{"tailscale CLI missing", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			if err := os.Remove(filepath.Join(h.layout.Bin, "tailscale")); err != nil {
				t.Fatal(err)
			}
		}, "binaries differ"},
		// The launchd job.
		{"plist edited", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			if err := os.WriteFile(h.layout.Plist, []byte(strings.Replace(tailscaledPlist, "41641", "41642", 1)), 0o644); err != nil {
				t.Fatal(err)
			}
		}, "plist differs"},
		{"plist missing", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			if err := os.Remove(h.layout.Plist); err != nil {
				t.Fatal(err)
			}
		}, "plist differs"},
		// Auth: the credential and the login state.
		{"rotated credential", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			cfg.TailscaleAuthKey = "tskey-client-def456"
		}, "credential, ephemeral setting or tailnet config differs"},
		{"takeover", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			cfg.TakeOver = true
		}, "takeover"},
		{"logged out", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "status.json", `{"BackendState": "NeedsLogin", "Self": {"Online": false, "TailscaleIPs": []}}`, 0o644)
		}, `"NeedsLogin", not Running`},
		{"node key expired, daemon stopped", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "status.json", `{"BackendState": "Stopped"}`, 0o644)
		}, `"Stopped", not Running`},
		{"prefs logged out", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "prefs.json", strings.Replace(matchingPrefs, `"LoggedOut": false`, `"LoggedOut": true`, 1), 0o644)
		}, "logged out or set to stop"},
		{"set to stop", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "prefs.json", strings.Replace(matchingPrefs, `"WantRunning": true`, `"WantRunning": false`, 1), 0o644)
		}, "logged out or set to stop"},
		// Tailnet config, in the fleet config.
		{"ephemeral changes", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			cfg.TailscalePersistentDevice = false
		}, "credential, ephemeral setting or tailnet config differs"},
		{"tags change", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			cfg.TailscaleTags = []string{"tag:tuist-rack"}
		}, "credential, ephemeral setting or tailnet config differs"},
		{"accept-routes changes", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			cfg.TailscaleAcceptRoutes = false
		}, "credential, ephemeral setting or tailnet config differs"},
		{"hostname changes", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			cfg.NodeName = "tuist-tuist-rack-fleet-larch-runner-a07"
		}, "credential, ephemeral setting or tailnet config differs"},
		// Tailnet config, drifted on the host while the marker matches.
		{"host hostname drifted", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "prefs.json", strings.Replace(matchingPrefs, "runner-a06", "runner-a99", 1), 0o644)
		}, "tailnet hostname"},
		{"host tags drifted", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "prefs.json", strings.Replace(matchingPrefs, `, "tag:tuist-rack"`, "", 1), 0o644)
		}, "advertised tags"},
		{"host accept-routes drifted", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "prefs.json", strings.Replace(matchingPrefs, `"RouteAll": true`, `"RouteAll": false`, 1), 0o644)
		}, "accept-routes"},
		{"host Tailscale SSH on", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "prefs.json", strings.Replace(matchingPrefs, `"RunSSH": false`, `"RunSSH": true`, 1), 0o644)
		}, "Tailscale SSH"},
		// Prefs the reinstall's `up --reset` puts back, set on the host by hand.
		{"host shields-up on", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "prefs.json", strings.Replace(matchingPrefs, `"ShieldsUp": false`, `"ShieldsUp": true`, 1), 0o644)
		}, "shields-up"},
		{"host exit node set by ID", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "prefs.json", strings.Replace(matchingPrefs, `"ExitNodeID": ""`, `"ExitNodeID": "nExample1CNTRL"`, 1), 0o644)
		}, "exit node"},
		{"host exit node set by IP", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "prefs.json", strings.Replace(matchingPrefs, `"ExitNodeIP": ""`, `"ExitNodeIP": "100.64.0.9"`, 1), 0o644)
		}, "exit node"},
		{"host advertises a route", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "prefs.json", strings.Replace(matchingPrefs, `"AdvertiseRoutes": null`, `"AdvertiseRoutes": ["192.168.64.0/24"]`, 1), 0o644)
		}, "advertises routes"},
		{"host tailnet DNS off", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "prefs.json", strings.Replace(matchingPrefs, `"CorpDNS": true`, `"CorpDNS": false`, 1), 0o644)
		}, "tailnet DNS is off"},
		{"prefs without CorpDNS", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "prefs.json", strings.Replace(matchingPrefs, `"CorpDNS": true,`, "", 1), 0o644)
		}, "tailnet DNS is off"},
		// The reinstall itself: a host that ran the previous script gets the new one.
		{"reinstall script edited", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			tailscaleReinstallScript = func(cfg Config) string {
				return strings.Replace(originalReinstallScript(cfg), "--ssh=false", "--ssh=false --shields-up=false", 1)
			}
			t.Cleanup(func() { tailscaleReinstallScript = originalReinstallScript })
		}, "credential, ephemeral setting or tailnet config differs"},
		{"marker missing", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			if err := os.Remove(h.layout.Marker); err != nil {
				t.Fatal(err)
			}
		}, "credential, ephemeral setting or tailnet config differs"},
		// Health: a broken host is repaired.
		{"tailscaled not running", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			if err := os.WriteFile(strings.TrimPrefix(h.env[1], "LAUNCHD_STATE="), []byte("spawn scheduled"), 0o644); err != nil {
				t.Fatal(err)
			}
		}, "not running"},
		{"tailscaled job not loaded", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			if err := os.Remove(strings.TrimPrefix(h.env[1], "LAUNCHD_STATE=")); err != nil {
				t.Fatal(err)
			}
		}, "not running"},
		{"device offline", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "status.json", strings.Replace(onlineStatus, `"Online": true`, `"Online": false`, 1), 0o644)
		}, "not online"},
		{"no tailnet IPv4", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			h.write(t, "status.json", strings.Replace(onlineStatus, `"100.106.254.82", `, "", 1), 0o644)
		}, "no tailnet IPv4"},
		{"daemon does not answer", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			for _, name := range []string{"status.json", "prefs.json"} {
				if err := os.Remove(filepath.Join(h.layout.Bin, name)); err != nil {
					t.Fatal(err)
				}
			}
		}, "status is unreadable"},
		{"prefs unreadable", func(t *testing.T, h *tailscaleTestHost, cfg *Config) {
			if err := os.Remove(filepath.Join(h.layout.Bin, "prefs.json")); err != nil {
				t.Fatal(err)
			}
		}, "prefs are unreadable"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			// A subtest per shell, so what a change swaps in is put back
			// before the next shell's host is built.
			for _, shell := range loginShells(t) {
				t.Run(filepath.Base(shell), func(t *testing.T) {
					h := newTailscaleTestHost(t)
					h.recordApplied(t, shell)
					cfg := h.cfg
					tc.change(t, h, &cfg)
					got := h.reason(t, shell, cfg)
					if got == "" {
						t.Fatalf("%s: the host is left alone after: %s", shell, tc.name)
					}
					if !strings.Contains(got, tc.want) {
						t.Errorf("%s: reason = %q, want it to mention %q", shell, got, tc.want)
					}
				})
			}
		})
	}
}

func TestWantTailscale_RefusesATarballWithoutTailscaled(t *testing.T) {
	_, err := wantTailscale(Config{TailscaleBinaries: tailscaleTarball(t, map[string]string{"tailscale": "x"})})
	if err == nil || !strings.Contains(err.Error(), "no tailscaled") {
		t.Fatalf("err = %v, want a missing-tailscaled error", err)
	}
}

// The reinstall writes the plist the probe compares against and removes the
// marker before it stops tailscaled, so a failed run is never taken for a
// converged one.
func TestRenderTailscaleScript_WritesTheProbedPlistAndClearsTheMarkerFirst(t *testing.T) {
	script := renderTailscaleScript(Config{NodeName: "n1"})
	if !strings.Contains(script, "<<'PLIST'\n"+tailscaledPlist+"PLIST\n") {
		t.Error("the reinstall writes a plist other than tailscaledPlist")
	}
	clear := strings.Index(script, "sudo rm -f "+shellQuote(hostTailscaleLayout.Marker))
	stop := strings.Index(script, "sudo launchctl bootout system/com.tailscale.tailscaled")
	if clear < 0 || stop < 0 || clear > stop {
		t.Errorf("the marker is not removed before tailscaled stops (rm at %d, bootout at %d)", clear, stop)
	}
}

// A tailscaled whose LocalAPI stops answering leaves `tailscale status`
// waiting forever while launchd still reports the job running. The probe
// gives up and reports a difference, so the reinstall restarts the daemon
// instead of the update waiting out its deadline on every push.
// hangingSSHClient connects to a server that accepts every exec and never
// sends its exit status.
func hangingSSHClient(t *testing.T) *ssh.Client {
	t.Helper()
	l := listenSSH(t)
	hostSigner, _ := clientSigner(t)
	server := &ssh.ServerConfig{NoClientAuth: true}
	server.AddHostKey(hostSigner)
	go func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
				_, chans, reqs, err := ssh.NewServerConn(conn, server)
				if err != nil {
					return
				}
				go ssh.DiscardRequests(reqs)
				for incoming := range chans {
					channel, requests, err := incoming.Accept()
					if err != nil {
						return
					}
					// Accept the exec and never send an exit status.
					go func() {
						for request := range requests {
							_ = request.Reply(request.Type == "exec", nil)
						}
						_ = channel.Close()
					}()
				}
			}()
		}
	}()
	client, err := ssh.Dial("tcp", l.Addr().String(), &ssh.ClientConfig{
		User: "admin", HostKeyCallback: ssh.FixedHostKey(hostSigner.PublicKey()), Timeout: 5 * time.Second,
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = client.Close() })
	return client
}

func TestProbeTailscale_ReinstallsWhenTheProbeHangs(t *testing.T) {
	client := hangingSSHClient(t)
	previous := tailscaleProbeTimeout
	tailscaleProbeTimeout = 200 * time.Millisecond
	t.Cleanup(func() { tailscaleProbeTimeout = previous })

	h := newTailscaleTestHost(t)
	var reason string
	_ = returnsWithin(t, 5*time.Second, func() error {
		reason = probeTailscale(context.Background(), client, h.cfg, h.want)
		return nil
	})
	if !strings.Contains(reason, "did not finish within 200ms") {
		t.Fatalf("reason = %q, want the probe's timeout", reason)
	}
}

// An update whose own deadline is sooner than the probe's ends the probe
// first, and the reason names the update rather than the probe's 30 seconds.
func TestProbeTailscale_NamesTheUpdatesDeadline(t *testing.T) {
	client := hangingSSHClient(t)
	h := newTailscaleTestHost(t)
	ctx, cancel := context.WithTimeout(context.Background(), 200*time.Millisecond)
	defer cancel()
	var reason string
	_ = returnsWithin(t, 5*time.Second, func() error {
		reason = probeTailscale(ctx, client, h.cfg, h.want)
		return nil
	})
	if !strings.Contains(reason, "the update ended during the probe") || strings.Contains(reason, "did not finish within") {
		t.Fatalf("reason = %q, want the update's deadline", reason)
	}
}
