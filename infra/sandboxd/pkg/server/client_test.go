package server

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/coder/websocket"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

type session struct {
	auth   string
	node   string
	frames chan []byte
	conn   *websocket.Conn
}

// fakeServer accepts node connections and hands each one to the test.
type fakeServer struct {
	sessions chan *session
}

func (f *fakeServer) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != ConnectPath {
		http.NotFound(w, r)
		return
	}
	conn, err := websocket.Accept(w, r, nil)
	if err != nil {
		return
	}
	s := &session{auth: r.Header.Get("Authorization"), node: r.Header.Get("X-Tuist-Node-Name"), frames: make(chan []byte, 64), conn: conn}
	ctx := context.Background()
	go func() {
		for {
			_, data, err := conn.Read(ctx)
			if err != nil {
				close(s.frames)
				return
			}
			s.frames <- data
		}
	}()
	f.sessions <- s
}

func (s *session) next(t *testing.T) any {
	t.Helper()
	select {
	case data, ok := <-s.frames:
		if !ok {
			t.Fatal("connection closed")
		}
		frame, err := protocol.Decode(data)
		if err != nil {
			t.Fatalf("decode %s: %v", data, err)
		}
		return frame
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for frame")
	}
	return nil
}

func (s *session) send(t *testing.T, v any) {
	t.Helper()
	data, _ := json.Marshal(v)
	if err := s.conn.Write(context.Background(), websocket.MessageText, data); err != nil {
		t.Fatal(err)
	}
}

func TestClientSession(t *testing.T) {
	fs := &fakeServer{sessions: make(chan *session, 4)}
	srv := httptest.NewServer(fs)
	defer srv.Close()

	tokenPath := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(tokenPath, []byte("tok-1\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	var handled []string
	var mu sync.Mutex
	handler := func(ctx context.Context, cmd protocol.Command, stream func(protocol.Stream)) protocol.Result {
		mu.Lock()
		handled = append(handled, cmd.Op)
		mu.Unlock()
		switch cmd.Op {
		case "exec":
			stream(protocol.Stream{Stream: "stdout", DataB64: "aGk="})
			return protocol.OKResult(cmd.ID, protocol.ExecResult{ExitCode: 0})
		case "slow":
			time.Sleep(200 * time.Millisecond)
			return protocol.OKResult(cmd.ID, nil)
		default:
			return protocol.ErrorResult(cmd.ID, errUnknown)
		}
	}
	reports := 0
	c := New(Config{
		URL: "http" + strings.TrimPrefix(srv.URL, "http"), NodeName: "node-a", TokenPath: tokenPath,
		Hello: func() protocol.Hello {
			return protocol.Hello{DaemonVersion: "test", FirecrackerVersion: "v1.16.1", Capacity: protocol.Capacity{CPUs: 4}, Templates: []protocol.TemplateInfo{{Name: "default", Tag: "t1", Ready: true, Shapes: []string{}}}}
		},
		Report: func() protocol.Report {
			reports++
			return protocol.Report{Sandboxes: []protocol.SandboxInfo{}, Memory: protocol.MemoryReport{UsedBytes: 1}}
		},
		Handler: handler, ReportInterval: 50 * time.Millisecond, MinBackoff: 10 * time.Millisecond, MaxBackoff: 50 * time.Millisecond,
	})
	c.Emit(protocol.Event{Event: protocol.EventTemplateReady, Name: "default", Tag: "t1", Shape: "2x4096"})

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan struct{})
	go func() {
		c.Run(ctx)
		close(done)
	}()

	s := <-fs.sessions
	if s.auth != "Bearer tok-1" || s.node != "node-a" {
		t.Fatalf("headers auth=%q node=%q", s.auth, s.node)
	}
	hello, ok := s.next(t).(*protocol.Hello)
	if !ok || hello.Node != "node-a" || hello.DaemonVersion != "test" || hello.Capacity.CPUs != 4 || len(hello.Templates) != 1 {
		t.Fatalf("hello %+v", hello)
	}
	// The event queued before the connection is delivered right after hello.
	event, ok := s.next(t).(*protocol.Event)
	if !ok || event.Event != protocol.EventTemplateReady || event.Shape != "2x4096" {
		t.Fatalf("event %+v", event)
	}

	// Commands run concurrently: the slow one is issued first but the exec
	// result arrives first.
	s.send(t, protocol.Command{Type: protocol.FrameCommand, ID: "c1", Op: "slow", Args: json.RawMessage(`{}`)})
	s.send(t, protocol.Command{Type: protocol.FrameCommand, ID: "c2", Op: "exec", Args: json.RawMessage(`{"sandbox_id":"s","cmd":["ls"]}`)})
	var got []string
	seen := map[string]bool{}
	for !(seen["result:c1"] && seen["result:c2"]) {
		switch frame := s.next(t).(type) {
		case *protocol.Stream:
			if frame.ID != "c2" || frame.Stream != "stdout" || frame.DataB64 != "aGk=" {
				t.Fatalf("stream %+v", frame)
			}
			got = append(got, "stream:"+frame.ID)
		case *protocol.Result:
			got = append(got, "result:"+frame.ID)
			seen["result:"+frame.ID] = true
		case *protocol.Report:
			if frame.Memory.UsedBytes != 1 {
				t.Fatalf("report %+v", frame)
			}
			got = append(got, "report")
		default:
			t.Fatalf("unexpected frame %T", frame)
		}
	}
	joined := strings.Join(got, ",")
	if !strings.Contains(joined, "stream:c2,result:c2") || !strings.Contains(joined, "result:c1") || strings.Index(joined, "result:c2") > strings.Index(joined, "result:c1") {
		t.Fatalf("frames %v", got)
	}
	if !strings.Contains(joined, "report") {
		// Reports fire every 50ms; the slow command took 200ms, so at
		// least one must have been interleaved.
		t.Fatalf("expected a report among %v", got)
	}
	s.send(t, protocol.Command{Type: protocol.FrameCommand, ID: "c3", Op: "bogus"})
	for {
		frame := s.next(t)
		if res, ok := frame.(*protocol.Result); ok {
			if res.ID != "c3" || res.OK || res.Error == "" {
				t.Fatalf("bogus result %+v", res)
			}
			break
		}
	}
	// Frames that are not commands are ignored, not fatal.
	s.send(t, protocol.Event{Type: protocol.FrameEvent, Event: "noise"})
	s.send(t, map[string]string{"type": "garbage"})

	// Drop the connection: the client reconnects with a re-read token.
	if err := os.WriteFile(tokenPath, []byte("tok-2"), 0o600); err != nil {
		t.Fatal(err)
	}
	s.conn.Close(websocket.StatusGoingAway, "bye")
	s2 := <-fs.sessions
	if s2.auth != "Bearer tok-2" {
		t.Fatalf("token not re-read on reconnect: %q", s2.auth)
	}
	if _, ok := s2.next(t).(*protocol.Hello); !ok {
		t.Fatal("expected hello on reconnect")
	}
	if !c.Connected() {
		t.Fatal("client should report connected")
	}
	cancel()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("Run did not return after cancel")
	}
	mu.Lock()
	defer mu.Unlock()
	// slow and exec run on their own goroutines, so either may start first;
	// bogus is only sent once both have answered.
	if len(handled) != 3 || handled[2] != "bogus" || !slices.Contains(handled[:2], "slow") || !slices.Contains(handled[:2], "exec") {
		t.Fatalf("handled %v", handled)
	}
}

func TestClientRetriesWhenServerIsDown(t *testing.T) {
	tokenPath := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(tokenPath, []byte("tok"), 0o600); err != nil {
		t.Fatal(err)
	}
	fs := &fakeServer{sessions: make(chan *session, 1)}
	srv := httptest.NewUnstartedServer(fs)
	c := New(Config{URL: "http://127.0.0.1:1", NodeName: "n", TokenPath: tokenPath, Hello: func() protocol.Hello { return protocol.Hello{} },
		Handler: func(ctx context.Context, cmd protocol.Command, stream func(protocol.Stream)) protocol.Result {
			return protocol.OKResult(cmd.ID, nil)
		},
		MinBackoff: 5 * time.Millisecond, MaxBackoff: 20 * time.Millisecond})
	ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
	defer cancel()
	start := time.Now()
	c.Run(ctx)
	if time.Since(start) < 250*time.Millisecond {
		t.Fatal("Run returned before the context ended")
	}
	if c.Connected() {
		t.Fatal("should not be connected")
	}
	srv.Close()
}

func TestEmitDropsOldestWhenFull(t *testing.T) {
	c := New(Config{})
	for i := 0; i < eventQueueSize+5; i++ {
		c.Emit(protocol.Event{Event: "e", SandboxID: string(rune('a' + i%26))})
	}
	if len(c.events) != eventQueueSize {
		t.Fatalf("queue length %d", len(c.events))
	}
	first := <-c.events
	if first.Type != protocol.FrameEvent {
		t.Fatalf("event type not defaulted: %+v", first)
	}
}

var errUnknown = errorString("unknown op")

type errorString string

func (e errorString) Error() string { return string(e) }

func TestAStoppingClientSendsItsLastEgressLog(t *testing.T) {
	fs := &fakeServer{sessions: make(chan *session, 1)}
	srv := httptest.NewServer(fs)
	defer srv.Close()
	tokenPath := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(tokenPath, []byte("tok"), 0o600); err != nil {
		t.Fatal(err)
	}
	var drained atomic.Bool
	c := New(Config{
		URL: srv.URL, NodeName: "node-a", TokenPath: tokenPath, Hello: func() protocol.Hello { return protocol.Hello{} },
		EgressLog: func() *protocol.EgressLog {
			if drained.Swap(true) {
				return nil
			}
			return &protocol.EgressLog{Type: protocol.FrameEgressLog, Dropped: 7}
		},
	})
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan struct{})
	go func() {
		defer close(done)
		c.Run(ctx)
	}()
	// Sessions the server handed over leave it to the last one.
	var s *session
	for i := range 4 {
		if i > 0 {
			s.send(t, protocol.Reconnect{Type: protocol.FrameReconnect})
		}
		s = <-fs.sessions
		if _, ok := s.next(t).(*protocol.Hello); !ok {
			t.Fatal("expected hello")
		}
	}
	// The client notes the connection right after its hello.
	time.Sleep(20 * time.Millisecond)
	for !c.Connected() {
		time.Sleep(time.Millisecond)
	}
	cancel()
	if log, ok := s.next(t).(*protocol.EgressLog); !ok || log.Dropped != 7 {
		t.Errorf("the last frame is %+v", log)
	}
	<-done
}

func TestReportNowSendsAReportAheadOfTheInterval(t *testing.T) {
	fs := &fakeServer{sessions: make(chan *session, 2)}
	srv := httptest.NewServer(fs)
	defer srv.Close()
	tokenPath := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(tokenPath, []byte("tok"), 0o600); err != nil {
		t.Fatal(err)
	}
	var limit atomicLimit
	limit.set(8 << 30)
	c := New(Config{
		URL: "http" + strings.TrimPrefix(srv.URL, "http"), NodeName: "node-a", TokenPath: tokenPath,
		Hello: func() protocol.Hello { return protocol.Hello{Capacity: protocol.Capacity{MemoryBytes: limit.get()}} },
		Report: func() protocol.Report {
			return protocol.Report{Capacity: protocol.Capacity{MemoryBytes: limit.get()}, Sandboxes: []protocol.SandboxInfo{}}
		},
		Handler: func(context.Context, protocol.Command, func(protocol.Stream)) protocol.Result {
			return protocol.Result{}
		},
		ReportInterval: time.Hour, MinBackoff: 10 * time.Millisecond, MaxBackoff: 50 * time.Millisecond,
	})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go c.Run(ctx)

	s := <-fs.sessions
	if _, ok := s.next(t).(*protocol.Hello); !ok {
		t.Fatal("expected hello")
	}
	limit.set(12 << 30)
	c.ReportNow()
	report, ok := s.next(t).(*protocol.Report)
	if !ok || report.Capacity.MemoryBytes != 12<<30 {
		t.Fatalf("report %+v, want the new 12 GiB limit long before the hourly interval", report)
	}
}

type atomicLimit struct {
	mu    sync.Mutex
	value uint64
}

func (a *atomicLimit) set(v uint64) { a.mu.Lock(); a.value = v; a.mu.Unlock() }

func (a *atomicLimit) get() uint64 { a.mu.Lock(); defer a.mu.Unlock(); return a.value }

// A server that is shutting down asks the node to reconnect: the command it
// carried keeps running and answers on the new connection, while a dropped
// connection still cancels its commands.
func TestClientHandsOverCommandsToANewConnection(t *testing.T) {
	fs := &fakeServer{sessions: make(chan *session, 4)}
	srv := httptest.NewServer(fs)
	defer srv.Close()
	tokenPath := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(tokenPath, []byte("tok"), 0o600); err != nil {
		t.Fatal(err)
	}
	release := make(chan struct{})
	// a-c2 finishes while the new connection's hello is being measured.
	measuring := make(chan struct{})
	hellos := 0
	cancelled := make(chan string, 2)
	c := New(Config{
		URL: srv.URL, NodeName: "node-a", TokenPath: tokenPath,
		Hello: func() protocol.Hello {
			if hellos++; hellos == 2 {
				close(measuring)
				time.Sleep(100 * time.Millisecond)
			}
			return protocol.Hello{}
		},
		Handler: func(ctx context.Context, cmd protocol.Command, _ func(protocol.Stream)) protocol.Result {
			wait := release
			if cmd.ID == "a-c2" {
				wait = measuring
			}
			select {
			case <-wait:
				return protocol.OKResult(cmd.ID, nil)
			case <-ctx.Done():
				cancelled <- cmd.ID
				return protocol.ErrorResult(cmd.ID, ctx.Err())
			}
		},
		ReportInterval: time.Hour, MinBackoff: 10 * time.Millisecond, MaxBackoff: 50 * time.Millisecond,
	})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go c.Run(ctx)

	s1 := <-fs.sessions
	if hello, ok := s1.next(t).(*protocol.Hello); !ok || !hello.Handover {
		t.Fatalf("hello %+v does not offer handover", hello)
	}
	s1.send(t, protocol.Command{Type: protocol.FrameCommand, ID: "a-c1", Op: "archive", Args: json.RawMessage(`{}`)})
	s1.send(t, protocol.Command{Type: protocol.FrameCommand, ID: "a-c2", Op: "pause", Args: json.RawMessage(`{}`)})
	s1.send(t, protocol.Reconnect{Type: protocol.FrameReconnect})

	s2 := <-fs.sessions
	// The new socket learns from the hello that the node hands over; a
	// result ahead of it would be dropped as an unknown command.
	if frame, ok := s2.next(t).(*protocol.Hello); !ok {
		t.Fatalf("first frame on the new connection %+v, want hello", frame)
	}
	if result, ok := s1.next(t).(*protocol.Result); !ok || result.ID != "a-c2" {
		t.Fatalf("result on the old connection %+v, want a-c2", result)
	}
	// The old connection stays open until the server closes it.
	select {
	case _, ok := <-s1.frames:
		if !ok {
			t.Fatal("the handed-over connection closed before the server closed it")
		}
	case <-time.After(100 * time.Millisecond):
	}
	close(release)
	result, ok := s2.next(t).(*protocol.Result)
	if !ok || result.ID != "a-c1" || !result.OK {
		t.Fatalf("result on the new connection %+v", result)
	}
	select {
	case id := <-cancelled:
		t.Fatalf("handover cancelled %s", id)
	default:
	}
	s1.conn.Close(websocket.StatusNormalClosure, "handed over")

	release = make(chan struct{})
	s2.send(t, protocol.Command{Type: protocol.FrameCommand, ID: "b-c1", Op: "archive", Args: json.RawMessage(`{}`)})
	time.Sleep(50 * time.Millisecond)
	s2.conn.Close(websocket.StatusGoingAway, "bye")
	select {
	case id := <-cancelled:
		if id != "b-c1" {
			t.Fatalf("cancelled %s", id)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("a dropped connection did not cancel its command")
	}
}
