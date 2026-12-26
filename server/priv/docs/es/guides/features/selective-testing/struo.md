---
{
  "title": "Struo",
  "titleTemplate": ":title · Tests selectivos · Funcionalidades · Guías · Tuist",
  "description": "Omite los tests de Struo que tu cambio no puede afectar, usando la cobertura de código por test de ejecuciones anteriores."
}
---
# Tests selectivos para Struo {#selective-testing-for-struo}

Struo ya selecciona tests a partir de su grafo de compilación: un cambio ejecuta los targets de test que dependen de él. Con Tuist, `struo test --coverage-selection` lo reduce aún más. Le pregunta a Tuist a cuáles de los tests de cada target seleccionado puede afectar el cambio desde la última ejecución completa, basándose en la cobertura de código que registró cada test, y ejecuta solo esos.

## Requisitos {#requirements}

- Struo 4.4.0 o posterior
- <.localized_link href="/guides/features/test-code-coverage/struo">Cobertura de código</.localized_link> activada para los targets de tests que quieras acotar (`coverage_per_test = True`)
- Targets de test cuyo runner acepte un test exacto a la vez, lo cual hacen todos los tipos de target que admiten cobertura por test
- Tu espacio de trabajo en un repositorio Git con un remoto `origin`, y Struo ejecutándose desde la raíz del espacio de trabajo en un checkout limpio. El espacio de trabajo puede ser un subdirectorio del repositorio, como uno de los productos de un monorepo
- **Ejecuciones de tests completas, con la frecuencia suficiente.** Una ejecución de todos los tests se convierte en una línea base, y una ejecución selectiva se compara con la más cercana en el historial de su commit, ejecutando todos los tests seleccionados por el grafo que no tengan una. Las <.localized_link href="/guides/features/selective-testing#branch-rules">reglas de rama</.localized_link> de tu proyecto determinan qué ejecuciones de CI son esas: por defecto, todas las ejecuciones en tu rama principal.

## Configuración {#setup}

Ejecuta el mismo comando en cada rama:

```sh
struo test --all --coverage-selection
```

Las <.localized_link href="/guides/features/selective-testing#branch-rules">reglas de rama</.localized_link> de tu proyecto deciden si cada ejecución restringe sus objetivos o los ejecuta por completo, y si registra lo que ejecutó cada test, lo que convierte la ejecución en una línea base.

> [!WARNING]
> **`--coverage-report` anula las reglas de rama**
>
> Una ejecución con `--coverage-report` siempre ejecuta todos los tests y registra una línea base, sin importar lo que digan las reglas de rama de tu proyecto. Úsalo para hacer que un job se comporte de forma diferente a propósito.

Con `--all`, el cambio es todo desde la línea base: Struo selecciona targets de su grafo y luego le pregunta a Tuist sobre los tests de cada uno. Con `--changed-path`, las rutas que pases deben ser ese cambio completo, ya que Struo las compara con su propio diff:

```sh
struo test --changed-path crates/core/src/palette.rs --coverage-selection
```

Un target sin `coverage_per_test` no se reduce: cuando el grafo lo selecciona, se ejecuta completo, como siempre lo hace.

### Planes portátiles {#portable-plans}

Para decidir en una máquina y ejecutar en otra, exporta un plan en su lugar. Un plan portátil solo elimina targets completos, ya que sus ámbitos deben cubrir el descubrimiento completo de cada target:

```sh
struo query test-plan --changed-path lib/source.go --coverage-selection --format json > plan.json
struo test --plan plan.json
```

Mantén los archivos de plan fuera de las entradas rastreadas o en un directorio ignorado por git. Añade `--shards <count>` para planificar una <.localized_link href="/guides/features/test-sharding/struo">ejecución fragmentada alojada</.localized_link> solo de los targets que tienen algo por ejecutar.

## Cómo funciona {#how-it-works}

Antes de decidir, Struo sube los commits que Tuist aún no tiene, el head de la rama en checkout y los archivos del commit, como el diff crudo de Git desde un commit que Tuist ya conoce. Tuist entonces busca la línea base más cercana en el historial del commit, hace el diff de los dos commits por su cuenta y decide cada target. Como el diff ocurre en Tuist, un clon superficial funciona siempre que Tuist haya visto el historial. Struo imprime lo que decidió en la salida de error estándar:

```text
Struo: coverage-based test selection: 5 of 231 tests selected, 226 skipped
```

- **Lotes exactos.** Struo ejecuta los tests restantes de un target con un test exacto por lote, y descarta un target si todos sus tests fueron omitidos. Su selección por grafo sigue decidiendo qué targets son candidatos.
- **Lo que siempre se ejecuta.** Los tests nuevos, los tests que fallaron la última vez y los tests sin cobertura registrada, como aquellos que inician procesos que Struo no puede seguir, siempre se ejecutan. Un archivo de test modificado ejecuta las suites cuyos tests lo ejecutaron, no todo su target. La suite de un test de Rust es su ruta de módulo, como en `tuist cargo test`: `theme::tests::palette` es el test `palette` en la suite `theme::tests`.
- **Ámbitos.** Cada target se decide frente a ejecuciones del mismo ámbito: su colector, toolchain y configuración de test. Un cambio en cualquiera de ellos empieza desde cero, pero editar tus fuentes o añadir tests no.
- **Informes.** Cada target decidido se reporta como su propia ejecución de tests, vinculado a su decisión, por lo que la pestaña de **Tests selectivos** de una ejecución muestra la decisión de cada test y el porqué, y la página de **Selección de tests** del proyecto muestra la tasa de omisión a lo largo del tiempo. Un target omitido por completo se reporta como una ejecución sin tests.

A veces la cobertura no se aplica: todos los tests seleccionados por el grafo del target se ejecutan, y Struo explica por qué. Esto ocurre sin una línea base reciente, cuando un archivo rastreado cambió, o cuando Tuist no tiene los archivos del commit en checkout o de la línea base para compararlos (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Struo: coverage-based test selection not applied to cargo_core_unit_tests: tracked_file_changed (Cargo.lock)
```

La selección nunca hace fallar tu ejecución: si no se puede alcanzar Tuist o el checkout tiene cambios sin commit, se ejecutan todos los tests seleccionados por el grafo, con una advertencia.

### Archivos rastreados {#tracked-files}

Algunos archivos afectan a los tests sin aparecer en la cobertura. Un cambio en uno de ellos ejecuta todos los tests de los targets a los que afecta:

- **Para todo el workspace**: los archivos que Struo lee para cargar el grafo, como `struo.star`, los archivos Starlark que carga y los manifiestos que leen los tipos de target (para un workspace de Cargo, `Cargo.toml` y `Cargo.lock`), y los archivos del workspace que declara un tipo de target, como `rust-toolchain.toml` y `.cargo/config.toml`.
- **Por target**: los inputs del target fuera de sus `coverage_sources`, como manifiestos, archivos de datos y archivos de Rust sin funciones, para los cuales la cobertura no registra nada. Los archivos de test de un target no se rastrean: la cobertura de cada test indica los archivos de test que ejecutó.

Para evitar que un archivo dispare la ejecución de todos los tests, muévelo fuera de los inputs del target o a sus `coverage_sources`, o exclúyelo con `test_selection` en `struo.star`. La misma llamada permite añadir tus propios archivos:

```python
# Changing these runs every test, on top of the files Struo tracks.
# A leading "!" excludes files, Struo's included.
test_selection(tracked_files = ["crates/core/migrations/**", "!docs/**"])
```

Los patrones son relativos a la raíz del workspace y usan `*`, `**`, `?` y `[...]`. En un espacio de trabajo por debajo de la raíz del repositorio, Struo les añade el directorio del espacio de trabajo como prefijo, para que Tuist los haga coincidir con las rutas del repositorio.

### Rutas de cobertura {#coverage-paths}

En un repositorio que contiene más de un producto, `coverage(paths = ...)` en `struo.star` limita la selección a los archivos que afectan a este workspace. Un archivo modificado fuera de ellos no selecciona ningún test y nunca coincide con un archivo rastreado, por lo que editar el `mise.toml` de otro producto no hace que se ejecuten tus tests:

```python
coverage(paths = ["crates/**", "Cargo.toml", "Cargo.lock", "!crates/*/tests/fixtures/**"])
```

Un `!` al principio excluye, y las exclusiones tienen prioridad. Sin `paths`, cuenta cada archivo del repositorio. Los mismos patrones limitan los archivos almacenados con tu <.localized_link href="/guides/features/test-code-coverage/struo">cobertura de código</.localized_link>.

Tuist acepta como máximo 1.000 patrones para cada lista en una ejecución. Para los archivos rastreados, ese conteo incluye los inputs del target que añade Struo. Cuando una lista llega a 1.000, Struo muestra una advertencia, mantiene primero tus patrones configurados y descarta el resto; la **Config** pestaña muestra la misma advertencia. Los cambios en los archivos que coincidían con los patrones descartados ya no hacen que se ejecuten todos los tests.

> [!NOTE]
> **Limitaciones**
>
> - La selección es aproximada. La cobertura solo ve el código que ejecuta un test: un test cuyos inputs reales son fixtures, recursos, la red o el entorno puede fallar sin que cambie ningún código cubierto, por lo que las ejecuciones completas en tu rama por defecto son importantes.
> - Un archivo de tests de Rust solo forma parte de la evidencia de un test a través del código que el test ejecutó. Un archivo de tests que solo contiene constantes o declaraciones `mod` no genera ninguna evidencia, por lo que un cambio en él no selecciona nada; puedes rastrearlo con `test_selection(tracked_files = ...)` si es importante.
> - Cada test se ejecuta en su propio proceso, como con un filtro exacto por test. Un test que depende del estado que otro test dejó en su proceso se comporta como si se hubiera ejecutado solo.
> - Una ejecución selectiva nunca se convierte en una línea base y no reporta cobertura propia. La <.localized_link href="/guides/features/test-code-coverage/struo">cobertura de código</.localized_link> de Tuist transfiere la cobertura de los tests omitidos desde la línea base, por lo que la cifra del commit se mantiene intacta.
> - **Tiempo est. ahorrado** en la página de selección de tests suma las duraciones de los tests omitidos. Los tests de Rust reportan su duración a menos que su target establezca `report_time = False`; un test que no reporta nada no suma nada.
