// sandbox-ssh is `ssh tuist.run`: an SSH server that names members by the
// public keys on their Tuist profile and opens a terminal in their
// sandboxes, without the Tuist CLI. It holds no credential of its own beyond
// its ServiceAccount: every decision (who the key is, which sandboxes they
// reach, the relay ticket) is Phoenix's, asked on each call.
//
// The SSH user names an organization+sandbox or opens the lobby. Linked users
// can also select an account's newest sandbox by handle or a sandbox by
// name or id prefix. Linux sandboxes run a terminal over sandboxd's
// direct endpoint (GET /v1/pty); macOS sandboxes reach the guest's own sshd
// through the port relay, with a key this gateway makes for the session.
// `ssh -L` reaches the sandbox's own loopback ports through that relay too.
package main

import (
	"bufio"
	"bytes"
	"cmp"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"golang.org/x/crypto/ssh"
	"golang.org/x/term"
)

// PTY frames, as sbx-agent writes them (infra/sandbox-image/internal/protocol).
const (
	ptyData   byte = 0
	ptyResize byte = 1
	ptyEOF    byte = 2
	ptySignal byte = 3
	ptyExit   byte = 4
	ptyStderr byte = 5
	maxFrame       = 1 << 20
)

const keepaliveInterval = 2 * time.Minute

// maxForwards is how many `ssh -L` connections one client connection holds
// at once, counting those still waiting for their sandbox to resume.
const maxForwards = 64

// unavailable marks a connection whose key could not be checked, as
// opposed to one no profile holds.
const unavailable = "!unavailable"

type gateway struct {
	controlURL, tokenFile, appURL string
	client                        *http.Client
	keepalive, linkPoll           time.Duration
	// proxyProtocol: connections start with a PROXY header (PROXY_PROTOCOL=true).
	proxyProtocol bool
	// conns counts open connections, which a shutdown drains.
	conns sync.WaitGroup
}

// controlError is a refusal the control endpoint explained.
type controlError struct {
	Status  int
	Code    string `json:"code"`
	Message string `json:"message"`
	ID      string `json:"id"`
	URL     string `json:"url"`
	Account string `json:"account"`
}

func (e *controlError) Error() string {
	if e.Message != "" {
		return e.Message
	}
	return fmt.Sprintf("refused (%d)", e.Status)
}

type sandbox struct {
	ID         string `json:"id"`
	Name       string `json:"name,omitempty"`
	Account    string `json:"account"`
	Repository string `json:"repository,omitempty"`
	Platform   string `json:"platform"`
	State      string `json:"state"`
	CreatedAt  string `json:"created_at"`
}

type connection struct {
	Kind      string `json:"kind"`
	RelayHost string `json:"relay_host"`
	RelayPort int    `json:"relay_port"`
	Ticket    string `json:"ticket"`
	// User is the macOS guest user the session key was installed for.
	User    string  `json:"user"`
	Sandbox sandbox `json:"sandbox"`
}

func main() {
	g := &gateway{controlURL: os.Getenv("CONTROL_URL"), tokenFile: os.Getenv("SERVICE_ACCOUNT_TOKEN_FILE"), appURL: strings.TrimRight(os.Getenv("APP_URL"), "/"),
		client: &http.Client{}, keepalive: keepaliveInterval, linkPoll: 2 * time.Second,
		proxyProtocol: os.Getenv("PROXY_PROTOCOL") == "true"}
	if _, err := url.Parse(g.controlURL); err != nil || g.controlURL == "" || g.tokenFile == "" {
		log.Fatal("CONTROL_URL and SERVICE_ACCOUNT_TOKEN_FILE are required")
	}
	hostKey, err := os.ReadFile(os.Getenv("HOST_KEY_FILE"))
	if err != nil {
		log.Fatalf("reading HOST_KEY_FILE: %v", err)
	}
	signer, err := ssh.ParsePrivateKey(hostKey)
	if err != nil {
		log.Fatalf("parsing the host key: %v", err)
	}
	addr := os.Getenv("LISTEN_ADDR")
	if addr == "" {
		addr = ":2222"
	}
	listener, err := net.Listen("tcp", addr)
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("ssh gateway listening on %s", addr)
	// A rollout sends SIGTERM: stop taking connections but let open ones
	// finish, so a member waiting on the link or working in a sandbox is not
	// cut off by every deploy. The chart's grace period covers drainTimeout.
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGTERM, os.Interrupt)
	go func() {
		<-stop
		log.Printf("draining open sessions (up to %s)", drainTimeout)
		listener.Close()
	}()
	if err := g.serve(listener, signer); !errors.Is(err, net.ErrClosed) {
		log.Fatal(err)
	}
	if !g.drain(drainTimeout) {
		log.Printf("drain timed out; closing the remaining sessions")
	}
}

// drainTimeout outlasts a link request (ten minutes), so a member who started
// the link flow just before a rollout can still finish it.
const drainTimeout = 10 * time.Minute

// drain waits for every open connection to end, at most timeout. It reports
// whether they all did.
func (g *gateway) drain(timeout time.Duration) bool {
	done := make(chan struct{})
	go func() {
		g.conns.Wait()
		close(done)
	}()
	select {
	case <-done:
		return true
	case <-time.After(timeout):
		return false
	}
}

func (g *gateway) serverConfig(hostKey ssh.Signer) *ssh.ServerConfig {
	config := &ssh.ServerConfig{
		ServerVersion: "SSH-2.0-Tuist",
		PublicKeyCallback: func(meta ssh.ConnMetadata, key ssh.PublicKey) (*ssh.Permissions, error) {
			perms, unknown := g.authenticate(key, remoteIP(meta))
			if unknown == "" {
				return perms, nil
			}
			// A key no profile holds may still start the link flow, but only
			// once the client signs with it: the partial success below takes
			// effect after the signature checks out, so nobody can ask to add
			// someone else's public key. Later keys still get their turn.
			return nil, &ssh.PartialSuccessError{Next: g.afterUnknownKey(unknown)}
		},
		// No key at all: say how to make one known.
		KeyboardInteractiveCallback: func(ssh.ConnMetadata, ssh.KeyboardInteractiveChallenge) (*ssh.Permissions, error) {
			return &ssh.Permissions{Extensions: map[string]string{"unknown_key": ""}}, nil
		},
		MaxAuthTries: 10,
	}
	config.AddHostKey(hostKey)
	return config
}

// authenticate asks Phoenix who holds key. It returns the session's
// permissions, or why it cannot sign in: the key's line when no profile
// holds it, `unavailable` when Phoenix could not say, which includes its rate
// limit. That limit is per clientIP, since anyone can offer any key here.
func (g *gateway) authenticate(key ssh.PublicKey, clientIP string) (*ssh.Permissions, string) {
	line := keyLine(key)
	var who struct {
		Handle string `json:"handle"`
	}
	if err := g.control(context.Background(), "authenticate", line, map[string]string{"client_ip": clientIP}, &who); err != nil {
		var refusal *controlError
		if errors.As(err, &refusal) && refusal.Status == http.StatusUnauthorized {
			return nil, line
		}
		log.Printf("authenticate: %v", err)
		return nil, unavailable
	}
	return &ssh.Permissions{Extensions: map[string]string{"public_key": line, "handle": who.Handle}}, ""
}

// afterUnknownKey is the rest of the sign-in once the client proved it holds
// an unknown key: any known key it offers next signs in as usual; otherwise
// keyboard-interactive lets it in only to add the proven key.
func (g *gateway) afterUnknownKey(unknown string) ssh.ServerAuthCallbacks {
	return ssh.ServerAuthCallbacks{
		PublicKeyCallback: func(meta ssh.ConnMetadata, key ssh.PublicKey) (*ssh.Permissions, error) {
			if perms, reason := g.authenticate(key, remoteIP(meta)); reason == "" {
				return perms, nil
			}
			return nil, errors.New("unknown key")
		},
		KeyboardInteractiveCallback: func(ssh.ConnMetadata, ssh.KeyboardInteractiveChallenge) (*ssh.Permissions, error) {
			return &ssh.Permissions{Extensions: map[string]string{"unknown_key": unknown}}, nil
		},
	}
}

func (g *gateway) serve(listener net.Listener, hostKey ssh.Signer) error {
	config := g.serverConfig(hostKey)
	for {
		raw, err := listener.Accept()
		if err != nil {
			return err
		}
		g.conns.Add(1)
		go func() {
			defer g.conns.Done()
			_ = raw.SetDeadline(time.Now().Add(30 * time.Second))
			if g.proxyProtocol {
				// Behind a TCP load balancer the client's address comes in
				// a PROXY header; the link rate limit and page need it.
				wrapped, err := readProxyHeader(raw)
				if err != nil {
					raw.Close()
					return
				}
				raw = wrapped
			}
			conn, channels, requests, err := ssh.NewServerConn(raw, config)
			if err != nil {
				log.Printf("handshake from %s failed: %v", raw.RemoteAddr(), err)
				raw.Close()
				return
			}
			_ = raw.SetDeadline(time.Time{})
			started := time.Now()
			log.Printf("session from %s: handle=%q key=%s target=%q", conn.RemoteAddr(), conn.Permissions.Extensions["handle"], fingerprintOf(conn), conn.User())
			defer func() {
				log.Printf("session from %s ended after %s", conn.RemoteAddr(), time.Since(started).Round(time.Second))
			}()
			defer conn.Close()
			go ssh.DiscardRequests(requests)
			// Ends the forwards of a client that went away.
			ctx, cancel := context.WithCancel(transportContext(conn))
			defer cancel()
			forwards := make(chan struct{}, maxForwards)
			for next := range channels {
				if next.ChannelType() == "direct-tcpip" {
					go g.forward(ctx, conn, next, forwards)
					continue
				}
				if next.ChannelType() != "session" {
					_ = next.Reject(ssh.UnknownChannelType, "only sessions and local port forwards (-L)")
					continue
				}
				channel, reqs, err := next.Accept()
				if err != nil {
					continue
				}
				go g.session(conn, channel, reqs)
			}
		}()
	}
}

// proxiedConn is a connection whose client address came in a PROXY header.
type proxiedConn struct {
	net.Conn
	r      *bufio.Reader
	remote net.Addr
}

func (c *proxiedConn) Read(p []byte) (int, error) { return c.r.Read(p) }
func (c *proxiedConn) RemoteAddr() net.Addr       { return c.remote }

var proxyV2Signature = []byte("\r\n\r\n\x00\r\nQUIT\n")

// readProxyHeader reads a PROXY protocol v1 or v2 header (HAProxy's spec)
// and returns the connection with the client's address. A header that is
// missing or malformed is an error: the load balancer always sends one.
func readProxyHeader(conn net.Conn) (net.Conn, error) {
	r := bufio.NewReader(conn)
	head, err := r.Peek(12)
	if err != nil {
		return nil, err
	}
	wrapped := &proxiedConn{Conn: conn, r: r, remote: conn.RemoteAddr()}
	if bytes.Equal(head, proxyV2Signature) {
		var fixed [16]byte
		if _, err := io.ReadFull(r, fixed[:]); err != nil {
			return nil, err
		}
		body := make([]byte, binary.BigEndian.Uint16(fixed[14:16]))
		if _, err := io.ReadFull(r, body); err != nil {
			return nil, err
		}
		if fixed[12]>>4 != 2 {
			return nil, errors.New("unsupported PROXY version")
		}
		if fixed[12]&0xf == 0 { // LOCAL: the balancer's own health check.
			return wrapped, nil
		}
		switch fixed[13] >> 4 {
		case 1:
			if len(body) < 12 {
				return nil, errors.New("short PROXY v2 address")
			}
			wrapped.remote = &net.TCPAddr{IP: net.IP(body[0:4]), Port: int(binary.BigEndian.Uint16(body[8:10]))}
		case 2:
			if len(body) < 36 {
				return nil, errors.New("short PROXY v2 address")
			}
			wrapped.remote = &net.TCPAddr{IP: net.IP(body[0:16]), Port: int(binary.BigEndian.Uint16(body[32:34]))}
		}
		return wrapped, nil
	}
	// v1: "PROXY TCP4 <src> <dst> <srcport> <dstport>\r\n", at most 107 bytes.
	line, err := r.ReadSlice('\n')
	if err != nil || len(line) > 107 || !bytes.HasPrefix(line, []byte("PROXY ")) {
		return nil, errors.New("missing PROXY header")
	}
	fields := strings.Fields(string(line))
	if len(fields) >= 2 && fields[1] == "UNKNOWN" {
		return wrapped, nil
	}
	if len(fields) != 6 {
		return nil, errors.New("malformed PROXY header")
	}
	ip := net.ParseIP(fields[2])
	port, err := strconv.Atoi(fields[4])
	if ip == nil || err != nil {
		return nil, errors.New("malformed PROXY header")
	}
	wrapped.remote = &net.TCPAddr{IP: ip, Port: port}
	return wrapped, nil
}

// keyLine is the key as an authorized_keys line without a comment.
func keyLine(key ssh.PublicKey) string {
	return key.Type() + " " + base64.StdEncoding.EncodeToString(key.Marshal())
}

// A control call waits controlTimeout, or wakeTimeout when it may resume the
// sandbox first: an archived Mac often takes over two minutes to restore.
const (
	controlTimeout = 2 * time.Minute
	wakeTimeout    = 10 * time.Minute
)

type transportKey struct{}

var skipConfirmation = errors.New("SSH confirmation cancelled")

// The handshake, never a client-supplied parameter, identifies the transport
// shared by its sessions and forwarded channels, including after rekeying.
func transportContext(conn *ssh.ServerConn) context.Context {
	return context.WithValue(context.Background(), transportKey{}, base64.RawURLEncoding.EncodeToString(conn.SessionID()))
}

// Only interactive operations can ask for a code. Never read a command's stdin
// or retry a write after anything other than an explicit pre-operation refusal.
func (g *gateway) interactive(ctx context.Context, operation, key string, values map[string]string, out any, channel ssh.Channel, pty bool) error {
	if !pty {
		return g.control(ctx, operation, key, values, out)
	}
	values["interactive"] = "true"
	err := g.control(ctx, operation, key, values, out)
	var challenge *controlError
	if !errors.As(err, &challenge) || challenge.Status != 403 || challenge.Code != "sign_in_required" || challenge.ID == "" || challenge.URL == "" {
		return err
	}
	fmt.Fprintf(channel, "%s Open this link within ten minutes:\r\n%s\r\n", challenge.Message, challenge.URL)
	code, err := term.NewTerminal(channel, "").ReadPassword("Confirmation code (Enter to skip): ")
	if err != nil {
		return err
	}
	if strings.TrimSpace(code) == "" {
		return skipConfirmation
	}
	if err := g.control(ctx, "confirm", key, map[string]string{"id": challenge.ID, "confirmation_token": strings.TrimSpace(code)}, nil); err != nil {
		return err
	}
	delete(values, "interactive")
	values["expected_account"] = challenge.Account
	return g.control(ctx, operation, key, values, out)
}

// control posts one operation for the member behind publicKey.
func (g *gateway) control(ctx context.Context, operation, publicKey string, values map[string]string, out any) error {
	token, err := os.ReadFile(g.tokenFile) // Projected tokens rotate in place.
	if err != nil {
		return err
	}
	body := map[string]string{"operation": operation, "public_key": publicKey}
	if id, ok := ctx.Value(transportKey{}).(string); ok {
		body["connection_token"] = id
	}
	for k, v := range values {
		body[k] = v
	}
	data, _ := json.Marshal(body)
	timeout := controlTimeout
	if operation == "connect" || operation == "forward" {
		timeout = wakeTimeout
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, "POST", g.controlURL, bytes.NewReader(data))
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+strings.TrimSpace(string(token)))
	req.Header.Set("Content-Type", "application/json")
	res, err := g.client.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	reader := io.LimitReader(res.Body, 1<<20)
	if res.StatusCode != http.StatusOK {
		refusal := &controlError{Status: res.StatusCode}
		_ = json.NewDecoder(reader).Decode(refusal)
		return refusal
	}
	if out == nil {
		return nil
	}
	return json.NewDecoder(reader).Decode(out)
}

// request is what a session asked for before it started.
type request struct {
	pty        bool
	term       string
	rows, cols uint32
	command    string
	// agent is the member's connection when they asked to forward their
	// SSH agent (ssh -A): agent channels the sandbox opens go back on it.
	agent ssh.Conn
	// clientIP is the member's address, for the server's audit log.
	clientIP string
	resizes  chan [2]uint32
	signals  chan string
}

func (g *gateway) session(conn *ssh.ServerConn, channel ssh.Channel, reqs <-chan *ssh.Request) {
	defer channel.Close()
	req := &request{resizes: make(chan [2]uint32, 8), signals: make(chan string, 8), clientIP: remoteIP(conn)}
	started := make(chan struct{})
	go func() {
		once := sync.Once{}
		for r := range reqs {
			switch r.Type {
			case "pty-req":
				var p struct {
					Term       string
					Cols, Rows uint32
					W, H       uint32
					Modes      string
				}
				ok := ssh.Unmarshal(r.Payload, &p) == nil
				if ok {
					req.pty, req.term, req.rows, req.cols = true, p.Term, p.Rows, p.Cols
				}
				_ = r.Reply(ok, nil)
			case "window-change":
				var p struct{ Cols, Rows, W, H uint32 }
				if ssh.Unmarshal(r.Payload, &p) == nil {
					select {
					case req.resizes <- [2]uint32{p.Rows, p.Cols}:
					default:
					}
				}
			case "signal":
				var p struct{ Signal string }
				if ssh.Unmarshal(r.Payload, &p) == nil {
					select {
					case req.signals <- p.Signal:
					default:
					}
				}
			case "auth-agent-req@openssh.com":
				req.agent = conn
				_ = r.Reply(true, nil)
			case "shell", "exec":
				if r.Type == "exec" {
					var p struct{ Command string }
					_ = ssh.Unmarshal(r.Payload, &p)
					req.command = p.Command
				}
				_ = r.Reply(true, nil)
				once.Do(func() { close(started) })
			default:
				_ = r.Reply(false, nil)
			}
		}
		once.Do(func() { close(started) })
	}()
	<-started
	code := g.run(conn, &inputChannel{Channel: channel}, req)
	_, _ = channel.SendRequest("exit-status", false, ssh.Marshal(struct{ Status uint32 }{uint32(code)}))
}

func (g *gateway) run(conn *ssh.ServerConn, channel ssh.Channel, req *request) int {
	out := &lineWriter{w: channel, crlf: req.pty}
	// Without a terminal, stdout may be read by a program, so it carries only
	// what the command printed.
	notes := out
	if !req.pty {
		notes = &lineWriter{w: channel.Stderr()}
	}
	if unknown, ok := conn.Permissions.Extensions["unknown_key"]; ok {
		switch unknown {
		case unavailable:
			fmt.Fprintf(notes, "Tuist could not check your SSH key right now. Try again in a moment.\n")
			return 1
		case "":
			fmt.Fprintf(notes, "Your SSH client offered no key. Create one with ssh-keygen -t ed25519, then run ssh %s again.\n", hostName)
			return 1
		}
		fmt.Fprintf(notes, "Welcome to Tuist sandboxes. This SSH key is not on a Tuist profile yet.\n")
		if !g.waitForLink(conn, channel, req, notes, unknown) {
			return 1
		}
		parsed, _, _, _, err := ssh.ParseAuthorizedKey([]byte(unknown))
		if err != nil {
			return 1
		}
		perms, reason := g.authenticate(parsed, remoteIP(conn))
		if reason != "" {
			fmt.Fprintf(notes, "Tuist could not check your SSH key right now. Run ssh %s again.\n", hostName)
			return 1
		}
		conn.Permissions.Extensions = perms.Extensions
	}
	key := conn.Permissions.Extensions["public_key"]
	ctx, cancel := context.WithCancel(transportContext(conn))
	defer cancel()

	var resolved struct {
		Result  string  `json:"result"`
		Sandbox sandbox `json:"sandbox"`
		Account string  `json:"account"`
	}
	if err := g.interactive(ctx, "resolve", key, map[string]string{"target": targetOf(conn.User())}, &resolved, channel, req.pty); err != nil {
		// OpenSSH may have sent a local username matching a protected handle.
		if errors.Is(err, skipConfirmation) && req.command == "" {
			return g.lobby(ctx, conn, key, channel, req, out)
		}
		fmt.Fprintf(notes, "%v\n", err)
		return 1
	}
	switch resolved.Result {
	case "sandbox":
		return g.attach(ctx, key, resolved.Sandbox.ID, targetOf(conn.User()), channel, req, notes)
	case "none":
		if !req.pty || conn.Permissions.Extensions["handle"] == "" {
			fmt.Fprintf(notes, "%s has no running or paused sandbox. Create one with: ssh tuist.run new --account %s\n", resolved.Account, resolved.Account)
			return 1
		}
		t := term.NewTerminal(channel, "")
		answer, err := ask(t, fmt.Sprintf("%s has no running or paused sandbox. Create a Linux one? [Y/n/macos] ", resolved.Account))
		if err != nil {
			return 1
		}
		platform := map[string]string{"": "linux", "y": "linux", "yes": "linux", "macos": "macos", "mac": "macos"}[strings.ToLower(strings.TrimSpace(answer))]
		if platform == "" {
			return 1
		}
		created, err := g.create(ctx, key, resolved.Account, platform, "", "", notes, channel, req.pty)
		if err != nil {
			return 1
		}
		return g.attach(ctx, key, created.ID, targetOf(conn.User()), channel, req, notes)
	}
	return g.lobby(ctx, conn, key, channel, req, out)
}

// waitForLink starts a request for the unknown key the session signed in
// with, shows its link and waits until a member adds the key on that page.
// Typing Ctrl-C or closing the session gives up.
func (g *gateway) waitForLink(conn *ssh.ServerConn, channel ssh.Channel, req *request, out io.Writer, key string) bool {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	var link struct {
		Status      string    `json:"status"`
		Code        string    `json:"code"`
		URL         string    `json:"url"`
		Fingerprint string    `json:"fingerprint"`
		ExpiresAt   time.Time `json:"expires_at"`
	}
	if err := g.control(ctx, "link_start", key, map[string]string{"client_ip": remoteIP(conn)}, &link); err != nil {
		fmt.Fprintf(out, "Could not start adding the key: %v\n", err)
		return false
	}
	if link.Status == "added" {
		return true
	}
	fmt.Fprintf(out, "\nTo add %s to your profile, open this link and sign in:\n\n  %s\n\nCheck the page shows the code %s, approve, then type here the code the page gives you.\nOnly open a link your own terminal showed. Waiting (Ctrl-C to cancel)...\n", link.Fingerprint, link.URL, link.Code)

	// A closed connection, or Ctrl-C or Ctrl-D on a terminal, stop the
	// wait. Without a terminal, stdin may be a file or already closed.
	go func() {
		_ = conn.Wait()
		cancel()
	}()
	var typed <-chan readResult
	in, watchInput := channel.(*inputChannel)
	watchInput = watchInput && req.pty
	if watchInput {
		typed = in.readAhead()
	}
	ticker := time.NewTicker(g.linkPoll)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			fmt.Fprintf(out, "Cancelled.\n")
			return false
		case got := <-typed:
			in.inflight = nil
			if got.err != nil || bytes.ContainsAny(got.data, "\x03\x04") {
				fmt.Fprintf(out, "Cancelled.\n")
				return false
			}
			// Kept for the confirmation prompt: someone fast types the
			// page's code before the next poll sees the approval.
			in.pushback = append(in.pushback, got.data...)
			typed = in.readAhead()
		case <-ticker.C:
			var state struct {
				Status string `json:"status"`
			}
			if err := g.control(ctx, "link_status", key, map[string]string{"code": link.Code}, &state); err != nil {
				continue // Phoenix restarts; the request stays.
			}
			switch state.Status {
			case "added":
				if watchInput {
					in.pushback = nil // Typing while waiting is not for the lobby.
				}
				fmt.Fprintf(out, "Key added.\n\n")
				return true
			case "approved":
				// The browser approved; the key is added only once this
				// terminal, which holds it, types the code the page shows.
				// The server gives it at least confirmWindow from approval.
				deadline := time.Now().Add(confirmWindow)
				if link.ExpiresAt.After(deadline) {
					deadline = link.ExpiresAt
				}
				return g.confirmLink(ctx, channel, req, out, key, link.Code, deadline)
			case "expired":
				fmt.Fprintf(out, "The link expired. Run ssh %s again for a new one.\n", hostName)
				return false
			}
		}
	}
}

// confirmWindow is the least time the server leaves the terminal to type
// the confirmation code after an approval (SSHKeyRequest's @confirm_seconds).
const confirmWindow = 5 * time.Minute

// confirmLink asks for the confirmation code the approving page showed and
// sends it until the server adds the key or ends the request. At deadline,
// when the request has expired, it closes the channel to end a pending read.
func (g *gateway) confirmLink(ctx context.Context, channel ssh.Channel, req *request, out io.Writer, key, code string, deadline time.Time) bool {
	var expired atomic.Bool
	timer := time.AfterFunc(time.Until(deadline), func() {
		expired.Store(true)
		_ = channel.Close()
	})
	defer timer.Stop()
	var t *term.Terminal
	if req.pty {
		t = term.NewTerminal(channel, "")
	}
	for {
		var typed string
		var err error
		if t != nil {
			typed, err = ask(t, "Code from the page: ")
		} else {
			fmt.Fprintf(out, "Code from the page: ")
			typed, err = readLine(channel, 64)
		}
		if expired.Load() {
			fmt.Fprintf(out, "The link expired. Run ssh %s again for a new one.\n", hostName)
			return false
		}
		if err != nil || ctx.Err() != nil {
			fmt.Fprintf(out, "Cancelled.\n")
			return false
		}
		var state struct {
			Status string `json:"status"`
		}
		err = g.control(ctx, "link_confirm", key, map[string]string{"code": code, "confirmation": strings.TrimSpace(typed)}, &state)
		var refusal *controlError
		switch {
		case err == nil && state.Status == "added":
			fmt.Fprintf(out, "Key added.\n\n")
			return true
		case errors.As(err, &refusal) && refusal.Code == "invalid_confirmation":
			fmt.Fprintf(out, "%v\n", err)
			if t == nil {
				return false // Nothing more to read without a terminal.
			}
		case err != nil:
			fmt.Fprintf(out, "%v Run ssh %s again.\n", err, hostName)
			return false
		default:
			return false
		}
	}
}

// readLine reads up to a newline one byte at a time, so input after the line
// stays on the channel for the command that runs next.
func readLine(r io.Reader, max int) (string, error) {
	var line []byte
	b := make([]byte, 1)
	for len(line) < max {
		n, err := r.Read(b)
		if n == 1 {
			if b[0] == '\n' {
				return string(line), nil
			}
			line = append(line, b[0])
		}
		if err != nil {
			if err == io.EOF && len(line) > 0 {
				return string(line), nil
			}
			return "", err
		}
	}
	return string(line), nil
}

// inputChannel lets the gateway watch a session's input without losing it:
// a read started by readAhead and still pending when the gateway hands the
// channel on is answered to the next Read.
type inputChannel struct {
	ssh.Channel
	inflight chan readResult
	// pushback is input read while waiting that the next Read returns
	// first, ahead of a read still in flight.
	pushback []byte
}

type readResult struct {
	data []byte
	err  error
}

func (c *inputChannel) readAhead() <-chan readResult {
	c.inflight = make(chan readResult, 1)
	go func(result chan<- readResult) {
		buf := make([]byte, 256)
		n, err := c.Channel.Read(buf)
		result <- readResult{buf[:n], err}
	}(c.inflight)
	return c.inflight
}

func (c *inputChannel) Read(p []byte) (int, error) {
	if len(c.pushback) > 0 {
		n := copy(p, c.pushback)
		c.pushback = c.pushback[n:]
		return n, nil
	}
	if c.inflight != nil {
		got := <-c.inflight
		c.inflight = nil
		// Typing that arrived while waiting was meant for what came next.
		n := copy(p, got.data)
		if n < len(got.data) {
			c.inflight = make(chan readResult, 1)
			c.inflight <- readResult{got.data[n:], got.err}
			return n, nil
		}
		return n, got.err
	}
	return c.Channel.Read(p)
}

// fingerprintOf names the key the session signed in with, or the unknown one
// it proved it holds, for the logs; never the key itself.
func fingerprintOf(conn *ssh.ServerConn) string {
	line := conn.Permissions.Extensions["public_key"]
	if line == "" {
		line = conn.Permissions.Extensions["unknown_key"]
	}
	if key, _, _, _, err := ssh.ParseAuthorizedKey([]byte(line)); err == nil {
		return ssh.FingerprintSHA256(key)
	}
	return "none"
}

func remoteIP(conn ssh.ConnMetadata) string {
	if addr, ok := conn.RemoteAddr().(*net.TCPAddr); ok {
		return addr.IP.String()
	}
	return ""
}

func ask(t *term.Terminal, prompt string) (string, error) {
	t.SetPrompt(prompt)
	defer t.SetPrompt("")
	return t.ReadLine()
}

// create makes a sandbox in account, or for a repository without one, in
// whichever of the member's accounts has a project connected to it.
func (g *gateway) create(ctx context.Context, key, account, platform, name, repository string, out io.Writer, channel ssh.Channel, pty bool) (sandbox, error) {
	if account == "" {
		fmt.Fprintf(out, "Creating a %s sandbox for %s...\n", platform, repository)
	} else {
		fmt.Fprintf(out, "Creating a %s sandbox in %s...\n", platform, account)
	}
	var created struct {
		Sandbox sandbox `json:"sandbox"`
	}
	values := map[string]string{"account": account, "platform": platform}
	if name != "" {
		values["name"] = name
	}
	if repository != "" {
		values["repository"] = repository
	}
	if err := g.interactive(ctx, "create", key, values, &created, channel, pty); err != nil {
		var refusal *controlError
		switch {
		case errors.As(err, &refusal) && refusal.Code == "repository_not_connected" && account == "":
			fmt.Fprintf(out, "No Tuist project you can reach is connected to %s. For a protected organization, use new --account <org> --repository %s in the lobby.\n", repository, repository)
		case errors.As(err, &refusal) && refusal.Code == "repository_not_connected":
			fmt.Fprintf(out, "No Tuist project of %s is connected to %s. Connect one under Project settings > Integrations, or leave out --account to use the organization that has one.\n", account, repository)
		default:
			fmt.Fprintf(out, "Could not create it: %v\n", err)
		}
		return sandbox{}, err
	}
	fmt.Fprintf(out, "Created %s in %s. Next time: ssh %s+%s@%s\n", created.Sandbox.ID, created.Sandbox.Account, created.Sandbox.Account, target(created.Sandbox), hostName)
	// A connected repository without a ready prebuild still gets a bare
	// sandbox, as the API makes; say so instead of leaving the member to
	// look for a checkout.
	mac := created.Sandbox.Platform == "macos"
	switch {
	case repository != "" && created.Sandbox.Repository != "" && mac:
		_, base, _ := strings.Cut(created.Sandbox.Repository, "/")
		fmt.Fprintf(out, "%s is in ~/work/%s; on a first Mac for it, the clone and prebuild finish before your first command runs.\n", created.Sandbox.Repository, base)
	case repository != "" && created.Sandbox.Repository != "":
		fmt.Fprintf(out, "%s is in /workspace/amp/repo, set up by its [sandbox.linux] prebuild.\n", created.Sandbox.Repository)
	case repository != "" && mac:
		fmt.Fprintf(out, "%s has no [sandbox.macos] prebuild in its tuist.toml, so this Mac has no checkout.\n", repository)
	case repository != "":
		fmt.Fprintf(out, "%s has no ready [sandbox.linux] prebuild, so this sandbox has no checkout. If its tuist.toml has one, it is building now; try again in a few minutes.\n", repository)
	}
	return created.Sandbox, nil
}

// hostName is what help text tells members to ssh to.
var hostName = func() string {
	if h := os.Getenv("SSH_HOST"); h != "" {
		return h
	}
	return "tuist.run"
}()

// lobby serves `ssh tuist.run`: one command when the client gave one, a
// prompt otherwise.
func (g *gateway) lobby(ctx context.Context, conn *ssh.ServerConn, key string, channel ssh.Channel, req *request, out *lineWriter) int {
	if req.command != "" {
		return g.lobbyCommand(ctx, conn, key, strings.Fields(req.command), channel, req, out)
	}
	if !req.pty {
		return g.lobbyCommand(ctx, conn, key, []string{"help"}, channel, req, out)
	}
	t := term.NewTerminal(channel, "tuist.run> ")
	out = &lineWriter{w: t, crlf: false}
	if handle := conn.Permissions.Extensions["handle"]; handle != "" {
		fmt.Fprintf(out, "Signed in as %s. Type help for commands.\n", handle)
	} else {
		fmt.Fprintln(out, "Signed in. Use ssh <org>+<name or id> to connect or new --account <org> to create a sandbox. Type help for commands.")
	}
	code := 0
	for {
		line, err := t.ReadLine()
		if err != nil {
			return code
		}
		args := strings.Fields(line)
		if len(args) == 0 {
			continue
		}
		if args[0] == "exit" || args[0] == "quit" {
			return 0
		}
		if args[0] == "ssh" {
			// Hand the channel to the sandbox; the lobby ends with it.
			if len(args) != 2 {
				fmt.Fprintln(out, "usage: ssh <org>+<name or id>")
				continue
			}
			var resolved struct {
				Result  string  `json:"result"`
				Sandbox sandbox `json:"sandbox"`
			}
			// Take the form `new` and `ls` print for the shell too: <id>@host.
			target, _, _ := strings.Cut(args[1], "@")
			if err := g.interactive(ctx, "resolve", key, map[string]string{"target": targetOf(target)}, &resolved, channel, true); err != nil || resolved.Result != "sandbox" {
				fmt.Fprintf(out, "%s\n", orMessage(err, "No sandbox matches that. Try ssh <org>+<name or id>."))
				continue
			}
			return g.attach(ctx, key, resolved.Sandbox.ID, target, channel, req, &lineWriter{w: channel, crlf: true})
		}
		code = g.lobbyCommand(ctx, conn, key, args, channel, req, out)
	}
}

// sshConfigCommand prints the ~/.ssh/config rule behind `ssh <name>.<host>`.
func sshConfigCommand() string {
	if hostName == "tuist.run" {
		return "tuist sandbox ssh-config"
	}
	return "tuist sandbox ssh-config --host " + hostName
}

// The CLI marks qualified hostnames with a leading + (User +%n). A direct
// username like team+build.tuist.run names a guest literally called build.tuist.run.
func targetOf(user string) string {
	if hostname, marked := strings.CutPrefix(user, "+"); marked {
		if target, ok := strings.CutSuffix(hostname, "."+hostName); ok && strings.Contains(target, "+") {
			return target
		}
	}
	if strings.Contains(user, "+") {
		return user
	}
	return strings.TrimSuffix(user, "."+hostName)
}

// target is what members type to reach the sandbox: its name, else its id prefix.
func target(s sandbox) string {
	if s.Name != "" {
		return s.Name
	}
	return short(s.ID)
}

// short is the id prefix members type.
func short(id string) string {
	if len(id) > 8 {
		return id[:8]
	}
	return id
}

func orMessage(err error, fallback string) string {
	if err != nil {
		return err.Error()
	}
	return fallback
}

func (g *gateway) lobbyCommand(ctx context.Context, conn *ssh.ServerConn, key string, args []string, channel ssh.Channel, req *request, out *lineWriter) int {
	asJSON := false
	var rest []string
	for _, arg := range args {
		if arg == "--json" {
			asJSON = true
		} else {
			rest = append(rest, arg)
		}
	}
	if len(rest) == 0 {
		rest = []string{"help"}
	}
	switch rest[0] {
	case "login":
		if len(rest) != 2 {
			fmt.Fprintln(out, "usage: login <org>")
			return 1
		}
		if err := g.interactive(ctx, "login", key, map[string]string{"account": rest[1]}, nil, channel, req.pty); err != nil {
			fmt.Fprintln(out, err)
			return 1
		}
		fmt.Fprintln(out, "Signed in for this SSH connection.")
		return 0
	case "ls", "list":
		var listed struct {
			Sandboxes []sandbox `json:"sandboxes"`
		}
		if err := g.control(ctx, "list", key, nil, &listed); err != nil {
			fmt.Fprintf(out, "%v\n", err)
			return 1
		}
		if asJSON {
			if listed.Sandboxes == nil {
				listed.Sandboxes = []sandbox{}
			}
			_ = json.NewEncoder(out).Encode(listed.Sandboxes)
			return 0
		}
		if len(listed.Sandboxes) == 0 {
			fmt.Fprintln(out, "No sandboxes yet. Create one with: new --account <org>")
			return 0
		}
		fmt.Fprintf(out, "%-10s %-24s %-20s %-7s %-9s\n", "ID", "NAME", "ACCOUNT", "OS", "STATE")
		for _, s := range listed.Sandboxes {
			fmt.Fprintf(out, "%-10s %-24s %-20s %-7s %-9s\n", short(s.ID), cmp.Or(s.Name, "-"), s.Account, s.Platform, s.State)
		}
		fmt.Fprintf(out, "\nConnect with: ssh <org>+<name or id>@%s\n", hostName)
		return 0
	case "new":
		account, platform, name, repository := "", "linux", "", ""
		for i := 1; i < len(rest); i++ {
			switch {
			case rest[i] == "--macos":
				platform = "macos"
			case rest[i] == "--name" && i+1 < len(rest):
				name = rest[i+1]
				i++
			case strings.HasPrefix(rest[i], "--name="):
				name = strings.TrimPrefix(rest[i], "--name=")
			case rest[i] == "--repository" && i+1 < len(rest):
				repository = rest[i+1]
				i++
			case strings.HasPrefix(rest[i], "--repository="):
				repository = strings.TrimPrefix(rest[i], "--repository=")
			case rest[i] == "--account" && i+1 < len(rest):
				account = rest[i+1]
				i++
			case strings.HasPrefix(rest[i], "--account="):
				account = strings.TrimPrefix(rest[i], "--account=")
			}
		}
		// Without --account, a repository picks the account that connects
		// it, and anything else goes to the member's personal account.
		if account == "" && conn.Permissions.Extensions["handle"] == "" {
			fmt.Fprintln(out, "Choose an organization with --account <org>.")
			return 1
		}
		if account == "" && repository == "" {
			account = conn.Permissions.Extensions["handle"]
		}
		created, err := g.create(ctx, key, account, platform, name, repository, out, channel, req.pty)
		if err != nil {
			return 1
		}
		if asJSON {
			_ = json.NewEncoder(out).Encode(created)
		}
		return 0
	case "whoami":
		var who struct {
			Handle   string   `json:"handle"`
			Accounts []string `json:"accounts"`
		}
		if err := g.control(ctx, "authenticate", key, nil, &who); err != nil {
			fmt.Fprintf(out, "%v\n", err)
			return 1
		}
		if asJSON {
			_ = json.NewEncoder(out).Encode(who)
			return 0
		}
		fmt.Fprintf(out, "%s (sandboxes in: %s)\n", cmp.Or(who.Handle, "Signed in"), cmp.Or(strings.Join(who.Accounts, ", "), "none"))
		return 0
	case "ssh-key":
		return g.sshKeyCommand(key, rest[1:], asJSON, channel, req, out)
	case "help":
		fmt.Fprintf(out, "Commands:\n"+
			"  ls [--json]                          your accessible sandboxes\n"+
			"  login <org>                          sign in to a protected organization\n"+
			"  new --account <org> [--macos] [--name <name>]\n"+
			"      [--repository <owner/name>]      create a sandbox; a repository gives\n"+
			"                                       one with it cloned and prebuilt\n"+
			"  ssh <org>+<name or id>               open a shell in one (interactive only)\n"+
			"  whoami                               who your key signs you in as\n"+
			"  ssh-key ls [--json]                  the SSH keys on your profile\n"+
			"  ssh-key rm <fingerprint or name>     remove a key\n"+
			"\nOr connect directly:\n"+
			"  ssh <org>+<name or id>@%[1]s  select an organization, signing in if needed\n"+
			"  ssh <org>+<name or id>.%[1]s  with `User +%%n` from `%[2]s` (OpenSSH 10+)\n", hostName, sshConfigCommand())
		if conn.Permissions.Extensions["handle"] != "" {
			fmt.Fprintf(out, "  ssh <name or id prefix>@%[1]s  that sandbox, resumed if paused\n"+
				"  ssh <org>@%[1]s                the organization's newest sandbox\n"+
				"  ssh <name or id prefix>.%[1]s  with the same SSH config\n", hostName)
		}
		return 0
	}
	// Members try shell commands here first; say where those run instead.
	if req.command != "" {
		fmt.Fprintf(out, "Unknown command %q. %[2]s runs sandbox commands, not a shell. To run it in a sandbox:\n"+
			"  ssh <org>+<id>@%[2]s %[3]s\n"+
			"(ssh %[2]s ls lists your sandboxes.)\n", rest[0], hostName, req.command)
	} else {
		fmt.Fprintf(out, "Unknown command %q. This prompt manages your sandboxes; it is not a shell.\n"+
			"Open a shell in one with: ssh <org>+<id> (ls lists them, new creates one, help shows more)\n", rest[0])
	}
	return 1
}

func (g *gateway) sshKeyCommand(key string, args []string, asJSON bool, channel ssh.Channel, req *request, out io.Writer) int {
	ctx := context.Background()
	sub := "ls"
	if len(args) > 0 {
		sub, args = args[0], args[1:]
	}
	switch sub {
	case "ls", "list":
		var listed struct {
			Keys []struct {
				Name        string  `json:"name"`
				Fingerprint string  `json:"fingerprint"`
				Type        string  `json:"type"`
				AddedAt     string  `json:"added_at"`
				LastUsedAt  *string `json:"last_used_at"`
				Current     bool    `json:"current"`
			} `json:"keys"`
		}
		if err := g.control(ctx, "keys", key, nil, &listed); err != nil {
			fmt.Fprintf(out, "%v\n", err)
			return 1
		}
		if asJSON {
			_ = json.NewEncoder(out).Encode(listed.Keys)
			return 0
		}
		for _, k := range listed.Keys {
			marker := " "
			if k.Current {
				marker = "*"
			}
			fmt.Fprintf(out, "%s %-24s %-12s %s\n", marker, k.Name, k.Type, k.Fingerprint)
		}
		fmt.Fprintf(out, "\n* the key this session signed in with\n")
		return 0
	case "add":
		line := strings.Join(args, " ")
		if line == "" && !req.pty && req.command != "" {
			// `ssh tuist.run ssh-key add < key.pub`
			data, _ := io.ReadAll(io.LimitReader(channel, 16<<10))
			line = strings.TrimSpace(string(data))
		}
		if line == "" {
			fmt.Fprintf(out, "usage: ssh-key add <public key>, or: ssh %s ssh-key add < ~/.ssh/id_ed25519.pub\n", hostName)
			return 1
		}
		// Added at once: the new key takes the sign-in of the key this
		// session signed in with, so it reaches no more than that key.
		var added struct {
			Name        string `json:"name"`
			Fingerprint string `json:"fingerprint"`
		}
		if err := g.control(ctx, "add_key", key, map[string]string{"new_public_key": line}, &added); err != nil {
			fmt.Fprintf(out, "%v\n", err)
			return 1
		}
		if asJSON {
			_ = json.NewEncoder(out).Encode(added)
			return 0
		}
		fmt.Fprintf(out, "Added %s (%s).\n", added.Name, added.Fingerprint)
		return 0
	case "rm", "remove":
		if len(args) != 1 {
			fmt.Fprintf(out, "usage: ssh-key rm <fingerprint or name>\n")
			return 1
		}
		var removed struct {
			Name        string `json:"name"`
			Fingerprint string `json:"fingerprint"`
		}
		if err := g.control(ctx, "remove_key", key, map[string]string{"key": args[0]}, &removed); err != nil {
			fmt.Fprintf(out, "%v\n", err)
			return 1
		}
		fmt.Fprintf(out, "Removed %s (%s).\n", removed.Name, removed.Fingerprint)
		return 0
	}
	fmt.Fprintf(out, "usage: ssh-key ls | add [<public key>] | rm <fingerprint or name>\n")
	return 1
}

// attach opens a terminal in the sandbox and carries the session there
// until either side ends it. via is what the member typed to reach it,
// which the server logs with their address and whether they forward their
// agent.
func (g *gateway) attach(ctx context.Context, key, id, via string, channel ssh.Channel, req *request, out io.Writer) int {
	if req.pty {
		fmt.Fprintf(out, "Connecting to %s...\n", short(id))
	}
	values := map[string]string{"id": id, "target": via, "client_ip": req.clientIP}
	if req.agent != nil {
		values["agent_forwarding"] = "true"
	}
	var signer ssh.Signer
	// A macOS guest takes the session through its own sshd with a key made
	// here for this session alone; the server installs its public half.
	_, private, _ := ed25519.GenerateKey(rand.Reader)
	signer, _ = ssh.NewSignerFromKey(private)
	values["session_public_key"] = keyLine(signer.PublicKey())
	var target connection
	if err := g.control(ctx, "connect", key, values, &target); err != nil {
		fmt.Fprintf(out, "Could not connect: %v\n", err)
		return 1
	}
	ctx, cancel := context.WithCancelCause(ctx)
	defer cancel(nil)
	go g.keepAlive(ctx, cancel, key, id)
	var code int
	var err error
	switch target.Kind {
	case "pty":
		if req.agent != nil {
			fmt.Fprintf(channel.Stderr(), "SSH agent forwarding works with macOS sandboxes only; this session has no agent.\r\n")
		}
		code, err = attachPTY(ctx, target, channel, req)
	case "ssh":
		code, err = attachSSH(ctx, target, signer, channel, req)
	default:
		err = fmt.Errorf("unsupported sandbox connection %q", target.Kind)
	}
	if ctx.Err() != nil {
		// The guest relay is closed before a slow client can block stderr.
		fmt.Fprintf(channel.Stderr(), "\r\nAccess to this sandbox ended: %v\r\n", context.Cause(ctx))
		return 255
	}
	if err != nil {
		fmt.Fprintf(out, "\nConnection to %s ended: %v\n", short(id), err)
		return 255
	}
	return code
}

// keepAlive rechecks access every few minutes, so removing the key or
// leaving the account ends open sessions, and keeps the sandbox from the
// idle pause. Allow two transient failures, but never let a stalled control
// request or blocked stderr keep a shell or port open beyond its lease.
func (g *gateway) keepAlive(ctx context.Context, cancel context.CancelCauseFunc, key, id string) {
	ticker := time.NewTicker(g.keepalive)
	defer ticker.Stop()
	unavailable := errors.New("could not verify access; reconnect to try again")
	lease := time.AfterFunc(4*g.keepalive, func() { cancel(unavailable) })
	defer lease.Stop()
	failures := 0
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			var refusal *controlError
			err := g.control(ctx, "keepalive", key, map[string]string{"id": id}, nil)
			if err == nil {
				lease.Reset(4 * g.keepalive)
				failures = 0
				continue
			}
			if !errors.As(err, &refusal) || refusal.Status >= 500 || refusal.Status == http.StatusTooManyRequests {
				failures++
				if failures < 3 {
					continue
				}
				err = unavailable
			}
			cancel(err)
			return
		}
	}
}

// attachPTY carries the session over sandboxd's direct endpoint as PTY
// frames. A command from a client without a terminal runs on plain pipes, as
// under sshd, so its stdout and stderr stay apart and its stdin is not
// echoed; nodes and guests that predate X-Tuist-Pty-Pipes ignore it and run
// the command on a terminal.
func attachPTY(ctx context.Context, target connection, channel ssh.Channel, req *request) (int, error) {
	conn, err := (&net.Dialer{Timeout: 10 * time.Second}).DialContext(ctx, "tcp", net.JoinHostPort(target.RelayHost, strconv.Itoa(target.RelayPort)))
	if err != nil {
		return 0, err
	}
	defer conn.Close()
	go func() { <-ctx.Done(); conn.Close() }()
	headers := "GET /v1/pty HTTP/1.1\r\nHost: sandboxd\r\nConnection: Upgrade\r\nUpgrade: tuist-pty\r\nAuthorization: Ticket " + target.Ticket + "\r\n"
	if req.term != "" && !strings.ContainsAny(req.term, "\r\n") && len(req.term) <= 64 {
		headers += "X-Tuist-Pty-Term: " + req.term + "\r\n"
	}
	if req.rows > 0 && req.cols > 0 && req.rows < 1<<16 && req.cols < 1<<16 {
		headers += fmt.Sprintf("X-Tuist-Pty-Size: %dx%d\r\n", req.rows, req.cols)
	}
	if req.command != "" {
		headers += "X-Tuist-Pty-Command: " + base64.RawURLEncoding.EncodeToString([]byte(req.command)) + "\r\n"
		if !req.pty {
			headers += "X-Tuist-Pty-Pipes: true\r\n"
		}
	}
	_ = conn.SetDeadline(time.Now().Add(30 * time.Second))
	if _, err := io.WriteString(conn, headers+"\r\n"); err != nil {
		return 0, err
	}
	reader := bufio.NewReader(conn)
	res, err := http.ReadResponse(reader, nil)
	if err != nil {
		return 0, err
	}
	res.Body.Close()
	if res.StatusCode != http.StatusSwitchingProtocols {
		return 0, fmt.Errorf("the node refused the terminal (%s)", res.Status)
	}
	_ = conn.SetDeadline(time.Time{})

	var writeMu sync.Mutex
	send := func(typ byte, payload []byte) error {
		writeMu.Lock()
		defer writeMu.Unlock()
		return writeFrame(conn, typ, payload)
	}
	go func() {
		buf := make([]byte, 32<<10)
		for {
			n, err := channel.Read(buf)
			if n > 0 && send(ptyData, buf[:n]) != nil {
				return
			}
			if err != nil {
				_ = send(ptyEOF, nil)
				return
			}
		}
	}()
	go func() {
		for {
			select {
			case <-ctx.Done():
				return
			case size := <-req.resizes:
				var payload [4]byte
				binary.BigEndian.PutUint16(payload[:], uint16(size[0]))
				binary.BigEndian.PutUint16(payload[2:], uint16(size[1]))
				_ = send(ptyResize, payload[:])
			case name := <-req.signals:
				if number, ok := signalNumbers[name]; ok {
					_ = send(ptySignal, []byte{number})
				}
			}
		}
	}()
	for {
		typ, payload, err := readFrame(reader)
		if err != nil {
			return 0, errors.New("the sandbox closed the terminal")
		}
		switch typ {
		case ptyData:
			if _, err := channel.Write(payload); err != nil {
				return 0, nil
			}
		case ptyStderr:
			if _, err := channel.Stderr().Write(payload); err != nil {
				return 0, nil
			}
		case ptyExit:
			if len(payload) != 4 {
				return 0, errors.New("malformed exit frame")
			}
			return int(int32(binary.BigEndian.Uint32(payload))), nil
		}
	}
}

// RFC 4254 signal names, Linux numbers.
var signalNumbers = map[string]byte{"HUP": 1, "INT": 2, "QUIT": 3, "KILL": 9, "USR1": 10, "USR2": 12, "TERM": 15}

func writeFrame(w io.Writer, typ byte, payload []byte) error {
	frame := make([]byte, 5+len(payload))
	frame[0] = typ
	binary.BigEndian.PutUint32(frame[1:5], uint32(len(payload)))
	copy(frame[5:], payload)
	_, err := w.Write(frame)
	return err
}

func readFrame(r io.Reader) (byte, []byte, error) {
	var header [5]byte
	if _, err := io.ReadFull(r, header[:]); err != nil {
		return 0, nil, err
	}
	size := binary.BigEndian.Uint32(header[1:])
	if size > maxFrame {
		return 0, nil, errors.New("frame too large")
	}
	payload := make([]byte, size)
	_, err := io.ReadFull(r, payload)
	return header[0], payload, err
}

// attachSSH carries the session to a macOS guest's sshd through the port
// relay, as the guest user the server installed the session's own key for
// (`admin` from servers that don't say).
func attachSSH(ctx context.Context, target connection, signer ssh.Signer, channel ssh.Channel, req *request) (int, error) {
	raw, err := (&net.Dialer{Timeout: 10 * time.Second}).DialContext(ctx, "tcp", net.JoinHostPort(target.RelayHost, strconv.Itoa(target.RelayPort)))
	if err != nil {
		return 0, err
	}
	defer raw.Close()
	go func() { <-ctx.Done(); raw.Close() }()
	if _, err := fmt.Fprintf(raw, "tuist-port-ticket %s\n", target.Ticket); err != nil {
		return 0, err
	}
	config := &ssh.ClientConfig{
		User: cmp.Or(target.User, "admin"),
		Auth: []ssh.AuthMethod{ssh.PublicKeys(signer)},
		// The relay ticket is what authenticates the guest: only that
		// sandbox's host accepted it, for its own loopback port 22.
		HostKeyCallback: ssh.InsecureIgnoreHostKey(), //nolint:gosec
		Timeout:         30 * time.Second,
	}
	sshConn, chans, reqs, err := ssh.NewClientConn(raw, "sandbox", config)
	if err != nil {
		return 0, fmt.Errorf("the guest refused the session: %w", err)
	}
	client := ssh.NewClient(sshConn, chans, reqs)
	defer client.Close()
	// Before the session asks for it, so no agent channel is refused.
	var agents <-chan ssh.NewChannel
	if req.agent != nil {
		agents = client.HandleChannelOpen("auth-agent@openssh.com")
		go forwardAgent(agents, req.agent)
	}
	session, err := client.NewSession()
	if err != nil {
		return 0, err
	}
	defer session.Close()
	if agents != nil {
		// sshd then sets SSH_AUTH_SOCK in the session. A guest that refuses
		// still gets its shell, as with ssh -A to any server.
		_, _ = session.SendRequest("auth-agent-req@openssh.com", true, nil)
	}
	if req.pty {
		if err := session.RequestPty(req.term, int(req.rows), int(req.cols), ssh.TerminalModes{}); err != nil {
			return 0, err
		}
	}
	session.Stdin, session.Stdout, session.Stderr = channel, channel, channel.Stderr()
	if req.command != "" {
		err = session.Start(req.command)
	} else {
		err = session.Shell()
	}
	if err != nil {
		return 0, err
	}
	go func() {
		for {
			select {
			case <-ctx.Done():
				return
			case size := <-req.resizes:
				_ = session.WindowChange(int(size[0]), int(size[1]))
			case name := <-req.signals:
				_ = session.Signal(ssh.Signal(name))
			}
		}
	}()
	err = session.Wait()
	var exit *ssh.ExitError
	if errors.As(err, &exit) {
		return exit.ExitStatus(), nil
	}
	return 0, err
}

// forward carries one `ssh -L` connection to a port on the sandbox's own
// loopback, resuming the sandbox first. The server checks the key and the
// member's access for each one, and keepAlive while it is open. It never
// dials another host, so a sandbox is no way into the network around it.
// open holds one slot per forward of this client connection.
func (g *gateway) forward(ctx context.Context, conn *ssh.ServerConn, next ssh.NewChannel, open chan struct{}) {
	var to struct {
		Host       string
		Port       uint32
		OriginHost string
		OriginPort uint32
	}
	started := time.Now()
	refuse := func(reason ssh.RejectionReason, message string) {
		log.Printf("forward from %s refused after %s: key=%s target=%q to=%q port=%d: %s", conn.RemoteAddr(), time.Since(started).Round(time.Millisecond), fingerprintOf(conn), conn.User(), to.Host, to.Port, message)
		_ = next.Reject(reason, message)
	}
	if err := ssh.Unmarshal(next.ExtraData(), &to); err != nil {
		refuse(ssh.ConnectionFailed, "malformed forward")
		return
	}
	if to.Host != "localhost" && to.Host != "127.0.0.1" && to.Host != "::1" {
		refuse(ssh.Prohibited, "only the sandbox's own ports can be forwarded, such as -L 8080:localhost:8080")
		return
	}
	key := conn.Permissions.Extensions["public_key"]
	if key == "" {
		refuse(ssh.Prohibited, "add this key to your Tuist profile first: ssh "+hostName)
		return
	}
	select {
	case open <- struct{}{}:
		defer func() { <-open }()
	default:
		refuse(ssh.ResourceShortage, fmt.Sprintf("this connection already has %d forwards open", maxForwards))
		return
	}
	var target connection
	values := map[string]string{"target": targetOf(conn.User()), "port": strconv.Itoa(int(to.Port)), "client_ip": remoteIP(conn)}
	if err := g.control(ctx, "forward", key, values, &target); err != nil {
		refuse(ssh.ConnectionFailed, err.Error())
		return
	}
	raw, err := (&net.Dialer{Timeout: 10 * time.Second}).DialContext(ctx, "tcp", net.JoinHostPort(target.RelayHost, strconv.Itoa(target.RelayPort)))
	if err != nil {
		refuse(ssh.ConnectionFailed, "the sandbox's port relay is unavailable")
		return
	}
	defer raw.Close()
	if _, err := fmt.Fprintf(raw, "tuist-port-ticket %s\n", target.Ticket); err != nil {
		refuse(ssh.ConnectionFailed, "the sandbox's port relay is unavailable")
		return
	}
	channel, reqs, err := next.Accept()
	if err != nil {
		return
	}
	defer channel.Close()
	opened := time.Now()
	defer func() {
		log.Printf("forward from %s closed after %s: key=%s sandbox=%s port=%d", conn.RemoteAddr(), time.Since(opened).Round(time.Millisecond), fingerprintOf(conn), target.Sandbox.ID, to.Port)
	}()
	ctx, cancel := context.WithCancelCause(ctx)
	defer cancel(nil)
	go func() { <-ctx.Done(); raw.Close() }()
	// The requests end when the client closes the channel, which its reads
	// cannot tell from a half-close.
	go func() { ssh.DiscardRequests(reqs); cancel(nil) }()
	go g.keepAlive(ctx, cancel, key, target.Sandbox.ID)
	go func() {
		_, _ = io.Copy(raw, channel)
		if half, ok := raw.(interface{ CloseWrite() error }); ok {
			_ = half.CloseWrite()
		}
	}()
	// The port closing its end ends the connection: a Linux guest's relay
	// closes both directions then.
	_, _ = io.Copy(channel, raw)
	_ = channel.CloseWrite()
}

// forwardAgent carries each agent channel the guest's sshd opens, one per
// process that talks to SSH_AUTH_SOCK, to a new agent channel on the
// member's connection, which their ssh client answers from their agent.
func forwardAgent(guest <-chan ssh.NewChannel, member ssh.Conn) {
	for opened := range guest {
		go func() {
			down, downReqs, err := member.OpenChannel("auth-agent@openssh.com", nil)
			if err != nil {
				_ = opened.Reject(ssh.ConnectionFailed, "the client has no agent")
				return
			}
			go ssh.DiscardRequests(downReqs)
			up, upReqs, err := opened.Accept()
			if err != nil {
				down.Close()
				return
			}
			go ssh.DiscardRequests(upReqs)
			done := make(chan struct{})
			go func() {
				_, _ = io.Copy(down, up)
				_ = down.CloseWrite()
				close(done)
			}()
			_, _ = io.Copy(up, down)
			_ = up.CloseWrite()
			<-done
			up.Close()
			down.Close()
		}()
	}
}

// lineWriter turns \n into \r\n for a client terminal in raw mode.
type lineWriter struct {
	w    io.Writer
	crlf bool
}

func (l *lineWriter) Write(p []byte) (int, error) {
	if !l.crlf {
		return l.w.Write(p)
	}
	if _, err := l.w.Write(bytes.ReplaceAll(p, []byte("\n"), []byte("\r\n"))); err != nil {
		return 0, err
	}
	return len(p), nil
}
