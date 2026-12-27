---
{
  "title": "Sharding de tests en Rust",
  "titleTemplate": ":title · Sharding de tests · Funcionalidades · Guías · Tuist",
  "description": "Distribuye los targets de tests de Cargo entre los workers de CI usando la duración histórica de los tests."
}
---
# Sharding de tests en Rust {#rust-test-sharding}

Tuist distribuye los targets de tests de Cargo entre los workers de CI utilizando la duración histórica de los targets. Los targets de tests unitarios, los de tests de integración y los doctests de cada librería son módulos independientes. Los tests dentro de un mismo target se mantienen juntos.

> [!IMPORTANT]
> **Requisitos**
>
> - Configura <.localized_link href="/guides/features/test-insights/rust">Rust Test Insights</.localized_link> y autentica la CLI en el job de planificación y en los workers.
> - Selecciona un único paquete usando `-p <package>` en un workspace. El sharding de múltiples paquetes no es compatible.
> - Usa la misma revisión, toolchain de Rust, selección de paquetes, features y filtros de tests en cada job.

## Crear un plan {#create-a-plan}

Añade un recuento de shards a `--no-run` para compilar y enumerar los targets sin ejecutar los tests:

```sh
TUIST_SHARD_REFERENCE=my-ci-run tuist cargo test -p store --no-run --shard-max 4
```

El comando imprime un JSON que contiene `shard_plan_id` y un array `shards` basado en cero. En GitHub Actions, también escribe `shard-plan-id` y `shards` en `GITHUB_OUTPUT`. Sin una referencia explícita, Tuist deriva una del entorno de CI compatible.

| Opción | Descripción |
| --- | --- |
| `--shard-max N` | Número máximo de shards |
| `--shard-min N` | Número mínimo de shards |
| `--shard-total N` | Recuento exacto, hasta los targets disponibles |
| `--shard-max-duration N` | Duración máxima del shard objetivo en milisegundos |

Usa `--shard-total` solo o combina `--shard-min` y `--shard-max`. Sin duraciones históricas, el planificador usa estimaciones predeterminadas para los targets. Un `--no-run` normal sin opciones de sharding sigue siendo un comando de solo compilación.

## Ejecutar cada shard {#execute-each-shard}

Establece el ID del plan y el índice del shard en cada worker, y luego usa los mismos argumentos de test de Cargo:

```sh
TUIST_SHARD_PLAN_ID=<plan-id> TUIST_SHARD_INDEX=0 tuist cargo test -p store
```

Como alternativa, establece `TUIST_SHARD_REFERENCE` con la referencia del job de planificación en lugar de pasar el ID del plan. Tuist obtiene la asignación y le pide a Cargo que ejecute solo esos targets. Las asignaciones no válidas o incompatibles hacen fallar el comando en lugar de ejecutar todos los tests. Las asignaciones vacías no ejecutan ningún test. Los resultados de los workers se vinculan al plan en Test Insights, y la <.localized_link href="/guides/features/test-insights/flaky-tests/rust#quarantining">cuarentena</.localized_link> se aplica dentro de cada shard.

## Limitaciones {#limits}

Este es un sharding a nivel de target, no una distribución de compilación única. Cada worker necesita el checkout del código fuente y compila sus propios targets; la <.localized_link href="/guides/features/cache/rust">caché de compilación de Cargo</.localized_link> puede reutilizar los resultados de compilación elegibles. Tuist no sube los ejecutables de los tests ni requiere otro test runner de Rust.

El sharding requiere un único paquete seleccionado. Restringir un comando de múltiples paquetes puede cambiar las features unificadas de las dependencias de Cargo, por lo que Tuist lo rechaza en lugar de ejecutar tests con un grafo de features diferente. Planifica cada paquete por separado hasta que se admita el sharding de múltiples paquetes.

El sharding requiere harnesses estándar de libtest y la salida predeterminada capturada. Los comandos silenciosos, verbosos, de formato alternativo, de salida no capturada y de harness personalizado son rechazados. Si Cargo no puede identificar un target de forma única, selecciona un paquete exacto del workspace con `-p <package>`. Los paquetes de dependencias, los selectores con versión, los globs de nombres de paquetes o targets, y la opción nightly `-C` de Cargo no son compatibles con el sharding. Mantén la selección de tests idéntica entre la planificación y la ejecución.
