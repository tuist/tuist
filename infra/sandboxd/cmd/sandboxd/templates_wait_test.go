package main

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/template"
)

func TestWaitForTemplatesWaitsForTheInstaller(t *testing.T) {
	store := &template.Store{Dir: filepath.Join(t.TempDir(), "templates")}
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))

	go func() {
		time.Sleep(50 * time.Millisecond)
		dir := filepath.Join(store.Dir, "default", "sha-1")
		_ = os.MkdirAll(dir, 0o755)
		_ = os.WriteFile(filepath.Join(dir, "rootfs.ext4"), nil, 0o644)
		_ = os.WriteFile(filepath.Join(dir, "vmlinux"), nil, 0o644)
	}()

	templates, err := waitForTemplates(context.Background(), logger, store, 5*time.Second, 10*time.Millisecond)
	if err != nil {
		t.Fatalf("waitForTemplates: %v", err)
	}
	if len(templates) != 1 || templates[0].Tag != "sha-1" {
		t.Fatalf("templates = %+v, want default/sha-1", templates)
	}
}

func TestWaitForTemplatesGivesUp(t *testing.T) {
	store := &template.Store{Dir: filepath.Join(t.TempDir(), "templates")}
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))

	if _, err := waitForTemplates(context.Background(), logger, store, 30*time.Millisecond, 10*time.Millisecond); !errors.Is(err, errNoTemplates) {
		t.Fatalf("err = %v, want errNoTemplates", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := waitForTemplates(ctx, logger, store, time.Minute, time.Minute); !errors.Is(err, context.Canceled) {
		t.Fatalf("err = %v, want context.Canceled", err)
	}
}
