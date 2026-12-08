# Mastra - Tuist Sandbox

A [Mastra workspace sandbox](https://mastra.ai/docs/workspace/sandbox) backed
by [Tuist sandboxes](https://docs.tuist.dev): Linux microVMs and macOS VMs with
Xcode. It is the Tuist counterpart of `@mastra/e2b` and `@mastra/daytona`, and
the only Mastra sandbox that runs an agent's commands on macOS.

## Installation

```bash
npm install @tuist/mastra-sandbox @mastra/core
```

Requires Node.js 22.13 or newer.

## Usage

```typescript
import { Agent } from '@mastra/core/agent';
import { Workspace } from '@mastra/core/workspace';
import { TuistSandbox } from '@tuist/mastra-sandbox';

// TUIST_TOKEN: an account token with `account:sandboxes:write`.
// TUIST_ACCOUNT_HANDLE: the account that owns the sandboxes.
const sandbox = new TuistSandbox({
  platform: 'darwin', // or 'linux'; xcodeVersion and osVersion pick the toolchain
});

const workspace = new Workspace({ sandbox, filesystem: sandbox.filesystem });

const agent = new Agent({
  id: 'ios-agent',
  name: 'iOS agent',
  instructions: 'Build and test the app in the workspace.',
  model: 'openai/gpt-5.1',
  workspace,
});
```

The agent gets Mastra's workspace tools: commands, background processes
(spawn, output, stdin, kill) and file operations, all in the sandbox.

`sandbox.sandboxId` is the Tuist sandbox ID. Pass it back as `sandboxId` to
reattach: `start()` resumes a paused sandbox and restores an archived one.
`stop()` pauses the sandbox and keeps its disk and memory; `destroy()` deletes
it. Set `capacityWaitMs` to keep asking while every host is busy.

## Capabilities

| Mastra feature | Linux | macOS | Tuist API |
| --- | --- | --- | --- |
| `executeCommand`, `processes.spawn` (env, cwd, timeout, abort) | ✓ | ✓ | `POST .../commands`, ND-JSON `GET .../logs`, `POST .../cancel` |
| Process stdin, `closeStdin`, `kill` | ✓ | ✓ | `POST .../stdin`, `POST .../cancel` |
| `sandbox.filesystem` (read, write, list, stat, mkdir, move, delete) | ✓ | ✓ | `GET`/`PUT .../files`, metadata through `POST .../exec` |
| Reattach, pause, resume, archive restore | ✓ | ✓ | `GET`, `POST .../pause`, `POST .../resume` |
| `networking.getPortUrl` (members-only HTTPS URL, opens in a signed-in browser) | | ✓ | `PUT .../ports/:port` |
| `forwardPort` (loopback URL for code on the client) | | ✓ | `GET .../ports/:port/connect` |
| Checkpoints, mounts, public port URLs, network policy | | | not in the API |

Linux sandboxes forward no ports, so `networking` is undefined there.
Background processes run until killed, for at most six hours.

## Development

```bash
aube install
aube run typecheck
aube run build
# Live tests create real sandboxes. TUIST_PLATFORM is linux (default) or darwin.
TUIST_TOKEN=… TUIST_ACCOUNT_HANDLE=… aube run test:live
# Mastra's shared conformance suites, from a mastra-ai/mastra checkout.
MASTRA_REPO=… TUIST_TOKEN=… TUIST_ACCOUNT_HANDLE=… aube run test:conformance
```

`examples/agent.ts` runs a Mastra agent in a sandbox:
`npx tsx examples/agent.ts darwin` with `OPENAI_API_KEY` set.
