# smolagents sandbox executor

Python package `tuist-smolagents`: `TuistExecutor`, a smolagents
`RemotePythonExecutor` over the public sandboxes API
(`server/lib/tuist_web/controllers/api/sandboxes_controller.ex`) that agents take
as `CodeAgent(executor=...)`. smolagents takes new integrations only as separate
packages, so this package is the integration; keep its constructor and behavior
shaped like smolagents' own remote executors.

- Run from `smolagents-sandbox/` with the `mise.toml` toolchain: `uv sync`,
  `uv run ruff check . && uv run ruff format --check .`, `uv run pytest`.
  `tests/test_live.py` creates a real sandbox and needs `TUIST_TOKEN`
  (`account:sandboxes:write`) and `TUIST_ACCOUNT_HANDLE`; `TUIST_PLATFORM=darwin`
  runs it on macOS. `examples/agent.py` runs a real `CodeAgent` and needs an
  OpenAI key too.
- Published to PyPI by `.github/workflows/smolagents-sandbox-release.yml` with
  trusted publishing in the main-only `pypi-publish` environment (no token).
  Only `feat(smolagents-sandbox)` and `fix(smolagents-sandbox)` commits cut a
  release; `pyproject.toml` keeps `0.0.0` and the workflow stamps the version.
- The sandbox side is two Python scripts in `_executor.py`: a kernel that keeps
  the agent's namespace and serves one snippet per Unix socket connection, and a
  client each step runs as a short command. It needs no port and no stdin, so
  it works around the `ports_unsupported` and stdin gaps in
  `server/docs/sandbox-integrations.md`. Replies are length-prefixed because
  processes a snippet forks inherit the connection, and each snippet's file
  descriptors 1 and 2 point at a capture file so child process output reaches
  its logs. `tests/test_kernel.py` runs both scripts locally; keep them
  standard-library only and compatible with Python 3.9 (macOS's system Python).
