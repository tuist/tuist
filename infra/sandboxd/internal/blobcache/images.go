package blobcache

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

// An inputs image is an ext4 workspace image holding a scope's most requested
// blobs under InputsDir, named <hash>-<size>. sandboxd swaps a reflink clone
// of it in as an execution VM's workspace, and the guest executor hard-links
// those inputs into the action root instead of reading them over vsock. The
// blobs come only from the scope's own verified cache entries, so an image
// holds nothing its scope's credential could not read.
const (
	// InputsDir is the image's directory of blobs, relative to the
	// workspace. It is root's alone (0700), so an action reaches a blob
	// only through the hard link the executor makes for its own input.
	InputsDir = ".sbx-inputs"
	// hotRequests is how many requests make a blob worth an image.
	hotRequests = 2
	// maxImageBlobBytes bounds the blob bytes in one image.
	maxImageBlobBytes = 4 << 30
	// maxImages bounds how many scopes keep an image.
	maxImages = 4
	// rebuildInterval is the least time between a scope's rebuilds.
	rebuildInterval = time.Minute
	// rebuildDuty spaces a scope's rebuilds at least this many times its
	// last build's duration apart. mkfs rewrites every byte of the image,
	// about 28 s for a 2.6 GB image on a staging node (2026-12-14), on the
	// node that runs the actions; this keeps that under a tenth of its time.
	rebuildDuty = 10
	// earlyRebuildBytes of hot blobs the host serves that the scope's image
	// lacks start one rebuild after rebuildInterval instead of rebuildDuty.
	// The first image is chosen from the first actions' reads, and a later
	// action reading a toolchain over vsock waited out the whole duty
	// interval: Kura's 47 toolchain blobs, 582 MB, took 0.6-1.1 s per
	// action for 8 minutes after every worker replacement (2026-12-15).
	earlyRebuildBytes = 256 << 20
	// touchInterval spaces the moves of a blob's file time to its reads.
	touchInterval = 5 * time.Minute
	buildTimeout  = 5 * time.Minute
)

type image struct {
	path      string
	bytes     int64 // workspace size it was built for
	allocated int64 // bytes it takes on disk, counted in the budget
	blobs     []string
	dirs      []string // hot entries listed as directories when it was built
	trees     int      // materialized input trees; see writeTrees
	minHits   int      // the fewest requests among its blobs when it was chosen
	usedAt    time.Time
}

type imageState struct {
	current  *image
	building bool
	builtAt  time.Time
	took     time.Duration // the last build's duration
	// missed counts the bytes of hot blobs the host served that the
	// current image lacks; see noteRead.
	missed int64
	// early marks a build started before rebuildDuty allowed it, so the
	// next one waits the whole interval: early builds at most double the
	// share of the node's time mkfs takes.
	early bool
}

// Image returns the scope's inputs image for a workspace of the given size,
// if one is built, and starts a rebuild in the background when the scope's
// hot blobs changed since the last one. It builds none while the cache still
// restores what a previous daemon left (see restore), which would leave the
// first image without most of those blobs for rebuildInterval. Once the host
// served earlyRebuild bytes of hot blobs the image lacks, one rebuild may
// start after rebuildInterval.
func (c *Cache) Image(s Scope, workspaceBytes int64) (string, bool) {
	select {
	case <-c.restored:
	default:
		return "", false
	}
	ns := s.Key()
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.images == nil {
		c.images = map[string]*imageState{}
	}
	st := c.images[ns]
	if st == nil {
		st = &imageState{}
		c.images[ns] = st
	}
	regular := max(rebuildInterval, rebuildDuty*st.took)
	wait := regular
	if !st.early && st.missed >= c.earlyRebuild {
		wait = rebuildInterval
	}
	if !st.building && time.Since(st.builtAt) >= wait {
		st.missed = 0
		hot := c.hot(ns)
		// A directory flag changes nothing in the blob list: a restart
		// forgets the flags, and guests list the same blobs as directories
		// again (2026-12-14).
		if len(hot) > 0 && (st.current == nil || st.current.bytes != workspaceBytes || !slices.Equal(names(hot), st.current.blobs) || !slices.Equal(dirNames(hot), st.current.dirs)) {
			st.building = true
			st.early = time.Since(st.builtAt) < regular
			st.builtAt = time.Now()
			go c.buildImage(ns, workspaceBytes, hot, minHits(hot))
		}
	}
	if st.current == nil || st.current.bytes != workspaceBytes {
		return "", false
	}
	st.current.usedAt = time.Now()
	return st.current.path, true
}

// hot lists the scope's ready blobs requested at least hotRequests times,
// most requested first, within maxImageBlobBytes, in name order. c.mu is held.
func (c *Cache) hot(ns string) []*entry {
	var hot []*entry
	for key, e := range c.entries {
		if strings.HasPrefix(key, ns+"/") && e.elem != nil && e.hits >= hotRequests {
			hot = append(hot, e)
		}
	}
	slices.SortFunc(hot, func(a, b *entry) int { return b.hits - a.hits })
	var total int64
	kept := hot[:0]
	for _, e := range hot {
		if total+e.size > maxImageBlobBytes {
			continue
		}
		total += e.size
		kept = append(kept, e)
	}
	slices.SortFunc(kept, func(a, b *entry) int { return strings.Compare(a.key, b.key) })
	return kept
}

// noteRead records a host read of a ready blob: toward the scope's early
// rebuild when the blob is as hot as the current image's coldest but missing
// from it, and in its file's time, which restore ranks by. It reports whether
// the caller should move the file's time to now. c.mu is held.
func (c *Cache) noteRead(ns string, e *entry) bool {
	if st := c.images[ns]; st != nil && st.current != nil && e.hits >= max(hotRequests, st.current.minHits) {
		if _, in := slices.BinarySearch(st.current.blobs, e.key); !in {
			st.missed += e.size
		}
	}
	if time.Since(e.touched) < touchInterval {
		return false
	}
	e.touched = time.Now()
	return true
}

// dirNames lists the keys of the entries listed as directories, in order.
func dirNames(entries []*entry) []string {
	var out []string
	for _, e := range entries {
		if e.dir {
			out = append(out, e.key)
		}
	}
	return out
}

func names(entries []*entry) []string {
	out := make([]string, len(entries))
	for i, e := range entries {
		out[i] = e.key
	}
	return out
}

// minHits returns the fewest requests among the entries. c.mu is held.
func minHits(entries []*entry) int {
	n := 0
	for i, e := range entries {
		if i == 0 || e.hits < n {
			n = e.hits
		}
	}
	return n
}

func (c *Cache) buildImage(ns string, workspaceBytes int64, hot []*entry, coldest int) {
	start := time.Now()
	img, err := c.writeImage(ns, workspaceBytes, hot)
	c.mu.Lock()
	defer c.mu.Unlock()
	st := c.images[ns]
	st.building = false
	st.took = time.Since(start)
	if err == nil {
		img.minHits = coldest
		err = c.installImage(st, img)
	}
	if err == nil {
		// Reads during the build counted against the image it replaces.
		st.missed = 0
	}
	if err != nil {
		if img != nil {
			os.Remove(img.path)
		}
		c.log.Warn("building inputs image", "scope", ns, "error", err)
		return
	}
	c.log.Info("built inputs image", "scope", ns, "blobs", len(img.blobs), "trees", img.trees, "allocated_bytes", img.allocated, "duration", time.Since(start))
}

// writeImage hard-links the blobs into a staging tree beside the cache files
// and formats a sparse image around it. A blob evicted meanwhile is left out.
func (c *Cache) writeImage(ns string, workspaceBytes int64, hot []*entry) (*image, error) {
	c.mu.Lock()
	c.tmp++
	staging := filepath.Join(c.dir, ".image-"+strconv.Itoa(c.tmp))
	c.mu.Unlock()
	defer os.RemoveAll(staging)
	inputs := filepath.Join(staging, InputsDir)
	if err := os.MkdirAll(inputs, 0o700); err != nil {
		return nil, err
	}
	if err := os.Chmod(staging, 0o755); err != nil {
		return nil, err
	}
	var linked []string
	var linkedBytes int64
	for _, e := range hot {
		dst := filepath.Join(inputs, filepath.Base(e.path))
		if err := os.Link(e.path, dst); err != nil {
			continue
		}
		// Read-only for the action; the guest sets the executable bit.
		if err := os.Chmod(dst, 0o444); err != nil {
			return nil, err
		}
		linked = append(linked, e.key)
		linkedBytes += e.size
	}
	if len(linked) == 0 {
		return nil, fmt.Errorf("every hot blob was evicted")
	}
	trees, err := c.writeTrees(ns, staging, hot, linked, linkedBytes)
	if err != nil {
		return nil, err
	}
	path := filepath.Join(c.dir, ns+".inputs-"+strconv.FormatInt(time.Now().UnixNano(), 10)+".ext4")
	c.mu.Lock()
	dirs := dirNames(hot)
	c.mu.Unlock()
	img := &image{path: path, bytes: workspaceBytes, blobs: linked, dirs: dirs, trees: trees}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return nil, err
	}
	err = f.Truncate(workspaceBytes)
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return img, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), buildTimeout)
	defer cancel()
	mkfs := c.Mkfs
	if mkfs == nil {
		mkfs = runMkfs
	}
	if err := mkfs(ctx, path, staging); err != nil {
		return img, err
	}
	var st syscall.Stat_t
	if err := syscall.Stat(path, &st); err != nil {
		return img, err
	}
	img.allocated = st.Blocks * 512
	return img, nil
}

// installImage makes img the scope's image, counting it in the budget, and
// removes the image it replaces and, past maxImages, the least recently used
// other scope's. Clones in jails keep their data. c.mu is held.
func (c *Cache) installImage(st *imageState, img *image) error {
	if c.used+img.allocated > c.budget {
		return ErrFull
	}
	c.dropImage(st)
	st.current = img
	img.usedAt = time.Now()
	c.used += img.allocated
	for c.imageCount() > maxImages {
		c.dropImage(c.oldestImage(st))
	}
	c.gauge()
	return nil
}

// oldestImage returns the scope whose image was used least recently, other
// than except, or nil without one. c.mu is held.
func (c *Cache) oldestImage(except *imageState) *imageState {
	var oldest *imageState
	for _, st := range c.images {
		if st.current != nil && st != except && (oldest == nil || st.current.usedAt.Before(oldest.current.usedAt)) {
			oldest = st
		}
	}
	return oldest
}

func (c *Cache) imageCount() int {
	n := 0
	for _, st := range c.images {
		if st.current != nil {
			n++
		}
	}
	return n
}

// dropImage removes the scope's current image. c.mu is held.
func (c *Cache) dropImage(st *imageState) {
	if st == nil || st.current == nil {
		return
	}
	c.used -= st.current.allocated
	os.Remove(st.current.path)
	st.current = nil
}

// runMkfs formats the image at the lowest CPU priority, so a rebuild yields to
// the actions running on the node.
func runMkfs(ctx context.Context, image, root string) error {
	cmd := exec.CommandContext(ctx, "mkfs.ext4", "-q", "-F", "-L", "workspace",
		"-E", "lazy_itable_init=0,lazy_journal_init=0,nodiscard", "-d", root, image)
	var out bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &out
	err := cmd.Start()
	if err == nil {
		_ = unix.Setpriority(unix.PRIO_PROCESS, cmd.Process.Pid, 19)
		err = cmd.Wait()
	}
	if err != nil {
		return fmt.Errorf("mkfs.ext4: %w: %s", err, strings.TrimSpace(out.String()))
	}
	return nil
}
