---
{
  "title": "Struo Test Sharding",
  "titleTemplate": ":title · Test Sharding · Funcionalidades · Guías · Tuist",
  "description": "Planifica los lotes de tests de Struo a través de Tuist, distribúyelos entre los workers de CI e inspecciona una ejecución de tests combinada."
}
---
# Struo Test Sharding {#struo-test-sharding}

<a id="once-test-sharding"></a>

Cuando tu suite de tests supera la capacidad de una sola máquina, Struo puede pedir a Tuist que distribuya los lotes de tests descubiertos entre los workers de CI. Los workers ejecutan sus asignaciones a través de Struo y Tuist combina sus informes en una sola ejecución de tests.

> [!IMPORTANT]
> **Requisitos**
>
> - Completa la guía <.localized_link href="/guides/get-started/struo-project">Primeros pasos con Struo</.localized_link>.
> - Usa [Struo 1.0.0](https://github.com/tuist/struo/releases/tag/1.0.0) o posterior, con `struo query test-plan --shards` y `struo test --shard-plan`.
> - Asegúrate de tener un descubrimiento completo para los targets de tests seleccionados y el mismo entorno de checkout y tests disponible en los workers.

No se requiere ningún wrapper de la CLI de Tuist. Struo usa su provider y credenciales nativos de Tuist.

## Descubre tus tests {#discover-your-tests}

Ejecuta los tests seleccionados para establecer el descubrimiento antes de planificar:

```bash
struo test MyTests --format json
```

La granularidad de los lotes disponible depende del runner. Algunos targets de tests admiten lotes por archivo o por caso; otros se mantienen a nivel de target. Sigue [la guía de testing de Struo](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-test-sharding) para conocer las capacidades de descubrimiento y creación de lotes.

## Crea un plan alojado {#create-a-hosted-plan}

En el job de planificación, usa una referencia compartida por esta ejecución de CI:

```bash
struo query test-plan --shards 4 --reference "$CI_EXECUTION_ID" --format json
```

La respuesta contiene un ID de plan alojado y los índices reales de los workers:

```json
{"shard_plan_id":"<UUID>","shards":[0,1,2,3]}
```

Construye tu matriz de CI a partir de `shards`, en lugar de asumir que contiene cuatro entradas. Un plan vacío devuelve un ID y un array vacíos, por lo que no es necesario iniciar ningún worker. Pasa `--target` para reducir el plan o repite `--changed-path` para usar la selección basada en grafos de Struo.

La referencia tiene como valor por defecto `TUIST_SHARD_REFERENCE` o la ejecución de CI detectada. Pásala explícitamente cuando el entorno no tenga un identificador de CI compatible.

## Ejecuta cada shard {#execute-each-shard}

Proporciona a cada worker el ID de plan devuelto y su propio índice:

```bash
struo test --shard-plan "$SHARD_PLAN_ID" --shard-index "$SHARD_INDEX" --jobs 4
```

Como alternativa, establece `TUIST_SHARD_PLAN_ID` y `TUIST_SHARD_INDEX`. Los workers descargan el plan exacto vinculado al UUID y ejecutan solo los lotes asignados. Una asignación vacía no ejecuta nada; los resultados faltantes, los procesos fallidos y el trabajo interrumpido no pueden superar la partición.

Esto distribuye un plan de tests, no un archivo de compilación de tests precompilado. Prepara las fuentes, herramientas y el descubrimiento necesarios en los workers; la caché compartida puede evitar repetir el trabajo de compilación elegible.

## Reejecuciones y resultados {#reruns-and-results}

Para una reejecución, incrementa `--shard-attempt` o establece `TUIST_SHARD_ATTEMPT`. De lo contrario, Struo usa el intento de ejecución de GitHub y, por defecto, es 1. `--shard-report-revision` tiene 0 como valor por defecto y puede incrementarse al corregir un informe dentro del mismo intento. Estos contadores son independientes de los reintentos de un test.

Abre **Tests → Shards** para inspeccionar el plan, el equilibrio y los workers reportados, y luego abre la ejecución de tests combinada para ver los resultados individuales. Las unidades de programación de Struo se etiquetan como **Lotes**; los casos conservan su target, suite y nombres de test nativos.

Consulta <.localized_link href="/guides/features/test-insights/struo">Struo test insights</.localized_link> para obtener más detalles sobre los informes y las limitaciones de cobertura.
