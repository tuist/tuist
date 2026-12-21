"""Tuist sandbox backend for Deep Agents."""

from __future__ import annotations

import asyncio
import shlex
import uuid
from typing import Any, Literal

import httpx
from deepagents.backends.protocol import (
    ASYNC_GREP_TIMEOUT,
    ExecuteOffloadResult,
    ExecuteResponse,
    FileDownloadResponse,
    FileUploadResponse,
    GlobResult,
    GrepResult,
    LsResult,
    ReadResult,
    WriteResult,
)
from deepagents.backends.sandbox import BaseSandbox, _build_grep_cmd, _parse_grep_output

from langchain_tuist.client import (
    TuistSandboxAPIError,
    TuistSandboxAuthenticationError,
    TuistSandboxClient,
)

Platform = Literal["linux", "darwin"]

DEFAULT_COMMAND_TIMEOUT = 30 * 60
TIMEOUT_EXIT_CODE = 124
CANCELLED_EXIT_CODE = 143

# The API's longest command timeout.
_MAX_COMMAND_TIMEOUT_MS = 21_600_000
# A command start waits this long for a short command to end and answers with
# its output, so most commands take one request.
_START_WAIT_SECONDS = 10
# A command's script travels as one environment string, which Linux caps at
# 128 KiB (MAX_ARG_STRLEN). Larger scripts are written to a file first.
_INLINE_COMMAND_BYTES = 96 * 1024
# `PUT .../files` takes bodies up to 50 MiB; larger files go through a
# presigned upload the sandbox downloads with curl.
_FILES_ENDPOINT_MAX_BYTES = 50 * 1024 * 1024
# Output kept per command before `truncated` is set. Deep Agents offloads
# large output to a file in the sandbox before it reaches here.
DEFAULT_MAX_OUTPUT_BYTES = 10 * 1024 * 1024

_ARTIFACT_PREFIXES = ("/large_tool_results/", "/conversation_history/", "/blobs/")
_DARWIN_ARTIFACT_ROOT = "/tmp/deepagents"  # noqa: S108

_LARGE_WRITE_SCRIPT = 'mkdir -p -- "$(dirname -- "$1")" && curl -fsSL --retry 3 -o "$1" -- "$2"'


def _combine(stdout: str, stderr: str) -> str:
    if stdout and stderr:
        return stdout + ("" if stdout.endswith("\n") else "\n") + stderr
    return stdout or stderr


def _file_error(error: TuistSandboxAPIError) -> str:
    """Maps a files endpoint error to Deep Agents' `FileOperationError` names."""
    if error.code == "file_not_found":
        return "file_not_found"
    if error.code == "not_a_file":
        return "is_directory"
    if error.code == "invalid_request":
        return "invalid_path"
    text = str(error)
    if "Permission denied" in text or "Operation not permitted" in text or "Read-only file system" in text:
        return "permission_denied"
    if "Is a directory" in text:
        return "is_directory"
    if "No such file or directory" in text or "Not a directory" in text:
        return "file_not_found"
    return text


class TuistSandbox(BaseSandbox):
    """Deep Agents backend backed by a Tuist sandbox: a Linux microVM or a macOS VM with Xcode.

    Wrap a sandbox you created with `TuistSandbox.create()` or reattached with
    `TuistSandbox.connect()`, then pass it as `backend=` to `create_deep_agent`.

    `execute()` runs each command as a detached sandbox command, so commands can
    run for hours without hitting gateway timeouts, and a short one answers in a
    single request. `upload_files()` and `download_files()` move raw bytes
    through the Sandboxes API's file endpoints; the other file tools run Deep
    Agents' own scripts through `execute()`.
    """

    enable_capture_offload = True

    def __init__(
        self,
        *,
        sandbox_id: str,
        client: TuistSandboxClient | None = None,
        sandbox: dict[str, Any] | None = None,
        timeout: int = DEFAULT_COMMAND_TIMEOUT,
        max_output_bytes: int = DEFAULT_MAX_OUTPUT_BYTES,
    ) -> None:
        """Wrap an existing Tuist sandbox.

        Args:
            sandbox_id: The sandbox's ID.
            client: API client. Defaults to one configured from `TUIST_TOKEN`,
                `TUIST_ACCOUNT_HANDLE` and `TUIST_URL`.
            sandbox: The sandbox as the API returned it, if already fetched.
            timeout: Default command timeout in seconds when `execute()` gets
                none. `0` means the API's maximum, six hours.
            max_output_bytes: Output kept per command; beyond it the result is
                cut and marked `truncated`.
        """
        self._client = client or TuistSandboxClient()
        self._sandbox_id = sandbox_id
        self._record = sandbox
        self._default_timeout = timeout
        self._max_output_bytes = max_output_bytes

    # Lifecycle

    @classmethod
    def create(
        cls,
        *,
        platform: Platform | None = None,
        xcode_version: str | None = None,
        os_version: str | None = None,
        repository: str | None = None,
        template: str | None = None,
        vcpus: int | None = None,
        memory_mb: int | None = None,
        workspace_gb: int | None = None,
        guaranteed_vcpus: int | None = None,
        lifetime_seconds: int | None = None,
        client: TuistSandboxClient | None = None,
        timeout: int = DEFAULT_COMMAND_TIMEOUT,
        **client_kwargs: Any,
    ) -> TuistSandbox:
        """Create a sandbox and return its backend once it runs.

        A Linux sandbox boots in about a second, a macOS one in seconds to a
        minute. Pass `platform="darwin"` (or an `xcode_version`) for a macOS VM
        on Apple silicon with Xcode and the iOS Simulator.

        Args:
            platform: `linux` (default) or `darwin`.
            xcode_version: macOS: the exact Xcode version, such as `26.1.1`.
            os_version: macOS: the macOS release, such as `macos-27`.
            repository: macOS: a GitHub `owner/name` connected to the account,
                booted from its prebuild with the default branch checked out.
            template: Tuist sandbox template.
            vcpus: Linux 2, 4 or 8; macOS 8.
            memory_mb: Memory in MiB.
            workspace_gb: Workspace disk, 1 to 100 GB.
            guaranteed_vcpus: Linux: the vCPUs the sandbox is guaranteed.
            lifetime_seconds: Time the sandbox runs after each create or resume
                before it is paused and archived (default two hours, at most a
                day). Extend it with `extend()`.
            client: API client; otherwise built from `client_kwargs`
                (`token`, `account_handle`, `base_url`) and the environment.
            timeout: Default command timeout in seconds.
        """
        client = client or TuistSandboxClient(**client_kwargs)
        body = {
            key: value
            for key, value in {
                "platform": platform,
                "xcode_version": xcode_version,
                "os_version": os_version,
                "repository": repository,
                "template": template,
                "vcpus": vcpus,
                "memory_mb": memory_mb,
                "workspace_gb": workspace_gb,
                "guaranteed_vcpus": guaranteed_vcpus,
                "lifetime_seconds": lifetime_seconds,
            }.items()
            if value is not None
        }
        # A macOS create can take a minute, and when every host is busy the
        # server waits up to 25 s more before it answers `fleet_busy`.
        record = client.json("POST", "", json_body=body, timeout=180)
        return cls(sandbox_id=record["id"], client=client, sandbox=record, timeout=timeout)

    @classmethod
    def connect(
        cls,
        sandbox_id: str,
        *,
        client: TuistSandboxClient | None = None,
        timeout: int = DEFAULT_COMMAND_TIMEOUT,
        **client_kwargs: Any,
    ) -> TuistSandbox:
        """Reattach a sandbox, resuming it when paused or restoring it when archived."""
        client = client or TuistSandboxClient(**client_kwargs)
        record = client.json("GET", f"/{sandbox_id}", retry=True)
        if record.get("state") != "running":
            record = client.json("POST", f"/{sandbox_id}/resume", timeout=180)
        return cls(sandbox_id=sandbox_id, client=client, sandbox=record, timeout=timeout)

    def refresh(self) -> dict[str, Any]:
        """Fetch the sandbox's current state from the API."""
        self._record = self._client.json("GET", f"/{self._sandbox_id}", retry=True)
        return self._record

    def pause(self) -> dict[str, Any]:
        """Pause the sandbox. Its files persist; the next command resumes it."""
        try:
            self._record = self._client.json("POST", f"/{self._sandbox_id}/pause", timeout=180)
        except TuistSandboxAPIError as error:
            # The server pauses idle sandboxes itself, seconds after their last
            # command on hosts shared with CI, so the sandbox may already be paused.
            if error.code != "invalid_state" or self.refresh()["state"] not in ("paused", "archived"):
                raise
        return self._record

    def extend(self, lifetime_seconds: int | None = None) -> dict[str, Any]:
        """Start the sandbox's lifetime again from now."""
        body = {} if lifetime_seconds is None else {"lifetime_seconds": lifetime_seconds}
        self._record = self._client.json("POST", f"/{self._sandbox_id}/extend", json_body=body)
        return self._record

    def kill(self) -> None:
        """Delete the sandbox and everything in it. (`delete()` is Deep Agents' file delete.)"""
        self._client.request("DELETE", f"/{self._sandbox_id}", timeout=180)

    # Backend protocol

    @property
    def id(self) -> str:
        """The Tuist sandbox ID."""
        return self._sandbox_id

    @property
    def platform(self) -> Platform:
        """`linux` or `darwin`."""
        record = self._record or self.refresh()
        return record.get("platform") or "linux"

    @property
    def client(self) -> TuistSandboxClient:
        return self._client

    def execute(self, command: str, *, timeout: int | None = None) -> ExecuteResponse:
        """Run a shell command in the sandbox with `bash -l` and return its combined output.

        Args:
            command: Shell command string. Relative paths resolve against the
                sandbox's workspace (`/workspace` on Linux, `~/work` on macOS).
            timeout: Seconds before the command is killed (exit code 124).
                `None` uses the backend's default; `0` the API's six-hour maximum.
        """
        effective = self._default_timeout if timeout is None else timeout
        if effective < 0:
            msg = f"timeout must be non-negative, got {effective}"
            raise ValueError(msg)
        timeout_ms = _MAX_COMMAND_TIMEOUT_MS if effective == 0 else min(effective * 1000, _MAX_COMMAND_TIMEOUT_MS)
        try:
            return self._run(command, timeout_ms)
        except TuistSandboxAuthenticationError:
            raise
        except (TuistSandboxAPIError, httpx.HTTPError) as error:
            return ExecuteResponse(output=f"Error executing command: {error}", exit_code=1)

    def _run(self, command: str, timeout_ms: int) -> ExecuteResponse:
        script_path = None
        if len(command.encode("utf-8")) > _INLINE_COMMAND_BYTES:
            # Sourced, so `exit`, `cd` and variables behave as in an inline command.
            script_path = f"/tmp/.tuist-deepagents-{uuid.uuid4().hex}.sh"  # noqa: S108
            self._put_file(script_path, command.encode("utf-8"))
            quoted = shlex.quote(script_path)
            command = f"trap 'rm -f {quoted}' EXIT\n. {quoted}"

        started = self._client.json(
            "POST",
            f"/{self._sandbox_id}/commands",
            json_body={
                "id": str(uuid.uuid4()),
                "command": command,
                "timeout_ms": timeout_ms,
                "wait_seconds": _START_WAIT_SECONDS,
            },
            retry=True,
            timeout=90,
        )
        stdout = [started.get("stdout") or ""]
        stderr = [started.get("stderr") or ""]
        status = started.get("status")
        exit_code = started.get("exit_code")
        if not started.get("complete"):
            for event in self._client.stream_logs(
                self._sandbox_id,
                started["id"],
                started.get("stdout_offset", 0),
                started.get("stderr_offset", 0),
            ):
                if event["type"] == "stdout":
                    stdout.append(event["data"])
                elif event["type"] == "stderr":
                    stderr.append(event["data"])
                elif event["type"] == "exit":
                    status = event["status"]
                    exit_code = event.get("exit_code")
        output = _combine("".join(stdout), "".join(stderr))
        if status == "timed_out":
            output = _combine(output, f"Command timed out after {timeout_ms // 1000} seconds")
            exit_code = TIMEOUT_EXIT_CODE if exit_code is None else exit_code
        elif status == "cancelled" and exit_code is None:
            exit_code = CANCELLED_EXIT_CODE
        elif status == "lost":
            output = _combine(output, "The command ended without an exit code, for example because the sandbox restarted.")
        truncated = len(output.encode("utf-8")) > self._max_output_bytes
        if truncated:
            output = output.encode("utf-8")[: self._max_output_bytes].decode("utf-8", errors="ignore")
        return ExecuteResponse(output=output, exit_code=exit_code, truncated=truncated)

    # Deep Agents keeps offloaded tool output and conversation history under
    # `/large_tool_results/`, `/conversation_history/` and `/blobs/`. macOS's
    # root volume is sealed read-only (even for root), so on darwin those
    # paths live under /tmp/deepagents instead. Every file tool and transfer
    # maps them, so the paths the middleware hands the agent keep working;
    # listings and matches name the real /tmp/deepagents paths.
    def _artifact_path(self, path: str) -> str:
        if self.platform == "darwin" and (path + "/").startswith(_ARTIFACT_PREFIXES):
            return _DARWIN_ARTIFACT_ROOT + path
        return path

    def execute_with_offload(self, command: str, capture_path: str, **kwargs: Any) -> ExecuteOffloadResult:
        return super().execute_with_offload(command, self._artifact_path(capture_path), **kwargs)

    async def aexecute_with_offload(self, command: str, capture_path: str, **kwargs: Any) -> ExecuteOffloadResult:
        return await super().aexecute_with_offload(command, self._artifact_path(capture_path), **kwargs)

    def read(self, file_path: str, offset: int = 0, limit: int = 2000) -> ReadResult:
        result = super().read(self._artifact_path(file_path), offset, limit)
        return self._restore_path(result, file_path)

    async def aread(self, file_path: str, offset: int = 0, limit: int = 2000) -> ReadResult:
        result = await super().aread(self._artifact_path(file_path), offset, limit)
        return self._restore_path(result, file_path)

    def ls(self, path: str) -> LsResult:
        return super().ls(self._artifact_path(path))

    async def als(self, path: str) -> LsResult:
        return await super().als(self._artifact_path(path))

    def glob(self, pattern: str, path: str | None = None) -> GlobResult:
        return super().glob(pattern, None if path is None else self._artifact_path(path))

    async def aglob(self, pattern: str, path: str | None = None) -> GlobResult:
        return await super().aglob(pattern, None if path is None else self._artifact_path(path))

    def _restore_path(self, result: ReadResult, file_path: str) -> ReadResult:
        moved = self._artifact_path(file_path)
        if moved != file_path and result.error:
            result.error = result.error.replace(moved, file_path)
        return result

    def grep(
        self,
        pattern: str,
        path: str | None = None,
        glob: str | None = None,
        *,
        max_count: int | None = None,
    ) -> GrepResult:
        """Search files for a literal string, like `BaseSandbox.grep`, on GNU and BSD grep."""
        return _parse_grep_output(self.execute(self._grep_cmd(pattern, path, glob, max_count)), path, max_count)

    async def agrep(
        self,
        pattern: str,
        path: str | None = None,
        glob: str | None = None,
        *,
        max_count: int | None = None,
    ) -> GrepResult:
        """Async version of `grep`."""
        try:
            result = await asyncio.wait_for(
                self.aexecute(self._grep_cmd(pattern, path, glob, max_count)), timeout=ASYNC_GREP_TIMEOUT
            )
        except TimeoutError:
            return GrepResult(
                error=f"Error: grep timed out after {ASYNC_GREP_TIMEOUT}s. Try a more specific pattern or a narrower path."
            )
        return _parse_grep_output(result, path, max_count)

    def _grep_cmd(self, pattern: str, path: str | None, glob: str | None, max_count: int | None) -> str:
        # macOS ships BSD grep and no ripgrep. BSD grep reads `-Z` as
        # "decompress"; both greps take `--null` for NUL after the file name.
        path = None if path is None else self._artifact_path(path)
        command = _build_grep_cmd(pattern, path, glob, max_count, exclude_dirs=self.grep_exclude_dirs)
        return command.replace("grep -rHnFZ ", "grep -rHnF --null ")

    # The files endpoint creates parent directories itself, so writes skip
    # BaseSandbox's separate mkdir round trip.
    def _write_preflight(self, file_path: str) -> WriteResult | None:  # noqa: ARG002
        return None

    async def _awrite_preflight(self, file_path: str) -> WriteResult | None:  # noqa: ARG002
        return None

    def upload_files(self, files: list[tuple[str, bytes]]) -> list[FileUploadResponse]:
        """Write files into the sandbox, creating parent directories.

        Paths must be absolute. Each file is written atomically, keeping an
        existing file's owner and mode.
        """
        responses = []
        for path, content in files:
            if not path.startswith("/"):
                responses.append(FileUploadResponse(path=path, error="invalid_path"))
                continue
            try:
                self._put_file(self._artifact_path(path), content)
                responses.append(FileUploadResponse(path=path))
            except TuistSandboxAuthenticationError:
                raise
            except TuistSandboxAPIError as error:
                responses.append(FileUploadResponse(path=path, error=_file_error(error)))
            except httpx.HTTPError as error:
                responses.append(FileUploadResponse(path=path, error=str(error)))
        return responses

    def download_files(self, paths: list[str]) -> list[FileDownloadResponse]:
        """Read files of any size from the sandbox as raw bytes. Paths must be absolute."""
        responses = []
        for path in paths:
            if not path.startswith("/"):
                responses.append(FileDownloadResponse(path=path, error="invalid_path"))
                continue
            try:
                response = self._client.request(
                    "GET",
                    f"/{self._sandbox_id}/files",
                    params={"path": self._artifact_path(path)},
                    retry=True,
                    timeout=600,
                )
                content = response.content
                expected = response.headers.get("x-tuist-file-size")
                if expected is not None and int(expected) != len(content):
                    responses.append(
                        FileDownloadResponse(path=path, error=f"transfer cut: got {len(content)} of {expected} bytes")
                    )
                    continue
                responses.append(FileDownloadResponse(path=path, content=content))
            except TuistSandboxAuthenticationError:
                raise
            except TuistSandboxAPIError as error:
                responses.append(FileDownloadResponse(path=path, error=_file_error(error)))
            except httpx.HTTPError as error:
                responses.append(FileDownloadResponse(path=path, error=str(error)))
        return responses

    def _put_file(self, path: str, content: bytes) -> None:
        if len(content) <= _FILES_ENDPOINT_MAX_BYTES:
            self._client.request(
                "PUT",
                f"/{self._sandbox_id}/files",
                params={"path": path},
                content=content,
                headers={"content-type": "application/octet-stream"},
                timeout=600,
            )
            return
        upload = self._client.json("POST", f"/{self._sandbox_id}/uploads")
        httpx.put(upload["upload_url"], content=content, timeout=600).raise_for_status()
        script = f"set -- {shlex.quote(path)} {shlex.quote(upload['download_url'])}\n{_LARGE_WRITE_SCRIPT}"
        result = self._run(script, 600_000)
        if result.exit_code != 0:
            raise TuistSandboxAPIError(422, "file_transfer_failed", f"The file transfer failed: {result.output.strip()}")
