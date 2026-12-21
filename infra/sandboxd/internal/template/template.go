// Package template discovers the golden templates the installer seeds
// under DATA_DIR/templates/<name>/<tag> and builds their per-shape
// snapshots on the node.
package template

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/safepath"
	"github.com/tuist/tuist/infra/sandboxd/internal/vm"
)

const (
	KernelFile = "vmlinux"
	// InitrdFile and ToolsFile, when a template has both, boot its guests
	// through the initramfs with the guest binaries on their own read-only
	// drive (Builder.ToolsDrive).
	InitrdFile = "initrd"
	ToolsFile  = "tools.ext4"
	// PmemMarker is infra/sandbox-image's toolsdrive.PmemMarker.
	PmemMarker    = "sbx-boot-pmem"
	RootfsFile    = "rootfs.ext4"
	BootRootfs    = "rootfs.boot.ext4"
	BootWorkspace = "workspace.empty.ext4"
	MemFile       = "memfile"
	SnapshotFile  = "snapshot"
	MetadataFile  = "metadata.json"
	ReadyFile     = "ready"
	// CurrentFile, beside a template's tag directories, names the tag the
	// installer last completed: the one a daemon without a pinned tag uses.
	CurrentFile = "current"
	shapesDir   = "shapes"
	buildSuffix = ".building"
)

// Shape is the vCPU and memory size a snapshot was taken with. A snapshot
// fixes both, so every shape has its own snapshot.
type Shape struct {
	VCPUs    int
	MemoryMB int
}

func (s Shape) String() string { return fmt.Sprintf("%dx%d", s.VCPUs, s.MemoryMB) }

func (s Shape) Validate() error {
	if s.VCPUs < 1 || s.VCPUs > 32 {
		return fmt.Errorf("vcpus %d out of range [1,32]", s.VCPUs)
	}
	if s.MemoryMB < 128 {
		return fmt.Errorf("memory_mb %d too small", s.MemoryMB)
	}
	return nil
}

var shapePattern = regexp.MustCompile(`^(\d+)x(\d+)$`)

// ParseShape parses "<vcpus>x<memory_mb>".
func ParseShape(s string) (Shape, error) {
	m := shapePattern.FindStringSubmatch(strings.TrimSpace(s))
	if m == nil {
		return Shape{}, fmt.Errorf("invalid shape %q (want <vcpus>x<memory_mb>)", s)
	}
	vcpus, _ := strconv.Atoi(m[1])
	mem, _ := strconv.Atoi(m[2])
	shape := Shape{VCPUs: vcpus, MemoryMB: mem}
	if err := shape.Validate(); err != nil {
		return Shape{}, fmt.Errorf("invalid shape %q: %w", s, err)
	}
	return shape, nil
}

// ParseShapes parses a comma-separated shape list (PREBUILD_SHAPES).
func ParseShapes(csv string) ([]Shape, error) {
	var shapes []Shape
	for _, part := range strings.Split(csv, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		shape, err := ParseShape(part)
		if err != nil {
			return nil, err
		}
		shapes = append(shapes, shape)
	}
	return shapes, nil
}

// Metadata describes a built shape snapshot.
// EmbeddedExecutorArg is the kernel command line argument that makes the guest
// agent run remote execution actions in its own process (sandbox-image's
// sysconfig.CmdlineEmbeddedExecutor).
const EmbeddedExecutorArg = "sbx.embedded_executor=1"

type Metadata struct {
	Name              string `json:"name"`
	Tag               string `json:"tag"`
	Kernel            string `json:"kernel"`
	VCPUs             int    `json:"vcpus"`
	MemoryMB          int    `json:"memory_mb"`
	WorkspaceGB       int    `json:"workspace_gb"`
	WorkspacePrepared bool   `json:"workspace_prepared,omitempty"`
	// CacheDrive: the snapshot has a CachePlaceholderBytes cache drive that
	// every jail restored from it must provide.
	CacheDrive bool `json:"cache_drive,omitempty"`
	// ToolsDrive: the snapshot booted with the template's initramfs and has
	// its tools drive, which every jail restored from it must provide.
	ToolsDrive bool `json:"tools_drive,omitempty"`
	// ToolsPmem: that tools drive is a virtio-pmem device rather than a
	// block drive (Builder.ToolsPmem).
	ToolsPmem bool `json:"tools_pmem,omitempty"`
	// EmbeddedExecutor: the snapshot booted with EmbeddedExecutorArg
	// (Builder.EmbeddedExecutor).
	EmbeddedExecutor bool `json:"embedded_executor,omitempty"`
	// Balloon: the snapshot has firecracker.ReportingBalloon.
	Balloon            bool      `json:"balloon,omitempty"`
	FirecrackerVersion string    `json:"firecracker_version"`
	BuiltAt            time.Time `json:"built_at"`
}

// Template is one seeded <name>/<tag> directory.
type Template struct {
	Name string
	Tag  string
	Dir  string
}

// RunnerOwner is the uid and gid of the guest user that runs sessions, which
// the template image records in its metadata.json (runner_uid, runner_gid).
// Templates built before it was recorded report false.
func (t Template) RunnerOwner() (uid, gid int, ok bool) {
	data, err := os.ReadFile(filepath.Join(t.Dir, MetadataFile))
	if err != nil {
		return 0, 0, false
	}
	var owner struct {
		UID int `json:"runner_uid"`
		GID int `json:"runner_gid"`
	}
	if json.Unmarshal(data, &owner) != nil || owner.UID <= 0 || owner.GID <= 0 {
		return 0, 0, false
	}
	return owner.UID, owner.GID, true
}

// RootfsSource names what the template's rootfs is built from apart from
// the binaries its tools drive binds over it (metadata.json's rootfs_source,
// .github/scripts/sandbox-rootfs-source.sh). Templates built without it
// report "".
func (t Template) RootfsSource() string {
	data, err := os.ReadFile(filepath.Join(t.Dir, MetadataFile))
	if err != nil {
		return ""
	}
	var meta struct {
		RootfsSource string `json:"rootfs_source"`
	}
	if json.Unmarshal(data, &meta) != nil {
		return ""
	}
	return meta.RootfsSource
}

func (t Template) Kernel() string { return filepath.Join(t.Dir, KernelFile) }
func (t Template) Rootfs() string { return filepath.Join(t.Dir, RootfsFile) }
func (t Template) Initrd() string { return filepath.Join(t.Dir, InitrdFile) }
func (t Template) Tools() string  { return filepath.Join(t.Dir, ToolsFile) }

// HasTools reports whether the template carries an initramfs and a tools
// drive. Templates built before them boot their rootfs's own binaries.
func (t Template) HasTools() bool {
	return vm.Exists(t.Initrd()) && vm.Exists(t.Tools())
}

// InitrdTakesPmem reports whether the initramfs at path is a newc archive
// holding PmemMarker, the file whose sbx-boot also finds the tools drive on a
// virtio-pmem device and mounts it with DAX. An older sbx-boot scans virtio
// disks only, so its jails keep the tools drive a block drive.
func InitrdTakesPmem(path string) bool {
	data, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	for off := 0; off+110 <= len(data); {
		h := data[off : off+110]
		if string(h[:6]) != "070701" {
			return false
		}
		field := func(i int) int {
			v, err := strconv.ParseUint(string(h[6+8*i:14+8*i]), 16, 32)
			if err != nil {
				return -1
			}
			return int(v)
		}
		size, nameLen := field(6), field(11)
		if size < 0 || nameLen < 1 || off+110+nameLen > len(data) {
			return false
		}
		name := string(data[off+110 : off+110+nameLen-1])
		if name == "TRAILER!!!" {
			return false
		}
		if name == PmemMarker {
			return true
		}
		off = (off + 110 + nameLen + 3) &^ 3
		off = (off + size + 3) &^ 3
	}
	return false
}

func (t Template) ShapeDir(shape Shape) string {
	dir, err := safepath.Under(t.Dir, shapesDir, shape.String())
	if err != nil {
		dir, _ = safepath.Under(t.Dir, shapesDir, "invalid")
	}
	return dir
}

func (t Template) ShapeReady(shape Shape) bool {
	return vm.Exists(filepath.Join(t.ShapeDir(shape), ReadyFile))
}

// ReadyShapes lists the shapes with a complete snapshot, sorted.
func (t Template) ReadyShapes() []Shape {
	entries, err := os.ReadDir(filepath.Join(t.Dir, shapesDir))
	if err != nil {
		return nil
	}
	var shapes []Shape
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		shape, err := ParseShape(e.Name())
		if err != nil {
			continue
		}
		if t.ShapeReady(shape) {
			shapes = append(shapes, shape)
		}
	}
	sort.Slice(shapes, func(i, j int) bool {
		if shapes[i].VCPUs != shapes[j].VCPUs {
			return shapes[i].VCPUs < shapes[j].VCPUs
		}
		return shapes[i].MemoryMB < shapes[j].MemoryMB
	})
	return shapes
}

// Artifacts are the files a sandbox is created from.
// CachePlaceholderBytes is the size of the empty cache drive in a shape
// snapshot built with Builder.CacheDrive.
const CachePlaceholderBytes = 1 << 20

type Artifacts struct {
	Dir       string
	Rootfs    string
	Workspace string
	Memfile   string
	Snapshot  string
	Meta      Metadata
}

var ErrShapeNotReady = errors.New("template shape snapshot not built")

func (t Template) Artifacts(shape Shape) (Artifacts, error) {
	dir := t.ShapeDir(shape)
	if !t.ShapeReady(shape) {
		return Artifacts{}, fmt.Errorf("%w: %s/%s %s", ErrShapeNotReady, t.Name, t.Tag, shape)
	}
	var meta Metadata
	data, err := os.ReadFile(filepath.Join(dir, MetadataFile))
	if err != nil {
		return Artifacts{}, err
	}
	if err := json.Unmarshal(data, &meta); err != nil {
		return Artifacts{}, fmt.Errorf("decoding %s: %w", filepath.Join(dir, MetadataFile), err)
	}
	return Artifacts{
		Dir:       dir,
		Rootfs:    filepath.Join(dir, BootRootfs),
		Workspace: filepath.Join(dir, BootWorkspace),
		Memfile:   filepath.Join(dir, MemFile),
		Snapshot:  filepath.Join(dir, SnapshotFile),
		Meta:      meta,
	}, nil
}

// shapeMetadata is a shape snapshot's metadata, zero when it is unreadable.
func shapeMetadata(dir string) Metadata {
	var meta Metadata
	data, err := os.ReadFile(filepath.Join(dir, MetadataFile))
	if err != nil || json.Unmarshal(data, &meta) != nil {
		return Metadata{}
	}
	return meta
}

// ownedByDaemon reports whether every entry of a shape directory belongs
// to the daemon's uid. One a jail uid owns may already have been rewritten
// by a sandbox in that slot, so the shape is rebuilt rather than chowned.
func ownedByDaemon(dir string) bool {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return false
	}
	for _, e := range entries {
		info, err := e.Info()
		if err != nil {
			return false
		}
		st, ok := info.Sys().(*syscall.Stat_t)
		if !ok || int(st.Uid) != os.Geteuid() {
			return false
		}
	}
	return true
}

// seedKernel reads the kernel name from the template-level metadata.json
// the image ships, if any.
func (t Template) seedKernel() string {
	data, err := os.ReadFile(filepath.Join(t.Dir, MetadataFile))
	if err != nil {
		return KernelFile
	}
	var meta struct {
		Kernel string `json:"kernel"`
	}
	if json.Unmarshal(data, &meta) != nil || meta.Kernel == "" {
		return KernelFile
	}
	return meta.Kernel
}

// Store is DATA_DIR/templates.
type Store struct {
	Dir string
}

func (s *Store) List() ([]Template, error) {
	names, err := os.ReadDir(s.Dir)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, nil
		}
		return nil, err
	}
	var templates []Template
	for _, name := range names {
		if !name.IsDir() {
			continue
		}
		tags, err := os.ReadDir(filepath.Join(s.Dir, name.Name()))
		if err != nil {
			continue
		}
		for _, tag := range tags {
			if !tag.IsDir() {
				continue
			}
			t := Template{Name: name.Name(), Tag: tag.Name(), Dir: filepath.Join(s.Dir, name.Name(), tag.Name())}
			if vm.Exists(t.Kernel()) && vm.Exists(t.Rootfs()) {
				templates = append(templates, t)
			}
		}
	}
	sort.Slice(templates, func(i, j int) bool {
		if templates[i].Name != templates[j].Name {
			return templates[i].Name < templates[j].Name
		}
		return templates[i].Tag < templates[j].Tag
	})
	return templates, nil
}

func (s *Store) Get(name, tag string) (Template, error) {
	name, err := safepath.Segment(name)
	if err != nil {
		return Template{}, fmt.Errorf("template name: %w", err)
	}
	tag, err = safepath.Segment(tag)
	if err != nil {
		return Template{}, fmt.Errorf("template tag: %w", err)
	}
	dir, err := safepath.Under(s.Dir, name, tag)
	if err != nil {
		return Template{}, err
	}
	t := Template{Name: name, Tag: tag, Dir: dir}
	if !vm.Exists(t.Kernel()) || !vm.Exists(t.Rootfs()) {
		return Template{}, fmt.Errorf("template %s/%s not found under %s", name, tag, s.Dir)
	}
	return t, nil
}

// Resolve finds a template by name and optional tag. An empty tag is the
// one the installer completed last (the template's current file), or the
// template's only tag on a node no installer has run on.
func (s *Store) Resolve(name, tag string) (Template, error) {
	if _, err := safepath.Segment(name); err != nil {
		return Template{}, fmt.Errorf("template name: %w", err)
	}
	if tag == "" {
		current, err := s.CurrentTag(name)
		if err != nil {
			return Template{}, err
		}
		tag = current
	}
	if tag != "" {
		return s.Get(name, tag)
	}
	all, err := s.List()
	if err != nil {
		return Template{}, err
	}
	var matches []Template
	for _, t := range all {
		if t.Name == name {
			matches = append(matches, t)
		}
	}
	switch len(matches) {
	case 0:
		return Template{}, fmt.Errorf("template %q not found under %s", name, s.Dir)
	case 1:
		return matches[0], nil
	default:
		var tags []string
		for _, t := range matches {
			tags = append(tags, t.Tag)
		}
		return Template{}, fmt.Errorf("template %q has several tags (%s); set TEMPLATE_TAG or pass template_tag", name, strings.Join(tags, ", "))
	}
}

// CurrentTag returns the tag template `name`'s current file names, or ""
// when the installer has not written one. The tag must be installed: the
// installer writes the file only once the tag's files are in place.
func (s *Store) CurrentTag(name string) (string, error) {
	name, err := safepath.Segment(name)
	if err != nil {
		return "", fmt.Errorf("template name: %w", err)
	}
	data, err := os.ReadFile(filepath.Join(s.Dir, name, CurrentFile))
	if errors.Is(err, os.ErrNotExist) {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	tag, err := safepath.Segment(strings.TrimSpace(string(data)))
	if err != nil {
		return "", fmt.Errorf("template %s current tag: %w", name, err)
	}
	return tag, nil
}

// ClearCurrent removes template name's current file when it still names tag,
// after that tag was removed.
func (s *Store) ClearCurrent(name, tag string) error {
	current, err := s.CurrentTag(name)
	if err != nil || current != tag {
		return err
	}
	err = os.Remove(filepath.Join(s.Dir, name, CurrentFile))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

// RemoveStaleTags deletes every tag directory of template `name` other than
// `current` and the tags `inUse` reports, and returns the tags it removed.
// The init container seeds a new tag directory on every template upgrade and
// nothing else deletes the old ones, so without this they fill the node's data
// disk until the kubelet evicts the Pods sharing it. Sandboxes hard-link or
// reflink what they use from a template, so removing a tag never takes files
// from a sandbox that was created from it.
func (s *Store) RemoveStaleTags(name, current string, inUse func(tag string) bool) ([]string, error) {
	name, err := safepath.Segment(name)
	if err != nil {
		return nil, fmt.Errorf("template name: %w", err)
	}
	entries, err := os.ReadDir(filepath.Join(s.Dir, name))
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, nil
		}
		return nil, err
	}
	var removed []string
	for _, e := range entries {
		if !e.IsDir() || e.Name() == current || inUse(e.Name()) {
			continue
		}
		dir, err := safepath.Under(s.Dir, name, e.Name())
		if err != nil {
			continue
		}
		if err := os.RemoveAll(dir); err != nil {
			return removed, err
		}
		removed = append(removed, e.Name())
	}
	return removed, nil
}

// PreviousTag returns the tag of template `name`, other than `current`, that
// the node ran most recently, or "" when there is none. The template init
// container rewrites a tag's metadata.json every time a Pod starts with it,
// so the newest one names the tag this node ran before `current`.
func (s *Store) PreviousTag(name, current string) (string, error) {
	name, err := safepath.Segment(name)
	if err != nil {
		return "", fmt.Errorf("template name: %w", err)
	}
	entries, err := os.ReadDir(filepath.Join(s.Dir, name))
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return "", nil
		}
		return "", err
	}
	var previous string
	var newest time.Time
	for _, e := range entries {
		if !e.IsDir() || e.Name() == current {
			continue
		}
		info, err := os.Lstat(filepath.Join(s.Dir, name, e.Name(), MetadataFile))
		if err != nil || !info.Mode().IsRegular() {
			continue
		}
		if previous == "" || info.ModTime().After(newest) {
			previous, newest = e.Name(), info.ModTime()
		}
	}
	return previous, nil
}

// CleanPartialBuilds removes shape directories an interrupted build left
// behind, shapes snapshotted by a different Firecracker version, which
// that version cannot load, shapes built with a workspace of another size
// than workspaceGB, which creates of that size could not clone, shapes
// whose cache placeholder drive does not match cacheDrive, shapes whose
// tools drive does not match what toolsDrive and toolsPmem give the
// template, whose embedded executor boot argument is not embeddedExecutor, and shapes
// holding a file the daemon does not own; the next create rebuilds them.
// Sandboxes linked to a removed memfile keep their own hard link.
func (s *Store) CleanPartialBuilds(firecrackerVersion string, workspaceGB int, cacheDrive, balloon, toolsDrive, toolsPmem, embeddedExecutor bool) error {
	templates, err := s.List()
	if err != nil {
		return err
	}
	for _, t := range templates {
		entries, err := os.ReadDir(filepath.Join(t.Dir, shapesDir))
		if err != nil {
			continue
		}
		for _, e := range entries {
			if !e.IsDir() {
				continue
			}
			dir := filepath.Join(t.Dir, shapesDir, e.Name())
			meta := shapeMetadata(dir)
			if strings.HasSuffix(e.Name(), buildSuffix) || !vm.Exists(filepath.Join(dir, ReadyFile)) ||
				meta.FirecrackerVersion != firecrackerVersion || meta.WorkspaceGB != workspaceGB || meta.CacheDrive != cacheDrive || meta.Balloon != balloon || meta.EmbeddedExecutor != embeddedExecutor ||
				meta.ToolsDrive != (toolsDrive && t.HasTools()) ||
				meta.ToolsPmem != (toolsDrive && toolsPmem && t.HasTools() && InitrdTakesPmem(t.Initrd())) || !ownedByDaemon(dir) {
				if err := os.RemoveAll(dir); err != nil {
					return err
				}
			}
		}
	}
	return nil
}
