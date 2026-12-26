---
{
  "title": "Cobertura de código de Rust",
  "titleTemplate": ":title · Cobertura de código · Funcionalidades · Guías · Tuist",
  "description": "Sube la cobertura de líneas de los tests de Cargo de tu proyecto de Rust y haz un seguimiento por archivo, por paquete y por commit."
}
---
# Cobertura de código de Rust {#rust-code-coverage}

La cobertura de código te indica qué líneas de tu código han ejecutado tus tests. Tuist mide la cobertura de líneas de cada ejecución de `cargo test` con la cobertura basada en código fuente de LLVM y consolida las ejecuciones de un commit en una sola cifra, para el proyecto, cada paquete y cada archivo. La **Cobertura de código** página la muestra por commit y como una tendencia para cada rama.

> [!IMPORTANT]
> **Requisitos**
>
> - Sigue la <.localized_link href="/guides/get-started/rust-project">configuración del proyecto de Rust</.localized_link>
> - Tuist 4.221.0-rc.1 o posterior
> - Las herramientas LLVM de tu toolchain de Rust (`llvm-tools`). Tuist las instala en un toolchain gestionado por rustup.
> - Tu proyecto en un repositorio de Git

## Configuración {#setup}

### Activar la cobertura {#turn-coverage-on}

Añade esto al `Cargo.toml` raíz del workspace:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
```

Si configuras Tuist en un `tuist.toml` en su lugar, añade allí `[test_insights.coverage]` con `upload = true`.

Luego ejecuta tus tests como de costumbre:

```sh
tuist cargo test --workspace
```

Tuist compila los crates de tu repositorio con `-C instrument-coverage`, ejecuta los tests y sube su cobertura junto con los resultados de los tests de la ejecución. La salida y el código de salida de tus tests no cambian. Para anular la configuración en una sola ejecución, establece `TUIST_COVERAGE_UPLOAD=1` o `TUIST_COVERAGE_UPLOAD=0`.

La cobertura depende del historial de Git que Tuist sube con cada ejecución que la recopila, lo que sitúa el commit en su rama. Una ejecución fuera de un repositorio de Git sube los resultados de sus tests, pero no la cobertura. Una ejecución desde un checkout de un commit en lugar de una rama no tiene rama y no sitúa su commit en ninguna; en un sistema de CI que Tuist no reconozca, indica el nombre de la rama con `TUIST_GIT_BRANCH`, como se describe en <.localized_link href="/guides/features/test-insights/rust#continuous-integration">integración continua</.localized_link>.

### Rutas de cobertura {#coverage-paths}

Por defecto, Tuist mide cada archivo de tu repositorio que ejecutan tus tests. Cuando el repositorio contiene otros proyectos también, como hace un monorepo, limita la cobertura y la <.localized_link href="/guides/features/selective-testing/rust#monorepos">selección de tests basada en cobertura</.localized_link> a los archivos que pertenecen a tu proyecto con `paths`:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**", "!crates/generated/**"]
```

En un `tuist.toml`, añade `paths` a `[test_insights.coverage]`.

- **Patrones.** Globs relativos a la raíz de tu workspace, el directorio del `Cargo.toml` raíz, al igual que los <.localized_link href="/guides/features/selective-testing/rust#tracked-files">archivos rastreados</.localized_link>. Así, `**` es el workspace completo y `../shared/**` alcanza un directorio hermano. `*` y `?` se mantienen dentro de un directorio, y `**` coincide con cualquier número de directorios.
- **Exclusiones.** Un patrón que empieza por `!` deja fuera los archivos que coinciden y tiene prioridad sobre los demás patrones. Una lista con solo exclusiones mantiene todo lo demás.
- **Dependencias de ruta.** Cuando `paths` tiene al menos un patrón que no es una exclusión, el directorio `src` de cada dependencia `path` de los crates de tu workspace que está dentro del repositorio y no es miembro del workspace se añade automáticamente. Los miembros del workspace no se añaden: son el proyecto que describen tus patrones.

Los archivos fuera de `paths` nunca se suben ni se almacenan, por lo que no aparecen en ninguna cifra, en la lista de archivos ni en el registro por test que lee la selección. La selección descarta un archivo modificado fuera de `paths` antes de comprobar los archivos rastreados, por lo que los archivos rastreados por defecto de Tuist solo coinciden dentro de tus rutas (consulta <.localized_link href="/guides/features/selective-testing/rust#monorepos">Monorepos</.localized_link>). Cuando omites `paths`, no se filtra nada.

Cambiar `paths` no hace que un commit esté incompleto ni fuerza una ejecución completa. Los archivos que añades empiezan a contar desde la siguiente ejecución que los mida.

### Ejecuciones fragmentadas {#sharded-runs}

Cuando <.localized_link href="/guides/features/test-sharding/rust">fragmentas tus tests</.localized_link>, cada shard que se ejecuta con la cobertura activada reporta la cobertura de sus propios targets, y Tuist fusiona los shards de una ejecución en una sola cifra. Un shard ejecuta una parte del suite a propósito, por lo que no hace que la cobertura del commit esté incompleta.

### Completar cada commit en CI {#complete-each-commit}

La cobertura de un commit suele provenir de varios trabajos: uno por shard o por conjunto de funcionalidades. Tuist no puede saber cuándo ha terminado el último de ellos, así que debes indicárselo. Una vez que haya terminado cada trabajo de tests para un commit, ejecuta esto en un trabajo que dependa de todos ellos:

```sh
tuist coverage complete
```

En GitHub Actions, por ejemplo:

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: ubuntu-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: tuist coverage complete
```

Por defecto, un job se omite si falla o se omite alguno del que depende. `!cancelled()` lo ejecuta de todos modos: los tests fallidos aún reportan su cobertura. Es preferible a `always()`, que también completa el commit de un workflow cancelado antes de que se ejecuten todos sus tests. En otros proveedores de CI, configura el job para que se ejecute sin importar el resultado de los jobs de tests.

El comando lee el commit del `HEAD` del checkout, el commit en el que se ejecutaron tus tests; pasa `--commit <sha>` para indicar otro. Hasta que un commit está completo, su cobertura se muestra como **En curso** y queda fuera de la tendencia de su rama.

Completa el commit en el que se ejecutaron tus tests. En el evento `pull_request` de GitHub, ese es el merge commit que `actions/checkout` extrae, no el head del pull request, así que no pases `github.event.pull_request.head.sha` a `--commit` a menos que tus jobs de tests también lo extraigan.

Si nada completa un commit, Tuist lo completa dos horas después de su última subida. La cobertura que llegue más tarde aún cuenta. Cuando para entonces falta un scheme que todos tus commits recientes tenían, el commit se **Incompleto**.

## Cómo funciona {#how-it-works}

### Qué mide Tuist {#what-tuist-measures}

- **Paquetes.** Cada paquete de Cargo es un target en el dashboard, con su propia cobertura.
- **Solo código de producto.** Tests de integración, benchmarks y ejemplos (los directorios `tests/`, `benches/` y `examples/`, y los targets de esos tipos) son código de test. Tuist los almacena, pero los excluye de todas las cifras. Los tests unitarios en un módulo `#[cfg(test)]` forman parte de su archivo fuente, por lo que sus líneas cuentan con él, como en `cargo llvm-cov`.
- **Funciones** Cada línea pertenece a la función que comienza más cerca por encima de ella. Una función genérica cuenta una sola vez, sin importar con cuántos tipos se haya instanciado.
- **Doctests** se ejecutan como de costumbre, pero no se miden.

Con la cobertura limitada a los tests (`scope = "test"` en `[test_insights.coverage]`, o `TUIST_TEST_COVERAGE_SCOPE=test`), Tuist también registra qué código ejecutó cada test para la <.localized_link href="/guides/features/selective-testing/rust">selección de tests basada en cobertura</.localized_link>. Para diferenciar los tests, una ejecución de este tipo inicia cada test de un binario de tests en su propio proceso, tal como lo haría `cargo test -- --exact <name>`, y el código que un test ejecuta en un programa que inicia desde tu paquete (`CARGO_BIN_EXE_<name>`) cuenta para ese test. Los tests siguen ejecutándose en paralelo, hasta uno por CPU o según `--test-threads`.

### Tests omitidos {#skipped-tests}

Los tests que omite la <.localized_link href="/guides/features/selective-testing/rust">selección de tests basada en cobertura</.localized_link> se trasladan: Tuist rellena lo que cubrieron a partir de la ejecución anterior cuya cobertura decidió omitirlos, de modo que la cifra del commit se mantiene completa.

Cuando los propios argumentos de una ejecución dejan tests fuera, como un filtro de nombre de test, `--skip`, `--ignored`, `-p`, `--exclude`, `--lib` o `--test`, la cobertura del commit es **Incompleto**, a menos que también se haya ejecutado otra ejecución del commit que no haya dejado nada fuera. Un fallo que detiene `cargo test` antes de que se ejecute cada binario de test tiene el mismo efecto. Añade `--no-fail-fast` para seguir ejecutando los binarios restantes.

Algunos tests se omiten a propósito y no hacen que un commit esté incompleto:

- **Tests que omite la <.localized_link href="/guides/features/test-insights/flaky-tests/rust">cuarentena</.localized_link>.** Se omiten como si se hubieran eliminado, por lo que las líneas que solo ellos cubrieron cuentan como no cubiertas.
- **Los targets de los otros shards**, cuando divides tus tests en shards.
- **Tests ignorados** (`#[ignore]`), que no se ejecutan por defecto.

### Cambios no confirmados {#uncommitted-changes}

Una ejecución desde un checkout cuyos archivos rastreados tienen cambios no confirmados midió código que no es del commit, por lo que su cobertura no cuenta para el commit. La ejecución advierte de esto y lista los archivos modificados. Los archivos que tu trabajo de CI escribe junto a las fuentes, como los resultados de compilación o los informes de cobertura, no cuentan como cambios siempre que Git no los rastree. Cuando solo este tipo de ejecuciones midieron un commit, su cobertura es **Incompleto**, y `tuist coverage complete` indica el motivo.

### Commits completos e incompletos {#commit-status}

Cada commit en el dashboard tiene un estado:

| Estado | Significado |
| --- | --- |
| En curso | Las ejecuciones han reportado cobertura, pero `tuist coverage complete` aún no se ha ejecutado para el commit, y su última subida fue hace menos de dos horas. |
| Completo | Se ejecutó cada test de las ejecuciones del commit, o se omitió a propósito. |
| Incompleto | No se pudo determinar parte de la cobertura, por lo que la cifra es un límite inferior. |
| No medido | Ninguna ejecución reportó cobertura para el commit. |

La tendencia de una rama solo incluye commits completos.

## Impacto en el rendimiento {#performance-impact}

El código instrumentado se ejecuta un poco más lento, e iniciar un proceso por cada test añade un pequeño coste a cada test. Tuist instrumenta solo los crates de tu repositorio: las dependencias se compilan exactamente igual que en tus compilaciones normales y siguen viniendo de la caché. Tuist guarda ambas variantes de tus propios crates en el directorio target, por lo que cambiar entre ejecuciones con y sin cobertura no los recompila a menos que su código haya cambiado.

## Limitaciones {#limitations}

- **`rustc-wrapper` personalizado con `rustflags` específicos del target.** Cuando tu proyecto define su propio `rustc-wrapper`, Tuist añade `-C instrument-coverage` a `build.rustflags` de Cargo en su lugar. Una entrada `target.<triple>.rustflags` en un archivo de configuración de Cargo las reemplaza, así que añade la flag tú mismo. Una ejecución cuyos tests no generaron cobertura lo indica.
- **Runners de target configurados.** Tuist inicia los binarios de tests a través de un runner propio. Un `target.<triple>.runner` en un archivo de configuración de Cargo toma su lugar: la cobertura de la ejecución sigue subiéndose, pero Tuist no puede saber qué binario de test ejecutó qué. Un runner configurado a través de la variable de entorno `CARGO_TARGET_<TRIPLE>_RUNNER` mantiene la cobertura de cada binario de test, pero no la de cada test, por lo que dicha ejecución no registra nada para los tests selectivos.
- **Sin cobertura en pull requests de forks.** La cobertura solo se sube en ejecuciones que se autentican con Tuist, y el CI normalmente retiene los secretos y tokens de identidad de las pull requests abiertas desde forks.

## Consultar cobertura {#querying}

La página de **Cobertura de código** muestra el porcentaje de cada commit, sus paquetes y archivos, con las funciones que contiene cada uno. Los mismos datos están disponibles para los agentes a través del <.localized_link href="/guides/features/agentic-coding/mcp">servidor de Model Context Protocol</.localized_link>.
