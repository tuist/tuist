package main

import (
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/net/websocket"
)

const testID = "1a234567-1234-1234-1234-123456789abc"
const testHost = testID + ".ports.example.net"

// Use the host's actual ticket-preface protocol and real TCP, HTTP and
// WebSocket connections, not a mocked RoundTripper.
type ticketListener struct{ net.Listener }
type bufferedConn struct {
	net.Conn
	reader *bufio.Reader
}

func (c *bufferedConn) Read(p []byte) (int, error) { return c.reader.Read(p) }
func (l ticketListener) Accept() (net.Conn, error) {
	c, err := l.Listener.Accept()
	if err != nil {
		return nil, err
	}
	r := bufio.NewReader(c)
	_ = c.SetReadDeadline(time.Now().Add(3 * time.Second))
	line, err := r.ReadString('\n')
	if err != nil || line != "tuist-port-ticket once-only\n" {
		c.Close()
		return nil, io.ErrUnexpectedEOF
	}
	_ = c.SetReadDeadline(time.Time{})
	return &bufferedConn{Conn: c, reader: r}, nil
}

func fixture(t *testing.T, handler http.Handler) (*gateway, *httptest.Server, *atomic.Int32) {
	t.Helper()
	return fixtureWith(t, handler, false)
}

// fixtureWith's control admits the browser grant, the access token
// "program-token" and, for a public exposure, requests with neither.
func fixtureWith(t *testing.T, handler http.Handler, public bool) (*gateway, *httptest.Server, *atomic.Int32) {
	t.Helper()
	return fixtureOrigins(t, handler, public, false, nil)
}

// fixtureOrigins's control also takes requests the gateway marks as from
// another origin when crossOrigin is set, and only without credentials, as
// the server does for a public exposure with `cross_origin`. It sends every
// payload it receives to payloads when that is not nil.
func fixtureOrigins(t *testing.T, handler http.Handler, public, crossOrigin bool, payloads chan<- map[string]string) (*gateway, *httptest.Server, *atomic.Int32) {
	t.Helper()
	return fixtureServer(t, handler, public, crossOrigin, false, payloads)
}

// fixtureServer with legacy plays a server that predates `cross_origin`: it
// ignores the mark and admits a public exposure's request without confirming.
func fixtureServer(t *testing.T, handler http.Handler, public, crossOrigin, legacy bool, payloads chan<- map[string]string) (*gateway, *httptest.Server, *atomic.Int32) {
	t.Helper()
	guest := httptest.NewUnstartedServer(handler)
	guest.Listener = ticketListener{guest.Listener}
	guest.Start()
	t.Cleanup(guest.Close)
	addr := guest.Listener.Addr().(*net.TCPAddr)
	status := &atomic.Int32{}
	status.Store(200)
	control := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer workload" {
			t.Error("missing gateway identity")
			w.WriteHeader(401)
			return
		}
		var payload map[string]string
		_ = json.NewDecoder(r.Body).Decode(&payload)
		if payload["id"] != testID {
			w.WriteHeader(401)
			return
		}
		if code := status.Load(); code == 409 {
			w.WriteHeader(409)
			_, _ = io.WriteString(w, `{"reason":"expired","sandbox_id":"`+testID+`","expires_at":"2026-12-08T10:02:05Z"}`)
			return
		} else if code != 200 {
			w.WriteHeader(int(code))
			return
		}
		if payload["operation"] == "redeem" {
			if payload["code"] != "code" || payload["nonce"] == "" {
				w.WriteHeader(401)
				return
			}
			_ = json.NewEncoder(w).Encode(admission{Token: "browser-grant"})
			return
		}
		if payloads != nil {
			payloads <- payload
		}
		anonymous := payload["token"] == "" && payload["access_token"] == ""
		if !legacy && payload["cross_origin"] == "true" && !(public && crossOrigin && anonymous) {
			w.WriteHeader(401)
			return
		}
		if payload["token"] != "browser-grant" && payload["access_token"] != "program-token" && !(public && anonymous) {
			w.WriteHeader(401)
			return
		}
		// The server confirms every admission to an opted-in exposure.
		confirmed := public && crossOrigin && !legacy
		_ = json.NewEncoder(w).Encode(admission{Host: "127.0.0.1", Port: addr.Port, Ticket: "once-only", CrossOrigin: confirmed})
	}))
	t.Cleanup(control.Close)
	file := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(file, []byte("workload"), 0600); err != nil {
		t.Fatal(err)
	}
	g, err := newGateway("ports.example.net", "https://tuist.example.com", control.URL, file)
	if err != nil {
		t.Fatal(err)
	}
	g.checkInterval = 20 * time.Millisecond
	server := httptest.NewServer(g)
	t.Cleanup(server.Close)
	return g, server, status
}

func request(t *testing.T, server *httptest.Server, method, path string, headers http.Header) *http.Response {
	t.Helper()
	r, _ := http.NewRequest(method, server.URL+path, nil)
	r.Host, r.Header = testHost, headers
	client := *server.Client()
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	res, err := client.Do(r)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { res.Body.Close() })
	return res
}

func TestSignInAndCallback(t *testing.T) {
	t.Parallel()
	_, server, _ := fixture(t, http.NotFoundHandler())
	headers := http.Header{"Sec-Fetch-Mode": {"navigate"}, "Sec-Fetch-Dest": {"document"}}
	res := request(t, server, "GET", "/preview?q=one", headers)
	body, _ := io.ReadAll(res.Body)
	if res.StatusCode != 200 || !strings.Contains(string(body), "sessionStorage.setItem(key, location.hash)") {
		t.Fatalf("login: %d", res.StatusCode)
	}
	var cookies []string
	for _, c := range res.Cookies() {
		if !c.Secure || !c.HttpOnly || c.Domain != "" || c.Path != "/" {
			t.Fatal("unsafe credential cookie")
		}
		if c.Name == nonceCookie {
			hash := sha256.Sum256([]byte(c.Value))
			if !strings.Contains(string(body), "/authorize?challenge="+hex.EncodeToString(hash[:])) {
				t.Fatal("challenge mismatch")
			}
		}
		cookies = append(cookies, c.Name+"="+c.Value)
	}
	res = request(t, server, "GET", "/_tuist/auth?code=code", http.Header{"Cookie": {strings.Join(cookies, "; ")}})
	body, _ = io.ReadAll(res.Body)
	if res.StatusCode != 200 || !strings.Contains(string(body), "https://"+testHost+"/preview?q=one") || !strings.Contains(string(body), "sessionStorage.removeItem(key)") {
		t.Fatalf("callback: %d %s", res.StatusCode, body)
	}
	if res.Cookies()[0].Name != sessionCookie || res.Cookies()[0].Value != "browser-grant" {
		t.Fatal("missing grant")
	}
	if got := request(t, server, "GET", "/_tuist/auth?code=code", http.Header{}).StatusCode; got != 401 {
		t.Fatalf("callback without nonce: %d", got)
	}
	if got := request(t, server, "POST", "/action", headers).StatusCode; got != 401 {
		t.Fatalf("POST redirected: %d", got)
	}
}

func TestHTTPIsolation(t *testing.T) {
	t.Parallel()
	seen := make(chan *http.Request, 1)
	_, server, status := fixture(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seen <- r.Clone(r.Context())
		w.Header().Add("Set-Cookie", sessionCookie+"=stolen; Path=/")
		w.Header().Add("Set-Cookie", "app=ok; Domain=ports.example.net; Path=/")
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.Header().Set("Cache-Control", "public, max-age=999")
		w.Header().Set("Content-Security-Policy", "default-src 'self'")
		_, _ = io.WriteString(w, "streamed guest bytes")
	}))
	headers := http.Header{"Cookie": {sessionCookie + "=browser-grant; app=own"}, "Authorization": {"Bearer guest-secret"}, "X-Forwarded-Proto": {"http"}, "X-Tuist-User": {"admin"}, "Origin": {"https://" + testHost}}
	res := request(t, server, "GET", "/stream?q=1", headers)
	body, _ := io.ReadAll(res.Body)
	if res.StatusCode != 200 || string(body) != "streamed guest bytes" {
		t.Fatalf("proxy: %d %s", res.StatusCode, body)
	}
	got := <-seen
	if got.URL.RequestURI() != "/stream?q=1" || got.Host != testHost || got.Header.Get("Cookie") != "app=own" || got.Header.Get("Authorization") != "Bearer guest-secret" || got.Header.Get("X-Tuist-User") != "" || got.Header.Get("X-Forwarded-Proto") != "https" {
		t.Fatalf("guest headers: %v", got.Header)
	}
	if len(res.Cookies()) != 1 || res.Cookies()[0].Domain != "" || !res.Cookies()[0].Secure || res.Header.Get("Access-Control-Allow-Origin") != "" || res.Header.Get("Cache-Control") != "private, no-store" {
		t.Fatalf("response boundary: %v", res.Header)
	}
	if policies := strings.Join(res.Header.Values("Content-Security-Policy"), ";"); !strings.Contains(policies, "default-src 'self'") || !strings.Contains(policies, "frame-ancestors 'none'") {
		t.Fatalf("application CSP lost: %s", policies)
	}
	for _, origin := range []string{"https://evil.example.org", "https://another.ports.example.net", "null"} {
		bad := headers.Clone()
		bad.Set("Origin", origin)
		if got := request(t, server, "POST", "/action", bad).StatusCode; got != 403 {
			t.Fatalf("origin %s: %d", origin, got)
		}
	}
	duplicate := headers.Clone()
	duplicate.Add("Cookie", sessionCookie+"=shadow")
	if got := request(t, server, "GET", "/stream", duplicate).StatusCode; got != 401 {
		t.Fatalf("duplicate credentials accepted: %d", got)
	}
	for _, forbidden := range []http.Header{
		{"Service-Worker": {"script"}},
		{"Sec-Fetch-Site": {"same-site"}},
	} {
		forbidden.Set("Cookie", sessionCookie+"=browser-grant")
		if got := request(t, server, "GET", "/stream", forbidden).StatusCode; got != 403 {
			t.Fatalf("unsafe browser request accepted: %d", got)
		}
	}
	status.Store(401)
	if got := request(t, server, "GET", "/stream", headers).StatusCode; got != 401 {
		t.Fatalf("revocation: %d", got)
	}
	status.Store(503)
	if got := request(t, server, "GET", "/stream", headers).StatusCode; got != 503 {
		t.Fatalf("control outage: %d", got)
	}
	status.Store(409)
	res = request(t, server, "GET", "/stream", headers)
	body, _ = io.ReadAll(res.Body)
	if res.StatusCode != 503 || !strings.Contains(string(body), "paused when its lifetime ended at 10:02 UTC on 8 Dec") || !strings.Contains(string(body), "tuist sandbox extend "+testID) {
		t.Fatalf("expired sandbox: %d %s", res.StatusCode, body)
	}
}

func TestWebSocketAndStreamRevocation(t *testing.T) {
	t.Parallel()
	for _, code := range []int32{401, 503} {
		t.Run(http.StatusText(int(code)), func(t *testing.T) {
			mux := http.NewServeMux()
			mux.Handle("/ws", websocket.Handler(func(ws *websocket.Conn) { defer ws.Close(); _, _ = io.Copy(ws, ws) }))
			mux.HandleFunc("/stream", func(w http.ResponseWriter, r *http.Request) {
				_, _ = io.WriteString(w, "first\n")
				w.(http.Flusher).Flush()
				<-r.Context().Done()
			})
			_, server, status := fixture(t, mux)
			stream := request(t, server, "GET", "/stream", http.Header{"Cookie": {sessionCookie + "=browser-grant"}})
			r := bufio.NewReader(stream.Body)
			if line, err := r.ReadString('\n'); err != nil || line != "first\n" {
				t.Fatalf("stream buffered: %q %v", line, err)
			}
			config, _ := websocket.NewConfig("ws://"+testHost+"/ws", "https://"+testHost)
			config.Header.Set("Cookie", sessionCookie+"=browser-grant")
			u, _ := url.Parse(server.URL)
			c, err := net.Dial("tcp", u.Host)
			if err != nil {
				t.Fatal(err)
			}
			ws, err := websocket.NewClient(config, c)
			if err != nil {
				c.Close()
				t.Fatal(err)
			}
			defer ws.Close()
			_ = ws.SetDeadline(time.Now().Add(3 * time.Second))
			if err := websocket.Message.Send(ws, []byte("input control")); err != nil {
				t.Fatal(err)
			}
			var message []byte
			if err := websocket.Message.Receive(ws, &message); err != nil || string(message) != "input control" {
				t.Fatalf("websocket echo: %q %v", message, err)
			}
			status.Store(code)
			start := time.Now()
			if err := websocket.Message.Receive(ws, &message); err == nil {
				t.Fatal("revoked socket stayed open")
			}
			if time.Since(start) > time.Second {
				t.Fatal("socket only closed on client deadline")
			}
			if _, err := r.ReadByte(); err == nil {
				t.Fatal("revoked HTTP stream stayed open")
			}
		})
	}
}

func TestGuestResponseHeaderLimit(t *testing.T) {
	t.Parallel()
	// A guest's Content-Type parameters are parsed by the gateway; past the
	// cap the response is refused instead of parsed.
	huge := "text/html" + strings.Repeat("; p=v", 2*maxGuestHeaderBytes/5)
	_, server, _ := fixture(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/huge" {
			w.Header().Set("Content-Type", huge)
		} else {
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
		}
		_, _ = io.WriteString(w, "ok")
	}))
	headers := http.Header{"Cookie": {sessionCookie + "=browser-grant"}}
	if got := request(t, server, "GET", "/huge", headers).StatusCode; got != 502 {
		t.Fatalf("oversized guest headers: %d", got)
	}
	if got := request(t, server, "GET", "/normal", headers).StatusCode; got != 200 {
		t.Fatalf("ordinary guest headers: %d", got)
	}
}

func TestRejectSharedSite(t *testing.T) {
	t.Parallel()
	for _, domain := range []string{"tuist.dev", "ports.tuist.dev", "com", "ports.example.net/path"} {
		if _, err := newGateway(domain, "https://tuist.dev", "http://control/internal/ports", "token"); err == nil {
			t.Fatalf("accepted %s", domain)
		}
	}
}

func TestAccessTokensAdmitProgramsAndNeverReachTheGuest(t *testing.T) {
	t.Parallel()
	seen := make(chan *http.Request, 4)
	_, server, _ := fixture(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seen <- r.Clone(r.Context())
		_, _ = io.WriteString(w, "guest")
	}))
	// A program: header, no browser headers, no Origin.
	res := request(t, server, "GET", "/api?x=1", http.Header{accessHeader: {"program-token"}})
	if body, _ := io.ReadAll(res.Body); res.StatusCode != 200 || string(body) != "guest" {
		t.Fatalf("header token: %d %s", res.StatusCode, body)
	}
	if got := <-seen; got.Header.Get(accessHeader) != "" || got.URL.RequestURI() != "/api?x=1" {
		t.Fatalf("token reached the guest: %s %v", got.URL.RequestURI(), got.Header)
	}
	// An access URL opened in a browser keeps the token in a cookie.
	navigate := http.Header{"Sec-Fetch-Mode": {"navigate"}, "Sec-Fetch-Dest": {"document"}}
	res = request(t, server, "GET", "/?tuist_port_token=program-token&page=2", navigate)
	if res.StatusCode != 200 {
		t.Fatalf("query token: %d", res.StatusCode)
	}
	if got := <-seen; got.URL.RequestURI() != "/?page=2" {
		t.Fatalf("token reached the guest: %s", got.URL.RequestURI())
	}
	var access *http.Cookie
	for _, c := range res.Cookies() {
		if c.Name == accessCookie {
			access = c
		}
	}
	if access == nil || access.Value != "program-token" || !access.HttpOnly || !access.Secure || access.Domain != "" {
		t.Fatalf("access cookie: %+v", res.Cookies())
	}
	res = request(t, server, "GET", "/next", http.Header{"Cookie": {accessCookie + "=program-token; app=own"}})
	if res.StatusCode != 200 {
		t.Fatalf("access cookie: %d", res.StatusCode)
	}
	if got := <-seen; got.Header.Get("Cookie") != "app=own" {
		t.Fatalf("access cookie reached the guest: %v", got.Header)
	}
	// A wrong or revoked token is refused, never redirected to sign in.
	for _, headers := range []http.Header{{accessHeader: {"revoked"}}, {"Cookie": {accessCookie + "=revoked"}}} {
		if got := request(t, server, "GET", "/", headers).StatusCode; got != 401 {
			t.Fatalf("revoked token %v: %d", headers, got)
		}
	}
	// Without a token a members URL still asks for a sign-in.
	if res := request(t, server, "GET", "/", navigate); res.StatusCode != 200 || len(res.Cookies()) == 0 || res.Cookies()[0].Name != nonceCookie {
		t.Fatalf("members URL without credentials: %d", res.StatusCode)
	}
}

func TestPublicExposuresAdmitAnyone(t *testing.T) {
	t.Parallel()
	_, server, _ := fixtureWith(t, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, "shared")
	}), true)
	navigate := http.Header{"Sec-Fetch-Mode": {"navigate"}, "Sec-Fetch-Dest": {"document"}, "Sec-Fetch-Site": {"cross-site"}}
	for _, headers := range []http.Header{{}, navigate} {
		res := request(t, server, "GET", "/", headers)
		if body, _ := io.ReadAll(res.Body); res.StatusCode != 200 || string(body) != "shared" {
			t.Fatalf("public %v: %d %s", headers, res.StatusCode, body)
		}
	}
}

func TestTuistPagesOpenWebSocketsWithAGrantOnly(t *testing.T) {
	t.Parallel()
	seen := make(chan string, 4)
	mux := http.NewServeMux()
	mux.Handle("/", websocket.Handler(func(ws *websocket.Conn) {
		seen <- ws.Request().URL.RequestURI()
		defer ws.Close()
		_, _ = io.Copy(ws, ws)
	}))
	_, server, _ := fixture(t, mux)
	dial := func(path, origin string, header http.Header) (*websocket.Conn, error) {
		config, _ := websocket.NewConfig("ws://"+testHost+path, origin)
		for key, values := range header {
			config.Header[key] = values
		}
		u, _ := url.Parse(server.URL)
		c, err := net.Dial("tcp", u.Host)
		if err != nil {
			t.Fatal(err)
		}
		ws, err := websocket.NewClient(config, c)
		if err != nil {
			c.Close()
		}
		return ws, err
	}
	ws, err := dial("/?tuist_port_grant=browser-grant&v=1", "https://tuist.example.com", nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	_ = ws.SetDeadline(time.Now().Add(3 * time.Second))
	if err := websocket.Message.Send(ws, "touch"); err != nil {
		t.Fatal(err)
	}
	var echo string
	if err := websocket.Message.Receive(ws, &echo); err != nil || echo != "touch" {
		t.Fatalf("page websocket: %q %v", echo, err)
	}
	if got := <-seen; got != "/?v=1" {
		t.Fatalf("grant reached the guest: %s", got)
	}
	// Only a WebSocket from the Tuist origin, with the grant in the query.
	refused := []struct {
		path, origin string
		header       http.Header
	}{
		{"/?tuist_port_grant=revoked", "https://tuist.example.com", nil},
		{"/", "https://tuist.example.com", http.Header{"Cookie": {sessionCookie + "=browser-grant"}}},
		{"/?tuist_port_grant=browser-grant", "https://other.example.com", nil},
		{"/?tuist_port_grant=browser-grant", "https://ports.example.net", nil},
	}
	for _, c := range refused {
		if ws, err := dial(c.path, c.origin, c.header); err == nil {
			ws.Close()
			t.Fatalf("admitted %s from %s", c.path, c.origin)
		}
	}
	res := request(t, server, "GET", "/?tuist_port_grant=browser-grant", http.Header{"Origin": {"https://tuist.example.com"}})
	if res.StatusCode != 403 {
		t.Fatalf("plain request from the Tuist origin: %d", res.StatusCode)
	}
}

func TestCrossOriginOnlyForOptedInPublicExposures(t *testing.T) {
	t.Parallel()
	seen := make(chan *http.Request, 4)
	guest := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seen <- r.Clone(r.Context())
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.Header().Set("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
		if r.Method == "OPTIONS" {
			w.WriteHeader(204)
			return
		}
		_, _ = io.WriteString(w, `{"environment":"ok"}`)
	})
	// A desktop app's window, carrying every Tuist credential a browser could.
	headers := http.Header{
		"Origin":          {"t3code://app"},
		"Sec-Fetch-Site":  {"cross-site"},
		"Cookie":          {sessionCookie + "=browser-grant; " + accessCookie + "=program-token; app=own"},
		accessHeader:      {"program-token"},
		"Authorization":   {"Bearer guest-secret"},
		"Accept-Language": {"en"},
	}

	payloads := make(chan map[string]string, 8)
	_, server, _ := fixtureOrigins(t, guest, true, true, payloads)
	for _, method := range []string{"OPTIONS", "GET"} {
		res := request(t, server, method, "/.well-known/t3/environment?tuist_port_token=program-token", headers)
		if res.StatusCode >= 300 {
			t.Fatalf("%s: %d", method, res.StatusCode)
		}
		if res.Header.Get("Access-Control-Allow-Origin") != "*" || res.Header.Get("Access-Control-Allow-Methods") == "" {
			t.Fatalf("%s: guest CORS headers dropped: %v", method, res.Header)
		}
		if corp := res.Header.Values("Cross-Origin-Resource-Policy"); len(corp) != 1 || corp[0] != "cross-origin" {
			t.Fatalf("%s: resource policy %v", method, corp)
		}
		if res.Header.Get("X-Frame-Options") != "DENY" || res.Header.Get("Cache-Control") != "private, no-store" {
			t.Fatalf("%s: security headers lost: %v", method, res.Header)
		}
		got := <-seen
		if got.Header.Get("Cookie") != "app=own" || got.Header.Get(accessHeader) != "" || got.URL.Query().Has(accessParam) || got.Header.Get("Authorization") != "Bearer guest-secret" {
			t.Fatalf("%s: guest saw %v %s", method, got.Header, got.URL)
		}
		payload := <-payloads
		if payload["cross_origin"] != "true" || payload["token"] != "" || payload["access_token"] != "" {
			t.Fatalf("%s: control got credentials: %v", method, payload)
		}
	}

	// T3 Code's desktop window strips Origin and Sec-Fetch-* but still
	// enforces CORS, so an opted-in exposure keeps the guest's headers on
	// any credential-free request; one without the option still drops them.
	for _, optedIn := range []bool{true, false} {
		_, plain, _ := fixtureOrigins(t, guest, true, optedIn, payloads)
		res := request(t, plain, "GET", "/.well-known/t3/environment", http.Header{"Cookie": {"app=own"}})
		<-seen
		<-payloads
		if res.StatusCode != 200 {
			t.Fatalf("opted in=%v, originless: %d", optedIn, res.StatusCode)
		}
		corp := res.Header.Values("Cross-Origin-Resource-Policy")
		if optedIn && (res.Header.Get("Access-Control-Allow-Origin") != "*" || len(corp) != 1 || corp[0] != "cross-origin") {
			t.Fatalf("originless request to an opted-in exposure: %v", res.Header)
		}
		if !optedIn && (res.Header.Get("Access-Control-Allow-Origin") != "" || slices.Contains(corp, "cross-origin")) {
			t.Fatalf("originless request without the option kept CORS: %v", res.Header)
		}
	}

	// Public without the option, and members with it, refuse other origins
	// before they reach the guest.
	for _, public := range []bool{true, false} {
		_, refusing, _ := fixtureOrigins(t, guest, public, !public, nil)
		if got := request(t, refusing, "GET", "/.well-known/t3/environment", headers).StatusCode; got != 403 {
			t.Fatalf("public=%v: %d", public, got)
		}
	}
	_, legacy, _ := fixtureServer(t, guest, true, false, true, nil)
	if got := request(t, legacy, "GET", "/.well-known/t3/environment", headers).StatusCode; got != 403 {
		t.Fatalf("unconfirmed by an older server: %d", got)
	}
	select {
	case r := <-seen:
		t.Fatalf("refused request reached the guest: %s", r.URL)
	default:
	}
}
