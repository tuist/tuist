---
{
  "title": "OpenAI Agents SDK",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run OpenAI Agents SDK sandbox agents in Tuist Sandboxes, on Linux or on macOS with Xcode, with the @tuist/openai-agents-sandbox package."
}
---
# OpenAI Agents SDK {#openai-agents}

> [!IMPORTANT]
> **Invite-only**
>
> Tuist Sandboxes, both Linux and macOS, are currently invite-only. [Reach out](mailto:contact@tuist.dev) or ping us in the [community Discord](https://discord.gg/VDX5Tq8x99) to request access for your account.

A `SandboxAgent` from the [OpenAI Agents SDK](https://developers.openai.com/api/docs/guides/agents/sandboxes) runs its shell commands and edits its files in a sandbox that a sandbox client creates. The `@tuist/openai-agents-sandbox` package provides a client whose sandboxes are Tuist <.localized_link href="/guides/features/sandboxes">sandboxes</.localized_link>, on Linux or on a Mac with Xcode, so a sandbox agent can build and test Apple-platform code.

## Install {#install}

```bash
npm install @tuist/openai-agents-sandbox @openai/agents
```

The package needs Node.js 22.13 or later and `@openai/agents` 0.23 or later.

## Authenticate {#authenticate}

Create an <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> with the `account:sandboxes:write` scope, and set it with your account's handle:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name openai-agents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

You can also pass them in code as the `token` and `accountHandle` options. Add cache scopes such as `ci` to the token when commands in the sandbox should use your account's <.localized_link href="/guides/features/cache">cache</.localized_link>.

## Give an agent a sandbox {#agent}

Pass a `TuistSandboxClient` as the run's sandbox client. The runner creates a sandbox from the agent's manifest, and deletes it when the run ends:

```ts
import { run } from "@openai/agents"
import { Manifest, SandboxAgent } from "@openai/agents/sandbox"
import { TuistSandboxClient } from "@tuist/openai-agents-sandbox"

const agent = new SandboxAgent({
  name: "iOS engineer",
  model: "gpt-5.5",
  instructions: "Work in the sandbox workspace with your tools.",
  defaultManifest: new Manifest({
    entries: {
      "TASK.md": {
        type: "file",
        content: "Write hello.swift, which prints a greeting, and run it with `swift hello.swift`.\n",
      },
    },
  }),
})

const result = await run(agent, "Do the task in TASK.md and reply with what the program printed.", {
  sandbox: { client: new TuistSandboxClient({ platform: "darwin" }) },
})
console.log(result.finalOutput)
```

The agent gets the SDK's sandbox tools, all running in the sandbox: shell commands, including long-running and interactive ones it can write to, file edits, and image viewing. Manifest files and directories, including ones copied from your machine with `local_file` and `local_dir`, are written to the sandbox before the run starts.

## Choose Linux or macOS {#platforms}

Sandboxes run on Linux unless you set `platform: "darwin"`. Naming an Xcode or a macOS version picks macOS too:

```ts
const client = new TuistSandboxClient({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

See <.localized_link href="/guides/features/sandboxes#xcode">Choose an Xcode</.localized_link> and <.localized_link href="/guides/features/sandboxes#macos-version">Choose a macOS version</.localized_link> for the versions available. On a Mac, `repository` boots from that repository's <.localized_link href="/guides/features/sandboxes#ready-macs">prebuild</.localized_link>; give the token the `ci` scope too, so the prebuild can use your cache. The agent's workspace on a Mac is `/Users/runner/work`.

## Reach a server in the sandbox {#ports}

On macOS, list the ports your code needs in `exposedPorts`. `session.resolveExposedPort(port)` then returns a local address that reaches a server the agent started on that port:

```ts
const client = new TuistSandboxClient({ platform: "darwin", exposedPorts: [8080] })
const session = await client.create({ manifest: new Manifest() })

// After the agent starts a server on port 8080:
const { host, port } = await session.resolveExposedPort(8080)
const response = await fetch(`http://${host}:${port}/`)
```

## Keep a sandbox between runs {#resume}

A sandbox lives for two hours by default; set `lifetimeSeconds` for up to a day. With `pauseOnExit: true`, closing a session pauses the sandbox and keeps its files. Save the session's state to pick it up again later, in the same process or another one:

```ts
const client = new TuistSandboxClient({ platform: "darwin", pauseOnExit: true })
const session = await client.create({ manifest: new Manifest() })
await run(agent, "Write your notes to notes.md.", { sandbox: { session } })

const saved = await client.serializeSessionState(session.state)
await session.close()

// Later:
const resumed = await client.resume(await client.deserializeSessionState(saved))
await run(agent, "Continue from notes.md.", { sandbox: { session: resumed } })
```

The saved state holds no credentials; the client that resumes it uses its own token. If the sandbox no longer exists, `resume` creates a new one from the saved manifest. `commandTimeoutMs` sets how long a command the agent runs may take before it is stopped.
