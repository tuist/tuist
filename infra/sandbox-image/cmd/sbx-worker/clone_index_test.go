package main

import (
	"context"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// staleClone is a clone one commit behind next, with a setup script's edit.
func staleClone(t *testing.T) (base, repo, next string) {
	t.Helper()
	base = t.TempDir()
	repo = filepath.Join(base, "acme", "app")
	if err := os.MkdirAll(repo, 0o755); err != nil {
		t.Fatal(err)
	}
	gitIn(t, repo, "init", "-q")
	old := commitFiles(t, repo, map[string]string{"same": "same", "changes": "old", "edited": "committed"})
	next = commitFiles(t, repo, map[string]string{"changes": "new"})
	gitIn(t, repo, "checkout", "-q", "--detach", old)
	if err := os.WriteFile(filepath.Join(repo, "edited"), []byte("by the script"), 0o644); err != nil {
		t.Fatal(err)
	}
	// A copied tree does not have the timestamps its index recorded.
	copied := time.Now().Add(-time.Hour).Truncate(time.Second)
	for _, name := range []string{"same", ".git/config"} {
		if err := os.Chtimes(filepath.Join(repo, name), copied, copied); err != nil {
			t.Fatal(err)
		}
	}
	return base, repo, next
}

// The runner's reset after its cleaning writes only what changed, and drops a
// setup script's edits as it does without an index.
func TestCloneIndexReturnsAfterTheRunnerCleansTheClone(t *testing.T) {
	base, repo, next := staleClone(t)
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	before, err := os.Stat(filepath.Join(repo, "same"))
	if err != nil {
		t.Fatal(err)
	}
	kept := keepIndexes(context.Background(), logger, base, nil)
	if len(kept) != 1 {
		t.Fatalf("kept %d indexes", len(kept))
	}

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	done := make(chan struct{})
	go func() { defer close(done); kept[0].restore(ctx, logger) }()

	index, config := filepath.Join(repo, ".git", "index"), filepath.Join(repo, ".git", "config")
	content, err := os.ReadFile(config)
	if err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{config, index} {
		if err := os.Remove(path); err != nil {
			t.Fatal(err)
		}
	}
	// Not before the cleaning ends: the runner may still delete it.
	time.Sleep(20 * indexPollInterval)
	if _, err := os.Lstat(index); err == nil {
		t.Fatal("the index returned while the runner was cleaning")
	}
	if err := os.WriteFile(config, content, 0o644); err != nil {
		t.Fatal(err)
	}
	<-done
	if ctx.Err() != nil {
		t.Fatal("the index never returned")
	}

	gitIn(t, repo, "reset", "-q", "--hard", next)
	if after, err := os.Stat(filepath.Join(repo, "same")); err != nil || !after.ModTime().Equal(before.ModTime()) {
		t.Fatalf("an unchanged file was written again: %v", err)
	}
	if status := gitIn(t, repo, "status", "--porcelain"); status != "" {
		t.Fatalf("the session starts with changes:\n%s", status)
	}
	if left, _ := filepath.Glob(filepath.Join(base, ".sbx-index-*")); len(left) > 0 {
		t.Fatalf("left behind: %v", left)
	}
}

// A resumed sandbox's clone is the session's.
func TestCloneIndexIsLeftAloneAfterTheFirstSession(t *testing.T) {
	base, repo, _ := staleClone(t)
	if err := os.Mkdir(filepath.Join(base, "_sessions"), 0o700); err != nil {
		t.Fatal(err)
	}
	if kept := keepIndexes(context.Background(), slog.New(slog.NewTextHandler(io.Discard, nil)), base, nil); len(kept) != 0 {
		t.Fatalf("kept %d indexes", len(kept))
	}
	if content, _ := os.ReadFile(filepath.Join(repo, "edited")); string(content) != "by the script" {
		t.Fatalf("a session's edit changed: %q", content)
	}
}

// The runner's reset would delete a new file that a setup script staged.
func TestCloneIndexIsNotKeptWithStagedChanges(t *testing.T) {
	base, repo, _ := staleClone(t)
	if err := os.WriteFile(filepath.Join(repo, "added"), []byte("by the script"), 0o644); err != nil {
		t.Fatal(err)
	}
	gitIn(t, repo, "add", "added")
	if kept := keepIndexes(context.Background(), slog.New(slog.NewTextHandler(io.Discard, nil)), base, nil); len(kept) != 0 {
		t.Fatalf("kept %d indexes", len(kept))
	}
}

// Reading every file would wait on a disk that is still loading.
func TestCloneIndexIsNotKeptWhileTheDisksLoad(t *testing.T) {
	base, _, _ := staleClone(t)
	t.Setenv(disksLoadingEnv, "1")
	if kept := keepIndexes(context.Background(), slog.New(slog.NewTextHandler(io.Discard, nil)), base, nil); len(kept) != 0 {
		t.Fatalf("kept %d indexes", len(kept))
	}
}
