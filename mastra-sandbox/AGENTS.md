# Mastra sandbox provider

TypeScript `WorkspaceSandbox` provider for Mastra over the public sandboxes API
(`server/lib/tuist_web/controllers/api/sandboxes_controller.ex`). It mirrors
`workspaces/e2b` and `workspaces/daytona` in `mastra-ai/mastra` so it can be
upstreamed; keep that shape when either side changes.

- Run from `mastra-sandbox/` with Node 24 (`mise.toml`): `aube run typecheck`.
  `aube run test:live` and `aube run test:conformance` create real sandboxes
  and need `TUIST_TOKEN` (`account:sandboxes:write`) and
  `TUIST_ACCOUNT_HANDLE`; the conformance run also needs `MASTRA_REPO`, a
  mastra-ai/mastra checkout whose shared suites it copies.
- Published to npm as `@tuist/mastra-sandbox` by
  `.github/workflows/mastra-sandbox-release.yml` with npm trusted publishing
  (no token). Only `feat(mastra-sandbox)` and `fix(mastra-sandbox)` commits
  cut a release; `package.json` keeps `0.0.0` and the workflow stamps the
  version from git-cliff.
- `src/vendor/` is copied from Mastra's private `@internal/workspace` package
  (Apache-2.0); upstream it is imported instead. Keep the header naming the
  source commit.
- Imports in `src/` need `.js` extensions (NodeNext). Metadata scripts run
  through exec on Linux and macOS, so use Perl, not `stat` flags.
- Workarounds for API gaps are marked in the code (`closingStdinOnExit`,
  the client-side timeout in `#expire`); remove them when the server fixes
  the gap, and keep `server/docs/sandbox-integrations.md` current.
