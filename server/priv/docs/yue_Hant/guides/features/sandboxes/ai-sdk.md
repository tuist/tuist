---
{
  "title": "Vercel AI SDK",
  "titleTemplate": ":title · Sandboxes · 功能 · 指南 · Tuist",
  "description": "使用 @tuist/ai-sdk-sandbox 套件，喺 Tuist Sandboxes（Linux 或配備 Xcode 嘅 macOS）入面執行 Vercel AI SDK agents 同 tools。"
}
---
# Vercel AI SDK {#ai-sdk}

「 [AI SDK](https://ai-sdk.dev) 容許 tools 同 agents 喺你揀選嘅 [sandbox](https://ai-sdk.dev/docs/reference/ai-sdk-core/sandbox) 入面執行指令同編輯檔案。`@tuist/ai-sdk-sandbox` 套件將該 sandbox 變成 Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>，適用於 Linux 或配備 Xcode 嘅 Mac，令你使用 AI SDK 建構嘅 agent 可以編譯同測試 Apple 平台嘅程式碼。

## 安裝 {#install}

```bash
npm install @tuist/ai-sdk-sandbox ai
```

呢個套件需要 Node.js 22.15 或更高版本。

## 驗證 {#authenticate}

建立一個具有 `account:sandboxes:write` 權限嘅 <.localized_link href="/guides/server/authentication#account-tokens">帳戶 token</.localized_link>，並配合你帳戶嘅 handle 設定：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name ai-sdk
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

你亦可以喺程式碼中將佢哋作為 `token` 同 `accountHandle` 選項傳入。如果 sandbox 入面嘅指令需要使用你帳戶嘅 <.localized_link href="/guides/features/cache">cache</.localized_link>，請喺 token 加入 `ci` 等 cache 權限。.

## 為 tool 提供 sandbox {#tools}

建立 session，將其作為 `experimental_sandbox` 傳入 `generateText` 或 `streamText`，完成後再將其銷毀。呢個範例容許 model 喺 Mac 上使用 AI SDK 嘅 bash tool：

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

`session.restricted()` 只容許 tools 存取 sandbox 嘅指令同檔案。請喺你自己嘅程式碼中保留 session 本身，以便暫停、恢復或刪除 sandbox。

## 執行 agent harness {#harness}

`HarnessAgent` 透過 AI SDK 執行現有嘅 coding agents。將 Tuist session 作為其 sandbox 傳入：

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

除非你設定 `platform: "darwin"`，否則 session 會喺 Linux 上執行。指定 Xcode 或 macOS 版本亦會選擇 macOS：

```ts
const session = await createTuistNetworkSandboxSession({
  xcodeVersion: "26.1.1",
  osVersion: "macos-27",
})
```

請參閱 <.localized_link href="/guides/features/sandboxes#xcode">選擇 Xcode</.localized_link> 同 <.localized_link href="/guides/features/sandboxes#macos-version">選擇 macOS 版本</.localized_link> 了解可用版本。 `vcpus`, `memoryMb` 同 `workspaceGb` 決定 sandbox 嘅大小，如同 <.localized_link href="/guides/features/sandboxes#platforms">Linux 同 macOS</.localized_link> 入面嘅設定.

## 喺執行之間保留 sandbox {#resume}

sandbox 預設存活時間為兩小時；設定 `lifetimeSeconds` 可延長至最多一日。`session.stop()` 會暫停佢並保留檔案。若稍後需要再次使用，例如喺另一個請求中，請儲存 `session.id` 並恢復佢：

```ts
import { resumeTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"

const session = await resumeTuistNetworkSandboxSession({ sandboxId })
```

`session.destroy()` 會刪除 sandbox 及其檔案。
