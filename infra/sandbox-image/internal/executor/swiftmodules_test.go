package executor

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func TestSwiftCompileModulesAreReadFromItsCommand(t *testing.T) {
	dir := t.TempDir()
	outside := filepath.Join(t.TempDir(), "outside.swift")
	for p, content := range map[string]string{
		filepath.Join(dir, "work/a.swift"): "import Foundation\n@testable import Model1\npublic import struct SwiftUI.Color\n// import Commented\nlet s = \"import Quoted\"\n",
		filepath.Join(dir, "work/b.swift"): "@_implementationOnly import CoreData\n  import Foundation\nimportant()\n",
		filepath.Join(dir, "work/params"):  "-target\narm64-apple-macos27.2\n-module-cache-path\nout/cache\n-Xcc\n-DDEBUG=1\n'-Onone'\nb.swift\n",
		outside:                            "import Security\n",
	} {
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink(outside, filepath.Join(dir, "work/link.swift")); err != nil {
		t.Fatal(err)
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()

	m, ok := parseSwiftModules(root, "work", []string{"tools/worker", "swiftc", "a.swift", "link.swift", "@params"})
	if !ok || m.cache != "out/cache" {
		t.Fatalf("parsed %+v, %v", m, ok)
	}
	if want := []string{"CoreData", "Foundation", "Model1", "SwiftUI"}; !slices.Equal(m.imports, want) {
		t.Errorf("imports %v; want %v", m.imports, want)
	}
	if want := []string{"-target", "arm64-apple-macos27.2", "-Xcc", "-DDEBUG=1", "-Onone"}; !slices.Equal(m.flags, want) {
		t.Errorf("flags %v; want %v", m.flags, want)
	}

	// The seed is built with these flags, so nothing that names a file, loads
	// code or adds a search path may be among them.
	base := []string{"swiftc", "-target", "arm64-apple-macos27.2", "-module-cache-path", "cache", "a.swift"}
	m, ok = parseSwiftModules(root, "work", append(slices.Clone(base),
		"-load-plugin-executable", "evil", "-plugin-path", "evil", "-I", "evil", "-Fevil", "-vfsoverlay", "evil",
		"-Xcc", "-Ievil", "-Xcc", "-fmodule-map-file=evil", "-Xcc", "-DX=\"a b\"", "-Xcc", "-includeevil", "-Xfrontend", "-g", "-tools-directory", "evil"))
	if want := []string{"-target", "arm64-apple-macos27.2"}; !ok || !slices.Equal(m.flags, want) {
		t.Errorf("flags %v, %v; want only %v", m.flags, ok, want)
	}

	for name, args := range map[string][]string{
		"another command":       {"clang", "-target", "arm64-apple-macos27.2", "-module-cache-path", "cache", "a.swift"},
		"an absolute cache":     {"swiftc", "-target", "arm64-apple-macos27.2", "-module-cache-path", "/tmp/cache", "a.swift"},
		"a cache above":         {"swiftc", "-target", "arm64-apple-macos27.2", "-module-cache-path", "../cache", "a.swift"},
		"an option as a target": {"swiftc", "-target", "-load-plugin-library", "-module-cache-path", "cache", "a.swift"},
		"no cache":              {"swiftc", "-target", "arm64-apple-macos27.2", "a.swift"},
	} {
		if m, ok := parseSwiftModules(root, "work", args); ok {
			t.Errorf("%s: parsed %+v", name, m)
		}
	}
}
