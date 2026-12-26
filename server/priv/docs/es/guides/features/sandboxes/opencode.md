---
{
  "title": "OpenCode",
  "titleTemplate": ":title · Sandboxes · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta las herramientas de programación de OpenCode en Sandboxes de Tuist en Linux o en macOS con Xcode."
}
---
# OpenCode {#opencode}

Usa un <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> de Tuist como espacio de trabajo para [OpenCode](https://opencode.ai). OpenCode mantiene su interfaz, conversaciones y credenciales de los modelos en tu equipo. Sus herramientas de programación leen, editan y buscan archivos, y ejecutan comandos en el sandbox, ya sea en Linux o en macOS. Usa un sandbox de Linux para la mayoría de los proyectos, y un sandbox de macOS, que incluye Xcode y simuladores, para compilar, probar y ejecutar apps para plataformas de Apple desde cualquier máquina.

## Instalar el plugin {#install}

El plugin funciona con OpenCode 1.18.29 o posterior y OpenCode 2. Añade `@tuist/opencode-sandbox` a los plugins en tu `~/.config/opencode/opencode.json` global, o en el `opencode.json` de un proyecto para usar sandboxes solo en ese proyecto.

En OpenCode 2:

```json
{
  "plugins": [{ "package": "@tuist/opencode-sandbox" }]
}
```

En OpenCode 1:

```json
{
  "plugin": ["@tuist/opencode-sandbox"]
}
```

Inicia OpenCode y pídele que ejecute `uname -a`. La primera llamada a la herramienta crea un sandbox de Linux, lo cual tarda unos segundos.

Para usar sandboxes de macOS por defecto, configura la opción `platform`. Tardan hasta un minuto en iniciarse.

```json
{
  "plugins": [
    { "package": "@tuist/opencode-sandbox", "options": { "platform": "macos" } }
  ]
}
```

En OpenCode 1, la entrada es `["@tuist/opencode-sandbox", { "platform": "macos" }]`. De cualquier forma, `/tuist-sandbox macos` o `/tuist-sandbox linux` cambia el sandbox de una sesión.

## Iniciar sesión {#sign-in}

El plugin se autentica de la misma manera que la CLI de Tuist:

- **Iniciar sesión desde OpenCode.** Si ejecutaste `tuist auth login`, OpenCode usa esa sesión y la actualiza sin entrar en conflicto con la CLI. De lo contrario, la primera llamada a la herramienta abre tu navegador para iniciar sesión. OpenCode 2 muestra un aviso de inicio de sesión en la sesión con el enlace y el código a verificar, y cerrarlo cancela el inicio de sesión. OpenCode 1 muestra el código en una notificación y en el título de la herramienta. En OpenCode 2, `/tuist-login` inicia sesión con antelación. La sesión se comparte con la CLI de Tuist, por lo que solo tienes que iniciar sesión una vez para ambos.
- **Usar un token de cuenta.** Para CI, crea un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con el scope `account:sandboxes:write` y asigna su valor a `TUIST_TOKEN` y su cuenta a `TUIST_ACCOUNT_HANDLE`. `TUIST_TOKEN` tiene prioridad sobre una sesión almacenada.

Si perteneces a varias organizaciones, OpenCode 2 pregunta qué cuenta es la propietaria de los sandboxes de la sesión. En OpenCode 1, o para omitir la pregunta, configura la opción `account` o `TUIST_ACCOUNT_HANDLE`.

## Qué se ejecuta en el sandbox {#tools}

El plugin reemplaza las herramientas integradas de OpenCode con versiones que usan el sandbox: `read`, `write`, `edit`, `glob`, `grep` y la shell en todas partes, además de `patch` en OpenCode 2, y `apply_patch`, `multiedit` y `list` en OpenCode 1. Los subagentes usan el sandbox de su sesión principal. El propio OpenCode, las peticiones web, las skills y los servidores MCP siguen ejecutándose en tu máquina.

Tu checkout local no se monta. Usa la opción `repository` para iniciar un sandbox de macOS con un repositorio de GitHub conectado y clonado, o haz que OpenCode lo clone en el sandbox.

## Cambiar o reanudar un sandbox {#switch}

Cada sesión de OpenCode mantiene su propio sandbox. Cuando continúas una sesión más tarde, el plugin se reconecta al mismo sandbox y lo reanuda si estaba pausado. El plugin pausa un sandbox que creó después de 15 minutos sin llamadas a herramientas y cuando OpenCode se cierra, lo que conserva sus archivos.

Ejecuta `/tuist-sandbox` para elegir el sandbox de la sesión. En OpenCode 2 abre un selector con el sandbox actual, un nuevo sandbox de macOS o Linux, los sandboxes recientes de tu cuenta y un campo para cualquier ID de sandbox. En OpenCode 1 el agente enumera las mismas opciones y te pregunta cuál usar. También puedes omitir el selector con `/tuist-sandbox macos`, `/tuist-sandbox linux` o `/tuist-sandbox <id>`. El plugin solo se desconecta de los sandboxes a los que te adjuntas y nunca los pausa.

## Simuladores {#simulators}

En un sandbox de macOS, el agente controla los simuladores de iOS, iPadOS, tvOS, watchOS y visionOS con `sim_boot`, `sim_screenshot`, `sim_describe` (el árbol de accesibilidad), `sim_tap`, `sim_swipe`, `sim_type`, `sim_button` y `sim_launch`. `sim_boot` acepta el nombre de un dispositivo, como `Apple TV 4K (3rd generation)` o `Apple Vision Pro`, y lo arranca con el runtime más reciente de su plataforma. Si no se especifica ninguno, arranca el iPhone Pro más reciente. Las capturas de pantalla llegan al modelo como imágenes. Las herramientas del simulador necesitan un sandbox de macOS; en un sandbox de Linux te pedirán que cambies.

La interfaz de terminal de OpenCode no puede dibujar el simulador, por lo que `sim_boot` devuelve un enlace que lo muestra en vivo en tu navegador, donde también puedes tocar y escribir. El enlace apunta a un puerto en tu máquina que la API de Tuist reenvía al sandbox, y funciona mientras OpenCode se ejecuta. Ejecuta `/tuist-sim` para iniciar un simulador y obtener su enlace. Configura la opción `simulatorView` a `false` para desactivar el enlace.

## Opciones {#options}

| Opción | Variable de entorno | Propósito |
| --- | --- | --- |
| `platform` | `TUIST_SANDBOX_PLATFORM` | `macos` o `linux` para nuevos sandboxes. El valor predeterminado es Linux. |
| `account` | `TUIST_ACCOUNT_HANDLE` | La cuenta de Tuist que posee los sandboxes. |
| `xcodeVersion` | `TUIST_SANDBOX_XCODE_VERSION` | La versión exacta de Xcode de un sandbox de macOS, como `26.1.1`. |
| `repository` | | Un repositorio de GitHub conectado, como `acme/app`, clonado en `~/work/app` en un sandbox de macOS. |
| `sandboxId` | `TUIST_SANDBOX_ID` | Adjunta nuevas sesiones a este sandbox en lugar de crear uno. |
| `cwd` | `TUIST_SANDBOX_CWD` | El directorio de trabajo en el sandbox. |
| `idleMinutes` | | Minutos sin llamadas a herramientas antes de que un sandbox creado se pause. El valor predeterminado es 15; `0` lo mantiene en ejecución. |
| `simulatorView` | | Indica si `sim_boot` devuelve un enlace de vista en vivo. El valor predeterminado es `true`. |

Las variables de entorno tienen prioridad sobre las opciones.
