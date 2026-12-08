# AI SDK - Tuist Sandbox

Sandbox sessions for the [AI SDK](https://ai-sdk.dev) backed by
[Tuist sandboxes](https://docs.tuist.dev): Linux microVMs and macOS VMs with
Xcode. It is the Tuist counterpart of `@ai-sdk/sandbox-vercel`, so
`createBashTool` (`@ai-sdk/tool-bash`), any tool that reads
`experimental_sandbox`, and `HarnessAgent` run in a Tuist sandbox.

## Setup

```bash
npm i @tuist/ai-sdk-sandbox ai @ai-sdk/tool-bash
```

Requires Node.js 22.15 or newer.

## Usage

```ts
import { createTuistNetworkSandboxSession } from '@tuist/ai-sdk-sandbox';
import { createBashTool } from '@ai-sdk/tool-bash';
import { generateText, isStepCount } from 'ai';

// TUIST_TOKEN: an account token with `account:sandboxes:write`.
// TUIST_ACCOUNT_HANDLE: the account that owns the sandboxes.
const session = await createTuistNetworkSandboxSession({
  platform: 'darwin', // or 'linux'; xcodeVersion and osVersion pick the toolchain
});
try {
  const result = await generateText({
    model,
    tools: { bash: createBashTool() },
    experimental_sandbox: session.restricted(),
    stopWhen: isStepCount(8),
    prompt: 'Build and test the Swift package in this directory.',
  });
} finally {
  await session.destroy();
}
```

`resumeTuistNetworkSandboxSession({ sandboxId })` reattaches a sandbox by
`session.id`, resuming or restoring it. `stop()` pauses the sandbox and keeps
its disk; `destroy()` deletes it.

## How the session maps to the API

| Session method | Tuist API |
| --- | --- |
| `run`, `spawn` | `POST .../commands` (detached, with `env`, `cwd`, `stdin`), streamed `GET .../logs`, `POST .../stdin`, `POST .../cancel` |
| `readFile`, `stat`, `listDirectory`, `deleteFile`, small writes | short bash scripts through `POST .../exec`, content as base64 |
| writes over 64 KiB, reads over 512 KiB | `POST .../uploads` presigned URLs; the sandbox `curl`s them |
| `getPortEndpoint` (macOS) | loopback listener on the host, tunnelled over `GET .../ports/:port/connect` |
| `stop`, `destroy` | `POST .../pause`, `DELETE ...` |

Linux sandboxes forward no ports, so `getPortEndpoint` throws
`HarnessCapabilityUnsupportedError` there and bridge-backed harness adapters
(Claude Code, Codex) need a macOS sandbox. There is no network policy or
request transformation, so those optional methods are omitted, and a harness
`template` is prepared on every new sandbox because Tuist cannot snapshot an
arbitrary sandbox.

## Development

```bash
aube install
aube run typecheck
aube run build
TUIST_TOKEN=… TUIST_ACCOUNT_HANDLE=… aube run test:live   # creates real sandboxes
```

`examples/` holds a `createBashTool` run and a `HarnessAgent` (Pi) run.
