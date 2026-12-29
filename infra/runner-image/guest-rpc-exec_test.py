"""Run as runner on macOS after installing guest-rpc-exec.sh."""

import json
import os
import pathlib
import pty
import pwd
import signal
import subprocess
import tempfile
import time


wrapper = "/opt/tuist/guest-rpc-exec.sh"
env = dict(os.environ, TUIST_WRAPPER_TEST="space and $literal", HOME="/Users/runner", PATH="/usr/bin:/bin")
code = """import json, os, sys
print(json.dumps(dict(uid=os.getuid(), cwd=os.getcwd(), home=os.environ['HOME'], value=os.environ['TUIST_WRAPPER_TEST'], path=os.environ['PATH'], args=sys.argv[1:], stdin=sys.stdin.read())))
print('stderr sentinel', file=sys.stderr)
sys.exit(23)
"""
result = subprocess.run(
    [wrapper, "/usr/bin/python3", "-c", code, "a b", "$literal", ""],
    env=env, cwd="/private/tmp", input="stdin sentinel\n", text=True, capture_output=True, timeout=30,
)
assert result.returncode == 23, (result.returncode, result.stderr)
assert json.loads(result.stdout) == dict(
    uid=pwd.getpwnam("runner").pw_uid, cwd="/private/tmp", home="/Users/runner",
    value=env["TUIST_WRAPPER_TEST"], path=env["PATH"], args=["a b", "$literal", ""], stdin="stdin sentinel\n",
), result.stdout
assert result.stderr == "stderr sentinel\n", result.stderr
print("PASS: identity, cwd, environment, arguments, stdin, stdout, stderr and exit status", flush=True)

for tty in (False, True):
    with tempfile.TemporaryDirectory() as directory:
        marker = pathlib.Path(directory) / "child.pid"
        command = [wrapper, "/bin/sh", "-c", 'echo $$ > "$1"; exec /bin/sleep 120', "sh", str(marker)]
        if tty:
            pid, fd = pty.fork()
            if pid == 0:
                os.execv(wrapper, command)
        else:
            # Keep the RPC's stdout away from the child, so a hung wrapper fails
            # this check instead of holding the whole command open.
            process = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            pid = process.pid
        try:
            for _ in range(100):
                if marker.exists() and marker.read_text().strip():
                    break
                time.sleep(.05)
            child = int(marker.read_text())
            os.killpg(pid, signal.SIGKILL)
            if tty:
                os.waitpid(pid, 0)
            else:
                process.wait(timeout=5)
            time.sleep(.2)
            state = subprocess.run(
                ["/bin/ps", "-o", "stat=", "-p", str(child)], capture_output=True, text=True, check=False,
            ).stdout.strip()
            assert not state or state.startswith("Z"), ("command survived cancellation", tty, child, state)
            print(f"PASS: process-group cancellation (tty={tty})", flush=True)
        finally:
            try:
                os.killpg(pid, signal.SIGKILL)
            except OSError:
                pass
            if tty:
                os.close(fd)
            if marker.exists():
                subprocess.run(["/bin/kill", "-KILL", marker.read_text().strip()], stderr=subprocess.DEVNULL, check=False)
