---
{
  "title": "Grafana",
  "titleTemplate": ":title | Integraciones | Guías | Tuist",
  "description": "Supervisa la salud de las compilaciones, las duraciones y el ahorro de caché de Tuist en Grafana, y configura alertas para tu equipo."
}
---

# Integración con Grafana {#grafana}

La fuente de datos de Tuist te permite usar métricas de compilación, tests y caché en Grafana, incluyendo duraciones, recuentos de fallos y el tiempo ahorrado por la caché. Crea paneles basados en los proyectos y métricas que le importan a tu equipo, o combina las métricas de Tuist con otras fuentes de datos en los paneles existentes de tu empresa. Usa las reglas de alerta y los canales de notificación de Grafana para avisar a tu equipo cuando las compilaciones se vuelvan más lentas o aumenten los fallos.

## Métricas disponibles {#metric-definitions}

Las tablas listan las etiquetas legibles y sus identificadores de consulta. Las consultas de salud de compilación usan el identificador en el campo `metric`; las consultas de duración de compilación y tests seleccionan `average`, `p50`, `p90` o `p99` en el campo `series`.

### Recuentos de compilaciones y fiabilidad

| Métrica | Identificador | Qué mide |
| --- | --- | --- |
| Recuento de compilaciones | `builds` | Número de compilaciones registradas. |
| Compilaciones correctas | `successful_builds` | Compilaciones que han finalizado correctamente. |
| Compilaciones fallidas | `failed_builds` | Compilaciones que han fallado. |
| Compilaciones canceladas | `cancelled_builds` | Compilaciones registradas como canceladas. Consulta [diferencias entre sistemas de compilación](#build-systems). |
| Tasa de éxito de compilación | `success_rate` | Correctas ÷ (correctas + fallidas), como porcentaje. |
| Compilaciones fallidas o lentas | `builds_needing_attention` | Compilaciones fallidas o lentas, contadas una vez por compilación. |

### Duraciones de compilación y tests

| Métrica | Identificador | Qué mide |
| --- | --- | --- |
| Duración media | `average` | Duración media de las ejecuciones seleccionadas. |
| Duración mediana | `p50` | Percentil 50 de las duraciones de ejecución. |
| Duración del percentil 90 | `p90` | Duración en la que o por debajo de la cual se encuentra el 90 % de las ejecuciones. |
| Duración del percentil 99 | `p99` | Duración en la que o por debajo de la cual se encuentra el 99 % de las ejecuciones. |
| Umbral de compilación lenta | `slow_build_threshold` | Duración del percentil 90 o tu límite fijo en milisegundos. |

Las métricas de duración de tests usan las ejecuciones de tests registradas en Tuist. El umbral de compilación lenta solo se aplica a las compilaciones: una compilación es lenta cuando su duración supera ese umbral. Las compilaciones canceladas se cuentan por separado y se excluyen de la tasa de éxito de compilaciones.

### Ahorro de caché

| Métrica | Identificador | Qué mide |
| --- | --- | --- |
| Tiempo acumulado de tareas ahorrado (Gradle) | `cache_work_avoided` | Suma del tiempo estimado de ejecución de tareas evitado por los aciertos de caché. |
| Compilaciones que reportan el tiempo acumulado de tareas | `cache_work_avoided_samples` | Compilaciones con una estimación completa. |
| Tiempo de caché ahorrado reportado | `cache_time_saved` | Suma del ahorro de tiempo transcurrido reportado. |
| Compilaciones que reportan el tiempo de caché ahorrado | `cache_time_saved_samples` | Compilaciones con un valor de ahorro válido. |

El plugin de Gradle reporta automáticamente el trabajo estimado evitado por los aciertos de caché de tareas locales y remotas. Para cada tarea en caché, resta la duración de restauración de la tarea del tiempo de ejecución original almacenado por Gradle, con un mínimo de cero. La estimación de la compilación suma estos valores. Las tareas paralelas pueden superponerse, por lo que se trata del tiempo acumulado de tareas, no del tiempo de compilación transcurrido ahorrado. Se excluyen las tareas actualizadas y omitidas.

Una compilación sin aciertos de caché de tareas reporta cero. Si a alguna tarea en caché le falta su tiempo original, la telemetría está incompleta o el mapa de metadatos personalizados no tiene espacio, el plugin omite la estimación. Las versiones anteriores del plugin y otros sistemas de compilación no lo reportan. Compara el recuento de reportes con el total de compilaciones para verificar la cobertura.

El ahorro de tiempo transcurrido reportado proviene de los metadatos `tuist.cache_time_saved_ms`. Esta métrica se mantiene separada de la estimación automática.

El ahorro de caché no tiene valor cuando ninguna compilación lo reporta. Struo no registra actualmente esta medición. Las tasas de aciertos y fallos de caché no están disponibles a través de esta fuente de datos.

### Tablas

Estos identificadores son valores del campo `queryType` de la consulta.

| Tabla | Tipo de consulta | Contenido |
| --- | --- | --- |
| Estado por carga de trabajo | `buildWorkloads` | Recuento de compilaciones, tasa de éxito, duración mediana y del percentil 90. |
| Categorías de fallos | `buildFailureReasons` | Todos los fallos y recuentos por categoría de fallo. |
| Compilaciones fallidas recientes | `buildRecentFailures` | Últimos 100 fallos, con enlaces a Tuist. |

Los fallos recientes incluyen la hora de inicio, duración, usuario, rama y tareas solicitadas. Las categorías de fallos son `verification`, , `infrastructure_tooling` y `unknown`.

Los resúmenes de carga de trabajo y las listas de valores de rama/carga de trabajo devuelven hasta 1000 valores. Las consultas de variables de estado de compilación usan los últimos 90 días; las consultas de variables heredadas de Gradle mantienen su ventana de historial existente. Bazel muestra el usuario de compilación reportado por la herramienta. Otras integraciones muestran la cuenta asociada con la credencial de reporte. Las ejecuciones históricas de Bazel y Struo, y las ejecuciones de Struo reportadas con credenciales de proyecto, aparecen como Unknown cuando no se registró ningún usuario.

Usa el filtro de categoría de fallo en Build Runs para encontrar fallos coincidentes. La categoría aparece en los detalles de la compilación, con una pista informativa que explica su significado; las tablas de vista general predeterminada y Build Runs mantienen sus columnas existentes. Las compilaciones exitosas, canceladas e inconclusas no tienen categoría de fallo. La tarjeta de Cache Analytics de Gradle y los detalles de la compilación muestran el tiempo acumulado de tareas ahorrado; la información sobre la herramienta explica la estimación y el efecto de las tareas paralelas. El widget de caché compara el rango seleccionado con el período inmediatamente anterior de igual duración usando los mismos filtros. Las comparaciones son neutrales: un total mayor puede reflejar más compilaciones. Si faltan estimaciones anteriores no se muestra comparación; si hay una línea base cero registrada, se muestra el aumento absoluto en lugar de un porcentaje.

## Panel estándar {#what-you-can-query}

Importar [el panel de estado de compilación](https://github.com/tuist/tuist/blob/main/grafana-datasource/src/dashboards/build-health.json), luego selecciona tu fuente de datos y proyecto. Incluye el recuento de compilaciones, la tasa de éxito, las duraciones mediana y del percentil 90, el umbral de compilación lenta, un recuento neutro de compilaciones fallidas o lentas, el ahorro de caché agrupado y la cobertura de reportes, y las tres tablas de fallos y carga de trabajo. Añade paneles para otras métricas disponibles según sea necesario. El umbral automático de lentitud es el propio percentil 90 del período seleccionado; las compilaciones por encima de él no indican necesariamente una regresión. Establece un umbral fijo para las alertas de objetivo de duración. Los paneles de caché priorizan la estimación automática de tiempo acumulado de tareas de Gradle junto a su cobertura, seguidos por el ahorro de tiempo transcurrido reportado explícitamente junto a su propia cobertura.

## Sistemas de compilación {#build-systems}

Las consultas de estado de compilación y el panel estándar son compatibles con Bazel, Cargo, Struo, Gradle y Xcode. Tuist selecciona el sistema de compilación de tu proyecto. Los proyectos mixtos no son compatibles actualmente con las consultas de estado de compilación ni con el panel estándar.

| Sistema de compilación | Carga de trabajo | Reporte de cancelaciones | Ahorro de caché |
| --- | --- | --- | --- |
| Bazel | Comando | Código de salida 8, excepto `run` | Requiere metadatos personalizados |
| Cargo | Comando | No se distingue; el recuento es cero | El tiempo ahorrado requiere metadatos personalizados; el trabajo del compilador evitado no se considera tiempo ahorrado |
| Struo | Tipo de comando | Motivo de cancelación registrado | No registrado |
| Gradle | Grupo de tareas | Cancelaciones reportadas | Estimación automática de trabajo evitado; el tiempo ahorrado requiere metadatos personalizados |
| Xcode | Esquema | No se distingue; el recuento es cero | Requiere metadatos personalizados |

Se excluyen los registros en procesamiento y las ejecuciones inconclusas. Bazel incluye los comandos build, test, run y coverage. Struo incluye las ejecuciones finalizadas de build, test y genéricas. Cargo incluye comandos de compilación como `build`, `check` y `test-build`; los informes heredados de ejecución de tests se excluyen del análisis de salud de compilación. Los fallos recientes de Cargo utilizan la hora de inicio registrada cuando está disponible, y si no, la hora de inserción; las duraciones faltantes se muestran como no disponibles en lugar de cero.

Gradle agrupa las tareas como tests instrumentados, tests unitarios, lint/checks, assemble/package u Other, en ese orden de precedencia. Cada compilación pertenece a una carga de trabajo. Los metadatos personalizados pueden anular las cargas de trabajo para Xcode, Bazel, Cargo y Gradle.

### Categorías de fallos

| Categoría | Significado | Evidencia registrada |
| --- | --- | --- |
| `verification` | El código falló en la compilación, el enlazado, los tests o las verificaciones. | Excepciones de verificación o compilación de Gradle y tipos de tareas fallidas conocidas; problemas del compilador y enlazador de Xcode; resultados de acciones estructuradas de compilación/test distintos de cero en Bazel; compilaciones de rustc fallidas registradas en Cargo; fallos de test en Struo o acciones fallidas declaradas explícitamente como compile, link, test, lint o check. |
| `infrastructure_tooling` | La compilación no pudo ejecutarse con normalidad porque fallaron sus herramientas, dependencias o entorno. | Fallos de configuración, resolución de dependencias, entrada/salida o memoria de Gradle; fallos de infraestructura estructurados de Bazel y [códigos de salida documentados](https://bazel.build/run/scripts); errores de acción de infraestructura de Struo. |
| `unknown` | El informe no contiene suficiente evidencia para clasificar el fallo. | Comandos arbitrarios, diagnósticos faltantes e informes antiguos sin evidencia estructurada. |

Los fallos de la fase de configuración de Gradle, incluidos los errores en los scripts de compilación, se agrupan bajo infraestructura/herramientas porque la ejecución de tareas no pudo continuar.

Los fallos de Cargo sin metadatos de categoría explícitos o una compilación de rustc fallida registrada permanecen como `unknown`; un comando `check` o `test-build` fallido por sí solo no establece un fallo de verificación. Los contadores de reutilización de tareas de Cargo y el trabajo estimado del compilador evitado nunca proporcionan ni el tiempo ahorrado en caché ni la métrica de tiempo de tarea acumulada de Gradle.

Los metadatos explícitos de `tuist.failure_category` anulan la clasificación automática. De lo contrario, la evidencia de infraestructura tiene prioridad sobre la verificación cuando ambas ocurren en una compilación. No se asume que un script arbitrario fallido sea un fallo del compilador o de los tests. Los informes históricos pueden usar evidencia que Tuist ya almacena, pero los nuevos campos del reportero no rellenan la información faltante. Los metadatos automáticos del reportero usan el espacio disponible dentro del límite existente de 20 entradas de metadatos personalizados.

La respuesta `buildFailureReasons` conserva su fila `all` por compatibilidad. El panel estándar filtra ese total del gráfico de Categorías de fallos y muestra los fallos totales por separado. La consulta heredada `gradleFailureReasons` conserva sus tres filas de categorías originales.

## Opciones de consulta {#query-options}

Las consultas numéricas usan estos valores de `queryType`:

| Consulta | Tipo de consulta |
| --- | --- |
| Estado de las compilaciones | `buildHealth` |
| Duración de las compilaciones de Xcode | `buildDuration` |
| Duración de los tests | `testDuration` |

El campo `resultMode` controla cómo se devuelven los resultados:

| Resultado | Valor | Comportamiento |
| --- | --- | --- |
| Serie temporal | `series` | Un valor para cada intervalo. |
| Periodo completo | `total` | Un único valor calculado a partir de todas las ejecuciones en el rango. |

Las etiquetas de los filtros se asignan a estos campos de consulta:

| Filtro | Campo de consulta | Disponible en |
| --- | --- | --- |
| Entorno | `environment` | Todas las consultas |
| Rama | `gitBranch` | Consultas y tablas de estado de las compilaciones |
| Carga de trabajo | `workload` | Consultas y tablas de estado de las compilaciones |
| Estado | `status` | Consultas y tablas de estado de las compilaciones, y duraciones de Xcode |
| Esquema | `scheme` | Duración de las compilaciones y los tests de Xcode |
| Configuración | `configuration` | Duración de las compilaciones de Xcode |
| Tipo de compilación | `category` | Duración de las compilaciones de Xcode |

Los valores de entorno son `any`, `ci` (compilaciones automatizadas) y `local`. Los valores de estado son `success`, `failure`, y, para las consultas de estado de las compilaciones, `cancelled`; omite el valor para incluir todos los estados. Los valores de tipo de compilación son `clean` e `incremental`; omite el valor para incluir ambos.

Los intervalos vacíos de estado de las compilaciones tienen recuentos cero y ningún valor de duración media, percentil de duración o tasa de éxito. El umbral de compilación lenta sigue utilizando el rango completo seleccionado. La consulta independiente de duración de los tests devuelve cero para los intervalos vacíos de la serie temporal. Los percentiles del periodo completo se calculan a partir de las ejecuciones, en lugar de los percentiles de los intervalos. Los percentiles de estado de las compilaciones usan una agregación exacta; las consultas independientes de duración de Xcode y de los tests usan percentiles aproximados.

Las series temporales de estado de las compilaciones colocan un primer cubo parcial al inicio del rango seleccionado para que siga siendo visible. Las consultas heredadas de Gradle conservan sus marcas de tiempo de cubo originales.

Todas las consultas aceptan rangos de fechas de hasta 366 días. Sus límites y marcas de tiempo difieren:

| Consulta | Marca de tiempo utilizada | Límites del rango |
| --- | --- | --- |
| Salud de las compilaciones: Xcode, Bazel, Cargo, Gradle | Hora de inserción del registro | Incluye el inicio, excluye el final |
| Salud de las compilaciones: Struo | Hora de inicio de la ejecución | Incluye el inicio, excluye el final |
| Duración de las compilaciones de Xcode | Hora de inserción del registro | Excluye el inicio y el final |
| Duración de los tests | Tiempo de ejecución registrado | Incluye el inicio y el final |

### Variables del panel

Usa variables del panel para proyectos y filtros compatibles. Las variables de rama y carga de trabajo usan estas consultas:

| Variable | Consulta |
| --- | --- |
| Rama | `buildBranches account/project` |
| Carga de trabajo | `buildWorkloads account/project` |

Los filtros aceptan un único valor exacto. Para las variables de rama y carga de trabajo, establece el valor personalizado de la opción Todo en `__tuist_all__`. Los demás filtros usan su opción integrada Cualquiera o un valor vacío. No se admiten selecciones múltiples ni expresiones regulares.

## Reportar metadatos personalizados {#custom-metadata}

Las compilaciones de Xcode, Bazel, Cargo y Gradle aceptan estos valores de metadatos opcionales:

| Clave | Valor aceptado |
| --- | --- |
| `tuist.workload` | Un nombre de carga de trabajo que reemplaza la agrupación predeterminada. |
| `tuist.failure_category` | `verification` o `infrastructure_tooling`. |
| `tuist.cache_work_avoided_ms` | Solo para Gradle. Estimación de trabajo evitado reportada automáticamente, en milisegundos enteros de hasta 365 días. |
| `tuist.cache_time_saved_ms` | Milisegundos enteros de 0 a 31.536.000.000 (365 días). |

Proporciónalos a través de la configuración de metadatos personalizados de tu integración de compilación:

```json
{
  "custom_metadata": {
    "values": {
      "tuist.workload": "Release verification",
      "tuist.failure_category": "verification",
      "tuist.cache_time_saved_ms": "12000"
    }
  }
}
```

Reporta los ahorros de caché solo cuando tengas una medición de tiempo transcurrido o una estimación documentada para esa compilación. Los aciertos de caché y las duraciones acumuladas de tareas por sí solas no pueden determinar los ahorros de tiempo transcurrido cuando las tareas se ejecutan simultáneamente. Los ahorros de caché faltantes permanecen desconocidos. Los metadatos faltantes de la categoría de fallo recurren a la evidencia registrada, como se describe en [Sistemas de compilación](#build-systems). La retención de datos no cambia.

## Alertas y Slack {#alerts-and-slack}

Crea una regla de alerta gestionada por Grafana con una métrica numérica. Por ejemplo:

| Métrica | Identificador | Condición de ejemplo |
| --- | --- | --- |
| Tasa de éxito de compilación | `success_rate` | Por debajo del 99% |
| Compilaciones fallidas | `failed_builds` | Por encima de cero |
| Duración del percentil 90 | `p90` | Por encima del límite de duración de tu equipo |

Usa **Periodo completo** para un único valor en la ventana de evaluación, o para reducir una serie temporal a un único valor. Para consultas de duración en el modo Periodo completo, selecciona una serie.

- Usa valores fijos de proyecto y filtro. Las variables del panel no están disponibles durante la evaluación de alertas en segundo plano.
- Usa consultas numéricas para las alertas. Para monitorizar una carga de trabajo, filtra una consulta de estado de compilación para esa carga de trabajo.
- Configura el comportamiento de la regla cuando no hay datos para intervalos sin compilaciones o ahorros de caché reportados.

Configura un [punto de contacto de Slack](https://grafana.com/docs/grafana/latest/alerting/configure-notifications/manage-contact-points/integrations/configure-slack/) y enruta la regla hacia él a través de la política de notificaciones de Grafana. Grafana envía las notificaciones y almacena las credenciales de Slack.

## Actualizar paneles existentes {#upgrading}

Los paneles de duración existentes conservan sus consultas, filtros, nombres de serie y unidades. Los paneles y variables de estado de Gradle guardados también siguen funcionando.

Importa el panel estándar por separado para usar las consultas compartidas de estado de compilación. Los paneles existentes no se migran automáticamente. Las consultas compartidas requieren un servidor de Tuist que proporcione los endpoints de estado de compilación; las consultas de duración existentes siguen funcionando con servidores anteriores.

## Requisitos {#requirements}

- Grafana 10.4 o posterior.
- Un token de Tuist con permiso para leer los proyectos y métricas que quieres graficar. Consulta [Autenticación](#authentication) a continuación.

## Autenticación {#authentication}

Usa un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> para los paneles y la evaluación de alertas en segundo plano. Otorga `project:builds:read` para las métricas de compilación y `project:tests:read` para las duraciones de tests, y restringe el acceso a los proyectos que quieres graficar. Solo se requieren los alcances para las métricas que usas. Sigue las <.localized_link href="/guides/server/authentication#creating-an-account-token">instrucciones de creación de tokens</.localized_link> para generar uno.

La integración también acepta tokens de proyecto existentes para su propio proyecto y <.localized_link href="/guides/server/authentication#as-a-user">tokens de acceso de usuario</.localized_link> con los permisos de lectura del usuario. Los tokens de acceso de usuario tienen una duración corta. Grafana almacena el token que proporcionas y no lo actualiza ni reutiliza tu inicio de sesión local de Tuist; reemplázalo cuando expire. Los tokens de cuenta te permiten controlar el acceso a proyectos, los permisos y la caducidad de forma independiente de la sesión de inicio de sesión de un usuario.

## Configuración {#configuration}

Añade la fuente de datos y configura:

| Campo | Ajuste guardado | Notas |
| --- | --- | --- |
| URL del servidor | `jsonData.url` | El valor predeterminado es `https://tuist.dev`. |
| Token | `secureJsonData.apiToken` | Token de portador de Tuist, almacenado cifrado. |

Selecciona **Guardar y probar** para comprobar la conexión. Grafana lista los proyectos accesibles y luego comprueba los permisos de lectura de compilación y tests frente al primer proyecto.

## Instalación {#installation}

### Desde el catálogo de Grafana {#from-the-grafana-catalog}

Una vez publicado, instálalo como cualquier otra fuente de datos desde **Conexiones → Añadir nueva conexión → Tuist**, o con `grafana-cli plugins install tuist-metrics-datasource`.

### Antes de que se publique (Grafana autoalojado) {#before-it-is-published-self-hosted-grafana}

El plugin no está firmado hasta que se aprueba para el catálogo. En una instancia autoalojada puedes:

- **Permitirlo sin firmar** - añade `tuist-metrics-datasource` a `allow_loading_unsigned_plugins` (o `GF_PLUGINS_ALLOW_LOADING_UNSIGNED_PLUGINS=tuist-metrics-datasource`) y coloca el plugin compilado en tu directorio de plugins.
- **Firmarlo de forma privada** para tus instancias - `npm run sign -- --rootUrls https://grafana.example.com` (la URL debe coincidir con el `root_url` de la instancia) y luego distribuye el zip.

[Grafana Cloud requiere plugins del catálogo](https://grafana.com/docs/grafana-cloud/learn-and-build/get-started/learn/find-and-use-plugins/) y no admite plugins sin firmar o subidos manualmente.
