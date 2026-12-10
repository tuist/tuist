---
{
  "title": "LangChain Deep Agents",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run LangChain Deep Agents and LangGraph graphs in Tuist Sandboxes, on Linux or on macOS with Xcode, with the langchain-tuist and @tuist/deepagents-sandbox packages."
}
---
# LangChain Deep Agents {#deepagents}

> [!IMPORTANT]
> **Invite-only**
>
> Tuist Sandboxes, both Linux and macOS, are currently invite-only. [Reach out](mailto:contact@tuist.dev) or ping us in the [community Slack](https://slack.tuist.dev) to request access for your account.

[Deep Agents](https://docs.langchain.com/oss/python/deepagents/overview) is LangChain's agent harness. It runs an agent's commands and file tools in a [sandbox backend](https://docs.langchain.com/oss/python/deepagents/sandboxes) of your choice. The `langchain-tuist` package for Python and `@tuist/deepagents-sandbox` for JavaScript make that backend a Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>, on Linux or on a Mac with Xcode and the iOS Simulator, so a Deep Agent can build and test Apple-platform code.

## Install {#install}

::: code-group

```bash [Python]
pip install langchain-tuist
```

```bash [JavaScript]
npm install @tuist/deepagents-sandbox deepagents
```

:::

The Python package needs Python 3.11 or later and `deepagents` 0.7.25 or later.

## Authenticate {#authenticate}

Create an <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> with the `account:sandboxes:write` scope, and set it with your account's handle:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name deepagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

You can also pass them in code: `token` and `account_handle` in Python, `token` and `accountHandle` in JavaScript.

## Run a Deep Agent in a sandbox {#agent}

Create a sandbox, pass it to the agent as its `backend`, and delete it when you're done. This agent builds and runs a Swift package on a Mac:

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

The agent's `execute`, `read_file`, `write_file`, `edit_file`, `ls`, `grep` and `glob` tools all run in the sandbox. Commands can run for up to six hours and return their full output; `kill()` deletes the sandbox and its files.

To seed a sandbox with files or collect what the agent produced, use `upload_files()` and `download_files()` (`uploadFiles()` and `downloadFiles()` in JavaScript). They move raw bytes of any size.

## Choose Linux or macOS {#platforms}

Sandboxes run on Linux unless you set `platform` to `darwin`. Naming an Xcode or a macOS version picks macOS too:

```python
sandbox = TuistSandbox.create(xcode_version="26.1.1", os_version="macos-27")
```

See <.localized_link href="/guides/features/sandboxes#xcode">Choose an Xcode</.localized_link> and <.localized_link href="/guides/features/sandboxes#macos-version">Choose a macOS version</.localized_link> for the versions available. `vcpus`, `memory_mb` and `workspace_gb` pick the sandbox's size, as in <.localized_link href="/guides/features/sandboxes#platforms">Linux and macOS</.localized_link>.

On macOS, `/` is a read-only system volume. Deep Agents keeps large tool results and conversation history under `/large_tool_results/` and `/conversation_history/`, so the backend stores those paths under `/tmp/deepagents` and the agent's file tools find them there.

## Keep a sandbox per LangGraph thread {#langgraph}

A sandbox lives for two hours by default; set `lifetime_seconds` (`lifetimeSeconds`) for up to a day, and `extend()` starts it again. When its lifetime ends it pauses and is archived, and its files survive. `TuistSandbox.connect(sandbox_id)` reattaches a sandbox, resuming it when paused or restoring it when archived.

That lets a LangGraph graph keep one sandbox per thread across turns. Store the thread's sandbox ID with the thread, and connect to it in the graph factory:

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

`pause()` pauses a sandbox right away and keeps its files; the next command resumes it.

## Use Deep Agents Code {#deep-agents-code}

The Python package registers a `tuist` sandbox provider for [Deep Agents Code](https://docs.langchain.com/oss/python/deepagents/cli), LangChain's coding agent CLI:

```bash
pip install 'langchain-tuist[code]'
dcode --sandbox tuist
```

For a Mac, declare the provider in `~/.deepagents/config.toml` with its `class_path`, since Deep Agents Code passes `params` only to providers declared there:

```toml
[sandboxes.providers.tuist]
class_path = "langchain_tuist.provider:TuistProvider"

[sandboxes.providers.tuist.params]
platform = "darwin"
```

`--sandbox-id` attaches to a sandbox you already have. Deep Agents Code 0.1.88 doesn't delete the sandbox it created when a non-interactive run (`dcode -n`) ends; it pauses once idle and is archived when its lifetime ends, so set `lifetime_seconds` in `params` to shorten that.
