package macosandbox

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/archive"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
)

// An evicted sandbox on a stacked image moves to another Mac as its disk
// alone. A clone of a stacked image reads the image's disk from Tart's content
// store and writes to its own `overlay.asif`, which therefore holds every
// write of the session, its workspace volume included. The archive is that
// overlay with the VM's `config.json` and `nvram.bin`; a restore clones the
// same image on another host and puts them in place. The checkpoint stays
// behind: Apple encrypts it for the Mac that wrote it, so a restore cold boots.
var archivedFiles = []string{"config.json", "nvram.bin", "overlay.asif"}

// archiveTimeout bounds an upload or a restore's download; the server waits
// 31 minutes for an archive.
const archiveTimeout = 30 * time.Minute

// A restore is on a waiting session's path and a rack Mac has the memory and
// the 10G link for it: on 2026-12-01 one fetched 248 MB/s from account
// storage over 8 streams and 415 MB/s over 32 (256 MiB of segments), and
// decoded 409 MB/s with one zstd goroutine and 643 MB/s with one per CPU.
// Restores ran at 77 to 124 MB/s with sandboxd's defaults.
func init() {
	archive.DownloadStreams = 32
	archive.DecoderConcurrency = 0
}

var (
	ErrNotArchivable      = errors.New("sandbox is not archivable")
	ErrArchiveInterrupted = errors.New("archive interrupted by a resume or delete")
	ErrArchiveMismatch    = errors.New("archive does not match the sandbox")
)

// Archive uploads an evicted sandbox's disk. It changes nothing on the host:
// the server deletes the sandbox once the upload is complete. A resume or a
// delete meanwhile interrupts it.
func (m *Manager) Archive(ctx context.Context, a protocol.ArchiveArgs) (protocol.ArchiveResult, error) {
	m.Gate.Lock()
	r, err := m.get(a.SandboxID)
	switch {
	case err != nil:
	case r.State != "paused" || r.Resident || r.Operation != "":
		err = fmt.Errorf("%w: it is %s and resident=%t", ErrNotArchivable, r.State, r.Resident)
	case !r.DisksSynced:
		err = fmt.Errorf("%w: its disks were not flushed before it paused", ErrNotArchivable)
	case m.archiving[a.SandboxID] != nil:
		err = fmt.Errorf("%w: it is already being archived", ErrNotArchivable)
	}
	if err != nil {
		m.Gate.Unlock()
		return protocol.ArchiveResult{}, err
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	if m.archiving == nil {
		m.archiving = map[string]context.CancelFunc{}
	}
	m.archiving[a.SandboxID] = cancel
	snapshot := *r
	m.Gate.Unlock()
	defer func() {
		m.Gate.Lock()
		delete(m.archiving, a.SandboxID)
		m.Gate.Unlock()
	}()

	res, err := m.Runtime.Archive(ctx, &snapshot, a)
	if err != nil && ctx.Err() != nil {
		return res, ErrArchiveInterrupted
	}
	return res, err
}

// interruptArchive cancels an upload of the sandbox, under the host gate,
// before anything writes to its disk or removes it.
func (m *Manager) interruptArchive(id string) {
	if cancel := m.archiving[id]; cancel != nil {
		cancel()
	}
}

func (t *TartRuntime) Archive(ctx context.Context, r *Record, a protocol.ArchiveArgs) (protocol.ArchiveResult, error) {
	if linuxTemplate(r.Template) {
		return protocol.ArchiveResult{}, errLinuxCheckpoint
	}
	header := archive.Header{Template: r.Template, Tag: r.TemplateTag, WorkspaceGB: r.WorkspaceGB, SourceSandbox: r.SandboxID, CreatedAt: time.Now().UTC(), DisksSynced: true}
	res, err := uploadDisk(ctx, t.directory(r), header, a.PartURLs, a.PartSize)
	if err == nil {
		slog.Info("macOS sandbox archived", "sandbox_id", r.SandboxID, "bytes", res.Bytes, "stored_bytes", res.StoredBytes, "parts", len(res.Parts), "duration_ms", res.DurationMs)
	}
	return res, err
}

// uploadDisk uploads a stopped VM's archivedFiles from dir, a sandbox's or a
// disk snapshot's, through the presigned parts. A standalone disk.img would
// carry the whole image, so only a stacked VM qualifies.
func uploadDisk(ctx context.Context, dir string, header archive.Header, partURLs []string, partSize int64) (protocol.ArchiveResult, error) {
	start := time.Now()
	if _, err := os.Stat(filepath.Join(dir, "disk.img")); err == nil {
		return protocol.ArchiveResult{}, fmt.Errorf("%w: its image is not stacked", ErrNotArchivable)
	}
	sources := make([]archive.Source, 0, len(archivedFiles))
	defer func() {
		for _, s := range sources {
			s.File.Close()
		}
	}()
	for _, name := range archivedFiles {
		f, err := os.Open(filepath.Join(dir, name))
		if err != nil {
			return protocol.ArchiveResult{}, err
		}
		sources = append(sources, archive.Source{Name: name, File: f})
	}
	uploader, err := archive.NewUploader(ctx, http.DefaultClient, partURLs, partSize)
	if err != nil {
		return protocol.ArchiveResult{}, err
	}
	stored, err := archive.Write(uploader, header, sources)
	if closeErr := uploader.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return protocol.ArchiveResult{}, err
	}
	parts := make([]protocol.ArchivePart, 0, len(uploader.Parts()))
	for _, part := range uploader.Parts() {
		parts = append(parts, protocol.ArchivePart{PartNumber: part.PartNumber, ETag: part.ETag})
	}
	return protocol.ArchiveResult{Parts: parts, Bytes: uploader.Bytes(), SHA256: uploader.SHA256(), StoredBytes: stored, DisksSynced: true, DurationMs: time.Since(start).Milliseconds()}, nil
}

// restore creates the sandbox from its archive: a clone of the same image
// with the archived files in place of its own, cold booted. The archived
// config keeps the machine identity the guest's install was made with.
func (t *TartRuntime) restore(ctx context.Context, r *Record) error {
	if r.FromArchive.TailOffset != 0 || r.FromArchive.LazyDisks {
		return errors.New("from_archive needs a URL, a size and a checksum, and no memory")
	}
	start := time.Now()
	c := t.client(r)
	if err := t.roomForClone(ctx, c, r.MemoryMB); err != nil {
		return err
	}
	header, image, current, err := t.cloneArchived(ctx, c, r.VMName(), r.Template, r.TemplateTag, r.WorkspaceGB, *r.FromArchive)
	if err != nil {
		return err
	}
	src := r.FromArchive
	downloaded := time.Since(start)
	if err := c.Set(ctx, r.VMName(), r.VCPUs, r.MemoryMB); err != nil {
		return err
	}
	t.setDisplay(ctx, c, r)
	if err := t.checkDisk(ctx, r); err != nil {
		return err
	}
	if err := t.writeEnv(c.HomeDir, r); err != nil {
		return err
	}
	h, err := c.StartWithOptions(ctx, r.VMName(), t.options(r))
	if err != nil {
		return err
	}
	if _, err := t.waitGuestReady(ctx, r, h); err != nil {
		return err
	}
	// The workspace volume is on the restored disk, but a cold boot mounts
	// it under /Volumes.
	if _, err := c.Exec(ctx, r.VMName(), "/bin/sh", "-c", remountWorkspace); err != nil {
		return err
	}
	r.WorkspaceVolumeGB = r.WorkspaceGB
	_, err = t.control(ctx, r, "status")
	slog.Info("macOS sandbox restored from its archive", "sandbox_id", r.SandboxID, "source_sandbox", header.SourceSandbox, "image", image, "current_image", current, "bytes", src.Bytes, "download_ms", downloaded.Milliseconds(), "total_ms", time.Since(start).Milliseconds())
	return err
}

// archivePullTimeout bounds the background pull of an archived image
// (PrepareRestore). A whole image on a base the host lacks is 60 to 170 GB;
// on 2026-12-07 one ran past the create's 30 minutes on ber1 b15.
const archivePullTimeout = 3 * time.Hour

// archivePullHold is how long a pulled archived image stays cached for the
// resume that asked for it, whatever its base (usedImages keeps an archive's
// image only on a base the host holds for another).
const archivePullHold = 6 * time.Hour

// ErrArchivedImagePulling refuses a restore while this host pulls the image
// its archive was made on. The server keeps the restore on this host, so it
// starts no second pull, and asks the caller to resume again later.
var ErrArchivedImagePulling = errors.New("macOS archived image downloading")

// An archived image's background pull, as its directory under ArchivePulls
// records it: running, or done with its error, and when it started or
// finished.
type archivePull struct {
	dir string
	// source is the index of the source it pulls from (ImageMirrors.pulls).
	source  int
	pid     int
	running bool
	err     error
	at      time.Time
}

// errArchivePullLost is a pull that ended without an exit status: its
// process group was killed, as a host reboot does. It is pulled again.
var errArchivePullLost = errors.New("the pull ended without an exit status")

// PrepareRestore makes sure of the earlier image an archive of template made
// on tag needs, outside the host gate (Manager.Create). A cached image (or one
// the CI store seeds) restores now. Otherwise the pull runs in the background,
// apart from any create, and this refuses with ErrArchivedImagePulling until
// it is done: a pull of a whole image ran past the create's 30 minutes, and
// every tart-kubelet restart cancelled one tied to a create (2026-12-07). The
// pull runs outside tart-kubelet (tart.Client.StartPull) and its state is on
// disk, so a restart neither stops it nor forgets it: on 2026-12-21 the
// release rollout restarted larch a10 39 minutes into a pull a customer's
// restore waited on, and the next resume started it over. A failed pull
// answers its error to the next restore, and the one after that pulls again;
// one killed without an exit status is pulled again at once. An archive this
// host cannot restore is left for cloneArchived to refuse.
func (t *TartRuntime) PrepareRestore(ctx context.Context, template, tag string) error {
	current, ok := t.Templates.Image(template)
	if !ok {
		return nil
	}
	image, err := restoreImage(current, tag)
	if err != nil || image == current {
		return nil
	}
	// Holding images keeps collectImages from deleting the image while it is
	// checked; it collects nothing while an archived image pulls
	// (archivePullRunning). images is taken first, as collectImages does.
	t.images.RLock()
	defer t.images.RUnlock()
	t.archivePullsMu.Lock()
	defer t.archivePullsMu.Unlock()
	if pull := t.readArchivePull(image); pull != nil {
		switch {
		case pull.running && time.Since(pull.at) < archivePullTimeout:
			return fmt.Errorf("%w: %s", ErrArchivedImagePulling, image)
		case pull.running:
			_ = syscall.Kill(-pull.pid, syscall.SIGKILL)
			_ = os.RemoveAll(pull.dir)
			return archivePullError(image, fmt.Errorf("the pull ran past %s", archivePullTimeout))
		case errors.Is(pull.err, errArchivePullLost):
			slog.Warn("macOS archived image pull ended without finishing; pulling again", "image", image)
			_ = os.RemoveAll(pull.dir)
		case pull.err != nil:
			// A mirror that lacks the image moves the pull on to the next
			// source rather than failing every restore the same way: on
			// 2027-01-01 the rack cache, whose only source is the VM image
			// registry, answered MANIFEST_UNKNOWN for an archive's image
			// ghcr.io still served.
			if next := pull.source + 1; next < len(t.Mirrors.pulls(image)) {
				slog.Warn("macOS archived image pull failed; pulling from the next source", "image", image, "error", pull.err)
				if err := t.startArchivePull(image, pull.dir, next); err != nil {
					_ = os.RemoveAll(pull.dir)
					return archivePullError(image, err)
				}
				return fmt.Errorf("%w: %s", ErrArchivedImagePulling, image)
			}
			_ = os.RemoveAll(pull.dir)
			return archivePullError(image, pull.err)
		}
	}

	cached, overlay, err := stageImage(ctx, t.Client, t.CIStore, t.Mirrors, image, current)
	if err != nil || cached {
		return archivePullError(image, err)
	}
	dir := t.archivePullDir(image)
	if err := t.startArchivePull(image, dir, 0); err != nil {
		_ = os.RemoveAll(dir)
		return archivePullError(image, err)
	}
	slog.Info("macOS archived image pull started", "image", image, "overlay_only", overlay)
	return fmt.Errorf("%w: %s", ErrArchivedImagePulling, image)
}

// startArchivePull starts image's pull from its source-th source
// (ImageMirrors.pulls), recorded in dir: the image, the source, the pull's
// process ID, then its output and exit status (tart.Client.StartPull). While
// this process lives it logs the pull's end.
func (t *TartRuntime) startArchivePull(image, dir string, source int) error {
	if err := os.RemoveAll(dir); err != nil {
		return err
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(dir, "image"), []byte(image), 0o600); err != nil {
		return err
	}
	pulls := t.Mirrors.pulls(image)
	if len(pulls) == 0 {
		return fmt.Errorf("%s: %w", image, errUpstreamRefused)
	}
	if err := os.WriteFile(filepath.Join(dir, "source"), []byte(strconv.Itoa(source)), 0o600); err != nil {
		return err
	}
	pid, exited, err := t.Client.StartPull(pulls[source].ref, pulls[source].insecure, dir)
	if err != nil {
		return err
	}
	if err := atomicFile(filepath.Join(dir, "pid"), []byte(strconv.Itoa(pid))); err != nil {
		_ = syscall.Kill(-pid, syscall.SIGKILL)
		return err
	}
	go func() {
		<-exited
		t.archivePullsMu.Lock()
		pull := t.readArchivePull(image)
		t.archivePullsMu.Unlock()
		if pull != nil && !pull.running {
			started, _ := os.Stat(filepath.Join(dir, "pid"))
			var pullMs int64
			if started != nil {
				pullMs = pull.at.Sub(started.ModTime()).Milliseconds()
			}
			slog.Info("macOS archived image pulled", "image", image, "pull_ms", pullMs, "error", pull.err)
		}
	}()
	return nil
}

// archivePullDir is image's pull directory under ArchivePulls.
func (t *TartRuntime) archivePullDir(image string) string {
	sum := sha256.Sum256([]byte(image))
	return filepath.Join(t.ArchivePulls, hex.EncodeToString(sum[:]))
}

// readArchivePull reads image's pull from its directory, nil without one.
// Callers hold archivePullsMu.
func (t *TartRuntime) readArchivePull(image string) *archivePull {
	if t.ArchivePulls == "" {
		return nil
	}
	return readArchivePullDir(t.archivePullDir(image))
}

func readArchivePullDir(dir string) *archivePull {
	pull := &archivePull{dir: dir}
	if source, err := os.ReadFile(filepath.Join(dir, "source")); err == nil {
		pull.source, _ = strconv.Atoi(strings.TrimSpace(string(source)))
	}
	if status, err := os.Stat(filepath.Join(dir, "status")); err == nil {
		pull.at = status.ModTime()
		code, _ := os.ReadFile(filepath.Join(dir, "status"))
		if c := strings.TrimSpace(string(code)); c != "0" {
			output, _ := os.ReadFile(filepath.Join(dir, "output"))
			if len(output) > 2048 {
				output = output[len(output)-2048:]
			}
			pull.err = fmt.Errorf("tart pull exited %s: %s", c, strings.TrimSpace(string(output)))
		}
		return pull
	}
	data, err := os.ReadFile(filepath.Join(dir, "pid"))
	if err != nil {
		if _, err := os.Stat(dir); err != nil {
			return nil
		}
		// Started, then killed with tart-kubelet before its pid was recorded.
		pull.err = errArchivePullLost
		return pull
	}
	if info, err := os.Stat(filepath.Join(dir, "pid")); err == nil {
		pull.at = info.ModTime()
	}
	pull.pid, _ = strconv.Atoi(strings.TrimSpace(string(data)))
	if pull.pid > 0 && pullRuns(pull.pid, dir) {
		pull.running = true
	} else {
		pull.err = errArchivePullLost
	}
	return pull
}

// pullRuns reports whether pid is still the pull recorded in dir, and not
// another process given its ID since (after a reboot). The pull's shell names
// dir right after its script (tart.Client.StartPull); the image it names is
// the source's, a mirror's host in place of the upstream's, so matching the
// upstream image saw every running mirror pull as lost. -ww keeps ps from
// cutting the line to a width.
var pullRuns = func(pid int, dir string) bool {
	out, err := exec.Command("ps", "-ww", "-o", "args=", "-p", strconv.Itoa(pid)).Output()
	return err == nil && strings.Contains(string(out), dir)
}

// archivePulls reads every pull under ArchivePulls, by image.
// Callers hold archivePullsMu.
func (t *TartRuntime) archivePulls() map[string]*archivePull {
	pulls := map[string]*archivePull{}
	if t.ArchivePulls == "" {
		return pulls
	}
	entries, _ := os.ReadDir(t.ArchivePulls)
	for _, entry := range entries {
		dir := filepath.Join(t.ArchivePulls, entry.Name())
		image, err := os.ReadFile(filepath.Join(dir, "image"))
		if err != nil {
			continue
		}
		if pull := readArchivePullDir(dir); pull != nil {
			pulls[string(image)] = pull
		}
	}
	return pulls
}

// archivePullRunning reports whether an archived image is pulling, during
// which collectImages deletes nothing: an overlay's pull reads the base it
// stacks on.
func (t *TartRuntime) archivePullRunning() bool {
	t.archivePullsMu.Lock()
	defer t.archivePullsMu.Unlock()
	for _, pull := range t.archivePulls() {
		if pull.running {
			return true
		}
	}
	return false
}

// archivePullError is a restore's answer when the archived image could not be
// prepared. No room to pull it refuses for room before the create records
// anything, so the server passes the restore to the next host
// (`host_refused?`) and says so when every host refuses. Since the move into
// Xcode bundles an archived image can have a base this host does not hold.
func archivePullError(image string, err error) error {
	if errors.Is(err, ErrCapacity) {
		return fmt.Errorf("%w: no room to pull the archived image %s", ErrCapacity, image)
	}
	if err != nil {
		return fmt.Errorf("preparing archived image %s: %w", image, err)
	}
	return nil
}

// heldArchiveImages are the archived images pulled in the background within
// archivePullHold, which collectImages keeps for the resume that asked. A
// pull directory older than that, finished or not answered, is removed.
func (t *TartRuntime) heldArchiveImages() []string {
	t.archivePullsMu.Lock()
	defer t.archivePullsMu.Unlock()
	var held []string
	for image, pull := range t.archivePulls() {
		switch {
		case pull.running:
		case time.Since(pull.at) > archivePullHold:
			_ = os.RemoveAll(pull.dir)
		case pull.err == nil:
			held = append(held, image)
		}
	}
	return held
}

// cloneArchived clones the image an archive was made on into vm, then puts
// the archived files in place of the clone's: the VM a restore boots and a
// disk snapshot copy keeps. It answers the archive's header, the image and
// whether that is the template's current one.
func (t *TartRuntime) cloneArchived(ctx context.Context, c *tart.Client, vm, template, tag string, workspaceGB int, src protocol.ArchiveSource) (archive.Header, string, bool, error) {
	var header archive.Header
	if src.URL == "" || src.Bytes <= 0 || src.SHA256 == "" {
		return header, "", false, errors.New("from_archive needs a URL, a size and a checksum")
	}
	t.images.RLock()
	cloned := false
	defer func() {
		if !cloned {
			t.images.RUnlock()
		}
	}()
	current, ok := t.Templates.Image(template)
	if !ok {
		return header, "", false, fmt.Errorf("%w: the host has no template %s", ErrArchiveMismatch, template)
	}
	image, err := restoreImage(current, tag)
	if err != nil {
		return header, "", false, err
	}
	// The overlay holds only the blocks the session wrote, so it needs the
	// exact image it was cloned from. A release since then moved the
	// template on; the old image comes from the CI store or the registry,
	// where it usually shares the current one's base, so only its overlay
	// is pulled. collectImages removes it again once nothing uses it.
	if image != current {
		if err := ensureImage(ctx, t.Client, t.CIStore, t.Mirrors, image, current); err != nil {
			return header, "", false, fmt.Errorf("preparing archived image %s: %w", image, err)
		}
	}
	err = c.Clone(ctx, image, vm)
	cloned = true
	t.images.RUnlock()
	if err != nil {
		return header, "", false, err
	}
	dir := filepath.Join(c.HomeDir, "vms", vm)
	if _, err := os.Stat(filepath.Join(dir, "overlay.asif")); err != nil {
		return header, "", false, fmt.Errorf("%w: the image is not stacked", ErrArchiveMismatch)
	}
	// An overlay's nominal size grows with the session's writes, up to the
	// disk's capacity plus ASIF's own metadata, so the fresh clone's empty
	// overlay is no bound for an archived one.
	detail, err := c.Get(ctx, vm)
	if err != nil {
		return header, "", false, err
	}
	capacity := t.rootfs.Load()
	if detail != nil {
		capacity = max(capacity, rootDisk([]tart.VM{*detail}))
	}
	if capacity <= 0 {
		return header, "", false, errors.New("restoring archive: the clone's disk capacity is unknown")
	}
	staging := filepath.Join(dir, ".archive")
	if err := os.RemoveAll(staging); err != nil {
		return header, "", false, err
	}
	if err := os.Mkdir(staging, 0o700); err != nil {
		return header, "", false, err
	}
	defer os.RemoveAll(staging)
	limits := map[string]int64{"config.json": 1 << 20, "nvram.bin": 64 << 20, "overlay.asif": capacity + 1<<30}
	for attempt := 1; ; attempt++ {
		err = archive.Download(ctx, http.DefaultClient, src.URL, src.Bytes, src.SHA256, func(body io.Reader) error {
			var extractErr error
			header, extractErr = archive.Extract(body, staging, limits)
			return extractErr
		})
		if err == nil {
			break
		}
		if attempt == 3 || ctx.Err() != nil || errors.Is(err, archive.ErrInvalid) {
			return header, "", false, fmt.Errorf("restoring archive: %w", err)
		}
		slog.Warn("macOS archive download failed, retrying", "vm", vm, "attempt", attempt, "error", err)
		if err := os.RemoveAll(staging); err != nil {
			return header, "", false, err
		}
		if err := os.Mkdir(staging, 0o700); err != nil {
			return header, "", false, err
		}
	}
	if header.Tag != tag || header.WorkspaceGB != workspaceGB || !header.DisksSynced {
		return header, "", false, fmt.Errorf("%w: it holds image %s with a %d GB workspace", ErrArchiveMismatch, header.Tag, header.WorkspaceGB)
	}
	for _, name := range archivedFiles {
		if err := os.Rename(filepath.Join(staging, name), filepath.Join(dir, name)); err != nil {
			return header, "", false, err
		}
	}
	return header, image, image == current, nil
}

// restoreImage is the image an archive made on archived restores on: the
// template's current image, or an earlier image of the same repository named
// by digest. A tag can move to other content, which the overlay would not
// match, and another repository is not an image this host was given.
func restoreImage(current, archived string) (string, error) {
	if archived == "" || archived == current {
		return current, nil
	}
	repo, digest, pinned := strings.Cut(archived, "@")
	if !pinned || !strings.HasPrefix(digest, "sha256:") || len(digest) != len("sha256:")+64 || repo != repository(current) {
		return "", fmt.Errorf("%w: it needs image %s, not a digest of %s", ErrArchiveMismatch, archived, repository(current))
	}
	return archived, nil
}

// repository is an image reference without its digest or tag.
func repository(image string) string {
	if repo, _, ok := strings.Cut(image, "@"); ok {
		return repo
	}
	if i := strings.LastIndex(image, ":"); i > strings.LastIndex(image, "/") {
		return image[:i]
	}
	return image
}

// remountWorkspace moves the workspace volume a cold boot mounted under
// /Volumes, or left unmounted, to the workspace. It bypasses Disk
// Arbitration, as deleteVolumeAt does: with `diskutil unmount` and `mount`
// a snapshot Mac's workspace phase took 1 to 9 s right after boot
// (2026-12), while `umount -f` and `mount -t apfs` take about 30 ms each and
// mount the volume the same way, writable and with owners enabled.
//
// The volume is found in the mount table, which Disk Arbitration's boot
// auto-mount fills seconds before the guest agent answers. `diskutil info`
// is only the fallback for a volume that is not mounted: it waits on
// storagekitd, which on a just-booted guest is busy with the login and took
// 1.2 s of a 3 s workspace phase (production, 2026-12-07).
const remountWorkspace = `set -eu
line=$(/sbin/mount | /usr/bin/grep -E '^/dev/disk[0-9s]+ on /(Users/runner/work|Volumes/TuistSandboxWorkspace) \(' | /usr/bin/head -n 1 || true)
case "$line" in
*" on /Users/runner/work ("*) exit 0 ;;
"")
	info=$(/usr/sbin/diskutil info -plist TuistSandboxWorkspace)
	dev=/dev/$(printf '%s' "$info" | /usr/bin/plutil -extract DeviceIdentifier raw -o - -)
	mounted=$(printf '%s' "$info" | /usr/bin/plutil -extract MountPoint raw -o - - 2>/dev/null || true)
	[ "$mounted" != /Users/runner/work ] || exit 0 ;;
*)
	dev=${line%% on *}
	mounted=/Volumes/TuistSandboxWorkspace ;;
esac
/usr/bin/sudo -n /bin/sh -ec '[ -z "$2" ] || /sbin/umount -f "$2"; /bin/mkdir -p /Users/runner/work; /sbin/mount -t apfs "$1" /Users/runner/work' sh "$dev" "$mounted"`
