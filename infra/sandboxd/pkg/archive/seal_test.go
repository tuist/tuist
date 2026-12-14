package archive

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"path/filepath"
	"testing"

	"github.com/klauspost/compress/zstd"
)

func testKey(b byte) []byte { return bytes.Repeat([]byte{b}, 32) }

func newTestSeal(t testing.TB, key []byte, id string) *Seal {
	t.Helper()
	seal, err := NewSeal(key, id)
	if err != nil {
		t.Fatal(err)
	}
	return seal
}

// sealedWarmArchive is warmArchive with the memory chunks and the disk stream
// sealed, the way an archive with a key would be written.
func sealedWarmArchive(t *testing.T, mem []byte, seal *Seal) ([]byte, int64, string, map[string][]byte) {
	t.Helper()
	dir := t.TempDir()
	memFile := writeSparse(t, filepath.Join(dir, "mem"), int64(len(mem)), map[int64][]byte{0: mem})
	var object bytes.Buffer
	object.WriteString("prefix the uploader already sent")
	index, _, err := WriteChunksSealed(&object, int64(object.Len()), memFile, seal)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, MemoryIndexName), index.Marshal(), 0o644); err != nil {
		t.Fatal(err)
	}
	tail := int64(object.Len())
	files := map[string][]byte{"snapshot": []byte("vm state"), "rootfs.ext4": []byte("TUIST_COMMAND_OUTPUT secret=hunter2")}
	var sources []Source
	for name, data := range files {
		sources = append(sources, Source{Name: name, File: writeSparse(t, filepath.Join(dir, name), int64(len(data)), map[int64][]byte{0: data})})
	}
	indexFile, _ := os.Open(filepath.Join(dir, MemoryIndexName))
	defer indexFile.Close()
	sources = append(sources, Source{Name: MemoryIndexName, File: indexFile})
	hash := sha256.New()
	sealed := seal.Writer(io.MultiWriter(&object, hash))
	if _, err := Write(sealed, Header{Template: "default", Memory: &MemoryHeader{Size: int64(len(mem)), Compat: "c1"}}, sources); err != nil {
		t.Fatal(err)
	}
	if err := sealed.Close(); err != nil {
		t.Fatal(err)
	}
	return object.Bytes(), tail, hex.EncodeToString(hash.Sum(nil)), files
}

func TestSealedArchiveRestoresAndHoldsNoPlaintext(t *testing.T) {
	mem := testMemory()
	// The compressible chunk would show up verbatim in an unsealed object.
	copy(mem[2*MemoryChunkSize:], []byte("MEMORY_PLAINTEXT_MARKER"))
	seal := newTestSeal(t, testKey(7), "sandbox-archives/42/abc")
	object, tail, tailSum, files := sealedWarmArchive(t, mem, seal)

	for _, marker := range []string{"MEMORY_PLAINTEXT_MARKER", "hunter2", "pagepagepagepage", magic} {
		if bytes.Contains(object, []byte(marker)) {
			t.Fatalf("the sealed object holds %q in plaintext", marker)
		}
	}

	server := serve(t, object)
	limits := map[string]int64{"snapshot": 1 << 20, "rootfs.ext4": 1 << 20, MemoryIndexName: MaxMemoryIndexBytes(int64(len(mem)))}
	dir := t.TempDir()
	var header Header
	err := DownloadRange(context.Background(), server.Client(), server.URL, tail, int64(len(object))-tail, tailSum, func(r io.Reader) error {
		var err error
		header, err = Extract(seal.Reader(r), dir, limits)
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	if header.Memory == nil || header.Memory.Size != int64(len(mem)) {
		t.Fatalf("header %+v", header)
	}
	for name, want := range files {
		if got, _ := os.ReadFile(filepath.Join(dir, name)); !bytes.Equal(got, want) {
			t.Fatalf("%s extracted as %q", name, got)
		}
	}
	data, _ := os.ReadFile(filepath.Join(dir, MemoryIndexName))
	index, err := ParseMemoryIndex(data, tail)
	if err != nil {
		t.Fatal(err)
	}
	remote, err := NewRemoteMemorySealed(server.Client(), server.URL, index, seal)
	if err != nil {
		t.Fatal(err)
	}
	defer remote.Close()
	for i := range index.Chunks {
		chunk, err := remote.Chunk(context.Background(), i)
		if err != nil {
			t.Fatalf("chunk %d: %v", i, err)
		}
		start := i * MemoryChunkSize
		want := mem[start:min(start+MemoryChunkSize, len(mem))]
		if (i == 1 || i == 3) != (chunk == nil) || (chunk != nil && !bytes.Equal(chunk, want)) {
			t.Fatalf("chunk %d does not read back", i)
		}
	}

	// The same bytes under another key, or presented as another archive
	// (another account's object copied over this one), do not open.
	for name, other := range map[string]*Seal{
		"another key":        newTestSeal(t, testKey(8), "sandbox-archives/42/abc"),
		"another archive ID": newTestSeal(t, testKey(7), "sandbox-archives/43/abc"),
	} {
		if _, err := Extract(other.Reader(bytes.NewReader(object[tail:])), t.TempDir(), limits); !errors.Is(err, ErrInvalid) {
			t.Fatalf("%s: the disk stream answered %v", name, err)
		}
		wrong, _ := NewRemoteMemorySealed(server.Client(), server.URL, index, other)
		if _, err := wrong.Chunk(context.Background(), 0); !errors.Is(err, ErrInvalid) {
			t.Fatalf("%s: a chunk answered %v", name, err)
		}
		wrong.Close()
	}
	// An unsealed reader refuses the chunks instead of decoding ciphertext.
	plain, _ := NewRemoteMemory(server.Client(), server.URL, index)
	defer plain.Close()
	if _, err := plain.Chunk(context.Background(), 0); !errors.Is(err, ErrInvalid) {
		t.Fatalf("an unsealed read of a sealed chunk answered %v", err)
	}
}

func sealStream(t *testing.T, seal *Seal, plain []byte) []byte {
	t.Helper()
	var out bytes.Buffer
	w := seal.Writer(&out)
	// Uneven writes, so segments never line up with them.
	for rest := plain; len(rest) > 0; {
		n := min(len(rest), 300_007)
		if _, err := w.Write(rest[:n]); err != nil {
			t.Fatal(err)
		}
		rest = rest[n:]
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func TestSealedStreamRefusesTruncationReorderingAndExtension(t *testing.T) {
	seal := newTestSeal(t, testKey(1), "id")
	segment := sealSegment + seal.stream.Overhead()
	for _, size := range []int{0, 1, sealSegment, 2 * sealSegment, 2*sealSegment + 12345} {
		plain := make([]byte, size)
		rand.Read(plain)
		sealed := sealStream(t, seal, plain)
		got, err := io.ReadAll(seal.Reader(bytes.NewReader(sealed)))
		if err != nil || !bytes.Equal(got, plain) {
			t.Fatalf("%d bytes: read back %d bytes, %v", size, len(got), err)
		}

		broken := map[string][]byte{
			"extended":      append(bytes.Clone(sealed), 0),
			"cut by a byte": sealed[:len(sealed)-1],
			"magic only":    sealed[:len(sealMagic)],
		}
		if size > sealSegment {
			// Cut right after a whole segment: each segment opens on its
			// own, so only the last-segment flag tells this apart.
			broken["cut at a segment boundary"] = sealed[:len(sealMagic)+segment]
		}
		if size >= 2*sealSegment {
			swapped := bytes.Clone(sealed)
			first := swapped[len(sealMagic) : len(sealMagic)+segment]
			second := swapped[len(sealMagic)+segment : len(sealMagic)+2*segment]
			tmp := bytes.Clone(first)
			copy(first, second)
			copy(second, tmp)
			broken["two segments swapped"] = swapped
		}
		for name, data := range broken {
			if _, err := io.ReadAll(seal.Reader(bytes.NewReader(data))); !errors.Is(err, ErrInvalid) {
				t.Fatalf("%d bytes, %s: answered %v", size, name, err)
			}
		}
	}
	if _, err := io.ReadAll(seal.Reader(bytes.NewReader([]byte("SBXARC1\n plain archive")))); !errors.Is(err, ErrInvalid) {
		t.Fatalf("an unsealed stream answered %v", err)
	}
	if _, err := NewSeal(make([]byte, 16), "id"); err == nil {
		t.Fatal("a 16-byte key was accepted")
	}
}

// benchmarkChunk is a 2 MiB memory chunk as a guest's page cache leaves it:
// half incompressible, half repetitive.
func benchmarkChunk(b *testing.B) []byte {
	chunk := make([]byte, MemoryChunkSize)
	rand.Read(chunk[:MemoryChunkSize/2])
	copy(chunk[MemoryChunkSize/2:], bytes.Repeat([]byte("page cache text "), MemoryChunkSize/32))
	enc, _ := zstd.NewWriter(nil, zstd.WithEncoderLevel(zstd.SpeedFastest), zstd.WithEncoderConcurrency(1))
	defer enc.Close()
	return enc.EncodeAll(chunk, nil)
}

// What a warm restore adds per fetched chunk (open) against what it already
// pays (zstd decode); compare both with the 63 to 144 ms a chunk's ranged
// GET takes in production.
func BenchmarkChunkOpen(b *testing.B) {
	frame := benchmarkChunk(b)
	seal := newTestSeal(b, testKey(3), "bench")
	sealed := seal.sealChunk(nil, 4096, frame)
	buf := make([]byte, len(sealed))
	b.SetBytes(MemoryChunkSize)
	for b.Loop() {
		copy(buf, sealed)
		if _, err := seal.openChunk(4096, buf); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkChunkDecode(b *testing.B) {
	frame := benchmarkChunk(b)
	dec, _ := zstd.NewReader(nil, zstd.WithDecoderConcurrency(1))
	defer dec.Close()
	out := make([]byte, 0, MemoryChunkSize)
	b.SetBytes(MemoryChunkSize)
	for b.Loop() {
		if _, err := dec.DecodeAll(frame, out[:0]); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkStreamOpen(b *testing.B) {
	plain := make([]byte, 64<<20)
	rand.Read(plain)
	seal := newTestSeal(b, testKey(4), "bench")
	var sealed bytes.Buffer
	w := seal.Writer(&sealed)
	w.Write(plain)
	w.Close()
	b.SetBytes(int64(len(plain)))
	for b.Loop() {
		if _, err := io.Copy(io.Discard, seal.Reader(bytes.NewReader(sealed.Bytes()))); err != nil {
			b.Fatal(err)
		}
	}
}
