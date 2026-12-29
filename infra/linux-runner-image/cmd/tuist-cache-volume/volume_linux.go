//go:build linux

package main

import (
	"bufio"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
	"unsafe"

	"golang.org/x/sys/unix"
)

// A guest-mounted custom volume (the host's MountGuest) arrives as an
// unmounted ext4 image in the pod's cache directory. The broker loop-mounts it
// inside the job's VM, at a private mountpoint no container's bind of the work
// directory can see, and binds it into the client's namespace. The job's file
// metadata then stays on the guest's own ext4 instead of crossing virtio-fs per
// file: a warm Gradle cache's configuration took about 76 s over virtio-fs
// (issue #15878). After the job, the teardown unmounts it everywhere, checks
// and measures it, and writes the report the host seals it by.
const (
	guestVolumeImage  = "volume.img"
	guestVolumeRoot   = "volume"
	guestVolumeReport = "volume.json"
	guestVolumeMounts = "/mnt/tuist-volumes"
)

// volumeMessage asks the broker to mount the volume of a cache directory into
// the client's namespace (with namespace and target descriptors), or, as a
// teardown, to unmount every volume, including from the client's namespace
// (with that namespace's descriptor).
type volumeMessage struct {
	Volume   string `json:"volume,omitempty"`
	Teardown bool   `json:"teardown,omitempty"`
}

func parseVolumeMessage(data []byte) (volumeMessage, bool) {
	var message volumeMessage
	decoder := json.NewDecoder(strings.NewReader(string(data)))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&message) != nil || message.Teardown == directoryPattern.MatchString(message.Volume) {
		return volumeMessage{}, false
	}
	return message, true
}

// mountGuestVolume mounts the volume of the cache directory at base, when the
// host exposed it as an image, and reports whether it did. A second attach of
// the same volume in this namespace finds it mounted.
func mountGuestVolume(socket, directory, base string) (bool, error) {
	info, err := os.Lstat(filepath.Join(base, guestVolumeImage))
	if os.IsNotExist(err) {
		return false, nil
	}
	if err != nil || !info.Mode().IsRegular() {
		return true, errors.New("cache volume image unavailable")
	}
	target := filepath.Join(base, guestVolumeRoot)
	var parent, mounted unix.Stat_t
	if unix.Stat(base, &parent) == nil && unix.Stat(target, &mounted) == nil && parent.Dev != mounted.Dev {
		return true, nil
	}
	data, _ := json.Marshal(volumeMessage{Volume: directory})
	ns, err := os.Open("/proc/self/ns/mnt")
	if err != nil {
		return true, err
	}
	defer ns.Close()
	fd, err := unix.Open(target, unix.O_PATH|unix.O_DIRECTORY|unix.O_NOFOLLOW|unix.O_CLOEXEC, 0)
	if err != nil {
		return true, err
	}
	defer unix.Close(fd)
	return true, sendRequest(socket, data, time.Minute, int(ns.Fd()), fd)
}

// volumeTeardownLinux runs after the runner exits. Without a report the host
// withholds the job's volumes, so it never fails the teardown.
func volumeTeardownLinux() string {
	ns, err := os.Open("/proc/self/ns/mnt")
	if err != nil {
		return "unavailable (namespace)"
	}
	defer ns.Close()
	data, _ := json.Marshal(volumeMessage{Teardown: true})
	if err := sendRequest(dockerSocket(), data, guestTeardownTimeout+time.Minute, int(ns.Fd())); err != nil {
		return "failed (" + err.Error() + ")"
	}
	return "ok"
}

const guestTeardownTimeout = 10 * time.Minute

// guestVolumes are the volumes this broker mounted, by cache directory.
type guestVolumes struct {
	mu      sync.Mutex
	dir     string
	mounted map[string]*guestVolume
	// resize grows a mounted filesystem to fill its device.
	resize func(ctx context.Context, device string) error
}

type guestVolume struct {
	device string
	dev    uint64
	// attached is the coarse clock when the volume was mounted: an entry whose
	// ctime is not before it changed during the job.
	attached int64
	entries  []string
}

func newGuestVolumes(dir string) *guestVolumes {
	return &guestVolumes{dir: dir, mounted: map[string]*guestVolume{}, resize: func(ctx context.Context, device string) error {
		out, err := exec.CommandContext(ctx, "resize2fs", device).CombinedOutput()
		if err != nil {
			return fmt.Errorf("resize2fs: %s (%w)", strings.TrimSpace(string(out)), err)
		}
		return nil
	}}
}

// handle serves a volume request with the descriptors it carried.
func (g *guestVolumes) handle(conn interface{ SetDeadline(time.Time) error }, root *os.Root, message volumeMessage, fds []int) error {
	if len(fds) == 0 {
		return errors.New("expected a mount namespace descriptor")
	}
	if kind, err := unix.IoctlRetInt(fds[0], unix.NS_GET_NSTYPE); err != nil || kind != unix.CLONE_NEWNS {
		return errors.New("invalid mount namespace descriptor")
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	if message.Teardown {
		if len(fds) != 1 {
			return errors.New("expected only a mount namespace descriptor")
		}
		_ = conn.SetDeadline(time.Now().Add(guestTeardownTimeout + 30*time.Second))
		return g.teardown(root, fds[0])
	}
	if len(fds) != 2 {
		return errors.New("expected mount namespace and target directory descriptors")
	}
	_ = conn.SetDeadline(time.Now().Add(time.Minute))
	volume, err := g.mount(root, message.Volume)
	if err != nil {
		return err
	}
	mountpoint, err := os.Open(filepath.Join(g.dir, message.Volume))
	if err != nil {
		return err
	}
	defer mountpoint.Close()
	if !onDevice(int(mountpoint.Fd()), volume.dev) {
		return errors.New("cache volume no longer mounted")
	}
	return bindWorker(mountpoint, fds[0], fds[1], nil)
}

// open opens a directory of a volume this broker mounted, without following
// links out of it.
func (g *guestVolumes) open(directory, name string) (*os.File, error) {
	g.mu.Lock()
	volume := g.mounted[directory]
	g.mu.Unlock()
	if volume == nil {
		return nil, errors.New("cache volume not mounted")
	}
	root, err := os.OpenRoot(filepath.Join(g.dir, directory))
	if err != nil {
		return nil, err
	}
	defer root.Close()
	file, err := root.OpenFile(name, os.O_RDONLY|unix.O_DIRECTORY|unix.O_NOFOLLOW, 0)
	if err != nil {
		return nil, err
	}
	if !onDevice(int(file.Fd()), volume.dev) {
		file.Close()
		return nil, errors.New("cache volume no longer mounted")
	}
	return file, nil
}

// mount loop-mounts the directory's image at its private mountpoint, once.
func (g *guestVolumes) mount(root *os.Root, directory string) (*guestVolume, error) {
	if volume := g.mounted[directory]; volume != nil {
		return volume, nil
	}
	image, err := root.OpenFile(directory+"/"+guestVolumeImage, os.O_RDWR|unix.O_NOFOLLOW, 0)
	if err != nil {
		return nil, err
	}
	defer image.Close()
	info, err := image.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return nil, errors.New("cache volume image unavailable")
	}
	grow := filesystemSmaller(image, info.Size())
	mountpoint := filepath.Join(g.dir, directory)
	if err := os.MkdirAll(mountpoint, 0700); err != nil {
		return nil, err
	}
	device, loop, err := attachLoop(image)
	if err != nil {
		return nil, err
	}
	// The mount holds the device; autoclear detaches it once that goes.
	err = unix.Mount(device, mountpoint, "ext4", unix.MS_NODEV|unix.MS_NOSUID, "")
	loop.Close()
	if err != nil {
		return nil, fmt.Errorf("mount cache volume: %w", err)
	}
	if grow {
		// The host enlarged the image; a failure keeps the saved size.
		ctx, cancel := context.WithTimeout(context.Background(), 40*time.Second)
		if err := g.resize(ctx, device); err != nil {
			fmt.Fprintf(os.Stderr, "Tuist cache volume: growing %s failed: %v\n", directory, err)
		}
		cancel()
	}
	var stat unix.Stat_t
	var now unix.Timespec
	if err := unix.Stat(mountpoint, &stat); err == nil {
		err = unix.ClockGettime(unix.CLOCK_REALTIME_COARSE, &now)
	}
	entries, entriesErr := volumeEntries(mountpoint)
	if err != nil || entriesErr != nil || os.Chmod(mountpoint, 0777) != nil {
		_ = unix.Unmount(mountpoint, 0)
		return nil, errors.Join(errors.New("cache volume unavailable after mounting"), err, entriesErr)
	}
	volume := &guestVolume{device: device, dev: stat.Dev, attached: now.Nano(), entries: entries}
	g.mounted[directory] = volume
	return volume, nil
}

// attachLoop gives the image a free loop device that detaches itself once its
// last user closes it.
func attachLoop(image *os.File) (string, *os.File, error) {
	// A privileged container's /dev in the Kata guest has the loop devices
	// that existed when it started, but not the control node.
	if err := unix.Mknod("/dev/loop-control", unix.S_IFCHR|0600, int(unix.Mkdev(10, 237))); err != nil && !errors.Is(err, unix.EEXIST) {
		return "", nil, fmt.Errorf("create loop control device: %w", err)
	}
	control, err := os.OpenFile("/dev/loop-control", os.O_RDWR, 0)
	if err != nil {
		return "", nil, err
	}
	defer control.Close()
	var last error
	for range 8 {
		number, err := unix.IoctlRetInt(int(control.Fd()), unix.LOOP_CTL_GET_FREE)
		if err != nil {
			return "", nil, err
		}
		device := "/dev/loop" + strconv.Itoa(number)
		if _, err := os.Stat(device); os.IsNotExist(err) {
			if err := unix.Mknod(device, unix.S_IFBLK|0660, int(unix.Mkdev(7, uint32(number)))); err != nil && !os.IsExist(err) {
				return "", nil, err
			}
		}
		loop, err := os.OpenFile(device, os.O_RDWR, 0)
		if err != nil {
			return "", nil, err
		}
		config := unix.LoopConfig{Fd: uint32(image.Fd())}
		config.Info.Flags = unix.LO_FLAGS_AUTOCLEAR
		// Another process may take the same free device first.
		if last = unix.IoctlLoopConfigure(int(loop.Fd()), &config); last == nil {
			return device, loop, nil
		}
		loop.Close()
		if !errors.Is(last, unix.EBUSY) {
			break
		}
	}
	return "", nil, fmt.Errorf("attach loop device: %w", last)
}

// filesystemSmaller reports whether the ext4 filesystem in image leaves more
// than resize2fs's tail unused, as the host checks for its own mounts.
func filesystemSmaller(image *os.File, size int64) bool {
	var sb [1024]byte
	if _, err := image.ReadAt(sb[:], 1024); err != nil || binary.LittleEndian.Uint16(sb[0x38:]) != 0xEF53 || binary.LittleEndian.Uint32(sb[0x18:]) > 6 {
		return false
	}
	blocks := uint64(binary.LittleEndian.Uint32(sb[0x04:]))
	if binary.LittleEndian.Uint32(sb[0x60:])&0x80 != 0 {
		blocks |= uint64(binary.LittleEndian.Uint32(sb[0x150:])) << 32
	}
	return int64(blocks<<(10+binary.LittleEndian.Uint32(sb[0x18:])))+64<<20 < size
}

// guestReport is the host's VolumeReport.
type guestReport struct {
	Clean         bool  `json:"clean"`
	Changed       bool  `json:"changed"`
	UsedBytes     int64 `json:"used_bytes"`
	CapacityBytes int64 `json:"capacity_bytes"`
}

// teardown unmounts every volume from the client's namespace at ns, checks,
// trims and measures each, unmounts it here and reports it beside its image.
func (g *guestVolumes) teardown(root *os.Root, ns int) error {
	if len(g.mounted) == 0 {
		return nil
	}
	var devices []string
	for _, volume := range g.mounted {
		devices = append(devices, strconv.FormatUint(uint64(unix.Major(volume.dev)), 10)+":"+strconv.FormatUint(uint64(unix.Minor(volume.dev)), 10))
	}
	// The job's processes are gone: whatever still holds a bind is reported
	// unclean below, never published.
	unmountErr := unmountWorker(ns, g.dir, devices)
	var failures []error
	for directory, volume := range g.mounted {
		report, err := g.finish(root, directory, volume)
		report.Clean = report.Clean && unmountErr == nil
		failures = append(failures, err, writeGuestFile(root, directory+"/"+guestVolumeReport, report))
		delete(g.mounted, directory)
	}
	return errors.Join(append(failures, unmountErr)...)
}

// finish checks, trims and measures one volume, copies its path manifest
// beside its image and unmounts it. The report is clean only when its writes
// reached the image, ext4 recorded no errors and the filesystem is gone.
func (g *guestVolumes) finish(root *os.Root, directory string, volume *guestVolume) (guestReport, error) {
	mountpoint := filepath.Join(g.dir, directory)
	report := guestReport{}
	target, err := os.Open(mountpoint)
	if err != nil {
		return report, err
	}
	if !onDevice(int(target.Fd()), volume.dev) {
		target.Close()
		return report, errors.New("cache volume no longer mounted")
	}
	report.Changed = changedSince(mountpoint, volume)
	// syncfs reports delayed write-back errors once; FITRIM must come after it.
	checkErr := unix.Syncfs(int(target.Fd()))
	if checkErr == nil {
		checkErr = ext4Errors(volume.dev)
	}
	_ = trim(int(target.Fd()))
	var st unix.Statfs_t
	if err := unix.Fstatfs(int(target.Fd()), &st); err == nil {
		report.UsedBytes, report.CapacityBytes = int64(st.Blocks-st.Bfree)*int64(st.Bsize), int64(st.Blocks)*int64(st.Bsize)
	}
	manifest := readVolumeManifest(mountpoint)
	target.Close()
	if manifest != nil {
		_ = writeGuestFile(root, directory+"/"+manifestName, json.RawMessage(manifest))
	}
	if err := unix.Unmount(mountpoint, 0); err != nil {
		_ = unix.Unmount(mountpoint, unix.MNT_DETACH)
		return report, errors.Join(checkErr, fmt.Errorf("unmount cache volume: %w", err))
	}
	report.Clean = checkErr == nil && released(volume.dev)
	return report, checkErr
}

// changedSince reports whether the volume's top-level entries differ from
// those it was mounted with, or any entry's ctime is not before the mount.
// Writing, renaming, deleting or changing an entry's metadata updates its ctime
// or its parent's, which no tool can set back. The walk stops at the first.
func changedSince(mountpoint string, volume *guestVolume) bool {
	if entries, err := volumeEntries(mountpoint); err != nil || !slices.Equal(entries, volume.entries) {
		return true
	}
	changed := false
	err := filepath.WalkDir(mountpoint, func(entry string, _ fs.DirEntry, err error) error {
		if err != nil || entry == mountpoint {
			return err
		}
		var stat unix.Stat_t
		if err := unix.Lstat(entry, &stat); err != nil {
			return err
		}
		if stat.Ctim.Nano() >= volume.attached {
			changed = true
			return fs.SkipAll
		}
		return nil
	})
	return changed || err != nil
}

func volumeEntries(path string) ([]string, error) {
	entries, err := os.ReadDir(path)
	if err != nil {
		return nil, err
	}
	names := []string{}
	for _, entry := range entries {
		names = append(names, entry.Name())
	}
	return names, nil
}

func blockName(dev uint64) string {
	link, err := os.Readlink("/sys/dev/block/" + strconv.FormatUint(uint64(unix.Major(dev)), 10) + ":" + strconv.FormatUint(uint64(unix.Minor(dev)), 10))
	if err != nil {
		return ""
	}
	return filepath.Base(link)
}

func ext4Errors(dev uint64) error {
	data, err := os.ReadFile(filepath.Join("/sys/fs/ext4", blockName(dev), "errors_count"))
	if err != nil {
		return err
	}
	if count, err := strconv.ParseUint(strings.TrimSpace(string(data)), 10, 64); err != nil || count != 0 {
		return errors.New("ext4 reported errors during the job")
	}
	return nil
}

// released waits for the filesystem on dev to go away: another mount that
// still holds it would keep writing after the report.
func released(dev uint64) bool {
	name := blockName(dev)
	for range 100 {
		if _, err := os.Stat(filepath.Join("/sys/fs/ext4", name)); name != "" && os.IsNotExist(err) {
			return true
		}
		time.Sleep(50 * time.Millisecond)
	}
	return false
}

// fitrim is FITRIM, _IOWR('X', 121, struct fstrim_range).
const fitrim = 0xc0185879

func trim(fd int) error {
	trim := struct{ start, length, minLength uint64 }{0, math.MaxUint64, 0}
	if _, _, errno := unix.Syscall(unix.SYS_IOCTL, uintptr(fd), fitrim, uintptr(unsafe.Pointer(&trim))); errno != 0 {
		return errno
	}
	return nil
}

// readVolumeManifest returns the volume's path manifest, read without
// following links and bounded as the host reads it.
func readVolumeManifest(mountpoint string) []byte {
	root, err := os.OpenRoot(mountpoint)
	if err != nil {
		return nil
	}
	defer root.Close()
	file, err := root.OpenFile(manifestName, os.O_RDONLY|unix.O_NOFOLLOW, 0)
	if err != nil {
		return nil
	}
	defer file.Close()
	if info, err := file.Stat(); err != nil || !info.Mode().IsRegular() {
		return nil
	}
	data, err := io.ReadAll(io.LimitReader(file, 64<<10+1))
	if err != nil || len(data) > 64<<10 || !json.Valid(data) {
		return nil
	}
	return data
}

// writeGuestFile replaces name, never writing through a link a job left there.
func writeGuestFile(root *os.Root, name string, value any) error {
	data, err := json.Marshal(value)
	if err != nil {
		return err
	}
	if err := root.Remove(name); err != nil && !os.IsNotExist(err) {
		return err
	}
	file, err := root.OpenFile(name, os.O_CREATE|os.O_EXCL|os.O_WRONLY|unix.O_NOFOLLOW, 0644)
	if err != nil {
		return err
	}
	_, err = file.Write(data)
	return errors.Join(err, file.Close())
}

func onDevice(fd int, dev uint64) bool {
	var stat unix.Stat_t
	return unix.Fstat(fd, &stat) == nil && stat.Dev == dev
}

// unmountWorker removes, in the namespace at ns, every mount of the devices
// (major:minor) outside the broker's own mount directory, deepest first.
func unmountWorker(ns int, own string, devices []string) error {
	executable, err := os.Executable()
	if err != nil {
		return err
	}
	nsFD, err := unix.FcntlInt(uintptr(ns), unix.F_DUPFD_CLOEXEC, 0)
	if err != nil {
		return err
	}
	namespace := os.NewFile(uintptr(nsFD), "namespace")
	defer namespace.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, executable, append([]string{"volume-unmount", own}, devices...)...)
	cmd.ExtraFiles = []*os.File{namespace}
	if output, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("volume unmount worker: %s (%w)", strings.TrimSpace(string(output)), err)
	}
	return nil
}

// volumeUnmount runs in the worker as `volume-unmount OWN DEVICE...`: it enters
// the namespace at fd 3 and unmounts every mount of the devices there, except
// those under OWN, the broker's mounts when the namespace is its own.
func volumeUnmount(args []string) error {
	if len(args) < 2 || !filepath.IsAbs(args[0]) {
		return errors.New("usage: volume-unmount OWN DEVICE...")
	}
	own, devices := args[0], args[1:]
	runtime.LockOSThread()
	// The target namespace's /proc belongs to a PID namespace this process is
	// not in, where /proc/self resolves to nothing. This one's /proc, opened
	// first, describes the thread's mounts as of the read, so after the switch.
	proc, err := os.Open("/proc")
	if err != nil {
		return err
	}
	defer proc.Close()
	if err := unix.Unshare(unix.CLONE_FS); err != nil {
		return err
	}
	if err := unix.Setns(3, unix.CLONE_NEWNS); err != nil {
		return fmt.Errorf("enter mount namespace: %w", err)
	}
	fd, err := unix.Openat(int(proc.Fd()), "thread-self/mountinfo", unix.O_RDONLY|unix.O_CLOEXEC, 0)
	if err != nil {
		return fmt.Errorf("read mounts: %w", err)
	}
	mountinfo := os.NewFile(uintptr(fd), "mountinfo")
	var targets []string
	scanner := bufio.NewScanner(mountinfo)
	for scanner.Scan() {
		fields := strings.Fields(scanner.Text())
		if len(fields) > 4 && slices.Contains(devices, fields[2]) && !containsPath(own, unescapeMountinfo(fields[4])) {
			targets = append(targets, unescapeMountinfo(fields[4]))
		}
	}
	mountinfo.Close()
	var failures []error
	for _, target := range slices.Backward(targets) {
		if err := unix.Unmount(target, unix.UMOUNT_NOFOLLOW); err != nil && !errors.Is(err, unix.EINVAL) {
			failures = append(failures, fmt.Errorf("%s: %w", target, err))
		}
	}
	return errors.Join(failures...)
}

// unescapeMountinfo decodes the octal escapes mountinfo uses for spaces,
// tabs, newlines and backslashes.
func unescapeMountinfo(value string) string {
	var out strings.Builder
	for i := 0; i < len(value); i++ {
		if value[i] == '\\' && i+3 < len(value) {
			if n, err := strconv.ParseUint(value[i+1:i+4], 8, 8); err == nil {
				out.WriteByte(byte(n))
				i += 3
				continue
			}
		}
		out.WriteByte(value[i])
	}
	return out.String()
}
