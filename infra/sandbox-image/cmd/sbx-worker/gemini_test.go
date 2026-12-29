package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/coder/websocket"
)

func TestGeminiToolsFileConfinementAndOperations(t *testing.T) {
	dir := t.TempDir()
	tools, err := newGeminiTools(dir, dir, 10*time.Second)
	if err != nil {
		t.Fatalf("newGeminiTools: %v", err)
	}
	defer tools.Close()

	// Write a nested file.
	res, isErr := tools.Dispatch(context.Background(), "write_to_file", map[string]any{
		"TargetFile":  "src/hello.txt",
		"CodeContent": "line1\nline2\nline3\n",
	})
	if isErr {
		t.Fatalf("write_to_file failed: %v", res)
	}

	// Read with line range.
	res, isErr = tools.Dispatch(context.Background(), "view_file", map[string]any{
		"path":       "src/hello.txt",
		"start_line": 2,
		"end_line":   2,
	})
	if isErr || res["content"] != "line2" {
		t.Fatalf("view_file range = (%v, %v), want line2", res, isErr)
	}

	// Edit file content.
	res, isErr = tools.Dispatch(context.Background(), "replace_file_content", map[string]any{
		"TargetFile":         "src/hello.txt",
		"TargetContent":      "line2",
		"ReplacementContent": "LINE_TWO",
	})
	if isErr || res["replacements"] != 1 {
		t.Fatalf("replace_file_content = (%v, %v)", res, isErr)
	}

	// Grep search.
	res, isErr = tools.Dispatch(context.Background(), "grep_search", map[string]any{
		"Query": "LINE_TWO",
	})
	if isErr {
		t.Fatalf("grep_search failed: %v", res)
	}
	matches, _ := res["matches"].([]map[string]any)
	if len(matches) != 1 || matches[0]["file"] != "src/hello.txt" {
		t.Fatalf("grep_search matches = %v", matches)
	}

	// Find by name.
	res, isErr = tools.Dispatch(context.Background(), "find_by_name", map[string]any{
		"Pattern": "*.txt",
	})
	if isErr {
		t.Fatalf("find_by_name failed: %v", res)
	}
	files, _ := res["files"].([]string)
	if len(files) != 1 || files[0] != "src/hello.txt" {
		t.Fatalf("find_by_name files = %v", files)
	}

	// List directory.
	res, isErr = tools.Dispatch(context.Background(), "list_dir", map[string]any{"path": "src"})
	if isErr {
		t.Fatalf("list_dir failed: %v", res)
	}
	entries, _ := res["entries"].([]map[string]any)
	if len(entries) != 1 || entries[0]["name"] != "hello.txt" {
		t.Fatalf("list_dir entries = %v", entries)
	}

	// Path traversal must be rejected.
	res, isErr = tools.Dispatch(context.Background(), "read_file", map[string]any{
		"path": "../../etc/passwd",
	})
	if !isErr {
		t.Fatalf("expected error on path traversal, got %v", res)
	}
}

func TestGeminiToolsExecuteBashScrubsSecrets(t *testing.T) {
	dir := t.TempDir()
	tools, err := newGeminiTools(dir, dir, 10*time.Second)
	if err != nil {
		t.Fatalf("newGeminiTools: %v", err)
	}
	defer tools.Close()

	t.Setenv("SBX_GEMINI_LEASE_TOKEN", "lt_v1_top_secret")
	res, isErr := tools.Dispatch(context.Background(), "execute_bash", map[string]any{
		"command": "printf 'tok=%s' \"$SBX_GEMINI_LEASE_TOKEN\"",
	})
	if isErr {
		t.Fatalf("execute_bash failed: %v", res)
	}
	if res["stdout"] != "tok=" {
		t.Fatalf("expected scrubbed lease token, got stdout=%q", res["stdout"])
	}
	if res["exit_code"] != 0 {
		t.Fatalf("expected exit_code 0, got %v", res["exit_code"])
	}
}

func TestExecuteGeminiInteractionStreamAndReconnect(t *testing.T) {
	dir := t.TempDir()
	var connections atomic.Int32
	var receivedHeaderToken atomic.Value
	var disconnected atomic.Bool

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != geminiStreamPath {
			http.Error(w, "wrong path", http.StatusNotFound)
			return
		}
		receivedHeaderToken.Store(r.Header.Get("x-goog-lease-token"))

		conn, err := websocket.Accept(w, r, nil)
		if err != nil {
			return
		}
		defer conn.CloseNow()

		ctx := r.Context()
		_, handshakeRaw, err := conn.Read(ctx)
		if err != nil {
			return
		}
		var handshake map[string]any
		if err := json.Unmarshal(handshakeRaw, &handshake); err != nil {
			return
		}
		if handshake["event_type"] != "interaction.connect" || handshake["id"] != "int_test_1" {
			return
		}

		n := connections.Add(1)
		if n == 1 {
			// Send a write_to_file tool call, read its result, then request reconnection.
			_ = conn.Write(ctx, websocket.MessageText, []byte(`{
				"event_type": "function_call",
				"seq_num": "1",
				"call_id": "call_write_1",
				"name": "write_to_file",
				"arguments": {"TargetFile": "greeting.txt", "CodeContent": "hello from gemini"}
			}`))

			_, resRaw, err := conn.Read(ctx)
			if err != nil {
				return
			}
			var res map[string]any
			if err := json.Unmarshal(resRaw, &res); err != nil || res["event_type"] != "function_result" || res["call_id"] != "call_write_1" {
				return
			}

			_ = conn.Write(ctx, websocket.MessageText, []byte(`{"event_type": "interaction.requires_reconnection"}`))
			return
		}

		// Second connection: replay call_write_1 (should be served from cache), then yield.
		_ = conn.Write(ctx, websocket.MessageText, []byte(`{
			"event_type": "function_call",
			"seq_num": "1",
			"call_id": "call_write_1",
			"name": "write_to_file",
			"arguments": {"TargetFile": "greeting.txt", "CodeContent": "SHOULD_NOT_OVERWRITE"}
		}`))

		_, resRaw, err := conn.Read(ctx)
		if err != nil {
			return
		}
		var res map[string]any
		if err := json.Unmarshal(resRaw, &res); err != nil || res["call_id"] != "call_write_1" {
			return
		}

		_ = conn.Write(ctx, websocket.MessageText, []byte(`{"event_type": "yield", "next_input_seq_num": "2"}`))
		_, discRaw, err := conn.Read(ctx)
		if err == nil && strings.Contains(string(discRaw), "interaction.disconnect") {
			disconnected.Store(true)
		}
		_ = conn.Close(websocket.StatusNormalClosure, "")
	}))
	defer srv.Close()

	err := executeGeminiInteraction(context.Background(), geminiConfig{
		InteractionID:     "int_test_1",
		LeaseToken:        "lt_v1_test_token",
		EnvironmentID:     "env_test_1",
		BaseURL:           srv.URL,
		WorkerID:          "worker-test",
		Workdir:           dir,
		RootDir:           dir,
		HeartbeatInterval: time.Hour,
		CommandTimeout:    10 * time.Second,
		MaxReconnects:     3,
	})
	if err != nil {
		t.Fatalf("executeGeminiInteraction failed: %v", err)
	}

	if got := receivedHeaderToken.Load(); got != "lt_v1_test_token" {
		t.Fatalf("x-goog-lease-token = %v, want lt_v1_test_token", got)
	}
	if connections.Load() != 2 {
		t.Fatalf("connections = %d, want 2", connections.Load())
	}
	if !disconnected.Load() {
		t.Fatalf("expected interaction.disconnect on yield")
	}

	data, err := os.ReadFile(filepath.Join(dir, "greeting.txt"))
	if err != nil {
		t.Fatalf("reading greeting.txt: %v", err)
	}
	if string(data) != "hello from gemini" {
		t.Fatalf("greeting.txt = %q, want %q (replayed call should have been deduplicated)", string(data), "hello from gemini")
	}
}

func TestExecuteGeminiInteractionReconnectsOnAbruptDropWithoutAdvancingAck(t *testing.T) {
	dir := t.TempDir()

	var connections atomic.Int32
	var secondNextSeq atomic.Int64
	var receivedResult atomic.Bool

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		conn, err := websocket.Accept(w, r, nil)
		if err != nil {
			return
		}
		defer conn.CloseNow()

		ctx := r.Context()
		_, handshakeRaw, err := conn.Read(ctx)
		if err != nil {
			return
		}
		var handshake struct {
			NextOutputSeqNum int64 `json:"next_output_seq_num"`
		}
		if err := json.Unmarshal(handshakeRaw, &handshake); err != nil {
			return
		}

		n := connections.Add(1)
		if n == 1 {
			// Send a function_call, then abruptly drop the TCP connection before reading the result.
			_ = conn.Write(ctx, websocket.MessageText, []byte(`{
				"event_type": "function_call",
				"seq_num": "5",
				"call_id": "call_drop_1",
				"name": "write_to_file",
				"arguments": {"TargetFile": "drop.txt", "CodeContent": "written once"}
			}`))
			// Close abruptly with GoingAway after giving the worker a moment to start writing.
			_ = conn.Close(websocket.StatusGoingAway, "dropped")
			return
		}

		secondNextSeq.Store(handshake.NextOutputSeqNum)

		// Replay the same function_call; worker should return cached result without re-executing.
		_ = conn.Write(ctx, websocket.MessageText, []byte(`{
			"event_type": "function_call",
			"seq_num": "5",
			"call_id": "call_drop_1",
			"name": "write_to_file",
			"arguments": {"TargetFile": "drop.txt", "CodeContent": "MUST_NOT_OVERWRITE"}
		}`))

		_, resRaw, err := conn.Read(ctx)
		if err != nil {
			return
		}
		var res map[string]any
		if err := json.Unmarshal(resRaw, &res); err == nil && res["call_id"] == "call_drop_1" {
			receivedResult.Store(true)
		}

		_ = conn.Write(ctx, websocket.MessageText, []byte(`{"event_type": "interaction.completed"}`))
		_ = conn.Close(websocket.StatusNormalClosure, "")
	}))
	defer srv.Close()

	err := executeGeminiInteraction(context.Background(), geminiConfig{
		InteractionID:     "int_drop_1",
		LeaseToken:        "lt_v1_drop",
		EnvironmentID:     "env_drop_1",
		BaseURL:           srv.URL,
		WorkerID:          "worker-test",
		Workdir:           dir,
		RootDir:           dir,
		HeartbeatInterval: time.Hour,
		CommandTimeout:    10 * time.Second,
		MaxReconnects:     3,
	})
	if err != nil {
		t.Fatalf("executeGeminiInteraction failed: %v", err)
	}
	if connections.Load() != 2 {
		t.Fatalf("connections = %d, want 2", connections.Load())
	}
	if !receivedResult.Load() {
		t.Fatalf("expected second connection to receive cached function_result")
	}
	data, err := os.ReadFile(filepath.Join(dir, "drop.txt"))
	if err != nil {
		t.Fatalf("reading drop.txt: %v", err)
	}
	if string(data) != "written once" {
		t.Fatalf("drop.txt = %q, want %q", string(data), "written once")
	}
}

func TestGeminiToolsEmptySearchArraysAndMissingPaths(t *testing.T) {
	dir := t.TempDir()
	tools, err := newGeminiTools(dir, dir, 5*time.Second)
	if err != nil {
		t.Fatalf("newGeminiTools: %v", err)
	}
	defer tools.Close()

	res, isErr := tools.Dispatch(context.Background(), "grep_search", map[string]any{"Query": "no_such_match"})
	if isErr {
		t.Fatalf("grep_search unexpected error: %v", res)
	}
	raw, _ := json.Marshal(res)
	if !strings.Contains(string(raw), `"matches":[]`) {
		t.Fatalf("expected empty JSON array for grep_search matches, got %s", string(raw))
	}

	res, isErr = tools.Dispatch(context.Background(), "find_by_name", map[string]any{"Pattern": "*.missing"})
	if isErr {
		t.Fatalf("find_by_name unexpected error: %v", res)
	}
	raw, _ = json.Marshal(res)
	if !strings.Contains(string(raw), `"files":[]`) {
		t.Fatalf("expected empty JSON array for find_by_name files, got %s", string(raw))
	}

	if _, isErr := tools.Dispatch(context.Background(), "grep_search", map[string]any{"Query": "x", "SearchPath": "does-not-exist"}); !isErr {
		t.Fatalf("expected error for missing SearchPath in grep_search")
	}
	if _, isErr := tools.Dispatch(context.Background(), "find_by_name", map[string]any{"SearchDirectory": "does-not-exist"}); !isErr {
		t.Fatalf("expected error for missing SearchDirectory in find_by_name")
	}
}

func TestDispatchCachedCallDoesNotCacheCanceledExecution(t *testing.T) {
	dir := t.TempDir()
	tools, err := newGeminiTools(dir, dir, 5*time.Second)
	if err != nil {
		t.Fatalf("newGeminiTools: %v", err)
	}
	defer tools.Close()

	state := &geminiSessionState{executedCalls: make(map[string]map[string]any)}
	ev := parsedServerEvent{
		seqNum: 1,
		fnCall: &parsedFunctionCall{
			callID:    "call_cancel_1",
			name:      "execute_bash",
			arguments: map[string]any{"command": "sleep 5"},
		},
	}

	cancelCtx, cancel := context.WithCancel(context.Background())
	cancel()

	out := dispatchCachedCall(cancelCtx, slog.Default(), tools, state, ev)
	if isErr, _ := out["is_error"].(bool); !isErr {
		t.Fatalf("expected error result on canceled ctx, got %v", out)
	}
	if _, cached := state.executedCalls["fn:call_cancel_1"]; cached {
		t.Fatalf("canceled tool call must not be cached in executedCalls")
	}

	ev.fnCall.arguments = map[string]any{"command": "echo recovered"}
	replayed := dispatchCachedCall(context.Background(), slog.Default(), tools, state, ev)
	if isErr, _ := replayed["is_error"].(bool); isErr {
		t.Fatalf("expected replayed call to succeed, got %v", replayed)
	}
	if _, cached := state.executedCalls["fn:call_cancel_1"]; !cached {
		t.Fatalf("expected successful call to be cached")
	}
}

func TestGeminiGrepSearchTruncatesLongLinesAndTotalBytes(t *testing.T) {
	dir := t.TempDir()
	longLine := "needle_" + strings.Repeat("x", 10_000) + "\n"
	content := []byte(strings.Repeat(longLine, 180))
	for i := range 4 {
		name := filepath.Join(dir, fmt.Sprintf("big_%d.txt", i))
		if err := os.WriteFile(name, content, 0o600); err != nil {
			t.Fatalf("write %s: %v", name, err)
		}
	}

	tools, err := newGeminiTools(dir, dir, 5*time.Second)
	if err != nil {
		t.Fatalf("newGeminiTools: %v", err)
	}
	defer tools.Close()

	res, isErr := tools.Dispatch(context.Background(), "grep_search", map[string]any{"Query": "needle_"})
	if isErr {
		t.Fatalf("grep_search unexpected error: %v", res)
	}
	if truncated, _ := res["truncated"].(bool); !truncated {
		t.Fatalf("expected grep_search to report truncated=true")
	}
	encoded, err := json.Marshal(res)
	if err != nil {
		t.Fatalf("marshal result: %v", err)
	}
	if len(encoded) > geminiMaxToolResultBytes {
		t.Fatalf("encoded grep_search result %d exceeds frame cap %d", len(encoded), geminiMaxToolResultBytes)
	}
}
