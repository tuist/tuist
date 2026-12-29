---
{
  "title": "Instalar el plugin de Gradle",
  "titleTemplate": ":title · Guides · Tuist",
  "description": "Aprende a instalar y configurar el plugin de Gradle de Tuist en tu proyecto."
}
---
# Instalar el plugin de Gradle {#install-the-gradle-plugin}

Tuist ofrece un plugin de Gradle que se integra con tu proyecto de Gradle para habilitar funcionalidades como la <.localized_link href="/guides/features/cache/gradle-cache">caché de compilación remota</.localized_link> y los <.localized_link href="/guides/features/build-insights/gradle">análisis de compilaciones</.localized_link>. Esta guía te explica cómo instalar y configurar el plugin.

El plugin requiere Gradle 8.12.1 o posterior.

## 1. Inicializar Tuist {#initialize-tuist}

Ejecuta el siguiente comando en la raíz de tu proyecto de Gradle:

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

El comando te guiará para autenticarte, crear o seleccionar un proyecto de Tuist, y generar la configuración para tu proyecto de Gradle.

## 2. Aplicar el plugin {#apply-the-plugin}

Después de ejecutar `tuist init`, tendrás que añadir el plugin de Tuist a tu `settings.gradle.kts` tal como se indica en la salida del comando:

<!-- @snippet: ./_gradle-plugin-block -->

## 3. Autenticar a tu equipo e integración continua {#authenticate}

Aunque `tuist init` te autentica localmente, tus compañeros y los entornos de <.localized_link href="/guides/integrations/continuous-integration">integración continua</.localized_link> tendrán que autenticarse por separado.

Cada compañero debe ejecutar lo siguiente para acceder a las funcionalidades de Tuist en su máquina:

```bash
tuist auth login
```

Si usas un servidor de Tuist autoalojado o local, pasa la misma URL base configurada en `tuist.toml`:

```bash
tuist auth login --url http://localhost:8080
tuist auth whoami --url http://localhost:8080
```

Mantén la ortografía del hostname consistente. Por ejemplo, un inicio de sesión guardado para `localhost` es independiente de uno guardado para `127.0.0.1`.

Para los runners automatizados, sigue la <.localized_link href="/guides/server/authentication#continuous-integration">guía de autenticación de integración continua</.localized_link> para configurar la autenticación en tu entorno.

En GitHub Actions y CircleCI, y en Bitrise con una <.localized_link href="/guides/server/authentication#bitrise">política de confianza</.localized_link> y `TUIST_OIDC_ACCOUNT`, el plugin se autentica por sí mismo con el <.localized_link href="/guides/server/authentication#oidc-tokens">token de OpenID Connect</.localized_link> del proveedor de CI, por lo que el CI no necesita ni un secreto `TUIST_TOKEN` ni la CLI de Tuist. En GitHub Actions y CircleCI, conecta el repositorio a tu proyecto de Tuist y asígnale un token de identidad al job. En GitHub Actions, esto se configura como `permissions: id-token: write`:

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v5
        with:
          distribution: temurin
          java-version: "21"
      - run: ./gradlew build
```

Cuando no hay ni un `TUIST_TOKEN` ni un inicio de sesión de `tuist auth login`, el plugin intercambia el token de identidad en su primera solicitud a Tuist y mantiene la sesión resultante en memoria para la compilación. Nunca escribe esa sesión en el disco. Se puede pasar una identidad de carga de trabajo de otro proveedor a través de `TUIST_OIDC_TOKEN`, junto con `TUIST_OIDC_ACCOUNT`, como se describe en las <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">políticas de confianza de identidad de carga de trabajo</.localized_link>.

## Caché de configuración y proyectos aislados {#configuration-cache-and-isolated-projects}

El plugin es compatible con la caché de configuración de Gradle y [Proyectos aislados](https://docs.gradle.org/current/userguide/isolated_projects.html). Mantén el plugin en `settings.gradle.kts`; no necesitas aplicarlo por separado a cada subproyecto.

Tuist no habilita ninguna de estas funcionalidades automáticamente. Para activarlas, añade lo siguiente a `gradle.properties`:

```properties
org.gradle.configuration-cache=true
org.gradle.unsafe.isolated-projects=true
```

Tus scripts de compilación y otros plugins también deben ser compatibles con estas funcionalidades. Gradle reporta problemas de compatibilidad al almacenar la caché de configuración.

## Publicar Previews {#publish-previews}

Para los módulos de aplicaciones Android, el plugin registra las tareas `tuistShare<Variant>`:

```bash
./gradlew :app:tuistShareDebug --track nightly
```

La tarea compila y verifica un único APK firmado, y luego lo publica con tu autenticación existente de Tuist. Invocar la tarea es la forma de activarlo: las tareas `assemble` habituales, `build` y de test no publican Previews. No se requiere ningún paso de subida mediante la CLI. Consulta <.localized_link href="/guides/features/previews/gradle">Previews de Gradle</.localized_link> para conocer los requisitos de elegibilidad, la reproducción de caché y el comportamiento ante fallos.

## Referencia de configuración {#configuration-reference}

Las siguientes opciones están disponibles en el bloque de extensión `tuist` en `settings.gradle.kts`:

| Opción | Tipo | Valor por defecto | Descripción |
| --- | --- | --- | --- |
| `project` | `String?` | `null` (opcional) | El identificador del proyecto en formato `account/project`. Si no se establece, el plugin lo lee desde `tuist.toml`. |
| `url` | `String?` | `null` | La URL base del servidor de Tuist. Si no se establece, su valor por defecto es `"https://tuist.dev"` o el valor definido en `tuist.toml`. |
| `uploadInBackground` | `Boolean?` | `null` | Indica si se suben los análisis de compilaciones y tests en segundo plano. Cuando es `null` (valor por defecto), las subidas se ejecutan en segundo plano para compilaciones locales y en primer plano en los runners de integración continua. |
| `stressNewTests.mode` | `String?` | `null` | `"report"` o `"enforce"`. Vuelve a ejecutar los casos de test que añade una compilación y marca como inestables aquellos que lo demuestren; consulta <.localized_link href="/guides/features/test-insights/flaky-tests/gradle#stress-testing-new-tests">pruebas de estrés en nuevos tests</.localized_link>. Desactivado si no se establece. |
| `coverage.enabled` | `Boolean?` | `null` | Mide la cobertura de tests con JaCoCo y la sube en cada ejecución de tests. Desactivado si no se establece. La variable de entorno `TUIST_TEST_COVERAGE` lo anula; consulta <.localized_link href="/guides/features/test-code-coverage/gradle">Cobertura de código en Gradle</.localized_link>. |

Para un servidor local que usa una URL `http://`, permite el protocolo inseguro solo en esa configuración local:

```kotlin
tuist {
    buildCache {
        allowInsecureProtocol = true
    }
}
```

No habilites `allowInsecureProtocol` para servidores alojados u otros servidores `https://`.

> [!NOTE]
> **Tuist.toml**
>
> La forma recomendada de configurar `project` (y opcionalmente `url`) es mediante un archivo `tuist.toml` en la raíz de tu proyecto. De esta forma, la configuración se comparte entre la interfaz de línea de comandos de Tuist y el plugin de Gradle. Aún puedes sobrescribir estos valores en `settings.gradle.kts` si es necesario.

```toml
project = "account/project"
url = "https://tuist.dev"
```

## Proxy HTTP {#http-proxy}

Si tu red enruta el tráfico saliente a través de un proxy HTTP, consulta la <.localized_link href="/guides/integrations/http-proxy">guía de proxy HTTP</.localized_link>.

## Siguientes pasos {#next-steps}

Una vez instalado y configurado el plugin, puedes habilitar:

- <.localized_link href="/guides/features/cache/gradle-cache">Caché de compilación remota</.localized_link> para compartir artefactos de compilación entre tu equipo y los runners de integración continua.
- <.localized_link href="/guides/features/build-insights/gradle">Análisis de compilaciones</.localized_link> para seguir los tiempos de las tareas y el comportamiento de la caché en el panel de Tuist.
- <.localized_link href="/guides/features/test-insights/gradle">Análisis de tests</.localized_link> para seguir el rendimiento de los tests y detectar tests inestables.
- <.localized_link href="/guides/features/test-insights/flaky-tests">Tests inestables</.localized_link> para detectar, seguir y poner en cuarentena automáticamente los tests inestables.
- <.localized_link href="/guides/features/test-code-coverage/gradle">Cobertura de código</.localized_link> para seguir la cobertura de tus tests por commit, proyecto y archivo.
