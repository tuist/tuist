package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	cachevolumes "github.com/tuist/tuist/infra/runner-cache"
)

// The agent lists its own node's HEADs as itself and restores, in the server's
// order, only the ones it lacks, counting what it installed by reason.
func TestListingRestoresTheListedMastersItLacksInOrder(t *testing.T) {
	token := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(token, []byte("agent-token\n"), 0600); err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet || r.URL.Path != "/masters" || r.URL.Query().Get("node_name") != "linux-01" || r.Header.Get("Authorization") != "Bearer agent-token" {
			http.Error(w, "unexpected request", http.StatusForbidden)
			return
		}
		_, _ = io.WriteString(w, `{"masters": [
			{"kind": "custom", "id": "held", "scope": "`+strings.Repeat("a", 64)+`", "generation": 3, "head_size_bytes": 1, "reason": "prewarm"},
			{"kind": "custom", "id": "idle", "scope": "`+strings.Repeat("b", 64)+`", "generation": 2, "head_size_bytes": 100, "reason": "prewarm"},
			{"kind": "custom", "id": "unsaved", "scope": "`+strings.Repeat("c", 64)+`", "generation": 0, "reason": "prewarm"},
			{"kind": "custom", "id": "full", "scope": "`+strings.Repeat("d", 64)+`", "generation": 4, "head_size_bytes": 1000, "reason": "recent"},
			{"kind": "custom", "id": "recent", "account_id": 7, "scope": "`+strings.Repeat("e", 64)+`", "generation": 5, "image_digest": "i", "content_digest": "c", "volume_bytes": 20000000000, "head_size_bytes": 20},
			{"kind": "builtin", "id": "other", "scope": "`+strings.Repeat("f", 64)+`", "generation": 1}
		]}`)
	}))
	defer server.Close()

	var restored []cachevolumes.Slot
	var logs bytes.Buffer
	installed := map[string]int64{}
	l := &listing{
		url: server.URL + "/masters", node: "linux-01", tokenPath: token, client: server.Client(),
		local: func(identity cachevolumes.Identity) bool { return identity.ID == "held" },
		restore: func(ctx context.Context, slot cachevolumes.Slot) error {
			if _, ok := ctx.Deadline(); !ok {
				t.Error("restore without a deadline")
			}
			restored = append(restored, slot)
			if slot.ID == "full" {
				return fmt.Errorf("%w: needs 2000 bytes free, has 10", cachevolumes.ErrCapacity)
			}
			return nil
		},
		installed: func(reason string, bytes int64) { installed[reason] += bytes },
		logger:    slog.New(slog.NewJSONHandler(&logs, nil)), budget: time.Minute,
	}
	l.once(context.Background())

	var ids []string
	for _, slot := range restored {
		ids = append(ids, slot.ID)
	}
	if strings.Join(ids, ",") != "idle,full,recent" {
		t.Fatal("restored", ids)
	}
	want := cachevolumes.Identity{ID: "recent", Account: 7, Scope: strings.Repeat("e", 64), BaseGeneration: 5, ImageDigest: "i", ContentDigest: "c", VolumeBytes: 20_000_000_000, HeadSizeBytes: 20}
	if restored[2].Identity != want {
		t.Fatalf("listed identity = %+v", restored[2].Identity)
	}
	if installed["prewarm"] != 100 || installed["recent"] != 20 || len(installed) != 2 {
		t.Fatal("installed bytes", installed)
	}
	// Each listed custom master it could restore logs one decision, and a refusal
	// for space keeps how much it needed.
	var decisions []string
	for _, line := range strings.Split(strings.TrimSpace(logs.String()), "\n") {
		var entry struct{ Msg, Decision, Scope, Error string }
		if err := json.Unmarshal([]byte(line), &entry); err != nil {
			t.Fatal(err)
		}
		if entry.Msg == "prefetch listed master" {
			decisions = append(decisions, entry.Scope[:1]+"="+entry.Decision)
		}
		if entry.Decision == "no_space" && !strings.Contains(entry.Error, "needs 2000 bytes free, has 10") {
			t.Fatal("no_space error", entry.Error)
		}
	}
	if strings.Join(decisions, ",") != "a=held,b=restored,d=no_space,e=restored" {
		t.Fatal("decisions", decisions)
	}
}

// A master refused for space is not tried again for an hour; another master,
// or the same lineage's next generation, still is.
func TestListingBacksOffAMasterRefusedForSpace(t *testing.T) {
	token := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(token, []byte("agent-token"), 0600); err != nil {
		t.Fatal(err)
	}
	generation := 4
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = fmt.Fprintf(w, `{"masters": [
			{"kind": "custom", "id": "big", "scope": "%s", "generation": %d, "head_size_bytes": 1000},
			{"kind": "custom", "id": "small", "scope": "%s", "generation": 2, "head_size_bytes": 10}
		]}`, strings.Repeat("a", 64), generation, strings.Repeat("b", 64))
	}))
	defer server.Close()

	clock := time.Date(2026, 12, 11, 10, 0, 0, 0, time.UTC)
	var tried []string
	l := &listing{
		url: server.URL + "/masters", node: "linux-01", tokenPath: token, client: server.Client(),
		local: func(cachevolumes.Identity) bool { return false },
		restore: func(_ context.Context, slot cachevolumes.Slot) error {
			tried = append(tried, fmt.Sprintf("%s@%d", slot.ID, slot.BaseGeneration))
			return fmt.Errorf("%w: needs 2000 bytes free, has 10", cachevolumes.ErrCapacity)
		},
		installed: func(string, int64) {},
		logger:    slog.New(slog.NewTextHandler(io.Discard, nil)), budget: time.Minute,
		now: func() time.Time { return clock },
	}
	pass := func() string {
		tried = nil
		l.once(context.Background())
		return strings.Join(tried, ",")
	}

	if got := pass(); got != "big@4,small@2" {
		t.Fatal("first pass", got)
	}
	clock = clock.Add(59 * time.Minute)
	if got := pass(); got != "" {
		t.Fatal("within the back-off", got)
	}
	generation = 5
	if got := pass(); got != "big@5" {
		t.Fatal("next generation", got)
	}
	clock = clock.Add(time.Minute)
	if got := pass(); got != "small@2" {
		t.Fatal("after the back-off", got)
	}
}

func TestListingRestoresNothingWhenTheServerRefuses(t *testing.T) {
	token := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(token, []byte("agent-token"), 0600); err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		http.Error(w, "", http.StatusForbidden)
	}))
	defer server.Close()
	l := &listing{
		url: server.URL + "/masters", node: "linux-01", tokenPath: token, client: server.Client(),
		local:     func(cachevolumes.Identity) bool { return false },
		restore:   func(context.Context, cachevolumes.Slot) error { return errors.New("restored") },
		installed: func(string, int64) { t.Error("counted a master") },
		logger:    slog.New(slog.NewTextHandler(io.Discard, nil)), budget: time.Minute,
	}
	if _, err := l.masters(context.Background()); err == nil {
		t.Fatal("accepted a refused listing")
	}
	l.once(context.Background())
}

// A listed checkout HEAD goes to the checkout populator as a spare restore; it
// is never restored as a custom master or counted as one.
func TestListingHandsCheckoutHeadsToTheCheckouts(t *testing.T) {
	token := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(token, []byte("agent-token"), 0600); err != nil {
		t.Fatal(err)
	}
	scope, key := strings.Repeat("a", 64), strings.Repeat("d", 64)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, `{"masters": [{"kind": "checkout", "id": "11111111-1111-4111-8111-111111111111", "scope": "`+scope+`",
			"generation": 3, "image_digest": "`+strings.Repeat("b", 40)+`", "content_digest": "`+strings.Repeat("c", 64)+`", "head_size_bytes": 50,
			"reason": "recent", "checkout_generation": 2, "clone_url": "https://github.com/org/repo", "default_branch": "main", "uid": 1000, "volume_key": "`+key+`"}]}`)
	}))
	defer server.Close()

	var tasks []cachevolumes.CheckoutTask
	installed := map[string]int64{}
	l := &listing{
		url: server.URL + "/masters", node: "linux-01", tokenPath: token, client: server.Client(),
		local: func(cachevolumes.Identity) bool { return false },
		restore: func(context.Context, cachevolumes.Slot) error {
			t.Error("a checkout HEAD was restored as a custom master")
			return nil
		},
		checkout:  func(task cachevolumes.CheckoutTask) bool { tasks = append(tasks, task); return true },
		installed: func(reason string, bytes int64) { installed[reason] += bytes },
		logger:    slog.New(slog.NewTextHandler(io.Discard, nil)), budget: time.Minute,
	}
	l.once(context.Background())

	want := cachevolumes.CheckoutTask{
		Scope: scope, Generation: 2, CloneURL: "https://github.com/org/repo", DefaultBranch: "main",
		Use: "11111111-1111-4111-8111-111111111111", BaseGeneration: 3, ImageDigest: strings.Repeat("b", 40), ContentDigest: strings.Repeat("c", 64),
		UID: 1000, VolumeKey: key, Spare: true,
	}
	if len(tasks) != 1 || tasks[0] != want {
		t.Fatalf("checkout prefetches = %+v", tasks)
	}
	if len(installed) != 0 {
		t.Fatal("counted a checkout restore it only queued", installed)
	}
}
