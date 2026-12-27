---
{
  "title": "Rust",
  "titleTemplate": ":title · Tests selectivos · Funcionalidades · Guías · Tuist",
  "description": "Omite los tests de Cargo que tu cambio no puede afectar, utilizando la cobertura de código por test de ejecuciones anteriores."
}
---
# Tests selectivos para Rust {#selective-testing-for-rust}

`tuist cargo test` puede omitir los tests que tu cambio no puede afectar. Consulta a Tuist para saber a qué tests puede llegar el cambio desde una ejecución completa reciente, basándose en la cobertura de código que registró cada test en ejecuciones anteriores, y ejecuta solo esos.

## Requisitos {#requirements}

- La <.localized_link href="/guides/get-started/rust-project">configuración del proyecto Rust</.localized_link>
- <.localized_link href="/guides/features/test-code-coverage/rust">Cobertura de código</.localized_link> activada para tus ejecuciones de CI: las ejecuciones que ejecutan todos los tests también registran la cobertura de cada test, que es lo que cada ejecución selecciona por
- Tests en el arnés de tests estándar de Rust (libtest), con su salida capturada por defecto
- Tu proyecto en un repositorio Git
- **Ejecuciones completas de tests, con la frecuencia suficiente.** Una ejecución de todos los tests se convierte en la línea base, y una ejecución selectiva se compara con una reciente en el historial de su commit. Con Tuist CLI 4.221.0-rc.1 o posterior, las <.localized_link href="/guides/features/selective-testing#branch-rules">reglas de rama</.localized_link> de tu proyecto deciden cuáles son esas ejecuciones de CI: por defecto, cada ejecución en tu rama principal. Con una versión anterior, configúralas tú mismo como [Ejecutar todos los tests tú mismo](#running-every-test-yourself) describe.

## Configuración {#setup}

Establece la estrategia de cobertura en el `Cargo.toml` raíz del workspace, junto a coverage:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

Si configuras Tuist en un `tuist.toml` en su lugar, añade `[selective_testing]` con `strategy = "coverage"` allí.

Luego ejecuta tus tests como de costumbre:

```sh
tuist cargo test --workspace
```

Una ejecución local ejecuta todos los tests, como lo haría sin Tuist. Para seleccionar también en local, añade `local = true`:

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
local = true
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) activa o desactiva la selección local para una ejecución, independientemente de lo que diga la configuración.

### Reglas de rama en CI {#branch-rules-on-ci}

En CI, las <.localized_link href="/guides/features/selective-testing#branch-rules">reglas de rama</.localized_link> de tu proyecto deciden si cada ejecución selecciona o ejecuta todos los tests, y si registra lo que ejecutó cada test, de modo que el mismo `tuist cargo test` funciona en cada rama. Por defecto, las ejecuciones en tu rama principal ejecutan todos los tests y registran lo que ejecutó cada uno cuando esa evidencia necesita actualizarse, y todas las demás ramas seleccionan. Cambia las reglas en **Ajustes del proyecto → Selección de tests** en el dashboard. <.localized_link href="/guides/features/selective-testing#branch-rules">Reglas de rama</.localized_link> tiene ejemplos para un equipo que hace push directo a la rama principal, ramas de release y colas de merge.

Las reglas necesitan Tuist CLI 4.221.0-rc.1 o posterior. Con una versión anterior, cada ejecución en CI selecciona, así que ejecuta todos los tests tú mismo como [Ejecutar todos los tests tú mismo](#running-every-test-yourself) describe.

### Archivos rastreados {#tracked-files}

Algunos archivos afectan a los tests sin aparecer en la cobertura, como los fixtures y recursos que lee un test. Enuméralos en `tracked_files`, como globs relativos a la raíz del workspace: un cambio en uno de ellos ejecuta todos los tests. Un patrón que empieza por `!` excluye archivos, incluyendo los que Tuist rastrea por defecto.

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
tracked_files = ["tests/fixtures/**", "!**/*.md"]
```

> [!NOTE]
> **Los valores por defecto coinciden en cualquier lugar, tus patrones coinciden en tu workspace**
>
> - **Valores por defecto de Tuist** coinciden en cualquier profundidad del repositorio: `Cargo.toml`, `Cargo.lock`, scripts de compilación (`build.rs`), archivos de configuración de Cargo (`.cargo/config`, `.cargo/config.toml`) y fijaciones de toolchain (`rust-toolchain`, `rust-toolchain.toml`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/Cargo.lock` coincide con el lockfile de tu workspace, de cualquier directorio superior y de cualquier otro proyecto en el repositorio.
> - **Tus patrones**, incluidas las exclusiones, son relativos a la raíz de tu workspace. Con el workspace en `cli/`, `tests/fixtures/**` rastrea `cli/tests/fixtures/**`, y `!**/*.md` deja de rastrear archivos Markdown solo bajo `cli/`.
>
> Por lo tanto, una exclusión no puede evitar que los archivos de otro proyecto coincidan con un valor por defecto. Usa [rutas de cobertura](#monorepos) para eso.

### Monorepositorios {#monorepos}

Los archivos rastreados por defecto coinciden en cualquier profundidad, por lo que en un repositorio que aloja otros proyectos, un cambio en el `Cargo.lock` o `mise.toml` de otro proyecto ejecuta todos tus tests. Nombra los archivos que pertenecen a tu proyecto con <.localized_link href="/guides/features/test-code-coverage/rust#coverage-paths">rutas de cobertura</.localized_link>:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**"]

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

Al igual que `tracked_files`, los patrones son relativos a la raíz de tu workspace. Tuist los aplica en dos pasos:

1. **Primero las rutas.** Los archivos modificados fuera de tus rutas se descartan: no seleccionan ningún test y nunca ejecutan todos los tests.
2. **Archivos rastreados sobre lo que queda.** Los patrones de archivos rastreados, incluidos los valores por defecto de Tuist, se comparan con los archivos modificados que quedan.

`paths` no desactiva ningún valor por defecto; decide qué archivos ven los valores por defecto. Para un workspace en `cli/` con `paths = ["**"]`, un cambio en `server/mise.toml` se descarta en el primer paso, mientras que un cambio en `cli/Cargo.lock` sigue coincidiendo con el valor por defecto `**/Cargo.lock` y ejecuta todos los tests. Para dejar de rastrear uno de tus propios archivos, añade un patrón `!` a [`tracked_files`](#tracked-files).

Los directorios `src` de las dependencias `path` de tu workspace dentro del repositorio se añaden a tus paths automáticamente. Un test que ejecuta código fuera de tus paths no se selecciona cuando ese código cambia, así que incluye en la lista el código compartido que ejecutan tus tests. Sin `paths`, cuenta todo el repositorio.

### Ejecutar todos los tests tú mismo {#running-every-test-yourself}

> [!WARNING]
> **Estos ajustes anulan las reglas de rama**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE` y un `scope` en tu configuración de cobertura prevalecen sobre lo que decidan las reglas de rama de tu proyecto. Úsalos con un Tuist CLI anterior a la 4.221.0-rc.1, que ignora las reglas, o para hacer que un job se comporte de forma diferente a propósito.`

Desactiva la selección para las ejecuciones que deben ejecutar todos los tests, como el job de CI de tu rama principal, con `--no-selective-testing` (o `TUIST_TEST_SELECTIVE_TESTING=0`).

#### Registrar lo que ejecutó cada test {#recording-what-each-test-executed}

Tuist selecciona según el código que ejecutó cada test, registrando solo las ejecuciones con cobertura delimitada a los tests. Si no defines tu propio ámbito, las reglas de la rama lo elegirán. Con una versión anterior de la CLI, la cobertura se delimita a los tests por defecto cuando se establece la estrategia de cobertura, incluso en ejecuciones que desactivan la selección. Delimita la cobertura a la ejecución para reportar únicamente la cobertura de la ejecución:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
scope = "run"
```

Cualquiera de los dos ámbitos ejecuta cada test en su propio proceso; el ámbito de ejecución solo deja de registrar lo que ejecutó cada test. `TUIST_TEST_COVERAGE` (`1`/`0`) activa o desactiva la cobertura y `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) establece su alcance para una sola ejecución, independientemente de lo que diga la configuración, para que tu CI pueda registrar solo en la rama por defecto:

| Lo que hace la ejecución | Comando |
| --- | --- |
| Ejecuta todos los tests y registra lo que ejecutó cada uno (rama por defecto) | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --no-selective-testing --workspace` |
| Ejecuta todos los tests y reporta la cobertura | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --no-selective-testing --workspace` |
| Selecciona, reporta la cobertura y registra lo que ejecutó cada test | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --workspace` |
| Selecciona y reporta la cobertura | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --workspace` |
| Selecciona, sin cobertura | `TUIST_TEST_COVERAGE=0 tuist cargo test --workspace` |

Los comandos asumen que la cobertura está activada en tu configuración (`upload = true`); `TUIST_TEST_COVERAGE=1` la activa para una ejecución cuando no lo está.

Una ejecución que selecciona sin registrar lo indica en su salida. No actualiza lo que Tuist selecciona: un test que aprueba se decide de nuevo a partir de los mismos registros la próxima vez, y un test añadido desde la última ejecución de registro siempre se ejecuta. Una ejecución sin cobertura tampoco deja rastro para selecciones posteriores cuando un test falla. Mantén las ejecuciones de registro en tu rama por defecto: actualizan los registros y detectan lo que una selección omitió.

## Cómo funciona {#how-it-works}

`tuist cargo test` ejecuta tus binarios de tests a través de su propio runner de tests. Con la cobertura activada, o cuando la selección omite algunos tests de un binario, ejecuta cada test de ese binario en su propio proceso, por lo que la cobertura que registra pertenece solo a ese test. Antes de ejecutarlos, le pregunta a Tuist qué tests puede afectar tu cambio e imprime lo que ha decidido:

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 test binaries: store, store::integration
```

- Los tests que Tuist no seleccionó se reportan como filtrados, de la misma forma que Cargo reporta los tests que dejó fuera un filtro de nombre. La lista de tests omitidos nunca se incluye en la línea de comandos de Cargo, sin importar lo larga que sea.
- Los tests nuevos, los tests que fallaron la última vez, los tests en un archivo de tests modificado y los tests sin cobertura registrada siempre se ejecutan.
- Los doctests siempre se ejecutan: no registran cobertura, por lo que Tuist no puede saber de qué dependen.
- Tus filtros de nombre de test, `--skip`, `--ignored` e `--include-ignored` se aplican primero, como en Cargo. Los códigos de salida, el orden de salida y el fail-fast se comportan igual que con `cargo test`.
- La selección compara con ejecuciones del mismo target triple. Las ejecuciones etiquetadas con `TUIST_SCHEME` comparan con ejecuciones con la misma etiqueta.
- Con <.localized_link href="/guides/features/test-sharding/rust">test sharding</.localized_link>, el comando de planificación (`tuist cargo test --no-run --shard-*`) selecciona una vez y planifica solo los targets de tests con algo seleccionado, y cada shard omite el resto.
- <.localized_link href="/guides/features/test-insights/flaky-tests/rust#quarantining">Los tests en cuarentena</.localized_link> siguen estando silenciados u omitidos como antes.

A veces no se aplica la cobertura: se ejecutan todos los tests y una advertencia al final de la ejecución explica el motivo. Esto ocurre cuando no hay una línea base reciente o cuando cambió un archivo que puede afectar a cualquier test, como un `Cargo.toml`, `Cargo.lock`, un build script o uno de tus [archivos rastreados](#tracked-files), o cuando Tuist no tiene los archivos del commit actual o la línea base para compararlos (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Coverage-based test selection not applied: tracked_file_changed (Cargo.lock). Every test ran.
```

Los cambios sin confirmar en tu checkout también cuentan como cambios y, cuando provocan que se ejecuten todos los tests, la advertencia enumera hasta cinco de ellos. Un archivo modificado que no está incluido en la cobertura de ningún test ni es rastreado por ningún patrón no selecciona ningún test. La selección nunca hace fallar tu ejecución: si no se puede contactar con Tuist, se ejecutan todos los tests con una advertencia.

De una ejecución de tests **Tests selectivos** pestaña del panel muestra la decisión de cada test y el motivo, además de los archivos modificados.

> [!NOTE]
> **Limitaciones**
>
> - La selección solo se aplica a comandos cuyo output de tests Tuist puede leer: silencioso (`-q`), verbose (`-v`), formatos alternativos (`--format json`, `--message-format`), output no capturado (`--nocapture`, `--show-output`) y opciones del test harness que no sean filtros, `--skip`, `--exact`, `--ignored`, `--include-ignored`, `--test-threads` y `--color` ejecutan todos los tests. Un target con un test harness personalizado (`harness = false`) siempre se ejecuta completo.
> - Un target runner propio, configurado en un archivo de configuración de Cargo (`target.<triple>.runner`) o a través de `CARGO_TARGET_<TRIPLE>_RUNNER`, ocupa el lugar del de Tuist, y se ejecutan todos los tests.
> - Cada test se ejecuta en su propio proceso cuando la cobertura está activada o la selección omite algunos tests de su binario, como lo haría con `--exact` para cada test. Un test que depende del estado que otro test del mismo binario dejó en su proceso, como un contador estático, se comporta como si se hubiera ejecutado solo.
> - La cobertura solo ve el código que ejecuta un test, incluidos los programas que inicia desde tu paquete, como `CARGO_BIN_EXE_<name>`. Un test cuyas entradas reales son fixtures, recursos, la red o el entorno puede fallar sin que cambie ningún código cubierto, por eso son importantes las ejecuciones completas en tu rama por defecto.

> [!TIP]
> **Cobertura de tests**
>
> El reporte de cobertura de una ejecución selectiva omite los tests que saltó. La <.localized_link href="/guides/features/test-code-coverage/rust">cobertura de código</.localized_link> de Tuist, en su lugar, arrastra su cobertura desde una ejecución anterior, de modo que la cifra para el commit se mantiene completa.
