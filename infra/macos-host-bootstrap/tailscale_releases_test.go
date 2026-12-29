package bootstrap

import (
	"os"
	"path/filepath"
	"testing"
)

func TestLoadTailscaleReleases(t *testing.T) {
	// An operator image from before the per-version layout has no directory,
	// and must still start: its fleet runs the default tarball.
	releases, err := LoadTailscaleReleases(filepath.Join(t.TempDir(), "missing"))
	if err != nil || len(releases) != 0 {
		t.Fatalf("missing directory: releases = %q, err = %v", releases, err)
	}

	dir := t.TempDir()
	for version, body := range map[string]string{"1.96.5": "old", "1.106.4": "new"} {
		if err := os.MkdirAll(filepath.Join(dir, version), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, version, TailscaleReleaseFile), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	releases, err = LoadTailscaleReleases(dir)
	if err != nil {
		t.Fatal(err)
	}
	if len(releases) != 2 || string(releases["1.96.5"]) != "old" || string(releases["1.106.4"]) != "new" {
		t.Errorf("releases = %q", releases)
	}

	if err := os.MkdirAll(filepath.Join(dir, "v1.106.4"), 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := LoadTailscaleReleases(dir); err == nil {
		t.Error("a directory that is not a version was skipped instead of refused")
	}
}
