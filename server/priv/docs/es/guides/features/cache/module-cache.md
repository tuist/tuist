---
{
  "title": "Caché de módulos",
  "titleTemplate": ":title · Caché · Funcionalidades · Guías · Tuist",
  "description": "Almacena en caché binarios compilados y compártelos con tu equipo mediante Tuist Module Cache."
}
---

# Caché de módulos {#module-cache}

> [!IMPORTANT]
> **Requisitos**
>
> - Un <.localized_link href="/guides/features/projects">proyecto generado</.localized_link>. La caché de módulos lee el grafo del proyecto que Tuist mantiene en segundo plano `Project.swift` para calcular el hash de los targets y sustituir sus binarios.

Tuist Module Cache ofrece una forma potente de optimizar los tiempos de compilación almacenando en caché tus módulos como binarios (`.xcframework`s) y compartiéndolos en distintos entornos. Esta funcionalidad te permite aprovechar binarios generados previamente, reduciendo la necesidad de compilaciones repetidas y acelerando el proceso de desarrollo. Para saber qué parte de una compilación lenta elimina la caché, consulta [Compilaciones lentas](https://tuist.dev/solutions/slow-builds).

> [!TIP]
> **Combínala con la caché de Xcode**
>
> La caché de módulos y la <.localized_link href="/guides/features/cache/xcode-cache">caché de Xcode</.localized_link> son complementarias porque trabajan en distintos niveles de granularidad. La caché de módulos sustituye módulos completos con `.xcframework`s precompilados antes de que se ejecute la compilación, mientras que la caché de Xcode reutiliza los resultados de la compilación durante la misma.
>
> Los ajustes de la caché de compilación no forman parte de los hashes de la caché de módulos, por lo que activar o desactivar la caché de Xcode mantiene los binarios que ya has preparado. En Xcode 27 y posteriores, los ajustes de mapeo de prefijos que la acompañan se incluyen en el hash. Consulta <.localized_link href="/guides/features/cache/xcode-cache#module-cache-hashes">hashes de la caché de módulos</.localized_link>.

## Preparación {#warming}

Tuist <.localized_link href="/guides/features/projects/hashing">utiliza de forma eficiente los hashes</.localized_link> para cada target en el grafo de dependencias para detectar cambios. Utilizando estos datos, compila y asigna identificadores únicos a los binarios derivados de estos targets. En el momento de la generación del grafo, Tuist sustituye sin problemas los targets originales por sus versiones binarias correspondientes.

Esta operación, conocida como *"preparación",* genera binarios para uso local o para compartir con compañeros y entornos de CI a través de Tuist. El proceso de preparar la caché es sencillo y se puede iniciar con un comando simple:

```bash
tuist cache
```

El comando reutiliza binarios para acelerar el proceso.

Si un binario no se puede subir, el comando aun así sube el resto, luego sale con un estado distinto de cero y lista los targets que no se subieron. Ejecuta `tuist cache` de nuevo para reintentarlo: comprueba los binarios que encuentra en la caché local y sube los que la caché remota no tiene, por lo que no necesitas limpiar la caché local primero. Pasa `--no-upload` para almacenar los binarios solo en la caché local.

### Uso de un wrapper de xcodebuild {#xcodebuild-wrapper}

Si la compilación de tu app usa un wrapper para seleccionar un toolchain personalizado, establece `TUIST_XCODEBUILD_PATH` con la ruta absoluta del mismo ejecutable al calentar la caché:

```bash
TUIST_XCODEBUILD_PATH="$PWD/scripts/custom xcodebuild" tuist cache
```

Tuist ejecuta el wrapper directamente. Pasa todos los argumentos a `xcodebuild` con `"$@"`. Cambiar solo el wrapper no invalida los binarios existentes en caché.

### Selección de destino {#destination-selection}

Usa `--destination simulator` o `--destination device` para almacenar en caché, generar y ejecutar tests para un destino:

```bash
tuist cache --destination simulator
tuist generate --destination simulator
tuist test --destination simulator

tuist cache --destination device
tuist generate --destination device
tuist test --destination device -- -destination 'platform=iOS,id=DEVICE_IDENTIFIER'
```

El valor predeterminado es `all`, que conserva todos los destinos admitidos por tus targets, incluido Mac Catalyst. Una `tuist cache` posterior reutiliza los slices en caché y compila solo los SDK que faltan. La generación normal conserva las fuentes de un módulo si falta algún slice requerido.

La generación restringida limita los targets de origen al destino seleccionado y conserva los targets nativos de macOS, incluidas las macros. Ningún modo restringido incluye Mac Catalyst. Regenera con `--destination all` para restaurar todos los destinos.

`tuist test --destination` utiliza y descarga solo los slices del destino seleccionado, por lo que una ejecución de tests en el simulador puede usar binarios de una preparación solo para simulador o una preparación completa. Falla cuando el destino pasado a `xcodebuild` después `--` no coincide, y `--destination device` requiere un dispositivo `-destination`. Los hashes de los tests selectivos no dependen del destino, por lo que las ejecuciones con diferentes `--destination` valores comparten los resultados de los tests.

La caché por slices admite iOS y macOS. Un slice que compila menos arquitecturas que el conjunto estándar del SDK, como un slice de simulador solo para arm64 de `EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`, se almacena en caché bajo sus arquitecturas y solo lo usan compilaciones cuyos ajustes excluyan las mismas arquitecturas. Tuist lee estos ajustes en las build settings y archivos xcconfig del proyecto y los targets, y en `XCODE_XCCONFIG_FILE`. Los ajustes de arquitectura que no puede evaluar, como los valores que hacen referencia a otras build settings, mantienen la caché de artefactos completos, al igual que otras plataformas y productos no compatibles. La caché de módulos heredada siempre descarga artefactos completos y requiere `--destination all` al calentar.

### Admisión de subidas remotas {#remote-upload-admission}

La caché de módulos moderna usa REAPI. Cuando una caché ocupada rechaza temporalmente una subida con `RESOURCE_EXHAUSTED`, Tuist hace backoff con jitter, respeta los `google.rpc.RetryInfo` retrasos mínimos y reintenta dentro de un presupuesto de espera limitado. La admisión de subidas permite como máximo seis reintentos por llamada. Cada operación de subida de blob comparte un presupuesto de backoff acumulativo de 60 segundos entre sus comprobaciones de presencia, subidas por lotes y escrituras en streaming; las esperas simultáneas consumen el presupuesto, por lo que los rechazos repetidos no otorgan a cada blob en cola otro minuto de reintentos. Las transferencias exitosas no consumen este presupuesto y no se cancelan cuando se agota. La publicación de resultados de acciones tiene su propio presupuesto limitado. El retraso exponencial comienza en un segundo y crece hasta 30 segundos antes de aplicar el jitter proporcional. Si el retraso requerido por el servidor supera el presupuesto restante, Tuist falla en lugar de reintentar antes de lo indicado. La cancelación interrumpe el backoff, y las lecturas de caché conservan reintentos cortos para que la sobrecarga no detenga la generación.

Estos valores predeterminados también ayudan a las versiones antiguas de Kura sin sugerencias de reintentos. Los reintentos más largos absorben la contención temporal, no la sobrecarga sostenida: reduce el [límite de concurrencia de la caché](#cache-concurrency-limit) en los trabajos de calentamiento o aumenta la capacidad del servidor si los rechazos persisten. Consulta [Dimensionamiento de subidas de Kura](https://github.com/tuist/tuist/blob/main/kura/README.md#upload-admission-and-sizing) para obtener estimaciones de memoria de los pods y métricas de admisión.

### Selección de configuración {#configuration-selection}

Al calentar la caché sin pasar `--configuration`, Tuist selecciona la configuración de compilación a usar en el siguiente orden:

1. La [`defaultConfiguration`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist/generationoptions/defaultconfiguration) establecida en el `Project.Options.generationOptions`, si la hay.
2. De lo contrario, la primera configuración de compilación de la variante `debug`, ordenada alfabéticamente por nombre.

Para calentar la caché para una configuración específica, pásala explícitamente:

```bash
tuist cache --configuration Release
```

## Uso {#usage}

Por defecto, cuando los comandos de Tuist necesitan generar el proyecto, sustituyen automáticamente las dependencias por sus equivalentes binarios de la caché, si están disponibles. Además, si especificas una lista de targets en los que centrarte, Tuist también reemplazará cualquier target dependiente por sus binarios en caché, siempre que estén disponibles. Para quienes prefieran un enfoque diferente, existe la opción de desactivar este comportamiento por completo mediante un flag específico:

::: code-group
```bash [Project generation]
tuist generate # Only dependencies
tuist generate Search # Dependencies + Search dependencies
tuist generate Search Settings # Dependencies, and Search and Settings dependencies
tuist generate --cache-profile none # No cache at all
```

```bash [Testing]
tuist test
```
<!-- -->
:::

> [!WARNING]
> Binary caching es una funcionalidad diseñada para flujos de trabajo de desarrollo, como ejecutar la app en un simulador o dispositivo, o ejecutar tests. No está pensada para compilaciones de release. Al archivar la app, genera un proyecto con las fuentes usando `--cache-profile none`.

## Perfiles de caché {#cache-profiles}

Tuist admite perfiles de caché para controlar con qué agresividad se reemplazan los targets por binarios en caché al generar proyectos.

- Integrados:
  - `only-external`: reemplaza solo las dependencias externas (predeterminado del sistema)
  - `all-possible`: reemplaza tantos targets como sea posible (incluyendo targets internos)
  - `none`: nunca reemplaza por binarios en caché

Selecciona un perfil con `--cache-profile` en `tuist generate`:

```bash
# Built-in profiles
tuist generate --cache-profile all-possible

# Custom profiles (defined in Tuist Config)
tuist generate --cache-profile development

# Use config default (no flag)
tuist generate

# Focus on specific targets (implies all-possible)
tuist generate MyModule AnotherTarget

# Disable binary replacement entirely
tuist generate --cache-profile none
```

> [!NOTE]
> **Flag obsoleto**
>
> La `--no-binary-cache` flag está obsoleto. Usa `--cache-profile none` en su lugar. El flag obsoleto sigue funcionando para mantener la compatibilidad con versiones anteriores.

Precedencia al resolver el comportamiento efectivo (de mayor a menor):

1. `--cache-profile none`
2. Foco del target (pasar targets a `generate`) → perfil `all-possible`
3. `--cache-profile <value>`
4. Configuración por defecto (si está definida)
5. Sistema por defecto (`only-external`)

## Productos soportados {#supported-products}

Solo los siguientes productos de target son cacheables por Tuist:

- Frameworks (estáticos y dinámicos), incluidos los frameworks de soporte para tests que dependen de [XCTest](https://developer.apple.com/documentation/xctest) o Swift Testing
- Librerías (estáticas y dinámicas), incluidas las librerías de soporte para tests que dependen de XCTest o Swift Testing
- Bundles
- Swift Macros

Los test bundles siguen excluidos de la caché de módulos. Esto significa que `unitTests` y `uiTests` targets no se cachean como binarios, pero los targets regulares de framework y librería de los que dependen los tests sí pueden cachearse incluso cuando enlazan XCTest o Swift Testing.

Las librerías cacheadas `.xcframework` conservan los metadatos necesarios para que los proyectos generados las importen, incluidos los módulos de Swift y las cabeceras públicas de C/Objective-C cuando el target fuente declara cabeceras públicas.

> [!NOTE]
> **Dependencias upstream**
>
> Cuando un target no es cacheable, hace que los targets upstream tampoco lo sean. Por ejemplo, si tienes el grafo de dependencias `A > B`, donde A depende de B, si B no es cacheable, A tampoco lo será.

## Analíticas {#analytics}

Abre **Module Cache → Modules** en el dashboard de tu proyecto para encontrar módulos con fallos de caché frecuentes. Selecciona el entorno que quieres mejorar, como **CI**, y un rango de fechas. El resumen muestra los aciertos de caché, los fallos y los módulos con fallos; al abrir un módulo se muestra su historial y el motivo asignado a cada observación.

La **Fallos** desplegable selecciona un recuento y una explicación para un motivo. El gráfico muestra la distribución de los cuatro motivos. En la página de un módulo, usa el **Motivo** del historial para inspeccionar las ocurrencias individuales. Pasa el cursor sobre una insignia de motivo, o enfócala con el teclado, para ver su definición.

### Motivos de fallo {#miss-reasons}

| Motivo | Qué significa |
| --- | --- |
| **Cambiado** | Los inputs comparados del propio módulo han cambiado. Estos incluyen los hashes de archivos, las configuraciones de compilación, la configuración resuelta y el identificador del compilador. Una edición de código fuente es solo una posible causa. |
| **Upstream** | Los inputs comparados del propio módulo se mantuvieron igual, pero el hash de sus dependencias o paquetes externos cambió. Los archivos de código fuente del módulo pueden permanecer intactos. |
| **Frío** | No hay una observación anterior del módulo con la que comparar, o los inputs reportados no explican el fallo de caché y no hay evidencia cualificada de disponibilidad remota anterior. Frío no demuestra que el módulo nunca haya estado en caché. |
| **Evictado** | La clave de caché exacta tenía previamente un acierto de caché remoto en el mismo proyecto en el mismo endpoint de caché registrado, pero ahora es un fallo de caché. |

Para los fallos de caché etiquetados como **Evictado**, , el artefacto se descargó previamente de la caché remota, pero no se pudo reutilizar esta vez. La expulsión es la causa más probable, aunque los fallos de acceso o descarga también pueden explicar el fallo de caché. Tuist solo asigna esta etiqueta cuando encuentra un acierto de caché remoto anterior; los fallos de caché previos y los aciertos locales no son suficientes.

Por ejemplo:

| Escenario | Clasificación |
| --- | --- |
| Un módulo tiene un fallo de caché sin observación anterior ni acierto remoto cualificado | Frío |
| A cambia; B depende de A y C depende de B; las tres claves cambian | A es Cambiado; B y C son Upstream |
| La versión del compilador cambia después del calentamiento, con fuentes y configuraciones sin cambios | Los fallos de caché afectados son Cambiados cuando ambas observaciones reportan los inputs del compilador |
| Se descargó remotamente una clave exacta, y luego falla después de que su artefacto es evictado | Evictado, cuando el acierto anterior califica como evidencia |
| Una clave falla repetidamente y nunca se calentó con éxito | Puede permanecer Frío |

Las razones describen observaciones; no son etiquetas permanentes adjuntas a una clave. Por ejemplo, el primer fallo de caché después de una actualización del compilador puede ser Cambiado, mientras que un fallo posterior para esa nueva clave puede ser Frío si nunca se observó como disponible remotamente.

### Mejorar la tasa de aciertos de caché {#improving-cache-hit-rate}

1. **Elige una línea base consistente.** Comienza con CI y un rango de fechas representativo. Ordena los módulos por fallos de caché, luego considera sus tasas de aciertos, dependientes y coste de compilación. Corregir una dependencia con fallos frecuentes y costosa puede ahorrar más tiempo que mejorar la tasa de aciertos de un módulo pequeño. Compara el mismo entorno y cargas de trabajo similares después de realizar un cambio.
2. **Investiga los fallos de caché Cambiados.** Abre las ejecuciones relevantes y compara sus claves completas e inputs reportados. Alinea los trabajos de calentamiento y consumo en la versión de Xcode/compilador, configuración y destinos previstos. Vuelve a calentar después de cambios intencionales. Si archivos generados volátiles o configuraciones dependientes del entorno invalidan módulos que por lo demás son estables, investiga esos inputs. Mantén en el hash los inputs que afectan a la compatibilidad binaria.
3. **Sigue los fallos de caché Upstream hasta la dependencia cambiada.** Inspecciona su historial para encontrar el cambio directo. Calentar las claves resultantes puede restaurar la reutilización. Si una implementación que cambia con frecuencia invalida muchos dependientes costosos, considera módulos más pequeños o interfaces estables como se describe en [Eficiencia](#efficiency).
4. **Verifica la cobertura de calentamiento para los fallos de caché Fríos.** Verifica que el calentamiento seleccione los módulos requeridos, use la configuración y el entorno del trabajo de consumo, y suba los artefactos con éxito. Revisa las claves completas utilizadas por los trabajos de CI reales. Si el calentamiento y el consumo solicitan claves diferentes, inspecciona los inputs de hashing antes de asumir que la caché fue evictada. Los fallos de caché repetidos sin una subida exitosa anterior son posibles incluso cuando los archivos fuente del módulo no han cambiado.
5. **Usa la evidencia para los fallos de caché Evictados.** Confirma la clave y el endpoint de la ejecución de consumo, luego inspecciona las advertencias de caché de la ejecución de consumo y el resultado de la subida del trabajo de calentamiento. Revisa la retención o expulsión cuando sea aplicable. Vuelve a calentar los artefactos requeridos y verifica un acierto posterior. Si siguen fallando, comparte los enlaces y registros de ejecución relevantes con el soporte.

Para una comparación de hashes, ejecuta esto en cada entorno relevante, usando la configuración que pretendes calentar y consumir:

```bash
tuist hash cache --configuration Debug --verbose
```

Compara el hash completo del módulo y su bloque de componentes. Repetir el comando en la misma máquina sin cambios normalmente debería producir el mismo resultado; compara los entornos reales de calentamiento y consumo para investigar una discrepancia. Ninguno de los comandos necesita acertar en la caché. Consulta <.localized_link href="/guides/features/projects/hashing#debugging">diagnósticos de hashing</.localized_link> para comprobaciones adicionales.

## Eficiencia {#efficiency}

El nivel de eficiencia que se puede lograr con la caché binaria depende en gran medida de la estructura del grafo. Para obtener los mejores resultados, recomendamos lo siguiente:

1. Evita los grafos de dependencias muy anidados. Cuanto más plano sea el grafo, mejor.
2. Define las dependencias con targets de protocolo o interfaz en lugar de targets de implementación, e inyecta las implementaciones desde los targets de nivel superior.
3. Divide los targets modificados con frecuencia en otros más pequeños con menor probabilidad de cambio.

Las sugerencias anteriores forman parte de la <.localized_link href="/guides/features/projects/tma-architecture">Arquitectura Modular</.localized_link>, que proponemos como una forma de estructurar tus proyectos para maximizar los beneficios no solo de la caché binaria, sino también de las capacidades de Xcode.

## Configuración recomendada {#recommended-setup}

Recomendamos tener un trabajo de CI que **se ejecute en cada commit de la rama principal** para calentar la caché. Esto asegurará que la caché siempre contenga los binarios para los cambios en `main` para que las compilaciones locales y de CI en las ramas se construyan de forma incremental sobre ellos.

> [!TIP]
> **Mantén el calentamiento de la caché aislado**
>
> Ejecuta `tuist cache` en un paso de CI dedicado sin pasos posteriores que dependan del workspace generado. Dado que `tuist cache` modifica el workspace con fines de compilación de caché, cualquier paso de CI que necesite el workspace debe ejecutarse `tuist generate` primero para obtener un workspace limpio y utilizable.

> [!TIP]
> **El calentamiento de la caché usa binarios**
>
> La `tuist cache` comando también hace uso de la caché binaria para acelerar el calentamiento.

Los siguientes son algunos ejemplos de flujos de trabajo comunes:

### Un desarrollador empieza a trabajar en una nueva funcionalidad {#a-developer-starts-to-work-on-a-new-feature}

1. Crea una nueva rama desde `main`.
2. Ejecuta `tuist generate`.
3. Tuist descarga los binarios más recientes de `main` y genera el proyecto con ellos.

### Un desarrollador sube cambios al repositorio remoto {#a-developer-pushes-changes-upstream}

1. El pipeline de CI ejecutará `xcodebuild build` o `tuist test` para compilar o probar el proyecto.
2. El flujo de trabajo descargará los binarios más recientes de `main` y generará el proyecto con ellos.
3. Luego, compilará o probará el proyecto de forma incremental.

## Configuración {#configuration}

### Límite de concurrencia de la caché {#cache-concurrency-limit}

Establece `TUIST_CACHE_CONCURRENCY_LIMIT` un entero positivo para limitar tanto las descargas como las subidas. Por ejemplo, para reducir la carga en una caché autoalojada pequeña en trabajos de calentamiento:

```bash
TUIST_CACHE_CONCURRENCY_LIMIT=2 tuist cache
```

Si no está definida, las subidas de REAPI usan ocho tareas de transferencia. Las descargas usan ocho cuando algún blob requiere ByteStream y 32 para planes solo por lotes. La ruta de caché HTTP heredada tiene un valor predeterminado de 100; ese valor predeterminado no se aplica a REAPI. Los valores no válidos, incluido el documentado anteriormente `none`, conservan los valores predeterminados en lugar de eliminar los límites. Usa `unset TUIST_CACHE_CONCURRENCY_LIMIT` para restaurar los valores predeterminados.

Los límites se aplican por operación de transferencia, no de forma global en todas las operaciones o trabajos de CI. Tres calentamientos simultáneos con un límite de dos pueden tener seis subidas activas contra la misma caché. Los trabajos consumidores pueden dejar la variable sin definir para conservar el paralelismo de descarga predeterminado.

### Directorio temporal de calentamiento de caché {#cache-warm-scratch-directory}

Por defecto, `tuist cache` crea un directorio temporal para los intermedios de compilación y los artefactos de caché ensamblados, y luego lo elimina cuando finaliza el calentamiento de la caché. Para mantener esos archivos en un directorio que tú gestionas, establece `TUIST_CACHE_WARM_SCRATCH_DIRECTORY`.

La ruta puede ser absoluta o relativa al directorio de trabajo actual. Tuist crea el directorio si no existe. Si ya existe, debe ser un directorio vacío.

Cuando esta variable de entorno está definida, Tuist deja el directorio y su contenido en su lugar después de que finaliza el comando. El invocador es responsable de limpiarlo antes del siguiente calentamiento de caché. Cuando la variable no está definida, Tuist continúa usando y eliminando un directorio temporal.

Tuist rechaza un directorio temporal propiedad del invocador cuando un target de compilación externo necesita ser calentado. Los scripts de compilación externos controlan sus propias ubicaciones de salida, por lo que Tuist no puede garantizar que esas salidas permanezcan dentro del directorio temporal.

### Cobertura de código {#code-coverage}

Un target de la caché de módulos es un binario precompilado, y una ejecución de tests mide su código solo cuando ese binario se compiló con contadores de cobertura. Esta sección describe cómo la caché maneja la cobertura; para configurar la cobertura de extremo a extremo, consulta <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">Cobertura de código</.localized_link>. Activa la cobertura para tu proyecto en `Tuist.swift`:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            coverage: .coverage(enabled: true)
        )
    )
)
```

Con `enabled`, cada comando y cada entorno lee una variante instrumentada de la caché para los targets propios de tu proyecto, por lo que un único calentamiento en el CI sirve tanto para el CI como para las máquinas locales:

| Comando | Targets de tu proyecto | Paquetes externos |
| --- | --- | --- |
| `tuist cache` (Configuración Debug) | Calienta binarios instrumentados | Calienta binarios simples |
| `tuist cache` (Configuración Release) | Calienta binarios simples | Calienta binarios simples |
| `tuist hash cache` | Imprime las claves instrumentadas | Imprime las claves simples |
| `tuist generate` | Lee binarios instrumentados | Lee binarios simples |
| `tuist test` | Lee binarios instrumentados | Lee binarios simples |

La opción se aplica a todas las configuraciones que Xcode trata como Debug. Las compilaciones Release nunca se instrumentan. Tuist también vincula el runtime de perfil en esas configuraciones (`CLANG_COVERAGE_MAPPING_LINKER_ARGS`), por lo que las compilaciones que no recopilan cobertura siguen vinculando los binarios instrumentados, y activa la cobertura en la acción de test de los schemes que genera automáticamente y de los schemes que tú defines que dejen `coverage` sin definir.

Un scheme que tú defines sigue la opción a menos que establezca la cobertura por sí mismo: `.options(coverage: false)` la mantiene desactivada y `.options(coverage: true)` la mantiene activada sin importar lo que diga la opción. Los test plans deciden la cobertura por sí mismos, y `-enableCodeCoverage` sigue anulando una ejecución, como en Xcode. Una ejecución que lee binarios instrumentados sin recopilar cobertura compila y hace tests con normalidad. Cuando una ejecución recopila cobertura pero los targets de tu proyecto vinieron de la caché como binarios simples, Tuist advierte que su cobertura no se mide.

La `TUIST_COVERAGE_ENABLED` variable de entorno (`1` o `0`) tiene prioridad sobre `coverage: .coverage(enabled:)`. Configúrala para todo un entorno, como un flujo de trabajo de CI, en lugar de para un solo comando, para que los comandos que precalientan la caché y los que la leen coincidan.

`prefixMapping` (consulta la <.localized_link href="/guides/features/cache/xcode-cache#coverage-with-prefix-mapping">caché de Xcode</.localized_link>) tiene su propia anulación: la `TUIST_COVERAGE_PREFIX_MAPPING` variable de entorno (`1` o `0`) tiene prioridad sobre `coverage: .coverage(prefixMapping:)`.

Al anularla a desactivado, se lee la variante sin instrumentar, que una caché precalentada con cobertura activada no llena, por lo que esos targets se compilan desde el código fuente. Un precalentamiento en Release siempre precalienta binarios sin instrumentar.

> [!IMPORTANT] MANTÉN LOS VALORES IGUALES EN TODAS PARTES
> `enabled` y `prefixMapping` cambia las configuraciones de compilación y las claves de caché de los targets de tu proyecto, y los hashes de los tests selectivos de sus targets de prueba. Configúralos con el mismo valor en cada máquina que comparta la caché, y no los derives del entorno (por ejemplo, de `Environment.isCI`): un valor que difiera entre las máquinas de CI y las locales les dará claves diferentes. Lo mismo ocurre con las variables de entorno: una ejecución con `TUIST_COVERAGE_ENABLED=0` no reutiliza los binarios ni los resultados de los tests selectivos de las ejecuciones con cobertura activada.

Ten en cuenta:

- Los binarios instrumentados son más grandes: aproximadamente un 20-30% más para archivos estáticos y bibliotecas dinámicas. Las compilaciones de Debug se ejecutan a la misma velocidad.
- El informe de cobertura de Xcode nunca muestra el código que provino de la caché, con o sin esta opción. La subida de cobertura de Tuist sí la mide. Para ver la cobertura de un target en Xcode, enfócalo con `tuist generate <target>` para que se compile desde el código fuente.

## Solución de problemas {#troubleshooting}

### No usa binarios para mis targets {#it-doesnt-use-binaries-for-my-targets}

Asegúrate de que los <.localized_link href="/guides/features/projects/hashing#debugging">hashes sean deterministas</.localized_link> en todos los entornos y ejecuciones. Esto podría ocurrir si el proyecto tiene referencias al entorno, por ejemplo a través de rutas absolutas. Puedes usar el `diff` comando para comparar los proyectos generados por dos invocaciones consecutivas de `tuist generate` o entre entornos o ejecuciones.

Asegúrate también de que el target no dependa, ni directa ni indirectamente, de un <.localized_link href="/guides/features/cache/module-cache#supported-products">target no cacheable</.localized_link>.

### Símbolos faltantes {#missing-symbols}

Al usar el código fuente, el sistema de compilación de Xcode, a través de Derived Data, puede resolver dependencias que no están declaradas explícitamente. Sin embargo, cuando dependes de la caché de binarios, las dependencias deben declararse explícitamente; de lo contrario, probablemente verás errores de compilación cuando no se encuentren símbolos. Para depurar esto, te recomendamos usar el <.localized_link href="/guides/features/projects/inspect/implicit-dependencies">`tuist inspect dependencies --only implicit`</.localized_link> comando y configurarlo en CI para evitar regresiones en la vinculación implícita.
