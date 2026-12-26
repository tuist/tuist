---
{
  "title": "LangChain Deep Agents",
  "titleTemplate": ":title · Sandboxes · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta LangChain Deep Agents y grafos de LangGraph en Tuist Sandboxes, en Linux o en macOS con Xcode, con los paquetes langchain-tuist y @tuist/deepagents-sandbox."
}
---
# LangChain Deep Agents {#deepagents}

[Deep Agents](https://docs.langchain.com/oss/python/deepagents/overview) es el entorno de ejecución de agentes de LangChain. Ejecuta los comandos y las herramientas de archivos de un agente en un [backend de sandbox](https://docs.langchain.com/oss/python/deepagents/sandboxes) de tu elección. Los paquetes `langchain-tuist` para Python y `@tuist/deepagents-sandbox` para JavaScript convierten ese backend en un <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> de Tuist, en Linux o en un Mac con Xcode y el Simulador de iOS, para que un Deep Agent pueda compilar y probar código para plataformas de Apple.

## Instalación {#install}

::: code-group

```bash [Python]
pip install langchain-tuist
```

```bash [JavaScript]
npm install @tuist/deepagents-sandbox deepagents
```

:::

El paquete de Python necesita Python 3.11 o posterior y `deepagents` 0.7.25 o posterior.

## Autenticación {#authenticate}

Crea un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con el scope `account:sandboxes:write` y configúralo con el handle de tu cuenta:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name deepagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

También puedes pasarlos en el código: `token` y `account_handle` en Python, `token` y `accountHandle` en JavaScript.

## Ejecutar un Deep Agent en un sandbox {#agent}

Crea un sandbox, pásalo al agente como su `backend` y elimínalo cuando termines. Este agente compila y ejecuta un paquete de Swift en un Mac:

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

El `execute` del agente, `read_file`, `write_file`, `edit_file`, `ls`, las herramientas `grep` y `glob` se ejecutan en el sandbox. Los comandos pueden ejecutarse durante hasta seis horas y devolver su salida completa; `kill()` elimina el sandbox y sus archivos.

Para inicializar un sandbox con archivos o recopilar lo que produjo el agente, usa `upload_files()` y `download_files()` (`uploadFiles()` y `downloadFiles()` en JavaScript). Mueven bytes sin procesar de cualquier tamaño.

## Elegir Linux o macOS {#platforms}

Los sandboxes se ejecutan en Linux a menos que configures `platform` como `darwin`. Especificar una versión de Xcode o de macOS también elige macOS:

```python
sandbox = TuistSandbox.create(xcode_version="26.1.1", os_version="macos-27")
```

Consulta <.localized_link href="/guides/features/sandboxes#xcode">Elegir un Xcode</.localized_link> y <.localized_link href="/guides/features/sandboxes#macos-version">Elegir una versión de macOS</.localized_link> para ver las versiones disponibles. `vcpus`, `memory_mb` y `workspace_gb` definen el tamaño del sandbox, como en <.localized_link href="/guides/features/sandboxes#platforms">Linux y macOS</.localized_link>.

En macOS, `/` es un volumen de sistema de solo lectura. Deep Agents guarda los resultados grandes de las herramientas y el historial de conversaciones en `/large_tool_results/` y `/conversation_history/`, por lo que el backend almacena esas rutas en `/tmp/deepagents` y las herramientas de archivos del agente las encuentran allí.

## Mantener un sandbox por hilo de LangGraph {#langgraph}

Un sandbox tiene una duración predeterminada de dos horas; establece `lifetime_seconds` (`lifetimeSeconds`) hasta por un día, y `extend()` lo inicia de nuevo. Cuando su tiempo de vida termina, se pausa y se archiva, y sus archivos sobreviven. `TuistSandbox.connect(sandbox_id)` vuelve a conectar un sandbox, reanudándolo si está pausado o restaurándolo si está archivado.

Esto permite que un grafo de LangGraph mantenga un sandbox por hilo a lo largo de los turnos. Almacena el ID del sandbox del hilo junto con el hilo y conéctate a él en la fábrica de grafos:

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

`pause()` pausa un sandbox de inmediato y conserva sus archivos; el siguiente comando lo reanuda.

## Usar Deep Agents Code {#deep-agents-code}

El paquete de Python registra un proveedor de sandbox `tuist` para [Deep Agents Code](https://docs.langchain.com/oss/python/deepagents/cli), la CLI de agentes de programación de LangChain:

```bash
pip install 'langchain-tuist[code]'
dcode --sandbox tuist
```

Para Mac, declara el proveedor en `~/.deepagents/config.toml` con su `class_path`, ya que Deep Agents Code pasa `params` únicamente a los proveedores declarados ahí:

```toml
[sandboxes.providers.tuist]
class_path = "langchain_tuist.provider:TuistProvider"

[sandboxes.providers.tuist.params]
platform = "darwin"
```

`--sandbox-id` se conecta a un sandbox que ya tienes. Deep Agents Code 0.1.88 no elimina el sandbox que creó al finalizar una ejecución no interactiva (`dcode -n`); se pausa al quedar inactivo y se archiva cuando termina su tiempo de vida, así que configura `lifetime_seconds` en `params` para acortarlo.
