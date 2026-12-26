---
{
  "title": "Vercel AI SDK",
  "titleTemplate": ":title · Sandboxes · 功能 · 指南 · Tuist",
  "description": "使用 @tuist/ai-sdk-sandbox 套件，在 Tuist Sandboxes（Linux 或搭載 Xcode 的 macOS）中執行 Vercel AI SDK 代理與工具。"
}
---
# Vercel AI SDK {#ai-sdk}

此 [AI SDK](https://ai-sdk.dev) 可讓工具與代理程式在 [沙盒](https://ai-sdk.dev/docs/reference/ai-sdk-core/sandbox) 中執行指令並編輯檔案。透過 `@tuist/ai-sdk-sandbox` 套件，該沙盒即成為 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>，支援 Linux 或搭載 Xcode 的 Mac，讓你可以使用 AI SDK 建置的代理程式來建置與測試 Apple 平台程式碼。

## 安裝 {#install}

```bash
npm install @tuist/ai-sdk-sandbox ai
```

此套件需要 Node.js 22.15 或更高版本。

## 驗證 {#authenticate}

建立具有 `account:sandboxes:write` 範圍的<.localized_link href="/guides/server/authentication#account-tokens">帳號權杖</.localized_link>，並使用你的帳號代號進行設定：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name ai-sdk
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

你也可以在程式碼中將它們作為 `token` 和 `accountHandle` 選項傳入。當沙盒中的指令需要使用你帳號的<.localized_link href="/guides/features/cache">快取</.localized_link>時，請將 `ci` 等快取範圍新增至權杖中.

## 為工具指定沙盒 {#tools}

建立一個工作階段，將其作為 `experimental_sandbox` 傳入 `generateText` 或 `streamText`，並在完成後將其銷毀。此範例可讓模型在 Mac 上使用 AI SDK 的 bash 工具：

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

`session.restricted()` 僅允許工具存取沙盒的指令與檔案。請將工作階段本身保留在你的程式碼中，以便暫停、繼續或刪除沙盒。

## 執行代理程式框架 {#harness}

`HarnessAgent` 透過 AI SDK 執行成熟的程式碼代理程式。將 Tuist 工作階段作為其沙盒傳入：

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

## 選擇 Linux 或 macOS {#platforms}

除非你設定 `platform: "darwin"`，否則工作階段會在 Linux 上執行。指定 Xcode 或 macOS 版本也會選擇 macOS：

```ts
const session = await createTuistNetworkSandboxSession({
  xcodeVersion: "26.1.1",
  osVersion: "macos-27",
})
```

請參閱<.localized_link href="/guides/features/sandboxes#xcode">選擇 Xcode</.localized_link>與<.localized_link href="/guides/features/sandboxes#macos-version">選擇 macOS 版本</.localized_link>以了解可用版本。`vcpus`, `memoryMb` 與 `workspaceGb` 決定沙盒的大小，如同<.localized_link href="/guides/features/sandboxes#platforms">Linux 與 macOS</.localized_link>中的設定.

## 在多次執行間保留沙盒 {#resume}

沙盒預設存留時間為兩小時；可設定 `lifetimeSeconds` 延長至最多一天。`session.stop()` 會暫停沙盒並保留其檔案。若要在稍後（例如另一個請求中）繼續使用，請儲存 `session.id` 並恢復它：

```ts
import { resumeTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"

const session = await resumeTuistNetworkSandboxSession({ sandboxId })
```

`session.destroy()` 會刪除沙盒及其檔案。
