---
{
  "title": "Mastra",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "使用 @tuist/mastra-sandbox 套件，在 Tuist 沙盒（Linux 或搭載 Xcode 的 macOS）中執行 Mastra 代理人的指令與檔案。"
}
---
# Mastra {#mastra}

一個 [Mastra](https://mastra.ai) 代理人在其工作區的 [沙盒](https://mastra.ai/docs/workspace/sandbox)。`@tuist/mastra-sandbox` 套件可將該沙盒轉換為 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>，支援 Linux 或搭載 Xcode 的 Mac，讓 Mastra 代理人能夠建置與測試 Apple 平台程式碼。

## 安裝 {#install}

```bash
npm install @tuist/mastra-sandbox @mastra/core
```

此套件需要 Node.js 22.13 或更新版本，以及 `@mastra/core` 1.80 或更新版本。

## 驗證 {#authenticate}

建立具有 `account:sandboxes:write` 範圍的<.localized_link href="/guides/server/authentication#account-tokens">帳號權杖</.localized_link>，並使用您的帳號代號進行設定：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name mastra
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

當沙盒中的指令需要使用您帳號的<.localized_link href="/guides/features/cache">快取</.localized_link>時，請將 `ci` 等快取範圍新增至權杖.

## 為代理人提供沙盒 {#agent}

建立 `TuistSandbox`，將其用作工作區的沙盒與檔案系統，並將工作區提供給您的代理人：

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

代理人將取得 Mastra 的工作區工具，所有工具皆在沙盒中執行：包含指令、可寫入與停止的背景處理程序，以及檔案操作。

## 選擇 Linux 或 macOS {#platforms}

除非您設定 `platform: "darwin"`，否則沙盒預設在 Linux 上執行。指定 Xcode 或 macOS 版本也會選擇 macOS：

```ts
const sandbox = new TuistSandbox({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

請參閱<.localized_link href="/guides/features/sandboxes#xcode">選擇 Xcode</.localized_link>與<.localized_link href="/guides/features/sandboxes#macos-version">選擇 macOS 版本</.localized_link>以了解可用版本。在 Mac 上，`repository` 會從該儲存庫的<.localized_link href="/guides/features/sandboxes#ready-macs">預先建置</.localized_link>啟動；請同時為權杖加上 `ci` 範圍，以便預先建置使用您的快取。

## 連線至沙盒中的伺服器 {#ports}

在 macOS 上，`sandbox.forwardPort(port)` 會傳回一個本機 URL，您的程式碼可呼叫此 URL 來連線至代理人啟動的伺服器；而 `sandbox.networking.getPortUrl(port)` 則會傳回一個 URL，您帳號的成員可在瀏覽器中開啟此 URL。

## 在執行之間保留沙盒 {#resume}

沙盒預設存留時間為兩小時；設定 `lifetimeSeconds` 可延長至最多一天。`stop()` 會暫停沙盒並保留其檔案。若要在稍後繼續使用，請儲存 `sandbox.sandboxId` 並將其傳回：

```ts
const sandbox = new TuistSandbox({ sandboxId })
```

`destroy()` 會刪除沙盒及其檔案。當所有主機都忙碌時，`capacityWaitMs` 可設定在放棄前持續要求主機的等待時間。
