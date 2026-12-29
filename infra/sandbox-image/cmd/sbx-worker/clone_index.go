package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

// With --use-anthropic-git-proxy the runner strips a clone's .git before it
// fetches, so no session's Git configuration reaches the next. That deletes
// the index too, and without one its hard reset to the fetched commit writes
// every file again: 1.8 s instead of 0.12 s on tuist/tuist's 32,000 files
// (measured on 16 cores, 2026-12), and files the new commit deleted stay as
// untracked. The worker therefore keeps a link to the index and puts it back
// once the runner has cleaned .git, while it still fetches. The cleaning
// itself stays whole.
//
// This relies on the order of the runner's steps (it writes .git/config last,
// Claude Code 2.1.311), which it does not document: check it when bumping
// claudeCodeVersion. An index put back too late, or never, only costs the
// session the full reset.

const indexPollInterval = 5 * time.Millisecond

// disksLoadingEnv is sandboxd's protocol.DisksLoadingEnv: the disks still
// arrive from an archive.
const disksLoadingEnv = "SBX_DISKS_LOADING"

type keptIndex struct {
	gitDir, saved string
	// config is .git/config's modification time before the runner replaces it.
	config time.Time
}

// keepIndexes links aside the index of every clone the runner may use. Only
// for a sandbox's first runner: with an index its reset deletes new files that
// were staged, and a later one finds a session's. The runner creates _sessions
// before it touches a clone.
//
// Not while the disks still load either: the refresh reads every file, about
// 670 MiB with the reset on tuist/tuist against 255 MiB for the full reset
// alone, and took 13 to 17 s in production (2026-12).
func keepIndexes(ctx context.Context, logger *slog.Logger, baseDir string, credential *syscall.Credential) []keptIndex {
	if _, err := os.Lstat(filepath.Join(baseDir, "_sessions")); !errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if os.Getenv(disksLoadingEnv) != "" {
		logger.Info("clone index not kept: the disks are still loading")
		return nil
	}
	gitDirs, _ := filepath.Glob(filepath.Join(baseDir, "*", "*", ".git"))
	var kept []keptIndex
	for _, gitDir := range gitDirs {
		start := time.Now()
		index, err := keepIndex(ctx, baseDir, gitDir, credential)
		if err != nil {
			logger.Warn("clone index not kept", slog.Any("error", err), slog.Duration("duration", time.Since(start)))
			continue
		}
		logger.Info("clone index kept", slog.Duration("duration", time.Since(start)))
		kept = append(kept, index)
	}
	return kept
}

func keepIndex(ctx context.Context, baseDir, gitDir string, credential *syscall.Credential) (keptIndex, error) {
	index := filepath.Join(gitDir, "index")
	if info, err := os.Lstat(index); err != nil {
		return keptIndex{}, err
	} else if !info.Mode().IsRegular() {
		return keptIndex{}, errors.New("index is not a regular file")
	}
	// The cleaning removes what these need, and Git fails on a split index
	// without its shared part.
	if shared, _ := filepath.Glob(filepath.Join(gitDir, "sharedindex.*")); len(shared) > 0 {
		return keptIndex{}, errors.New("split index")
	}
	if _, err := os.Lstat(filepath.Join(gitDir, "info", "sparse-checkout")); err == nil {
		return keptIndex{}, errors.New("sparse checkout")
	}

	ctx, cancel := context.WithTimeout(ctx, time.Minute)
	defer cancel()
	repo := &sessionCheckout{path: filepath.Dir(gitDir), credential: credential}
	// A setup script may have staged new files; see keepIndexes.
	if err := repo.git(ctx, repo.path, nil, io.Discard, "diff", "--cached", "--quiet", "HEAD"); err != nil {
		return keptIndex{}, fmt.Errorf("staged changes: %w", err)
	}
	// The runner's reset writes every file whose timestamp the index does not
	// have, and a copied clone's differ. The refresh compares their contents
	// instead; it fails when a file was edited, which the reset then restores.
	_ = repo.git(ctx, repo.path, nil, io.Discard, "-c", "core.checkStat=minimal", "-c", "core.trustctime=false", "update-index", "-q", "--refresh")

	config, err := os.Lstat(filepath.Join(gitDir, "config"))
	if err != nil {
		return keptIndex{}, err
	}
	name := strings.ReplaceAll(strings.TrimPrefix(repo.path, baseDir+"/"), "/", "-")
	saved := filepath.Join(baseDir, ".sbx-index-"+name)
	_ = os.Remove(saved)
	if err := os.Link(index, saved); err != nil {
		return keptIndex{}, err
	}
	return keptIndex{gitDir: gitDir, saved: saved, config: config.ModTime()}, nil
}

// restore waits for the runner to replace .git/config, the last step of its
// cleaning, and links the index back, once. The link appears whole and never
// replaces an index that is already there; a Git command writing its own
// renames it over this one.
func (k keptIndex) restore(ctx context.Context, logger *slog.Logger) {
	defer os.Remove(k.saved)
	ticker := time.NewTicker(indexPollInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
		config, err := os.Lstat(filepath.Join(k.gitDir, "config"))
		if err != nil || config.ModTime().Equal(k.config) {
			continue
		}
		if err := os.Link(k.saved, filepath.Join(k.gitDir, "index")); err != nil {
			logger.Warn("clone index not restored", slog.Any("error", err))
			return
		}
		logger.Info("clone index restored")
		return
	}
}
