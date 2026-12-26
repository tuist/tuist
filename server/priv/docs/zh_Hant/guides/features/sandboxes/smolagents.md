---
{
  "title": "smolagents",
  "titleTemplate": ":title · 沙箱 · 功能 · 指南 · Tuist",
  "description": "使用 tuist-smolagents 套件，在 Tuist 沙箱（Linux 或搭載 Xcode 的 macOS）中執行 smolagents CodeAgent 編寫的程式碼。"
}
---
# smolagents {#smolagents}

[smolagents](https://huggingface.co/docs/smolagents) 是 Hugging Face 的代理函式庫。其 `CodeAgent` 會將每個動作寫成 Python 程式碼，而 [程式碼執行器](https://huggingface.co/docs/smolagents/tutorials/secure_code_execution) 會決定該程式碼的執行位置。`tuist-smolagents` 套件會在 Tuist <.localized_link href="/guides/features/sandboxes">沙箱</.localized_link>（Linux 或搭載 Xcode 的 Mac）中執行它，讓 `CodeAgent` 能夠建置和測試 Apple 平台程式碼。模型仍在你本機執行；只有代理的程式碼及其輸出會在沙箱與本機之間傳輸。

## 安裝 {#install}

```bash
pip install tuist-smolagents
```

此套件需要 Python 3.10 或更新版本，以及 `smolagents` 1.25.0 或更新版本。

## 驗證 {#authenticate}

建立具有 `account:sandboxes:write` 範圍的<.localized_link href="/guides/server/authentication#account-tokens">帳號權杖</.localized_link>，並使用你的帳號代號進行設定：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name smolagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

你也可以在程式碼中將它們作為 `token` 和 `account_handle` 傳入.

## 在沙箱中執行 CodeAgent {#agent}

將 `TuistExecutor` 作為 `executor` 傳入代理。將代理作為內容管理器使用，會在代理完成時刪除沙箱。此代理會檢查 Mac 上的 Swift 工具鏈：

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

沙箱會為代理保留一個 Python 處理程序，因此變數和匯入會像 smolagents 的其他執行器一樣，從一個步驟延續到下一個步驟。每個步驟的日誌包含其啟動的處理程序輸出，例如 `xcodebuild` 或 `swift test`，讓代理能看到編譯器錯誤。如果未使用內容管理器，請呼叫 `agent.cleanup()` 或 `executor.cleanup()` 來刪除沙箱。

`additional_imports` 列出要在沙箱中透過 `pip install` 安裝的套件。smolagents 不會將代理的 `additional_authorized_imports` 傳遞給你自己建立的執行器，因此需要在這兩個地方都列出它們。標準函式庫模組（如 `subprocess`）會被略過。

## 選擇 Linux 或 macOS {#platforms}

除非將 `platform` 設定為 `darwin`，否則沙箱會在 Linux 上執行. `create_kwargs` 接受沙箱的任何其他欄位，例如生命週期、大小或 Xcode：

```python
executor = TuistExecutor(
    platform="darwin",
    create_kwargs={"xcode_version": "26.1.1", "lifetime_seconds": 3600},
)
```

請參閱<.localized_link href="/guides/features/sandboxes#xcode">選擇 Xcode</.localized_link>和<.localized_link href="/guides/features/sandboxes#platforms">Linux 與 macOS</.localized_link>以了解可用的版本和大小。沙箱預設存留時間為兩小時；`lifetime_seconds` 最多可設定為一天。

當所有主機都忙碌時，執行器會持續要求沙箱最多五分鐘；`capacity_wait_seconds` 可變更等待時間。

## 限制 {#limits}

與 smolagents 的其他遠端執行器一樣，`TuistExecutor` 不支援受管理的代理。代理傳回的值會以 JSON 格式傳輸；設定 `allow_pickle=True` 可接受僅能由 pickle 攜帶的值，但請僅在你信任沙箱中程式碼的情況下使用，因為 unpickling 可能會執行任意程式碼。
