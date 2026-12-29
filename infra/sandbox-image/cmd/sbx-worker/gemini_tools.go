package main

import (
	"bufio"
	"bytes"
	"cmp"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const (
	geminiMaxBashOutputBytes = 4 * 1024 * 1024
	geminiMaxReadFileBytes   = 4 * 1024 * 1024
	geminiMaxGrepMatches     = 1000
	geminiMaxFindFiles       = 5000
)

var geminiScrubbedEnvKeys = map[string]bool{
	"SBX_GEMINI_LEASE_TOKEN":    true,
	"SBX_GEMINI_INTERACTION_ID": true,
	"GEMINI_ENVIRONMENT_KEY":    true,
	"GEMINI_API_KEY":            true,
	"GOOGLE_API_KEY":            true,
	"GEMINI_ACCESS_TOKEN":       true,
	"GEMINI_LEASE_TOKEN":        true,
	"ANTHROPIC_ENVIRONMENT_KEY": true,
	"ANTHROPIC_WORK_SECRET":     true,
}

type geminiTools struct {
	rootDir        string
	workDir        string
	root           *os.Root
	commandTimeout time.Duration
}

func newGeminiTools(rootDir, workDir string, commandTimeout time.Duration) (*geminiTools, error) {
	absRoot, err := filepath.Abs(rootDir)
	if err != nil {
		return nil, err
	}
	absWork, err := filepath.Abs(workDir)
	if err != nil {
		return nil, err
	}
	root, err := os.OpenRoot(absRoot)
	if err != nil {
		return nil, fmt.Errorf("opening root dir %q: %w", absRoot, err)
	}
	return &geminiTools{
		rootDir:        absRoot,
		workDir:        absWork,
		root:           root,
		commandTimeout: commandTimeout,
	}, nil
}

func (t *geminiTools) Close() error {
	if t.root != nil {
		return t.root.Close()
	}
	return nil
}

func (t *geminiTools) Dispatch(ctx context.Context, toolName string, args map[string]any) (map[string]any, bool) {
	switch strings.ToLower(strings.TrimSpace(toolName)) {
	case "execute_bash", "run_command", "run_shell_command", "bash", "shell":
		return t.executeBash(ctx, args)
	case "view_file", "read_file":
		return t.viewFile(args)
	case "write_to_file", "write_file":
		return t.writeFile(args)
	case "replace_file_content", "edit_file":
		return t.replaceFileContent(args)
	case "list_dir", "read_dir", "list_directory":
		return t.listDir(args)
	case "grep_search":
		return t.grepSearch(args)
	case "find_by_name", "find_file":
		return t.findByName(args)
	default:
		return map[string]any{"error": fmt.Sprintf("unsupported sandbox tool %q", toolName)}, true
	}
}

// resolveRelPath maps a tool path (relative to workDir or absolute inside rootDir)
// to a clean slash-separated path relative to rootDir for os.Root access.
func (t *geminiTools) resolveRelPath(raw string) (string, error) {
	trimmed := strings.TrimSpace(raw)
	var candidate string
	if trimmed == "" || trimmed == "." {
		candidate = t.workDir
	} else if filepath.IsAbs(trimmed) {
		candidate = filepath.Clean(trimmed)
	} else {
		candidate = filepath.Clean(filepath.Join(t.workDir, trimmed))
	}

	rel, err := filepath.Rel(t.rootDir, candidate)
	if err != nil {
		return "", fmt.Errorf("path %q escapes root directory", raw)
	}
	if rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return "", fmt.Errorf("path %q escapes root directory", raw)
	}
	return filepath.ToSlash(rel), nil
}

func (t *geminiTools) executeBash(ctx context.Context, args map[string]any) (map[string]any, bool) {
	cmdLine := geminiStringArg(args, "command", "CommandLine", "cmd")
	dir := t.workDir
	if rawWorkDir := geminiStringArg(args, "Cwd", "cwd", "working_dir"); rawWorkDir != "" {
		rel, err := t.resolveRelPath(rawWorkDir)
		if err != nil {
			return map[string]any{"error": err.Error()}, true
		}
		if rel == "." {
			dir = t.rootDir
		} else {
			dir = filepath.Join(t.rootDir, filepath.FromSlash(rel))
		}
	}

	timeout := t.commandTimeout
	if timeoutMS := geminiIntArg(args, 0, "timeout_ms"); timeoutMS > 0 {
		timeout = time.Duration(timeoutMS) * time.Millisecond
	} else if timeoutSec := geminiIntArg(args, 0, "timeout_seconds", "timeout"); timeoutSec > 0 {
		timeout = time.Duration(timeoutSec) * time.Second
	}
	if t.commandTimeout > 0 && timeout > t.commandTimeout {
		timeout = t.commandTimeout
	}

	runCtx := ctx
	var cancel context.CancelFunc
	if timeout > 0 {
		runCtx, cancel = context.WithTimeout(ctx, timeout)
		defer cancel()
	}

	shellBin := "/bin/sh"
	if p, err := exec.LookPath("bash"); err == nil {
		shellBin = p
	}

	cmd := exec.CommandContext(runCtx, shellBin, "-c", cmdLine)
	cmd.Dir = dir
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error {
		if cmd.Process == nil {
			return nil
		}
		return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
	}
	cmd.WaitDelay = 5 * time.Second
	cmd.Env = scrubGeminiEnv(os.Environ())

	stdoutBuf := &geminiCappedBuffer{maxBytes: geminiMaxBashOutputBytes}
	stderrBuf := &geminiCappedBuffer{maxBytes: geminiMaxBashOutputBytes}
	cmd.Stdout = stdoutBuf
	cmd.Stderr = stderrBuf

	err := cmd.Run()
	stdout := stdoutBuf.String()
	stderr := stderrBuf.String()

	if runCtx.Err() != nil {
		errMsg := fmt.Sprintf("command canceled: %v", runCtx.Err())
		if errors.Is(runCtx.Err(), context.DeadlineExceeded) {
			errMsg = fmt.Sprintf("command timed out after %v: %v", timeout, runCtx.Err())
		}
		return map[string]any{
			"error":     errMsg,
			"stdout":    stdout,
			"stderr":    stderr,
			"exit_code": -1,
		}, true
	}
	if err != nil {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) {
			return map[string]any{
				"stdout":    stdout,
				"stderr":    stderr,
				"exit_code": exitErr.ExitCode(),
			}, false
		}
		return map[string]any{
			"error":     err.Error(),
			"stdout":    stdout,
			"stderr":    stderr,
			"exit_code": -1,
		}, true
	}
	return map[string]any{
		"stdout":    stdout,
		"stderr":    stderr,
		"exit_code": 0,
	}, false
}

func (t *geminiTools) viewFile(args map[string]any) (map[string]any, bool) {
	path := geminiStringArg(args, "AbsolutePath", "path", "file_path")
	if path == "" {
		return map[string]any{"error": "path is required"}, true
	}
	rel, err := t.resolveRelPath(path)
	if err != nil {
		return map[string]any{"error": err.Error()}, true
	}

	data, err := t.readConfinedFile(rel)
	if err != nil {
		return map[string]any{"error": err.Error()}, true
	}

	content := string(data)
	startLine := geminiIntArg(args, 0, "StartLine", "start_line")
	endLine := geminiIntArg(args, 0, "EndLine", "end_line")
	if startLine > 0 || endLine > 0 {
		lines := strings.Split(content, "\n")
		if startLine <= 0 {
			startLine = 1
		}
		if endLine <= 0 || endLine > len(lines) {
			endLine = len(lines)
		}
		if startLine > endLine || startLine > len(lines) {
			return map[string]any{"error": fmt.Sprintf("invalid line range [%d, %d]", startLine, endLine)}, true
		}
		content = strings.Join(lines[startLine-1:endLine], "\n")
	}

	return map[string]any{
		"path":    path,
		"content": content,
	}, false
}

func (t *geminiTools) writeFile(args map[string]any) (map[string]any, bool) {
	path := geminiStringArg(args, "TargetFile", "path", "file_path")
	if path == "" {
		return map[string]any{"error": "path is required"}, true
	}
	rel, err := t.resolveRelPath(path)
	if err != nil {
		return map[string]any{"error": err.Error()}, true
	}
	content := geminiStringArg(args, "CodeContent", "content")
	overwrite := geminiBoolArg(args, true, "Overwrite", "overwrite")
	appendMode := geminiBoolArg(args, false, "Append", "append")

	if dir := filepath.Dir(filepath.FromSlash(rel)); dir != "." && dir != "" {
		if err := t.mkdirAllConfined(filepath.ToSlash(dir)); err != nil {
			return map[string]any{"error": err.Error()}, true
		}
	}

	flags := os.O_WRONLY | os.O_CREATE
	switch {
	case appendMode:
		flags |= os.O_APPEND
	case overwrite:
		flags |= os.O_TRUNC
	default:
		flags |= os.O_EXCL
	}

	f, err := t.root.OpenFile(rel, flags, 0o644)
	if err != nil {
		return map[string]any{"error": err.Error()}, true
	}
	n, writeErr := f.WriteString(content)
	closeErr := f.Close()
	if writeErr != nil {
		return map[string]any{"error": writeErr.Error()}, true
	}
	if closeErr != nil {
		return map[string]any{"error": closeErr.Error()}, true
	}

	return map[string]any{
		"status":        "ok",
		"path":          path,
		"bytes_written": n,
	}, false
}

func (t *geminiTools) replaceFileContent(args map[string]any) (map[string]any, bool) {
	path := geminiStringArg(args, "TargetFile", "path", "file_path")
	if path == "" {
		return map[string]any{"error": "TargetFile is required"}, true
	}
	target := geminiStringArg(args, "TargetContent", "old_string")
	if target == "" {
		return map[string]any{"error": "TargetContent is required"}, true
	}
	replacement := geminiStringArg(args, "ReplacementContent", "new_string")
	allowMultiple := geminiBoolArg(args, false, "AllowMultiple", "allow_multiple")
	startLine := geminiIntArg(args, 0, "StartLine", "start_line")
	endLine := geminiIntArg(args, 0, "EndLine", "end_line")

	rel, err := t.resolveRelPath(path)
	if err != nil {
		return map[string]any{"error": err.Error()}, true
	}

	raw, err := t.readConfinedFile(rel)
	if err != nil {
		return map[string]any{"error": err.Error()}, true
	}

	updated, count, err := replaceInText(string(raw), target, replacement, startLine, endLine, allowMultiple)
	if err != nil {
		return map[string]any{"error": err.Error()}, true
	}

	f, err := t.root.OpenFile(rel, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o644)
	if err != nil {
		return map[string]any{"error": err.Error()}, true
	}
	if _, err := f.WriteString(updated); err != nil {
		_ = f.Close()
		return map[string]any{"error": err.Error()}, true
	}
	if err := f.Close(); err != nil {
		return map[string]any{"error": err.Error()}, true
	}

	return map[string]any{
		"status":       "ok",
		"path":         path,
		"replacements": count,
	}, false
}

func (t *geminiTools) listDir(args map[string]any) (map[string]any, bool) {
	path := cmp.Or(geminiStringArg(args, "DirectoryPath", "path", "dir_path"), ".")
	rel, err := t.resolveRelPath(path)
	if err != nil {
		return map[string]any{"error": err.Error()}, true
	}

	dirEntries, err := fs.ReadDir(t.root.FS(), rel)
	if err != nil {
		return map[string]any{"error": err.Error()}, true
	}

	entries := make([]map[string]any, 0, len(dirEntries))
	for _, entry := range dirEntries {
		info, _ := entry.Info()
		var size int64
		if info != nil {
			size = info.Size()
		}
		entries = append(entries, map[string]any{
			"name":   entry.Name(),
			"is_dir": entry.IsDir(),
			"size":   size,
		})
	}

	return map[string]any{
		"path":    path,
		"entries": entries,
	}, false
}

func (t *geminiTools) grepSearch(args map[string]any) (map[string]any, bool) {
	searchPath := cmp.Or(geminiStringArg(args, "SearchPath", "path"), ".")
	query := geminiStringArg(args, "Query", "query")
	if query == "" {
		return map[string]any{"error": "Query is required"}, true
	}
	caseInsensitive := geminiBoolArg(args, false, "CaseInsensitive", "case_insensitive")
	isRegex := geminiBoolArg(args, false, "IsRegex", "is_regex")

	rel, err := t.resolveRelPath(searchPath)
	if err != nil {
		return map[string]any{"error": err.Error()}, true
	}

	var matcher func(string) bool
	if isRegex {
		pattern := query
		if caseInsensitive {
			pattern = "(?i)" + pattern
		}
		re, err := regexp.Compile(pattern)
		if err != nil {
			return map[string]any{"error": fmt.Sprintf("invalid regex: %v", err)}, true
		}
		matcher = re.MatchString
	} else if caseInsensitive {
		needle := strings.ToLower(query)
		matcher = func(line string) bool { return strings.Contains(strings.ToLower(line), needle) }
	} else {
		matcher = func(line string) bool { return strings.Contains(line, query) }
	}

	if _, err := t.root.Stat(rel); err != nil {
		return map[string]any{"error": err.Error()}, true
	}

	matches := []map[string]any{}
	truncated := false
	totalBytes := 0
	const (
		maxGrepLineBytes  = 4 * 1024
		maxGrepTotalBytes = 2 * 1024 * 1024
	)
	errStop := errors.New("stop")

	_ = fs.WalkDir(t.root.FS(), rel, func(p string, d fs.DirEntry, walkErr error) error {
		if walkErr != nil || d.IsDir() {
			if d != nil && d.IsDir() && d.Name() == ".git" {
				return fs.SkipDir
			}
			return nil
		}
		f, err := t.root.Open(p)
		if err != nil {
			return nil
		}
		defer f.Close()

		scanner := bufio.NewScanner(io.LimitReader(f, geminiMaxReadFileBytes))
		scanner.Buffer(make([]byte, 0, 64*1024), 1024*1024)
		lineNum := 0
		for scanner.Scan() {
			lineNum++
			line := scanner.Text()
			if matcher(line) {
				if len(line) > maxGrepLineBytes {
					line = line[:maxGrepLineBytes]
				}
				entryBytes := len(p) + len(line) + 64
				if len(matches) >= geminiMaxGrepMatches || totalBytes+entryBytes > maxGrepTotalBytes {
					truncated = true
					return errStop
				}
				totalBytes += entryBytes
				matches = append(matches, map[string]any{
					"file": p,
					"line": lineNum,
					"text": line,
				})
			}
		}
		return nil
	})

	res := map[string]any{"matches": matches}
	if truncated {
		res["truncated"] = true
	}
	return res, false
}

func (t *geminiTools) findByName(args map[string]any) (map[string]any, bool) {
	searchDir := cmp.Or(geminiStringArg(args, "SearchDirectory", "path"), ".")
	pattern := geminiStringArg(args, "Pattern", "pattern")
	maxDepth := geminiIntArg(args, 0, "MaxDepth", "max_depth")
	extensions := geminiStringSliceArg(args, "Extensions", "extensions")

	rel, err := t.resolveRelPath(searchDir)
	if err != nil {
		return map[string]any{"error": err.Error()}, true
	}

	if _, err := t.root.Stat(rel); err != nil {
		return map[string]any{"error": err.Error()}, true
	}

	baseDepth := 0
	if rel != "." {
		baseDepth = strings.Count(rel, "/") + 1
	}

	files := []string{}
	truncated := false
	errStop := errors.New("stop")

	_ = fs.WalkDir(t.root.FS(), rel, func(p string, d fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return nil
		}
		if p == rel {
			return nil
		}
		if d.IsDir() && d.Name() == ".git" {
			return fs.SkipDir
		}
		depth := strings.Count(p, "/") + 1 - baseDepth
		if maxDepth > 0 && depth > maxDepth {
			if d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if d.IsDir() {
			return nil
		}
		if pattern != "" {
			matched, err := filepath.Match(pattern, d.Name())
			if err != nil || !matched {
				return nil
			}
		}
		if len(extensions) > 0 {
			ext := strings.TrimPrefix(strings.ToLower(filepath.Ext(d.Name())), ".")
			matched := slices.ContainsFunc(extensions, func(want string) bool {
				return strings.TrimPrefix(strings.ToLower(strings.TrimSpace(want)), ".") == ext
			})
			if !matched {
				return nil
			}
		}
		files = append(files, p)
		if len(files) >= geminiMaxFindFiles {
			truncated = true
			return errStop
		}
		return nil
	})

	res := map[string]any{"files": files}
	if truncated {
		res["truncated"] = true
	}
	return res, false
}

func (t *geminiTools) readConfinedFile(rel string) ([]byte, error) {
	f, err := t.root.Open(rel)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	info, err := f.Stat()
	if err != nil {
		return nil, err
	}
	if info.IsDir() {
		return nil, fmt.Errorf("%q is a directory", rel)
	}
	if info.Size() > geminiMaxReadFileBytes {
		return nil, fmt.Errorf("file %q exceeds maximum read size (%d bytes)", rel, geminiMaxReadFileBytes)
	}
	data, err := io.ReadAll(io.LimitReader(f, geminiMaxReadFileBytes+1))
	if err != nil {
		return nil, err
	}
	if len(data) > geminiMaxReadFileBytes {
		return nil, fmt.Errorf("file %q exceeds maximum read size (%d bytes)", rel, geminiMaxReadFileBytes)
	}
	return data, nil
}

func (t *geminiTools) mkdirAllConfined(rel string) error {
	parts := strings.Split(rel, "/")
	cur := ""
	for _, part := range parts {
		if part == "" || part == "." {
			continue
		}
		if cur == "" {
			cur = part
		} else {
			cur += "/" + part
		}
		if err := t.root.Mkdir(cur, 0o755); err != nil && !errors.Is(err, os.ErrExist) {
			return err
		}
	}
	return nil
}

func replaceInText(content, target, replacement string, startLine, endLine int, allowMultiple bool) (string, int, error) {
	preserveCRLF := strings.Contains(content, "\r\n") && !strings.Contains(target, "\r\n")
	if preserveCRLF {
		content = strings.ReplaceAll(content, "\r\n", "\n")
		replacement = strings.ReplaceAll(replacement, "\r\n", "\n")
	}
	restore := func(s string) string {
		if preserveCRLF {
			return strings.ReplaceAll(s, "\n", "\r\n")
		}
		return s
	}

	if startLine <= 0 && endLine <= 0 {
		count := strings.Count(content, target)
		if count == 0 {
			return "", 0, fmt.Errorf("target content not found")
		}
		if count > 1 && !allowMultiple {
			return "", 0, fmt.Errorf("found %d occurrences of target content when AllowMultiple is false", count)
		}
		return restore(strings.ReplaceAll(content, target, replacement)), count, nil
	}

	lines := strings.Split(content, "\n")
	if startLine <= 0 {
		startLine = 1
	}
	if endLine <= 0 || endLine > len(lines) {
		endLine = len(lines)
	}
	if startLine > endLine || startLine > len(lines) {
		return "", 0, fmt.Errorf("invalid line range [%d, %d]", startLine, endLine)
	}

	region := strings.Join(lines[startLine-1:endLine], "\n")
	count := strings.Count(region, target)
	if count == 0 {
		return "", 0, fmt.Errorf("target content not found in lines [%d, %d]", startLine, endLine)
	}
	if count > 1 && !allowMultiple {
		return "", 0, fmt.Errorf("found %d occurrences in lines [%d, %d] when AllowMultiple is false", count, startLine, endLine)
	}

	var parts []string
	if startLine > 1 {
		parts = append(parts, strings.Join(lines[:startLine-1], "\n"))
	}
	parts = append(parts, strings.ReplaceAll(region, target, replacement))
	if endLine < len(lines) {
		parts = append(parts, strings.Join(lines[endLine:], "\n"))
	}
	return restore(strings.Join(parts, "\n")), count, nil
}

func scrubGeminiEnv(baseEnv []string) []string {
	out := make([]string, 0, len(baseEnv))
	for _, kv := range baseEnv {
		key, _, _ := strings.Cut(kv, "=")
		if geminiScrubbedEnvKeys[strings.ToUpper(strings.TrimSpace(key))] {
			continue
		}
		out = append(out, kv)
	}
	return out
}

type geminiCappedBuffer struct {
	buf       bytes.Buffer
	maxBytes  int
	truncated bool
}

func (c *geminiCappedBuffer) Write(p []byte) (int, error) {
	origLen := len(p)
	remaining := c.maxBytes - c.buf.Len()
	if remaining <= 0 {
		c.truncated = true
		return origLen, nil
	}
	if len(p) > remaining {
		c.buf.Write(p[:remaining])
		c.truncated = true
		return origLen, nil
	}
	c.buf.Write(p)
	return origLen, nil
}

func (c *geminiCappedBuffer) String() string {
	if c.truncated {
		return c.buf.String() + "\n...[output truncated at 4 MiB]..."
	}
	return c.buf.String()
}

func geminiStringArg(args map[string]any, keys ...string) string {
	for _, k := range keys {
		if v := args[k]; v != nil {
			if s, ok := v.(string); ok {
				return s
			}
			return fmt.Sprint(v)
		}
	}
	return ""
}

func geminiIntArg(args map[string]any, fallback int, keys ...string) int {
	for _, k := range keys {
		switch val := args[k].(type) {
		case int:
			return val
		case int64:
			return int(val)
		case float64:
			return int(val)
		case string:
			if n, err := strconv.Atoi(strings.TrimSpace(val)); err == nil {
				return n
			}
		}
	}
	return fallback
}

func geminiBoolArg(args map[string]any, fallback bool, keys ...string) bool {
	for _, k := range keys {
		switch val := args[k].(type) {
		case bool:
			return val
		case string:
			if b, err := strconv.ParseBool(strings.TrimSpace(val)); err == nil {
				return b
			}
		}
	}
	return fallback
}

func geminiStringSliceArg(args map[string]any, keys ...string) []string {
	for _, k := range keys {
		switch val := args[k].(type) {
		case []string:
			return val
		case []any:
			out := make([]string, 0, len(val))
			for _, item := range val {
				if item != nil {
					out = append(out, fmt.Sprint(item))
				}
			}
			return out
		case string:
			var out []string
			for _, part := range strings.Split(val, ",") {
				if trimmed := strings.TrimSpace(part); trimmed != "" {
					out = append(out, trimmed)
				}
			}
			return out
		}
	}
	return nil
}
