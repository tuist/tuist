package main

import (
	"bufio"
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"
	"golang.org/x/crypto/ssh/agent"
)

func newSigner(t *testing.T) ssh.Signer {
	t.Helper()
	_, private, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	signer, err := ssh.NewSignerFromKey(private)
	if err != nil {
		t.Fatal(err)
	}
	return signer
}

// fakeControl answers the gateway's control calls for one known key and
// records what it was asked.
type fakeControl struct {
	unlinked   bool
	known      string
	relay      string
	calls      chan map[string]string
	keepalive  int
	authStatus int
	// unanswered are the statuses the keepalives after the first get, with
	// no body, before the member's access is gone.
	unanswered  []int
	stallChecks bool
	// approve makes link_status add the polled key, as a member confirming
	// the link page would.
	approve bool
	mu      sync.Mutex
	added   map[string]bool
	// mac answers connect as a macOS sandbox: through the relay to the
	// guest's sshd, with the session key the gateway sent.
	mac        bool
	sessionKey string
}

func (f *fakeControl) knows(key string) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	return key == f.known || f.added[key]
}

func (f *fakeControl) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Header.Get("Authorization") != "Bearer sa-token" {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	var body map[string]string
	_ = json.NewDecoder(r.Body).Decode(&body)
	if f.calls != nil {
		f.calls <- body
	}
	if f.authStatus != 0 {
		w.WriteHeader(f.authStatus)
		return
	}
	switch body["operation"] {
	case "link_start":
		_ = json.NewEncoder(w).Encode(map[string]string{"status": "pending", "code": "BCDF-GHJK", "url": "https://tuist.dev/auth/ssh/BCDFGHJK", "fingerprint": "SHA256:new"})
		return
	case "link_status":
		status := "pending"
		if f.approve {
			status = "approved"
		}
		_ = json.NewEncoder(w).Encode(map[string]string{"status": status})
		return
	case "link_confirm":
		// Only the code the approving page showed adds the key.
		if !f.approve || body["confirmation"] != "BCD-FGH" {
			w.WriteHeader(http.StatusUnprocessableEntity)
			_ = json.NewEncoder(w).Encode(map[string]string{"code": "invalid_confirmation", "message": "That is not the code the page showed."})
			return
		}
		f.mu.Lock()
		if f.added == nil {
			f.added = map[string]bool{}
		}
		f.added[body["public_key"]] = true
		f.mu.Unlock()
		_ = json.NewEncoder(w).Encode(map[string]string{"status": "added"})
		return
	}
	if body["operation"] == "keepalive" && f.stallChecks {
		<-r.Context().Done()
		return
	}
	if !f.knows(body["public_key"]) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	linux := sandbox{ID: "abcd1234-0000-0000-0000-000000000000", Account: "marek", Platform: "linux", State: "paused"}
	host, port, _ := net.SplitHostPort(f.relay)
	portNumber, _ := strconv.Atoi(port)
	answers := map[string]any{
		"authenticate": map[string]any{"handle": "marek", "accounts": []string{"marek", "tuist"}},
		"list":         map[string]any{"sandboxes": []sandbox{linux}},
		"resolve":      map[string]any{"result": "sandbox", "sandbox": linux},
		"create":       map[string]any{"sandbox": sandbox{ID: linux.ID, Name: "brisk-otter", Account: "marek", Platform: "linux", State: "running"}},
		"keys":         map[string]any{"keys": []map[string]any{{"name": "laptop", "fingerprint": "SHA256:abc", "type": "ssh-ed25519", "current": true}}},
		"remove_key":   map[string]string{"name": "laptop", "fingerprint": "SHA256:abc"},
		"connect":      connection{Kind: "pty", RelayHost: host, RelayPort: portNumber, Ticket: "ticket-1", Sandbox: linux},
	}
	if f.unlinked {
		answers["authenticate"] = map[string]any{"handle": "", "accounts": []string{"tuist"}}
	}
	if body["operation"] == "connect" && f.mac {
		f.mu.Lock()
		f.sessionKey = body["session_public_key"]
		f.mu.Unlock()
		answers["connect"] = connection{Kind: "ssh", RelayHost: host, RelayPort: portNumber, Ticket: "ticket-1", User: "runner", Sandbox: sandbox{ID: linux.ID, Account: "marek", Platform: "macos", State: "paused"}}
	}
	switch body["operation"] {
	case "create":
		// A project of tuist connects tuist/app, which has a prebuild for
		// both platforms, and tuist/bare, which has none.
		switch {
		case body["repository"] == "" || body["account"] == "tuist" && body["repository"] == "tuist/app":
		case (body["repository"] == "tuist/app" || body["repository"] == "tuist/bare") && body["account"] == "":
			prepared := map[string]string{"tuist/app": "tuist/app"}[body["repository"]]
			answers["create"] = map[string]any{"sandbox": sandbox{ID: linux.ID, Name: "brisk-otter", Account: "tuist", Platform: body["platform"], State: "running", Repository: prepared}}
		default:
			w.WriteHeader(http.StatusUnprocessableEntity)
			_ = json.NewEncoder(w).Encode(map[string]string{"code": "repository_not_connected", "message": "No project of the account is connected to this github.com repository."})
			return
		}
	case "add_key":
		w.WriteHeader(http.StatusForbidden)
		_ = json.NewEncoder(w).Encode(map[string]string{"code": "browser_required", "message": "Add keys at https://tuist.dev/."})
		return
	case "resolve":
		if body["target"] == "empty-org" {
			answers["resolve"] = map[string]any{"result": "none", "account": "empty-org"}
		} else if body["target"] != "abcd" {
			answers["resolve"] = map[string]any{"result": "lobby"}
		}
	case "forward":
		if body["target"] != "abcd" {
			w.WriteHeader(http.StatusNotFound)
			_ = json.NewEncoder(w).Encode(map[string]string{"code": "not_found", "message": "Sandbox not found."})
			return
		}
		answers["forward"] = connection{RelayHost: host, RelayPort: portNumber, Ticket: "port-" + body["port"], Sandbox: linux}
	case "keepalive":
		f.keepalive++
		if f.keepalive > 1 && f.keepalive <= 1+len(f.unanswered) {
			w.WriteHeader(f.unanswered[f.keepalive-2])
			return
		}
		if f.keepalive > 1 {
			w.WriteHeader(http.StatusNotFound)
			_ = json.NewEncoder(w).Encode(map[string]string{"code": "not_found", "message": "Sandbox not found."})
			return
		}
		answers["keepalive"] = map[string]any{}
	}
	_ = json.NewEncoder(w).Encode(answers[body["operation"]])
}

// fakePTY plays sandboxd's GET /v1/pty: it checks the upgrade and ticket,
// reports the terminal it was asked for, echoes data frames, and exits
// with the code the command names.
func fakePTY(t *testing.T, hold bool) string {
	t.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go func() {
				defer conn.Close()
				reader := bufio.NewReader(conn)
				req, err := http.ReadRequest(reader)
				if err != nil || req.URL.Path != "/v1/pty" || req.Header.Get("Upgrade") != "tuist-pty" || req.Header.Get("Authorization") != "Ticket ticket-1" {
					_, _ = conn.Write([]byte("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n"))
					return
				}
				_, _ = conn.Write([]byte("HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: tuist-pty\r\n\r\n"))
				command, _ := base64.RawURLEncoding.DecodeString(req.Header.Get("X-Tuist-Pty-Command"))
				_ = writeFrame(conn, ptyData, []byte("term="+req.Header.Get("X-Tuist-Pty-Term")+" size="+req.Header.Get("X-Tuist-Pty-Size")+" cmd="+string(command)+"\n"))
				if req.Header.Get("X-Tuist-Pty-Pipes") == "true" {
					_ = writeFrame(conn, ptyStderr, []byte("piped\n"))
				}
				if hold {
					// Stay open until the gateway hangs up.
					for {
						if _, _, err := readFrame(reader); err != nil {
							return
						}
					}
				}
				for {
					typ, payload, err := readFrame(reader)
					if err != nil {
						return
					}
					switch typ {
					case ptyData:
						_ = writeFrame(conn, ptyData, payload)
					case ptyEOF:
						code, _ := strconv.Atoi(strings.TrimPrefix(string(command), "exit "))
						var exit [4]byte
						binary.BigEndian.PutUint32(exit[:], uint32(code))
						_ = writeFrame(conn, ptyExit, exit[:])
						return
					}
				}
			}()
		}
	}()
	return listener.Addr().String()
}

func startGateway(t *testing.T, control http.Handler, keepalive time.Duration, options ...func(*gateway)) string {
	t.Helper()
	server := httptest.NewServer(control)
	t.Cleanup(server.Close)
	tokenFile := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(tokenFile, []byte("sa-token\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	g := &gateway{controlURL: server.URL, tokenFile: tokenFile, appURL: "https://tuist.dev", client: server.Client(), keepalive: keepalive, linkPoll: 20 * time.Millisecond}
	for _, option := range options {
		option(g)
	}
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	go func() { _ = g.serve(listener, newSigner(t)) }()
	return listener.Addr().String()
}

func dial(t *testing.T, addr, user string, signer ssh.Signer) *ssh.Client {
	t.Helper()
	client, err := ssh.Dial("tcp", addr, &ssh.ClientConfig{
		User: user,
		Auth: []ssh.AuthMethod{ssh.PublicKeys(signer), ssh.KeyboardInteractive(func(string, string, []string, []bool) ([]string, error) {
			return nil, nil
		})},
		HostKeyCallback: ssh.InsecureIgnoreHostKey(), //nolint:gosec
		Timeout:         5 * time.Second,
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { client.Close() })
	return client
}

func run(t *testing.T, client *ssh.Client, command, stdin string) (string, int) {
	t.Helper()
	session, err := client.NewSession()
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	session.Stdin = strings.NewReader(stdin)
	out, err := session.CombinedOutput(command)
	var exit *ssh.ExitError
	if errors.As(err, &exit) {
		return string(out), exit.ExitStatus()
	}
	if err != nil {
		t.Fatal(err)
	}
	return string(out), 0
}

func TestProtectedOrganizationUsesOnlyTheRequestingTransport(t *testing.T) {
	signer := newSigner(t)
	var confirmed atomic.Bool
	var transport string
	addr := startGateway(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var body map[string]string
		_ = json.NewDecoder(r.Body).Decode(&body)
		switch body["operation"] {
		case "authenticate":
			fmt.Fprint(w, `{"handle":"owner"}`)
		case "resolve":
			fmt.Fprint(w, `{"result":"lobby"}`)
		case "login":
			if body["interactive"] == "true" {
				transport = body["connection_token"]
			} else if confirmed.Load() && body["connection_token"] == transport {
				fmt.Fprint(w, `{}`)
				return
			}
			w.WriteHeader(403)
			fmt.Fprint(w, `{"code":"sign_in_required","url":"https://tuist.dev/auth/ssh/team/request","id":"request","account":"42"}`)
		case "confirm":
			if len(transport) < 32 || body["connection_token"] != transport || body["id"] != "request" || body["confirmation_token"] != "AABBCCDDEEFF" {
				t.Error("confirmation was not bound to the original transport and challenge")
			}
			confirmed.Store(true)
			fmt.Fprint(w, `{}`)
		default:
			t.Errorf("unexpected operation: %s", body["operation"])
		}
	}), time.Minute)
	client := dial(t, addr, "", signer)
	session, err := client.NewSession()
	if err != nil {
		t.Fatal(err)
	}
	if err := session.RequestPty("xterm", 24, 80, ssh.TerminalModes{}); err != nil {
		t.Fatal(err)
	}
	session.Stdin = strings.NewReader("AABBCCDDEEFF\r")
	out, err := session.CombinedOutput("login team")
	if err != nil || !confirmed.Load() || !strings.Contains(string(out), "https://tuist.dev/auth/ssh/team/request") || strings.Contains(string(out), "AABBCCDDEEFF") {
		t.Fatalf("interactive login: %v, %q", err, out)
	}
	if _, code := run(t, client, "login team", ""); code != 0 {
		t.Fatal("same transport was refused")
	}
	if _, code := run(t, dial(t, addr, "", signer), "login team", "AABBCCDDEEFF\r"); code == 0 {
		t.Fatal("second transport inherited confirmation or consumed stdin")
	}
}

func TestUnknownKeyWaitsForTheLinkThenContinues(t *testing.T) {
	member, stranger := newSigner(t), newSigner(t)
	calls := make(chan map[string]string, 32)
	addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey()), approve: true, calls: calls}, time.Minute)

	out, code := run(t, dial(t, addr, "", stranger), "ls --json", "BCD-FGH\n")
	if code != 0 || !strings.Contains(out, "https://tuist.dev/auth/ssh/BCDFGHJK") || !strings.Contains(out, "Key added.") || !strings.Contains(out, `"account":"marek"`) {
		t.Fatalf("code %d, output %q", code, out)
	}
	for len(calls) > 0 {
		if call := <-calls; call["operation"] == "link_start" && (call["public_key"] != keyLine(stranger.PublicKey()) || call["client_ip"] != "127.0.0.1") {
			t.Fatalf("link_start without the key or address: %v", call)
		}
	}
}

func TestApprovalWithoutTheConfirmationCodeAddsNothing(t *testing.T) {
	member, stranger := newSigner(t), newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), approve: true}
	addr := startGateway(t, control, time.Minute)

	// The browser approved, but this terminal cannot type the page's code.
	out, code := run(t, dial(t, addr, "", stranger), "ls --json", "WRONG1\n")
	if code == 0 || strings.Contains(out, "Key added.") || control.knows(keyLine(stranger.PublicKey())) {
		t.Fatalf("code %d, output %q", code, out)
	}
}

// ptyLinkSession signs in with an unknown key on a terminal and returns its
// stdin and output once it started.
func ptyLinkSession(t *testing.T, addr string, signer ssh.Signer) (*ssh.Session, io.WriteCloser, *syncBuffer) {
	t.Helper()
	session, err := dial(t, addr, "", signer).NewSession()
	if err != nil {
		t.Fatal(err)
	}
	if err := session.RequestPty("xterm", 24, 80, ssh.TerminalModes{}); err != nil {
		t.Fatal(err)
	}
	stdin, _ := session.StdinPipe()
	out := &syncBuffer{}
	session.Stdout = out
	if err := session.Start("ls --json"); err != nil {
		t.Fatal(err)
	}
	return session, stdin, out
}

type syncBuffer struct {
	mu sync.Mutex
	b  strings.Builder
}

func (s *syncBuffer) Write(p []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.Write(p)
}

func (s *syncBuffer) String() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.String()
}

func waitFor(t *testing.T, out *syncBuffer, text string) {
	t.Helper()
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
		if strings.Contains(out.String(), text) {
			return
		}
	}
	t.Fatalf("no %q in %q", text, out.String())
}

func TestTerminalRetypesAWrongConfirmationCode(t *testing.T) {
	member, stranger := newSigner(t), newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), approve: true}
	addr := startGateway(t, control, time.Minute)

	session, stdin, out := ptyLinkSession(t, addr, stranger)
	waitFor(t, out, "Code from the page: ")
	_, _ = stdin.Write([]byte("WRONG1\r"))
	waitFor(t, out, "That is not the code the page showed.")
	if control.knows(keyLine(stranger.PublicKey())) {
		t.Fatal("a wrong code added the key")
	}
	_, _ = stdin.Write([]byte("BCD-FGH\r"))
	waitFor(t, out, "Key added.")
	_ = stdin.Close()
	_ = session.Wait()
	if !control.knows(keyLine(stranger.PublicKey())) {
		t.Fatalf("key not added: %q", out.String())
	}
}

func TestCodeTypedBeforeTheApprovalIsSeenIsKept(t *testing.T) {
	member, stranger := newSigner(t), newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), approve: true}
	// The first poll comes long after the code is typed.
	addr := startGateway(t, control, time.Minute, func(g *gateway) { g.linkPoll = 300 * time.Millisecond })

	session, stdin, out := ptyLinkSession(t, addr, stranger)
	waitFor(t, out, "Waiting (Ctrl-C to cancel)")
	_, _ = stdin.Write([]byte("BCD-FGH\r"))
	waitFor(t, out, "Key added.")
	_ = stdin.Close()
	_ = session.Wait()
}

func TestCtrlCAtTheConfirmationPromptCancels(t *testing.T) {
	member, stranger := newSigner(t), newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), approve: true}
	addr := startGateway(t, control, time.Minute)

	session, stdin, out := ptyLinkSession(t, addr, stranger)
	waitFor(t, out, "Code from the page: ")
	_, _ = stdin.Write([]byte{3})
	if err := session.Wait(); err == nil || !strings.Contains(out.String(), "Cancelled.") || control.knows(keyLine(stranger.PublicKey())) {
		t.Fatalf("err %v, output %q", err, out.String())
	}
}

func TestReadLineLeavesTheRestOfTheInput(t *testing.T) {
	r := strings.NewReader("BCD-FGH\nnext command input")
	line, err := readLine(r, 64)
	rest, _ := io.ReadAll(r)
	if err != nil || line != "BCD-FGH" || string(rest) != "next command input" {
		t.Fatalf("line %q, err %v, rest %q", line, err, rest)
	}
}

func TestCtrlCCancelsTheLinkWait(t *testing.T) {
	member, stranger := newSigner(t), newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey())}
	addr := startGateway(t, control, time.Minute)

	conn := dial(t, addr, "", stranger)
	session, err := conn.NewSession()
	if err != nil {
		t.Fatal(err)
	}
	if err := session.RequestPty("xterm", 24, 80, ssh.TerminalModes{}); err != nil {
		t.Fatal(err)
	}
	stdin, _ := session.StdinPipe()
	var out strings.Builder
	session.Stdout = &out
	if err := session.Start("ls"); err != nil {
		t.Fatal(err)
	}
	// Ctrl-C while the link is pending cancels.
	time.Sleep(100 * time.Millisecond)
	_, _ = stdin.Write([]byte{3})
	if err := session.Wait(); err == nil || !strings.Contains(out.String(), "Cancelled.") {
		t.Fatalf("err %v, output %q", err, out.String())
	}
}

func TestClientWithoutThePrivateKeyCannotStartALink(t *testing.T) {
	member, stranger := newSigner(t), newSigner(t)
	calls := make(chan map[string]string, 32)
	addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey()), calls: calls}, time.Minute)

	// Offers the stranger's public key but signs with another key.
	forged := &forgedSigner{public: stranger.PublicKey(), signer: newSigner(t)}
	_, err := ssh.Dial("tcp", addr, &ssh.ClientConfig{User: "x", Auth: []ssh.AuthMethod{ssh.PublicKeys(forged)}, HostKeyCallback: ssh.InsecureIgnoreHostKey()})
	if err == nil {
		t.Fatal("signed in without the private key")
	}
	for len(calls) > 0 {
		if call := <-calls; call["operation"] == "link_start" {
			t.Fatalf("started a link: %v", call)
		}
	}
}

type forgedSigner struct {
	public ssh.PublicKey
	signer ssh.Signer
}

func (f *forgedSigner) PublicKey() ssh.PublicKey { return f.public }
func (f *forgedSigner) Sign(r io.Reader, data []byte) (*ssh.Signature, error) {
	return f.signer.Sign(r, data)
}

func TestLobbySSHKeyCommands(t *testing.T) {
	member, laptop := newSigner(t), newSigner(t)
	calls := make(chan map[string]string, 32)
	addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey()), calls: calls}, time.Minute)
	conn := dial(t, addr, "", member)

	if out, code := run(t, conn, "ssh-key ls", ""); code != 0 || !strings.Contains(out, "* laptop") {
		t.Fatalf("ls: code %d, output %q", code, out)
	}
	// Keys are added only in the browser.
	if out, code := run(t, conn, "ssh-key add", keyLine(laptop.PublicKey())+"\n"); code != 1 || !strings.Contains(out, "Add keys at") {
		t.Fatalf("add: code %d, output %q", code, out)
	}
	if out, code := run(t, conn, "ssh-key rm SHA256:abc", ""); code != 0 || !strings.Contains(out, "Removed laptop (SHA256:abc).") {
		t.Fatalf("rm: code %d, output %q", code, out)
	}
	for len(calls) > 0 {
		call := <-calls
		if call["operation"] == "add_key" && (call["public_key"] != keyLine(member.PublicKey()) || call["new_public_key"] != keyLine(laptop.PublicKey())) {
			t.Fatalf("add_key: %v", call)
		}
		// Adding from the lobby needs no browser link.
		if call["operation"] == "link_start" || call["operation"] == "link_status" {
			t.Fatalf("added through a link: %v", call)
		}
	}
}

func TestControlOutageIsNotReportedAsUnknownKey(t *testing.T) {
	member := newSigner(t)
	for _, status := range []int{http.StatusBadGateway, http.StatusTooManyRequests} {
		addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey()), authStatus: status}, time.Minute)

		out, code := run(t, dial(t, addr, "", member), "ls", "")
		if code != 1 || !strings.Contains(out, "could not check your SSH key") || strings.Contains(out, "not on a Tuist profile") {
			t.Fatalf("%d: code %d, output %q", status, code, out)
		}
	}
}

func TestLobbyListsSandboxesAsJSON(t *testing.T) {
	member := newSigner(t)
	calls := make(chan map[string]string, 16)
	addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey()), calls: calls}, time.Minute)

	// OpenSSH sends the local username when the member gives none.
	out, code := run(t, dial(t, addr, "localuser", member), "ls --json", "")
	var listed []sandbox
	if code != 0 || json.Unmarshal([]byte(out), &listed) != nil || len(listed) != 1 || listed[0].Account != "marek" {
		t.Fatalf("code %d, output %q", code, out)
	}
	// Every call names the key the client signed in with, not a session the
	// gateway keeps.
	for len(calls) > 0 {
		if call := <-calls; call["public_key"] != keyLine(member.PublicKey()) {
			t.Fatalf("call without the member's key: %v", call)
		}
	}
}

// A shell command sent to the lobby, the usual first try, comes back as the
// command that runs it in a sandbox.
func TestHelpAndNewShowOrganizationQualifiedTargets(t *testing.T) {
	member := newSigner(t)
	addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey())}, time.Minute)

	out, code := run(t, dial(t, addr, "", member), "help", "")
	if code != 0 || !strings.Contains(out, "ssh <org>+<name or id>@tuist.run") || !strings.Contains(out, "ssh <name or id prefix>.tuist.run") || !strings.Contains(out, "`tuist sandbox ssh-config`") {
		t.Fatalf("code %d, output %q", code, out)
	}
	out, code = run(t, dial(t, addr, "", member), "new", "")
	if code != 0 || !strings.Contains(out, "Next time: ssh marek+brisk-otter@tuist.run") {
		t.Fatalf("code %d, output %q", code, out)
	}
}

func TestEmptyAccountDoesNotCreateOnCancel(t *testing.T) {
	for _, cancel := range []string{"\x03", "\x04"} {
		member := newSigner(t)
		calls := make(chan map[string]string, 16)
		addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey()), calls: calls}, time.Minute)
		session, err := dial(t, addr, "empty-org", member).NewSession()
		if err != nil {
			t.Fatal(err)
		}
		if err := session.RequestPty("xterm", 24, 80, ssh.TerminalModes{}); err != nil {
			t.Fatal(err)
		}
		session.Stdin = strings.NewReader(cancel)
		var out bytes.Buffer
		session.Stdout = &out
		if err := session.Shell(); err != nil {
			t.Fatal(err)
		}
		if err := session.Wait(); err == nil || !strings.Contains(out.String(), "empty-org") {
			t.Fatalf("expected refusal, got %v: %q", err, out.String())
		}
		for len(calls) > 0 {
			if call := <-calls; call["operation"] == "create" {
				t.Fatalf("unexpected create: %v", call)
			}
		}
	}
}

func TestNewDistinguishesPersonalAndExplicitAccounts(t *testing.T) {
	for _, unlinked := range []bool{false, true} {
		member := newSigner(t)
		calls := make(chan map[string]string, 32)
		addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey()), calls: calls, unlinked: unlinked}, time.Minute)
		conn := dial(t, addr, "", member)
		if unlinked {
			if out, code := run(t, conn, "help", ""); code != 0 || !strings.Contains(out, "ssh <org>+<name or id>@tuist.run") || strings.Contains(out, "ssh <org>@") {
				t.Fatalf("unlinked help: %d %q", code, out)
			}
			if out, code := run(t, conn, "whoami", ""); code != 0 || !strings.Contains(out, "Signed in (sandboxes in: tuist)") {
				t.Fatalf("whoami: %d %q", code, out)
			}
			if out, code := run(t, conn, "whoami --json", ""); code != 0 || !strings.Contains(out, `"handle":""`) {
				t.Fatalf("whoami --json: %d %q", code, out)
			}
			for _, cmd := range []string{"new", "new --repository tuist/app"} {
				if out, code := run(t, conn, cmd, ""); code != 1 || !strings.Contains(out, "--account") {
					t.Fatalf("%s: %d %q", cmd, code, out)
				}
			}
		}
		cmd, account := "new", "marek"
		if unlinked {
			cmd, account = "new --account tuist", "tuist"
		}
		if out, code := run(t, conn, cmd, ""); code != 0 {
			t.Fatalf("%s: %d %q", cmd, code, out)
		}
		creates := 0
		for len(calls) > 0 {
			if call := <-calls; call["operation"] == "create" {
				creates++
				if call["account"] != account {
					t.Fatalf("unexpected target: %v", call)
				}
			}
		}
		if creates != 1 {
			t.Fatalf("got %d creates", creates)
		}
	}
}

func TestUnknownLobbyCommandPointsToTheSandbox(t *testing.T) {
	member := newSigner(t)
	addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey())}, time.Minute)

	out, code := run(t, dial(t, addr, "", member), "echo hello world", "")
	if code != 1 || !strings.Contains(out, `Unknown command "echo"`) || !strings.Contains(out, "ssh <org>+<id>@tuist.run echo hello world") {
		t.Fatalf("code %d, output %q", code, out)
	}
}

// A repository asks for a sandbox prepared from it in the account that
// connects it, not the member's personal one, and the member hears where its
// checkout is. One no project connects makes no sandbox.
func TestNewWithARepositoryCreatesAPreparedSandbox(t *testing.T) {
	member := newSigner(t)
	calls := make(chan map[string]string, 16)
	addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey()), calls: calls}, time.Minute)
	conn := dial(t, addr, "", member)

	// Like a plain new, a repository gives Linux unless --macos asks for a Mac.
	for _, c := range []struct{ args, platform, checkout string }{
		{"new --repository tuist/app", "linux", "tuist/app is in /workspace/amp/repo"},
		{"new --macos --repository tuist/app", "macos", "tuist/app is in ~/work/app"},
	} {
		out, code := run(t, conn, c.args, "")
		if code != 0 || !strings.Contains(out, "Created abcd1234-0000-0000-0000-000000000000 in tuist.") || !strings.Contains(out, c.checkout) {
			t.Fatalf("%s: code %d, output %q", c.args, code, out)
		}
		for len(calls) > 0 {
			if call := <-calls; call["operation"] == "create" && (call["platform"] != c.platform || call["repository"] != "tuist/app" || call["account"] != "") {
				t.Fatalf("%s: create %v", c.args, call)
			}
		}
	}
	if out, code := run(t, conn, "new --repository tuist/bare", ""); code != 0 || !strings.Contains(out, "tuist/bare has no ready [sandbox.linux] prebuild") {
		t.Fatalf("code %d, output %q", code, out)
	}
	if out, code := run(t, conn, "new --repository tuist/bare --macos", ""); code != 0 || !strings.Contains(out, "tuist/bare has no [sandbox.macos] prebuild") {
		t.Fatalf("code %d, output %q", code, out)
	}
	if out, code := run(t, conn, "new --repository=tuist/other", ""); code != 1 || !strings.Contains(out, "No Tuist project you can reach is connected to tuist/other.") {
		t.Fatalf("code %d, output %q", code, out)
	}
	if out, code := run(t, conn, "new --repository tuist/app --account marek", ""); code != 1 || !strings.Contains(out, "No Tuist project of marek is connected to tuist/app.") {
		t.Fatalf("code %d, output %q", code, out)
	}
}

func TestTargetRunsTheCommandInTheSandboxTerminal(t *testing.T) {
	member := newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), relay: fakePTY(t, false)}
	addr := startGateway(t, control, time.Minute)

	// The sandbox's exit code comes back as the session's, with the
	// command and the client's stdin carried through.
	out, code := run(t, dial(t, addr, "abcd", member), "exit 3", "hello")
	if code != 3 || !strings.Contains(out, "cmd=exit 3") || !strings.Contains(out, "hello") {
		t.Fatalf("code %d, output %q", code, out)
	}
}

func TestTerminalSizeReachesTheSandbox(t *testing.T) {
	member := newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), relay: fakePTY(t, false)}
	addr := startGateway(t, control, time.Minute)

	session, err := dial(t, addr, "abcd", member).NewSession()
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	if err := session.RequestPty("xterm-256color", 40, 120, ssh.TerminalModes{}); err != nil {
		t.Fatal(err)
	}
	stdout, _ := session.StdoutPipe()
	if err := session.Shell(); err != nil {
		t.Fatal(err)
	}
	reader := bufio.NewReader(stdout)
	var seen string
	for !strings.Contains(seen, "\n") || !strings.Contains(seen, "term=") {
		line, err := reader.ReadString('\n')
		seen += line
		if err != nil {
			break
		}
	}
	if !strings.Contains(seen, "term=xterm-256color size=40x120") {
		t.Fatalf("got %q", seen)
	}
}

func TestAccessChecksCannotFailIndefinitely(t *testing.T) {
	member := newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), relay: fakePTY(t, true), unanswered: []int{503, 429, 503, 503, 503}}
	addr := startGateway(t, control, 50*time.Millisecond)
	out, code := run(t, dial(t, addr, "abcd", member), "sleep 100", "")
	if code != 255 || !strings.Contains(out, "could not verify access") {
		t.Fatalf("code %d, output %q", code, out)
	}
}

func TestStalledAccessCheckExpiresTheSession(t *testing.T) {
	member := newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), relay: fakePTY(t, true), stallChecks: true}
	addr := startGateway(t, control, 50*time.Millisecond)
	start := time.Now()
	out, code := run(t, dial(t, addr, "abcd", member), "sleep 100", "")
	if time.Since(start) > 3*time.Second || code != 255 || !strings.Contains(out, "could not verify access") {
		t.Fatalf("elapsed %s, code %d, output %q", time.Since(start), code, out)
	}
}

func TestLostAccessEndsAnOpenSession(t *testing.T) {
	member := newSigner(t)
	// A rate limit or a failed token review says nothing about the member's
	// access, so only the 404 after them ends the session.
	control := &fakeControl{known: keyLine(member.PublicKey()), relay: fakePTY(t, true), unanswered: []int{http.StatusTooManyRequests, http.StatusServiceUnavailable}}
	addr := startGateway(t, control, 50*time.Millisecond)

	session, err := dial(t, addr, "abcd", member).NewSession()
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	type result struct {
		out []byte
		err error
	}
	done := make(chan result, 1)
	go func() {
		out, err := session.CombinedOutput("sleep 100")
		done <- result{out, err}
	}()
	select {
	case r := <-done:
		var exit *ssh.ExitError
		if !errors.As(r.err, &exit) || exit.ExitStatus() != 255 || !strings.Contains(string(r.out), "Access to this sandbox ended: Sandbox not found.") {
			t.Fatalf("err %v, output %q", r.err, r.out)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the session outlived the member's access")
	}
}

// fakeMacGuest plays a Mac host's port relay and the guest's sshd behind it:
// it takes the ticket line, then signs in only `admin` with the session key
// the control call received, and runs exec requests ("exit N" exits N).
func fakeMacGuest(t *testing.T, control *fakeControl) string {
	t.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	config := &ssh.ServerConfig{PublicKeyCallback: func(meta ssh.ConnMetadata, key ssh.PublicKey) (*ssh.Permissions, error) {
		control.mu.Lock()
		defer control.mu.Unlock()
		if meta.User() == "runner" && control.sessionKey != "" && keyLine(key) == control.sessionKey {
			return nil, nil
		}
		return nil, errors.New("not the session key")
	}}
	config.AddHostKey(newSigner(t))
	go func() {
		for {
			raw, err := listener.Accept()
			if err != nil {
				return
			}
			go func() {
				defer raw.Close()
				reader := bufio.NewReader(raw)
				if line, err := reader.ReadString('\n'); err != nil || line != "tuist-port-ticket ticket-1\n" {
					return
				}
				conn, chans, reqs, err := ssh.NewServerConn(&bufferedConn{Conn: raw, r: reader}, config)
				if err != nil {
					return
				}
				defer conn.Close()
				go ssh.DiscardRequests(reqs)
				for next := range chans {
					channel, requests, err := next.Accept()
					if err != nil {
						return
					}
					go func() {
						defer channel.Close()
						forwarded := false
						for req := range requests {
							if req.Type == "auth-agent-req@openssh.com" {
								forwarded = true
								_ = req.Reply(true, nil)
								continue
							}
							if req.Type != "exec" {
								_ = req.Reply(req.Type == "pty-req", nil)
								continue
							}
							var payload struct{ Command string }
							_ = ssh.Unmarshal(req.Payload, &payload)
							_ = req.Reply(true, nil)
							// What ssh-add -l sees through SSH_AUTH_SOCK: the
							// agent sshd reaches over an auth-agent channel.
							if payload.Command == "ssh-add -l" {
								fmt.Fprintln(channel, guestAgentKeys(conn, forwarded))
								_, _ = channel.SendRequest("exit-status", false, ssh.Marshal(struct{ Status uint32 }{0}))
								return
							}
							fmt.Fprintf(channel, "guest ran %q as admin\n", payload.Command)
							code, _ := strconv.Atoi(strings.TrimPrefix(payload.Command, "exit "))
							_, _ = channel.SendRequest("exit-status", false, ssh.Marshal(struct{ Status uint32 }{uint32(code)}))
							return
						}
					}()
				}
			}()
		}
	}()
	return listener.Addr().String()
}

func guestAgentKeys(conn ssh.Conn, forwarded bool) string {
	if !forwarded {
		return "no agent"
	}
	channel, reqs, err := conn.OpenChannel("auth-agent@openssh.com", nil)
	if err != nil {
		return "agent channel refused: " + err.Error()
	}
	defer channel.Close()
	go ssh.DiscardRequests(reqs)
	keys, err := agent.NewClient(channel).List()
	if err != nil {
		return "agent: " + err.Error()
	}
	var comments []string
	for _, key := range keys {
		comments = append(comments, key.Comment)
	}
	return "agent keys: " + strings.Join(comments, ",")
}

type bufferedConn struct {
	net.Conn
	r *bufio.Reader
}

func (c *bufferedConn) Read(p []byte) (int, error) { return c.r.Read(p) }

func TestMacOSSandboxRunsThroughTheGuestSSHD(t *testing.T) {
	member := newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), mac: true}
	control.relay = fakeMacGuest(t, control)
	addr := startGateway(t, control, time.Minute)

	// The gateway opens the relay with the ticket, signs in to the guest's
	// sshd as admin with the key it sent to connect, and returns the
	// command's exit code as the session's.
	out, code := run(t, dial(t, addr, "abcd", member), "exit 3", "")
	if code != 3 || !strings.Contains(out, `guest ran "exit 3" as admin`) {
		t.Fatalf("code %d, output %q", code, out)
	}
}

// ssh -A to a Mac hands the guest the member's agent, and only then: the
// guest lists the laptop's key through it without the key leaving the laptop.
func TestMacOSSandboxReachesTheForwardedAgent(t *testing.T) {
	member := newSigner(t)
	calls := make(chan map[string]string, 32)
	control := &fakeControl{known: keyLine(member.PublicKey()), mac: true, calls: calls}
	control.relay = fakeMacGuest(t, control)
	addr := startGateway(t, control, time.Minute)

	_, laptopKey, _ := ed25519.GenerateKey(rand.Reader)
	keyring := agent.NewKeyring()
	if err := keyring.Add(agent.AddedKey{PrivateKey: laptopKey, Comment: "laptop-github"}); err != nil {
		t.Fatal(err)
	}
	client := dial(t, addr, "abcd", member)
	if err := agent.ForwardToAgent(client, keyring); err != nil {
		t.Fatal(err)
	}
	session, err := client.NewSession()
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	if err := agent.RequestAgentForwarding(session); err != nil {
		t.Fatal(err)
	}
	if out, err := session.CombinedOutput("ssh-add -l"); err != nil || !strings.Contains(string(out), "agent keys: laptop-github") {
		t.Fatalf("err %v, output %q", err, out)
	}

	// Without -A the guest gets no agent.
	if out, _ := run(t, dial(t, addr, "abcd", member), "ssh-add -l", ""); !strings.Contains(out, "no agent") {
		t.Fatalf("output %q", out)
	}

	// The server's audit log learns what each connect was typed as, from
	// where, and whether it forwarded the member's agent.
	var connects []map[string]string
	for len(calls) > 0 {
		if call := <-calls; call["operation"] == "connect" {
			connects = append(connects, call)
		}
	}
	if len(connects) != 2 ||
		connects[0]["target"] != "abcd" || connects[0]["client_ip"] != "127.0.0.1" || connects[0]["agent_forwarding"] != "true" ||
		connects[1]["agent_forwarding"] != "" {
		t.Fatalf("connects %v", connects)
	}
}

func TestProxyHeaderGivesTheClientAddress(t *testing.T) {
	member, stranger := newSigner(t), newSigner(t)
	v2 := append(append([]byte{}, proxyV2Signature...), 0x21, 0x11, 0, 12, 198, 51, 100, 9, 10, 0, 0, 1, 0xC8, 0x18, 0, 22)
	for name, header := range map[string][]byte{
		"v1": []byte("PROXY TCP4 203.0.113.7 10.0.0.1 51000 22\r\n"),
		"v2": v2,
	} {
		t.Run(name, func(t *testing.T) {
			calls := make(chan map[string]string, 32)
			addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey()), approve: true, calls: calls}, time.Minute,
				func(g *gateway) { g.proxyProtocol = true })
			raw, err := net.Dial("tcp", addr)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := raw.Write(header); err != nil {
				t.Fatal(err)
			}
			conn, chans, reqs, err := ssh.NewClientConn(raw, addr, &ssh.ClientConfig{
				User: "", Auth: []ssh.AuthMethod{ssh.PublicKeys(stranger), ssh.KeyboardInteractive(func(string, string, []string, []bool) ([]string, error) { return nil, nil })},
				HostKeyCallback: ssh.InsecureIgnoreHostKey(), //nolint:gosec
			})
			if err != nil {
				t.Fatal(err)
			}
			if _, code := run(t, ssh.NewClient(conn, chans, reqs), "whoami", "BCD-FGH\n"); code != 0 {
				t.Fatalf("code %d", code)
			}
			want := map[string]string{"v1": "203.0.113.7", "v2": "198.51.100.9"}[name]
			if signIn := <-calls; signIn["operation"] != "authenticate" || signIn["client_ip"] != want {
				t.Fatalf("%s from %q, want %q", signIn["operation"], signIn["client_ip"], want)
			}
			for len(calls) > 0 {
				if call := <-calls; call["operation"] == "link_start" && call["client_ip"] != want {
					t.Fatalf("link_start from %q, want %q", call["client_ip"], want)
				}
			}
		})
	}

	// Without the header the load balancer always sends, no session starts.
	addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey())}, time.Minute, func(g *gateway) { g.proxyProtocol = true })
	if _, err := ssh.Dial("tcp", addr, &ssh.ClientConfig{User: "x", Auth: []ssh.AuthMethod{ssh.PublicKeys(member)}, HostKeyCallback: ssh.InsecureIgnoreHostKey(), Timeout: 5 * time.Second}); err == nil { //nolint:gosec
		t.Fatal("a connection without a PROXY header got in")
	}
}

func TestQualifiedNameKeepsHostnameSuffix(t *testing.T) {
	member := newSigner(t)
	calls := make(chan map[string]string, 16)
	addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey()), calls: calls, unlinked: true}, time.Minute)
	target := "team+build." + hostName
	for _, user := range []string{target, "+" + target + "." + hostName} {
		run(t, dial(t, addr, user, member), "whoami", "")
		var got string
		for len(calls) > 0 {
			if call := <-calls; call["operation"] == "resolve" {
				got = call["target"]
			}
		}
		if got != target {
			t.Fatalf("resolved %q as %q instead of %q", user, got, target)
		}
	}
}

func TestHostnameFormReachesTheSandbox(t *testing.T) {
	member := newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), relay: fakePTY(t, false)}
	addr := startGateway(t, control, time.Minute)

	// What `tuist sandbox ssh-config` makes of `ssh abcd.tuist.run exit 3`.
	out, code := run(t, dial(t, addr, "abcd.tuist.run", member), "exit 3", "")
	if code != 3 || !strings.Contains(out, "cmd=exit 3") {
		t.Fatalf("code %d, output %q", code, out)
	}
}

func TestLobbySSHTakesTheIDAndHostForm(t *testing.T) {
	member := newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), relay: fakePTY(t, false)}
	addr := startGateway(t, control, time.Minute)

	session, err := dial(t, addr, "", member).NewSession()
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	if err := session.RequestPty("xterm", 24, 80, ssh.TerminalModes{}); err != nil {
		t.Fatal(err)
	}
	stdin, _ := session.StdinPipe()
	stdout, _ := session.StdoutPipe()
	if err := session.Shell(); err != nil {
		t.Fatal(err)
	}
	// What `new` prints for the shell, typed at the lobby prompt.
	_, _ = io.WriteString(stdin, "ssh abcd@tuist.run\r")
	// The lobby stays open when the target doesn't resolve; end the wait.
	timer := time.AfterFunc(5*time.Second, func() { session.Close() })
	defer timer.Stop()
	reader := bufio.NewReader(stdout)
	var seen string
	for !strings.Contains(seen, "term=") {
		line, err := reader.ReadString('\n')
		seen += line
		if err != nil {
			t.Fatalf("never reached the sandbox: %q", seen)
		}
	}
}

func TestShutdownLetsOpenSessionsFinish(t *testing.T) {
	member := newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), relay: fakePTY(t, false)}
	server := httptest.NewServer(control)
	t.Cleanup(server.Close)
	tokenFile := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(tokenFile, []byte("sa-token\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	g := &gateway{controlURL: server.URL, tokenFile: tokenFile, appURL: "https://tuist.dev", client: server.Client(), keepalive: time.Minute, linkPoll: 20 * time.Millisecond}
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	served := make(chan error, 1)
	go func() { served <- g.serve(listener, newSigner(t)) }()
	addr := listener.Addr().String()
	client := dial(t, addr, "abcd", member)

	listener.Close()
	if err := <-served; !errors.Is(err, net.ErrClosed) {
		t.Fatalf("serve returned %v", err)
	}
	if _, err := net.DialTimeout("tcp", addr, time.Second); err == nil {
		t.Fatal("a draining gateway still accepts connections")
	}
	// The connection opened before the shutdown still works...
	if out, code := run(t, client, "exit 0", ""); code != 0 || !strings.Contains(out, "cmd=exit 0") {
		t.Fatalf("code %d, output %q", code, out)
	}
	if g.drain(50 * time.Millisecond) {
		t.Fatal("drain finished while a connection was open")
	}
	// ...and the drain ends once it closes.
	client.Close()
	if !g.drain(5 * time.Second) {
		t.Fatal("drain did not finish after the last connection closed")
	}
}

func TestCommandWithoutATerminalKeepsStderrApart(t *testing.T) {
	member := newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), relay: fakePTY(t, false)}
	client := dial(t, startGateway(t, control, time.Minute), "abcd", member)

	for _, terminal := range []bool{false, true} {
		session, err := client.NewSession()
		if err != nil {
			t.Fatal(err)
		}
		if terminal {
			if err := session.RequestPty("xterm", 24, 80, ssh.TerminalModes{}); err != nil {
				t.Fatal(err)
			}
		}
		var stdout, stderr bytes.Buffer
		session.Stdin, session.Stdout, session.Stderr = strings.NewReader("in"), &stdout, &stderr
		if err := session.Run("exit 0"); err != nil {
			t.Fatal(err)
		}
		want := map[bool]string{false: "piped\n", true: ""}[terminal]
		if stderr.String() != want || strings.Contains(stdout.String(), "piped") {
			t.Fatalf("terminal %v: stdout %q, stderr %q", terminal, stdout.String(), stderr.String())
		}
	}
}

func TestFailureWithoutATerminalStaysOffStdout(t *testing.T) {
	member := newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), relay: "127.0.0.1:1"}
	session, err := dial(t, startGateway(t, control, time.Minute), "abcd", member).NewSession()
	if err != nil {
		t.Fatal(err)
	}
	var stdout, stderr bytes.Buffer
	session.Stdout, session.Stderr = &stdout, &stderr
	if err := session.Run("cat report.json"); err == nil || stdout.Len() != 0 || !strings.Contains(stderr.String(), "ended:") {
		t.Fatalf("%v: stdout %q, stderr %q", err, stdout.String(), stderr.String())
	}
}

// fakePortRelay plays a node's port relay in front of an echo server that
// says goodbye once its caller half-closes, and reports each closed one.
func fakePortRelay(t *testing.T, ticket string) (string, chan struct{}) {
	t.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	closed := make(chan struct{}, 8)
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go func() {
				defer func() { conn.Close(); closed <- struct{}{} }()
				reader := bufio.NewReader(conn)
				if line, err := reader.ReadString('\n'); err != nil || line != "tuist-port-ticket "+ticket+"\n" {
					return
				}
				_, _ = io.Copy(conn, reader)
				_, _ = io.WriteString(conn, "bye")
			}()
		}
	}()
	return listener.Addr().String(), closed
}

func TestForwardReachesTheSandboxPort(t *testing.T) {
	member := newSigner(t)
	relay, _ := fakePortRelay(t, "port-3773")
	control := &fakeControl{known: keyLine(member.PublicKey()), relay: relay}
	client := dial(t, startGateway(t, control, time.Minute), "abcd", member)

	conn, err := client.Dial("tcp", "127.0.0.1:3773")
	if err != nil {
		t.Fatal(err)
	}
	_, _ = io.WriteString(conn, "hello ")
	_ = conn.(interface{ CloseWrite() error }).CloseWrite()
	got, err := io.ReadAll(conn)
	if err != nil || string(got) != "hello bye" {
		t.Fatalf("read %q, %v", got, err)
	}
}

func TestForwardRefusesOtherHostsAndSandboxesOutOfReach(t *testing.T) {
	member := newSigner(t)
	relay, _ := fakePortRelay(t, "port-80")
	calls := make(chan map[string]string, 16)
	control := &fakeControl{known: keyLine(member.PublicKey()), relay: relay, calls: calls}
	addr := startGateway(t, control, time.Minute)

	client := dial(t, addr, "abcd", member)
	for _, host := range []string{"169.254.169.254:80", "10.0.0.9:80", "tuist-server:80"} {
		var refused *ssh.OpenChannelError
		if _, err := client.Dial("tcp", host); !errors.As(err, &refused) || refused.Reason != ssh.Prohibited {
			t.Fatalf("%s: %v", host, err)
		}
	}
	if _, err := dial(t, addr, "elsewhere", member).Dial("tcp", "localhost:80"); err == nil || !strings.Contains(err.Error(), "Sandbox not found.") {
		t.Fatalf("a sandbox out of reach: %v", err)
	}
	// A key no profile holds gets the link flow, and no port.
	if _, err := dial(t, addr, "abcd", newSigner(t)).Dial("tcp", "localhost:80"); err == nil {
		t.Fatal("an unknown key reached a port")
	}
	close(calls)
	for call := range calls {
		if call["operation"] == "forward" && call["target"] != "elsewhere" {
			t.Fatalf("asked the server for %v", call)
		}
	}
}

func TestForwardEndsWithItsClientOrTheMembersAccess(t *testing.T) {
	member := newSigner(t)
	for name, end := range map[string]struct {
		keepalive time.Duration
		hangUp    bool
	}{"client gone": {time.Minute, true}, "access lost": {50 * time.Millisecond, false}} {
		relay, closed := fakePortRelay(t, "port-3773")
		control := &fakeControl{known: keyLine(member.PublicKey()), relay: relay}
		client := dial(t, startGateway(t, control, end.keepalive), "abcd", member)
		conn, err := client.Dial("tcp", "localhost:3773")
		if err != nil {
			t.Fatal(err)
		}
		_, _ = io.WriteString(conn, "x")
		if _, err := io.ReadFull(conn, make([]byte, 1)); err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if end.hangUp {
			client.Close()
		}
		select {
		case <-closed:
		case <-time.After(5 * time.Second):
			t.Fatalf("%s: the connection to the sandbox stayed open", name)
		}
	}
}

func TestForwardsOfOneConnectionAreCapped(t *testing.T) {
	member := newSigner(t)
	relay, _ := fakePortRelay(t, "port-3773")
	calls := make(chan map[string]string, 2*maxForwards)
	addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey()), relay: relay, calls: calls}, time.Minute)
	client := dial(t, addr, "abcd", member)

	var first net.Conn
	for i := range maxForwards {
		conn, err := client.Dial("tcp", "localhost:3773")
		if err != nil {
			t.Fatalf("forward %d: %v", i, err)
		}
		if first == nil {
			first = conn
		}
	}
	asked := len(calls)
	var refused *ssh.OpenChannelError
	if _, err := client.Dial("tcp", "localhost:3773"); !errors.As(err, &refused) || refused.Reason != ssh.ResourceShortage {
		t.Fatalf("over the cap: %v", err)
	}
	if len(calls) != asked {
		t.Fatal("a forward over the cap reached the server")
	}
	// Another connection has its own, and a closed forward frees its slot.
	if _, err := dial(t, addr, "abcd", member).Dial("tcp", "localhost:3773"); err != nil {
		t.Fatalf("another connection: %v", err)
	}
	first.Close()
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		if _, err := client.Dial("tcp", "localhost:3773"); err == nil {
			return
		} else if time.Now().After(deadline) {
			t.Fatalf("after closing one: %v", err)
		}
	}
}
