---
{
  "title": "Proyecto de Gradle",
  "titleTemplate": ":title · Primeros pasos · Guías · Tuist",
  "description": "Conecta un proyecto de Gradle a Tuist para obtener una caché de compilación remota compartida, análisis de compilaciones y tests en CI, seguimiento del tamaño del paquete y enlaces de previsualización."
}
---
# Proyecto de Gradle {#gradle-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/gradle-project
```

:::

Sigue esta ruta para conectar un proyecto de Gradle existente a Tuist. El plugin de Gradle `dev.tuist` conecta la caché de compilación local de Gradle a la caché remota de Tuist y sube los datos de compilación y tests al panel, sin cambiar un solo comando `./gradlew`.

Cada sección a continuación comienza explicando lo que falta hoy en día y luego te guía a través de la funcionalidad que cubre esa carencia.

## Requisitos previos

- Un proyecto de Gradle con un `settings.gradle.kts` (o `settings.gradle`).
- Gradle 8.12.1 o posterior. La CLI de Tuist es opcional cuando se proporciona un `TUIST_TOKEN` autorizado al plugin.

## Conectar el proyecto

Para una configuración impulsada por agentes, sigue la <.localized_link href="/guides/get-started#account-and-project">creación de cuenta y proyecto MCP</.localized_link> con `build_system: "gradle"` y luego llama a `get_gradle_integration_guide`. Cubre la configuración del repositorio, credenciales de compilación separadas y verificación de informes MCP. Con un `TUIST_TOKEN` con ámbito, esta ruta no requiere inicio de sesión en el navegador ni la CLI de Tuist.

La configuración manual equivalente consiste en escribir `project = "account/project"` en un `tuist.toml` raíz usando el identificador devuelto, y luego aplicar el plugin de configuración a continuación. Establece `url` en ese archivo si usas un servidor de Tuist diferente. Mantén las credenciales fuera del archivo.

Para una configuración interactiva con la <.localized_link href="/guides/install-tuist">CLI de Tuist</.localized_link> en su lugar:

Desde la raíz del proyecto de Gradle, ejecuta `tuist init`. Elige **Integrar un proyecto de Gradle**, luego autentifícate en el navegador y elige la cuenta que debe ser propietaria del proyecto.

```bash
tuist init
```

Al elegir la configuración por CLI en lugar de MCP, autentica la CLI primero y luego usa el formulario no interactivo:

```bash
tuist init --build-system gradle --name <project-handle> --account <account>
```

Tuist escribe un `tuist.toml` en la raíz del repositorio con el identificador del proyecto e imprime un bloque `plugins { ... }`. Pégalo en la parte superior de `settings.gradle.kts`:

<!-- @snippet: ../_gradle-plugin-block -->

Haz una comprobación rápida con `./gradlew help`. Gradle debería cargarse sin errores. Si no encuentra el plugin, asegúrate de que el bloque esté en `settings.gradle.kts`, no en `build.gradle.kts`.

Todo lo siguiente es opcional e independiente.

## Caché de compilación remota

La caché de compilación local de Gradle almacena los resultados de las tareas en la máquina que los produjo. Dos desarrolladores en la misma rama usan la caché en su propio `~/.gradle` y no en el del otro, y la CI usa una caché nueva y vacía en cada trabajo.

La caché remota de Tuist extiende el mismo protocolo clave/valor que Gradle ya usa entre máquinas. Los resultados de una tarea se suben en la máquina que la ejecutó primero y los descarga cualquier otra persona que se encuentre con las mismas entradas. Habilítala en `gradle.properties`:

```properties
org.gradle.caching=true
```

Luego compila en dos entornos:

```bash
./gradlew clean build --build-cache --info
```

Las tareas cacheables reportan `FROM-CACHE` en la segunda ejecución. Abre **Caché** en el panel para ver las tasas de aciertos a lo largo del tiempo.

## Análisis de compilaciones

Gradle emite los tiempos de las tareas al final de una compilación y, con `--profile`, escribe un informe HTML por compilación. Ninguno de los dos agrega datos entre ejecuciones. Una tarea que se ha vuelto más lenta a lo largo de una serie de commits se ve igual en el informe de una sola compilación que siempre.

El plugin `dev.tuist` sube los tiempos de las tareas de cada compilación al panel automáticamente una vez aplicado. No hay nada extra que configurar. Abre **Compilaciones** en el panel después de tu próximo `./gradlew build` para ver la tendencia.

## Análisis de tests

Los informes de tests de Gradle se guardan por compilación en `build/reports/tests/`. Un test que falla de forma intermitente en diez ejecuciones de CI parece, en cualquier informe concreto, un test estable que simplemente falló una vez.

El análisis de tests registra el resultado y la duración de cada tarea en cada ejecución de `./gradlew test` y correlaciona los resultados entre ejecuciones. Los tests inestables, los tests lentos y los fallos aparecen en la pestaña de **Tests** del panel. Cuando se acumulan los tests inestables, ponlos en cuarentena desde el panel para que dejen de bloquear los merges.

El plugin también admite un **modo de pruebas de estrés** que vuelve a ejecutar los casos de test que introduce una compilación y marca como inestables aquellos que lo demuestren antes de que se integren. Añádelo a la extensión `tuist` en `settings.gradle.kts`:

```kotlin
tuist {
    stressNewTests {
        mode = "report" // or "enforce"
    }
}
```

## Cobertura de código

JaCoCo genera un informe de cobertura por cada tarea de tests y por cada máquina. Nada combina los informes de los trabajos de CI de un commit ni muestra si la cobertura de una rama subió o bajó.

El plugin puede medir tus tests unitarios de JVM y Android con JaCoCo y subir la cobertura en cada ejecución de tests. Tuist consolida las ejecuciones de un commit, incluyendo los shards, en una sola cifra. Actívalo en la extensión `tuist` en `settings.gradle.kts`:

```kotlin
tuist {
    coverage {
        enabled = true
    }
}
```

Abre **Cobertura de código** en el panel para verla por commit y por archivo. Consulta <.localized_link href="/guides/features/test-code-coverage/gradle">Cobertura de código en Gradle</.localized_link> para completar un commit en CI y la configuración de Robolectric.

## Análisis de paquetes

El Android Gradle Plugin informa del tamaño del `.aab` generado en la salida de la compilación. Esa cifra desaparece con la rama, y comparar tamaños entre versiones es un trabajo de contabilidad manual. Play Console reporta los mismos números, pero solo después de que se haya subido el artefacto.

Análisis de paquetes registra los tamaños de instalación y descarga para cada `.aab` (recomendado) o `.apk`, y puede hacer fallar la verificación de un PR cuando se supera un umbral por rama. Añade esto a tu CI justo después de tu paso de compilación:

```bash
tuist inspect bundle App.aab
```

Abre **Análisis de paquetes → Android** en el panel para ver la tendencia y configurar los umbrales.

## Previews

La pista de pruebas interna de Play Console añade un retraso de revisión y propagación en cada uso compartido. Enviar un `.apk` directo por Slack o correo es más rápido, pero pierdes el rastro de a qué build se refiere un mensaje concreto.

El plugin puede compilar y publicar una variante de la aplicación directamente, sin necesidad de una subida por separado desde la CLI:

```bash
./gradlew :app:tuistShareDebug --track nightly
```

Solicitar una tarea `tuistShare<Variant>` incluye esa invocación en la publicación; las compilaciones normales nunca suben Previews. Consulta <.localized_link href="/guides/features/previews/gradle">Previews en Gradle</.localized_link> para ver los APK compatibles, la firma y la instalación.

## Involucra a todo el equipo

Los aciertos de caché, los análisis y las pruebas de estrés se multiplican con el número de personas conectadas al proyecto. Invita a tus compañeros a la organización desde la configuración de la cuenta en el panel, y configura el <.localized_link href="/guides/integrations/authentication/sso">inicio de sesión único</.localized_link> (Google, Okta, Microsoft) para que el onboarding sea un clic en lugar de un `tuist auth login` por persona..

Para CI, no uses un inicio de sesión personal. Autentícate con la identidad OIDC de tu proveedor de CI, o crea un token de cuenta con el **CI** preset en el panel y configúralo como `TUIST_TOKEN`. Consulta <.localized_link href="/guides/server/authentication#gradle-plugin-authentication">Autenticación del plugin de Gradle</.localized_link>.

## Referencia completa del plugin

Todo lo cubierto aquí es el mínimo para obtener valor de Tuist en un proyecto de Gradle. Las opciones de configuración para el bloque de extensión `tuist`, el modo `stressNewTests` y la autenticación de CI se encuentran en la [Instalar el plugin de Gradle](https://tuist.dev/en/docs/guides/install-gradle-plugin) referencia.
