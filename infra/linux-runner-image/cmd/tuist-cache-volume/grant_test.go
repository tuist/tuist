package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func grantHost(t *testing.T, status int, body string) string {
	t.Helper()
	host := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var input map[string]string
		_ = json.NewDecoder(r.Body).Decode(&input)
		if r.URL.Path != "/grant" || input["pod_name"] != "pod" || input["pod_uid"] != "uid" {
			t.Errorf("asked %s with %v", r.URL.Path, input)
		}
		w.WriteHeader(status)
		w.Write([]byte(body))
	}))
	t.Cleanup(host.Close)
	return host.URL
}

func TestGrantAnswers(t *testing.T) {
	for _, tc := range []struct {
		name, body string
		status     int
		grant      string
		fails      bool
	}{
		{name: "the job's grant", status: 200, body: `{"cache_signing_grant":"a.b-c_d.e"}`, grant: "a.b-c_d.e"},
		{name: "none for an untrusted job", status: 200, body: `{}`},
		// An agent without the endpoint, or one that could not ask the server.
		{name: "an agent without the endpoint", status: 404, body: "404 page not found", fails: true},
		{name: "an agent that could not ask", status: 503, body: "unavailable", fails: true},
		// Whatever reaches GITHUB_ENV is one line of a JWS.
		{name: "a malformed grant", status: 200, body: `{"cache_signing_grant":"a\nTUIST_X=1"}`, fails: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			grant, err := requestGrant(grantHost(t, tc.status, tc.body), "pod", "uid")
			if (err != nil) != tc.fails || grant != tc.grant {
				t.Fatalf("got %q, %v", grant, err)
			}
		})
	}
}
