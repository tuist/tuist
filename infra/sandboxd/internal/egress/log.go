package egress

import (
	"net/netip"
	"sync"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// MaxLogRecords bounds the records the node holds between two
// drains, across its sandboxes; more are counted as dropped.
const MaxLogRecords = 20000

// MaxSandboxLogRecords bounds one sandbox's share of them, so a guest that
// looks up endless names loses its own records before its neighbors'.
const MaxSandboxLogRecords = 1000

// MaxSandboxLogSingles is how many records a sandbox gets before its repeats
// are summed, and MaxLogSingles how many the node holds before every
// sandbox's are: the rest of the bounds above is left for destinations not
// yet seen, so a busy guest's repeats don't push them out.
const (
	MaxSandboxLogSingles = MaxSandboxLogRecords / 2
	MaxLogSingles        = MaxLogRecords / 2
)

// lookupWindow joins a resolver's questions for one name, such as its A and
// AAAA lookups, into one record.
const lookupWindow = time.Second

// Log holds restricted guests' lookups and new connections, a record each,
// until Drain takes them. Past MaxSandboxLogSingles or MaxLogSingles it sums
// them by namespace, destination and verdict.
type Log struct {
	mu      sync.Mutex
	records []*protocol.EgressRecord
	// owners is the namespace of each of records.
	owners []string
	// latest is each destination's last record, which repeats are summed into.
	latest  map[logKey]*protocol.EgressRecord
	held    map[string]int
	dropped map[string]int64
	now     func() time.Time
	// Proxy, when set, drains the web proxy's records too, which Drain adds.
	Proxy func() (map[string][]protocol.EgressRecord, map[string]int64)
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
	r.Count, r.FirstSeenMs, r.LastSeenMs = 1, now.UnixMilli(), now.UnixMilli()
	l.mu.Lock()
	defer l.mu.Unlock()
	l.add(ns, r, addr)
}

// Merge adds what another Log drained, under the same bounds.
func (l *Log) Merge(byNS map[string][]protocol.EgressRecord, dropped map[string]int64) {
	l.mu.Lock()
	defer l.mu.Unlock()
	for ns, records := range byNS {
		for _, r := range records {
			addr, _ := netip.ParseAddr(r.Addr)
			l.add(ns, r, addr)
		}
	}
	for ns, n := range dropped {
		l.init()
		l.dropped[ns] += n
	}
}

func (l *Log) init() {
	if l.latest == nil {
		l.latest = map[logKey]*protocol.EgressRecord{}
		l.held = map[string]int{}
		l.dropped = map[string]int64{}
	}
}

func (l *Log) add(ns string, r protocol.EgressRecord, addr netip.Addr) {
	l.init()
	key := logKey{ns: ns, kind: r.Kind, host: r.Host, addr: addr, port: r.Port, protocol: r.Protocol, verdict: r.Verdict}
	if rec, ok := l.latest[key]; ok {
		full := len(l.records) >= MaxLogSingles || l.held[ns] >= MaxSandboxLogSingles
		// Never two records of one destination in the same millisecond, which
		// a reader could not tell apart.
		sameLookup := r.Kind == protocol.EgressDNS && r.FirstSeenMs-rec.FirstSeenMs < lookupWindow.Milliseconds()
		if full || sameLookup || rec.LastSeenMs >= r.FirstSeenMs {
			rec.Count += r.Count
			rec.LastSeenMs = max(rec.LastSeenMs, r.LastSeenMs)
			return
		}
	}
	if len(l.records) >= MaxLogRecords || l.held[ns] >= MaxSandboxLogRecords {
		l.dropped[ns] += r.Count
		return
	}
	l.held[ns]++
	if addr.IsValid() {
		r.Addr = addr.String()
	}
	l.records = append(l.records, &r)
	l.owners = append(l.owners, ns)
	l.latest[key] = &r
}

// Drain returns the records and how many were dropped, both by namespace,
// and starts over.
func (l *Log) Drain() (map[string][]protocol.EgressRecord, map[string]int64) {
	l.mu.Lock()
	records, owners, dropped := l.records, l.owners, l.dropped
	l.records, l.owners, l.latest, l.held, l.dropped = nil, nil, nil, nil, nil
	l.mu.Unlock()
	byNS := map[string][]protocol.EgressRecord{}
	for i, rec := range records {
		byNS[owners[i]] = append(byNS[owners[i]], *rec)
	}
	if l.Proxy != nil {
		proxied, lost := l.Proxy()
		for ns, records := range proxied {
			byNS[ns] = append(byNS[ns], records...)
		}
		for ns, n := range lost {
			if dropped == nil {
				dropped = map[string]int64{}
			}
			dropped[ns] += n
		}
	}
	return byNS, dropped
}
