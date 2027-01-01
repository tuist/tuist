// Package server is the node's WebSocket client to the Tuist server: one
// long-lived connection carrying commands in and results, streams, events
// and reports out. See infra/sandboxd/AGENTS.md "Node to server".
package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/coder/websocket"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

const (
	ConnectPath           = "/api/internal/sandboxes/nodes/connect"
	DefaultReportInterval = 30 * time.Second
	// DefaultEgressLogInterval is how often restricted guests' traffic
	// reaches the server.
	DefaultEgressLogInterval = 15 * time.Second
	DefaultMinBackoff        = time.Second
	DefaultMaxBackoff        = 30 * time.Second
	writeTimeout             = 15 * time.Second
	readLimit                = 8 << 20
	eventQueueSize           = 1024
	// A handed-over connection stays open until the server has moved its
	// commands to the new one and closes it; this bounds a server that
	// never does.
	handoverLinger = 2 * time.Minute
	// How long a handed-over command's result waits for a connection, such
	// as while the new one is being dialed.
	resultWait = 2 * time.Minute
)

// errHandover ends a session the server asked to replace (FrameReconnect).
var errHandover = errors.New("server asked for a new connection")

var errNotConnected = errors.New("not connected")

// Handler runs one command and returns its result; stream carries exec
// output frames.
type Handler func(ctx context.Context, cmd protocol.Command, stream func(protocol.Stream)) protocol.Result

type Config struct {
	URL       string
	NodeName  string
	TokenPath string
	// Token mints a fresh host-only credential for each connection. When set,
	// TokenPath is ignored; credentials never enter the guest or a disk journal.
	Token  func(context.Context) (string, error)
	Hello  func() protocol.Hello
	Report func() protocol.Report
	// EgressLog drains restricted guests' traffic every EgressLogInterval;
	// nil sends none. A frame that fails to send is lost: the log is best
	// effort.
	EgressLog func() *protocol.EgressLog
	Handler   Handler
	Log       *slog.Logger

	ReportInterval    time.Duration
	EgressLogInterval time.Duration
	MinBackoff        time.Duration
	MaxBackoff        time.Duration
	// HTTPClient overrides the dialer's client (tests).
	HTTPClient *http.Client
}

type Client struct {
	cfg       Config
	events    chan protocol.Event
	reportNow chan struct{}

	mu        sync.Mutex
	conn      *websocket.Conn
	connected bool
	// running counts commands being handled; idle is closed while none are.
	running int
	idle    chan struct{}
}

func New(cfg Config) *Client {
	if cfg.ReportInterval == 0 {
		cfg.ReportInterval = DefaultReportInterval
	}
	if cfg.EgressLogInterval == 0 {
		cfg.EgressLogInterval = DefaultEgressLogInterval
	}
	if cfg.MinBackoff == 0 {
		cfg.MinBackoff = DefaultMinBackoff
	}
	if cfg.MaxBackoff == 0 {
		cfg.MaxBackoff = DefaultMaxBackoff
	}
	if cfg.Log == nil {
		cfg.Log = slog.Default()
	}
	idle := make(chan struct{})
	close(idle)
	return &Client{cfg: cfg, events: make(chan protocol.Event, eventQueueSize), reportNow: make(chan struct{}, 1), idle: idle}
}

// WaitIdle returns once no command is being handled, or with ctx's error.
// A connection being replaced waits for it so its commands' results reach
// the server before it closes.
func (c *Client) WaitIdle(ctx context.Context) error {
	c.mu.Lock()
	idle := c.idle
	c.mu.Unlock()
	select {
	case <-idle:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (c *Client) started() {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.running == 0 {
		c.idle = make(chan struct{})
	}
	c.running++
}

func (c *Client) finished() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.running--
	if c.running == 0 {
		close(c.idle)
	}
}

// Emit queues an event for the server. Events survive a reconnect; when
// the queue is full the oldest is dropped.
func (c *Client) Emit(event protocol.Event) {
	if event.Type == "" {
		event.Type = protocol.FrameEvent
	}
	for {
		select {
		case c.events <- event:
			return
		default:
		}
		select {
		case dropped := <-c.events:
			c.cfg.Log.Warn("event queue full, dropping oldest", "event", dropped.Event, "sandbox", dropped.SandboxID)
		default:
		}
	}
}

// ReportNow sends a report ahead of the interval, coalescing with one
// already pending. A report missed while disconnected is replaced by the
// next session's hello.
func (c *Client) ReportNow() {
	select {
	case c.reportNow <- struct{}{}:
	default:
	}
}

func (c *Client) Connected() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.connected
}

// Run keeps a session open until ctx ends, reconnecting with exponential
// backoff.
func (c *Client) Run(ctx context.Context) {
	backoff := c.cfg.MinBackoff
	for ctx.Err() == nil {
		started := time.Now()
		err := c.session(ctx)
		if ctx.Err() != nil {
			return
		}
		if errors.Is(err, errHandover) {
			c.cfg.Log.Info("server asked for a new connection, handing over")
			backoff = c.cfg.MinBackoff
			continue
		}
		if time.Since(started) > time.Minute {
			backoff = c.cfg.MinBackoff
		}
		c.cfg.Log.Warn("server connection ended", "error", err, "retry_in", backoff)
		select {
		case <-ctx.Done():
			return
		case <-time.After(backoff):
		}
		backoff *= 2
		if backoff > c.cfg.MaxBackoff {
			backoff = c.cfg.MaxBackoff
		}
	}
}

func (c *Client) url() string {
	base := strings.TrimRight(c.cfg.URL, "/")
	if strings.HasSuffix(base, ConnectPath) {
		return base
	}
	return base + ConnectPath
}

func (c *Client) token() (string, error) {
	data, err := os.ReadFile(c.cfg.TokenPath)
	if err != nil {
		return "", fmt.Errorf("reading token: %w", err)
	}
	return strings.TrimSpace(string(data)), nil
}

// lastLogTimeout bounds the last egress log, which a stopping daemon's pauses
// wait for.
const lastLogTimeout = 3 * time.Second

func (c *Client) session(parent context.Context) error {
	// ctx ends the session's loops. Its commands run under cmdCtx, which
	// ends with the session unless the server handed the session over: then
	// they keep running and answer on the next connection.
	ctx, cancel := context.WithCancel(context.WithoutCancel(parent))
	// A daemon that stops first sends what it logged since the last time.
	// Its commands end after that: a write cut short closes the connection.
	cmdCtx, cmdCancel := context.WithCancel(context.WithoutCancel(parent))
	stop := context.AfterFunc(parent, func() {
		logCtx, logCancel := context.WithTimeout(ctx, lastLogTimeout)
		defer logCancel()
		_ = c.sendEgressLog(logCtx)
		cancel()
		cmdCancel()
	})
	handedOver := false
	defer func() {
		if !handedOver {
			stop()
			cancel()
			cmdCancel()
		}
	}()

	var token string
	var err error
	if c.cfg.Token != nil {
		token, err = c.cfg.Token(ctx)
	} else {
		token, err = c.token()
	}
	if err != nil {
		return err
	}
	headers := http.Header{}
	headers.Set("Authorization", "Bearer "+token)
	headers.Set("X-Tuist-Node-Name", c.cfg.NodeName)
	dialCtx, dialCancel := context.WithTimeout(ctx, 30*time.Second)
	conn, resp, err := websocket.Dial(dialCtx, c.url(), &websocket.DialOptions{HTTPHeader: headers, HTTPClient: c.cfg.HTTPClient})
	dialCancel()
	if err != nil {
		if resp != nil {
			return fmt.Errorf("dial %s: %w (status %d)", c.url(), err, resp.StatusCode)
		}
		return fmt.Errorf("dial %s: %w", c.url(), err)
	}
	conn.SetReadLimit(readLimit)

	// The hello is the connection's first frame. Until it is out, results go
	// on the previous connection, whose socket holds their commands: a
	// handed-over pause that finished while the hello measured the disks
	// answered ahead of it, the new socket did not know the node hands over
	// yet and dropped the result, and the caller waited out its 120 s
	// (production, 2026-12-15).
	hello := c.cfg.Hello()
	hello.Type = protocol.FrameHello
	hello.Node = c.cfg.NodeName
	hello.Handover = true
	if err := write(ctx, conn, hello); err != nil {
		conn.CloseNow()
		return fmt.Errorf("sending hello: %w", err)
	}
	c.mu.Lock()
	c.conn = conn
	c.connected = true
	c.mu.Unlock()
	c.cfg.Log.Info("connected to server", "url", c.url(), "sandboxes", len(hello.Sandboxes), "templates", len(hello.Templates))

	var cmds sync.WaitGroup
	handover := make(chan struct{})
	readErr := make(chan error, 1)
	go func() { readErr <- c.readLoop(ctx, conn, cmdCtx, &cmds, handover) }()
	pushCtx, pushCancel := context.WithCancel(ctx)
	pushErr := make(chan error, 1)
	go func() { pushErr <- c.pushLoop(pushCtx) }()

	select {
	case err = <-readErr:
		pushCancel()
		<-pushErr
	case err = <-pushErr:
		pushCancel()
		cancel()
		conn.CloseNow()
		<-readErr
	case <-handover:
		// The next session takes over events and reports. This connection
		// keeps reading, since the server forwards commands here until the
		// new one has registered, and stays open until the server closes
		// it after moving its commands to the new one.
		pushCancel()
		<-pushErr
		handedOver = true
		// The last log is the next session's to send.
		stop()
		stop = context.AfterFunc(parent, func() { cancel(); cmdCancel() })
		go func() {
			linger := time.AfterFunc(handoverLinger, func() { conn.Close(websocket.StatusNormalClosure, "handed over") })
			<-readErr
			linger.Stop()
			cancel()
			c.closeConn(conn)
			cmds.Wait()
			cmdCancel()
			stop()
		}()
		return errHandover
	}
	cancel()
	c.closeConn(conn)
	return err
}

// closeConn closes conn and, unless a newer connection replaced it, marks
// the client disconnected.
func (c *Client) closeConn(conn *websocket.Conn) {
	conn.CloseNow()
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.conn == conn {
		c.conn = nil
		c.connected = false
	}
}

// send serializes writes across the command goroutines. Frames go out on
// the newest connection that sent its hello, so a handed-over command
// answers on the one that replaced its own.
func (c *Client) send(ctx context.Context, frame any) error {
	c.mu.Lock()
	conn := c.conn
	c.mu.Unlock()
	if conn == nil {
		return errNotConnected
	}
	return write(ctx, conn, frame)
}

func write(ctx context.Context, conn *websocket.Conn, frame any) error {
	// Writing with an ended context would close the connection for the others.
	if err := ctx.Err(); err != nil {
		return err
	}
	data, err := json.Marshal(frame)
	if err != nil {
		return err
	}
	writeCtx, cancel := context.WithTimeout(ctx, writeTimeout)
	defer cancel()
	return conn.Write(writeCtx, websocket.MessageText, data)
}

// readLoop starts a goroutine per command and does not wait for them when
// the connection ends: lifecycle operations run detached and bounded by
// their own timeouts, and waiting would keep the node from reconnecting, or
// from draining on shutdown, until a long snapshot or template build
// finished. Commands run under cmdCtx, which a dropped connection cancels
// and a handed-over one does not. FrameReconnect closes handover.
func (c *Client) readLoop(ctx context.Context, conn *websocket.Conn, cmdCtx context.Context, cmds *sync.WaitGroup, handover chan struct{}) error {
	handingOver := false
	for {
		_, data, err := conn.Read(ctx)
		if err != nil {
			return fmt.Errorf("read: %w", err)
		}
		frame, err := protocol.Decode(data)
		if err != nil {
			c.cfg.Log.Warn("ignoring undecodable frame", "error", err)
			continue
		}
		switch frame := frame.(type) {
		case *protocol.Command:
			c.started()
			cmds.Add(1)
			go func() {
				defer cmds.Done()
				defer c.finished()
				c.handle(cmdCtx, *frame)
			}()
		case *protocol.Reconnect:
			if !handingOver {
				handingOver = true
				close(handover)
			}
		default:
			c.cfg.Log.Warn("ignoring unexpected frame from server", "type", fmt.Sprintf("%T", frame))
		}
	}
}

func (c *Client) handle(ctx context.Context, cmd protocol.Command) {
	started := time.Now()
	stream := func(s protocol.Stream) {
		s.Type = protocol.FrameStream
		s.ID = cmd.ID
		if err := c.send(ctx, s); err != nil {
			c.cfg.Log.Debug("stream frame not delivered", "command", cmd.ID, "error", err)
		}
	}
	result := c.cfg.Handler(ctx, cmd, stream)
	result.Type = protocol.FrameResult
	result.ID = cmd.ID
	result.ElapsedMs = time.Since(started).Milliseconds()
	log := c.cfg.Log.With("command", cmd.ID, "op", cmd.Op, "elapsed", time.Since(started))
	if !result.OK {
		log.Warn("command failed", "error", result.Error)
	} else {
		log.Info("command done")
	}
	if err := c.deliver(ctx, result); err != nil {
		log.Warn("result not delivered", "error", err)
	}
}

// deliver sends a result, waiting up to resultWait for a connection while
// the command's context lives: a handed-over command can finish between
// its connection closing and the next one opening. A dropped connection
// cancels its commands, so their results are not held.
func (c *Client) deliver(ctx context.Context, result protocol.Result) error {
	deadline := time.Now().Add(resultWait)
	for {
		err := c.send(ctx, result)
		if !errors.Is(err, errNotConnected) || ctx.Err() != nil || time.Now().After(deadline) {
			return err
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(100 * time.Millisecond):
		}
	}
}

// pushLoop sends queued events and periodic reports.
func (c *Client) pushLoop(ctx context.Context) error {
	ticker := time.NewTicker(c.cfg.ReportInterval)
	defer ticker.Stop()
	egressTicker := time.NewTicker(c.cfg.EgressLogInterval)
	defer egressTicker.Stop()
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case event := <-c.events:
			if err := c.send(ctx, event); err != nil {
				// Put it back so the next session delivers it.
				c.Emit(event)
				return fmt.Errorf("sending event: %w", err)
			}
		case <-ticker.C:
			if err := c.sendReport(ctx); err != nil {
				return err
			}
		case <-c.reportNow:
			if err := c.sendReport(ctx); err != nil {
				return err
			}
		case <-egressTicker.C:
			if err := c.sendEgressLog(ctx); err != nil {
				return err
			}
		}
	}
}

func (c *Client) sendEgressLog(ctx context.Context) error {
	if c.cfg.EgressLog == nil {
		return nil
	}
	if frame := c.cfg.EgressLog(); frame != nil {
		if err := c.send(ctx, frame); err != nil {
			return fmt.Errorf("sending egress log: %w", err)
		}
	}
	return nil
}

func (c *Client) sendReport(ctx context.Context) error {
	if c.cfg.Report == nil {
		return nil
	}
	report := c.cfg.Report()
	report.Type = protocol.FrameReport
	if err := c.send(ctx, report); err != nil {
		return fmt.Errorf("sending report: %w", err)
	}
	return nil
}
