"""Thin client for the Tuist Sandboxes API (`/api/accounts/:handle/sandboxes`)."""

from __future__ import annotations

import json
import os
import time
from collections.abc import Callable, Iterator
from typing import Any

import httpx

DEFAULT_BASE_URL = "https://tuist.dev"

# Gateway errors can hide an answer whose effect already happened, so only
# requests that are safe to send twice are retried: reads, and command starts,
# which carry a client-chosen `id`.
_RETRY_STATUSES = frozenset({502, 504})
_RETRY_ATTEMPTS = 3
# Codes for a sandbox node that is briefly unreachable; log reads retry them.
_NODE_UNAVAILABLE_CODES = frozenset({"node_disconnected", "node_not_connected", "node_timeout", "host_not_connected"})
_NODE_OUTAGE_ATTEMPTS = 5
_BUSY_ATTEMPTS = 6


class TuistSandboxAPIError(Exception):
    """An error response from the Tuist Sandboxes API, with its stable `code`."""

    def __init__(self, status: int, code: str | None, message: str, retry_after: str | None = None) -> None:
        super().__init__(message)
        self.status = status
        self.code = code
        self.retry_after = retry_after


def _code(response: httpx.Response) -> str | None:
    try:
        payload = response.json()
    except ValueError:
        return None
    return payload.get("code") if isinstance(payload, dict) else None


class TuistSandboxAuthenticationError(TuistSandboxAPIError):
    """The token is missing, expired, or lacks `account:sandboxes:write`."""


def _env(*names: str) -> str | None:
    for name in names:
        value = os.environ.get(name)
        if value:
            return value
    return None


class TuistSandboxClient:
    """Authenticated HTTP client for one account's sandboxes.

    Every argument falls back to an environment variable: `TUIST_TOKEN` (an
    account token with the `account:sandboxes:write` scope),
    `TUIST_ACCOUNT_HANDLE` or `TUIST_ACCOUNT`, and `TUIST_URL`.
    """

    def __init__(
        self,
        *,
        token: str | Callable[[], str] | None = None,
        account_handle: str | None = None,
        base_url: str | None = None,
        http_client: httpx.Client | None = None,
    ) -> None:
        token = token or _env("TUIST_TOKEN")
        account_handle = account_handle or _env("TUIST_ACCOUNT_HANDLE", "TUIST_ACCOUNT")
        if not token or not account_handle:
            msg = (
                "Tuist sandbox credentials are missing. Set TUIST_TOKEN to an account token "
                "with the account:sandboxes:write scope and TUIST_ACCOUNT_HANDLE to its account, "
                "or pass token and account_handle."
            )
            raise TuistSandboxAuthenticationError(401, "unauthorized", msg)
        self._token = token
        self.account_handle = account_handle
        self.base_url = (base_url or _env("TUIST_URL") or DEFAULT_BASE_URL).rstrip("/")
        # Reads of a command's logs wait up to 25 s between chunks.
        self._http = http_client or httpx.Client(timeout=httpx.Timeout(120.0, connect=15.0))

    def url(self, path: str) -> str:
        """URL of a path under the account's sandboxes, such as `/<id>/exec`."""
        return f"{self.base_url}/api/accounts/{self.account_handle}/sandboxes{path}"

    def _headers(self, extra: dict[str, str] | None = None) -> dict[str, str]:
        token = self._token() if callable(self._token) else self._token
        return {"authorization": f"Bearer {token}", "accept": "application/json", **(extra or {})}

    def request(
        self,
        method: str,
        path: str,
        *,
        json_body: Any = None,
        params: dict[str, Any] | None = None,
        content: bytes | None = None,
        headers: dict[str, str] | None = None,
        retry: bool = False,
        timeout: float | None = None,
    ) -> httpx.Response:
        """Send a request and raise `TuistSandboxAPIError` on an error status."""
        attempts = _RETRY_ATTEMPTS if retry else 1
        attempt = busy = 0
        while True:
            try:
                response = self._http.request(
                    method,
                    self.url(path),
                    json=json_body,
                    params=params,
                    content=content,
                    headers=self._headers(headers),
                    timeout=timeout if timeout is not None else httpx.USE_CLIENT_DEFAULT,
                )
            except httpx.TransportError:
                attempt += 1
                if attempt == attempts:
                    raise
                time.sleep(attempt)
                continue
            if response.status_code in _RETRY_STATUSES and attempt + 1 < attempts:
                attempt += 1
                time.sleep(attempt)
                continue
            # `account_busy` refuses a request without doing any of it while
            # another one holds the account's sandboxes, so any request retries it.
            if response.status_code == 409 and busy < _BUSY_ATTEMPTS and _code(response) == "account_busy":
                busy += 1
                time.sleep(2 * busy)
                continue
            if response.is_error:
                raise self._error(method, path, response)
            return response

    def json(self, method: str, path: str, **kwargs: Any) -> Any:
        response = self.request(method, path, **kwargs)
        return None if response.status_code == 204 else response.json()

    def stream_logs(self, sandbox_id: str, command_id: str, stdout_offset: int, stderr_offset: int) -> Iterator[dict[str, Any]]:
        """Yield a command's ND-JSON log lines until its `exit` line.

        The server ends a stream after about 50 minutes without an exit, and a
        gateway can cut one; this reconnects from the last offsets so callers
        see one stream.
        """
        failures = 0
        # The node holds the logs. When it drops for a moment the read from the
        # same offsets succeeds once it is back, so node outages reconnect too,
        # counted apart and reset by output so a node that stays gone still fails.
        outages = 0
        while True:
            try:
                with self._http.stream(
                    "GET",
                    self.url(f"/{sandbox_id}/commands/{command_id}/logs"),
                    params={"stdout_offset": stdout_offset, "stderr_offset": stderr_offset},
                    headers=self._headers(),
                ) as response:
                    if response.is_error:
                        response.read()
                        error = self._error("GET", f"/{sandbox_id}/commands/{command_id}/logs", response)
                        if response.status_code in _RETRY_STATUSES and failures < _RETRY_ATTEMPTS:
                            failures += 1
                            time.sleep(failures)
                            continue
                        if error.code in _NODE_UNAVAILABLE_CODES and outages < _NODE_OUTAGE_ATTEMPTS:
                            outages += 1
                            time.sleep(2 * outages)
                            continue
                        raise error
                    # The stream sends nothing while the command is quiet, and
                    # gateways cut an idle stream after about two minutes
                    # (HTTP/2 INTERNAL_ERROR). That cut is expected: only
                    # failures to open the stream count against the retries.
                    failures = 0
                    for line in response.iter_lines():
                        if not line.strip():
                            continue
                        event = json.loads(line)
                        if event["type"] == "stdout":
                            stdout_offset, outages = event["offset"], 0
                        elif event["type"] == "stderr":
                            stderr_offset, outages = event["offset"], 0
                        elif event["type"] == "error":
                            error = TuistSandboxAPIError(502, event.get("code"), event.get("message", "log stream failed"))
                            if event.get("code") not in _NODE_UNAVAILABLE_CODES or outages >= _NODE_OUTAGE_ATTEMPTS:
                                raise error
                            outages += 1
                            time.sleep(2 * outages)
                            break
                        yield event
                        if event["type"] == "exit":
                            return
            except (httpx.TransportError, httpx.StreamError):
                failures += 1
                if failures > _RETRY_ATTEMPTS:
                    raise
                time.sleep(failures)

    def _error(self, method: str, path: str, response: httpx.Response) -> TuistSandboxAPIError:
        text = response.text
        try:
            payload = json.loads(text)
        except ValueError:
            payload = {}
        if not isinstance(payload, dict):
            payload = {}
        code = payload.get("code")
        detail = payload.get("message") or text
        message = f"Tuist sandbox API {method} {path} failed with {response.status_code}{f' ({code})' if code else ''}: {detail}"
        cls = TuistSandboxAuthenticationError if response.status_code == 401 else TuistSandboxAPIError
        return cls(response.status_code, code, message, response.headers.get("retry-after"))

    def close(self) -> None:
        self._http.close()
