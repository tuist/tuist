package egressproxy

import (
	"cmp"
	"maps"
	"net"
	"os"
	"path/filepath"
	"runtime/debug"
	"slices"
	"time"
	"unsafe"

	"golang.org/x/sys/unix"

	"github.com/tuist/tuist/infra/sandboxd/internal/hostinfo"
)

// The kernel holds what one end sent and the other has not read yet, up to
// 10 MiB a connection, and charges it to the proxy. A dozen whose one end is
// slower would fill its memory and end all the guest's connections. So as it
// fills, every connection gets smaller buffers, which slows the faster end
// down to the other, and only those that no longer move at all are reset.
// What else a guest makes the proxy hold is not watched: at the limit the
// kernel ends the proxy, and the daemon starts another.
const (
	// guardInterval is between looks, and guardHurry once it holds guardNear
	// or for guardAlert after a new connection: fifty downloads can fill the
	// rest within a few of those.
	guardInterval = 20 * time.Millisecond
	guardHurry    = time.Millisecond
	guardAlert    = 100 * time.Millisecond
	// guardRest is between the looks that act, which visit every connection.
	guardRest = 10 * time.Millisecond
	// idleBytes is what a proxy holds without connections. Shares are of the
	// rest of the limit.
	idleBytes = 5 << 20
	// The shares, in percent, from where it hurries, shrinks buffers, resets
	// connections that do not move, and resets any.
	guardNear   = 20
	guardShrink = 30
	guardReset  = 60
	guardLast   = 80
	// guardBuffers is the share all buffers get once shrunk, and guardRegrow
	// what they grow back to.
	guardBuffers         = 25
	guardRegrow          = 50
	minBuffer, maxBuffer = 32 << 10, 3 << 20
	// grownAfter is how long it holds less than guardNear before connections
	// get their buffers back.
	grownAfter = 500 * time.Millisecond
	// stalledAfter is how long a connection does not move before it may go.
	stalledAfter = time.Second
	// guardSpared is what a connection holds without ever going: ending it
	// would free next to nothing.
	guardSpared = 64 << 10
)

// progress is what the guard knows of a connection's end.
type progress struct {
	buffer int64 // Zero while the kernel sizes it.
	moved  uint64
	since  time.Time
}

// guard runs for as long as the process.
func (sb *sandbox) guard() {
	data, err := os.ReadFile("/proc/self/cgroup")
	if err != nil {
		return
	}
	path := hostinfo.ParseCgroupPath(string(data))
	read := func(name string) int64 {
		n, _ := hostinfo.ReadCgroupValue("/sys/fs/cgroup", path, name, false)
		return int64(n) //nolint:gosec // Bytes of memory.
	}
	var short, alert time.Time
	for last := int64(0); ; {
		// It follows the number of proxies.
		limit := read("memory.max")
		if limit == 0 { // None, or it could not be read.
			time.Sleep(time.Second)
			continue
		}
		if limit != last {
			last = limit
			// Go collects garbage to stay under it; the rest is for the
			// connections' buffers in the kernel.
			debug.SetMemoryLimit(limit / 2)
		}
		used, room, now := read("memory.current")-idleBytes, limit-idleBytes, time.Now()
		if used > room*guardNear/100 {
			used -= int64(hostinfo.FilePages(filepath.Join("/sys/fs/cgroup", path))) //nolint:gosec // Bytes of memory.
		}
		if used > room*guardNear/100 {
			short = now
		}
		if used <= room*guardLast/100 {
			sb.full.Store(false)
		}
		switch {
		case used > room*guardShrink/100:
			sb.relieve(used, room)
			time.Sleep(guardRest)
			continue
		case used <= room*guardNear/100 && sb.buffer.Load() != 0 && now.Sub(short) > grownAfter:
			sb.regrow(room)
			short = now
		}
		if used > room*guardNear/100 || now.Before(alert) {
			time.Sleep(guardHurry)
			continue
		}
		select {
		case <-sb.opened:
			alert = time.Now().Add(guardAlert)
		case <-time.After(guardInterval):
		}
	}
}

func (sb *sandbox) openSockets() map[*net.TCPConn]*progress {
	sb.mu.Lock()
	defer sb.mu.Unlock()
	return maps.Clone(sb.sockets)
}

// resize gives a connection's end buffers for receive and send bytes, the
// kernel's overhead included, which it then no longer sizes itself.
func resize(fd uintptr, receive, send int64) {
	// The kernel doubles both, for its overhead. Without the clamp the window
	// stays what it was when the connection opened.
	_ = unix.SetsockoptInt(int(fd), unix.SOL_SOCKET, unix.SO_RCVBUFFORCE, int(receive/2))
	_ = unix.SetsockoptInt(int(fd), unix.SOL_SOCKET, unix.SO_SNDBUFFORCE, int(send/2))
	_ = unix.SetsockoptInt(int(fd), unix.SOL_TCP, unix.TCP_WINDOW_CLAMP, int(receive/2))
}

// regrow gives shrunk connections larger buffers: their part of the memory, or
// twice what they had, as most of many connections are idle. All the way at
// once could fill the memory before the next look.
func (sb *sandbox) regrow(room int64) {
	sockets := sb.openSockets()
	// The most the kernel gives by default, tcp_rmem and tcp_wmem.
	const receive, send = 6 << 20, 4 << 20
	buffer := max(room*guardRegrow/100/int64(max(len(sockets), 1)), 2*sb.buffer.Load())
	if buffer < send {
		sb.buffer.Store(buffer)
	} else {
		sb.buffer.Store(0)
	}
	for conn, p := range sockets {
		raw, err := conn.SyscallConn()
		if err != nil || p.buffer == 0 {
			continue
		}
		if buffer < p.buffer*5/4 {
			continue
		}
		_ = raw.Control(func(fd uintptr) {
			if buffer < send {
				p.buffer = buffer
				resize(fd, buffer, buffer)
				return
			}
			p.buffer = 0
			resize(fd, receive, send)
			// It sizes them itself again.
			_ = unix.SetsockoptInt(int(fd), unix.SOL_SOCKET, unix.SO_BUF_LOCK, 0)
		})
	}
}

// relieve shrinks the connections' buffers and, short of memory, resets the
// fullest until enough is free.
func (sb *sandbox) relieve(used, room int64) {
	sockets := sb.openSockets()
	if len(sockets) == 0 {
		return
	}
	buffer := min(max(room*guardBuffers/100/int64(len(sockets)), minBuffer), maxBuffer)
	sb.buffer.Store(buffer)
	excess := used - room*guardReset/100
	type held struct {
		conn  *net.TCPConn
		bytes int64
	}
	var conns []held
	now := time.Now()
	for conn, p := range sockets {
		raw, err := conn.SyscallConn()
		if err != nil {
			continue
		}
		_ = raw.Control(func(fd uintptr) {
			if p.buffer == 0 || p.buffer > buffer*5/4 {
				p.buffer = buffer
				resize(fd, buffer, buffer)
			}
			if info, err := unix.GetsockoptTCPInfo(int(fd), unix.SOL_TCP, unix.TCP_INFO); err == nil {
				if moved := info.Bytes_acked + info.Bytes_received; moved != p.moved || p.since.IsZero() {
					p.moved, p.since = moved, now
				}
			}
			if excess <= 0 || used < room*guardLast/100 && now.Sub(p.since) < stalledAfter {
				return
			}
			if n := queued(fd); n > guardSpared {
				conns = append(conns, held{conn, n})
			}
		})
	}
	slices.SortFunc(conns, func(a, b held) int { return cmp.Compare(b.bytes, a.bytes) })
	for _, h := range conns {
		if excess <= 0 {
			break
		}
		reset(h.conn)
		excess -= h.bytes
		sb.ended.Add(1)
	}
	// What is left is the connections themselves, and more would end them all.
	if used > room*guardLast/100 && len(conns) == 0 {
		sb.full.Store(true)
	}
}

// report says what the guest was denied for its own excess, which it sees as
// connections that reset.
func (sb *sandbox) report() {
	for range time.Tick(time.Second) {
		if refused, ended := sb.refused.Swap(0), sb.ended.Swap(0); refused+ended > 0 {
			sb.log.Warn("a guest asks too much of its egress proxy", "refused", refused, "ended_holding_unread_data", ended)
		}
	}
}

// queued is what the kernel holds for a connection's end, its own overhead
// included.
func queued(fd uintptr) int64 {
	var info [unix.SK_MEMINFO_DROPS + 1]uint32
	size := uint32(unsafe.Sizeof(info))
	_, _, _ = unix.Syscall6(unix.SYS_GETSOCKOPT, fd, unix.SOL_SOCKET, unix.SO_MEMINFO, uintptr(unsafe.Pointer(&info)), uintptr(unsafe.Pointer(&size)), 0)
	return int64(info[unix.SK_MEMINFO_RMEM_ALLOC]) + int64(info[unix.SK_MEMINFO_WMEM_QUEUED])
}
