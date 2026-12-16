package main

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/coder/websocket"
)

const (
	geminiInteractionIDEnv  = "SBX_GEMINI_INTERACTION_ID"
	geminiLeaseTokenEnv     = "SBX_GEMINI_LEASE_TOKEN"
	geminiEnvironmentIDEnv  = "SBX_GEMINI_ENVIRONMENT_ID"
	geminiBaseURLEnv        = "SBX_GEMINI_BASE_URL"
	geminiCommandTimeoutEnv = "SBX_GEMINI_COMMAND_TIMEOUT"

	defaultGeminiBaseURL        = "https://generativelanguage.googleapis.com"
	geminiStreamPath            = "/v1beta/interactions:streamForEnvironmentRuntime"
	geminiHeartbeatInterval     = 5 * time.Second
	geminiDefaultCommandTimeout = 2 * time.Minute
	geminiMaxFrameBytes         = 32 << 20
	geminiMaxToolResultBytes    = geminiMaxFrameBytes - 4096
	geminiMaxReconnects         = 3
)

type geminiConfig struct {
	InteractionID     string
	LeaseToken        string
	EnvironmentID     string
	BaseURL           string
	WorkerID          string
	Workdir           string
	RootDir           string
	HeartbeatInterval time.Duration
	CommandTimeout    time.Duration
	MaxReconnects     int
	Logger            *slog.Logger
}

func runGemini(ctx context.Context, logger *slog.Logger, workdir string) int {
	interactionID := strings.TrimSpace(os.Getenv(geminiInteractionIDEnv))
	leaseToken := strings.TrimSpace(os.Getenv(geminiLeaseTokenEnv))
	if interactionID == "" || leaseToken == "" {
		logger.Error("SBX_GEMINI_INTERACTION_ID and SBX_GEMINI_LEASE_TOKEN are required")
		return 1
	}

	cmdTimeout := geminiDefaultCommandTimeout
	if raw := strings.TrimSpace(os.Getenv(geminiCommandTimeoutEnv)); raw != "" {
		parsed, err := time.ParseDuration(raw)
		if err != nil || parsed <= 0 {
			logger.Error("invalid SBX_GEMINI_COMMAND_TIMEOUT", slog.String("value", raw), slog.Any("error", err))
			return 1
		}
		cmdTimeout = parsed
	}

	hostname, err := os.Hostname()
	if err != nil || hostname == "" {
		hostname = "sandbox"
	}

	baseURL := cmp.Or(strings.TrimSpace(os.Getenv(geminiBaseURLEnv)), defaultGeminiBaseURL)
	envID := strings.TrimSpace(os.Getenv(geminiEnvironmentIDEnv))

	logger = logger.With(
		slog.String("interaction_id", interactionID),
		slog.String("environment_id", envID),
	)

	cfg := geminiConfig{
		InteractionID:     interactionID,
		LeaseToken:        leaseToken,
		EnvironmentID:     envID,
		BaseURL:           baseURL,
		WorkerID:          hostname,
		Workdir:           workdir,
		RootDir:           workdir,
		HeartbeatInterval: geminiHeartbeatInterval,
		CommandTimeout:    cmdTimeout,
		MaxReconnects:     geminiMaxReconnects,
		Logger:            logger,
	}

	logger.Info("gemini worker starting",
		slog.String("workdir", workdir),
		slog.String("worker_id", hostname),
		slog.Bool("base_url_override", os.Getenv(geminiBaseURLEnv) != ""),
	)

	start := time.Now()
	err = executeGeminiInteraction(ctx, cfg)
	duration := time.Since(start)

	switch {
	case ctx.Err() != nil && (err == nil || errors.Is(err, context.Canceled)):
		logger.Info("gemini worker stopped by signal", slog.Duration("duration", duration))
		return 0
	case err == nil:
		logger.Info("gemini worker finished", slog.Duration("duration", duration))
		return 0
	default:
		logger.Error("gemini worker failed", slog.Duration("duration", duration), slog.Any("error", err))
		return 1
	}
}

type geminiStreamError struct {
	StatusCode int
	Message    string
}

func (e *geminiStreamError) Error() string {
	if e.StatusCode > 0 {
		return fmt.Sprintf("HTTP %d: %s", e.StatusCode, e.Message)
	}
	return e.Message
}

func (e *geminiStreamError) nonRetryable() bool {
	switch e.StatusCode {
	case http.StatusBadRequest, http.StatusUnauthorized, http.StatusForbidden, http.StatusNotFound:
		return true
	}
	return false
}

type geminiSessionState struct {
	mu            sync.Mutex
	lastAckSeq    int64
	executedCalls map[string]map[string]any
}

func executeGeminiInteraction(ctx context.Context, cfg geminiConfig) error {
	if cfg.HeartbeatInterval <= 0 {
		cfg.HeartbeatInterval = geminiHeartbeatInterval
	}
	if cfg.CommandTimeout <= 0 {
		cfg.CommandTimeout = geminiDefaultCommandTimeout
	}
	if cfg.Logger == nil {
		cfg.Logger = slog.Default()
	}

	wsURL, err := geminiStreamURL(cfg.BaseURL)
	if err != nil {
		return err
	}

	if err := os.MkdirAll(cfg.Workdir, 0o755); err != nil {
		return fmt.Errorf("creating workdir %q: %w", cfg.Workdir, err)
	}

	tools, err := newGeminiTools(cfg.RootDir, cfg.Workdir, cfg.CommandTimeout)
	if err != nil {
		return err
	}
	defer tools.Close()

	state := &geminiSessionState{
		executedCalls: make(map[string]map[string]any),
	}

	headers := http.Header{}
	headers.Set("x-goog-lease-token", cfg.LeaseToken)
	if cfg.EnvironmentID != "" {
		headers.Set("x-goog-environment-id", cfg.EnvironmentID)
	}
	if cfg.WorkerID != "" {
		headers.Set("x-goog-worker-id", cfg.WorkerID)
	}

	for attempt := 0; attempt <= cfg.MaxReconnects; attempt++ {
		if err := ctx.Err(); err != nil {
			return err
		}

		state.mu.Lock()
		ack := state.lastAckSeq
		state.mu.Unlock()

		dialCtx, cancelDial := context.WithTimeout(ctx, 45*time.Second)
		conn, resp, err := websocket.Dial(dialCtx, wsURL, &websocket.DialOptions{
			HTTPHeader: headers,
		})
		cancelDial()
		if err != nil {
			streamErr := classifyDialError(resp, err)
			if isGeminiNonRetryable(streamErr) || attempt >= cfg.MaxReconnects {
				return streamErr
			}
			if err := sleepContext(ctx, geminiBackoff(attempt)); err != nil {
				return err
			}
			continue
		}
		conn.SetReadLimit(geminiMaxFrameBytes)

		reconnect, runErr := consumeGeminiStream(ctx, conn, cfg, tools, state, ack+1)
		_ = conn.CloseNow()

		state.mu.Lock()
		progressed := state.lastAckSeq > ack
		state.mu.Unlock()
		if cfg.MaxReconnects > 0 && progressed {
			attempt = -1
		}

		if runErr != nil {
			if isGeminiNonRetryable(runErr) || attempt >= cfg.MaxReconnects {
				return runErr
			}
			if err := sleepContext(ctx, geminiBackoff(max(attempt, 0))); err != nil {
				return err
			}
			continue
		}
		if !reconnect {
			return nil
		}
	}

	return fmt.Errorf("exceeded max stream reconnect attempts (%d) for interaction %q", cfg.MaxReconnects, cfg.InteractionID)
}

func consumeGeminiStream(
	ctx context.Context,
	conn *websocket.Conn,
	cfg geminiConfig,
	tools *geminiTools,
	state *geminiSessionState,
	nextOutputSeq int64,
) (bool, error) {
	var writeMu sync.Mutex
	writeJSON := func(writeCtx context.Context, payload []byte) error {
		if len(payload) > geminiMaxFrameBytes {
			return fmt.Errorf("outbound WebSocket frame size %d exceeds limit %d", len(payload), geminiMaxFrameBytes)
		}
		writeMu.Lock()
		defer writeMu.Unlock()
		return conn.Write(writeCtx, websocket.MessageText, payload)
	}

	handshake, err := json.Marshal(map[string]any{
		"event_type":          "interaction.connect",
		"id":                  cfg.InteractionID,
		"next_output_seq_num": nextOutputSeq,
	})
	if err != nil {
		return false, err
	}
	if err := writeJSON(ctx, handshake); err != nil {
		return false, err
	}

	streamCtx, cancelStream := context.WithCancel(ctx)
	toolCtx, cancelTools := context.WithCancel(streamCtx)

	hbCtx, cancelHB := context.WithCancel(streamCtx)
	hbDone := make(chan struct{})
	go func() {
		defer close(hbDone)
		ticker := time.NewTicker(cfg.HeartbeatInterval)
		defer ticker.Stop()
		for {
			select {
			case <-hbCtx.Done():
				return
			case <-ticker.C:
				if err := writeJSON(hbCtx, []byte("{}")); err != nil && hbCtx.Err() == nil {
					cfg.Logger.Warn("gemini heartbeat write failed", slog.Any("error", err))
					cancelStream()
					return
				}
			}
		}
	}()
	stopHB := func() {
		cancelHB()
		<-hbDone
	}

	type streamRead struct {
		batch *parsedServerBatch
		err   error
	}
	readCh := make(chan streamRead, 16)
	readerDone := make(chan struct{})
	go func() {
		defer close(readerDone)
		for {
			_, frame, err := conn.Read(streamCtx)
			if err != nil {
				cancelTools()
				select {
				case readCh <- streamRead{err: err}:
				case <-streamCtx.Done():
				}
				return
			}
			batch, parseErr := parseGeminiServerBatch(frame)
			if parseErr != nil || (batch.completed && len(batch.events) == 0) {
				cancelTools()
			}
			select {
			case readCh <- streamRead{batch: batch, err: parseErr}:
			case <-streamCtx.Done():
				return
			}
			if parseErr != nil || batch.completed || batch.requiresReconnection || batch.yield {
				return
			}
		}
	}()

	defer func() {
		cancelTools()
		cancelStream()
		stopHB()
		_ = conn.CloseNow()
		<-readerDone
	}()

	for {
		var res streamRead
		select {
		case res = <-readCh:
		case <-streamCtx.Done():
			return false, cmp.Or(ctx.Err(), streamCtx.Err())
		}
		if res.err != nil {
			if status := websocket.CloseStatus(res.err); status == websocket.StatusNormalClosure {
				return false, nil
			}
			return false, res.err
		}

		batch := res.batch
		var batchMaxSeq int64
		var outEvents []map[string]any
		for _, ev := range batch.events {
			if ev.seqNum > batchMaxSeq {
				batchMaxSeq = ev.seqNum
			}
			if ev.fnCall != nil {
				outEvents = append(outEvents, dispatchCachedCall(toolCtx, cfg.Logger, tools, state, ev))
			}
		}

		if len(outEvents) > 0 {
			if err := sendGeminiResultEvents(streamCtx, writeJSON, outEvents); err != nil {
				return false, err
			}
		}

		if batchMaxSeq > 0 {
			state.mu.Lock()
			if batchMaxSeq > state.lastAckSeq {
				state.lastAckSeq = batchMaxSeq
			}
			state.mu.Unlock()
		}

		if batch.completed {
			stopHB()
			_ = conn.Close(websocket.StatusNormalClosure, "")
			return false, nil
		}
		if batch.requiresReconnection {
			return true, nil
		}
		if batch.yield {
			stopHB()
			disconnect, _ := json.Marshal(map[string]any{"event_type": "interaction.disconnect"})
			_ = writeJSON(streamCtx, disconnect)
			_ = conn.Close(websocket.StatusNormalClosure, "")
			return false, nil
		}
	}
}

func dispatchCachedCall(
	ctx context.Context,
	logger *slog.Logger,
	tools *geminiTools,
	state *geminiSessionState,
	ev parsedServerEvent,
) map[string]any {
	callKey := "fn:" + cmp.Or(ev.fnCall.callID, fmt.Sprintf("seq-%d", ev.seqNum))

	state.mu.Lock()
	if cached, ok := state.executedCalls[callKey]; ok {
		state.mu.Unlock()
		return cached
	}
	state.mu.Unlock()

	logger.Info("executing gemini tool", slog.String("tool", ev.fnCall.name), slog.String("call_id", ev.fnCall.callID))
	result, isErr := tools.Dispatch(ctx, ev.fnCall.name, ev.fnCall.arguments)
	out := map[string]any{
		"event_type": "function_result",
		"call_id":    ev.fnCall.callID,
		"name":       ev.fnCall.name,
		"is_error":   isErr,
		"result":     result,
	}

	if encoded, err := json.Marshal(out); err != nil || len(encoded) > geminiMaxToolResultBytes {
		out = map[string]any{
			"event_type": "function_result",
			"call_id":    ev.fnCall.callID,
			"name":       ev.fnCall.name,
			"is_error":   true,
			"result": map[string]any{
				"error": fmt.Sprintf("tool %q result exceeds maximum frame size (%d bytes)", ev.fnCall.name, geminiMaxFrameBytes),
			},
		}
	}

	if !isErr || ctx.Err() == nil {
		state.mu.Lock()
		state.executedCalls[callKey] = out
		state.mu.Unlock()
	}
	return out
}

func sendGeminiResultEvents(ctx context.Context, writeJSON func(context.Context, []byte) error, events []map[string]any) error {
	if len(events) == 1 {
		payload, err := json.Marshal(events[0])
		if err != nil {
			return err
		}
		return writeJSON(ctx, payload)
	}
	payload, err := json.Marshal(map[string]any{"events": events})
	if err == nil && len(payload) <= geminiMaxFrameBytes {
		return writeJSON(ctx, payload)
	}
	for _, ev := range events {
		single, err := json.Marshal(ev)
		if err != nil {
			return err
		}
		if err := writeJSON(ctx, single); err != nil {
			return err
		}
	}
	return nil
}

type parsedFunctionCall struct {
	callID    string
	name      string
	arguments map[string]any
}

type parsedServerEvent struct {
	seqNum int64
	fnCall *parsedFunctionCall
}

type parsedServerBatch struct {
	events               []parsedServerEvent
	completed            bool
	requiresReconnection bool
	yield                bool
}

type rawGeminiServerEvent struct {
	EventType string          `json:"event_type"`
	SeqNum    json.RawMessage `json:"seq_num"`
	CallID    string          `json:"call_id"`
	Name      string          `json:"name"`
	Arguments map[string]any  `json:"arguments"`
	Status    json.RawMessage `json:"status"`
	Error     *struct {
		Code    json.RawMessage `json:"code"`
		Status  string          `json:"status"`
		Message string          `json:"message"`
	} `json:"error"`
}

func parseGeminiServerBatch(data []byte) (*parsedServerBatch, error) {
	trimmed := bytes.TrimSpace(data)
	out := &parsedServerBatch{}
	if len(trimmed) == 0 {
		return out, nil
	}

	var wrapper struct {
		Events []rawGeminiServerEvent `json:"events"`
	}
	if err := json.Unmarshal(trimmed, &wrapper); err != nil {
		return nil, err
	}

	rawEvents := wrapper.Events
	if len(rawEvents) == 0 {
		var single rawGeminiServerEvent
		if err := json.Unmarshal(trimmed, &single); err != nil {
			return nil, err
		}
		if single.EventType == "" && single.Error != nil {
			single.EventType = "error"
		}
		rawEvents = []rawGeminiServerEvent{single}
	}

	for _, ev := range rawEvents {
		seqNum := parseProtoInt64(ev.SeqNum)
		switch ev.EventType {
		case "function_call":
			out.events = append(out.events, parsedServerEvent{
				seqNum: seqNum,
				fnCall: &parsedFunctionCall{
					callID:    ev.CallID,
					name:      ev.Name,
					arguments: ev.Arguments,
				},
			})
		case "interaction.completed", "interaction.cancelled":
			out.completed = true
		case "interaction.status_update":
			var statusStr string
			_ = json.Unmarshal(ev.Status, &statusStr)
			switch strings.ToLower(strings.TrimSpace(statusStr)) {
			case "completed", "failed", "cancelled":
				out.completed = true
			}
		case "interaction.requires_reconnection":
			out.requiresReconnection = true
		case "yield":
			out.yield = true
		case "error":
			msg := "server stream error"
			statusCode := http.StatusInternalServerError
			if ev.Error != nil {
				if ev.Error.Message != "" {
					msg = ev.Error.Message
				}
				statusCode = parseGeminiErrorStatus(ev.Error.Code, ev.Error.Status)
			}
			return nil, &geminiStreamError{StatusCode: statusCode, Message: msg}
		}
	}

	return out, nil
}

func parseProtoInt64(raw json.RawMessage) int64 {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || string(trimmed) == "null" {
		return 0
	}
	if trimmed[0] == '"' {
		var s string
		if err := json.Unmarshal(trimmed, &s); err == nil {
			if n, err := strconv.ParseInt(strings.TrimSpace(s), 10, 64); err == nil {
				return n
			}
		}
		return 0
	}
	var n int64
	_ = json.Unmarshal(trimmed, &n)
	return n
}

func parseGeminiErrorStatus(codeRaw json.RawMessage, statusStr string) int {
	for _, candidate := range []string{strings.Trim(strings.TrimSpace(string(codeRaw)), `"`), strings.TrimSpace(statusStr)} {
		if n, err := strconv.Atoi(candidate); err == nil && n >= 100 {
			return n
		}
		switch strings.ToUpper(candidate) {
		case "INVALID_ARGUMENT", "FAILED_PRECONDITION", "OUT_OF_RANGE":
			return http.StatusBadRequest
		case "UNAUTHENTICATED", "AUTHENTICATION_ERROR":
			return http.StatusUnauthorized
		case "PERMISSION_DENIED", "FORBIDDEN":
			return http.StatusForbidden
		case "NOT_FOUND":
			return http.StatusNotFound
		case "RESOURCE_EXHAUSTED", "TOO_MANY_REQUESTS":
			return http.StatusTooManyRequests
		case "UNAVAILABLE", "SERVICE_UNAVAILABLE":
			return http.StatusServiceUnavailable
		}
	}
	return http.StatusInternalServerError
}

func geminiStreamURL(baseURL string) (string, error) {
	full := strings.TrimRight(strings.TrimSpace(baseURL), "/") + geminiStreamPath
	u, err := url.Parse(full)
	if err != nil {
		return "", err
	}
	switch strings.ToLower(u.Scheme) {
	case "http", "ws":
		u.Scheme = "ws"
	case "https", "wss":
		u.Scheme = "wss"
	default:
		return "", fmt.Errorf("unsupported Gemini base URL scheme %q", u.Scheme)
	}
	if u.Host == "" {
		return "", fmt.Errorf("missing host in Gemini URL %q", full)
	}
	return u.String(), nil
}

func classifyDialError(resp *http.Response, err error) error {
	if resp == nil {
		return err
	}
	return &geminiStreamError{
		StatusCode: resp.StatusCode,
		Message:    fmt.Sprintf("websocket handshake failed: %s", resp.Status),
	}
}

func isGeminiNonRetryable(err error) bool {
	var streamErr *geminiStreamError
	return errors.As(err, &streamErr) && streamErr.nonRetryable()
}

func geminiBackoff(attempt int) time.Duration {
	shift := min(attempt, 5)
	return min(200*time.Millisecond*time.Duration(1<<shift), 30*time.Second)
}

func sleepContext(ctx context.Context, d time.Duration) error {
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-timer.C:
		return nil
	}
}
