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

Los agentes inician las compilaciones remotas igual que tú, con `tuist xcodebuild --remote` o `tuist gradle --remote`. Iniciar una compilación requiere ser administrador de la cuenta o tener el scope `account:remote_builds:write`. Este scope permite iniciar, seguir y cancelar las compilaciones remotas de la cuenta, sin gestionar perfiles de runner, secretos ni volúmenes, y un token limitado a algunos proyectos solo puede seguir y cancelar sus compilaciones. Las compilaciones que inicia no reciben los de la cuenta [secretos de compilación](#secrets). Los <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> y las <.localized_link href="/guides/server/authentication#claude-code-sessions">sesiones de Claude Code</.localized_link> de los entornos conectados a la cuenta lo obtienen al iniciar sesión, por lo que no necesitan ningún token tuyo.

Otras herramientas pueden usar los mismos endpoints que la CLI: `createRemoteBuild` pone en cola una compilación y `getRemoteBuild` devuelve su trabajo y su Preview. Consulta la [referencia de la API](https://tuist.dev/api/docs).

La herramienta `start_remote_build` del <.localized_link href="/guides/features/agentic-coding/mcp">servidor MCP</.localized_link> compila o prueba un commit que ya está subido al repositorio conectado del proyecto; no puede enviar cambios sin hacer commit. Los agentes en los Amp orbs y sesiones de Claude Code conectados pueden llamarla con su propio token de identidad. Sigue la compilación con `get_runner_job` y `list_runner_job_logs`. Una compilación de Gradle iniciada de esta forma comparte su APK con la versión más reciente de Tuist.

## Secretos de compilación {#secrets}

Las dependencias privadas necesitan credenciales, como un token para un repositorio de paquetes privado. Guárdalas como secretos de compilación de la cuenta, que las compilaciones remotas reciben como variables de entorno:

```bash
tuist runner secret set GITHUB_TOKEN          # prompts for the value without echoing it
printf %s "$TOKEN" | tuist runner secret set GITHUB_TOKEN
tuist runner secret list                      # names only; values never leave Tuist
tuist runner secret delete GITHUB_TOKEN
```

Un build recibe los secretos solo cuando quien lo inició puede gestionarlos: un administrador de la cuenta o un token con el alcance `account:runners:write` y acceso a todos los proyectos. Un token limitado a algunos proyectos nunca los recibe, ya que pertenecen a la cuenta en su conjunto. Un build ejecuta los scripts que envía quien lo inicia, por lo que cualquiera que pudiera iniciarlo con los secretos podría leerlos. Los builds que inician los agentes con `account:remote_builds:write`, incluidas las Amp orbs y las sesiones de Claude Code, se ejecutan sin ellos. Solo los miembros de la cuenta pueden listar los nombres de los secretos, incluso cuando la cuenta es pública.

Los valores de los secretos se ocultan en el log del trabajo. Un nombre empieza por una letra o un guion bajo, contiene solo letras, dígitos y guiones bajos, y no puede empezar por `TUIST_`, que lo establece el propio Tuist. Un valor ocupa hasta 32 KB, y una cuenta puede tener hasta 100 secretos.
