package fakevm

import (
	"bytes"
	"os"
)

// WriteGuestPage simulates guest writes to one modeled 4 KiB page. The
// snapshot dirty log tracks pages, not individual bytes.
func (i *Instance) WriteGuestPage(page int, value byte) {
	i.mu.Lock()
	defer i.mu.Unlock()
	copy(i.model[page*4096:(page+1)*4096], bytes.Repeat([]byte{value}, 4096))
	i.dirty[page] = true
}

// GuestBytes returns a copy of the modeled guest's current memory.
func (i *Instance) GuestBytes() []byte {
	i.mu.Lock()
	defer i.mu.Unlock()
	return bytes.Clone(i.model)
}

func (i *Instance) snapshotMemory(path string, diff bool) error {
	i.mu.Lock()
	defer i.mu.Unlock()
	flags := os.O_CREATE | os.O_WRONLY
	if !diff {
		flags |= os.O_TRUNC
	}
	f, err := os.OpenFile(path, flags, 0o644)
	if err != nil {
		return err
	}
	defer f.Close()
	for page := 0; page < len(i.model)/4096; page++ {
		if diff && !i.dirty[page] {
			continue
		}
		if _, err := f.WriteAt(i.model[page*4096:(page+1)*4096], int64(page*4096)); err != nil {
			return err
		}
	}
	// Firecracker clears KVM's dirty log even if the daemon never installs
	// this image. The next Diff contains only writes made after this point.
	clear(i.dirty)
	return nil
}
