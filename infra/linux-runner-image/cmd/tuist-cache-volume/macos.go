package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"golang.org/x/sys/unix"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

const macShare = "/Volumes/My Shared Files/custom-cache"
const macMountRoot = "/Users/runner/.tuist-custom-cache"

var reasonPattern = regexp.MustCompile(`^[a-z_]{1,32}$`)

const macAttachAttempts = 3

var macAttachRetry = time.Second

type macResponse struct {
	Directory string `json:"directory"`
	ID        string `json:"id"`
	Warm      bool   `json:"warm"`
	Error     string `json:"error"`
	Reason    string `json:"reason"`
	// Volume names the APFS volume of a volume the host hot-plugged as a USB
	// disk, in place of an image in the share.
	Volume string `json:"volume"`
}

func macUnavailable(reason string) error {
	switch reason {
	case "timeout":
		return errors.New("the saved volume is still downloading to this runner host; later jobs on this host will use it")
	case "capacity":
		return errors.New("this runner host has no room for the volume right now")
	case "denied":
		return errors.New("the Tuist server did not authorize a volume for this job")
	case "execution_pending":
		return errExecutionPending
	default:
		return errors.New("cache unavailable")
	}
}

func acquireMac(key string, size int64) (string, string, bool, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	attachImage := func(image, mountPoint string) error {
		return attachMacVolume(ctx, image, mountPoint, macRun, func(args ...string) error { return macCommandContext(ctx, args...) })
	}
	var mountBlock func(volume, mountPoint string) error
	if imagesOnShareLoseWrites(ctx) {
		mountBlock = func(volume, mountPoint string) error { return mountMacBlockVolume(ctx, volume, mountPoint, macRun) }
	}
	return acquireMacAt(ctx, key, size, macShare, macMountRoot, attachImage, mountBlock)
}
func macCommandContext(ctx context.Context, args ...string) error {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	command := exec.CommandContext(ctx, "hdiutil", args...)
	// The image helper must survive job cleanup until dispatch performs a clean detach.
	command.Env = slices.DeleteFunc(command.Environ(), func(variable string) bool {
		return strings.HasPrefix(variable, "RUNNER_TRACKING_ID=")
	})
	if out, err := command.CombinedOutput(); err != nil {
		output := strings.TrimSpace(string(out))
		if len(output) > 512 {
			output = output[:512]
		}
		return fmt.Errorf("hdiutil %s: %w (%s)", args[0], err, output)
	}
	return nil
}

// imagesOnShareLoseWrites reports whether this guest's disk image driver loses
// writes to an image whose file is on the VM's virtio-fs share, as every cache
// volume and cached checkout is. macOS 27 guests do: files written to such an
// image read back zeroed or stale once the guest evicts its cache, while raw
// files on the share and images on the guest's own disk stay intact, and macOS
// 26 guests on the same hosts never lost a write
// (.github/workflows/golden-gate-volume-e2e.yml on 2026-11-26). They ask for no
// volume until volumes reach guests another way.
func imagesOnShareLoseWrites(ctx context.Context) bool {
	out, err := macRun(ctx, nil, "sw_vers", "-productVersion")
	major, convErr := strconv.Atoi(strings.SplitN(strings.TrimSpace(string(out)), ".", 2)[0])
	return err == nil && convErr == nil && major >= 27
}

// mountMacBlockVolume mounts the APFS volume named volume at mountPoint once the
// USB disk the host hot-plugged appears. The host may have enlarged the image,
// so the container first grows to fill it, while mounted. Disk Arbitration
// mounts a new USB volume under /Volumes, possibly again after the volume is
// unmounted, so the volume is mounted hidden at mountPoint until it stays there.
func mountMacBlockVolume(ctx context.Context, volume, mountPoint string, run macRunner) error {
	// TEMPORARY (golden-gate-usb-profile): where a block attach spends its time.
	start, phase := time.Now(), time.Now()
	var timings []string
	mark := func(name string) {
		timings = append(timings, fmt.Sprintf("%s=%.2fs", name, time.Since(phase).Seconds()))
		phase = time.Now()
	}
	defer func() {
		fmt.Fprintf(os.Stderr, "TIMING block mount %s total=%.2fs\n", strings.Join(timings, " "), time.Since(start).Seconds())
	}()
	var device string
	for device == "" {
		device, _ = macMountedVolume(ctx, run, volume)
		if device != "" {
			break
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("the cache volume %s did not appear: %w", volume, ctx.Err())
		case <-time.After(250 * time.Millisecond):
		}
	}
	mark("disk")
	// TEMPORARY (golden-gate-usb-profile): the first diskutil call that
	// changes a new USB volume waits about 10 s. Sample what the guest is
	// doing with the disk meanwhile.
	sampleCtx, stopSampling := context.WithCancel(ctx)
	sampled := make(chan struct{})
	go func() {
		defer close(sampled)
		last := ""
		for {
			mounts, _ := exec.CommandContext(sampleCtx, "/sbin/mount").Output()
			procs, _ := exec.CommandContext(sampleCtx, "/bin/ps", "-axo", "pid,etime,%cpu,command").Output()
			var lines []string
			for _, line := range strings.Split(string(mounts), "\n") {
				if strings.Contains(line, "/dev/"+device+" ") {
					lines = append(lines, "mount: "+line)
				}
			}
			for _, line := range strings.Split(string(procs), "\n") {
				for _, name := range []string{"fsck", "mds", "mdworker", "diskarbitration", "apfs", "diskutil", "revisiond", "fseventsd", "quicklook", "deleted"} {
					if strings.Contains(strings.ToLower(line), name) && !strings.Contains(line, "/bin/ps") {
						lines = append(lines, "proc: "+strings.TrimSpace(line))
						break
					}
				}
			}
			if now := strings.Join(lines, "\n"); now != last {
				fmt.Fprintf(os.Stderr, "SAMPLE +%.2fs\n%s\n", time.Since(start).Seconds(), now)
				last = now
			}
			select {
			case <-sampleCtx.Done():
				return
			case <-time.After(500 * time.Millisecond):
			}
		}
	}()
	defer func() { stopSampling(); <-sampled }()
	// diskutil's unmount waits about 10 s on Disk Arbitration with the disk
	// idle; the BSD unmount does not go through it.
	if _, err := run(ctx, nil, "sudo", "-n", "/sbin/umount", "/dev/"+device); err != nil {
		fmt.Fprintf(os.Stderr, "TIMING bsd unmount failed: %v\n", err)
		mark("bsdunmount")
		if _, err := run(ctx, nil, "sudo", "-n", "/sbin/umount", "-f", "/dev/"+device); err != nil {
			fmt.Fprintf(os.Stderr, "TIMING bsd forced unmount failed: %v\n", err)
		}
		mark("bsdforce")
	} else {
		mark("bsdunmount")
	}
	growMacContainer(ctx, run, apfsContainer("/dev/"+device))
	mark("grow")
	want, err := filepath.EvalSymlinks(mountPoint)
	if err != nil {
		return err
	}
	for attempt := 1; ; attempt++ {
		// Growing remounts the volume under /Volumes; diskutil's unmount
		// would wait about 10 s again.
		if _, err := run(ctx, nil, "sudo", "-n", "/sbin/umount", "/dev/"+device); err != nil {
			_, _ = run(ctx, nil, "sudo", "-n", "/sbin/umount", "-f", "/dev/"+device)
		}
		mark(fmt.Sprintf("unmount%d", attempt))
		_, err = run(ctx, nil, "diskutil", "mount", "nobrowse", "-mountPoint", mountPoint, device)
		mark(fmt.Sprintf("mount%d", attempt))
		_, at := macMountedVolume(ctx, run, device)
		mark(fmt.Sprintf("check%d", attempt))
		if err == nil && at == want {
			// Keep Spotlight and fseventsd off the volume, so the next job's
			// automount holds nothing open on it.
			_ = os.WriteFile(filepath.Join(mountPoint, ".metadata_never_index"), nil, 0644)
			_ = os.MkdirAll(filepath.Join(mountPoint, ".fseventsd"), 0755)
			_ = os.WriteFile(filepath.Join(mountPoint, ".fseventsd", "no_log"), nil, 0644)
			return nil
		}
		if attempt == 5 {
			return fmt.Errorf("the cache volume %s is mounted at %q, not %s: %v", volume, at, want, err)
		}
		fmt.Fprintf(os.Stderr, "The cache volume was mounted at %q instead of %s; mounting it again\n", at, want)
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(time.Second):
		}
	}
}

// macMountedVolume returns the device of a volume, by name or device, and where
// it is mounted.
func macMountedVolume(ctx context.Context, run macRunner, volume string) (device, mountPoint string) {
	out, err := run(ctx, nil, "diskutil", "info", "-plist", volume)
	if err != nil {
		return "", ""
	}
	var info struct {
		Device     string `json:"DeviceIdentifier"`
		MountPoint string `json:"MountPoint"`
	}
	if decodePlist(ctx, run, out, &info) != nil {
		return "", ""
	}
	return info.Device, info.MountPoint
}

// macRunner runs a macOS tool with optional standard input and returns its
// standard output.
type macRunner func(ctx context.Context, stdin []byte, name string, args ...string) ([]byte, error)

func macRun(ctx context.Context, stdin []byte, name string, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	command := exec.CommandContext(ctx, name, args...)
	// The image helper must survive job cleanup until dispatch performs a clean detach.
	command.Env = slices.DeleteFunc(command.Environ(), func(variable string) bool {
		return strings.HasPrefix(variable, "RUNNER_TRACKING_ID=")
	})
	if stdin != nil {
		command.Stdin = bytes.NewReader(stdin)
	}
	var stdout, stderr bytes.Buffer
	command.Stdout, command.Stderr = &stdout, &stderr
	if err := command.Run(); err != nil {
		return nil, fmt.Errorf("%s: %w (%s)", name, err, bytes.TrimSpace(append(stderr.Bytes(), stdout.Bytes()...)))
	}
	return stdout.Bytes(), nil
}

// decodePlist converts a tool's property list output to JSON and decodes it.
func decodePlist(ctx context.Context, run macRunner, data []byte, result any) error {
	converted, err := run(ctx, data, "plutil", "-convert", "json", "-o", "-", "-")
	if err != nil {
		return err
	}
	return json.Unmarshal(converted, result)
}

// attachGrownMacImage attaches an image the host enlarged without mounting it,
// grows its APFS container to fill the image, and mounts its volume at
// mountPoint. Growing first keeps Disk Arbitration from remounting the volume
// under /Volumes. Neither step needs root: the attaching user owns the disks.
func attachGrownMacImage(ctx context.Context, image, mountPoint string, run macRunner) error {
	out, err := run(ctx, nil, "hdiutil", "attach", image, "-owners", "off", "-nobrowse", "-nomount", "-plist")
	if err != nil {
		return err
	}
	var attached struct {
		Entities []struct {
			Device      string `json:"dev-entry"`
			ContentHint string `json:"content-hint"`
			VolumeKind  string `json:"volume-kind"`
		} `json:"system-entities"`
	}
	if err := decodePlist(ctx, run, out, &attached); err != nil {
		return err
	}
	var whole, volume string
	for _, entity := range attached.Entities {
		if whole == "" || entity.ContentHint == "GUID_partition_scheme" {
			whole = entity.Device
		}
		if entity.VolumeKind == "apfs" && volume == "" {
			volume = entity.Device
		}
	}
	// The image is attached; finishing the mount must not depend on how long
	// the host took to answer, and an interrupted resize is worse than a slow one.
	finish, cancel := context.WithTimeout(context.WithoutCancel(ctx), 2*time.Minute)
	defer cancel()
	container := apfsContainer(volume)
	if container == "" {
		if whole != "" {
			_, _ = run(finish, nil, "hdiutil", "detach", whole, "-quiet")
		}
		return errors.New("hdiutil: the cache image has no APFS volume")
	}
	growMacContainer(finish, run, container)
	if _, err := run(finish, nil, "diskutil", "mount", "nobrowse", "-mountPoint", mountPoint, volume); err != nil {
		_, _ = run(finish, nil, "hdiutil", "detach", whole, "-quiet")
		return err
	}
	return nil
}

var apfsVolumeDevice = regexp.MustCompile(`^/dev/(disk[0-9]+)s[0-9]+$`)

func apfsContainer(volume string) string {
	if match := apfsVolumeDevice.FindStringSubmatch(volume); match != nil {
		return match[1]
	}
	return ""
}

// growMacContainer grows the container to fill its disk. A failure only warns:
// the job keeps the previous capacity and the next allocation tries again.
func growMacContainer(ctx context.Context, run macRunner, container string) {
	out, err := run(ctx, nil, "diskutil", "apfs", "resizeContainer", container, "limits", "-plist")
	var limits struct {
		Current int64 `json:"CurrentSize"`
		Maximum int64 `json:"MaximumSize"`
	}
	if err == nil {
		err = decodePlist(ctx, run, out, &limits)
	}
	if err == nil && limits.Maximum-limits.Current < 1<<20 {
		return
	}
	if err == nil {
		_, err = run(ctx, nil, "diskutil", "apfs", "resizeContainer", container, "0")
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "::warning::Could not grow the cache volume to its new size; this job uses its previous size: %v\n", err)
		return
	}
	fmt.Printf("Grew the cache volume from %.1f GB to %.1f GB\n", float64(limits.Current)/1e9, float64(limits.Maximum)/1e9)
}

// attachMacVolume mounts the image at mountPoint. An image the host enlarged
// leaves free space after its APFS partition, and its container grows before
// the volume mounts. Any other image, or one whose growth cannot finish,
// attaches at the size it has.
func attachMacVolume(ctx context.Context, image, mountPoint string, run macRunner, command func(...string) error) error {
	if macImageHasRoom(ctx, run, image) && attachGrownMacImage(ctx, image, mountPoint, run) == nil {
		return nil
	}
	return attachMacImage(ctx, command, image, mountPoint, "-owners", "off")
}

// macImageHasRoom reports whether more than 1 MiB of free space follows the
// image's APFS partition. It reads the image's partition map without
// attaching it.
func macImageHasRoom(ctx context.Context, run macRunner, image string) bool {
	out, err := run(ctx, nil, "hdiutil", "imageinfo", "-plist", image)
	if err != nil {
		return false
	}
	var info struct {
		Partitions struct {
			Partitions []struct {
				Hint   string `json:"partition-hint"`
				Length int64  `json:"partition-length"`
			} `json:"partitions"`
		} `json:"partitions"`
	}
	if decodePlist(ctx, run, out, &info) != nil {
		return false
	}
	partitions := info.Partitions.Partitions
	for i, partition := range partitions {
		if partition.Hint == "Apple_APFS" {
			return i+1 < len(partitions) && partitions[i+1].Hint == "Apple_Free" && partitions[i+1].Length*512 > 1<<20
		}
	}
	return false
}

// acquireMacAt asks the host for the volume and mounts it. With mountBlock it
// asks for a volume the host hot-plugs as a USB disk, and accepts no other.
func acquireMacAt(ctx context.Context, key string, size int64, share, mountRoot string, attachImage func(image, mountPoint string) error, mountBlock func(volume, mountPoint string) error) (string, string, bool, error) {
	request := map[string]any{"key": key, "uid": os.Getuid()}
	if size > 0 {
		request["requested_volume_bytes"] = size
	}
	if mountBlock != nil {
		request["block"] = true
	}
	exchanged := time.Now()
	response, err := exchangeMac(ctx, share, request)
	if mountBlock != nil {
		// TEMPORARY (golden-gate-usb-profile): the host's whole answer.
		fmt.Fprintf(os.Stderr, "TIMING block exchange=%.2fs warm=%t\n", time.Since(exchanged).Seconds(), response.Warm)
	}
	if err != nil {
		return "", "", false, err
	}
	if response.Error != "" || !directoryPattern.MatchString(response.Directory) || response.ID == "" {
		return "", "", false, macUnavailable(response.Reason)
	}
	base := filepath.Join(mountRoot, response.Directory)
	shared := filepath.Join(share, response.Directory)
	if proof, err := os.ReadFile(filepath.Join(base, ".tuist-volume")); err == nil && string(proof) == response.ID {
		return response.Directory, response.ID, response.Warm, nil
	}
	if err = os.MkdirAll(base, 0755); err != nil {
		return "", "", false, err
	}
	if err = os.Remove(filepath.Join(shared, ".detached")); err != nil && !os.IsNotExist(err) {
		return "", "", false, err
	}
	_ = os.Remove(filepath.Join(shared, ".attach-error"))
	switch {
	case mountBlock == nil:
		err = attachImage(filepath.Join(shared, "cache.sparseimage"), base)
	case response.Volume == "":
		err = errors.New("macOS 27 loses data written to cache volumes, and this runner host cannot attach them another way, so this job runs with an empty cache")
	default:
		err = mountBlock(response.Volume, base)
	}
	if err != nil {
		recordAttachError(shared, err)
		return "", "", false, err
	}
	if err = os.WriteFile(filepath.Join(base, ".tuist-volume"), []byte(response.ID), 0644); err != nil {
		return "", "", false, err
	}
	// Without a baseline the volume reports itself changed, so it is still saved.
	_ = os.Remove(baselinePath(mountRoot, response.Directory))
	if names, err := topLevelEntries(base); err == nil {
		_ = os.WriteFile(baselinePath(mountRoot, response.Directory), []byte(names), 0644)
	}
	if err = os.WriteFile(filepath.Join(shared, ".mounted"), []byte(response.ID), 0644); err != nil {
		return "", "", false, err
	}
	return response.Directory, response.ID, response.Warm, nil
}

// Only clean detach marks a branch eligible. A force-detach, failed job,
// cancellation or abrupt VM shutdown leaves it disposable.
func detachMac() error {
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second) // 30 s of it may go to waiting for a hot-plugged volume's release
	defer cancel()
	return detachMacAt(macShare, macMountRoot, func(args ...string) error {
		// hdiutil's detach of a hot-plugged volume waits on Disk Arbitration
		// like diskutil does; the BSD unmount does not. The host unplugs the
		// disk itself. Never forced: a busy volume goes through release.
		if args[0] == "detach" && len(args) > 1 {
			if _, err := os.Stat(filepath.Join(macShare, filepath.Base(args[1]), ".block")); err == nil {
				// TEMPORARY (golden-gate-usb-profile): time the unmount.
				start := time.Now()
				_, err := macRun(ctx, nil, "sudo", "-n", "/sbin/umount", args[1])
				fmt.Fprintf(os.Stderr, "TIMING block unmount=%.2fs err=%v\n", time.Since(start).Seconds(), err)
				return err
			}
		}
		return macCommandContext(ctx, args...)
	}, measureMac, func(base string, kill bool) { releaseMac(ctx, base, kill) }, func() {
		select {
		case <-ctx.Done():
		case <-time.After(time.Second):
		}
	})
}
func measureMac(path string) (int64, int64, error) {
	var stat unix.Statfs_t
	if err := unix.Statfs(path, &stat); err != nil {
		return 0, 0, err
	}
	return int64(stat.Blocks-stat.Bfree) * int64(stat.Bsize), int64(stat.Blocks) * int64(stat.Bsize), nil
}

type macHolder struct {
	pid     int
	command string
}

// releaseMac ends this user's processes that still have files open on the
// volume mounted at base, so the next plain detach can succeed. Launch agents
// started during the job outlive the runner's own process cleanup, and a tool
// installed onto a volume runs from it. Ending them never permits publication
// by itself: only the clean detach that follows does.
func releaseMac(ctx context.Context, base string, kill bool) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	// Naming the mount point lists every open file on that filesystem.
	out, _ := exec.CommandContext(ctx, "lsof", "-n", "-w", "-F", "pc", "--", base).Output()
	signal, verb := unix.SIGTERM, "terminating"
	if kill {
		signal, verb = unix.SIGKILL, "killing"
	}
	var names []string
	for _, holder := range parseMacHolders(out) {
		if holder.pid == os.Getpid() || holder.pid == os.Getppid() {
			continue
		}
		names = append(names, fmt.Sprintf("%s (pid %d)", holder.command, holder.pid))
		_ = unix.Kill(holder.pid, signal)
	}
	if len(names) == 0 {
		fmt.Fprintf(os.Stderr, "tuist-cache-volume: %s is busy; no process of this user holds it\n", filepath.Base(base))
		return
	}
	fmt.Fprintf(os.Stderr, "tuist-cache-volume: %s is busy; %s %s\n", filepath.Base(base), verb, strings.Join(names, ", "))
}
func parseMacHolders(out []byte) []macHolder {
	var holders []macHolder
	for _, line := range strings.Split(string(out), "\n") {
		if len(line) < 2 {
			continue
		}
		switch line[0] {
		case 'p':
			pid, err := strconv.Atoi(line[1:])
			if err != nil {
				continue
			}
			holders = append(holders, macHolder{pid: pid})
		case 'c':
			if len(holders) > 0 {
				holders[len(holders)-1].command = line[1:]
			}
		}
	}
	return holders
}
func detachMacAt(share, mountRoot string, command func(...string) error, measure func(string) (int64, int64, error), release func(string, bool), pause func()) error {
	dirs, err := os.ReadDir(mountRoot)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	var failures []error
	for _, dir := range dirs {
		if !directoryPattern.MatchString(dir.Name()) {
			continue
		}
		base := filepath.Join(mountRoot, dir.Name())
		id, err := os.ReadFile(filepath.Join(base, ".tuist-volume"))
		if err != nil {
			failures = append(failures, err)
			continue
		}
		baseline, _ := os.ReadFile(baselinePath(mountRoot, dir.Name()))
		var used, capacity int64
		var changed bool
		for attempt := 0; attempt < 5; attempt++ {
			used, capacity, err = measure(base)
			if err != nil {
				break
			}
			changed = changed || changedSinceMount(base, baseline)
			err = command("detach", base, "-quiet")
			if err == nil {
				break
			}
			if attempt < 4 {
				release(base, attempt > 0)
				pause()
			}
		}
		if err != nil {
			failures = append(failures, err)
			continue
		}
		// Unflushed, the host would publish the image without this job's writes.
		// A volume the host hot-plugged (marked .block) has no image in the share.
		if _, statErr := os.Stat(filepath.Join(share, dir.Name(), ".block")); statErr != nil {
			err = syncSharedImage(filepath.Join(share, dir.Name(), "cache.sparseimage"))
		}
		if err != nil {
			failures = append(failures, err)
			continue
		}
		usage, _ := json.Marshal(map[string]any{"id": string(id), "used_bytes": used, "capacity_bytes": capacity, "changed": changed})
		if err = os.WriteFile(filepath.Join(share, dir.Name(), ".usage"), usage, 0644); err != nil {
			failures = append(failures, err)
			continue
		}
		if err = os.WriteFile(filepath.Join(share, dir.Name(), ".detached"), id, 0644); err != nil {
			failures = append(failures, err)
			continue
		}
		// The host keeps a hot-plugged volume's writes only once Tart has let go
		// of its disk, which needs this VM running: wait for its word. Without it
		// the job's writes are dropped, which never fails the job.
		releaseStart := time.Now() // TEMPORARY (golden-gate-usb-profile)
		if _, statErr := os.Stat(filepath.Join(share, dir.Name(), ".block")); statErr == nil {
			if !waitForRelease(filepath.Join(share, dir.Name(), ".released"), id, pause, 30) {
				fmt.Fprintln(os.Stderr, "warning: the host did not release the cache volume in time, so this job's writes are not saved")
			}
			fmt.Fprintf(os.Stderr, "TIMING block release wait=%.2fs\n", time.Since(releaseStart).Seconds())
		}
		_ = os.Remove(baselinePath(mountRoot, dir.Name()))
	}
	return errors.Join(failures...)
}

// waitForRelease waits up to attempts pauses for the host to write id to path.
func waitForRelease(path string, id []byte, pause func(), attempts int) bool {
	for attempt := 0; attempt < attempts; attempt++ {
		if released, err := os.ReadFile(path); err == nil && string(released) == string(id) {
			return true
		}
		pause()
	}
	return false
}

func attachMac(key string, targets []string, root string, size int64) error {
	if err := validateMacTargets(targets); err != nil {
		return err
	}
	return attachUsing(key, targets, root, func() (string, string, bool, error) { return acquireMac(key, size) }, func(_ string, source, target string) error { return linkMacDirectory(root, source, target) })
}
func validateMacTargets(targets []string) error {
	for _, target := range targets {
		for _, part := range strings.Split(filepath.Clean(target), string(filepath.Separator)) {
			if part == "node_modules" {
				return fmt.Errorf("%w: macOS cache paths use symlinks; cache the package download directory (for example ~/.npm) instead of node_modules", errInvalidPath)
			}
		}
	}
	return nil
}
func linkMacDirectory(root, source, target string) error {
	if err := emptyTarget(target); err != nil {
		return err
	}
	if err := os.Remove(target); err != nil && !os.IsNotExist(err) {
		return err
	}
	return os.Symlink(filepath.Join(root, source), target)
}

// exchangeMac writes one request into the host mailbox and waits for its answer.
func exchangeMac(ctx context.Context, share string, request map[string]any) (macResponse, error) {
	var response macResponse
	if _, err := os.Stat(share); err != nil {
		return response, err
	}
	data, _ := json.Marshal(request)
	temp, err := os.CreateTemp(share, ".request-")
	if err != nil {
		return response, err
	}
	name := filepath.Base(temp.Name()) + ".request"
	defer os.Remove(temp.Name())
	defer os.Remove(filepath.Join(share, name+".response"))
	defer os.Remove(filepath.Join(share, name))
	_, err = temp.Write(data)
	temp.Close()
	if err != nil {
		os.Remove(temp.Name())
		return response, err
	}
	if err = os.Rename(temp.Name(), filepath.Join(share, name)); err != nil {
		return response, err
	}
	for {
		data, err = os.ReadFile(filepath.Join(share, name+".response"))
		if err == nil && json.Unmarshal(data, &response) == nil {
			break
		}
		select {
		case <-ctx.Done():
			return response, ctx.Err()
		case <-time.After(250 * time.Millisecond):
		}
	}
	return response, ctx.Err()
}

// checkoutMac mounts the job's cached checkout at its workspace before the first
// step. Every failure leaves the workspace untouched, so actions/checkout clones
// exactly as it does without a cached checkout.
//
// The image mounts at the workspace's parent and its tree moves into the
// workspace, so the workspace is not a volume root. Foundation stages a safe
// save on another volume in `<volume root>/.TemporaryItems`, and Xcode's task
// sandbox refuses writes there when it is inside the project, which fails
// CoreML compilation into a DerivedData under the workspace.
func checkoutMac(workspace string) string {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	if imagesOnShareLoseWrites(ctx) {
		return "skipped (macOS 27 loses data written to cached checkouts)"
	}
	return checkoutMacAt(ctx, workspace, macShare, checkoutStatePath, func(args ...string) error { return macCommandContext(ctx, args...) })
}

func checkoutMacAt(ctx context.Context, workspace, share, statePath string, command func(...string) error) string {
	if !filepath.IsAbs(workspace) || filepath.Clean(workspace) != workspace {
		return "skipped (workspace is not an absolute path)"
	}
	if err := emptyTarget(workspace); err != nil {
		return "skipped (workspace is not empty)"
	}
	parent := filepath.Dir(workspace)
	if parent == filepath.Dir(parent) || !onlyEntry(parent, filepath.Base(workspace)) {
		return "skipped (workspace parent is not empty)"
	}
	response, err := exchangeMac(ctx, share, map[string]any{"checkout": true, "uid": os.Getuid()})
	if err != nil {
		return "unavailable (timeout)"
	}
	if response.Error != "" || !directoryPattern.MatchString(response.Directory) || response.ID == "" {
		reason := response.Reason
		if !reasonPattern.MatchString(reason) {
			reason = "error"
		}
		// These answers come with a grant: the host builds from what this job exports.
		if reason == "cold" || reason == "capacity" || reason == "timeout" {
			_ = recordCheckout(statePath, workspace, false)
		}
		return "unavailable (" + reason + ")"
	}
	if err := os.MkdirAll(parent, 0755); err != nil {
		return "unavailable (workspace)"
	}
	shared := filepath.Join(share, response.Directory)
	_ = os.Remove(filepath.Join(shared, ".attach-error"))
	if err := attachMacImage(ctx, command, filepath.Join(shared, "cache.sparseimage"), parent, "-owners", "off"); err != nil {
		recordAttachError(shared, err)
		return "unavailable (attach)"
	}
	if err := moveTreeInto(parent, filepath.Base(workspace)); err != nil {
		recordAttachError(shared, err)
		// Detaching uncovers the empty workspace the job started with.
		_ = command("detach", parent, "-force")
		return "unavailable (layout)"
	}
	_ = recordCheckout(statePath, workspace, true)
	// Mounted proves to the host that the guest holds the branch; nothing is
	// written into the workspace itself.
	if err := os.WriteFile(filepath.Join(shared, ".mounted"), []byte(response.ID), 0644); err != nil {
		return "reused (unreported)"
	}
	return "reused"
}

// onlyEntry reports whether dir is absent or holds nothing but an entry named
// name, so mounting over it hides nothing else.
func onlyEntry(dir, name string) bool {
	entries, err := os.ReadDir(dir)
	if os.IsNotExist(err) {
		return true
	}
	return err == nil && (len(entries) == 0 || (len(entries) == 1 && entries[0].Name() == name))
}

// macVolumeEntries are what macOS keeps at a volume's root. They stay there,
// outside the workspace.
var macVolumeEntries = map[string]bool{".fseventsd": true, ".Spotlight-V100": true, ".Trashes": true, ".TemporaryItems": true, ".DocumentRevisions-V100": true}

// moveTreeInto moves the tree at the volume root into its subdirectory name.
// The tree may itself hold an entry called name, so it is gathered first under a
// name the tree cannot have.
func moveTreeInto(root, name string) error {
	entries, err := os.ReadDir(root)
	if err != nil {
		return err
	}
	gathered, err := os.MkdirTemp(root, ".tuist-checkout-")
	if err != nil {
		return err
	}
	if err := os.Chmod(gathered, 0755); err != nil {
		return err
	}
	for _, entry := range entries {
		if macVolumeEntries[entry.Name()] {
			continue
		}
		if err := os.Rename(filepath.Join(root, entry.Name()), filepath.Join(gathered, entry.Name())); err != nil {
			return err
		}
	}
	return os.Rename(gathered, filepath.Join(root, name))
}

// baselinePath records a mounted volume's top-level entries outside the volume.
func baselinePath(mountRoot, dir string) string {
	return filepath.Join(mountRoot, "."+dir+".inventory")
}

// topLevelEntries lists the volume root. Entries that start with a dot belong
// to Tuist or macOS, which creates some of them lazily.
func topLevelEntries(base string) (string, error) {
	entries, err := os.ReadDir(base)
	if err != nil {
		return "", err
	}
	var names []string
	for _, entry := range entries {
		if !strings.HasPrefix(entry.Name(), ".") {
			names = append(names, entry.Name())
		}
	}
	return strings.Join(names, "\n"), nil
}

var errChangedSinceMount = errors.New("changed since mount")

// changedSinceMount reports whether anything in the volume changed after it was
// mounted. Writing, renaming, deleting or changing the metadata of an entry
// updates its ctime or its parent's, which no tool can set back, so the walk
// stops at the first entry newer than `.tuist-volume`, written at mount.
// The path manifest is the one dot entry at the root that counts.
func changedSinceMount(base string, baseline []byte) bool {
	var mounted unix.Stat_t
	if len(baseline) == 0 || unix.Lstat(filepath.Join(base, ".tuist-volume"), &mounted) != nil {
		return true
	}
	if names, err := topLevelEntries(base); err != nil || names != string(baseline) {
		return true
	}
	return filepath.WalkDir(base, func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if path == base {
			return nil
		}
		if filepath.Dir(path) == base && strings.HasPrefix(entry.Name(), ".") && entry.Name() != manifestName {
			if entry.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		var stat unix.Stat_t
		if err := unix.Lstat(path, &stat); err != nil {
			return err
		}
		if stat.Ctim.Nano() > mounted.Ctim.Nano() {
			return errChangedSinceMount
		}
		return nil
	}) != nil
}

// attachMacImage mounts a shared image, retrying a failed attach: it fails
// transiently with the image itself intact, and succeeds seconds later. hdiutil
// runs without -quiet so a final failure carries its reason.
func attachMacImage(ctx context.Context, command func(...string) error, image, mountpoint string, extra ...string) error {
	args := append([]string{"attach", image}, extra...)
	args = append(args, "-nobrowse", "-mountpoint", mountpoint)
	var err error
	for attempt := 1; attempt <= macAttachAttempts; attempt++ {
		if err = command(args...); err == nil {
			return nil
		}
		if attempt == macAttachAttempts {
			break
		}
		// A failed attach can leave the device behind; the next one needs the mountpoint free.
		_ = command("detach", mountpoint, "-force")
		select {
		case <-ctx.Done():
			return errors.Join(err, ctx.Err())
		case <-time.After(macAttachRetry):
		}
	}
	return err
}

// recordAttachError leaves the final attach error beside the volume for the
// host, which otherwise only learns that the guest never mounted it.
func recordAttachError(shared string, err error) {
	message := err.Error()
	if len(message) > 1024 {
		message = message[:1024]
	}
	_ = os.WriteFile(filepath.Join(shared, ".attach-error"), []byte(message), 0644)
}

// syncSharedImage flushes a detached image through the VM's share so the host
// seals the bytes the job wrote, not a copy still missing them. Flushing
// needs no write access, which the guest may not have to a cloned image.
func syncSharedImage(path string) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	return fullSync(f)
}
