---
{
  "title": "Xcode",
  "titleTemplate": ":title · Compilaciones remotas · Funcionalidades · Guías · Tuist",
  "description": "Compila y prueba un proyecto de Apple en los runners de macOS de Tuist desde Linux o un Mac con tuist xcodebuild --remote, y obtén la app como una Preview para ejecutarla en un simulador en la nube."
}
---
# Compilaciones remotas de Xcode {#xcode-remote-builds}

`tuist xcodebuild build --remote` compila un scheme de Xcode en uno de los runners de macOS de Tuist de tu cuenta, y `tuist xcodebuild test --remote` ejecuta sus tests allí. Envía tu checkout tal cual, incluidos los cambios sin confirmar, por lo que no necesitas hacer push de nada antes. El comando transmite el log de compilación a tu terminal. Cuando el scheme compila una app, la comparte como una Preview privada que puedes instalar en un simulador en la nube.

Las compilaciones remotas no necesitan un Mac, así que puedes ejecutarlas desde:

- **Máquinas Linux y agentes en la nube.** Un agente en un contenedor de Linux cambia el código, compila la app de iOS y la prueba en un simulador, sin necesidad de tener un Mac.
- **Un Mac.** Compila en un runner cuando a tu propia máquina le falte la versión de Xcode o capacidad, o déjala libre para otro trabajo.

## Requisitos {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> con al menos un perfil de runner de macOS en la cuenta.
- Un proyecto de Tuist conectado a su repositorio de GitHub. Su handle completo se lee de `project` en `tuist.toml` o de `fullHandle` en `Tuist.swift`.
- Un checkout de Git del repositorio, en Linux o macOS.
- Un administrador de la cuenta, o un token de cuenta con el scope `account:remote_builds:write` o `account:runners:write` que pueda acceder al proyecto. Los <.localized_link href="/guides/features/remote-builds#agents">agentes</.localized_link> en workspaces de Amp conectados y entornos de Claude Code tienen uno. Todos los miembros de la cuenta pueden leer los trabajos y logs de las compilaciones remotas.

## Inicio rápido {#quick-start}

Desde la raíz del repositorio, compila el scheme de la app:

```bash
tuist xcodebuild build -scheme App --remote
```

`--remote` es el valor por defecto en Linux y es obligatorio en un Mac, donde `tuist xcodebuild` sin él compila localmente. Pasa `-workspace` o `-project` con una ruta relativa a donde ejecutas el comando cuando el repositorio contiene más de uno:

```bash
tuist xcodebuild build -workspace ios/App.xcworkspace -scheme App --remote
```

El comando sube el commit y tus cambios, encola un trabajo, imprime el log del trabajo a medida que se ejecuta, y termina con los enlaces a la Preview y al trabajo:

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076
Running build App on Tuist Runners
Checking out https://github.com/acme/app.git at 06daaaa0c591c2f3454062608f24bbc1eec0c8dc
Applied the local changes (1 files)
...
Build Succeeded
Sharing App.app as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076

Next: tuist simulator install <simulator> --preview 01a27421-2de2-7a32-8ea2-fad6d475bd37
```

Instala la Preview en un simulador en la nube con `tuist simulator install <simulator> --preview <id>`. El comando termina con un estado distinto de cero cuando el trabajo falla, y los errores del compilador apuntan a los archivos en tu checkout local.

Ejecuta los tests de la misma manera:

```bash
tuist xcodebuild test -scheme AppTests --remote
tuist xcodebuild test -scheme AppTests --remote -only-testing AppTests/LoginTests
```

Sin `-destination`, los tests se ejecutan en el primer simulador de iPhone disponible del Xcode del runner. Los resultados aparecen en <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link>, y el comando imprime el enlace a la ejecución de tests.

## Qué se ejecuta en el runner {#what-runs}

Cada compilación remota se ejecuta como un trabajo en un runner de macOS nuevo:

1. **Checkout.** El trabajo hace checkout del commit en el que está tu checkout, en la ruta donde el CI hace checkout del repositorio, y aplica tus cambios sin confirmar, incluidos los archivos sin rastrear. El runner nunca clona el repositorio: la CLI sube el commit en sí, por lo que las compilaciones funcionan para repositorios privados y para commits que solo existen en tu máquina.
2. **Cachés.** El trabajo adjunta la caché de compilación de Xcode del repositorio y la caché de módulos de Tuist, además de los [volúmenes de caché que listes](#ci-caches). Los lee y nunca los guarda, porque tus cambios no han sido revisados.
3. **Configuración.** Ejecuta tu [script de preparación](#prepare), luego `tuist install` y `tuist generate` cuando el directorio del workspace o proyecto contiene un `Tuist.swift`, `Project.swift` o `Workspace.swift`. `tuist` es la versión que el repositorio fija con mise, o la propia del runner cuando no fija ninguna.
4. **Compilación.** Ejecuta `tuist xcodebuild` con tu scheme, la configuración `Debug` a menos que pases `-configuration`, y el destino genérico de iOS Simulator para las compilaciones.
5. **Preview.** Cuando la compilación genera una app para el simulador de iOS, la comparte como una Preview. La Preview es privada y no envía notificaciones.

Un trabajo puede ejecutarse hasta por 60 minutos. El código fuente subido se elimina aproximadamente un día después de la compilación.

## Seguir, desacoplar y cancelar {#jobs}

Pulsa Ctrl-C para cancelar la tarea mientras el comando la sigue. Para ponerla en cola y regresar de inmediato, pasa `--detach`:

```bash
tuist xcodebuild build -scheme App --remote --detach
```

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076

Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076
Terminal   tuist runner job logs 4000000000000076 --follow
```

Luego sigue o detén la tarea desde cualquier máquina con los comandos <.localized_link href="/guides/features/remote-builds#jobs">`tuist runner job`</.localized_link>.

## Usar compilaciones remotas desde un agente {#agents}

Dale a un agente de programación un prompt como este para compilar tu app y mostrártela en un simulador:

```text
Build the iOS app with `tuist xcodebuild build -scheme App --remote`
from the repository root. It prints a Preview ID when the build succeeds.
Create a simulator with `tuist simulator create --preview <id>`, launch
the app with `tuist simulator launch`, and take a screenshot with
`tuist simulator screenshot`. If the build fails, fix the error it
points to and build again. You're done when you've shown me a
screenshot of the app and deleted the simulator.
```

## Configuración {#configuration}

Las compilaciones remotas funcionan sin configuración. El `tuist.toml` en la raíz del repositorio puede elegir la versión de Xcode, preparar el runner y adjuntar las cachés de CI. La CLI envía el archivo con la compilación, por lo que los cambios en él se aplican antes de que hagas commit.

```toml
project = "acme/app"

[sandbox.macos]
xcode = "26.3"
boot = "scripts/prepare-mac"

[remote.macos]
prepare = "scripts/prepare-remote-build"

[[remote.macos.caches]]
key = "spm"
paths = ["~/Library/Caches/org.swift.swiftpm", ".build"]
size = "20gb"
```

| Clave | Descripción |
| --- | --- |
| `[sandbox.macos] xcode` | La versión de Xcode, como `"26.3"` |
| `[sandbox.macos] os` | La versión de macOS, como `"macos-26"` |
| `[remote.macos] prepare` | Un script que [prepara el runner](#prepare) |
| `[[remote.macos.caches]]` | [cachés de CI](#ci-caches) para adjuntar |

La compilación se ejecuta en el primer perfil de runner de macOS de la cuenta, por nombre, con la versión fijada de Xcode y macOS, o en su primer perfil cuando el archivo no fija ninguna. `prepare` tiene como valor por defecto `[sandbox.macos] boot`, que también prepara <.localized_link href="/guides/features/sandboxes">sandboxes</.localized_link>.

### Preparar el runner {#prepare}

El script de preparación instala lo que la compilación necesita además de Xcode y Tuist, como las herramientas mise del repositorio, Ruby gems, CocoaPods o un generador de código. Se ejecuta después de que se adjuntan las cachés, con los shims de mise en el `PATH`, por lo que las herramientas que instala `mise install` también se ejecutan en los pasos posteriores:

```bash
#!/bin/bash
set -euo pipefail
mise install
bundle install
bundle exec pod install
```

Indica su ruta relativa a la raíz del repositorio y hazlo ejecutable (`chmod +x`). Si el script falla, la compilación falla.

### Reutilizar cachés de CI {#ci-caches}

La caché de compilación de Xcode y la caché de módulos de Tuist siempre se adjuntan. Para reutilizar otras cachés que tu CI mantiene en los Tuist Runners, lista las mismas claves que usan los pasos de <.localized_link href="/guides/features/runners/cache-volumes">volumen de caché</.localized_link> de tu CI, con las rutas que contiene cada uno: hasta 16 cachés de hasta 8 rutas cada una. Las rutas son relativas a la raíz del repositorio o comienzan con `~/`. Las claves no pueden empezar con `tuist-`, que es lo que usan las cachés propias de Tuist. `size` acepta un valor como `"20gb"` o `"500mb"`.

Cuando tu CI instala dependencias con <.localized_link href="/guides/features/projects/best-practices">`tuist/install`</.localized_link>, lista la clave que usa con el directorio `.build` del paquete como ruta, y las compilaciones remotas instalan paquetes desde él de la misma manera que lo hace la CI. La clave es `install-v1-<job>`, seguida del directorio del paquete cuando no es la raíz del repositorio, a menos que el paso establezca `cache-key`:

```toml
[[remote.macos.caches]]
key = "install-v1-build"
paths = [".build"]
```

Una compilación remota lee un volumen de caché y nunca lo guarda, por lo que solo las compilaciones de CI de las ramas y pull requests del repositorio lo calientan. Un problema de caché nunca hace fallar una compilación: la tarea registra una advertencia y compila sin la caché.

> [!NOTE]
> Los runners en macOS 27 aún no adjuntan volúmenes de caché, por lo que las compilaciones allí comienzan sin cachés. Fija un Xcode que se ejecute en macOS 26 con `[sandbox.macos]` para usarlos.

### Secretos de compilación {#secrets}

Los paquetes privados de Swift y los repositorios de CocoaPods necesitan credenciales. Guárdalas como los <.localized_link href="/guides/features/remote-builds#secrets">secretos</.localized_link> de la cuenta y permite que las compilaciones remotas del proyecto las usen. La compilación las recibe como variables de entorno, que el script de preparación puede leer, por ejemplo, para dar a Git acceso a paquetes privados:

```bash
git config --global url."https://x-access-token:${GITHUB_TOKEN}@github.com/".insteadOf "https://github.com/"
```

## Referencia de comandos {#reference}

```bash
tuist xcodebuild build|test -scheme <scheme> [xcodebuild options] \
  [--remote] [--detach] [--no-preview] [--path <directory>]
```

| Opción | Descripción |
| --- | --- |
| `-scheme` | El esquema a compilar o probar. Obligatorio. |
| `-workspace`, `-project` | El workspace o proyecto, relativo al directorio actual. |
| `-configuration` | La configuración de compilación. Por defecto es `Debug`. |
| `-destination` | El destino. Por defecto es un simulador de iOS. |
| `-only-testing` | Tests a ejecutar, repetible. Solo tests. |
| `--remote` | Compilar en los runners de Tuist. Es el valor por defecto en Linux. |
| `--detach` | Poner la tarea en cola y regresar sin seguirla. |
| `--no-preview` | No compartir la app como Preview. |
| `--path` | El directorio con `tuist.toml`. Por defecto es el actual. |

Las compilaciones tienen como valor por defecto `generic/platform=iOS Simulator`, y los tests el primer simulador de iPhone disponible. Otras opciones de `xcodebuild` aún no son compatibles, y el comando se detiene con un error que las nombra.
