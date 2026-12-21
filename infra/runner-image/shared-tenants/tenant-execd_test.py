#!/usr/bin/env python3
"""Unit and integration tests for tenant-execd.py (runs on Linux and macOS)."""

import importlib.util
import os
import pwd
import signal
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "tenant-execd.py")


def load_module():
    spec = importlib.util.spec_from_file_location("tenant_execd", SCRIPT)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


mod = load_module()


class TenantExecdTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="tenant-execd-test-")
        self.sock_dir = os.path.join(self.tmp.name, "run")
        self.sock_path = os.path.join(self.sock_dir, "exec.sock")
        self.home_base = os.path.join(self.tmp.name, "Users")
        self.tenant_home = os.path.join(self.home_base, "talpha")
        os.makedirs(self.tenant_home, mode=0o700)
        self.uid = os.geteuid()
        self.gid = os.getegid()

        self.fake_pw = pwd.struct_passwd(
            ("talpha", "*", self.uid, self.gid, "Tuist tenant talpha", self.tenant_home, "/bin/zsh")
        )
        self.real_getpwnam = pwd.getpwnam

        def fake_getpwnam(name):
            if name == "talpha":
                return self.fake_pw
            if name == "tbaduid":
                return pwd.struct_passwd(
                    ("tbaduid", "*", 501, 501, "Bad uid", os.path.join(self.home_base, "tbaduid"), "/bin/zsh")
                )
            if name == "tbadgid":
                return pwd.struct_passwd(
                    ("tbadgid", "*", 700, 20, "In staff", os.path.join(self.home_base, "tbadgid"), "/bin/zsh")
                )
            if name == "tbadhome":
                return pwd.struct_passwd(
                    ("tbadhome", "*", 701, 701, "Wrong home", "/Users/runner", "/bin/zsh")
                )
            return self.real_getpwnam(name)

        self.pw_patch = mock.patch("pwd.getpwnam", side_effect=fake_getpwnam)
        self.pw_patch.start()

        self.server = mod.TenantExecServer(
            sock_path=self.sock_path,
            allow_uid=self.uid,
            use_launchctl=False,
            drop_privs=False,
            home_base=self.home_base,
            require_tenant_range=False,
        )
        self.thread = threading.Thread(target=self.server.serve, daemon=True)
        self.thread.start()
        deadline = time.monotonic() + 5.0
        while not os.path.exists(self.sock_path):
            if time.monotonic() > deadline:
                self.fail("daemon socket did not appear")
            time.sleep(0.02)

    def tearDown(self):
        self.server.stop_event.set()
        if self.server.server_sock is not None:
            try:
                self.server.server_sock.close()
            except OSError:
                pass
        self.thread.join(timeout=3.0)
        self.pw_patch.stop()
        self.tmp.cleanup()

    def run_cli(self, *args, input_bytes=None, env=None):
        return subprocess.run(
            [sys.executable, SCRIPT, "exec", "--socket", self.sock_path, *args],
            input=input_bytes,
            capture_output=True,
            env=env,
            timeout=10,
        )

    def test_socket_permissions(self):
        dir_mode = stat.S_IMODE(os.stat(self.sock_dir).st_mode)
        sock_mode = stat.S_IMODE(os.stat(self.sock_path).st_mode)
        self.assertEqual(dir_mode, 0o700)
        self.assertEqual(sock_mode, 0o600)

    def test_stdout_stderr_stdin_and_exit_code(self):
        res = self.run_cli(
            "talpha",
            "--",
            "/bin/sh",
            "-c",
            "read line; echo out:$line; echo err:$line >&2; exit 7",
            input_bytes=b"hello\n",
        )
        self.assertEqual(res.returncode, 7)
        self.assertEqual(res.stdout, b"out:hello\n")
        self.assertEqual(res.stderr, b"err:hello\n")

    def test_empty_argument_preserved(self):
        res = self.run_cli(
            "talpha",
            "--",
            "/bin/sh",
            "-c",
            'printf "%d:%s:%s" "$#" "$1" "$2"',
            "sh",
            "",
            "second",
        )
        self.assertEqual(res.returncode, 0)
        self.assertEqual(res.stdout, b"2::second")

    def test_clean_environment_cwd_and_umask(self):
        env = dict(os.environ)
        env["SECRET_CALLER_TOKEN"] = "must-not-leak"
        res = self.run_cli(
            "talpha",
            "--",
            "/bin/sh",
            "-c",
            'printf "secret=%s\\nhome=%s\\nuser=%s\\npwd=%s\\numask=%s\\n" '
            '"${SECRET_CALLER_TOKEN:-}" "$HOME" "$USER" "$(pwd)" "$(umask)"',
            env=env,
        )
        self.assertEqual(res.returncode, 0)
        lines = dict(line.split("=", 1) for line in res.stdout.decode().splitlines())
        self.assertEqual(lines["secret"], "")
        self.assertEqual(lines["home"], self.tenant_home)
        self.assertEqual(lines["user"], "talpha")
        self.assertEqual(os.path.realpath(lines["pwd"]), os.path.realpath(self.tenant_home))
        self.assertEqual(lines["umask"], "0077")

    def test_command_not_found_returns_127(self):
        res = self.run_cli("talpha", "--", "definitely-not-a-real-binary-xyz")
        self.assertEqual(res.returncode, 127)

    def test_fail_closed_when_daemon_missing(self):
        missing = os.path.join(self.tmp.name, "missing.sock")
        res = subprocess.run(
            [sys.executable, SCRIPT, "exec", "--socket", missing, "talpha", "--", "/bin/true"],
            capture_output=True,
            timeout=10,
        )
        self.assertNotEqual(res.returncode, 0)
        self.assertIn(b"refusing to run tenant command", res.stderr)

    def test_rejects_invalid_tenants(self):
        for bad in ("root", "runner", "admin", "../talpha", "talpha;id", "TALPHA"):
            res = self.run_cli(bad, "--", "/bin/true")
            self.assertNotEqual(res.returncode, 0, f"expected rejection for {bad!r}")

    def test_validate_tenant_range_and_invariants(self):
        with self.assertRaises(ValueError):
            mod.validate_tenant("tbaduid", home_base=self.home_base, require_tenant_range=True)
        with self.assertRaises(ValueError):
            mod.validate_tenant("tbadgid", home_base=self.home_base, require_tenant_range=True)
        with self.assertRaises(ValueError):
            mod.validate_tenant("tbadhome", home_base=self.home_base, require_tenant_range=True)

    def test_peer_uid_mismatch_rejected(self):
        self.server.allow_uid = self.uid + 1
        try:
            res = self.run_cli("talpha", "--", "/bin/true")
            self.assertNotEqual(res.returncode, 0)
            self.assertIn(b"denied", res.stderr)
        finally:
            self.server.allow_uid = self.uid

    def test_concurrent_executions_no_fd_leak(self):
        results = {}
        errors = []

        def worker(i):
            try:
                res = self.run_cli(
                    "talpha",
                    "--",
                    "/bin/sh",
                    "-c",
                    f"sleep 0.05; echo worker-{i}",
                )
                results[i] = (res.returncode, res.stdout.decode().strip())
            except Exception as exc:
                errors.append(exc)

        threads = [threading.Thread(target=worker, args=(i,)) for i in range(12)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=10)
        self.assertEqual(errors, [])
        self.assertEqual(len(results), 12)
        for i in range(12):
            self.assertEqual(results[i], (0, f"worker-{i}"))

    def test_client_sigkill_kills_daemon_child_process_group(self):
        pidfile = os.path.join(self.tenant_home, "child.pid")
        proc = subprocess.Popen(
            [
                sys.executable,
                SCRIPT,
                "exec",
                "--socket",
                self.sock_path,
                "talpha",
                "--",
                "/bin/sh",
                "-c",
                f"echo $$ > {pidfile}; sleep 60",
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        deadline = time.monotonic() + 5.0
        while not os.path.exists(pidfile) or os.path.getsize(pidfile) == 0:
            if time.monotonic() > deadline:
                proc.kill()
                self.fail("child did not write pidfile")
            time.sleep(0.02)
        with open(pidfile) as f:
            child_pid = int(f.read().strip())
        # Verify child is alive.
        os.kill(child_pid, 0)

        # Hard-kill the client (simulating run_for timeout or tart exec death).
        proc.kill()
        proc.wait(timeout=5)
        proc.stdout.close()
        proc.stderr.close()

        # Daemon must notice EOF on the control socket and SIGKILL the child group.
        deadline = time.monotonic() + 5.0
        alive = True
        while time.monotonic() < deadline:
            try:
                os.kill(child_pid, 0)
            except ProcessLookupError:
                alive = False
                break
            time.sleep(0.05)
        self.assertFalse(alive, f"child pid {child_pid} survived client SIGKILL")


if __name__ == "__main__":
    unittest.main()
