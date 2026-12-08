---
{
  "title": "Vercel AI SDK",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run Vercel AI SDK agents and tools in Tuist Sandboxes, on Linux or on macOS with Xcode, with the @tuist/ai-sdk-sandbox package."
}
---
# Vercel AI SDK {#ai-sdk}

> [!IMPORTANT]
> **Invite-only**
>
> Tuist Sandboxes, both Linux and macOS, are currently invite-only. [Reach out](mailto:contact@tuist.dev) or ping us in the [community Slack](https://slack.tuist.dev) to request access for your account.

The [AI SDK](https://ai-sdk.dev) lets tools and agents run their commands and edit their files in a [sandbox](https://ai-sdk.dev/docs/reference/ai-sdk-core/sandbox) of your choice. The `@tuist/ai-sdk-sandbox` package makes that sandbox a Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>, on Linux or on a Mac with Xcode, so an agent you build with the AI SDK can build and test Apple-platform code.

## Install {#install}

```bash
npm install @tuist/ai-sdk-sandbox ai
```

The package needs Node.js 22.15 or later.

## Authenticate {#authenticate}

Create an <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> with the `account:sandboxes:write` scope, and set it with your account's handle:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name ai-sdk
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

You can also pass them in code as the `token` and `accountHandle` options. Add cache scopes such as `ci` to the token when commands in the sandbox should use your account's <.localized_link href="/guides/features/cache">cache</.localized_link>.

## Give a tool a sandbox {#tools}

Create a session, pass it to `generateText` or `streamText` as `experimental_sandbox`, and destroy it when you're done. This example lets a model use the AI SDK's bash tool on a Mac:

```bash
npm install @ai-sdk/tool-bash
```

```ts
import { createBashTool } from "@ai-sdk/tool-bash"
import { createTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"
import { generateText, isStepCount } from "ai"

const session = await createTuistNetworkSandboxSession({ platform: "darwin" })

try {
  const result = await generateText({
    model: "anthropic/claude-sonnet-5.5",
    tools: { bash: createBashTool() },
    experimental_sandbox: session.restricted(),
    stopWhen: isStepCount(8),
    prompt: "Write a Swift program that prints a greeting, then compile and run it.",
  })
  console.log(result.text)
} finally {
  await session.destroy()
}
```

`session.restricted()` gives tools access to the sandbox's commands and files only. Keep the session itself in your own code to pause, resume or delete the sandbox.

## Run an agent harness {#harness}

`HarnessAgent` runs established coding agents through the AI SDK. Pass it a Tuist session as its sandbox:

```ts
import { HarnessAgent } from "@ai-sdk/harness/agent"
import { createPi } from "@ai-sdk/harness-pi"
import { createTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"

const agent = new HarnessAgent({ harness: createPi({ auth: "openai" }) })
const sandboxSession = await createTuistNetworkSandboxSession({ platform: "linux" })
const session = await agent.createSession({ sandboxSession })

try {
  const result = await agent.generate({
    session,
    prompt: "Create fizzbuzz.py, run it, and reply with its output.",
  })
  console.log(result.text)
} finally {
  await session.destroy()
  await sandboxSession.destroy()
}
```

## Choose Linux or macOS {#platforms}

Sessions run on Linux unless you set `platform: "darwin"`. Naming an Xcode or a macOS version picks macOS too:

```ts
const session = await createTuistNetworkSandboxSession({
  xcodeVersion: "26.1.1",
  osVersion: "macos-27",
})
```

See <.localized_link href="/guides/features/sandboxes#xcode">Choose an Xcode</.localized_link> and <.localized_link href="/guides/features/sandboxes#macos-version">Choose a macOS version</.localized_link> for the versions available. `vcpus`, `memoryMb` and `workspaceGb` pick the sandbox's size, as in <.localized_link href="/guides/features/sandboxes#platforms">Linux and macOS</.localized_link>.

## Keep a sandbox between runs {#resume}

A sandbox lives for two hours by default; set `lifetimeSeconds` for up to a day. `session.stop()` pauses it and keeps its files. To pick it up again later, for example in another request, save `session.id` and resume it:

```ts
import { resumeTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"

const session = await resumeTuistNetworkSandboxSession({ sandboxId })
```

`session.destroy()` deletes the sandbox and its files.
