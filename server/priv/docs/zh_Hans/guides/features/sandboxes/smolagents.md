---
{
  "title": "smolagents",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "使用 tuist-smolagents 包，在 Tuist Sandboxes（Linux 或安装了 Xcode 的 macOS）中运行 smolagents CodeAgent 编写的代码。"
}
---
# smolagents {#smolagents}

[smolagents](https://huggingface.co/docs/smolagents) 是 Hugging Face 的 agent 库。它的 `CodeAgent` 将每个操作编写为 Python 代码，并由 [代码执行器](https://huggingface.co/docs/smolagents/tutorials/secure_code_execution) 决定代码的运行位置。`tuist-smolagents` 包在 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>中运行该代码，支持 Linux 或安装了 Xcode 的 Mac，从而使 `CodeAgent` 能够构建和测试 Apple 平台代码。模型仍在你的机器上运行；只有 agent 的代码及其输出会在沙盒之间传输。

## 安装 {#install}

```bash
pip install tuist-smolagents
```

该包需要 Python 3.10 或更高版本以及 `smolagents` 1.25.0 或更高版本。

## 身份验证 {#authenticate}

创建一个具有 `account:sandboxes:write` 权限的<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>，并使用你的账户句柄进行设置：

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name smolagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

你也可以在代码中传递它们，作为 `token` 和 `account_handle`.

## 在沙盒中运行 CodeAgent {#agent}

将 `TuistExecutor` 作为 `executor` 传递给 agent。将 agent 用作上下文管理器会在 agent 完成时删除沙盒。此 agent 检查 Mac 上的 Swift 工具链：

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

沙盒为 agent 保留一个 Python 进程，因此变量和导入会像 smolagents 的其他执行器一样从一个步骤传递到下一个步骤。每个步骤的日志包含其启动的进程的输出，例如 `xcodebuild` 或 `swift test`，因此 agent 可以看到编译器错误。如果不使用上下文管理器，请调用 `agent.cleanup()` 或 `executor.cleanup()` 来删除沙盒。

`additional_imports` 列出了要在沙盒中通过 `pip install` 安装的包。smolagents 不会将 agent 的 `additional_authorized_imports` 传递给你自己创建的执行器，因此需要在两个地方都列出它们。`subprocess` 等标准库模块会被跳过。

## 选择 Linux 或 macOS {#platforms}

除非将 `platform` 设置为 `darwin`，否则沙盒将在 Linux 上运行. `create_kwargs` 接受沙盒的任何其他字段，例如其生命周期、大小或 Xcode：

```python
executor = TuistExecutor(
    platform="darwin",
    create_kwargs={"xcode_version": "26.1.1", "lifetime_seconds": 3600},
)
```

请参阅<.localized_link href="/guides/features/sandboxes#xcode">选择 Xcode</.localized_link>和<.localized_link href="/guides/features/sandboxes#platforms">Linux 和 macOS</.localized_link>了解可用的版本和大小。沙盒默认存活两小时；`lifetime_seconds` 最多可设置为一天。

当所有主机都繁忙时，执行器会持续请求沙盒，最长可达五分钟；`capacity_wait_seconds` 可更改等待时长。

## 限制 {#limits}

与 smolagents 的其他远程执行器一样，`TuistExecutor` 不支持托管 agent。agent 返回的值以 JSON 形式传输；设置 `allow_pickle=True` 可接受仅 pickle 能携带的值，但前提是你信任沙盒中的代码，因为 pickle 反序列化可以运行任意代码。
