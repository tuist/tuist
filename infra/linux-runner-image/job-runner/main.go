// tuist-job-runner executes a runner job created through the Tuist API.
//
// The server hands the claiming VM one job: a repository, a commit and a
// Bash script. This program checks the commit out (from the repository, or
// from the Git bundle the job's source URL serves when it has one), into the
// cached checkout run-job.sh mounted at the checkout directory when there is
// one, runs the script, streams
// its masked output to the job-scoped report endpoints and reports the exit
// status. Job outcomes exit 0, like tuist-gitlab-runner, because the
// runners-controller reads a non-zero exit as a runner death.
package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

const (
	maxLogBytes     = 64 * 1024 * 1024
	maxLogLines     = 1_000_000
	maxLineBytes    = 256 * 1024
	maxBatchLines   = 1000
	maxBatchBytes   = 512 * 1024
	killGracePeriod = 10 * time.Second
	masked          = "[MASKED]"
)

type job struct {
	WorkflowJobID  int64             `json:"workflow_job_id"`
	Name           string            `json:"name"`
	RepositoryURL  string            `json:"repository_url"`
	Ref            string            `json:"ref"`
	CommitSHA      string            `json:"commit_sha"`
	CloneToken     string            `json:"clone_token"`
	CloneUsername  string            `json:"clone_username"`
	SourceURL      string            `json:"source_url"`
	Script         string            `json:"script"`
	Env            map[string]string `json:"env"`
	Secrets        map[string]string `json:"secrets"`
	TimeoutSeconds int               `json:"timeout_seconds"`
	// Checkout is false when the job's script checks out the repository
	// itself. Older servers omit it, which means check out.
	Checkout    *bool  `json:"checkout"`
	ReportToken string `json:"report_token"`
	ReportURL   string `json:"report_url"`
}

type config struct {
	buildsDir string
	// checkoutDir is where the job is checked out, by default
	// <buildsDir>/job-<id>. run-job.sh names it when it mounts a cached checkout
	// there first.
	checkoutDir   string
	resultFile    string
	flushInterval time.Duration
}

func main() {
	jobFile := flag.String("job-file", "", "Path to the staged job.")
	buildsDir := flag.String("builds-dir", "/home/runner/work", "Directory the repository is checked out under.")
	checkoutDir := flag.String("checkout-dir", "", "Directory the repository is checked out in. Defaults to <builds-dir>/job-<id>.")
	resultFile := flag.String("result-file", "", "Where to write succeeded, failed or canceled once the job ends.")
	flag.Parse()

	j, err := readJob(*jobFile)
	if err != nil {
		fmt.Fprintln(os.Stderr, "tuist-job-runner:", err)
		os.Exit(1)
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()

	if err := run(ctx, j, config{buildsDir: *buildsDir, checkoutDir: *checkoutDir, resultFile: *resultFile, flushInterval: 2 * time.Second}); err != nil {
		fmt.Fprintln(os.Stderr, "tuist-job-runner:", err)
		os.Exit(1)
	}
}

func readJob(path string) (job, error) {
	var j job
	content, err := os.ReadFile(path)
	if err != nil {
		return j, errors.New("job file could not be read")
	}
	// The script can read anything this user can, so drop the staged file
	// once it is in memory. Best effort: the directory may not be ours.
	_ = os.Remove(path)
	if err := json.Unmarshal(content, &j); err != nil {
		return j, errors.New("job file is not valid JSON")
	}
	if j.ReportURL == "" || j.ReportToken == "" || j.RepositoryURL == "" || j.CommitSHA == "" || j.Script == "" {
		return j, errors.New("job file is incomplete")
	}
	return j, nil
}

type outcome struct {
	exitStatus int
	cancelled  bool
}

func (o outcome) result() string {
	switch {
	case o.cancelled:
		return "canceled"
	case o.exitStatus == 0:
		return "succeeded"
	default:
		return "failed"
	}
}

// run executes the job and reports it. It returns an error only when the
// outcome could not be reported, which is a runner failure, not a job one.
func run(ctx context.Context, j job, cfg config) error {
	reporter := newReporter(j)
	log := newJobLog(j.Secrets)
	cancel := make(chan struct{})
	var cancelOnce sync.Once
	flusherDone := make(chan struct{})
	stopFlusher := make(chan struct{})

	go func() {
		defer close(flusherDone)
		ticker := time.NewTicker(cfg.flushInterval)
		defer ticker.Stop()
		for {
			select {
			case <-stopFlusher:
				return
			case <-ticker.C:
				if reporter.flush(log, true) {
					cancelOnce.Do(func() { close(cancel) })
				}
			}
		}
	}()

	o := execute(ctx, j, cfg, log, cancel)

	close(stopFlusher)
	<-flusherDone

	if cfg.resultFile != "" {
		_ = os.WriteFile(cfg.resultFile, []byte(o.result()+"\n"), 0o644)
	}

	// The finish report closes the billable window, so it goes before the
	// remaining log lines.
	finishErr := reporter.post("finish", map[string]any{"exit_status": o.exitStatus, "cancelled": o.cancelled}, nil)
	log.close()
	for reporter.pending(log) {
		if !reporter.flushOnce(log) {
			break
		}
	}
	if finishErr != nil {
		return fmt.Errorf("finish report failed: %w", finishErr)
	}
	return nil
}

func execute(ctx context.Context, j job, cfg config, log *jobLog, cancel <-chan struct{}) outcome {
	timeout := time.Duration(j.TimeoutSeconds) * time.Second
	if timeout <= 0 {
		timeout = time.Hour
	}
	deadline := time.Now().Add(timeout)

	fmt.Fprintf(log, "Running %s on Tuist Runners\n", displayName(j))
	checkout := cfg.checkoutDir
	if checkout == "" {
		checkout = filepath.Join(cfg.buildsDir, "job-"+strconv.FormatInt(j.WorkflowJobID, 10))
	}
	if j.Checkout != nil && !*j.Checkout {
		fmt.Fprintln(log, "Skipping checkout")
		if err := os.MkdirAll(checkout, 0o755); err != nil {
			fmt.Fprintln(log, "The job directory could not be created.")
			return outcome{exitStatus: 1}
		}
	} else {
		fmt.Fprintf(log, "Checking out %s at %s\n", j.RepositoryURL, j.CommitSHA)
		if err := checkoutUnlessCancelled(ctx, j, checkout, log, deadline, cancel); err != nil {
			select {
			case <-cancel:
				fmt.Fprintln(log, "The job was cancelled.")
				return outcome{exitStatus: 1, cancelled: true}
			default:
				fmt.Fprintf(log, "Checkout failed: %s\n", err)
				return outcome{exitStatus: 1}
			}
		}
	}

	script, err := os.CreateTemp(cfg.buildsDir, "tuist-job-*.sh")
	if err != nil {
		fmt.Fprintln(log, "The job script could not be written.")
		return outcome{exitStatus: 1}
	}
	defer os.Remove(script.Name())
	_, err = script.WriteString("set -eo pipefail\n" + j.Script + "\n")
	if closeErr := script.Close(); err != nil || closeErr != nil {
		fmt.Fprintln(log, "The job script could not be written.")
		return outcome{exitStatus: 1}
	}

	cmd := exec.Command("bash", "--login", script.Name())
	cmd.Dir = checkout
	cmd.Env = append(jobEnvironment(j), "TUIST_JOB_CHECKOUT="+checkout)
	cmd.Stdout = log
	cmd.Stderr = log
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	if err := cmd.Start(); err != nil {
		fmt.Fprintln(log, "The job script could not be started.")
		return outcome{exitStatus: 1}
	}

	exited := make(chan error, 1)
	go func() { exited <- cmd.Wait() }()

	timer := time.NewTimer(time.Until(deadline))
	defer timer.Stop()

	select {
	case err := <-exited:
		return outcome{exitStatus: exitStatus(err)}
	case <-timer.C:
		fmt.Fprintf(log, "\nThe job exceeded its timeout of %s and was stopped.\n", timeout)
		stopProcessGroup(cmd, exited)
		return outcome{exitStatus: 1}
	case <-cancel:
		fmt.Fprintln(log, "\nThe job was cancelled.")
		stopProcessGroup(cmd, exited)
		return outcome{exitStatus: 1, cancelled: true}
	case <-ctx.Done():
		fmt.Fprintln(log, "\nThe runner is shutting down; the job was stopped.")
		stopProcessGroup(cmd, exited)
		return outcome{exitStatus: 1}
	}
}

func displayName(j job) string {
	if j.Name != "" {
		return j.Name
	}
	return "job"
}

func stopProcessGroup(cmd *exec.Cmd, exited <-chan error) {
	_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGTERM)
	select {
	case <-exited:
	case <-time.After(killGracePeriod):
		_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
		<-exited
	}
}

func exitStatus(err error) int {
	if err == nil {
		return 0
	}
	var exitErr *exec.ExitError
	if errors.As(err, &exitErr) && exitErr.ExitCode() > 0 {
		return exitErr.ExitCode()
	}
	return 1
}

func checkoutUnlessCancelled(ctx context.Context, j job, dir string, log io.Writer, deadline time.Time, cancel <-chan struct{}) error {
	ctx, stop := context.WithCancel(ctx)
	defer stop()
	go func() {
		select {
		case <-cancel:
			stop()
		case <-ctx.Done():
		}
	}()
	return checkoutRepository(ctx, j, dir, log, deadline)
}

// checkoutRepository fetches only the job's commit. Servers that refuse
// fetching an unadvertised SHA get the ref instead, which must contain it.
//
// A cached checkout mounted at dir (a clone of the host's master, at a recent
// default-branch commit) is kept, so the fetch sends only what changed since
// that commit. Without one, dir is cleared and starts empty.
func checkoutRepository(ctx context.Context, j job, dir string, log io.Writer, deadline time.Time) error {
	ctx, cancel := context.WithDeadline(ctx, deadline)
	defer cancel()

	gitEnv := cloneEnvironment(j)
	git := func(args ...string) error {
		cmd := exec.CommandContext(ctx, "git", args...)
		cmd.Env = gitEnv
		cmd.Stdout = log
		cmd.Stderr = log
		return cmd.Run()
	}

	if cachedCheckout(dir) {
		fmt.Fprintln(log, "Using the cached checkout")
		// The master's origin is the repository's normalized URL; fetch from the
		// one the job names.
		if err := git("-C", dir, "remote", "set-url", "origin", j.RepositoryURL); err != nil {
			return errors.New("the remote could not be set")
		}
	} else {
		if err := os.RemoveAll(dir); err != nil {
			return errors.New("the checkout directory could not be cleared")
		}
		if err := git("init", "--quiet", dir); err != nil {
			return errors.New("git init failed")
		}
		// Tools that name the repository from its remote, as Tuist does for the
		// builds it reports, find it even when the commit comes from a bundle.
		if err := git("-C", dir, "remote", "add", "origin", j.RepositoryURL); err != nil {
			return errors.New("the remote could not be added")
		}
	}
	if j.SourceURL != "" {
		if err := fetchBundle(ctx, j, dir, git); err != nil {
			return err
		}
	} else if err := git("-C", dir, "fetch", "--quiet", "--no-tags", "--depth=1", "origin", j.CommitSHA); err != nil {
		if j.Ref == "" {
			return errors.New("the commit could not be fetched")
		}
		fmt.Fprintf(log, "Fetching %s instead\n", j.Ref)
		if err := git("-C", dir, "fetch", "--quiet", "--no-tags", "origin", j.Ref); err != nil {
			return errors.New("the ref could not be fetched")
		}
	}
	// --force: a cached checkout's tree leaves out the LFS files its host lacks.
	if err := git("-C", dir, "-c", "advice.detachedHead=false", "checkout", "--quiet", "--force", "--detach", j.CommitSHA); err != nil {
		return errors.New("the commit could not be checked out")
	}
	return nil
}

// cachedCheckout reports whether run-job.sh mounted a cached checkout at dir.
func cachedCheckout(dir string) bool {
	info, err := os.Lstat(filepath.Join(dir, ".git"))
	return err == nil && info.IsDir()
}

// bundleRef is the one ref of the bundle the CLI uploads for a remote build:
// the commit alone, without its history.
const bundleRef = "refs/tuist/remote-build"

// fetchBundle fetches the job's commit from the bundle its source URL serves,
// for repositories the server cannot clone. The bundle holds the commit
// without its parents, so the commit is marked shallow first, leaving the
// checkout as a depth-1 fetch would. The URL is presigned, so it is never
// logged.
func fetchBundle(ctx context.Context, j job, dir string, git func(...string) error) error {
	bundle, err := os.CreateTemp("", "tuist-source-*.bundle")
	if err != nil {
		return errors.New("the source could not be staged")
	}
	defer os.Remove(bundle.Name())
	defer bundle.Close()

	request, err := http.NewRequestWithContext(ctx, http.MethodGet, j.SourceURL, nil)
	if err != nil {
		return errors.New("the source URL is not valid")
	}
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		return errors.New("the source could not be downloaded")
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return fmt.Errorf("the source could not be downloaded (status %d)", response.StatusCode)
	}
	if _, err := io.Copy(bundle, response.Body); err != nil {
		return errors.New("the source could not be downloaded")
	}
	if err := bundle.Close(); err != nil {
		return errors.New("the source could not be staged")
	}

	shallow, err := os.OpenFile(filepath.Join(dir, ".git", "shallow"), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		return errors.New("the checkout could not be prepared")
	}
	_, err = shallow.WriteString(j.CommitSHA + "\n")
	if closeErr := shallow.Close(); err != nil || closeErr != nil {
		return errors.New("the checkout could not be prepared")
	}
	if err := git("-C", dir, "fetch", "--quiet", "--no-tags", bundle.Name(), bundleRef); err != nil {
		return errors.New("the commit could not be read from the uploaded source")
	}
	return nil
}

// cloneEnvironment scopes the clone token to the repository's origin through
// git's URL-matched config, so it is never on a command line, in the remote
// URL or in the script's environment.
func cloneEnvironment(j job) []string {
	env := append(baseEnvironment(), "GIT_TERMINAL_PROMPT=0")
	if j.CloneToken == "" {
		return env
	}
	parsed, err := url.Parse(j.RepositoryURL)
	if err != nil || parsed.Host == "" {
		return env
	}
	origin := parsed.Scheme + "://" + parsed.Host + "/"
	// GitHub's Git endpoints take an installation token only as a Basic
	// password, so the server names the username for the tokens it mints.
	authorization := "Bearer " + j.CloneToken
	if j.CloneUsername != "" {
		authorization = "Basic " + base64.StdEncoding.EncodeToString([]byte(j.CloneUsername+":"+j.CloneToken))
	}
	return append(env,
		"GIT_CONFIG_COUNT=1",
		"GIT_CONFIG_KEY_0=http."+origin+".extraHeader",
		"GIT_CONFIG_VALUE_0=Authorization: "+authorization,
	)
}

// baseEnvironment drops the runner's own report credentials and any git
// config injection inherited from the image.
func baseEnvironment() []string {
	var env []string
	for _, entry := range os.Environ() {
		name, _, _ := strings.Cut(entry, "=")
		if strings.HasPrefix(name, "TUIST_RUNNER_") || strings.HasPrefix(name, "GIT_CONFIG_") {
			continue
		}
		env = append(env, entry)
	}
	return env
}

func jobEnvironment(j job) []string {
	env := append(baseEnvironment(),
		"CI=true",
		"TUIST_JOB_ID="+strconv.FormatInt(j.WorkflowJobID, 10),
		"TUIST_JOB_NAME="+j.Name,
		"TUIST_JOB_REPOSITORY_URL="+j.RepositoryURL,
		"TUIST_JOB_REF="+j.Ref,
		"TUIST_JOB_COMMIT_SHA="+j.CommitSHA,
	)
	for name, value := range j.Env {
		env = append(env, name+"="+value)
	}
	for name, value := range j.Secrets {
		env = append(env, name+"="+value)
	}
	return env
}

// jobLog splits output into lines, masks secrets, stamps each line with the
// time it was read and holds lines until the reporter takes them. The
// timestamp uses the marker `Tuist.Runners.Buildkite.LogParser` reads.
type jobLog struct {
	mu      sync.Mutex
	partial []byte
	lines   []string
	bytes   int
	count   int
	full    bool
	closed  bool
	// skipping drops the rest of a line already recorded as truncated.
	skipping bool
	secrets  []string
	// keep is how much of a long line is held: enough to see all of a secret
	// that starts before the line limit.
	keep int
	now  func() time.Time
}

func newJobLog(secrets map[string]string) *jobLog {
	l := &jobLog{keep: maxLineBytes + 1, now: time.Now}
	for _, value := range secrets {
		for _, line := range strings.Split(value, "\n") {
			// What follows each carriage return too: skip can start a new line
			// after any of them, and the rest of the secret is masked there.
			parts := []string{line}
			for i := range len(line) {
				if line[i] == '\r' {
					parts = append(parts, line[i+1:])
				}
			}
			for _, part := range parts {
				part = strings.TrimSpace(part)
				if len(part) >= 3 {
					l.secrets = append(l.secrets, part)
					l.keep = max(l.keep, maxLineBytes+len(part)-1)
				}
			}
		}
	}
	return l
}

func (l *jobLog) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.closed {
		return len(p), nil
	}
	l.partial = append(l.partial, p...)
	for {
		if l.skipping {
			if l.skip(); l.skipping {
				break
			}
			continue
		}
		index := bytes.IndexByte(l.partial, '\n')
		if index >= 0 && index < l.keep {
			l.appendLine(strings.TrimSuffix(string(l.partial[:index]), "\r"))
			l.partial = l.partial[index+1:]
		} else if len(l.partial) >= l.keep {
			// Recording the line now and the rest as a new one would split a
			// secret across two lines, neither of which matches it.
			l.appendLine(string(l.partial[:l.keep]))
			// skip looks for a carriage return from the limit on. Past one inside
			// a secret it finds a rest of it that is masked on its own or is
			// under 3 bytes.
			l.partial = l.partial[maxLineBytes:]
			l.skipping = true
		} else {
			break
		}
	}
	return len(p), nil
}

// skip drops the rest of a truncated line. A progress bar redraws its line
// after a carriage return, so what follows the last one is kept as a new line.
func (l *jobLog) skip() {
	end := bytes.IndexByte(l.partial, '\n')
	line := l.partial
	if end >= 0 {
		line = bytes.TrimSuffix(l.partial[:end], []byte("\r"))
	}
	r := bytes.LastIndexByte(line, '\r')
	switch {
	case r >= 0 && r < len(line)-1:
		l.partial = l.partial[r+1:]
		l.skipping = false
	case end >= 0:
		l.partial = l.partial[end+1:]
		l.skipping = false
	case r >= 0:
		// What follows it isn't known yet.
		l.partial = l.partial[r:]
	default:
		l.partial = nil
	}
}

func (l *jobLog) appendLine(line string) {
	if l.full {
		return
	}
	line = l.mask(line)
	if l.bytes+len(line) > maxLogBytes || l.count+1 >= maxLogLines {
		l.full = true
		line = "[The log reached its size limit; later output is not recorded.]"
	}
	l.lines = append(l.lines, fmt.Sprintf("\x1b_bk;t=%d\x07%s", l.now().UnixMilli(), line))
	l.bytes += len(line)
	l.count++
}

// mask hides every secret in line, as one mark for secrets that overlap or
// touch, then cuts the line at maxLineBytes. It masks before cutting so a secret
// that crosses the limit is hidden in full, not left with its start showing.
func (l *jobLog) mask(line string) string {
	var spans [][2]int
	for _, secret := range l.secrets {
		// A match that starts past the limit is cut off anyway.
		within := line[:min(len(line), maxLineBytes+len(secret)-1)]
		for from, first := 0, len(spans); ; {
			index := strings.Index(within[from:], secret)
			if index < 0 {
				break
			}
			start := from + index
			if last := len(spans) - 1; last >= first && start <= spans[last][1] {
				spans[last][1] = start + len(secret)
			} else {
				spans = append(spans, [2]int{start, start + len(secret)})
			}
			// A secret can overlap itself, as "aba" does in "ababa".
			from = start + 1
		}
	}
	sort.Slice(spans, func(a, b int) bool { return spans[a][0] < spans[b][0] })
	var out strings.Builder
	at := 0
	for i := 0; i < len(spans) && spans[i][0] < maxLineBytes; {
		start, end := spans[i][0], spans[i][1]
		for i++; i < len(spans) && spans[i][0] <= end; i++ {
			end = max(end, spans[i][1])
		}
		out.WriteString(line[at:max(at, start)])
		out.WriteString(masked)
		at = max(at, end)
	}
	if at < maxLineBytes {
		out.WriteString(line[at:min(len(line), maxLineBytes)])
	}
	if len(line) > maxLineBytes {
		out.WriteString(" [line truncated]")
	}
	return out.String()
}

// close takes a final unterminated line and stops accepting output.
func (l *jobLog) close() {
	l.mu.Lock()
	defer l.mu.Unlock()
	if len(l.partial) > 0 && !l.skipping {
		l.appendLine(strings.TrimSuffix(string(l.partial), "\r"))
		l.partial = nil
	}
	l.closed = true
}

// take returns the next batch and the line number of its first line, without
// removing it, so a failed post is retried with the same lines.
func (l *jobLog) take() ([]string, int) {
	l.mu.Lock()
	defer l.mu.Unlock()
	end, size := 0, 0
	for end < len(l.lines) && end < maxBatchLines && (size < maxBatchBytes || end == 0) {
		size += len(l.lines[end])
		end++
	}
	// Never nil: an empty poll must still send `"lines": []`.
	batch := append(make([]string, 0, end), l.lines[:end]...)
	return batch, l.count - len(l.lines) + 1
}

func (l *jobLog) drop(n int) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.lines = l.lines[n:]
}

func (l *jobLog) hasPending() bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	return len(l.lines) > 0
}

type reporter struct {
	job    job
	client *http.Client
}

func newReporter(j job) *reporter {
	return &reporter{job: j, client: &http.Client{
		Timeout:       20 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}}
}

func (r *reporter) pending(log *jobLog) bool { return log.hasPending() }

// flush posts every pending batch, or one empty batch so the server can
// answer with a cancellation, and reports whether it asked to cancel.
func (r *reporter) flush(log *jobLog, poll bool) bool {
	cancelRequested := false
	posted := false
	for log.hasPending() || (poll && !posted) {
		batch, first := log.take()
		var response struct {
			CancelRequested bool `json:"cancel_requested"`
		}
		if err := r.post("logs", map[string]any{"lines": batch, "first_line_number": first}, &response); err != nil {
			return cancelRequested
		}
		log.drop(len(batch))
		posted = true
		cancelRequested = cancelRequested || response.CancelRequested
	}
	return cancelRequested
}

func (r *reporter) flushOnce(log *jobLog) bool {
	batch, first := log.take()
	if err := r.post("logs", map[string]any{"lines": batch, "first_line_number": first}, nil); err != nil {
		return false
	}
	log.drop(len(batch))
	return true
}

func (r *reporter) post(endpoint string, body any, into any) error {
	encoded, err := json.Marshal(body)
	if err != nil {
		return err
	}
	var lastErr error
	for attempt := 0; attempt < 5; attempt++ {
		if attempt > 0 {
			time.Sleep(time.Duration(attempt) * time.Second)
		}
		request, err := http.NewRequest(http.MethodPost, strings.TrimRight(r.job.ReportURL, "/")+"/"+endpoint, bytes.NewReader(encoded))
		if err != nil {
			return err
		}
		request.Header.Set("Authorization", "Bearer "+r.job.ReportToken)
		request.Header.Set("Content-Type", "application/json")
		response, err := r.client.Do(request)
		if err != nil {
			lastErr = errors.New("report request failed")
			continue
		}
		content, _ := io.ReadAll(io.LimitReader(response.Body, 64*1024))
		response.Body.Close()
		switch {
		case response.StatusCode >= 200 && response.StatusCode < 300:
			if into != nil && len(content) > 0 {
				_ = json.Unmarshal(content, into)
			}
			return nil
		case response.StatusCode >= 400 && response.StatusCode < 500 && response.StatusCode != 429:
			return fmt.Errorf("report rejected with status %d", response.StatusCode)
		default:
			lastErr = fmt.Errorf("report failed with status %d", response.StatusCode)
		}
	}
	return lastErr
}
