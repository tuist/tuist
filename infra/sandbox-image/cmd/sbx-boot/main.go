//go:build linux

// sbx-boot is the guest's initramfs init (/init). It mounts the rootfs,
// finds the read-only tools drive (internal/toolsdrive) by its label, moves
// into the rootfs, binds each guest binary from the drive over its path there
// and execs the rootfs's init (sbx-init from the drive). Without a tools
// drive, or when a step fails, it still boots the rootfs with whatever init
// the rootfs has, and says so on the console.
package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"

	"golang.org/x/sys/unix"

	"github.com/tuist/tuist/infra/sandbox-image/internal/sysconfig"
	"github.com/tuist/tuist/infra/sandbox-image/internal/toolsdrive"
)

const (
	newRoot = "/newroot"
	// toolsMount is where the drive is mounted inside the rootfs while its
	// files are bound; it is unmounted before init runs, which mounts a
	// tmpfs there.
	toolsMount = "/run"
)

func main() {
	logf("starting")
	for _, m := range []struct{ source, target, fstype string }{
		{"devtmpfs", "/dev", "devtmpfs"},
		{"proc", "/proc", "proc"},
		{"sysfs", "/sys", "sysfs"},
	} {
		if err := unix.Mount(m.source, m.target, m.fstype, unix.MS_NOSUID, ""); err != nil {
			fatal("mount %s: %v", m.target, err)
		}
	}
	raw, err := os.ReadFile("/proc/cmdline")
	if err != nil {
		fatal("read /proc/cmdline: %v", err)
	}
	cmdline := sysconfig.ParseCmdline(string(raw))
	root := valueOr(cmdline["root"], "/dev/vda")
	fstype := valueOr(cmdline["rootfstype"], "ext4")
	init := valueOr(cmdline["init"], "/sbin/sbx-init")
	var flags uintptr
	if _, ro := cmdline["ro"]; ro {
		flags |= unix.MS_RDONLY
	}
	if err := unix.Mount(root, newRoot, fstype, flags, ""); err != nil {
		fatal("mount root %s: %v", root, err)
	}

	tools, err := toolsdrive.Find("/sys/block", "/dev")
	if err == nil {
		err = mountTools(tools)
	}
	if err != nil {
		logf("booting without the tools drive: %v", err)
		tools = ""
	}

	// /dev stays busy while the console is open, so it goes lazily; init
	// mounts its own.
	for _, target := range []string{"/proc", "/sys", "/dev"} {
		if err := unix.Unmount(target, unix.MNT_DETACH); err != nil {
			logf("unmount %s: %v", target, err)
		}
	}
	// The initramfs stays in memory under the new root; drop the one file
	// of any size in it.
	_ = os.Remove("/init")
	if err := switchRoot(); err != nil {
		fatal("switch root: %v", err)
	}
	if tools != "" {
		bound, err := bindTools()
		if err != nil {
			logf("binding the tools drive: %v (bound %d of %d)", err, bound, len(toolsdrive.Files))
		} else {
			logf("bound %d guest binaries from %s", bound, tools)
		}
		if err := unix.Unmount(toolsMount, unix.MNT_DETACH); err != nil {
			logf("unmount %s: %v", toolsMount, err)
		}
	}
	logf("starting %s", init)
	err = syscall.Exec(init, []string{init}, os.Environ())
	fatal("exec %s: %v", init, err)
}

// mountTools mounts dev read-only at toolsMount in the new root, which may be
// an image without that directory. A virtio-pmem device is mounted with DAX,
// so the binaries are read and executed from the host's pages of the drive
// (shared by every guest on the node and never part of a memory snapshot)
// rather than copied into the guest's page cache. A drive that cannot take
// DAX (blocks smaller than a page) is mounted without it.
func mountTools(dev string) error {
	target := newRoot + toolsMount
	if err := os.MkdirAll(target, 0o755); err != nil {
		return err
	}
	const flags = unix.MS_RDONLY | unix.MS_NOSUID | unix.MS_NODEV
	if toolsdrive.IsPmem(dev) {
		err := unix.Mount(dev, target, "ext4", flags, "dax=always")
		if err == nil {
			logf("mounted %s with DAX", dev)
			return nil
		}
		logf("mount %s with DAX: %v; mounting it without", dev, err)
	}
	if err := unix.Mount(dev, target, "ext4", flags, ""); err != nil {
		return fmt.Errorf("mount %s: %w", dev, err)
	}
	return nil
}

// switchRoot makes the new root the root, as switch_root does.
func switchRoot() error {
	if err := unix.Chdir(newRoot); err != nil {
		return err
	}
	if err := unix.Mount(".", "/", "", unix.MS_MOVE, ""); err != nil {
		return err
	}
	if err := unix.Chroot("."); err != nil {
		return err
	}
	return unix.Chdir("/")
}

// bindTools binds every file the drive carries over its path in the root,
// read-only. Paths resolve inside the root now, so the image's own symlinks
// (/sbin to usr/sbin) apply; a missing target is created empty first.
func bindTools() (int, error) {
	bound := 0
	for _, rel := range toolsdrive.Files {
		source := filepath.Join(toolsMount, rel)
		target := "/" + rel
		if st, err := os.Lstat(source); err != nil || !st.Mode().IsRegular() {
			return bound, fmt.Errorf("%s is not a file on the tools drive", rel)
		}
		if _, err := os.Stat(target); err != nil {
			if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
				return bound, err
			}
			f, err := os.OpenFile(target, os.O_CREATE|os.O_WRONLY, 0o755)
			if err != nil {
				return bound, err
			}
			f.Close()
		}
		if err := unix.Mount(source, target, "", unix.MS_BIND, ""); err != nil {
			return bound, fmt.Errorf("bind %s: %w", target, err)
		}
		if err := unix.Mount("", target, "", unix.MS_REMOUNT|unix.MS_BIND|unix.MS_RDONLY|unix.MS_NOSUID|unix.MS_NODEV, ""); err != nil {
			return bound, fmt.Errorf("remount %s read-only: %w", target, err)
		}
		bound++
	}
	return bound, nil
}

func valueOr(v, fallback string) string {
	if v = strings.TrimSpace(v); v != "" {
		return v
	}
	return fallback
}

func logf(format string, args ...any) {
	fmt.Fprintf(os.Stderr, "sbx-boot: "+format+"\n", args...)
}

// fatal ends the boot. PID 1 exiting panics the kernel, and Firecracker's
// panic=1 reboot=k then stops the VM.
func fatal(format string, args ...any) {
	logf(format, args...)
	os.Exit(1)
}
