package cachevolumes

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"time"

	"golang.org/x/sys/unix"
)

// KindDocker is a repository's Docker data root. The guest loop-mounts the
// branch image itself, because overlay2 needs a filesystem native to the guest
// kernel, so the host never mounts it: it exposes the unmounted image, checks
// only fixed superblock fields after the VM is gone, and publishes its extents.
const KindDocker = "docker"

const (
	// DockerVolumeBytes is a data root's logical size, the room a job had on the
	// ephemeral data root it replaces.
	DockerVolumeBytes = 100_000_000_000
	// DockerPublishBytes bounds what a data root may save.
	DockerPublishBytes = 30_000_000_000
	// DockerGrowthBytes is what admission reserves above the saved data root for
	// the job's pulls and container layers.
	DockerGrowthBytes = 20_000_000_000
	// DockerImageName is the branch image's name in the pod's directory.
	DockerImageName = "docker.img"
	// DockerReportName is the guest's teardown report beside the image.
	DockerReportName = "docker.json"
	// DockerMergeImageName is the clone of the lineage's saved head a
	// finished job merges its images with, beside the branch image.
	DockerMergeImageName = "head.img"
)

const dockerReportLimit = 512 << 10
const dockerImageLimit = 500
const dockerReferenceLimit = 16

var dockerImageID = regexp.MustCompile(`^sha256:[a-f0-9]{64}$`)
var dockerReference = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9._/:@-]{0,254}$`)

// DockerReport is what the guest's sidecar writes after it removed the job's
// containers, volumes and image tags and unmounted the data root. It is guest
// written: it can only withhold a publication, never force one.
type DockerReport struct {
	// Clean is set only after a clean unmount.
	Clean bool `json:"clean"`
	// Changed reports whether the set of images or build-cache records differs
	// from the one the job mounted.
	Changed bool `json:"changed"`
	// Reset reports a data root the guest formatted empty because the saved
	// one could not be mounted.
	Reset bool `json:"reset"`
	// MergedGeneration is the saved head the guest merged the job's images
	// with, or 0; MergedInto names the image holding the merge, "branch" or
	// "head". The generation must be the one the host offered.
	MergedGeneration int64         `json:"merged_generation"`
	MergedInto       string        `json:"merged_into"`
	Images           []DockerImage `json:"images"`
	BuildCacheBytes  int64         `json:"build_cache_bytes"`
}

// DockerImage is one image the data root keeps, with the references the jobs
// used for it and when one last pulled, ran or built it.
type DockerImage struct {
	ID         string    `json:"id"`
	References []string  `json:"references"`
	SizeBytes  int64     `json:"size_bytes"`
	LastUsedAt time.Time `json:"last_used_at"`
}

var errNoDockerReport = fmt.Errorf("%w: no teardown report", ErrWithheld)

// ErrSuperseded withholds a data root whose lineage another job saved since it
// was mounted: it could only lose the compare-and-swap, so it is not compressed.
var ErrSuperseded = fmt.Errorf("%w: superseded", ErrWithheld)

// ReadDockerReport reads and validates the guest's report in the pod's volume
// directory without following links. Anything malformed is no report.
func ReadDockerReport(path string) (DockerReport, error) {
	var report DockerReport
	if err := readGuestReport(path, DockerReportName, &report); err != nil {
		return DockerReport{}, err
	}
	if !validDockerReport(report) {
		return DockerReport{}, errors.New("invalid docker report")
	}
	return report, nil
}

// readGuestReport decodes a guest-written report in the pod's directory,
// bounded and without following links.
func readGuestReport(path, name string, report any) error {
	root, err := openPodDir(path)
	if err != nil {
		return err
	}
	defer root.Close()
	info, err := root.Lstat(name)
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() || info.Size() > dockerReportLimit {
		return errors.New("invalid guest report")
	}
	file, err := root.Open(name)
	if err != nil {
		return err
	}
	defer file.Close()
	return json.NewDecoder(io.LimitReader(file, dockerReportLimit)).Decode(report)
}

func validDockerReport(report DockerReport) bool {
	if len(report.Images) > dockerImageLimit || report.BuildCacheBytes < 0 {
		return false
	}
	if report.MergedGeneration < 0 || (report.MergedGeneration > 0) != (report.MergedInto == "branch" || report.MergedInto == "head") {
		return false
	}
	for _, image := range report.Images {
		if !dockerImageID.MatchString(image.ID) || image.SizeBytes < 0 || len(image.References) > dockerReferenceLimit {
			return false
		}
		for _, reference := range image.References {
			if !dockerReference.MatchString(reference) {
				return false
			}
		}
	}
	return true
}

// exposeImage links the branch image into the pod's directory as name, which
// the guest sees over virtio-fs. A retried attach finds the same link.
func (b *LocalImages) exposeImage(slot Slot, path, name string) error {
	dir, err := openPodDir(path)
	if err != nil {
		return err
	}
	defer dir.Close()
	image := b.image(slot)
	if err := linkInto(image, dir, name); errors.Is(err, os.ErrExist) {
		if !sameFileIn(image, dir, name) {
			return errors.New("image link replaced")
		}
	} else if err != nil {
		return err
	}
	return writeMarkerIn(slot, dir)
}

// openPodDir opens the volume's directory in the pod's share. The guest writes
// that share and can replace the directory with a link before the host
// exposes a volume in it. Any link there is refused, so the host's links and
// files never land elsewhere, where teardown (which removes only the link)
// would leave them holding disk.
func openPodDir(path string) (*os.Root, error) {
	parent, err := os.OpenRoot(filepath.Dir(path))
	if err != nil {
		return nil, err
	}
	defer parent.Close()
	base := filepath.Base(path)
	root, err := parent.OpenRoot(base)
	if err != nil {
		return nil, err
	}
	// os.Root follows a link that stays inside the parent, so check that the
	// directory opened is the one named, not a link to another.
	named, err := parent.Lstat(base)
	if err == nil && named.IsDir() {
		var opened os.FileInfo
		if opened, err = root.Stat("."); err == nil && os.SameFile(named, opened) {
			return root, nil
		}
	}
	root.Close()
	return nil, fmt.Errorf("%s is not the pod's volume directory", path)
}

// linkInto hard-links image into dir as name, never following a link at name.
func linkInto(image string, dir *os.Root, name string) error {
	d, err := dir.Open(".")
	if err != nil {
		return err
	}
	defer d.Close()
	if err := unix.Linkat(unix.AT_FDCWD, image, int(d.Fd()), name, 0); err != nil {
		return &os.LinkError{Op: "linkat", Old: image, New: filepath.Join(dir.Name(), name), Err: err}
	}
	return nil
}

// sameFileIn reports whether name in dir, never followed, is the image itself.
func sameFileIn(image string, dir *os.Root, name string) bool {
	a, err := os.Stat(image)
	if err != nil {
		return false
	}
	b, err := dir.Lstat(name)
	return err == nil && b.Mode().IsRegular() && os.SameFile(a, b)
}

// sameFile reports whether link, never followed, is the image itself.
func sameFile(image, link string) bool {
	a, err := os.Stat(image)
	if err != nil {
		return false
	}
	b, err := os.Lstat(link)
	return err == nil && b.Mode().IsRegular() && os.SameFile(a, b)
}

// measureDocker reports the bytes the image's blocks take and its logical size.
func (b *LocalImages) measureDocker(slot Slot) (int64, int64, error) {
	info, err := os.Stat(b.image(slot))
	if err != nil {
		return 0, 0, err
	}
	return allocatedBytes(b.image(slot)), info.Size(), nil
}

// verifyExposed checks a guest-written image without interpreting it: the
// pod's link, name, must still be the branch, and the superblock must record a
// clean unmount with no errors. It never mounts or fscks the image on the host.
func (b *LocalImages) verifyExposed(slot Slot, path, name string) error {
	if !sameFile(b.image(slot), filepath.Join(path, name)) {
		return fmt.Errorf("%w: guest image replaced", ErrPoisoned)
	}
	if err := ext4Clean(b.image(slot)); err != nil {
		return errors.Join(ErrPoisoned, err)
	}
	return nil
}

func (b *LocalImages) sealDocker(slot Slot, path string) error {
	if b.Cold(slot) && !slot.PublishCold {
		return ErrWithheld
	}
	report, err := ReadDockerReport(path)
	if err != nil || !report.Clean {
		return errNoDockerReport
	}
	if report.MergedGeneration > 0 {
		return b.sealDockerMerge(slot, path, report)
	}
	// The allocation's CAS base can be newer than the bytes actually mounted.
	// Publishing an unmerged older clone would pass CAS and erase that head's
	// images/builders. A failed or skipped guest merge must withhold it instead.
	if b.MountedGeneration(slot) > 0 {
		return ErrSuperseded
	}
	if err := b.verifyExposed(slot, path, DockerImageName); err != nil {
		return err
	}
	if !report.Changed {
		b.keepUnchanged(slot, func() error { return b.verifyExposed(slot, path, DockerImageName) })
		return ErrUnchanged
	}
	if allocatedBytes(b.image(slot)) > DockerPublishBytes {
		return ErrFull
	}
	if heads, ok := b.Transfer.(HeadReader); ok {
		if head, err := heads.Head(slot); errors.Is(err, ErrConflict) || (err == nil && head.BaseGeneration != slot.BaseGeneration) {
			return ErrSuperseded
		}
	}
	return b.publish(slot)
}

// dockerMerge is the saved head a finished job was offered to merge its images
// with. Its clone sits beside the branch image until the seal adopts or
// deletes it.
type dockerMerge struct {
	Generation    int64  `json:"generation"`
	ImageDigest   string `json:"image_digest"`
	ContentDigest string `json:"content_digest"`
}

var errNoDockerMerge = fmt.Errorf("%w: merged with a head this host did not offer", ErrWithheld)

// Rebaser moves a use's base to its lineage's current head once its data root
// holds that head's content, so its publication fast-forwards that head.
type Rebaser interface {
	Rebase(Slot) error
}

// ExposeDockerHead clones the lineage's saved head into the pod's directory as
// head.img, so the job's guest can merge its images with the ones jobs saved
// since its data root was mounted. It downloads the head when this host does
// not hold it. Offering the same head again finds the same clone.
func (b *LocalImages) ExposeDockerHead(ctx context.Context, slot Slot, path string, head Identity) error {
	merge := dockerMerge{Generation: head.BaseGeneration, ImageDigest: head.ImageDigest, ContentDigest: head.ContentDigest}
	saved := slot
	saved.BaseGeneration, saved.ImageDigest, saved.ContentDigest = merge.Generation, merge.ImageDigest, merge.ContentDigest
	if slot.Kind != KindDocker || merge.Generation <= 0 || !validHead(saved.Identity) || !scopePattern.MatchString(slot.Scope) {
		return errors.New("invalid docker merge head")
	}
	dir, err := openPodDir(path)
	if err != nil {
		return err
	}
	defer dir.Close()
	clone := b.image(slot) + ".merge"
	if offered, err := b.dockerMerge(slot); err == nil && offered == merge && sameFileIn(clone, dir, DockerMergeImageName) {
		return nil
	}
	if !b.HasMaster(saved.Identity) {
		if err := b.reserve(ctx); err != nil {
			return err
		}
		if err := b.fetchMaster(ctx, saved, true, func(string, string) error { return nil }); err != nil {
			return err
		}
	}
	if err := dir.Remove(DockerMergeImageName); err != nil && !os.IsNotExist(err) {
		return err
	}
	for _, stale := range []string{clone, b.image(slot) + ".merge.json"} {
		if err := os.Remove(stale); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	unlock, err := b.lockContext(ctx, slot.Scope)
	if err != nil {
		return err
	}
	err = b.cloneContext(ctx, b.master(saved), clone)
	unlock()
	if err != nil {
		return err
	}
	data, _ := json.Marshal(merge)
	if err := os.WriteFile(b.image(slot)+".merge.json", data, 0600); err != nil {
		return err
	}
	if err := syncFile(b.image(slot) + ".merge.json"); err != nil {
		return err
	}
	return linkInto(clone, dir, DockerMergeImageName)
}

func (b *LocalImages) dockerMerge(slot Slot) (dockerMerge, error) {
	var merge dockerMerge
	data, err := os.ReadFile(b.image(slot) + ".merge.json")
	if err != nil {
		return merge, err
	}
	return merge, json.Unmarshal(data, &merge)
}

// sealDockerMerge publishes a data root the guest merged with the saved head
// this host offered, rebased onto that head. A merge into the head's clone
// replaces the branch with it; the rest of the checks are a branch's.
func (b *LocalImages) sealDockerMerge(slot Slot, path string, report DockerReport) error {
	merge, err := b.dockerMerge(slot)
	if err != nil || merge.Generation != report.MergedGeneration {
		return errNoDockerMerge
	}
	if merge.Generation < slot.BaseGeneration {
		return ErrSuperseded
	}
	rebase := merge.Generation > slot.BaseGeneration
	image := b.image(slot)
	switch report.MergedInto {
	case "head":
		link := filepath.Join(path, DockerMergeImageName)
		clone := image + ".merge"
		if _, err := os.Stat(clone); err == nil {
			if !sameFile(clone, link) {
				return fmt.Errorf("%w: docker head image replaced", ErrPoisoned)
			}
			if err := durableRename(clone, image); err != nil {
				return err
			}
		} else if !os.IsNotExist(err) {
			return err
		}
		// The merged clone is the branch now, so a retried seal finds it there.
		if !sameFile(image, link) {
			return fmt.Errorf("%w: docker head image replaced", ErrPoisoned)
		}
		if err := ext4Clean(image); err != nil {
			return errors.Join(ErrPoisoned, err)
		}
	case "branch":
		if err := b.verifyExposed(slot, path, DockerImageName); err != nil {
			return err
		}
	}
	if allocatedBytes(image) > DockerPublishBytes {
		return ErrFull
	}
	slot.BaseGeneration, slot.ImageDigest, slot.ContentDigest = merge.Generation, merge.ImageDigest, merge.ContentDigest
	// A stale local mount can merge onto the head already pinned by allocation.
	// No server base change is needed then (the rebase API requires an advance).
	// Publication still performs its normal preflight and HEAD CAS.
	if rebaser, ok := b.Transfer.(Rebaser); ok && rebase {
		if err := rebaser.Rebase(slot); errors.Is(err, ErrConflict) {
			return ErrSuperseded
		} else if err != nil {
			return err
		}
	}
	return b.publish(slot)
}

// releaseExposed removes the pod's directory, which holds only guest-written
// files and the image's link, and the branch image.
func (b *LocalImages) releaseExposed(slot Slot, path string, suffixes []string) error {
	if err := os.RemoveAll(path); err != nil {
		return err
	}
	_ = os.Remove(filepath.Dir(path))
	for _, suffix := range append(suffixes, ".merge", ".merge.json") {
		if err := os.Remove(b.image(slot) + suffix); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	return nil
}

// ext4Clean reads the superblock's fixed fields: a filesystem the guest
// unmounted cleanly has no journal to recover and recorded no errors.
func ext4Clean(image string) error {
	f, err := os.Open(image)
	if err != nil {
		return err
	}
	defer f.Close()
	var sb [1024]byte
	if _, err = f.ReadAt(sb[:], 1024); err != nil {
		return err
	}
	if binary.LittleEndian.Uint16(sb[0x38:]) != 0xEF53 {
		return errors.New("not an ext4 filesystem")
	}
	state := binary.LittleEndian.Uint16(sb[0x3A:])
	incompat := binary.LittleEndian.Uint32(sb[0x60:])
	errorCount := binary.LittleEndian.Uint32(sb[0x194:])
	switch {
	case incompat&0x4 != 0:
		return errors.New("ext4 journal needs recovery: not unmounted cleanly")
	case state&0x1 == 0 || state&0x2 != 0 || errorCount != 0:
		return errors.New("ext4 recorded errors")
	}
	return nil
}

// dockerFormatArgs format a data root's empty image with its inode tables and
// journal zeroed, which costs nothing on a sparse file and leaves the guest's
// kernel no background zeroing to do.
var dockerFormatArgs = []string{"-F", "-q", "-m", "0", "-E", "lazy_itable_init=0,lazy_journal_init=0,nodiscard"}
