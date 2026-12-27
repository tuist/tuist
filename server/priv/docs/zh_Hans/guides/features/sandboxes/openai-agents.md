---
{
  "title": "OpenAI Agents SDK",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "使用 @tuist/openai-agents-sandbox 包，在 Tuist 沙盒中运行 OpenAI Agents SDK 沙盒代理，支持 Linux 或带有 Xcode 的 macOS。"
}
---
# OpenAI Agents SDK {#openai-agents}

来自 `SandboxAgent` 的 [OpenAI Agents SDK](https://developers.openai.com/api/docs/guides/agents/sandboxes) 在沙盒客户端创建的沙盒中运行其 shell 命令并编辑文件。`@tuist/openai-agents-sandbox` 包提供了一个客户端，其沙盒为 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>，支持 Linux 或搭载 Xcode 的 Mac，使沙盒代理能够构建和测试 Apple 平台代码。

## 安装 {#install}

```bash
npm install @tuist/openai-agents-sandbox @openai/agents
```

该包需要 Node.js 22.13 或更高版本，以及 `@openai/agents` 0.23 或更高版本。

## 身份验证 {#authenticate}

创建一个具有 `account:sandboxes:write` 作用域的<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>，并使用你的账户标识进行设置：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name openai-agents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

你也可以在代码中将它们作为 `token` 和 `accountHandle` 选项传入。当沙盒中的命令需要使用你账户的<.localized_link href="/guides/features/cache">缓存</.localized_link>时，请向令牌添加 `ci` 等缓存作用域。.

## 为代理分配沙盒 {#agent}

将 `TuistSandboxClient` 作为运行的沙盒客户端传入。运行器会根据代理的清单创建沙盒，并在运行结束时将其删除：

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

代理会获得 SDK 的沙盒工具，所有工具均在沙盒中运行：shell 命令（包括可写入的长时间运行和交互式命令）、文件编辑和图像查看。清单文件和目录（包括使用 `local_file` 和 `local_dir` 从你的机器复制的文件和目录）会在运行开始前写入沙盒。

## 选择 Linux 或 macOS {#platforms}

除非你设置 `platform: "darwin"`，否则沙盒将在 Linux 上运行。指定 Xcode 或 macOS 版本也会选择 macOS：

```ts
const client = new TuistSandboxClient({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

有关可用版本，请参阅<.localized_link href="/guides/features/sandboxes#xcode">选择 Xcode</.localized_link>和<.localized_link href="/guides/features/sandboxes#macos-version">选择 macOS 版本</.localized_link>。在 Mac 上，`repository` 会从该仓库的<.localized_link href="/guides/features/sandboxes#ready-macs">预构建</.localized_link>启动；请同时为令牌授予 `ci` 作用域，以便预构建可以使用你的缓存。代理在 Mac 上的工作区为 `/Users/runner/work`.

## 访问沙盒中的服务器 {#ports}

在 macOS 上，在 `exposedPorts` 中列出你的代码所需的端口. 然后，`session.resolveExposedPort(port)` 会返回一个本地地址，该地址可访问代理在该端口上启动的服务器：

```ts
const client = new TuistSandboxClient({ platform: "darwin", exposedPorts: [8080] })
const session = await client.create({ manifest: new Manifest() })

// After the agent starts a server on port 8080:
const { host, port } = await session.resolveExposedPort(8080)
const response = await fetch(`http://${host}:${port}/`)
```

## 在多次运行之间保留沙盒 {#resume}

沙盒默认存活两小时；设置 `lifetimeSeconds` 可使其最长存活一天。使用 `pauseOnExit: true` 时，关闭会话会暂停沙盒并保留其文件。保存会话状态以便稍后在同一进程或另一个进程中恢复：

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

保存的状态不包含任何凭证；恢复它的客户端会使用其自己的令牌。如果沙盒不再存在，`resume` 会根据保存的清单创建一个新沙盒。`commandTimeoutMs` 用于设置代理运行的命令在被停止前可执行的最长时间。
