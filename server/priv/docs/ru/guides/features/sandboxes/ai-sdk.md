---
{
  "title": "Vercel AI SDK",
  "titleTemplate": ":title · Песочницы · Возможности · Руководства · Tuist",
  "description": "Запускайте агентов и инструменты Vercel AI SDK в песочницах Tuist, на Linux или macOS с Xcode, с помощью пакета @tuist/ai-sdk-sandbox."
}
---
# Vercel AI SDK {#ai-sdk}

Этот [AI SDK](https://ai-sdk.dev) позволяет инструментам и агентам выполнять свои команды и редактировать свои файлы в [песочнице](https://ai-sdk.dev/docs/reference/ai-sdk-core/sandbox) на ваш выбор. Пакет `@tuist/ai-sdk-sandbox` превращает эту песочницу в <.localized_link href="/guides/features/sandboxes">песочницу</.localized_link> Tuist на Linux или Mac с Xcode, чтобы агент, которого вы создаете с помощью AI SDK, мог собирать и тестировать код для платформ Apple.

## Установка {#install}

```bash
npm install @tuist/ai-sdk-sandbox ai
```

Пакету требуется Node.js 22.15 или новее.

## Аутентификация {#authenticate}

Создайте <.localized_link href="/guides/server/authentication#account-tokens">токен учетной записи</.localized_link> с областью действия `account:sandboxes:write` и укажите его вместе с именем вашей учетной записи:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name ai-sdk
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

Их также можно передать в коде через параметры `token` и `accountHandle`. Добавьте области действия кэша, такие как `ci`, к токену, если команды в песочнице должны использовать <.localized_link href="/guides/features/cache">кэш</.localized_link> вашей учетной записи..

## Передайте песочницу инструменту {#tools}

Создайте сессию, передайте ее в `generateText` или `streamText` как `experimental_sandbox` и уничтожьте, когда закончите. В этом примере модель использует bash-инструмент AI SDK на Mac:

```bash
npm install @ai-sdk/tool-bash
```

```ts
import { createBashTool } from "@ai-sdk/tool-bash"
import { createTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"
import { generateText, isStepCount } from "ai"

const session = await createTuistNetworkSandboxSession({ platform: "darwin" })

try {
  const result = await generateText({
    model: "anthropic/claude-sonnet-5.5",
    tools: { bash: createBashTool() },
    experimental_sandbox: session.restricted(),
    stopWhen: isStepCount(8),
    prompt: "Write a Swift program that prints a greeting, then compile and run it.",
  })
  console.log(result.text)
} finally {
  await session.destroy()
}
```

`session.restricted()` дает инструментам доступ только к командам и файлам песочницы. Храните саму сессию в своем коде, чтобы приостанавливать, возобновлять или удалять песочницу.

## Запустите обвязку агента {#harness}

`HarnessAgent` запускает известных агентов для написания кода через AI SDK. Передайте ему сессию Tuist в качестве песочницы:

```ts
import { HarnessAgent } from "@ai-sdk/harness/agent"
import { createPi } from "@ai-sdk/harness-pi"
import { createTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"

const agent = new HarnessAgent({ harness: createPi({ auth: "openai" }) })
const sandboxSession = await createTuistNetworkSandboxSession({ platform: "linux" })
const session = await agent.createSession({ sandboxSession })

try {
  const result = await agent.generate({
    session,
    prompt: "Create fizzbuzz.py, run it, and reply with its output.",
  })
  console.log(result.text)
} finally {
  await session.destroy()
  await sandboxSession.destroy()
}
```

## Выберите Linux или macOS {#platforms}

Сессии запускаются на Linux, если вы не установите `platform: "darwin"`. Указание версии Xcode или macOS также выбирает macOS:

```ts
const session = await createTuistNetworkSandboxSession({
  xcodeVersion: "26.1.1",
  osVersion: "macos-27",
})
```

См. <.localized_link href="/guides/features/sandboxes#xcode">Выбор Xcode</.localized_link> и <.localized_link href="/guides/features/sandboxes#macos-version">Выбор версии macOS</.localized_link> для ознакомления с доступными версиями. `vcpus`, `memoryMb` и `workspaceGb` определяют размер песочницы, как в <.localized_link href="/guides/features/sandboxes#platforms">Linux и macOS</.localized_link>.

## Сохраняйте песочницу между запусками {#resume}

По умолчанию песочница живет два часа; установите `lifetimeSeconds` для сохранения до суток. `session.stop()` приостанавливает ее и сохраняет файлы. Чтобы возобновить работу позже, например, в другом запросе, сохраните `session.id` и возобновите сессию:

```ts
import { resumeTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"

const session = await resumeTuistNetworkSandboxSession({ sandboxId })
```

`session.destroy()` удаляет песочницу и ее файлы.
