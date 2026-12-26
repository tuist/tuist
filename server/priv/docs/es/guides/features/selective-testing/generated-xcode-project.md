---
{
  "title": "Proyecto de Xcode generado",
  "titleTemplate": ":title · Tests selectivos · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta solo los tests de Xcode y del proyecto generado afectados por tus últimos cambios con Tuist Selective Testing, para que la integración continua entregue feedback en segundos."
}
---
# Proyecto de Xcode generado {#generated-xcode-project}

A medida que un proyecto crece, ejecutar todos los tests en cada push deja de ser escalable. Los tests selectivos de Tuist ejecutan solo los tests cuyos targets han cambiado desde la última ejecución de tests exitosa, basándose en el <.localized_link href="/guides/features/projects/hashing">algoritmo de hashing</.localized_link> de Tuist..

Para ejecutar tests de forma selectiva con tu <.localized_link href="/guides/features/projects">proyecto generado</.localized_link>, usa el comando `tuist test`. El comando <.localized_link href="/guides/features/projects/hashing">calcula el hash</.localized_link> de tu proyecto de la misma manera que lo hace para la <.localized_link href="/guides/features/cache/module-cache">caché de módulos</.localized_link> y, si tiene éxito, persiste los hashes para determinar qué ha cambiado en futuras ejecuciones. En ejecuciones posteriores, `tuist test` utiliza los hashes de forma transparente para filtrar los tests y ejecutar solo aquellos que han cambiado desde la última ejecución exitosa.

`tuist test` se integra directamente con la <.localized_link href="/guides/features/cache/module-cache">caché de módulos</.localized_link> para utilizar tantos binarios como sea posible de tu almacenamiento local o remoto y así mejorar el tiempo de compilación al ejecutar tu suite de tests. La combinación de tests selectivos con la caché de módulos puede reducir drásticamente el tiempo que se tarda en ejecutar los tests en tu CI.

Si tus ejecuciones de tests solo tienen como destino simuladores, pasa `--destination simulator` para que `tuist test` use y descargue solo las slices de simulador de los binarios en caché. Consulta la <.localized_link href="/guides/features/cache/module-cache#destination-selection">selección de destino</.localized_link>. Los hashes de los tests selectivos son los mismos para cualquier valor de `--destination`.

## Trabajos separados de compilación y tests {#separate-build-and-test-jobs}

Los tests selectivos admiten trabajos separados de compilación y tests. Ejecuta `tuist test --build-only` en el trabajo de compilación para que Tuist pueda persistir un archivo `selective-testing-graph.json` junto a los productos que emite la compilación. Ese grafo contiene los hashes que necesitan los tests selectivos, por lo que el trabajo de tests no tiene que regenerar el proyecto ni resolver las dependencias de Swift Package para averiguar qué targets ejecutar.

Tuist escribe el grafo en dos lugares durante `--build-only`:

- Dentro del bundle `.xctestproducts` cuando pasas `-testProductsPath`.
- Junto a cada archivo `.xctestrun` en el directorio `Build/Products/` de los datos derivados.

Almacena en caché cualquiera de las salidas junto a los productos compilados y pasa la misma ruta a `--without-building` en el trabajo de tests. Ambas formas funcionan:

```sh
# Build job — writes an .xctestproducts bundle with the graph inside it.
tuist test MyScheme \
  --build-only \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'

# Test job — restores the same bundle.
tuist test MyScheme \
  --without-building \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'
```

```sh
# Build job — writes the graph as a sibling of each xctestrun in derived data.
tuist test MyScheme \
  --build-only \
  -- \
  -derivedDataPath artifacts/derived-data

# Test job — points --without-building at any of those xctestrun files.
tuist test MyScheme \
  --without-building \
  -- \
  -derivedDataPath artifacts/derived-data \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER' \
  -xctestrun artifacts/derived-data/Build/Products/MyScheme_iphonesimulator.xctestrun
```

Cuando Tuist no puede encontrar ese grafo junto a la entrada (por ejemplo, cuando el trabajo de compilación usó `xcodebuild build-for-testing` sin más en lugar de `tuist test --build-only`), recurre a regenerar el proyecto para poder calcular los targets afectados. Esta alternativa necesita que las dependencias de Swift Package estén resueltas en el trabajo de tests, así que ejecuta `tuist install` primero o almacena en caché `Tuist/.build` entre trabajos.

El grafo refleja el árbol de fuentes tal como era en el momento de la compilación. Ejecuta el trabajo de tests contra el mismo commit que el trabajo de compilación; si el código fuente cambia entre ambos, los hashes ya no coincidirán con el fuente y los tests selectivos podrían omitir tests que en realidad fallarían contra el código más reciente.

### ¿Qué flag debo usar? {#which-flag-should-i-use}

`.xctestrun` y `.xctestproducts` son dos formatos de salida de Xcode diferentes, y ofrecen un equilibrio entre portabilidad y comodidad para el pipeline:

- **`-testProductsPath` (`.xctestproducts`) - recomendado para nuevos pipelines.** Es un directorio autocontenido: los binarios `.xctest` compilados y sus archivos `.xctestrun` se encuentran dentro con rutas relativas a la raíz del bundle, por lo que sigue siendo válido sin importar dónde termine.
- **`-xctestrun` (`.xctestrun` sin procesar) - úsalo si ya tienes un pipeline construido alrededor de los datos derivados.** `xcodebuild build-for-testing` escribe un `.xctestrun` en la parte superior de `<derivedData>/Build/Products/` por defecto y lo apunta a los bundles de tests que viven en otra parte de ese árbol. Reutilizarlo en otro trabajo significa mantener intactas las rutas en `Build/Products/`.

Si empiezas desde cero, prefiere `-testProductsPath`. Si estás integrando Tuist en un pipeline existente que ya almacena en caché los datos derivados, `-xctestrun` obtiene la misma ruta rápida siempre que el trabajo de compilación se ejecute a través de `tuist test --build-only`.

Cualquier modo de entrada es mutuamente excluyente con `-workspace`/`-project`/`-scheme`, por lo que Tuist omite esos flags cuando los argumentos de paso incluyen `-xctestrun` o `-testProductsPath`, y reenvía los targets seleccionados a través de `-only-testing`.

> [!WARNING]
> **Granularidad a nivel de módulo vs archivo**
>
> Debido a la imposibilidad de detectar las dependencias en el código entre los tests y las fuentes, la granularidad máxima de los tests selectivos por defecto es a nivel de target. La [estrategia de cobertura](#coverage-based-test-selection) la reduce a tests individuales. Por lo tanto, recomendamos mantener tus targets pequeños y enfocados para maximizar los beneficios de los tests selectivos.


## Selección de tests basada en cobertura {#coverage-based-test-selection}

Por defecto, los tests selectivos omiten targets de tests completos cuyo hash ya pasó. La estrategia `.coverage()` va más allá: en los targets de tests restantes, también omite los tests cuya cobertura de código en una ejecución anterior no incluye ninguno de los archivos que tocó tu cambio. Funciona con tests de XCTest y XCUITest, y con [Swift Testing](#swift-testing) tests en suites configuradas para ello. Habilítalo en `Tuist.swift`:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

Un `tuist test` local ejecuta todos los tests en su ámbito, al igual que con la estrategia por defecto. Para seleccionar también en local, pasa `local: true`:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(local: true))
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) activa o desactiva la selección local para una ejecución, independientemente de lo que indique el manifiesto.

La estrategia requiere:

- **Subida de cobertura en tus ejecuciones de CI.** Tuist selecciona los tests según la cobertura por test que subieron las ejecuciones de cada test. Cada ejecución selecciona, incluidas las que no suben cobertura: consulta [Registrar lo que ejecutó cada test](#recording-what-each-test-executed).
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 o posterior** [vinculados por tus targets de tests](#linking-testcoverageattribution). Registra qué archivos ejecuta cada test y omite los tests que Tuist no seleccionó. Un target sin esto solo se omite por completo, como con el valor predeterminado.
- **macOS o un simulador.** Tuist registra la ejecución de cada test en macOS y en los simuladores de iOS, tvOS, watchOS y visionOS, no en dispositivos. Los simuladores de tvOS, watchOS y visionOS requieren Tuist CLI 4.221.0-rc.4 o posterior.
- **Ejecuciones de tests completas, con la frecuencia suficiente.** Una ejecución de todos los tests se convierte en una línea base y registra lo que ejecutó cada test. Una ejecución selectiva se compara con una reciente en el historial de su commit en la misma plataforma, y no aplica cobertura si no hay ninguna. Con Tuist CLI 4.221.0-rc.1 o posterior, las <.localized_link href="/guides/features/selective-testing#branch-rules">reglas de rama</.localized_link> de tu proyecto deciden cuáles son esas ejecuciones de CI: por defecto, cada ejecución en tu rama por defecto. Una ejecución completa que las reglas deciden también ejecuta los targets cuyo hash ya pasó, al igual que `--no-selective-testing`. Con una versión anterior, ejecútalos tú mismo como [Registrar lo que ejecutó cada test](#recording-what-each-test-executed) describe.

Con la estrategia activada, `tuist test` omite los targets cuyo hash ya pasó, y luego pregunta a Tuist qué tests de los targets restantes puede afectar tu cambio. Los targets sin tests afectados no se compilan. Los tests nuevos, los tests que fallaron la última vez, los tests en un archivo de test modificado y los tests sin cobertura registrada siempre se ejecutan.

A veces la cobertura no se aplica, y la salida indica por qué: se ejecuta cada test de los targets cuyo hash no pasó, como con los tests selectivos predeterminados. Esto ocurre sin una línea base reciente en la misma plataforma, cuando el cambio afecta a más de 5000 archivos o cuando cambió un archivo que puede afectar a cualquier test, como `Package.resolved`, `Project.swift` o un `.xcconfig`. Para ejecutar todos los tests, pasa `--no-selective-testing`.

### Reglas de rama en CI {#branch-rules-on-ci}

En CI, las <.localized_link href="/guides/features/selective-testing#branch-rules">reglas de rama</.localized_link> de tu proyecto deciden si cada ejecución selecciona o ejecuta todos los tests, y si registra lo que ejecutó cada test, para que el mismo `tuist test` funcione en cada rama. Por defecto, las ejecuciones en tu rama por defecto ejecutan todos los tests y registran lo que ejecutó cada uno cuando esa evidencia necesita actualizarse, y cualquier otra rama selecciona. Cambia las reglas en **Ajustes del proyecto → Selección de tests** en el dashboard. <.localized_link href="/guides/features/selective-testing#branch-rules">Reglas de rama</.localized_link> tiene ejemplos para un equipo que hace push directo a la rama por defecto, ramas de release y colas de merge.

Las reglas necesitan Tuist CLI 4.221.0-rc.1 o posterior. Con una versión anterior, cada ejecución en CI selecciona, así que ejecuta todos los tests tú mismo como [Ejecutar todos los tests tú mismo](#recording-what-each-test-executed) describe.

### Archivos rastreados {#tracked-files}

Un archivo modificado que no incluye la cobertura de ningún test, como un README, no selecciona ningún test. Algunos archivos aún pueden afectar a los tests sin aparecer en su cobertura: un fixture que lee un test, un recurso cargado en tiempo de ejecución o un archivo generado. Enuméralos como archivos rastreados, patrones glob relativos al directorio de `Tuist.swift`, y un cambio en cualquiera de ellos ejecuta todos los tests de los targets cuyo hash no pasó:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
    "!**/project.pbxproj",
]))
```

Tus patrones se añaden a los valores predeterminados de Tuist: `Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` y `.xcode-version`. Un patrón que empieza por `!` excluye los archivos con los que coincide, incluidos los valores predeterminados de Tuist.

> [!NOTE]
> **Los valores predeterminados coinciden en cualquier lugar, tus patrones coinciden en tu proyecto**
>
> - **Los valores predeterminados de Tuist** coinciden a cualquier profundidad del repositorio, por lo que `Package.resolved` se rastrea en tu proyecto, en cualquier directorio superior y en cualquier otro proyecto del repositorio. La excepción es `.xcode-version`, que solo se rastrea en la raíz del repositorio.
> - **Tus patrones**, incluidas las exclusiones, son relativos al directorio de `Tuist.swift`. Con `Tuist.swift` en `ios/`, `Tests/Fixtures/**` rastrea `ios/Tests/Fixtures/**`, y `!**/project.pbxproj` deja de rastrear los archivos `project.pbxproj` solo bajo `ios/`.

La pestaña Config de la pestaña Selective Testing de una ejecución enumera todos los patrones que usó la ejecución, incluidos los valores predeterminados de Tuist, y marca aquel con el que coincidió un archivo modificado.

> [!NOTE]
> **Cobertura de tests**
>
> Las herramientas de cobertura que leen el informe de una sola ejecución, incluida la de Xcode, asumen que se ejecutó todo el suite de tests, por lo que el informe de una ejecución selectiva omite los tests que saltó. En su lugar, la <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">cobertura de código</.localized_link> de Tuist arrastra la cobertura de los targets de tests omitidos desde una ejecución anterior, utilizando la <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#target-level-coverage">cobertura a nivel de target</.localized_link> que registra en cada ejecución.

### Monorepos {#monorepos}

Los archivos rastreados predeterminados coinciden a cualquier profundidad, por lo que en un repositorio que alberga otros proyectos, un cambio en el `Package.resolved` o `.xcconfig` de otro proyecto ejecuta todos tus tests. Nombra los archivos que pertenecen a tu proyecto con <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">rutas de cobertura</.localized_link>:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

Tuist los aplica en dos pasos:

1. **Primero las rutas.** Los archivos modificados fuera de tus rutas se descartan: no seleccionan ningún test y nunca ejecutan todos los tests.
2. **Archivos rastreados en lo que queda.** Los patrones de archivos rastreados, incluidos los valores predeterminados de Tuist, se comparan con los archivos modificados que quedan.

`paths` no desactiva ningún valor predeterminado; decide qué archivos ven los valores predeterminados. Para un proyecto en `ios/` con `paths: ["**"]`, un cambio en `backend/Package.resolved` se descarta en el primer paso, mientras que un cambio en `ios/Package.resolved` sigue coincidiendo con el valor predeterminado y ejecuta todos los tests. Para dejar de rastrear uno de tus propios archivos, añade un patrón `!` a [`trackedFiles`](#tracked-files).

Los paquetes Swift locales que tu proyecto compila desde dentro del repositorio se añaden a tus rutas automáticamente. Un test que ejecuta código fuera de tus rutas no se selecciona cuando ese código cambia, así que enumera el código compartido que ejecutan tus tests. Sin `paths`, cuenta todo el repositorio.

### Vincular TestCoverageAttribution {#linking-testcoverageattribution}

Añade el paquete a `Tuist/Package.swift`, fijado a su versión menor, ya que una versión menor 0.x puede cambiar lo que registra:

```swift
import PackageDescription

let package = Package(
    name: "MyApp",
    dependencies: [
        .package(
            url: "https://github.com/tuist/TestCoverageAttribution",
            .upToNextMinor(from: "0.6.0")
        ),
    ]
)
```

Luego añádelo a tus targets de tests, y nunca a un target de app:

```swift
.target(
    name: "CheckoutTests",
    destinations: .iOS,
    product: .unitTests,
    bundleId: "dev.tuist.CheckoutTests",
    sources: ["CheckoutTests/**"],
    dependencies: [
        .target(name: "Checkout"),
        .external(name: "TestCoverageAttribution"),
    ]
)
```

Tuist vincula paquetes como frameworks estáticos por defecto. Un target solo de XCTest no hace referencia a nada en el paquete, por lo que el enlazador lo descarta, y con él el registro y la omisión. Añade `-ObjC` a `OTHER_LDFLAGS` del target de test o vincula el paquete dinámicamente en `Tuist/Package.swift`:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        productTypes: ["TestCoverageAttribution": .framework]
    )
#endif
```

### Swift Testing {#swift-testing}

Swift Testing no tiene una API de observación a la que una biblioteca pueda unirse, por lo que sus tests necesitan el trait `.coverageAttribution` de TestCoverageAttribution en su suite. El trait se aplica a las suites anidadas en la que lo tiene. Los tests en suites sin él no registran cobertura por test, por lo que se ejecutan siempre que se ejecute su target.

```swift
import TestCoverageAttribution
import Testing

@Suite(.coverageAttribution)
struct DiscountTests {
    @Test func appliesDiscount() { … }
}
```

- **Los tests no deben superponerse.** Swift Testing ejecuta los tests de un proceso en paralelo por defecto, y los contadores de cobertura no pueden distinguir los tests que se ejecutan al mismo tiempo, por lo que esos tests no registran su propia cobertura y siempre se ejecutan. `.serialized` solo ordena los tests propios de una suite, por lo que es suficiente solo cuando el target tiene una única suite. XCTest no necesita nada: los tests en paralelo ejecutan cada clon de test en su propio proceso.
- **Desactiva la paralelización por target de test.** Xcode aplica la configuración a cada target de tests, por lo que puedes desactivarla solo para los targets que quieras seleccionar test por test, y los demás targets del scheme seguirán ejecutándose en paralelo. No se necesita un scheme separado. Configúralo en el target testeable, `.testableTarget(target: "CheckoutTests", parallelization: .disabled)`, que también ejecuta los tests XCTest de ese target sin clones. Los schemes que genera Tuist lo toman de las `testingOptions` del proyecto, desactivado a menos que incluyan `.parallelizable` o `.swiftTestingOnlyParallelizable`. Pasar `-parallel-testing-enabled YES` o `NO` a `tuist test` anula la configuración de todos los targets para esa ejecución.
- **Omitir requiere Swift 6.3 (Xcode 26.4) o posterior.** El atributo cancela los tests que Tuist no seleccionó y los reporta como omitidos. Con versiones anteriores, los tests siguen registrando cobertura, pero los que Tuist no seleccionó se ejecutan de todos modos.

### Tests que siempre se ejecutan {#tests-that-always-run}

La cobertura solo ve el código que ejecuta un test. Un test cuyos inputs reales son fixtures, recursos, la red o el entorno puede fallar sin que cambie ningún código cubierto. Márcalo como no omitible y se ejecutará incluso cuando Tuist no lo seleccione:

```swift
// Swift Testing: on a test or a suite.
// `.skippable` opts a nested test or suite back in.
@Suite(.coverageAttribution, .unskippable)
struct FixtureTests {
    @Test func parsesTheFixtures() { … }
}

// XCTest: list the class's tests, or set `isUnskippable` for all of them.
final class NetworkTests: XCTestCase {
    @objc static let unskippableTests = ["testParsesTheFixtures"]
}
```

Solo se aplica en targets de tests que se ejecutan. Un target cuyo hash ya pasó, o del cual Tuist no seleccionó ningún test, se omite por completo y nunca se inicia, por lo que sus tests no omitibles tampoco se ejecutan.

Consulta el [README de TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution#unskippable-tests) para ver todas las opciones.

### Inspeccionar una selección {#inspecting-a-selection}

La pestaña Selective Testing de la ejecución de tests muestra qué seleccionó la cobertura y por qué. Los mismos datos están disponibles desde la CLI, con `--json` para scripting, y para los agentes a través del <.localized_link href="/guides/features/agentic-coding/mcp">servidor de Model Context Protocol</.localized_link>:

```sh
tuist test list --selective-testing coverage           # the runs coverage-based selection decided
tuist test show <test-run-id>                          # a run's strategy, baseline and test counts
tuist test selective-testing list <test-run-id>        # each test selected or skipped, with its reason and the file that matched
tuist test selective-testing changed-files <test-run-id>  # the files that changed since the baseline
tuist test case run show <test-case-run-id>            # why a test ran
```

Cuando no se aplica la cobertura, los tests siguen contando como una selección basada en cobertura: su motivo indica por qué la cobertura no pudo decidir, como `tracked_file_changed`.

### Registrar lo que ejecutó cada test {#recording-what-each-test-executed}

> [!WARNING]
> **Estos ajustes anulan las reglas de rama**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` y un `scope` en `Tuist.swift` tienen prioridad sobre lo que decidan las reglas de rama de tu proyecto. Úsalos con un Tuist CLI anterior a la 4.221.0-rc.1, que ignora las reglas, o para hacer que un job se comporte de forma diferente a propósito.

Tuist selecciona según los archivos en los que se ejecutó cada test, lo cual solo registran las ejecuciones que suben cobertura limitada a tests. Sin un ámbito propio, las reglas de rama lo eligen. Con un CLI anterior, la cobertura se limita a tests por defecto cuando se define la estrategia de cobertura, incluso en ejecuciones que desactivan la selección. Limita el ámbito a la ejecución para subir solo la cobertura de dicha ejecución:

```swift
coverage: .coverage(upload: true, scope: .run)
```

El registro requiere TestCoverageAttribution en tus procesos de test y, para Swift Testing, tests que [no se superpongan](#swift-testing). Una ejecución limitada a la ejecución no necesita ninguna de las dos, por lo que puedes mantener el paralelismo de Swift Testing en ella. `TUIST_TEST_COVERAGE` (`1`/`0`) activa o desactiva la subida de cobertura y `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) establece su ámbito para una ejecución, independientemente de lo que diga `Tuist.swift`, para que tu CI pueda registrar solo en la rama principal:

| Qué hace la ejecución | Comando |
| --- | --- |
| Ejecuta todos los tests y registra lo que ejecutó cada uno (rama principal) | `TUIST_TEST_COVERAGE_SCOPE=test tuist test --no-selective-testing` |
| Ejecuta todos los tests y sube cobertura | `TUIST_TEST_COVERAGE_SCOPE=run tuist test --no-selective-testing` |
| Selecciona, sube cobertura y registra lo que ejecutó cada test | `TUIST_TEST_COVERAGE_SCOPE=test tuist test` |
| Selecciona y sube cobertura | `TUIST_TEST_COVERAGE_SCOPE=run tuist test` |
| Selecciona, sin cobertura | `TUIST_TEST_COVERAGE=0 tuist test` |

Los comandos asumen `upload: true` en `Tuist.swift`. `TUIST_COVERAGE_UPLOAD` sigue funcionando y tiene prioridad sobre `TUIST_TEST_COVERAGE`, y `TUIST_TEST_SELECTIVE_TESTING=0` desactiva la selección igual que `--no-selective-testing`.

Una ejecución que selecciona sin registrar lo indica en su salida. No actualiza los registros de selección de Tuist: un test que pasa se vuelve a decidir a partir de los mismos registros la próxima vez, y un test añadido desde la última ejecución de registro siempre se ejecuta. Una ejecución sin cobertura tampoco deja rastro para selecciones posteriores si un test falla. Mantén las ejecuciones de registro en tu rama principal: actualizan los registros y detectan lo que una selección pasó por alto.

## Comentarios en pull/merge requests {#pullmerge-request-comments}

> [!WARNING]
> **Se requiere integración con Git forge**
>
> Para obtener comentarios automáticos en pull/merge requests, integra tu <.localized_link href="/guides/server/accounts-and-projects">proyecto de Tuist</.localized_link> con un Git forge: <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>, o <.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.


Una vez que tu proyecto de Tuist está conectado con tu plataforma Git como [GitHub](https://github.com), y empiezas a usar `tuist test` como parte de tu flujo de CI, Tuist publicará un comentario directamente en tus pull/merge requests, incluyendo qué tests se ejecutaron y cuáles se omitieron:
![Comentario de la app de GitHub con un enlace a Tuist Preview](/images/guides/features/selective-testing/github-app-comment.png)


## Investigar fallos de caché en el dashboard {#investigating-misses-on-the-dashboard}

Cuando un target de tests previamente en caché aparece como un fallo de caché, la **Selective Testing** pestaña en la página de una ejecución de tests te permite profundizar en los inputs que produjeron el hash. Expandir una fila revela los subhashes por componente (fuentes, dependencias, variables de entorno, configuraciones de proyecto y target, Info.plist, entitlements, headers, etc.) para que puedas identificar exactamente el input que cambió entre ejecuciones.

Usa el **Copiar como JSON** en la parte superior de la tarjeta de Selective Testing para exportar todos los targets de tests selectivos con su hash y subhashes. Comparar el JSON entre dos ejecuciones es la forma más rápida de confirmar qué input cambió cuando el hash del target de tests varió.
