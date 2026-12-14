package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

// A new sandbox of a repository without a snapshot gets the environment's
// setup script in SBX_CLAUDE_CODE_SETUP_SCRIPT. The session wrapper runs it
// once, in the session's checkout, before Claude Code starts, so the first
// sessions of a repository are set up like the ones a snapshot boots later.
const (
	setupScriptEnv = "SBX_CLAUDE_CODE_SETUP_SCRIPT"
	// The builder writes the same log, so a sandbox booted from a snapshot
	// already holds it and never runs the script again; neither does a
	// resumed or requeued session of a sandbox that ran it.
	setupLogName = ".claude-code-setup.log"
	// The runner releases a session whose child has not initialized within
	// its startup timeout (15 minutes by default, counted after the clone).
	setupTimeout = 10 * time.Minute
)

// runSessionSetup runs the setup script, if any and not run yet, with its
// output only in the log: the wrapper's stdout and stdin belong to the
// runner. A failed or timed-out script is logged and the session starts
// anyway, without what the script did not finish.
func runSessionSetup(ctx context.Context, logger *slog.Logger, environ []string, home, dir string, timeout time.Duration) {
	script := ""
	for _, kv := range environ {
		if value, ok := strings.CutPrefix(kv, setupScriptEnv+"="); ok {
			script = value
		}
	}
	if strings.TrimSpace(script) == "" || home == "" {
		return
	}
	logPath := filepath.Join(home, setupLogName)
	log, err := os.OpenFile(logPath, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644)
	if err != nil {
		if !errors.Is(err, os.ErrExist) {
			logger.Warn("setup script log unavailable", slog.Any("error", err))
		}
		return
	}
	defer log.Close()

	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/bin/bash", "-l", "-c", script, "setup")
	cmd.Dir = dir
	cmd.Env = setupEnvironment(environ)
	cmd.Stdout = log
	cmd.Stderr = log
	// Its own process group, so a timeout stops everything it started.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
	cmd.WaitDelay = 5 * time.Second

	start := time.Now()
	err = cmd.Run()
	duration := time.Since(start)
	switch {
	case err == nil:
		logger.Info("setup script finished", slog.Duration("duration", duration))
	case ctx.Err() != nil:
		fmt.Fprintf(log, "\nsetup script stopped after %s\n", timeout)
		logger.Warn("setup script timed out", slog.Duration("duration", duration))
	default:
		fmt.Fprintf(log, "\nsetup script failed: %v\n", err)
		logger.Warn("setup script failed", slog.Any("error", err), slog.Duration("duration", duration))
	}
}

// setupEnvironment is the session's environment without its credentials or
// the runner's control variables, like the builder's: the script then behaves
// the same in both, and nothing it writes holds a session credential.
func setupEnvironment(environ []string) []string {
	var env []string
	for _, kv := range environ {
		key, _, _ := strings.Cut(kv, "=")
		switch {
		case key == setupScriptEnv, key == "TUIST_OIDC_TOKEN",
			strings.HasPrefix(key, "CLAUDE_"), strings.HasPrefix(key, "ANTHROPIC_"),
			strings.HasPrefix(key, "SELF_HOSTED_RUNNER_"):
			continue
		}
		env = append(env, kv)
	}
	return env
}
