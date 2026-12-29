package guard

import (
	"errors"
	"os"
	"testing"

	"golang.org/x/sys/unix"
)

// TestGuard needs a kernel with BTF, fmod_ret trampolines and CAP_BPF plus
// CAP_PERFMON (root on an Ubuntu 24.04 host or a privileged pod). It skips
// where the program cannot be loaded, such as gVisor or a Kata guest.
func TestGuard(t *testing.T) {
	if os.Geteuid() != 0 {
		t.Skip("needs root")
	}
	if blocked, _ := Blocked(); blocked {
		t.Skip("a guard is already attached on this host")
	}
	g, err := Attach()
	if err != nil {
		t.Skipf("cannot attach here: %v", err)
	}
	closed := false
	defer func() {
		if !closed {
			g.Close()
		}
	}()

	if blocked, err := Blocked(); err != nil || !blocked {
		t.Fatalf("Blocked() = %v, %v after Attach", blocked, err)
	}

	tcp, err := unix.Socket(unix.AF_INET, unix.SOCK_STREAM|unix.SOCK_CLOEXEC, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer unix.Close(tcp)
	// Any ULP name is refused on a TCP socket, before the kernel would look
	// the name up or autoload a module for it.
	if err := unix.SetsockoptString(tcp, unix.SOL_TCP, unix.TCP_ULP, "tuist-ktls-guard-test"); !errors.Is(err, unix.EPERM) {
		t.Fatalf("TCP_ULP on a TCP socket: err = %v, want EPERM", err)
	}
	// Neighbouring options at the same level, and the same optname number at
	// another level, still reach the kernel.
	if err := unix.SetsockoptInt(tcp, unix.SOL_TCP, unix.TCP_NODELAY, 1); err != nil {
		t.Fatalf("TCP_NODELAY: %v", err)
	}
	if err := unix.SetsockoptInt(tcp, unix.SOL_TCP, unix.TCP_ULP-1, 1); errors.Is(err, unix.EPERM) {
		t.Fatalf("optname %d at SOL_TCP was refused", unix.TCP_ULP-1)
	}
	if err := unix.SetsockoptInt(tcp, unix.SOL_SOCKET, unix.TCP_ULP, 1); errors.Is(err, unix.EPERM) {
		t.Fatalf("optname %d at SOL_SOCKET was refused", unix.TCP_ULP)
	}

	// The Blocked call after Attach and the TCP refusal; nothing else.
	if n, err := g.Refused(); err != nil || n != 2 {
		t.Fatalf("Refused() = %d, %v; want 2", n, err)
	}

	g.Close()
	closed = true
	if blocked, err := Blocked(); err != nil || blocked {
		t.Fatalf("Blocked() = %v, %v after Close; want false", blocked, err)
	}
}
