package bootstrap

import (
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"testing"
)

func sandboxState(t *testing.T, shell, root string) ([]string, error) {
	t.Helper()
	out, err := exec.Command(shell, "-c", renderSandboxStateScript(root)).Output()
	return parseSandboxState(string(out)), err
}

// The listing names every journal and sandbox VM, and leaves warm VMs out:
// those are the ones a new Node would refuse to launch over.
func TestSandboxStateListsJournalsAndSandboxVMs(t *testing.T) {
	for _, shell := range loginShells(t) {
		root := t.TempDir()
		for _, dir := range []string{"records", "tart/vms/sbx-b2", "tart/vms/sbw-warm"} {
			if err := os.MkdirAll(filepath.Join(root, dir), 0o755); err != nil {
				t.Fatal(err)
			}
		}
		for _, f := range []string{"records/a1.json", "records/a1.json.tmp"} {
			if err := os.WriteFile(filepath.Join(root, f), []byte("{}"), 0o644); err != nil {
				t.Fatal(err)
			}
		}
		got, err := sandboxState(t, shell, root)
		if err != nil {
			t.Fatalf("%s: %v", shell, err)
		}
		if want := []string{"journal:a1", "vm:sbx-b2"}; !reflect.DeepEqual(got, want) {
			t.Fatalf("%s: state = %v, want %v", shell, got, want)
		}
	}
}

func TestSandboxStateOfAHostWithoutAStoreIsEmpty(t *testing.T) {
	for _, shell := range loginShells(t) {
		got, err := sandboxState(t, shell, filepath.Join(t.TempDir(), "missing"))
		if err != nil || len(got) != 0 {
			t.Fatalf("%s: state = %v, %v; want empty", shell, got, err)
		}
	}
}

// A store that cannot be read must not pass for an empty one, or a host with
// sandboxes on it would be handed over.
func TestSandboxStateFailsOnAnUnreadableStore(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root reads any directory")
	}
	for _, shell := range loginShells(t) {
		root := t.TempDir()
		records := filepath.Join(root, "records")
		if err := os.Mkdir(records, 0o000); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = os.Chmod(records, 0o755) })
		if _, err := sandboxState(t, shell, root); err == nil {
			t.Fatalf("%s: an unreadable store listed without an error", shell)
		}
	}
}
