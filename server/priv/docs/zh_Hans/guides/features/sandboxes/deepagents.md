---
{
  "title": "LangChain Deep Agents",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 沙盒（Linux 或配备 Xcode 的 macOS）中，使用 langchain-tuist 和 @tuist/deepagents-sandbox 包运行 LangChain Deep Agents 和 LangGraph 图。"
}
---
# LangChain Deep Agents {#deepagents}

[Deep Agents](https://docs.langchain.com/oss/python/deepagents/overview) 是 LangChain 的智能体运行框架。它在 [沙盒后端](https://docs.langchain.com/oss/python/deepagents/sandboxes) 中运行智能体的命令和文件工具。Python 的 `langchain-tuist` 包和 JavaScript 的 `@tuist/deepagents-sandbox` 包将该后端变为 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>，支持 Linux 或配备 Xcode 和 iOS 模拟器的 Mac，使 Deep Agent 能够构建和测试 Apple 平台代码。

## 安装 {#install}

::: code-group

```bash [Python]
pip install langchain-tuist
```

```bash [JavaScript]
npm install @tuist/deepagents-sandbox deepagents
```

:::

Python 包需要 Python 3.11 或更高版本，以及 `deepagents` 0.7.25 或更高版本。

## 身份验证 {#authenticate}

创建一个具有 `account:sandboxes:write` 权限的<.localized_link href="/guides/server/authentication#account-tokens">账号令牌</.localized_link>，并使用你的账号 handle 进行设置：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name deepagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

你也可以在代码中传递它们：Python 中使用 `token` 和 `account_handle`，JavaScript 中使用 `token` 和 `accountHandle`。

## 在沙盒中运行 Deep Agent {#agent}

创建一个沙盒，将其作为 `backend` 传递给智能体，完成后将其删除。此智能体在 Mac 上构建并运行 Swift 包：

::: code-group

```python [Python]
from deepagents import create_deep_agent
from langchain_tuist import TuistSandbox

sandbox = TuistSandbox.create(platform="darwin")
try:
    agent = create_deep_agent(model="openai:gpt-5.4-mini", backend=sandbox)
    task = "Create a Swift package that prints a greeting, then build and run it."
    result = agent.invoke({"messages": [{"role": "user", "content": task}]})
    print(result["messages"][-1].text)
finally:
    sandbox.kill()
```

```ts [JavaScript]
import { createDeepAgent } from "deepagents"
import { TuistSandbox } from "@tuist/deepagents-sandbox"

const sandbox = await TuistSandbox.create({ platform: "darwin" })
try {
  const agent = createDeepAgent({ model: "openai:gpt-5.4-mini", backend: sandbox })
  const task = "Create a Swift package that prints a greeting, then build and run it."
  const result = await agent.invoke({ messages: [{ role: "user", content: task }] })
  console.log(result.messages.at(-1)?.content)
} finally {
  await sandbox.kill()
}
```

:::

智能体的 `execute`, `read_file`, `write_file`, `edit_file`, `ls`, `grep` 和 `glob` 工具均在沙盒中运行。命令最长可运行六小时并返回完整输出；`kill()` 会删除沙盒及其文件。

要向沙盒预置文件或收集智能体生成的内容，请使用 `upload_files()` 和 `download_files()` (（JavaScript 中为 `uploadFiles()` 和 `downloadFiles()`）。它们可传输任意大小的原始字节。

## 选择 Linux 或 macOS {#platforms}

除非将 `platform` 设置为 `darwin`，否则沙盒默认在 Linux 上运行。指定 Xcode 或 macOS 版本也会选择 macOS：

```python
sandbox = TuistSandbox.create(xcode_version="26.1.1", os_version="macos-27")
```

可用版本请参见<.localized_link href="/guides/features/sandboxes#xcode">选择 Xcode</.localized_link>和<.localized_link href="/guides/features/sandboxes#macos-version">选择 macOS 版本</.localized_link>。`vcpus`, `memory_mb` 和 `workspace_gb` 用于选择沙盒大小，如<.localized_link href="/guides/features/sandboxes#platforms">Linux 和 macOS</.localized_link>中所述.

在 macOS 上，`/` 是只读系统卷。Deep Agents 将大型工具结果和对话历史保存在 `/large_tool_results/` 和 `/conversation_history/` 下，因此后端将这些路径存储在 `/tmp/deepagents` 下，智能体的文件工具会在此处找到它们。

## 为每个 LangGraph 线程保留一个沙盒 {#langgraph}

沙盒默认存活两小时；设置 `lifetime_seconds` (（或 `lifetimeSeconds`）可将其延长至最多一天，`extend()` 会重新启动它。生命周期结束后，它会暂停并被归档，其文件会保留下来。`TuistSandbox.connect(sandbox_id)` 可重新连接沙盒，在暂停时恢复它，或在归档时还原它。

这允许 LangGraph 图在多次交互中为每个线程保留一个沙盒。将线程的沙盒 ID 与线程一起存储，并在图工厂中连接它：

```python
import asyncio

from deepagents import create_deep_agent
from langchain_core.runnables import RunnableConfig
from langchain_tuist import TuistSandbox

sandbox_by_thread: dict[str, str] = {}  # your store or the thread's metadata


async def agent(config: RunnableConfig):
    thread_id = config["configurable"]["thread_id"]
    if sandbox_id := sandbox_by_thread.get(thread_id):
        backend = await asyncio.to_thread(TuistSandbox.connect, sandbox_id)
    else:
        backend = await asyncio.to_thread(TuistSandbox.create, lifetime_seconds=3600)
        sandbox_by_thread[thread_id] = backend.id
    return create_deep_agent(model="openai:gpt-5.4-mini", backend=backend)
```

`pause()` 会立即暂停沙盒并保留其文件；下一条命令会恢复它。

## 使用 Deep Agents Code {#deep-agents-code}

Python 包注册了一个 `tuist` 沙盒提供程序，用于 [Deep Agents Code](https://docs.langchain.com/oss/python/deepagents/cli)LangChain 的编码智能体 CLI：

```bash
pip install 'langchain-tuist[code]'
dcode --sandbox tuist
```

对于 Mac，请在 `~/.deepagents/config.toml` 中通过 `class_path` 声明 provider，因为 Deep Agents Code 仅会将 `params` 传递给在此处声明的 provider：

```toml
[sandboxes.providers.tuist]
class_path = "langchain_tuist.provider:TuistProvider"

[sandboxes.providers.tuist.params]
platform = "darwin"
```

`--sandbox-id` 用于附加到已有的沙盒。Deep Agents Code 0.1.88 在非交互式运行（`dcode -n`）结束时不会删除其创建的沙盒；沙盒会在空闲时暂停，并在生命周期结束时归档，因此请在 `params` 中设置 `lifetime_seconds` 以缩短该周期。
