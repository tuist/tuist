package main

import (
	"bytes"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"testing"
)

func TestHolderCatchesCorruptionAndZeroedPages(t *testing.T) {
	h := newHolder(8, filepath.Join(t.TempDir(), "shm.bin"))
	if _, err := h.fill("a", 1); err != nil {
		t.Fatal(err)
	}
	// A partial rewrite keeps the chunks it did not pick, so the check must
	// hold the new digests for some chunks and the old ones for the rest.
	if got, err := h.fill("b", 0.5); err != nil || got.Rewritten != 4 {
		t.Fatalf("fill = %+v, %v; want 4 rewritten", got, err)
	}
	if got := h.verify(); got.BadChunks != 0 || !got.ShmOK {
		t.Fatalf("intact memory: %+v", got)
	}

	h.buf[3*mib+4096] ^= 1                 // one bit in chunk 3
	clear(h.buf[6*mib+8192 : 6*mib+12288]) // one page in chunk 6
	clear(h.buf[7*mib : 8*mib])            // all of chunk 7
	got := h.verify()
	if got.BadChunks != 3 || got.ZeroedChunks != 1 || !slices.Equal(got.FirstBad, []int{3, 6, 7}) {
		t.Fatalf("verify = %+v; want chunks 3, 6 and 7 bad, 7 zeroed", got)
	}

	data, err := os.ReadFile(h.shmPath)
	if err != nil {
		t.Fatal(err)
	}
	data[len(data)-1] ^= 1
	if err := os.WriteFile(h.shmPath, data, 0o644); err != nil {
		t.Fatal(err)
	}
	if h.verify().ShmOK {
		t.Fatal("a changed shm file passed")
	}
}

func TestStoreServesRangesAcrossParts(t *testing.T) {
	srv := httptest.NewServer(store{root: t.TempDir()})
	defer srv.Close()
	// Parts arrive out of order and part 10 sorts before 2 as a string.
	var want []byte
	parts := map[int][]byte{}
	for n := 1; n <= 10; n++ {
		parts[n] = bytes.Repeat([]byte{byte('a' + n)}, 100+n)
		want = append(want, parts[n]...)
	}
	for _, n := range []int{10, 3, 1, 2, 9, 4, 5, 8, 6, 7} {
		req, _ := http.NewRequest(http.MethodPut, srv.URL+"/obj-1?partNumber="+strconv.Itoa(n), bytes.NewReader(parts[n]))
		resp, err := http.DefaultClient.Do(req)
		if err != nil || resp.StatusCode != http.StatusOK || resp.Header.Get("ETag") == "" {
			t.Fatalf("PUT part %d: %v %v", n, err, resp)
		}
		resp.Body.Close()
	}
	get := func(rng string) []byte {
		req, _ := http.NewRequest(http.MethodGet, srv.URL+"/obj-1", nil)
		if rng != "" {
			req.Header.Set("Range", rng)
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		body, _ := io.ReadAll(resp.Body)
		return body
	}
	if !bytes.Equal(get(""), want) {
		t.Fatal("whole object differs")
	}
	// From inside part 2 to inside part 5.
	if got := get("bytes=150-500"); !bytes.Equal(got, want[150:501]) {
		t.Fatalf("range differs: %q", got)
	}
	if got := get("bytes=-7"); !bytes.Equal(got, want[len(want)-7:]) {
		t.Fatalf("suffix range differs: %q", got)
	}
}

func TestCheckIDRefusesWhatTheServerWouldDelete(t *testing.T) {
	for _, id := range []string{
		"soak-r1-00000000-0", // 18
		"soak-0",
	} {
		if err := checkID(id); err != nil {
			t.Errorf("checkID(%q) = %v", id, err)
		}
	}
	for _, id := range []string{
		"soak-run-12345-0",                     // 16 bytes casts to a UUID
		"soak-00000000000-0000-0000-0000000-0", // 36
		"../x",
	} {
		if err := checkID(id); err == nil {
			t.Errorf("checkID(%q) accepted", id)
		}
	}
}

func TestSandboxIDsGetTheirOwnNetworkNamespaces(t *testing.T) {
	c, err := parseConfig([]string{"-admin", "http://a", "-metrics", "http://m", "-prefix", "soak-202612031744",
		"-store-dir", "/s", "-control-dir", "/c", "-sandboxes", "12"})
	if err != nil {
		t.Fatal(err)
	}
	// The daemon's netns name keeps 12 characters of the id.
	seen := map[string]string{}
	for i := range c.sandboxes {
		id := sandboxID(c.prefix, i)
		if other, ok := seen[id[:12]]; ok {
			t.Fatalf("%q and %q share a network namespace", other, id)
		}
		seen[id[:12]] = id
	}
}
