---
{
  "title": "OpenAI Agents SDK",
  "titleTemplate": ":title · Песочницы · Возможности · Руководства · Tuist",
  "description": "Запускайте агентов OpenAI Agents SDK в песочницах Tuist на Linux или macOS с Xcode с помощью пакета @tuist/openai-agents-sandbox."
}
---
# OpenAI Agents SDK {#openai-agents}

`SandboxAgent` из [OpenAI Agents SDK](https://developers.openai.com/api/docs/guides/agents/sandboxes) выполняет команды оболочки и редактирует файлы в песочнице, которую создает клиент песочницы. Пакет `@tuist/openai-agents-sandbox` предоставляет клиент, песочницами которого являются <.localized_link href="/guides/features/sandboxes">песочницы</.localized_link> Tuist на Linux или Mac с Xcode, что позволяет агенту песочницы собирать и тестировать код для платформ Apple.

## Установка {#install}

```bash
npm install @tuist/openai-agents-sandbox @openai/agents
```

Для пакета требуется Node.js 22.13 или новее и `@openai/agents` 0.23 или новее.

## Аутентификация {#authenticate}

Создайте <.localized_link href="/guides/server/authentication#account-tokens">токен аккаунта</.localized_link> с областью действия `account:sandboxes:write` и укажите его вместе с именем вашего аккаунта:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name openai-agents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

Их также можно передать в коде через параметры `token` и `accountHandle`. Добавьте к токену области действия кэша, например `ci`, если команды в песочнице должны использовать <.localized_link href="/guides/features/cache">кэш</.localized_link> вашего аккаунта.

## Предоставьте агенту песочницу {#agent}

Передайте `TuistSandboxClient` в качестве клиента песочницы для запуска. Раннер создает песочницу на основе манифеста агента и удаляет ее по завершении запуска:

```ts
import { run } from "@openai/agents"
import { Manifest, SandboxAgent } from "@openai/agents/sandbox"
import { TuistSandboxClient } from "@tuist/openai-agents-sandbox"

const agent = new SandboxAgent({
  name: "iOS engineer",
  model: "gpt-5.5",
  instructions: "Work in the sandbox workspace with your tools.",
  defaultManifest: new Manifest({
    entries: {
      "TASK.md": {
        type: "file",
        content: "Write hello.swift, which prints a greeting, and run it with `swift hello.swift`.\n",
      },
    },
  }),
})

const result = await run(agent, "Do the task in TASK.md and reply with what the program printed.", {
  sandbox: { client: new TuistSandboxClient({ platform: "darwin" }) },
})
console.log(result.finalOutput)
```

Агент получает инструменты песочницы SDK, все из которых выполняются в песочнице: команды оболочки, включая длительные и интерактивные, в которые можно писать, редактирование файлов и просмотр изображений. Файлы и директории манифеста, включая скопированные с вашего компьютера с помощью `local_file` и `local_dir`, записываются в песочницу до начала запуска.

## Выбор Linux или macOS {#platforms}

Песочницы запускаются на Linux, если не установлено `platform: "darwin"`. Указание версии Xcode или macOS также выбирает macOS:

```ts
const client = new TuistSandboxClient({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

См. <.localized_link href="/guides/features/sandboxes#xcode">Выбор Xcode</.localized_link> и <.localized_link href="/guides/features/sandboxes#macos-version">Выбор версии macOS</.localized_link> для ознакомления с доступными версиями. На Mac `repository` загружается из <.localized_link href="/guides/features/sandboxes#ready-macs">предварительной сборки</.localized_link> этого репозитория; также добавьте к токену область действия `ci`, чтобы предварительная сборка могла использовать ваш кэш. Рабочая директория агента на Mac — `/Users/runner/work`.

## Доступ к серверу в песочнице {#ports}

В macOS укажите порты, которые нужны вашему коду, в `exposedPorts`. `session.resolveExposedPort(port)` затем возвращает локальный адрес для подключения к серверу, который агент запустил на этом порту:

```ts
const client = new TuistSandboxClient({ platform: "darwin", exposedPorts: [8080] })
const session = await client.create({ manifest: new Manifest() })

// After the agent starts a server on port 8080:
const { host, port } = await session.resolveExposedPort(8080)
const response = await fetch(`http://${host}:${port}/`)
```

## Сохранение песочницы между запусками {#resume}

По умолчанию песочница существует два часа; задайте `lifetimeSeconds` для увеличения времени до суток. При `pauseOnExit: true` закрытие сессии приостанавливает работу песочницы и сохраняет ее файлы. Сохраните состояние сессии, чтобы возобновить работу позже в том же или другом процессе:

```ts
const client = new TuistSandboxClient({ platform: "darwin", pauseOnExit: true })
const session = await client.create({ manifest: new Manifest() })
await run(agent, "Write your notes to notes.md.", { sandbox: { session } })

const saved = await client.serializeSessionState(session.state)
await session.close()

// Later:
const resumed = await client.resume(await client.deserializeSessionState(saved))
await run(agent, "Continue from notes.md.", { sandbox: { session: resumed } })
```

Сохраненное состояние не содержит учетных данных; клиент, возобновляющий работу, использует свой собственный токен. Если песочница больше не существует, `resume` создает новую на основе сохраненного манифеста. `commandTimeoutMs` задает максимальное время выполнения команды агента до ее принудительной остановки.
