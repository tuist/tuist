// Package toolsdrive describes the read-only drive that carries the guest
// binaries apart from the template's rootfs, so a template does not have to
// be rebuilt when they change. sbx-boot, the initramfs init, finds the drive
// by its filesystem label, binds each file over its path in the rootfs and
// starts the rootfs's init from there. The drive is a virtio block disk or a
// virtio-pmem device, which sbx-boot mounts with DAX so the guest reads it
// from the host's pages instead of copying it into its own page cache.
package toolsdrive

import (
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

// Label is the drive's ext4 volume label. The guest finds the drive by it
// rather than by device name, since the optional cache drive shifts the
// numbering.
const Label = "sbx-tools"

// Files are the binaries the drive carries, each at the path it takes in the
// guest (relative to the root of both).
var Files = []string{
	"sbin/sbx-init",
	"usr/local/bin/sbx-agent",
	"usr/local/bin/sbx-worker",
	"usr/local/bin/sbx-executor",
	"usr/local/bin/sbx-template-prepare",
	// The Tuist CLI (tuist-cli.env), so its bumps reach repository disk
	// snapshots without changing their rootfs.
	"usr/local/bin/tuist",
}

const (
	superblockOffset = 1024
	magicOffset      = superblockOffset + 0x38
	labelOffset      = superblockOffset + 0x78
	labelBytes       = 16
	ext4Magic        = 0xEF53
)

// Ext4Label reads the volume label of the ext2/3/4 filesystem at path. ok is
// false when path holds no ext4 superblock (a blank cache placeholder reads
// as zeros).
func Ext4Label(path string) (label string, ok bool, err error) {
	f, err := os.Open(path)
	if err != nil {
		return "", false, err
	}
	defer f.Close()
	var sb [labelOffset + labelBytes - superblockOffset]byte
	if _, err := f.ReadAt(sb[:], superblockOffset); err != nil {
		if errors.Is(err, io.EOF) {
			return "", false, nil
		}
		return "", false, fmt.Errorf("read superblock of %s: %w", path, err)
	}
	if binary.LittleEndian.Uint16(sb[magicOffset-superblockOffset:]) != ext4Magic {
		return "", false, nil
	}
	name := sb[labelOffset-superblockOffset:]
	if i := strings.IndexByte(string(name), 0); i >= 0 {
		name = name[:i]
	}
	return string(name), true, nil
}

// PmemMarker is an empty file at the root of the initramfs saying that its
// sbx-boot also looks for the drive on virtio-pmem devices. The initramfs and
// the drive always travel together, so sandboxd attaches the drive as pmem
// only when the initramfs it boots with carries this file; an older one
// scans virtio disks only.
const PmemMarker = "sbx-boot-pmem"

// IsPmem reports whether dev, as Find returns it, is a virtio-pmem device.
func IsPmem(dev string) bool {
	return strings.HasPrefix(filepath.Base(dev), "pmem")
}

// Find returns the device in devDir of the first virtio disk or virtio-pmem
// device listed in sysBlock (/sys/block) whose filesystem carries Label.
func Find(sysBlock, devDir string) (string, error) {
	entries, err := os.ReadDir(sysBlock)
	if err != nil {
		return "", err
	}
	names := make([]string, 0, len(entries))
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), "vd") || IsPmem(e.Name()) {
			names = append(names, e.Name())
		}
	}
	sort.Strings(names)
	for _, name := range names {
		dev := filepath.Join(devDir, name)
		label, ok, err := Ext4Label(dev)
		if err == nil && ok && label == Label {
			return dev, nil
		}
	}
	return "", fmt.Errorf("no disk labelled %s among %v", Label, names)
}
