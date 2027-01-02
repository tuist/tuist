"""A smolagents code executor that runs the agent's code in a Tuist sandbox."""

from __future__ import annotations

import json
import os
import shlex
import sys
import time
import uuid
from contextlib import closing
from textwrap import dedent
from typing import Any

import requests
from requests.exceptions import RequestException
from smolagents.local_python_executor import CodeOutput
from smolagents.monitoring import AgentLogger, LogLevel
from smolagents.remote_executors import RemotePythonExecutor
from smolagents.utils import AgentError


# Runs inside the sandbox for the executor's lifetime and keeps the agent's variables in one namespace.
# It serves one snippet per connection on a Unix socket, so the sandbox needs no open port.
_KERNEL_SOURCE = r"""
import ast, json, linecache, os, socket, struct, sys, tempfile, traceback

path = sys.argv[1]
namespace = {"__name__": "__main__"}


def run(code):
    result = {"logs": "", "output": None, "error": None}
    # Tracebacks then show the snippet's lines.
    linecache.cache["<code>"] = (len(code), None, code.splitlines(True), "<code>")
    # Point file descriptors 1 and 2 at a file for the snippet, so output of
    # child processes (subprocess.run, os.system) reaches the logs too.
    capture, capture_path = tempfile.mkstemp(prefix="smolagents-output-")
    sys.stdout.flush()
    sys.stderr.flush()
    saved = os.dup(1), os.dup(2)
    os.dup2(capture, 1)
    os.dup2(capture, 2)
    try:
        tree = ast.parse(code, "<code>", "exec")
        last = None
        if tree.body and isinstance(tree.body[-1], ast.Expr):
            last = ast.Expression(tree.body.pop().value)
        exec(compile(tree, "<code>", "exec"), namespace)
        if last is not None:
            value = eval(compile(last, "<code>", "eval"), namespace)
            if value is not None:
                result["output"] = repr(value)
    except BaseException as error:
        # Leave out this kernel's own frames.
        frames = error.__traceback__
        while frames is not None and frames.tb_frame.f_code.co_filename != "<code>":
            frames = frames.tb_next
        result["error"] = {
            "name": type(error).__name__,
            "value": str(error),
            "traceback": "".join(traceback.format_exception(type(error), error, frames)),
        }
    finally:
        sys.stdout.flush()
        sys.stderr.flush()
        os.dup2(saved[0], 1)
        os.dup2(saved[1], 2)
        for fd in (*saved, capture):
            os.close(fd)
    with open(capture_path, "rb") as f:
        result["logs"] = f.read().decode("utf-8", "replace")
    os.unlink(capture_path)
    return result


if os.path.exists(path):
    os.unlink(path)
server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
server.bind(path)
server.listen(1)
while True:
    connection, _ = server.accept()
    with connection:
        try:
            chunks = []
            while True:
                chunk = connection.recv(65536)
                if not chunk:
                    break
                chunks.append(chunk)
            response = json.dumps(run(b"".join(chunks).decode("utf-8"))).encode("ascii")
            # The length comes first: processes the snippet forked inherit this
            # connection, so the client cannot wait for it to close.
            connection.sendall(struct.pack(">Q", len(response)) + response)
        except Exception:
            traceback.print_exc()
"""

# Runs once per snippet: hands the code to the kernel and prints its JSON answer.
_CLIENT_SOURCE = r"""
import os, socket, struct, sys, time

request_file = os.environ.get("SMOLAGENTS_CODE_FILE")
if request_file:
    with open(request_file, "rb") as f:
        code = f.read()
    os.unlink(request_file)
else:
    code = os.environ["SMOLAGENTS_CODE"].encode("utf-8")

deadline = time.time() + 60
while True:
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        client.connect(sys.argv[1])
        break
    except OSError:
        client.close()
        if time.time() > deadline:
            sys.exit("The smolagents kernel is not running in this sandbox.")
        time.sleep(0.1)
client.sendall(code)
client.shutdown(socket.SHUT_WR)


def read(size):
    data = b""
    while len(data) < size:
        chunk = client.recv(min(65536, size - len(data)))
        if not chunk:
            sys.exit("The smolagents kernel closed the connection before answering.")
        data += chunk
    return data


(size,) = struct.unpack(">Q", read(8))
sys.stdout.buffer.write(read(size))
"""


class TuistExecutor(RemotePythonExecutor):
    """
    Runs a smolagents `CodeAgent`'s code in a [Tuist sandbox](https://tuist.dev/en/docs/guides/features/sandboxes),
    on Linux or macOS. Pass it to an agent as `CodeAgent(executor=TuistExecutor(...))`.

    The executor starts a Python process in the sandbox that keeps the agent's variables and imports between
    steps, and sends it each code snippet through the Tuist sandboxes API. It needs no open port in the sandbox.

    Args:
        additional_imports: Python packages to install in the sandbox. Standard-library modules are skipped.
        logger: Logger for output and errors. Defaults to an `AgentLogger` at `LogLevel.INFO`.
        allow_pickle: Whether to fall back to pickle for values JSON cannot represent. Only enable it when you
            trust the sandbox, since unpickling can run arbitrary code.
        platform: `"linux"` for an Ubuntu sandbox, or `"darwin"` for a macOS sandbox with Xcode.
        token: Tuist account token with the `account:sandboxes:write` scope. Defaults to `TUIST_TOKEN`.
        account_handle: Handle of the account that owns the sandbox. Defaults to `TUIST_ACCOUNT_HANDLE`.
        url: Tuist server URL. Defaults to `TUIST_URL`, or `https://tuist.dev`.
        create_kwargs: Additional fields for the sandbox creation request, such as `lifetime_seconds`.
        capacity_wait_seconds: How long to keep retrying while every sandbox host is busy.
    """

    _KERNEL_SOCKET = "/tmp/smolagents-kernel.sock"
    _PYTHON = '"$HOME/.smolagents/venv/bin/python"'
    # Larger snippets, such as variables sent at the start of a run, go through a file instead of the environment.
    _INLINE_CODE_LIMIT = 64 * 1024
    _RETRIED_CODES = {"sandbox_busy", "account_busy", "node_not_connected", "node_disconnected"}
    _RETRY_SECONDS = 60

    def __init__(
        self,
        additional_imports: list[str] | None = None,
        logger: AgentLogger | None = None,
        allow_pickle: bool = False,
        platform: str = "linux",
        token: str | None = None,
        account_handle: str | None = None,
        url: str | None = None,
        create_kwargs: dict[str, Any] | None = None,
        capacity_wait_seconds: int = 300,
    ):
        super().__init__(additional_imports or [], logger or AgentLogger(LogLevel.INFO), allow_pickle=allow_pickle)
        token = token or os.environ.get("TUIST_TOKEN")
        account_handle = account_handle or os.environ.get("TUIST_ACCOUNT_HANDLE")
        if not token or not account_handle:
            raise ValueError(
                "TuistExecutor needs a Tuist account token with the account:sandboxes:write scope and the account "
                "handle: set TUIST_TOKEN and TUIST_ACCOUNT_HANDLE, or pass token and account_handle."
            )
        url = (url or os.environ.get("TUIST_URL") or "https://tuist.dev").rstrip("/")
        self.base_url = f"{url}/api/accounts/{account_handle}/sandboxes"
        self.session = requests.Session()
        self.session.headers.update({"Authorization": f"Bearer {token}", "User-Agent": "tuist-smolagents"})
        self.platform = platform

        self.logger.log(f"Creating Tuist {platform} sandbox...", level=LogLevel.INFO)
        self.sandbox_id = self._create_sandbox({"platform": platform, **(create_kwargs or {})}, capacity_wait_seconds)
        try:
            self._run_command(
                dedent(f"""\
                    set -e
                    if [ ! -x {self._PYTHON} ]; then
                      for python in /opt/homebrew/bin/python3 /usr/local/bin/python3 python3; do
                        if command -v "$python" >/dev/null 2>&1; then break; fi
                      done
                      "$python" -m venv "$HOME/.smolagents/venv"
                    fi
                """)
            )
            self.kernel_command_id = self._start_command(
                f'exec {self._PYTHON} -u -c "$SMOLAGENTS_KERNEL" {self._KERNEL_SOCKET}',
                env={"SMOLAGENTS_KERNEL": _KERNEL_SOURCE},
                timeout_ms=6 * 60 * 60 * 1000,
            )["id"]
            self.installed_packages = self.install_packages(self.additional_imports)
            self.logger.log(f"Tuist sandbox {self.sandbox_id} is running", level=LogLevel.INFO)
        except Exception as e:
            self.cleanup()
            raise RuntimeError(f"Failed to initialize Tuist sandbox: {e}") from e

    def run_code_raise_errors(self, code: str) -> CodeOutput:
        """Runs `code` in the sandbox's Python process and returns its output, logs and final answer."""
        env = {"SMOLAGENTS_CLIENT": _CLIENT_SOURCE}
        encoded = code.encode("utf-8")
        if len(encoded) > self._INLINE_CODE_LIMIT:
            path = f"/tmp/smolagents-code-{uuid.uuid4().hex}.py"
            self._request(
                "PUT",
                "/files",
                params={"path": path},
                data=encoded,
                headers={"Content-Type": "application/octet-stream"},
            )
            env["SMOLAGENTS_CODE_FILE"] = path
        else:
            env["SMOLAGENTS_CODE"] = code
        exit_code, stdout, stderr = self._run_command(
            f'exec {self._PYTHON} -c "$SMOLAGENTS_CLIENT" {self._KERNEL_SOCKET}', env=env, check=False
        )
        if exit_code != 0:
            raise RuntimeError(f"Could not reach the Python process in the Tuist sandbox: {stderr or stdout}")
        result = json.loads(stdout)
        logs = result["logs"]
        error = result["error"]
        if error:
            if error["name"] == RemotePythonExecutor.FINAL_ANSWER_EXCEPTION:
                final_answer = self._deserialize_final_answer(error["value"], self.allow_pickle)
                return CodeOutput(output=final_answer, logs=logs, is_final_answer=True)
            raise AgentError(
                f"{logs}\nExecuting code yielded an error:\n{error['name']}\n{error['value']}\n{error['traceback']}",
                self.logger,
            )
        return CodeOutput(output=result["output"], logs=logs, is_final_answer=False)

    def install_packages(self, additional_imports: list[str]) -> list[str]:
        # Authorized imports such as `subprocess` come from the standard library, which pip cannot install.
        roots = dict.fromkeys(p.split(".")[0] for p in additional_imports)
        packages = [p for p in roots if p not in sys.stdlib_module_names and p != "*"]
        if packages:
            self.logger.log(f"Installing packages: {', '.join(packages)}", level=LogLevel.INFO)
            exit_code, stdout, stderr = self._run_command(
                f"{self._PYTHON} -m pip install --disable-pip-version-check -q "
                + " ".join(shlex.quote(package) for package in packages),
                check=False,
            )
            if exit_code != 0:
                self.logger.log_error(f"Failed to install packages (exit code {exit_code}): {stderr or stdout}")
                return []
        return additional_imports

    def cleanup(self):
        """Deletes the Tuist sandbox."""
        if getattr(self, "sandbox_id", None) is None:
            return
        try:
            self.logger.log(f"Deleting Tuist sandbox {self.sandbox_id}...", level=LogLevel.INFO)
            response = self.session.delete(f"{self.base_url}/{self.sandbox_id}", timeout=60)
            if response.status_code not in (200, 202, 204, 404):
                raise RuntimeError(f"Status {response.status_code}: {response.text}")
            self.sandbox_id = None
            self.logger.log("Sandbox cleanup completed", level=LogLevel.INFO)
        except Exception as e:
            self.logger.log_error(f"Error during cleanup: {e}")

    def delete(self):
        """Deletes the Tuist sandbox."""
        self.cleanup()

    def _create_sandbox(self, body: dict[str, Any], capacity_wait_seconds: int) -> str:
        deadline = time.time() + capacity_wait_seconds
        while True:
            response = self.session.post(self.base_url, json=body, timeout=120)
            if response.status_code == 503 and self._error_code(response) == "fleet_busy" and time.time() < deadline:
                # The server already waited about 25 seconds for room before answering.
                self.logger.log("Every Tuist sandbox host is busy, retrying...", level=LogLevel.INFO)
                time.sleep(min(int(response.headers.get("retry-after", "5")), 30))
                continue
            self._raise_for_status(response)
            return response.json()["id"]

    def _start_command(self, script: str, env: dict[str, str], timeout_ms: int | None = None, wait_seconds: int = 0):
        body = {
            "id": str(uuid.uuid4()),
            "command": "/bin/sh",
            "args": ["-c", script],
            "env": env,
            "wait_seconds": wait_seconds,
        }
        if timeout_ms:
            body["timeout_ms"] = timeout_ms
        # The command ID makes a retried start answer the command the first request started.
        return self._request("POST", "/commands", json=body).json()

    def _run_command(self, script: str, env: dict[str, str] | None = None, check: bool = True) -> tuple[int, str, str]:
        command = self._start_command(script, env or {}, wait_seconds=10)
        stdout, stderr = command.get("stdout", ""), command.get("stderr", "")
        status, exit_code = command["status"], command.get("exit_code")
        if not command.get("complete"):
            stdout_offset, stderr_offset = command.get("stdout_offset", 0), command.get("stderr_offset", 0)
            status = None
            while status is None:
                # Failing to connect raises once `_request` stops retrying.
                response = self._request(
                    "GET",
                    f"/commands/{command['id']}/logs",
                    params={"stdout_offset": stdout_offset, "stderr_offset": stderr_offset},
                    stream=True,
                )
                # The server ends a log stream after about 50 minutes, and a dropped connection or a command
                # quiet for longer than the read timeout ends it sooner; reconnecting continues from the offsets.
                try:
                    with closing(response):
                        for line in response.iter_lines():
                            if not line:
                                continue
                            event = json.loads(line)
                            if event["type"] == "stdout":
                                stdout += event["data"]
                                stdout_offset = event["offset"]
                            elif event["type"] == "stderr":
                                stderr += event["data"]
                                stderr_offset = event["offset"]
                            elif event["type"] == "exit":
                                status, exit_code = event["status"], event["exit_code"]
                            elif event["type"] == "error":
                                raise RuntimeError(f"Tuist sandbox command failed: {event.get('message')}")
                except RequestException:
                    time.sleep(1)
        if exit_code is None:
            exit_code = -1
        if check and (status != "exited" or exit_code != 0):
            raise RuntimeError(f"Command {status} with exit code {exit_code}: {stderr or stdout}")
        return exit_code, stdout, stderr

    def _request(self, method: str, path: str, **kwargs) -> requests.Response:
        deadline = time.time() + self._RETRY_SECONDS
        while True:
            try:
                response = self.session.request(
                    method, f"{self.base_url}/{self.sandbox_id}{path}", timeout=90, **kwargs
                )
            except RequestException:
                if time.time() > deadline:
                    raise
                time.sleep(1)
                continue
            retry = response.status_code in (502, 503, 504) or self._error_code(response) in self._RETRIED_CODES
            if retry and time.time() < deadline:
                time.sleep(1)
                continue
            self._raise_for_status(response)
            return response

    @staticmethod
    def _error_code(response: requests.Response) -> str | None:
        if response.ok:
            return None
        try:
            return response.json().get("code")
        except ValueError:
            return None

    @staticmethod
    def _raise_for_status(response: requests.Response):
        if not response.ok:
            raise RuntimeError(
                f"Tuist sandbox API {response.request.method} {response.url} failed with "
                f"{response.status_code}: {response.text}"
            )
