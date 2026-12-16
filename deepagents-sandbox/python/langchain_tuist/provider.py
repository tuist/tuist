"""Tuist sandbox lifecycle provider for Deep Agents Code (`dcode --sandbox tuist`)."""

from __future__ import annotations

from typing import Any

from deepagents_code.integrations.sandbox_provider import (
    SandboxInstallHint,
    SandboxNotFoundError,
    SandboxProvider,
    SandboxProviderMetadata,
)

from langchain_tuist.client import TuistSandboxAPIError, TuistSandboxClient
from langchain_tuist.sandbox import DEFAULT_COMMAND_TIMEOUT, TuistSandbox

_CREATE_OPTIONS = (
    "platform",
    "xcode_version",
    "os_version",
    "repository",
    "template",
    "vcpus",
    "memory_mb",
    "workspace_gb",
    "guaranteed_vcpus",
    "lifetime_seconds",
)


class TuistProvider(SandboxProvider):
    """Creates, reattaches and deletes Tuist sandboxes for Deep Agents Code.

    Credentials come from `TUIST_TOKEN`, `TUIST_ACCOUNT_HANDLE` and `TUIST_URL`
    (or their `DEEPAGENTS_CODE_` prefixed forms). For a macOS sandbox with
    Xcode, declare `[sandboxes.providers.tuist]` with `class_path =
    "langchain_tuist.provider:TuistProvider"` in the config and pass
    `platform = "darwin"` in its `params`.
    """

    _metadata = SandboxProviderMetadata(
        name="tuist",
        # Linux sandboxes start commands in /workspace, macOS ones in ~/work.
        working_dir="/workspace",
        install=SandboxInstallHint(kind="package", name="langchain-tuist"),
        supports_sandbox_id=True,
        supports_snapshot_name=False,
        backend_module="langchain_tuist",
    )

    def __init__(self, *, resolve_env_var: Any = None) -> None:
        # Deep Agents Code instantiates providers to read metadata, so
        # credentials are resolved only when a sandbox is needed.
        self._resolve_env_var = resolve_env_var

    @property
    def metadata(self) -> SandboxProviderMetadata:
        return self._metadata

    def _client(self) -> TuistSandboxClient:
        resolve = self._resolve_env_var or _resolve_env
        return TuistSandboxClient(
            token=resolve("TUIST_TOKEN"),
            account_handle=resolve("TUIST_ACCOUNT_HANDLE") or resolve("TUIST_ACCOUNT"),
            base_url=resolve("TUIST_URL"),
        )

    def get_or_create(
        self,
        *,
        sandbox_id: str | None = None,
        command_timeout: int | None = None,
        **kwargs: Any,
    ) -> TuistSandbox:
        unknown = set(kwargs) - set(_CREATE_OPTIONS)
        if unknown:
            msg = f"Received unsupported arguments: {', '.join(sorted(unknown))}"
            raise TypeError(msg)
        timeout = DEFAULT_COMMAND_TIMEOUT if command_timeout is None else int(command_timeout)
        client = self._client()
        if sandbox_id is not None:
            try:
                return TuistSandbox.connect(sandbox_id, client=client, timeout=timeout)
            except TuistSandboxAPIError as error:
                if error.status == 404:
                    raise SandboxNotFoundError(sandbox_id) from error
                raise
        return TuistSandbox.create(client=client, timeout=timeout, **kwargs)

    def delete(self, *, sandbox_id: str, **kwargs: Any) -> None:  # noqa: ARG002
        try:
            self._client().request("DELETE", f"/{sandbox_id}", timeout=180)
        except TuistSandboxAPIError as error:
            if error.status == 404:
                raise SandboxNotFoundError(sandbox_id) from error
            raise


def _resolve_env(name: str) -> str | None:
    import os

    return os.environ.get(f"DEEPAGENTS_CODE_{name}") or os.environ.get(name) or None
