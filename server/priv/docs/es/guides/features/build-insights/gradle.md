---
{
  "title": "Análisis de compilaciones de Gradle",
  "titleTemplate": ":title · Análisis de compilaciones · Funcionalidades · Guías · Tuist",
  "description": "Haz un seguimiento de los tiempos de las tareas de Gradle y el comportamiento de la caché en el panel de Tuist."
}
---
# Análisis de compilaciones de Gradle {#gradle-build-insights}

El plugin de Gradle de Tuist puede enviar analíticas de compilación a Tuist, dándote visibilidad sobre la ejecución de tareas y el rendimiento de las compilaciones.

## Configurar el comportamiento de subida {#configure-upload-behavior}

Por defecto:
- Las analíticas de compilación se suben en segundo plano para las compilaciones locales.
- Las analíticas de compilación se suben en primer plano en las ejecuciones de CI para evitar perder telemetría en los agentes de corta duración.

Puedes controlar este comportamiento usando `uploadInBackground` dentro de la `tuist` extensión:

```kotlin
tuist {
    uploadInBackground = false // always upload in the foreground
}
```

## Referencia de configuración {#configuration-reference}

La `uploadInBackground` opción está disponible en el `tuist` bloque de extensión en `settings.gradle.kts`:

| Opción | Tipo | Por defecto | Descripción |
| --- | --- | --- | --- |
| `uploadInBackground` | `Boolean?` | `null` (en segundo plano en local, en primer plano en CI) | Indica si se deben subir los análisis de compilaciones en segundo plano para las compilaciones locales. Las compilaciones que se ejecutan con `--no-daemon` siempre se suben en primer plano, porque Gradle termina en cuanto finalizan. |

Esta configuración no afecta a los ajustes de la caché remota en el `buildCache` bloque.

## Reclamación del actor del informe {#report-actor-claim}

Las solicitudes de informes de compilación y tests incluyen la `x-tuist-actor-id` cabecera opcional solo cuando configuras explícitamente `TUIST_ACTOR_ID` con una etiqueta de ámbito de organización o configuras `buildInsights.actorId` en tu configuración. No se envía ninguna etiqueta por defecto y el plugin no detecta los nombres de usuario del sistema operativo. La anulación del entorno tiene prioridad. Establece cualquiera de las anulaciones como una cadena vacía para omitir el identificador informado; esto no elimina la identidad establecida por las credenciales individuales. Las anulaciones no válidas omiten la reclamación en lugar de usar un valor alternativo. Si un proxy personalizado rechaza cabeceras desconocidas, puedes desactivarlo con `TUIST_ACTOR_ID=""`.

```kotlin
tuist {
    buildInsights {
        actorId = providers.environmentVariable("CORPORATE_ACTOR_ID").getOrElse("")
    }
}
```

Los identificadores de actor tienen entre 1 y 128 bytes de ASCII imprimible sin espacios. Son visibles para cualquier persona que pueda ver los informes del proyecto, incluidos los espectadores públicos cuando el proyecto es público, y se exportan con los informes. No incluyas secretos ni información personal que no quieras publicar. Una credencial individual verificada tiene prioridad en el panel; los identificadores enviados por los clientes se marcan explícitamente como **no verificados**. Nunca otorgan permisos ni se vinculan automáticamente a un usuario de Tuist. Los servidores antiguos ignoran la cabecera de atribución y los nuevos servidores siguen aceptando clientes antiguos sin ella. Los nuevos informes con token compartido sin identificador muestran **Desconocido**, en lugar de la organización que los publica; los informes históricos conservan su atribución anterior. Los listados de compilaciones y tests separan los filtros de usuarios verificados de los filtros de identificadores informados no verificados.

## Publicación con confianza de red {#network-trusted-publishing}

Las implementaciones autoalojadas pueden permitir explícitamente los informes de compilación y tests de Gradle desde su red de confianza sin credenciales de desarrollador. Un operador debe configurar `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` en la instancia y reiniciarla primero. Esto se aplica a todos los proyectos compatibles; no hay ninguna configuración en el panel. Consulta <.localized_link href="/guides/server/self-host/server#network-trusted-access">la guía de autoalojamiento</.localized_link>.

Configura el destino una vez en el repositorio:

```kotlin
tuist {
    project = "organization/project"
    url = "https://tuist.internal.example"
    buildCache { enabled = false }
}
```

Los informes de compilación y tests no requieren el descubrimiento autenticado de endpoints de caché. Desactiva la caché a menos que la instancia habilite por separado el acceso a la caché de confianza de red o los desarrolladores proporcionen tokens. Los informes de tests sin firma omiten las referencias a shards y compilaciones existentes, y no impulsan las automatizaciones de cuarentena o inestabilidad. La búsqueda de cuarentena se omite cuando las credenciales faltan por completo; con credenciales válidas, se conserva el comportamiento autenticado existente. Si hay credenciales, se siguen utilizando y las credenciales no válidas fallan en lugar de recurrir a la publicación sin credenciales. Cuando no hay credenciales, el plugin descubre automáticamente si el servidor autoalojado permite informes sin credenciales. No se requiere ningún flag de cliente ni `buildInsights` configuración. Actualiza cada réplica del servidor a una versión compatible con el descubrimiento antes de actualizar los clientes sin credenciales. Los servidores antiguos sin descubrimiento, las instancias desactivadas y los errores de descubrimiento siguen requiriendo autenticación; la publicación autenticada sigue siendo compatible. Un valor explícitamente vacío `TUIST_TOKEN` falla en modo cerrado en lugar de permitir la publicación sin credenciales. Para trabajos de fork o de Dependabot sin secretos, elimina esa variable en lugar de definirla como una cadena vacía.

El servidor asigna ID de informes sin credenciales. Repetir un envío puede crear un segundo informe; este modo no garantiza reintentos idempotentes ni correlación con informes de tests autenticados. Estos informes no pueden desencadenar comentarios en el VCS ni eventos automáticos del agente de fallos. El acceso a la red es el límite de confianza de la publicación, no una prueba de la identidad del actor reportado.

## Metadatos personalizados {#custom-metadata}

Adjunta etiquetas y datos clave-valor a las compilaciones de Gradle para comparar ejecuciones de distintos equipos, hardware o flujos de trabajo. Las etiquetas están disponibles como filtros en el panel, y los valores aparecen en la página de detalles de cada compilación, en la interfaz de programación de aplicaciones y en las herramientas de Model Context Protocol.

Configura los metadatos con variables de entorno:

```sh
export TUIST_BUILD_TAGS="nightly,android"
export TUIST_BUILD_VALUE_TICKET="TUIST-123"
export TUIST_BUILD_VALUE_RUNNER="macos-14"
```

También puedes configurar los metadatos en `settings.gradle.kts`:

```kotlin
tuist {
    buildInsights {
        tag("nightly")
        tag("android")
        value("ticket", "TUIST-123")
        value("runner", "macos-14")
    }
}
```

Cuando se configura el mismo valor en ambos lugares, el valor en `settings.gradle.kts` tiene prioridad.

Las etiquetas solo pueden contener letras, números, guiones y guiones bajos. Una compilación puede tener hasta 50 etiquetas, y cada etiqueta puede contener hasta 50 caracteres. Una compilación puede tener hasta 20 entradas clave-valor; cada clave puede contener hasta 50 caracteres y cada valor hasta 500 caracteres. Estos son los mismos límites del lado del servidor que se utilizan para los metadatos de compilación de Xcode. El plugin omite las etiquetas no válidas y las entradas de metadatos vacías o de tamaño excesivo antes de enviar el informe, por lo que una configuración no válida no impedirá que se almacene el resto del informe de análisis de compilaciones. Usa metadatos clave-valor para los valores que no cumplan la restricción de etiquetas.

Los metadatos personalizados son visibles para los miembros del proyecto en el panel y a través de la interfaz de programación de aplicaciones y las herramientas de Model Context Protocol. No los uses para credenciales, tokens de acceso u otros datos confidenciales. Tuist conserva los datos de compilación de Gradle, incluidos estos metadatos, durante 90 días. Consulta la <.localized_link href="/guides/server/data-retention">política de retención de datos</.localized_link> para más detalles.

## Detalles de fallos {#failure-details}

Cuando una compilación falla, el plugin informa de por qué falló cada tarea o paso de configuración: el mensaje de excepción y su cadena de causas tal como los imprime la consola de Gradle, como los errores del compilador de una `compileJava` tarea fallida o el error en un script de compilación. No se recopilan las trazas de pila ni la salida de las tareas. El plugin convierte las rutas dentro del proyecto en relativas antes de enviar el informe, y Tuist oculta las credenciales y otras rutas locales que reconoce. Cada mensaje está limitado a 16 KiB, y una compilación conserva los mensajes de un máximo de 32 pasos fallidos.

Los mensajes de fallo son visibles para los miembros del proyecto a través de la interfaz de programación de aplicaciones, las herramientas de Model Context Protocol (`get_gradle_build`, `list_gradle_build_tasks` y `get_gradle_build_step`) y la CLI:

```bash
tuist build gradle failure list <build-id>
```

Los mensajes pueden contener fragmentos de código y detalles del proyecto. Los informes publicados sin credenciales a través de [publicación con confianza de red](#network-trusted-publishing) no los incluyen. Tuist los conserva junto con el resto de los datos de compilación de Gradle durante 90 días.
