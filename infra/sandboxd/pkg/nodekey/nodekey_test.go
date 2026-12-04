package nodekey

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/hkdf"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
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
	calls   atomic.Int32
	tokens  sync.Map // bearer -> audience it was minted for
	minted  atomic.Int32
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
	}
	_ = json.NewDecoder(r.Body).Decode(&body)
	clientRaw, _ := base64.StdEncoding.DecodeString(body.PublicKey)
	if aud, _ := s.tokens.Load(r.Header.Get("Authorization")[len("Bearer "):]); aud != Audience(clientRaw) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	client, _ := ecdh.X25519().NewPublicKey(clientRaw)
	eph, _ := ecdh.X25519().GenerateKey(rand.Reader)
	es, _ := eph.ECDH(client)
	ss, _ := s.static.ECDH(client)
	salt := append(append(append([]byte{}, eph.PublicKey().Bytes()...), clientRaw...), s.static.PublicKey().Bytes()...)
	sealing, _ := hkdf.Key(sha256.New, append(es, ss...), salt, "kura-volume-key-transport/v2", 32)
	block, _ := aes.NewCipher(sealing)
	gcm, _ := cipher.NewGCM(block)
	nonce := make([]byte, 12)
	_, _ = rand.Read(nonce)
	aad := []byte("sandbox-node/" + s.node + "\x00" + strconv.Itoa(s.version))
	_ = json.NewEncoder(w).Encode(map[string]any{
		"key_version":          s.version,
		"ephemeral_public_key": base64.StdEncoding.EncodeToString(eph.PublicKey().Bytes()),
		"nonce":                base64.StdEncoding.EncodeToString(nonce),
		"ciphertext":           base64.StdEncoding.EncodeToString(gcm.Seal(nil, nonce, s.key, aad)),
	})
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
	return s, &Client{Endpoint: ts.URL, ServerPublic: static.PublicKey(), Tokens: fakeTokens{s}, Node: node, HTTP: ts.Client()}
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

func TestFetchStopsOnRefusalAndRetriesServerErrors(t *testing.T) {
	s, c := setup(t, "node-a")
	s.status.Store(http.StatusUnauthorized)
	var permanent Permanent
	if _, _, err := c.Fetch(context.Background()); !errors.As(err, &permanent) || s.calls.Load() != 1 {
		t.Fatalf("401: err %v after %d calls, want one permanent failure", err, s.calls.Load())
	}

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
