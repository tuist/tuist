---
{
  "title": "LangChain Deep Agents",
  "titleTemplate": ":title · Песочницы · Возможности · Руководства · Tuist",
  "description": "Запускайте LangChain Deep Agents и графы LangGraph в песочницах Tuist на Linux или macOS с Xcode, используя пакеты langchain-tuist и @tuist/deepagents-sandbox."
}
---
# LangChain Deep Agents {#deepagents}

[Deep Agents](https://docs.langchain.com/oss/python/deepagents/overview) это среда выполнения агентов LangChain. Она выполняет команды и файловые инструменты агента в [бэкенде песочницы](https://docs.langchain.com/oss/python/deepagents/sandboxes) на ваш выбор. Пакеты `langchain-tuist` для Python и `@tuist/deepagents-sandbox` для JavaScript делают этим бэкендом <.localized_link href="/guides/features/sandboxes">песочницу</.localized_link> Tuist на Linux или Mac с Xcode и симулятором iOS, чтобы Deep Agent мог собирать и тестировать код для платформ Apple.

## Установка {#install}

::: code-group

```bash [Python]
pip install langchain-tuist
```

```bash [JavaScript]
npm install @tuist/deepagents-sandbox deepagents
```

:::

Для пакета Python требуется Python 3.11 или новее и `deepagents` 0.7.25 или новее.

## Аутентификация {#authenticate}

Создайте <.localized_link href="/guides/server/authentication#account-tokens">токен учетной записи</.localized_link> с областью действия `account:sandboxes:write` и задайте его вместе с именем вашей учетной записи:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name deepagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

Их также можно передать в коде: `token` и `account_handle` в Python, `token` и `accountHandle` в JavaScript.

## Запуск Deep Agent в песочнице {#agent}

Создайте песочницу, передайте её агенту в качестве `backend` и удалите по завершении работы. Этот агент собирает и запускает пакет Swift на Mac:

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

Инструменты `execute` агента, `read_file`, `write_file`, `edit_file`, `ls`, `grep` и `glob` выполняются в песочнице. Команды могут работать до шести часов и возвращают полный вывод; `kill()` удаляет песочницу и её файлы.

Чтобы загрузить файлы в песочницу или собрать результаты работы агента, используйте `upload_files()` и `download_files()` ((`uploadFiles()` и `downloadFiles()` в JavaScript). Они передают необработанные байты любого размера.

## Выбор Linux или macOS {#platforms}

Песочницы запускаются на Linux, если вы не установите `platform` в значение `darwin`. Указание версии Xcode или macOS также выбирает macOS:

```python
sandbox = TuistSandbox.create(xcode_version="26.1.1", os_version="macos-27")
```

См. <.localized_link href="/guides/features/sandboxes#xcode">Выбор Xcode</.localized_link> и <.localized_link href="/guides/features/sandboxes#macos-version">Выбор версии macOS</.localized_link> для просмотра доступных версий. Параметры `vcpus`, `memory_mb` и `workspace_gb` задают размер песочницы, как описано в разделе <.localized_link href="/guides/features/sandboxes#platforms">Linux и macOS</.localized_link>.

В macOS `/` - это системный том, доступный только для чтения. Deep Agents хранит большие результаты работы инструментов и историю разговоров в `/large_tool_results/` и `/conversation_history/`, поэтому бэкенд сохраняет эти пути в `/tmp/deepagents`, и файловые инструменты агента находят их там.

## Хранение песочницы для каждого потока LangGraph {#langgraph}

По умолчанию песочница живет два часа; задайте `lifetime_seconds` ((`lifetimeSeconds`) до одного дня, а `extend()` запускает её снова. По истечении срока жизни она приостанавливается и архивируется, а её файлы сохраняются. `TuistSandbox.connect(sandbox_id)` повторно подключает песочницу, возобновляя её, если она приостановлена, или восстанавливая, если архивирована.

Это позволяет графу LangGraph сохранять одну песочницу для каждого потока между ходами. Сохраните ID песочницы потока вместе с потоком и подключайтесь к ней в фабрике графа:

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

`pause()` немедленно приостанавливает песочницу и сохраняет её файлы; следующая команда возобновляет её работу.

## Использование Deep Agents Code {#deep-agents-code}

Пакет Python регистрирует провайдер песочницы `tuist` для [Deep Agents Code](https://docs.langchain.com/oss/python/deepagents/cli), CLI-агента для написания кода от LangChain:

```bash
pip install 'langchain-tuist[code]'
dcode --sandbox tuist
```

Для macOS объявите провайдер в `~/.deepagents/config.toml`, указав его `class_path`, поскольку Deep Agents Code передает `params` только провайдерам, объявленным там:

```toml
[sandboxes.providers.tuist]
class_path = "langchain_tuist.provider:TuistProvider"

[sandboxes.providers.tuist.params]
platform = "darwin"
```

`--sandbox-id` подключается к уже существующей песочнице. Deep Agents Code 0.1.88 не удаляет созданную песочницу после завершения неинтерактивного запуска (`dcode -n`); она переходит в режим ожидания при простое и архивируется по истечении срока жизни, поэтому задайте `lifetime_seconds` в `params`, чтобы сократить это время.
