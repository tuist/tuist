package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
)

func askGrant(t *testing.T, a *agent, ip string) *httptest.ResponseRecorder {
	t.Helper()
	data, _ := json.Marshal(map[string]any{"pod_name": "runner", "pod_uid": "uid"})
	req := httptest.NewRequest("POST", "/grant", bytes.NewReader(data))
	req.RemoteAddr = ip + ":1234"
	w := httptest.NewRecorder()
	a.serve(w, req)
	return w
}

// grantAgent answers /grant with statuses in order, repeating the last one.
func grantAgent(t *testing.T, statuses ...int) (*agent, *atomic.Int32) {
	t.Helper()
	a, _ := dockerAgent(t, http.StatusOK)
	var asked atomic.Int32
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var body map[string]any
		_ = json.NewDecoder(r.Body).Decode(&body)
		if r.URL.Path != "/grant" || body["pod_name"] != "runner" || body["node_name"] != "node" {
			t.Errorf("asked %s with %v", r.URL.Path, body)
		}
		status := statuses[min(int(asked.Add(1))-1, len(statuses)-1)]
		w.WriteHeader(status)
		if status == http.StatusOK {
			w.Write([]byte(`{"cache_signing_grant":"signed.grant"}`))
		}
	}))
	t.Cleanup(upstream.Close)
	a.authorizeURL, a.http = upstream.URL+"/authorize", upstream.Client()
	return a, &asked
}

func TestGrantWaitsForTheExecutedJob(t *testing.T) {
	a, asked := grantAgent(t, http.StatusTooEarly, http.StatusOK)
	w := askGrant(t, a, "10.0.0.5")
	var grant map[string]string
	_ = json.NewDecoder(w.Body).Decode(&grant)
	if w.Code != http.StatusOK || grant["cache_signing_grant"] != "signed.grant" || asked.Load() != 2 {
		t.Fatalf("answered %d %v after %d requests", w.Code, grant, asked.Load())
	}
}

func TestGrantWithheldFromAnUntrustedJob(t *testing.T) {
	a, _ := grantAgent(t, http.StatusNotFound)
	w := askGrant(t, a, "10.0.0.5")
	var grant map[string]string
	if err := json.NewDecoder(w.Body).Decode(&grant); err != nil || w.Code != http.StatusOK || grant["cache_signing_grant"] != "" {
		t.Fatalf("answered %d %q", w.Code, w.Body.String())
	}
}

// Distinct from "no grant", so the runner can tell an agent that could not ask.
func TestGrantUnavailableWhenTheServerRefuses(t *testing.T) {
	a, _ := grantAgent(t, http.StatusForbidden)
	if w := askGrant(t, a, "10.0.0.5"); w.Code != http.StatusServiceUnavailable {
		t.Fatalf("answered %d", w.Code)
	}
}

func TestGrantOnlyForItsOwnPod(t *testing.T) {
	a, asked := grantAgent(t, http.StatusOK)
	if w := askGrant(t, a, "10.0.0.9"); w.Code != http.StatusForbidden || asked.Load() != 0 {
		t.Fatalf("another address answered %d after %d requests", w.Code, asked.Load())
	}
}
