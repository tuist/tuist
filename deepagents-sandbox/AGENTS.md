# Deep Agents sandbox backends

LangChain Deep Agents backends over the public Sandboxes API
(`server/lib/tuist_web/controllers/api/sandboxes_controller.ex`): `python/` is
`langchain-tuist` (PyPI) and `js/` is `@tuist/deepagents-sandbox` (npm). Both
subclass Deep Agents' `BaseSandbox` and keep the same behavior; change them
together.

- `execute` starts a detached command with a client `id` and `wait_seconds`,
  then streams the rest of its logs. Gateways cut a quiet log stream after
  about two minutes, so reconnecting from the last offsets is the normal path.
  Scripts over 96 KiB go through the files endpoint first (a command's script
  is one 128 KiB environment string).
- File transfers use `PUT`/`GET .../files` (50 MiB writes), then `uploads`.
- macOS: `/` is a sealed read-only volume, so Deep Agents' artifact paths
  (`/large_tool_results/`, `/conversation_history/`, `/blobs/`) map to
  `/tmp/deepagents` in every file tool. Python's grep swaps `-Z` for `--null`
  (BSD grep reads `-Z` as decompress); its scripts must run on the image's
  Python 3.9.
- Released as one component: `.github/workflows/deepagents-sandbox-release.yml`
  publishes both packages at the same version with PyPI and npm trusted
  publishing (no tokens). Only `feat(deepagents-sandbox)` and
  `fix(deepagents-sandbox)` commits cut a release; `pyproject.toml` and
  `package.json` keep `0.0.0` and the workflow stamps the version from
  git-cliff (`cliff.toml`).
- Live checks: `python/tests/test_live.py` and `js/test/live.test.ts`, which
  need `TUIST_TOKEN` (`account:sandboxes:write`) and `TUIST_ACCOUNT_HANDLE`.
