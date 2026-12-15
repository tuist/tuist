//go:build linux

package uffd

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"slices"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
	"unsafe"
)

const (
	pageSize = 4096

	// Linux userfaultfd ABI (include/uapi/linux/userfaultfd.h).
	ioctlCopy      = 0xC028AA03
	ioctlZeropage  = 0xC020AA04
	ioctlWake      = 0x8010AA02
	ioctlUnreg     = 0x8010AA01
	eventPagefault = 0x12
	eventRemove    = 0x15
	msgSize        = 32

	chunkMissing   = 0
	chunkClaimed   = 1
	chunkInstalled = 2

	handshakeTimeout = 30 * time.Second
	fetchAttempts    = 3

	// prefetchWindow is how many Prefetch chunks are read ahead at once.
	prefetchWindow = 512
	// readaroundWindow is the aligned run of chunks whose faults
	// Options.FaultReadahead counts together.
	readaroundWindow = 16
	// maxWorkingSetBytes bounds a WorkingSet: a resume faults on about
	// 150 MiB at the median and 600 MiB at p90 (2026-12-10).
	maxWorkingSetBytes = 1 << 30
)

// fetchBackoff is a variable so tests do not wait it out.
var fetchBackoff = time.Second

// Server is the page fault handler for one Firecracker process.
type Server struct {
	ln   *net.UnixListener
	path string

	src     Source
	opts    Options
	regions []Region
	fd      int
	state   []atomic.Uint32
	// removed marks, by image page, the pages Firecracker discarded
	// (UFFD_EVENT_REMOVE: a balloon inflation or a free page report), so a
	// chunk installed after the discard leaves them zero instead of handing
	// the guest back memory it gave up.
	removed []atomic.Uint64
	faultQ  chan int
	next    atomic.Int64
	loaded  sync.Once
	// release ends Serve once Options.Release unregistered the memory.
	release  context.CancelCauseFunc
	released atomic.Bool

	chunks, installed, faulted, filled atomic.Int64
	zero, faults, bytes                atomic.Int64
	prefetched, prefetchNext           atomic.Int64
	// faultedAt holds, by chunk, when the guest first faulted on it before
	// it was installed (Unix ns), whoever was fetching it.
	faultedAt                                      []atomic.Int64
	faultWait, faultQueue, faultRead, faultWaitMax atomic.Int64
	// With Options.FaultReadahead: by readaroundWindow, the faults in it and
	// how many chunks its next fault reads ahead; by chunk, whether a fault
	// read it ahead.
	windowFaults, windowAhead                     []atomic.Int32
	readAhead                                     []atomic.Bool
	readahead, faultReadahead, faultReadaheadRead atomic.Int64
}

// Listen opens the socket Firecracker connects to, readable by its owner
// only: the caller hands it to the jail's user.
func Listen(path string) (*Server, error) {
	_ = os.Remove(path)
	ln, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		return nil, err
	}
	ln.SetUnlinkOnClose(true)
	if err := os.Chmod(path, 0o600); err != nil {
		ln.Close()
		return nil, err
	}
	return &Server{ln: ln, path: path, fd: -1}, nil
}

// Close stops accepting; an accepted Serve stops with its context.
func (s *Server) Close() error { return s.ln.Close() }

// Serve accepts Firecracker's handshake and installs src's pages until ctx
// ends or a chunk cannot be fetched. It answers nil only when ctx ended.
func (s *Server) Serve(ctx context.Context, src Source, opts Options) error {
	if opts.FaultWorkers <= 0 {
		opts.FaultWorkers = 1
	}
	s.src, s.opts = src, opts
	chunks := int((src.Size() + src.ChunkSize() - 1) / src.ChunkSize())
	s.state = make([]atomic.Uint32, chunks)
	s.faultedAt = make([]atomic.Int64, chunks)
	s.removed = make([]atomic.Uint64, (src.Size()/pageSize+63)/64)
	if _, ok := src.(Readaheader); ok && opts.FaultReadahead > 0 {
		windows := (chunks + readaroundWindow - 1) / readaroundWindow
		s.windowFaults = make([]atomic.Int32, windows)
		s.windowAhead = make([]atomic.Int32, windows)
		s.readAhead = make([]atomic.Bool, chunks)
	}
	s.chunks.Store(int64(chunks))
	s.faultQ = make(chan int, chunks)

	stop := context.AfterFunc(ctx, func() { s.ln.Close() })
	defer stop()
	if err := s.handshake(); err != nil {
		if ctx.Err() != nil {
			return nil
		}
		return err
	}
	defer syscall.Close(s.fd)

	ctx, cancel := context.WithCancelCause(ctx)
	defer cancel(nil)
	s.release = cancel
	var wg sync.WaitGroup
	for range opts.FaultWorkers {
		wg.Go(func() {
			for {
				select {
				case i := <-s.faultQ:
					if err := s.fetchFault(ctx, i); err != nil {
						cancel(err)
						return
					}
				case <-ctx.Done():
					return
				}
			}
		})
	}
	if len(opts.Prefetch) > 0 {
		ra, _ := src.(Readaheader)
		if ra != nil {
			ra.Readahead(opts.Prefetch[:min(prefetchWindow, len(opts.Prefetch))])
		}
		for range opts.PrefetchWorkers {
			wg.Go(func() {
				for ctx.Err() == nil {
					select {
					case i := <-s.faultQ:
						if err := s.fetchFault(ctx, i); err != nil {
							cancel(err)
							return
						}
						continue
					default:
					}
					n := int(s.prefetchNext.Add(1) - 1)
					if n >= len(opts.Prefetch) {
						return
					}
					// Keep the next window read ahead of the one being
					// installed: two windows of page cache at most.
					if ra != nil && n%prefetchWindow == 0 && n+prefetchWindow < len(opts.Prefetch) {
						ra.Readahead(opts.Prefetch[n+prefetchWindow : min(n+2*prefetchWindow, len(opts.Prefetch))])
					}
					i := opts.Prefetch[n]
					if i < 0 || i >= chunks || !s.state[i].CompareAndSwap(chunkMissing, chunkClaimed) {
						continue
					}
					if err := s.fetch(ctx, i, &s.prefetched); err != nil {
						cancel(err)
						return
					}
				}
			})
		}
	}
	for range opts.FillWorkers {
		wg.Go(func() {
			if opts.FillAfter != nil {
				select {
				case <-opts.FillAfter:
				case <-ctx.Done():
					return
				}
			}
			for ctx.Err() == nil {
				// A chunk the guest waits on goes ahead of the fill: a
				// restored guest touches most of its memory while it boots,
				// so the fill workers serve its faults too.
				select {
				case i := <-s.faultQ:
					if err := s.fetchFault(ctx, i); err != nil {
						cancel(err)
						return
					}
					continue
				default:
				}
				i := int(s.next.Add(1) - 1)
				if i >= chunks {
					return
				}
				if !s.state[i].CompareAndSwap(chunkMissing, chunkClaimed) {
					continue
				}
				if err := s.fetch(ctx, i, &s.filled); err != nil {
					cancel(err)
					return
				}
			}
		})
	}
	err := s.events(ctx)
	cancel(err)
	wg.Wait()
	if s.released.Load() {
		return nil
	}
	if cause := context.Cause(ctx); !errors.Is(cause, context.Canceled) && cause != nil {
		return cause
	}
	return err
}

// Touched reports, by chunk, whether the guest faulted on it before it was
// installed. Chunks a prefetch or the fill installed first are not
// touched, since the guest never faulted on them.
func (s *Server) Touched(i int) bool {
	return i >= 0 && i < len(s.faultedAt) && s.faultedAt[i].Load() != 0
}

// TouchedCount is how many chunks the guest faulted on before they were
// installed.
func (s *Server) TouchedCount() int {
	n := 0
	for i := range s.faultedAt {
		if s.faultedAt[i].Load() != 0 {
			n++
		}
	}
	return n
}

// WorkingSet answers the Prefetch for the guest's next resume, called once
// its restore answered: the chunks the guest faulted on so far, in the
// order it first touched them. Chunks an earlier prefetch installed before
// the guest reached them are not carried over: carrying them grew the set
// by about 650 chunks a resume in production (2026-12-11), and each resume
// then read several times the chunks it faulted on.
func (s *Server) WorkingSet() []int {
	if s.faultedAt == nil {
		return nil
	}
	type touch struct {
		chunk int
		at    int64
	}
	var faulted []touch
	for i := range s.faultedAt {
		if at := s.faultedAt[i].Load(); at != 0 {
			faulted = append(faulted, touch{i, at})
		}
	}
	slices.SortFunc(faulted, func(a, b touch) int { return cmp.Compare(a.at, b.at) })
	set := make([]int, 0, min(len(faulted), int(maxWorkingSetBytes/s.src.ChunkSize())))
	for _, t := range faulted[:cap(set)] {
		set = append(set, t.chunk)
	}
	return set
}

// TouchedSince lists the chunks the guest first faulted on at or after t,
// before they were installed, in the order it touched them.
func (s *Server) TouchedSince(t time.Time) []int {
	type touch struct {
		chunk int
		at    int64
	}
	var touched []touch
	for i := range s.faultedAt {
		if at := s.faultedAt[i].Load(); at != 0 && at >= t.UnixNano() {
			touched = append(touched, touch{i, at})
		}
	}
	slices.SortFunc(touched, func(a, b touch) int { return cmp.Compare(a.at, b.at) })
	set := make([]int, len(touched))
	for n, t := range touched {
		set[n] = t.chunk
	}
	return set
}

// Stats is a snapshot of what Serve installed so far.
func (s *Server) Stats() Stats {
	return Stats{
		Chunks: int(s.chunks.Load()), Faulted: int(s.faulted.Load()), Filled: int(s.filled.Load()),
		Prefetched: int(s.prefetched.Load()),
		Zero:       int(s.zero.Load()), Faults: s.faults.Load(), Bytes: s.bytes.Load(),
		Released:     s.released.Load(),
		FaultWait:    time.Duration(s.faultWait.Load()),
		FaultQueue:   time.Duration(s.faultQueue.Load()),
		FaultRead:    time.Duration(s.faultRead.Load()),
		FaultWaitMax: time.Duration(s.faultWaitMax.Load()),
		Readahead:    int(s.readahead.Load()), FaultReadahead: int(s.faultReadahead.Load()),
		FaultReadaheadRead: time.Duration(s.faultReadaheadRead.Load()),
	}
}

func (s *Server) handshake() error {
	if err := s.ln.SetDeadline(time.Now().Add(handshakeTimeout)); err != nil {
		return err
	}
	conn, err := s.ln.AcceptUnix()
	if err != nil {
		return fmt.Errorf("waiting for firecracker: %w", err)
	}
	defer conn.Close()
	if err := conn.SetReadDeadline(time.Now().Add(handshakeTimeout)); err != nil {
		return err
	}
	buf := make([]byte, 64<<10)
	oob := make([]byte, syscall.CmsgSpace(4))
	n, oobn, flags, _, err := conn.ReadMsgUnix(buf, oob)
	if err != nil {
		return fmt.Errorf("reading the memory handshake: %w", err)
	}
	var fds []int
	if msgs, err := syscall.ParseSocketControlMessage(oob[:oobn]); err == nil {
		for _, msg := range msgs {
			if got, err := syscall.ParseUnixRights(&msg); err == nil {
				fds = append(fds, got...)
			}
		}
	}
	if flags&(syscall.MSG_TRUNC|syscall.MSG_CTRUNC) != 0 || len(fds) != 1 {
		for _, fd := range fds {
			syscall.Close(fd)
		}
		return fmt.Errorf("memory handshake: %d descriptors, flags %#x", len(fds), flags)
	}
	s.fd = fds[0]
	if err := json.Unmarshal(buf[:n], &s.regions); err != nil {
		syscall.Close(s.fd)
		return fmt.Errorf("memory handshake: %w", err)
	}
	var total uint64
	for _, r := range s.regions {
		if r.PageSize != pageSize || r.Base%pageSize != 0 || r.Size%pageSize != 0 || r.Offset != total {
			syscall.Close(s.fd)
			return fmt.Errorf("memory handshake: unsupported region %+v", r)
		}
		total += r.Size
	}
	if total != uint64(s.src.Size()) {
		syscall.Close(s.fd)
		return fmt.Errorf("memory handshake: guest has %d bytes of memory, the image %d", total, s.src.Size())
	}
	return syscall.SetNonblock(s.fd, true)
}

// events reads the guest's faults until ctx ends. A fault in a missing
// chunk queues it; one in an installed chunk can only follow a madvise
// that dropped the page (Firecracker's balloon), which reads back as zeros.
// That madvise also sends a remove event, which marks the pages so a chunk
// not installed yet leaves them zero.
func (s *Server) events(ctx context.Context) error {
	wake, err := eventfd()
	if err != nil {
		return err
	}
	defer syscall.Close(wake)
	stop := context.AfterFunc(ctx, func() { signal(wake) })
	defer stop()
	buf := make([]byte, msgSize*64)
	poll := []pollFd{{fd: int32(s.fd), events: pollIn}, {fd: int32(wake), events: pollIn}}
	for {
		if err := pollWait(poll); err != nil {
			return err
		}
		if ctx.Err() != nil {
			return nil
		}
		if poll[0].revents&(pollErr|pollHup) != 0 {
			return ErrProcessGone
		}
		n, err := syscall.Read(s.fd, buf)
		if errors.Is(err, syscall.EAGAIN) || errors.Is(err, syscall.EINTR) {
			continue
		}
		if err != nil {
			return fmt.Errorf("reading faults: %w", err)
		}
		for off := 0; off+msgSize <= n; off += msgSize {
			msg := buf[off : off+msgSize]
			if msg[0] == eventRemove {
				s.remove(*(*uint64)(unsafe.Pointer(&msg[8])), *(*uint64)(unsafe.Pointer(&msg[16])))
				continue
			}
			if msg[0] != eventPagefault {
				continue
			}
			s.faults.Add(1)
			addr := *(*uint64)(unsafe.Pointer(&msg[16])) &^ (pageSize - 1)
			offset, ok := s.offsetOf(addr)
			if !ok {
				continue
			}
			i := int(offset / uint64(s.src.ChunkSize()))
			if s.state[i].Load() != chunkInstalled {
				s.faultedAt[i].CompareAndSwap(0, time.Now().UnixNano())
			}
			if s.state[i].CompareAndSwap(chunkMissing, chunkClaimed) {
				s.faultQ <- i
			} else if s.state[i].Load() == chunkInstalled {
				if err := s.zeroPage(addr); err != nil {
					return err
				}
			}
		}
	}
}

// remove marks the image pages of the host range [start, end) removed.
func (s *Server) remove(start, end uint64) {
	for _, r := range s.regions {
		lo, hi := max(start, r.Base), min(end, r.Base+r.Size)
		for addr := lo &^ (pageSize - 1); addr < hi; addr += pageSize {
			page := (r.Offset + addr - r.Base) / pageSize
			s.removed[page/64].Or(1 << (page % 64))
		}
	}
}

func (s *Server) isRemoved(offset uint64) bool {
	page := offset / pageSize
	return s.removed[page/64].Load()&(1<<(page%64)) != 0
}

func (s *Server) offsetOf(addr uint64) (uint64, bool) {
	for _, r := range s.regions {
		if addr >= r.Base && addr < r.Base+r.Size {
			return r.Offset + addr - r.Base, true
		}
	}
	return 0, false
}

// fetchFault fetches chunk i, which the guest waits on, then reads ahead
// the chunks after it the way the kernel's read ahead grows: nothing on a
// window's first fault, two chunks from its second, and twice as many, up
// to Options.FaultReadahead, each time a fault lands on a chunk read ahead.
// Reading a whole 1 MiB window on every first fault read four to six times
// the chunks large resumes faulted on, and those reads queued ahead of the
// guest's (production, 2026-12-14). The read ahead starts after the install,
// so the guest's own read never waits behind it.
func (s *Server) fetchFault(ctx context.Context, i int) error {
	if err := s.fetch(ctx, i, &s.faulted); err != nil || s.readAhead == nil {
		return err
	}
	w := i / readaroundWindow
	hit := s.readAhead[i].Load()
	if s.windowFaults[w].Add(1) < 2 && !hit {
		return nil
	}
	ahead := max(s.windowAhead[w].Load(), 2)
	if hit {
		ahead = min(2*ahead, int32(s.opts.FaultReadahead))
	}
	ahead = min(ahead, int32(s.opts.FaultReadahead))
	s.windowAhead[w].Store(ahead)
	ra := s.src.(Readaheader)
	for j := i + 1; j <= min(i+int(ahead), len(s.state)-1); j++ {
		if s.state[j].Load() != chunkMissing || !s.readAhead[j].CompareAndSwap(false, true) {
			continue
		}
		// One chunk a request: the kernel reads at most the device's read
		// ahead size (128 KiB by default) of each and drops the rest.
		ra.Readahead([]int{j})
		s.readahead.Add(1)
	}
	return nil
}

func (s *Server) fetch(ctx context.Context, i int, counter *atomic.Int64) error {
	var data []byte
	var err error
	readStart := time.Now()
	for attempt := 1; ; attempt++ {
		data, err = s.src.Chunk(ctx, i)
		if err == nil || ctx.Err() != nil || attempt == fetchAttempts {
			break
		}
		select {
		case <-time.After(time.Duration(attempt) * fetchBackoff):
		case <-ctx.Done():
		}
	}
	if err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return fmt.Errorf("fetching memory chunk %d: %w", i, err)
	}
	readEnd := time.Now()
	if err := s.install(i, data); err != nil {
		return err
	}
	s.state[i].Store(chunkInstalled)
	if at := s.faultedAt[i].Load(); at != 0 {
		// A prefetch or fill may have started reading before the guest
		// touched the chunk; it then waited only on the rest of the read.
		faulted := time.Unix(0, at)
		wait := time.Since(faulted)
		read := readStart
		if faulted.After(read) {
			read = faulted
		}
		s.faultWait.Add(int64(wait))
		s.faultQueue.Add(int64(read.Sub(faulted)))
		s.faultRead.Add(int64(max(readEnd.Sub(read), 0)))
		if s.readAhead != nil && s.readAhead[i].Load() {
			s.faultReadahead.Add(1)
			s.faultReadaheadRead.Add(int64(max(readEnd.Sub(read), 0)))
		}
		for {
			longest := s.faultWaitMax.Load()
			if int64(wait) <= longest || s.faultWaitMax.CompareAndSwap(longest, int64(wait)) {
				break
			}
		}
	}
	counter.Add(1)
	if data == nil {
		s.zero.Add(1)
	} else {
		s.bytes.Add(int64(len(data)))
	}
	if s.installed.Add(1) == s.chunks.Load() {
		s.loaded.Do(func() {
			if s.opts.Release {
				// A failed unregister keeps serving: the process still
				// needs the zero pages after a balloon drop.
				if s.unregister() == nil {
					s.released.Store(true)
					s.release(errReleased)
				}
			}
			if s.opts.OnLoaded != nil {
				s.opts.OnLoaded(s.Stats())
			}
		})
	}
	return nil
}

var errReleased = errors.New("memory released")

// unregister drops the guest's regions from the userfaultfd, waking any
// thread still waiting on them: from then on the kernel serves its faults as
// for any anonymous memory. Registration belongs to the memory, not to a
// descriptor, so Firecracker's own copy of the descriptor no longer matters.
func (s *Server) unregister() error {
	for _, r := range s.regions {
		arg := struct{ start, len uint64 }{r.Base, r.Size}
		if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, uintptr(s.fd), ioctlUnreg, uintptr(unsafe.Pointer(&arg))); errno != 0 {
			return fmt.Errorf("unregistering guest memory: %w", errno)
		}
	}
	return nil
}

// install maps chunk i into every region it overlaps and wakes the
// threads waiting on it. Pages that are all zeros, or that Firecracker
// discarded meanwhile, get the kernel's shared zero page instead of a copy,
// so they hold no memory until the guest writes them: a chunk of a guest
// that freed scattered pages (a burst its balloon took back) would
// otherwise cost its full size.
func (s *Server) install(i int, data []byte) error {
	start := uint64(i) * uint64(s.src.ChunkSize())
	end := min(start+uint64(s.src.ChunkSize()), uint64(s.src.Size()))
	if data != nil && uint64(len(data)) != end-start {
		return fmt.Errorf("memory chunk %d is %d bytes, expected %d", i, len(data), end-start)
	}
	for _, r := range s.regions {
		lo, hi := max(start, r.Offset), min(end, r.Offset+r.Size)
		if lo >= hi {
			continue
		}
		dst := r.Base + lo - r.Offset
		if data == nil {
			if err := s.fill(dst, hi-lo, nil); err != nil {
				return fmt.Errorf("installing memory chunk %d: %w", i, err)
			}
			continue
		}
		// Runs of pages to copy, and of pages to leave zero, alternate.
		for run := lo; run < hi; {
			zero := s.zeroAt(run, data[run-start:])
			next := run + pageSize
			for next < hi && s.zeroAt(next, data[next-start:]) == zero {
				next += pageSize
			}
			var src []byte
			if !zero {
				src = data[run-start : next-start]
			}
			if err := s.fill(dst+run-lo, next-run, src); err != nil {
				return fmt.Errorf("installing memory chunk %d: %w", i, err)
			}
			run = next
		}
	}
	return nil
}

var zeros [pageSize]byte

// zeroAt reports whether the image page at offset, whose bytes start data,
// installs as a zero page.
func (s *Server) zeroAt(offset uint64, data []byte) bool {
	return s.isRemoved(offset) || bytes.Equal(data[:pageSize], zeros[:])
}

// fill copies src (or zeros, when src is nil) to [dst, dst+length),
// retrying what the kernel did not copy because the address space was
// changing, and skipping pages already present.
func (s *Server) fill(dst, length uint64, src []byte) error {
	for done := uint64(0); done < length; {
		var n int64
		var errno syscall.Errno
		if src == nil {
			n, errno = s.zeroRange(dst+done, length-done)
		} else {
			n, errno = s.copyRange(dst+done, src[done:length])
		}
		if n > 0 {
			done += uint64(n)
		}
		switch errno {
		case 0, syscall.EAGAIN:
		case syscall.EEXIST:
			// A page in the range is present already: step over it.
			if err := s.wake(dst+done, pageSize); err != nil {
				return err
			}
			done += pageSize
		case syscall.ESRCH, syscall.ENOENT:
			return ErrProcessGone
		default:
			return errno
		}
	}
	return nil
}

func (s *Server) copyRange(dst uint64, src []byte) (int64, syscall.Errno) {
	arg := struct {
		dst, src, len, mode uint64
		copy                int64
	}{dst: dst, src: uint64(uintptr(unsafe.Pointer(&src[0]))), len: uint64(len(src))}
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, uintptr(s.fd), ioctlCopy, uintptr(unsafe.Pointer(&arg)))
	if arg.copy < 0 {
		return 0, errno
	}
	return arg.copy, errno
}

func (s *Server) zeroRange(dst, length uint64) (int64, syscall.Errno) {
	arg := struct {
		start, len, mode uint64
		zeropage         int64
	}{start: dst, len: length}
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, uintptr(s.fd), ioctlZeropage, uintptr(unsafe.Pointer(&arg)))
	if arg.zeropage < 0 {
		return 0, errno
	}
	return arg.zeropage, errno
}

func (s *Server) zeroPage(addr uint64) error {
	_, errno := s.zeroRange(addr, pageSize)
	switch errno {
	case 0:
		return nil
	case syscall.EEXIST, syscall.EAGAIN:
		return s.wake(addr, pageSize)
	case syscall.ESRCH, syscall.ENOENT:
		return ErrProcessGone
	default:
		return errno
	}
}

func (s *Server) wake(addr, length uint64) error {
	arg := struct{ start, len uint64 }{addr, length}
	if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, uintptr(s.fd), ioctlWake, uintptr(unsafe.Pointer(&arg))); errno != 0 && errno != syscall.ENOENT {
		return errno
	}
	return nil
}

type pollFd struct {
	fd              int32
	events, revents int16
}

const (
	pollIn  = 0x1
	pollErr = 0x8
	pollHup = 0x10
)

func pollWait(fds []pollFd) error {
	for {
		_, _, errno := syscall.Syscall(syscall.SYS_POLL, uintptr(unsafe.Pointer(&fds[0])), uintptr(len(fds)), ^uintptr(0))
		if errno == syscall.EINTR {
			continue
		}
		if errno != 0 {
			return errno
		}
		return nil
	}
}

func eventfd() (int, error) {
	fd, _, errno := syscall.Syscall(syscall.SYS_EVENTFD2, 0, syscall.O_CLOEXEC|syscall.O_NONBLOCK, 0)
	if errno != 0 {
		return -1, errno
	}
	return int(fd), nil
}

func signal(fd int) {
	one := uint64(1)
	_, _ = syscall.Write(fd, (*[8]byte)(unsafe.Pointer(&one))[:])
}
