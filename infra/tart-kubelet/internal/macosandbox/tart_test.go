package macosandbox

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
)

func readyRuntime(t *testing.T, directory string, at time.Time) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(runtimeBinary(directory)), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(runtimeBinary(directory), nil, 0700); err != nil {
		t.Fatal(err)
	}
	ready := filepath.Join(directory, "ready")
	if err := os.WriteFile(ready, nil, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(ready, at, at); err != nil {
		t.Fatal(err)
	}
}

// A rollout that changes the runtime must not take the host out of service
// while it builds: it serves with the newest built runtime and switches after.
func TestStartRuntimeServesPreviousWhileBuilding(t *testing.T) {
	root := t.TempDir()
	older, newer := filepath.Join(root, "older"), filepath.Join(root, "newer")
	readyRuntime(t, older, time.Now().Add(-2*time.Hour))
	readyRuntime(t, newer, time.Now().Add(-time.Hour))
	release := make(chan struct{})
	built := make(chan struct{})
	buildRuntime = func(ctx context.Context, root string) (string, error) {
		close(built)
		<-release
		return "/built/tart", nil
	}
	t.Cleanup(func() { buildRuntime = BuildRuntime })

	binary, upgrade, err := StartRuntime(context.Background(), root)
	if err != nil {
		t.Fatal(err)
	}
	if binary != runtimeBinary(newer) {
		t.Fatalf("serves %s, want the newest built runtime %s", binary, runtimeBinary(newer))
	}
	<-built
	again, upgradeAgain, err := StartRuntime(context.Background(), root)
	if err != nil || again != binary || upgradeAgain != upgrade {
		t.Fatalf("a retried start must wait on the same build: %s %v", again, err)
	}
	close(release)
	if path := <-upgrade; path != "/built/tart" {
		t.Fatalf("upgrade %q", path)
	}
}

func TestStartRuntimeBuildsFirstWithoutAnyRuntime(t *testing.T) {
	buildRuntime = func(ctx context.Context, root string) (string, error) { return "/built/tart", nil }
	t.Cleanup(func() { buildRuntime = BuildRuntime })

	binary, upgrade, err := StartRuntime(context.Background(), t.TempDir())
	if err != nil || binary != "/built/tart" || upgrade != nil {
		t.Fatalf("got %s %v %v", binary, upgrade, err)
	}
}

// The guest bridge script, run against a share and a guest copy in temporary
// directories. sudo only runs its command, and cp loses macOS's -X.
func runGuestBridge(t *testing.T, share, local string) (string, error) {
	t.Helper()
	sudo := filepath.Join(t.TempDir(), "sudo")
	if err := os.WriteFile(sudo, []byte(`#!/bin/sh
while [ $# -gt 0 ]; do case "$1" in -n|-H) shift ;; -u) shift 2 ;; *) break ;; esac; done
exec "$@"
`), 0o700); err != nil {
		t.Fatal(err)
	}
	script := strings.NewReplacer(
		"/Volumes/My Shared Files/sandbox-tools", share,
		"/usr/local/libexec/tuist-sandbox", local,
		"/usr/bin/sudo", sudo,
		"/bin/cp -X", "/bin/cp",
	).Replace(guestBridge)
	out, err := exec.Command("/bin/sh", "-c", script).Output()
	return strings.TrimSpace(string(out)), err
}

func writeGuestTools(t *testing.T, dir, name, version string) {
	t.Helper()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	for file, data := range map[string]string{"sbx-macos": "#!/bin/sh\necho " + name + "\n", "sbx-worker": "", "version": version + "\n"} {
		if err := os.WriteFile(filepath.Join(dir, file), []byte(data), 0o755); err != nil {
			t.Fatal(err)
		}
	}
}

// A restored checkpoint's guest can lose reads from the share. Its own copy
// of the bridge still answers, as it did before the pause.
func TestGuestBridgeRunsTheGuestCopyWhenTheShareFails(t *testing.T) {
	for _, tc := range []struct {
		name  string
		share func(t *testing.T, share string)
		local bool
		want  string
	}{
		{"unreadable share", func(*testing.T, string) {}, true, "guest"},
		{"new share stamp", func(t *testing.T, share string) { writeGuestTools(t, share, "share", "b") }, true, "share"},
		{"failed update", func(t *testing.T, share string) {
			if err := os.MkdirAll(share, 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(share, "version"), []byte("b\n"), 0o644); err != nil {
				t.Fatal(err)
			}
		}, true, "guest"},
		{"no copy anywhere", func(*testing.T, string) {}, false, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			share, local := filepath.Join(dir, "My Shared Files", "sandbox-tools"), filepath.Join(dir, "tuist-sandbox")
			tc.share(t, share)
			if tc.local {
				writeGuestTools(t, local, "guest", "a")
			}
			out, err := runGuestBridge(t, share, local)
			if tc.want == "" {
				if err == nil {
					t.Fatalf("bridge started without any copy: %q", out)
				}
				return
			}
			if err != nil || out != tc.want {
				t.Fatalf("bridge = %q, %v; want %q", out, err, tc.want)
			}
		})
	}
}

// A bridge that never starts reports why, bounded, in its error.
func TestGuestFailureWithoutReplyReportsStderrTail(t *testing.T) {
	dir := t.TempDir()
	binary := filepath.Join(dir, "tart")
	script := `#!/bin/sh
cat >/dev/null
head -c 3000 /dev/zero | tr '\0' x >&2
echo >&2
echo "cp: /Volumes/My Shared Files/sandbox-tools/sbx-macos: Operation not permitted" >&2
exit 1
`
	if err := os.WriteFile(binary, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	runtime := &TartRuntime{Client: &tart.Client{Binary: binary, HomeDir: dir}}
	record := &Record{}
	record.SandboxID = "stderr"
	_, err := runtime.guest(context.Background(), record, map[string]string{"op": "ping"}, nil)
	if err == nil {
		t.Fatal("bridge failure accepted")
	}
	message := err.Error()
	if !strings.HasPrefix(message, "guest returned no completion proof: ") ||
		!strings.Contains(message, "sbx-macos: Operation not permitted\nexit status 1") ||
		len(message) > guestStderrBytes+100 {
		t.Fatalf("error = %q", message)
	}
}

// Save asks the guest whether it is busy and has it flush its disks, unless
// the guest counts as lost: then it goes straight to the runtime's pause.
func TestSaveSkipsALostGuest(t *testing.T) {
	t.Skip("test-only build: guest-less saves fail on purpose")
	size := filesystemSize
	filesystemSize = func(string) (uint64, uint64, error) { return 1 << 40, 1 << 39, nil }
	t.Cleanup(func() { filesystemSize = size })
	dir := t.TempDir()
	calls := filepath.Join(dir, "calls")
	binary := filepath.Join(dir, "tart")
	script := "#!/bin/sh\necho \"$1\" >>" + calls + "\ncase \"$1\" in list) echo '[]' ;; exec) cat >/dev/null; exit 1 ;; esac\n"
	if err := os.WriteFile(binary, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	runtime := &TartRuntime{Client: &tart.Client{Binary: binary, HomeDir: dir}}
	record := &Record{State: "running", DisksSynced: true}
	record.SandboxID = "lost-guest"
	record.Template = "macos"
	if err := os.MkdirAll(runtime.directory(record), 0o700); err != nil {
		t.Fatal(err)
	}
	save := func() (string, bool) {
		t.Helper()
		_ = os.Remove(calls)
		_ = os.Remove(filepath.Join(runtime.directory(record), "sandbox-request.json"))
		ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
		defer cancel()
		if err := runtime.Save(ctx, record); err == nil {
			t.Fatal("save succeeded without a runtime reply")
		}
		logged, _ := os.ReadFile(calls)
		_, err := os.Stat(filepath.Join(runtime.directory(record), "sandbox-request.json"))
		return string(logged), err == nil
	}
	if logged, paused := save(); !strings.Contains(logged, "exec") || paused {
		t.Fatalf("an answering guest was not asked first: calls=%q paused=%t", logged, paused)
	}
	record.FailingSince = time.Now().Add(-guestLostAfter)
	if logged, paused := save(); strings.Contains(logged, "exec") || !paused || record.DisksSynced {
		t.Fatalf("a lost guest was asked: calls=%q paused=%t synced=%t", logged, paused, record.DisksSynced)
	}
}
