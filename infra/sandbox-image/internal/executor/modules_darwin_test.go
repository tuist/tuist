//go:build darwin

package executor

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	worker "github.com/tuist/tuist/infra/sandbox-image/internal/reapi"
)

// TestDarwinSwiftModuleSeeds pins that a Swift compile starts with the SDK's
// modules and that nothing an action writes reaches a later one through them.
// Runs like TestDarwinConfinementAcceptance.
func TestDarwinSwiftModuleSeeds(t *testing.T) {
	if os.Getenv("TUIST_RBE_DARWIN_ACCEPTANCE") != "1" || os.Geteuid() != 0 {
		t.Skip("requires root in a disposable macOS VM")
	}
	_ = os.Remove(darwinDrain)
	if err := os.RemoveAll(darwinModules); err != nil {
		t.Fatal(err)
	}
	apps, _ := filepath.Glob("/Applications/Xcode_*.app")
	if len(apps) == 0 {
		t.Skip("no versioned Xcode")
	}
	version := strings.TrimSuffix(strings.TrimPrefix(filepath.Base(apps[len(apps)-1]), "Xcode_"), ".app")

	// compile runs script as `tool swiftc ...`, the way rules_swift's worker
	// runs a compile, after prepare laid out more of the input root.
	compile := func(t *testing.T, script, cache string, prepare func(root string)) string {
		t.Helper()
		_, resp, cas, finish := runProbe(t, "", nil, func(w *worker.Worker) {
			start := w.Start
			w.Start = func(cmd *exec.Cmd) error {
				for name, content := range map[string]string{"tool": "#!/bin/sh\nset -e\n" + script, "a.swift": "import Foundation\npublic let now = Date()\n"} {
					if err := os.WriteFile(filepath.Join(w.Root, name), []byte(content), 0o755); err != nil {
						return err
					}
				}
				if prepare != nil {
					prepare(w.Root)
				}
				cmd.Path = filepath.Join(w.Root, "tool")
				cmd.Args = []string{"tool", "swiftc", "-target", "arm64-apple-macos15.0", "-gline-tables-only", "-Xfrontend", "-no-clang-module-breadcrumbs", "-Xcc", "-DDEBUG=1", "-module-cache-path", cache, "a.swift"}
				cmd.Env = append(cmd.Env, "XCODE_VERSION_OVERRIDE="+version, "APPLE_SDK_PLATFORM=MacOSX")
				return start(cmd)
			}
		})
		stdout, stderr := cas.blob(resp.GetResult().GetStdoutDigest()), cas.blob(resp.GetResult().GetStderrDigest())
		if err := finish(); err != nil {
			t.Fatalf("cleanup: %v", err)
		}
		if resp.GetStatus().GetCode() != 0 || resp.GetResult().GetExitCode() != 0 {
			t.Fatalf("status %v, exit %d:\n%s%s", resp.GetStatus(), resp.GetResult().GetExitCode(), stdout, stderr)
		}
		return stdout
	}
	const list = `modules() { find cache -type f \( -name '*.pcm' -o -name '*.swiftmodule' \) | sort | xargs shasum; }
modules > before; test -s before
`
	const build = `xcrun "$@" -sdk "$SDKROOT" -emit-object -o a.o
modules > after; diff before after; cat before
`
	first := compile(t, list+build, "cache", nil)
	if second := compile(t, list+build, "cache", nil); second != first {
		t.Fatalf("a later action started with other modules:\n%s\nfirst:\n%s", second, first)
	}

	t.Run("keeps an action's changes from later ones", func(t *testing.T) {
		compile(t, list+`for f in $(find cache -type f); do echo poison > "$f"; done; echo poison > cache/planted`, "cache", nil)
		if got := compile(t, list+"test ! -e cache/planted\n"+build, "cache", nil); got != first {
			t.Fatalf("an action changed a later one's modules:\n%s\nfirst:\n%s", got, first)
		}
	})
	t.Run("hides the kept modules", func(t *testing.T) {
		compile(t, "! ls "+darwinModules+" 2>/dev/null", "cache", nil)
	})
	t.Run("leaves a cache among the inputs alone", func(t *testing.T) {
		compile(t, `test "$(ls planted-cache)" = input`, "planted-cache", func(root string) {
			if err := os.Mkdir(filepath.Join(root, "planted-cache"), 0o755); err != nil {
				t.Error(err)
			}
			if err := os.WriteFile(filepath.Join(root, "planted-cache/input"), nil, 0o644); err != nil {
				t.Error(err)
			}
		})
	})
	t.Run("follows no link among the inputs", func(t *testing.T) {
		compile(t, "test ! -e real/cache", "link/cache", func(root string) {
			if err := os.Mkdir(filepath.Join(root, "real"), 0o755); err != nil {
				t.Error(err)
			}
			if err := os.Symlink("real", filepath.Join(root, "link")); err != nil {
				t.Error(err)
			}
		})
	})
	t.Run("refuses a directory whose executor died", func(t *testing.T) {
		defer os.Remove(darwinDrain)
		home := filepath.Join(darwinActions, "0")
		if err := os.Mkdir(home, 0o700); err != nil {
			t.Fatal(err)
		}
		defer os.Remove(home)
		if _, err := confine(&worker.Worker{}, request{}); err == nil {
			t.Fatal("an abandoned directory was reused")
		}
		if _, err := os.Stat(darwinDrain); err != nil {
			t.Fatal("the VM was not drained")
		}
	})
}
