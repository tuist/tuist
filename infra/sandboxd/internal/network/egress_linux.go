//go:build linux

package network

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"runtime"
	"syscall"
	"time"

	"github.com/vishvananda/netlink"
	"github.com/vishvananda/netns"
	"golang.org/x/sys/unix"

	"github.com/tuist/tuist/infra/sandboxd/internal/egressproxy"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// nfnetlink_log (linux/netfilter/nfnetlink_log.h).
const (
	nfnlSubsysULOG    = 4
	nfulnlMsgPacket   = 0
	nfulnlMsgConfig   = 1
	nfulaPayload      = 9
	nfulaPrefix       = 10
	nfulaCfgCmd       = 1
	nfulaCfgMode      = 2
	nfulnlCfgCmdBind  = 1
	nfulnlCopyPacket  = 2
	nflogCopyRange    = 64
	nlaTypeMask       = 0x3fff
	nflogReadTimeoutS = 1
)

// watchEgress logs the new connections ns's chains send to EgressLogGroup
// into m.Traffic until unwatchEgress or Teardown. Watching again is a
// no-op; failing only loses the log.
func (m *Manager) watchEgress(ns string) {
	if m.Traffic == nil || m.nflogOff.Load() {
		return
	}
	m.watchMu.Lock()
	defer m.watchMu.Unlock()
	if _, ok := m.watchers[ns]; ok {
		return
	}
	fd, err := nflogSocket(ns)
	if err != nil {
		m.Log.Warn("opening a sandbox's egress log failed; its connections go unlogged", "ns", ns, "error", err)
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	if m.watchers == nil {
		m.watchers = map[string]context.CancelFunc{}
	}
	m.watchers[ns] = cancel
	go m.readNFLOG(ctx, ns, fd)
}

func (m *Manager) unwatchEgress(ns string) {
	m.watchMu.Lock()
	defer m.watchMu.Unlock()
	if cancel, ok := m.watchers[ns]; ok {
		cancel()
		delete(m.watchers, ns)
	}
}

// nflogSocket opens a netfilter socket in ns bound to EgressLogGroup,
// copying each packet's first bytes.
func nflogSocket(ns string) (int, error) {
	target, err := netns.GetFromName(ns)
	if err != nil {
		return -1, err
	}
	defer target.Close()
	type opened struct {
		fd  int
		err error
	}
	done := make(chan opened, 1)
	go func() {
		// A socket stays in the namespace it was created in; the thread
		// goes back to the daemon's, or dies with this goroutine.
		runtime.LockOSThread()
		origin, err := netns.Get()
		if err != nil {
			done <- opened{-1, err}
			return
		}
		defer origin.Close()
		if err := netns.Set(target); err != nil {
			done <- opened{-1, err}
			return
		}
		fd, err := unix.Socket(unix.AF_NETLINK, unix.SOCK_RAW|unix.SOCK_CLOEXEC, unix.NETLINK_NETFILTER)
		if netns.Set(origin) == nil {
			runtime.UnlockOSThread()
		}
		done <- opened{fd, err}
	}()
	o := <-done
	if o.err != nil {
		return -1, o.err
	}
	fd := o.fd
	fail := func(err error) (int, error) {
		_ = unix.Close(fd)
		return -1, err
	}
	if err := unix.Bind(fd, &unix.SockaddrNetlink{Family: unix.AF_NETLINK}); err != nil {
		return fail(err)
	}
	if err := nflogConfig(fd, 1, nfulaCfgCmd, []byte{nfulnlCfgCmdBind}); err != nil {
		return fail(fmt.Errorf("binding NFLOG group %d: %w", EgressLogGroup, err))
	}
	mode := binary.BigEndian.AppendUint32(nil, nflogCopyRange)
	mode = append(mode, nfulnlCopyPacket, 0)
	if err := nflogConfig(fd, 2, nfulaCfgMode, mode); err != nil {
		return fail(fmt.Errorf("setting NFLOG copy mode: %w", err))
	}
	timeout := unix.Timeval{Sec: nflogReadTimeoutS}
	if err := unix.SetsockoptTimeval(fd, unix.SOL_SOCKET, unix.SO_RCVTIMEO, &timeout); err != nil {
		return fail(err)
	}
	return fd, nil
}

// nflogConfig sends one NFULNL_MSG_CONFIG for EgressLogGroup with one
// attribute and waits for its acknowledgement.
func nflogConfig(fd int, seq uint32, attr uint16, value []byte) error {
	body := []byte{unix.AF_UNSPEC, 0}
	body = binary.BigEndian.AppendUint16(body, EgressLogGroup)
	body = binary.NativeEndian.AppendUint16(body, uint16(4+len(value))) //nolint:gosec // Small attributes.
	body = binary.NativeEndian.AppendUint16(body, attr)
	body = append(body, value...)
	for len(body)%4 != 0 {
		body = append(body, 0)
	}
	msg := binary.NativeEndian.AppendUint32(nil, uint32(unix.NLMSG_HDRLEN+len(body))) //nolint:gosec // Small messages.
	msg = binary.NativeEndian.AppendUint16(msg, nfnlSubsysULOG<<8|nfulnlMsgConfig)
	msg = binary.NativeEndian.AppendUint16(msg, unix.NLM_F_REQUEST|unix.NLM_F_ACK)
	msg = binary.NativeEndian.AppendUint32(msg, seq)
	msg = binary.NativeEndian.AppendUint32(msg, 0)
	msg = append(msg, body...)
	if err := unix.Sendto(fd, msg, 0, &unix.SockaddrNetlink{Family: unix.AF_NETLINK}); err != nil {
		return err
	}
	buf := make([]byte, 4096)
	n, _, err := unix.Recvfrom(fd, buf, 0)
	if err != nil {
		return err
	}
	msgs, err := syscall.ParseNetlinkMessage(buf[:n])
	if err != nil {
		return err
	}
	for _, reply := range msgs {
		if reply.Header.Type == unix.NLMSG_ERROR && len(reply.Data) >= 4 {
			if code := int32(binary.NativeEndian.Uint32(reply.Data)); code != 0 { //nolint:gosec // errno.
				return unix.Errno(-code)
			}
		}
	}
	return nil
}

func (m *Manager) readNFLOG(ctx context.Context, ns string, fd int) {
	defer unix.Close(fd)
	buf := make([]byte, 1<<16)
	for ctx.Err() == nil {
		n, _, err := unix.Recvfrom(fd, buf, 0)
		if err != nil {
			if errors.Is(err, unix.EAGAIN) || errors.Is(err, unix.EINTR) {
				continue
			}
			// ENOBUFS: the kernel dropped messages; the log is a sample.
			if errors.Is(err, unix.ENOBUFS) {
				continue
			}
			m.Log.Warn("reading a sandbox's egress log failed", "ns", ns, "error", err)
			return
		}
		msgs, err := syscall.ParseNetlinkMessage(buf[:n])
		if err != nil {
			continue
		}
		for _, msg := range msgs {
			if msg.Header.Type != nfnlSubsysULOG<<8|nfulnlMsgPacket {
				continue
			}
			verdict, rec, dst, ok := parseNFLOG(msg.Data)
			if !ok {
				continue
			}
			rec.Verdict = verdict
			if m.DNSFilter != nil {
				rec.Host = m.DNSFilter.NameOf(ns, dst)
			}
			m.Traffic.Record(ns, rec, dst)
		}
	}
}

// parseNFLOG reads one NFULNL_MSG_PACKET's body: its prefix, the verdict,
// and the destination of the IPv4 packet it copied.
func parseNFLOG(data []byte) (verdict string, rec protocol.EgressRecord, dst netip.Addr, ok bool) {
	if len(data) < 4 {
		return "", rec, dst, false
	}
	var payload []byte
	for attrs := data[4:]; len(attrs) >= 4; {
		size := int(binary.NativeEndian.Uint16(attrs))
		kind := binary.NativeEndian.Uint16(attrs[2:]) & nlaTypeMask
		if size < 4 || size > len(attrs) {
			break
		}
		value := attrs[4:size]
		switch kind {
		case nfulaPrefix:
			verdict = string(trimNUL(value))
		case nfulaPayload:
			payload = value
		}
		attrs = attrs[min((size+3)&^3, len(attrs)):]
	}
	switch verdict {
	case protocol.EgressAllowed, protocol.EgressDenied, protocol.EgressObserved:
	default:
		return "", rec, dst, false
	}
	if len(payload) < 20 || payload[0]>>4 != 4 {
		return "", rec, dst, false
	}
	headerLen := int(payload[0]&0x0f) * 4
	dst = netip.AddrFrom4([4]byte(payload[16:20]))
	rec.Kind = protocol.EgressConnection
	switch payload[9] {
	case unix.IPPROTO_TCP:
		rec.Protocol = "tcp"
	case unix.IPPROTO_UDP:
		rec.Protocol = "udp"
	case unix.IPPROTO_ICMP:
		rec.Protocol = "icmp"
	default:
		rec.Protocol = fmt.Sprint(payload[9])
	}
	if (rec.Protocol == "tcp" || rec.Protocol == "udp") && len(payload) >= headerLen+4 {
		rec.Port = int(binary.BigEndian.Uint16(payload[headerLen+2:]))
	}
	return verdict, rec, dst, true
}

func trimNUL(b []byte) []byte {
	for i, c := range b {
		if c == 0 {
			return b[:i]
		}
	}
	return b
}

// dropConnections deletes the conntrack entries of the guest's connections
// in ns that keep refuses, by where the guest sent them and who answers, so
// their next packet meets the rules as a new connection.
func (m *Manager) dropConnections(ns string, keep func(dst, answering netip.Addr) bool) error {
	target, err := netns.GetFromName(ns)
	if err != nil {
		return err
	}
	defer target.Close()
	handle, err := netlink.NewHandleAt(target, unix.NETLINK_NETFILTER)
	if err != nil {
		return err
	}
	defer handle.Close()
	_ = handle.SetSocketTimeout(5 * time.Second)
	guest := net.ParseIP(GuestAddr)
	_, err = handle.ConntrackDeleteFilters(netlink.ConntrackTable, unix.AF_INET, refusedFlows{guest: guest, keep: keep})
	return err
}

type refusedFlows struct {
	guest net.IP
	keep  func(dst, answering netip.Addr) bool
}

func (f refusedFlows) MatchConntrackFlow(flow *netlink.ConntrackFlow) bool {
	if !flow.Forward.SrcIP.Equal(f.guest) {
		return false
	}
	// The proxy ends the connections redirected to it itself.
	if flow.Reverse.SrcIP.Equal(net.ParseIP(egressproxy.ListenAddr)) {
		return false
	}
	dst, ok := netip.AddrFromSlice(flow.Forward.DstIP.To4())
	answering, answered := netip.AddrFromSlice(flow.Reverse.SrcIP.To4())
	return ok && answered && !f.keep(dst, answering)
}
