package egress

import (
	"net/netip"
	"sync"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// MaxLogRecords bounds the distinct records the node holds between two
// drains, across its sandboxes; more are counted as dropped.
const MaxLogRecords = 20000

// Log sums restricted guests' lookups and new connections by namespace,
// destination and verdict until Drain takes them.
type Log struct {
	mu      sync.Mutex
	records map[logKey]*protocol.EgressRecord
	dropped int64
	now     func() time.Time
}

type logKey struct {
	ns       string
	kind     string
	host     string
	addr     netip.Addr
	port     int
	protocol string
	verdict  string
}

// Record counts one lookup (Kind dns, with Host) or new connection (Kind
// connection, with Addr, Port and Protocol) of the guest in ns. A nil Log
// records nothing.
func (l *Log) Record(ns string, r protocol.EgressRecord, addr netip.Addr) {
	if l == nil {
		return
	}
	now := time.Now()
	if l.now != nil {
		now = l.now()
	}
	key := logKey{ns: ns, kind: r.Kind, host: r.Host, addr: addr, port: r.Port, protocol: r.Protocol, verdict: r.Verdict}
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.records == nil {
		l.records = map[logKey]*protocol.EgressRecord{}
	}
	if rec, ok := l.records[key]; ok {
		rec.Count++
		rec.LastSeenMs = now.UnixMilli()
		return
	}
	if len(l.records) >= MaxLogRecords {
		l.dropped++
		return
	}
	r.Count = 1
	r.FirstSeenMs = now.UnixMilli()
	r.LastSeenMs = r.FirstSeenMs
	if addr.IsValid() {
		r.Addr = addr.String()
	}
	l.records[key] = &r
}

// Drain returns the records by namespace and how many were dropped, and
// starts over.
func (l *Log) Drain() (map[string][]protocol.EgressRecord, int64) {
	l.mu.Lock()
	records, dropped := l.records, l.dropped
	l.records, l.dropped = nil, 0
	l.mu.Unlock()
	byNS := map[string][]protocol.EgressRecord{}
	for key, rec := range records {
		byNS[key.ns] = append(byNS[key.ns], *rec)
	}
	return byNS, dropped
}
