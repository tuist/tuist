//go:build linux

package uffd

import (
	"context"
	"errors"
	"os"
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
