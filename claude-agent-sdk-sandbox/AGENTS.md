# Claude Agent SDK sandbox tools

TypeScript package that serves Claude Code-shaped `Bash`, `Read`, `Write` and
`Edit` tools for a Tuist sandbox from a Claude Agent SDK in-process MCP server.
All API mapping lives in `@tuist/ai-sdk-sandbox` (`ai-sdk-sandbox/`), which it
depends on from npm; change the sandbox behavior there and bump the range here.

- Run from `claude-agent-sdk-sandbox/` with Node 24 (`mise.toml`):
  `aube run typecheck`. `aube run test:live` creates real Linux and macOS
  sandboxes and needs `TUIST_TOKEN` (`account:sandboxes:write`) and
  `TUIST_ACCOUNT_HANDLE`; `examples/swift-agent.ts` also needs an Anthropic key.
- Published to npm as `@tuist/claude-agent-sdk-sandbox` by
  `.github/workflows/claude-agent-sdk-sandbox-release.yml` with npm trusted
  publishing. Only `feat(claude-agent-sdk-sandbox)` and
  `fix(claude-agent-sdk-sandbox)` commits cut a release; `package.json` keeps
  `0.0.0`. Imports in `src/` need `.js` extensions (NodeNext).
- Keep tool names and inputs matching Claude Code's built-in tools, so
  `toolAliases` can route the built-in names and the model's habits carry over.
