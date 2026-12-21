//go:build darwin

package executor

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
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
	firstActionUID  = 700000
	maxActionsPerVM = 10000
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
	home := filepath.Join(darwinActions, strconv.Itoa(uid))
	folders := ""
	finish := func() error { return cleanup(uid, home, folders) }
	if err = os.Mkdir(home, 0o700); err != nil {
		drain()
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
	w.Root = filepath.Join(home, "root")
	w.Darwin = true
	w.Xcode = r.Xcode
	w.Credential = credential
	w.Start = func(cmd *exec.Cmd) error {
		cmd.Args = append([]string{"/usr/bin/sandbox-exec", "-p", profile, cmd.Path}, cmd.Args[1:]...)
		cmd.Path = "/usr/bin/sandbox-exec"
		cmd.Env = withDefault(cmd.Env, "HOME", home)
		if developer != "" {
			cmd.Env = withDefault(cmd.Env, "DEVELOPER_DIR", developer)
		}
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

// seatbeltProfile denies everything the action does not need to compile:
// no network, no IPC, no reads outside the system, Xcode and its own
// directories, and writes only to those directories.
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
`, home, folders)
}

// cleanup kills every process of the action's UID, including any that left
// its process group, and removes its directories. It verifies both; a VM
// whose action cleanup failed takes no more actions.
func cleanup(uid int, home, folders string) error {
	u := strconv.Itoa(uid)
	gone := false
	for i := 0; i < 40 && !gone; i++ {
		_ = exec.Command("/usr/bin/pkill", "-KILL", "-U", u).Run()
		err := exec.Command("/usr/bin/pgrep", "-U", u).Run()
		var exit *exec.ExitError
		gone = errors.As(err, &exit) && exit.ExitCode() == 1
		if !gone {
			time.Sleep(50 * time.Millisecond)
		}
	}
	if !gone {
		drain()
		return errors.New("processes of the action outlived it")
	}
	for _, dir := range []string{home, folders} {
		if dir == "" {
			continue
		}
		if err := os.RemoveAll(dir); err != nil {
			drain()
			return err
		}
		if _, err := os.Lstat(dir); !errors.Is(err, os.ErrNotExist) {
			drain()
			return errors.New("the action's files outlived it")
		}
	}
	return nil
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
