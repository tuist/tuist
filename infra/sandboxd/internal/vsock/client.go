// Package vsock is the host side of the sbx-agent protocol: one connection
// per request through Firecracker's vsock unix socket (CONNECT handshake),
// then newline-delimited JSON as described in infra/sandboxd/AGENTS.md.
package vsock

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// Agent is what the sandbox manager needs from the guest agent. The real
// implementation is *Client; tests substitute their own.
type Agent interface {
	Ping(ctx context.Context) (Pong, error)
	SetTime(ctx context.Context, now time.Time) error
	Configure(ctx context.Context, req ConfigureRequest) error
	WriteFile(ctx context.Context, path string, mode uint32, data []byte) error
	Start(ctx context.Context, req ExecRequest, out OutputFunc) (Process, error)
	Kill(ctx context.Context, execID string, signal int) error
}

// Process is a running exec inside the guest.
type Process interface {
	ID() string
	// Wait blocks until the exec exits and returns its exit code. A context
	// cancellation returns ctx.Err() but leaves the guest process alone;
	// use Signal to stop it.
	Wait(ctx context.Context) (int, error)
	Signal(ctx context.Context, signal int) error
}

// OutputFunc receives stdout/stderr chunks as they stream in. stream is
// "stdout" or "stderr".
type OutputFunc func(stream string, data []byte)

type Pong struct {
	UptimeS      float64
	AgentVersion string
	// ProtocolVersion is the agent's protocol_version, 0 for agents that
	// predate it (sbx-agent's protocol.ProtocolVersion).
	ProtocolVersion int
}

type ConfigureRequest struct {
	Hostname        string
	DNS             []string
	FormatWorkspace bool
}

type ExecRequest struct {
	Cmd       []string
	Env       map[string]string
	Cwd       string
	TimeoutMs int64
}

// Dialer opens a raw connection to the guest agent.
type Dialer func(ctx context.Context) (net.Conn, error)

type request struct {
	ID              string            `json:"id"`
	Op              string            `json:"op"`
	UnixNanos       int64             `json:"unix_nanos,omitempty"`
	Hostname        string            `json:"hostname,omitempty"`
	DNS             []string          `json:"dns,omitempty"`
	FormatWorkspace bool              `json:"format_workspace,omitempty"`
	Path            string            `json:"path,omitempty"`
	Mode            uint32            `json:"mode,omitempty"`
	DataB64         string            `json:"data_b64,omitempty"`
	Cmd             []string          `json:"cmd,omitempty"`
	Env             map[string]string `json:"env,omitempty"`
	Cwd             string            `json:"cwd,omitempty"`
	TimeoutMs       int64             `json:"timeout_ms,omitempty"`
	Target          string            `json:"target,omitempty"`
	Signal          int               `json:"signal,omitempty"`
	Rows            uint16            `json:"rows,omitempty"`
	Cols            uint16            `json:"cols,omitempty"`
	Pipes           bool              `json:"pipes,omitempty"`
	Port            int               `json:"port,omitempty"`
}

// PTYRequest is an interactive terminal (sbx-agent's pty op): Cmd runs as
// one shell command, or a login shell when it is empty.
type PTYRequest struct {
	Cmd        string
	Term       string
	Rows, Cols uint16
	// Pipes runs Cmd without a terminal, with stderr in frames of its own.
	// Agents before protocol version 4 ignore it and use a terminal.
	Pipes bool
}

// OpenPTY starts a terminal in the guest and returns the connection, which
// carries sbx-agent's PTY frames from then on (protocol.PTYData and the
// rest), for the caller to splice. Agents before protocol version 2 answer
// with an unknown op error.
func (c *Client) OpenPTY(ctx context.Context, req PTYRequest) (net.Conn, error) {
	cn, err := c.open(ctx)
	if err != nil {
		return nil, err
	}
	stop := watchContext(ctx, cn)
	defer stop()
	pty := request{ID: c.nextID(), Op: "pty", Rows: req.Rows, Cols: req.Cols, Pipes: req.Pipes}
	if req.Cmd != "" {
		pty.Cmd = []string{req.Cmd}
	}
	if req.Term != "" {
		pty.Env = map[string]string{"TERM": req.Term}
	}
	if err := cn.send(pty); err != nil {
		cn.Close()
		return nil, fmt.Errorf("agent pty: %w", err)
	}
	resp, err := cn.recv()
	if err != nil {
		cn.Close()
		return nil, fmt.Errorf("agent pty: %w", err)
	}
	if resp.Type != "started" {
		cn.Close()
		return nil, &AgentError{Op: "pty", Message: resp.Message}
	}
	// Frames the guest wrote right after started sit in the reader.
	return bufferedConn{Conn: cn.Conn, reader: cn.reader}, nil
}

// Connect dials port on the guest's loopback (sbx-agent's connect op) and
// returns the connection, which carries that TCP connection's bytes from then
// on. Agents before protocol version 3 answer with an unknown op error.
func (c *Client) Connect(ctx context.Context, port int) (net.Conn, error) {
	cn, err := c.open(ctx)
	if err != nil {
		return nil, err
	}
	stop := watchContext(ctx, cn)
	defer stop()
	if err := cn.send(request{ID: c.nextID(), Op: "connect", Port: port}); err != nil {
		cn.Close()
		return nil, fmt.Errorf("agent connect: %w", err)
	}
	resp, err := cn.recv()
	if err != nil {
		cn.Close()
		return nil, fmt.Errorf("agent connect: %w", err)
	}
	if resp.Type != "started" {
		cn.Close()
		return nil, &AgentError{Op: "connect", Message: resp.Message}
	}
	return bufferedConn{Conn: cn.Conn, reader: cn.reader}, nil
}

type bufferedConn struct {
	net.Conn
	reader *bufio.Reader
}

func (b bufferedConn) Read(p []byte) (int, error) { return b.reader.Read(p) }

// CloseWrite passes a caller's half-close on to the guest when the transport
// can carry one.
func (b bufferedConn) CloseWrite() error {
	if half, ok := b.Conn.(interface{ CloseWrite() error }); ok {
		return half.CloseWrite()
	}
	return b.Conn.Close()
}

type response struct {
	ID              string  `json:"id"`
	Type            string  `json:"type"`
	UptimeS         float64 `json:"uptime_s"`
	AgentVersion    string  `json:"agent_version"`
	ProtocolVersion int     `json:"protocol_version"`
	ExecID          string  `json:"exec_id"`
	DataB64         string  `json:"data_b64"`
	Code            int     `json:"code"`
	Message         string  `json:"message"`
}

// AgentError is an error frame from the guest.
type AgentError struct {
	Op      string
	Message string
}

func (e *AgentError) Error() string { return fmt.Sprintf("agent %s: %s", e.Op, e.Message) }

// Client speaks the agent protocol over connections from a Dialer.
type Client struct {
	dial  Dialer
	seq   atomic.Uint64
	spare atomic.Pointer[spareConn]
}

type spareConn struct {
	cn     *conn
	opened time.Time
}

// A spare older than this is closed unused rather than trusted.
const spareMaxAge = 10 * time.Second

// Prewarm opens the connection the next Start uses, so that exec does not wait
// for the dial and handshake. Only use it for a guest that is not paused or
// snapshotted in between: a connection does not survive either.
func (c *Client) Prewarm(ctx context.Context) {
	if c.spare.Load() != nil {
		return
	}
	cn, err := c.open(ctx)
	if err != nil {
		return
	}
	if !c.spare.CompareAndSwap(nil, &spareConn{cn: cn, opened: time.Now()}) {
		cn.Close()
	}
}

func (c *Client) takeSpare() *conn {
	s := c.spare.Swap(nil)
	if s == nil {
		return nil
	}
	if time.Since(s.opened) > spareMaxAge {
		s.cn.Close()
		return nil
	}
	return s.cn
}

func NewClient(dial Dialer) *Client { return &Client{dial: dial} }

// NewUDSClient targets Firecracker's vsock UDS on the host and the agent
// port inside the guest.
func NewUDSClient(path string, port uint32) *Client {
	return NewClient(func(ctx context.Context) (net.Conn, error) { return DialUDS(ctx, path, port) })
}

// DialUDS connects to Firecracker's vsock unix socket and performs the
// "CONNECT <port>" / "OK <hostport>" handshake.
func DialUDS(ctx context.Context, path string, port uint32) (net.Conn, error) {
	var d net.Dialer
	conn, err := d.DialContext(ctx, "unix", path)
	if err != nil {
		return nil, err
	}
	if err := Handshake(ctx, conn, port); err != nil {
		conn.Close()
		return nil, err
	}
	return conn, nil
}

// Handshake runs the Firecracker host-initiated vsock handshake on conn.
func Handshake(ctx context.Context, conn net.Conn, port uint32) error {
	if deadline, ok := ctx.Deadline(); ok {
		_ = conn.SetDeadline(deadline)
		defer conn.SetDeadline(time.Time{})
	}
	if _, err := fmt.Fprintf(conn, "CONNECT %d\n", port); err != nil {
		return fmt.Errorf("vsock handshake: %w", err)
	}
	line, err := readLine(conn, 64)
	if err != nil {
		return fmt.Errorf("vsock handshake: %w", err)
	}
	if !strings.HasPrefix(line, "OK ") {
		return fmt.Errorf("vsock handshake: unexpected reply %q", line)
	}
	if _, err := strconv.Atoi(strings.TrimSpace(strings.TrimPrefix(line, "OK "))); err != nil {
		return fmt.Errorf("vsock handshake: bad port in reply %q", line)
	}
	return nil
}

// readLine reads up to '\n' one byte at a time so nothing past the handshake
// line is consumed from the stream.
func readLine(r io.Reader, max int) (string, error) {
	var buf []byte
	one := make([]byte, 1)
	for len(buf) < max {
		if _, err := io.ReadFull(r, one); err != nil {
			return "", err
		}
		if one[0] == '\n' {
			return string(buf), nil
		}
		buf = append(buf, one[0])
	}
	return "", errors.New("line too long")
}

func (c *Client) nextID() string {
	return "r" + strconv.FormatUint(c.seq.Add(1), 10)
}

type conn struct {
	net.Conn
	reader *bufio.Reader
}

func (c *Client) open(ctx context.Context) (*conn, error) {
	raw, err := c.dial(ctx)
	if err != nil {
		return nil, err
	}
	return &conn{Conn: raw, reader: bufio.NewReaderSize(raw, 256*1024)}, nil
}

func (c *conn) send(req request) error {
	data, err := json.Marshal(req)
	if err != nil {
		return err
	}
	data = append(data, '\n')
	_, err = c.Write(data)
	return err
}

// MaxFrameBytes bounds one frame from the guest. The guest is untrusted
// (root inside the VM can replace the agent), and an unterminated line
// would otherwise grow the daemon's heap inside the memory cgroup it
// shares with every guest on the node.
const MaxFrameBytes = 4 << 20

var ErrFrameTooLarge = errors.New("agent frame exceeds the size limit")

func (c *conn) recv() (response, error) {
	line, err := readFrame(c.reader, MaxFrameBytes)
	if err != nil {
		return response{}, err
	}
	var resp response
	if err := json.Unmarshal(line, &resp); err != nil {
		return response{}, fmt.Errorf("decoding agent frame: %w", err)
	}
	return resp, nil
}

func readFrame(r *bufio.Reader, max int) ([]byte, error) {
	var frame []byte
	for {
		chunk, err := r.ReadSlice('\n')
		if len(frame)+len(chunk) > max {
			return nil, fmt.Errorf("%w (%d bytes)", ErrFrameTooLarge, max)
		}
		frame = append(frame, chunk...)
		if err == nil {
			return frame, nil
		}
		if !errors.Is(err, bufio.ErrBufferFull) {
			return nil, err
		}
	}
}

// call sends one request and reads exactly one response, applying the
// context deadline to the connection.
func (c *Client) call(ctx context.Context, req request) (response, error) {
	req.ID = c.nextID()
	cn, err := c.open(ctx)
	if err != nil {
		return response{}, err
	}
	defer cn.Close()
	stop := watchContext(ctx, cn)
	defer stop()
	if err := cn.send(req); err != nil {
		return response{}, fmt.Errorf("agent %s: %w", req.Op, err)
	}
	resp, err := cn.recv()
	if err != nil {
		if ctx.Err() != nil {
			return response{}, ctx.Err()
		}
		return response{}, fmt.Errorf("agent %s: %w", req.Op, err)
	}
	if resp.Type == "error" {
		return resp, &AgentError{Op: req.Op, Message: resp.Message}
	}
	return resp, nil
}

// watchContext closes the connection when ctx ends, which unblocks reads.
func watchContext(ctx context.Context, cn net.Conn) func() {
	done := make(chan struct{})
	go func() {
		select {
		case <-ctx.Done():
			cn.Close()
		case <-done:
		}
	}()
	return func() { close(done) }
}

func (c *Client) Ping(ctx context.Context) (Pong, error) {
	resp, err := c.call(ctx, request{Op: "ping"})
	if err != nil {
		return Pong{}, err
	}
	if resp.Type != "pong" {
		return Pong{}, fmt.Errorf("agent ping: unexpected reply type %q", resp.Type)
	}
	return Pong{UptimeS: resp.UptimeS, AgentVersion: resp.AgentVersion, ProtocolVersion: resp.ProtocolVersion}, nil
}

// WaitReady pings until the agent answers or the timeout passes.
func (c *Client) WaitReady(ctx context.Context, timeout time.Duration) (Pong, error) {
	return WaitReady(ctx, c, timeout)
}

// ErrAgentNotReady is WaitReady's error when the agent never answered.
var ErrAgentNotReady = errors.New("agent not ready")

// readyAttemptTimeout is the first readiness ping's budget. Firecracker
// serves vsock on the thread that also runs its block devices and memory
// faults, so a guest restored mid-writeback onto a congested disk, or onto
// memory and disks still arriving from an archive, acks connections seconds
// late. Every ping that runs out doubles the next one's budget, up to the
// time left: retrying at a fixed budget abandons each ping just before its
// answer and never succeeds, although the guest is alive.
var readyAttemptTimeout = 2 * time.Second

// WaitReady pings any Agent until it answers or the timeout passes.
func WaitReady(ctx context.Context, agent Agent, timeout time.Duration) (Pong, error) {
	return WaitReadyObserved(ctx, agent, timeout, nil)
}

// PingAttempt is one readiness ping: when it started after the wait began,
// how long it took, the budget it had and how it failed (nil once the agent
// answered).
type PingAttempt struct {
	At       time.Duration
	Duration time.Duration
	Budget   time.Duration
	Err      error
}

// WaitReadyObserved is WaitReady that hands every ping to observe, so a
// caller can tell a guest that answers late from one that never answers.
func WaitReadyObserved(ctx context.Context, agent Agent, timeout time.Duration, observe func(PingAttempt)) (Pong, error) {
	start := time.Now()
	deadline := start.Add(timeout)
	delay := time.Millisecond
	budget := readyAttemptTimeout
	var last error
	for {
		limit := min(budget, time.Until(deadline))
		sent := time.Now()
		attempt, cancel := context.WithTimeout(ctx, limit)
		pong, err := agent.Ping(attempt)
		ranOut := attempt.Err() != nil
		cancel()
		if observe != nil {
			observe(PingAttempt{At: sent.Sub(start), Duration: time.Since(sent), Budget: limit, Err: err})
		}
		if err == nil {
			return pong, nil
		}
		if ranOut {
			budget *= 2
		}
		last = err
		if ctx.Err() != nil {
			return Pong{}, ctx.Err()
		}
		if time.Now().After(deadline) {
			return Pong{}, fmt.Errorf("%w after %s: %w", ErrAgentNotReady, timeout, last)
		}
		select {
		case <-ctx.Done():
			return Pong{}, ctx.Err()
		case <-time.After(delay):
			delay = min(2*delay, 25*time.Millisecond)
		}
	}
}

func (c *Client) SetTime(ctx context.Context, now time.Time) error {
	return expectOK(c.call(ctx, request{Op: "set_time", UnixNanos: now.UnixNano()}))
}

func (c *Client) Configure(ctx context.Context, req ConfigureRequest) error {
	return expectOK(c.call(ctx, request{Op: "configure", Hostname: req.Hostname, DNS: req.DNS, FormatWorkspace: req.FormatWorkspace}))
}

func (c *Client) WriteFile(ctx context.Context, path string, mode uint32, data []byte) error {
	return expectOK(c.call(ctx, request{Op: "write_file", Path: path, Mode: mode, DataB64: base64.StdEncoding.EncodeToString(data)}))
}

func (c *Client) Kill(ctx context.Context, execID string, signal int) error {
	return expectOK(c.call(ctx, request{Op: "kill", Target: execID, Signal: signal}))
}

func expectOK(resp response, err error) error {
	if err != nil {
		return err
	}
	if resp.Type != "ok" {
		return fmt.Errorf("agent: unexpected reply type %q", resp.Type)
	}
	return nil
}

type process struct {
	client *Client
	id     string
	cn     *conn
	out    OutputFunc
	done   chan struct{}
	code   int
	err    error
	once   sync.Once
}

func (p *process) ID() string { return p.id }

func (p *process) Wait(ctx context.Context) (int, error) {
	select {
	case <-p.done:
		return p.code, p.err
	case <-ctx.Done():
		return -1, ctx.Err()
	}
}

func (p *process) Signal(ctx context.Context, signal int) error {
	return p.client.Kill(ctx, p.id, signal)
}

// pump reads stream frames until exit or error and then closes the
// connection.
func (p *process) pump() {
	defer close(p.done)
	defer p.cn.Close()
	for {
		resp, err := p.cn.recv()
		if err != nil {
			p.err = fmt.Errorf("agent exec %s: stream ended: %w", p.id, err)
			p.code = -1
			return
		}
		switch resp.Type {
		case "stdout", "stderr":
			if p.out != nil {
				data, decErr := base64.StdEncoding.DecodeString(resp.DataB64)
				if decErr != nil {
					p.err = fmt.Errorf("agent exec %s: bad %s frame: %w", p.id, resp.Type, decErr)
					p.code = -1
					return
				}
				p.out(resp.Type, data)
			}
		case "exit":
			p.code = resp.Code
			return
		case "error":
			p.err = &AgentError{Op: "exec", Message: resp.Message}
			p.code = -1
			return
		}
	}
}

// Start launches a command and returns once the agent reports it started.
// The connection stays open to stream output until exit; the request ctx
// only bounds the start handshake.
func (c *Client) Start(ctx context.Context, req ExecRequest, out OutputFunc) (Process, error) {
	exec := request{ID: c.nextID(), Op: "exec", Cmd: req.Cmd, Env: req.Env, Cwd: req.Cwd, TimeoutMs: req.TimeoutMs}
	var stop func()
	cn := c.takeSpare()
	if cn != nil {
		stop = watchContext(ctx, cn)
		// A spare that cannot take the request never delivered it: dial afresh.
		if err := cn.send(exec); err != nil {
			stop()
			cn.Close()
			cn = nil
		}
	}
	if cn == nil {
		var err error
		if cn, err = c.open(ctx); err != nil {
			return nil, err
		}
		stop = watchContext(ctx, cn)
		if err := cn.send(exec); err != nil {
			stop()
			cn.Close()
			return nil, fmt.Errorf("agent exec: %w", err)
		}
	}
	resp, err := cn.recv()
	stop()
	if err != nil {
		cn.Close()
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, fmt.Errorf("agent exec: %w", err)
	}
	switch resp.Type {
	case "started":
	case "error":
		cn.Close()
		return nil, &AgentError{Op: "exec", Message: resp.Message}
	default:
		cn.Close()
		return nil, fmt.Errorf("agent exec: unexpected reply type %q", resp.Type)
	}
	p := &process{client: c, id: resp.ExecID, cn: cn, out: out, done: make(chan struct{})}
	go p.pump()
	return p, nil
}

// Exec runs a command to completion. Cancelling ctx kills the guest process
// (SIGKILL) and returns ctx.Err().
func (c *Client) Exec(ctx context.Context, req ExecRequest, out OutputFunc) (int, error) {
	return RunProcess(ctx, c, req, out)
}

// RunProcess is Exec over any Agent.
func RunProcess(ctx context.Context, agent Agent, req ExecRequest, out OutputFunc) (int, error) {
	proc, err := agent.Start(ctx, req, out)
	if err != nil {
		return -1, err
	}
	code, err := proc.Wait(ctx)
	if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		killCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = proc.Signal(killCtx, 9)
		return -1, err
	}
	return code, err
}

// RunProcessWait waits on an already started process with the same
// cancellation semantics as RunProcess.
func RunProcessWait(ctx context.Context, proc Process) (int, error) {
	code, err := proc.Wait(ctx)
	if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		killCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = proc.Signal(killCtx, 9)
		return -1, err
	}
	return code, err
}

// CloseSpare closes an unused prewarmed connection, for example when its
// sandbox is deleted.
func (c *Client) CloseSpare() {
	if s := c.spare.Swap(nil); s != nil {
		s.cn.Close()
	}
}
