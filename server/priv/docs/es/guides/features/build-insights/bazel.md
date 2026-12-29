---
{
  "title": "Análisis de compilaciones de Bazel",
  "titleTemplate": ":title · Análisis de compilaciones · Funcionalidades · Guías · Tuist",
  "description": "Haz un seguimiento de la duración de los comandos de Bazel, los totales de caché y los diagnósticos de la ruta crítica en el panel de Tuist."
}
---
# Análisis de compilaciones de Bazel {#bazel-build-insights}

Cada `build`, `test`, y otros comandos de Bazel aparecen en el panel de **Invocaciones** de proyectos: tipo de comando, estado de salida, hora de inicio y fin, duración, y los aciertos, fallos, descargas y subidas de caché que Bazel atribuyó a esa misma invocación.

Los datos de invocación se entregan a través del [Build Event Protocol](https://bazel.build/remote/bep). La configuración lo integra por ti cuando ejecutas `tuist bazel setup`; no se necesitan flags adicionales para empezar a ver las invocaciones.

## Lo que muestra el panel {#what-the-dashboard-shows}

Cada invocación registra:

- El comando que ejecutó Bazel, su código de salida, la hora de inicio y fin, y la duración total.
- Recuentos de acciones, objetivos y paquetes.
- Una línea de tiempo de compilación acotada y un resumen de la ruta crítica.
- Aciertos, fallos, descargas y subidas de caché atribuidos a la invocación.
- Líneas del log de progreso capturadas durante la ejecución, en orden de ejecución.
- La versión de Bazel, la rama y el commit de git cuando Bazel los reporta, y si la ejecución ocurrió en CI.

La actividad de caché que Bazel no puede atribuir a una invocación completada, por ejemplo cuando un comando se interrumpe a mitad de ejecución, sigue apareciendo en el proyecto **Vista general** como una observación de caché remota sin procesar. No se trata como evidencia de éxito del comando, duración o resultados de tests.

## Metadatos personalizados {#custom-metadata}

Adjunta datos de clave-valor a las invocaciones para comparar ejecuciones de diferentes equipos, hardware o flujos de trabajo. Los valores aparecen en la página de detalles de cada invocación y a través de la interfaz de programación de aplicaciones y las herramientas del Model Context Protocol.

Establece metadatos con el `--build_metadata` flag integrado de Bazel:

```bash
bazel build --build_metadata=TICKET=TUIST-123 --build_metadata=RUNNER=macos-14 //...
```

O establécelos una vez por lane en tu `.bazelrc`:

```text
build:ci --build_metadata=RUNNER=macos-14
```

Cada invocación puede incluir hasta 20 entradas personalizadas. Las claves pueden contener hasta 50 caracteres y los valores hasta 500 caracteres. Las entradas que superen esos límites se descartan antes de almacenar la invocación, por lo que una entrada inválida no impide que se registre el resto del informe.

Las claves de contexto que Tuist deriva del entorno de compilación, como `CI`, `GIT_BRANCH`, y `GIT_COMMIT`, no se almacenan como valores personalizados porque ya rellenan campos de primera clase en la invocación.

Los metadatos personalizados son visibles para los miembros del proyecto en el panel y a través de la interfaz de programación de aplicaciones y las herramientas del Model Context Protocol. No los uses para credenciales, tokens de acceso u otros datos sensibles.

## Desactivar {#opting-out}

La transmisión del Build Event Protocol lleva argumentos de línea de comandos, valores de entorno y salida de comandos. Tuist solo conserva los campos de comandos completados listados arriba y descarta el resto, pero si prefieres no enviar la transmisión de eventos en absoluto, vuelve a ejecutar la configuración con:

```bash
tuist bazel setup --no-build-insights
```

El `.bazelrc.tuist` generado luego configura solo la caché remota. Las invocaciones dejan de aparecer en el panel, y las observaciones de caché permanecen en la página de **Vista general** .

## Retención de datos {#data-retention}

Tuist conserva las invocaciones de Bazel y sus logs durante 90 días. Consulta la <.localized_link href="/guides/server/data-retention">retención de datos</.localized_link> para la política completa.
