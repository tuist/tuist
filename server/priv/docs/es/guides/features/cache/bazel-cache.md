---
{
  "title": "Caché de Bazel",
  "titleTemplate": ":title · Caché · Funcionalidades · Guías · Tuist",
  "description": "Comparte entradas de la caché remota de Bazel con tu equipo y entornos de CI mediante Tuist."
}
---
# Caché de Bazel {#bazel-cache}

Tuist expone una caché de [Remote Execution API](https://github.com/bazelbuild/remote-apis) a la que Bazel se conecta como caché remota. Cuando las salidas de una acción ya están en la caché, Bazel omite la acción y extrae el resultado de la caché de Tuist, ahorrando tiempo de compilación en tu equipo y en los entornos de CI. Para configurar GitHub Actions, consulta [Bazel en GitHub Actions](https://tuist.dev/solutions/bazel-github-actions). Para saber cómo funciona la caché remota y comparar las cachés autoalojadas con las gestionadas, consulta [caché remota de Bazel](https://tuist.dev/solutions/bazel-remote-cache).

## Configuración {#setup}

Desde la raíz del workspace de Bazel, ejecuta:

```bash
tuist bazel setup
```

Esto escribe un `.bazelrc.tuist` archivo junto a tu `.bazelrc`, conectado a la región de caché de Tuist más cercana y autenticado mediante un asistente de credenciales por workspace. También añade una `try-import` línea al `.bazelrc`:

```text
try-import %workspace%/.bazelrc.tuist
```

Pasa `--no-add-bazelrc-import` si quieres gestionar la importación tú mismo.

Añade `.bazelrc.tuist` a tu `.gitignore` y ejecuta la configuración en cada máquina en lugar de hacer commit. El archivo generado apunta a una ruta absoluta del asistente de credenciales en el directorio de configuración de Tuist del usuario actual y a la región de caché más cercana a la máquina que lo generó, por lo que ninguno de los dos valores se transfiere a un compañero o a un runner de integración continua. Haz commit de la `try-import` línea en `.bazelrc`, que es la misma en todas las máquinas.

La configuración deja un `.bazelrc` intacto cuando no encuentra un marcador de workspace de Bazel, cuando el archivo es un enlace simbólico o cuando ya configura una caché remota o un Build Event Service. De este modo, volver a ejecutarla es idempotente.

Ejecuta un comando normal de Bazel para verificar la integración:

```bash
bazel build //...
```

La actividad de la caché aparece entonces en la página **Caché de Bazel** del panel de Tuist, que muestra la transferencia de caché, descargas y subidas, latencia de lectura y escritura, rendimiento y la tasa de aciertos de la caché de acciones. El **Vista general** del proyecto incluye un resumen de esa misma tasa de aciertos de la caché de acciones junto a la duración de la compilación.

Para ver cómo un comando usó la caché, ábrelo desde **panel de**. La página de invocación separa las búsquedas en la caché de acciones de las solicitudes de objetos de contenido, para que puedas distinguir una caché de acciones fría de una descarga lenta de artefactos.

## Ejecución remota {#remote-execution}

Tuist también puede ejecutar tus acciones de Bazel en sus ejecutores de Linux, de modo que los fallos de caché se ejecutan de forma remota en lugar de en la máquina local o el runner de CI. Todas las cuentas pueden usarlo; pasa `--remote-execution` a setup:

```bash
tuist bazel setup --remote-execution
```

La configuración apunta entonces Bazel al ejecutor de Tuist en `.bazelrc.tuist`, junto a la caché remota. Busca el executor y la imagen actuales cada vez que se ejecuta, así que vuelve a ejecutar setup en lugar de copiar los valores generados. Las acciones se ejecutan con el toolchain de Linux del executor, no con las herramientas instaladas en tu máquina, así que declara los toolchains que necesitan tus acciones en el workspace.

Setup también establece `--jobs` al doble del número de acciones remotas que tu cuenta puede ejecutar a la vez, para que cada una tenga la siguiente acción en espera. Sin esto, Bazel ejecuta tantas acciones en paralelo como núcleos tiene la máquina, y un runner de CI de 2 núcleos mantiene solo dos acciones remotas en ejecución.

Para usar un valor diferente, pasa `--jobs` en la línea de comandos, o configúralo en `.bazelrc` después de la `try-import` línea. Bazel usa el último valor que lee, así que un `--jobs` antes de esa línea será reemplazado por el generado.

### Toolchains {#remote-execution-toolchains}

Las acciones remotas se ejecutan en ejecutores Linux x86_64 con Ubuntu 24.04, GCC y Clang en `/usr/bin`, CMake y Python 3. No tienen JDK ni toolchain de Rust. Las acciones pueden acceder a HTTPS público. Una compilación funciona en remoto cuando todas las herramientas que ejecuta una acción existen en el ejecutor en la misma ruta o provienen del propio Bazel. Las toolchains que Bazel descarga (toolchains herméticas) son la opción más fiable: no dependen de lo que esté instalado en el ejecutor ni en tu máquina, por lo que una compilación genera los mismos resultados en un portátil, en CI y en los ejecutores de Tuist, y sus entradas de caché se comparten entre los tres.

El fallo más común es una toolchain detectada en la máquina que ejecuta Bazel. Bazel envía entonces comandos que apuntan a rutas como `/Library/Java/...`, `/opt/homebrew/...` o `~/.cargo/bin/rustc`, y la acción falla en remoto con el error "No such file or directory". Las **Registros** y **Comando** tarjetas de la acción fallida muestran la ruta.

#### Ejecuta Bazel desde Linux o declara la plataforma de ejecución {#remote-execution-platform}

Bazel selecciona las toolchains para la plataforma de ejecución, que por defecto es la máquina que ejecuta Bazel. Desde una máquina Linux x86_64, como un runner de Tuist para Linux, ya coincide con los ejecutores. Desde macOS o una máquina arm64, declara una plataforma Linux x86_64 y regístrala:

```starlark
# BUILD.bazel at the workspace root
platform(
    name = "tuist_linux_x86_64",
    constraint_values = [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
)
```

```bash
# .bazelrc
build --extra_execution_platforms=//:tuist_linux_x86_64
```

No establezcas `exec_properties` en esta plataforma. La configuración pasa las propiedades del ejecutor, incluida su imagen, con `--remote_default_exec_properties`, y Bazel las usa solo para plataformas que no hayan establecido ninguna.

#### C y C++ {#remote-execution-cc}

La toolchain de C++ autoconfigurada de Bazel usa el compilador que encuentra en la máquina que ejecuta Bazel. En una máquina Linux x86_64 con GCC en `/usr/bin`, esto también funciona en remoto, pero una versión diferente del compilador en local y en remoto genera resultados distintos, por lo que los aciertos de caché disminuyen. Una toolchain hermética de LLVM soluciona ambos problemas:

```starlark
# MODULE.bazel
bazel_dep(name = "toolchains_llvm", version = "1.14.0")

llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm")
llvm.toolchain(llvm_version = "19.1.7")
use_repo(llvm, "llvm_toolchain")

register_toolchains("@llvm_toolchain//:all")
```

#### Rust {#remote-execution-rust}

Los ejecutores no tienen `rustc`. `rules_rust` descarga la toolchain de Rust para cada plataforma de ejecución que registra, así que fija una versión y registra sus toolchains:

```starlark
# MODULE.bazel
bazel_dep(name = "rules_rust", version = "0.76.1")

rust = use_extension("@rules_rust//rust:extensions.bzl", "rust")
rust.toolchain(
    edition = "2021",
    versions = ["1.90.0"],
)
use_repo(rust, "rust_toolchains")

register_toolchains("@rust_toolchains//:all")
```

Las compilaciones de Rust de crates grandes pueden necesitar más memoria de la que tiene el ejecutor por defecto. Si una acción falla con un error de falta de memoria, asigna un ejecutor más grande a ese target; consulta [Tamaños de los executors](#executor-sizes).

#### Java y Kotlin {#remote-execution-java}

Los ejecutores no tienen JDK. Por defecto, Bazel compila y ejecuta Java con el JDK instalado en la máquina que ejecuta Bazel (`local_jdk`), el cual no existe en remoto. Usa en su lugar uno de los JDK que Bazel descarga:

```bash
# .bazelrc
build --java_language_version=21
build --java_runtime_version=remotejdk_21
build --tool_java_language_version=21
build --tool_java_runtime_version=remotejdk_21
```

#### Comprueba una compilación antes de activarla para todos {#remote-execution-check}

Ejecuta una compilación completa con ejecución remota y luego la misma compilación de nuevo. La primera compilación muestra si todas las acciones pueden ejecutarse en remoto; la página de una acción fallida muestra el comando y la ruta faltante. La segunda compilación debería ser casi en su totalidad aciertos de caché. Muchos fallos de caché en la segunda compilación significan que algo en las entradas o el entorno de las acciones cambia entre compilaciones, como una herramienta encontrada en la máquina que ejecuta Bazel o una variable de entorno pasada a través de `--action_env`.

### Límites y facturación {#limits-and-billing}

Los límites de una cuenta restringen las vCPU y la memoria que sus acciones remotas consumen a la vez:

| Plan | vCPUs | Memoria |
| --- | --- | --- |
| Air | 8 | 16 GB |
| Pro y Enterprise | 16 para empezar, creciendo hasta 64 | 32 GB para empezar, creciendo hasta 128 GB |

En Pro y Enterprise, los límites aumentan automáticamente cuando las acciones esperan más de unos segundos, como máximo una vez por hora, para que un equipo en crecimiento no tenga que solicitarlo. Si tus compilaciones siguen encolándose con 64 vCPU, [contáctanos](mailto:contact@tuist.dev) con el identificador de tu cuenta y cuántas acciones ejecutan tus compilaciones a la vez.

El tiempo de ejecución remota se factura como el tiempo del runner de Linux, según el tamaño del ejecutor, y comparte los mismos minutos gratuitos mensuales. Una vez que una cuenta Air los haya consumido, sus acciones remotas fallarán hasta el mes siguiente o hasta que actualices; ejecuta setup sin `--remote-execution` para compilar localmente mientras tanto.

### Tamaños de los executors {#executor-sizes}

Las acciones usan 4 GB de memoria y 2 vCPU por defecto. Configura la `tuist-memory-gb` propiedad de ejecución para solicitar una VM más pequeña o más grande:

| `tuist-memory-gb` | Memoria | vCPUs | Disco del workspace |
| --- | --- | --- | --- |
| `2` | 2 GB | 1 | 30 GB |
| `4` (por defecto) | 4 GB | 2 | 30 GB |
| `8` | 8 GB | 4 | 30 GB |
| `16` | 16 GB | 8 | 30 GB |

Por ejemplo, añade esto **después de** la `try-import` línea en `.bazelrc` para solicitar 8 GB por defecto:

```text
build --remote_default_exec_properties=tuist-memory-gb=8
```

Para un target, usa `exec_properties = {"tuist-memory-gb": "8"}` en su regla de Bazel en su lugar. Solo `2`, `4`, `8` y `16` son compatibles. `2` ejecuta el doble de acciones a la vez dentro de los mismos límites, pero los pasos grandes del compilador y del enlazador pueden quedarse sin memoria en él; vuelve a configurar esos targets a `4` o más. Las acciones más grandes consumen proporcionalmente más de los límites de vCPU y memoria asignados a la cuenta, lo que reduce cuántas pueden ejecutarse simultáneamente. Un shape debe ajustarse a ambos límites. El `--jobs` generado usa el shape por defecto; sobrescríbelo si es necesario al solicitar shapes más grandes.

Los ejecutores utilizan actualmente la imagen de Linux amd64 de Tuist. No es posible configurar imágenes de contenedor arbitrarias, otros sistemas operativos y arquitecturas de ejecución, workers de acciones persistentes ni ejecutores propios a través del setup. Vuelve a ejecutar el setup para obtener la imagen y el endpoint actuales. Cuando el entorno de compilación del ejecutor cambia, las acciones remotas fallan y muestran un mensaje que te pide volver a ejecutar `tuist bazel setup --remote-execution`; el CI que ejecuta el setup en cada trabajo obtiene la nueva imagen automáticamente.

### Acciones en ejecución y uso {#running-actions-and-usage}

La página de **Ejecución remota** muestra lo que se está ejecutando ahora y lo que se ha ejecutado:

- **panel de** enumera primero las invocaciones de Bazel en ejecución, actualizadas cada cinco segundos, indicando cuánto tiempo lleva ejecutándose cada una y cuántas de sus acciones remotas están en ejecución o en cola. Una invocación aparece una vez que Kura tiene sus patrones de objetivo y permanece hasta que llega su informe de finalización. Al abrir una se muestran sus **Ejecuciones**: , primero sus acciones remotas que se están ejecutando en una VM o esperando una, y luego las 50 que terminaron más recientemente con su resultado (Passed, Cached, Failed o Error), cada una con su mnemónico, objetivo, tamaño de máquina y duración hasta el momento. Una acción que acaba de terminar se muestra como **Finalizando** durante hasta un minuto hasta que llega su registro. Cada fila abre la página de la acción; mientras la acción se sigue ejecutando, la página muestra su estado, máquina y digest, y carga el registro completo una vez que termina. Las acciones que la pasarela de ejecución ejecuta en una VM preparada de antemano no se listan mientras se ejecutan; aparecen entre las finalizadas. Las invocaciones en ejecución no se muestran mientras buscas o filtras la lista.
- **Análisis** comienza con **Ejecuciones** y **Tiempo total de ejecución** para el período seleccionado, con los cambios desde el período anterior y un gráfico a lo largo del tiempo. El tiempo total de ejecución es cuánto tiempo se ejecutó el ejecutor de cada acción en su VM, incluyendo la obtención de entradas y la subida de salidas, pero sin incluir la espera en cola ni la preparación de la VM. Es el tiempo que la página de **Uso** factura. Los resultados servidos desde la caché no son ejecuciones.

Los mismos datos están disponibles desde `GET /api/projects/{account_handle}/{project_handle}/remote-execution/activity` y `GET /api/projects/{account_handle}/{project_handle}/remote-execution/usage` (opcional `from` y `to`, con un valor predeterminado de los últimos 30 días y abarcando como máximo 366), y desde las `get_remote_execution_activity` y `get_remote_execution_usage` herramientas MCP.

### Tiempos de acciones remotas {#remote-action-timings}

El resto de **Análisis** y las **panel de** tabla cubre las acciones con fases remotas registradas: tiempos de cola y ejecución promedio y p50/p90/p99 con cambios desde el período anterior, gráficos de tendencias y enlaces a los tiempos de fase de cada invocación. Filtra por fecha (hasta 90 días). La tabla de invocaciones muestra el tiempo de ejecución promedio, p50 y p90 de cada invocación. Búscala por comando, objetivo o ID de invocación, filtra por estado, comando, objetivos o número de acciones remotas, y ordena por cualquier columna excepto Invocación. Los filtros de búsqueda y de tabla se aplican solo a la tabla de invocaciones, no al análisis.

Abre la pestaña de **Ejecución remota** para ver sus **Ejecuciones**, , sus acciones remotas ordenadas por duración (la más larga primero) o por hora de inicio: una fila por acción remota con el momento en que comenzó en relación con el perfil, su duración y una barra dividida en tiempos de cola, obtención de entradas, ejecución y subida de salidas, escalada a la acción más larga de la página. Pasa el cursor sobre una barra para ver la duración de cada fase. La tabla utiliza perfiles de Bazel subidos y asocia las fases del servidor solo con una acción inequívoca en el mismo hilo del perfil.

La falta de tiempos significa **No registrado**, , no cero. Los perfiles antiguos, los intervalos de acción faltantes y las fases cortas omitidas por Bazel pueden dejar la tabla vacía incluso cuando se produjo trabajo remoto. Los reintentos registrados se suman dentro de cada acción. Los metadatos del servidor pueden describir un resultado en caché, por lo que estos tiempos no son prueba de una ejecución nueva ni de uso facturable. Las subidas de entradas del cliente y las subidas de salidas ejecutadas localmente se excluyen del tiempo de subida de salidas.

Los mismos datos están disponibles desde el endpoint REST del paso de compilación con `remote_execution=true` y las `list_bazel_build_steps` / `get_bazel_build_step` herramientas de MCP. Los tiempos se conservan durante 90 días junto con los pasos del perfil.

### Inspeccionar una acción remota {#inspect-a-remote-action}

Cuando el ejecutor de Tuist registra una acción, su fila en la **Ejecución remota** enlaza a la página de la acción. **Vista general** muestra el estado y el código de salida, los tiempos de cola, obtención de entradas, ejecución y subida de salidas, si la acción se programó o se ejecutó en un worker alquilado para la invocación, el worker, la memoria, el tiempo de espera y el digest de la acción. Una acción fallida también obtiene una **Errores** tarjeta: errores del compilador reconocidos en su salida de error estándar (formatos de Clang, GCC, Swift, javac, Go y rustc) agrupados por archivo, o su código de salida y el final de su salida de error estándar cuando no se reconoce ninguno. **Registros** muestra la salida estándar seguida de la salida de error estándar en un solo registro con números de línea, resaltando las líneas de error. Al igual que el log de un trabajo de CI, se abre al final y **Cargar líneas anteriores** retrocede. Un registro conserva los primeros 16 KiB de cada flujo; el ejecutor también almacena un flujo más largo completo como artefacto de ejecución, por lo que el registro y la **Errores** tarjeta cubren toda la salida. Un flujo de más de 16 MiB conserva solo sus primeros 16 KiB y los últimos 16 MiB. Un marcador en el registro muestra dónde faltan bytes y por qué: omitidos de un flujo muy largo o no almacenados, por ejemplo, una vez que la copia ha expirado. La **Comando** tarjeta en **Vista general** muestra la línea de comandos, que **Copiar** copia, el directorio de trabajo y las rutas de salida, y las propiedades de entorno y plataforma en secciones contraídas.

Las variables de entorno cuyos nombres contienen `TOKEN`, `SECRET`, `PASSWORD` o `KEY`, y los valores de las flags nombradas de esa manera, se muestran como `****`. Los registros son de mejor esfuerzo: una fila sin enlace significa que ningún registro coincidió con su salida de forma inequívoca, no que la acción se ejecutó localmente. Los registros se conservan durante 90 días. Los endpoints REST `GET /api/projects/{account_handle}/{project_handle}/bazel/invocations/{invocation_id}/remote-actions` y `.../remote-actions/{operation_id}` y las `list_bazel_remote_actions` / `get_bazel_remote_action` herramientas de MCP devuelven los mismos registros; `.../remote-actions/{operation_id}/logs/{stdout|stderr}` y `get_bazel_remote_action_log` leen los registros por rango de bytes. Las copias de registros almacenadas son artefactos de ejecución y expiran con la ventana de artefactos de ejecución del plan.

## Análisis de compilaciones {#build-insights}

Por defecto, `tuist bazel setup` también configura el Build Event Service de Bazel para que los comandos completados aparezcan en el **panel de** Invocaciones. Consulta <.localized_link href="/guides/features/build-insights/bazel">Análisis de compilaciones de Bazel</.localized_link> para ver lo que muestra el panel y cómo adjuntar metadatos personalizados.

Si solo quieres la caché remota y prefieres no enviar el flujo de eventos de compilación, puedes desactivarlo con:

```bash
tuist bazel setup --no-build-insights
```

## Integración continua {#continuous-integration}

Autentica la CI con uno de los métodos de la <.localized_link href="/guides/server/authentication#continuous-integration">guía de autenticación</.localized_link>, luego ejecuta `tuist bazel setup` una vez como parte del paso de checkout para que `.bazelrc.tuist` refleje la región correcta para el runner. Consulta la <.localized_link href="/guides/integrations/continuous-integration">guía de integración continua</.localized_link> para ver ejemplos específicos del proveedor.

## Retención de datos {#data-retention}

Tuist conserva las observaciones de la caché remota durante 90 días. Consulta <.localized_link href="/guides/server/data-retention">retención de datos</.localized_link> para ver la política completa.
