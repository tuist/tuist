package linux

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"

	"golang.org/x/crypto/ssh"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/rackcard"
)

// fakeEdgeSSH is an edge's sshd: it answers `ip -o route get` and `ip neigh
// show` for an address as the edge's kernel would, and connects every
// forwarded TCP connection to forward.
type fakeEdgeSSH struct {
	mu        sync.Mutex
	route     string
	neighbors string
	forward   string
	execs     []string
}

func startFakeEdgeSSH(t *testing.T, e *fakeEdgeSSH) {
	t.Helper()
	hostKey, _, _ := testSigners(t)
	cfg := &ssh.ServerConfig{PublicKeyCallback: func(ssh.ConnMetadata, ssh.PublicKey) (*ssh.Permissions, error) { return nil, nil }}
	cfg.AddHostKey(hostKey)
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	go func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			go e.serve(conn, cfg)
		}
	}()
	_, port, _ := net.SplitHostPort(l.Addr().String())
	previous := sshPort
	sshPort = port
	t.Cleanup(func() { sshPort = previous })
}

func (e *fakeEdgeSSH) serve(conn net.Conn, cfg *ssh.ServerConfig) {
	defer conn.Close()
	_, chans, reqs, err := ssh.NewServerConn(conn, cfg)
	if err != nil {
		return
	}
	go ssh.DiscardRequests(reqs)
	for nc := range chans {
		switch nc.ChannelType() {
		case "session":
			ch, reqs, err := nc.Accept()
			if err != nil {
				continue
			}
			go e.exec(ch, reqs)
		case "direct-tcpip":
			upstream, err := net.Dial("tcp", e.forward)
			if err != nil {
				nc.Reject(ssh.ConnectionFailed, err.Error())
				continue
			}
			ch, reqs, err := nc.Accept()
			if err != nil {
				upstream.Close()
				continue
			}
			go ssh.DiscardRequests(reqs)
			go func() { io.Copy(upstream, ch); upstream.Close() }()
			go func() { io.Copy(ch, upstream); ch.Close() }()
		default:
			nc.Reject(ssh.UnknownChannelType, "")
		}
	}
}

func (e *fakeEdgeSSH) exec(ch ssh.Channel, reqs <-chan *ssh.Request) {
	defer ch.Close()
	for req := range reqs {
		if req.Type != "exec" {
			req.Reply(false, nil)
			continue
		}
		var p struct{ Command string }
		_ = ssh.Unmarshal(req.Payload, &p)
		req.Reply(true, nil)
		e.mu.Lock()
		e.execs = append(e.execs, p.Command)
		out := ""
		switch {
		case strings.HasPrefix(p.Command, "ip -o route get "):
			out = e.route
		case strings.HasPrefix(p.Command, "ip neigh show "):
			out = e.neighbors
		}
		e.mu.Unlock()
		if out != "" {
			io.WriteString(ch, out+"\n")
		}
		ch.SendRequest("exit-status", false, ssh.Marshal(struct{ Status uint32 }{0}))
		return
	}
}

// credentialListener is a TLS listener that records every credential it is
// sent and plays a factory-fresh RS501A, taking only the factory passwords,
// so an operator that reaches it adopts it.
type credentialListener struct {
	mu        sync.Mutex
	basicAuth []string
	patches   []string
}

func (l *credentialListener) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	user, pass, _ := r.BasicAuth()
	body, _ := io.ReadAll(r.Body)
	l.mu.Lock()
	l.basicAuth = append(l.basicAuth, user+":"+pass)
	if r.Method == http.MethodPatch {
		l.patches = append(l.patches, string(body))
	}
	l.mu.Unlock()
	if !(user == bmcAdminUser && pass == bmcFactoryPasswords[0]) &&
		!(user == bmcAdministratorUser && pass == bmcAdministratorFactoryPassword) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	w.Header().Set("ETag", `"1"`)
	switch r.URL.Path {
	case "/redfish/v1/AccountService/Accounts":
		json.NewEncoder(w).Encode(map[string]any{"Members": []map[string]string{
			{"@odata.id": "/redfish/v1/AccountService/Accounts/2"}, {"@odata.id": "/redfish/v1/AccountService/Accounts/3"}}})
	case "/redfish/v1/AccountService/Accounts/2":
		json.NewEncoder(w).Encode(map[string]string{"UserName": bmcAdminUser})
	case "/redfish/v1/AccountService/Accounts/3":
		json.NewEncoder(w).Encode(map[string]string{"UserName": bmcAdministratorUser})
	default:
		json.NewEncoder(w).Encode(map[string]string{"PowerState": "On"})
	}
}

// Someone who may patch a RackLinuxHost, and read no Secret, gives a host
// with no BMC pin yet another BMC's MAC and the address of a TLS listener the
// edges reach with no gateway. The BMC's passwords are derived for its MAC,
// so the operator would log in with that BMC's and pin the listener's
// certificate. It sends no password until the edge's neighbour table shows
// spec.bmc.mac at the address, on the link the route leaves by.
func TestRackBMCSendsNoPasswordUntilTheEdgeSeesTheBMCsMAC(t *testing.T) {
	const otherBMC = "a0:ad:9f:25:c7:99" // another BMC of the site
	for _, tc := range []struct {
		name, mac, address, route, neighbors string
		sent                                 bool
	}{
		{name: "a tailnet peer", mac: otherBMC, address: "100.100.7.7",
			route: `100.100.7.7 dev tailscale0 table 52 src 100.64.0.8 uid 1000 \    cache `},
		{name: "one of the edge's own addresses", mac: otherBMC, address: "127.0.0.1",
			route: `local 127.0.0.1 dev lo table local src 127.0.0.1 uid 1000 \    cache <local> `},
		{name: "another device on the management segment", mac: otherBMC, address: "192.168.60.99",
			route:     `192.168.60.99 dev mgmt0 src 192.168.60.2 uid 1000 \    cache `,
			neighbors: "192.168.60.99 dev mgmt0 lladdr 02:00:5e:00:00:66 REACHABLE"},
		{name: "the BMC's MAC on another link than the route's", mac: otherBMC, address: "192.168.60.99",
			route:     `192.168.60.99 dev mgmt0 src 192.168.60.2 uid 1000 \    cache `,
			neighbors: "192.168.60.99 dev eno1 lladdr a0:ad:9f:25:c7:99 STALE"},
		{name: "a BMC with no MAC", address: "192.168.60.99",
			route:     `192.168.60.99 dev mgmt0 src 192.168.60.2 uid 1000 \    cache `,
			neighbors: "192.168.60.99 dev mgmt0 lladdr a0:ad:9f:25:c7:99 REACHABLE"},
		{name: "the BMC itself", mac: strings.ToUpper(otherBMC), address: "192.168.60.99", sent: true,
			route:     `192.168.60.99 dev mgmt0 src 192.168.60.2 uid 1000 \    cache `,
			neighbors: "192.168.60.99 dev mgmt0 lladdr a0:ad:9f:25:c7:99 REACHABLE"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			listener := &credentialListener{}
			server := httptest.NewTLSServer(listener)
			t.Cleanup(server.Close)
			edge := &fakeEdgeSSH{route: tc.route, neighbors: tc.neighbors, forward: server.Listener.Addr().String()}
			startFakeEdgeSSH(t, edge)

			host := bmcEdge()
			host.Spec.BMC = &infrav1.RackLinuxHostBMC{Address: tc.address, MAC: tc.mac}
			via := otherConnectedEdge()
			via.Status.Tailnet.Address = "127.0.0.1"
			h, _ := newBMCHarness(t, host, via)
			h.api.devices[0].Addresses = []string{"127.0.0.1"}
			h.r.BMCLink = nil
			h.r.EgressNamespace, h.r.EgressProxyGroup = "", ""

			got := h.reconcile(t, edgeUUID)

			listener.mu.Lock()
			basic, patches := listener.basicAuth, strings.Join(listener.patches, "\n")
			listener.mu.Unlock()
			secret := h.bmcSecretOrNil(t, edgeUUID)
			if !tc.sent {
				if len(basic) != 0 || secret != nil || got.Status.BMC.LastPowerRead.Error == "" {
					t.Fatalf("sent %v, Secret %v, read %+v; want nothing sent, nothing pinned and the read failed",
						basic, secret, got.Status.BMC.LastPowerRead)
				}
				return
			}
			identity := rackcard.Identity(otherBMC, "")
			admin := rackcard.BMCPassword(testBMCRootKey, "ber1", identity, rackcard.RoleBMCAdmin)
			administrator := rackcard.BMCPassword(testBMCRootKey, "ber1", identity, rackcard.RoleBMCAdministrator)
			sum := sha256.Sum256(server.Certificate().Raw)
			if !strings.Contains(patches, admin) || !strings.Contains(patches, administrator) ||
				secret == nil || string(secret.Data[amtTLSPinKey]) != hex.EncodeToString(sum[:]) {
				t.Fatalf("PATCH bodies %q, Secret %v; want the BMC adopted onto its derived passwords and its certificate pinned", patches, secret)
			}
		})
	}
}
