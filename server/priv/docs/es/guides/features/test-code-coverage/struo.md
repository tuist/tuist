---
{
  "title": "Cobertura de código de Struo",
  "titleTemplate": ":title · Cobertura de código · Funcionalidades · Guías · Tuist",
  "description": "Sube la cobertura de líneas de tus targets de tests de Struo, indicando qué código ejecutó cada test, y haz un seguimiento por archivo, por target y por commit."
}
---
# Cobertura de código de Struo {#struo-code-coverage}

La cobertura de código te indica qué líneas de tu código ejecutaron tus tests. Struo mide cada test de un target de forma aislada, sube la cobertura de cada target que ejecutó, y Tuist consolida las ejecuciones de un commit en una sola cifra, para el proyecto, cada target y cada archivo. La página de **Cobertura de código** del panel la muestra por commit y como tendencia para cada rama.

> [!IMPORTANT]
> **Requisitos**
>
> - Completa la guía <.localized_link href="/guides/get-started/struo-project">Primeros pasos con Struo</.localized_link>, con un proyecto de Tuist en una llamada a `infrastructure(...)`
> - Struo 4.4.0 o posterior
> - Un tipo de target de test que admita cobertura por test (consulta [targets admitidos](#supported-targets))
> - Tu espacio de trabajo en un repositorio Git con un remoto `origin`, y Struo ejecutándose desde la raíz del espacio de trabajo, que puede ser un subdirectorio del repositorio

## Configuración {#setup}

### Activar la cobertura para un target {#turn-coverage-on}

En `struo.star`, establece `coverage_per_test = True` en los targets de test que quieras medir, y enumera las fuentes del producto cuyas coberturas se cuentan en `coverage_sources`:

```python
cargo_workspace(
    name = "Crates",
    srcs = ["Cargo.toml", "Cargo.lock", "crates/*/Cargo.toml", "crates/*/src/**/*"],
    manifest = "Cargo.toml",
    lockfile = "Cargo.lock",
    coverage_per_test = True,
    coverage_sources = ["crates/*/src/**/*.rs"],
)
```

Los tipos de workspace como Cargo, SwiftPM, Xcode, Nx y Turborepo trasladan la opción de activación a los targets de tests que generan. Un workspace de Cargo reenvía a cada test generado solo los `coverage_sources` que compila su binario de test, por lo que una sola lista puede describir todo el workspace.

`coverage_sources` es el universo contra el que se mide la cobertura de un target: los archivos fuera de él nunca se suben y nunca permiten que la selección omita un test. Excluye el código de test de esta lista.

Para evitar que los archivos de otros productos en el mismo repositorio se incluyan en la cobertura almacenada, enumera los archivos de este workspace en una llamada a `coverage(paths = ...)` en `struo.star`. Los patrones son relativos a la raíz del workspace, y un `!` al principio los excluye. Tuist nombra los archivos desde la raíz del repositorio, por lo que un workspace en `luft/` reporta `luft/crates/core/src/lib.rs`:

```python
coverage(paths = ["crates/**", "!crates/*/tests/fixtures/**"])
```

### Reportar una ejecución completa {#report-a-full-run}

Ejecuta cada test y reporta su cobertura:

```sh
struo test --all --coverage-report
```

Struo ejecuta cada test de un target medido en su propio proceso, recopila su cobertura con el colector nativo del target y publica una ejecución por target en Tuist con su cobertura y el código que ejecutó cada test. Con `--all`, marca luego la cobertura del commit como completa, tal como lo hace `tuist coverage complete` para los otros sistemas de compilación, por lo que el commit aparece en la **Cobertura de código** página. La salida y el código de salida de tus tests no cambian; un problema de reporte imprime una advertencia y nunca falla la ejecución.

Ejecútalo en cada commit de tu rama por defecto. Estas ejecuciones completas también son las líneas base con las que compara la <.localized_link href="/guides/features/selective-testing/struo">selección de tests basada en cobertura</.localized_link>.

## Targets admitidos {#supported-targets}

`coverage_per_test` está disponible para Go, pytest, RSpec, Minitest, Jest, Vitest, Rust libtest, tests de host de JVM y Android, ExUnit, CTest, Zig, Bazel, ShellSpec y bundles de tests de host de Apple. La referencia de cada tipo en [la documentación de Struo](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-code-coverage#coverage-assisted-selection) indica su colector y prerequisitos. Los tests de Rust, por ejemplo, necesitan el componente `llvm-tools` del toolchain y, en Linux, `strace`.

## Cómo funciona {#how-it-works}

### Lo que almacena Tuist {#what-tuist-stores}

- **Targets.** Cada target de test de Struo es un target en el panel, con su propia cobertura. El scope de su ejecución es versionado (`struo.coverage.v2.<digest>`) e identifica el colector y la configuración del target, por lo que las ejecuciones solo se comparan con ejecuciones medidas de la misma manera.
- **Líneas.** Las líneas ejecutables de cada archivo y cuántas veces se ejecutó cada una, junto con el blob de Git del archivo en el commit medido.
- **Funciones.** Para los colectores basados en LLVM (Rust), las funciones de cada archivo con su primera línea, recuento de llamadas y líneas cubiertas. Los nombres se desmanglan y una función genérica cuenta una sola vez sin importar con cuántos tipos se haya instanciado, como en `tuist cargo test`. Una función que ningún test llamó sigue apareciendo, al 0%.
- **Evidencia por test.** Qué archivos ejecutó cada test, de los cuales decide la <.localized_link href="/guides/features/selective-testing/struo">selección de tests</.localized_link>. Para Rust, esto incluye los archivos de test que ejecutó (`tests.rs`, `src/**/tests/`, `tests/`, `benches/`, `examples/`). Se almacenan como código de test, sin líneas, y se excluyen de las cifras de cobertura, tal como lo hace `tuist cargo test`.

Los reportes grandes van al almacenamiento de objetos: la cobertura o evidencia que supera el umbral en línea del servidor se sube comprimida a una URL que Tuist firma, y la ejecución nombra la subida en lugar de transportarla.

### Historial de Git {#git-history}

Cada ejecución de reportes sube los commits dentro de la ventana de historial de Tuist, el HEAD de la rama en checkout y los archivos del commit. Los archivos se envían como el diff sin procesar de Git desde un commit que Tuist ya conoce, o como el árbol completo para el primer commit, por lo que un commit cuesta unos pocos kilobytes. Esto es lo que ubica el commit en su rama y permite a Tuist comparar commits para la selección.

### Cuando no se reporta la cobertura {#when-coverage-isnt-reported}

Struo reporta la cobertura solo de ejecuciones que midieron targets completos en un commit limpio:

- **Tests fallidos.** Una ejecución con fallos no publica la cobertura.
- **Cambios sin confirmar.** Un checkout con cambios sin confirmar en archivos rastreados midió código que no pertenece al commit, por lo que no se reporta nada.
- **Ejecuciones parciales.** Una ejecución filtrada a algunos tests no reporta nada para los targets que filtró.
- **Ejecuciones selectivas.** Las ejecuciones con `--coverage-selection` reportan sus tests y la decisión tomada, pero no la cobertura: Tuist propaga la cobertura de los tests omitidos desde la línea base.

Un test que se ignora o que inicia procesos que Struo no puede seguir no tiene cobertura propia. El resto de su target se sigue reportando, pero las líneas que solo ejecuta ese test no cuentan como cubiertas, y la <.localized_link href="/guides/features/selective-testing/struo">selección de tests</.localized_link> siempre lo ejecuta. Struo muestra a cuántos tests aplica esto. Un target donde no se pudo medir ningún test no reporta nada.

## Consultar la cobertura {#querying}

En el dashboard, la **Cobertura de código** página muestra el porcentaje de cobertura de cada commit, sus targets y sus archivos, junto con las funciones que contiene cada archivo. Estos mismos datos están disponibles para los agentes a través del <.localized_link href="/guides/features/agentic-coding/mcp">servidor de Model Context Protocol</.localized_link>.
