package egressproxy

import (
	"errors"
	"fmt"
	"log/slog"
	"net"
	"os"
	"os/signal"
	"runtime"
	"sync"
	"syscall"
	"time"

	"golang.org/x/sys/unix"

	"github.com/tuist/tuist/infra/sandboxd/internal/egress"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// claimTTL is how long a proxy whose daemon ended waits for the next one.
const claimTTL = 10 * time.Minute

// controlFD is the descriptor the daemon passes the control socket as.
const controlFD = 3

// Main serves one sandbox until its daemon kills it, or is gone for claimTTL.
func Main(log *slog.Logger) error {
	// Its stderr is a pipe to the daemon and breaks when that restarts.
	signal.Ignore(syscall.SIGPIPE)
	// A guest that fills its memory keeps the garbage collector busy, which
	// takes as many cores as it may.
	runtime.GOMAXPROCS(2)
	// A spliced connection holds six descriptors: two sockets, two pipes.
	_ = syscall.Setrlimit(syscall.RLIMIT_NOFILE, &syscall.Rlimit{Cur: 1 << 16, Max: 1 << 16})
	file := os.NewFile(controlFD, "control")
	ln, err := net.FileListener(file)
	_ = file.Close()
	if err != nil {
		return fmt.Errorf("the control socket: %w", err)
	}
	return (&server{log: log}).serve(ln.(*net.UnixListener))
}

// server is the proxy's side of the control socket.
type server struct {
	log     *slog.Logger
	traffic egress.Log

	mu       sync.Mutex
	upstream []string
	sandbox  *sandbox // Nil before the first set.
	daemons  int
}

func (s *server) serve(ln *net.UnixListener) error {
	unclaimed := time.AfterFunc(claimTTL, func() { _ = ln.Close() })
	for {
		conn, err := ln.AcceptUnix()
		if err != nil {
			if errors.Is(err, net.ErrClosed) {
				return nil
			}
			return err
		}
		s.mu.Lock()
		s.daemons++
		unclaimed.Stop()
		s.mu.Unlock()
		go func() {
			s.control(conn)
			s.mu.Lock()
			defer s.mu.Unlock()
			if s.daemons--; s.daemons == 0 {
				unclaimed.Reset(claimTTL)
			}
		}()
	}
}

func (s *server) control(conn *net.UnixConn) {
	defer conn.Close()
	for {
		var req request
		file, err := readMessage(conn, &req)
		if err != nil {
			return
		}
		r := s.do(req, file)
		if file != nil {
			_ = file.Close()
		}
		if err := writeMessage(conn, r, nil); err != nil {
			return
		}
	}
}

func (s *server) do(req request, file *os.File) reply {
	s.mu.Lock()
	defer s.mu.Unlock()
	switch req.Op {
	case opHello:
		return s.hello(req.Upstream, file)
	case opSet:
		if err := s.set(req.NS, file, req.Policy); err != nil {
			return reply{Error: err.Error()}
		}
		return reply{}
	case opDrain:
		records, dropped := s.traffic.Drain()
		return reply{Records: records, Dropped: dropped}
	default:
		return reply{Error: fmt.Sprintf("unknown op %q", req.Op)}
	}
}

// hello starts a daemon's turn. logs, if any, is where stderr goes from now
// on: the last daemon's ended with it.
func (s *server) hello(upstream []string, logs *os.File) reply {
	if logs != nil {
		if err := unix.Dup3(int(logs.Fd()), int(os.Stderr.Fd()), 0); err != nil {
			return reply{Error: err.Error()}
		}
	}
	s.upstream = upstream
	r := reply{Version: version}
	if s.sandbox != nil {
		s.sandbox.setResolver(upstream)
		r.Netns = s.sandbox.inode
	}
	return r
}

// set starts serving netns, whose thread and sockets hold the namespace from
// then on, or changes its policy.
func (s *server) set(ns string, netns *os.File, wire *protocol.Egress) error {
	policy, err := egress.Parse(wire)
	if err != nil {
		return err
	}
	if s.sandbox != nil {
		s.sandbox.setPolicy(policy)
		return nil
	}
	if netns == nil {
		return errors.New("no network namespace")
	}
	inode, err := inodeOf(netns)
	if err != nil {
		return err
	}
	inside, err := enter(netns)
	if err != nil {
		return err
	}
	sb := &sandbox{
		ns: ns, inode: inode, inside: inside, log: s.log.With("ns", ns), traffic: &s.traffic,
		policy: policy, flows: map[*flow]struct{}{}, sockets: map[*net.TCPConn]*progress{}, opened: make(chan struct{}, 1),
	}
	sb.setResolver(s.upstream)
	if err := sb.listen(); err != nil {
		return err
	}
	s.sandbox = sb
	return nil
}

func inodeOf(file *os.File) (uint64, error) {
	var stat unix.Stat_t
	if err := unix.Fstat(int(file.Fd()), &stat); err != nil {
		return 0, err
	}
	return stat.Ino, nil
}
