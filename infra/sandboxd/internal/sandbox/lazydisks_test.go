package sandbox

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"github.com/tuist/tuist/infra/sandboxd/internal/firecracker"
	"github.com/tuist/tuist/infra/sandboxd/internal/lazydisk"
)

type chunks struct{ n int }

func (c chunks) Size() int64      { return int64(c.n) << 20 }
func (c chunks) ChunkSize() int64 { return 1 << 20 }
func (c chunks) Chunk(context.Context, int) ([]byte, error) {
	return bytes.Repeat([]byte{1}, 1<<20), nil
}

func TestARestoreLeavesTheRootfsChunksItFaultedOnThenThoseItsArchiveNamed(t *testing.T) {
	f, err := os.Create(filepath.Join(t.TempDir(), "rootfs"))
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	im, err := lazydisk.New(f, chunks{200})
	if err != nil {
		t.Fatal(err)
	}
	defer im.Close()
	ld := &lazyDisks{disks: []*lazyDisk{{name: firecracker.RootfsPath, image: im}}}
	// The archive named 5 and 9; the prefetch fetches them first.
	ld.rootfsListed = []int{5, 9}
	im.Prefetch(ld.rootfsListed, 1)
	buf := make([]byte, 10)
	for _, i := range []int{12, 5, 3} {
		if _, err := im.ReadAt(buf, int64(i)<<20); err != nil {
			t.Fatal(err)
		}
	}
	// Faults first in order, then the listed chunks the prefetch served,
	// so the next archive still names 5 and 9.
	if got := fmt.Sprint(ld.rootfsWorkingSet()); got != "[12 3 5 9]" {
		t.Fatalf("rootfs working set %s, expected [12 3 5 9]", got)
	}
	for i := range 200 {
		if _, err := im.ReadAt(buf, int64(i)<<20); err != nil {
			t.Fatal(err)
		}
	}
	if got := len(ld.rootfsWorkingSet()); got != maxRootfsWorkingSet {
		t.Fatalf("rootfs working set of %d chunks, expected the cap %d", got, maxRootfsWorkingSet)
	}
}
