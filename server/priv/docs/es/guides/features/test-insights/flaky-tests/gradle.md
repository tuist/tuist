---
{
  "title": "Tests inestables de Gradle",
  "titleTemplate": ":title · Tests inestables · Análisis de tests · Funcionalidades · Guías · Tuist",
  "description": "Detecta, gestiona y pon en cuarentena tests inestables en proyectos de Gradle con Tuist."
}
---
# Tests inestables de Gradle {#gradle-flaky-tests}

> [!IMPORTANTE]
> **Requisitos**
>
> - <.localized_link href="/guides/features/test-insights/gradle">Análisis de tests de Gradle</.localized_link> configurado.

<!-- @snippet: ./_intro -->

![Página de tests inestables](/images/guides/features/test-insights/flaky-tests-page.png)

## Cómo funciona la detección de tests inestables {#how-it-works}

Tuist detecta tests inestables de dos maneras:

### Reintentos de tests {#test-retries}

Cuando ejecutas tests con funcionalidad de reintento, Tuist analiza los resultados de cada intento. Si un test falla en algunos intentos pero pasa en otros, se marca como inestable.

Puedes usar el [plugin Test Retry](https://github.com/gradle/test-retry-gradle-plugin) o un mecanismo similar para reejecutar tests fallidos. Tuist detectará los tests que pasen en algunos intentos pero fallen en otros.

Añade el plugin a tu `build.gradle.kts`:

```kotlin
plugins {
    id("org.gradle.test-retry") version "1.6.2"
}

tasks.test {
    retry {
        maxRetries = 3
        maxFailures = 5
        failOnPassedAfterRetry = false
    }
}
```

![Detalle de caso de test inestable](/images/guides/features/test-insights/flaky-test-case-detail.png)

### Detección entre ejecuciones {#cross-run-detection}

Incluso sin reintentos de tests, Tuist puede detectar tests inestables comparando resultados entre distintas ejecuciones de CI en el mismo commit y el mismo proyecto de Gradle. Si un test pasa en una ejecución de CI pero falla en otra para el mismo commit y proyecto, la ejecución fallida se marca como inestable.

El proyecto de Gradle forma parte de la clave de comparación porque el mismo test puede comportarse de forma determinista y distinta entre proyectos; por ejemplo, una clase de test compartida compilada con diferentes dependencias o ejecutada en un fixture de módulo distinto. Dos ejecuciones del mismo commit en proyectos de Gradle diferentes se tratan como variantes de ejecución separadas y no se marcarán entre sí como inestables.

Esto es especialmente útil para detectar tests inestables que no fallan con la suficiente consistencia como para ser detectados por los reintentos, pero que aun así causan fallos intermitentes en la CI.

<!-- @snippet: ./_managing -->

## Cuarentena de tests inestables {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

Un test en cuarentena está en uno de estos dos modos:

- **Silenciado**: el test sigue ejecutándose, pero el plugin establece `ignoreFailures = true` y solo vuelve a fallar la compilación en fallos no puestos en cuarentena. Los fallos siguen alimentando el detector de tests inestables, por lo que puedes seguir observando el test sin romper la compilación. Elige esto para un test que estés investigando activamente.
- **Omitido**: el plugin filtra el test mediante `excludeTestsMatching` de Gradle, por lo que nunca se inicia. No produce nuevos resultados y desaparece del panel de tests inestables hasta que lo vuelvas a habilitar. Elige esto cuando el test esté roto, sea lento o sea tan persistentemente inestable que ejecutarlo solo desperdicie minutos de CI.

<!-- @snippet: ./_quarantined-passing -->

### Habilitar la cuarentena {#enabling-quarantine}

La cuarentena se **habilita automáticamente en la CI** (cuando la variable de entorno `CI` está definida) y se deshabilita para las compilaciones locales. El plugin obtiene la lista de tests en cuarentena del servidor de Tuist antes de cada tarea de test; los tests silenciados se ejecutan con normalidad y sus fallos se enmascaran, los tests omitidos se filtran.

Puedes controlar esto explícitamente en tu `settings.gradle.kts`:

```kotlin
tuist {
    testQuarantine {
        enabled = true  // or false to disable
    }
}
```

Cuando `enabled` no está definido, usa la autodetección por defecto: habilitado en la CI, deshabilitado en local.

## Pruebas de estrés para tests nuevos {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

Un caso de test se considera nuevo cuando no se ha ejecutado en la CI en los últimos 90 días en la rama por defecto del proyecto, o en un commit que haya aterrizado en ella desde entonces. Con una cola de merge, un caso de test ejecutado por la cola se conoce una vez que el commit de la cola aterriza, y sigue siendo nuevo si la cola lo descarta. Los commits se comparan a través del <.localized_link href="/guides/features/test-insights/gradle#git-history">historial de Git</.localized_link> que Tuist recopila en la CI.

<!-- @snippet: ./_stress-modes -->

Decláralo en `settings.gradle.kts`, o establece `TUIST_TEST_STRESS_NEW_TESTS` para variar el modo por cada lane de CI:

```kotlin
tuist {
    stressNewTests {
        mode = "report" // or "enforce"
    }
}
```

A diferencia de la cuarentena, la barrera no tiene un valor por defecto consciente de la CI. Sin `mode` definido, no se ejecuta en ningún sitio.

<!-- @snippet: ./_stress-reruns -->

Cada reejecución es una compilación anidada de Gradle filtrada para ese único caso de test, por lo que cada reejecución obtiene una JVM de test nueva.

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
