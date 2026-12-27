---
{
  "title": "Cobertura de código de Xcode",
  "titleTemplate": ":title · Cobertura de código · Funcionalidades · Guías · Tuist",
  "description": "Sube la cobertura de código de proyectos de Xcode a Tuist y haz un seguimiento por archivo y por commit."
}
---
# Cobertura de código de Xcode {#xcode-code-coverage}

La cobertura de código te indica qué líneas de tu código ejecutaron tus tests. Tuist sube la cobertura de líneas de cada ejecución de tests y consolida las ejecuciones de un commit en una sola cifra, para el proyecto, cada target y cada archivo. La **Cobertura de código** muestra esta información por commit y como tendencia para cada rama.

<!-- @snippet: ./_xcode-requirements -->

> [!TIP]
> Si generas tu proyecto con Tuist, sigue la <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">guía de proyecto generado</.localized_link> en su lugar: mide el código que proviene de la caché binaria y lleva adelante la cobertura de los targets de test que los tests selectivos omiten.

## Configuración {#setup}

### Recopilar cobertura {#collect-coverage}

Activa la subida de cobertura en tu `Tuist.swift`. Está desactivada por defecto:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "my-account/my-project",
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .xcode()
)
```

La variable de entorno `TUIST_COVERAGE_UPLOAD` (`1` o `0`) tiene prioridad sobre la opción, por ejemplo, para desactivar la subida en trabajos que ejecutan pull requests desde forks.

Luego activa **Cobertura de código** en la acción de test de tu esquema (**Edit Scheme › Test › Options**), o pasa `-enableCodeCoverage YES` a la ejecución, y ejecuta tus tests mediante `tuist xcodebuild test`:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -enableCodeCoverage YES
```

Tuist sube la cobertura que la ejecución recopiló junto con sus resultados de tests.

### Completar cada commit en CI {#complete-each-commit}

La cobertura de un commit suele provenir de varios trabajos: uno por esquema, por shard o por plataforma. Tuist no puede saber cuándo ha terminado de reportar el último, así que debes indicárselo. Una vez que todos los trabajos de test de un commit hayan terminado, ejecuta esto en un trabajo que dependa de todos ellos:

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

Por defecto, un job se omite si falla o se omite alguno del que depende. `!cancelled()` lo ejecuta de todos modos: los tests fallidos seguirán reportando su cobertura. Es preferible a `always()`, que también completa el commit de un workflow cancelado antes de que se ejecuten todos sus tests. En otros proveedores de CI, configura el job para que se ejecute independientemente del resultado de los jobs de tests.

El comando lee el commit del `HEAD` del checkout, el commit en el que se ejecutaron tus tests; pasa `--commit <sha>` para indicar otro. Hasta que un commit esté completo, su cobertura se muestra como **En progreso** y queda fuera de la tendencia de su rama. La <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#commit-status">guía de proyecto generado</.localized_link> describe cada estado.

Completa el commit en el que se ejecutaron tus tests. En el evento `pull_request` de GitHub, es el merge commit sobre el que `actions/checkout` hace checkout, no el head del pull request, así que no pases `github.event.pull_request.head.sha` a `--commit` a menos que tus jobs de tests también hagan checkout de él.

Si nada completa un commit, Tuist lo completa dos horas después de su última subida. La cobertura que llegue más tarde sigue contando. Cuando para entonces falta un scheme que tenían todos tus commits recientes, el commit se **Incompleto**.

### Rutas de cobertura {#coverage-paths}

Por defecto, Tuist mide cada archivo de tu repositorio que ejecutan tus tests. Cuando el repositorio contiene otros proyectos también, como ocurre en un monorepo, limita la cobertura y la <.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">selección de tests basada en cobertura</.localized_link> a los archivos que pertenecen a tu proyecto con `paths`:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**", "!Sources/Generated/**"])
    ),
    project: .xcode()
)
```

- **Patrones.** Globs relativos al directorio de tu `Tuist.swift`, por lo que `**` es todo el proyecto y `../Shared/**` alcanza un directorio hermano. `*` y `?` se mantienen dentro de un directorio, y `**` coincide con cualquier número de directorios.
- **Exclusiones.** Un patrón que comienza con `!` deja fuera los archivos que coincide, y tiene prioridad sobre los demás patrones. Una lista con solo exclusiones mantiene todo lo demás.
- **Paquetes Swift locales.** En un proyecto que Tuist genera, cuando `paths` tiene al menos un patrón que no es una exclusión, los directorios de los paquetes Swift locales que el proyecto compila desde dentro del repositorio se añaden por ti: las dependencias `.package(path:)` en `Tuist/Package.swift` y los paquetes `.local(path:)` de tus proyectos.

Los archivos fuera de `paths` nunca se almacenan, por lo que no aparecen en ninguna cifra, en la lista de archivos ni en el registro por test que lee la selección. La selección descarta un archivo modificado fuera de `paths` antes de comprobar los archivos rastreados, por lo que los archivos rastreados por defecto de Tuist solo coinciden dentro de tus rutas (consulta <.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">Monorepos</.localized_link>). Cuando omites `paths`, no se filtra nada.

Cambiar `paths` no hace que un commit esté incompleto ni fuerza una ejecución completa. Los archivos que añades empiezan a contar desde la siguiente ejecución que los mida.

## Tests omitidos {#skipped-tests}

Cuando una ejecución omite tests con `-skip-testing`, mide menos de lo que cubren los tests del commit, y Tuist no puede llevar esos tests adelante desde una ejecución anterior. La cobertura del commit es **Incompleto**, a menos que otra ejecución en el commit los haya ejecutado. Para mantener un commit completo, ejecuta cada test en al menos una ejecución por commit.

Los tests que omite la cuarentena no forman parte de la cobertura en absoluto, por lo que nunca dejan un commit **Incompleto**.

## Impacto en el rendimiento {#performance-impact}

Recopilar cobertura añade sobrecarga, principalmente después de que terminan los tests, mientras Xcode escribe su informe de cobertura y Tuist exporta la cobertura. Compilar y ejecutar los tests tarda aproximadamente lo mismo que sin ella.

## Consultar la cobertura {#querying}

Los comandos de `tuist coverage` leen lo que muestra el panel. Sin `--commit`, leen el último commit completo de `--branch` o de tu rama por defecto:

```sh
tuist coverage show                          # the project's coverage and its targets
tuist coverage files --commit <sha>          # files, least covered first
tuist coverage file Sources/Cart.swift --lines  # a file's functions, with per-line counts
tuist coverage targets                       # targets, least covered first, then those taken from the binary cache without coverage
tuist coverage commits --branch main         # a branch's commits with their status and change, newest first
tuist coverage runs --commit <sha>           # the test runs behind a commit, marked full, partial or discarded
tuist coverage branches                      # the branches with coverage
```

La cobertura de una ejecución de tests se muestra en `tuist test show <test-run-id>`.

Todos aceptan `--json` para scripting.
