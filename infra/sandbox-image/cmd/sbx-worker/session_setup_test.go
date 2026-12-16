package main

import (
	"context"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestSessionSetupRunsTheScriptOnceInTheCheckoutWithoutSessionCredentials(t *testing.T) {
	home, dir := t.TempDir(), t.TempDir()
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	environ := []string{
		"PATH=" + os.Getenv("PATH"),
		"HOME=" + home,
		"TUIST_URL=https://tuist.dev",
		"TUIST_OIDC_TOKEN=secret-oidc",
		"CLAUDE_CODE_SESSION_ACCESS_TOKEN=sk-ant-cc-secret",
		setupScriptEnv + `=pwd > ran; echo "count" >> runs; env > env.txt; echo setup-output`,
	}

	runSessionSetup(context.Background(), logger, environ, home, dir, time.Minute)
	runSessionSetup(context.Background(), logger, environ, home, dir, time.Minute)

	runs, _ := os.ReadFile(filepath.Join(dir, "runs"))
	if strings.Count(string(runs), "count") != 1 {
		t.Fatalf("script ran %q, want once", runs)
	}
	ran, _ := os.ReadFile(filepath.Join(dir, "ran"))
	if got, _ := filepath.EvalSymlinks(strings.TrimSpace(string(ran))); got != mustEval(t, dir) {
		t.Fatalf("script ran in %q, want %q", ran, dir)
	}
	env, _ := os.ReadFile(filepath.Join(dir, "env.txt"))
	for _, secret := range []string{"secret-oidc", "sk-ant-cc-secret", setupScriptEnv} {
		if strings.Contains(string(env), secret) {
			t.Fatalf("script environment holds %s", secret)
		}
	}
	if !strings.Contains(string(env), "TUIST_URL=https://tuist.dev") {
		t.Fatalf("script environment lacks the Tuist URL: %s", env)
	}
	log, _ := os.ReadFile(filepath.Join(home, setupLogName))
	if !strings.Contains(string(log), "setup-output") {
		t.Fatalf("log = %q", log)
	}
}

func TestSessionSetupSkipsWithoutAScriptOrWhenTheSnapshotAlreadyRanIt(t *testing.T) {
	home, dir := t.TempDir(), t.TempDir()
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	runSessionSetup(context.Background(), logger, []string{"PATH=" + os.Getenv("PATH")}, home, dir, time.Minute)
	if _, err := os.Stat(filepath.Join(home, setupLogName)); err == nil {
		t.Fatal("a session without a script wrote a setup log")
	}

	// A sandbox booted from a snapshot holds the builder's log.
	if err := os.WriteFile(filepath.Join(home, setupLogName), []byte("builder\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	runSessionSetup(context.Background(), logger, []string{"PATH=" + os.Getenv("PATH"), setupScriptEnv + "=touch ran"}, home, dir, time.Minute)
	if _, err := os.Stat(filepath.Join(dir, "ran")); err == nil {
		t.Fatal("the script ran again in a sandbox that already had it")
	}
}

func TestSessionSetupStopsAScriptPastItsTimeoutAndItsChildren(t *testing.T) {
	home, dir := t.TempDir(), t.TempDir()
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	start := time.Now()
	runSessionSetup(context.Background(), logger,
		[]string{"PATH=" + os.Getenv("PATH"), setupScriptEnv + "=sleep 30 & sleep 30"}, home, dir, 200*time.Millisecond)
	if elapsed := time.Since(start); elapsed > 10*time.Second {
		t.Fatalf("setup took %s past its timeout", elapsed)
	}
	log, _ := os.ReadFile(filepath.Join(home, setupLogName))
	if !strings.Contains(string(log), "stopped after") {
		t.Fatalf("log = %q", log)
	}
}

func TestSessionEnvironmentDropsTheSetupScript(t *testing.T) {
	env := sessionEnvironment([]string{"PATH=/usr/bin", setupScriptEnv + "=make"})
	for _, kv := range env {
		if strings.HasPrefix(kv, setupScriptEnv) {
			t.Fatalf("env = %q", env)
		}
	}
}

func mustEval(t *testing.T, path string) string {
	t.Helper()
	resolved, err := filepath.EvalSymlinks(path)
	if err != nil {
		t.Fatal(err)
	}
	return resolved
}
