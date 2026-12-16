package podagent

import (
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

// The status share is a writable virtio-fs mount the guest owns, and the guest
// runs untrusted customer CI. Every reader below therefore takes an
// attacker-chosen path holding attacker-chosen content. A symlink makes the
// host resolve and read some other file on the guest's behalf; a FIFO parks the
// host inside the open itself until something writes to the other end, wedging
// the reconcile for as long as the guest cares to hold it.
var guestStatusReaders = []struct {
	name string
	file string
	// content is content this reader accepts. Used twice: as the symlink
	// target's body, so a rejected read proves the link was not followed
	// rather than proving the target merely failed to parse; and as the
	// well-formed file that must keep being accepted.
	content string
	// accepted reports whether the reader came back with something the
	// caller would act on.
	accepted func(statusDir string) bool
}{
	{
		name:    "runner-rc",
		file:    runnerExitFile,
		content: "7\n",
		accepted: func(d string) bool {
			_, ok := readRunnerExit(d)
			return ok
		},
	},
	{
		name:    "runner-rc mtime",
		file:    runnerExitFile,
		content: "7\n",
		accepted: func(d string) bool {
			_, ok := readRunnerExitTime(d)
			return ok
		},
	},
	{
		name:     "runner.log",
		file:     runnerLogFile,
		content:  "dispatched\n",
		accepted: func(d string) bool { return readRunnerLog(d) != "" },
	},
	{
		name:    "runner-heartbeat",
		file:    runnerHeartbeatFile,
		content: heartbeatStatePolling + "\n",
		accepted: func(d string) bool {
			_, _, ok := readRunnerHeartbeat(d)
			return ok
		},
	},
	{
		name:    "xcode-selection",
		file:    xcodeSelectionFile,
		content: "missing",
		accepted: func(d string) bool {
			_, ok := readXcodeSelection(d)
			return ok
		},
	},
}

// The report becomes a metric label, so only the three outcomes the guest's
// select-xcode.sh writes may pass; anything else a guest writes reads as no
// report rather than a new series.
func TestReadXcodeSelection(t *testing.T) {
	for _, tc := range []struct {
		body string
		want string
		ok   bool
	}{
		{"selected", "selected", true},
		{"missing\n", "missing", true},
		{"failed", "failed", true},
		{"", "", false},
		{"selected-but-not-really", "", false},
		{"MISSING", "", false},
	} {
		dir := t.TempDir()
		if err := os.WriteFile(filepath.Join(dir, xcodeSelectionFile), []byte(tc.body), 0o644); err != nil {
			t.Fatalf("write: %v", err)
		}
		got, ok := readXcodeSelection(dir)
		if got != tc.want || ok != tc.ok {
			t.Errorf("readXcodeSelection(%q) = %q, %v; want %q, %v", tc.body, got, ok, tc.want, tc.ok)
		}
	}
	if _, ok := readXcodeSelection(t.TempDir()); ok {
		t.Error("a share without a report read as one")
	}
}

// The happy path is the whole point of the hardening being narrow: a guest that
// writes a plain file must keep being read exactly as before.
func TestGuestStatusReadersAcceptRegularFile(t *testing.T) {
	for _, tc := range guestStatusReaders {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			if err := os.WriteFile(filepath.Join(dir, tc.file), []byte(tc.content), 0o644); err != nil {
				t.Fatalf("write: %v", err)
			}
			if !tc.accepted(dir) {
				t.Error("reader rejected a well-formed guest file")
			}
		})
	}
}

func TestGuestStatusReadersRejectSymlink(t *testing.T) {
	for _, tc := range guestStatusReaders {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			secret := filepath.Join(t.TempDir(), "host-secret")
			if err := os.WriteFile(secret, []byte(tc.content), 0o600); err != nil {
				t.Fatalf("write secret: %v", err)
			}
			if err := os.Symlink(secret, filepath.Join(dir, tc.file)); err != nil {
				t.Fatalf("symlink: %v", err)
			}
			if tc.accepted(dir) {
				t.Error("guest symlink to a host file was followed")
			}
		})
	}
}

func TestGuestStatusReadersDoNotBlockOnFIFO(t *testing.T) {
	for _, tc := range guestStatusReaders {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			if err := syscall.Mkfifo(filepath.Join(dir, tc.file), 0o600); err != nil {
				t.Skipf("mkfifo unsupported: %v", err)
			}

			done := make(chan bool, 1)
			go func() { done <- tc.accepted(dir) }()

			select {
			case ok := <-done:
				if ok {
					t.Error("reader accepted a FIFO")
				}
			case <-time.After(5 * time.Second):
				t.Fatal("reader blocked on a guest-planted FIFO")
			}
		})
	}
}

func TestGuestStatusReadersRejectDirectory(t *testing.T) {
	for _, tc := range guestStatusReaders {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			if err := os.Mkdir(filepath.Join(dir, tc.file), 0o755); err != nil {
				t.Fatalf("mkdir: %v", err)
			}
			if tc.accepted(dir) {
				t.Error("reader accepted a directory")
			}
		})
	}
}

func TestStatusShareOnlyForRunnerPods(t *testing.T) {
	client := &tart.Client{UserDataDir: t.TempDir()}
	runner := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Labels: map[string]string{runnerPodLabel: "true"}}}
	dir := StatusDirForPod(client, runner, "vm")
	if dir != filepath.Join(client.UserDataDir, "vm", "status") {
		t.Fatalf("runner Pod status share = %q", dir)
	}
	if info, err := os.Stat(dir); err != nil || info.Mode().Perm() != 0o777 {
		t.Fatalf("status share is not guest-writable: %v %v", info, err)
	}
	if dir := StatusDirForPod(client, &corev1.Pod{}, "other"); dir != "" {
		t.Fatalf("non-runner Pod got a status share at %q", dir)
	}
	if dir := StatusDirForPod(nil, runner, "vm"); dir != "" {
		t.Fatalf("status share without a Tart client: %q", dir)
	}
}
