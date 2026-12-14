# Claude Agent SDK - Tuist Sandbox

Run a [Claude Agent SDK](https://code.claude.com/docs/en/agent-sdk/overview)
agent's shell and file work in a [Tuist sandbox](https://docs.tuist.dev): a
Linux microVM, or a macOS VM with Xcode and the iOS Simulator, so the agent can
build and test Xcode projects.

The SDK has no sandbox slot, so this package creates a sandbox and serves
`Bash`, `Read`, `Write` and `Edit` tools for it from an in-process MCP server.
The tools take the same inputs as Claude Code's built-in ones. You turn the
built-in tools off and pass the server, the tool names and the sandbox's
system prompt to `query()`.

## Setup

```bash
npm i @tuist/claude-agent-sdk-sandbox @anthropic-ai/claude-agent-sdk zod
```

Requires Node.js 22.15 or newer.

## Usage

```ts
import { query } from '@anthropic-ai/claude-agent-sdk';
import { createTuistSandbox } from '@tuist/claude-agent-sdk-sandbox';

// TUIST_TOKEN: an account token with `account:sandboxes:write`.
// TUIST_ACCOUNT_HANDLE: the account that owns the sandboxes.
await using sandbox = await createTuistSandbox({
  platform: 'darwin', // or 'linux'; xcodeVersion and osVersion pick the toolchain
  repository: 'acme/ios-app', // optional: boots from the repository's prebuild
});

for await (const message of query({
  prompt: 'Run the iOS tests and fix the failing one.',
  options: { ...sandbox.options, maxTurns: 40 },
})) {
  if (message.type === 'result' && message.subtype === 'success') console.log(message.result);
}
```

With `repository`, the Mac boots from the repository's prebuild, or clones
its default branch to `~/work/<name>` and runs the `[sandbox.macos]` prebuild
of its `tuist.toml` when none is ready; the agent's first command waits for
that. The prebuild gets only the cache access your token has, so give the
token the `ci` scope as well as `account:sandboxes:write`, or `tuist`
commands in it run without the cache.

`await using` deletes the sandbox at the end of the block; call
`sandbox.destroy()` yourself without it, or `sandbox.stop()` to pause it and
`resumeTuistSandbox({ sandboxId })` to pick it up later.

`sandbox.options` sets these `query()` options, which you can also set one
by one and combine with your own:

| Option | Value |
| --- | --- |
| `tools` | `[]`: no built-in tool touches the host |
| `mcpServers` | `{ tuist: <in-process server> }` |
| `allowedTools` | `mcp__tuist__Bash`, `mcp__tuist__Read`, `mcp__tuist__Write`, `mcp__tuist__Edit`, so they run without prompts |
| `toolAliases` | `Bash`, `Read`, `Write` and `Edit` route to the sandbox tools |
| `settingSources` | `[]`: no host settings, hooks or `CLAUDE.md` |
| `systemPrompt` | the `claude_code` preset with `sandbox.instructions` appended |

The sandbox is the agent's security boundary, so its tools are allowed
without prompts. To approve some yourself, leave them out of `allowedTools`
and pass a `canUseTool` callback.

`createTuistSandbox` also takes `env` (variables for every command),
`bashTimeoutMs` (default 10 minutes; the model can ask for up to 60),
`maxOutputLength` (default 30000 characters; longer output keeps its start
and end), `instructions` (extra system prompt text) and `serverName`.
`createSandboxTools(session)` builds the same tools over a session you
created with `@tuist/ai-sdk-sandbox`.

## The tools

| Tool | What it does in the sandbox |
| --- | --- |
| `Bash` | Runs a command in a new bash shell in the working directory, as a detached sandbox command, so builds can run for an hour |
| `Read` | Returns text with line numbers (`offset`, `limit`), and PNG, JPEG, GIF and WebP files as images, such as simulator screenshots |
| `Write` | Writes a file, creating parent directories |
| `Edit` | Replaces text that appears once, or every occurrence with `replace_all` |

Each `Bash` call is a new shell, so `cd` does not carry over between calls.
There are no background processes, `Glob` or `Grep` tools: the agent uses
`find`, `grep` and `&` in `Bash`.

## Development

```bash
aube install
aube run typecheck
TUIST_TOKEN=… TUIST_ACCOUNT_HANDLE=… aube run test:live   # creates real sandboxes
TUIST_TOKEN=… TUIST_ACCOUNT_HANDLE=… ANTHROPIC_API_KEY=… npx tsx examples/swift-agent.ts
```
