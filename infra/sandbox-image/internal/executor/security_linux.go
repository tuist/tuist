//go:build linux

package executor

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"syscall"

	worker "github.com/tuist/tuist/infra/sandbox-image/internal/reapi"
	"golang.org/x/sys/unix"
)

// startWithoutNewPrivileges forks the action's command from a dedicated thread
// that carries no_new_privs. The attribute is inherited across the UID drop and
// exec: guest setuid binaries and file capabilities cannot grant the build
// access to the root worker credential. prctl is per-thread and irreversible, so
// the goroutine exits while locked and Go destroys the thread rather than
// letting another task inherit it. The rest of the action runs on ordinary
// threads.
func startWithoutNewPrivileges(cmd *exec.Cmd) error {
	done := make(chan error, 1)
	go func() {
		runtime.LockOSThread()
		if err := unix.Prctl(unix.PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0); err != nil {
			done <- err
			return
		}
		done <- cmd.Start()
	}()
	return <-done
}

// confine runs the action in the single-use VM's workspace as the `builder`
// user, under no_new_privs, metered by its cgroup. The VM is destroyed after
// the action, so nothing is left to clean up.
func confine(w *worker.Worker, _ request) (func() error, error) {
	w.Root = actionRoot
	w.Credential = &syscall.Credential{Uid: actionUID, Gid: actionUID}
	w.Start = startWithoutNewPrivileges
	w.Meter = &worker.CgroupMeter{Root: "/sys/fs/cgroup", Name: "action", VCPUs: runtime.NumCPU(), Disk: worker.DiskStat(filepath.Dir(actionRoot))}
	w.CAS.Host = hostBlobs{dial: dialHost}
	if info, err := os.Stat(inputsDir); err == nil && info.IsDir() {
		w.Inputs = inputsDir
	}
	if info, err := os.Stat(inputDirsDir); err == nil && info.IsDir() {
		w.Dirs = inputDirsDir
	}
	return nil, nil
}
