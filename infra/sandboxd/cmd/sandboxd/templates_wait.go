package main

import (
	"context"
	"errors"
	"log/slog"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/template"
)

// templateWaitTimeout stays under the chart's liveness probe (first probe at
// 30 s, killed after three 30 s failures, about 90 s), which cannot pass
// before the metrics server starts. In production the installer seeded a
// fresh node about 40 s after the daemon's Pod started.
const (
	templateWaitTimeout  = 75 * time.Second
	templateWaitInterval = 2 * time.Second
)

var errNoTemplates = errors.New("no templates appeared")

// waitForTemplates lists the store until it holds a template, the timeout
// passes or ctx ends. A listing error ends the wait at once: it is not the
// installer being late.
func waitForTemplates(ctx context.Context, logger *slog.Logger, store *template.Store, timeout, interval time.Duration) ([]template.Template, error) {
	deadline := time.Now().Add(timeout)
	logged := false
	for {
		templates, err := store.List()
		if err != nil || len(templates) > 0 {
			if err == nil && logged {
				logger.Info("templates arrived", "dir", store.Dir)
			}
			return templates, err
		}
		if !time.Now().Before(deadline) {
			return nil, errNoTemplates
		}
		if !logged {
			logger.Info("waiting for the template installer", "dir", store.Dir, "timeout", timeout)
			logged = true
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(interval):
		}
	}
}
