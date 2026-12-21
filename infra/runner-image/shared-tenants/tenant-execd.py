#!/usr/bin/env python3
"""Root LaunchDaemon and client for executing tenant commands outside
tart-guest-agent's TCC responsibility chain.

Commands started directly through `tart exec` inherit tart-guest-agent as their
macOS TCC responsible process, which grants them whatever privacy approvals
(such as Full Disk Access) the control plane holds. Running tenant commands
through this root LaunchDaemon makes PID 1 launchd their ancestor instead, with
zero TCC grants.

Subcommands:
  serve [--socket PATH]               run the root daemon (LaunchDaemon)
  exec [--socket PATH] <name> cmd...  run cmd as tenant <name> via the daemon
  drop-privs <name> <uid> <gid> -- cmd...
                                      internal helper invoked under
                                      `launchctl asuser <uid>`
"""

import argparse
import array
import errno
import fcntl
import json
import os
import pwd
import re
import select
import shutil
import signal
import socket
import struct
import subprocess
import sys
import threading

DEFAULT_SOCKET = "/var/run/tuist-tenant-exec/exec.sock"
TENANT_NAME_RE = re.compile(r"^t[a-z0-9]{1,15}$")
TENANT_UID_MIN = 600
TENANT_UID_MAX = 59999
MAX_REQUEST_BYTES = 256 * 1024
DEFAULT_PATH = "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

# Darwin <sys/un.h> / <sys/ucred.h>: SOL_LOCAL=0, LOCAL_PEERCRED=1.
# struct xucred { u_int cr_version; uid_t cr_uid; short cr_ngroups; gid_t cr_groups[16]; }
SOL_LOCAL = 0
LOCAL_PEERCRED = 1
XUCRED_SIZE = 76
XUCRED_VERSION = 0

# Linux <sys/socket.h>: SO_PEERCRED=17; struct ucred { pid_t pid; uid_t uid; gid_t gid; }
LINUX_SO_PEERCRED = getattr(socket, "SO_PEERCRED", 17)


def get_peer_uid(conn):
    if sys.platform == "darwin":
        raw = conn.getsockopt(SOL_LOCAL, LOCAL_PEERCRED, XUCRED_SIZE)
        version, uid = struct.unpack("<II", raw[:8])
        if version != XUCRED_VERSION:
            raise PermissionError(f"unexpected xucred version {version}")
        return uid
    raw = conn.getsockopt(socket.SOL_SOCKET, LINUX_SO_PEERCRED, 12)
    _pid, uid, _gid = struct.unpack("iII", raw)
    return uid


def recv_exact(conn, n):
    chunks = []
    remaining = n
    while remaining > 0:
        chunk = conn.recv(remaining)
        if not chunk:
            raise EOFError("unexpected EOF reading request")
        chunks.append(chunk)
        remaining -= len(chunk)
    return b"".join(chunks)


def send_json(conn, obj):
    try:
        conn.sendall((json.dumps(obj) + "\n").encode("utf-8"))
    except OSError:
        pass


def validate_tenant(name, home_base="/Users", require_tenant_range=True):
    if not isinstance(name, str) or not TENANT_NAME_RE.match(name):
        raise ValueError(f"invalid tenant name: {name!r}")
    try:
        pw = pwd.getpwnam(name)
    except KeyError as exc:
        raise ValueError(f"unknown tenant user: {name}") from exc
    if require_tenant_range:
        if not (TENANT_UID_MIN <= pw.pw_uid <= TENANT_UID_MAX):
            raise ValueError(f"user {name} uid {pw.pw_uid} outside tenant range")
        if pw.pw_gid != pw.pw_uid:
            raise ValueError(f"user {name} primary gid {pw.pw_gid} != uid {pw.pw_uid}")
        expected_home = os.path.join(home_base, name)
        if pw.pw_dir != expected_home:
            raise ValueError(f"user {name} home {pw.pw_dir!r} != {expected_home!r}")
    return pw


class TenantExecServer:
    def __init__(
        self,
        sock_path,
        allow_uid=0,
        use_launchctl=True,
        drop_privs=True,
        home_base="/Users",
        require_tenant_range=True,
    ):
        self.sock_path = sock_path
        self.allow_uid = allow_uid
        self.use_launchctl = use_launchctl
        self.drop_privs = drop_privs
        self.home_base = home_base
        self.require_tenant_range = require_tenant_range
        # Serializes recvmsg(SCM_RIGHTS)+CLOEXEC with Popen so received fds
        # never leak into another concurrent tenant's child process.
        self.spawn_lock = threading.Lock()
        self.stop_event = threading.Event()
        self.server_sock = None

    def serve(self):
        if threading.current_thread() is threading.main_thread():
            signal.signal(signal.SIGPIPE, signal.SIG_IGN)

            def on_term(_signum, _frame):
                self.stop_event.set()
                if self.server_sock is not None:
                    try:
                        self.server_sock.close()
                    except OSError:
                        pass

            signal.signal(signal.SIGTERM, on_term)
            signal.signal(signal.SIGINT, on_term)

        sock_dir = os.path.dirname(os.path.abspath(self.sock_path))
        os.makedirs(sock_dir, mode=0o700, exist_ok=True)
        os.chmod(sock_dir, 0o700)
        if os.geteuid() == 0:
            os.chown(sock_dir, 0, 0)
        try:
            os.unlink(self.sock_path)
        except FileNotFoundError:
            pass

        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        old_umask = os.umask(0o177)
        try:
            srv.bind(self.sock_path)
        finally:
            os.umask(old_umask)
        os.chmod(self.sock_path, 0o600)
        if os.geteuid() == 0:
            os.chown(self.sock_path, 0, 0)
        srv.listen(64)
        srv.settimeout(0.2)
        self.server_sock = srv

        try:
            while not self.stop_event.is_set():
                try:
                    conn, _ = srv.accept()
                except socket.timeout:
                    continue
                except OSError:
                    if self.stop_event.is_set():
                        break
                    continue
                t = threading.Thread(target=self.handle_client, args=(conn,), daemon=True)
                t.start()
        finally:
            try:
                srv.close()
            except OSError:
                pass
            try:
                os.unlink(self.sock_path)
            except OSError:
                pass

    def _recv_header_and_fds(self, conn):
        readable, _, _ = select.select([conn], [], [], 5.0)
        if not readable:
            raise TimeoutError("timed out waiting for request header")
        fds = []
        with self.spawn_lock:
            conn.setblocking(False)
            try:
                data, ancdata, _flags, _addr = conn.recvmsg(
                    4, socket.CMSG_SPACE(3 * array.array("i").itemsize)
                )
            finally:
                conn.setblocking(True)
            for cmsg_level, cmsg_type, cmsg_data in ancdata:
                if cmsg_level == socket.SOL_SOCKET and cmsg_type == socket.SCM_RIGHTS:
                    arr = array.array("i")
                    arr.frombytes(
                        cmsg_data[: len(cmsg_data) - (len(cmsg_data) % arr.itemsize)]
                    )
                    for fd in arr:
                        os.set_inheritable(fd, False)
                        fds.append(fd)
        if len(data) != 4:
            for fd in fds:
                os.close(fd)
            raise ValueError(f"short header ({len(data)} bytes)")
        if len(fds) != 3:
            for fd in fds:
                os.close(fd)
            raise ValueError(f"expected 3 stdio fds, got {len(fds)}")
        (length,) = struct.unpack(">I", data)
        if length == 0 or length > MAX_REQUEST_BYTES:
            for fd in fds:
                os.close(fd)
            raise ValueError(f"invalid request length: {length}")
        return length, fds

    def _build_cmd(self, tenant, pw, argv):
        script = os.path.abspath(__file__)
        helper = [sys.executable, script, "drop-privs"]
        if not self.drop_privs:
            helper.append("--no-drop-privs")
        helper.extend(
            [
                "--home",
                pw.pw_dir,
                tenant,
                str(pw.pw_uid),
                str(pw.pw_gid),
                "--",
                *argv,
            ]
        )
        if self.use_launchctl:
            return ["/bin/launchctl", "asuser", str(pw.pw_uid), *helper]
        return helper

    def handle_client(self, conn):
        fds = []
        proc = None
        done_r = None
        done_w = None
        try:
            peer_uid = get_peer_uid(conn)
            if peer_uid != self.allow_uid:
                send_json(conn, {"error": f"peer uid {peer_uid} denied"})
                return

            length, fds = self._recv_header_and_fds(conn)
            conn.settimeout(5.0)
            payload = recv_exact(conn, length)
            conn.settimeout(None)

            req = json.loads(payload.decode("utf-8"))
            if not isinstance(req, dict):
                raise ValueError("request must be a JSON object")
            tenant = req.get("tenant")
            argv = req.get("argv")
            if not isinstance(argv, list) or not argv or not all(
                isinstance(a, str) for a in argv
            ) or not argv[0]:
                raise ValueError("argv must be a non-empty list of strings")

            pw = validate_tenant(
                tenant,
                home_base=self.home_base,
                require_tenant_range=self.require_tenant_range,
            )
            cmd = self._build_cmd(tenant, pw, argv)

            with self.spawn_lock:
                proc = subprocess.Popen(
                    cmd,
                    stdin=fds[0],
                    stdout=fds[1],
                    stderr=fds[2],
                    close_fds=True,
                    start_new_session=True,
                )
                for fd in fds:
                    os.close(fd)
                fds = []

            done_r, done_w = os.pipe()
            os.set_inheritable(done_r, False)
            os.set_inheritable(done_w, False)

            def wait_child(p, wfd):
                try:
                    p.wait()
                finally:
                    try:
                        os.close(wfd)
                    except OSError:
                        pass

            waiter = threading.Thread(target=wait_child, args=(proc, done_w), daemon=True)
            waiter.start()
            done_w = None

            while True:
                readable, _, _ = select.select([conn, done_r], [], [])
                if done_r in readable:
                    waiter.join(timeout=5.0)
                    send_json(conn, {"exit": proc.returncode})
                    return
                if conn in readable:
                    data = conn.recv(16)
                    if not data:
                        # Client died or disconnected: kill the whole child process group.
                        try:
                            os.killpg(proc.pid, signal.SIGKILL)
                        except ProcessLookupError:
                            pass
                        try:
                            proc.kill()
                        except ProcessLookupError:
                            pass
                        waiter.join(timeout=5.0)
                        return
        except Exception as exc:
            send_json(conn, {"error": str(exc)})
        finally:
            for fd in fds:
                try:
                    os.close(fd)
                except OSError:
                    pass
            if done_r is not None:
                try:
                    os.close(done_r)
                except OSError:
                    pass
            if done_w is not None:
                try:
                    os.close(done_w)
                except OSError:
                    pass
            try:
                conn.close()
            except OSError:
                pass


def ensure_stdio_fds():
    opened = []
    fds = []
    for fd in (0, 1, 2):
        try:
            fcntl.fcntl(fd, fcntl.F_GETFD)
            fds.append(fd)
        except OSError:
            mode = os.O_RDONLY if fd == 0 else os.O_WRONLY
            nfd = os.open("/dev/null", mode)
            opened.append(nfd)
            fds.append(nfd)
    return fds, opened


def run_client(sock_path, tenant, argv):
    if not TENANT_NAME_RE.match(tenant):
        print(f"tenant-execd: invalid tenant name: {tenant}", file=sys.stderr)
        return 1
    if not argv:
        print("tenant-execd: command is required", file=sys.stderr)
        return 1

    payload = json.dumps({"tenant": tenant, "argv": argv}).encode("utf-8")
    if len(payload) > MAX_REQUEST_BYTES:
        print("tenant-execd: request exceeds maximum size", file=sys.stderr)
        return 1

    conn = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        conn.connect(sock_path)
    except OSError as exc:
        print(
            f"tenant-execd: cannot connect to {sock_path} ({exc}); "
            "refusing to run tenant command in caller TCC context",
            file=sys.stderr,
        )
        return 1

    def on_signal(signum, _frame):
        try:
            conn.close()
        except OSError:
            pass
        os._exit(128 + signum)

    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)

    stdio_fds, opened = ensure_stdio_fds()
    try:
        header = struct.pack(">I", len(payload))
        conn.sendmsg(
            [header],
            [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", stdio_fds))],
        )
        conn.sendall(payload)
    finally:
        for fd in opened:
            os.close(fd)

    buf = b""
    while b"\n" not in buf:
        try:
            chunk = conn.recv(4096)
        except OSError as exc:
            print(f"tenant-execd: connection error: {exc}", file=sys.stderr)
            return 1
        if not chunk:
            print("tenant-execd: daemon closed connection without status", file=sys.stderr)
            return 1
        buf += chunk
        if len(buf) > 65536:
            print("tenant-execd: oversized daemon response", file=sys.stderr)
            return 1

    line = buf.split(b"\n", 1)[0].decode("utf-8", errors="replace")
    try:
        resp = json.loads(line)
    except json.JSONDecodeError as exc:
        print(f"tenant-execd: invalid daemon response: {exc}", file=sys.stderr)
        return 1

    if "error" in resp:
        print(f"tenant-execd: {resp['error']}", file=sys.stderr)
        return 1

    rc = int(resp.get("exit", 1))
    if rc < 0:
        return 128 + (-rc)
    return rc


def run_drop_privs(tenant, uid, gid, home, argv, drop_privs=True):
    if drop_privs:
        os.initgroups(tenant, gid)
        os.setgid(gid)
        os.setuid(uid)
        if os.getuid() != uid or os.geteuid() != uid or os.getgid() != gid or os.getegid() != gid:
            print("tenant-execd: privilege drop verification failed", file=sys.stderr)
            return 1

    os.umask(0o077)
    os.chdir(home)

    tmpdir = "/tmp"
    if sys.platform == "darwin":
        try:
            out = subprocess.check_output(
                ["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"],
                env={"PATH": "/usr/bin:/bin"},
                text=True,
            ).strip()
            if out:
                tmpdir = out
        except Exception:
            pass

    clean_env = {
        "HOME": home,
        "USER": tenant,
        "LOGNAME": tenant,
        "SHELL": "/bin/zsh",
        "PATH": DEFAULT_PATH,
        "TMPDIR": tmpdir,
    }

    prog = argv[0]
    if "/" not in prog:
        resolved = shutil.which(prog, path=clean_env["PATH"])
        if resolved is None:
            print(f"tenant-execd: command not found: {prog}", file=sys.stderr)
            return 127
        prog = resolved

    try:
        os.execve(prog, argv, clean_env)
    except FileNotFoundError:
        print(f"tenant-execd: command not found: {argv[0]}", file=sys.stderr)
        return 127
    except PermissionError:
        print(f"tenant-execd: permission denied: {argv[0]}", file=sys.stderr)
        return 126
    except OSError as exc:
        print(f"tenant-execd: exec {argv[0]}: {exc}", file=sys.stderr)
        return 126


def main(argv=None):
    parser = argparse.ArgumentParser(prog="tenant-execd.py")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_serve = sub.add_parser("serve")
    p_serve.add_argument("--socket", default=DEFAULT_SOCKET)
    p_serve.add_argument("--allow-uid", type=int, default=0)
    p_serve.add_argument("--no-launchctl", action="store_true")
    p_serve.add_argument("--no-drop-privs", action="store_true")
    p_serve.add_argument("--home-base", default="/Users")
    p_serve.add_argument("--no-tenant-range-check", action="store_true")

    p_exec = sub.add_parser("exec")
    p_exec.add_argument("--socket", default=DEFAULT_SOCKET)
    p_exec.add_argument("tenant")
    p_exec.add_argument("command", nargs=argparse.REMAINDER)

    p_drop = sub.add_parser("drop-privs")
    p_drop.add_argument("--no-drop-privs", action="store_true")
    p_drop.add_argument("--home", required=True)
    p_drop.add_argument("tenant")
    p_drop.add_argument("uid", type=int)
    p_drop.add_argument("gid", type=int)
    p_drop.add_argument("command", nargs=argparse.REMAINDER)

    args = parser.parse_args(argv)
    if args.cmd == "serve":
        srv = TenantExecServer(
            sock_path=args.socket,
            allow_uid=args.allow_uid,
            use_launchctl=not args.no_launchctl,
            drop_privs=not args.no_drop_privs,
            home_base=args.home_base,
            require_tenant_range=not args.no_tenant_range_check,
        )
        srv.serve()
        return 0
    if args.cmd == "exec":
        cmd = args.command
        if cmd and cmd[0] == "--":
            cmd = cmd[1:]
        return run_client(args.socket, args.tenant, cmd)
    if args.cmd == "drop-privs":
        cmd = args.command
        if cmd and cmd[0] == "--":
            cmd = cmd[1:]
        return run_drop_privs(
            args.tenant,
            args.uid,
            args.gid,
            args.home,
            cmd,
            drop_privs=not args.no_drop_privs,
        )
    return 2


if __name__ == "__main__":
    sys.exit(main())
