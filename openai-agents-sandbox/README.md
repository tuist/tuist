# OpenAI Agents SDK - Tuist Sandbox

A [sandbox client](https://developers.openai.com/api/docs/guides/agents/sandboxes)
for the OpenAI Agents SDK backed by [Tuist sandboxes](https://docs.tuist.dev):
Linux microVMs and macOS VMs with Xcode. It is the Tuist counterpart of the
SDK's E2B and Modal clients, and the only one that runs a `SandboxAgent` on
macOS.

## Installation

```bash
npm install @tuist/openai-agents-sandbox @openai/agents
```

Requires Node.js 22.13 or newer and `@openai/agents` 0.23 or newer.

## Usage

```typescript
import { run } from '@openai/agents';
import { Manifest, SandboxAgent } from '@openai/agents/sandbox';
import { TuistSandboxClient } from '@tuist/openai-agents-sandbox';

const agent = new SandboxAgent({
  name: 'iOS engineer',
  model: 'gpt-5.5',
  instructions: 'Build and test the app in the workspace.',
  defaultManifest: new Manifest({
    entries: { 'TASK.md': { type: 'file', content: 'Run the tests.' } },
  }),
});

// TUIST_TOKEN: an account token with `account:sandboxes:write`.
// TUIST_ACCOUNT_HANDLE: the account that owns the sandboxes.
const client = new TuistSandboxClient({
  platform: 'darwin', // or 'linux'; xcodeVersion and osVersion pick the toolchain
});

const result = await run(agent, 'Do the task in TASK.md.', {
  sandbox: { client },
});
```

The runner creates a sandbox for the run and deletes it afterwards. On macOS
the SDK's default `/workspace` root becomes `/Users/runner/work`, where macOS
sandboxes start commands.

## Options

| Option | Default | Meaning |
| --- | --- | --- |
| `token`, `accountHandle`, `baseUrl` | `TUIST_TOKEN`, `TUIST_ACCOUNT_HANDLE`, `TUIST_URL` or `https://tuist.dev` | How to reach Tuist. `token` may be a function for short-lived tokens. |
| `platform` | `linux`, or `darwin` when `xcodeVersion` or `osVersion` is set | The sandbox's OS. |
| `xcodeVersion`, `osVersion`, `repository` | | macOS: the Xcode, the macOS release, or a connected GitHub repository whose prebuild to boot. |
| `template`, `vcpus`, `memoryMb`, `workspaceGb`, `guaranteedVcpus`, `lifetimeSeconds` | Tuist's defaults | The sandbox's image and size, and how long it runs after each create or resume. |
| `exposedPorts` | | macOS: ports `resolveExposedPort()` may forward. |
| `pauseOnExit` | `false` | Pause on close instead of deleting, so the session state resumes the same sandbox. |
| `commandTimeoutMs` | one hour | Kills commands the agent runs after this long. |
| `env` | | Variables for every command, under the manifest's. |

## Capabilities

| SDK feature | Linux | macOS | Tuist API |
| --- | --- | --- | --- |
| `exec_command`, long commands polled with `write_stdin` | ✓ | ✓ | `POST .../commands`, ND-JSON `GET .../logs`, `POST .../cancel` |
| `tty: true` with interactive `write_stdin` and Ctrl-C | ✓ | ✓ | `script(1)` around the command, `POST .../stdin` |
| Filesystem tools: `apply_patch`, `view_image`, read, list | ✓ | ✓ | `GET`/`PUT .../files`, presigned uploads past 50 MiB |
| Manifest `file`, `dir`, `local_file`, `local_dir` entries | ✓ | ✓ | `PUT .../files` |
| Workspace tar persist and hydrate | ✓ | ✓ | `tar` through commands |
| Pause on close, resume from serialized state, recreate when gone | ✓ | ✓ | `POST .../pause`, `POST .../resume` |
| `resolveExposedPort` (loopback URL on the client) | | ✓ | `GET .../ports/:port/connect` |
| Manifest users, groups, entry permissions, `runAs` | | | every command runs as the sandbox's user |
| Mounts, `git_repo` entries, SDK snapshots | | | not in the API |

File tools resolve paths in the sandbox and refuse one a symbolic link takes
outside the workspace. Features marked unsupported fail with
`SandboxUnsupportedFeatureError` before a sandbox is created.

## Development

```bash
aube install
aube run typecheck
aube run test       # against an in-memory fake of the API
TUIST_TOKEN=... TUIST_ACCOUNT_HANDLE=... aube run test:live -- darwin
```

`test:live` creates real sandboxes, checks every session method against the
API directly, and deletes them.
