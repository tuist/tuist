---
{
  "title": "OpenAI Agents SDK",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "使用 @tuist/openai-agents-sandbox 套件，在 Tuist 沙盒中執行 OpenAI Agents SDK 沙盒代理程式，支援 Linux 或搭載 Xcode 的 macOS。"
}
---
# OpenAI Agents SDK {#openai-agents}

來自 `SandboxAgent` 的 [OpenAI Agents SDK](https://developers.openai.com/api/docs/guides/agents/sandboxes) 在沙盒客戶端建立的沙盒中執行其 shell 指令並編輯檔案。`@tuist/openai-agents-sandbox` 套件提供了一個客戶端，其沙盒為 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>，可在 Linux 或配備 Xcode 的 Mac 上使用，讓沙盒代理能夠建置與測試 Apple 平台程式碼。

## 安裝 {#install}

```bash
npm install @tuist/openai-agents-sandbox @openai/agents
```

此套件需要 Node.js 22.13 或更新版本，以及 `@openai/agents` 0.23 或更新版本。

## 驗證 {#authenticate}

建立具有 `account:sandboxes:write` 範圍的<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>，並使用你的帳戶代號進行設定：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name openai-agents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

你也可以在程式碼中將它們作為 `token` 和 `accountHandle` 選項傳入。當沙盒中的指令需要使用你帳戶的<.localized_link href="/guides/features/cache">快取</.localized_link>時，請將 `ci` 等快取範圍新增至權杖中。.

## 為代理程式配置沙盒 {#agent}

將 `TuistSandboxClient` 作為執行的沙盒用戶端傳入。執行器會根據代理程式的資訊清單建立沙盒，並在執行結束時將其刪除：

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

代理程式會取得 SDK 的沙盒工具，這些工具皆在沙盒中執行：包含可寫入的長時間執行與互動式 Shell 指令、檔案編輯以及影像檢視。資訊清單檔案與目錄（包含使用 `local_file` 和 `local_dir` 從本機複製的項目）會在執行開始前寫入沙盒。

## 選擇 Linux 或 macOS {#platforms}

除非你設定 `platform: "darwin"`，否則沙盒預設在 Linux 上執行。指定 Xcode 或 macOS 版本也會選擇 macOS：

```ts
const client = new TuistSandboxClient({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

請參閱<.localized_link href="/guides/features/sandboxes#xcode">選擇 Xcode</.localized_link>與<.localized_link href="/guides/features/sandboxes#macos-version">選擇 macOS 版本</.localized_link>以了解可用版本。在 Mac 上，`repository` 會從該儲存庫的<.localized_link href="/guides/features/sandboxes#ready-macs">預先建置</.localized_link>啟動；請同時為權杖加上 `ci` 範圍，以便預先建置使用你的快取。代理程式在 Mac 上的工作區為 `/Users/runner/work`.

## 連線至沙盒內的伺服器 {#ports}

在 macOS 上，於 `exposedPorts` 中列出你的程式碼所需的連接埠. `session.resolveExposedPort(port)` 接著會傳回一個本機位址，可用以連線至代理程式在該連接埠上啟動的伺服器：

```ts
const client = new TuistSandboxClient({ platform: "darwin", exposedPorts: [8080] })
const session = await client.create({ manifest: new Manifest() })

// After the agent starts a server on port 8080:
const { host, port } = await session.resolveExposedPort(8080)
const response = await fetch(`http://${host}:${port}/`)
```

## 在多次執行間保留沙盒 {#resume}

沙盒預設存留時間為兩小時；可設定 `lifetimeSeconds` 最長至一天。啟用 `pauseOnExit: true` 後，關閉工作階段會暫停沙盒並保留其檔案。儲存工作階段的狀態，以便稍後在同一個或另一個處理程序中恢復使用：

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

儲存的狀態不包含任何憑證；恢復使用的工作階段用戶端會使用其自身的權杖。如果沙盒已不存在，`resume` 會根據儲存的資訊清單建立新的沙盒。`commandTimeoutMs` 可設定代理程式執行的指令在遭停止前允許的最長執行時間。
