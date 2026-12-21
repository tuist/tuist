package main

import (
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"howett.net/plist"
)

func testConfig() config {
	return config{
		publicURL:       "https://mdm-staging.tuist.dev",
		nanomdmAPIKey:   "test-key",
		pushTopic:       "com.apple.mgmt.External.test",
		scepChallenge:   "challenge",
		svcShortName:    "tuist",
		svcFullName:     "Tuist Runner Operator",
		svcPasswordHash: []byte("fake-shadow-hash-data"),
		accountPassword: accountPasswordFleet,
		orgName:         "Tuist",
	}
}

func unmarshalPlist(t *testing.T, raw []byte) map[string]any {
	t.Helper()
	var out map[string]any
	if _, err := plist.Unmarshal(raw, &out); err != nil {
		t.Fatalf("unmarshal plist: %v", err)
	}
	return out
}

func TestEnrollProfile(t *testing.T) {
	raw, err := enrollProfile(testConfig())
	if err != nil {
		t.Fatal(err)
	}
	profile := unmarshalPlist(t, raw)
	content, ok := profile["PayloadContent"].([]any)
	if !ok || len(content) != 2 {
		t.Fatalf("expected 2 payloads, got %#v", profile["PayloadContent"])
	}
	scep := content[0].(map[string]any)
	mdm := content[1].(map[string]any)
	if scep["PayloadType"] != "com.apple.security.scep" {
		t.Errorf("first payload is %v", scep["PayloadType"])
	}
	if mdm["ServerURL"] != "https://mdm-staging.tuist.dev/mdm" {
		t.Errorf("ServerURL = %v", mdm["ServerURL"])
	}
	if mdm["IdentityCertificateUUID"] != scep["PayloadUUID"] {
		t.Error("MDM payload does not reference the SCEP payload identity")
	}
	if mdm["SignMessage"] != true {
		t.Error("SignMessage must be true for Mdm-Signature validation")
	}
	caps, ok := mdm["ServerCapabilities"].([]any)
	if !ok {
		t.Fatalf("ServerCapabilities missing: %#v", mdm["ServerCapabilities"])
	}
	got := map[string]bool{}
	for _, c := range caps {
		got[c.(string)] = true
	}
	// per-user-connections is mandatory for macOS and cannot be added to an
	// already-enrolled device; bootstraptoken gates escrow.
	for _, want := range []string{"com.apple.mdm.per-user-connections", "com.apple.mdm.bootstraptoken"} {
		if !got[want] {
			t.Errorf("ServerCapabilities missing %s", want)
		}
	}
	scepContent := scep["PayloadContent"].(map[string]any)
	if scepContent["URL"] != "https://mdm-staging.tuist.dev/scep" {
		t.Errorf("SCEP URL = %v", scepContent["URL"])
	}
	// The subject must vary per device. A shared one is refused by the SCEP
	// CA for every machine after the first.
	subject := scepContent["Subject"].([]any)
	pair := subject[0].([]any)[0].([]any)
	if pair[0].(string) != "CN" {
		t.Fatalf("expected a CN in the subject, got %v", pair[0])
	}
	if !strings.Contains(pair[1].(string), "%HardwareUUID%") {
		t.Errorf("subject CN %q is not per-device", pair[1])
	}
}

// sentPasswordHash returns the passwordHash an AccountConfiguration built
// from cfg carries.
func sentPasswordHash(t *testing.T, cfg config) []byte {
	t.Helper()
	hash, err := cfg.accountPasswordHash()
	if err != nil {
		t.Fatal(err)
	}
	raw, err := accountConfigurationCommand(cfg, hash)
	if err != nil {
		t.Fatal(err)
	}
	envelope := unmarshalPlist(t, raw)
	cmd := envelope["Command"].(map[string]any)
	if cmd["RequestType"] != "AccountConfiguration" {
		t.Fatalf("RequestType = %v", cmd["RequestType"])
	}
	if cmd["SkipPrimarySetupAccountCreation"] != true {
		t.Error("SkipPrimarySetupAccountCreation not set")
	}
	account := cmd["AutoSetupAdminAccounts"].([]any)[0].(map[string]any)
	if account["shortName"] != "tuist" {
		t.Errorf("shortName = %v", account["shortName"])
	}
	return account["passwordHash"].([]byte)
}

func TestAccountConfigurationCommand(t *testing.T) {
	cfg := testConfig()
	cfg.accountPassword = accountPasswordFleet
	if got := sentPasswordHash(t, cfg); string(got) != "fake-shadow-hash-data" {
		t.Errorf("fleet mode sent %q, want the stored hash", got)
	}

	// per-enrollment must never send the stored fleet hash, and must send a
	// different one each time: a repeated hash would be a shared secret again.
	cfg.accountPassword = accountPasswordPerEnrollment
	first, second := sentPasswordHash(t, cfg), sentPasswordHash(t, cfg)
	if string(first) == "fake-shadow-hash-data" || string(first) == string(second) {
		t.Fatalf("per-enrollment hashes: %x, %x", first, second)
	}
	var shadow map[string]map[string]any
	if _, err := plist.Unmarshal(first, &shadow); err != nil {
		t.Fatalf("per-enrollment hash is not a ShadowHashData plist: %v", err)
	}
	pbkdf := shadow["SALTED-SHA512-PBKDF2"]
	if len(pbkdf["entropy"].([]byte)) != 128 || len(pbkdf["salt"].([]byte)) != 32 {
		t.Errorf("entropy/salt lengths: %d/%d", len(pbkdf["entropy"].([]byte)), len(pbkdf["salt"].([]byte)))
	}
}

// The expected entropy is Python's hashlib.pbkdf2_hmac("sha512",
// b"correct horse", bytes(range(32)), 1000, dklen=128), the function the
// README's generator and macOS use.
func TestShadowHashDataMatchesPBKDF2SHA512(t *testing.T) {
	salt := make([]byte, 32)
	for i := range salt {
		salt[i] = byte(i)
	}
	raw, err := shadowHashData([]byte("correct horse"), salt, 1000)
	if err != nil {
		t.Fatal(err)
	}
	var shadow map[string]map[string]any
	if _, err := plist.Unmarshal(raw, &shadow); err != nil {
		t.Fatal(err)
	}
	pbkdf := shadow["SALTED-SHA512-PBKDF2"]
	want := "7b34d72b3aedbb7b91554546e40b31f86213a18bd9b3a03ca7d553f77879ad34b783837461d823d5e1e1a127c26a425b67ef3206dad971458f257476ee35b10e225eb342bd492b1716ab5b625efe1f61e3caa1387fe38e4ff5a7eb75ee21107ad0159b07eb60d7e72958fd16e242ecbd1fc1ef4993c6e4d106ea948b42c92eeb"
	if got := hex.EncodeToString(pbkdf["entropy"].([]byte)); got != want {
		t.Errorf("entropy = %s", got)
	}
	if pbkdf["iterations"].(uint64) != 1000 {
		t.Errorf("iterations = %v", pbkdf["iterations"])
	}
}

func TestInstallBootstrapPkgManifest(t *testing.T) {
	pkg := []byte("not-a-real-pkg")
	raw, err := installBootstrapPkgCommand(testConfig(), pkg)
	if err != nil {
		t.Fatal(err)
	}
	envelope := unmarshalPlist(t, raw)
	cmd := envelope["Command"].(map[string]any)
	manifest := cmd["Manifest"].(map[string]any)
	items := manifest["items"].([]any)
	assets := items[0].(map[string]any)["assets"].([]any)
	asset := assets[0].(map[string]any)
	if asset["url"] != "https://mdm-staging.tuist.dev/static/bootstrap.pkg" {
		t.Errorf("asset url = %v", asset["url"])
	}
	if asset["md5-size"].(uint64) != uint64(len(pkg)) {
		t.Errorf("md5-size = %v, want %d", asset["md5-size"], len(pkg))
	}
	md5s := asset["md5s"].([]any)
	if len(md5s) != 1 {
		t.Fatalf("expected a single md5 chunk, got %d", len(md5s))
	}
}

func tokenUpdatePayload(t *testing.T, userID string) []byte {
	t.Helper()
	msg := map[string]any{
		"MessageType": "TokenUpdate",
		"UDID":        "test-udid",
		"Topic":       "com.apple.mgmt.External.test",
	}
	if userID != "" {
		msg["UserID"] = userID
	}
	raw, err := plist.MarshalIndent(msg, plist.XMLFormat, "\t")
	if err != nil {
		t.Fatal(err)
	}
	return raw
}

func TestWebhookEnrollSequence(t *testing.T) {
	var mu sync.Mutex
	var enqueued []string
	nano := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		user, pass, _ := r.BasicAuth()
		if user != "nanomdm" || pass != "test-key" {
			t.Errorf("bad basic auth: %s/%s", user, pass)
		}
		mu.Lock()
		enqueued = append(enqueued, r.URL.Path+"?"+r.URL.RawQuery)
		mu.Unlock()
		w.WriteHeader(http.StatusOK)
	}))
	defer nano.Close()

	cfg := testConfig()
	cfg.nanomdmURL = nano.URL
	profile, _ := enrollProfile(cfg)
	usb, _ := usbProfile(cfg)
	// The package is read from disk per use, so the sequence needs one
	// present to exercise InstallEnterpriseApplication.
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "bootstrap.pkg"), []byte("pkg"), 0o600); err != nil {
		t.Fatal(err)
	}
	cfg.assetsDir = dir
	s := &server{
		cfg:           cfg,
		nano:          &nanomdmClient{baseURL: nano.URL, apiKey: cfg.nanomdmAPIKey, client: nano.Client()},
		enrollProfile: profile,
		usbProfile:    usb,
	}

	body, _ := json.Marshal(map[string]any{
		"topic": "mdm.TokenUpdate",
		"checkin_event": map[string]any{
			"udid":               "test-udid",
			"enrollment_id":      "test-udid",
			"ids":                map[string]any{"id": "test-udid", "type": "Device"},
			"token_update_tally": 1,
			"raw_payload":        base64.StdEncoding.EncodeToString(tokenUpdatePayload(t, "")),
		},
	})
	req := httptest.NewRequest(http.MethodPost, "/webhook", strings.NewReader(string(body)))
	rec := httptest.NewRecorder()
	s.handleWebhook(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("webhook returned %d", rec.Code)
	}

	deadline := time.After(5 * time.Second)
	for {
		mu.Lock()
		n := len(enqueued)
		mu.Unlock()
		if n == 4 {
			break
		}
		select {
		case <-deadline:
			t.Fatalf("expected 4 enqueues, got %d: %v", n, enqueued)
		case <-time.After(10 * time.Millisecond):
		}
	}
	mu.Lock()
	defer mu.Unlock()
	// NanoMDM reads "nopush"; anything else means every command pushes.
	for i, want := range []string{"nopush=1", "nopush=1", "nopush=1", ""} {
		if !strings.HasPrefix(enqueued[i], "/v1/enqueue/test-udid?") {
			t.Errorf("enqueue %d path = %s", i, enqueued[i])
		}
		if got := strings.SplitN(enqueued[i], "?", 2)[1]; got != want {
			t.Errorf("enqueue %d query = %q, want %q", i, got, want)
		}
	}
}

func TestWebhookIgnoresUserChannelAndOtherMessages(t *testing.T) {
	nano := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t.Errorf("unexpected enqueue: %s", r.URL.Path)
	}))
	defer nano.Close()

	cfg := testConfig()
	s := &server{
		cfg:  cfg,
		nano: &nanomdmClient{baseURL: nano.URL, apiKey: cfg.nanomdmAPIKey, client: nano.Client()},
	}

	tally1 := 1
	tally2 := 2
	for _, event := range []map[string]any{
		// User-channel TokenUpdate.
		{
			"topic": "mdm.TokenUpdate",
			"checkin_event": map[string]any{
				"udid":               "test-udid",
				"ids":                map[string]any{"id": "test-udid:user", "type": "User"},
				"token_update_tally": tally1,
				"raw_payload":        base64.StdEncoding.EncodeToString(tokenUpdatePayload(t, "some-user-id")),
			},
		},
		// Non-TokenUpdate check-in.
		{
			"topic": "mdm.Authenticate",
			"checkin_event": map[string]any{
				"udid":        "test-udid",
				"raw_payload": base64.StdEncoding.EncodeToString([]byte(`<?xml version="1.0"?><plist version="1.0"><dict><key>MessageType</key><string>Authenticate</string></dict></plist>`)),
			},
		},
		// Push-token rotation on an already-configured device.
		{
			"topic": "mdm.TokenUpdate",
			"checkin_event": map[string]any{
				"udid":               "test-udid",
				"ids":                map[string]any{"id": "test-udid", "type": "Device"},
				"token_update_tally": tally2,
				"raw_payload":        base64.StdEncoding.EncodeToString(tokenUpdatePayload(t, "")),
			},
		},
	} {
		body, _ := json.Marshal(event)
		rec := httptest.NewRecorder()
		s.handleWebhook(rec, httptest.NewRequest(http.MethodPost, "/webhook", strings.NewReader(string(body))))
		if rec.Code != http.StatusOK {
			t.Fatalf("webhook returned %d", rec.Code)
		}
	}
	time.Sleep(100 * time.Millisecond)
}

// per-enrollment refuses to start without the providers record the switch
// task writes after checking every env, so a hand-made ConfigMap with only
// the mode cannot turn it on.
func TestLoadConfigNeedsProvidersForPerEnrollment(t *testing.T) {
	t.Setenv("ENROLLER_PUBLIC_URL", "https://mdm.example.com")
	t.Setenv("ENROLLER_NANOMDM_API_KEY", "key")
	t.Setenv("ENROLLER_ACCOUNT_PASSWORD", accountPasswordPerEnrollment)
	t.Setenv("ENROLLER_ACCOUNT_PASSWORD_PROVIDERS", "")
	if _, err := loadConfig(); err == nil {
		t.Fatal("per-enrollment without ENROLLER_ACCOUNT_PASSWORD_PROVIDERS loaded")
	}
	t.Setenv("ENROLLER_ACCOUNT_PASSWORD_PROVIDERS", "staging canary production")
	if c, err := loadConfig(); err != nil || c.accountPassword != accountPasswordPerEnrollment {
		t.Fatalf("loadConfig = %v, %v", c.accountPassword, err)
	}
	t.Setenv("ENROLLER_ACCOUNT_PASSWORD", "")
	t.Setenv("ENROLLER_ACCOUNT_PASSWORD_PROVIDERS", "")
	if c, err := loadConfig(); err != nil || c.accountPassword != accountPasswordFleet {
		t.Fatalf("default loadConfig = %v, %v", c.accountPassword, err)
	}
}
