---
{
  "title": "Pi",
  "titleTemplate": ":title · Sandboxes · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta las herramientas de programación Pi y Pi Durable en los sandboxes de Tuist en Linux o en macOS con Xcode."
}
---
# Pi {#pi}

Usa un <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> de Tuist como espacio de trabajo para [Pi](https://github.com/earendil-works/pi) o [Pi Durable](https://github.com/earendil-works/pi/tree/main/packages/durable). Pi mantiene su conversación y las credenciales del modelo en tu máquina o worker. Las herramientas de programación leen y editan archivos y ejecutan comandos en el sandbox. Un sandbox de macOS incluye Xcode, por lo que Pi puede compilar y probar código para plataformas de Apple desde un host Linux.

## Configura el adaptador {#setup}

El adaptador requiere Node.js 22.19 o posterior. Se autentica de la misma manera que la CLI de Tuist:

- **Inicia sesión desde Pi.** Ejecuta `/tuist-login` en una sesión o inicia Pi con `--tuist-login`. Pi muestra un código corto para aprobar en el navegador. La sesión se almacena junto con la de la CLI de Tuist, por lo que iniciar sesión con Pi, `tuist auth login` o `mix tuist.login` inicia sesión en todos ellos, y se actualizan sin conflictos. La primera vez que usas un sandbox, Pi te pregunta qué cuenta usar y recuerda la elección para la conversación.
- **Usa un token de cuenta.** Para CI o un worker Durable de Pi, crea un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con el scope `account:sandboxes:write` y establece `TUIST_TOKEN` con su valor y `TUIST_ACCOUNT_HANDLE` con su cuenta. `TUIST_TOKEN` tiene prioridad sobre una sesión almacenada.

El adaptador no pasa las variables de entorno ni las credenciales del host a la shell remota de Pi.

## Ejecuta Pi en un sandbox de Mac {#cli}

Con Pi 1.9 instalado y `@tuist/pi-sandbox` 0.1.0 o posterior disponible en npm, instala el paquete de Pi una vez y luego inicia una sesión de sandbox:

```bash
pi install npm:@tuist/pi-sandbox
pi --tuist-login --tuist-sandbox macos
```

Omite `--tuist-login` una vez que hayas iniciado sesión. Pídele a Pi que ejecute `xcodebuild -version`. Su `bash`, `read`, `write` y `edit`, así como los comandos de shell `!` y `!!`, usan el sandbox. Usa `--tuist-sandbox linux` para Linux, o inicia `pi` directamente y usa `/tuist-sandbox` para elegir un sandbox en tiempo de ejecución. Cuando el modelo lee un archivo PNG, JPEG, GIF o WebP del sandbox, como una captura de pantalla del simulador, Pi se lo pasa al modelo como imagen y lo muestra en línea en las terminales que admiten imágenes.

Otras extensiones y herramientas MCP pueden seguir ejecutándose en el host. Para cargar solo esta extensión y deshabilitar MCP, ejecuta:

```bash
pi --no-extensions --no-mcp -e npm:@tuist/pi-sandbox \
  --tuist-sandbox macos
```

## Cambia o reanuda un sandbox {#switch}

Ejecuta `/tuist-sandbox` para crear un nuevo sandbox de Mac o Linux, reconectar al sandbox recordado o adjuntarte a un sandbox reciente de tu cuenta o por ID. Pi guarda el ID del sandbox y el directorio de trabajo con la conversación. Cuando vuelves a abrir la conversación, Pi se reconecta en la primera llamada a una herramienta. Si el sandbox ya no está disponible, usa `/tuist-sandbox` para elegir otro.

La extensión pausa los sandboxes que crea cuando cambias o sales, preservando sus archivos. Solo se desconecta de los sandboxes a los que te adjuntas. También puedes establecer `TUIST_SANDBOX_ID` y `TUIST_SANDBOX_CWD` antes de iniciar Pi. Tu checkout local no se monta; usa un sandbox con tu repositorio ya clonado o haz que Pi lo clone allí.

## Ejecuta herramientas de Pi Durable en un sandbox {#durable}

Ejecuta `npm install @tuist/pi-sandbox` en tu app de Pi Durable una vez que 0.1.0 esté disponible. Para probarlo desde el código fuente, ejecuta `npm pack` en el directorio del adaptador e instala el tarball en su lugar. Pasa el `env` del sandbox a `Harness.open` junto con tu catálogo de modelos y almacenamiento Durable:

```ts
import { BACKGROUND_CONTEXT } from "@earendil-works/chord/context"
import { createRegistry, Harness } from "@earendil-works/pi-durable"
import { CodingTools } from "@earendil-works/pi-durable/tools"
import { createTuistPiSandbox } from "@tuist/pi-sandbox"

const sandbox = await createTuistPiSandbox({ platform: "darwin" })
const registry = createRegistry()
registry.install(CodingTools)

const harness = await Harness.open(storage, {
  models,
  registry,
  env: () => sandbox.env,
}, BACKGROUND_CONTEXT)
```

El ejemplo comparte el sandbox entre todas las conversaciones en el harness. Para darle a cada conversación su propio sandbox, guarda el ID del sandbox y el directorio de trabajo con esa conversación y haz que `env` los busque. Usa `resumeTuistPiSandbox({ sandboxId, cwd })` para reconectar a los mismos archivos después de reiniciar el worker. Los comandos que se estaban ejecutando en la conexión anterior no se reanudan.

Cuando el worker se apague, cierra primero el harness. Llama a `sandbox.close()` para desconectar, `sandbox.stop()` para pausar la VM y mantener su disco, o `sandbox.destroy()` para eliminarlo cuando la conversación ya no lo necesite.
