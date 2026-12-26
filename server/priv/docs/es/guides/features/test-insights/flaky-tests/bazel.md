---
{
  "title": "Tests inestables de Bazel",
  "titleTemplate": ":title · Tests inestables · Análisis de tests · Funcionalidades · Guías · Tuist",
  "description": "Detecta tests inestables de Bazel, silencia sus fallos y omite los targets en cuarentena."
}
---
# Tests inestables de Bazel {#bazel-flaky-tests}

> [!IMPORTANT]
> **Requisitos**
>
> - <.localized_link href="/guides/features/test-insights/bazel">Análisis de tests de Bazel</.localized_link> configurado mediante `tuist bazel setup`.

<!-- @snippet: ./_intro -->

## Cómo funciona la detección de tests inestables {#how-it-works}

Tuist utiliza los casos individuales de los informes `test.xml` de Bazel para detectar resultados inconsistentes entre reintentos y entre ejecuciones del mismo commit y selección de targets en integración continua. Las ejecuciones locales siguen siendo visibles, pero no marcan automáticamente los casos de test como inestables.

### Reintentos de tests {#test-retries}

Los reintentos son opcionales e independientes de la cuarentena. `--flaky_test_attempts=3` habilita hasta **tres intentos totales de Bazel** por test, no tres reintentos adicionales. Mantén tu configuración de reintentos existente en `.bazelrc` o pásala explícitamente:

```sh
tuist bazel test -- --flaky_test_attempts=3 //app:tests
```

Los reintentos deben ejecutarse realmente para que Tuist pueda observar sus resultados. El resumen de inestabilidad de un target de Bazel por sí solo no identifica qué caso individual fue inestable.

### Detección entre ejecuciones {#cross-run-detection}

Comparar ejecuciones requiere metadatos de commit y rama. Proporciónalos cuando tu entorno de compilación no los publique ya:

```sh
tuist bazel test -- \
  --build_metadata=CI=true \
  --build_metadata=GIT_COMMIT="$GIT_COMMIT" \
  --build_metadata=GIT_BRANCH="$GIT_BRANCH" //app:tests
```

Los casos se identifican por la etiqueta del target, el nombre de la clase (o el nombre del suite como alternativa) y el nombre del test, como se describe en <.localized_link href="/guides/features/test-insights/bazel">Análisis de tests de Bazel</.localized_link>.

<!-- @snippet: ./_managing -->

## Cuarentena de tests inestables {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

`tuist bazel test` obtiene la política de cuarentena antes de cada invocación y la aplica a la ejecución subyacente de `bazel test`. El `bazel test` normal sigue informando de los resultados de los tests, pero no aplica la cuarentena:

```sh
tuist bazel test -- //app:tests
```

Los argumentos después de `--` se reenvían a `bazel test`. Usa `--path` para seleccionar el proyecto y el directorio de trabajo, y `--bazel` para seleccionar un ejecutable diferente como `bazelisk`. Una configuración de Bazel con nombre como `--config=ci` es opcional y funciona de la misma manera.

### Silenciar {#mute}

Usa **Silenciar** como el flujo de trabajo de cuarentena principal. Los casos silenciados siguen ejecutándose, sus fallos continúan siendo visibles y los casos hermanos sanos siguen afectando al resultado. Tuist cambia el código de salida de fallo de test de Bazel a éxito solo cuando los informes atribuyen cada fallo en cada target fallido a un caso silenciado. Los errores de compilación, los tiempos de espera, las ejecuciones interrumpidas, los informes faltantes o incompletos, y los fallos fuera del conjunto silenciado mantienen el estado de fallo de Bazel.

### Omitir {#skip}

Omitir funciona por target de Bazel: omitir un caso excluye todo su target, incluidos los casos sanos, porque Bazel no puede filtrar casos individuales para cada framework de tests. Prefiere **Silenciar** a menos que pretendas excluir el target completo. El comando imprime cada etiqueta de target excluido para que los registros de compilación muestren lo que la política de cuarentena dejó fuera.

Si un target omitido ya no existe, Tuist lo menciona en una advertencia y se ejecuta sin esa exclusión. Devuelve los casos obsoletos a **Habilitado** para eliminar sus políticas permanentemente. Si no quedan targets de tests, Bazel mantiene su estado de salida normal de "no se han encontrado tests".

<!-- @snippet: ./_quarantined-passing -->

### Volver a ejecutar tests en cuarentena {#running-quarantined-tests-again}

Para investigar o validar una corrección, omite la política de cuarentena:

```sh
tuist bazel test --no-quarantine -- --nocache_test_results //app:tests
```

Devuelve el caso a **Habilitado** para incluir su target en las ejecuciones normales posteriores. Los casos omitidos no producen nuevas ejecuciones hasta que se incluyen explícitamente, por lo que una automatización basada en nuevas ejecuciones exitosas necesita una ejecución de validación antes de poder recuperarlos.

### Limitaciones {#limitations}

- Un `--build_event_json_file` o `--target_pattern_file` explícito no se puede combinar con la cuarentena activa. Pasa los patrones de target directamente.
- Si Tuist no puede obtener la política de cuarentena, el comando se detiene antes de ejecutar los tests. Nunca aplica una política parcial. Usa `--no-quarantine` cuando quieras ejecutar intencionadamente sin ella.
- Un fallo que coincide con un silencio registrado bajo una identidad basada en suites más antigua sigue siendo bloqueante, y el comando indica la política a reaplicar.

Consulta los [filtros de tests](https://bazel.build/docs/user-manual#test-filter), [opciones de comando](https://bazel.build/reference/command-line-reference), y [descripciones de eventos de compilación](https://bazel.build/remote/bep-glossary) para el comportamiento subyacente.

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
