package cloudflare

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

// The certificates token is read from its file on every call: it can be
// mounted after the operator starts or rotated, and a missing file fails
// the call rather than reaching Cloudflare with another token.
func TestTokenFileClientReadsTokenOnEveryCall(t *testing.T) {
	var auth []string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		auth = append(auth, r.Header.Get("Authorization"))
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"success":true,"errors":[],"result":[],"result_info":{"total_count":0}}`))
	}))
	defer server.Close()

	path := filepath.Join(t.TempDir(), "token")
	c := NewTokenFileClient(path, server.URL)

	if _, err := c.ListCustomCertificates(context.Background(), "zone"); err == nil {
		t.Fatal("expected an error while the token file is missing")
	}
	if len(auth) != 0 {
		t.Fatalf("reached Cloudflare without a token: %v", auth)
	}

	for _, token := range []string{"first", "rotated"} {
		if err := os.WriteFile(path, []byte(token+"\n"), 0o600); err != nil {
			t.Fatal(err)
		}
		if _, err := c.ListCustomCertificates(context.Background(), "zone"); err != nil {
			t.Fatalf("list with token %q: %v", token, err)
		}
	}
	if want := []string{"Bearer first", "Bearer rotated"}; len(auth) != 2 || auth[0] != want[0] || auth[1] != want[1] {
		t.Fatalf("Authorization headers = %v, want %v", auth, want)
	}

	if err := os.WriteFile(path, []byte("  \n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := c.ListCustomCertificates(context.Background(), "zone"); err == nil {
		t.Fatal("expected an error for an empty token file")
	}
}
