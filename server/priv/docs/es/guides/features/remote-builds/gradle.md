---
{
  "title": "Gradle",
  "titleTemplate": ":title · Compilaciones remotas · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta tareas de Gradle de un proyecto de Android en los runners de Linux de Tuist con tuist gradle --remote y obtén el APK como una Preview."
}
---
# Compilaciones remotas de Gradle {#gradle-remote-builds}

`tuist gradle <tasks> --remote` ejecuta el wrapper de Gradle de tu proyecto con las tareas que le pases en uno de los runners de Linux de Tuist de tu cuenta, que incluyen el SDK de Android. Envía tu checkout tal cual, incluidos los cambios no confirmados, por lo que no hace falta hacer push de nada antes. El comando transmite la salida de Gradle a tu terminal. Cuando la compilación genera un APK, lo comparte como una Preview privada que puedes instalar en un teléfono Android.

## Requisitos {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> con al menos un perfil de runner de Linux en la cuenta.
- Un proyecto de Tuist conectado a su repositorio de GitHub. Su handle completo se lee de `project` en `tuist.toml`.
- Un checkout de Git del repositorio con un wrapper de Gradle (`gradlew`), en Linux o macOS.
- Un administrador de la cuenta, o un token de cuenta con el scope `account:remote_builds:write` o `account:runners:write` que pueda acceder al proyecto. Los <.localized_link href="/guides/features/remote-builds#agents">agentes</.localized_link> en workspaces de Amp conectados y entornos de Claude Code tienen uno.

## Inicio rápido {#quick-start}

Desde el directorio con el wrapper de Gradle, o cualquier directorio dentro de él, pasa las tareas a ejecutar:

```bash
tuist gradle :app:assembleDebug --remote
```

```text
✔ Sent 06daaaa0c5 (4.1 MB) and 2 changed files (612 bytes)
✔ Queued job 4000000000000091
Running gradle :app:assembleDebug on Tuist Runners
Applied the local changes (2 files)
Tuist cache volume attached (warm=true)
openjdk version "17.0.13" 2024-10-15
...
BUILD SUCCESSFUL in 41s
Sharing app-debug.apk as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000091/jobs/4000000000000091
```

Cada argumento se pasa al wrapper tal como lo escribiste, por lo que los tests y otras tareas se ejecutan de la misma manera:

```bash
tuist gradle :app:testDebugUnitTest --remote
tuist gradle :app:lintDebug -Pci=true --info --remote
```

`--remote` es obligatorio: ejecuta `./gradlew` para compilar localmente. El comando sale con un estado distinto de cero cuando el job falla, y las rutas en la salida de Gradle apuntan a tu checkout local.

## Qué se ejecuta en el runner {#what-runs}

1. **Checkout.** El job hace checkout del commit en el que está tu checkout y aplica tus cambios no confirmados, incluidos los archivos sin rastrear. El runner nunca clona el repositorio.
2. **Cachés.** El job adjunta las cachés de Gradle y las distribuciones del wrapper que tu CI guarda en el <.localized_link href="/guides/features/runners/cache-volumes">volumen de caché</.localized_link> `tuist-gradle`, más las [que listes](#configuration). Las lee y nunca las guarda. Cuando el proyecto aplica el <.localized_link href="/guides/features/cache/gradle-cache">plugin de Tuist para Gradle</.localized_link>, Gradle también lee su caché de compilación remota.
3. **JDK.** Instala Temurin JDK 17 o la versión que fijes, a menos que la imagen del runner ya incluya un JDK y no hayas fijado ninguna. Tuist fija la versión exacta de cada release y verifica su checksum antes de descomprimirlo.
4. **Configuración.** Ejecuta tu script de preparación, si lo hay.
5. **Compilación.** Ejecuta `./gradlew` con tus argumentos en el directorio del wrapper más cercano a donde ejecutaste el comando. Con el plugin de Tuist para Gradle, la compilación y sus tests aparecen en <.localized_link href="/guides/features/build-insights/gradle">Análisis de compilaciones</.localized_link> y <.localized_link href="/guides/features/test-insights">Análisis de tests</.localized_link>.
6. **Preview.** Cuando la compilación genera exactamente un APK firmado, como `app-debug.apk`, lo comparte como una Preview privada que no envía notificaciones. Los APKs de test y los no firmados no cuentan. Cuando genera varios, como uno por variante, compila una variante para obtener una Preview.

Un job puede ejecutarse hasta por 60 minutos. Los Android App Bundles (`.aab`) no se comparten, y ningún dispositivo Android en la nube ejecuta la Preview todavía.

## Configuración {#configuration}

Las compilaciones remotas de Gradle funcionan sin configuración. El `tuist.toml` en la raíz del repositorio puede elegir el perfil del runner y el JDK, preparar el runner y adjuntar más cachés de CI:

```toml
project = "acme/app"

[remote.linux]
profile = "linux-large"
java = "21"
prepare = "scripts/prepare-remote-build"

[[remote.linux.caches]]
key = "npm"
paths = ["~/.npm"]
```

| Clave | Descripción |
| --- | --- |
| `[remote.linux] profile` | El perfil de runner de Linux en el que compilar |
| `[remote.linux] java` | La versión mayor de Temurin JDK: `"8"`, `"11"` o de `"16"` a `"27"`. Por defecto es `"17"` cuando la imagen del runner no tiene JDK. |
| `[remote.linux] prepare` | Un script, relativo a la raíz del repositorio, que se ejecuta antes de Gradle |
| `[[remote.linux.caches]]` | Cachés de CI para adjuntar, como en las <.localized_link href="/guides/features/remote-builds/xcode#ci-caches">compilaciones remotas de Xcode</.localized_link> |

Sin `profile`, la compilación se ejecuta en el primer perfil de Linux de la cuenta, por nombre, que usa la imagen de Tuist, la cual incluye el SDK de Android. `prepare` tiene como valor predeterminado `[sandbox.linux] boot`. Los <.localized_link href="/guides/features/remote-builds#secrets">secretos de la cuenta</.localized_link> que pueden usar las compilaciones remotas del proyecto llegan como variables de entorno, por ejemplo, para leer un repositorio privado de Maven.

## Referencia de comandos {#reference}

```bash
tuist gradle <tasks and options> --remote [--detach] [--no-preview] [--path <directory>]
```

| Opción | Descripción |
| --- | --- |
| `--remote` | Compila en los runners de Tuist. Obligatorio. |
| `--detach` | Encola el trabajo y regresa sin hacerle seguimiento. |
| `--no-preview` | No compartas el APK como Preview. |
| `--path` | El directorio con `tuist.toml` y el wrapper. Por defecto es el actual. |
