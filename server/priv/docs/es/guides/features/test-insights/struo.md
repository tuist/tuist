---
{
  "title": "Análisis de tests de Struo",
  "titleTemplate": ":title · Análisis de tests · Funcionalidades · Guías · Tuist",
  "description": "Inspecciona suites de tests de Struo, resultados individuales, fallos y duraciones en el dashboard de Tuist."
}
---
# Análisis de tests de Struo {#struo-test-insights}

<a id="once-test-insights"></a>

Struo envía los resultados de los tests a Tuist para que puedas seguir tu suite en ejecuciones locales y de CI, investigar fallos y encontrar tests lentos sin tener que recopilar informes de los workers individuales.

> [!IMPORTANTE]
> **Requisitos**
>
> - Completa <.localized_link href="/guides/get-started/struo-project">Primeros pasos con Struo</.localized_link>.
> - Usa targets de test que reporten resultados estructurados. El detalle disponible depende del tipo de target y del runner de tests.

## Reporta tus ejecuciones de tests {#report-your-test-runs}

Ejecuta la suite completa o selecciona un target:

```bash
struo test
struo test MyTests
```

Struo transmite eventos de tests nativos y publica los resultados completados en el modelo de tests compartido de Tuist. **Tests** y **Ejecuciones de tests** muestran las ejecuciones; los casos individuales también tienen un historial de tests compartido. Una <.localized_link href="/guides/features/test-sharding/struo">ejecución fragmentada alojada</.localized_link> publica un informe por worker en una ejecución combinada en lugar de contar su flujo de eventos de diagnóstico de nuevo.

## Qué se registra {#what-is-tracked}

- Targets de test, suites y casos individuales reportados.
- Resultados pasados, fallidos y omitidos, con duraciones cuando las proporciona el runner.
- Mensajes de fallo proporcionados por el runner en los informes fragmentados alojados.
- Intentos de reintento ordenados y resultados inestables cuando un test falla y luego pasa.
- Contexto de rama, commit y CI proporcionado por Struo.

La identidad del test usa el target nativo, la suite y el nombre del caso. Los ID de lote de fragmentación son unidades de planificación, no nombres de tests.

Los informes normales de `struo test` conservan los resultados y los intentos de reintento, pero actualmente no incluyen mensajes de fallo en el historial de tests compartido. Los informes fragmentados alojados pueden incluir mensajes de fallo, pero ninguna de las rutas de informes proporciona ubicaciones de origen. Guarda los logs de tu CI para los diagnósticos que no están disponibles en Tuist.

No todos los targets de test proporcionan el mismo nivel de detalle. Algunos runners reportan casos individuales, otros solo resúmenes; la ejecución exacta de archivos o casos es una funcionalidad aparte. Consulta [la cobertura del ecosistema de tests de Struo](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-test-insights#understand-current-ecosystem-coverage) antes de confiar en el análisis por caso o en una planificación detallada.

## Tests inestables {#flaky-tests}

Tuist utiliza los intentos reportados y el historial de CI para identificar resultados inconsistentes. Reportar un intento no es lo mismo que habilitar los reintentos: configura los reintentos en el runner que los admita. Consulta <.localized_link href="/guides/features/test-insights/flaky-tests/struo">Tests inestables de Struo</.localized_link> para ver la detección y el límite actual de cuarentena.

## Selección y cobertura de código {#selection-and-code-coverage}

Struo selecciona los tests de forma conservadora desde su grafo local con `--changed-path`. Los targets de test con `coverage_per_test = True` también pueden subir su cobertura con `struo test --all --coverage-report`, y restringir la selección del grafo a los tests que un cambio puede afectar con `--coverage-selection`. Consulta la <.localized_link href="/guides/features/test-code-coverage/struo">cobertura de código de Struo</.localized_link> y los <.localized_link href="/guides/features/selective-testing/struo">tests selectivos para Struo</.localized_link>. Un informe de tests ordinario o un plan de shards no alimenta el panel de Code Coverage.

## Solución de problemas {#troubleshooting}

Si falta una ejecución, comprueba que el proveedor de caché efectivo haga referencia a tu proyecto de Tuist y vuelve a autenticarte con `struo auth login --provider tuist`. Los informes en vivo se realizan por mejor esfuerzo y no convierten un comando de test exitoso en un fallo si el servicio de informes no está disponible.

Los resúmenes de ejecución y los fallos de tests estructurados no son logs de proceso completos. Este servidor actualmente no ingiere el flujo de logs de acciones sin procesar de Struo; guarda los logs de tu CI para la salida que no se incluye en los resultados estructurados.
