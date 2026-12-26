---
{
  "title": "Mastra",
  "titleTemplate": ":title · Sandboxes · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta los comandos y archivos de los agentes de Mastra en Tuist Sandboxes, en Linux o en macOS con Xcode, con el paquete @tuist/mastra-sandbox."
}
---
# Mastra {#mastra}

Un [Mastra](https://mastra.ai) agente ejecuta sus comandos y edita sus archivos en el [sandbox](https://mastra.ai/docs/workspace/sandbox). El paquete `@tuist/mastra-sandbox` convierte ese sandbox en un <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> de Tuist, en Linux o en un Mac con Xcode, para que un agente de Mastra pueda compilar y probar código para plataformas de Apple.

## Instalación {#install}

```bash
npm install @tuist/mastra-sandbox @mastra/core
```

El paquete necesita Node.js 22.13 o posterior y `@mastra/core` 1.80 o posterior.

## Autenticación {#authenticate}

Crea un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con el scope `account:sandboxes:write` y configúralo con el handle de tu cuenta:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name mastra
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

Añade scopes de caché como `ci` al token cuando los comandos en el sandbox deban usar la <.localized_link href="/guides/features/cache">caché</.localized_link> de tu cuenta.

## Proporciona un sandbox a un agente {#agent}

Crea un `TuistSandbox`, úsalo como sandbox y sistema de archivos del workspace, y dale el workspace a tu agente:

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

El agente obtiene las herramientas de workspace de Mastra, todas ejecutándose en el sandbox: comandos, procesos en segundo plano a los que puede escribir y detener, y operaciones de archivos.

## Elige Linux o macOS {#platforms}

Los sandboxes se ejecutan en Linux a menos que configures `platform: "darwin"`. Nombrar una versión de Xcode o de macOS también elige macOS:

```ts
const sandbox = new TuistSandbox({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

Consulta <.localized_link href="/guides/features/sandboxes#xcode">Elige un Xcode</.localized_link> y <.localized_link href="/guides/features/sandboxes#macos-version">Elige una versión de macOS</.localized_link> para ver las versiones disponibles. En un Mac, `repository` arranca desde el <.localized_link href="/guides/features/sandboxes#ready-macs">prebuild</.localized_link> de ese repositorio; dale también el scope `ci` al token para que el prebuild pueda usar tu caché.

## Conecta con un servidor en el sandbox {#ports}

En macOS, `sandbox.forwardPort(port)` devuelve una URL local que tu código puede llamar para conectar con un servidor iniciado por el agente, y `sandbox.networking.getPortUrl(port)` devuelve una URL que los miembros de tu cuenta pueden abrir en su navegador.

## Mantén un sandbox entre ejecuciones {#resume}

Un sandbox tiene una duración predeterminada de dos horas; configura `lifetimeSeconds` para hasta un día. `stop()` lo pausa y conserva sus archivos. Para retomarlo más tarde, guarda `sandbox.sandboxId` y pásalo de nuevo:

```ts
const sandbox = new TuistSandbox({ sandboxId })
```

`destroy()` elimina el sandbox y sus archivos. Cuando todos los hosts están ocupados, `capacityWaitMs` establece cuánto tiempo seguir pidiendo uno antes de rendirse.
