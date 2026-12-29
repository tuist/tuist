---
{
  "title": "Mastra",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "使用 @tuist/mastra-sandbox 包，在 Tuist 沙盒（支持 Linux 或搭载 Xcode 的 macOS）中运行 Mastra 代理的命令并操作其文件。"
}
---
# Mastra {#mastra}

一个 [Mastra](https://mastra.ai) 代理在其工作区的 [沙盒](https://mastra.ai/docs/workspace/sandbox)中运行命令并编辑文件。`@tuist/mastra-sandbox` 包将该沙盒变为 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>，支持 Linux 或搭载 Xcode 的 Mac，使 Mastra 代理能够构建和测试 Apple 平台代码。

## 安装 {#install}

```bash
npm install @tuist/mastra-sandbox @mastra/core
```

该包需要 Node.js 22.13 或更高版本，以及 `@mastra/core` 1.80 或更高版本。

## 身份验证 {#authenticate}

创建一个具有 `account:sandboxes:write` 权限范围的<.localized_link href="/guides/server/authentication#account-tokens">账号令牌</.localized_link>，并使用你的账号句柄进行设置：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name mastra
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

当沙盒中的命令需要使用你账号的<.localized_link href="/guides/features/cache">缓存</.localized_link>时，请将 `ci` 等缓存权限范围添加到令牌中.

## 为代理分配沙盒 {#agent}

创建一个 `TuistSandbox`，将其用作工作区的沙盒和文件系统，并将工作区交给你的代理：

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

代理将获得 Mastra 的工作区工具，所有工具均在沙盒中运行：包括命令、可写入和停止的后台进程，以及文件操作。

## 选择 Linux 或 macOS {#platforms}

除非设置 `platform: "darwin"`，否则沙盒将在 Linux 上运行。指定 Xcode 或 macOS 版本也会选择 macOS：

```ts
const sandbox = new TuistSandbox({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

请参阅<.localized_link href="/guides/features/sandboxes#xcode">选择 Xcode</.localized_link>和<.localized_link href="/guides/features/sandboxes#macos-version">选择 macOS 版本</.localized_link>了解可用版本。在 Mac 上，`repository` 会从该仓库的<.localized_link href="/guides/features/sandboxes#ready-macs">预构建</.localized_link>启动；请同时为令牌赋予 `ci` 权限范围，以便预构建使用你的缓存。

## 访问沙盒中的服务器 {#ports}

在 macOS 上，`sandbox.forwardPort(port)` 会返回一个本地 URL，你的代码可以调用该 URL 来访问代理启动的服务器；`sandbox.networking.getPortUrl(port)` 则返回一个 URL，你账号的成员可以在浏览器中打开它。

## 在多次运行之间保留沙盒 {#resume}

沙盒默认存活两小时；设置 `lifetimeSeconds` 可延长至最多一天。`stop()` 会暂停沙盒并保留其文件。若要在稍后恢复使用，请保存 `sandbox.sandboxId` 并将其传回：

```ts
const sandbox = new TuistSandbox({ sandboxId })
```

`destroy()` 会删除沙盒及其文件。当所有主机都繁忙时，`capacityWaitMs` 用于设置在放弃前持续请求主机的时长。
