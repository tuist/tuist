---
{
  "title": "LangChain Deep Agents",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "langchain-tuist 및 @tuist/deepagents-sandbox 패키지를 사용해 Linux 또는 Xcode가 설치된 macOS의 Tuist Sandboxes에서 LangChain Deep Agents와 LangGraph 그래프를 실행하세요."
}
---
# LangChain Deep Agents {#deepagents}

[Deep Agents](https://docs.langchain.com/oss/python/deepagents/overview) 는 LangChain의 에이전트 하니스입니다. 에이전트의 명령과 파일 도구를 [샌드박스 백엔드](https://docs.langchain.com/oss/python/deepagents/sandboxes) 에서 실행합니다. Python용 `langchain-tuist` 패키지 및 JavaScript용 `@tuist/deepagents-sandbox` 패키지는 해당 백엔드를 Linux 또는 Xcode 및 iOS Simulator가 설치된 Mac의 Tuist <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>로 만들어, Deep Agent가 Apple 플랫폼 코드를 빌드하고 테스트할 수 있게 합니다.

## 설치 {#install}

::: code-group

```bash [Python]
pip install langchain-tuist
```

```bash [JavaScript]
npm install @tuist/deepagents-sandbox deepagents
```

:::

Python 패키지에는 Python 3.11 이상 및 `deepagents` 0.7.25 이상이 필요합니다.

## 인증 {#authenticate}

`account:sandboxes:write` 스코프가 포함된 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 생성하고, 계정 핸들과 함께 설정하세요.

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name deepagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

코드에서 직접 전달할 수도 있습니다. Python에서는 `token` 및 `account_handle`, JavaScript에서는 `token` 및 `accountHandle`을 사용합니다.

## 샌드박스에서 Deep Agent 실행 {#agent}

샌드박스를 생성하고 에이전트에 `backend`로 전달한 다음, 작업이 완료되면 삭제하세요. 다음 에이전트는 Mac에서 Swift 패키지를 빌드하고 실행합니다.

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

에이전트의 `execute`,, `read_file`, `write_file`, `edit_file`, `ls`, `grep` 및 `glob` 도구는 모두 샌드박스에서 실행됩니다. 명령은 최대 6시간 동안 실행되어 전체 출력을 반환할 수 있으며, `kill()`은 샌드박스와 해당 파일을 삭제합니다.

샌드박스에 파일을 미리 채우거나 에이전트가 생성한 결과를 수집하려면 `upload_files()` 및 `download_files()` ((JavaScript에서는 `uploadFiles()` 및 `downloadFiles()`)를 사용하세요. 이 함수들은 모든 크기의 원시 바이트를 전송합니다.

## Linux 또는 macOS 선택 {#platforms}

`platform`을 `darwin`으로 설정하지 않는 한 샌드박스는 Linux에서 실행됩니다. Xcode 또는 macOS 버전을 지정하면 macOS가 선택됩니다.

```python
sandbox = TuistSandbox.create(xcode_version="26.1.1", os_version="macos-27")
```

사용 가능한 버전은 <.localized_link href="/guides/features/sandboxes#xcode">Xcode 선택</.localized_link> 및 <.localized_link href="/guides/features/sandboxes#macos-version">macOS 버전 선택</.localized_link>을 참조하세요. `vcpus`,, `memory_mb` 및 `workspace_gb`는 <.localized_link href="/guides/features/sandboxes#platforms">Linux 및 macOS</.localized_link>에서와 같이 샌드박스의 크기를 결정합니다..

macOS에서 `/`는 읽기 전용 시스템 볼륨입니다. Deep Agents는 큰 도구 결과와 대화 기록을 `/large_tool_results/` 및 `/conversation_history/` 아래에 저장하므로, 백엔드는 해당 경로를 `/tmp/deepagents` 아래에 저장하고 에이전트의 파일 도구는 거기에서 해당 파일을 찾습니다.

## LangGraph 스레드별 샌드박스 유지 {#langgraph}

샌드박스는 기본적으로 2시간 동안 유지됩니다. `lifetime_seconds` ((`lifetimeSeconds`)를 최대 1일까지 설정할 수 있으며, `extend()`로 다시 시작할 수 있습니다. 수명이 종료되면 일시 중지되어 아카이브되며 파일은 유지됩니다. `TuistSandbox.connect(sandbox_id)`는 샌드박스를 다시 연결하여, 일시 중지된 경우 재개하고 아카이브된 경우 복원합니다.

이를 통해 LangGraph 그래프는 턴 간에 스레드당 하나의 샌드박스를 유지할 수 있습니다. 스레드의 샌드박스 ID를 스레드와 함께 저장하고, 그래프 팩토리에서 해당 ID에 연결하세요.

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

`pause()`는 샌드박스를 즉시 일시 중지하고 파일을 유지합니다. 다음 명령이 이를 재개합니다.

## Deep Agents Code 사용 {#deep-agents-code}

Python 패키지는 다음을 위한 `tuist` 샌드박스 프로바이더를 등록합니다. [Deep Agents Code](https://docs.langchain.com/oss/python/deepagents/cli), LangChain의 코딩 에이전트 CLI:

```bash
pip install 'langchain-tuist[code]'
dcode --sandbox tuist
```

Mac 환경에서는 `~/.deepagents/config.toml` 파일에 `class_path`를 지정해 provider를 선언하세요. Deep Agents Code는 해당 파일에 선언된 provider에만 `params`를 전달합니다:

```toml
[sandboxes.providers.tuist]
class_path = "langchain_tuist.provider:TuistProvider"

[sandboxes.providers.tuist.params]
platform = "darwin"
```

`--sandbox-id` 플래그를 사용하면 기존 sandbox에 연결할 수 있습니다. Deep Agents Code 0.1.88은 비인터랙티브 실행(`dcode -n`)이 종료될 때 생성한 sandbox를 삭제하지 않습니다. 대신 유휴 상태가 되면 일시 중지되고, 수명이 다하면 아카이브됩니다. 따라서 `params`에 `lifetime_seconds`를 설정해 해당 기간을 단축하세요.
