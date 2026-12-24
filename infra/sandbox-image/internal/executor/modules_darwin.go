//go:build darwin

package executor

import (
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

// A Swift compile that imports Foundation first builds about 50 SDK modules
// into its module cache, 1 to 1.5 s, and a compile that finds them takes 0.2 s.
// Bazel keeps the cache between local actions; an action here starts without
// one, and may not get one another action wrote, since a compiler trusts the
// modules it finds. So the executor builds the SDK's modules itself, before
// anything of the action runs, and keeps a root-only copy to start later
// actions from. A copy only ever holds what Apple's compiler made of Apple's
// SDK: the action decides which SDK modules by name, and the flags on
// swiftmodules.go's lists, which the modules' own names encode.
//
// Clang records a module cache's absolute path in its modules and refuses
// them anywhere else, which is why actions run in the fixed directories of
// takeSlot and copies are kept per directory.
const (
	darwinModules = darwinState + "/modules"
	// maxModuleSeeds bounds what actions with ever new flags can add.
	maxModuleSeeds   = 48
	moduleSeedLimit  = 90 * time.Second
	moduleSeedSource = "sdk-modules.swift"
)

var installedDeveloper = regexp.MustCompile(`^/Applications/Xcode[^/]*\.app/Contents/Developer$`)

// seedSwiftModules gives a Swift compile a module cache that holds the SDK
// modules its sources import. Its first compile of a kind pays for building
// them here instead of in the compiler. Any failure leaves the action to
// build its own.
func seedSwiftModules(cmd *exec.Cmd, rootDir, home, folders, profile string, credential *syscall.Credential) {
	env := func(name string) string {
		for _, v := range cmd.Env {
			if value, ok := strings.CutPrefix(v, name+"="); ok {
				return value
			}
		}
		return ""
	}
	developer, sdk := env("DEVELOPER_DIR"), env("SDKROOT")
	// The SDK and the compiler must be an installed Xcode's, which no action
	// can write.
	if !installedDeveloper.MatchString(developer) || filepath.Clean(sdk) != sdk || !strings.HasPrefix(sdk, developer+"/Platforms/") || env("TOOLCHAINS") != "" {
		return
	}
	dir, err := filepath.Rel(rootDir, cmd.Dir)
	if err != nil {
		return
	}
	root, err := os.OpenRoot(rootDir)
	if err != nil {
		return
	}
	defer root.Close()
	m, ok := parseSwiftModules(root, dir, cmd.Args)
	if !ok {
		return
	}
	imports := sdkModules(sdk, m.imports)
	if len(imports) > 0 {
		// Unoptimized compiles import it themselves.
		imports = append(imports, sdkModules(sdk, []string{"SwiftOnoneSupport"})...)
	}
	if len(imports) == 0 || !newCacheParent(root, path.Join(dir, m.cache), credential) {
		return
	}
	cache := filepath.Join(rootDir, dir, m.cache)
	seed := filepath.Join(darwinModules, m.key(sdk, cache))
	b, _ := os.ReadFile(filepath.Join(seed, "imports"))
	have := strings.Fields(string(b))
	if len(have) > 0 && !cloneModules(filepath.Join(seed, "cache"), cache, credential) {
		return
	}
	missing := slices.DeleteFunc(imports, func(name string) bool { return slices.Contains(have, name) })
	if len(missing) == 0 {
		return
	}
	if seeds, _ := os.ReadDir(darwinModules); len(have) == 0 && len(seeds) >= maxModuleSeeds || freeBytes(darwinState) < blobStoreFloor {
		return
	}
	source := filepath.Join(home, moduleSeedSource)
	if os.WriteFile(source, []byte("import "+strings.Join(missing, "\nimport ")+"\n"), 0o644) != nil {
		return
	}
	defer os.Remove(source)
	args := []string{"/usr/bin/sandbox-exec", "-p", profile, developer + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc",
		"-typecheck", "-sdk", sdk, "-module-cache-path", cache, "-module-name", "SDKModules"}
	build := &exec.Cmd{Path: args[0], Args: append(append(args, m.flags...), source), Dir: home,
		Env:         []string{"PATH=/usr/bin:/bin", "HOME=" + home, "TMPDIR=" + filepath.Join(folders, "T"), "DEVELOPER_DIR=" + developer, "SDKROOT=" + sdk},
		SysProcAttr: &syscall.SysProcAttr{Setpgid: true, Credential: credential}}
	if build.Start() != nil {
		return
	}
	expired := time.AfterFunc(moduleSeedLimit, func() { _ = syscall.Kill(-build.Process.Pid, syscall.SIGKILL) })
	_ = build.Wait()
	// A module the target lacks fails the build, and the others are there.
	// They are kept with the failed name, so it is not tried again. A build
	// that ran out of time keeps nothing.
	if !expired.Stop() || !isDir(cache) {
		return
	}
	keepModules(cache, seed, append(have, missing...))
}

// newCacheParent makes the cache's parent directories and reports whether the
// cache is still to be created: an input there could be anything. Every
// component must be a directory rather than a symlink, so that the path the
// modules record is the one they were built at.
func newCacheParent(root *os.Root, cache string, credential *syscall.Credential) bool {
	if _, err := root.Lstat(cache); !os.IsNotExist(err) {
		return false
	}
	current := ""
	for _, part := range strings.Split(path.Dir(cache), "/") {
		current = path.Join(current, part)
		if root.Mkdir(current, 0o755) == nil {
			if root.Lchown(current, int(credential.Uid), int(credential.Gid)) != nil {
				return false
			}
		}
		if info, err := root.Lstat(current); err != nil || !info.IsDir() {
			return false
		}
	}
	return true
}

// cloneModules gives the action its own copy, sharing disk blocks but no file.
func cloneModules(from, to string, credential *syscall.Credential) bool {
	if unix.Clonefile(from, to, unix.CLONE_NOFOLLOW) != nil {
		_ = os.RemoveAll(to)
		return false
	}
	if filepath.WalkDir(to, func(p string, _ os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		return os.Lchown(p, int(credential.Uid), int(credential.Gid))
	}) != nil {
		_ = os.RemoveAll(to)
		return false
	}
	return true
}

// keepModules replaces the seed with the cache. The slot's lock keeps other
// executors from a seed, whose key names the slot's directory.
func keepModules(cache, seed string, imports []string) {
	if os.MkdirAll(darwinModules, 0o700) != nil {
		return
	}
	tmp := seed + ".tmp"
	_ = os.RemoveAll(tmp)
	if os.Mkdir(tmp, 0o700) != nil {
		return
	}
	if unix.Clonefile(cache, filepath.Join(tmp, "cache"), unix.CLONE_NOFOLLOW) != nil ||
		os.WriteFile(filepath.Join(tmp, "imports"), []byte(strings.Join(imports, "\n")), 0o600) != nil ||
		os.RemoveAll(seed) != nil || os.Rename(tmp, seed) != nil {
		_ = os.RemoveAll(tmp)
	}
}

// maxSlots is above any slot count the scheduler runs.
const maxSlots = 64

// takeSlot returns the action's directory, the first that no other action
// uses, and a function that gives it up. The directory must not exist: one
// that does belonged to an executor that died before its cleanup, whose
// action may still be running, so the VM takes no more actions.
func takeSlot() (string, func(), error) {
	if err := os.MkdirAll(darwinActions, 0o711); err != nil {
		return "", nil, err
	}
	for i := range maxSlots {
		home := filepath.Join(darwinActions, strconv.Itoa(i))
		lock, err := os.OpenFile(filepath.Join(darwinState, "slot-"+strconv.Itoa(i)), os.O_RDWR|os.O_CREATE, 0o600)
		if err != nil {
			return "", nil, err
		}
		if unix.Flock(int(lock.Fd()), unix.LOCK_EX|unix.LOCK_NB) != nil {
			lock.Close()
			continue
		}
		if _, err = os.Lstat(home); !os.IsNotExist(err) {
			drain()
			lock.Close()
			return "", nil, errAbandoned
		}
		return home, func() { lock.Close() }, nil
	}
	return "", nil, errNoSlot
}
