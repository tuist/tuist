//go:build linux

package uffd

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/rand/v2"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
	"unsafe"
)

// The test binary doubles as the Firecracker side: it maps the guest's
// memory as two anonymous regions, registers them with a userfaultfd, sends
// the descriptor and layout over the socket the way Firecracker does, then
// reads the memory back and prints its digest.
func TestMain(m *testing.M) {
	if sock := os.Getenv("UFFD_TEST_GUEST"); sock != "" {
		if err := guest(sock); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		os.Exit(0)
	}
	// Some CI kernels and sandboxes leave userfaultfd out; every test here
	// needs it.
	fd, _, errno := syscall.Syscall(323, syscall.O_CLOEXEC|uffdUser, 0, 0)
	if errno != 0 {
		fmt.Fprintln(os.Stderr, "skipping: this kernel has no unprivileged userfaultfd:", errno)
		os.Exit(0)
	}
	syscall.Close(int(fd))
	os.Exit(m.Run())
}

const (
	testChunk  = 1 << 20
	testSize   = 8<<20 + 64<<10
	testSplit  = 3<<20 + 4096
	uffdUser   = 1
	ioctlAPI   = 0xC018AA3F
	ioctlReg   = 0xC020AA00
	modeMissed = 1

	featureEventRemove = 1 << 3
)

func guest(sock string) error {
	fd, _, errno := syscall.Syscall(323, syscall.O_CLOEXEC|syscall.O_NONBLOCK|uffdUser, 0, 0)
	if errno != 0 {
		return fmt.Errorf("userfaultfd: %w", errno)
	}
	// Firecracker asks for remove events, so a balloon's madvise reaches
	// the handler.
	api := [3]uint64{0xAA, featureEventRemove, 0}
	if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, fd, ioctlAPI, uintptr(unsafe.Pointer(&api))); errno != 0 {
		return fmt.Errorf("UFFDIO_API: %w", errno)
	}
	var regions []Region
	var mems [][]byte
	offset := uint64(0)
	for _, size := range []int{testSplit, testSize - testSplit} {
		mem, err := syscall.Mmap(-1, 0, size, syscall.PROT_READ|syscall.PROT_WRITE, syscall.MAP_PRIVATE|syscall.MAP_ANONYMOUS)
		if err != nil {
			return err
		}
		base := uint64(uintptr(unsafe.Pointer(&mem[0])))
		reg := [4]uint64{base, uint64(size), modeMissed, 0}
		if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, fd, ioctlReg, uintptr(unsafe.Pointer(&reg))); errno != 0 {
			return fmt.Errorf("UFFDIO_REGISTER: %w", errno)
		}
		regions = append(regions, Region{Base: base, Size: uint64(size), Offset: offset, PageSize: pageSize})
		mems = append(mems, mem)
		offset += uint64(size)
	}
	conn, err := net.DialUnix("unix", nil, &net.UnixAddr{Name: sock, Net: "unix"})
	if err != nil {
		return err
	}
	data, _ := json.Marshal(regions)
	if _, _, err := conn.WriteMsgUnix(data, syscall.UnixRights(int(fd)), nil); err != nil {
		return err
	}
	conn.Close()
	// Wait for the parent's go-ahead on stdin, then touch the memory.
	var line string
	if _, err := fmt.Scanln(&line); err != nil {
		return err
	}
	hash := sha256.New()
	if line == "redrop" {
		// Registered again after the server's release, the drop below sends
		// a remove event the server only reads after that release: what a
		// madvise that saw the memory registered just before it sends.
		for _, mem := range mems {
			reg := [4]uint64{uint64(uintptr(unsafe.Pointer(&mem[0]))), uint64(len(mem)), modeMissed, 0}
			if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, fd, ioctlReg, uintptr(unsafe.Pointer(&reg))); errno != 0 {
				return fmt.Errorf("UFFDIO_REGISTER: %w", errno)
			}
		}
		line = "drop"
	}
	if line == "drop" {
		// What Firecracker's balloon does to pages the guest freed.
		for _, mem := range mems {
			if err := syscall.Madvise(mem[:pageSize], syscall.MADV_DONTNEED); err != nil {
				return err
			}
		}
		line = "all"
	}
	if line == "all" {
		for _, mem := range mems {
			hash.Write(mem)
		}
	} else {
		// Comma-separated offsets, touched in that order.
		for _, field := range strings.Split(line, ",") {
			at, _ := strconv.Atoi(field)
			for _, mem := range mems {
				if at < len(mem) {
					hash.Write(mem[at : at+pageSize])
					break
				}
				at -= len(mem)
			}
		}
	}
	fmt.Println(hex.EncodeToString(hash.Sum(nil)))
	// Stay alive until the parent closes stdin, as Firecracker outlives the
	// guest's first reads: once the memory is gone, every install fails.
	_, err = io.Copy(io.Discard, os.Stdin)
	return err
}

type memSource struct {
	data  []byte
	zero  map[int]bool
	fail  atomic.Bool
	calls atomic.Int64
	mu    sync.Mutex
	order []int
}

func newSource() *memSource {
	data := make([]byte, testSize)
	rng := rand.New(rand.NewPCG(1, 2))
	for i := range data {
		data[i] = byte(rng.IntN(256))
	}
	src := &memSource{data: data, zero: map[int]bool{2: true, 6: true}}
	for i := range src.zero {
		clear(data[i*testChunk : (i+1)*testChunk])
	}
	// Zero pages inside chunks with data, where the install switches from
	// copying to zero pages and back.
	for _, at := range []int{4*testChunk + 3*pageSize, 4*testChunk + 4*pageSize, 5*testChunk - pageSize} {
		clear(data[at : at+pageSize])
	}
	return src
}

func (m *memSource) Size() int64      { return testSize }
func (m *memSource) ChunkSize() int64 { return testChunk }
func (m *memSource) Chunk(ctx context.Context, i int) ([]byte, error) {
	m.calls.Add(1)
	m.mu.Lock()
	m.order = append(m.order, i)
	m.mu.Unlock()
	if m.fail.Load() {
		return nil, errors.New("store unavailable")
	}
	if m.zero[i] {
		return nil, nil
	}
	return m.data[i*testChunk : min((i+1)*testChunk, testSize)], nil
}

type run struct {
	srv   *Server
	cmd   *exec.Cmd
	stdin *os.File
	out   *bytes.Buffer
	// done closes when Serve returns, with its answer in err; stop ends
	// Serve's context.
	done chan struct{}
	err  error
	stop context.CancelFunc
}

func start(t *testing.T, src Source, opts Options) *run {
	t.Helper()
	sock := filepath.Join(t.TempDir(), "mem.sock")
	srv, err := Listen(sock)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	run := &run{srv: srv, done: make(chan struct{}), stop: cancel}
	go func() {
		run.err = srv.Serve(ctx, src, opts)
		close(run.done)
	}()
	cmd := exec.Command(os.Args[0], "-test.run=^$")
	cmd.Env = append(os.Environ(), "UFFD_TEST_GUEST="+sock)
	r, w, _ := os.Pipe()
	out := &bytes.Buffer{}
	cmd.Stdin, cmd.Stdout, cmd.Stderr = r, out, out
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	r.Close()
	t.Cleanup(func() {
		w.Close()
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
		cancel()
		<-run.done
	})
	run.cmd, run.stdin, run.out = cmd, w, out
	return run
}

func (r *run) touch(t *testing.T, what string) string {
	t.Helper()
	return r.touchWith(t, what, r.done)
}

// touchWith fails when ended closes while the guest still waits.
func (r *run) touchWith(t *testing.T, what string, ended <-chan struct{}) string {
	t.Helper()
	fmt.Fprintln(r.stdin, what)
	r.stdin.Close()
	waited := make(chan error, 1)
	go func() { waited <- r.cmd.Wait() }()
	select {
	case err := <-waited:
		if err != nil {
			t.Fatalf("guest: %v: %s", err, r.out)
		}
	case <-ended:
		t.Fatalf("serve ended while the guest waited: %v", r.err)
	case <-time.After(20 * time.Second):
		t.Fatalf("guest still waiting on its memory: %+v", r.srv.Stats())
	}
	return strings.TrimSpace(r.out.String())
}

func digest(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

func TestFaultsFetchOnlyTheChunksTheGuestTouches(t *testing.T) {
	src := newSource()
	// A held fill fetches nothing until it is let go, as while a resume
	// waits for the guest.
	r := start(t, src, Options{FaultWorkers: 2, FillWorkers: 2, FillAfter: make(chan struct{})})
	// The page straddles nothing, but its chunk starts in the first region
	// and ends in the second.
	at := testSplit + 2*pageSize
	if got := r.touch(t, strconv.Itoa(at)); got != digest(src.data[at:at+pageSize]) {
		t.Fatalf("guest read the wrong page")
	}
	if stats := r.srv.Stats(); stats.Faulted != 1 || stats.Filled != 0 || src.calls.Load() != 1 {
		t.Fatalf("stats %+v after %d fetches, expected one faulted chunk", stats, src.calls.Load())
	}
	if s := r.srv.Stats(); s.FaultWait <= 0 || s.FaultRead <= 0 || s.FaultQueue < 0 ||
		s.FaultQueue+s.FaultRead > s.FaultWait || s.FaultWaitMax != s.FaultWait || s.Read < s.FaultRead {
		t.Fatalf("fault timing %+v, expected the one chunk's wait split into queue and read", s)
	}
}

func TestPrefetchInstallsTheLastWorkingSetAndSavesTheNextInTouchOrder(t *testing.T) {
	src := newSource()
	// The fill is held, as while a resume waits for the guest: only the
	// prefetch may install chunks before the guest looks.
	r := start(t, src, Options{FaultWorkers: 1, FillWorkers: 2, FillAfter: make(chan struct{}),
		Prefetch: []int{7, 1, 3, 99}, PrefetchWorkers: 2})
	deadline := time.Now().Add(20 * time.Second)
	for r.srv.Stats().Prefetched < 3 {
		if time.Now().After(deadline) {
			t.Fatalf("prefetch never finished: %+v", r.srv.Stats())
		}
		time.Sleep(time.Millisecond)
	}
	// The guest touches a chunk past the rest, then one before them.
	late, early := 8*testChunk+pageSize, 2*testChunk+3*pageSize
	beforeTouch := time.Now()
	want := sha256.New()
	want.Write(src.data[late : late+pageSize])
	want.Write(src.data[early : early+pageSize])
	if got := r.touch(t, fmt.Sprintf("%d,%d", late, early)); got != hex.EncodeToString(want.Sum(nil)) {
		t.Fatalf("guest read the wrong pages")
	}
	if s := r.srv.Stats(); s.Prefetched != 3 || s.Faulted != 2 || s.Filled != 0 || src.calls.Load() != 5 {
		t.Fatalf("stats %+v after %d fetches, expected three prefetched chunks and two faulted", s, src.calls.Load())
	}
	// The next resume prefetches only what the guest faulted on, in the
	// order it touched them; the chunks this prefetch installed first are
	// not carried over.
	if got := fmt.Sprint(r.srv.WorkingSet()); got != "[8 2]" {
		t.Fatalf("working set %s, expected [8 2]", got)
	}
	// What the guest touched from a moment on, such as its configure.
	if got := fmt.Sprint(r.srv.TouchedSince(beforeTouch)); got != "[8 2]" {
		t.Fatalf("touched since before the touch %s, expected [8 2]", got)
	}
	if got := r.srv.TouchedSince(time.Now()); len(got) != 0 {
		t.Fatalf("touched since now %v", got)
	}
}

// heldSource holds the read of one chunk until release closes.
type heldSource struct {
	*memSource
	hold    int
	once    sync.Once
	reading chan struct{}
	release chan struct{}
}

func (h *heldSource) Chunk(ctx context.Context, i int) ([]byte, error) {
	if i == h.hold {
		h.once.Do(func() { close(h.reading) })
		<-h.release
	}
	return h.memSource.Chunk(ctx, i)
}

func TestTheFillWaitsWhileTheGuestWaitsOnAFault(t *testing.T) {
	held := yieldMax
	yieldMax = time.Minute
	t.Cleanup(func() { yieldMax = held })
	src := &heldSource{memSource: newSource(), hold: 5, reading: make(chan struct{}), release: make(chan struct{})}
	fill := make(chan struct{})
	r := start(t, src, Options{FaultWorkers: 1, FillWorkers: 2, FillAfter: fill, YieldToFaults: true})
	// Cleanups run last first: let the held read go before start's waits
	// on Serve.
	released := sync.OnceFunc(func() { close(src.release) })
	t.Cleanup(released)
	at := 5*testChunk + pageSize
	fmt.Fprintln(r.stdin, strconv.Itoa(at))
	<-src.reading
	close(fill)
	time.Sleep(200 * time.Millisecond)
	if n := src.calls.Load(); n != 0 {
		t.Fatalf("the fill read %d chunks while the guest waited on its fault", n)
	}
	released()
	// The guest stays up until its stdin closes, so the fill has memory to
	// install into.
	deadline := time.Now().Add(20 * time.Second)
	for r.srv.Stats().Filled < 8 {
		if time.Now().After(deadline) {
			t.Fatalf("the fill never finished: %+v", r.srv.Stats())
		}
		time.Sleep(time.Millisecond)
	}
	if s := r.srv.Stats(); s.Faulted != 1 || s.YieldWait < 100*time.Millisecond {
		t.Fatalf("stats %+v, expected one faulted chunk and the fill's wait on it", s)
	}
	// Touching nothing more closes the guest's stdin, and it exits.
	if got := r.touch(t, ""); got != digest(src.data[at:at+pageSize]) {
		t.Fatalf("guest read the wrong page")
	}
}

func TestEveryPageReadsBackThroughFaults(t *testing.T) {
	src := newSource()
	r := start(t, src, Options{FaultWorkers: 4})
	if got := r.touch(t, "all"); got != digest(src.data) {
		t.Fatalf("guest memory differs from the image")
	}
	if stats := r.srv.Stats(); stats.Faulted != 9 || stats.Zero != 2 {
		t.Fatalf("stats %+v", stats)
	}
}

func TestFillInstallsEverythingBeforeTheGuestLooks(t *testing.T) {
	src := newSource()
	loaded := make(chan Stats, 1)
	// The restore that held the fill has answered.
	fillAfter := make(chan struct{})
	close(fillAfter)
	r := start(t, src, Options{FaultWorkers: 1, FillWorkers: 2, FillAfter: fillAfter, OnLoaded: func(s Stats) { loaded <- s }})
	var stats Stats
	select {
	case stats = <-loaded:
	case <-time.After(20 * time.Second):
		t.Fatal("fill never finished")
	}
	if stats.Filled != 9 || stats.Faulted != 0 || stats.Bytes != testSize-2*testChunk || stats.FaultWait != 0 {
		t.Fatalf("stats %+v", stats)
	}
	src.fail.Store(true)
	if got := r.touch(t, "all"); got != digest(src.data) {
		t.Fatalf("guest memory differs from the image")
	}
}

func TestReleasedMemoryNoLongerNeedsTheServer(t *testing.T) {
	src := newSource()
	loaded := make(chan Stats, 1)
	r := start(t, src, Options{FaultWorkers: 1, FillWorkers: 2, Release: true, OnLoaded: func(s Stats) { loaded <- s }})
	select {
	case stats := <-loaded:
		if !stats.Released {
			t.Fatalf("stats %+v, expected the memory released", stats)
		}
	case <-time.After(20 * time.Second):
		t.Fatal("fill never finished")
	}
	r.stop()
	select {
	case <-r.done:
		if r.err != nil {
			t.Fatalf("serve answered %v after the release", r.err)
		}
	case <-time.After(20 * time.Second):
		t.Fatal("serve kept running after its context ended")
	}
	// The guest still holds its own copy of the descriptor, as Firecracker
	// does. Pages it drops now come back as zeros with no server running;
	// still registered, they would wait on the server forever.
	want := bytes.Clone(src.data)
	clear(want[:pageSize])
	clear(want[testSplit : testSplit+pageSize])
	if got := r.touchWith(t, "drop", nil); got != digest(want) {
		t.Fatalf("guest memory differs from the image with its dropped pages zeroed")
	}
}

func TestReleasedServerStillAnswersRemoveEvents(t *testing.T) {
	src := newSource()
	loaded := make(chan Stats, 1)
	r := start(t, src, Options{FaultWorkers: 1, FillWorkers: 2, Release: true, OnLoaded: func(s Stats) { loaded <- s }})
	select {
	case <-loaded:
	case <-time.After(20 * time.Second):
		t.Fatal("fill never finished")
	}
	// A remove event that arrives after the release must still be read:
	// the madvise that sent it waits until it is, and so would every
	// request Firecracker's main thread serves.
	want := bytes.Clone(src.data)
	clear(want[:pageSize])
	clear(want[testSplit : testSplit+pageSize])
	if got := r.touch(t, "redrop"); got != digest(want) {
		t.Fatalf("guest memory differs from the image with its dropped pages zeroed")
	}
}

func TestPagesDiscardedBeforeTheirChunkArrivesStayZero(t *testing.T) {
	src := newSource()
	r := start(t, src, Options{FaultWorkers: 1})
	// The guest drops the first page of each region before anything is
	// installed, as a balloon inflating right after a restore does, then
	// reads everything: the install must not hand those pages their image.
	want := bytes.Clone(src.data)
	clear(want[:pageSize])
	clear(want[testSplit : testSplit+pageSize])
	if got := r.touch(t, "drop"); got != digest(want) {
		t.Fatalf("guest memory differs from the image with its dropped pages zeroed")
	}
}

func TestFileServesTheImageAndSkipsItsHoles(t *testing.T) {
	src := newSource()
	path := filepath.Join(t.TempDir(), "mem")
	f, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	// Zero chunks are holes, as in a memory image a pause punched.
	for i := range (testSize + testChunk - 1) / testChunk {
		if !src.zero[i] {
			if _, err := f.WriteAt(src.data[i*testChunk:min((i+1)*testChunk, testSize)], int64(i*testChunk)); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err := f.Truncate(testSize); err != nil {
		t.Fatal(err)
	}
	f.Close()
	file, err := OpenFile(path, testChunk)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	loaded := make(chan Stats, 1)
	r := start(t, file, Options{FaultWorkers: 1, FillWorkers: 2, Release: true, OnLoaded: func(s Stats) { loaded <- s }})
	select {
	case stats := <-loaded:
		if !stats.Released || stats.Zero != len(src.zero) || stats.Filled+stats.Faulted != stats.Chunks {
			t.Fatalf("stats %+v, expected every chunk installed, the %d holes as zero chunks, and the memory released", stats, len(src.zero))
		}
	case <-time.After(20 * time.Second):
		t.Fatal("fill never finished")
	}
	if got := r.touchWith(t, "all", nil); got != digest(src.data) {
		t.Fatalf("guest memory differs from the file")
	}
}

// stallingSource never answers its first read of a chunk, as a store whose
// range read stalls.
type stallingSource struct {
	*memSource
	stalled sync.Map
}

func (s *stallingSource) Chunk(ctx context.Context, i int) ([]byte, error) {
	if _, seen := s.stalled.LoadOrStore(i, true); !seen {
		<-ctx.Done()
		return nil, ctx.Err()
	}
	return s.memSource.Chunk(ctx, i)
}

func TestAFaultOnAStalledReadIsServedByARetry(t *testing.T) {
	chunkReadTimeout, fetchBackoff = 100*time.Millisecond, time.Millisecond
	t.Cleanup(func() { chunkReadTimeout, fetchBackoff = 30*time.Second, time.Second })
	src := &stallingSource{memSource: newSource()}
	r := start(t, src, Options{FaultWorkers: 1})
	if got := r.touch(t, "0"); got != digest(src.data[:pageSize]) {
		t.Fatalf("guest read the wrong page")
	}
}

func TestServeFailsWhenAChunkCannotBeFetched(t *testing.T) {
	fetchBackoff = time.Millisecond
	src := newSource()
	src.fail.Store(true)
	r := start(t, src, Options{FaultWorkers: 1})
	fmt.Fprintln(r.stdin, "0")
	select {
	case <-r.done:
		if r.err == nil || !strings.Contains(r.err.Error(), "store unavailable") {
			t.Fatalf("serve answered %v", r.err)
		}
	case <-time.After(20 * time.Second):
		t.Fatal("serve kept waiting on a chunk it cannot fetch")
	}
	if calls := src.calls.Load(); calls != fetchAttempts {
		t.Fatalf("%d fetches, expected %d", calls, fetchAttempts)
	}
}
