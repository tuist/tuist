package egressproxy

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/netip"
	"os"
	"sync"
	"time"

	"golang.org/x/sys/unix"

	"github.com/tuist/tuist/infra/sandboxd/internal/egress"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// claimTTL is how long the sandboxes a daemon left behind wait for the next
// one to claim them.
const claimTTL = 10 * time.Minute

// Server is the proxy's side of the daemon's control socket and holds the
// sandboxes it told of.
type Server struct {
	Log *slog.Logger

	traffic egress.Log

	mu         sync.Mutex
	resolver   *egress.Resolver
	sandboxes  map[string]*sandbox
	generation int
}

// Serve takes the daemon's connections until ln closes.
func (s *Server) Serve(ln *net.UnixListener) error {
	for {
		conn, err := ln.AcceptUnix()
		if err != nil {
			if errors.Is(err, net.ErrClosed) {
				return nil
			}
			return err
		}
		go s.control(conn)
	}
}

func (s *Server) control(conn *net.UnixConn) {
	defer conn.Close()
	for {
		var req request
		file, err := readMessage(conn, &req)
		if err != nil {
			return
		}
		if err := writeMessage(conn, s.do(req, file), nil); err != nil {
			return
		}
	}
}

func (s *Server) do(req request, file *os.File) reply {
	if req.Op != opSet && file != nil {
		_ = file.Close()
	}
	switch req.Op {
	case opPing:
		return reply{}
	case opHello:
		s.hello(req.Upstream)
		return reply{}
	case opSet:
		if err := s.set(req.NS, file, req.Policy); err != nil {
			return reply{Error: err.Error()}
		}
		return reply{}
	case opRemove:
		s.remove(req.NS)
		return reply{}
	case opDrain:
		records, dropped := s.traffic.Drain()
		return reply{Records: records, Dropped: dropped}
	default:
		return reply{Error: fmt.Sprintf("unknown op %q", req.Op)}
	}
}

// hello starts a daemon's turn. Sandboxes it does not set again within
// claimTTL ended with the daemon before it.
func (s *Server) hello(upstream []string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.resolver = &egress.Resolver{Upstream: upstream}
	s.generation++
	generation := s.generation
	time.AfterFunc(claimTTL, func() { s.expire(generation) })
}

func (s *Server) expire(generation int) {
	s.mu.Lock()
	var gone []*sandbox
	if s.generation == generation {
		for ns, sb := range s.sandboxes {
			if sb.generation < generation {
				delete(s.sandboxes, ns)
				gone = append(gone, sb)
			}
		}
	}
	s.mu.Unlock()
	for _, sb := range gone {
		sb.close()
	}
}

// set takes ownership of netns, whose thread and sockets hold the namespace
// from then on.
func (s *Server) set(ns string, netns *os.File, wire *protocol.Egress) error {
	if netns == nil {
		return errors.New("no network namespace")
	}
	defer netns.Close()
	policy, err := egress.Parse(wire)
	if err != nil {
		return err
	}
	var stat unix.Stat_t
	if err := unix.Fstat(int(netns.Fd()), &stat); err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.resolver == nil {
		return errors.New("no hello yet")
	}
	if sb, ok := s.sandboxes[ns]; ok {
		if sb.inode == stat.Ino {
			sb.generation = s.generation
			sb.setPolicy(policy)
			return nil
		}
		// The sandbox came back in a new namespace.
		delete(s.sandboxes, ns)
		go sb.close()
	}
	inside, err := enter(netns)
	if err != nil {
		return err
	}
	sb := &sandbox{server: s, ns: ns, inside: inside, inode: stat.Ino, generation: s.generation, policy: policy, flows: map[*flow]struct{}{}, sockets: map[*net.TCPConn]struct{}{}}
	if err := sb.listen(); err != nil {
		return err
	}
	if s.sandboxes == nil {
		s.sandboxes = map[string]*sandbox{}
	}
	s.sandboxes[ns] = sb
	return nil
}

func (s *Server) remove(ns string) {
	s.mu.Lock()
	sb, ok := s.sandboxes[ns]
	delete(s.sandboxes, ns)
	s.mu.Unlock()
	if ok {
		sb.close()
	}
}

func (s *Server) lookup(ctx context.Context, site string) ([]netip.Addr, error) {
	s.mu.Lock()
	resolver := s.resolver
	s.mu.Unlock()
	return resolver.Lookup(ctx, site)
}
