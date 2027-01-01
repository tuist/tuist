package egressproxy

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/netip"
	"strings"
	"sync"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/egress"
)

// A plain HTTP connection may ask for another site in each request, so in
// enforce mode the proxy serves it request by request rather than splicing it.

type connInfoKey struct{}

// connInfo is a guest's HTTP connection. Its requests come one at a time.
type connInfo struct {
	// switched is the connection to the site of a request it answered by
	// leaving HTTP.
	switched io.Closer
	guestDst netip.Addr
	// recorded are the sites already in the log for this connection.
	recorded map[string]bool
}

// maxRecordedSites bounds connInfo.recorded. A connection that asks for more
// has those past it logged at every request.
const maxRecordedSites = 32

// trackedConn runs done once when it closes.
type trackedConn struct {
	*net.TCPConn
	done func()
}

func (c *trackedConn) Close() error {
	defer c.done()
	return c.TCPConn.Close()
}

// connQueue is a listener of connections accepted elsewhere. It never closes.
type connQueue struct{ conns chan net.Conn }

func (q *connQueue) Accept() (net.Conn, error) { return <-q.conns, nil }
func (q *connQueue) Close() error              { return nil }
func (q *connQueue) Addr() net.Addr            { return &net.TCPAddr{} }

// copyBuffers serve bodies in larger pieces than the default 32 KiB.
type copyBuffers struct{ pool sync.Pool }

func (b *copyBuffers) Get() []byte  { return *b.pool.Get().(*[]byte) }
func (b *copyBuffers) Put(p []byte) { b.pool.Put(&p) }

var buffers = &copyBuffers{pool: sync.Pool{New: func() any { p := make([]byte, 128<<10); return &p }}}

func newHTTPServer(sb *sandbox) *http.Server {
	transport := &http.Transport{
		DialContext: func(ctx context.Context, _, addr string) (net.Conn, error) {
			host, _, err := net.SplitHostPort(addr)
			if err != nil {
				return nil, err
			}
			prefer, _ := ctx.Value(connInfoKey{}).(*connInfo)
			if prefer == nil {
				return nil, errors.New("no guest connection")
			}
			conn, err := sb.dialSite(ctx, host, 80, prefer.guestDst)
			if err != nil {
				return nil, err
			}
			return &trackedConn{TCPConn: conn, done: sync.OnceFunc(sb.hold(conn))}, nil
		},
		DisableCompression:  true,
		MaxIdleConnsPerHost: 32,
		IdleConnTimeout:     30 * time.Second,
		ReadBufferSize:      64 << 10,
		WriteBufferSize:     64 << 10,
		// The default is 10 MiB.
		MaxResponseHeaderBytes: maxHello,
	}
	proxy := &httputil.ReverseProxy{
		Transport:     transport,
		BufferPool:    buffers,
		FlushInterval: -1,
		ErrorLog:      log.New(io.Discard, "", 0),
		Rewrite: func(r *httputil.ProxyRequest) {
			r.Out.URL.Scheme = "http"
			r.Out.URL.Host = siteOf(r.In)
			r.Out.Host = r.In.Host
			// Rewrite drops these; the guest's request goes out as it came.
			for name, values := range r.In.Header {
				if name == "Forwarded" || strings.HasPrefix(name, "X-Forwarded-") {
					r.Out.Header[name] = values
				}
			}
			r.Out.URL.RawQuery = r.In.URL.RawQuery
			if _, ok := r.In.Header["User-Agent"]; !ok {
				r.Out.Header["User-Agent"] = nil
			}
		},
		ModifyResponse: func(res *http.Response) error {
			if res.StatusCode == http.StatusSwitchingProtocols {
				res.Request.Context().Value(connInfoKey{}).(*connInfo).switched = res.Body
			}
			return nil
		},
		ErrorHandler: func(w http.ResponseWriter, _ *http.Request, err error) {
			sb.log.Debug("a guest's request failed", "error", err)
			// As a direct connection that failed would.
			panic(http.ErrAbortHandler)
		},
	}
	return &http.Server{
		ReadHeaderTimeout: sniffTimeout,
		IdleTimeout:       5 * time.Minute,
		MaxHeaderBytes:    maxHello,
		ErrorLog:          log.New(io.Discard, "", 0),
		ConnContext: func(ctx context.Context, c net.Conn) context.Context {
			info := &connInfo{recorded: map[string]bool{}}
			if tracked, ok := c.(*trackedConn); ok {
				info.guestDst = originalDst(tracked.TCPConn).Addr()
			}
			return context.WithValue(ctx, connInfoKey{}, info)
		},
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { sb.serveHTTP(w, r, proxy) }),
	}
}

func (sb *sandbox) serveHTTP(w http.ResponseWriter, r *http.Request, proxy http.Handler) {
	info := r.Context().Value(connInfoKey{}).(*connInfo)
	site := siteOf(r)
	ctx, cancel := context.WithCancel(r.Context())
	defer cancel()
	f := &flow{end: cancel}
	if !sb.add(f) {
		http.Error(w, "too many connections", http.StatusServiceUnavailable)
		return
	}
	defer sb.drop(f)
	// The proxy leaves it open when the site switched unasked.
	defer func() {
		if info.switched != nil {
			_ = info.switched.Close()
			info.switched = nil
		}
	}()
	// The guest's own address is not where this goes, so no CIDR allows it.
	allowed := sb.decide(f, site, netip.Addr{})
	observe := sb.observes()
	if !info.recorded[site] {
		if len(info.recorded) < maxRecordedSites {
			info.recorded[site] = true
		}
		sb.record(site, info.guestDst, 80, allowed, observe)
	}
	if site == "" || r.Method == http.MethodConnect || !allowed && !observe {
		w.Header().Set("Connection", "close")
		http.Error(w, "This sandbox's network policy does not allow "+r.Host+".", http.StatusForbidden)
		return
	}
	// Only a WebSocket may leave HTTP: h2c would let later requests name
	// other sites unseen.
	if !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
		r.Header.Del("Upgrade")
		r.Header.Del("Http2-Settings")
	}
	proxy.ServeHTTP(w, r.WithContext(ctx))
}

// siteOf is the site r asks for, without a port.
func siteOf(r *http.Request) string {
	host := r.Host
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	return siteName(host)
}

// siteName is name as a site's, or none: longer, or with other characters, it
// names no host, and the log would keep it. The copy keeps nothing else of
// the message it was in.
func siteName(name string) string {
	name = egress.CanonicalName(name)
	if len(name) > 253 || strings.ContainsFunc(name, func(c rune) bool {
		return !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || strings.ContainsRune("-_.:[]", c))
	}) {
		return ""
	}
	return strings.Clone(name)
}

// sniffHTTP reads a request's head and returns the site it asks for with
// every byte read.
func sniffHTTP(rec *recorder) (site string, first []byte, err error) {
	// Not HTTP at all: no request line starts with anything but a letter.
	buf := make([]byte, 16<<10)
	for !bytes.Contains(rec.read, []byte("\r\n\r\n")) {
		if len(rec.read) > 0 && (rec.read[0] < 'A' || rec.read[0] > 'z') {
			return "", rec.read, errors.New("not HTTP")
		}
		if _, err := rec.Read(buf); err != nil {
			return "", rec.read, err
		}
	}
	req, err := http.ReadRequest(bufio.NewReader(bytes.NewReader(rec.read)))
	if err != nil {
		return "", rec.read, err
	}
	return siteOf(req), rec.read, nil
}
