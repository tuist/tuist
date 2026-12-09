---
{
  "title": "Mastra",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run Mastra agents' commands and files in Tuist Sandboxes, on Linux or on macOS with Xcode, with the @tuist/mastra-sandbox package."
}
---
# Mastra {#mastra}

> [!IMPORTANT]
> **Invite-only**
>
> Tuist Sandboxes, both Linux and macOS, are currently invite-only. [Reach out](mailto:contact@tuist.dev) or ping us in the [community Discord](https://discord.gg/VDX5Tq8x99) to request access for your account.

A [Mastra](https://mastra.ai) agent runs its commands and edits its files in its workspace's [sandbox](https://mastra.ai/docs/workspace/sandbox). The `@tuist/mastra-sandbox` package makes that sandbox a Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>, on Linux or on a Mac with Xcode, so a Mastra agent can build and test Apple-platform code.

## Install {#install}

```bash
npm install @tuist/mastra-sandbox @mastra/core
```

The package needs Node.js 22.13 or later and `@mastra/core` 1.80 or later.

## Authenticate {#authenticate}

Create an <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> with the `account:sandboxes:write` scope, and set it with your account's handle:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name mastra
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

Add cache scopes such as `ci` to the token when commands in the sandbox should use your account's <.localized_link href="/guides/features/cache">cache</.localized_link>.

## Give an agent a sandbox {#agent}

Create a `TuistSandbox`, use it as the workspace's sandbox and filesystem, and give the workspace to your agent:

```ts
import { Agent } from "@mastra/core/agent"
import { Workspace } from "@mastra/core/workspace"
import { TuistSandbox } from "@tuist/mastra-sandbox"

const sandbox = new TuistSandbox({ platform: "darwin" })
const workspace = new Workspace({ sandbox, filesystem: sandbox.filesystem })

const agent = new Agent({
  id: "ios-agent",
  name: "iOS agent",
  instructions: "Build and test the app in the workspace.",
  model: "openai/gpt-5.1",
  workspace,
})

try {
  const result = await agent.generate("Write a Swift program that prints a greeting, then compile and run it.")
  console.log(result.text)
} finally {
  await workspace.destroy()
}
```

The agent gets Mastra's workspace tools, all running in the sandbox: commands, background processes it can write to and stop, and file operations.

## Choose Linux or macOS {#platforms}

Sandboxes run on Linux unless you set `platform: "darwin"`. Naming an Xcode or a macOS version picks macOS too:

```ts
const sandbox = new TuistSandbox({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

See <.localized_link href="/guides/features/sandboxes#xcode">Choose an Xcode</.localized_link> and <.localized_link href="/guides/features/sandboxes#macos-version">Choose a macOS version</.localized_link> for the versions available. On a Mac, `repository` boots from that repository's <.localized_link href="/guides/features/sandboxes#ready-macs">prebuild</.localized_link>; give the token the `ci` scope too, so the prebuild can use your cache.

## Reach a server in the sandbox {#ports}

On macOS, `sandbox.forwardPort(port)` returns a local URL your code can call to reach a server the agent started, and `sandbox.networking.getPortUrl(port)` returns a URL that members of your account can open in their browser.

## Keep a sandbox between runs {#resume}

A sandbox lives for two hours by default; set `lifetimeSeconds` for up to a day. `stop()` pauses it and keeps its files. To pick it up again later, save `sandbox.sandboxId` and pass it back:

```ts
const sandbox = new TuistSandbox({ sandboxId })
```

`destroy()` deletes the sandbox and its files. When every host is busy, `capacityWaitMs` sets how long to keep asking for one before giving up.
