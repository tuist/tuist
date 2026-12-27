---
{
  "title": "Gradle",
  "titleTemplate": ":title · Tests selectivos · Funcionalidades · Guías · Tuist",
  "description": "Omite los tests que tu cambio no puede afectar en un proyecto de Gradle, usando la cobertura de código por test de ejecuciones anteriores."
}
---
# Tests selectivos para Gradle {#selective-testing-for-gradle}

El plugin de Gradle de Tuist puede omitir los tests que tu cambio no puede afectar. Consulta a Tuist para saber a qué tests puede llegar el cambio desde la última ejecución completa, basándose en la cobertura de código que registró cada test en ejecuciones anteriores, y ejecuta solo esos.

## Requisitos {#requirements}

- El plugin de Gradle `dev.tuist` aplicado, como se describe en <.localized_link href="/guides/get-started/gradle-project">Primeros pasos con un proyecto de Gradle</.localized_link>
- <.localized_link href="/guides/features/test-code-coverage/gradle">Cobertura de código</.localized_link> activada para tus compilaciones de CI: las compilaciones que ejecutan todos los tests también registran la cobertura de cada test, que es lo que cada compilación selecciona por
- Tests en la plataforma JUnit (JUnit 5, o JUnit 4 a través de Vintage), que registran qué archivos ejecuta cada test
- Tu proyecto en un repositorio de Git
- **Ejecuciones completas de tests, con la frecuencia suficiente.** Una compilación de todos los tests se convierte en una línea base, y una compilación selectiva se compara con una reciente en el historial de su commit. Con el plugin de Gradle 0.33.0 o posterior, las <.localized_link href="/guides/features/selective-testing#branch-rules">reglas de rama</.localized_link> de tu proyecto deciden cuáles son esas compilaciones de CI: por defecto, cada compilación en tu rama por defecto. Con una versión anterior, configúralas tú mismo como [Ejecutar todos los tests tú mismo](#running-every-test-yourself) describe.

## Configuración {#setup}

Configura la estrategia de cobertura en el bloque `tuist` de tu `settings.gradle.kts`, junto a la cobertura:

```kotlin
tuist {
    coverage {
        enabled = true
    }
    selectiveTesting {
        strategy = "coverage"
    }
}
```

Una compilación local, desde la línea de comandos o tu IDE, ejecuta todos los tests, como lo haría sin Tuist. Para seleccionar también localmente, establece `local = true`:

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        local = true
    }
}
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` activa la selección local para una compilación, y `TUIST_TEST_SELECTIVE_TESTING_LOCAL=0` la desactiva, independientemente de lo que indique la configuración. La salida de una compilación que omite tests indica cuántos se han omitido.

### Reglas de rama en CI {#branch-rules-on-ci}

En CI, las <.localized_link href="/guides/features/selective-testing#branch-rules">reglas de rama</.localized_link> de tu proyecto deciden si cada compilación selecciona o ejecuta todos los tests, y si registra lo que ejecutó cada test, por lo que el mismo `./gradlew test` funciona en cada rama. Por defecto, las compilaciones en tu rama por defecto ejecutan todos los tests y registran lo que ejecutó cada uno cuando esa evidencia necesita renovarse, y todas las demás ramas seleccionan. Cambia las reglas en **Ajustes del proyecto → Selección de tests** en el panel de control. <.localized_link href="/guides/features/selective-testing#branch-rules">Reglas de rama</.localized_link> tiene ejemplos para un equipo que hace push directamente a la rama por defecto, ramas de release y colas de merge.

Las reglas necesitan el plugin de Gradle 0.33.0 o posterior. Con una versión anterior, cada compilación en CI selecciona, así que ejecuta todos los tests tú mismo como [Ejecutar todos los tests tú mismo](#running-every-test-yourself) describe.

### Archivos rastreados {#tracked-files}

Algunos archivos afectan a los tests sin aparecer en la cobertura, como los fixtures y recursos que lee un test. Inclúyelos en `trackedFiles`, como globs relativos a tu proyecto raíz: un cambio en uno de ellos ejecutará todos los tests. Un patrón que empieza por `!` excluye archivos, incluidos los que Tuist rastrea por defecto.

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        trackedFiles.addAll(listOf("app/src/test/resources/**", "!**/*.md"))
    }
}
```

> [!NOTE]
> **Los valores por defecto coinciden en cualquier lugar, tus patrones coinciden en tu build**
>
> - **Valores por defecto de Tuist** coinciden en cualquier profundidad del repositorio: scripts de compilación (`*.gradle`, `*.gradle.kts`), `gradle.properties`, catálogos de versiones, `gradle.lockfile`, las propiedades del wrapper de Gradle, `buildSrc/**`, `build-logic/**` y fijaciones de toolchain (`.java-version`, `.sdkmanrc`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/gradle.properties` coincide con el archivo en tu build, en cualquier directorio superior y en cualquier otro proyecto del repositorio.
> - **Tus patrones**, incluidas las exclusiones, son relativos al directorio de tu proyecto raíz. Con el proyecto raíz en `android/`, `app/src/test/resources/**` rastrea `android/app/src/test/resources/**`, y `!**/*.md` deja de rastrear archivos Markdown solo bajo `android/`.
>
> Por lo tanto, una exclusión no puede evitar que los archivos de otro proyecto coincidan con un valor por defecto. Usa [rutas de cobertura](#monorepos) para eso.

### Monorepos {#monorepos}

Los archivos rastreados por defecto coinciden en cualquier profundidad, por lo que en un repositorio que contiene otros proyectos, un cambio en el `gradle.properties` o `mise.toml` de otro proyecto ejecutará todos tus tests. Nombra los archivos que pertenecen a tu build con las <.localized_link href="/guides/features/test-code-coverage/gradle#coverage-paths">rutas de cobertura</.localized_link>:

```kotlin
tuist {
    coverage {
        enabled = true
        paths.addAll(listOf("**", "../shared/**"))
    }
    selectiveTesting {
        strategy = "coverage"
    }
}
```

Tuist las aplica en dos pasos:

1. **Primero las rutas.** Los archivos modificados fuera de tus rutas se descartan: no seleccionan ningún test y nunca ejecutan todos los tests.
2. **Archivos rastreados sobre lo que queda.** Los patrones de archivos rastreados, incluidos los valores por defecto de Tuist, se comparan con los archivos modificados restantes.

`paths` no desactiva ningún valor por defecto; decide qué archivos ven los valores por defecto. Para un proyecto raíz en `android/` con `paths` configurado como `**`, un cambio en `server/mise.toml` se descarta en el primer paso, mientras que un cambio en `android/gradle.properties` sigue coincidiendo con el valor por defecto `**/gradle.properties` y ejecuta todos los tests. Para dejar de rastrear uno de tus propios archivos, añade un patrón `!` a [`trackedFiles`](#tracked-files).

Los directorios de tus included builds y de los proyectos fuera del directorio de tu proyecto raíz, cuando están dentro del repositorio, se añaden a tus rutas automáticamente. Un test que ejecuta código fuera de tus rutas no se selecciona cuando ese código cambia, así que incluye el código compartido que ejecutan tus tests. Sin `paths`, todo el repositorio cuenta.

### Ejecutar todos los tests tú mismo {#running-every-test-yourself}

> [!WARNING]
> **Estos ajustes anulan las reglas de rama**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` y un `scope` en `coverage` tienen prioridad sobre lo que decidan las reglas de rama de tu proyecto. Úsalos con un plugin de Gradle anterior a la versión 0.33.0, que ignora las reglas, o para hacer que un job se comporte de forma diferente a propósito.

Desactiva la selección para las compilaciones que deban ejecutar todos los tests, como el trabajo de CI de tu rama predeterminada, mediante `TUIST_TEST_SELECTIVE_TESTING=0`.

#### Registrar lo que ejecutó cada test {#recording-what-each-test-executed}

Tuist selecciona en función del código que ejecutó cada test, lo cual solo registran las compilaciones con cobertura limitada a los tests. Sin un alcance propio, las reglas de rama lo eligen. Con un plugin anterior, la cobertura se limita a los tests por defecto cuando se establece la estrategia de cobertura, incluso en compilaciones que desactivan la selección. Limita la cobertura a la compilación para reportar solo la cobertura de la compilación:

```kotlin
tuist {
    coverage {
        enabled = true
        scope = "run"
    }
}
```

Cualquiera de las dos delimitaciones reporta las mismas cifras de cobertura. `TUIST_TEST_COVERAGE` (`1`/`0`) activa o desactiva la cobertura y `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) establece su delimitación para una compilación, independientemente de lo que diga la configuración, para que tu CI pueda registrar solo en la rama principal:

| Lo que hace la compilación | Comando |
| --- | --- |
| Ejecuta todos los tests y registra lo que ejecutó cada uno (rama principal) | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| Ejecuta todos los tests y reporta la cobertura | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| Selecciona, reporta la cobertura y registra lo que ejecutó cada test | `TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| Selecciona y reporta la cobertura | `TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| Selecciona, sin cobertura | `TUIST_TEST_COVERAGE=0 ./gradlew test` |

Los comandos asumen que la cobertura está activada en tu configuración (`coverage { enabled = true }`); `TUIST_TEST_COVERAGE=1` la activa para una compilación cuando no lo está.

Una compilación que selecciona sin registrar lo indica en su salida. No actualiza los criterios de selección de Tuist: un test que aprueba se vuelve a decidir a partir de los mismos registros la próxima vez, y un test añadido desde la última compilación con registro siempre se ejecuta. Una compilación sin cobertura tampoco deja rastro para selecciones posteriores cuando un test falla. Mantén las compilaciones con registro en tu rama principal: actualizan los registros y detectan lo que una selección omitió.

## Cómo funciona {#how-it-works}

Cada compilación que ejecuta tareas de tests, como `./gradlew test`, `check` o `build`, pregunta a Tuist qué tests puede afectar tu cambio antes de ejecutarlos, e imprime lo que ha decidido:

```text
Tuist: Coverage-based test selection: 12 of 340 tests selected, 328 skipped.
Tuist: No test selected in :feature:settings, so their test tasks are skipped.
```

- Un proyecto sin ningún test seleccionado omite sus tareas de tests. En los demás proyectos, los tests que Tuist no seleccionó se excluyen mediante filtros de tests.
- Los tests nuevos, los tests que fallaron la última vez, los tests en un archivo de tests modificado y los tests sin cobertura registrada siempre se ejecutan. Un test parametrizado se ejecuta completo siempre que se ejecute su método.
- Los filtros forman parte de la clave de caché de compilación de cada tarea de tests, por lo que una ejecución selectiva nunca reutiliza los resultados de una ejecución que haya seleccionado otros tests. Una selección sin cambios mantiene la caché de configuración.
- Con <.localized_link href="/guides/features/test-sharding/gradle">sharding de tests</.localized_link>, `tuistPrepareTestShards` selecciona una vez y planifica solo los tests seleccionados, y cada shard omite el resto.
- Los tests en cuarentena siguen omitiéndose como antes.

A veces la cobertura no se aplica, y la salida indica el motivo: se ejecutan todos los tests. Esto ocurre cuando no hay una línea base reciente, o cuando cambia un archivo que puede afectar a cualquier test, como un script de compilación, un catálogo de versiones, `gradle.properties`, el wrapper de Gradle o uno de tus [archivos rastreados](#tracked-files), o cuando Tuist no tiene los archivos del commit extraído o la línea base para compararlos (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: Coverage-based test selection not applied: tracked_file_changed (gradle/libs.versions.toml); every test runs.
```

Los cambios sin confirmar en archivos que Git rastrea también cuentan como cambios, y cuando hacen que se ejecuten todos los tests, la advertencia enumera hasta cinco de ellos. Los archivos no rastreados, como los que genera un trabajo de CI, no cuentan. Un archivo modificado que no está incluido en la cobertura de ningún test ni es rastreado por ningún patrón no selecciona ningún test. La selección nunca hace que tu compilación falle: si no se puede acceder a Tuist, se ejecutan todos los tests.

> [!NOTE]
> **Limitaciones**
>
> La selección lee la configuración de cada proyecto, por lo que está desactivada en compilaciones con Isolated Projects o configuración bajo demanda. Los tests que ejecutan compilaciones de Gradle con TestKit, como hacen los tests de los plugins de Gradle, se seleccionan por el código que ejecutan sus compilaciones solo con Gradle 9.7 o posterior (consulta <.localized_link href="/guides/features/test-code-coverage/gradle#testkit">Tests que ejecutan compilaciones de Gradle</.localized_link>); con una versión anterior de Gradle, incluye las fuentes del plugin en `trackedFiles`. La cobertura solo ve el código que ejecuta un test: un test cuyas entradas reales son fixtures, recursos, la red o el entorno puede fallar sin que cambie ningún código cubierto, por eso las ejecuciones completas en tu rama por defecto son importantes.

> [!TIP]
> **Cobertura de tests**
>
> El informe de cobertura de una ejecución selectiva omite los tests que saltó. En su lugar, la <.localized_link href="/guides/features/test-code-coverage/gradle">cobertura de código</.localized_link> de Tuist arrastra la cobertura de estos tests desde una ejecución anterior, por lo que la cifra para el commit se mantiene intacta.
