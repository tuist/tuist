---
{
  "title": "smolagents",
  "titleTemplate": ":title · Sandboxes · 功能 · 指南 · Tuist",
  "description": "用 tuist-smolagents 套件，喺 Tuist Sandboxes（Linux 或裝有 Xcode 嘅 macOS）入面運行 smolagents CodeAgent 寫出嘅程式碼。"
}
---
# smolagents {#smolagents}

[smolagents](https://huggingface.co/docs/smolagents) 係 Hugging Face 嘅 agent 程式庫。佢嘅 `CodeAgent` 會將每個動作寫成 Python 程式碼，而 [程式碼執行器](https://huggingface.co/docs/smolagents/tutorials/secure_code_execution) 決定程式碼喺邊度運行。`tuist-smolagents` 套件會喺 Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> 入面執行佢，無論係 Linux 定裝咗 Xcode 嘅 Mac 都得，等 `CodeAgent` 可以編譯同測試 Apple 平台嘅程式碼。模型依然喺你部機度運行；只有 agent 嘅程式碼同輸出會喺 sandbox 之間傳輸。

## 安裝 {#install}

```bash
pip install tuist-smolagents
```

呢個套件需要 Python 3.10 或以上版本，以及 `smolagents` 1.25.0 或以上版本。

## 驗證 {#authenticate}

建立一個帶有 `account:sandboxes:write` 權限範圍嘅 <.localized_link href="/guides/server/authentication#account-tokens">帳戶 token</.localized_link>，並用你帳戶嘅 handle 設定佢：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name smolagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

你亦可以喺程式碼入面將佢哋作為 `token` 同 `account_handle` 傳入.

## 喺 sandbox 入面運行 CodeAgent {#agent}

將 `TuistExecutor` 作為 `executor` 傳俾 agent。將 agent 作為 context manager 使用，會喺 agent 完成時刪除 sandbox。呢個 agent 會檢查 Mac 上嘅 Swift toolchain：

```python
from smolagents import CodeAgent, InferenceClientModel
from tuist_smolagents import TuistExecutor

executor = TuistExecutor(platform="darwin", additional_imports=["subprocess"])
with CodeAgent(
    model=InferenceClientModel(),
    tools=[],
    executor=executor,
    additional_authorized_imports=["subprocess"],
) as agent:
    agent.run("Which Swift version is installed? Run `xcrun swift --version`.")
```

Sandbox 會為 agent 保留一個 Python 進程，所以變數同 import 會由一步帶到下一步，同 smolagents 其他執行器一樣。每一步嘅 log 都會包含佢啟動嘅進程輸出，例如 `xcodebuild` 或 `swift test`，等 agent 可以睇到編譯器錯誤。如果冇用 context manager，請呼叫 `agent.cleanup()` 或 `executor.cleanup()` 嚟刪除 sandbox。

`additional_imports` 列出要喺 sandbox 入面 `pip install` 嘅套件。smolagents 唔會將 agent 嘅 `additional_authorized_imports` 傳俾你自己建立嘅執行器，所以要喺兩個地方都列明。標準程式庫模組例如 `subprocess` 會被跳過。

## 選擇 Linux 或 macOS {#platforms}

除非你將 `platform` 設定為 `darwin`，否則 Sandboxes 會喺 Linux 上運行. `create_kwargs` 接收 sandbox 嘅任何其他欄位，例如生命週期、大小或 Xcode：

```python
executor = TuistExecutor(
    platform="darwin",
    create_kwargs={"xcode_version": "26.1.1", "lifetime_seconds": 3600},
)
```

請參閱 <.localized_link href="/guides/features/sandboxes#xcode">選擇 Xcode</.localized_link> 同 <.localized_link href="/guides/features/sandboxes#platforms">Linux 同 macOS</.localized_link> 了解可用嘅版本同大小。Sandbox 預設壽命為兩小時；`lifetime_seconds` 最多可設定為一日。

當所有 host 都繁忙時，執行器會持續要求 sandbox，最長五分鐘；`capacity_wait_seconds` 可以更改呢個時間。

## 限制 {#limits}

同 smolagents 其他遙距執行器一樣，`TuistExecutor` 唔支援 managed agents。Agent 返回嘅值會以 JSON 傳輸；設定 `allow_pickle=True` 可以同時接受只有 pickle 先可以攜帶嘅值，但前提係你要信任 sandbox 入面嘅程式碼，因為 unpickling 可以運行任意程式碼。
