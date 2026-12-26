---
{
  "title": "Mastra",
  "titleTemplate": ":title · Песочницы · Возможности · Руководства · Tuist",
  "description": "Выполняйте команды агентов Mastra и работайте с их файлами в песочницах Tuist на Linux или macOS с Xcode с помощью пакета @tuist/mastra-sandbox."
}
---
# Mastra {#mastra}

А [Mastra](https://mastra.ai) агент выполняет команды и редактирует файлы в [песочнице](https://mastra.ai/docs/workspace/sandbox). Пакет `@tuist/mastra-sandbox` превращает эту песочницу в <.localized_link href="/guides/features/sandboxes">песочницу</.localized_link> Tuist на Linux или Mac с Xcode, чтобы агент Mastra мог собирать и тестировать код для платформ Apple.

## Установка {#install}

```bash
npm install @tuist/mastra-sandbox @mastra/core
```

Для пакета требуется Node.js 22.13 или новее и `@mastra/core` 1.80 или новее.

## Аутентификация {#authenticate}

Создайте <.localized_link href="/guides/server/authentication#account-tokens">токен аккаунта</.localized_link> с областью действия `account:sandboxes:write` и укажите его вместе с именем вашего аккаунта:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name mastra
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

Добавьте области действия кэша, такие как `ci`, к токену, если команды в песочнице должны использовать <.localized_link href="/guides/features/cache">кэш</.localized_link> вашего аккаунта.

## Передайте агенту песочницу {#agent}

Создайте `TuistSandbox`, используйте её как песочницу и файловую систему рабочего пространства и передайте рабочее пространство вашему агенту:

```ts
import { Agent } from "@mastra/core/agent"
import { Workspace } from "@mastra/core/workspace"
import { TuistSandbox } from "@tuist/mastra-sandbox"

const sandbox = new TuistSandbox({ platform: "darwin" })
const workspace = new Workspace({ sandbox, filesystem: sandbox.filesystem })

const agent = new Agent({
  id: "ios-agent",
  name: "iOS agent",
  instructions: "Build and test the app in the workspace.",
  model: "openai/gpt-5.1",
  workspace,
})

try {
  const result = await agent.generate("Write a Swift program that prints a greeting, then compile and run it.")
  console.log(result.text)
} finally {
  await workspace.destroy()
}
```

Агент получает инструменты рабочего пространства Mastra, все они работают в песочнице: команды, фоновые процессы, в которые можно писать и которые можно останавливать, а также файловые операции.

## Выбор Linux или macOS {#platforms}

Песочницы запускаются на Linux, если вы не установите `platform: "darwin"`. Указание версии Xcode или macOS также выбирает macOS:

```ts
const sandbox = new TuistSandbox({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

См. <.localized_link href="/guides/features/sandboxes#xcode">Выбор Xcode</.localized_link> и <.localized_link href="/guides/features/sandboxes#macos-version">Выбор версии macOS</.localized_link> для списка доступных версий. На Mac `repository` загружается из <.localized_link href="/guides/features/sandboxes#ready-macs">предварительной сборки</.localized_link> этого репозитория; также добавьте токену область действия `ci`, чтобы предварительная сборка могла использовать ваш кэш.

## Доступ к серверу в песочнице {#ports}

В macOS `sandbox.forwardPort(port)` возвращает локальный URL, который ваш код может вызвать для доступа к серверу, запущенному агентом, а `sandbox.networking.getPortUrl(port)` возвращает URL, который участники вашего аккаунта могут открыть в браузере.

## Сохранение песочницы между запусками {#resume}

По умолчанию песочница работает два часа; установите `lifetimeSeconds` для работы до суток. `stop()` приостанавливает её и сохраняет файлы. Чтобы возобновить работу позже, сохраните `sandbox.sandboxId` и передайте его обратно:

```ts
const sandbox = new TuistSandbox({ sandboxId })
```

`destroy()` удаляет песочницу и её файлы. Когда все хосты заняты, `capacityWaitMs` задает время ожидания запроса хоста перед тем, как сдаться.
