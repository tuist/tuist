//go:build darwin

package executor

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"

	worker "github.com/tuist/tuist/infra/sandbox-image/internal/reapi"
	"golang.org/x/sys/unix"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

// A macOS execution VM lives for many actions of one project and runs
// several at once (remote-execution-macos.md). Each action runs as a UID
// no earlier action of the VM had, with no supplementary groups, under a
// deny-by-default Seatbelt profile that lets it read the system and Xcode
// and write only its own directories. Afterwards every process of that UID
// is killed and its directories removed; when that cannot be verified, the
// VM refuses further actions and asks to be drained.
const (
	darwinState     = "/private/var/tuist-rbe"
	darwinActions   = darwinState + "/actions"
	darwinDrain     = darwinState + "/drain"
	darwinNextUID   = darwinState + "/next-uid"
	darwinBlobs     = darwinState + "/blobs"
	firstActionUID  = 700000
	maxActionsPerVM = 10000
)

var (
	errAbandoned = errors.New("an earlier action's directory outlived its executor")
	errNoSlot    = errors.New("execution VM has no free action directory")
)

func confine(w *worker.Worker, r request) (func() error, error) {
	if _, err := os.Stat(darwinDrain); err == nil {
		return nil, errors.New("execution VM is draining")
	}
	developer := ""
	if r.Xcode != "" {
		if strings.ContainsAny(r.Xcode, "/\x00") {
			return nil, status.Error(codes.InvalidArgument, "invalid Xcode version")
		}
		developer = "/Applications/Xcode_" + r.Xcode + ".app/Contents/Developer"
		if info, err := os.Stat(developer); err != nil || !info.IsDir() {
			return nil, status.Error(codes.FailedPrecondition, "Xcode "+r.Xcode+" is not installed")
		}
	}
	uid, err := nextUID()
	if err != nil {
		return nil, err
	}
	credential := &syscall.Credential{Uid: uint32(uid), Gid: uint32(uid)}
	home, release, err := takeSlot()
	if err != nil {
		return nil, err
	}
	folders := ""
	var kept keptFiles
	root := filepath.Join(home, "root")
	finish := func() error {
		defer release()
		return cleanup(uid, home, folders, func() { keepBlobs(root, kept.take()) })
	}
	if err = os.Mkdir(home, 0o700); err != nil {
		drain()
		release()
		return nil, err
	}
	if err = os.Chown(home, uid, uid); err != nil {
		_ = finish()
		return nil, err
	}
	if folders, err = userFolders(credential); err != nil {
		_ = finish()
		return nil, err
	}
	profile := seatbeltProfile(home, folders)
	w.Root = root
	if os.Mkdir(darwinBlobs, 0o700) == nil || isDir(darwinBlobs) {
		w.Inputs, w.SharedInputs, w.Keep = darwinBlobs, true, kept.add
	}
	w.Darwin = true
	w.Xcode = r.Xcode
	w.Credential = credential
	w.Start = func(cmd *exec.Cmd) error {
		cmd.Env = withDefault(cmd.Env, "HOME", home)
		env, actionDeveloper, err := appleEnv(cmd.Env, developer)
		if err != nil {
			return err
		}
		cmd.Env = env
		seedXcrun(actionDeveloper, installedSDK(actionDeveloper, cmd.Env), folders, uid)
		seedSwiftModules(cmd, root, home, folders, profile, credential)
		cmd.Args = append([]string{"/usr/bin/sandbox-exec", "-p", profile, cmd.Path}, cmd.Args[1:]...)
		cmd.Path = "/usr/bin/sandbox-exec"
		return cmd.Start()
	}
	return finish, nil
}

// nextUID hands out the VM's UIDs in order, under a lock, so concurrent
// executors never share one and no UID is used twice in a VM's life.
func nextUID() (int, error) {
	if err := os.MkdirAll(darwinActions, 0o711); err != nil {
		return 0, err
	}
	f, err := os.OpenFile(darwinNextUID, os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		return 0, err
	}
	defer f.Close()
	if err = unix.Flock(int(f.Fd()), unix.LOCK_EX); err != nil {
		return 0, err
	}
	b := make([]byte, 32)
	n, _ := f.ReadAt(b, 0)
	uid := firstActionUID
	if s := strings.TrimSpace(string(b[:n])); s != "" {
		if uid, err = strconv.Atoi(s); err != nil || uid < firstActionUID {
			return 0, errors.New("invalid UID counter")
		}
	}
	if uid >= firstActionUID+maxActionsPerVM {
		drain()
		return 0, errors.New("execution VM used all its action UIDs")
	}
	if err = f.Truncate(0); err == nil {
		_, err = f.WriteAt([]byte(strconv.Itoa(uid+1)), 0)
	}
	if err == nil {
		err = f.Sync()
	}
	return uid, err
}

// userFolders creates the UID's per-user directory under /private/var/folders
// (DARWIN_USER_TEMP_DIR's parent), which compilers use for their caches and
// which macOS creates only for users that log in.
func userFolders(credential *syscall.Credential) (string, error) {
	cmd := &exec.Cmd{Path: "/usr/bin/getconf", Args: []string{"getconf", "DARWIN_USER_TEMP_DIR"}, Env: []string{"PATH=/usr/bin:/bin"},
		SysProcAttr: &syscall.SysProcAttr{Credential: credential}}
	out, err := cmd.Output()
	if err != nil {
		return "", fmt.Errorf("resolving the action user's folders: %w", err)
	}
	temp := strings.TrimRight(strings.TrimSpace(string(out)), "/")
	dir := "/private" + filepath.Dir(temp)
	rel, ok := strings.CutPrefix(dir, "/private/var/folders/")
	if !ok || strings.Count(rel, "/") != 1 || strings.Contains(rel, "..") {
		return "", fmt.Errorf("unexpected user folder %q", temp)
	}
	if err = os.MkdirAll(filepath.Dir(dir), 0o755); err != nil {
		return "", err
	}
	// Resolving the path asks dirhelper, which usually creates the folder.
	for _, d := range []string{dir, filepath.Join(dir, "T"), filepath.Join(dir, "C"), filepath.Join(dir, "0")} {
		if err = os.Mkdir(d, 0o700); err != nil && !os.IsExist(err) {
			return dir, err
		}
		if info, err := os.Lstat(d); err != nil || !info.IsDir() {
			return dir, fmt.Errorf("unexpected user folder %q", d)
		}
		if err = os.Lchown(d, int(credential.Uid), int(credential.Gid)); err != nil {
			return dir, err
		}
		if err = os.Chmod(d, 0o700); err != nil {
			return dir, err
		}
	}
	return dir, nil
}

// appleEnv sets DEVELOPER_DIR and SDKROOT the way Bazel does for an action it
// runs on a local Mac. Bazel sends only the Xcode and SDK it resolved
// (XCODE_VERSION_OVERRIDE, APPLE_SDK_PLATFORM, APPLE_SDK_VERSION_OVERRIDE)
// and leaves the paths to the executor; apple_support's wrapped_clang and
// rules_swift's worker refuse to run without them. The tuist-xcode-version
// property (developer) wins over XCODE_VERSION_OVERRIDE, and variables the
// action sets itself are kept. It returns the installed Xcode the action uses
// ("" for the selected one, or one the action pointed DEVELOPER_DIR at, which
// root must never run: seedXcrun runs its tools).
func appleEnv(env []string, developer string) ([]string, string, error) {
	get := func(name string) string {
		for _, v := range env {
			if value, ok := strings.CutPrefix(v, name+"="); ok {
				return value
			}
		}
		return ""
	}
	trusted := true
	if dir := get("DEVELOPER_DIR"); dir != "" {
		developer, trusted = dir, false
	}
	if version := get("XCODE_VERSION_OVERRIDE"); developer == "" && version != "" {
		developer = installedXcode(version)
		if developer == "" {
			return nil, "", status.Error(codes.FailedPrecondition, "Xcode "+version+" (XCODE_VERSION_OVERRIDE) is not installed; select an installed one with the tuist-xcode-version platform property")
		}
	}
	if developer != "" {
		env = withDefault(env, "DEVELOPER_DIR", developer)
	}
	if platform := get("APPLE_SDK_PLATFORM"); platform != "" && get("SDKROOT") == "" && !strings.ContainsAny(platform, "/\x00") {
		dir := developer
		if dir == "" {
			out, err := exec.Command("/usr/bin/xcode-select", "-p").Output()
			if err != nil {
				return nil, "", err
			}
			dir = strings.TrimSpace(string(out))
		}
		sdks := filepath.Join(dir, "Platforms", platform+".platform", "Developer", "SDKs")
		sdk := filepath.Join(sdks, platform+get("APPLE_SDK_VERSION_OVERRIDE")+".sdk")
		if strings.Contains(get("APPLE_SDK_VERSION_OVERRIDE"), "/") || !exists(sdk) {
			// Xcode names its SDK with its own minor version too; the
			// unversioned link is the SDK the Xcode ships.
			sdk = filepath.Join(sdks, platform+".sdk")
		}
		// Xcode links the versioned name to the unversioned one, and some
		// tools resolve it themselves (rules_swift 4.5's worker). xcrun and
		// the compilers cache by the path they are given, so all get the
		// resolved one and find what seedXcrun and seedSwiftModules built.
		if resolved, err := filepath.EvalSymlinks(sdk); err == nil {
			sdk = resolved
		}
		env = withDefault(env, "SDKROOT", sdk)
	}
	if !trusted {
		developer = ""
	}
	return env, developer, nil
}

func exists(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}

// installedXcode returns the Developer directory of the installed Xcode a
// Bazel version names, such as 27.2, 27.2.0 or 27.2.0.27B52, or "".
func installedXcode(version string) string {
	var parts []string
	for _, p := range strings.Split(version, ".") {
		if p == "" || strings.Trim(p, "0123456789") != "" || len(parts) == 3 {
			break
		}
		parts = append(parts, p)
	}
	for len(parts) >= 2 {
		developer := "/Applications/Xcode_" + strings.Join(parts, ".") + ".app/Contents/Developer"
		if info, err := os.Stat(developer); err == nil && info.IsDir() {
			return developer
		}
		if parts[len(parts)-1] != "0" {
			break
		}
		parts = parts[:len(parts)-1]
	}
	return ""
}

// seedXcrun gives the action's user xcrun's lookup cache (xcrun_db in its
// temp folder), built once per VM and Xcode by root. Without it, xcrun in a
// new user runs `xcodebuild -sdk macosx -version Path` before every tool,
// which took 1.4 to 1.8 s per action and sometimes never returned for a UID
// with no user record. The cache holds only toolchain paths, per SDKROOT, so
// one is built for each SDK actions set. An action whose seed failed still
// runs, on the slow path.
func seedXcrun(developer, sdk, folders string, uid int) {
	seed, err := xcrunSeed(developer, sdk)
	if err != nil {
		return
	}
	b, err := os.ReadFile(seed)
	if err != nil {
		return
	}
	target := filepath.Join(folders, "T", "xcrun_db")
	f, err := os.OpenFile(target, os.O_WRONLY|os.O_CREATE|os.O_EXCL|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return
	}
	defer f.Close()
	if _, err = f.Write(b); err == nil {
		_ = f.Chown(uid, uid)
	}
}

var sdkName = regexp.MustCompile(`^/Platforms/[A-Za-z]+\.platform/Developer/SDKs/[A-Za-z0-9.]+\.sdk$`)

// installedSDK returns the SDKROOT in env when it is one of developer's SDKs,
// or "".
func installedSDK(developer string, env []string) string {
	for _, v := range env {
		if sdk, ok := strings.CutPrefix(v, "SDKROOT="); ok {
			if name, ok := strings.CutPrefix(sdk, developer); ok && developer != "" && sdkName.MatchString(name) && exists(sdk) {
				return sdk
			}
			return ""
		}
	}
	return ""
}

// xcrunSeed returns the VM's xcrun cache for developer ("" is the selected
// Xcode) and sdk ("" for none), building it under a lock the first time: the
// executor is one process per action.
func xcrunSeed(developer, sdk string) (string, error) {
	dir := filepath.Join(darwinState, "xcrun")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", err
	}
	name := "default"
	if developer != "" {
		name = strings.TrimSuffix(strings.TrimPrefix(developer, "/Applications/"), ".app/Contents/Developer")
	}
	if sdk != "" {
		name += "-" + filepath.Base(sdk)
	}
	seed := filepath.Join(dir, name)
	if _, err := os.Stat(seed); err == nil {
		return seed, nil
	}
	lock, err := os.OpenFile(filepath.Join(dir, ".lock"), os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		return "", err
	}
	defer lock.Close()
	if err = unix.Flock(int(lock.Fd()), unix.LOCK_EX); err != nil {
		return "", err
	}
	if _, err = os.Stat(seed); err == nil {
		return seed, nil
	}
	env := []string{"PATH=/usr/bin:/bin"}
	if developer != "" {
		env = append(env, "DEVELOPER_DIR="+developer)
	}
	if sdk != "" {
		env = append(env, "SDKROOT="+sdk)
	}
	for _, args := range [][]string{{"--find", "swiftc"}, {"--find", "clang"}, {"--find", "ld"}, {"--show-sdk-path"}} {
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		cmd := exec.CommandContext(ctx, "/usr/bin/xcrun", args...)
		cmd.Env = env
		err = cmd.Run()
		cancel()
		if err != nil {
			return "", fmt.Errorf("warming xcrun: %w", err)
		}
	}
	out, err := exec.Command("/usr/bin/getconf", "DARWIN_USER_TEMP_DIR").Output()
	if err != nil {
		return "", err
	}
	b, err := os.ReadFile(filepath.Join(strings.TrimSpace(string(out)), "xcrun_db"))
	if err != nil {
		return "", err
	}
	tmp := seed + ".tmp"
	if err = os.WriteFile(tmp, b, 0o600); err != nil {
		return "", err
	}
	return seed, os.Rename(tmp, seed)
}

// seatbeltProfile denies everything the action does not need to compile:
// no network, no IPC, no reads outside the system, Xcode and its own
// directories, and writes only to those directories. Its last rule, which
// wins over any earlier or imported one, refuses launchd jobs: launchd runs
// them outside this profile and restarts them after cleanup, and one made
// with `launchctl submit` lands in the domain of the session the executor was
// started from, as that session's user, where cleanup cannot find it.
func seatbeltProfile(home, folders string) string {
	return fmt.Sprintf(`(version 1)
(deny default)
(import "system.sb")
(allow process-fork)
(allow process-exec (subpath "/usr/bin") (subpath "/bin") (subpath "/usr/libexec") (regex #"^/Applications/Xcode[^/]*\.app/") (subpath %[1]q))
(allow file-read-metadata)
(allow file-read* (subpath "/usr") (subpath "/bin") (subpath "/System") (subpath "/Library/Developer") (subpath "/Library/Apple") (subpath "/private/var/db/dyld") (literal "/private/var/db/xcode_select_link") (regex #"^/Applications/Xcode[^/]*\.app(/|$)") (subpath "/private/etc") (subpath "/dev") (literal "/Library/Preferences/com.apple.dt.Xcode.plist") (subpath %[1]q) (subpath %[2]q))
(allow user-preference-read (preference-domain "com.apple.dt.Xcode") (preference-domain "kCFPreferencesAnyApplication"))
(allow file-write* (subpath %[1]q) (subpath %[2]q) (literal "/dev/null"))
(allow sysctl-read)
(allow iokit-get-properties)
(deny job-creation)
`, home, folders)
}

// cleanup kills every process of the action's UID, including any that left
// its process group, and removes its directories. It verifies both; a VM
// whose action cleanup failed takes no more actions. The profile refuses
// launchd jobs (seatbeltProfile); should one exist in the UID's own domain,
// booting that out keeps launchd from starting it again. That comes once no
// process is left to add another, and the second kill gets what launchd
// started in between. launchctl answers 0 for a domain that never existed, so
// its status says nothing and the processes are what is verified.
func cleanup(uid int, home, folders string, keep func()) error {
	gone := killAll(uid)
	if gone {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		_ = exec.CommandContext(ctx, "/bin/launchctl", "bootout", "user/"+strconv.Itoa(uid)).Run()
		cancel()
		gone = killAll(uid)
	}
	if !gone {
		drain()
		return errors.New("processes of the action outlived it")
	}
	// Nothing of the action runs any more, so its files hold what they will.
	keep()
	for _, dir := range []string{home, folders} {
		if dir == "" {
			continue
		}
		if err := os.RemoveAll(dir); err != nil {
			drain()
			return errors.New("the action's files could not be removed")
		}
		if _, err := os.Lstat(dir); !errors.Is(err, os.ErrNotExist) {
			drain()
			return errors.New("the action's files outlived it")
		}
	}
	return nil
}

// killAll kills the UID's processes and reports whether none is left.
func killAll(uid int) bool {
	u := strconv.Itoa(uid)
	for range 40 {
		_ = exec.Command("/usr/bin/pkill", "-KILL", "-U", u).Run()
		err := exec.Command("/usr/bin/pgrep", "-U", u).Run()
		var exit *exec.ExitError
		if errors.As(err, &exit) && exit.ExitCode() == 1 {
			return true
		}
		time.Sleep(50 * time.Millisecond)
	}
	return false
}

func drain() { _ = os.WriteFile(darwinDrain, nil, 0o600) }

func withDefault(env []string, name, value string) []string {
	for _, v := range env {
		if strings.HasPrefix(v, name+"=") {
			return env
		}
	}
	return append(env, name+"="+value)
}

// keepBlobs adds an action's verified files to the VM's blob store (blobs.go).
func keepBlobs(root string, files []keptFile) { keepBlobsIn(darwinBlobs, root, files, blobStoreFloor) }
