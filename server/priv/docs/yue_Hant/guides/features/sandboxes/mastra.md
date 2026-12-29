---
{
  "title": "Mastra",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "使用 @tuist/mastra-sandbox 套件，喺 Tuist Sandboxes（Linux 或配備 Xcode 嘅 macOS）入面執行 Mastra agent 嘅指令同處理檔案。"
}
---
# Mastra {#mastra}

一個 [Mastra](https://mastra.ai) agent 會喺佢 workspace 嘅 [沙盒](https://mastra.ai/docs/workspace/sandbox)。`@tuist/mastra-sandbox` 套件會將該沙盒變成 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>，支援 Linux 或配備 Xcode 嘅 Mac，令 Mastra agent 可以編譯同測試 Apple 平台嘅程式碼。

## 安裝 {#install}

```bash
npm install @tuist/mastra-sandbox @mastra/core
```

呢個套件需要 Node.js 22.13 或之後版本，以及 `@mastra/core` 1.80 或之後版本。

## 驗證 {#authenticate}

建立一個帶有 `account:sandboxes:write` 權限範圍嘅 <.localized_link href="/guides/server/authentication#account-tokens">帳戶 token</.localized_link>，並用你帳戶嘅 handle 設定佢：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name mastra
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

如果沙盒入面嘅指令需要使用你帳戶嘅 <.localized_link href="/guides/features/cache">快取</.localized_link>，請喺 token 加入 `ci` 等快取權限範圍.

## 賦予 agent 一個沙盒 {#agent}

建立一個 `TuistSandbox`，將佢用做 workspace 嘅沙盒同檔案系統，然後將 workspace 交畀你嘅 agent：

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

Agent 會獲得 Mastra 嘅 workspace 工具，全部喺沙盒入面執行：包括指令、佢可以寫入同停止嘅背景程式，以及檔案操作。

## 選擇 Linux 或 macOS {#platforms}

除非你設定 `platform: "darwin"`，否則沙盒預設喺 Linux 執行。指定 Xcode 或 macOS 版本都會選擇 macOS：

```ts
const sandbox = new TuistSandbox({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

請參閱 <.localized_link href="/guides/features/sandboxes#xcode">選擇 Xcode</.localized_link> 同 <.localized_link href="/guides/features/sandboxes#macos-version">選擇 macOS 版本</.localized_link> 了解可用版本。喺 Mac 上，`repository` 會從該 repository 嘅 <.localized_link href="/guides/features/sandboxes#ready-macs">預先編譯</.localized_link> 啟動；請同時賦予 token `ci` 權限範圍，等預先編譯可以使用你嘅快取。

## 連接沙盒入面嘅伺服器 {#ports}

喺 macOS 上，`sandbox.forwardPort(port)` 會返回一個本地 URL，你嘅程式碼可以呼叫佢嚟連接 agent 啟動嘅伺服器；而 `sandbox.networking.getPortUrl(port)` 會返回一個 URL，你帳戶嘅成員可以喺瀏覽器入面開啟。

## 喺多次執行之間保留沙盒 {#resume}

沙盒預設存活兩個小時；設定 `lifetimeSeconds` 可延長至最多一日。`stop()` 會暫停佢並保留檔案。如果之後想恢復使用，請儲存 `sandbox.sandboxId` 並傳返畀佢：

```ts
const sandbox = new TuistSandbox({ sandboxId })
```

`destroy()` 會刪除沙盒同埋佢嘅檔案。當所有 host 都忙碌時，`capacityWaitMs` 會設定喺放棄之前持續請求嘅時間。
