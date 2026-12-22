// Package uffd serves a restored Firecracker guest's memory through
// userfaultfd, so the VM resumes before its memory image has arrived.
//
// Firecracker, given a Uffd memory backend, maps the guest's memory
// anonymously, registers it with a userfaultfd and hands that descriptor
// with the region layout to the socket Listen opened. From then on every
// first touch of a guest page, by the guest or by KVM on its behalf, stops
// the touching thread until this package installs the page.
//
// Pages are installed a chunk at a time (the Source's unit, 2 MiB for an
// archive): a fault fetches the chunk it falls in ahead of everything else,
// and a background fill fetches the rest in order, so the image is complete
// on the node after a bounded time and no longer depends on the store.
package uffd

import (
	"context"
	"errors"
	"time"
)

// ErrProcessGone means the process whose memory this served has exited.
var ErrProcessGone = errors.New("the guest's process is gone")

// Region is one guest memory region as Firecracker describes it: Size bytes
// mapped at Base in Firecracker, backed by the image at Offset.
type Region struct {
	Base     uint64 `json:"base_host_virt_addr"`
	Size     uint64 `json:"size"`
	Offset   uint64 `json:"offset"`
	PageSize uint64 `json:"page_size"`
}

// Source is a guest memory image, read a chunk at a time.
type Source interface {
	Size() int64
	ChunkSize() int64
	// Chunk answers chunk i, or nil when it is all zeros. Only the last
	// chunk may be shorter than ChunkSize.
	Chunk(ctx context.Context, i int) ([]byte, error)
}

// Readaheader is a Source that can start reading chunks before they are
// asked for, so the reads that follow hit memory.
type Readaheader interface {
	Readahead(chunks []int)
}

// Options tunes a Serve.
type Options struct {
	// FaultWorkers fetch the chunks the guest is waiting on; FillWorkers
	// fetch the rest in the background, taking a chunk the guest waits on
	// first. Zero FillWorkers leaves untouched chunks unfetched.
	FaultWorkers int
	FillWorkers  int
	// FillAfter, when set, holds the fill until it closes, so the chunks
	// the guest waits on meanwhile do not queue behind reads of the whole
	// image on the same disk.
	FillAfter <-chan struct{}
	// Prefetch lists chunks to install from the start, in order, ahead of
	// the fill and without waiting for FillAfter: the chunks the guest
	// touched while its last resume restored (Server.WorkingSet), so they
	// are read in one pass instead of one fault at a time. PrefetchWorkers
	// install them, taking a chunk the guest waits on first.
	Prefetch        []int
	PrefetchWorkers int
	// YieldToFaults holds each prefetch and fill read, for a few
	// milliseconds at most, while the guest waits on a fault read, so the
	// source's reads go to the guest first.
	YieldToFaults bool
	// Release unregisters the guest's memory from the userfaultfd once every
	// chunk is installed and stops fetching: the process no longer depends
	// on this server. A page the guest later frees (Firecracker's balloon
	// drops it) reads back as zeros from the kernel, which is what the
	// server would have answered. Serve still reads the userfaultfd's events
	// until ctx ends: a madvise that saw the memory registered queues its
	// remove event after letting go of the address space, so the unregister
	// can come between the two, and its thread then waits until the event is
	// read. Firecracker's main thread, which also serves its API and vsock,
	// waited that way for hours on two production VMs on 2026-12-19 (and one
	// on 12-15), until their processes were killed.
	Release bool
	// OnLoaded runs once every chunk is installed, after the release.
	OnLoaded func(Stats)
}

// Stats counts what a Serve installed and why.
type Stats struct {
	Chunks     int   `json:"chunks"`
	Faulted    int   `json:"faulted"`
	Filled     int   `json:"filled"`
	Prefetched int   `json:"prefetched"`
	Zero       int   `json:"zero"`
	Faults     int64 `json:"faults"`
	// Bytes is the guest memory installed from non-zero chunks.
	Bytes int64 `json:"bytes"`
	// Released reports that the memory is no longer registered (Release).
	Released bool `json:"released"`
	// Over the chunks the guest faulted on: summed from each chunk's first
	// fault to its install (FaultWait), the part spent waiting for a worker
	// (FaultQueue) and reading the source (FaultRead), and the longest
	// single wait. Guest threads waiting on one chunk count once.
	FaultWait    time.Duration `json:"fault_wait"`
	FaultQueue   time.Duration `json:"fault_queue"`
	FaultRead    time.Duration `json:"fault_read"`
	FaultWaitMax time.Duration `json:"fault_wait_max"`
	// YieldWait sums the time prefetch and fill reads waited on the
	// guest's faults (YieldToFaults).
	YieldWait time.Duration `json:"yield_wait"`
	// Read sums the time every fetch of a non-zero chunk spent reading the
	// source, retries included, so Read over the chunks read is the
	// source's latency per chunk under the restore's own load.
	Read time.Duration `json:"read"`
}
