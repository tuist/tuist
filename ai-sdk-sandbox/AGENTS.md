# AI SDK sandbox adapter

TypeScript adapter that implements the AI SDK's `Experimental_SandboxSession`
and `HarnessV1NetworkSandboxSession` over the public sandboxes API
(`server/lib/tuist_web/controllers/api/sandboxes_controller.ex`). It mirrors
`packages/sandbox-vercel` in `vercel/ai`; keep its shape when either side changes.

- Run from `ai-sdk-sandbox/` with Node 24 (`mise.toml`): `aube run typecheck`.
  `aube run test:live` creates real Linux and macOS sandboxes and needs
  `TUIST_TOKEN` (`account:sandboxes:write`) and `TUIST_ACCOUNT_HANDLE`.
- Published to npm as `@tuist/ai-sdk-sandbox` by
  `.github/workflows/ai-sdk-sandbox-release.yml` with npm trusted publishing
  (no token). Only `feat(ai-sdk-sandbox)` and `fix(ai-sdk-sandbox)` commits
  cut a release; `package.json` keeps `0.0.0` and the workflow stamps the
  version from git-cliff. Imports in `src/` need `.js` extensions (NodeNext).
- Path scripts must run in bash 3.2 (macOS) and take paths only as `$1`.
- `exec` truncates each stream at 1 MiB (flagged by `stdout_truncated`), so keep inline reads under
  `INLINE_READ_LIMIT` and move larger files through `uploads`.
