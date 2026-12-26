---
{
  "title": "Análisis de tests de Rust",
  "titleTemplate": ":title · Análisis de tests · Funcionalidades · Guías · Tuist",
  "description": "Haz seguimiento de los resultados de los tests de Cargo, incluidos los doctests de Rust, en el panel de Tuist."
}
---
# Análisis de tests de Rust {#rust-test-insights}

Tuist reporta los resultados de tests individuales de `cargo test`, incluyendo tests unitarios, tests de integración y doctests. No se requiere ninguna dependencia de Rust ni un runner de tests adicional.

> [!IMPORTANTE]
> **Requisitos**
>
> - Sigue la <.localized_link href="/guides/get-started/rust-project">configuración del proyecto Rust</.localized_link>.

## Reporta tus ejecuciones de tests {#report-your-test-runs}

```sh
tuist cargo test --workspace
```

Con el wrapper de mise para Cargo configurado, puedes seguir escribiendo `cargo test`. Cargo sigue compilando y ejecutando tus tests, con sus argumentos, salida y código de salida habituales. Los fallos en el reporte no cambian el resultado de tus tests.

Puedes seleccionar un paquete o filtrar tests como de costumbre:

```sh
tuist cargo test -p store
tuist cargo test authentication
```

## Qué rastrea Tuist {#what-is-tracked}

- Tests pasados, fallidos e ignorados de suites de tests completadas.
- Tests unitarios, tests de integración y doctests.
- Duraciones de la suite completa, y la duración de cada test cuando Tuist lo ejecuta en su propio proceso.
- Metadatos disponibles de rama, commit, CI y runner.

Los tests filtrados y los tests no ejecutados tras un fallo nunca se reportan como pasados. Los resultados aparecen en **Tests** en el panel.

## Integración continua {#continuous-integration}

Tuist reconoce GitHub Actions, GitLab CI, Bitrise, CircleCI, Buildkite y Codemagic, y vincula cada ejecución a su trabajo de CI. En cualquier otro sistema de CI, una ejecución cuenta como ejecución de CI cuando la variable de entorno `CI` está definida. La mayoría de los sistemas de CI la definen; defínela tú mismo donde no lo hagan, como en Fly.io Machines. La detección de tests inestables solo compara ejecuciones de CI.

Un trabajo que hace checkout de un commit en lugar de una rama deja a Git sin una rama que nombrar, por lo que sus ejecuciones no tienen rama. En los sistemas de CI que Tuist reconoce, la rama proviene del proveedor. En otros casos, nómbrala con `TUIST_GIT_BRANCH`:

```sh
CI=true TUIST_GIT_BRANCH=main tuist cargo test --workspace
```

## Paquetes, módulos y casos de test {#test-hierarchy}

Tuist agrupa los resultados por paquete y target de Cargo. Las rutas de módulos de Rust agrupan tests individuales dentro de un target:

| Etiqueta en el panel | Significado en Rust | Ejemplo |
| --- | --- | --- |
| Módulos | Paquete y target de Cargo | `store::api` |
| Suites de tests | Rutas de módulos de Rust | `api::authentication` |
| Casos de test | Tests individuales | `rejects_invalid_token` |

Los doctests usan un módulo separado como `store::doctest/store`. Sus nombres incluyen la ubicación del código fuente, por lo que mover un ejemplo puede cambiar su identidad.

## Doctests y duraciones {#cargo-test}

Los doctests se ejecutan con tu comando de test habitual, incluyendo `compile_fail`, `should_panic` y `no_run`. Para ejecutar solo doctests:

```sh
tuist cargo test --doc
```

Tuist mide la duración de cada test que ejecuta en un proceso independiente, algo que hace en los targets de tests que recopilan cobertura de código o donde se omiten tests por cuarentena o por tests selectivos. En el resto de casos, la versión estable de libtest informa del tiempo de la suite completa, pero no de la duración de cada test. Las duraciones no disponibles se excluyen de los historiales de duración por caso y de los análisis de duración, mientras que los resultados de los tests siguen contribuyendo a la fiabilidad y al recuento de ejecuciones.

## Límites de reporte {#reporting-limits}

Los resultados individuales se recopilan de la salida predeterminada de Cargo/libtest. Los comandos que usan `--no-run`, `--list`, salida silenciosa o con verbose de Cargo, formatos alternativos o salida de tests no capturada se ejecutan con normalidad sin reporte de tests individuales. Los harnesses personalizados, resúmenes incompletos, atribuciones de target ambiguas y reportes demasiado grandes no se suben.

Si los paquetes del workspace tienen targets de integración con el mismo nombre, selecciona uno con `-p <package>`. El reporte admite nombres exactos de paquetes del workspace; los paquetes de dependencias, selectores con versión y globs se ejecutan con normalidad pero no se reportan. Las rutas absolutas de doctests se omiten para mantener las rutas de checkout fuera de las identidades de los tests.

Tuist transmite la salida mientras recopila los resultados. Esto puede afectar la detección automática de color. Los procesos en segundo plano que mantienen las tuberías de salida abiertas después de que Cargo finaliza pueden hacer que se omita el informe, pero no alteran el estado de salida de Cargo.

## Fiabilidad y selección {#reliability-and-selection}

Usa la <.localized_link href="/guides/features/test-insights/flaky-tests/rust">detección y cuarentena de tests inestables</.localized_link> para investigar tests inestables y silenciarlos u omitirlos. El <.localized_link href="/guides/features/test-sharding/rust">sharding de tests</.localized_link> distribuye targets completos de Cargo entre los workers de CI. Activa la <.localized_link href="/guides/features/test-code-coverage/rust">cobertura de código</.localized_link> para revisar la cobertura de líneas en tus ejecuciones de tests. La selección de tests basada en cobertura y la distribución de compilación única no están disponibles para las ejecuciones de tests de Cargo estándar.

## Solución de problemas {#troubleshooting}

Si una ejecución de tests no aparece en el panel, activa la salida de depuración para ver por qué no se envió su informe:

```sh
TUIST_DEBUG=1 tuist cargo test --workspace
```
