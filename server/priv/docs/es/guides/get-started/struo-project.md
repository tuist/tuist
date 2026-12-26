---
{
  "title": "Proyecto Struo",
  "titleTemplate": ":title · Primeros pasos · Guías · Tuist",
  "description": "Conecta Struo a Tuist para compartir caché, obtener análisis de compilación y tests en vivo, fragmentación de tests y previsualizaciones de aplicaciones."
}
---
# Proyecto Struo {#struo-project}

<a id="once-project"></a>

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/struo-project
```

:::

[Struo](https://struo.run/?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) ejecuta scripts cacheables y grafos de compilación. Conéctalo a Tuist para compartir el trabajo en caché entre máquinas, seguir las ejecuciones en vivo y publicar aplicaciones para que tu equipo las pruebe. Mantén las fuentes y definiciones de compilación de tu proyecto; la integración se encuentra en `struo.star`, en la raíz de tu repositorio.

## Requisitos previos

- [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) o posterior instalado y un espacio de trabajo o script compilable. Sigue la [guía de instalación](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started), o fíjalo con mise:

  ```bash
  mise use -g github:tuist/struo@4.4.0
  ```

- Una cuenta de Tuist. No se requiere la CLI de Tuist para la integración con Struo.

## Actualizar desde struo.toml {#upgrading-from-struo-toml}

Struo 4.4.0 reemplazó `struo.toml` por un único `struo.star` en la raíz del repositorio. Ignora los archivos `struo.toml` sin advertir, por lo que un proyecto que todavía los tenga perderá su conexión con Tuist al actualizarse. Antes de actualizar, mueve los ajustes y targets de cada `struo.toml` al `struo.star` de la raíz. Consulta [Un único struo.star para todo el repositorio](https://struo.run/changelog/2026-12-24-one-struo-star?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) para saber cómo declarar targets en subcarpetas.

## Actualizar desde Once {#upgrading-from-once}

Struo es el nuevo nombre de Once. Mueve los ajustes y targets de tus archivos `once.toml` a un único `struo.star` en la raíz del repositorio, actualiza los pins de mise de `github:tuist/once` a `github:tuist/struo` y reemplaza los comandos `once` por `struo`. Actualiza las cabeceras de los scripts de `# once` a `# struo` y los shebangs a `#!/usr/bin/env -S struo exec -- bash`. Cambia el nombre de las variables de entorno `ONCE_*` a `STRUO_*`, como `STRUO_CACHE_PROVIDER`; las credenciales de Tuist siguen usando `TUIST_TOKEN`.

Cambia las entradas `.once/` en los archivos de ignorar a `.struo/`. Las salidas ahora se encuentran en `.struo/out/` y la caché de contenido local compartida usa `$XDG_CACHE_HOME/struo/cas` (por defecto `~/.cache/struo/cas`). Las claves de caché y el almacenamiento local usan el nuevo nombre, así que espera una caché local vacía después de actualizar en lugar de mover las entradas de caché antiguas. Inicia sesión de nuevo con `struo auth login --provider tuist`.

El cambio de nombre no altera los endpoints de compatibilidad de Tuist: los informes en vivo siguen usando `once.events.v1` y las rutas `/api/.../once` existentes siguen siendo compatibles. Consulta la [guía de cambio de nombre upstream](https://struo.run/changelog/2026-11-18-once-is-now-struo?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started).

## Conectar el proyecto {#connect-the-project}

Para una configuración dirigida por agentes, sigue <.localized_link href="/guides/get-started#account-and-project">creación de cuenta y proyecto MCP</.localized_link> con `build_system: "once"` (el valor de compatibilidad de Struo), y luego usa la vinculación manual del proveedor a continuación. Proporciona un `TUIST_TOKEN` autorizado o la autenticación OIDC headless compatible con Struo. La autenticación MCP no inicia sesión en Struo; no se necesita un navegador ni la CLI de Tuist cuando las credenciales de compilación ya están disponibles.

Para una configuración interactiva, ejecuta desde la raíz de tu repositorio:

```bash
struo connect --provider tuist --create
```

Struo inicia tu sesión cuando es necesario, crea un proyecto de Tuist en tu cuenta personal y escribe el binding del provider en `struo.star`. Consulta [Conectar un proyecto](https://struo.run/docs/guide/infrastructure/connect?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) para seleccionar otra cuenta o un proyecto existente.

Para un proyecto de Tuist existente, configura el proveedor y la vinculación de caché tú mismo:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
    # url = "https://your-tuist-server.example.com",
)

use_infrastructure(cache = {"provider": "tuist"})
```

Reemplaza `acme` y `app` con los identificadores de tu cuenta y proyecto. Con las credenciales de compilación autorizadas proporcionadas, ejecuta tus comandos directamente; de lo contrario, autentícate de forma interactiva:

```bash
struo auth login --provider tuist
```

Haz commit de `struo.star` para que tus compañeros y el CI compartan el destino, no tus credenciales. Cada desarrollador inicia sesión en su propia máquina.

## Caché compartida

Una caché local solo ayuda a la máquina que la pobló. Con Tuist configurado, Struo puede restaurar resultados coincidentes producidos por otro desarrollador o el CI en lugar de ejecutar el mismo trabajo de nuevo.

Ejecuta tu script compilable o un objetivo del grafo como de costumbre:

```bash
struo build MyApplication
```

Abre **Caché de Struo** en el panel para inspeccionar la actividad de la caché remota. Consulta <.localized_link href="/guides/features/cache/struo">Caché de Struo</.localized_link> para ver la configuración y una comprobación de reutilización entre máquinas.

## Análisis de compilaciones

Struo imprime un enlace al panel cuando comienza una ejecución. Ábrelo para seguir el grafo, el estado de las acciones y las decisiones de caché mientras avanza la ejecución. Usa **Compilaciones** para comparar el rendimiento local y del CI e investigar las acciones fallidas. Conserva los registros del CI para obtener la salida completa del proceso; la ingesta de registros de acciones sin procesar no está disponible actualmente.

Consulta <.localized_link href="/guides/features/build-insights/struo">Análisis de compilaciones de Struo</.localized_link> para saber qué se registra y cómo acceder a ello desde agentes de programación o Grafana.

## Análisis de tests y fragmentación

Ejecuta tus objetivos de test de Struo:

```bash
struo test
```

Abre **Tests** para inspeccionar los suites, casos, duraciones y fallos reportados. Los resultados dependen de las capacidades de reporte del target de tests; una acción que ejecuta un proceso de test no es automáticamente un reporte por caso de test.

Cuando el suite supera la capacidad de una sola máquina, crea un plan de sharding alojado y distribuye sus lotes entre los workers de CI. Consulta <.localized_link href="/guides/features/test-insights/struo">Struo test insights</.localized_link> y <.localized_link href="/guides/features/test-sharding/struo">Struo test sharding</.localized_link>.

## Previews y tamaño del bundle

Añade un binding de artefacto al mismo provider para publicar aplicaciones compatibles de Android, simulador de Apple y macOS. Struo acepta una única llamada a `use_infrastructure`, así que añade `artifacts` a la que ya tienes:

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo artifact publish MyApplication --track review
```

El enlace devuelto abre las previews de tu proyecto; el procesamiento puede tardar un momento. Consulta <.localized_link href="/guides/features/previews/struo">Struo previews</.localized_link> para ver los requisitos de firma y la publicación opcional tras las compilaciones.

Para hacer un seguimiento del tamaño del bundle, usa la CLI de Tuist por separado sobre una `.app` compilada, `.ipa`, `.xcarchive`, `.apk` o `.aab`. Sigue la <.localized_link href="/guides/features/bundle-insights">guía de bundle insights para Apple o Android</.localized_link>; publicar un artifact de Struo no sube automáticamente un reporte de tamaño del bundle.

## Integración continua

Usa un token de cuenta autorizado para las operaciones del proyecto en `TUIST_TOKEN`, o autentícate a través de la identidad OpenID Connect de un proveedor de CI compatible:

```bash
struo auth login --provider tuist --no-browser
struo build MyApplication
struo test
```

En GitHub Actions, otorga al job `id-token: write` y `contents: read`. Consulta <.localized_link href="/guides/integrations/continuous-integration#struo">Struo en integración continua</.localized_link> para ver un ejemplo. Un inicio de sesión personal de desarrollador no es una credencial de CI.

## Ejecución remota

Las cuentas con la ejecución remota habilitada también pueden ejecutar acciones de comandos de grafo elegibles en los workers de Linux de Tuist. Esto es independiente de compartir resultados en caché y de ejecutar un flujo de trabajo de CI completo. Consulta <.localized_link href="/guides/features/runners/struo">Struo remote execution</.localized_link> para ver los requisitos y la configuración de los workers.
