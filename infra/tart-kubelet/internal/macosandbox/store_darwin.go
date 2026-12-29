//go:build darwin

package macosandbox

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
)

// NewStoreVolumes is the store volume on this host's boot APFS container.
func NewStoreVolumes() storeVolumes { return diskutilVolumes{} }

type diskutilVolumes struct{}

// diskutil runs diskutil as root, which tart-kubelet's user may (bootstrap's
// sudoers entry), with stdin holding at most a passphrase.
func diskutil(ctx context.Context, stdin []byte, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, "/usr/bin/sudo", append([]string{"-n", "/usr/sbin/diskutil"}, args...)...)
	if stdin != nil {
		cmd.Stdin = bytes.NewReader(stdin)
	}
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("diskutil %s: %w: %s", args[0], err, bytes.TrimSpace(stderr.Bytes()))
	}
	return out, nil
}

// diskutilPlist decodes a diskutil -plist answer through plutil's JSON.
func diskutilPlist(ctx context.Context, into any, args ...string) error {
	out, err := diskutil(ctx, nil, args...)
	if err != nil {
		return err
	}
	cmd := exec.CommandContext(ctx, "/usr/bin/plutil", "-convert", "json", "-o", "-", "-")
	cmd.Stdin = bytes.NewReader(out)
	converted, err := cmd.Output()
	if err != nil {
		return fmt.Errorf("plutil: %w", err)
	}
	return json.Unmarshal(converted, into)
}

func (diskutilVolumes) Mounted(ctx context.Context, path string) (bool, error) {
	resolved, err := filepath.EvalSymlinks(path)
	if os.IsNotExist(err) {
		return false, nil
	} else if err != nil {
		return false, err
	}
	// diskutil info fails on a directory that is no volume's root, as the
	// plain store is, so only a mount point is asked about.
	if root, err := isMountPoint(resolved); err != nil || !root {
		return false, err
	}
	var info struct{ VolumeName, MountPoint string }
	if err := diskutilPlist(ctx, &info, "info", "-plist", resolved); err != nil {
		return false, err
	}
	return info.VolumeName == storeVolumeName && info.MountPoint == resolved, nil
}

func (diskutilVolumes) Device(ctx context.Context) (string, error) {
	var list struct {
		Containers []struct {
			Volumes []struct{ Name, DeviceIdentifier string }
		}
	}
	if err := diskutilPlist(ctx, &list, "apfs", "list", "-plist"); err != nil {
		return "", err
	}
	device := ""
	for _, c := range list.Containers {
		for _, v := range c.Volumes {
			if v.Name != storeVolumeName {
				continue
			}
			if device != "" {
				return "", fmt.Errorf("more than one %s volume", storeVolumeName)
			}
			device = v.DeviceIdentifier
		}
	}
	return device, nil
}

func (diskutilVolumes) Create(ctx context.Context, path string, passphrase []byte) error {
	// The boot container, which the runner cache volume shares too.
	var data struct{ APFSContainerReference string }
	if err := diskutilPlist(ctx, &data, "info", "-plist", "/System/Volumes/Data"); err != nil {
		return err
	}
	if data.APFSContainerReference == "" {
		return fmt.Errorf("no APFS container backs /System/Volumes/Data")
	}
	if _, err := diskutil(ctx, passphrase, "apfs", "addVolume", data.APFSContainerReference, "APFS", storeVolumeName, "-stdinpassphrase", "-mountpoint", path); err != nil {
		return err
	}
	return own(ctx, path)
}

func (diskutilVolumes) Unlock(ctx context.Context, device, path string, passphrase []byte) error {
	// An unlocked volume refuses unlockVolume; mounting it is what is left.
	_, unlockErr := diskutil(ctx, passphrase, "apfs", "unlockVolume", device, "-stdinpassphrase", "-nomount")
	if _, err := diskutil(ctx, nil, "mount", "-mountPoint", path, device); err != nil {
		if unlockErr != nil {
			return unlockErr
		}
		return err
	}
	return own(ctx, path)
}

func (diskutilVolumes) Delete(ctx context.Context, device string) error {
	_, err := diskutil(ctx, nil, "apfs", "deleteVolume", device)
	return err
}

// own gives the mounted volume to this process's user, as the runner cache
// volume's bootstrap does: auto-mounted volumes ignore ownership otherwise.
func own(ctx context.Context, path string) error {
	if _, err := diskutil(ctx, nil, "enableOwnership", path); err != nil {
		return err
	}
	if out, err := exec.CommandContext(ctx, "/usr/bin/sudo", "-n", "/usr/sbin/chown", strconv.Itoa(os.Getuid()), path).CombinedOutput(); err != nil {
		return fmt.Errorf("chown %s: %w: %s", path, err, out)
	}
	return os.Chmod(path, 0700)
}
