package macosandbox

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"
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
