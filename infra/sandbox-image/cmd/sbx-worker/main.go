// sbx-worker services one already-claimed Managed Agents work item inside the
// guest with the Anthropic SDK's EnvironmentWorker. sandboxd starts it with
// the ANTHROPIC_* variables of the item and reads its exit code. Started with
// SBX_CLAUDE_CODE_WORK_ORDER instead, it runs a Claude Code self-hosted runner
// for one cloud session (claude_code.go), and that runner starts it again as
// the session wrapper (CLAUDE_RUNNER_CLAUDE_BIN set).
package main

import (
	"context"
	"errors"
	"log/slog"
	"os"
	"os/signal"
	"syscall"
	"time"

	anthropic "github.com/anthropics/anthropic-sdk-go/v2"
	"github.com/anthropics/anthropic-sdk-go/v2/lib/environments"
	"github.com/anthropics/anthropic-sdk-go/v2/option"

	"github.com/tuist/tuist/infra/sandbox-image/internal/guest"
)

const defaultMaxIdle = 30 * time.Second

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stderr, nil))
	slog.SetDefault(logger)
	os.Exit(run(logger))
}

func run(logger *slog.Logger) int {
	// The Claude Code runner starts this binary as its session wrapper.
	if claudeBin := os.Getenv("CLAUDE_RUNNER_CLAUDE_BIN"); claudeBin != "" && os.Getenv(claudeCodeWorkOrderEnv) == "" {
		dir, _ := os.Getwd()
		home, _ := os.UserHomeDir()
		runSessionSetup(context.Background(), logger, os.Environ(), home, dir, setupTimeout)
		err := execSession(claudeBin, os.Args[1:])
		logger.Error("claude code session failed to start", slog.Any("error", err))
		return 1
	}
	workdir := os.Getenv("SBX_WORKDIR")
	if workdir == "" {
		workdir = guest.WorkspaceMount
	}
	if workOrder := os.Getenv(claudeCodeWorkOrderEnv); workOrder != "" {
		ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
		defer stop()
		return runClaudeCode(ctx, logger, workdir, workOrder)
	}
	if os.Getenv(geminiInteractionIDEnv) != "" {
		ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
		defer stop()
		return runGemini(ctx, logger, workdir)
	}
	maxIdle := defaultMaxIdle
	if raw := os.Getenv("SBX_MAX_IDLE"); raw != "" {
		parsed, err := time.ParseDuration(raw)
		if err != nil {
			logger.Error("invalid SBX_MAX_IDLE", slog.String("value", raw), slog.Any("error", err))
			return 1
		}
		maxIdle = parsed
	}
	environmentKey := os.Getenv("ANTHROPIC_ENVIRONMENT_KEY")
	if environmentKey == "" {
		logger.Error("ANTHROPIC_ENVIRONMENT_KEY is not set")
		return 1
	}
	hostname, err := os.Hostname()
	if err != nil {
		hostname = "sandbox"
	}
	logger = logger.With(
		slog.String("session_id", os.Getenv("ANTHROPIC_SESSION_ID")),
		slog.String("work_id", os.Getenv("ANTHROPIC_WORK_ID")),
		slog.String("environment_id", os.Getenv("ANTHROPIC_ENVIRONMENT_ID")))

	// NewClient reads ANTHROPIC_BASE_URL itself; the environment key is the
	// bearer credential for every call the worker makes.
	client := anthropic.NewClient(option.WithAuthToken(environmentKey))
	worker := environments.NewEnvironmentWorker(client, environments.EnvironmentWorkerOptions{
		EnvironmentKey: environmentKey,
		WorkerID:       hostname,
		Workdir:        workdir,
		MaxIdle:        &maxIdle,
		Logger:         logger,
	})

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()

	logger.Info("worker starting",
		slog.String("workdir", workdir),
		slog.Duration("max_idle", maxIdle),
		slog.String("worker_id", hostname),
		slog.Bool("base_url_override", os.Getenv("ANTHROPIC_BASE_URL") != ""))
	start := time.Now()
	// The session, work item and secret come from the ANTHROPIC_* variables
	// HandleItem falls back to when the options are empty.
	err = worker.HandleItem(ctx, environments.HandleItemOptions{})
	duration := time.Since(start)
	switch {
	case ctx.Err() != nil && (err == nil || errors.Is(err, context.Canceled)):
		// A stop_worker from sandboxd, not a failure. HandleItem returns nil
		// when ctx is cancelled.
		logger.Info("worker stopped by signal", slog.Duration("duration", duration))
		return 0
	case err == nil:
		// A clean end, an idle timeout, a session termination or a lost lease,
		// including a claim that never succeeded (the SDK gives up after 5
		// minutes and logs "lease assumed lost" at Error level). Exit 0 means
		// done or released, not served.
		logger.Info("worker finished", slog.Duration("duration", duration))
		return 0
	default:
		logger.Error("worker failed", slog.Duration("duration", duration), slog.Any("error", err))
		return 1
	}
}
