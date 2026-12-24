package executor

import (
	"bufio"
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"io"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
)

// swiftModules is what a Swift compile says about the SDK modules it will
// build into its module cache: enough to build the same ones without reading
// anything else of the action's (seedSwiftModules in modules_darwin.go).
type swiftModules struct {
	// cache is the compile's -module-cache-path, relative to its directory.
	cache string
	// flags are the compile's arguments that decide which variant of a
	// module it accepts, each matching swiftModuleFlags or swiftClangFlags.
	flags []string
	// imports are the modules its sources import, sorted.
	imports []string
}

const (
	maxSwiftParams  = 4 << 20
	maxSwiftSources = 16 << 20
)

var (
	swiftModuleFlags = regexp.MustCompile(`^(-g|-gnone|-gline-tables-only|-gdwarf-types|-O|-Onone|-Osize|-Ounchecked|-application-extension|-cxx-interoperability-mode=[a-z0-9.-]+)$`)
	// Arguments passed on to Clang with -Xcc. Macros are part of a module's
	// identity, so a module built with one is only ever found by a compile
	// that sets the same one.
	swiftClangFlags = regexp.MustCompile(`^(-D[A-Za-z_][A-Za-z0-9_]*(=[A-Za-z0-9_.]*)?|-O[0-3sz]?|-std=[a-z0-9+]+)$`)
	swiftValue      = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]*$`)
	swiftImport     = regexp.MustCompile(`^\s*(?:@[A-Za-z_]\w*(?:\([^)]*\))?\s+)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+(?:(?:struct|class|enum|protocol|typealias|func|let|var|actor)\s+)?([A-Za-z_]\w*)`)
)

// parseSwiftModules reads a command that runs swiftc, directly or through
// rules_swift's worker or xcrun, in dir below root. It reports false for any
// other command and for a compile whose cache is not in the input root.
func parseSwiftModules(root *os.Root, dir string, args []string) (swiftModules, bool) {
	var m swiftModules
	start := -1
	for i, a := range args[:min(len(args), 3)] {
		if path.Base(a) == "swiftc" {
			start = i + 1
			break
		}
	}
	if start < 0 {
		return m, false
	}
	var expanded []string
	for _, a := range args[start:] {
		file, ok := strings.CutPrefix(a, "@")
		if !ok {
			expanded = append(expanded, a)
			continue
		}
		b, err := readBelow(root, path.Join(dir, file), maxSwiftParams)
		if err != nil {
			return m, false
		}
		for _, line := range strings.Split(string(b), "\n") {
			if line = strings.Trim(line, `'"`); line != "" {
				expanded = append(expanded, line)
			}
		}
	}
	target := false
	imports := map[string]bool{}
	budget := maxSwiftSources
	for i := 0; i < len(expanded); i++ {
		a, next := expanded[i], ""
		if i+1 < len(expanded) {
			next = expanded[i+1]
		}
		switch {
		case a == "-Xcc":
			if swiftClangFlags.MatchString(next) {
				m.flags = append(m.flags, a, next)
			}
			i++
		case a == "-Xfrontend" || a == "-Xllvm" || a == "-Xlinker":
			// Modules differ in their debug info with this one.
			if next == "-no-clang-module-breadcrumbs" {
				m.flags = append(m.flags, a, next)
			}
			i++
		case a == "-target" || a == "-swift-version":
			if !swiftValue.MatchString(next) {
				return m, false
			}
			target = target || a == "-target"
			m.flags = append(m.flags, a, next)
			i++
		case a == "-module-cache-path":
			if next == "" || path.IsAbs(next) || path.Clean(next) != next || next == "." || strings.HasPrefix(next, "..") {
				return m, false
			}
			m.cache = next
			i++
		case swiftModuleFlags.MatchString(a):
			m.flags = append(m.flags, a)
		case strings.HasSuffix(a, ".swift") && !strings.HasPrefix(a, "-") && budget > 0:
			b, err := readBelow(root, path.Join(dir, a), budget)
			if err != nil {
				continue
			}
			budget -= len(b)
			lines := bufio.NewScanner(bytes.NewReader(b))
			lines.Buffer(nil, maxSwiftSources)
			for lines.Scan() {
				if found := swiftImport.FindSubmatch(lines.Bytes()); found != nil {
					imports[string(found[1])] = true
				}
			}
		}
	}
	for name := range imports {
		m.imports = append(m.imports, name)
	}
	slices.Sort(m.imports)
	return m, target && m.cache != "" && len(m.imports) > 0
}

// key names the variant of the modules: the SDK, the flags and the cache's
// absolute path, which Clang records in every module it builds.
func (m swiftModules) key(sdk, cache string) string {
	h := sha256.New()
	for _, s := range append([]string{sdk, cache}, m.flags...) {
		_, _ = io.WriteString(h, s+"\x00")
	}
	return hex.EncodeToString(h.Sum(nil))[:32]
}

// sdkModules returns the names the SDK itself provides, so no other name of
// the action's reaches the seed's source.
func sdkModules(sdk string, names []string) []string {
	var found []string
	for _, name := range names {
		if isDir(filepath.Join(sdk, "System/Library/Frameworks", name+".framework")) || isDir(filepath.Join(sdk, "usr/lib/swift", name+".swiftmodule")) {
			found = append(found, name)
		}
	}
	return found
}

func readBelow(root *os.Root, p string, limit int) ([]byte, error) {
	f, err := root.Open(p)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	if info, err := f.Stat(); err != nil || !info.Mode().IsRegular() || info.Size() > int64(limit) {
		return nil, os.ErrInvalid
	}
	return io.ReadAll(f)
}
