package cachevolumes

import (
	"errors"
	"fmt"
	"os"
)

// MountGuest is a custom volume the job's VM loop-mounts itself, as it does a
// Docker data root, so the job's metadata-heavy I/O stays on the guest's own
// ext4 instead of crossing virtio-fs per file (a warm Gradle cache's
// configuration took about 76 s over virtio-fs, issue #15878). The host never
// mounts such a branch and never runs a filesystem parser on it: it exposes the
// unmounted image, checks only fixed superblock fields after the VM is gone,
// and publishes its extents. Checkouts stay host-mounted: the host builds them.
const MountGuest = "guest"

const (
	// VolumeImageName is a guest-mounted branch image's name in the pod's
	// directory.
	VolumeImageName = "volume.img"
	// VolumeRootName is the empty directory beside it where the guest binds the
	// mounted volume's root for the client that attached it.
	VolumeRootName = "volume"
	// VolumeReportName is the guest's teardown report beside the image.
	VolumeReportName = "volume.json"
)

// VolumeReport is what the guest's mount broker writes after the job: it
// unmounted the volume everywhere it bound it, flushed and trimmed it, and
// measured it while mounted. It is guest written: it can only withhold a
// publication, never force one. The broker also copies the volume's
// `.tuist-paths` beside it.
type VolumeReport struct {
	// Clean is set only when the filesystem recorded no write-back errors and
	// its loop device was released after the unmount.
	Clean bool `json:"clean"`
	// Changed reports whether anything in the volume changed after it was
	// mounted (the host's ctime walk, run in the guest).
	Changed       bool  `json:"changed"`
	UsedBytes     int64 `json:"used_bytes"`
	CapacityBytes int64 `json:"capacity_bytes"`
}

var errNoVolumeReport = fmt.Errorf("%w: no volume teardown report", ErrWithheld)

// ReadVolumeReport reads and validates the guest's report in the pod's volume
// directory without following links. Anything malformed is no report.
func ReadVolumeReport(path string) (VolumeReport, error) {
	var report VolumeReport
	if err := readGuestReport(path, VolumeReportName, &report); err != nil {
		return VolumeReport{}, err
	}
	if report.UsedBytes < 0 || report.CapacityBytes <= 0 || report.UsedBytes > report.CapacityBytes {
		return VolumeReport{}, errors.New("invalid volume report")
	}
	return report, nil
}

// exposeGuest links the branch into the pod's directory with an empty
// directory for the guest to bind its root at, and writes the lease proof.
func (b *LocalImages) exposeGuest(slot Slot, path string) error {
	dir, err := openPodDir(path)
	if err != nil {
		return err
	}
	err = dir.Mkdir(VolumeRootName, 0755)
	dir.Close()
	if err != nil && !os.IsExist(err) {
		return err
	}
	return b.exposeImage(slot, path, VolumeImageName)
}

// measureGuest reports the usage the guest measured before unmounting; it is
// unknown until then.
func measureGuest(path string) (int64, int64, error) {
	report, err := ReadVolumeReport(path)
	if err != nil {
		return 0, 0, err
	}
	return report.UsedBytes, report.CapacityBytes, nil
}

// sealGuest applies the host-mounted branch's rules to the guest's report:
// cold, full and unchanged branches are withheld, and the image must still be
// the branch and carry a cleanly unmounted, error-free superblock.
func (b *LocalImages) sealGuest(slot Slot, path string) error {
	if b.Cold(slot) && !slot.PublishCold {
		return ErrWithheld
	}
	report, err := ReadVolumeReport(path)
	if err != nil || !report.Clean {
		return errNoVolumeReport
	}
	verify := func() error { return b.verifyExposed(slot, path, VolumeImageName) }
	if err := verify(); err != nil {
		return err
	}
	if outOfSpace(report.UsedBytes, report.CapacityBytes) {
		return ErrFull
	}
	if !report.Changed {
		b.keepUnchanged(slot, verify)
		return ErrUnchanged
	}
	if err := recordPaths(b.image(slot), path); err != nil {
		return err
	}
	return b.publish(slot)
}
