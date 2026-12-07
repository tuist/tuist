package main

import (
	"bufio"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"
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
	known      string
	relay      string
	calls      chan map[string]string
	keepalive  int
	authStatus int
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
	if body["public_key"] != f.known {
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
		"connect":      connection{Kind: "pty", RelayHost: host, RelayPort: portNumber, Ticket: "ticket-1", Sandbox: linux},
	}
	switch body["operation"] {
	case "resolve":
		if body["target"] != "abcd" {
			answers["resolve"] = map[string]any{"result": "lobby"}
		}
	case "keepalive":
		f.keepalive++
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

func startGateway(t *testing.T, control http.Handler, keepalive time.Duration) string {
	t.Helper()
	server := httptest.NewServer(control)
	t.Cleanup(server.Close)
	tokenFile := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(tokenFile, []byte("sa-token\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	g := &gateway{controlURL: server.URL, tokenFile: tokenFile, appURL: "https://tuist.dev", client: server.Client(), keepalive: keepalive}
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

func TestUnknownKeyIsToldWhichKeyToAdd(t *testing.T) {
	member, stranger := newSigner(t), newSigner(t)
	addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey())}, time.Minute)

	out, code := run(t, dial(t, addr, "", stranger), "ls", "")
	if code != 1 || !strings.Contains(out, ssh.FingerprintSHA256(stranger.PublicKey())) || !strings.Contains(out, "Settings > Authentication > SSH keys") {
		t.Fatalf("code %d, output %q", code, out)
	}
}

func TestControlOutageIsNotReportedAsUnknownKey(t *testing.T) {
	member := newSigner(t)
	addr := startGateway(t, &fakeControl{known: keyLine(member.PublicKey()), authStatus: http.StatusBadGateway}, time.Minute)

	out, code := run(t, dial(t, addr, "", member), "ls", "")
	if code != 1 || !strings.Contains(out, "could not check your SSH key") || strings.Contains(out, "not on a Tuist profile") {
		t.Fatalf("code %d, output %q", code, out)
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

func TestLostAccessEndsAnOpenSession(t *testing.T) {
	member := newSigner(t)
	control := &fakeControl{known: keyLine(member.PublicKey()), relay: fakePTY(t, true)}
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
