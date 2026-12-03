package nodekey

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/hkdf"
	"crypto/mlkem"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"slices"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// server seals key for node the way TuistWeb.Internal.SandboxNodeKeysController
// documents, written independently of the client code.
type server struct {
	static  *ecdh.PrivateKey
	key     []byte
	node    string
	version int
	status  atomic.Int32 // non-zero: answer with this status
	// old answers as a server that predates v3: it ignores the ML-KEM key,
	// checks the audience of the X25519 key alone, and seals with v2. A
	// current server seals with v3 exactly when the request has an ML-KEM key.
	old atomic.Bool
	// skipAudience accepts any token, as if a terminator had dropped the
	// ML-KEM key and the token check still passed.
	skipAudience atomic.Bool
	calls        atomic.Int32
	tokens       sync.Map // bearer -> audience it was minted for
	minted       atomic.Int32
	mu           sync.Mutex
	hybrid       []bool // whether each request carried an ML-KEM key
}

func (s *server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	s.calls.Add(1)
	if code := s.status.Load(); code != 0 {
		w.WriteHeader(int(code))
		_, _ = w.Write([]byte(`{"error":"x"}`))
		return
	}
	if r.URL.Path != Path {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	var body struct {
		PublicKey       string `json:"public_key"`
		ServerPublicKey string `json:"server_public_key"`
		MLKEMPublicKey  string `json:"mlkem_public_key"`
	}
	_ = json.NewDecoder(r.Body).Decode(&body)
	clientRaw, _ := base64.StdEncoding.DecodeString(body.PublicKey)
	mlkemRaw, _ := base64.StdEncoding.DecodeString(body.MLKEMPublicKey)
	s.mu.Lock()
	s.hybrid = append(s.hybrid, body.MLKEMPublicKey != "")
	s.mu.Unlock()
	classical := s.old.Load() || body.MLKEMPublicKey == ""
	var audience string
	if classical {
		sum := sha256.Sum256(clientRaw)
		audience = AudiencePrefix + hex.EncodeToString(sum[:])
	} else {
		h := sha256.New()
		h.Write(clientRaw)
		h.Write(mlkemRaw)
		audience = AudiencePrefix + hex.EncodeToString(h.Sum(nil))
	}
	if aud, _ := s.tokens.Load(r.Header.Get("Authorization")[len("Bearer "):]); aud != audience && !s.skipAudience.Load() {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	client, _ := ecdh.X25519().NewPublicKey(clientRaw)
	eph, _ := ecdh.X25519().GenerateKey(rand.Reader)
	es, _ := eph.ECDH(client)
	ss, _ := s.static.ECDH(client)
	salt := append(append(append([]byte{}, eph.PublicKey().Bytes()...), clientRaw...), s.static.PublicKey().Bytes()...)
	ikm, info := append(es, ss...), "kura-volume-key-transport/v2"
	var mlkemCiphertext []byte
	if !classical {
		ek, err := mlkem.NewEncapsulationKey768(mlkemRaw)
		if err != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		var shared []byte
		shared, mlkemCiphertext = ek.Encapsulate()
		ikm = append(shared, ikm...)
		salt = append(append(salt, mlkemRaw...), mlkemCiphertext...)
		info = "kura-volume-key-transport/v3"
	}
	sealing, _ := hkdf.Key(sha256.New, ikm, salt, info, 32)
	block, _ := aes.NewCipher(sealing)
	gcm, _ := cipher.NewGCM(block)
	nonce := make([]byte, 12)
	_, _ = rand.Read(nonce)
	aad := []byte("sandbox-node/" + s.node + "\x00" + strconv.Itoa(s.version))
	response := map[string]any{
		"key_version":          s.version,
		"ephemeral_public_key": base64.StdEncoding.EncodeToString(eph.PublicKey().Bytes()),
		"nonce":                base64.StdEncoding.EncodeToString(nonce),
		"ciphertext":           base64.StdEncoding.EncodeToString(gcm.Seal(nil, nonce, s.key, aad)),
	}
	if !classical {
		response["mlkem_ciphertext"] = base64.StdEncoding.EncodeToString(mlkemCiphertext)
	}
	_ = json.NewEncoder(w).Encode(response)
}

// fakeTokens mints a distinct bearer per audience and records it.
type fakeTokens struct{ s *server }

func (f fakeTokens) Token(_ context.Context, audience string) (string, error) {
	token := "t" + strconv.Itoa(int(f.s.minted.Add(1)))
	f.s.tokens.Store(token, audience)
	return token, nil
}

func setup(t *testing.T, node string) (*server, *Client) {
	t.Helper()
	static, _ := ecdh.X25519().GenerateKey(rand.Reader)
	key := make([]byte, 32)
	_, _ = rand.Read(key)
	s := &server{static: static, key: key, node: "node-a", version: 3}
	ts := httptest.NewServer(s)
	t.Cleanup(ts.Close)
	return s, &Client{Endpoint: ts.URL, ServerPublic: static.PublicKey(), Tokens: fakeTokens{s}, Node: node, HTTP: ts.Client(), Transport: TransportV3}
}

func TestFetchOpensTheNodesKey(t *testing.T) {
	s, c := setup(t, "node-a")
	key, version, err := c.Fetch(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(key, s.key) || version != 3 {
		t.Fatalf("got key %x version %d, want %x version 3", key, version, s.key)
	}
}

func TestFetchRefusesAKeySealedForAnotherNode(t *testing.T) {
	_, c := setup(t, "node-b")
	_, _, err := c.Fetch(context.Background())
	var permanent Permanent
	if !errors.As(err, &permanent) {
		t.Fatalf("want a permanent error, got %v", err)
	}
}

func TestFetchRefusesAResponseNotFromThePinnedKey(t *testing.T) {
	_, c := setup(t, "node-a")
	other, _ := ecdh.X25519().GenerateKey(rand.Reader)
	c.ServerPublic = other.PublicKey()
	// The server answers for its own static key; the request names another,
	// which a real server refuses and this one ignores, so opening must fail.
	if _, _, err := c.Fetch(context.Background()); err == nil {
		t.Fatal("opened a response not sealed with the pinned key")
	}
}

// The server (Tuist.Kura.VolumeKeysTest) and the CSI driver's volumekeys pin
// the same vector; the expected key was computed with Python's hmac.
func TestSealingKeyMatchesTheSharedVector(t *testing.T) {
	fill := func(b byte, n int) []byte { return bytes.Repeat([]byte{b}, n) }
	got, err := SealingKey(Secrets{
		MLKEMShared: fill(1, 32), EphemeralShared: fill(2, 32), StaticShared: fill(3, 32),
		ServerEphemeral: fill(4, 32), ClientPublic: fill(5, 32), ServerStatic: fill(6, 32),
		MLKEMPublic: fill(7, mlkem.EncapsulationKeySize768), MLKEMCiphertext: fill(8, mlkem.CiphertextSize768),
	})
	if err != nil {
		t.Fatal(err)
	}
	if want := "0b0609895a55bfea7455172b8e4757449c757273eba04a28024053978988b847"; hex.EncodeToString(got) != want {
		t.Fatalf("sealing key = %x, want %s", got, want)
	}
	if got, want := Audience(fill(5, 32), fill(7, mlkem.EncapsulationKeySize768)), AudiencePrefix+"65042b84b3b9f27bc4ac7a4d386f1becffbadbb9d3d5e293859f60ba1f399b89"; got != want {
		t.Fatalf("audience = %s, want %s", got, want)
	}
}

func TestFetchTransports(t *testing.T) {
	tests := []struct {
		name      string
		transport Transport // "" is the default
		old       bool
		wantErr   bool
		// Whether each request the server saw carried an ML-KEM key.
		wantRequests []bool
	}{
		{name: "the default is v2, against a v3 server", wantRequests: []bool{false}},
		{name: "the default is v2, against a server before v3", old: true, wantRequests: []bool{false}},
		{name: "v3-fallback uses v3 on a v3 server", transport: TransportV3Fallback, wantRequests: []bool{true}},
		// What keeps nodes up when the server rolls back past v3.
		{name: "v3-fallback repeats over v2 on a server before v3", transport: TransportV3Fallback, old: true, wantRequests: []bool{true, false}},
		{name: "v3 uses v3 on a v3 server", transport: TransportV3, wantRequests: []bool{true}},
		{name: "v3 never falls back", transport: TransportV3, old: true, wantErr: true, wantRequests: []bool{true}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			s, c := setup(t, "node-a")
			c.Transport = tt.transport
			s.old.Store(tt.old)
			var warned []string
			c.Warn = func(msg string, _ ...any) { warned = append(warned, msg) }
			key, _, err := c.Fetch(context.Background())
			if tt.wantErr {
				var permanent Permanent
				if !errors.As(err, &permanent) {
					t.Fatalf("want a permanent error, got %v", err)
				}
			} else if err != nil || !bytes.Equal(key, s.key) {
				t.Fatalf("err %v, key %x, want %x", err, key, s.key)
			}
			if !slices.Equal(s.hybrid, tt.wantRequests) {
				t.Fatalf("requests with an ML-KEM key = %v, want %v", s.hybrid, tt.wantRequests)
			}
			if fellBack := len(tt.wantRequests) == 2; fellBack != (len(warned) == 1) {
				t.Fatalf("warnings = %v", warned)
			}
		})
	}
}

// A response sealed with the classical v2 transport (no ML-KEM ciphertext)
// to a v3 request is refused even when it would open: that is what a
// downgrade looks like. Only a 401 makes v3-fallback use v2.
func TestFetchRefusesAClassicalAnswerToV3(t *testing.T) {
	for _, transport := range []Transport{TransportV3, TransportV3Fallback} {
		s, c := setup(t, "node-a")
		c.Transport = transport
		s.old.Store(true)
		s.skipAudience.Store(true)
		_, _, err := c.Fetch(context.Background())
		var permanent Permanent
		if !errors.As(err, &permanent) || s.calls.Load() != 1 {
			t.Fatalf("%s: want one permanent failure, got %v after %d calls", transport, err, s.calls.Load())
		}
	}
}

func TestParseTransport(t *testing.T) {
	// Buckets computed independently with Python's hashlib: node-a 44,
	// node-b 34. volumekeys pins more of the same function.
	tests := []struct {
		mode, percent, node string
		want                Transport
		wantErr             bool
	}{
		{mode: "", node: "node-a", want: TransportV2},
		{mode: "v3", node: "node-a", want: TransportV3},
		{mode: "v3-fallback", percent: "45", node: "node-a", want: TransportV3Fallback},
		{mode: "v3-fallback", percent: "44", node: "node-a", want: TransportV2},
		{mode: "v3-fallback", percent: "35", node: "node-b", want: TransportV3Fallback},
		{mode: "v3-fallback", percent: "0", node: "node-b", want: TransportV2},
		{mode: "hybrid", wantErr: true},
		{mode: "v3", percent: "200", wantErr: true},
	}
	for _, tt := range tests {
		got, err := ParseTransport(tt.mode, tt.percent, tt.node)
		if (err != nil) != tt.wantErr || got != tt.want {
			t.Errorf("ParseTransport(%q, %q, %q) = %q, %v; want %q, error %v", tt.mode, tt.percent, tt.node, got, err, tt.want, tt.wantErr)
		}
	}
}

func TestFetchStopsOnRefusalAndRetriesServerErrors(t *testing.T) {
	s, c := setup(t, "node-a")
	var permanent Permanent
	for _, code := range []int32{http.StatusUnauthorized, http.StatusForbidden} {
		s.status.Store(code)
		s.calls.Store(0)
		if _, _, err := c.Fetch(context.Background()); !errors.As(err, &permanent) || s.calls.Load() != 1 {
			t.Fatalf("%d: err %v after %d calls, want one permanent failure", code, err, s.calls.Load())
		}
	}

	// v3-fallback repeats over v2 on a 401 alone; any other refusal fails as
	// it is, so it gives an attacker no further way to force v2.
	c.Transport = TransportV3Fallback
	for _, code := range []int32{http.StatusBadRequest, http.StatusForbidden, http.StatusNotFound} {
		s.status.Store(code)
		s.calls.Store(0)
		if _, _, err := c.Fetch(context.Background()); !errors.As(err, &permanent) || s.calls.Load() != 1 {
			t.Fatalf("v3-fallback, %d: err %v after %d calls, want one permanent failure", code, err, s.calls.Load())
		}
	}
	c.Transport = TransportV3

	s.status.Store(http.StatusServiceUnavailable)
	s.calls.Store(0)
	go func() {
		time.Sleep(1500 * time.Millisecond)
		s.status.Store(0)
	}()
	key, _, err := c.Fetch(context.Background())
	if err != nil || !bytes.Equal(key, s.key) || s.calls.Load() < 2 {
		t.Fatalf("503 then 200: err %v after %d calls", err, s.calls.Load())
	}

	s.status.Store(http.StatusServiceUnavailable)
	ctx, cancel := context.WithTimeout(context.Background(), 200*time.Millisecond)
	defer cancel()
	if _, _, err := c.Fetch(ctx); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("want the deadline, got %v", err)
	}
}

func TestNodeLabelReadsTheNodesLabelWithTheAPIToken(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer api-token" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		switch r.URL.Path {
		case "/api/v1/nodes/node-a":
			_, _ = w.Write([]byte(`{"metadata":{"name":"node-a","labels":{"tuist.dev/encrypt":"true","other":"x"}}}`))
		case "/api/v1/nodes/node-b":
			_, _ = w.Write([]byte(`{"metadata":{"name":"node-b","labels":{"other":"true"}}}`))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	t.Cleanup(ts.Close)
	tokenPath := t.TempDir() + "/token"
	if err := os.WriteFile(tokenPath, []byte("api-token\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	s := &PodTokens{APIServer: ts.URL, HTTP: ts.Client(), TokenPath: tokenPath}
	for node, want := range map[string]string{"node-a": "true", "node-b": ""} {
		got, err := s.NodeLabel(context.Background(), node, "tuist.dev/encrypt")
		if err != nil || got != want {
			t.Errorf("%s: got %q, %v; want %q", node, got, err, want)
		}
	}
	if _, err := s.NodeLabel(context.Background(), "node-c", "tuist.dev/encrypt"); err == nil {
		t.Error("a missing node must be an error, not an unlabeled node")
	}
}
