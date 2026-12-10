---
{
  "title": "smolagents",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run the code a smolagents CodeAgent writes in Tuist Sandboxes, on Linux or on macOS with Xcode, with the tuist-smolagents package."
}
---
# smolagents {#smolagents}

> [!IMPORTANT]
> **Invite-only**
>
> Tuist Sandboxes, both Linux and macOS, are currently invite-only. [Reach out](mailto:contact@tuist.dev) or ping us in the [community Slack](https://slack.tuist.dev) to request access for your account.

[smolagents](https://huggingface.co/docs/smolagents) is Hugging Face's agent library. Its `CodeAgent` writes each action as Python code, and a [code executor](https://huggingface.co/docs/smolagents/tutorials/secure_code_execution) decides where that code runs. The `tuist-smolagents` package runs it in a Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>, on Linux or on a Mac with Xcode, so a `CodeAgent` can build and test Apple-platform code. The model still runs on your machine; only the agent's code and its output travel to and from the sandbox.

## Install {#install}

```bash
pip install tuist-smolagents
```

The package needs Python 3.10 or later and `smolagents` 1.25.0 or later.

## Authenticate {#authenticate}

Create an <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> with the `account:sandboxes:write` scope, and set it with your account's handle:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name smolagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

You can also pass them in code, as `token` and `account_handle`.

## Run a CodeAgent in a sandbox {#agent}

Pass a `TuistExecutor` to the agent as its `executor`. Using the agent as a context manager deletes the sandbox when the agent finishes. This agent checks the Swift toolchain on a Mac:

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

The sandbox keeps one Python process for the agent, so variables and imports carry over from one step to the next, as with smolagents' other executors. Each step's logs include the output of the processes it starts, such as `xcodebuild` or `swift test`, so the agent sees compiler errors. Without the context manager, call `agent.cleanup()` or `executor.cleanup()` to delete the sandbox.

`additional_imports` lists the packages to `pip install` in the sandbox. smolagents doesn't pass the agent's `additional_authorized_imports` to an executor you create yourself, so list them in both places. Standard-library modules such as `subprocess` are skipped.

## Choose Linux or macOS {#platforms}

Sandboxes run on Linux unless you set `platform` to `darwin`. `create_kwargs` takes any other field of a sandbox, such as its lifetime, size or Xcode:

```python
executor = TuistExecutor(
    platform="darwin",
    create_kwargs={"xcode_version": "26.1.1", "lifetime_seconds": 3600},
)
```

See <.localized_link href="/guides/features/sandboxes#xcode">Choose an Xcode</.localized_link> and <.localized_link href="/guides/features/sandboxes#platforms">Linux and macOS</.localized_link> for the versions and sizes available. A sandbox lives for two hours by default; `lifetime_seconds` sets up to a day.

When every host is busy, the executor keeps asking for a sandbox for up to five minutes; `capacity_wait_seconds` changes how long.

## Limits {#limits}

Like smolagents' other remote executors, `TuistExecutor` doesn't support managed agents. Values the agent returns travel as JSON; set `allow_pickle=True` to also accept values only pickle can carry, and only when you trust the code in the sandbox, since unpickling can run arbitrary code.
