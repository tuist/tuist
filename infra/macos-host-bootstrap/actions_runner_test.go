package bootstrap

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestActionsRunnerInstallChecksTheArchive(t *testing.T) {
	var archive bytes.Buffer
	gz := gzip.NewWriter(&archive)
	tw := tar.NewWriter(gz)
	body := []byte("#!/bin/sh\necho \"ran $(basename \"$0\")\"\n")
	for _, name := range []string{"config.sh", "svc.sh"} {
		if err := tw.WriteHeader(&tar.Header{Name: name, Mode: 0o755, Size: int64(len(body))}); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write(body); err != nil {
			t.Fatal(err)
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := gz.Close(); err != nil {
		t.Fatal(err)
	}
	sum := sha256.Sum256(archive.Bytes())

	for _, tc := range []struct {
		name      string
		sha256    string
		installed bool
	}{
		{"matching", hex.EncodeToString(sum[:]), true},
		{"mismatching", strings.Repeat("0", 64), false},
	} {
		// bash for loginShells' /bin/sh: the script needs pipefail, which dash lacks.
		for _, shell := range append([]string{"bash"}, loginShells(t)[1:]...) {
			t.Run(tc.name+" "+filepath.Base(shell), func(t *testing.T) {
				dir := t.TempDir()
				served := filepath.Join(dir, "served.tar.gz")
				if err := os.WriteFile(served, archive.Bytes(), 0o600); err != nil {
					t.Fatal(err)
				}
				bin := filepath.Join(dir, "bin")
				if err := os.Mkdir(bin, 0o755); err != nil {
					t.Fatal(err)
				}
				for name, stub := range map[string]string{
					"curl":      `while [ $# -gt 0 ]; do if [ "$1" = -o ]; then out=$2; fi; shift; done; cp "$SERVED" "$out"`,
					"sudo":      `if [ "$1" = chown ]; then exit 0; fi; exec "$@"`,
					"launchctl": `exit 0`,
				} {
					if err := os.WriteFile(filepath.Join(bin, name), []byte("#!/bin/sh\n"+stub+"\n"), 0o755); err != nil {
						t.Fatal(err)
					}
				}

				runnerDir := filepath.Join(dir, "actions-runner")
				// The script downloads to /tmp under the version's name.
				version := fmt.Sprintf("0.0.0-%d", time.Now().UnixNano())
				script := renderActionsRunnerInstallScript(runnerDir, "root", "builder-1", GHActionsRunnerConfig{
					GHOrg:           "tuist",
					GHRunnerLabels:  "self-hosted,macos",
					GHRunnerVersion: version,
					GHRunnerSHA256:  tc.sha256,
				})
				cmd := exec.Command(shell, "-c", script)
				cmd.Env = append(os.Environ(), "PATH="+bin+":"+os.Getenv("PATH"), "SERVED="+served)
				cmd.Stdin = strings.NewReader("token")
				out, err := cmd.CombinedOutput()

				if (err == nil) != tc.installed {
					t.Fatalf("script error = %v, want installed = %v\n%s", err, tc.installed, out)
				}
				if got := strings.Contains(string(out), "ran config.sh"); got != tc.installed {
					t.Fatalf("archive's config.sh ran = %v, want %v\n%s", got, tc.installed, out)
				}
				if _, err := os.Stat(filepath.Join(runnerDir, "config.sh")); (err == nil) != tc.installed {
					t.Fatalf("archive unpacked = %v, want %v", err == nil, tc.installed)
				}
			})
		}
	}
}
