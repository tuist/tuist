---
{
  "title": "OpenAI Agents SDK",
  "titleTemplate": ":title · Sandboxes · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta agentes sandbox del SDK de OpenAI Agents en Tuist Sandboxes, en Linux o en macOS con Xcode, con el paquete @tuist/openai-agents-sandbox."
}
---
# OpenAI Agents SDK {#openai-agents}

Un `SandboxAgent` del [OpenAI Agents SDK](https://developers.openai.com/api/docs/guides/agents/sandboxes) ejecuta sus comandos de shell y edita sus archivos en un sandbox que crea un cliente de sandbox. El paquete `@tuist/openai-agents-sandbox` proporciona un cliente cuyos sandboxes son <.localized_link href="/guides/features/sandboxes">sandboxes</.localized_link> de Tuist, en Linux o en un Mac con Xcode, para que un agente sandbox pueda compilar y probar código de plataformas Apple.

## Instalación {#install}

```bash
npm install @tuist/openai-agents-sandbox @openai/agents
```

El paquete necesita Node.js 22.13 o posterior y `@openai/agents` 0.23 o posterior.

## Autenticación {#authenticate}

Crea un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con el scope `account:sandboxes:write` y configúralo con el handle de tu cuenta:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name openai-agents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

También puedes pasarlos en el código como las opciones `token` y `accountHandle`. Añade scopes de caché como `ci` al token cuando los comandos en el sandbox deban usar la <.localized_link href="/guides/features/cache">caché</.localized_link> de tu cuenta..

## Asigna un sandbox a un agente {#agent}

Pasa un `TuistSandboxClient` como cliente de sandbox de la ejecución. El runner crea un sandbox a partir del manifiesto del agente y lo elimina cuando termina la ejecución:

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

El agente obtiene las herramientas de sandbox del SDK, todas ejecutándose en el sandbox: comandos de shell, incluidos los de larga duración e interactivos en los que puede escribir, ediciones de archivos y visualización de imágenes. Los archivos y directorios del manifiesto, incluidos los copiados desde tu máquina con `local_file` y `local_dir`, se escriben en el sandbox antes de que comience la ejecución.

## Elige Linux o macOS {#platforms}

Los sandboxes se ejecutan en Linux a menos que configures `platform: "darwin"`. Especificar una versión de Xcode o de macOS también elige macOS:

```ts
const client = new TuistSandboxClient({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

Consulta <.localized_link href="/guides/features/sandboxes#xcode">Elegir un Xcode</.localized_link> y <.localized_link href="/guides/features/sandboxes#macos-version">Elegir una versión de macOS</.localized_link> para ver las versiones disponibles. En un Mac, `repository` arranca desde el <.localized_link href="/guides/features/sandboxes#ready-macs">prebuild</.localized_link> de ese repositorio; dale también el scope `ci` al token para que el prebuild pueda usar tu caché. El espacio de trabajo del agente en un Mac es `/Users/runner/work`.

## Accede a un servidor en el sandbox {#ports}

En macOS, lista los puertos que tu código necesita en `exposedPorts`. `session.resolveExposedPort(port)` devuelve entonces una dirección local que alcanza un servidor iniciado por el agente en ese puerto:

```ts
const client = new TuistSandboxClient({ platform: "darwin", exposedPorts: [8080] })
const session = await client.create({ manifest: new Manifest() })

// After the agent starts a server on port 8080:
const { host, port } = await session.resolveExposedPort(8080)
const response = await fetch(`http://${host}:${port}/`)
```

## Mantén un sandbox entre ejecuciones {#resume}

Un sandbox tiene una duración predeterminada de dos horas; configura `lifetimeSeconds` para hasta un día. Con `pauseOnExit: true`, cerrar una sesión pausa el sandbox y conserva sus archivos. Guarda el estado de la sesión para retomarlo más tarde, en el mismo proceso o en otro:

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

El estado guardado no contiene credenciales; el cliente que lo reanuda utiliza su propio token. Si el sandbox ya no existe, `resume` crea uno nuevo a partir del manifiesto guardado. `commandTimeoutMs` establece cuánto tiempo puede tardar un comando que ejecuta el agente antes de ser detenido.
