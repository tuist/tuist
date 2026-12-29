# OpenAI Agents sandbox client

TypeScript `SandboxClient` and `SandboxSession` for the OpenAI Agents SDK
(`@openai/agents-core/sandbox`) over the public sandboxes API
(`server/lib/tuist_web/controllers/api/sandboxes_controller.ex`). OpenAI asked
for a Tuist-maintained package instead of an in-tree client
(openai/openai-agents-js#2909), so it may only use the SDK's public exports:
never `@openai/agents-core/sandbox/internal` or `@openai/agents-extensions`
internals. The earlier in-tree version is the `tuist-sandbox-client` branch of
tuist/openai-agents-js.

- Run from `openai-agents-sandbox/` with Node 24 (`mise.toml`):
  `aube run typecheck` and `aube run test` (an in-memory fake of the API).
  `aube run test:live -- <linux|darwin>` creates real sandboxes and needs
  `TUIST_TOKEN` (`account:sandboxes:write`), `TUIST_ACCOUNT_HANDLE` and, for
  staging, `TUIST_URL`; it checks every session method against the API
  directly and deletes what it created.
- Published to npm as `@tuist/openai-agents-sandbox` by
  `.github/workflows/openai-agents-sandbox-release.yml` with npm trusted
  publishing (no token). Only `feat(openai-agents-sandbox)` and
  `fix(openai-agents-sandbox)` commits cut a release; `package.json` keeps
  `0.0.0` and the workflow stamps the version from git-cliff.
- Answer `exec_command` and `write_stdin` in the SDK's own format
  (`src/process.ts`); the model reads it the same way on every provider.
- Imports in `src/` need `.js` extensions (NodeNext). Scripts that run in the
  sandbox work on Linux and macOS, so use Perl, not GNU or BSD-only flags.
- Workarounds for API gaps are marked in the code (the PTY exit marker that
  closes stdin, `script(1)` for `tty`); remove them when the server fixes the
  gap, and keep `server/docs/sandbox-integrations.md` current.
