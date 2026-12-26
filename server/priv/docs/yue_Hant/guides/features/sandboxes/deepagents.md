---
{
  "title": "LangChain Deep Agents",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist 沙盒（Linux 或配備 Xcode 嘅 macOS）入面，使用 langchain-tuist 同 @tuist/deepagents-sandbox 套件執行 LangChain Deep Agents 同 LangGraph graphs。"
}
---
# LangChain Deep Agents {#deepagents}

[Deep Agents](https://docs.langchain.com/oss/python/deepagents/overview) 係 LangChain 嘅 agent harness。佢會將 agent 嘅指令同檔案工具喺你選擇嘅 [沙盒後端](https://docs.langchain.com/oss/python/deepagents/sandboxes) 入面運行。Python 嘅 `langchain-tuist` 套件同 JavaScript 嘅 `@tuist/deepagents-sandbox` 套件將該後端變成 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>，適用於 Linux 或配備 Xcode 同 iOS Simulator 嘅 Mac，讓 Deep Agent 可以建構同測試 Apple 平台嘅程式碼。

## 安裝 {#install}

::: code-group

```bash [Python]
pip install langchain-tuist
```

```bash [JavaScript]
npm install @tuist/deepagents-sandbox deepagents
```

:::

Python 套件需要 Python 3.11 或更高版本，以及 `deepagents` 0.7.25 或更高版本。

## 驗證 {#authenticate}

建立一個具有 `account:sandboxes:write` 權限嘅 <.localized_link href="/guides/server/authentication#account-tokens">帳戶 token</.localized_link>，並連同你帳戶嘅 handle 一併設定：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name deepagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

你亦可以喺程式碼中傳遞佢哋：Python 使用 `token` 同 `account_handle`，JavaScript 使用 `token` 同 `accountHandle`。

## 喺沙盒入面執行 Deep Agent {#agent}

建立一個沙盒，將其作為 `backend` 傳遞畀 agent，完成後刪除佢。呢個 agent 會喺 Mac 上建構同執行 Swift package：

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

Agent 嘅 `execute`, `read_file`, `write_file`, `edit_file`, `ls`, `grep` 同 `glob` 工具全部喺沙盒入面運行。指令可以執行長達六小時並返回完整輸出；`kill()` 會刪除沙盒及其檔案。

要將檔案預先載入沙盒或收集 agent 產生嘅內容，請使用 `upload_files()` 同 `download_files()` (（JavaScript 中為 `uploadFiles()` 同 `downloadFiles()`）。佢哋可以傳輸任何大小嘅原始位元組。

## 選擇 Linux 或 macOS {#platforms}

除非你將 `platform` 設定為 `darwin`，否則沙盒預設喺 Linux 上運行。指定 Xcode 或 macOS 版本亦會選擇 macOS：

```python
sandbox = TuistSandbox.create(xcode_version="26.1.1", os_version="macos-27")
```

請參閱 <.localized_link href="/guides/features/sandboxes#xcode">選擇 Xcode</.localized_link> 同 <.localized_link href="/guides/features/sandboxes#macos-version">選擇 macOS 版本</.localized_link> 了解可用版本。`vcpus`, `memory_mb` 同 `workspace_gb` 決定沙盒嘅大小，如同 <.localized_link href="/guides/features/sandboxes#platforms">Linux 同 macOS</.localized_link> 入面嘅設定.

喺 macOS 上，`/` 係唯讀嘅系統磁碟區。Deep Agents 會將大型工具結果同對話歷史記錄存放喺 `/large_tool_results/` 同 `/conversation_history/` 之下，因此後端會將呢啲路徑儲存喺 `/tmp/deepagents` 之下，而 agent 嘅檔案工具會喺嗰度搵到佢哋。

## 為每個 LangGraph thread 保留一個沙盒 {#langgraph}

沙盒預設存活時間為兩小時；設定 `lifetime_seconds` (`lifetimeSeconds`）最長可達一日，並使用 `extend()` 重新啟動。當存活時間結束時，佢會暫停並被封存，其檔案會保留落嚟。`TuistSandbox.connect(sandbox_id)` 會重新連接沙盒，喺暫停時恢復佢，或喺封存時還原佢。

咁樣就可以讓 LangGraph graph 喺每個 turn 中為每個 thread 保留一個沙盒。將 thread 嘅沙盒 ID 同 thread 一齊儲存，並喺 graph factory 中連接佢：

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

`pause()` 會立即暫停沙盒並保留其檔案；下一個指令會恢復佢。

## 使用 Deep Agents Code {#deep-agents-code}

Python 套件為 `tuist` 註冊咗一個沙盒提供者，用於 [Deep Agents Code](https://docs.langchain.com/oss/python/deepagents/cli)，LangChain 嘅 coding agent CLI：

```bash
pip install 'langchain-tuist[code]'
dcode --sandbox tuist
```

喺 Mac 上，請喺 `~/.deepagents/config.toml` 入面用 `class_path` 宣告 provider，因為 Deep Agents Code 只會將 `params` 傳俾喺嗰度宣告嘅 provider：

```toml
[sandboxes.providers.tuist]
class_path = "langchain_tuist.provider:TuistProvider"

[sandboxes.providers.tuist.params]
platform = "darwin"
```

`--sandbox-id` 會連接至你已經有嘅 sandbox。Deep Agents Code 0.1.88 唔會喺非互動式執行 (`dcode -n`) 結束時刪除佢建立嘅 sandbox；佢會喺閒置時暫停，並喺生命週期結束時被歸檔，所以請喺 `params` 入面設定 `lifetime_seconds` 嚟縮短呢段時間。
