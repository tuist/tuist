package macosandbox

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
)

// A Linux template boots with nested virtualization and without the
// save/restore device configuration; a macOS template keeps it.
func TestLinuxTemplateBootsNested(t *testing.T) {
	runtime := &TartRuntime{Client: &tart.Client{HomeDir: t.TempDir()}}
	linux := runtime.options(&Record{VM: "sbx-linux", ToolsPath: "/tools/pinned", CreateArgs: protocol.CreateArgs{Template: "linux-arm64"}})
	if !linux.Nested || linux.Suspendable {
		t.Fatalf("Linux options = %+v, want nested and not suspendable", linux)
	}
	macos := runtime.options(&Record{VM: "sbx-macos", ToolsPath: "/tools/pinned", CreateArgs: protocol.CreateArgs{Template: "macos"}})
	if macos.Nested || !macos.Suspendable {
		t.Fatalf("macOS options = %+v, want suspendable and not nested", macos)
	}
}

// The Linux bridge installs and runs the Linux build from the share's linux
// directory, with commands a Linux guest has.
func TestLinuxGuestBridgeRunsTheLinuxBuild(t *testing.T) {
	for _, macOnly := range []string{"/Volumes/", "cp -X", "/opt/homebrew"} {
		if strings.Contains(linuxGuestBridge, macOnly) {
			t.Fatalf("Linux bridge still has %q:\n%s", macOnly, linuxGuestBridge)
		}
	}
	dir := t.TempDir()
	share, local := filepath.Join(dir, "shared", "sandbox-tools"), filepath.Join(dir, "tuist-sandbox")
	writeGuestTools(t, share, "macos", "b")
	writeGuestTools(t, filepath.Join(share, "linux"), "linux", "b")
	sudo := filepath.Join(dir, "sudo")
	if err := os.WriteFile(sudo, []byte("#!/bin/sh\nwhile [ $# -gt 0 ]; do case \"$1\" in -n|-H) shift ;; -u) shift 2 ;; *) break ;; esac; done\nexec \"$@\"\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	script := strings.NewReplacer(
		linuxShares+"/sandbox-tools", share,
		"/usr/local/libexec/tuist-sandbox", local,
		"/usr/bin/sudo", sudo,
	).Replace(linuxGuestBridge)
	out, err := exec.Command("/bin/sh", "-c", script).Output()
	if got := strings.TrimSpace(string(out)); err != nil || got != "linux" {
		t.Fatalf("bridge = %q, %v; want the Linux build", got, err)
	}
}

// A Linux claim names the guest with hostnamectl and never runs the macOS
// guest commands, even when the create names an Xcode.
func TestLinuxClaimNamesTheGuestOnly(t *testing.T) {
	dir := t.TempDir()
	binary := filepath.Join(dir, "tart")
	if err := os.WriteFile(binary, []byte("#!/bin/sh\n[ \"$1\" = exec ] && printf '%s\\n' \"$@\" >> \"$TART_HOME/exec.log\"\nexit 0\n"), 0700); err != nil {
		t.Fatal(err)
	}
	runtime := &TartRuntime{Client: &tart.Client{Binary: binary, HomeDir: dir}}
	r := &Record{VM: "sbw-linux", WorkspaceVolumeGB: 30, CreateArgs: protocol.CreateArgs{Template: "linux-arm64"}}
	r.SandboxID, r.WorkspaceGB, r.XcodeVersion, r.Hostname = uuid.NewString(), 30, "27.0", "sbx-1234abcd"
	vm := runtime.directory(r)
	if err := os.MkdirAll(vm, 0700); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	go func() { // The runtime answers its status call.
		for ctx.Err() == nil {
			var request struct{ ID string }
			if data, err := os.ReadFile(filepath.Join(vm, "sandbox-request.json")); err == nil && json.Unmarshal(data, &request) == nil {
				reply, _ := json.Marshal(map[string]any{"id": request.ID, "action": "status", "instance": uuid.NewString(), "pid": 1, "state": "running"})
				_ = os.WriteFile(filepath.Join(vm, "sandbox-reply.json"), reply, 0600)
			}
			time.Sleep(10 * time.Millisecond)
		}
	}()
	if err := runtime.Claim(ctx, r); err != nil {
		t.Fatal(err)
	}
	log, _ := os.ReadFile(filepath.Join(dir, "exec.log"))
	want := "exec\nsbw-linux\n/usr/bin/sudo\n-n\n/usr/bin/hostnamectl\nhostname\nsbx-1234abcd\n"
	if string(log) != want {
		t.Fatalf("guest commands:\n%s\nwant only:\n%s", log, want)
	}
}

// Linux sandboxes stay in memory: every path that would save their state
// refuses before touching the VM.
func TestLinuxSandboxRefusesCheckpoints(t *testing.T) {
	runtime := &TartRuntime{Client: &tart.Client{Binary: "/nonexistent/tart", HomeDir: t.TempDir()}}
	r := &Record{VM: "sbx-linux", CreateArgs: protocol.CreateArgs{Template: "linux-arm64"}}
	if err := runtime.Save(t.Context(), r); err != errLinuxCheckpoint {
		t.Fatalf("Save = %v", err)
	}
	if _, err := runtime.SaveDisks(t.Context(), r, "snap"); err != errLinuxCheckpoint {
		t.Fatalf("SaveDisks = %v", err)
	}
}

// An idle Linux sandbox outlives the idle grace in memory, running or paused,
// where a macOS one would be checkpointed.
func TestIdleLinuxSandboxStaysResident(t *testing.T) {
	m, r, c, a := harness(t)
	m.Grace = time.Nanosecond
	a.Template = "linux-arm64"
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{"running", "paused"} {
		if want == "paused" {
			if err := m.Pause(ctx, a.SandboxID); err != nil {
				t.Fatal(err)
			}
		}
		if err := m.Reconcile(ctx); err != nil {
			t.Fatal(err)
		}
		if r.states[a.SandboxID] != want || !c.held[a.SandboxID] || !m.Snapshot()[0].Resident {
			t.Fatalf("idle %s Linux sandbox: state %q, held %v", want, r.states[a.SandboxID], c.held[a.SandboxID])
		}
	}
}

func TestNestedVirtualizationNeedsM3OrLater(t *testing.T) {
	for brand, want := range map[string]bool{
		"Apple M1\n":     false,
		"Apple M2 Pro":   false,
		"Apple M3":       true,
		"Apple M4 Max\n": true,
		"Apple M5 Pro":   true,
		"Apple M10":      true,
		"Intel(R) Core":  false,
		"":               false,
	} {
		if got := nestedChip(brand); got != want {
			t.Errorf("nestedChip(%q) = %v, want %v", brand, got, want)
		}
	}
	configured := []TemplateConfig{{"macos", "a@sha256:1"}, {"linux-arm64", "b@sha256:2"}, {"macos-xcode-27-0", "c:1"}}
	if got := hostTemplates(configured, false); len(got) != 2 || got[0].Template != "macos" || got[1].Template != "macos-xcode-27-0" {
		t.Fatalf("host without nested virtualization serves %v", got)
	}
	if got := hostTemplates(configured, true); len(got) != 3 {
		t.Fatalf("host with nested virtualization serves %v", got)
	}
}
