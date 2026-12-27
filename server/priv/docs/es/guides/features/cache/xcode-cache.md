---
{
  "title": "Caché de Xcode",
  "titleTemplate": ":title · Caché · Funcionalidades · Guías · Tuist",
  "description": "Acelera las compilaciones de Xcode en local y en CI con la integración de caché de Xcode de Tuist."
}
---
# Caché de Xcode {#xcode-cache}

Tuist ofrece soporte para la caché de compilación de Xcode, lo que permite a los equipos compartir artefactos de compilación aprovechando las capacidades de caché del sistema de compilación.

La caché de Xcode se introdujo en Xcode 26. También puedes verla referida como la caché de compilación de Xcode; reutiliza artefactos de compilación indexados por sus entradas, y la caché remota de Tuist permite compartir esos artefactos entre máquinas. Para saber cómo se relaciona con DerivedData y la caché de módulos de Clang, consulta <.localized_link href="/references/concepts/build-cache#xcode">¿Qué son las cachés de Xcode?</.localized_link>. Para saber qué parte de una compilación lenta elimina la caché y qué arreglar primero en el proyecto, consulta [Compilaciones lentas](https://tuist.dev/solutions/slow-builds).

> [!TIP]
> **Combínala con la caché de módulos**
>
> La caché de Xcode y la <.localized_link href="/guides/features/cache/module-cache">de la caché de módulos</.localized_link> funcionan en distintos niveles de granularidad y se complementan. La caché de módulos sustituye módulos completos por `.xcframework`s antes de que se ejecute la compilación, mientras que la caché de Xcode reutiliza los resultados de la compilación durante la misma.

> [!TIP]
> **En las máquinas de los desarrolladores, mantén `CompilationCache.noindex` cuando limpies**
>
> Por defecto, el almacén de la caché de compilación se encuentra dentro de `DerivedData`, por lo que borrar `DerivedData` lo elimina junto con los productos de compilación. En una máquina de desarrollador, es preferible borrar solo los productos de compilación: la recompilación entonces se reproduce desde el almacén en disco, sin necesidad de descargar nada.

## Configuración {#setup}

Si aún no tienes una cuenta y un proyecto en Tuist, puedes crear uno ejecutando:

```bash
tuist init
```

Una vez que tengas un `Tuist.swift` que haga referencia a tu `fullHandle`, puedes configurar la caché para tu proyecto ejecutando:

```bash
tuist setup cache
```

Este comando crea un [LaunchAgent](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html) para ejecutar un servicio de caché local al inicio que el [sistema de compilación](https://github.com/swiftlang/swift-build) de Swift utiliza para compartir artefactos de compilación. Ejecútalo inicialmente en tu máquina de desarrollador y como parte de la configuración de cada tarea de CI.

Para configurar la caché en el CI, asegúrate de estar <.localized_link href="/guides/server/authentication#continuous-integration">autenticado</.localized_link>.

### Actualización de los componentes de la caché {#updating-the-cache-components}

El proxy de caché utiliza un lanzador estable en lugar de una ruta fijada a la instalación de Tuist que ejecutó la configuración por última vez. Una vez instalado, `tuist setup cache` y con caché habilitada `tuist generate` avanza un objetivo utilizable a versiones más recientes de Tuist. Por lo tanto, los proyectos fijados a una versión anterior de Tuist no degradan el proxy compartido. La generación solo actualiza un objetivo de lanzador existente: no instala un servicio, autentica, reemplaza el plugin ni reinicia el proxy. Las personalizaciones de plugin, proxy, socket o registro omiten el avance automático.

El proxy en ejecución adopta el nuevo objetivo solo después de al menos 30 segundos sin solicitudes de caché, sin solicitudes ni trabajo en segundo plano en curso y con sus colas de publicación vacías. Entonces sale y launchd inicia la CLI seleccionada, conservando los argumentos del servicio y el entorno de credenciales. Solo el proxy que realmente adopta el objetivo actualiza atómicamente el plugin en disco desde su paquete; la configuración no instala un plugin más nuevo mientras el proxy anterior aún está vaciando sus colas. Si falta el plugin instalado, una configuración explícita en estado inactivo reinicia el proxy seleccionado para reintentar su actualización. Sigue habiendo un único proxy propietario del registro y las colas. Un objetivo no disponible o cargas sin vaciar retrasan el cambio en lugar de interrumpir las solicitudes activas. La actualización de credenciales sigue a la CLI seleccionada incluso antes del cambio, por lo que eliminar una instalación de CLI anterior no deja cargas huérfanas esperando a vaciarse.

Una instalación existente creada antes del lanzador estable necesita una migración explícita. Ejecuta lo siguiente cuando no haya compilaciones en ejecución:

```bash
tuist setup cache
```

Después de esa migración, actualizar Tuist y ejecutar tu `tuist generate` habitual es suficiente para avanzar el proxy y el plugin instalado; no necesitas volver a ejecutar la configuración para cada versión de la CLI. Aún se necesita una configuración explícita para seleccionar un Xcode diferente, incluido un Xcode actualizado en la misma ruta. La configuración puede reemplazar el servicio compartido cuando su configuración cambia, así que espera primero a que terminen todas las compilaciones en la máquina. El proxy admite tanto el protocolo de plugin anterior como el actual, por lo que un plugin compatible ya cargado en Xcode sigue funcionando tras una actualización del proxy. Cierra y vuelve a abrir Xcode por completo para cargar el plugin más nuevo, pero un plugin compatible ya cargado no requiere un reinicio inmediato. Regenera los proyectos cuando una versión cambie la configuración de compilación generada.

Mantén disponible la instalación de Tuist seleccionada: el lanzador la utiliza para el inicio, la configuración y la actualización de credenciales. Las instalaciones anteriores pueden eliminarse una vez que el lanzador haya avanzado. Si el ejecutable seleccionado se eliminó o ya no es ejecutable, `tuist setup cache` puede reparar el objetivo utilizando una instalación disponible, incluso una versión anterior, sin tener que desmontar la caché primero. Los alias estables de los ejecutables se conservan en las actualizaciones del gestor de paquetes; los enlaces simbólicos se resuelven solo al comparar la identidad de la instalación. Al iniciarse, el proxy registra la versión que se lanzó realmente, incluidas las actualizaciones in situ o las reversiones deliberadas, y conserva la versión más alta utilizada para evitar que checkouts antiguos no relacionados cambien una instalación funcional.

CLIs compiladas desde el código fuente sin una versión de release y setups explícitos `TUIST_CAS_PLUGIN_PATH` o `TUIST_CAS_PROXY_PATH` Los setups utilizan una configuración de lanzamiento explícita en lugar de la selección automática de versiones. Vuelve a ejecutar el setup después de recompilar esos componentes. El setup comprueba si están actualizados y desactiva el avance gestionado del objetivo solo cuando su reemplazo está listo.

`tuist teardown cache` detiene el servicio antes de eliminar el objetivo del launcher, conservando el plugin estable para los proyectos existentes. Si la detención del servicio falla, su launcher sigue disponible para reiniciarlo e intentar desmontarlo de nuevo. La generación no puede recrear el servicio después de un desmontaje exitoso.

### Configurar los ajustes de compilación de Xcode {#configure-xcode-build-settings}

Para un proyecto de Xcode existente, copia los ajustes de compilación que imprime `tuist setup cache` en los ajustes de compilación de tu proyecto o en un archivo `.xcconfig` . El comando imprime la configuración de tu cuenta; no genera un archivo de configuración ni edita tu proyecto de Xcode. Mantén `$(inherited)` al extender `OTHER_SWIFT_FLAGS` para que se conserven las demás opciones del compilador.

Los ajustes incluyen:

```
COMPILATION_CACHE_ENABLE_CACHING = YES
COMPILATION_CACHE_ENABLE_PLUGIN = YES
COMPILATION_CACHE_PLUGIN_PATH = $HOME/.local/state/tuist/libtuist_cas_plugin.dylib
COMPILATION_CACHE_REMOTE_SERVICE_PATH = $HOME/.local/state/tuist/cas-proxy.sock
COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES = YES
COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS = YES
OTHER_SWIFT_FLAGS = $(inherited) -cas-plugin-option tuist-instance=your-org/your-project
```

Ten en cuenta que `COMPILATION_CACHE_ENABLE_PLUGIN`, `COMPILATION_CACHE_PLUGIN_PATH`, `COMPILATION_CACHE_REMOTE_SERVICE_PATH`, y `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` deben añadirse como **ajustes de compilación definidos por el usuario** ya que no están expuestos directamente en la interfaz de ajustes de compilación de Xcode.

> [!NOTE]
> **Ruta del plugin**
>
> `libtuist_cas_plugin.dylib` es el plugin de caché de compilación que se incluye con Tuist, junto al `tuist` ejecutable. `tuist setup cache` lo copia en `$HOME/.local/state/tuist/libtuist_cas_plugin.dylib`, y `COMPILATION_CACHE_PLUGIN_PATH` apunta a esa copia. La ruta es la misma en todas las máquinas y no cambia al actualizar Tuist, por lo que puedes hacer commit del ajuste en tu proyecto. El setup y el proxy recién lanzado actualizan la copia desde el bundle de Tuist seleccionado; ejecutar el setup desde un checkout antiguo no degrada un plugin más nuevo.

> [!NOTE]
> **Un socket para cada proyecto**
>
> `tuist setup cache` instala un único proxy de caché por máquina, por lo que todos los proyectos utilizan el mismo `COMPILATION_CACHE_REMOTE_SERVICE_PATH`. El `tuist-instance` opción del plugin es la que identifica el proyecto.
>
> Xcode pasa `OTHER_SWIFT_FLAGS` solo al compilador de Swift, no a las búsquedas de caché que realiza su propio sistema de compilación. Esas búsquedas conocen el proyecto a partir de las opciones del compilador de Swift en la misma compilación. `tuist build`, `tuist test` y `tuist xcodebuild` también pasan el proyecto a ellas directamente. Un proyecto sin código Swift que se compila de otra manera, como un simple `xcodebuild` o la app de Xcode, puede añadir el proyecto después de la ruta del socket: `COMPILATION_CACHE_REMOTE_SERVICE_PATH = $HOME/.local/state/tuist/cas-proxy.sock?tuist-instance=your-org/your-project`. De lo contrario, la primera compilación en una máquina cuyo proxy de caché aún no ha visto el proyecto, como una máquina de CI reiniciada entre trabajos, puede recompilar algunos archivos que ya están en caché.

> [!IMPORTANT]
> **`COMPILATION_CACHE_REMOTE_SERVICE_PATH` es lo que comparte C y Objective-C**
>
> Es fácil interpretar este ajuste como "dónde vive el servicio de caché" y tratarlo como opcional. También es el interruptor que decide si se comparten C, Objective-C, los módulos precompilados y los encabezados precompilados: el sistema de compilación solo ejecuta su caché para ellos cuando se configura un servicio de caché remoto. Si lo omites, seguirás compartiendo las compilaciones de Swift, pero cada archivo C/Objective-C y cada módulo se recompilará en cualquier máquina que no haya compilado el proyecto antes.

> [!NOTE]
> **Búsquedas de caché simultáneas**
>
> `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` ejecuta las búsquedas en la caché remota que el sistema de compilación realiza para cada compilación junto con el resto del build, en lugar de hacerlas de pocas en pocas en los carriles de ejecución del build. Los builds que fallan o restauran muchas compilaciones desde una caché distante terminan antes.

También puedes especificar estos ajustes al ejecutar `xcodebuild` añadiendo los siguientes flags, como por ejemplo:

```
xcodebuild build -project YourProject.xcodeproj -scheme YourScheme \
    COMPILATION_CACHE_ENABLE_CACHING=YES \
    COMPILATION_CACHE_ENABLE_PLUGIN=YES \
    COMPILATION_CACHE_PLUGIN_PATH=$HOME/.local/state/tuist/libtuist_cas_plugin.dylib \
    COMPILATION_CACHE_REMOTE_SERVICE_PATH=$HOME/.local/state/tuist/cas-proxy.sock \
    COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES=YES \
    COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES \
    'OTHER_SWIFT_FLAGS=$(inherited) -cas-plugin-option tuist-instance=your-org/your-project'
```

> [!NOTE]
> **Mapeo de prefijos en Xcode 27 y posterior**
>
> En Xcode 27 y posterior, `tuist setup cache` también imprime `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`, y `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`. Hacen que las claves de la caché de compilación sean independientes de dónde se encuentren el proyecto y `DerivedData` residen. Añádelos como ajustes de compilación definidos por el usuario. Activarlos cambia todas las claves de caché, por lo que el siguiente build volverá a poblar la caché. `tuist generate` los configura por ti cuando `enableCaching` está activado.
>
> El compilador también escribe las rutas mapeadas en los datos de cobertura de código y Xcode no puede resolverlas, por lo que un informe de cobertura omitiría todos los archivos fuente compilados con mapeo de prefijos. Los ajustes impresos, junto con los `TUIST_PREFIX_MAPPING_FOR_COVERAGE_*` desactivan el mapeo de prefijos en los builds que recopilan cobertura de código. `tuist generate` hace lo mismo. Esos builds siguen usando la caché de compilación, pero sus claves de caché dependen del proyecto y `DerivedData` las rutas.
>
> Cuando pasas estos ajustes a `xcodebuild` en la línea de comandos, usa comillas simples para los valores que contengan `$(...)`, como en `OTHER_SWIFT_FLAGS` anterior. De lo contrario, la shell los expandirá a cadenas vacías y el mapeo de prefijos se desactivará:
>
> ```
> xcodebuild build -project YourProject.xcodeproj -scheme YourScheme \
>     'SWIFT_ENABLE_PREFIX_MAPPING=$(TUIST_PREFIX_MAPPING_FOR_COVERAGE_$(CLANG_COVERAGE_MAPPING))' \
>     SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES \
>     'CLANG_ENABLE_PREFIX_MAPPING=$(TUIST_PREFIX_MAPPING_FOR_COVERAGE_$(CLANG_COVERAGE_MAPPING))' \
>     CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_NO=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_YES=NO
> ```

> [!NOTE]
> **Proyectos generados**
>
> No es necesario configurar los ajustes manualmente si tu proyecto está generado por Tuist.
>
> En ese caso, todo lo que necesitas es añadir `enableCaching: true` a tu `Tuist.swift` archivo:
> ```swift
> import ProjectDescription
>
> let tuist = Tuist(
>     fullHandle: "your-org/your-project",
>     project: .tuist(
>         generationOptions: .options(
>             enableCaching: true
>         )
>     )
> )
> ```

### Cobertura con mapeo de prefijos {#coverage-with-prefix-mapping}

Por defecto, los proyectos generados desactivan el mapeo de prefijos para los builds de cobertura para mantener los informes de cobertura de Xcode y `xccov` funcionando. Puedes activarlo para mantener las compilaciones de cobertura compartibles entre diferentes checkouts:

```swift
let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            enableCaching: true,
            coverage: .coverage(prefixMapping: true)
        )
    )
)
```

La `TUIST_COVERAGE_PREFIX_MAPPING` de entorno (`1` o `0`) tiene prioridad sobre `prefixMapping`. Esta opción se aplica en Xcode 27 y posterior y requiere `enableCaching`. La cobertura de `tuist test` admite esta funcionalidad: Tuist mide la ejecución con `llvm-cov`, que lee los archivos fuente con las rutas mapeadas y los vincula de nuevo a los archivos de tu repositorio. El propio informe de cobertura de Xcode y `xccov` pueden seguir omitiendo esos archivos fuente, al igual que una subida que recurre al `xccov` del result bundle porque la `llvm-cov` falló. Mapeado `#filePath` los valores también pueden afectar a los tests que localizan fixtures en relación con los archivos fuente; resuelve los fixtures a través de rutas de checkout de ejecución explícitas en su lugar. Si procesas la cobertura tú mismo, empareja cada binario instrumentado con el de su target `$(TARGET_TEMP_DIR)/compilation-prefix-map.json`, que asigna prefijos virtuales de nuevo a directorios locales. No reutilices el mapa de un target para todos los binarios cuando la asignación por proyecto está habilitada.

Los ajustes de coverage-prefix participan en los hashes de la caché de binarios y de los tests selectivos porque controlan las rutas escritas en los artefactos de cobertura. Cambiar esta opción o establecer `TUIST_COVERAGE_PREFIX_MAPPING` de forma diferente, invalida esos hashes incluso para compilaciones normales. Mantén el valor consistente entre los desarrolladores y los trabajos de CI si deben compartir cachés de binarios y resultados de tests selectivos.

### Depuración de proyectos generados {#debugging-generated-projects}

Los módulos nativos restaurados necesitan información de depuración vinculada, así como acceso a la caché de compilación. Tuist precalienta los módulos de Debug y Release con dSYMs y metadatos de identidad de origen por slice, generando símbolos de depuración incluso para configuraciones que los desactivan (`GCC_GENERATE_DEBUGGING_SYMBOLS`), luego verifica los metadatos frente a las fuentes declaradas por el consumidor antes de reemplazar un target. Los metadatos faltantes o incompatibles mantienen las fuentes de ese target. Generados por script `.generated(...)` las fuentes tienen huellas de declaración en lugar de checksums de contenido verificables, por lo que esos targets se mantienen compilados desde el código fuente y no se publican en la caché de módulos nativos. Los accessors de recursos generados con checksums de contenido reales siguen siendo elegibles. La información de depuración no soportada omite la publicación del target afectado sin bloquear productos no relacionados; la mutación de fuentes y la cancelación aún fallan el precalentamiento. El formato de la caché cambia, por lo que los artefactos precalentados por versiones anteriores necesitan ser precalentados de nuevo.

Para reemplazos verificados, Tuist prepara reubicaciones de fuentes en plists de UUID de dSYM propiedad del consumidor y enlaza acompañantes solo de depuración para código estático en caché. No reescribe binarios en caché ni instala rutas de fuentes del productor en el mapa de fuentes global persistente de LLDB. Los inicializadores explícitos del depurador y los ajustes del cargador de módulos siguen siendo autoritativos. En CI (cuando `CI` o `JENKINS_URL` está configurado), la pre-acción del scheme que hace esto sale sin cambios, porque ningún depurador se adjunta a los tests allí. Los símbolos de depuración y la reubicación de fuentes no reparan el acceso a archivos en tiempo de ejecución relativo a las fuentes ni los informes de cobertura nativos de Xcode; la selección de variantes de cobertura y la exportación de LLVM siguen siendo funcionalidades separadas.

Con `enableCaching: true`, Tuist configura los mapas de fuentes de LLDB para las acciones Run y Test. Cuando una acción tiene un inicializador personalizado de LLDB, Tuist escribe su mapa de fuentes resuelto primero, luego carga el inicializador personalizado para que pueda extender o anular el mapa. De lo contrario, carga `~/.lldbinit-Xcode` si el archivo existe, recurriendo a `~/.lldbinit`, antes de reemplazar el mapa de fuentes. Carga solo un archivo home, restaurando la configuración del depurador por usuario sin cargarlo dos veces. El reemplazo elimina las asignaciones obsoletas de ejecuciones anteriores y tiene prioridad sobre los mapas de fuentes del archivo home; pon las entradas del mapa de fuentes que deban sobrevivir en el inicializador personalizado de la acción. Se conservan otros ajustes del archivo home. Las rutas de búsqueda de módulos específicas de la caché de Tuist, los ajustes del cargador y las flags de Clang se aplican después y tienen prioridad sobre los valores del usuario para esos ajustes. Los errores del archivo home siguen siendo visibles sin detener la carga de comandos posteriores, y los comandos no se muestran en pantalla. Esta preservación del inicializador también se aplica cuando Tuist configura la depuración para binarios restaurados desde la caché de módulos, incluso sin `enableCaching` y en versiones anteriores de Xcode.

En Xcode 27 y posterior, los proyectos generados dejan las asignaciones de prefijos por proyecto de Xcode (`SWIFT_ENABLE_PROJECT_PREFIX_MAPPING` y `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`) desactivadas a menos que un proyecto las configure. Sus prefijos, como `/^src`, nombran un directorio diferente en cada proyecto, y LLDB los resuelve solo frente al proyecto del target depurado. Las fuentes se registran bajo prefijos globales del workspace en su lugar: `/^root` para el directorio raíz de Tuist, `/^spm` para el directorio scratch del paquete de Swift, y `/^intermediates` y `/^products` para los resultados de compilación. Cada uno nombra el mismo directorio en cada proyecto, por lo que los breakpoints se resuelven en fuentes de cualquier proyecto en el workspace.

Las rutas fuera de la raíz de Tuist no se asignan. Las claves de caché de un proyecto fuera de la raíz dependen de dónde se haya hecho checkout, por lo que otros checkouts y máquinas no aprovechan la caché para él. Para mantener sus claves independientes de la ubicación del checkout, activa las asignaciones por proyecto en el manifiesto de ese proyecto:

```swift
let checkoutIndependentSettings = Settings.settings(base: [
    "SWIFT_ENABLE_PROJECT_PREFIX_MAPPING": "YES",
    "CLANG_ENABLE_PROJECT_PREFIX_MAPPING": "YES",
])
```

Pasa estos ajustes a ese `Project`. Cuando depuras un target de otro proyecto, LLDB no puede encontrar las fuentes de ese proyecto. Los ajustes project-base del manifiesto tienen prioridad sobre los valores de xcconfig a nivel de proyecto, así que configúralos en el propio manifiesto.

Cambiar estos ajustes cambia las claves de la caché de compilación, los hashes de la caché de binarios y los hashes de los tests selectivos, por lo que esas cachés necesitan ser precalentadas de nuevo. Mantén la elección consistente en todo tu equipo.

### Política de subida de caché {#cache-upload-policy}

Por defecto, el servicio de caché descarga y sube artefactos a la caché remota. Puedes controlar esto con la `xcodeCache` en tu `Tuist.swift` para habilitar el modo de solo lectura, donde los artefactos se descargan pero nunca se suben:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        upload: false
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

Un patrón común es subir artefactos solo desde CI, donde las compilaciones son reproducibles, mientras se mantienen los entornos locales en solo lectura. Puedes lograr esto usando `Environment.isCI`, que comprueba si la `CI` está configurada por la mayoría de los proveedores de CI:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        upload: Environment.isCI
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

Con esta configuración, las compilaciones locales se benefician de los artefactos en caché sin subir nada, mientras que las compilaciones de CI pueblan la caché para el resto del equipo.

La política de subida se registra por proyecto en la máquina que ejecuta `tuist setup cache`. Para cambiarla, actualiza `upload` y ejecuta `tuist setup cache` de nuevo, y `tuist generate` también si Tuist genera tu proyecto. Las subidas posteriores siguen la nueva política sin necesidad de reiniciar la caché en esa máquina. Los trabajos para el mismo proyecto que se ejecutan en una máquina al mismo tiempo comparten su política, por lo que el más reciente `tuist setup cache` lo decide para todos ellos.

### Límite de tamaño del almacén {#store-size-limit}

Un almacén de caché de compilación crece con cada compilación. Para limitar el tamaño de los almacenes del proyecto, configura `storeSizeLimit` en tu `Tuist.swift` archivo:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        storeSizeLimit: .gigabytes(20)
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

Tuist revisa cada uno de los almacenes del proyecto cuando se inicia su proxy de caché, antes de que cualquier compilación los use, y cada 10 minutos mientras no hay ninguna compilación en ejecución. `tuist setup cache` inicia el proxy si no está en ejecución, por lo que un trabajo de CI que se ejecuta `tuist setup cache` antes de sus compilaciones y `tuist teardown cache` después de ellas limita los almacenes de un runner de larga duración al inicio de cada trabajo. Elimina los resultados en caché más antiguos de un almacén una vez que las compilaciones más recientes han escrito aproximadamente la mitad del límite, de modo que el almacén se estabiliza en torno al límite. Un almacén puede ser mayor que el límite mientras se ejecutan las compilaciones, y un almacén que ya era más grande cuando configuraste el límite se reduce una vez que las nuevas compilaciones han escrito esa cantidad. Cuando varios proyectos usan el mismo almacén, como ocurre con su ubicación por defecto, se aplica el menor de sus límites. El límite se aplica en cada máquina donde ejecutes `tuist setup cache`, por lo que debes ejecutarlo de nuevo después de cambiar el límite. Un proxy de caché que ya está en ejecución continúa ejecutándose y aplica el nuevo límite en su siguiente revisión.

### Hashes de la caché de módulos {#module-cache-hashes}

Los ajustes de la caché de compilación no forman parte de <.localized_link href="/guides/features/projects/hashing">los hashes de la caché de módulos</.localized_link>. Tuist excluye cada `COMPILATION_CACHE_*` ajuste de compilación, y cada `-cas-plugin-option` flag con su valor del hash. Activar `enableCaching` o desactivar la caché, o cambiar la política de subida, mantiene los hashes de tus targets, por lo que los <.localized_link href="/guides/features/cache/module-cache">de la caché de módulos</.localized_link> que ya has precalentado sigan siendo válidos. Puedes comparar compilaciones con y sin la caché de Xcode frente a la misma caché de módulos.

> [!NOTE]
> **Los ajustes de mapeo de prefijos se incluyen en el hash**
>
> En Xcode 27 y posterior, `enableCaching: true` también establece `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`, `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`, y los `TUIST_PREFIX_MAPPING_FOR_COVERAGE_*` ajustes. Estos ajustes forman parte de los hashes de la caché de módulos, por lo que en Xcode 27 y posterior, activar `enableCaching` o desactivar la caché cambia los hashes de tus targets.

### Reutilización de partes de resultados grandes {#reusing-parts-of-large-outputs}

Cuando el servidor lo soporta, la caché de Xcode transfiere los resultados grandes en fragmentos y solo envía o descarga los fragmentos que han cambiado desde una versión anterior. Los fragmentos se guardan en una pequeña caché local, independiente de `DerivedData`, por lo que sobreviven a la limpieza de la caché de compilación. Los resultados pequeños, los servidores antiguos y los clientes antiguos utilizan transferencias normales de resultados completos.

Esto reduce la cantidad de datos descargados y subidos, no la cantidad de código recompilado. Una máquina sin caché local y sin fragmentos coincidentes sigue descargando el resultado completo.

### Integración continua {#continuous-integration}

Para habilitar la caché en tu entorno de CI, debes ejecutar el mismo comando que en los entornos locales: `tuist setup cache`.

Si el job selecciona una versión de Xcode, mediante `xcode-select` o `DEVELOPER_DIR`, hazlo antes de `tuist setup cache`. Xcode 26 y Xcode 27 almacenan los resultados de la compilación en formatos distintos y, si no se respeta este orden, algunas versiones de Tuist no obtienen aciertos de caché remota ni realizan subidas.

Para la autenticación, puedes usar <.localized_link href="/guides/server/authentication#oidc-tokens">autenticación OIDC</.localized_link> (recomendada para proveedores de CI compatibles) o un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> a través de la `TUIST_TOKEN` variable de entorno.

Un flujo de trabajo de ejemplo para GitHub Actions que usa autenticación OIDC:
```yaml
name: Build

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist auth login
      - run: tuist setup cache
      - # Your build steps
```

Consulta la <.localized_link href="/guides/integrations/continuous-integration">guía de integración continua</.localized_link> para ver más ejemplos, incluida la autenticación basada en tokens y otras plataformas de CI como Xcode Cloud, CircleCI, Bitrise y Codemagic.

#### Runners que mantienen su estado entre trabajos {#persistent-runners}

Cuando un trabajo se autentica con `TUIST_TOKEN` (o el obsoleto `TUIST_CONFIG_TOKEN`), el servicio de caché que inicia `tuist setup cache` guarda ese token en su configuración de LaunchAgent y en su entorno. Mientras el servicio se ejecuta, cualquier trabajo que se ejecute con el mismo usuario de macOS puede leerlo. Los runners que se descartan después de cada trabajo, como los runners de Tuist y los alojados en GitHub, no se ven afectados.

**En los runners autoalojados de GitHub Actions**, a partir de Tuist 4.222.0, el servicio se detiene por sí solo cuando termina el trabajo, incluso si el trabajo falla o se cancela. Elimina su LaunchAgent en cuestión de segundos, dedica hasta dos minutos a finalizar las subidas pendientes y luego sale. Hasta que sale, el token sigue en su entorno. Cuando varios trabajos comparten el servicio, se detiene después del último que ejecutó `tuist setup cache`. Un usuario de macOS tiene un único servicio de caché, por lo que un trabajo que configura la caché con un token también reemplaza y luego detiene un servicio que tú u otro trabajo configuraron anteriormente para el mismo usuario.

> [!WARNING]
> **Ejecuta `tuist setup cache` en cada trabajo**
>
> Si ejecutaste `tuist setup cache` una vez con un token en un trabajo y dependías del servicio en trabajos posteriores, esos trabajos ahora se compilan solo con su caché local. Añade `tuist setup cache` a cada trabajo que utilice la caché. Para mantener el servicio en ejecución después del trabajo en su lugar, pasa `--keep-running` o establece `TUIST_SETUP_CACHE_KEEP_RUNNING=1` en cada trabajo que ejecute `tuist setup cache` con un token. El token seguirá siendo legible por los trabajos posteriores hasta que ejecutes `tuist teardown cache`.

**En otros proveedores de CI y con versiones anteriores de Tuist**, el servicio sigue ejecutándose después del trabajo. En un Mac autoalojado que ejecuta más de un trabajo, deténlo al final de cada trabajo que establezca el token, con un paso que también se ejecute tras un fallo. Por ejemplo, en GitHub Actions:

```yaml
      - run: tuist setup cache
      - # Your build steps
      - if: always()
        run: tuist teardown cache
```

`tuist teardown cache` detiene el servicio y elimina su LaunchAgent, y no necesita el token. No espera a que terminen las subidas en curso, y deja otras compilaciones en ejecución del mismo usuario de macOS solo con su caché local. Si la máquina se detiene antes de que se ejecute el paso, el token permanece en ella hasta que ejecutes `tuist teardown cache` allí. Lo mismo se aplica a las máquinas que ya han ejecutado dichos trabajos sin este paso.

En ambos casos, las subidas que no terminan permanecen en el disco y se envían después del siguiente `tuist setup cache` en esa máquina, a menos que se elimine el almacén de caché de compilación o haya pasado más de una hora.

Si un Mac ejecuta varios trabajos al mismo tiempo, asigna a cada runner su propio usuario de macOS. No ejecutes trabajos en los que no confíes, como las pull requests de forks, con el mismo usuario de macOS que los trabajos que tienen secretos. Usa para ellos un runner que se descarte después de cada trabajo. Si ya se han ejecutado trabajos no confiables en dicha máquina, revoca el token y crea uno nuevo.

Siempre que tu proveedor de CI lo admita, prefiere la <.localized_link href="/guides/server/authentication#oidc-tokens">autenticación OIDC</.localized_link>. Sus sesiones también se almacenan en la máquina, pero caducan en una hora. Otorga a los tokens de cuenta solo los ámbitos y proyectos que necesita el trabajo, y una fecha de caducidad.

### Almacén de caché de compilación en CI {#compilation-cache-store-on-ci}

El almacén de caché de compilación es el directorio local donde Xcode guarda los resultados de la compilación. La `COMPILATION_CACHE_CAS_PATH` configuración de compilación establece su ubicación, que por defecto es `CompilationCache.noindex` dentro de `DerivedData`.

#### Almacén con estado {#stateful-store}

Para mantener un almacén entre compilaciones, apunta `COMPILATION_CACHE_CAS_PATH` (y `TUIST_COMPILATION_CACHE_CAS_PATH` para `tuist cache`) a una ruta persistente y limita su tamaño con un [límite de tamaño del almacén](#store-size-limit).

## Solución de problemas {#troubleshooting}

### Las compilaciones advierten que el proxy de caché de Xcode falló {#cas-proxy-failed}

Si una compilación muestra una advertencia como la siguiente, que Xcode prefija con `CAS error:` o `CAS operation failed:` según qué compilación encontró el fallo primero:

```
warning: CAS error: The Tuist Xcode cache proxy at /Users/you/.local/state/tuist/cas-proxy.sock failed (proxy connect: No such file or directory (os error 2)). Compilations that needed it used the local cache only, without remote cache hits. Their uploads are kept on disk and sent once the proxy is reachable again. Run `tuist setup cache` if the proxy is not running.
```

entonces la caché de compilación no pudo alcanzar el proxy de caché local que `tuist setup cache` instala. La compilación aún tiene éxito, pero las compilaciones afectadas no obtienen aciertos de caché remota, por lo que se ejecuta como una compilación con una caché vacía. Las subidas se mantienen en el disco y se envían una vez que el proxy vuelve a gestionar peticiones: más tarde en la misma compilación si vuelve a tiempo, o durante la siguiente compilación en la misma máquina. Una máquina de CI que se descarta después del trabajo las pierde. La advertencia aparece una vez por compilación, en el navegador de incidencias de Xcode y en la `xcodebuild` salida.

Para comprobar si el proxy se está ejecutando, busca un proceso escuchando en el socket mencionado en la advertencia:

```bash
lsof ~/.local/state/tuist/cas-proxy.sock
```

Si el comando no imprime nada, ejecuta `tuist setup cache` para iniciar el proxy de nuevo. En CI, ejecuta `tuist setup cache` antes de cualquier `xcodebuild` invocación en cada trabajo.

### Las compilaciones son extremadamente lentas y emiten `CAS error: deadlineExceeded` advertencias {#cas-deadline-exceeded}

Si tus compilaciones tardan mucho más de lo esperado y el registro de compilación de Xcode está lleno de advertencias como:

```
Warning: CAS error: deadlineExceeded(connectionError: Optional(connect(descriptor:addr:size:): No such file or directory (errno: 2)))
note: cache key query failed
```

o:

```
Warning: CAS error: deadlineExceeded(connectionError: Optional(connect(descriptor:addr:size:): Connection refused (errno: 61)))
```

entonces `COMPILATION_CACHE_REMOTE_SERVICE_PATH` apunta a un socket en el que nada escucha, normalmente el socket por proyecto (`~/.local/state/tuist/<org>_<project>.sock`) que configuraban versiones anteriores de Tuist. Tuist ya no sirve ese socket. Xcode reintenta la conexión en cada petición de caché de compilación en lugar de fallar rápidamente, lo que puede hacer que una compilación tarde una hora o más, y Tuist no puede cambiar ese comportamiento.

Para solucionarlo:

- **Proyectos generados**: ejecuta `tuist generate` de nuevo.
- **Otros proyectos**: reemplaza las `COMPILATION_CACHE_*` configuraciones de compilación con las `tuist setup cache` imprime, como se describe en [Configurar los ajustes de compilación de Xcode](#configure-xcode-build-settings).

Si no estás usando la caché de Xcode, elimina los `COMPILATION_CACHE_*` ajustes de compilación en su lugar y ejecuta `tuist teardown cache`.

### `uploaded CAS output` aparece localmente aunque las subidas estén deshabilitadas {#uploaded-cas-output-with-upload-disabled}

Cuando `xcodeCache: .xcodeCache(upload: false)` (o `upload: Environment.isCI` en una máquina que no es de CI) está configurado, es posible que aún veas `note: uploaded CAS output ...` en el registro de compilación. `xcodebuild` no tiene forma de omitir esas llamadas, por lo que Tuist sigue recibiéndolas, pero no publica nada en el servidor de Tuist. Las métricas del panel tienen esto en cuenta, por lo que no se reporta tráfico de subida espurio.

## Relacionado {#related}

Explorar [Caché compartida de Tuist](https://tuist.dev/cache) para ver cómo los equipos de ingeniería y los agentes de programación reutilizan los artefactos de compilación.
