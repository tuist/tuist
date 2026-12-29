// Package guard refuses setsockopt(SOL_TCP, TCP_ULP) on the whole host, so no
// process can attach a TCP upper-layer protocol such as kernel TLS.
//
// It exists for CVE-2026-145930 ("DirtyWrap", GHSA-g947-ph78-5q5x): the kTLS
// transmit path (tls_sw_sendmsg_locked) lets a process write into page cache
// pages of a file it can only read. Upstream fixed it in 80a141905909 (7.4);
// Ubuntu 24.04's 6.8 kernels carry no fix. tls.ko is a hard dependency of
// bonding and mlx5_core and is loaded on our hosts, so any unprivileged
// process can reach the bug with one setsockopt. Blacklisting the module is
// not an option: install /bin/false would stop bonding and mlx5_core loading.
//
// The program is an fmod_ret on security_socket_setsockopt rather than a
// cgroup/setsockopt program: do_sock_setsockopt runs the cgroup hook only for
// native syscalls (`if (!compat)`), so a 32-bit binary would bypass it, while
// the security hook runs first for native, compat and io_uring setsockopt
// alike, before tcp_set_ulp can autoload a module. The verifier allows
// fmod_ret on any security_* function without the BPF LSM being enabled.
//
// Every TCP_ULP name is refused, not only "tls": nothing we run attaches a
// ULP, and matching the name would mean reading optval, which this hook does
// not receive. Each refusal is counted in a one-slot array map.
package guard

import (
	"errors"
	"fmt"

	"github.com/cilium/ebpf"
	"github.com/cilium/ebpf/asm"
	"github.com/cilium/ebpf/link"
	"golang.org/x/sys/unix"
)

const (
	solTCP = unix.SOL_TCP // 6
	tcpULP = unix.TCP_ULP // 31
	// Target is the kernel function the program modifies.
	Target = "security_socket_setsockopt"
)

// Spec is the program and its counter: refuse (SOL_TCP, TCP_ULP) with -EPERM
// and count it, and let every other setsockopt through to the LSMs (an
// fmod_ret returning 0 calls the original function).
//
// Tracing programs see the target's arguments as an array of u64: ctx[0] is
// the socket, ctx[1] the level and ctx[2] the optname. Both are ints, so only
// their low 32 bits are compared.
func Spec() *ebpf.CollectionSpec {
	return &ebpf.CollectionSpec{
		Maps: map[string]*ebpf.MapSpec{
			"refused": {Name: "ktls_refused", Type: ebpf.Array, KeySize: 4, ValueSize: 8, MaxEntries: 1},
		},
		Programs: map[string]*ebpf.ProgramSpec{
			"ktls_guard": {
				Name:       "ktls_guard",
				Type:       ebpf.Tracing,
				AttachType: ebpf.AttachModifyReturn,
				AttachTo:   Target,
				License:    "Dual MIT/GPL",
				Instructions: asm.Instructions{
					asm.LoadMem(asm.R2, asm.R1, 8, asm.DWord),
					asm.JNE.Imm32(asm.R2, solTCP, "allow"),
					asm.LoadMem(asm.R3, asm.R1, 16, asm.DWord),
					asm.JNE.Imm32(asm.R3, tcpULP, "allow"),
					asm.StoreImm(asm.RFP, -4, 0, asm.Word),
					asm.LoadMapPtr(asm.R1, 0).WithReference("refused"),
					asm.Mov.Reg(asm.R2, asm.RFP),
					asm.Add.Imm(asm.R2, -4),
					asm.FnMapLookupElem.Call(),
					asm.JEq.Imm(asm.R0, 0, "deny"),
					asm.Mov.Imm(asm.R1, 1),
					asm.StoreXAdd(asm.R0, asm.R1, asm.DWord),
					asm.Mov.Imm(asm.R0, -int32(unix.EPERM)).WithSymbol("deny"),
					asm.Return(),
					asm.Mov.Imm(asm.R0, 0).WithSymbol("allow"),
					asm.Return(),
				},
			},
		},
	}
}

// Guard holds the attachment. Closing it, or the process exiting, detaches
// the program: removing the DaemonSet restores the host.
type Guard struct {
	link    link.Link
	refused *ebpf.Map
}

// Attach loads the program and attaches it.
func Attach() (*Guard, error) {
	coll, err := ebpf.NewCollection(Spec())
	if err != nil {
		return nil, fmt.Errorf("load program: %w", err)
	}
	defer coll.Close()
	l, err := link.AttachTracing(link.TracingOptions{Program: coll.Programs["ktls_guard"], AttachType: ebpf.AttachModifyReturn})
	if err != nil {
		return nil, fmt.Errorf("attach to %s: %w", Target, err)
	}
	refused, err := coll.Maps["refused"].Clone()
	if err != nil {
		l.Close()
		return nil, fmt.Errorf("keep counter: %w", err)
	}
	return &Guard{link: l, refused: refused}, nil
}

// LinkID is the kernel's ID for the attachment, for logs and bpftool.
func (g *Guard) LinkID() uint32 {
	if info, err := g.link.Info(); err == nil {
		return uint32(info.ID)
	}
	return 0
}

// Refused is how many TCP_ULP setsockopt calls the program refused since it
// was attached, including Blocked's own.
func (g *Guard) Refused() (uint64, error) {
	var n uint64
	err := g.refused.Lookup(uint32(0), &n)
	return n, err
}

// Close detaches the program.
func (g *Guard) Close() error {
	g.refused.Close()
	return g.link.Close()
}

// probeULP is a ULP name no module provides. Blocked asks on an AF_UNIX
// socket, which the security hook sees before the protocol does: with the
// guard the answer is EPERM, without it the socket refuses SOL_TCP itself, so
// the check can never autoload tls.ko.
const probeULP = "tuist-ktls-guard"

// Blocked reports whether this host refuses TCP_ULP right now. The security
// hook is global, so any socket in any namespace answers for the host.
func Blocked() (bool, error) {
	fd, err := unix.Socket(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_CLOEXEC, 0)
	if err != nil {
		return false, fmt.Errorf("socket: %w", err)
	}
	defer unix.Close(fd)
	err = unix.SetsockoptString(fd, solTCP, tcpULP, probeULP)
	switch {
	case errors.Is(err, unix.EPERM):
		return true, nil
	case err == nil:
		return false, fmt.Errorf("TCP_ULP %q was accepted", probeULP)
	default:
		return false, nil
	}
}
