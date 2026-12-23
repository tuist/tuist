//go:build darwin

package podagent

import (
	"context"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"

	cachevolumes "github.com/tuist/tuist/infra/runner-cache"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/guestimage"
)

func TestGrowCustomImageExtendsOnlyTheImageAndNeverShrinks(t *testing.T) {
	image := filepath.Join(t.TempDir(), "copy.sparseimage")
	if err := createCustomImage(context.Background(), image, 1_000_000_000); err != nil {
		t.Fatal(err)
	}
	testGrow(t, image, guestimage.Sparse, growCustomImage, verifyCustomImage, "hdiutil", "attach", image, "-nomount", "-nobrowse")
}

func TestGrowCustomDiskExtendsOnlyTheASIFImageAndNeverShrinks(t *testing.T) {
	image := filepath.Join(t.TempDir(), "copy.asif")
	slot := cachevolumes.Slot{Identity: cachevolumes.Identity{Scope: strings.Repeat("a", 64)}}
	if err := createCustomDisk(context.Background(), slot, image, 1_000_000_000); err != nil {
		t.Fatal(err)
	}
	testGrow(t, image, guestimage.ASIF, growCustomDisk, verifyCustomDisk, "diskutil", "image", "attach", "--noMount", "--nobrowse", image)
}

func testGrow(t *testing.T, image string, format guestimage.Format, grow func(context.Context, string, int64) error, verify func(string, func() error) (int64, error), attach ...string) {
	t.Helper()
	held, err := verify(image, hasRoom)
	if err != nil {
		t.Fatal(err)
	}
	if err := grow(context.Background(), image, 2_000_000_000); err != nil {
		t.Fatal(err)
	}
	grown, err := imageSize(image, format)
	if err != nil || grown < 2_000_000_000 || grown > 2_000_004_096 {
		t.Fatal("image was not grown to 2 GB:", grown, err)
	}
	if err := grow(context.Background(), image, 1_000_000_000); err != nil {
		t.Fatal(err)
	}
	if size, err := imageSize(image, format); err != nil || size != grown {
		t.Fatal("a smaller capacity shrank the image:", size, err)
	}
	// The APFS container is the guest's to grow; the image still verifies.
	if after, err := verify(image, hasRoom); err != nil || after != held {
		t.Fatal("grown image no longer verifies:", after, held, err)
	}

	// What the guest does with it: macOS accepts the image and its container
	// fills the new space.
	out, err := runCmd(time.Minute, attach[0], attach[1:]...)
	if err != nil {
		t.Fatal(err)
	}
	disk := regexp.MustCompile(`(?m)^(/dev/disk[0-9]+)\s+GUID`).FindStringSubmatch(out)
	container := regexp.MustCompile(`(?m)^(/dev/disk[0-9]+)\s+(EF57347C|Apple_APFS_Container)`).FindStringSubmatch(out)
	if disk == nil {
		t.Fatal(out)
	}
	defer runCmd(time.Minute, "hdiutil", "detach", disk[1], "-quiet")
	if container == nil {
		t.Fatal(out)
	}
	if out, err := runCmd(time.Minute, "diskutil", "apfs", "resizeContainer", container[1], "0"); err != nil {
		t.Fatal(out, err)
	}
	// Growing re-creates the container's device, possibly under another number.
	out, err = runCmd(time.Minute, "diskutil", "list", disk[1])
	if err != nil {
		t.Fatal(err)
	}
	container = regexp.MustCompile(`Container (disk[0-9]+)`).FindStringSubmatch(out)
	if container == nil {
		t.Fatal(out)
	}
	out, err = runCmd(time.Minute, "diskutil", "apfs", "list", container[1])
	if err != nil {
		t.Fatal(err)
	}
	capacity := regexp.MustCompile(`Capacity Ceiling\):\s+([0-9]+) B`).FindStringSubmatch(out)
	if capacity == nil {
		t.Fatal(out)
	}
	if bytes, _ := strconv.ParseInt(capacity[1], 10, 64); bytes < 1_990_000_000 {
		t.Fatal("the container did not grow:", bytes)
	}
}
