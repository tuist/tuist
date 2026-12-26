---
{
  "title": "Xcode",
  "titleTemplate": ":title · Tests selectivos · Funcionalidades · Guías · Tuist",
  "description": "Omite los tests que un cambio no puede afectar en proyectos de Xcode que Tuist no genera, usando la cobertura que cada test registró bajo tuist xcodebuild test."
}
---
# Tests selectivos para Xcode {#selective-testing-for-xcode}

En un proyecto de Xcode que Tuist no genera, `tuist xcodebuild test` registra qué archivos ejecutó cada test en ejecuciones anteriores y, en ejecuciones posteriores, omite los tests cuyo código tu cambio no modificó. Funciona con tests de XCTest y XCUITest.

> [!TIP]
> Si generas tu proyecto con Tuist, sigue la <.localized_link href="/guides/features/selective-testing/generated-xcode-project">guía de proyecto generado</.localized_link> en su lugar: también omite targets de test completos cuyo hash ya haya pasado, antes de que se compile nada.

## Requisitos {#requirements}

- <.localized_link href="/guides/features/test-code-coverage/xcode">Cobertura de código</.localized_link> subida en tus ejecuciones de CI. Las ejecuciones que ejecutan todos los tests registran qué archivos ejecutó cada test.
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 o posterior** vinculado por tus targets de test. En Xcode, añade el paquete y añade `TestCoverageAttribution` a la *Link Binary With Libraries* de cada target de test. No lo vincules nunca a un target de aplicación. Un target sin él siempre se ejecuta.
- **macOS o un simulador** Tuist registra lo que ejecuta cada test en macOS y en los simuladores de iOS, tvOS, watchOS y visionOS, no en dispositivos. Los simuladores de tvOS, watchOS y visionOS requieren Tuist CLI 4.221.0-rc.4 o posterior.
- **Ejecuciones completas de tests, con la frecuencia suficiente.** Una ejecución de todos los tests se convierte en una línea base, y una ejecución selectiva se compara con una reciente en el historial de su commit, en el mismo scheme y plataforma. Con Tuist CLI 4.221.0-rc.1 o posterior, las <.localized_link href="/guides/features/selective-testing#branch-rules">reglas de rama</.localized_link> de tu proyecto deciden cuáles son esas ejecuciones de CI: por defecto, cada ejecución en tu rama principal. Con una versión anterior, ejecútalas tú mismo con `--no-selective-testing`, como se muestra abajo.

## Configuración {#setup}

Configura la estrategia de cobertura en `Tuist.swift`, junto a la subida de cobertura:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

Luego ejecuta tus tests a través de `tuist xcodebuild` con un scheme, usando el mismo comando en cada rama:

```sh
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

Una ejecución local ejecuta todos los tests a menos que pases `.coverage(local: true)` o establezcas `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`.

Tuist selecciona entre los targets de test del test plan del scheme (`-testPlan`, o el por defecto) o, sin test plans, su acción de test, filtrada por tus `-only-testing` y `-skip-testing`. Los targets de test sin ningún test seleccionado se omiten con `-skip-testing`, por lo que xcodebuild sigue compilándolos; los tests individuales los omite TestCoverageAttribution en el proceso de test. La salida indica cuántos tests se seleccionaron o por qué se ejecutan todos. Cuando se omiten todos los tests, xcodebuild no se ejecuta y Tuist reporta una ejecución vacía y aprobada.

### Reglas de rama en CI {#branch-rules-on-ci}

En CI, las <.localized_link href="/guides/features/selective-testing#branch-rules">reglas de rama</.localized_link> de tu proyecto deciden si cada ejecución selecciona o ejecuta todos los tests, y si registra lo que ejecutó cada test, por lo que el mismo `tuist xcodebuild test` funciona en cada rama. Por defecto, las ejecuciones en tu rama principal ejecutan todos los tests y registran lo que ejecutó cada uno cuando esa evidencia necesita renovarse, y cualquier otra rama selecciona. Cambia las reglas en **Configuración del proyecto → Selección de tests** en el dashboard. Las <.localized_link href="/guides/features/selective-testing#branch-rules">reglas de rama</.localized_link> tienen ejemplos para un equipo que hace push directo a la rama principal, ramas de release y colas de merge.

Las reglas requieren Tuist CLI 4.221.0-rc.1 o posterior. Con una versión anterior, cada ejecución en CI selecciona, así que ejecuta todos los tests tú mismo como [Ejecutar todos los tests tú mismo](#running-every-test-yourself) describe.

### Archivos rastreados {#tracked-files}

Un archivo modificado que no incluye la cobertura de ningún test, como un README, no selecciona ningún test. Algunos archivos aún pueden afectar a los tests sin aparecer en su cobertura: un fixture que lee un test, un recurso cargado en tiempo de ejecución o un archivo generado. Listalos como archivos rastreados, patrones glob relativos al directorio de `Tuist.swift`, y un cambio en cualquiera de ellos ejecuta todos los tests:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
]))
```

Tus patrones se suman a los valores por defecto de Tuist: `Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` y `.xcode-version`. Un patrón que empieza con `!` excluye los archivos que empareja, incluidos los valores por defecto de Tuist.

> [!NOTE]
> **`project.pbxproj` es un archivo rastreado**
>
> Un cambio en él ejecuta todos los tests, porque ahí viven los ajustes de compilación. En un proyecto con referencias de archivo, cambia cada vez que se añade, elimina o renombra un archivo. Los proyectos con carpetas sincronizadas, el diseño que crean Xcode 16 y posteriores, lo cambian con mucha menos frecuencia.

> [!NOTE]
> **Los valores por defecto coinciden en cualquier parte, tus patrones coinciden en tu proyecto**
>
> - **Los valores por defecto de Tuist** coinciden a cualquier profundidad del repositorio, por lo que `Package.resolved` se rastrea en tu proyecto, en cualquier directorio por encima de él y en cualquier otro proyecto del repositorio. La excepción es `.xcode-version`, que se rastrea solo en la raíz del repositorio.
> - **Tus patrones**, incluidas las exclusiones, son relativos al directorio de `Tuist.swift`. Con `Tuist.swift` en `ios/`, `Tests/Fixtures/**` rastrea `ios/Tests/Fixtures/**`, y `!**/project.pbxproj` deja de rastrear los archivos `project.pbxproj` solo bajo `ios/`.

La pestaña Config de la pestaña Selective Testing de una ejecución lista todos los patrones que usó la ejecución, incluidos los valores por defecto de Tuist, y marca aquel con el que coincidió un archivo modificado.

### Monorepos {#monorepos}

Los archivos rastreados por defecto coinciden a cualquier profundidad, por lo que en un repositorio que contiene otros proyectos, un cambio en el `Package.resolved` o `.xcconfig` de otro proyecto ejecuta todos tus tests. Nombra los archivos que pertenecen a tu proyecto con <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">rutas de cobertura</.localized_link>:

```swift
let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

Tuist los aplica en dos pasos:

1. **Rutas primero.** Los archivos modificados fuera de tus rutas se descartan: no seleccionan ningún test y nunca ejecutan todos los tests.
2. **Archivos rastreados en lo que queda.** Los patrones de archivos rastreados, incluidos los valores por defecto de Tuist, se comparan con los archivos modificados que quedan.

`paths` no desactiva ningún valor por defecto; decide qué archivos ven los valores por defecto. Para un proyecto en `ios/` con `paths: ["**"]`, un cambio en `backend/Package.resolved` se descarta en el primer paso, mientras que un cambio en `ios/Package.resolved` aún coincide con el valor por defecto y ejecuta todos los tests. Para dejar de rastrear uno de tus propios archivos, añade un patrón `!` a [`trackedFiles`](#tracked-files).

Los paquetes Swift locales que tu proyecto referencia desde dentro del repositorio se añaden a tus rutas automáticamente. Un test que ejecuta código fuera de tus rutas no se selecciona cuando ese código cambia, así que lista el código compartido que ejecutan tus tests. Sin `paths`, cuenta todo el repositorio.

### Ejecutar todos los tests tú mismo {#running-every-test-yourself}

Con un Tuist CLI anterior a 4.221.0-rc.1, cada ejecución en CI selecciona, así que ejecuta todos los tests tú mismo de donde deberían venir las líneas base, como tu rama principal:

```sh
# Default branch: runs every test and records what each executed
tuist xcodebuild test --no-selective-testing -scheme MyScheme -enableCodeCoverage YES

# Pull requests: runs only the tests the change can affect
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

> [!WARNING]
> **Estos ajustes anulan las reglas de rama**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` y un `scope` en `Tuist.swift` tienen prioridad sobre lo que decidan las reglas de rama de tu proyecto. Úsalos con un Tuist CLI anterior a 4.221.0-rc.1, que ignora las reglas, o para hacer que un job se comporte diferente a propósito.

`TUIST_TEST_COVERAGE` y `TUIST_TEST_COVERAGE_SCOPE` funcionan como en la <.localized_link href="/guides/features/selective-testing/generated-xcode-project#recording-what-each-test-executed">guía de proyecto generado</.localized_link>.

## Trabajos separados de compilación y tests {#separate-build-and-test-jobs}

`tuist xcodebuild build-for-testing` decide antes de compilar y almacena la selección con los productos de test, por lo que `tuist xcodebuild test-without-building` en los mismos productos la aplica:

```sh
tuist xcodebuild build-for-testing -scheme MyScheme -enableCodeCoverage YES -testProductsPath MyScheme.xctestproducts
tuist xcodebuild test-without-building -testProductsPath MyScheme.xctestproducts
```

Con el <.localized_link href="/guides/features/test-sharding">sharding de tests</.localized_link>, cada shard omite su propia parte de la selección.
