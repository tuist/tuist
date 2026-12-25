package egressproxy

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"runtime"
	"time"

	"golang.org/x/sys/unix"
)

const dialTimeout = 30 * time.Second

// inside opens sockets in a sandbox's network namespace. A socket stays in
// the namespace it was created in, so one thread lives there and keeps some
// ready: switching a thread there and back, or waiting for one, would be most
// of what a new connection costs.
type inside struct {
	ready chan opened
	quit  chan struct{}
}

type opened struct {
	fd  int
	err error
}

// readySockets is how many sockets wait for a connection.
const readySockets = 64

func enter(target *os.File) (*inside, error) {
	in := &inside{ready: make(chan opened, readySockets), quit: make(chan struct{})}
	entered := make(chan error, 1)
	go func() {
		// Never unlocked, so the thread ends with this goroutine.
		runtime.LockOSThread()
		err := unix.Setns(int(target.Fd()), unix.CLONE_NEWNET)
		entered <- err
		if err != nil {
			return
		}
		tune()
		for {
			fd, err := unix.Socket(unix.AF_INET, unix.SOCK_STREAM|unix.SOCK_CLOEXEC|unix.SOCK_NONBLOCK, 0)
			select {
			case in.ready <- opened{fd, err}:
			case <-in.quit:
				if err == nil {
					_ = unix.Close(fd)
				}
				for {
					select {
					case o := <-in.ready:
						if o.err == nil {
							_ = unix.Close(o.fd)
						}
					default:
						return
					}
				}
			}
		}
	}()
	if err := <-entered; err != nil {
		return nil, fmt.Errorf("entering the network namespace: %w", err)
	}
	return in, nil
}

// tune lets the namespace the calling thread is in open many connections to
// one site: the guest has its own ports, and the proxy needs as many again.
// Best effort; without it a busy guest runs out sooner.
func tune() {
	for name, value := range map[string]string{"ip_local_port_range": "10500 65535", "tcp_tw_reuse": "1"} {
		_ = os.WriteFile("/proc/sys/net/ipv4/"+name, []byte(value), 0)
	}
}

func (in *inside) socket() (int, error) {
	select {
	case o := <-in.ready:
		return o.fd, o.err
	case <-in.quit:
		return -1, net.ErrClosed
	}
}

func (in *inside) leave() { close(in.quit) }

func (in *inside) listen(addr netip.AddrPort) (*net.TCPListener, error) {
	fd, err := in.socket()
	if err != nil {
		return nil, err
	}
	file := os.NewFile(uintptr(fd), "listener")
	defer file.Close()
	if err := unix.SetsockoptInt(fd, unix.SOL_SOCKET, unix.SO_REUSEADDR, 1); err != nil {
		return nil, err
	}
	if err := unix.Bind(fd, &unix.SockaddrInet4{Port: int(addr.Port()), Addr: addr.Addr().As4()}); err != nil {
		return nil, fmt.Errorf("binding %s: %w", addr, err)
	}
	if err := unix.Listen(fd, 4096); err != nil {
		return nil, err
	}
	l, err := net.FileListener(file)
	if err != nil {
		return nil, err
	}
	return l.(*net.TCPListener), nil
}

// dial connects to addr from the namespace, so the connection leaves the way the
// guest's own would and meets the same rules on the node.
func (in *inside) dial(ctx context.Context, addr netip.AddrPort) (*net.TCPConn, error) {
	fd, err := in.socket()
	if err != nil {
		return nil, err
	}
	err = unix.Connect(fd, &unix.SockaddrInet4{Port: int(addr.Port()), Addr: addr.Addr().As4()})
	if err != nil && !errors.Is(err, unix.EINPROGRESS) {
		_ = unix.Close(fd)
		return nil, fmt.Errorf("connecting to %s: %w", addr, err)
	}
	file := os.NewFile(uintptr(fd), "dial")
	defer file.Close()
	deadline := time.Now().Add(dialTimeout)
	if d, ok := ctx.Deadline(); ok && d.Before(deadline) {
		deadline = d
	}
	if err := file.SetWriteDeadline(deadline); err != nil {
		return nil, err
	}
	defer context.AfterFunc(ctx, func() { _ = file.SetWriteDeadline(time.Unix(1, 0)) })()
	raw, err := file.SyscallConn()
	if err != nil {
		return nil, err
	}
	var connectErr error
	if err := raw.Write(func(fd uintptr) bool {
		code, err := unix.GetsockoptInt(int(fd), unix.SOL_SOCKET, unix.SO_ERROR)
		if err != nil {
			connectErr = err
			return true
		}
		if code != 0 {
			connectErr = unix.Errno(code)
			return true
		}
		// Neither failed nor connected: wait on.
		_, err = unix.Getpeername(int(fd))
		return !errors.Is(err, unix.ENOTCONN)
	}); err != nil {
		connectErr = err
	}
	if connectErr != nil {
		return nil, fmt.Errorf("connecting to %s: %w", addr, connectErr)
	}
	conn, err := net.FileConn(file)
	if err != nil {
		return nil, err
	}
	tcp := conn.(*net.TCPConn)
	_ = tcp.SetNoDelay(true)
	return tcp, nil
}

// originalDst is where the guest was connecting before the redirect.
func originalDst(conn *net.TCPConn) netip.AddrPort {
	raw, err := conn.SyscallConn()
	if err != nil {
		return netip.AddrPort{}
	}
	var dst netip.AddrPort
	_ = raw.Control(func(fd uintptr) {
		// SO_ORIGINAL_DST answers a sockaddr_in, as long as an IPv6Mreq's
		// address.
		mreq, err := unix.GetsockoptIPv6Mreq(int(fd), unix.SOL_IP, unix.SO_ORIGINAL_DST)
		if err != nil {
			return
		}
		b := mreq.Multiaddr
		dst = netip.AddrPortFrom(netip.AddrFrom4([4]byte(b[4:8])), uint16(b[2])<<8|uint16(b[3]))
	})
	return dst
}

// ownNetworks are the guests' links and slots: the proxy dials from inside a
// namespace, where these and loopback are not the world but the node, and the
// guest's gateway is this proxy.
var ownNetworks = []netip.Prefix{netip.MustParsePrefix("10.0.0.0/30"), netip.MustParsePrefix("172.31.0.0/16")}

// dialable says whether a site may live at addr.
func dialable(addr netip.Addr) bool {
	if !addr.Is4() || addr.IsUnspecified() || addr.IsLoopback() || addr.IsMulticast() || addr.IsLinkLocalUnicast() {
		return false
	}
	for _, own := range ownNetworks {
		if own.Contains(addr) {
			return false
		}
	}
	return true
}
