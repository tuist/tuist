package main

// The guest side. `hold` keeps a buffer of anonymous memory and a /dev/shm
// file whose contents it knows, and answers `fill` (rewrite part of them with
// new data) and `verify` (check them) on a unix socket; `ctl` sends it one
// request. The digests live in the guest's memory too, so a guest whose
// memory came back zeroed or shuffled fails its check either way. `burst`
// stresses the guest's memory the way a build does.

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"math/rand/v2"
	"net"
	"os"
	"strings"
	"syscall"
	"time"
)

const (
	mib        = 1 << 20
	holderSock = "/run/soak/holder.sock"
)

type holderRequest struct {
	Op       string  `json:"op"`
	Seed     string  `json:"seed,omitempty"`
	Fraction float64 `json:"fraction,omitempty"`
}

type holderReply struct {
	Rewritten    int    `json:"rewritten,omitempty"`
	Chunks       int    `json:"chunks,omitempty"`
	BadChunks    int    `json:"bad_chunks"`
	ZeroedChunks int    `json:"zeroed_chunks"`
	FirstBad     []int  `json:"first_bad,omitempty"`
	ShmOK        bool   `json:"shm_ok"`
	BootID       string `json:"boot_id,omitempty"`
	PID          int    `json:"pid,omitempty"`
	Error        string `json:"error,omitempty"`
}

type holder struct {
	buf     []byte
	digests [][32]byte
	zero    [32]byte
	shmPath string
	shmSum  [32]byte
	bootID  string
}

func newHolder(sizeMiB int, shmPath string) *holder {
	return &holder{
		buf: make([]byte, sizeMiB*mib), digests: make([][32]byte, sizeMiB),
		zero: sha256.Sum256(make([]byte, mib)), shmPath: shmPath,
	}
}

// chunk is the content of chunk i for seed: random, so a page of it never
// matches a page of another chunk or seed.
func chunk(seed string, i int, dst []byte) {
	key := sha256.Sum256(fmt.Appendf(nil, "%s:%d", seed, i))
	_, _ = rand.NewChaCha8(key).Read(dst)
}

// fill rewrites a fraction of the buffer's chunks, all of them the first
// time, and the whole /dev/shm file, with data of seed.
func (h *holder) fill(seed string, fraction float64) (holderReply, error) {
	n := len(h.digests)
	picks := make([]int, n)
	for i := range picks {
		picks[i] = i
	}
	if fraction > 0 && fraction < 1 && h.digests[0] != ([32]byte{}) {
		s := sha256.Sum256([]byte(seed))
		r := rand.New(rand.NewPCG(binary.LittleEndian.Uint64(s[:8]), binary.LittleEndian.Uint64(s[8:16])))
		r.Shuffle(n, func(a, b int) { picks[a], picks[b] = picks[b], picks[a] })
		picks = picks[:max(1, int(float64(n)*fraction))]
	}
	for _, i := range picks {
		c := h.buf[i*mib : (i+1)*mib]
		chunk(seed, i, c)
		h.digests[i] = sha256.Sum256(c)
	}
	tmp := h.shmPath + ".tmp"
	f, err := os.Create(tmp)
	if err != nil {
		return holderReply{}, err
	}
	sum, data := sha256.New(), make([]byte, mib)
	for i := range max(1, n/4) {
		chunk("shm-"+seed, i, data)
		sum.Write(data)
		if _, err := f.Write(data); err != nil {
			f.Close()
			return holderReply{}, err
		}
	}
	if err := f.Close(); err != nil {
		return holderReply{}, err
	}
	if err := os.Rename(tmp, h.shmPath); err != nil {
		return holderReply{}, err
	}
	copy(h.shmSum[:], sum.Sum(nil))
	return holderReply{Rewritten: len(picks)}, nil
}

func (h *holder) verify() holderReply {
	out := holderReply{Chunks: len(h.digests)}
	for i, want := range h.digests {
		got := sha256.Sum256(h.buf[i*mib : (i+1)*mib])
		if got == want {
			continue
		}
		out.BadChunks++
		if got == h.zero {
			out.ZeroedChunks++
		}
		if len(out.FirstBad) < 8 {
			out.FirstBad = append(out.FirstBad, i)
		}
	}
	if f, err := os.Open(h.shmPath); err == nil {
		sum := sha256.New()
		_, err = io.Copy(sum, f)
		f.Close()
		out.ShmOK = err == nil && [32]byte(sum.Sum(nil)) == h.shmSum
	}
	return out
}

func (h *holder) serve(conn net.Conn) {
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(5 * time.Minute))
	var req holderRequest
	var reply holderReply
	err := json.NewDecoder(conn).Decode(&req)
	if err == nil {
		switch req.Op {
		case "fill":
			reply, err = h.fill(req.Seed, req.Fraction)
		case "verify":
			reply = h.verify()
		default:
			err = fmt.Errorf("unknown op %q", req.Op)
		}
	}
	if err != nil {
		reply.Error = err.Error()
	}
	reply.BootID, reply.PID = h.bootID, os.Getpid()
	_ = json.NewEncoder(conn).Encode(reply)
}

func hold(args []string) error {
	fs := flag.NewFlagSet("hold", flag.ExitOnError)
	sizeMiB := fs.Int("mb", 256, "buffer size in MiB")
	sock := fs.String("sock", holderSock, "socket to answer on")
	_ = fs.Parse(args)
	// A burst the guest cannot hold is OOM-killed, never the checked memory.
	_ = os.WriteFile("/proc/self/oom_score_adj", []byte("-1000"), 0)
	h := newHolder(*sizeMiB, "/dev/shm/soak.bin")
	if id, err := os.ReadFile("/proc/sys/kernel/random/boot_id"); err == nil {
		h.bootID = strings.TrimSpace(string(id))
	}
	if _, err := h.fill("initial", 1); err != nil {
		return err
	}
	_ = os.Remove(*sock)
	l, err := net.Listen("unix", *sock)
	if err != nil {
		return err
	}
	for {
		conn, err := l.Accept()
		if err != nil {
			return err
		}
		h.serve(conn)
	}
}

func ctl(args []string) error {
	if len(args) != 1 {
		return errors.New("usage: sandbox-soak ctl '<request json>'")
	}
	conn, err := net.DialTimeout("unix", holderSock, 10*time.Second)
	if err != nil {
		return err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(5 * time.Minute))
	if _, err := conn.Write([]byte(args[0] + "\n")); err != nil {
		return err
	}
	_, err = io.Copy(os.Stdout, conn)
	return err
}

// burst maps memory in 256 KiB anonymous mappings at a build's pace, touches
// every page, unmaps every other one and holds the rest, so the guest's free
// memory ends up scattered between held pages: what free page reporting and
// the balloon's re-inflation then work through. It churns the page cache
// through /workspace too.
func burst(args []string) error {
	fs := flag.NewFlagSet("burst", flag.ExitOnError)
	sizeMiB := fs.Int("mb", 4096, "MiB to map")
	holdFor := fs.Duration("hold", 20*time.Second, "how long to hold what stays mapped")
	rate := fs.Float64("rate", 256, "MiB/s the burst grows at")
	_ = fs.Parse(args)
	const piece = 256 << 10
	var pieces [][]byte
	start := time.Now()
	for i := range *sizeMiB * 4 {
		if ahead := time.Duration(float64(i)/4 / *rate * float64(time.Second)) - time.Since(start); ahead > 0 {
			time.Sleep(ahead)
		}
		m, err := syscall.Mmap(-1, 0, piece, syscall.PROT_READ|syscall.PROT_WRITE, syscall.MAP_PRIVATE|syscall.MAP_ANON)
		if err != nil {
			fmt.Printf("burst stopped at %d MiB: %v\n", i/4, err)
			break
		}
		for off := 0; off < piece; off += 4096 {
			m[off] = 0x5a
		}
		pieces = append(pieces, m)
	}
	for i := 0; i < len(pieces); i += 2 {
		_ = syscall.Munmap(pieces[i])
	}
	if err := churnCache("/workspace/soak-burst", max(1, *sizeMiB/8)); err != nil {
		return err
	}
	time.Sleep(*holdFor)
	fmt.Printf("burst %d MiB, held %d MiB\n", len(pieces)/4, len(pieces)/8)
	return nil
}

func churnCache(path string, sizeMiB int) error {
	f, err := os.Create(path)
	if err != nil {
		return err
	}
	defer os.Remove(path)
	data := make([]byte, mib)
	for i := range sizeMiB {
		chunk("cache", i, data)
		if _, err := f.Write(data); err != nil {
			f.Close()
			return err
		}
	}
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		f.Close()
		return err
	}
	_, err = io.Copy(io.Discard, f)
	f.Close()
	return err
}
