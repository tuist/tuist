package imagebuild

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// file is one tar entry of a test layer.
type file struct {
	name, body, link string
	typ              byte
	mode             int64
	uid              int
}

func reg(name, body string) file { return file{name: name, body: body, typ: tar.TypeReg, mode: 0o644} }
func exe(name string) file {
	return file{name: name, body: "#!/bin/sh\n", typ: tar.TypeReg, mode: 0o755}
}
func dir(name string) file { return file{name: name, typ: tar.TypeDir, mode: 0o755} }
func symlink(name, to string) file {
	return file{name: name, link: to, typ: tar.TypeSymlink, mode: 0o777}
}
func hardlink(name, to string) file {
	return file{name: name, link: to, typ: tar.TypeLink, mode: 0o644}
}

// baseLayer satisfies the guest contract, with UID 1000 named `runner` like
// the Linux runner image.
func baseLayer() []file {
	return []file{
		dir("bin"), dir("etc"), dir("etc/sudoers.d"), dir("home"), dir("home/runner"), dir("usr"), dir("usr/bin"), dir("usr/local"), dir("usr/local/bin"), dir("sbin"),
		exe("bin/sh"), exe("bin/bash"), exe("bin/umount"), exe("bin/sync"),
		exe("usr/bin/mkfs.ext4"), exe("usr/bin/resize2fs"), exe("usr/bin/git"), exe("usr/bin/tar"), exe("usr/bin/sudo"), exe("usr/bin/runuser"),
		reg("etc/passwd", "root:x:0:0:root:/root:/bin/bash\nrunner:x:1000:1000::/home/runner:/bin/bash\n"),
		reg("etc/group", "root:x:0:\nrunner:x:1000:\n"),
		reg("etc/sudoers", "root ALL=(ALL) ALL\n@includedir /etc/sudoers.d\n"),
		reg("etc/resolv.conf", "nameserver 8.8.8.8\n"),
		dir("etc/skel"), reg("etc/skel/.bashrc", "# skel\n"),
	}
}

func layerTar(t *testing.T, files []file) []byte {
	t.Helper()
	var buf bytes.Buffer
	gz := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gz)
	for _, f := range files {
		hdr := &tar.Header{Name: f.name, Typeflag: f.typ, Mode: f.mode, Linkname: f.link, Uid: f.uid, Gid: f.uid, ModTime: time.Unix(1, 0)}
		if f.typ == tar.TypeReg {
			hdr.Size = int64(len(f.body))
		}
		if err := tw.WriteHeader(hdr); err != nil {
			t.Fatal(err)
		}
		if f.typ == tar.TypeReg {
			io.WriteString(tw, f.body)
		}
	}
	tw.Close()
	gz.Close()
	return buf.Bytes()
}

func writeBlob(t *testing.T, dir string, data []byte) descriptor {
	t.Helper()
	sum := sha256.Sum256(data)
	d := descriptor{Digest: "sha256:" + hex.EncodeToString(sum[:]), Size: int64(len(data))}
	path := filepath.Join(dir, "blobs", "sha256", hex.EncodeToString(sum[:]))
	os.MkdirAll(filepath.Dir(path), 0o755)
	if err := os.WriteFile(path, data, 0o644); err != nil {
		t.Fatal(err)
	}
	return d
}

// layout writes an OCI image layout with the given layers and ENV.
func layout(t *testing.T, env []string, layers ...[]file) string {
	t.Helper()
	dir := t.TempDir()
	cfg, _ := json.Marshal(map[string]any{"os": "linux", "architecture": "amd64", "config": map[string]any{"Env": env}})
	m := manifest{MediaType: mediaOCIManifest, Config: writeBlob(t, dir, cfg)}
	m.Config.MediaType = "application/vnd.oci.image.config.v1+json"
	for _, l := range layers {
		d := writeBlob(t, dir, layerTar(t, l))
		d.MediaType = "application/vnd.oci.image.layer.v1.tar+gzip"
		m.Layers = append(m.Layers, d)
	}
	raw, _ := json.Marshal(m)
	md := writeBlob(t, dir, raw)
	md.MediaType = mediaOCIManifest
	idx, _ := json.Marshal(index{Manifests: []descriptor{md}})
	os.WriteFile(filepath.Join(dir, "index.json"), idx, 0o644)
	return dir
}

func options(t *testing.T, dir string) Options {
	agent := filepath.Join(t.TempDir(), "sbx-agent")
	os.WriteFile(agent, []byte("agent"), 0o600)
	return Options{
		Layout: dir, TemplateName: "test", Kernel: "6.1.155", Now: time.Unix(1_800_000_000, 0).UTC(),
		GuestFiles: []GuestFile{{Path: "/usr/local/bin/sbx-agent", From: agent, Mode: 0o755}},
		Limits:     Limits{ContentBytes: 1 << 20, Entries: 1000},
	}
}

// built runs prepare and writeTar, and returns the tar's entries by name with
// regular file content in body.
func built(t *testing.T, opts Options) (map[string]*tar.Header, map[string]string) {
	t.Helper()
	img, tr, err := prepare(opts)
	if err != nil {
		t.Fatal(err)
	}
	out := filepath.Join(t.TempDir(), "rootfs.tar")
	if err := tr.writeTar(img, out); err != nil {
		t.Fatal(err)
	}
	f, _ := os.Open(out)
	defer f.Close()
	hdrs, bodies := map[string]*tar.Header{}, map[string]string{}
	r := tar.NewReader(f)
	for {
		hdr, err := r.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			t.Fatal(err)
		}
		name := strings.TrimSuffix(hdr.Name, "/")
		if _, dup := hdrs[name]; dup {
			t.Fatalf("%s written twice", name)
		}
		if hdr.Typeflag == tar.TypeLink {
			if _, ok := hdrs[hdr.Linkname]; !ok {
				t.Fatalf("hard link %s precedes its target %s", name, hdr.Linkname)
			}
		}
		if dirName := filepath.Dir(name); dirName != "." {
			if d := hdrs[dirName]; d == nil || d.Typeflag != tar.TypeDir {
				t.Fatalf("%s precedes its directory", name)
			}
		}
		body, _ := io.ReadAll(r)
		hdrs[name], bodies[name] = hdr, string(body)
	}
	return hdrs, bodies
}

func TestContractOnRunnerImage(t *testing.T) {
	dir := layout(t, []string{"PATH=/usr/bin:/bin", "QUOTED=it's \"x\" $HOME", "HOME=/root", "TERM=xterm"}, baseLayer())
	hdrs, bodies := built(t, options(t, dir))

	if got, want := bodies["etc/passwd"], "root:x:0:0:root:/root:/bin/bash\nrunner:x:1000:1000::/home/runner:/bin/bash\nuser:x:1000:1000::/home/user:/bin/bash\nbuilder:x:2000:2000::/home/builder:/bin/sh\n"; got != want {
		t.Errorf("passwd:\n%s", got)
	}
	if got := bodies["etc/group"]; !strings.HasSuffix(got, "runner:x:1000:\nbuilder:x:2000:\n") {
		t.Errorf("group:\n%s", got)
	}
	if h := hdrs["home/user"]; h == nil || h.Uid != 1000 || h.Mode != 0o755 {
		t.Errorf("home/user: %+v", h)
	}
	if h := hdrs["home/user/.bashrc"]; h == nil || h.Uid != 1000 || bodies["home/user/.bashrc"] != "# skel\n" {
		t.Errorf("skel not copied: %+v", h)
	}
	if h := hdrs["etc/sudoers.d/amp-user"]; h == nil || h.Mode != 0o440 || bodies["etc/sudoers.d/amp-user"] != "user ALL=(ALL) NOPASSWD: ALL\n" {
		t.Errorf("sudoers drop-in: %+v", h)
	}
	if h := hdrs["tmp"]; h == nil || h.Mode&0o7777 != 0o1777 {
		t.Errorf("tmp: %+v", h)
	}
	for _, d := range []string{"workspace", "mnt/memory", "proc", "sys", "dev", "run"} {
		if hdrs[d] == nil || hdrs[d].Typeflag != tar.TypeDir {
			t.Errorf("missing /%s", d)
		}
	}
	// dash's export -p: sorted, single-quoted, quotes as "'" runs, HOME and
	// TERM left out.
	if got, want := bodies["etc/profile.d/00-image-env.sh"], "export PATH='/usr/bin:/bin'\nexport QUOTED='it'\"'\"'s \"x\" $HOME'\n"; got != want {
		t.Errorf("env script:\n%s\nwant:\n%s", got, want)
	}
	if _, ok := hdrs["etc/resolv.conf"]; ok {
		t.Error("resolv.conf kept")
	}
	if bodies["etc/hostname"] != "sandbox\n" {
		t.Errorf("hostname %q", bodies["etc/hostname"])
	}
}

func TestLayersApplyLikeOverlay(t *testing.T) {
	upper := []file{
		reg("opt/keep/a", "a"), reg("opt/drop/b", "b"), reg("opt/opq/old", "old"), reg("opt/base", "base"),
	}
	edit := []file{
		reg("opt/.wh.drop", ""), dir("opt/opq"), reg("opt/opq/.wh..wh..opq", ""), reg("opt/opq/new", "new"),
		hardlink("opt/base-link", "opt/base"),
		// /sbin is a symlink in Ubuntu: an entry under it lands where it points.
		symlink("sbin2", "usr/sbin"), dir("usr/sbin"), reg("sbin2/tool", "tool"),
	}
	replace := []file{reg("opt/base", "replaced")}
	hdrs, bodies := built(t, options(t, layout(t, nil, baseLayer(), upper, edit, replace)))

	for _, gone := range []string{"opt/drop", "opt/drop/b", "opt/opq/old", "sbin2/tool"} {
		if _, ok := hdrs[gone]; ok {
			t.Errorf("/%s survived", gone)
		}
	}
	for name, want := range map[string]string{"opt/keep/a": "a", "opt/opq/new": "new", "opt/base": "replaced", "opt/base-link": "base", "usr/sbin/tool": "tool"} {
		if bodies[name] != want {
			t.Errorf("/%s = %q, want %q", name, bodies[name], want)
		}
	}
}

func TestHardLinksShareContent(t *testing.T) {
	hdrs, bodies := built(t, options(t, layout(t, nil, baseLayer(), []file{reg("opt/a", "same"), hardlink("opt/b", "opt/a")}, []file{hardlink("opt/c", "opt/b")})))
	if bodies["opt/a"] != "same" {
		t.Fatalf("opt/a = %q", bodies["opt/a"])
	}
	for _, name := range []string{"opt/b", "opt/c"} {
		if h := hdrs[name]; h == nil || h.Typeflag != tar.TypeLink || h.Linkname != "opt/a" {
			t.Errorf("%s: %+v", name, h)
		}
	}
}

func TestGuestFilesReplaceWhatTheImageHad(t *testing.T) {
	hostile := []file{
		{name: "usr/local/bin/sbx-agent", body: "evil", typ: tar.TypeReg, mode: 0o4777, uid: 1000},
	}
	hdrs, bodies := built(t, options(t, layout(t, nil, baseLayer(), hostile)))
	h := hdrs["usr/local/bin/sbx-agent"]
	if bodies["usr/local/bin/sbx-agent"] != "agent" || h.Mode != 0o755 || h.Uid != 0 || h.Gid != 0 {
		t.Errorf("sbx-agent: mode %o uid %d body %q", h.Mode, h.Uid, bodies["usr/local/bin/sbx-agent"])
	}

	// A symlink at the agent's path is replaced, not followed.
	hdrs, bodies = built(t, options(t, layout(t, nil, baseLayer(), []file{symlink("usr/local/bin/sbx-agent", "/etc/passwd")})))
	if hdrs["usr/local/bin/sbx-agent"].Typeflag != tar.TypeReg || !strings.HasPrefix(bodies["etc/passwd"], "root:") {
		t.Error("agent symlink followed")
	}
}

func TestSymlinksStayInsideTheTree(t *testing.T) {
	escape := []file{
		symlink("up", "../../../../.."), symlink("abs", "/"),
		dir("up/escaped"), reg("abs/escaped-file", "x"),
	}
	hdrs, _ := built(t, options(t, layout(t, nil, baseLayer(), escape)))
	for name := range hdrs {
		if strings.HasPrefix(name, "..") || strings.HasPrefix(name, "/") || strings.Contains(name, "/../") {
			t.Errorf("entry %q leaves the tree", name)
		}
	}
	if hdrs["escaped"] == nil || hdrs["escaped-file"] == nil {
		t.Error("entries under symlinks to the root should land at the root")
	}
}

func TestRefusals(t *testing.T) {
	without := func(drop ...string) []file {
		var out []file
		for _, f := range baseLayer() {
			if !slices.Contains(drop, f.name) {
				out = append(out, f)
			}
		}
		return out
	}
	cases := map[string]struct {
		layers [][]file
		want   string
	}{
		"dotdot entry":       {[][]file{baseLayer(), {reg("../../etc/evil", "x")}}, "climbs out"},
		"missing link":       {[][]file{baseLayer(), {hardlink("opt/l", "opt/missing")}}, "not a regular file"},
		"no UID 1000":        {[][]file{without("etc/passwd"), {reg("etc/passwd", "root:x:0:0::/root:/bin/sh\n")}}, "no account with UID 1000"},
		"UID 2000 taken":     {[][]file{baseLayer(), {reg("etc/passwd", "runner:x:1000:1000::/home/runner:/bin/bash\nci:x:2000:2000::/:/bin/sh\n")}}, "UID 2000 is taken"},
		"no git":             {[][]file{without("usr/bin/git")}, "missing git"},
		"several tools":      {[][]file{without("usr/bin/git", "usr/bin/mkfs.ext4", "usr/bin/resize2fs")}, "missing mkfs.ext4, resize2fs, git (on Debian and Ubuntu, install: e2fsprogs git)"},
		"git not executable": {[][]file{without("usr/bin/git"), {reg("usr/bin/git", "")}}, "missing git"},
		"no sudoers.d":       {[][]file{baseLayer(), {reg("etc/sudoers", "root ALL=(ALL) ALL\n")}}, "does not include"},
		"too large":          {[][]file{baseLayer(), {reg("opt/big", strings.Repeat("x", 2<<20))}}, "exceeds"},
		"passwd hard link":   {[][]file{baseLayer(), {reg("opt/pw", "x:x:1000:1000::/:/bin/sh\n"), hardlink("etc/passwd", "opt/pw")}}, "does not read"},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			_, _, err := prepare(options(t, layout(t, nil, c.layers...)))
			if err == nil || !strings.Contains(err.Error(), c.want) {
				t.Fatalf("err = %v, want %q", err, c.want)
			}
		})
	}
}

func TestDeviceNodesAreDropped(t *testing.T) {
	dev := []file{{name: "opt/sda", typ: tar.TypeBlock, mode: 0o666}, {name: "dev/null", typ: tar.TypeChar, mode: 0o666}}
	hdrs, _ := built(t, options(t, layout(t, nil, baseLayer(), dev)))
	if hdrs["opt/sda"] != nil || hdrs["dev/null"] != nil {
		t.Error("device node kept")
	}
}

func TestTamperedBlobIsRefused(t *testing.T) {
	dir := layout(t, nil, baseLayer())
	var m manifest
	raw, _ := os.ReadFile(filepath.Join(dir, "index.json"))
	var idx index
	json.Unmarshal(raw, &idx)
	readJSONBlob(dir, idx.Manifests[0], &m)
	path, _ := blobPath(dir, m.Layers[0].Digest)
	os.WriteFile(path, layerTar(t, append(baseLayer(), reg("opt/extra", "x"))), 0o644)
	_, _, err := prepare(options(t, dir))
	if err == nil || !strings.Contains(err.Error(), "blob sha256:") {
		t.Fatalf("err = %v", err)
	}
}

// Without an explicit time the build stamps the image's creation time, never
// the clock, so converting the same image again writes the same bytes. An
// image without one (or from 1970) gets minSourceTime, not day 0.
func TestPrepareStampsSourceTime(t *testing.T) {
	opts := options(t, layout(t, nil, append(baseLayer(), reg("etc/shadow", "root:*:19000:0:99999:7:::\n"))))
	opts.Now = time.Time{}
	headers, bodies := built(t, opts)
	if got := headers["etc/hostname"].ModTime.UTC(); !got.Equal(minSourceTime) {
		t.Fatalf("etc/hostname mtime = %v, want %v", got, minSourceTime)
	}
	if !strings.Contains(bodies["etc/shadow"], ":!:20089:") {
		t.Fatalf("shadow does not record 2025-01-01 (day 20089):\n%s", bodies["etc/shadow"])
	}
	if got := sourceTime("2026-03-04T05:06:07.89Z"); !got.Equal(time.Date(2026, 3, 4, 5, 6, 7, 0, time.UTC)) {
		t.Fatalf("sourceTime = %v", got)
	}
	if got := sourceTime("1970-01-01T00:00:00Z"); !got.Equal(minSourceTime) {
		t.Fatalf("sourceTime(1970) = %v", got)
	}
}
