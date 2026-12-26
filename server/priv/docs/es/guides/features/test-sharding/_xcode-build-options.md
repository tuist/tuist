### Opciones de compilación {#build-options}

| Parámetro | Variable de entorno | Descripción |
|------|---------------------|-------------|
| `--shard-max <N>` | `TUIST_TEST_SHARD_MAX` | Número máximo de shards. Se usa con `--shard-max-duration` para limitar la cantidad de shards |
| `--shard-min <N>` | `TUIST_TEST_SHARD_MIN` | Número mínimo de shards |
| `--shard-total <N>` | `TUIST_TEST_SHARD_TOTAL` | Número exacto de shards (mutuamente excluyente con `--shard-min`/`--shard-max`). Con granularidad de suite, el shard final actúa como comodín |
| `--shard-max-duration <MS>` | `TUIST_TEST_SHARD_MAX_DURATION` | Duración máxima objetivo por shard en milisegundos |
| `--shard-granularity <LEVEL>` | `TUIST_TEST_SHARD_GRANULARITY` | `module` (predeterminado) distribuye módulos de tests completos entre los shards; `suite` distribuye clases de tests individuales para un balanceo más detallado |
| `--shard-reference <REF>` | `TUIST_SHARD_REFERENCE` | Identificador único para el plan de shards (derivado automáticamente en proveedores de CI compatibles) |
| `--shard-archive-path <PATH>` | `TUIST_TEST_SHARD_ARCHIVE_PATH` | Ruta donde Tuist escribe el archivo optimizado de shards en lugar de subir los productos de los tests a un almacenamiento remoto |
