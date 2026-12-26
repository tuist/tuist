---
{
  "title": "OpenAI Agents SDK",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "使用 @tuist/openai-agents-sandbox 套件，喺 Tuist Sandboxes 入面執行 OpenAI Agents SDK 沙盒 agent，支援 Linux 或者配備 Xcode 嘅 macOS。"
}
---
# OpenAI Agents SDK {#openai-agents}

一個來自 `SandboxAgent` 嘅 [OpenAI Agents SDK](https://developers.openai.com/api/docs/guides/agents/sandboxes) 會喺沙盒客戶端建立嘅沙盒入面執行 shell 指令同編輯檔案。`@tuist/openai-agents-sandbox` 套件提供咗一個客戶端，佢嘅沙盒就係 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>，支援 Linux 或者配備 Xcode 嘅 Mac，等沙盒 agent 可以編譯同測試 Apple 平台嘅程式碼。

## 安裝 {#install}

```bash
npm install @tuist/openai-agents-sandbox @openai/agents
```

呢個套件需要 Node.js 22.13 或以上版本，以及 `@openai/agents` 0.23 或以上版本。

## 驗證 {#authenticate}

建立一個具有 `account:sandboxes:write` 權限範圍嘅<.localized_link href="/guides/server/authentication#account-tokens">帳戶 token</.localized_link>，並用你帳戶嘅 handle 嚟設定佢：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name openai-agents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

你亦可以喺程式碼入面將佢哋作為 `token` 同 `accountHandle` 選項傳入。如果沙盒入面嘅指令需要使用你帳戶嘅<.localized_link href="/guides/features/cache">快取</.localized_link>，請喺 token 加入 `ci` 等快取權限範圍。.

## 為 agent 分配沙盒 {#agent}

將 `TuistSandboxClient` 作為執行嘅沙盒客戶端傳入。Runner 會根據 agent 嘅 manifest 建立沙盒，並喺執行結束時刪除佢：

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

Agent 會取得 SDK 嘅沙盒工具，全部喺沙盒入面運行：包括 shell 指令（例如佢可以寫入嘅長時間運行同互動式指令）、檔案編輯同圖片檢視。Manifest 檔案同目錄，包括用 `local_file` 同 `local_dir` 從你部機複製過嚟嘅，都會喺執行開始前寫入沙盒。

## 選擇 Linux 或 macOS {#platforms}

除非你設定 `platform: "darwin"`，否則沙盒會喺 Linux 上運行。指定 Xcode 或 macOS 版本亦會選擇 macOS：

```ts
const client = new TuistSandboxClient({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

請參閱<.localized_link href="/guides/features/sandboxes#xcode">選擇 Xcode</.localized_link>同<.localized_link href="/guides/features/sandboxes#macos-version">選擇 macOS 版本</.localized_link>以了解可用版本。喺 Mac 上，`repository` 會從該 repository 嘅<.localized_link href="/guides/features/sandboxes#ready-macs">預先編譯</.localized_link>啟動；請同時賦予 token `ci` 權限範圍，等預先編譯可以使用你嘅快取。Agent 喺 Mac 上嘅工作目錄係 `/Users/runner/work`.

## 連接沙盒入面嘅伺服器 {#ports}

喺 macOS 上，喺 `exposedPorts` 列出你程式碼需要嘅端口. `session.resolveExposedPort(port)` 隨後會返回一個本地位址，用嚟連接 agent 喺該端口啟動嘅伺服器：

```ts
const client = new TuistSandboxClient({ platform: "darwin", exposedPorts: [8080] })
const session = await client.create({ manifest: new Manifest() })

// After the agent starts a server on port 8080:
const { host, port } = await session.resolveExposedPort(8080)
const response = await fetch(`http://${host}:${port}/`)
```

## 喺執行之間保留沙盒 {#resume}

沙盒預設存活兩小時；設定 `lifetimeSeconds` 可延長至最多一日。使用 `pauseOnExit: true` 嘅話，關閉 session 會暫停沙盒並保留佢嘅檔案。儲存 session 狀態以便之後喺同一個或另一個 process 恢復：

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

儲存嘅狀態唔會包含任何憑證；恢復佢嘅客戶端會使用自己嘅 token。如果沙盒已經唔存在，`resume` 會根據儲存嘅 manifest 建立一個新沙盒。`commandTimeoutMs` 設定 agent 執行嘅指令喺被終止前可以運行幾耐。
