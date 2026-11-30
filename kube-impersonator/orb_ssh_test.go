package main

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const testMachine = "tuist-tuist-rack-fleet-ber1-runner-b03"

type orbSSHFixture struct {
	orb       *orbFixture
	server    *httptest.Server
	grantHits atomic.Int32
	grantHdr  chan http.Header
	dialed    chan string
	// grant is tuist-ops' answer: a status and, for 200, the expiry.
	grantStatus int
	expiresAt   time.Time
	labels      map[string]string
	// The Node named like the machine, for OVH Linux hosts.
	nodeLabels map[string]string
	nodeIP     string
	nodeHits   atomic.Int32
}

func newOrbSSHFixture(t *testing.T) *orbSSHFixture {
	t.Helper()
	f := &orbSSHFixture{
		orb:         newOrbFixture(t),
		grantHdr:    make(chan http.Header, 1),
		dialed:      make(chan string, 1),
		grantStatus: http.StatusOK,
		expiresAt:   time.Now().Add(time.Hour),
		labels:      map[string]string{macminiEgressLabel: "true", macminiMachineLbl: testMachine},
	}

	tuistOps := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.grantHits.Add(1)
		h := r.Header.Clone()
		h.Set("Host", r.Host)
		h.Set("Path", r.URL.Path)
		f.grantHdr <- h
		if f.grantStatus != http.StatusOK {
			http.Error(w, "no", f.grantStatus)
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"grant_id": 7, "approver_email": "marek@tuist.dev", "serial": 42, "expires_at": f.expiresAt,
		})
	}))
	t.Cleanup(tuistOps.Close)

	// The host's sshd, played by an echo server.
	sshd, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = sshd.Close() })
	go func() {
		for {
			c, err := sshd.Accept()
			if err != nil {
				return
			}
			go func() { _, _ = io.Copy(c, c); _ = c.Close() }()
		}
	}()

	f.server = httptest.NewServer(&orbSSHHandler{
		cfg:      orbSSHConfig{grantURL: tuistOps.URL + "/api/v1/ssh-grants", egressNamespace: "tailscale-operator", linuxNodes: true},
		verifier: f.orb.verifier,
		client:   http.DefaultClient,
		serviceLabels: func(_ context.Context, namespace, name string) (map[string]string, error) {
			if namespace != "tailscale-operator" || name != testMachine {
				return nil, nil
			}
			return f.labels, nil
		},
		node: func(_ context.Context, name string) (map[string]string, string, error) {
			f.nodeHits.Add(1)
			if name != testMachine {
				return nil, "", nil
			}
			return f.nodeLabels, f.nodeIP, nil
		},
		dial: func(ctx context.Context, address string) (net.Conn, error) {
			f.dialed <- address
			return (&net.Dialer{}).DialContext(ctx, "tcp", sshd.Addr().String())
		},
		now: time.Now,
	})
	t.Cleanup(f.server.Close)
	return f
}

// open sends the ProxyCommand's upgrade request and returns the
// connection with the response status.
func (f *orbSSHFixture) open(t *testing.T, path, token string, extra map[string]string) (net.Conn, *bufio.Reader, int) {
	t.Helper()
	conn, err := net.Dial("tcp", strings.TrimPrefix(f.server.URL, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	req := "GET " + path + " HTTP/1.1\r\nHost: kube-orb-prod.tuist.dev\r\nConnection: Upgrade\r\nUpgrade: tuist-orb-ssh\r\n"
	if token != "" {
		req += "Authorization: Bearer " + token + "\r\n"
	}
	for k, v := range extra {
		req += k + ": " + v + "\r\n"
	}
	if _, err := conn.Write([]byte(req + "\r\n")); err != nil {
		t.Fatal(err)
	}
	r := bufio.NewReader(conn)
	resp, err := http.ReadResponse(r, nil)
	if err != nil {
		t.Fatal(err)
	}
	return conn, r, resp.StatusCode
}

func (f *orbSSHFixture) token(t *testing.T) string {
	return sign(t, f.orb.key, rs256, f.orb.claims())
}

func TestOrbSSHTunnelsAnApprovedThreadToTheHostUntilTheGrantExpires(t *testing.T) {
	f := newOrbSSHFixture(t)
	f.expiresAt = time.Now().Add(1500 * time.Millisecond)

	conn, r, status := f.open(t, orbSSHPrefix+testMachine, f.token(t), map[string]string{
		"X-Tuist-Amp-Email":     "someone-else@tuist.dev",
		"X-Tuist-Amp-Thread-Id": "T-00000000-0000-0000-0000-000000000000",
	})
	if status != http.StatusSwitchingProtocols {
		t.Fatalf("status = %d, want 101", status)
	}

	// tuist-ops is asked about the verified identity, for the env the
	// token's audience names, never what the client sent.
	h := <-f.grantHdr
	if h.Get("Host") != "kube-orb-prod.tuist.dev" || h.Get("X-Tuist-Amp-Email") != "marek@tuist.dev" ||
		h.Get("X-Tuist-Amp-Thread-Id") != testThread || h.Get("Path") != "/api/v1/ssh-grants/"+testMachine {
		t.Fatalf("grant lookup = %v", h)
	}
	if got := <-f.dialed; got != testMachine+".tailscale-operator.svc.cluster.local:22" {
		t.Fatalf("dialed %q", got)
	}

	if _, err := conn.Write([]byte("SSH-2.0-OpenSSH_9.6\r\n")); err != nil {
		t.Fatal(err)
	}
	line, err := r.ReadString('\n')
	if err != nil || line != "SSH-2.0-OpenSSH_9.6\r\n" {
		t.Fatalf("echo = %q, %v", line, err)
	}

	// The tunnel closes at the grant's expiry even while the orb holds it.
	_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	if _, err := r.ReadByte(); err != io.EOF {
		t.Fatalf("read after expiry = %v, want EOF", err)
	}
}

func TestOrbSSHRefusesWithoutAGrant(t *testing.T) {
	f := newOrbSSHFixture(t)
	f.grantStatus = http.StatusForbidden

	if _, _, status := f.open(t, orbSSHPrefix+testMachine, f.token(t), nil); status != http.StatusForbidden {
		t.Fatalf("status = %d, want 403", status)
	}
	if len(f.dialed) != 0 {
		t.Fatal("dialed the host without a grant")
	}
}

func TestOrbSSHFailsClosedWhenTuistOpsErrors(t *testing.T) {
	f := newOrbSSHFixture(t)
	f.grantStatus = http.StatusInternalServerError

	if _, _, status := f.open(t, orbSSHPrefix+testMachine, f.token(t), nil); status != http.StatusBadGateway {
		t.Fatalf("status = %d, want 502", status)
	}
	if len(f.dialed) != 0 {
		t.Fatal("dialed the host without a grant decision")
	}
}

func TestOrbSSHRejectsAnInvalidTokenBeforeAskingTuistOps(t *testing.T) {
	f := newOrbSSHFixture(t)
	claims := f.orb.claims()
	claims["workspace_id"] = "another-workspace"

	for _, token := range []string{"", sign(t, f.orb.key, rs256, claims)} {
		if _, _, status := f.open(t, orbSSHPrefix+testMachine, token, nil); status != http.StatusUnauthorized {
			t.Fatalf("status = %d, want 401", status)
		}
	}
	if f.grantHits.Load() != 0 {
		t.Fatal("asked tuist-ops for an unverified caller")
	}
}

// A grant names a machine, but only a macOS host's egress Service or an
// OVH Linux Node is a tunnel target: not the rack's first-dial Service, nor
// any other Node.
func TestOrbSSHOnlyReachesMacOSHostEgressServicesAndOVHNodes(t *testing.T) {
	f := newOrbSSHFixture(t)
	f.labels = map[string]string{"app.kubernetes.io/component": "rack-host-egress"}
	f.nodeLabels = map[string]string{instanceTypeLabel: "hetzner"}
	f.nodeIP = "203.0.113.7"

	if _, _, status := f.open(t, orbSSHPrefix+testMachine, f.token(t), nil); status != http.StatusNotFound {
		t.Fatalf("status = %d, want 404", status)
	}
	if len(f.dialed) != 0 {
		t.Fatal("dialed a target that is neither a macOS host nor an OVH Linux Node")
	}
}

// An OVH Linux host is not on the tailnet: the tunnel dials its Node's
// InternalIP, and only when Linux targets are on.
func TestOrbSSHTunnelsToAnOVHNodesInternalIP(t *testing.T) {
	f := newOrbSSHFixture(t)
	f.labels = nil
	f.nodeLabels = map[string]string{instanceTypeLabel: ovhInstanceType}
	f.nodeIP = "57.128.238.54"

	if _, _, status := f.open(t, orbSSHPrefix+testMachine, f.token(t), nil); status != http.StatusSwitchingProtocols {
		t.Fatalf("status = %d, want 101", status)
	}
	if got := <-f.dialed; got != "57.128.238.54:22" {
		t.Fatalf("dialed %q", got)
	}

	off := newOrbSSHFixture(t)
	off.labels = nil
	off.nodeLabels = f.nodeLabels
	off.nodeIP = f.nodeIP
	handler := off.server.Config.Handler.(*orbSSHHandler)
	handler.cfg.linuxNodes = false
	if _, _, status := off.open(t, orbSSHPrefix+testMachine, off.token(t), nil); status != http.StatusNotFound {
		t.Fatalf("Linux targets off: status = %d, want 404", status)
	}
	if off.nodeHits.Load() != 0 || len(off.dialed) != 0 {
		t.Fatal("looked up or dialed a Node with Linux targets off")
	}
}

func TestOrbSSHRejectsMalformedRequests(t *testing.T) {
	f := newOrbSSHFixture(t)
	for _, path := range []string{orbSSHPrefix + "Not_A_Machine", orbSSHPrefix + "a/../b", orbSSHPrefix} {
		if _, _, status := f.open(t, path, f.token(t), nil); status != http.StatusBadRequest {
			t.Fatalf("%s: status = %d, want 400", path, status)
		}
	}

	req, _ := http.NewRequest(http.MethodGet, f.server.URL+orbSSHPrefix+testMachine, nil)
	req.Header.Set("Authorization", "Bearer "+f.token(t))
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("without Upgrade: status = %d, want 400", resp.StatusCode)
	}
	if f.grantHits.Load() != 0 {
		t.Fatal("asked tuist-ops for a malformed request")
	}
}
