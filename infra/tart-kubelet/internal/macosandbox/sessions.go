package macosandbox

import (
	"bufio"
	"context"
	"crypto/rand"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"io"
	"net"
	"sync"
	"time"
)

// Resumable forwards: a connection admitted with session "new" outlives its
// relay connection, so a web server deploy or a proxy dropping the
// client's WebSocket loses nothing. The client presents a ticket for the
// same session on a new relay connection within sessionResumeWindow, and
// both sides send again whatever the other did not receive.
//
// A session's relay connection carries records instead of raw bytes, in
// both directions: one type byte, a big-endian uint32 payload length, then
// the payload.
//
//   - 'R' (8-byte count) comes first on every relay connection, from each
//     side: the stream bytes it received so far in this session. The other
//     side sends again from there.
//   - 'D' carries stream bytes, at most maxSessionRecord of them.
//   - 'A' (8-byte count) acknowledges the stream bytes received so far,
//     which the other side then forgets. Each side acknowledges every 'D'.
//   - 'F' ends the sender's stream after its last 'D'. As with a raw
//     forward, the client's 'F' half-closes the guest connection, whose
//     bytes still go to the client; the host sends 'F' after the guest's
//     last byte and ends the session once the client acknowledged them all.
//
// Each side keeps at most sessionBuffer unacknowledged bytes, and stops
// reading its own end of the connection while it holds that many.
const (
	sessionResumeWindow = time.Minute
	sessionBuffer       = 4 << 20
	maxSessionRecord    = 64 << 10
)

const (
	recordResume = 'R'
	recordData   = 'D'
	recordAck    = 'A'
	recordFin    = 'F'
)

var errSessionProtocol = errors.New("invalid session record")

type portSession struct {
	id      string
	sandbox string
	port    int
	guest   io.ReadWriteCloser
	end     func()

	mu      sync.Mutex
	changed chan struct{} // closed and replaced on every change
	// out holds the guest's bytes from offset outBase that the client has
	// not acknowledged.
	out      []byte
	outBase  uint64
	guestEOF bool
	// finSent is set once an 'F' followed the guest's last byte.
	finSent bool
	// received counts the client's bytes written to the guest.
	received uint64
	// clientEOF is set once the client's 'F' half-closed the guest
	// connection; a resumed client sends it again.
	clientEOF  bool
	clientFin  bool
	attachment int
	conn       net.Conn
	detachedAt time.Time
	ended      bool

	// guestWrite serializes writes to the guest with attaching, so a
	// replaced relay connection cannot write after its successor read
	// received.
	guestWrite sync.Mutex
}

func newSessionID() (string, error) {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	return hex.EncodeToString(b[:]), nil
}

// startSession runs a session over guest until it ends, which calls end.
func (m *Manager) startSession(ctx context.Context, cancel context.CancelFunc, t portTicket, guest io.ReadWriteCloser, done func()) *portSession {
	s := &portSession{id: t.session, sandbox: t.sandbox, port: t.port, guest: guest, changed: make(chan struct{}), detachedAt: time.Now()}
	s.end = func() {
		cancel()
		_ = guest.Close()
		done()
		m.portsMu.Lock()
		delete(m.sessions, s.id)
		m.portsMu.Unlock()
	}
	m.portsMu.Lock()
	if m.sessions == nil {
		m.sessions = map[string]*portSession{}
	}
	m.sessions[s.id] = s
	m.portsMu.Unlock()
	go s.readGuest()
	go s.run(ctx)
	return s
}

func (m *Manager) session(id, sandbox string, port int) (*portSession, bool) {
	m.portsMu.Lock()
	defer m.portsMu.Unlock()
	s, ok := m.sessions[id]
	return s, ok && s.sandbox == sandbox && s.port == port
}

// notify wakes every waiter; the caller holds mu.
func (s *portSession) notify() {
	close(s.changed)
	s.changed = make(chan struct{})
}

func (s *portSession) readGuest() {
	buf := make([]byte, maxSessionRecord)
	for {
		s.mu.Lock()
		for len(s.out) >= sessionBuffer && !s.ended {
			ch := s.changed
			s.mu.Unlock()
			<-ch
			s.mu.Lock()
		}
		ended := s.ended
		s.mu.Unlock()
		if ended {
			return
		}
		n, err := s.guest.Read(buf)
		s.mu.Lock()
		s.out = append(s.out, buf[:n]...)
		if err != nil {
			s.guestEOF = true
		}
		s.notify()
		s.mu.Unlock()
		if err != nil {
			return
		}
	}
}

// run ends the session when the client ended its stream, the client
// acknowledged all of the guest's, no relay connection resumed it within
// sessionResumeWindow, or ctx ended.
func (s *portSession) run(ctx context.Context) {
	for {
		s.mu.Lock()
		finished := s.clientFin || (s.finSent && len(s.out) == 0)
		wait := time.Duration(-1)
		if s.conn == nil {
			wait = sessionResumeWindow - time.Since(s.detachedAt)
			finished = finished || wait <= 0
		}
		ch := s.changed
		if finished {
			s.ended = true
			if s.conn != nil {
				_ = s.conn.Close()
			}
			s.notify()
		}
		s.mu.Unlock()
		if finished {
			s.end()
			return
		}
		timer := time.NewTimer(sessionResumeWindow)
		if wait > 0 {
			timer.Reset(wait)
		}
		select {
		case <-ch:
		case <-timer.C:
		case <-ctx.Done():
			s.finishClient()
		}
		timer.Stop()
	}
}

// attach carries the session over conn, replacing an earlier relay
// connection, until conn fails or the session ends.
func (s *portSession) attach(conn net.Conn, r *bufio.Reader) {
	s.mu.Lock()
	if s.ended {
		s.mu.Unlock()
		return
	}
	if s.conn != nil {
		_ = s.conn.Close()
	}
	s.attachment++
	gen := s.attachment
	s.conn = conn
	s.notify()
	s.mu.Unlock()

	// The replaced connection finishes the guest write it is in before
	// received is read.
	s.guestWrite.Lock()
	s.mu.Lock()
	received := s.received
	s.mu.Unlock()
	s.guestWrite.Unlock()

	errs := make(chan error, 2)
	resumeAt := make(chan uint64, 1)
	go func() { errs <- s.readClient(r, gen, resumeAt) }()
	go func() { errs <- s.writeClient(conn, gen, received, resumeAt) }()
	<-errs
	_ = conn.Close()
	s.mu.Lock()
	if s.attachment == gen {
		s.conn = nil
		s.detachedAt = time.Now()
	}
	s.notify()
	s.mu.Unlock()
	<-errs
}

func (s *portSession) current(gen int) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.attachment == gen && !s.ended
}

func (s *portSession) readClient(r *bufio.Reader, gen int, resumeAt chan<- uint64) error {
	kind, payload, err := readRecord(r)
	if err != nil {
		return err
	}
	if kind != recordResume || len(payload) != 8 {
		return errSessionProtocol
	}
	at := binary.BigEndian.Uint64(payload)
	s.mu.Lock()
	if at < s.outBase || at > s.outBase+uint64(len(s.out)) {
		s.mu.Unlock()
		return errSessionProtocol
	}
	s.out = s.out[at-s.outBase:]
	s.outBase = at
	s.notify()
	s.mu.Unlock()
	resumeAt <- at
	for {
		kind, payload, err := readRecord(r)
		if err != nil {
			return err
		}
		switch kind {
		case recordData:
			s.guestWrite.Lock()
			if !s.current(gen) {
				s.guestWrite.Unlock()
				return errors.New("replaced")
			}
			_, err = s.guest.Write(payload)
			s.mu.Lock()
			s.received += uint64(len(payload))
			s.notify()
			s.mu.Unlock()
			s.guestWrite.Unlock()
			if err != nil {
				// The guest connection is gone: the session ends as if the
				// client ended it, and the client learns from the close.
				s.finishClient()
				return err
			}
		case recordAck:
			if len(payload) != 8 {
				return errSessionProtocol
			}
			acked := binary.BigEndian.Uint64(payload)
			s.mu.Lock()
			if acked > s.outBase && acked <= s.outBase+uint64(len(s.out)) {
				s.out = s.out[acked-s.outBase:]
				s.outBase = acked
				s.notify()
			}
			s.mu.Unlock()
		case recordFin:
			s.guestWrite.Lock()
			s.mu.Lock()
			first := !s.clientEOF
			s.clientEOF = true
			s.mu.Unlock()
			err = nil
			if first {
				if cw, ok := s.guest.(closeWriter); ok {
					err = cw.CloseWrite()
				} else {
					err = errors.New("the guest connection cannot half-close")
				}
			}
			s.guestWrite.Unlock()
			if err != nil {
				s.finishClient()
				return nil
			}
		default:
			return errSessionProtocol
		}
	}
}

func (s *portSession) finishClient() {
	s.mu.Lock()
	s.clientFin = true
	s.notify()
	s.mu.Unlock()
}

func (s *portSession) writeClient(conn net.Conn, gen int, received uint64, resumeAt <-chan uint64) error {
	w := bufio.NewWriter(conn)
	if err := writeCount(w, recordResume, received); err != nil {
		return err
	}
	if err := w.Flush(); err != nil {
		return err
	}
	var sendAt uint64
	select {
	case sendAt = <-resumeAt:
	case <-s.waitDetached(gen):
		return errors.New("detached")
	}
	acked := received
	finSent := false
	for {
		s.mu.Lock()
		for s.attachment == gen && !s.ended && s.received == acked && sendAt == s.outBase+uint64(len(s.out)) && (!s.guestEOF || finSent) {
			ch := s.changed
			s.mu.Unlock()
			<-ch
			s.mu.Lock()
		}
		if s.attachment != gen || s.ended {
			s.mu.Unlock()
			return errors.New("detached")
		}
		if sendAt < s.outBase {
			sendAt = s.outBase
		}
		var data []byte
		if start := int(sendAt - s.outBase); start < len(s.out) {
			data = append([]byte(nil), s.out[start:min(len(s.out), start+maxSessionRecord)]...)
		}
		ack := s.received
		fin := s.guestEOF && !finSent && sendAt+uint64(len(data)) == s.outBase+uint64(len(s.out))
		s.mu.Unlock()
		if ack != acked {
			if err := writeCount(w, recordAck, ack); err != nil {
				return err
			}
			acked = ack
		}
		if len(data) > 0 {
			if err := writeRecord(w, recordData, data); err != nil {
				return err
			}
			sendAt += uint64(len(data))
		}
		if fin {
			if err := writeRecord(w, recordFin, nil); err != nil {
				return err
			}
			finSent = true
		}
		if err := w.Flush(); err != nil {
			return err
		}
		if fin {
			s.mu.Lock()
			s.finSent = true
			s.notify()
			s.mu.Unlock()
		}
	}
}

// waitDetached is closed once attachment gen is no longer current.
func (s *portSession) waitDetached(gen int) <-chan struct{} {
	gone := make(chan struct{})
	go func() {
		defer close(gone)
		s.mu.Lock()
		defer s.mu.Unlock()
		for s.attachment == gen && !s.ended && s.conn != nil {
			ch := s.changed
			s.mu.Unlock()
			<-ch
			s.mu.Lock()
		}
	}()
	return gone
}

func readRecord(r *bufio.Reader) (byte, []byte, error) {
	var header [5]byte
	if _, err := io.ReadFull(r, header[:]); err != nil {
		return 0, nil, err
	}
	n := binary.BigEndian.Uint32(header[1:])
	if n > maxSessionRecord {
		return 0, nil, errSessionProtocol
	}
	payload := make([]byte, n)
	if _, err := io.ReadFull(r, payload); err != nil {
		return 0, nil, err
	}
	return header[0], payload, nil
}

func writeRecord(w *bufio.Writer, kind byte, payload []byte) error {
	var header [5]byte
	header[0] = kind
	binary.BigEndian.PutUint32(header[1:], uint32(len(payload)))
	if _, err := w.Write(header[:]); err != nil {
		return err
	}
	_, err := w.Write(payload)
	return err
}

func writeCount(w *bufio.Writer, kind byte, n uint64) error {
	var b [8]byte
	binary.BigEndian.PutUint64(b[:], n)
	return writeRecord(w, kind, b[:])
}
