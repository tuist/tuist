package egressproxy

import (
	"cmp"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"

	"golang.org/x/sys/unix"
)

// The kernel holds what a site sent and the guest has not read yet, up to
// 6 MiB a connection, and charges it to the proxy. A guest that stops reading
// many downloads would fill the proxy's memory and end every other guest's
// connections with it, so near the limit the guest that holds the most loses
// its fullest connections. Those of a guest that reads hold next to nothing.
const (
	guardInterval = 50 * time.Millisecond
	// guardHigh and guardLow are the shares of the limit, in percent, that
	// start it and that it goes down to.
	guardHigh = 60
	guardLow  = 40
	// guardSpare is how little a connection may hold for ending it to free
	// nothing worth its loss.
	guardSpare = 64 << 10
)

// guard runs for as long as the process. Without a limit on its cgroup there
// is nothing to guard.
func (s *Server) guard() {
	data, err := os.ReadFile("/proc/self/cgroup")
	if err != nil {
		return
	}
	_, path, ok := strings.Cut(strings.TrimSpace(string(data)), "0::")
	if !ok {
		return
	}
	dir := filepath.Join("/sys/fs/cgroup", path)
	limit := readInt(filepath.Join(dir, "memory.max"))
	if limit == 0 {
		return
	}
	for range time.Tick(guardInterval) {
		if used := memoryUsed(dir); used > limit*guardHigh/100 {
			s.relieve(used - limit*guardLow/100)
		}
	}
}

// memoryUsed is what the cgroup in dir holds without its page cache, which
// the kernel drops when the cgroup needs room.
func memoryUsed(dir string) int64 {
	stat, err := os.ReadFile(filepath.Join(dir, "memory.stat"))
	if err != nil {
		return 0
	}
	used := readInt(filepath.Join(dir, "memory.current"))
	for line := range strings.Lines(string(stat)) {
		name, value, _ := strings.Cut(strings.TrimSpace(line), " ")
		if name == "active_file" || name == "inactive_file" {
			n, _ := strconv.ParseInt(value, 10, 64)
			used -= n
		}
	}
	return used
}

func readInt(path string) int64 {
	value, err := os.ReadFile(path)
	if err != nil {
		return 0
	}
	n, _ := strconv.ParseInt(strings.TrimSpace(string(value)), 10, 64)
	return n
}

// relieve resets the fullest connections of the guest that holds the most
// until they held excess bytes.
func (s *Server) relieve(excess int64) {
	s.mu.Lock()
	sandboxes := make([]*sandbox, 0, len(s.sandboxes))
	for _, sb := range s.sandboxes {
		sandboxes = append(sandboxes, sb)
	}
	s.mu.Unlock()
	type held struct {
		conn  *net.TCPConn
		bytes int64
	}
	var worst *sandbox
	var conns []held
	most := int64(0)
	for _, sb := range sandboxes {
		var own []held
		total := int64(0)
		for _, conn := range sb.openSockets() {
			if n := queued(conn); n >= guardSpare {
				own = append(own, held{conn, n})
				total += n
			}
		}
		if total > most {
			worst, conns, most = sb, own, total
		}
	}
	if worst == nil {
		return
	}
	slices.SortFunc(conns, func(a, b held) int { return cmp.Compare(b.bytes, a.bytes) })
	freed, ended := int64(0), 0
	for _, h := range conns {
		if freed >= excess {
			break
		}
		reset(h.conn)
		freed += h.bytes
		ended++
	}
	worst.log().Warn("the egress proxy ran short of memory; ended the connections holding the most unread data", "connections", ended, "bytes", freed)
}

// queued is what the kernel holds for conn: received and unread, and sent and
// not yet acknowledged.
func queued(conn *net.TCPConn) int64 {
	raw, err := conn.SyscallConn()
	if err != nil {
		return 0
	}
	total := int64(0)
	_ = raw.Control(func(fd uintptr) {
		for _, request := range []uint{unix.SIOCINQ, unix.SIOCOUTQ} {
			if n, err := unix.IoctlGetInt(int(fd), request); err == nil {
				total += int64(n)
			}
		}
	})
	return total
}
