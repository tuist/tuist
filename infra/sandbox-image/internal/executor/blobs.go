package executor

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"syscall"

	re "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
	worker "github.com/tuist/tuist/infra/sandbox-image/internal/reapi"
	"golang.org/x/sys/unix"
)

// A macOS execution VM serves one project for up to an hour, and its actions
// read many of the same inputs: the sources and the modules earlier actions
// wrote. The VM keeps a verified copy of each file an action downloaded or
// wrote in a root-only blob store (darwinBlobs), named <hash>-<size> as the
// worker's linkInputs expects, so later actions link it instead of reading
// the cache again. Copies are made after the action's processes are gone,
// and each is hashed before it gets its name, so an action can only ever add
// a blob whose content matches its digest. Linked inputs are root's, so an
// action cannot change a blob another action reads.

// keptFile is one file an action downloaded or wrote, by its path below the
// action's input root.
type keptFile struct {
	path       string
	digest     *re.Digest
	executable bool
}

// keptFiles collects the worker's Keep calls, which come from parallel
// downloads.
type keptFiles struct {
	mu    sync.Mutex
	files []keptFile
}

func (k *keptFiles) add(p string, d *re.Digest, executable bool) {
	k.mu.Lock()
	defer k.mu.Unlock()
	k.files = append(k.files, keptFile{path: p, digest: d, executable: executable})
}

func (k *keptFiles) take() []keptFile {
	k.mu.Lock()
	defer k.mu.Unlock()
	files := k.files
	k.files = nil
	return files
}

const (
	// maxKeptBlob leaves the rare huge input to the cache.
	maxKeptBlob = 1 << 30
	// blobStoreFloor is the free space the store leaves the VM's disk, which
	// the actions' own directories need.
	blobStoreFloor = 16 << 30
)

// keepBlobsIn copies the files below rootDir into store, at most until the
// disk would have less than floor free, and returns how many it added.
// Failures only cost a later download.
func keepBlobsIn(store, rootDir string, files []keptFile, floor uint64) int {
	if len(files) == 0 {
		return 0
	}
	root, err := os.OpenRoot(rootDir)
	if err != nil {
		return 0
	}
	defer root.Close()
	added := 0
	seen := map[string]bool{}
	for _, f := range files {
		d := f.digest
		if !worker.ValidDigest(d) || d.SizeBytes <= 0 || d.SizeBytes > maxKeptBlob {
			continue
		}
		name := d.Hash + "-" + strconv.FormatInt(d.SizeBytes, 10)
		if seen[name] {
			continue
		}
		seen[name] = true
		if _, err := os.Lstat(filepath.Join(store, name)); err == nil {
			continue
		}
		if freeBytes(store) < floor+uint64(d.SizeBytes) {
			break
		}
		if keepBlob(store, root, f, name) == nil {
			added++
		}
	}
	return added
}

var errBlobMismatch = errors.New("kept file does not match its digest")

func keepBlob(store string, root *os.Root, f keptFile, name string) error {
	// No symlink, and no blocking on a FIFO the action left at the path.
	in, err := root.OpenFile(f.path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return err
	}
	defer in.Close()
	info, err := in.Stat()
	if err != nil {
		return err
	}
	size := f.digest.SizeBytes
	if !info.Mode().IsRegular() || info.Size() != size {
		return errBlobMismatch
	}
	tmp, err := os.CreateTemp(store, ".keep-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(tmp, h), io.LimitReader(in, size+1))
	if err == nil && (n != size || hex.EncodeToString(h.Sum(nil)) != f.digest.Hash) {
		err = errBlobMismatch
	}
	mode := os.FileMode(0o644)
	if f.executable {
		mode = 0o755
	}
	if err == nil {
		err = tmp.Chmod(mode)
	}
	if closeErr := tmp.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	if err = os.Link(tmp.Name(), filepath.Join(store, name)); errors.Is(err, os.ErrExist) {
		return nil
	}
	return err
}

func freeBytes(dir string) uint64 {
	var st unix.Statfs_t
	if unix.Statfs(dir, &st) != nil {
		return 0
	}
	return uint64(st.Bavail) * uint64(st.Bsize)
}

func isDir(path string) bool {
	info, err := os.Lstat(path)
	return err == nil && info.IsDir()
}
