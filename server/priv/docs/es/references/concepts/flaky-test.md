---
{
  "title": "¿Qué es un test inestable? Causas, detección y correcciones",
  "titleTemplate": ":title · Tuist",
  "description": "Un test inestable pasa y falla con el mismo código. Aprende las causas más comunes, cómo funciona la detección de tests inestables en Xcode, Gradle y Bazel, y cómo medir la inestabilidad."
}
---
# ¿Qué es un test inestable? {#what-is-a-flaky-test}

Un test inestable es un test automatizado que tanto pasa como falla al ejecutarse contra el mismo código, sin que haya cambiado nada en el código bajo prueba ni en el propio test. Su resultado depende de algo que el test no controla, como el tiempo de ejecución, el orden en que se ejecutan los tests, el estado que dejó otro test, la máquina en la que se ejecuta o un servicio al que llama por la red. Por lo tanto, un fallo inestable no dice nada fiable sobre el cambio que se está probando, y eso es lo que hace que los tests inestables sean costosos: hay que investigar o reintentar cada resultado en rojo antes de que alguien pueda confiar en él.

La inestabilidad es común a cualquier escala. Google informó que aproximadamente el 1,5 % de todas sus ejecuciones de tests producía un resultado inestable y que casi el 16 % de sus tests mostraban algún nivel de inestabilidad ([Tests inestables en Google y cómo los mitigamos](https://testing.googleblog.com/2016/05/flaky-tests-at-google-and-how-we.html), 2016).

## Cómo se manifiestan los tests inestables {#how-flaky-tests-show-up}

Un test solo se considera inestable cuando ha producido ambos resultados para la misma entrada. En la práctica, esa evidencia proviene de uno de estos tres lugares:

- **Reintentos dentro de una ejecución.** Un test falla, el runner lo reintenta y el reintento pasa. Esta es la señal más económica y la mayoría de los runners de tests pueden generarla.
- **Ejecuciones contradictorias del mismo commit.** Dos ejecuciones de CI del mismo commit y configuración reportan resultados diferentes para un test, por ejemplo, una ejecución en el pull request y una reejecución después de que alguien hace clic en reintentar.
- **Repetición deliberada.** Un test se ejecuta muchas veces seguidas a propósito para ver si alguna vez falla. Así es como los equipos confirman una inestabilidad sospechada o comprueban que un nuevo test es estable antes de integrarlo.

Los resultados solo cuentan como evidencia de inestabilidad cuando todo lo importante es igual: el commit, la configuración de compilación, el dispositivo o simulador, la versión del sistema operativo y la toolchain. Un test que falla en iOS 17 y pasa en iOS 18 puede tener un bug real y determinista en uno de ellos.

## Cómo funciona la detección de tests inestables en cada sistema de compilación {#how-it-works-per-build-system}

Cada toolchain puede reintentar y repetir tests, pero registran y reportan los resultados de forma diferente.

### Xcode {#xcode}

`xcodebuild` y los test plans admiten la repetición de tests. `-retry-tests-on-failure` vuelve a ejecutar un test que falla, `-test-iterations <n>` establece cuántos intentos se permiten y `-run-tests-until-failure` repite un test hasta que falla, lo cual es útil para reproducir una inestabilidad sospechada. Los test plans exponen las mismas opciones como un modo de repetición de tests, más una opción para ejecutar los tests en orden aleatorio, lo que revela dependencias de orden ocultas.

Cada intento se almacena en el bundle `.xcresult`, por lo que un test que falló y luego pasó en el reintento es visible allí. Xcode no guarda el historial entre ejecuciones, por lo que detectar inestabilidades que nunca se reintentan en la misma ejecución requiere comparar los bundles de resultados de diferentes ejecuciones del mismo commit.

### Gradle {#gradle}

La tarea `Test` de Gradle no reintenta los tests fallidos por sí sola. El [plugin Test Retry](https://github.com/gradle/test-retry-gradle-plugin) (`org.gradle.test-retry`) añade un bloque `retry` a las tareas `Test`, con opciones como `maxRetries` y `failOnPassedAfterRetry`. Un test que falla y luego pasa aparece con ambos intentos en los reportes de tests y en el XML de JUnit. Los frameworks de tests añaden sus propias herramientas de repetición, como `@RepeatedTest` de JUnit 5.

La caché de compilación de Gradle también puede ocultar la inestabilidad: una tarea `Test` cacheable con entradas sin cambios se restaura desde la caché en lugar de ejecutarse, por lo que un test que pasó una vez sigue pasando sin ejecutarse. Cuando midas la inestabilidad, fuerza la ejecución de los tests con `--rerun-tasks` o ejecutando la tarea `Test` con la caché de compilación deshabilitada.

### Bazel {#bazel}

Bazel tiene soporte integrado. Marcar un target de test con `flaky = True` hace que Bazel lo ejecute hasta tres veces y falle solo si todos los intentos fallan. El flag `--flaky_test_attempts` establece el número de intentos sin cambiar el target, y el resultado del target se reporta como `FLAKY` cuando pasa después de un intento fallido. Para medir la inestabilidad a propósito, `--runs_per_test=<n>` ejecuta un test muchas veces, y `--runs_per_test_detects_flakes` reporta un shard como `FLAKY` cuando al menos una ejecución pasa y otra falla.

Bazel almacena en caché los resultados de los tests de la misma manera que almacena los resultados de compilación. Un test que pasó con las mismas entradas se reporta como `(cached) PASSED` sin ejecutarse de nuevo, tanto localmente como desde una caché remota. Usa `--cache_test_results=no` (o `--nocache_test_results`) cuando necesites ejecuciones frescas. La documentación de Bazel también desaconseja depender de `flaky = True`, porque oculta permanentemente los fallos que reintenta.

### Otros runners de tests {#other-test-runners}

El mismo patrón existe en casi todas partes: pytest tiene el plugin `pytest-rerunfailures`, Jest tiene `jest.retryTimes()`, y el ExUnit de Elixir tiene `mix test --repeat-until-failure` e imprime la semilla aleatoria que usó para que un fallo dependiente del orden pueda reproducirse con `--seed`.

## Causas comunes de los tests inestables {#common-causes}

Un estudio empírico de tests inestables en proyectos de código abierto ([Luo et al., FSE 2014](https://doi.org/10.1145/2635868.2635920)) encontró que la espera asíncrona, la concurrencia y la dependencia del orden de los tests son las causas raíz más comunes. La siguiente lista cubre esas y las otras causas con las que los equipos se encuentran más a menudo.

- **Esperas asíncronas y sleeps fijos.** El test espera un tiempo fijo a que termine el trabajo, como `sleep(1)` o una expectativa con un timeout corto, y a veces el trabajo tarda más, especialmente en una máquina de CI cargada. Espera a la condición en sí, con un límite superior generoso.
- **Concurrencia.** Dos hilos o tareas compiten por datos compartidos, o el test hace una aserción antes de que se complete una operación en segundo plano. Estos fallos suelen depender del número de CPU y de la carga, por lo que aparecen en CI y no en un portátil rápido.
- **Dependencia del orden de los tests y estado compartido.** Un test depende del estado que otro test creó o se olvidó de limpiar: un singleton, una fila de base de datos, un archivo en disco, `UserDefaults`, una variable de entorno o un global mockeado. Ejecutar los tests en orden aleatorio o en paralelo lo expone.
- **Fechas y horas.** Los tests que usan el reloj real fallan a medianoche, a fin de mes, durante los cambios de horario de verano o en otra zona horaria. Inyecta un reloj en su lugar.
- **Aleatoriedad sin semilla y colecciones desordenadas.** Datos aleatorios sin una semilla registrada, o aserciones que dependen del orden de iteración de un mapa hash o un conjunto.
- **Red y servicios externos.** Las llamadas a APIs reales, registros de paquetes o entornos de staging compartidos fallan cuando esos servicios son lentos o no están disponibles. Usa stubs en el límite y mantén un número reducido de tests de integración explícitos.
- **Presión de recursos y estado del entorno.** Máquinas lentas o sobrecargadas, un simulador o emulador que no se reinició, un disco lleno o un puerto que ya usa otro trabajo. Cuando fallan muchos tests no relacionados a la vez, sospecha del entorno antes que de los tests.
- **Tests de UI.** Los tests de extremo a extremo y de UI combinan la mayoría de las causas anteriores con animaciones, tiempos de renderizado y diálogos del sistema, por lo que son inestables con más frecuencia que los tests unitarios.

Un test que falla de forma constante después de un cambio no es inestable; es una regresión. La etiqueta de inestable debe reservarse para tests que han producido ambos resultados con el mismo código.

## Corregir, reintentar y poner en cuarentena {#fixing-retrying-and-quarantining}

Los equipos suelen combinar tres respuestas, y ayuda mantenerlas separadas:

- **Corregir** la causa. Esta es la única respuesta que restaura el valor del test. Los intentos registrados, los mensajes de error y las condiciones de cada ejecución fallida son la evidencia que apunta a la causa.
- **Reintentar** para mantener las pipelines en movimiento. Los reintentos son una señal de detección útil, pero los reintentos sistemáticos ocultan el problema y añaden tiempo de máquina a cada ejecución fallida. Un reintento que pasa aún así debe registrarse como un resultado inestable, no descartarse en silencio.
- **Poner en cuarentena** un test inestable conocido para que deje de bloquear los merges mientras se corrige. Un test en cuarentena o bien sigue ejecutándose con sus fallos ignorados (silenciado), lo que sigue produciendo evidencia, o bien no se ejecuta en absoluto (omitido), lo que elimina su cobertura. La cuarentena necesita un responsable y una condición de salida, o los tests en cuarentena se acumulan y la cobertura se reduce silenciosamente.

## Cómo medir la inestabilidad {#how-to-measure-flakiness}

Rastrea la inestabilidad por test, no solo por pipeline:

- **Tasa de inestabilidad.** La proporción de ejecuciones de un test que produjo un resultado inestable: un fallo seguido de un reintento exitoso, o un resultado que discrepa con otra ejecución del mismo commit y configuración.
- **Impacto.** Cuántas pipelines, pull requests o entradas en la cola de merge bloqueó o ralentizó un test, y cuánto tiempo de máquina consumieron sus reintentos. Un test con una tasa de inestabilidad baja que se ejecuta en cada pipeline puede costar más que un test muy inestable que rara vez se ejecuta.
- **Tendencia.** Si se están introduciendo nuevos tests inestables más rápido de lo que se corrigen los antiguos. Repetir los tests nuevos o modificados varias veces antes de hacer merge detecta muchos fallos intermitentes en el origen.

Confirmar que un test es estable requiere más ejecuciones de lo que la intuición sugiere. Si un test falla con una probabilidad de *p* en cada ejecución, la probabilidad de ver al menos un fallo en *n* ejecuciones es 1 − (1 − p)ⁿ. Para un test que falla el 1% de las veces, 10 ejecuciones lo detectan solo alrededor del 10% de las veces, y se necesitan unas 300 ejecuciones para detectarlo con un 95% de confianza. Un puñado de reintentos en verde es una evidencia débil de que una corrección funcionó.

## Cuando no vale la pena {#when-it-isnt-worth-it}

No todo test inestable merece una investigación, y no todo equipo necesita herramientas para tests inestables:

- **Tests de bajo valor.** Si un test inestable duplica la cobertura que ya proporcionan otros tests, eliminarlo puede ser la solución correcta. Un test en el que nadie confía no proporciona cobertura de todos modos.
- **Problemas de infraestructura.** Cuando los fallos se concentran en una máquina, una imagen de runner o una hora del día, corregir el entorno es más barato que corregir los tests uno por uno.
- **Suites pequeñas y rápidas.** Para un equipo pequeño con una suite rápida y un test inestable conocido, una nota compartida y una corrección esta semana son mejores que un sistema de seguimiento. La detección y la cuarentena dedicadas valen la pena cuando la suite, el número de colaboradores o el número de pipelines hace imposible que alguien recuerde qué fallos son ruido.
- **Rutas críticas** La cuarentena no es la herramienta adecuada para un test que protege pagos, la integridad de los datos o la seguridad. Esos tests deberían bloquear el proceso hasta que se solucionen, aunque resulte inconveniente.

## Detección de tests inestables con Tuist {#flaky-test-detection-with-tuist}

[Tuist](https://tuist.dev) registra cada intento de test de Xcode, Gradle, Bazel, Elixir y otras integraciones compatibles, marca un test como inestable cuando falla y se supera con el mismo código, tanto en los reintentos como, para las integraciones compatibles, en las ejecuciones de CI del mismo commit, y permite a los equipos silenciar u omitir tests inestables conocidos de forma manual o mediante automatizaciones mientras se solucionan. El soporte y los requisitos varían según la cadena de herramientas:

- <.localized_link href="/guides/features/test-insights/flaky-tests">Tests inestables</.localized_link> explica cómo funcionan la detección, la cuarentena y las pruebas de estrés de nuevos tests, con una guía para cada cadena de herramientas.
- <.localized_link href="/guides/features/test-insights">Análisis de tests</.localized_link> aborda el registro de resultados de tests en primer lugar.
- [Mis tests son inestables](https://tuist.dev/solutions/flaky-tests) es una guía práctica para diagnosticar y contener tests inestables en equipo.

Referencia relacionada: <.localized_link href="/references/concepts/build-cache">¿Qué es una caché de compilación?</.localized_link>, incluyendo cómo interactúan los resultados de tests en caché con la inestabilidad.
