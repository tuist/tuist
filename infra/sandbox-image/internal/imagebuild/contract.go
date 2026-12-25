package imagebuild

import (
	"archive/tar"
	"fmt"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"
)

// The guest contract (what scripts/guest-contract.sh did inside the image),
// applied to the tree as file edits. Nothing from the image runs: tools are
// checked to exist, and accounts are added by editing passwd, group, shadow
// and gshadow the way useradd and groupadd would.

const (
	agentUID   = 1000
	builderUID = 2000
)

// Paths sandboxd and the server run in every guest: /bin/sh and /bin/bash
// scripts, umount (prepared checkouts), sync (pauses), mkfs.ext4 (workspace
// format), resize2fs (rootfs growth), git and tar (sbx-worker checkouts),
// sudo and runuser for the agent user.
var (
	requiredPaths = []string{"bin/sh", "bin/bash", "bin/umount", "bin/sync"}
	requiredTools = []string{"mkfs.ext4", "resize2fs", "git", "tar", "sudo", "runuser"}
	// The Debian and Ubuntu package that has each of them.
	toolPackages = map[string]string{
		"sh": "dash", "bash": "bash", "umount": "mount", "sync": "coreutils",
		"mkfs.ext4": "e2fsprogs", "resize2fs": "e2fsprogs", "git": "git",
		"tar": "tar", "sudo": "sudo", "runuser": "util-linux",
	}
	toolPath = []string{"usr/local/sbin", "usr/local/bin", "usr/sbin", "usr/bin", "sbin", "bin"}
)

// account is one line of passwd or group, split on colons.
type table struct {
	path  string
	lines [][]string
}

func (t *tree) readTable(path string, required bool) (*table, error) {
	e := t.lookup(path)
	if e == nil || !e.isReg() {
		if required {
			return nil, fmt.Errorf("missing /%s", path)
		}
		return nil, nil
	}
	if e.content == nil && e.hdr.Size > 0 {
		// Only captured files are held in memory; rewriting another would
		// drop its content.
		return nil, fmt.Errorf("/%s was not read", path)
	}
	tbl := &table{path: path}
	for _, line := range strings.Split(strings.TrimRight(string(e.content), "\n"), "\n") {
		if line != "" {
			tbl.lines = append(tbl.lines, strings.Split(line, ":"))
		}
	}
	return tbl, nil
}

func (tbl *table) byName(name string) []string {
	for _, f := range tbl.lines {
		if f[0] == name {
			return f
		}
	}
	return nil
}

// byID finds the first entry whose field i is id, as getent does.
func (tbl *table) byID(i, id int) []string {
	for _, f := range tbl.lines {
		if len(f) > i && f[i] == strconv.Itoa(id) {
			return f
		}
	}
	return nil
}

func (tbl *table) bytes() []byte {
	var b strings.Builder
	for _, f := range tbl.lines {
		b.WriteString(strings.Join(f, ":"))
		b.WriteByte('\n')
	}
	return []byte(b.String())
}

// replaceFile swaps the content of an existing regular file, keeping its
// header, or writes a new root-owned one.
func (t *tree) writeFile(path string, content []byte, mode int64, now time.Time) error {
	resolved, err := t.placeIn(path)
	if err != nil {
		return err
	}
	hdr := &tar.Header{Typeflag: tar.TypeReg, Mode: mode, ModTime: now, Format: tar.FormatPAX}
	if old := t.entries[resolved]; old != nil && old.isReg() {
		*hdr = *old.hdr
		hdr.ModTime = now
	}
	hdr.Size = int64(len(content))
	t.ensureParents(resolved)
	t.put(resolved, &entry{hdr: hdr, layer: -1, content: content})
	return nil
}

// mkdir is `mkdir -p`: each missing directory on the way is created with
// mode and owner, following symlinks inside the tree.
func (t *tree) mkdir(path string, mode int64, uid, gid int, now time.Time) error {
	base := ""
	for _, part := range strings.Split(path, "/") {
		next := part
		if base != "" {
			next = base + "/" + part
		}
		resolved, err := t.resolve(next, true)
		if err != nil {
			return err
		}
		if e := t.entries[resolved]; e != nil {
			if !e.isDir() {
				return fmt.Errorf("/%s exists and is not a directory", next)
			}
		} else {
			t.put(resolved, &entry{layer: -1, hdr: &tar.Header{
				Typeflag: tar.TypeDir, Mode: mode, Uid: uid, Gid: gid, ModTime: now, Format: tar.FormatPAX,
			}})
		}
		base = resolved
	}
	return nil
}

func executable(e *entry) bool { return e != nil && e.isReg() && e.hdr.Mode&0o111 != 0 }

// checkTools fails naming everything the image lacks at once, with the
// packages that have it: customers read this message and fix their image by it.
func (t *tree) checkTools() error {
	var missing, packages []string
	lacks := func(name, tool string) {
		missing = append(missing, name)
		if pkg := toolPackages[tool]; !slices.Contains(packages, pkg) {
			packages = append(packages, pkg)
		}
	}
	for _, p := range requiredPaths {
		if !executable(t.lookup(p)) {
			lacks("/"+p, filepath.Base(p))
		}
	}
	for _, tool := range requiredTools {
		if !slices.ContainsFunc(toolPath, func(dir string) bool { return executable(t.lookup(dir + "/" + tool)) }) {
			lacks(tool, tool)
		}
	}
	if len(missing) == 0 {
		return nil
	}
	return fmt.Errorf("missing %s (on Debian and Ubuntu, install: %s)", strings.Join(missing, ", "), strings.Join(packages, " "))
}

// setting reads a key from /etc/login.defs (whitespace-separated, sep "")
// or /etc/default/useradd (sep "=").
func (t *tree) setting(path, key, sep string) (string, bool) {
	e := t.lookup(path)
	if e == nil || e.content == nil {
		return "", false
	}
	for _, line := range strings.Split(string(e.content), "\n") {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "#") {
			continue
		}
		var k, v string
		if sep == "" {
			fields := strings.Fields(line)
			if len(fields) < 2 {
				continue
			}
			k, v = fields[0], fields[1]
		} else {
			var ok bool
			if k, v, ok = strings.Cut(line, sep); !ok {
				continue
			}
		}
		if strings.TrimSpace(k) == key {
			return strings.Trim(strings.TrimSpace(v), `"`), true
		}
	}
	return "", false
}

func (t *tree) intSetting(key string, def int64) int64 {
	if v, ok := t.setting("etc/login.defs", key, ""); ok {
		if n, err := strconv.ParseInt(v, 10, 64); err == nil {
			return n
		}
	}
	return def
}

// addSubordinateRange gives a new account a range in /etc/subuid or
// /etc/subgid, when the image has the file, as useradd does: the lowest
// SUB_*_COUNT block at or above SUB_*_MIN that no range overlaps.
func (t *tree) addSubordinateRange(tbl *table, name, kind string) {
	if tbl == nil || tbl.byName(name) != nil {
		return
	}
	lo, count := t.intSetting("SUB_"+kind+"_MIN", 100000), t.intSetting("SUB_"+kind+"_COUNT", 65536)
	hi := t.intSetting("SUB_"+kind+"_MAX", 600100000)
	type span struct{ start, end int64 }
	var used []span
	candidates := []int64{lo}
	for _, f := range tbl.lines {
		if len(f) < 3 {
			continue
		}
		s, err1 := strconv.ParseInt(f[1], 10, 64)
		n, err2 := strconv.ParseInt(f[2], 10, 64)
		if err1 == nil && err2 == nil {
			used = append(used, span{s, s + n})
			candidates = append(candidates, s+n)
		}
	}
	sort.Slice(candidates, func(i, j int) bool { return candidates[i] < candidates[j] })
	for _, start := range candidates {
		if start < lo || start+count-1 > hi {
			continue
		}
		free := true
		for _, u := range used {
			if start < u.end && u.start < start+count {
				free = false
				break
			}
		}
		if free {
			tbl.lines = append(tbl.lines, []string{name, strconv.FormatInt(start, 10), strconv.FormatInt(count, 10)})
			return
		}
	}
}

// homeMode is the mode useradd gives a new home: HOME_MODE, or what UMASK
// leaves of 0777.
func (t *tree) homeMode() int64 {
	if v, ok := t.setting("etc/login.defs", "HOME_MODE", ""); ok {
		if m, err := strconv.ParseInt(v, 8, 32); err == nil {
			return m
		}
	}
	umask := int64(0o022)
	if v, ok := t.setting("etc/login.defs", "UMASK", ""); ok {
		if m, err := strconv.ParseInt(v, 8, 32); err == nil {
			umask = m
		}
	}
	return 0o777 &^ umask
}

// createHome adds a home directory owned by uid:gid with /etc/skel copied in,
// as `useradd --create-home` does. An existing directory is left alone.
func (t *tree) createHome(home string, uid, gid int, now time.Time) error {
	if e := t.lookup(home); e != nil {
		if !e.isDir() {
			return fmt.Errorf("/%s exists and is not a directory", home)
		}
		return nil
	}
	if err := t.mkdir(home, t.homeMode(), uid, gid, now); err != nil {
		return err
	}
	home, err := t.resolve(home, true)
	if err != nil {
		return err
	}
	for _, name := range t.sortedNames(func(*entry) bool { return true }) {
		rel, ok := strings.CutPrefix(name, "etc/skel/")
		if !ok {
			continue
		}
		src := t.entries[name]
		hdr := *src.hdr
		hdr.Uid, hdr.Gid = uid, gid
		copied := &entry{hdr: &hdr, layer: -1, content: src.content}
		if src.isReg() && src.content == nil {
			return fmt.Errorf("/etc/skel/%s was not read", rel)
		}
		t.ensureParents(home + "/" + rel)
		t.put(home+"/"+rel, copied)
	}
	return nil
}

func (t *tree) shadowLine(name string, now time.Time) []string {
	days := strconv.FormatInt(now.Unix()/86400, 10)
	get := func(key, def string) string {
		if v, ok := t.setting("etc/login.defs", key, ""); ok {
			return v
		}
		return def
	}
	return []string{name, "!", days, get("PASS_MIN_DAYS", "0"), get("PASS_MAX_DAYS", "99999"), get("PASS_WARN_AGE", "7"), "", "", ""}
}

// applyContract adds the accounts, sudo rule and directories sandboxd and the
// server rely on, and fails naming what the image lacks.
func (t *tree) applyContract(env []string, now time.Time) error {
	if err := t.checkTools(); err != nil {
		return err
	}
	passwd, err := t.readTable("etc/passwd", true)
	if err != nil {
		return err
	}
	group, err := t.readTable("etc/group", true)
	if err != nil {
		return err
	}
	var optional [4]*table
	for i, path := range []string{"etc/shadow", "etc/gshadow", "etc/subuid", "etc/subgid"} {
		if optional[i], err = t.readTable(path, false); err != nil {
			return err
		}
	}
	shadow, gshadow, subuid, subgid := optional[0], optional[1], optional[2], optional[3]

	// The agent user is UID/GID 1000 in every template, the Linux runner
	// image's `runner` too. Amp and sbx-worker name it `user`: an image whose
	// UID 1000 has another name gets `user` as a second name for the account.
	if passwd.byID(2, agentUID) == nil {
		return fmt.Errorf("no account with UID %d (add one with: useradd --create-home --uid %d user)", agentUID, agentUID)
	}
	if group.byID(2, agentUID) == nil {
		return fmt.Errorf("no group with GID %d", agentUID)
	}
	if passwd.byName("user") == nil {
		passwd.lines = append(passwd.lines, []string{"user", "x", "1000", "1000", "", "/home/user", "/bin/bash"})
		if shadow != nil {
			shadow.lines = append(shadow.lines, t.shadowLine("user", now))
		}
		t.addSubordinateRange(subuid, "user", "UID")
		t.addSubordinateRange(subgid, "user", "GID")
		if err := t.createHome("home/user", agentUID, agentUID, now); err != nil {
			return err
		}
	}
	user := passwd.byName("user")
	if len(user) < 7 || user[2] != "1000" || user[3] != "1000" {
		return fmt.Errorf("user is not UID/GID 1000")
	}
	if home := t.lookup("home/user"); home == nil || !home.isDir() {
		return fmt.Errorf("user has no /home/user")
	}

	// REAPI actions run as `builder` (UID/GID 2000), which has no sudo.
	if b := passwd.byName("builder"); b != nil {
		if len(b) < 4 || b[2] != "2000" {
			return fmt.Errorf("builder is not UID %d", builderUID)
		}
	} else {
		if group.byID(2, builderUID) != nil {
			return fmt.Errorf("GID %d is taken, builder needs it", builderUID)
		}
		if passwd.byID(2, builderUID) != nil {
			return fmt.Errorf("UID %d is taken, builder needs it", builderUID)
		}
		shell := "/bin/sh"
		if v, ok := t.setting("etc/default/useradd", "SHELL", "="); ok && v != "" {
			shell = v
		}
		group.lines = append(group.lines, []string{"builder", "x", "2000", ""})
		if gshadow != nil {
			gshadow.lines = append(gshadow.lines, []string{"builder", "!", "", ""})
		}
		passwd.lines = append(passwd.lines, []string{"builder", "x", "2000", "2000", "", "/home/builder", shell})
		if shadow != nil {
			shadow.lines = append(shadow.lines, t.shadowLine("builder", now))
		}
		t.addSubordinateRange(subuid, "builder", "UID")
		t.addSubordinateRange(subgid, "builder", "GID")
		if err := t.createHome("home/builder", builderUID, builderUID, now); err != nil {
			return err
		}
	}
	for _, tbl := range []*table{passwd, group, shadow, gshadow, subuid, subgid} {
		if tbl != nil {
			if err := t.writeFile(tbl.path, tbl.bytes(), 0o644, now); err != nil {
				return err
			}
		}
	}

	// Amp bootstraps as `user` with passwordless sudo. The drop-in is ours,
	// so its syntax is fixed; the image's sudoers has to read it.
	sudoers := t.lookup("etc/sudoers")
	if sudoers == nil || !strings.Contains(string(sudoers.content), "includedir /etc/sudoers.d") {
		return fmt.Errorf("/etc/sudoers does not include /etc/sudoers.d")
	}
	if err := t.writeFile("etc/sudoers.d/amp-user", []byte("user ALL=(ALL) NOPASSWD: ALL\n"), 0o440, now); err != nil {
		return err
	}
	if e := t.lookup("etc/sudoers.d/amp-user"); e != nil {
		e.hdr.Mode, e.hdr.Uid, e.hdr.Gid = 0o440, 0, 0
	}

	for _, dir := range []string{"workspace", "mnt/memory", "run", "tmp", "proc", "sys", "dev"} {
		if err := t.mkdir(dir, 0o755, 0, 0, now); err != nil {
			return err
		}
	}
	if tmp := t.lookup("tmp"); tmp != nil {
		tmp.hdr.Mode = tmp.hdr.Mode&^0o7777 | 0o1777
	}

	// The image's ENV is image configuration, which an ext4 rootfs loses.
	// Keep it for login shells, in the form dash's `export -p` writes.
	return t.writeFile("etc/profile.d/00-image-env.sh", imageEnvScript(env), 0o644, now)
}

var skippedEnv = map[string]bool{
	"HOME": true, "HOSTNAME": true, "PWD": true, "OLDPWD": true, "SHLVL": true,
	"TERM": true, "DEBIAN_FRONTEND": true, "EMBEDDED_EXECUTOR": true,
}

func imageEnvScript(env []string) []byte {
	vars := map[string]string{}
	for _, kv := range env {
		k, v, ok := strings.Cut(kv, "=")
		if !ok || skippedEnv[k] || !validEnvName(k) {
			continue
		}
		vars[k] = v
	}
	names := make([]string, 0, len(vars))
	for k := range vars {
		names = append(names, k)
	}
	sort.Strings(names)
	var b strings.Builder
	for _, k := range names {
		fmt.Fprintf(&b, "export %s=%s\n", k, shellQuote(vars[k]))
	}
	return []byte(b.String())
}

func validEnvName(k string) bool {
	if k == "" || (k[0] >= '0' && k[0] <= '9') {
		return false
	}
	for _, c := range k {
		if !(c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9') {
			return false
		}
	}
	return true
}

// shellQuote quotes like dash: single quotes, with each run of single quotes
// in the value written as a double-quoted run.
func shellQuote(v string) string {
	var b strings.Builder
	for len(v) > 0 {
		if v[0] == '\'' {
			n := len(v) - len(strings.TrimLeft(v, "'"))
			b.WriteString(`"` + v[:n] + `"`)
			v = v[n:]
			continue
		}
		n := strings.IndexByte(v, '\'')
		if n < 0 {
			n = len(v)
		}
		b.WriteString("'" + v[:n] + "'")
		v = v[n:]
	}
	if b.Len() == 0 {
		return "''"
	}
	return b.String()
}
