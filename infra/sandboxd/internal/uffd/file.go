//go:build linux

package uffd

import (
	"context"
	"errors"
	"os"
	"slices"
	"syscall"

	"golang.org/x/sys/unix"
)

// File is a Source reading a memory image on the node, such as the jail's
// memory file a pause wrote.
type File struct {
	f         *os.File
	size      int64
	chunkSize int64
}

// OpenFile opens the memory image at path, read in chunks of chunkSize
// (a multiple of the page size).
func OpenFile(path string, chunkSize int64) (*File, error) {
	if chunkSize <= 0 || chunkSize%pageSize != 0 {
		return nil, errors.New("the chunk size must be a multiple of the page size")
	}
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return nil, err
	}
	info, err := f.Stat()
	if err != nil {
		f.Close()
		return nil, err
	}
	return &File{f: f, size: info.Size(), chunkSize: chunkSize}, nil
}

func (f *File) Size() int64      { return f.size }
func (f *File) ChunkSize() int64 { return f.chunkSize }
func (f *File) Close() error     { return f.f.Close() }

// readaheadMax bounds one read ahead request: the kernel reads at most the
// device's read ahead size (128 KiB by default) of each, and drops the rest.
const readaheadMax = 128 << 10

// Readahead asks the kernel to read chunks into the page cache
// with runs of adjacent chunks merged into requests of up to readaheadMax,
// so the disk sees a few large reads instead of one small read per fault.
func (f *File) Readahead(chunks []int) {
	// The working set is in touch order; the disk wants offset order.
	chunks = slices.Sorted(slices.Values(chunks))
	for n := 0; n < len(chunks); {
		end := n + 1
		for end < len(chunks) && chunks[end] == chunks[end-1]+1 {
			end++
		}
		runEnd := min(int64(chunks[end-1]+1)*f.chunkSize, f.size)
		for start := int64(chunks[n]) * f.chunkSize; start < runEnd; start += readaheadMax {
			_ = unix.Fadvise(int(f.f.Fd()), start, min(readaheadMax, runEnd-start), unix.FADV_WILLNEED)
		}
		n = end
	}
}

// Chunk answers nil for a chunk that is a hole in the file (a pause punches
// the guest's zero blocks), without reading it. A chunk it reads is dropped
// from the page cache: the guest holds its own copy from here on, and the
// cache would be charged to the daemon's container.
func (f *File) Chunk(ctx context.Context, i int) ([]byte, error) {
	start := int64(i) * f.chunkSize
	end := min(start+f.chunkSize, f.size)
	data, err := unix.Seek(int(f.f.Fd()), start, unix.SEEK_DATA)
	if errors.Is(err, unix.ENXIO) || (err == nil && data >= end) {
		return nil, nil
	}
	buf := make([]byte, end-start)
	if _, err := f.f.ReadAt(buf, start); err != nil {
		return nil, err
	}
	_ = unix.Fadvise(int(f.f.Fd()), start, end-start, unix.FADV_DONTNEED)
	return buf, nil
}
