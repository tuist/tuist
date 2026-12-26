---
{
  "title": "Orca",
  "titleTemplate": ":title · Sandboxes · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta espacios de trabajo de Orca en sandboxes de macOS de Tuist, con Xcode y un simulador de iOS transmitidos a Orca."
}
---
# Orca {#orca}

Ejecuta un [Orca](https://orca.dev) espacio de trabajo en un <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> de macOS de Tuist. Orca se conecta al sandbox por SSH y ejecuta allí sus terminales, árbol de archivos y agentes, para que los agentes puedan compilar con Xcode y usar un simulador de iOS desde cualquier ordenador. El panel del simulador de Orca muestra el simulador del sandbox en tu escritorio, y tú y tus agentes pueden controlarlo.

Cada espacio de trabajo tiene su propio sandbox. Cuando suspendes el espacio de trabajo, Orca pausa el sandbox y conserva sus archivos. Al reanudar el espacio de trabajo, el sandbox se inicia de nuevo, y al eliminar el espacio de trabajo, se elimina el sandbox.

## Requisitos {#requirements}

- Orca 1.4.305 o posterior, con **Cloud VM** activada en Configuración → Experimental.
- Node.js 22.19 o posterior en el ordenador que ejecuta Orca.
- El repositorio subido a un host de Git con un remote HTTPS o de GitHub. El sandbox lo clona y hace checkout del commit desde el que parte el espacio de trabajo; tu checkout local y sus cambios sin confirmar no se copian.
- Una cuenta de Tuist con sandboxes. Inicia sesión con `tuist auth login` o establece `TUIST_TOKEN` con un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con el scope `account:sandboxes:write`.

## Añadir la receta {#setup}

Añade esto a `orca.yaml` en la raíz del repositorio y haz commit, para que todos los que trabajen en el repositorio tengan la opción:

```yaml
environmentRecipes:
  - id: tuist-macos
    name: Tuist macOS sandbox
    create: npx --yes @tuist/orca-sandbox create
    suspend: npx --yes @tuist/orca-sandbox suspend
    resume: npx --yes @tuist/orca-sandbox resume
    destroy: npx --yes @tuist/orca-sandbox destroy
```

Si perteneces a más de una cuenta de Tuist, añade `--account <handle>` al comando `create` o establece `TUIST_ACCOUNT_HANDLE`. Para elegir una versión de Xcode o una release de macOS, añade `--xcode <version>` o `--os <macos-NN>` a `create`. El comando `orca vm recipe doctor` de Orca advierte que estos comandos no son scripts del repositorio. Puedes ignorar esa advertencia.

## Crear un espacio de trabajo {#workspace}

Crea un espacio de trabajo y elige **sandbox de macOS de Tuist** en **Ejecutar en**. La primera vez, Orca pregunta si confías en la receta del repositorio. Crear el sandbox, clonar el repositorio y conectarse tarda alrededor de un minuto.

La receta hace lo siguiente:

- Crea un sandbox de macOS y clona el repositorio en `~/work/<name>` dentro de él.
- Autoriza una clave SSH que guarda en tu ordenador, en `~/.local/state/tuist-orca-sandbox`. Orca se conecta a través de la API de Tuist con tus credenciales de Tuist, por lo que el sandbox no necesita una dirección pública.
- Para un repositorio de GitHub, clona con un token de GitHub pasado únicamente a ese clon. Usa `GH_TOKEN`, `GITHUB_TOKEN` o el token de la CLI de GitHub, en ese orden, y nunca lo envía a otro host. Solo cuando la cuenta activa **el acceso solo para el creador** (Ajustes de la organización → Sandboxes), también almacena el token en el almacén de credenciales Git del sandbox para github.com, para que los agentes puedan hacer push; de lo contrario, cualquier miembro cuyo acceso a la caché cubra el sandbox podría ejecutar comandos en él, crear una instantánea y leer el token. Sin esto, inicia sesión en GitHub dentro del sandbox tú mismo antes de que los agentes hagan push, idealmente con un token limitado al repositorio.
- Instala [serve-sim](https://www.npmjs.com/package/serve-sim) para el panel del simulador de Orca.

## Ejecutar agentes en el sandbox {#agents}

Los agentes se ejecutan en el sandbox, no en tu ordenador, por lo que cada uno debe instalarse e iniciar sesión allí. Abre una nueva pestaña en el espacio de trabajo y elige **Instalar** junto a Claude o Codex, y luego inicia sesión desde la terminal del agente. El sandbox almacena las credenciales del agente, y el token de GitHub si almacenó alguno, hasta que elimines el espacio de trabajo.

## Usar el simulador de iOS {#simulator}

Abre una nueva pestaña y elige el icono del teléfono para abrir el panel del simulador de Orca. Elige un dispositivo, y Orca lo arrancará en el sandbox y lo transmitirá a tu escritorio. Los agentes controlan el mismo simulador con comandos `orca emulator` como `orca emulator tap` y `orca emulator ax`, para que puedas ver lo que hacen.

## Límites {#limits}

- Solo se admiten sandboxes de macOS. Los sandboxes de Linux no aceptan la conexión SSH que necesita Orca.
- Tuist cierra cada conexión SSH después de una hora, y luego Orca tiene que reconectarse al espacio de trabajo.
- La vida útil de un sandbox es de 24 horas, y se renueva mientras el espacio de trabajo esté conectado. Cuando se agota, Tuist pausa y archiva el sandbox, conservando sus archivos.
