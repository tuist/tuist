---
{
  "title": "Retención de datos",
  "titleTemplate": ":title | Server | Guides | Tuist",
  "description": "Descubre durante cuánto tiempo Tuist conserva los artefactos descargables y los datos de actividad del panel."
}
---
# Retención de datos {#data-retention}

Tuist aplica políticas de retención independientes a los archivos de artefactos subidos y a los registros utilizados para los paneles y los análisis. Eliminar un archivo de artefacto caducado no borra sus registros de análisis asociados.

Las instantáneas de dependencias de los clientes de Xcode, Gradle, Cargo, Mix y Bazel no tienen caducidad temporal. Si eliminas el proyecto, se eliminan.

Para los archivos de artefactos, el servidor alojado de Tuist utiliza ventanas basadas en el plan con un límite máximo de 30 días. La limpieza de artefactos está desactivada por defecto en las instancias autoalojadas, donde los operadores pueden activarla y configurar una ventana independiente para cada tipo de artefacto admitido.

## Archivos de artefactos {#artifact-files}

### Servidor alojado de Tuist {#hosted-artifact-files}

Estas ventanas definen durante cuánto tiempo permanecen disponibles los archivos de artefactos en el servidor alojado de Tuist.

| Artefacto | Air y Open Source | Pro | Enterprise |
| --- | --- | --- | --- |
| Artefactos de caché, incluyendo la caché de Xcode, la caché de módulos, la caché de Gradle, los archivos de caché remota de Bazel y los archivos de caché de GitLab CI de los Tuist Runners | 14 días | 30 días | 30 días |
| Builds de previsualización de la app e iconos | 30 días | 30 días | 30 días |
| Archivos de compilación | 7 días | 30 días | 30 días |
| Artefactos de ejecución, incluyendo bundles de resultados, archivos de sesión y logs de acciones remotas de Bazel | 7 días | 30 días | 30 días |
| Archivos adjuntos de ejecuciones de tests | 30 días | 30 días | 30 días |
| Bundles de shards | 7 días | 14 días | 30 días |

El plan activo de la cuenta determina la ventana de retención alojada. Si una cuenta no tiene una suscripción activa, Tuist utiliza la ventana de retención de Air. Algunos tipos de artefactos utilizan ventanas más cortas porque se espera que se regeneren.

Los archivos adjuntos de tests creados antes de que Tuist registrara un identificador de ejecución de tests quedan excluidos de la eliminación automática. Sus archivos permanecen disponibles mientras Tuist evita una búsqueda de propiedad histórica ilimitada durante la limpieza de retención.

### Instancias autoalojadas {#self-hosted-artifact-files}

La limpieza de artefactos en instancias autoalojadas es opcional, se configura de forma independiente para cada tipo de artefacto y no tiene un límite de 30 días. Consulta la <.localized_link href="/guides/server/self-host/server#artifact-retention">configuración de retención de artefactos autoalojados</.localized_link> para ver los tipos de artefactos admitidos y las opciones de despliegue.

## Datos del panel y de actividad {#dashboard-and-activity-data}

Los registros del panel y de actividad tienen políticas de retención independientes de la limpieza de archivos de artefactos. Las ventanas siguientes no varían según el plan alojado, incluido Enterprise.

### Releases de compilación {#build-releases}

Tuist conserva los releases reportados hasta que elimines el proyecto. Reportar un release no prolonga la vida útil del informe de compilación, sus registros ni sus artefactos.

### Análisis de compilaciones y tests de Xcode {#xcode-build-and-test-insights}

Actualmente, los registros principales de compilaciones y tests de Xcode no tienen un programa de eliminación fijo basado en tiempo. Otros datos de informes, como los pasos de la línea de tiempo y las métricas de la máquina, caducan por separado:

| Datos | Retención |
| --- | --- |
| Resúmenes de compilación, registros de compilación por archivo y por target, y problemas de compilación | Sin programa de eliminación fijo basado en tiempo |
| Ejecuciones de tests, resultados de módulos y suites, y resultados de tests individuales | Sin programa de eliminación fijo basado en tiempo |
| Pasos de la línea de tiempo de compilación y sus registros capturados | 90 días |
| Métricas de la máquina de compilación | 90 días |
| Registros del grafo del proyecto de Xcode | 30 días |

Las ejecuciones de tests de Bazel y sus casos de test pueden incluir el nombre de usuario o identificador que reporta Bazel. Este identificador no verificado se conserva en los resultados de los tests después de que expire la invocación de Bazel.

Estos registros son independientes de los archivos de compilación descargables, los result bundles y los archivos adjuntos de tests cubiertos por las [ventanas de retención de archivos de artefactos](#hosted-artifact-files). En Enterprise, estos archivos se conservan durante 30 días; los registros de compilación y tests asociados siguen disponibles después de que los archivos caduquen. Que un registro no tenga un programa de eliminación fijo basado en tiempo no es una garantía de disponibilidad permanente.

### Otros datos del panel y de actividad {#other-dashboard-and-activity-data}

Los pasos de perfil indexados de Bazel incluyen tiempos nulos por acción para la cola remota, la obtención de entradas, la ejecución y la carga de salidas cuando se pueden asociar de forma segura con una acción. Estos comparten la retención de 90 días del perfil, independientemente de los artefactos en caché y los registros de facturación.

| Datos | Retención |
| --- | --- |
| Registros de compilación de Gradle, registros de tareas y los mensajes de error de las tareas fallidas y los pasos de configuración, registros de eventos de caché, registros de compilación de Mix, registros de archivos compilados, registros de pasos de compilación y diagnósticos, registros de compilación de Cargo (incluidas las mediciones agregadas de la caché de compilación) y observaciones del compilador, invocaciones de Bazel, perfiles de rastreo de Bazel, pasos de perfil indexados y diagnósticos de acciones, registros pendientes de ingesta de perfiles y tests de Bazel, registros de invocación de Bazel, observaciones de la caché de acciones remotas de Bazel y registros de acciones ejecutadas remotamente (comando, entorno, plataforma, código de salida y el inicio de su salida) | 90 días |
| Inicios de invocaciones de Bazel, que los listan como en ejecución hasta que terminan | 2 días |
| Almacena detalles de acciones, eventos de caché y muestras de máquina en ClickHouse | 90 días desde que el servidor registra la ejecución por primera vez. Las repeticiones no reinician este periodo. Los resúmenes de ejecución se conservan hasta que se elimina el proyecto. |
| Historial de compilación y caché de módulos de Xcode en las páginas de detalle de módulos persistentes | 30 días |
| Observaciones de tareas, acciones Struo declaradas, acciones BEP de Bazel, archivos compilados y módulos en las páginas de detalle persistentes | 90 días, excepto los módulos de Xcode mencionados arriba |
| Metadatos de identidad persistentes de tareas, acciones, módulos y archivos | 365 días sin una observación |
| Registros de trabajos del runner, registros archivados del runner y métricas de la máquina de trabajos del runner | 90 días |
| Código fuente subido para una compilación remota (`tuist xcodebuild --remote`): el commit y los cambios no confirmados | Hasta que finalice la compilación, como máximo unas 26 horas después de que se haya puesto en cola (o después de la subida, cuando ninguna compilación la usa). Se elimina antes si se elimina su proyecto o cuenta |
| Bóvedas, sus secretos y a qué están conectadas (`tuist secret`) | Hasta su eliminación. Se eliminan junto con la cuenta |
| Registro de cambios en las bóvedas y de los trabajos que recibieron sus secretos | Se conservan cuando se elimina una bóveda o un secreto. Se eliminan con la cuenta |
| Registro de auditoría de los cambios en las bóvedas, webhooks, políticas de confianza, imágenes y conexiones de Amp de una cuenta | No hay un calendario de eliminación fijo. Se conservan hasta que se elimine lo que cambió o la propia cuenta. |
| Detalle de líneas de cobertura de código (cobertura por línea y por función de cada ejecución de tests, mostrada en la página de cobertura de un archivo) | 31 días |
| Totales de cobertura de código de cada ejecución de tests | 365 días |
| Cobertura de código de un commit (sus totales, targets y cifras por archivo) | 3 años; 90 días para los commits añadidos solo por una pull request |
| Historial de entrega de webhooks | Sin un calendario de eliminación fijo |
| Listados y llamadas de herramientas MCP externas (solo mediciones de uso) | 30 días para mediciones individuales, 12 meses para agregados diarios |
| Registros de comandos del sandbox (comando, directorio de trabajo, estado y código de salida) | 7 días después de que finalice el comando |
| Registro de quién modificó la lista de permitidos de un <.localized_link href="/guides/features/sandboxes#egress">sandbox o una política</.localized_link>, con las reglas antes y después | 365 días |
| Asignación gratuita de Amp Orb en tuist.dev (ID de creador hasheado y referencia de cuenta) | Hasta la primera limpieza diaria tras finalizar el mes UTC. Eliminar la cuenta borra su referencia de inmediato. |
| Capturas de pantalla y grabaciones de pantalla del simulador en la nube | 30 días después de haberse realizado, y también después de eliminar el simulador |
| Los discos, la memoria y el archivo de un sandbox, incluyendo el stdin, stdout y stderr de sus comandos | Hasta que se elimine el sandbox. Tuist elimina un sandbox en pausa o con error tras 14 días, con excepciones para los Amp orbs y los sandboxes persistentes, que se conservan hasta que se eliminen, o para un sandbox persistente con una retención, hasta que haya estado inactivo esa cantidad de días. Consulta la <.localized_link href="/guides/features/sandboxes#security-retention">retención de datos del sandbox</.localized_link> |

Las URL de detalle persistentes no dependen de que un build específico siga disponible. Sus metadatos de identidad pueden sobrevivir a las observaciones individuales, por lo que una página de detalle puede no tener historial en el periodo seleccionado. El nuevo historial se indexa a partir de los informes recibidos después de desplegar la funcionalidad; el historial existente a nivel de ejecución no se copia de forma retroactiva.

Las tablas de registros operativos internas `system.*` de ClickHouse se configuran en la capa de ClickHouse y no mediante la política de retención de datos del producto de Tuist. Por defecto son ilimitadas; las configuraciones de Docker Compose autoalojado incluidas y las configuraciones de ClickHouse con Helm integrado pueden limitarlas, como se describe en <.localized_link href="/guides/server/self-host/server#capping-operational-log-retention">limitar la retención de registros operativos</.localized_link>..
