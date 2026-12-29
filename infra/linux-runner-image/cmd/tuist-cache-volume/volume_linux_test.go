//go:build linux

package main

import (
	"encoding/json"
	"errors"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"golang.org/x/sys/unix"
)

// serveVolumes runs the broker on the socket the client derives from root.
func serveVolumes(t *testing.T, root string) {
	t.Helper()
	socket := filepath.Join(filepath.Dir(root), ".tuist-cache-mount.sock")
	listener, err := net.ListenUnix("unixpacket", &net.UnixAddr{Name: socket, Net: "unixpacket"})
	if err != nil {
		t.Fatal(err)
	}
	source, err := os.OpenRoot(root)
	if err != nil {
		t.Fatal(err)
	}
	work, err := os.OpenRoot(filepath.Dir(root))
	if err != nil {
		t.Fatal(err)
	}
	volumes := newGuestVolumes(t.TempDir())
	done := make(chan struct{})
	go func() {
		defer close(done)
		for {
			conn, err := listener.AcceptUnix()
			if err != nil {
				return
			}
			conn.Write([]byte(mountReply(conn, source, work, nil, volumes)))
			conn.Close()
		}
	}()
	t.Cleanup(func() { listener.Close(); <-done; source.Close(); work.Close() })
}

func teardownVolumes(t *testing.T, root string) guestReport {
	t.Helper()
	ns, err := os.Open("/proc/self/ns/mnt")
	if err != nil {
		t.Fatal(err)
	}
	defer ns.Close()
	data, _ := json.Marshal(volumeMessage{Teardown: true})
	if err := sendRequest(filepath.Join(filepath.Dir(root), ".tuist-cache-mount.sock"), data, guestTeardownTimeout, int(ns.Fd())); err != nil {
		t.Fatal(err)
	}
	var report guestReport
	raw, err := os.ReadFile(filepath.Join(root, digest("scope"), guestVolumeReport))
	if err != nil || json.Unmarshal(raw, &report) != nil {
		t.Fatalf("report %s: %v", raw, err)
	}
	return report
}

func TestRealGuestVolumeMountsBindsAndReportsItsImage(t *testing.T) {
	if os.Getenv("TUIST_TEST_BIND_MOUNTS") != "1" {
		t.Skip("requires privileged Linux test container")
	}
	root := filepath.Join(t.TempDir(), "_tuist_cache")
	scope := filepath.Join(root, digest("scope"))
	if err := os.MkdirAll(filepath.Join(scope, guestVolumeRoot), 0755); err != nil {
		t.Fatal(err)
	}
	image := filepath.Join(scope, guestVolumeImage)
	if out, err := exec.Command("sh", "-c", "truncate -s 256M "+image+" && mkfs.ext4 -q -F -E lazy_itable_init=0,lazy_journal_init=0 "+image).CombinedOutput(); err != nil {
		t.Fatalf("%s %v", out, err)
	}
	if err := os.WriteFile(filepath.Join(scope, ".tuist-volume"), []byte("lease"), 0644); err != nil {
		t.Fatal(err)
	}
	serveVolumes(t, root)
	workspace := t.TempDir()
	t.Chdir(workspace)
	attach := func() {
		t.Helper()
		if err := attachUsing("gradle", []string{"caches", "wrapper"}, root, func() (volumeGrant, error) {
			return volumeGrant{Directory: digest("scope"), ID: "lease", Warm: true}, nil
		}, bindDirectory); err != nil {
			t.Fatal(err)
		}
	}

	attach()
	var target, volume unix.Statfs_t
	if err := unix.Statfs("caches", &target); err != nil || target.Type != unix.EXT4_SUPER_MAGIC {
		t.Fatalf("cache path is not on the volume's ext4: %x %v", target.Type, err)
	}
	if err := unix.Statfs(scope, &volume); err != nil || volume.Type == unix.EXT4_SUPER_MAGIC && volume.Fsid == target.Fsid {
		t.Fatal("cache directory itself was mounted over")
	}
	if err := os.WriteFile("caches/build.bin", []byte("saved"), 0644); err != nil {
		t.Fatal(err)
	}
	report := teardownVolumes(t, root)
	if !report.Clean || !report.Changed || report.UsedBytes <= 0 || report.CapacityBytes < 200<<20 {
		t.Fatalf("first job reported %+v", report)
	}
	if _, err := os.Stat("caches/build.bin"); !os.IsNotExist(err) {
		t.Fatal("teardown left the volume bound at the job's path")
	}
	manifest, err := os.ReadFile(filepath.Join(scope, manifestName))
	if err != nil || !json.Valid(manifest) {
		t.Fatalf("path manifest not copied beside the image: %v", err)
	}
	if out, err := exec.Command("e2fsck", "-fn", image).CombinedOutput(); err != nil {
		t.Fatalf("image not clean after teardown: %s", out)
	}

	// The next job on the same image sees the write and changes nothing.
	for _, path := range []string{"caches", "wrapper"} {
		os.Remove(path)
	}
	os.Remove(filepath.Join(scope, guestVolumeReport))
	attach()
	if data, err := os.ReadFile("caches/build.bin"); err != nil || string(data) != "saved" {
		t.Fatalf("write did not reach the image: %v", err)
	}
	if report := teardownVolumes(t, root); !report.Clean || report.Changed {
		t.Fatalf("unchanged job reported %+v", report)
	}
}

// guestVolumeClient is a job's client in its own PID and mount namespaces, as
// the runner container is: it attaches the volume, writes to it and tears it
// down, then checks the teardown removed its binds.
func guestVolumeClient(root, workspace string) error {
	if err := os.Chdir(workspace); err != nil {
		return err
	}
	if err := attachUsing("gradle", []string{"caches"}, root, func() (volumeGrant, error) {
		return volumeGrant{Directory: digest("scope"), ID: "lease", Warm: true}, nil
	}, bindDirectory); err != nil {
		return err
	}
	if err := os.WriteFile("caches/build.bin", []byte("saved"), 0644); err != nil {
		return err
	}
	ns, err := os.Open("/proc/self/ns/mnt")
	if err != nil {
		return err
	}
	defer ns.Close()
	data, _ := json.Marshal(volumeMessage{Teardown: true})
	if err := sendRequest(filepath.Join(filepath.Dir(root), ".tuist-cache-mount.sock"), data, guestTeardownTimeout, int(ns.Fd())); err != nil {
		return err
	}
	if _, err := os.Stat("caches/build.bin"); !os.IsNotExist(err) {
		return errors.New("teardown left the volume bound at the job's path")
	}
	return nil
}

func TestRealGuestVolumeTearsDownAClientInItsOwnPIDNamespace(t *testing.T) {
	if os.Getenv("TUIST_TEST_BIND_MOUNTS") != "1" {
		t.Skip("requires privileged Linux test container")
	}
	root := filepath.Join(t.TempDir(), "_tuist_cache")
	scope := filepath.Join(root, digest("scope"))
	if err := os.MkdirAll(filepath.Join(scope, guestVolumeRoot), 0755); err != nil {
		t.Fatal(err)
	}
	image := filepath.Join(scope, guestVolumeImage)
	if out, err := exec.Command("sh", "-c", "truncate -s 256M "+image+" && mkfs.ext4 -q -F "+image).CombinedOutput(); err != nil {
		t.Fatalf("%s %v", out, err)
	}
	if err := os.WriteFile(filepath.Join(scope, ".tuist-volume"), []byte("lease"), 0644); err != nil {
		t.Fatal(err)
	}
	serveVolumes(t, root)
	executable, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command("unshare", "--mount", "--pid", "--fork", "--mount-proc", executable, "test-guest-volume", root, t.TempDir())
	if output, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("client in its own namespaces: %s %v", output, err)
	}
	var report guestReport
	raw, err := os.ReadFile(filepath.Join(scope, guestVolumeReport))
	if err != nil || json.Unmarshal(raw, &report) != nil {
		t.Fatalf("report %s: %v", raw, err)
	}
	if !report.Clean || !report.Changed {
		t.Fatalf("reported %+v", report)
	}
}
