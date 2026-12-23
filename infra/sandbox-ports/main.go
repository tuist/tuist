// sandbox-ports serves untrusted guest HTTP on a separate registrable domain.
// It sits behind a TLS ingress. Only Phoenix chooses relay destinations.
package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"

	"golang.org/x/net/publicsuffix"
)

const sessionCookie = "__Host-tuist-port"
const nonceCookie = "__Host-tuist-port-nonce"
const returnCookie = "__Host-tuist-port-return"
const maxGuestHeaderBytes = 64 << 10

// A program presents an exposure's access token as this header or query
// parameter; a browser that opened an access URL keeps it in accessCookie.
const accessHeader = "X-Tuist-Port-Token"
const accessParam = "tuist_port_token"
const accessCookie = "__Host-tuist-port-access"

// A Tuist dashboard page that shows a simulator's live view opens its
// WebSocket from the Tuist origin, with a browser grant Phoenix issued for the
// page's sign-in session in this query parameter (`Ports.issue_page_grant/2`).
const pageGrantParam = "tuist_port_grant"

var exposureID = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)

type gateway struct {
	domain, appURL, controlURL, tokenFile string
	client                                *http.Client
	checkInterval                         time.Duration
}

type admission struct {
	Token  string `json:"token"`
	Host   string `json:"relay_host"`
	Port   int    `json:"relay_port"`
	Ticket string `json:"ticket"`
	// Set on a 409 refusal: why an admitted viewer's sandbox is not running.
	Reason    string `json:"reason"`
	SandboxID string `json:"sandbox_id"`
	ExpiresAt string `json:"expires_at"`
	// The server confirms it took a request marked as from another origin.
	CrossOrigin bool `json:"cross_origin"`
}

func main() {
	g, err := newGateway(os.Getenv("PORTS_DOMAIN"), os.Getenv("APP_URL"), os.Getenv("CONTROL_URL"), os.Getenv("SERVICE_ACCOUNT_TOKEN_FILE"))
	if err != nil {
		log.Fatal(err)
	}
	addr := os.Getenv("LISTEN_ADDR")
	if addr == "" {
		addr = ":8080"
	}
	server := &http.Server{Addr: addr, Handler: g, ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 60 * time.Second, MaxHeaderBytes: 32 << 10}
	log.Fatal(server.ListenAndServe())
}

func newGateway(domain, appURL, controlURL, tokenFile string) (*gateway, error) {
	app, err := url.Parse(appURL)
	if err != nil || app.Scheme != "https" || app.Host == "" || app.User != nil || app.RawQuery != "" || app.Fragment != "" || (app.Path != "" && app.Path != "/") {
		return nil, errors.New("APP_URL must be an HTTPS origin")
	}
	guestSite, err := publicsuffix.EffectiveTLDPlusOne(domain)
	appSite, appErr := publicsuffix.EffectiveTLDPlusOne(app.Hostname())
	if err != nil || appErr != nil || guestSite == appSite || strings.ContainsAny(domain, "/: @") || domain != strings.ToLower(domain) {
		return nil, errors.New("PORTS_DOMAIN must be a DNS domain on a separate registrable site from APP_URL")
	}
	control, err := url.Parse(controlURL)
	if err != nil || control.Host == "" || (control.Scheme != "http" && control.Scheme != "https") || control.User != nil || control.RawQuery != "" || control.Fragment != "" || tokenFile == "" {
		return nil, errors.New("CONTROL_URL and SERVICE_ACCOUNT_TOKEN_FILE are required")
	}
	return &gateway{domain: domain, appURL: strings.TrimRight(appURL, "/"), controlURL: controlURL, tokenFile: tokenFile,
		client: &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}, checkInterval: 30 * time.Second}, nil
}

// How long the server may take to answer. A connect to an exposure with
// `wake` resumes its sleeping sandbox first, and a restore from object
// storage takes 15 to 45 seconds, plus up to 25 waiting for room.
const (
	controlTimeout = 15 * time.Second
	connectTimeout = 90 * time.Second
)

func (g *gateway) control(ctx context.Context, id, operation string, values map[string]string) (admission, int, error) {
	timeout := controlTimeout
	if operation == "connect" {
		timeout = connectTimeout
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	// Read on each call: projected ServiceAccount tokens rotate in place.
	token, err := os.ReadFile(g.tokenFile)
	if err != nil {
		return admission{}, 503, err
	}
	values["id"], values["operation"] = id, operation
	body, _ := json.Marshal(values)
	req, err := http.NewRequestWithContext(ctx, "POST", g.controlURL, bytes.NewReader(body))
	if err != nil {
		return admission{}, 503, err
	}
	req.Header.Set("Authorization", "Bearer "+strings.TrimSpace(string(token)))
	req.Header.Set("Content-Type", "application/json")
	res, err := g.client.Do(req)
	if err != nil {
		return admission{}, 503, err
	}
	defer res.Body.Close()
	if res.StatusCode == http.StatusConflict {
		var refusal admission
		_ = json.NewDecoder(io.LimitReader(res.Body, 16<<10)).Decode(&refusal)
		return refusal, res.StatusCode, errors.New("sandbox unavailable")
	}
	if res.StatusCode != http.StatusOK {
		return admission{}, res.StatusCode, errors.New("authorization refused")
	}
	var result admission
	err = json.NewDecoder(io.LimitReader(res.Body, 16<<10)).Decode(&result)
	return result, res.StatusCode, err
}

func securityHeaders(h http.Header) {
	h.Set("Cache-Control", "private, no-store")
	h.Set("Referrer-Policy", "no-referrer")
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("X-Frame-Options", "DENY")
	h.Set("Cross-Origin-Resource-Policy", "same-origin")
	h.Set("Origin-Agent-Cluster", "?1")
	// A second policy tightens framing without erasing the application's CSP.
	h.Add("Content-Security-Policy", "frame-ancestors 'none'")
	h.Set("X-Robots-Tag", "noindex, nofollow")
}

func setCookie(w http.ResponseWriter, name, value string, seconds int) {
	http.SetCookie(w, &http.Cookie{Name: name, Value: value, Path: "/", Secure: true, HttpOnly: true, SameSite: http.SameSiteLaxMode, MaxAge: seconds})
}

func cookieValue(r *http.Request, name string) string {
	// Reject duplicate credentials rather than picking a shadowed cookie.
	values := r.CookiesNamed(name)
	if len(values) != 1 {
		return ""
	}
	return values[0].Value
}

func navigation(r *http.Request) bool {
	return r.Method == "GET" && r.Header.Get("Sec-Fetch-Mode") == "navigate" && r.Header.Get("Sec-Fetch-Dest") == "document"
}

func (g *gateway) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	securityHeaders(w.Header())
	if r.URL.Path == "/healthz" && r.Host == "localhost" {
		w.WriteHeader(200)
		return
	}
	id := strings.TrimSuffix(r.Host, "."+g.domain)
	if !exposureID.MatchString(id) || r.Host != id+"."+g.domain {
		http.NotFound(w, r)
		return
	}
	if r.Method == "CONNECT" || r.Header.Get("Service-Worker") != "" {
		http.Error(w, "Unsupported request", 403)
		return
	}
	if r.URL.Path == "/_tuist/auth" {
		g.callback(w, r, id)
		return
	}
	if strings.HasPrefix(r.URL.Path, "/_tuist/") {
		http.NotFound(w, r)
		return
	}
	origin := r.Header.Get("Origin")
	if origin == g.appURL && websocketUpgrade(r) {
		g.pageWebSocket(w, r, id)
		return
	}
	site := r.Header.Get("Sec-Fetch-Site")
	if (origin != "" && origin != "https://"+r.Host) || ((site == "cross-site" || site == "same-site") && !navigation(r)) {
		g.crossOrigin(w, r, id)
		return
	}
	credential, fromQuery := accessCredential(r)
	if credential == nil {
		if token := cookieValue(r, sessionCookie); token != "" {
			credential = map[string]string{"token": token}
		}
	}
	if credential == nil {
		// A public exposure admits a request without credentials; a members
		// one answers 401 and the viewer signs in.
		relay, status, err := g.control(r.Context(), id, "connect", map[string]string{})
		if err == nil && relay.CrossOrigin {
			// Desktop apps such as T3 Code strip `Origin` and `Sec-Fetch-*`
			// from their window's requests, which still enforces CORS, so an
			// exposure that opted in serves every credential-free request
			// as one from another origin.
			w.Header().Del("Cross-Origin-Resource-Policy")
			g.proxy(w, r, id, map[string]string{"cross_origin": "true"}, relay)
			return
		}
		if err == nil {
			g.proxy(w, r, id, map[string]string{}, relay)
			return
		}
		if status != 401 {
			http.Error(w, unavailableMessage(relay), 503)
			return
		}
		g.signIn(w, r, id)
		return
	}
	relay, status, err := g.control(r.Context(), id, "connect", copyValues(credential))
	if err != nil {
		switch {
		case status != 401:
			http.Error(w, unavailableMessage(relay), 503)
		case credential["token"] != "":
			setCookie(w, sessionCookie, "", -1)
			g.signIn(w, r, id)
		default:
			setCookie(w, accessCookie, "", -1)
			http.Error(w, "Invalid or revoked access token.", 401)
		}
		return
	}
	if fromQuery && navigation(r) {
		// The application's own links drop the query parameter.
		setCookie(w, accessCookie, credential["access_token"], 3600)
	}
	g.proxy(w, r, id, credential, relay)
}

// pageWebSocket admits the one cross-origin request the gateway takes: a
// WebSocket a Tuist page opens with a browser grant in the query. Cookies
// never count here, and a refusal is a plain 401, never a sign-in redirect.
// The guest can't tell the difference: the grant is stripped like a token.
func (g *gateway) pageWebSocket(w http.ResponseWriter, r *http.Request, id string) {
	grant := r.URL.Query().Get(pageGrantParam)
	if grant == "" {
		http.Error(w, "Cross-origin request denied", 403)
		return
	}
	credential := map[string]string{"token": grant}
	relay, status, err := g.control(r.Context(), id, "connect", copyValues(credential))
	if err != nil {
		if status == 401 {
			http.Error(w, "Invalid or expired grant.", 401)
		} else {
			http.Error(w, unavailableMessage(relay), 503)
		}
		return
	}
	g.proxy(w, r, id, credential, relay)
}

// crossOrigin serves a request from another origin, such as a desktop app's
// window, only for a public exposure that opted in with `cross_origin`. It
// never carries Tuist credentials: the server admits it without any, refuses
// it before a connect can wake the sandbox, and the periodic validation
// carries the same mark, so turning the option off closes open streams. The
// guest application's own CORS headers decide what the other origin reads.
func (g *gateway) crossOrigin(w http.ResponseWriter, r *http.Request, id string) {
	credential := map[string]string{"cross_origin": "true"}
	relay, status, err := g.control(r.Context(), id, "connect", copyValues(credential))
	if err == nil && !relay.CrossOrigin {
		// A server that predates `cross_origin` admitted it as any request.
		err, status = errors.New("cross-origin not confirmed"), 401
	}
	if err != nil {
		if status == 401 {
			http.Error(w, "Cross-origin request denied", 403)
		} else {
			http.Error(w, "Sandbox unavailable. Try again in a moment.", 503)
		}
		return
	}
	// ReverseProxy adds the guest's headers to these; the response sets its own.
	w.Header().Del("Cross-Origin-Resource-Policy")
	g.proxy(w, r, id, credential, relay)
}

func websocketUpgrade(r *http.Request) bool {
	return r.Method == "GET" && strings.EqualFold(r.Header.Get("Upgrade"), "websocket")
}

// accessCredential reads an access token from the header, the query or the
// access cookie, in that order. fromQuery says the query carried it.
func accessCredential(r *http.Request) (map[string]string, bool) {
	if token := r.Header.Get(accessHeader); token != "" {
		return map[string]string{"access_token": token}, false
	}
	if token := r.URL.Query().Get(accessParam); token != "" {
		return map[string]string{"access_token": token}, true
	}
	if token := cookieValue(r, accessCookie); token != "" {
		return map[string]string{"access_token": token}, false
	}
	return nil, false
}

func copyValues(values map[string]string) map[string]string {
	copied := make(map[string]string, len(values))
	for key, value := range values {
		copied[key] = value
	}
	return copied
}

// Tells an admitted viewer why the application is gone and how to bring it
// back. Only the server's 409 carries a reason; anything else is an outage.
func unavailableMessage(refusal admission) string {
	sandbox := "<sandbox-id>"
	if exposureID.MatchString(refusal.SandboxID) {
		sandbox = refusal.SandboxID
	}
	restart := "Then start the application again in a long-running `tuist sandbox exec`; pausing stopped it."
	switch refusal.Reason {
	case "expired":
		when := "its lifetime ended"
		if at, err := time.Parse(time.RFC3339, refusal.ExpiresAt); err == nil {
			when += " at " + at.UTC().Format("15:04 UTC on 2 Jan")
		}
		return "This sandbox paused when " + when + ".\n\nResume it with `tuist sandbox resume " + sandbox + "` and keep it running longer with `tuist sandbox extend " + sandbox + " --lifetime-minutes <minutes>`. " + restart + "\n"
	case "paused", "archived":
		return "This sandbox is " + refusal.Reason + ".\n\nResume it with `tuist sandbox resume " + sandbox + "`. " + restart + "\n"
	case "":
		return "Sandbox unavailable. Try again in a moment.\n"
	default:
		return "This sandbox is " + refusal.Reason + " and not serving the application. Try again once it is running.\n"
	}
}

func (g *gateway) signIn(w http.ResponseWriter, r *http.Request, id string) {
	// APIs and WebSockets cannot follow a browser login. Never replay a POST.
	if !navigation(r) {
		http.Error(w, "Open this URL in your browser and sign in to Tuist.", 401)
		return
	}
	var random [32]byte
	if _, err := rand.Read(random[:]); err != nil {
		http.Error(w, "Sign-in unavailable", 503)
		return
	}
	nonce := base64.RawURLEncoding.EncodeToString(random[:])
	challenge := sha256.Sum256([]byte(nonce))
	setCookie(w, nonceCookie, nonce, 600)
	path := r.URL.RequestURI()
	if len(path) > 2000 {
		http.Error(w, "URL too long", 414)
		return
	}
	setCookie(w, returnCookie, base64.RawURLEncoding.EncodeToString([]byte(path)), 600)
	g.browserRedirect(w, nonce, g.appURL+"/sandbox-ports/"+id+"/authorize?challenge="+hex.EncodeToString(challenge[:]), false)
}

// Keep application fragments (including serve-sim's token) on the guest origin.
// HTTP redirects alone leak them to the login page and lose them when a login
// form or an identity provider navigates. sessionStorage survives that round trip
// in this tab; neither Tuist nor the gateway receives the fragment.
func (g *gateway) browserRedirect(w http.ResponseWriter, nonce, target string, restore bool) {
	keyJSON, _ := json.Marshal("tuist-port-fragment:" + nonce)
	targetJSON, _ := json.Marshal(target)
	script := "const key=" + string(keyJSON) + ";let target=" + string(targetJSON) + ";"
	if restore {
		script += "target += sessionStorage.getItem(key) || '';sessionStorage.removeItem(key);"
	} else {
		script += "sessionStorage.setItem(key, location.hash);"
	}
	script += "location.replace(target);"
	digest := sha256.Sum256([]byte(script))
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'; base-uri 'none'; script-src 'sha256-"+base64.StdEncoding.EncodeToString(digest[:])+"'")
	_, _ = fmt.Fprintf(w, "<!doctype html><meta charset=utf-8><title>Tuist sandbox</title><noscript>Enable JavaScript to sign in to this sandbox application.</noscript><script>%s</script>", script)
}

func (g *gateway) callback(w http.ResponseWriter, r *http.Request, id string) {
	if r.Method != "GET" {
		http.Error(w, "Method not allowed", 405)
		return
	}
	nonce, code := cookieValue(r, nonceCookie), r.URL.Query().Get("code")
	if nonce == "" || code == "" {
		http.Error(w, "Sign-in expired. Open the original URL again.", 401)
		return
	}
	grant, _, err := g.control(r.Context(), id, "redeem", map[string]string{"code": code, "nonce": nonce})
	if err != nil || grant.Token == "" {
		http.Error(w, "Sign-in expired. Open the original URL again.", 401)
		return
	}
	pathBytes, _ := base64.RawURLEncoding.DecodeString(cookieValue(r, returnCookie))
	path := string(pathBytes)
	if !strings.HasPrefix(path, "/") || strings.HasPrefix(path, "//") || strings.ContainsAny(path, "\\\r\n") {
		path = "/"
	}
	setCookie(w, sessionCookie, grant.Token, 3600)
	setCookie(w, nonceCookie, "", -1)
	setCookie(w, returnCookie, "", -1)
	g.browserRedirect(w, nonce, "https://"+r.Host+path, true)
}

func (g *gateway) proxy(w http.ResponseWriter, r *http.Request, id string, credential map[string]string, relay admission) {
	if relay.Host == "" || relay.Port < 1 || relay.Port > 65535 || relay.Ticket == "" || strings.ContainsAny(relay.Ticket, " \r\n") {
		http.Error(w, "Sandbox unavailable", 503)
		return
	}
	crossOrigin := credential["cross_origin"] == "true"
	ctx, cancel := context.WithTimeout(r.Context(), time.Hour)
	defer cancel()
	// One request, one ticket, one transport: never reuse a connection between
	// viewers or exposures. Cancellation also closes upgraded WebSockets.
	// The guest controls its response headers, which the gateway parses
	// (ReverseProxy reads Content-Type to decide flushing). Bound them far
	// below the 10 MB default; the ingress already rejects headers past its
	// proxy buffer (a few KiB).
	transport := &http.Transport{DisableKeepAlives: true, DisableCompression: true, ResponseHeaderTimeout: 30 * time.Second,
		MaxResponseHeaderBytes: maxGuestHeaderBytes,
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			conn, err := (&net.Dialer{Timeout: 10 * time.Second}).DialContext(ctx, "tcp", net.JoinHostPort(relay.Host, strconv.Itoa(relay.Port)))
			if err != nil {
				return nil, err
			}
			_ = conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
			if _, err := fmt.Fprintf(conn, "tuist-port-ticket %s\n", relay.Ticket); err != nil {
				conn.Close()
				return nil, err
			}
			_ = conn.SetWriteDeadline(time.Time{})
			return conn, nil
		}}
	defer transport.CloseIdleConnections()
	go func() {
		ticker := time.NewTicker(g.checkInterval)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				if result, _, err := g.control(ctx, id, "validate", copyValues(credential)); err != nil || (crossOrigin && !result.CrossOrigin) {
					cancel()
					return
				}
			}
		}
	}()
	proxy := &httputil.ReverseProxy{Transport: transport, FlushInterval: -1,
		Rewrite: func(p *httputil.ProxyRequest) {
			p.Out.URL.Scheme, p.Out.URL.Host, p.Out.Host = "http", r.Host, r.Host
			// Strip caller-supplied identity/proxy headers. Authorization belongs
			// to the guest application (e.g. serve-sim), never to this gateway.
			for key := range p.Out.Header {
				lower := strings.ToLower(key)
				if strings.HasPrefix(lower, "x-forwarded-") || strings.HasPrefix(lower, "x-tuist-") || strings.HasPrefix(lower, "x-auth-") || lower == "forwarded" || lower == "x-real-ip" || lower == "proxy-authorization" {
					p.Out.Header.Del(key)
				}
			}
			p.Out.Header.Del("Cookie")
			for _, c := range r.Cookies() {
				if !strings.HasPrefix(c.Name, "__Host-tuist-port") {
					p.Out.AddCookie(c)
				}
			}
			// The access token never reaches the guest application.
			p.Out.Header.Del(accessHeader)
			if query := p.Out.URL.Query(); query.Has(accessParam) || query.Has(pageGrantParam) {
				query.Del(accessParam)
				query.Del(pageGrantParam)
				p.Out.URL.RawQuery = query.Encode()
			}
			p.Out.Header.Set("X-Forwarded-Proto", "https")
			p.Out.Header.Set("X-Forwarded-Host", r.Host)
		},
		ModifyResponse: func(res *http.Response) error {
			cookies := res.Cookies()
			res.Header.Del("Set-Cookie")
			for _, c := range cookies {
				if strings.HasPrefix(c.Name, "__Host-tuist-port") {
					continue
				}
				// All application cookies stay on this exposure's hostname.
				c.Domain, c.Secure = "", true
				res.Header.Add("Set-Cookie", c.String())
			}
			if !crossOrigin {
				for key := range res.Header {
					if strings.HasPrefix(strings.ToLower(key), "access-control-") {
						res.Header.Del(key)
					}
				}
			}
			securityHeaders(res.Header)
			if crossOrigin {
				res.Header.Set("Cross-Origin-Resource-Policy", "cross-origin")
			}
			// ReverseProxy closes its upgraded backend when the request's context
			// is cancelled; regular streaming bodies observe it through Transport.
			return nil
		},
		ErrorHandler: func(w http.ResponseWriter, _ *http.Request, _ error) {
			http.Error(w, "Sandbox application unavailable", 502)
		},
		ErrorLog: log.New(io.Discard, "", 0),
	}
	proxy.ServeHTTP(w, r.WithContext(ctx))
}
