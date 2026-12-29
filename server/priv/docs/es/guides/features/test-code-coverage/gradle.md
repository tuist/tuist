---
{
  "title": "Cobertura de código de Gradle",
  "titleTemplate": ":title · Cobertura de código · Funcionalidades · Guías · Tuist",
  "description": "Sube la cobertura de código de los tests de tu proyecto Gradle, medida con JaCoCo, y haz un seguimiento por archivo, por proyecto y por commit."
}
---
# Cobertura de código de Gradle {#gradle-code-coverage}

La cobertura de código te indica qué líneas de tu código han ejecutado tus tests. El plugin de Tuist para Gradle mide la cobertura de tus tareas de test con JaCoCo y la sube en cada ejecución de tests, y Tuist consolida las ejecuciones de un commit en una sola cifra, tanto para el proyecto general, como para cada proyecto de Gradle y cada archivo. La página de **Cobertura de código** la muestra por commit y como una tendencia para cada rama.

> [!IMPORTANT]
> **Requisitos**
>
> - El plugin de Gradle `dev.tuist` 0.33.0 o posterior aplicado, como se describe en <.localized_link href="/guides/get-started/gradle-project">Primeros pasos con un proyecto de Gradle</.localized_link>
> - Tu proyecto en un repositorio Git: una ejecución fuera de él sube los resultados de los tests pero no la cobertura

## Configuración {#setup}

### Activar la cobertura {#turn-coverage-on}

Activa la cobertura en el bloque `tuist` de tu `settings.gradle.kts`:

```kotlin
tuist {
    coverage {
        enabled = true
    }
}
```

O actívala para una sola invocación, como un trabajo de CI, mediante una variable de entorno, que tiene prioridad sobre la configuración en cualquier caso:

```sh
TUIST_TEST_COVERAGE=1 ./gradlew test
```

Las tareas de test con la cobertura activada y desactivada tienen entradas separadas en la caché de compilación (consulta [Impacto en el rendimiento](#performance-impact)), así que prefiere la configuración cuando tu CI y tus compilaciones locales comparten una caché de compilación: activar la cobertura solo en CI evita que reutilicen los resultados de los tests del otro.

Con la cobertura activada, el plugin aplica el plugin `jacoco` de Gradle a cada proyecto JVM. El agente de JaCoCo proviene de los repositorios de tu proyecto, tal como lo haría si aplicaras el plugin tú mismo. Un proyecto que ya configura JaCoCo mantiene sus ajustes, y sus propios informes siguen funcionando.

El plugin solo informa de la cobertura del código de tu repositorio, por lo que limita JaCoCo a este: a menos que una tarea de test establezca los `includes` de JaCoCo por sí misma, el agente solo instrumenta los paquetes de las clases que compila tu repositorio. En un paquete donde una dependencia también tiene clases, como un sustituto de test para `android.util.Log`, solo instrumenta las clases de ese paquete pertenecientes a tu repositorio. Las dependencias, el framework de Android y tus frameworks de test se ejecutan sin instrumentar, lo que mantiene pequeños los datos de JaCoCo y las entradas de la caché de compilación de las tareas de test.

Cuando la cobertura de una ejecución es parcial, el plugin registra una advertencia indicando el motivo, como por ejemplo los proyectos cuyos tests no ejecutó la compilación. Los proyectos sin tests unitarios, como una biblioteca JVM cuya tarea `test` no tiene fuentes de test o una biblioteca de Android solo con tests instrumentados, nunca se cuentan como excluidos.

### Proyectos de Android {#android-projects}

El plugin mide los tests unitarios locales de los proyectos de Android, como `testDebugUnitTest`. Los tests instrumentados que se ejecutan en un dispositivo o emulador no se miden.

Si tus tests unitarios usan Robolectric, indícale a JaCoCo que incluya las clases que carga Robolectric. Robolectric define las clases de tu app en su propio class loader, y JaCoCo omite estas clases por defecto, por lo que el código que ejecutan esos tests aparecería como no cubierto. En el `build.gradle.kts` del proyecto de Android:

```kotlin
pluginManager.withPlugin("jacoco") {
    tasks.withType<Test>().configureEach {
        extensions.configure<JacocoTaskExtension> {
            isIncludeNoLocationClasses = true
            excludes = listOf("jdk.internal.*")
        }
    }
}
```

El bloque se aplica solo cuando la cobertura está activada, porque es cuando el plugin aplica `jacoco`.

Los tests unitarios de Android se ejecutan en JUnit 4 por defecto, lo que registra la cobertura pero no [qué código ejecutó cada test](#per-test-evidence). Para registrarlo, ejecútalos en la JUnit Platform a través de JUnit Vintage.

### Rutas de cobertura {#coverage-paths}

Por defecto, Tuist mide cada archivo de tu repositorio que ejecutan tus tests. Cuando el repositorio aloja también otros proyectos, como hace un monorepo, limita la cobertura y la <.localized_link href="/guides/features/selective-testing/gradle#monorepos">selección de tests basada en cobertura</.localized_link> a los archivos que pertenecen a tu compilación con `paths`:

```kotlin
tuist {
    coverage {
        enabled = true
        paths.addAll(listOf("**", "../shared/**", "!app/src/main/java/com/example/generated/**"))
    }
}
```

- **Patrones.** Globs relativos al directorio de tu `settings.gradle.kts`, el del proyecto raíz, por lo que `**` es toda la compilación y `../shared/**` alcanza un directorio hermano. `*` y `?` se mantienen dentro de un directorio, y `**` coincide con cualquier número de directorios. Estas son las mismas reglas, relativas al mismo directorio, que los `trackedFiles` de los tests selectivos.
- **Exclusiones.** Un patrón que empieza por `!` excluye los archivos que coinciden, y tiene prioridad sobre los demás patrones. Una lista con solo exclusiones mantiene todo lo demás.
- **Compilaciones incluidas y proyectos externos.** Cuando `paths` tiene al menos un patrón que no es una exclusión, los directorios de tus compilaciones incluidas (`includeBuild`) y de los proyectos cuyo directorio está fuera del proyecto raíz (`project(":shared").projectDir = file("../shared")`) se añaden por ti, siempre que estén dentro del repositorio. Tus tests ejecutan su código, y `**` no puede alcanzarlos.

Los archivos fuera de `paths` nunca se almacenan, por lo que no aparecen en ninguna cifra, ni en la lista de archivos ni en el registro por test que lee la selección. La selección descarta un archivo modificado fuera de `paths` antes de comprobar los archivos rastreados, por lo que los archivos rastreados por defecto de Tuist solo coinciden dentro de tus rutas (consulta <.localized_link href="/guides/features/selective-testing/gradle#monorepos">Monorepos</.localized_link>). Cuando omites `paths`, no se filtra nada.

Cambiar `paths` no hace que un commit esté incompleto ni fuerza una ejecución completa. Los archivos que añades empiezan a contar desde la próxima ejecución que los mida.

### Ejecuciones en shards {#sharded-runs}

Cuando <.localized_link href="/guides/features/test-sharding/gradle">divides tus tests en shards</.localized_link>, cada shard que se ejecuta con la cobertura activada informa de la cobertura de los tests que ejecutó, y Tuist fusiona los shards de una ejecución en una sola cifra. Un shard ejecuta intencionadamente una parte del suite, por lo que no hace que la cobertura del commit esté incompleta.

### Completar cada commit en CI {#complete-each-commit}

La cobertura de un commit suele provenir de varios trabajos, como uno por cada shard. Tuist no puede saber cuándo ha terminado de informar el último de ellos, así que debes indicárselo. Una vez que haya terminado cada trabajo de test de un commit, ejecuta esto en un trabajo que dependa de todos ellos:

```sh
./gradlew tuistCoverageComplete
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
    - run: ./gradlew tuistCoverageComplete
```

Por defecto, un job se omite si falla o se omite alguno del que depende. `!cancelled()` lo ejecuta de todos modos: los tests fallidos aún habrán reportado su cobertura. Es preferible a `always()`, que también completa el commit de un workflow cancelado antes de que se ejecuten todos sus tests. En otros proveedores de CI, configura el job para que se ejecute sin importar el resultado de los jobs de tests.

Cuando un único job ejecuta todos los tests de un commit, ejecuta la tarea como un paso después de los tests en su lugar, incluso si los tests fallan: una ejecución con tests fallidos sigue reportando su cobertura.

La tarea lee el commit del `HEAD` del checkout, el commit en el que se ejecutaron tus tests; pasa `-Ptuist.coverage.commit=<sha>` para indicar otro. Imprime la cobertura del commit tal como la muestra el panel, e indica si esa cifra es parcial, por lo que la cobertura real podría ser mayor. Hasta que un commit esté completo, su cobertura se muestra como **En curso** y queda fuera de la tendencia de su rama.

Completa el commit en el que se ejecutaron tus tests. En el evento `pull_request` de GitHub, ese es el merge commit del que hace checkout `actions/checkout`, no el head del pull request, así que no pases `github.event.pull_request.head.sha` a `-Ptuist.coverage.commit` a menos que tus jobs de tests también hagan checkout.

Si nada completa un commit, Tuist lo completa dos horas después de su última carga. La cobertura que llegue más tarde aún cuenta. Cuando para entonces falta un scheme que todos tus commits recientes tenían, el commit es **Incompleto**.

## Cómo funciona {#how-it-works}

### Qué mide Tuist {#what-tuist-measures}

- **Proyectos** Cada proyecto de Gradle es un módulo en el panel, con su propia cobertura.
- **Solo código de producto** Las clases compiladas desde conjuntos de código fuente de tests son código de tests. Tuist las almacena, pero las excluye de todas las cifras.
- **Archivos de tu repositorio** Una clase cuenta para el archivo fuente del que se compiló, bajo su ruta en tu repositorio. Los fuentes generados y los archivos que Git ignora no se reportan.
- **Si cada línea se ejecutó** JaCoCo registra si el código se ejecutó, no cuántas veces, por lo que los recuentos de ejecución del panel son 0 o 1.

### Qué código ejecutó cada test {#per-test-evidence}

Para los tests que se ejecutan en la plataforma JUnit (JUnit 5 o JUnit 4 a través de JUnit Vintage), una compilación con la cobertura limitada a los tests (`coverage { scope = "test" }` o `TUIST_TEST_COVERAGE_SCOPE=test`) también registra qué código ejecutó cada test, así como lo que cada clase de test ejecutó fuera de sus propios tests, como en `@BeforeAll`. Esto es lo que permite a Tuist mantener la cobertura de los tests que una ejecución deja fuera (consulta [Tests omitidos](#skipped-tests)). No necesitas añadir nada a tus tests.

Esto funciona cuando cada JVM de test ejecuta un test a la vez, que es como Gradle ejecuta los tests a menos que actives la ejecución paralela de JUnit. Ejecutar clases de test en varias JVMs con `maxParallelForks` está bien. Los tests que se ejecutan al mismo tiempo en una JVM siguen contando en la cobertura, pero no de forma individual.

### Tests que ejecutan builds de Gradle {#testkit}

Los tests que ejecutan builds con `GradleRunner` de Gradle TestKit, como hacen los plugins de Gradle para probarse a sí mismos, ejecutan el código bajo prueba en un daemon de Gradle separado. Con Gradle 9.7 o posterior, el plugin también proporciona el agente de JaCoCo a esos daemons, por lo que el código que ejecutan los builds de un test, incluidas las clases de tu plugin desde `withPluginClasspath()`, cuenta como cobertura de ese test. No necesitas añadir nada a tus tests.

- **Versión de Gradle** Los builds de TestKit ejecutan el Gradle que ejecuta tus tests, a menos que un test elija otro con `withGradleVersion`. Antes de la 9.7, Gradle hace fallar un build de TestKit que tiene un agente de Java y usa la caché de configuración, por lo que el plugin omite los builds de TestKit cuando el build que ejecuta tus tests usa un Gradle anterior. Un test que elige una versión anterior a la 9.7 y pasa `--configuration-cache` falla con el agente, así que omite su tarea de test (consulta más abajo).
- **Argumentos JVM del daemon** El plugin pasa el agente a través de `org.gradle.jvmargs` de la JVM de test, que Gradle lee en lugar del que establece el propio `gradle.properties` de un build de TestKit. Así que, cuando tus tests configuran `org.gradle.jvmargs` para sus builds, el plugin deja esos builds sin el agente y registra una advertencia con los argumentos que encontró. Para registrarlos, configura esos argumentos en la tarea de test en su lugar, y el agente se añadirá a ellos:

  ```kotlin
  tasks.withType<Test>().configureEach {
      systemProperty("org.gradle.jvmargs", "-Xmx1g")
  }
  ```

- **Memoria** Normalmente, Gradle reutiliza sus daemons de TestKit entre las JVMs de test. Con el agente, cada JVM de test inicia sus propios daemons, por lo que `maxParallelForks` multiplica los daemons que tus tests mantienen en ejecución.
- **Omitir builds de TestKit** Desactívalo para todas las tareas de test con `coverage { testKit = false }` en `settings.gradle.kts`, o para una tarea de test con `systemProperty("tuist.coverage.testkit", "false")`. El propio código de los tests sigue contando, pero no lo que ejecutan sus builds. Con la <.localized_link href="/guides/features/selective-testing/gradle">selección de tests basada en cobertura</.localized_link>, incluye los fuentes de tu plugin en `trackedFiles` para que un cambio en ellos ejecute todos los tests.

### la caché de compilación {#build-cache}

Una tarea de test que Gradle restaura desde la caché de builds, o que está actualizada, no ejecuta tests, por lo que sus tests se omiten de la ejecución como si hubieras excluido la tarea con `-x`, y la cobertura de la ejecución es parcial. Los datos de JaCoCo restaurados con la tarea no se miden. En su lugar, la cobertura del proyecto se rellena a partir de ejecuciones anteriores, siempre que el código que ejecutaron sus tests no haya cambiado (consulta [Tests omitidos](#skipped-tests)). Un build cuyas tareas de test fueron todas restauradas sigue reportando a Tuist, como una ejecución parcial que no midió nada.

### Tests omitidos {#skipped-tests}

Cuando una ejecución omite tests, Tuist rellena lo que cubrieron a partir de una ejecución anterior, siempre que el código que ejecutaron no haya cambiado. Cuando no puede, la cobertura del commit es **Incompleto**. Lo que una ejecución omite:

- **La tarea de test de un proyecto excluida** con `-x :app:test`. Sus tests se trasladan desde la última ejecución de los mismos cuyo código no ha cambiado.
- **Una tarea de test restaurada desde la caché de builds, o actualizada** (consulta [la caché de compilación](#build-cache)). Sus tests se trasladan al igual que los de una tarea de test excluida.
- **Tests que omite la <.localized_link href="/guides/features/selective-testing/gradle">selección de tests basada en cobertura</.localized_link>**, ya sea la tarea de test completa de un proyecto o tests individuales. Se trasladan de la misma manera.
- **Los tests de algunos proyectos** con `./gradlew :core:test`, o **algunos tests** con `--tests`. La ejecución solo cubre lo que pediste, por lo que el commit está incompleto a menos que otra ejecución del commit haya ejecutado todo.
- **Una tarea de test que se detuvo en su primer fallo** (`failFast`).

Algunos tests se excluyen a propósito y no hacen que un commit esté incompleto:

- **Filtros en tu script de compilación**, como `filter { excludeTestsMatching(...) }`, que definen qué ejecuta tu suite.
- **Tareas de test que tu script de compilación desactiva**, con `enabled = false` o un `onlyIf` que las omite.
- **Tests que omite la <.localized_link href="/guides/features/test-insights/flaky-tests/gradle">cuarentena</.localized_link>.** Se excluyen como si se hubieran eliminado, por lo que las líneas que solo ellos cubrían cuentan como no cubiertas.
- **Los tests de otros shards**, cuando [divides tus tests en shards](#sharded-runs).

### Commits completos e incompletos {#commit-status}

| Estado | Significado |
| --- | --- |
| En curso | Las ejecuciones han reportado cobertura, pero `tuistCoverageComplete` aún no se ha ejecutado para el commit y su última carga fue hace menos de dos horas. |
| Completo | Cada test de las ejecuciones del commit se ejecutó, se trasladó o se excluyó a propósito. |
| Incompleto | No se pudo determinar parte de la cobertura, por lo que la cifra es un límite inferior. |
| No medido | Ninguna ejecución reportó cobertura para el commit. |

La tendencia de una rama solo incluye commits completos.

## Impacto en el rendimiento {#performance-impact}

JaCoCo instrumenta las clases a medida que la JVM de tests las carga, por lo que tus clases compiladas y las entradas de la caché de compilación de las tareas de compilación permanecen iguales con la cobertura activada o desactivada. Las tareas que leen cada configuración de dependencias, como los generadores de SBOM, también ven el agente de JaCoCo, por lo que sus resultados cambian cuando activas la cobertura. Los tests se ejecutan un poco más lento y el plugin lee los datos de JaCoCo una vez que finalizan las tareas de test. Las tareas de test con cobertura activada y desactivada tienen entradas de caché de compilación separadas, por lo que la primera ejecución con cobertura activada ejecuta los tests incluso cuando sus resultados sin cobertura están en caché.

## Limitaciones {#limitations}

- **Proyectos aislados y configuración bajo demanda.** Estas compilaciones no configuran todos los proyectos, por lo que el plugin no puede saber qué tests de proyectos omitió una ejecución, y una ejecución de los tests de algunos proyectos se considera completa.
- **Sin cobertura de pull requests de forks.** La cobertura solo la suben las ejecuciones que se autentican con Tuist, y el CI normalmente retiene los secretos y tokens de identidad de las pull requests abiertas desde forks.

## Consulta de cobertura {#querying}

La **Cobertura de código** página muestra la cifra de cada commit, sus módulos y sus archivos, con las líneas cubiertas en cada ejecución. Los mismos datos están disponibles para los agentes a través del <.localized_link href="/guides/features/agentic-coding/mcp">servidor de Model Context Protocol</.localized_link>.
