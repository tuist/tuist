---
{
  "title": "Compilaciones remotas",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Compila y prueba tu app en los runners de Tuist desde cualquier máquina, incluidos Linux y agentes en la nube, sin necesidad de hacer push primero."
}
---
# Compilaciones remotas {#remote-builds}

Las compilaciones remotas ejecutan tu compilación o tests en uno de los <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> de tu cuenta mientras tú te quedas en tu propia máquina. La CLI envía tu checkout tal cual, incluidos los cambios sin hacer commit, por lo que no hace falta hacer push de nada antes. Luego transmite el log a tu terminal y te devuelve lo que produjo la compilación, como una app para probar en un simulador en la nube.

Úsalas para:

- **Agentes.** Un agente de programación en un contenedor de Linux cambia el código, compila la app y la prueba, sin necesidad de tener un Mac ni la toolchain.
- **Compilaciones que tu máquina no puede ejecutar.** Compila una app de iOS desde Linux, o con una versión de Xcode que no tienes instalada.
- **Una máquina libre.** Mantén tu propio ordenador disponible mientras la compilación se ejecuta en otro lugar.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Build and test an Apple project on macOS runners with tuist xcodebuild --remote, and install the app on a cloud simulator."
    link="/guides/features/remote-builds/xcode"
/>
  <.home_card
    title="Gradle"
    details="Run Gradle tasks of an Android project on Linux runners with tuist gradle --remote, and get the APK back as a Preview."
    link="/guides/features/remote-builds/gradle"
/>
</.home_cards>

Para ejecutar cualquier otro comando en tu checkout, como `tuist exec -- npm test`, usa un <.localized_link href="/guides/features/sandboxes#cli-run-checkout">sandbox</.localized_link> en su lugar.

## Cómo se ejecuta una compilación remota {#how-it-runs}

Cada compilación remota es un trabajo en un runner nuevo de tu cuenta:

- **Tu código fuente, no un clon.** La CLI sube el commit en el que estás y un patch de tus cambios sin hacer commit, incluidos los archivos sin trackear. El runner nunca clona el repositorio, por lo que las compilaciones funcionan para repositorios privados y para commits que solo existen en tu máquina. El código fuente subido se borra aproximadamente un día después de la compilación.
- **Cachés del CI, de solo lectura.** El trabajo adjunta las cachés que tu CI mantiene en los Tuist Runners, por lo que empieza en caliente. Las lee y nunca las guarda, porque tus cambios aún no han sido revisados.
- **Previews solo para miembros** La Preview que genera un build contiene trabajo no confirmado, por lo que solo los miembros con acceso al proyecto pueden abrirla, incluso cuando el proyecto es público.
- **Tu configuración.** Un script en el repositorio prepara el runner, y los [secretos de compilación](#secrets) de la cuenta le dan acceso a las dependencias privadas.

Un trabajo puede ejecutarse durante un máximo de 60 minutos y aparece junto a tus trabajos de CI en el panel de Runners de la cuenta.

## Seguir, desacoplar y cancelar {#jobs}

El comando de compilación sigue su trabajo hasta que termina, y Ctrl-C lo cancela. Pasa `--detach` para poner el trabajo en cola y volver de inmediato con su enlace al panel y su ID de trabajo. Luego puedes seguirlo o detenerlo desde cualquier máquina:

| Comando | Qué hace |
| --- | --- |
| `tuist runner job show <job>` | Muestra el estado y la conclusión del trabajo |
| `tuist runner job logs <job> --follow` | Imprime el log del trabajo y sigue imprimiendo hasta que termina |
| `tuist runner job cancel <job>` | Cancela el trabajo |

## Agentes, la API y MCP {#agents}

Los agentes inician las compilaciones remotas igual que tú, con `tuist xcodebuild --remote` o `tuist gradle --remote`. Iniciar una compilación requiere ser administrador de la cuenta o tener el scope `account:remote_builds:write`. Este scope permite iniciar, seguir y cancelar las compilaciones remotas de la cuenta, sin gestionar perfiles de runner, secretos ni volúmenes, y un token limitado a algunos proyectos solo puede seguir y cancelar sus compilaciones. Las compilaciones que inicia no reciben los de la cuenta [secretos](#secrets). Los <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> y las <.localized_link href="/guides/server/authentication#claude-code-sessions">sesiones de Claude Code</.localized_link> de los entornos conectados a la cuenta lo obtienen al iniciar sesión, por lo que no necesitan ningún token tuyo.

Otras herramientas pueden usar los mismos endpoints que la CLI: `createRemoteBuild` pone en cola una compilación y `getRemoteBuild` devuelve su trabajo y su Preview. Consulta la [referencia de la API](https://tuist.dev/api/docs).

La herramienta `start_remote_build` del <.localized_link href="/guides/features/agentic-coding/mcp">servidor MCP</.localized_link> compila o prueba un commit que ya está subido al repositorio conectado del proyecto; no puede enviar cambios sin hacer commit. Los agentes en los Amp orbs y sesiones de Claude Code conectados pueden llamarla con su propio token de identidad. Sigue la compilación con `get_runner_job` y `list_runner_job_logs`. Una compilación de Gradle iniciada de esta forma comparte su APK con la versión más reciente de Tuist.

## Secretos de compilación {#secrets}

Las dependencias privadas necesitan credenciales, como un token para un repositorio de paquetes privado. Guárdalas como secretos en una bóveda y conecta la bóveda a los proyectos cuyas compilaciones remotas las reciban como variables de entorno. Puedes hacer ambas cosas en **Ajustes > Bóvedas** o con la CLI:

```bash
tuist secret vault create ios
tuist secret set GITHUB_TOKEN --vault ios            # prompts for the value without echoing it
printf %s "$TOKEN" | tuist secret set GITHUB_TOKEN --vault ios
tuist secret vault connect ios --project app
tuist secret list                                    # the vaults, their secrets and what receives them
tuist secret delete GITHUB_TOKEN --vault ios --yes
```

Cada secreto almacenado es uno que puede filtrarse, así que guarda la menor cantidad posible. Prefiere una credencial que solo pueda leer lo que la compilación necesita y que expire, y elimínala cuando nada la use. **Último uso** en la página de la bóveda muestra cuáles son.

Una bóveda no llega a nada hasta que la conectas. Conéctala a más proyectos ejecutando el comando de nuevo, o a todos ellos, incluidos los futuros, con `--all-projects`. Dos bóvedas que lleguen al mismo proyecto no pueden contener secretos con el mismo nombre.

Una compilación ejecuta el código que sube quien la inicia, por lo que quien la inicie puede leer los secretos que recibe. Por eso, solo las compilaciones iniciadas por alguien conectado con permisos para gestionar los secretos de la cuenta reciben alguno. Las compilaciones que inician otros miembros, agentes y tokens de cuenta se ejecutan sin ellos, y su registro lo indica.

Los valores de los secretos se ocultan en el registro de la tarea. Un nombre empieza con una letra o guion bajo, contiene solo letras, dígitos y guiones bajos, y no puede empezar con `TUIST_`, que establece Tuist. Los nombres que pueden cambiar lo que ejecuta una compilación, como `PATH`, `BASH_ENV` y los que empiezan con `LD_` también se rechazan. Un valor ocupa hasta 32 KB y una cuenta puede tener hasta 100 secretos.

Los jobs de GitHub Actions no reciben los secretos de la cuenta; usan los propios de GitHub. Los <.localized_link href="/guides/features/workflows#secrets">workflows</.localized_link> sí pueden, desde las bóvedas conectadas a su repositorio.

### Mantén los secretos fuera de alcance {#secrets-reach}

Tres cosas fuera de una bóveda también deciden quién puede acceder a sus secretos:

- Una compilación remota carga los <.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">volúmenes de caché</.localized_link> que guardan las tareas de CI de tu repositorio. Si cualquier rama puede guardarlos, el código de una rama puede terminar en una compilación que contenga secretos. Permite que solo la rama por defecto los guarde.
- Un agente que usa la CLI en tu máquina con tu inicio de sesión parece que eres tú, y sus compilaciones reciben los mismos secretos que las tuyas. Dale a los agentes una identidad propia, como un entorno de Amp o Claude Code conectado, o un token de cuenta.
- Una compilación de Linux cuyo `[remote.linux] profile` utiliza una imagen de la cuenta ejecuta el contenido de esa imagen. Cualquiera que pueda modificar la imagen o el perfil, incluido un agente conectado al servidor MCP como administrador, puede acceder a los secretos de las compilaciones que se ejecuten en ella.

### Acceso y actividad {#secrets-access}

Solo los administradores de la cuenta, los roles con el permiso de **Ver secretos** o **Gestionar secretos** y los tokens de cuenta para todos los proyectos con el ámbito `account:secrets:read` o `account:secrets:write` pueden ver o cambiar las bóvedas de la cuenta. Los valores nunca se vuelven a mostrar y Tuist los cifra con una clave propia de tu cuenta.

Solo alguien conectado puede añadir un secreto o conectar una bóveda, en el panel o con la CLI. Una variable de entorno puede cambiar lo que ejecuta una compilación, así que un agente o un token filtrado que pudiera añadir una también podría leer los otros secretos de la compilación. Los tokens de cuenta y los clientes MCP aún pueden cambiar los valores de los secretos existentes, por ejemplo para rotarlos, y desconectarlos o eliminarlos.

Si una bóveda está conectada a todos los proyectos, se rechaza desconectarla de un solo proyecto, o las compilaciones de ese proyecto seguirán recibiendo sus secretos. Desconéctala con `--all-projects` y luego conecta los proyectos que la necesiten.

**Ajustes > Bóvedas** también guarda un registro de quién cambió cada bóveda, qué tareas recibieron sus secretos y cuáles fueron rechazadas. Tuist registra una entrega antes de que la tarea reciba el secreto. El registro se mantiene cuando se elimina una bóveda o un secreto, y también está disponible con `tuist secret events` (añade `--json` para scripts), desde `GET /api/accounts/{account_handle}/vault-events` y desde el servidor MCP.

Abrir un terminal o la pantalla de una tarea que recibió secretos requiere permisos para cambiar secretos, porque quien esté en la tarea puede leerlos.
