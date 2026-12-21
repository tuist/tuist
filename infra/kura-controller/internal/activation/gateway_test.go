package activation

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type roundTripper func(*http.Request) (*http.Response, error)

func (f roundTripper) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func request(host string) *http.Request {
	r := httptest.NewRequest(http.MethodPut, "https://"+host+"/api/cache/cas/blob", strings.NewReader("artifact"))
	r.Header.Set("Authorization", "Bearer test-token")
	return r
}

func TestEnvironment(t *testing.T) {
	cases := map[string]string{"acme.cache.tuist.dev": "production", "acme-staging.cache.tuist.dev": "staging", "acme-canary.cache.tuist.dev": "canary", "acme.cache.tuist.dev.evil": "", "a.b.cache.tuist.dev": "", "-a.cache.tuist.dev": "", "a-.cache.tuist.dev": "", "a-canary-staging.cache.tuist.dev": "", "acme.cache.tuist.dev:444": ""}
	for host, want := range cases {
		env, ok := Environment(host)
		if ok != (want != "") || ok && env != want {
			t.Errorf("%s: %s,%v", host, env, ok)
		}
	}
}

func TestColdUploadWaitsWithoutReadingOrReplayingBody(t *testing.T) {
	var resolutions atomic.Int32
	control := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "POST" || r.URL.Query().Get("host") != "acme-staging.cache.tuist.dev" || r.Header.Get("Authorization") != "Bearer test-token" {
			t.Error("lost control scope")
		}
		if resolutions.Add(1) == 1 {
			w.WriteHeader(202)
			return
		}
		fmt.Fprint(w, `{"endpoint":"https://acme-eu.kura.tuist.dev"}`)
	}))
	defer control.Close()
	g := New(Servers{"staging": control.URL}, 2)
	g.Poll = time.Millisecond
	var calls atomic.Int32
	g.Transport = roundTripper(func(r *http.Request) (*http.Response, error) {
		calls.Add(1)
		if resolutions.Load() < 2 {
			t.Error("forwarded before activation")
		}
		if r.URL.Host != "acme-eu.kura.tuist.dev" || r.Host != r.URL.Host || r.URL.Path != "/api/cache/cas/blob" {
			t.Error("wrong backend or path")
		}
		if r.Header.Get("Authorization") != "Bearer test-token" || r.Header.Get("CF-IPCountry") != "" || r.Header.Get("X-Forwarded-For") != "" {
			t.Error("bad forwarded headers")
		}
		body, _ := io.ReadAll(r.Body)
		if string(body) != "artifact" {
			t.Error("lost upload")
		}
		return &http.Response{StatusCode: 201, Header: make(http.Header), Body: io.NopCloser(strings.NewReader("stored"))}, nil
	})
	r := request("acme-staging.cache.tuist.dev")
	r.Header.Set("CF-IPCountry", "US")
	r.Header.Set("X-Forwarded-For", "forged")
	r.Body = &activationBody{Reader: r.Body, ready: func() bool { return resolutions.Load() >= 2 }, t: t}
	w := httptest.NewRecorder()
	g.ServeHTTP(w, r)
	if w.Code != 201 || w.Body.String() != "stored" || calls.Load() != 1 {
		t.Fatalf("%d %s, calls=%d", w.Code, w.Body, calls.Load())
	}
}

type activationBody struct {
	io.Reader
	ready func() bool
	t     *testing.T
}

func (b *activationBody) Read(p []byte) (int, error) {
	if !b.ready() {
		b.t.Error("read upload before activation")
	}
	return b.Reader.Read(p)
}
func (b *activationBody) Close() error { return nil }

func TestRejectsWithoutProvisioning(t *testing.T) {
	g := New(Servers{"production": "https://tuist.dev"}, 1)
	g.Control.Transport = roundTripper(func(*http.Request) (*http.Response, error) { t.Fatal("must not call control plane"); return nil, nil })
	for _, tc := range []struct {
		host, path, auth string
		status           int
	}{
		{"acme.cache.tuist.dev", "/ready", "Bearer valid", 404},
		{"acme.cache.tuist.dev", "/_internal/status", "Bearer valid", 404},
		{"acme.cache.tuist.dev", "/blob", "", 401},
		{"acme.evil", "/blob", "Bearer valid", 404},
		{"acme-canary.cache.tuist.dev", "/blob", "Bearer valid", 404},
	} {
		r := request(tc.host)
		r.URL.Path = tc.path
		r.Header.Set("Authorization", tc.auth)
		w := httptest.NewRecorder()
		g.ServeHTTP(w, r)
		if w.Code != tc.status {
			t.Errorf("%+v: %d", tc, w.Code)
		}
	}
}

func TestControlPlaneRefusalsAndUnsafeTargets(t *testing.T) {
	for _, status := range []int{401, 403, 402, 404, 409, 429, 500, 302} {
		t.Run(fmt.Sprint(status), func(t *testing.T) {
			g := New(Servers{"production": "https://tuist.dev"}, 1)
			g.Control.Transport = roundTripper(func(*http.Request) (*http.Response, error) {
				return &http.Response{StatusCode: status, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(""))}, nil
			})
			w := httptest.NewRecorder()
			g.ServeHTTP(w, request("acme.cache.tuist.dev"))
			want := status
			if status == 500 || status == 302 {
				want = 503
			}
			if w.Code != want {
				t.Fatalf("%d, want %d", w.Code, want)
			}
		})
	}
	for _, target := range []string{"https://acme.cache.tuist.dev", "http://acme.kura.tuist.dev", "https://127.0.0.1", "https://acme.kura.tuist.dev.evil", "https://user@acme.kura.tuist.dev", "https://acme.kura.tuist.dev:443", "https://acme.kura.tuist.dev/path"} {
		g := New(Servers{"production": "https://tuist.dev"}, 1)
		g.Control.Transport = roundTripper(func(*http.Request) (*http.Response, error) {
			return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(fmt.Sprintf(`{"endpoint":%q}`, target)))}, nil
		})
		w := httptest.NewRecorder()
		g.ServeHTTP(w, request("acme.cache.tuist.dev"))
		if w.Code != 503 {
			t.Errorf("accepted %s", target)
		}
	}
}

func TestTimeoutAndCapacityAreRetryableGRPC(t *testing.T) {
	g := New(Servers{"production": "https://tuist.dev"}, 1)
	g.Wait = 5 * time.Millisecond
	g.Poll = time.Millisecond
	g.Control.Transport = roundTripper(func(*http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 202, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(""))}, nil
	})
	r := request("acme.cache.tuist.dev")
	r.Header.Set("Content-Type", "application/grpc")
	w := httptest.NewRecorder()
	g.ServeHTTP(w, r)
	if w.Code != 200 || w.Header().Get("Grpc-Status") != "14" || w.Header().Get("Retry-After") != "2" {
		t.Fatalf("%d %v", w.Code, w.Header())
	}
	g.slots <- struct{}{}
	w = httptest.NewRecorder()
	g.ServeHTTP(w, r)
	if w.Header().Get("Grpc-Status") != "8" {
		t.Fatal(w.Header())
	}
	<-g.slots
}

func TestCancellationStopsActivation(t *testing.T) {
	g := New(Servers{"production": "https://tuist.dev"}, 1)
	g.Control.Transport = roundTripper(func(r *http.Request) (*http.Response, error) { <-r.Context().Done(); return nil, r.Context().Err() })
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	w := httptest.NewRecorder()
	g.ServeHTTP(w, request("acme.cache.tuist.dev").WithContext(ctx))
	if len(g.slots) != 0 {
		t.Fatal("leaked admission slot")
	}
}

func TestGRPCStreamingAndTrailers(t *testing.T) {
	// A real HTTP/2 TLS upstream exercises ReverseProxy's streaming and trailer
	// handling; no gRPC decoding or buffering belongs in the activation gateway.
	payload := bytes.Repeat([]byte("frame"), 10000)
	backend := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.ProtoMajor != 2 {
			t.Error("upstream is not HTTP/2")
		}
		body, _ := io.ReadAll(r.Body)
		if !bytes.Equal(body, payload) {
			t.Error("corrupted gRPC payload")
		}
		w.Header().Set("Content-Type", "application/grpc")
		w.Header().Set("Trailer", "Grpc-Status")
		w.WriteHeader(200)
		_, _ = w.Write(payload)
		w.Header().Set("Grpc-Status", "0")
	}))
	backend.EnableHTTP2 = true
	backend.StartTLS()
	defer backend.Close()
	g := New(Servers{"production": "https://tuist.dev"}, 1)
	var controls atomic.Int32
	g.Poll = time.Millisecond
	g.Control.Transport = roundTripper(func(r *http.Request) (*http.Response, error) {
		if r.URL.Query().Get("host") != "acme.cache.tuist.dev" {
			t.Error("authority was not normalized")
		}
		if controls.Add(1) == 1 {
			return &http.Response{StatusCode: 202, Header: make(http.Header), Body: http.NoBody}, nil
		}
		return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(`{"endpoint":"https://acme-eu.kura.tuist.dev"}`))}, nil
	})
	g.Transport = roundTripper(func(r *http.Request) (*http.Response, error) {
		r.URL.Host = strings.TrimPrefix(backend.URL, "https://")
		return backend.Client().Transport.RoundTrip(r)
	})
	gateway := httptest.NewUnstartedServer(g)
	gateway.Config.Protocols = new(http.Protocols)
	gateway.Config.Protocols.SetUnencryptedHTTP2(true)
	gateway.Start()
	defer gateway.Close()
	protocols := new(http.Protocols)
	protocols.SetUnencryptedHTTP2(true)
	client := &http.Client{Transport: &http.Transport{Protocols: protocols}, Timeout: time.Second}
	r, _ := http.NewRequest("POST", gateway.URL+"/google.bytestream.ByteStream/Write", bytes.NewReader(payload))
	r.Host = "acme.cache.tuist.dev:443"
	r.Header.Set("Authorization", "Bearer test-token")
	r.Header.Set("Content-Type", "application/grpc")
	resp, err := client.Do(r)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	if err != nil || !bytes.Equal(body, payload) || resp.Trailer.Get("Grpc-Status") != "0" {
		t.Fatalf("body=%d trailers=%v err=%v", len(body), resp.Trailer, err)
	}
}

func TestEveryRequestRevalidatesRoutingAndForwardsCredential(t *testing.T) {
	g := New(Servers{"production": "https://tuist.dev"}, 1)
	var controls atomic.Int32
	g.Control.Transport = roundTripper(func(*http.Request) (*http.Response, error) {
		controls.Add(1)
		return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(`{"endpoint":"https://acme-eu.kura.tuist.dev"}`))}, nil
	})
	g.Transport = roundTripper(func(r *http.Request) (*http.Response, error) {
		status := 200
		if r.Header.Get("Authorization") != "Bearer test-token" {
			status = 403
		}
		return &http.Response{StatusCode: status, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(""))}, nil
	})
	for _, token := range []string{"test-token", "another-credential"} {
		r := request("acme.cache.tuist.dev")
		r.Header.Set("Authorization", "Bearer "+token)
		w := httptest.NewRecorder()
		g.ServeHTTP(w, r)
		want := 200
		if token != "test-token" {
			want = 403
		}
		if w.Code != want {
			t.Fatalf("credential %s: %d", token, w.Code)
		}
	}
	if controls.Load() != 2 {
		t.Fatalf("routing was not revalidated: %d", controls.Load())
	}
}

func TestProxyFailureDoesNotReplayUpload(t *testing.T) {
	g := New(Servers{"production": "https://tuist.dev"}, 1)
	g.Control.Transport = roundTripper(func(*http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(`{"endpoint":"https://acme-eu.kura.tuist.dev"}`))}, nil
	})
	var calls int
	g.Transport = roundTripper(func(r *http.Request) (*http.Response, error) {
		calls++
		_, _ = io.Copy(io.Discard, r.Body)
		return nil, io.ErrUnexpectedEOF
	})
	w := httptest.NewRecorder()
	g.ServeHTTP(w, request("acme.cache.tuist.dev"))
	if w.Code != 503 || calls != 1 || w.Header().Get("X-Tuist-Cache-Activation") != "" {
		t.Fatalf("%d attempts, status %d", calls, w.Code)
	}
}

func TestActivationTimeoutThenClientRetry(t *testing.T) {
	for _, grpc := range []bool{false, true} {
		t.Run(fmt.Sprintf("grpc=%v", grpc), func(t *testing.T) {
			g := New(Servers{"production": "https://tuist.dev"}, 1)
			g.Wait = 5 * time.Millisecond
			g.Poll = time.Millisecond
			var ready atomic.Bool
			g.Control.Transport = roundTripper(func(*http.Request) (*http.Response, error) {
				status, body := 202, ""
				if ready.Load() {
					status, body = 200, `{"endpoint":"https://acme-eu.kura.tuist.dev"}`
				}
				return &http.Response{StatusCode: status, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(body))}, nil
			})
			var uploads int
			g.Transport = roundTripper(func(r *http.Request) (*http.Response, error) {
				uploads++
				body, _ := io.ReadAll(r.Body)
				if string(body) != "artifact" {
					t.Fatal("retry corrupted upload")
				}
				return &http.Response{StatusCode: 200, Header: http.Header{"X-Tuist-Cache-Activation": {"pending"}}, Body: io.NopCloser(strings.NewReader("stored"))}, nil
			})
			makeRequest := func() *http.Request {
				r := request("acme.cache.tuist.dev")
				if grpc {
					r.Header.Set("Content-Type", "application/grpc")
				}
				return r
			}
			first := httptest.NewRecorder()
			g.ServeHTTP(first, makeRequest())
			if first.Header().Get("X-Tuist-Cache-Activation") != "pending" || first.Header().Get("Retry-After") != "2" || uploads != 0 {
				t.Fatalf("unsafe retry response: %v uploads=%d", first.Header(), uploads)
			}
			if grpc && first.Header().Get("Grpc-Status") != "14" || !grpc && first.Code != 503 {
				t.Fatal("not retryable")
			}
			ready.Store(true)
			second := httptest.NewRecorder()
			g.ServeHTTP(second, makeRequest())
			if second.Code != 200 || uploads != 1 || second.Body.String() != "stored" || second.Header().Get("X-Tuist-Cache-Activation") != "" {
				t.Fatalf("retry failed: %d %s %v uploads=%d", second.Code, second.Body, second.Header(), uploads)
			}
		})
	}
}

func TestProxyStreamsDoNotHoldActivationSlots(t *testing.T) {
	g := New(Servers{"production": "https://tuist.dev"}, 1)
	g.Wait = 5 * time.Millisecond
	g.Poll = time.Millisecond
	entered := make(chan struct{})
	release := make(chan struct{})
	done := make(chan struct{})
	g.Control.Transport = roundTripper(func(r *http.Request) (*http.Response, error) {
		if r.URL.Query().Get("host") == "cold.cache.tuist.dev" {
			return &http.Response{StatusCode: 202, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(""))}, nil
		}
		return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(`{"endpoint":"https://acme-eu.kura.tuist.dev"}`))}, nil
	})
	g.Transport = roundTripper(func(*http.Request) (*http.Response, error) {
		close(entered)
		<-release
		return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(""))}, nil
	})
	go func() { defer close(done); g.ServeHTTP(httptest.NewRecorder(), request("acme.cache.tuist.dev")) }()
	<-entered
	defer func() { close(release); <-done }()
	cold := httptest.NewRecorder()
	g.ServeHTTP(cold, request("cold.cache.tuist.dev"))
	if cold.Code != 503 {
		t.Fatalf("cold activation was starved: %d", cold.Code)
	}
	warm := httptest.NewRecorder()
	g.ServeHTTP(warm, request("acme.cache.tuist.dev"))
	if warm.Code != 429 || warm.Header().Get("X-Tuist-Cache-Activation") != "pending" {
		t.Fatalf("streams were not bounded: %d", warm.Code)
	}
}

func TestCredentialAndConfigurationFailuresAreNotRetryableGRPC(t *testing.T) {
	for status, code := range map[int]string{401: "16", 402: "7", 403: "7", 409: "9"} {
		r := request("acme.cache.tuist.dev")
		r.Header.Set("Content-Type", "application/grpc")
		w := httptest.NewRecorder()
		unforwardedFailure(w, r, status)
		if w.Header().Get("Grpc-Status") != code || w.Header().Get("X-Tuist-Cache-Activation") != "" || w.Header().Get("Retry-After") != "" {
			t.Fatalf("status %d: %v", status, w.Header())
		}
		wantReason := ""
		if status == http.StatusPaymentRequired {
			wantReason = "payment_required"
		}
		if w.Header().Get("Tuist-Refusal-Reason") != wantReason {
			t.Fatalf("status %d: wrong billing classification: %v", status, w.Header())
		}
		if status == 409 && !strings.Contains(w.Header().Get("Grpc-Message"), "TUIST_CACHE_ENDPOINT") {
			t.Fatal("missing configuration guidance")
		}
	}
}

func TestBillingRefusalOverHTTP2(t *testing.T) {
	control := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Tuist-Cache-Activation-Billing") != "1" {
			t.Error("gateway must advertise billing response support")
			w.WriteHeader(http.StatusForbidden)
			return
		}
		w.WriteHeader(http.StatusPaymentRequired)
	}))
	defer control.Close()
	g := New(Servers{"production": control.URL}, 1)
	g.Transport = roundTripper(func(*http.Request) (*http.Response, error) {
		t.Error("billing refusal must not forward an artifact request")
		return nil, io.ErrUnexpectedEOF
	})
	gateway := httptest.NewUnstartedServer(g)
	gateway.EnableHTTP2 = true
	gateway.StartTLS()
	defer gateway.Close()

	for _, grpc := range []bool{false, true} {
		r, err := http.NewRequest(http.MethodPost, gateway.URL+"/api/cache/cas/blob", strings.NewReader("artifact"))
		if err != nil {
			t.Fatal(err)
		}
		r.Host = "acme.cache.tuist.dev"
		r.Header.Set("Authorization", "Bearer test-token")
		if grpc {
			r.URL.Path = "/build.bazel.remote.execution.v2.Capabilities/GetCapabilities"
			r.Header.Set("Content-Type", "application/grpc+proto")
		}
		response, err := gateway.Client().Do(r)
		if err != nil {
			t.Fatal(err)
		}
		body, err := io.ReadAll(response.Body)
		response.Body.Close()
		if err != nil {
			t.Fatal(err)
		}
		if response.ProtoMajor != 2 || response.Header.Get("Cache-Control") != "no-store" || response.Header.Get("Retry-After") != "" || response.Header.Get("X-Tuist-Cache-Activation") != "" {
			t.Fatalf("unsafe billing refusal: %s %v", response.Proto, response.Header)
		}
		if grpc {
			if response.StatusCode != 200 || response.Header.Get("Grpc-Status") != "7" || response.Header.Get("Tuist-Refusal-Reason") != "payment_required" || response.Header.Get("Grpc-Message") == "" || len(body) != 0 {
				t.Fatalf("incompatible gRPC refusal: %d %v body=%q", response.StatusCode, response.Header, body)
			}
		} else {
			var refusal struct {
				Message string `json:"message"`
			}
			if response.StatusCode != http.StatusPaymentRequired || response.Header.Get("Content-Type") != "application/json" || json.Unmarshal(body, &refusal) != nil || !strings.Contains(refusal.Message, "billing") {
				t.Fatalf("incompatible HTTP refusal: %d %v body=%q", response.StatusCode, response.Header, body)
			}
		}
	}
}

func TestAuthorityNormalizationReachesControlPlane(t *testing.T) {
	for _, tc := range []struct{ authority, host, env string }{
		{"acme.cache.tuist.dev:443", "acme.cache.tuist.dev", "production"},
		{"Acme.cache.tuist.dev.:443", "acme.cache.tuist.dev", "production"},
		{"ACME-staging.cache.tuist.dev.", "acme-staging.cache.tuist.dev", "staging"},
		{"acme-canary.cache.tuist.dev:443", "acme-canary.cache.tuist.dev", "canary"},
	} {
		t.Run(tc.authority, func(t *testing.T) {
			var calls atomic.Int32
			control := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				calls.Add(1)
				if got := r.URL.Query().Get("host"); got != tc.host {
					t.Errorf("host = %q, want %q", got, tc.host)
				}
				fmt.Fprint(w, `{"endpoint":"https://acme-eu.kura.tuist.dev"}`)
			}))
			defer control.Close()
			g := New(Servers{tc.env: control.URL}, 1)
			g.Transport = roundTripper(func(r *http.Request) (*http.Response, error) {
				if r.Host != "acme-eu.kura.tuist.dev" || r.Header.Get("Authorization") != "Bearer test-token" {
					t.Error("lost regional host or credentials")
				}
				return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"application/grpc"}}, Body: io.NopCloser(strings.NewReader("")), Trailer: http.Header{"Grpc-Status": {"0"}}}, nil
			})
			r := request(tc.authority)
			r.URL.Path = "/build.bazel.remote.execution.v2.Capabilities/GetCapabilities"
			r.Header.Set("Content-Type", "application/grpc")
			w := httptest.NewRecorder()
			g.ServeHTTP(w, r)
			if calls.Load() != 1 || w.Code != 200 || w.Result().Trailer.Get("Grpc-Status") != "0" {
				t.Fatalf("calls=%d status=%d trailers=%v", calls.Load(), w.Code, w.Result().Trailer)
			}
		})
	}
}

func TestMalformedAuthoritiesNeverReachControlPlane(t *testing.T) {
	g := New(Servers{"production": "https://tuist.dev"}, 1)
	g.Control.Transport = roundTripper(func(*http.Request) (*http.Response, error) { t.Fatal("must not call control plane"); return nil, nil })
	for _, authority := range []string{"acme.cache.tuist.dev:444", "acme.cache.tuist.dev:", "acme.cache.tuist.dev:443:443", "acme.cache.tuist.dev..:443", "acme.cache.tuist.dev.evil:443", "[::1]:443", "acme.cache.tuist.dev:invalid"} {
		r := request("acme.cache.tuist.dev")
		r.Host = authority
		w := httptest.NewRecorder()
		g.ServeHTTP(w, r)
		if w.Code != http.StatusNotFound {
			t.Errorf("%q: status %d", authority, w.Code)
		}
	}
}

func TestRefusedCredentialIsAnsweredWithoutTheControlPlane(t *testing.T) {
	for _, status := range []int{401, 403} {
		t.Run(fmt.Sprint(status), func(t *testing.T) {
			g := New(Servers{"production": "https://tuist.dev"}, 1)
			now := time.Unix(0, 0)
			g.Refusals.now = func() time.Time { return now }
			var controls atomic.Int32
			g.Control.Transport = roundTripper(func(r *http.Request) (*http.Response, error) {
				controls.Add(1)
				code := status
				if r.Header.Get("Authorization") != "Bearer test-token" || r.URL.Query().Get("host") != "acme.cache.tuist.dev" {
					code = 202
				}
				return &http.Response{StatusCode: code, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(""))}, nil
			})
			serve := func(host, token string) int {
				r := request(host)
				r.Header.Set("Authorization", "Bearer "+token)
				w := httptest.NewRecorder()
				g.ServeHTTP(w, r)
				return w.Code
			}
			for range 3 {
				if code := serve("acme.cache.tuist.dev", "test-token"); code != status {
					t.Fatalf("%d, want %d", code, status)
				}
			}
			if controls.Load() != 1 {
				t.Fatalf("refusal was not remembered: %d control calls", controls.Load())
			}
			g.Wait = time.Millisecond
			serve("acme.cache.tuist.dev", "rotated-token")
			serve("other.cache.tuist.dev", "test-token")
			if controls.Load() < 3 {
				t.Fatalf("refusal leaked to another credential or host: %d control calls", controls.Load())
			}
			before := controls.Load()
			now = now.Add(time.Minute)
			if code := serve("acme.cache.tuist.dev", "test-token"); code != status || controls.Load() != before+1 {
				t.Fatalf("expired refusal was not revalidated: %d, %d control calls", code, controls.Load()-before)
			}
		})
	}
}

func TestOnlyCredentialRefusalsAreRemembered(t *testing.T) {
	for _, status := range []int{402, 404, 409, 429, 500} {
		g := New(Servers{"production": "https://tuist.dev"}, 1)
		var controls atomic.Int32
		g.Control.Transport = roundTripper(func(*http.Request) (*http.Response, error) {
			controls.Add(1)
			return &http.Response{StatusCode: status, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(""))}, nil
		})
		for range 2 {
			g.ServeHTTP(httptest.NewRecorder(), request("acme.cache.tuist.dev"))
		}
		if controls.Load() != 2 {
			t.Errorf("%d was remembered", status)
		}
	}
}

func TestOnlyCacheWritesAreMarkedForTheControlPlane(t *testing.T) {
	for _, tc := range []struct {
		method, path string
		grpc, write  bool
	}{
		{http.MethodGet, "/api/cache/cas/blob", false, false},
		{http.MethodHead, "/api/cache/module/hash", false, false},
		{http.MethodDelete, "/api/cache/clean", false, false},
		{http.MethodPut, "/api/cache/keyvalue", false, true},
		{http.MethodPost, "/api/cache/module/part", false, true},
		{http.MethodPost, "/google.bytestream.ByteStream/Read", true, false},
		{http.MethodPost, "/build.bazel.remote.execution.v2.ActionCache/GetActionResult", true, false},
		{http.MethodPost, "/build.bazel.remote.execution.v2.ContentAddressableStorage/FindMissingBlobs", true, false},
		{http.MethodPost, "/google.bytestream.ByteStream/Write", true, true},
		{http.MethodPost, "/build.bazel.remote.execution.v2.ActionCache/UpdateActionResult", true, true},
		{http.MethodPost, "/build.bazel.remote.execution.v2.ContentAddressableStorage/BatchUpdateBlobs", true, true},
	} {
		g := New(Servers{"production": "https://tuist.dev"}, 1)
		var marked []string
		g.Control.Transport = roundTripper(func(r *http.Request) (*http.Response, error) {
			marked = append(marked, r.Header.Get("X-Tuist-Cache-Activation-Write"))
			return &http.Response{StatusCode: 404, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(""))}, nil
		})
		r := request("acme.cache.tuist.dev")
		r.Method, r.URL.Path = tc.method, tc.path
		if tc.grpc {
			r.Header.Set("Content-Type", "application/grpc")
		}
		w := httptest.NewRecorder()
		g.ServeHTTP(w, r)
		want := ""
		if tc.write {
			want = "1"
		}
		if len(marked) != 1 || marked[0] != want {
			t.Errorf("%s %s: write markers %q", tc.method, tc.path, marked)
		}
		if tc.grpc && w.Header().Get("Grpc-Status") != "5" || !tc.grpc && w.Code != 404 {
			t.Errorf("%s %s: %d grpc-status=%q", tc.method, tc.path, w.Code, w.Header().Get("Grpc-Status"))
		}
	}
}

func TestRefusalTableIsBounded(t *testing.T) {
	c := NewRefusals(time.Minute, 2)
	now := time.Unix(0, 0)
	c.now = func() time.Time { return now }
	c.Record("s", "a", "1", 403)
	c.Record("s", "b", "1", 403)
	c.Record("s", "c", "1", 403)
	if _, ok := c.Lookup("s", "c", "1"); ok || len(c.entries) != 2 {
		t.Fatalf("a full table of live refusals grew: %d", len(c.entries))
	}
	now = now.Add(time.Minute)
	c.Record("s", "c", "1", 401)
	if status, ok := c.Lookup("s", "c", "1"); !ok || status != 401 || len(c.entries) != 1 {
		t.Fatalf("expired refusals were not reclaimed: %d %v %d", status, ok, len(c.entries))
	}
}
