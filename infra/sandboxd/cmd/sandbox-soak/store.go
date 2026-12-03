package main

// The archive store, on the Pod's loopback, which guests cannot reach and
// the Pod's NetworkPolicy does not gate: PUT /<key>?partNumber=N stores a
// part and answers an ETag, GET /<key> serves the parts joined, ranged or
// whole, as validation/objstore.py does for one object. Not S3: no
// signatures, listings or multipart completion.

import (
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

var storeKey = regexp.MustCompile(`^[A-Za-z0-9._-]+$`)

type store struct{ root string }

func (s store) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	key := strings.Trim(r.URL.Path, "/")
	if !storeKey.MatchString(key) || strings.HasPrefix(key, ".") {
		http.Error(w, "bad key", http.StatusBadRequest)
		return
	}
	dir := filepath.Join(s.root, key)
	switch r.Method {
	case http.MethodPut:
		number, err := strconv.Atoi(r.URL.Query().Get("partNumber"))
		if err != nil || number < 1 {
			http.Error(w, "bad partNumber", http.StatusBadRequest)
			return
		}
		if err := s.put(dir, number, r.Body); err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		w.Header().Set("ETag", `"etag-`+strconv.Itoa(number)+`"`)
	case http.MethodGet, http.MethodHead:
		object, size, closeAll, err := s.open(dir)
		if err != nil {
			http.Error(w, err.Error(), http.StatusNotFound)
			return
		}
		defer closeAll()
		http.ServeContent(w, r, "", time.Time{}, io.NewSectionReader(object, 0, size))
	default:
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
	}
}

func (s store) put(dir string, number int, body io.Reader) error {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".part-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if _, err := io.Copy(tmp, body); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), filepath.Join(dir, strconv.Itoa(number)))
}

// open joins the object's parts in part number order.
func (s store) open(dir string) (io.ReaderAt, int64, func(), error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, 0, nil, err
	}
	var numbers []int
	for _, e := range entries {
		if n, err := strconv.Atoi(e.Name()); err == nil {
			numbers = append(numbers, n)
		}
	}
	sort.Ints(numbers)
	var parts parts
	closeAll := func() {
		for _, p := range parts {
			p.f.Close()
		}
	}
	for _, n := range numbers {
		f, err := os.Open(filepath.Join(dir, strconv.Itoa(n)))
		if err != nil {
			closeAll()
			return nil, 0, nil, err
		}
		info, err := f.Stat()
		if err != nil {
			f.Close()
			closeAll()
			return nil, 0, nil, err
		}
		parts = append(parts, part{f: f, off: parts.size(), size: info.Size()})
	}
	return parts, parts.size(), closeAll, nil
}

type part struct {
	f         *os.File
	off, size int64
}

type parts []part

func (p parts) size() int64 {
	if len(p) == 0 {
		return 0
	}
	return p[len(p)-1].off + p[len(p)-1].size
}

func (p parts) ReadAt(b []byte, off int64) (int, error) {
	read := 0
	for _, part := range p {
		if len(b) == read {
			break
		}
		at := off + int64(read)
		if at < part.off || at >= part.off+part.size {
			continue
		}
		n, err := part.f.ReadAt(b[read:min(len(b), read+int(part.off+part.size-at))], at-part.off)
		read += n
		if err != nil && err != io.EOF {
			return read, err
		}
	}
	if read < len(b) {
		return read, io.EOF
	}
	return read, nil
}
