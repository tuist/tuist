//go:build darwin

package podagent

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

	"golang.org/x/sys/unix"

	cachevolumes "github.com/tuist/tuist/infra/runner-cache"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/guestimage"
)

func createCustomImage(ctx context.Context, path string, bytes int64) error {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	_, err := exec.CommandContext(ctx, "hdiutil", "create", "-sectors", strconv.FormatInt(bytes/512, 10), "-fs", "APFS", "-volname", "TuistCustomCache", "-type", "SPARSE", "-quiet", path).CombinedOutput()
	if ctx.Err() != nil {
		return ctx.Err()
	}
	return err
}

// createCustomDisk formats an empty ASIF image holding one APFS volume named
// for its lineage, which the guest mounts once Tart hot-plugs the image.
func createCustomDisk(ctx context.Context, slot cachevolumes.Slot, path string, bytes int64) error {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	size := strconv.FormatInt((bytes+999_999_999)/1_000_000_000, 10) + "G"
	out, err := exec.CommandContext(ctx, "diskutil", "image", "create", "blank", "--fs", "APFS", "--format", "ASIF", "--size", size, "--volumeName", cachevolumes.DiskVolumeName(slot.Scope), path).CombinedOutput()
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if err != nil {
		return fmt.Errorf("%w (%s)", err, strings.TrimSpace(string(out)))
	}
	return nil
}

// growCustomImage extends a private copy's image to bytes, never shrinking it.
// The guest grows the APFS container after attaching it.
func growCustomImage(ctx context.Context, path string, bytes int64) error {
	return growImage(ctx, path, bytes, guestimage.Sparse)
}

// growCustomDisk is growCustomImage for an ASIF image, whose guest grows the
// container once the disk appears.
func growCustomDisk(ctx context.Context, path string, bytes int64) error {
	return growImage(ctx, path, bytes, guestimage.ASIF)
}

// growImage grows a clone and swaps it in, so a failure leaves the image at
// its saved size.
func growImage(ctx context.Context, path string, bytes int64, format guestimage.Format) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	size, err := imageSize(path, format)
	if err != nil || size >= bytes {
		return err
	}
	grown := path + ".grow"
	if err := os.Remove(grown); err != nil && !os.IsNotExist(err) {
		return err
	}
	defer os.Remove(grown)
	if err := unix.Clonefile(path, grown, unix.CLONE_NOFOLLOW); err != nil {
		return err
	}
	file, err := os.OpenFile(grown, os.O_RDWR|unix.O_NOFOLLOW, 0)
	if err != nil {
		return err
	}
	defer file.Close()
	image, err := guestimage.Open(file, format)
	if err != nil {
		return err
	}
	if err := image.Grow(bytes); err != nil {
		return err
	}
	return os.Rename(grown, path)
}

func imageSize(path string, format guestimage.Format) (int64, error) {
	file, err := os.OpenFile(path, os.O_RDONLY|unix.O_NOFOLLOW, 0)
	if err != nil {
		return 0, err
	}
	defer file.Close()
	image, err := guestimage.Open(file, format)
	if err != nil {
		return 0, err
	}
	return image.Size(), nil
}

func verifyCustomImage(path string, room func() error) (int64, error) {
	return verifyImage(path, guestimage.Sparse, room)
}

func verifyCustomDisk(path string, room func() error) (int64, error) {
	return verifyImage(path, guestimage.ASIF, room)
}

// verifyImage checks the image's APFS container and returns the bytes it holds,
// which is what the guest's statfs reported before it detached.
//
// Never attach the image: even unmounted and read-only, that hands the guest's
// bytes to the kernel's partition and APFS drivers and to root daemons.
//
// ErrWithheld means the host lacked the room or time to check the image, which
// says nothing about it.
func verifyImage(path string, format guestimage.Format, room func() error) (held int64, err error) {
	defer func() {
		if errors.Is(err, unix.ENOSPC) || errors.Is(err, unix.EDQUOT) {
			err = fmt.Errorf("%w: %v", cachevolumes.ErrPressure, err)
		}
	}()
	file, err := os.OpenFile(path, os.O_RDONLY|unix.O_NOFOLLOW, 0)
	if err != nil {
		return 0, err
	}
	defer file.Close()
	image, err := guestimage.Open(file, format)
	if err != nil {
		return 0, err
	}
	container := path + ".fsck"
	if err := os.Remove(container); err != nil && !os.IsNotExist(err) {
		return 0, err
	}
	scratch, err := os.OpenFile(container, os.O_RDWR|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return 0, err
	}
	defer os.Remove(container)
	defer scratch.Close()
	// It reads the whole image, as compressing it for upload does next.
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Minute)
	defer cancel()
	held, err = image.CopyMetadata(ctx, &scratchFile{File: scratch, room: room})
	if ctx.Err() != nil {
		return 0, fmt.Errorf("%w: copy metadata: %w", cachevolumes.ErrWithheld, ctx.Err())
	}
	if err != nil {
		return 0, err
	}
	return held, checkContainer(container)
}

// scratchFile keeps a file written from its start to its end sparse, and stops
// with room's error once the host has none left for it.
type scratchFile struct {
	*os.File
	room            func() error
	end, sinceCheck int64
}

// roomEvery is how much is written between checks for room.
const roomEvery = 64 << 20

func (f *scratchFile) WriteAt(p []byte, off int64) (int, error) {
	if f.end == 0 || f.sinceCheck >= roomEvery {
		if err := f.room(); err != nil {
			return 0, err
		}
		f.sinceCheck = 0
	}
	n, err := f.File.WriteAt(p, off)
	if err != nil {
		return n, err
	}
	// APFS allocates a gap of up to 16 MB before a write, which made the copy of
	// 12 MB of metadata take 594 MB. fpunchhole_t is the start of an fstore_t.
	if off > f.end {
		hole := unix.Fstore_t{Offset: f.end, Length: off - f.end}
		if err := unix.FcntlFstore(f.Fd(), unix.F_PUNCHHOLE, &hole); err != nil {
			return n, fmt.Errorf("punch hole: %w", err)
		}
	}
	f.end, f.sinceCheck = off+int64(n), f.sinceCheck+int64(n)
	return n, nil
}

// fsckProfile lets fsck_apfs read itself, the system libraries and one file. It
// parses what a guest wrote, so it gets no other file, no write, no network and
// no service to talk to.
const fsckProfile = `(version 1)
(deny default)
(import "dyld-support.sb")
(allow process-exec* (literal (param "FSCK")))
(allow file-read* (literal (param "FSCK")) (literal (param "CONTAINER")))
`

func checkContainer(path string) error {
	fsck, err := filepath.EvalSymlinks("/sbin/fsck_apfs")
	if err != nil {
		return err
	}
	// The sandbox matches resolved paths.
	if path, err = filepath.EvalSymlinks(path); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/usr/bin/sandbox-exec", "-p", fsckProfile, "-D", "FSCK="+fsck, "-D", "CONTAINER="+path, fsck, "-n", path)
	cmd.Env = []string{}
	out, err := cmd.CombinedOutput()
	if ctx.Err() != nil {
		return fmt.Errorf("%w: fsck_apfs: %w", cachevolumes.ErrWithheld, ctx.Err())
	}
	// This includes a sandbox that does not start. It must count as a failed save,
	// which alerts; ErrWithheld alone does not, but a timeout still counts.
	if err != nil {
		return fmt.Errorf("fsck_apfs: %w (%s)", err, lastLines(string(out)))
	}
	return nil
}

// lastLines keeps the end of fsck's report, where its verdict is.
func lastLines(out string) string {
	lines := strings.Split(strings.TrimSpace(out), "\n")
	return strings.Join(lines[max(0, len(lines)-5):], "; ")
}

var customDisk = regexp.MustCompile(`^/dev/disk[0-9]+$`)

// Older agents attached images to inspect them. Reclaim what one left behind,
// found by backing path, so its image can be removed.
func detachCustomInspection(path string) error {
	out, err := runCmd(time.Minute, "hdiutil", "info")
	if err != nil {
		return err
	}
	inspecting := false
	for _, line := range strings.Split(out, "\n") {
		if strings.HasPrefix(line, "image-path") {
			_, value, ok := strings.Cut(line, ":")
			inspecting = ok && strings.TrimSpace(value) == path
		}
		fields := strings.Fields(line)
		if inspecting && len(fields) > 0 && customDisk.MatchString(fields[0]) {
			if _, err := runCmd(time.Minute, "hdiutil", "detach", fields[0], "-quiet"); err != nil {
				return err
			}
			inspecting = false
		}
	}
	mount := path + ".mount"
	info, err := os.Stat(mount)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	parent, err := os.Stat(filepath.Dir(mount))
	if err != nil {
		return err
	}
	if info.Sys().(*syscall.Stat_t).Dev != parent.Sys().(*syscall.Stat_t).Dev {
		if _, err = runCmd(time.Minute, "hdiutil", "detach", mount, "-quiet"); err != nil {
			return err
		}
	}
	return os.Remove(mount)
}
