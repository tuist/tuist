---
{
  "title": "Proyecto de Xcode generado",
  "titleTemplate": ":title · Cobertura de código · Funcionalidades · Guías · Tuist",
  "description": "Mide la cobertura de código de un proyecto de Xcode generado por Tuist por archivo y por commit, incluyendo el código que omiten la caché binaria y los tests selectivos."
}
---
# Proyecto de Xcode generado {#generated-xcode-project-code-coverage}

La cobertura de código te indica qué líneas de tu código han ejecutado tus tests. Tuist sube la cobertura de líneas de cada ejecución de `tuist test` y agrupa las ejecuciones de un commit en una sola cifra, para el proyecto, cada target y cada archivo. La página de **Cobertura de código** la muestra por commit y como una tendencia para cada rama.

<!-- @snippet: ./_xcode-requirements -->

La cifra se mantiene precisa cuando Tuist omite trabajo. Tus targets de la <.localized_link href="/guides/features/cache/module-cache">caché binaria</.localized_link> se compilan con contadores de cobertura, por lo que su código se mide igual que el código compilado desde el fuente. Y cuando los <.localized_link href="/guides/features/selective-testing/generated-xcode-project">tests selectivos</.localized_link> omiten un target de tests, el target conserva la cobertura que tenía en una ejecución anterior, a través de la [cobertura a nivel de target](#target-level-coverage) que Tuist registra en cada ejecución.

## Configuración {#setup}

### Activar la cobertura {#turn-coverage-on}

Activa la cobertura en las opciones de generación de tu `Tuist.swift` y activa la subida de cobertura, que está desactivada por defecto:

```swift
import ProjectDescription

let tuist = Tuist(
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .tuist(
        generationOptions: .options(
            coverage: .coverage(enabled: true)
        )
    )
)
```

Con la opción de generación activada:

- La acción de test de cada scheme que genera Tuist recopila cobertura, al igual que la acción de test de cada scheme que definas que deje `coverage` sin configurar. Un scheme con `.options(coverage: false)` o `.options(coverage: true)` mantiene su valor. Los test plans deciden su propia cobertura: para los test plans que genera Tuist, pasa `coverage: true` a `.testPlans(_:coverage:)`.
- Los targets propios de tu proyecto se leen y se almacenan en la caché binaria con contadores de cobertura en las configuraciones de Debug. Consulta [Cómo funciona](#instrumented-binaries).

Las variables de entorno `TUIST_COVERAGE_ENABLED` y `TUIST_COVERAGE_UPLOAD` (`1` o `0`) tienen prioridad sobre `enabled` y `upload`. Configúralas para todo un entorno, como un flujo de CI, en lugar de para un solo comando, para que los comandos que almacenan la caché y los que la leen coincidan.

> [!IMPORTANTE] MANTÉN EL MISMO VALOR EN TODAS PARTES
> La opción de generación cambia las claves de caché de los targets de tu proyecto y los hashes de tests selectivos de sus targets de tests. Usa el mismo valor en cada máquina que comparta la caché y no lo derives del entorno (por ejemplo, de `Environment.isCI`). Una ejecución con la cobertura desactivada no reutiliza los binarios ni los resultados de tests selectivos de las ejecuciones con la cobertura activada.

### Excluir schemes {#leave-schemes-out}

Algunos conjuntos de tests no deben incluirse en tu cobertura. Los tests de aceptación o de extremo a extremo que controlan tu app o CLI desde otro proceso, por ejemplo, ejecutan código cuya cobertura no se puede ver, y recopilarla solo los hace más lentos. Desactiva la cobertura en la acción de test de su scheme:

```swift
.scheme(
    name: "AcceptanceTests",
    testAction: .targets(
        ["AcceptanceTests"],
        options: .options(coverage: false)
    )
)
```

El scheme mantiene la cobertura desactivada sin importar lo que digan la opción de `Tuist.swift` o `TUIST_COVERAGE_ENABLED`, y sus ejecuciones no cuentan para la cobertura de un commit. La cobertura se recopila por scheme, así que para excluir un target de tests, muévelo a su propio scheme.

### Ejecuta tus tests {#run-your-tests}

Ejecuta tus tests con `tuist test`, como siempre:

```sh
tuist test
```

Tuist sube la cobertura que recopiló la ejecución junto con sus resultados de tests. Esto incluye las <.localized_link href="/guides/features/test-sharding/generated-xcode-project">ejecuciones fragmentadas</.localized_link> y las ejecuciones que prueban productos compilados en otro job con `--without-building`. Para evitar que la cobertura de una ejecución llegue a Tuist, por ejemplo en jobs que ejecutan pull requests de forks, establece `TUIST_COVERAGE_UPLOAD=0`.

### Completa cada commit en CI {#complete-each-commit}

La cobertura de un commit suele provenir de varios jobs: uno por scheme, por fragmento o por plataforma. Tuist no puede saber cuándo ha terminado el último de ellos, así que debes indicárselo. Una vez que haya terminado cada job de tests de un commit, ejecuta esto en un job que dependa de todos ellos:

```sh
tuist coverage complete
```

En GitHub Actions, por ejemplo:

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: macos-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: tuist coverage complete
```

Por defecto, un job se omite cuando falla o se omite alguno del que depende. `!cancelled()` lo ejecuta de todos modos: los tests fallidos aún habrán reportado su cobertura. Es preferible a `always()`, que también completa el commit de un workflow cancelado antes de que se ejecuten todos sus tests. En otros proveedores de CI, configura el job para que se ejecute sin importar el resultado de los jobs de tests.

El comando lee el commit del `HEAD` del checkout, el commit en el que se ejecutaron tus tests; pasa `--commit <sha>` para indicar otro. Hasta que un commit esté completo, su cobertura se muestra como **En curso** y queda fuera de la tendencia de su rama.

Completa el commit en el que se ejecutaron tus tests. En el evento `pull_request` de GitHub, es el merge commit del que hace checkout `actions/checkout`, no el head del pull request, así que no pases `github.event.pull_request.head.sha` a `--commit` a menos que tus jobs de tests también lo hagan.

Si nada completa un commit, Tuist lo completa dos horas después de su última subida. La cobertura que llegue más tarde aún cuenta. Si para entonces falta un scheme que todos tus commits recientes tenían, el commit se **Incompleto**.

### Rutas de cobertura {#coverage-paths}

En un repositorio que también contiene otros proyectos, limita la cobertura y la selección de tests basada en cobertura a los archivos que pertenecen a tu proyecto con `.coverage(upload: true, paths: ["**", "../Shared/**"])`, que son globs relativos al directorio de tu `Tuist.swift`. Cuando al menos un patrón no es una exclusión, los paquetes locales de Swift que tu proyecto compila desde dentro del repositorio se añaden automáticamente. La <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">guía de Xcode</.localized_link> describe los patrones.

### Ejecuta toda la suite en tu rama por defecto {#full-runs}

> [!IMPORTANTE] CONFIGURA UNA EJECUCIÓN COMPLETA
> Los tests selectivos solo mantienen la cobertura de un commit completa si hay una ejecución anterior de la que heredar los targets omitidos. Programa una ejecución de todos los tests, sin tests selectivos, en tu rama por defecto:
>
> ```sh
> tuist test --no-selective-testing
> ```
>
> Lo ideal es una vez en cada merge. Diario o semanal puede ser suficiente para un repositorio con pocos cambios. La cobertura registrada caduca después de 31 días, así que ejecútala con más frecuencia que esa.

La cobertura heredada depende de las ejecuciones completas. Estas actualizan la cobertura registrada de cada target antes de que caduque y proporcionan a Tuist un estado reciente de los archivos que una ejecución selectiva no compila. Cuanto más cambia un repositorio entre ejecuciones completas, más a menudo una ejecución selectiva encuentra un archivo que ha cambiado desde entonces y la cobertura de su commit es **Incompleto**.

## Cobertura a nivel de target {#target-level-coverage}

La cobertura de una ejecución muestra lo que se ejecutó en toda la ejecución, no lo que ejecutó cada target de tests. Cuando los tests selectivos omiten un target, Tuist necesita saber qué ejecutó ese target en una ejecución anterior para mantener su cobertura.

Así, en cada ejecución, Tuist también registra qué archivos y líneas ejecutó cada target de tests. Lee esta información de la cobertura que Xcode genera para cada proceso de test, por lo que no hay que vincular ni configurar nada. El registro se realiza en macOS y en simuladores, pero no en dispositivos. Los simuladores de tvOS, watchOS y visionOS requieren Tuist 4.221.0-rc.4 o una versión posterior. Los tests de UI no registran nada sobre la app que controlan, ya que el código de la app se ejecuta en su propio proceso.

## Cómo funciona {#how-it-works}

### Binarios instrumentados {#instrumented-binaries}

Un target de la caché de binarios es un binario precompilado, y una ejecución de tests solo puede medir su código si el binario se compiló con contadores de cobertura. Con la cobertura activada, la caché de binarios guarda una variante instrumentada de los targets propios de tu proyecto, y cada comando lee y calienta esa variante:

- **Configuraciones de depuración** usan la variante instrumentada: `tuist cache` la calienta, y `tuist generate` y `tuist test` la leen.
- **Configuraciones de Release** siempre usan la variante estándar, por lo que lo que publicas nunca incluye contadores de cobertura.
- **Paquetes externos** siempre usan la variante estándar. Tuist solo mide el código de tu repositorio.

Calienta la caché con la cobertura activada, en el mismo entorno que tus trabajos de tests, para que `tuist test` encuentre binarios instrumentados. Cuando una ejecución recopila cobertura pero obtiene tus targets de la caché como binarios estándar, Tuist te avisa y su código no se mide. La <.localized_link href="/guides/features/cache/module-cache#code-coverage">caché de módulos</.localized_link> documenta las variantes en detalle.

### Rutas entre máquinas {#paths-across-machines}

Los binarios instrumentados registran sus rutas de origen en relación con el checkout en el que se compiló, por lo que un binario calentado en CI mide los archivos correctos en la máquina de cualquier desarrollador.

La <.localized_link href="/guides/features/cache/xcode-cache">caché de Xcode</.localized_link> funciona de la misma manera mediante la asignación de prefijos, que Tuist desactiva por defecto en las compilaciones que recopilan cobertura, porque el propio informe de cobertura de Xcode no puede resolver las rutas asignadas. En Xcode 27 y posteriores, con `enableCaching` activado, `prefixMapping: true` lo mantiene activado, por lo que las compilaciones de cobertura también comparten resultados de compilación entre checkouts:

```swift
.options(coverage: .coverage(enabled: true, prefixMapping: true))
```

La subida de Tuist resuelve las rutas asignadas, pero el informe de cobertura de Xcode y `xccov` pueden omitir esos archivos. Consulta <.localized_link href="/guides/features/cache/xcode-cache#coverage-with-prefix-mapping">Cobertura con asignación de prefijos</.localized_link>.

### Tests omitidos {#skipped-tests}

Los tests selectivos omiten un target de tests cuando una ejecución anterior exitosa ya lo probó con el mismo hash. El hash abarca las fuentes del target, sus tests y todas sus dependencias, por lo que el mismo hash significa los mismos tests sobre el mismo código. Tuist reutiliza la [cobertura a nivel de target](#target-level-coverage) que registró esa ejecución anterior para el target. Si no registró ninguna, por ejemplo porque la cobertura estaba desactivada en ese momento o la ejecución tiene más de 31 días, no hay nada que mantener y el commit queda **Incompleto**.

Una ejecución selectiva tampoco compila todos los archivos. Para los archivos que no compiló, Tuist toma las líneas de la ejecución completa anterior más cercana, siempre que los archivos no hayan cambiado desde entonces. Por eso las [ejecuciones completas](#full-runs) en tu rama por defecto son importantes.

Los tests que omites tú mismo, con `--skip-test-targets` o `-skip-testing`, no se mantienen: un commit cuyas ejecuciones los dejaron fuera queda **Incompleto**, a menos que otra ejecución en el commit los haya ejecutado. Los tests que omite la cuarentena no forman parte de la cobertura en absoluto: Tuist ni los mantiene ni marca el commit **Incompleto** por ellos.

### Commits completos e incompletos {#commit-status}

Cada commit en el dashboard tiene un estado:

| Estado | Significado |
| --- | --- |
| En curso | Las ejecuciones han reportado cobertura, pero `tuist coverage complete` aún no se ha ejecutado para el commit, y su última subida fue hace menos de dos horas. |
| Completo | Todos los tests de los schemes del commit se ejecutaron o se mantuvieron. |
| Incompleto | No se pudo determinar parte de la cobertura, por lo que la cifra es un límite inferior. |
| No medido | Ninguna ejecución reportó cobertura para el commit. |

La tendencia de una rama solo incluye commits completos. Un commit está incompleto cuando, por ejemplo:

- Los tests selectivos omitieron un target que no se pudo trasladar: la ejecución anterior no registró cobertura para él, un archivo que la ejecución selectiva no compiló cambió desde la última ejecución completa, o el commit cambió archivos que afectan a todos los targets, como `Package.resolved`, `Project.swift` o un `.xcconfig`.
- Una ejecución omitió tests con `--skip-test-targets` o `-skip-testing`, y ninguna otra ejecución en el commit los ejecutó.
- Una ejecución tomó tus targets de la caché binaria como binarios simples.
- Cada ejecución de un scheme se limitó con `-only-testing`.
- La cobertura de un scheme solo provino de ejecuciones de CI en un checkout con cambios sin confirmar.

## Impacto en el rendimiento {#performance-impact}

Recopilar cobertura añade sobrecarga, principalmente después de que terminan los tests, mientras Xcode escribe su informe de cobertura y Tuist exporta la cobertura. Compilar y ejecutar los tests tarda aproximadamente lo mismo que sin ella. Las compilaciones instrumentadas también ocupan más espacio en disco, en DerivedData y en la caché binaria de Debug. Las compilaciones de Release y los archivos no se ven afectados.

## Limitaciones {#limitations}

### Compilaciones de Release de schemes que recopilan cobertura {#release-builds}

Cuando la acción de test de un scheme recopila cobertura, Xcode también instrumenta los targets que `xcodebuild build` compila desde el código fuente para ese scheme, en cualquier configuración, incluida Release. `xcodebuild archive` ignora esta configuración, por lo que los archivos nunca se instrumentan. Distribuye archivos o compila productos de Release desde un scheme con `.options(coverage: false)`.

### Otras herramientas de cobertura {#other-coverage-tools}

`-enableCodeCoverage YES` solo decide si una ejecución recopila cobertura, al igual que en Xcode. No hace que Tuist lea binarios instrumentados de la caché, por lo que debes usar la opción de `Tuist.swift` o `TUIST_COVERAGE_ENABLED` en su lugar.

Para alimentar otra herramienta de cobertura, haz que `tuist test` escriba la cobertura de cada ejecución como LCOV. Es la misma cobertura que Tuist sube, con rutas relativas al repositorio y el código de la caché binaria incluido:

```sh
tuist test --coverage-output-path coverage
```

Cada ejecución escribe `coverage/<result bundle name>.lcov`. Fusiona los archivos de una ejecución fragmentada con `lcov -a`. La opción necesita que la subida de cobertura esté activada.

El propio informe de cobertura de Xcode, y las herramientas que lo leen, solo incluyen los targets que Xcode compiló en esa ejecución, nunca el código que provino de la caché binaria. La subida de Tuist mide ambos. Si quieres la cobertura de un target en el informe de Xcode, genera el proyecto con ese target compilado desde el código fuente: `tuist generate MyTarget` mantiene `MyTarget` como fuente y toma el resto de la caché.

## Consultar cobertura {#querying}

Los comandos de `tuist coverage` leen lo que muestra el dashboard. Sin `--commit`, leen el último commit completo de `--branch`, o de tu rama por defecto:

```sh
tuist coverage show                          # the project's coverage and its targets
tuist coverage files --commit <sha>          # files, least covered first
tuist coverage file Sources/Cart.swift --lines  # a file's functions, with per-line counts
tuist coverage targets                       # targets, least covered first, then those taken from the binary cache without coverage
tuist coverage commits --branch main         # a branch's commits with their status and change, newest first
tuist coverage runs --commit <sha>           # the test runs behind a commit, marked full, partial or discarded
tuist coverage branches                      # the branches with coverage
```

La cobertura propia de una ejecución de tests se muestra en `tuist test show <test-run-id>`.

Todos aceptan `--json` para scripting. Los mismos datos están disponibles para los agentes a través del <.localized_link href="/guides/features/agentic-coding/mcp">servidor de Model Context Protocol</.localized_link>.
