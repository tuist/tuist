package agent

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"
	osexec "os/exec"
	"os/user"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/creack/pty"

	"github.com/tuist/tuist/infra/sandbox-image/internal/protocol"
)

// ptyUser is the guest account an `ssh tuist.run` terminal logs in as; it
// has passwordless sudo. A guest without it (an image that lacks the
// contract) gets root.
const ptyUser = "user"

const (
	defaultPath  = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
	workspaceDir = "/workspace"
)

// pty runs one terminal session on conn, which carries PTY frames once the
// started frame is out. The session ends when the command exits.
func (h *Handler) pty(ctx context.Context, req *protocol.Request, conn io.ReadWriter, w *protocol.Writer) error {
	cmd := ptyCommand(req)
	if req.Pipes {
		return h.pipes(req, cmd, conn, w)
	}
	rows, cols := req.Rows, req.Cols
	if rows == 0 || cols == 0 {
		rows, cols = 24, 80
	}
	terminal, err := pty.StartWithSize(cmd, &pty.Winsize{Rows: rows, Cols: cols})
	if err != nil {
		return fmt.Errorf("pty: %w", err)
	}
	defer terminal.Close()
	if err := w.Send(protocol.Started(req.ID, "")); err != nil {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
		return nil
	}

	var writeMu sync.Mutex
	send := func(typ byte, payload []byte) error {
		writeMu.Lock()
		defer writeMu.Unlock()
		return writePTYFrame(conn, typ, payload)
	}

	// Input: the caller going away hangs the shell up, as sshd does.
	go func() {
		readPTYInput(conn, terminal, cmd)
		if cmd.Process != nil {
			_ = cmd.Process.Signal(syscall.SIGHUP)
		}
	}()

	output := make(chan struct{})
	go func() {
		defer close(output)
		buf := make([]byte, 32<<10)
		for {
			n, err := terminal.Read(buf)
			if n > 0 && send(protocol.PTYData, buf[:n]) != nil {
				return
			}
			if err != nil {
				return
			}
		}
	}()

	waitErr := cmd.Wait()
	// The terminal's reader ends once every process holding it is gone; a
	// background job that keeps it open must not hold the session.
	_ = terminal.Close()
	<-output
	code, err := exitCode(waitErr)
	if err != nil {
		return err
	}
	_ = send(protocol.PTYExit, exitPayload(code))
	return nil
}

// pipesWaitDelay is how long output may trail the command's exit: a
// background job that inherited the pipes must not hold the session.
const pipesWaitDelay = 2 * time.Second

// pipes runs one command without a terminal, as sshd does for `ssh host
// command`: stdin arrives unechoed and stdout and stderr stay apart and
// byte-exact, which clients that script a host over SSH depend on.
func (h *Handler) pipes(req *protocol.Request, cmd *osexec.Cmd, conn io.ReadWriter, w *protocol.Writer) error {
	cmd.SysProcAttr.Setctty = false
	cmd.Env = slices.DeleteFunc(cmd.Env, func(entry string) bool { return strings.HasPrefix(entry, "TERM=") })
	cmd.WaitDelay = pipesWaitDelay
	var writeMu sync.Mutex
	cmd.Stdout = &frameWriter{conn: conn, typ: protocol.PTYData, mu: &writeMu}
	cmd.Stderr = &frameWriter{conn: conn, typ: protocol.PTYStderr, mu: &writeMu}
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return fmt.Errorf("pty: %w", err)
	}
	// Held until started is out, so no output frame precedes it.
	writeMu.Lock()
	if err := cmd.Start(); err != nil {
		writeMu.Unlock()
		return fmt.Errorf("pty: %w", err)
	}
	err = w.Send(protocol.Started(req.ID, ""))
	writeMu.Unlock()
	if err != nil {
		_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
		_ = cmd.Wait()
		return nil
	}

	// Signals reach the whole group, but never one whose leader was reaped:
	// jobs the command left behind outlive the session, as under sshd.
	var procMu sync.Mutex
	exited := false
	signal := func(number syscall.Signal) {
		procMu.Lock()
		defer procMu.Unlock()
		if !exited {
			_ = syscall.Kill(-cmd.Process.Pid, number)
		}
	}
	go func() {
		readPipesInput(conn, stdin, signal)
		signal(syscall.SIGHUP)
	}()

	waitErr := cmd.Wait()
	procMu.Lock()
	exited = true
	procMu.Unlock()
	if errors.Is(waitErr, osexec.ErrWaitDelay) {
		waitErr = nil // It exited 0; only a job it left holds the pipes.
	}
	code, err := exitCode(waitErr)
	if err != nil {
		return err
	}
	_, _ = (&frameWriter{conn: conn, typ: protocol.PTYExit, mu: &writeMu}).Write(exitPayload(code))
	return nil
}

// frameWriter sends what is written to it as frames of one type.
type frameWriter struct {
	conn io.Writer
	typ  byte
	mu   *sync.Mutex
}

func (f *frameWriter) Write(p []byte) (int, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if err := writePTYFrame(f.conn, f.typ, p); err != nil {
		return 0, err
	}
	return len(p), nil
}

// readPipesInput feeds the caller's frames to the command until the caller
// closes the connection or sends something malformed. A command that closed
// its stdin still gets signals.
func readPipesInput(conn io.Reader, stdin io.WriteCloser, signal func(syscall.Signal)) {
	for {
		typ, payload, err := readPTYFrame(conn)
		if err != nil {
			return
		}
		switch typ {
		case protocol.PTYData:
			_, _ = stdin.Write(payload)
		case protocol.PTYEOF:
			_ = stdin.Close()
		case protocol.PTYSignal:
			if len(payload) == 1 {
				signal(syscall.Signal(payload[0]))
			}
		}
	}
}

// exitCode is a finished command's status as a shell reports it: 128 plus
// the signal for one that a signal ended.
func exitCode(waitErr error) (int, error) {
	if waitErr == nil {
		return 0, nil
	}
	var exitErr *osexec.ExitError
	if !errors.As(waitErr, &exitErr) {
		return 0, fmt.Errorf("pty: %w", waitErr)
	}
	if status, ok := exitErr.Sys().(syscall.WaitStatus); ok && status.Signaled() {
		return 128 + int(status.Signal()), nil
	}
	return exitErr.ExitCode(), nil
}

func exitPayload(code int) []byte {
	return binary.BigEndian.AppendUint32(nil, uint32(int32(code)))
}

func ptyCommand(req *protocol.Request) *osexec.Cmd {
	env := map[string]string{
		"PATH": defaultPath,
		"LANG": "C.UTF-8",
		"TERM": "xterm-256color",
		"HOME": "/root",
		"USER": "root",
	}
	args := req.Cmd
	cmd := &osexec.Cmd{SysProcAttr: &syscall.SysProcAttr{Setsid: true, Setctty: true}}
	if account, err := user.Lookup(ptyUser); err == nil && os.Geteuid() == 0 {
		if credential, err := credentialFor(account); err == nil {
			cmd.SysProcAttr.Credential = credential
			env["HOME"], env["USER"], env["LOGNAME"] = account.HomeDir, account.Username, account.Username
		}
	}
	env["SHELL"] = "/bin/bash"
	for key, value := range req.Env {
		env[key] = value
	}
	if len(args) == 0 {
		// A login shell, as sshd starts one: argv[0] "-bash".
		cmd.Path, cmd.Args = "/bin/bash", []string{"-bash"}
	} else {
		cmd.Path, cmd.Args = "/bin/bash", []string{"bash", "-lc", args[0]}
	}
	cmd.Dir = req.Cwd
	if cmd.Dir == "" {
		cmd.Dir = workspaceDir
	}
	if _, err := os.Stat(cmd.Dir); err != nil {
		cmd.Dir = env["HOME"]
	}
	for key, value := range env {
		cmd.Env = append(cmd.Env, key+"="+value)
	}
	return cmd
}

func credentialFor(account *user.User) (*syscall.Credential, error) {
	uid, err := strconv.ParseUint(account.Uid, 10, 32)
	if err != nil {
		return nil, err
	}
	gid, err := strconv.ParseUint(account.Gid, 10, 32)
	if err != nil {
		return nil, err
	}
	credential := &syscall.Credential{Uid: uint32(uid), Gid: uint32(gid)}
	if ids, err := account.GroupIds(); err == nil {
		for _, id := range ids {
			if group, err := strconv.ParseUint(id, 10, 32); err == nil {
				credential.Groups = append(credential.Groups, uint32(group))
			}
		}
	}
	return credential, nil
}

// readPTYInput applies the caller's frames to the terminal until the caller
// closes the connection or sends something malformed.
func readPTYInput(conn io.Reader, terminal *os.File, cmd *osexec.Cmd) {
	for {
		typ, payload, err := readPTYFrame(conn)
		if err != nil {
			return
		}
		switch typ {
		case protocol.PTYData:
			if _, err := terminal.Write(payload); err != nil {
				return
			}
		case protocol.PTYResize:
			if len(payload) == 4 {
				_ = pty.Setsize(terminal, &pty.Winsize{Rows: binary.BigEndian.Uint16(payload), Cols: binary.BigEndian.Uint16(payload[2:])})
			}
		case protocol.PTYEOF:
			// ^D at the start of a line: what a terminal's EOF is.
			_, _ = terminal.Write([]byte{4})
		case protocol.PTYSignal:
			if len(payload) == 1 && cmd.Process != nil {
				// The whole foreground session, as a terminal's signals reach it.
				_ = syscall.Kill(-cmd.Process.Pid, syscall.Signal(payload[0]))
			}
		}
	}
}

func writePTYFrame(w io.Writer, typ byte, payload []byte) error {
	frame := make([]byte, 5+len(payload))
	frame[0] = typ
	binary.BigEndian.PutUint32(frame[1:5], uint32(len(payload)))
	copy(frame[5:], payload)
	_, err := w.Write(frame)
	return err
}

func readPTYFrame(r io.Reader) (byte, []byte, error) {
	var header [5]byte
	if _, err := io.ReadFull(r, header[:]); err != nil {
		return 0, nil, err
	}
	size := binary.BigEndian.Uint32(header[1:])
	if size > protocol.MaxPTYFrame {
		return 0, nil, errors.New("pty frame too large")
	}
	payload := make([]byte, size)
	if _, err := io.ReadFull(r, payload); err != nil {
		return 0, nil, err
	}
	return header[0], payload, nil
}
