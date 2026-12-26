---
{
  "title": "Vercel AI SDK",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "使用 @tuist/ai-sdk-sandbox 包，在 Tuist Sandboxes（Linux 或搭载 Xcode 的 macOS）中运行 Vercel AI SDK 代理和工具。"
}
---
# Vercel AI SDK {#ai-sdk}

这 [AI SDK](https://ai-sdk.dev) 允许工具和代理在 [沙盒](https://ai-sdk.dev/docs/reference/ai-sdk-core/sandbox) 由你选择。`@tuist/ai-sdk-sandbox` 包可将该环境转化为 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>，支持 Linux 或安装了 Xcode 的 Mac，让你使用 AI SDK 构建的智能体能够构建和测试 Apple 平台代码。

## 安装 {#install}

```bash
npm install @tuist/ai-sdk-sandbox ai
```

该包需要 Node.js 22.15 或更高版本。

## 身份验证 {#authenticate}

创建一个具有 `account:sandboxes:write` 权限的<.localized_link href="/guides/server/authentication#account-tokens">账号令牌</.localized_link>，并使用你的账号句柄进行设置：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name ai-sdk
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

你也可以在代码中将它们作为 `token` 和 `accountHandle` 选项传入。当沙盒中的命令需要使用你账号的<.localized_link href="/guides/features/cache">缓存</.localized_link>时，请向令牌添加 `ci` 等缓存权限。.

## 为工具分配沙盒 {#tools}

创建一个会话，将其作为 `experimental_sandbox` 传递给 `generateText` 或 `streamText`，并在完成后销毁它。此示例允许模型在 Mac 上使用 AI SDK 的 bash 工具：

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

`session.restricted()` 仅允许工具访问沙盒的命令和文件。请在你的代码中保留会话本身，以便暂停、恢复或删除沙盒。

## 运行代理框架 {#harness}

`HarnessAgent` 通过 AI SDK 运行成熟的编码代理。为其传入一个 Tuist 会话作为沙盒：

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

## 选择 Linux 或 macOS {#platforms}

除非设置 `platform: "darwin"`，否则会话将在 Linux 上运行。指定 Xcode 或 macOS 版本也会选择 macOS：

```ts
const session = await createTuistNetworkSandboxSession({
  xcodeVersion: "26.1.1",
  osVersion: "macos-27",
})
```

请参阅<.localized_link href="/guides/features/sandboxes#xcode">选择 Xcode</.localized_link>和<.localized_link href="/guides/features/sandboxes#macos-version">选择 macOS 版本</.localized_link>了解可用版本。`vcpus`, `memoryMb` 和 `workspaceGb` 用于选择沙盒的大小，如<.localized_link href="/guides/features/sandboxes#platforms">Linux 和 macOS</.localized_link>中所述.

## 在多次运行之间保留沙盒 {#resume}

沙盒默认存活两小时；设置 `lifetimeSeconds` 可最长保留一天。`session.stop()` 会暂停沙盒并保留其文件。若要在稍后（例如在另一个请求中）恢复使用，请保存 `session.id` 并恢复它：

```ts
import { resumeTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"

const session = await resumeTuistNetworkSandboxSession({ sandboxId })
```

`session.destroy()` 会删除沙盒及其文件。
