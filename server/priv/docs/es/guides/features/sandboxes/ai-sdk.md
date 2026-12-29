---
{
  "title": "Vercel AI SDK",
  "titleTemplate": ":title · Sandboxes · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta agentes y herramientas de Vercel AI SDK en Tuist Sandboxes, en Linux o en macOS con Xcode, con el paquete @tuist/ai-sdk-sandbox."
}
---
# Vercel AI SDK {#ai-sdk}

El [AI SDK](https://ai-sdk.dev) permite que las herramientas y los agentes ejecuten sus comandos y editen sus archivos en un [sandbox](https://ai-sdk.dev/docs/reference/ai-sdk-core/sandbox) de tu elección. El paquete `@tuist/ai-sdk-sandbox` convierte ese sandbox en un <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> de Tuist, en Linux o en un Mac con Xcode, para que un agente que construyas con el AI SDK pueda compilar y probar código para plataformas de Apple.

## Instalación {#install}

```bash
npm install @tuist/ai-sdk-sandbox ai
```

El paquete necesita Node.js 22.15 o posterior.

## Autenticación {#authenticate}

Crea un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con el scope `account:sandboxes:write` y configúralo con el handle de tu cuenta:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name ai-sdk
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

También puedes pasarlos en el código como las opciones `token` y `accountHandle`. Añade scopes de caché como `ci` al token cuando los comandos en el sandbox deban usar la <.localized_link href="/guides/features/cache">caché</.localized_link> de tu cuenta.

## Asigna un sandbox a una herramienta {#tools}

Crea una sesión, pásala a `generateText` o `streamText` como `experimental_sandbox` y destrúyela cuando termines. Este ejemplo permite que un modelo use la herramienta bash del AI SDK en un Mac:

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

`session.restricted()` da a las herramientas acceso solo a los comandos y archivos del sandbox. Mantén la sesión en tu propio código para pausar, reanudar o eliminar el sandbox.

## Ejecuta un harness de agente {#harness}

`HarnessAgent` ejecuta agentes de programación establecidos a través del AI SDK. Pásale una sesión de Tuist como su sandbox:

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

## Elige Linux o macOS {#platforms}

Las sesiones se ejecutan en Linux a menos que configures `platform: "darwin"`. Indicar una versión de Xcode o de macOS también selecciona macOS:

```ts
const session = await createTuistNetworkSandboxSession({
  xcodeVersion: "26.1.1",
  osVersion: "macos-27",
})
```

Consulta <.localized_link href="/guides/features/sandboxes#xcode">Elige un Xcode</.localized_link> y <.localized_link href="/guides/features/sandboxes#macos-version">Elige una versión de macOS</.localized_link> para ver las versiones disponibles. `vcpus`, `memoryMb` y `workspaceGb` definen el tamaño del sandbox, como en <.localized_link href="/guides/features/sandboxes#platforms">Linux y macOS</.localized_link>.

## Mantén un sandbox entre ejecuciones {#resume}

Un sandbox tiene una duración predeterminada de dos horas; configura `lifetimeSeconds` para hasta un día. `session.stop()` lo pausa y conserva sus archivos. Para retomarlo más tarde, por ejemplo en otra petición, guarda `session.id` y reanúdalo:

```ts
import { resumeTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"

const session = await resumeTuistNetworkSandboxSession({ sandboxId })
```

`session.destroy()` elimina el sandbox y sus archivos.
