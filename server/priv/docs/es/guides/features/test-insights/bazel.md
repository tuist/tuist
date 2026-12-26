---
{
  "title": "Análisis de tests de Bazel",
  "titleTemplate": ":title · Análisis de tests · Funcionalidades · Guías · Tuist",
  "description": "Sigue las analíticas de tests de Bazel en el panel de Tuist para monitorizar el rendimiento y la fiabilidad de los tests."
}
---
# Análisis de tests de Bazel {#bazel-test-insights}

> [!IMPORTANT]
> **Requisitos**
>
> - Un workspace de Bazel conectado mediante `tuist bazel setup`, como se describe en <.localized_link href="/guides/get-started/bazel-project">Primeros pasos con un proyecto de Bazel</.localized_link>.

`tuist bazel setup` configura el reporte por caso en `.bazelrc.tuist`, de modo que un `bazel test` normal reporta casos de test individuales a los mismos paneles que usan el resto de sistemas de compilación:

```bash
bazel test //app:tests
```

Para aplicar también la <.localized_link href="/guides/features/test-insights/flaky-tests/bazel">cuarentena</.localized_link>, ejecuta los tests a través del wrapper de Tuist. Los argumentos después de `--` se reenvían a `bazel test`:

```bash
tuist bazel test -- //app:tests
```

## Qué se registra {#what-is-tracked}

Tuist analiza los reportes `test.xml` y captura la salida `test.log` que Bazel genera para cada target de test, y luego los consolida en el modelo compartido de ejecuciones de tests. Cada ejecución registra:

- El estado de aprobado, fallido y omitido de cada caso de test, junto con su duración.
- La estructura de target, clase y suite de los tests.
- Los reintentos, cuando Bazel está configurado para reintentar tests inestables.
- La salida de fallo, capturada del `test.log` del target.

Las **Ejecuciones de tests**, **Casos de test**, y las páginas de tests individuales funcionan de la misma manera para Bazel que para el resto de sistemas de compilación.

## Generación de reportes JUnit por caso {#per-case-junit-reports}

Las filas por caso dependen de que el target de test escriba un `test.xml` de JUnit en la ruta `$XML_OUTPUT_FILE` que proporciona Bazel. Cuando el runner no escribe uno, Bazel recurre a un reporte sintético de un solo caso con el nombre del target, y Tuist muestra una única fila por target (etiquetada como **target de Bazel** en la lista de Casos de test) con el `test.log` sin procesar aún disponible en la página de la ejecución.

La mayoría de las reglas de test de Bazel ya generan un `test.xml` real:

- `java_test` y `kt_jvm_test`: JUnit viene integrado.
- `cc_test` con GoogleTest: el runner escribe JUnit cuando se compila con un gtest reciente; las configuraciones más antiguas necesitan `--gtest_output=xml:$XML_OUTPUT_FILE`.
- `py_test`: usa pytest con `--junitxml=$XML_OUTPUT_FILE`, o el runner de pytest de `rules_python`.
- `go_test`: pasa `go test -json` por `gotestsum --junitfile=$XML_OUTPUT_FILE`, o envuélvelo con un script auxiliar que emita JUnit.

`rust_test` de `rules_rust` y `rules_rs` ejecuta el arnés estándar `libtest`, que no escribe JUnit en Rust estable. Envuelve el target de test con un script que analice la salida de `libtest` y escriba JUnit en `$XML_OUTPUT_FILE`; así mantienes las filas por caso en Tuist y la misma ejecución sigue siendo un único target de test de Bazel.

## Identidad del test {#test-identity}

Los casos se identifican por la etiqueta del target, el nombre de la clase (o el nombre de la suite como alternativa) y el nombre del test. Esto mantiene separados los métodos con el mismo nombre en distintas clases. Los reportes más antiguos que usaban un nombre de suite contenedor diferente conservan su historial bajo la identidad antigua; los cambios de estado aplicados a la identidad antigua deben reaplicarse a la nueva, y el comando te avisa cuando un fallo coincide con una identidad antigua para que sepas qué política mover.

## Proporcionar contexto de CI {#providing-ci-context}

Tuist lee la información del commit y la rama de git de los metadatos de compilación de Bazel para que las ejecuciones sobre el mismo commit puedan compararse entre entornos. La mayoría de los sistemas de integración continua ya configuran estos datos; cuando el tuyo no lo hace, pásalos explícitamente:

```bash
tuist bazel test -- \
  --build_metadata=CI=true \
  --build_metadata=GIT_COMMIT="$GIT_COMMIT" \
  --build_metadata=GIT_BRANCH="$GIT_BRANCH" //app:tests
```

La misma flag `--build_metadata` es la que describe la página de <.localized_link href="/guides/features/build-insights/bazel#custom-metadata">análisis de compilaciones de Bazel</.localized_link> para etiquetar invocaciones, por lo que un único conjunto de flags cubre ambas secciones.

## Tests inestables y cuarentena {#flaky-tests-and-quarantine}

Los reintentos, la detección de inestabilidad entre ejecuciones y la cuarentena por caso (Silenciar y Omitir) funcionan a través de `tuist bazel test`. Consulta <.localized_link href="/guides/features/test-insights/flaky-tests/bazel">Tests inestables de Bazel</.localized_link> para ver el flujo de trabajo completo.

## Retención de datos {#data-retention}

Tuist conserva la invocación de Bazel que generó una ejecución de tests, sus logs y los registros pendientes de ingesta de tests durante 90 días. Los casos de test y su historial de ejecuciones usan el mismo modelo que el resto de sistemas de compilación y no están cubiertos por ese periodo. Consulta la <.localized_link href="/guides/server/data-retention">retención de datos</.localized_link> para ver la política completa.
