package macosandbox

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"io"
	"net"
	"sync"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

func pattern(n int, seed byte) []byte {
	b := make([]byte, n)
	for i := range b {
		b[i] = byte(i*7) + seed
	}
	return b
}

// sessionClient is the client side of a resumable forward, as the CLI runs
// it.
type sessionClient struct {
	t        *testing.T
	relay    string
	send     []byte
	mu       sync.Mutex
	received []byte
	fin      bool
}

// attach carries the session over one relay connection. It drops the
// connection, as a web server deploy would, once dropAfter guest bytes
// arrived (0 never) and returns whether the session finished.
func (c *sessionClient) attach(ticket string, dropAfter int) bool {
	conn, err := net.Dial("tcp", c.relay)
	if err != nil {
		c.t.Fatal(err)
	}
	defer conn.Close()
	w := bufio.NewWriter(conn)
	_, _ = w.WriteString(portTicketPrefix + ticket + "\n")
	c.mu.Lock()
	_ = writeCount(w, recordResume, uint64(len(c.received)))
	c.mu.Unlock()
	if err = w.Flush(); err != nil {
		c.t.Fatal(err)
	}
	r := bufio.NewReader(conn)
	kind, payload, err := readRecord(r)
	if err != nil || kind != recordResume {
		return false
	}
	sendAt := int(binary.BigEndian.Uint64(payload))
	var wmu sync.Mutex
	go func() {
		// The client's bytes, in small records so a drop lands mid-stream.
		for sendAt < len(c.send) {
			end := min(len(c.send), sendAt+16<<10)
			wmu.Lock()
			err := writeRecord(w, recordData, c.send[sendAt:end])
			if err == nil {
				err = w.Flush()
			}
			wmu.Unlock()
			if err != nil {
				return
			}
			sendAt = end
			time.Sleep(time.Millisecond)
		}
	}()
	for {
		kind, payload, err := readRecord(r)
		if err != nil {
			return false
		}
		c.mu.Lock()
		switch kind {
		case recordData:
			c.received = append(c.received, payload...)
		case recordFin:
			c.fin = true
		}
		n := len(c.received)
		fin := c.fin
		c.mu.Unlock()
		// Before a drop, the last acknowledgements are lost with the
		// connection: the host must not send those bytes again.
		if dropAfter == 0 || n < dropAfter/2 {
			wmu.Lock()
			_ = writeCount(w, recordAck, uint64(n))
			_ = w.Flush()
			wmu.Unlock()
		}
		if fin {
			return true
		}
		if dropAfter > 0 && n >= dropAfter {
			return false
		}
	}
}

func TestSessionResumesAfterTheRelayConnectionDrops(t *testing.T) {
	m, _, _, a := harness(t)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	fromGuest := pattern(3<<20, 1)
	fromClient := pattern(2<<20, 2)
	guest, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer guest.Close()
	gotByGuest := make(chan []byte, 1)
	go func() {
		conn, err := guest.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		go func() { _, _ = conn.Write(fromGuest) }()
		got := make([]byte, len(fromClient))
		_, _ = io.ReadFull(conn, got)
		gotByGuest <- got
		// The guest server waits for its last bytes to go before closing.
		time.Sleep(200 * time.Millisecond)
	}()
	relay, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	m.PortRelay = relay.Addr().String()
	go ServePorts(ctx, relay, func() *Manager { return m })
	port := guest.Addr().(*net.TCPAddr).Port
	open := func(ticket, session string) protocol.OpenPortResult {
		sum := sha256.Sum256([]byte(ticket))
		res, err := m.OpenPort(ctx, protocol.OpenPortArgs{SandboxID: a.SandboxID, Port: port, TicketSHA256: hex.EncodeToString(sum[:]), ExpiresAtMs: time.Now().Add(time.Minute).UnixMilli(), Session: session})
		if err != nil {
			t.Fatal(err)
		}
		return res
	}

	session := open("first", "new").Session
	if len(session) != 32 {
		t.Fatalf("session=%q", session)
	}
	client := &sessionClient{t: t, relay: relay.Addr().String(), send: fromClient}
	if client.attach("first", 1<<20) {
		t.Fatal("finished before the drop")
	}
	// Another sandbox or port cannot take the session over.
	sum := sha256.Sum256([]byte("other"))
	if _, err = m.OpenPort(ctx, protocol.OpenPortArgs{SandboxID: a.SandboxID, Port: port + 1, TicketSHA256: hex.EncodeToString(sum[:]), ExpiresAtMs: time.Now().Add(time.Minute).UnixMilli(), Session: session}); err == nil {
		t.Fatal("resumed the session on another port")
	}
	if open("second", session).Session != session {
		t.Fatal("resume answered another session")
	}
	if !client.attach("second", 0) {
		t.Fatal("the resumed session did not finish")
	}
	if !bytes.Equal(client.received, fromGuest) {
		t.Fatalf("client received %d bytes, want the guest's %d in order", len(client.received), len(fromGuest))
	}
	select {
	case got := <-gotByGuest:
		if !bytes.Equal(got, fromClient) {
			t.Fatal("the guest received the client's bytes out of order or twice")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the guest did not receive the client's bytes")
	}
	// The finished session holds no guest work and cannot be resumed.
	deadline := time.Now().Add(5 * time.Second)
	for {
		if _, ok := m.session(session, a.SandboxID, port); !ok {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("the finished session stayed")
		}
		time.Sleep(10 * time.Millisecond)
	}
	sum = sha256.Sum256([]byte("third"))
	if _, err = m.OpenPort(ctx, protocol.OpenPortArgs{SandboxID: a.SandboxID, Port: port, TicketSHA256: hex.EncodeToString(sum[:]), ExpiresAtMs: time.Now().Add(time.Minute).UnixMilli(), Session: session}); err == nil {
		t.Fatal("resumed a finished session")
	}
}
