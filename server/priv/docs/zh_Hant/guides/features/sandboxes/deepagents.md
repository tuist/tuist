---
{
  "title": "LangChain Deep Agents",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 沙盒中執行 LangChain Deep Agents 和 LangGraph 圖表，支援 Linux 或搭載 Xcode 的 macOS，並使用 langchain-tuist 和 @tuist/deepagents-sandbox 套件。"
}
---
# LangChain Deep Agents {#deepagents}

[Deep Agents](https://docs.langchain.com/oss/python/deepagents/overview) 是 LangChain 的代理執行框架。它在您選擇的 [沙盒後端](https://docs.langchain.com/oss/python/deepagents/sandboxes) 中執行代理的指令和檔案工具。Python 的 `langchain-tuist` 套件和 JavaScript 的 `@tuist/deepagents-sandbox` 套件讓該後端成為 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>，支援 Linux 或搭載 Xcode 與 iOS 模擬器的 Mac，讓 Deep Agent 能夠建置和測試 Apple 平台程式碼。

## 安裝 {#install}

::: code-group

```bash [Python]
pip install langchain-tuist
```

```bash [JavaScript]
npm install @tuist/deepagents-sandbox deepagents
```

:::

Python 套件需要 Python 3.11 或更新版本，以及 `deepagents` 0.7.25 或更新版本。

## 驗證 {#authenticate}

建立具有 `account:sandboxes:write` 範圍的<.localized_link href="/guides/server/authentication#account-tokens">帳號權杖</.localized_link>，並使用您的帳號代號進行設定：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name deepagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

您也可以在程式碼中傳遞它們：Python 中的 `token` 和 `account_handle`，JavaScript 中的 `token` 和 `accountHandle`。

## 在沙盒中執行 Deep Agent {#agent}

建立一個沙盒，將其作為 `backend` 傳遞給代理，並在完成後將其刪除。此代理會在 Mac 上建置並執行 Swift 套件：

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

代理的 `execute`, `read_file`, `write_file`, `edit_file`, `ls`, 、`grep` 和 `glob` 工具都在沙盒中執行。指令最多可執行六小時並傳回完整輸出；`kill()` 會刪除沙盒及其檔案。

若要使用檔案預先載入沙盒或收集代理產生的結果，請使用 `upload_files()` 和 `download_files()` (（JavaScript 中為 `uploadFiles()` 和 `downloadFiles()`）。它們可以傳輸任意大小的原始位元組。

## 選擇 Linux 或 macOS {#platforms}

除非將 `platform` 設定為 `darwin`，否則沙盒預設在 Linux 上執行。指定 Xcode 或 macOS 版本也會選擇 macOS：

```python
sandbox = TuistSandbox.create(xcode_version="26.1.1", os_version="macos-27")
```

請參閱<.localized_link href="/guides/features/sandboxes#xcode">選擇 Xcode</.localized_link>和<.localized_link href="/guides/features/sandboxes#macos-version">選擇 macOS 版本</.localized_link>以了解可用的版本。`vcpus`, 、`memory_mb` 和 `workspace_gb` 用於選擇沙盒的大小，如同<.localized_link href="/guides/features/sandboxes#platforms">Linux 和 macOS</.localized_link>中所述.

在 macOS 上，`/` 是唯讀的系統磁碟區。Deep Agents 會將大型工具結果和對話歷史記錄存放在 `/large_tool_results/` 和 `/conversation_history/` 下，因此後端會將這些路徑存放在 `/tmp/deepagents` 下，代理的檔案工具會在那裡找到它們。

## 為每個 LangGraph 執行緒保留一個沙盒 {#langgraph}

沙盒預設存活時間為兩小時；設定 `lifetime_seconds` (（JavaScript 中為 `lifetimeSeconds`）最長可達一天，並使用 `extend()` 重新啟動。當存活時間結束時，它會暫停並被封存，其檔案會保留下來。`TuistSandbox.connect(sandbox_id)` 可重新連接沙盒，在暫停時恢復它，或在封存時還原它。

這讓 LangGraph 圖表能夠在多個回合中為每個執行緒保留一個沙盒。將執行緒的沙盒 ID 與執行緒一起儲存，並在圖表工廠中連接它：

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

`pause()` 會立即暫停沙盒並保留其檔案；下一個指令會恢復它。

## 使用 Deep Agents Code {#deep-agents-code}

Python 套件註冊了 `tuist` 沙盒提供者，用於 [Deep Agents Code](https://docs.langchain.com/oss/python/deepagents/cli)，LangChain 的程式碼代理 CLI：

```bash
pip install 'langchain-tuist[code]'
dcode --sandbox tuist
```

針對 Mac，請在 `~/.deepagents/config.toml` 中使用 `class_path` 宣告 provider，因為 Deep Agents Code 只會將 `params` 傳遞給在此處宣告的 provider：

```toml
[sandboxes.providers.tuist]
class_path = "langchain_tuist.provider:TuistProvider"

[sandboxes.providers.tuist.params]
platform = "darwin"
```

`--sandbox-id` 會連接至現有的沙箱。Deep Agents Code 0.1.88 在非互動式執行 (`dcode -n`) 結束時，不會刪除其建立的沙箱；沙箱會在閒置時暫停，並於生命週期結束時封存，因此請在 `params` 中設定 `lifetime_seconds` 以縮短此時間。
