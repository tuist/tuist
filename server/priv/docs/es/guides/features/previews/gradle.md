---
{
  "title": "Previews de Gradle",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Compila y comparte aplicaciones para Android y herramientas de línea de comandos nativas desde proyectos de Gradle con Tuist Previews."
}
---
# Previews de Gradle

Compila y comparte aplicaciones para Android y herramientas de línea de comandos nativas directamente desde Gradle. Comienza con la <.localized_link href="/guides/get-started/gradle-project">guía de proyectos de Gradle</.localized_link> para conectar el proyecto y autenticarte.

## Aplicaciones para Android

```bash
./gradlew :app:tuistShareDebug
```

El plugin de configuración `dev.tuist` registra una tarea `tuistShare<Variant>` para cada variante de aplicación del Android Gradle Plugin (8.8.2 o posterior). Reemplaza `app` y `Debug` con el módulo y la variante de tu aplicación, por ejemplo `:app:tuistShareDemoDebug` para un product flavor. La tarea compila el APK a través de las dependencias de artefactos declaradas por Gradle antes de publicarlo. También funciona cuando los resultados de la compilación están actualizados o se restauran desde la caché de compilación.

Solo se admite un único APK de aplicación universal y firmado. La variante de depuración de Android normalmente usa una clave de firma de depuración; las variantes de release necesitan tu propia configuración de firma. La tarea verifica la firma del APK antes de la autenticación o la subida. Se rechazan los APK sin firmar, inválidos, de instrumentación y divididos. Los módulos de librería, los APK de tests y los Android App Bundles (`.aab`) no son objetivos de publicación.

## Herramientas de línea de comandos nativas

Los proyectos que usan el plugin `cpp-application` o `swift-application` de Gradle obtienen una tarea de compartición para cada binario nativo:

```bash
./gradlew :app:tuistShareMainDebug
```

La tarea compila y empaqueta la distribución instalada, incluyendo su lanzador y las librerías de tiempo de ejecución. Usa `tuistShareMainRelease` para el binario de release. Los proyectos dirigidos a múltiples máquinas tienen una tarea para cada binario; ejecuta `./gradlew :app:tasks --all` para encontrar sus nombres.

Se admiten ejecutables nativos de macOS y Linux para arm64 o x86_64. Compila en la plataforma de destino con el toolchain requerido por tu plugin de Gradle. Las aplicaciones JVM y sus scripts de lanzador generados no son compatibles con esta integración.

## Comportamiento de publicación

Las tareas de compartición publican usando las credenciales existentes de Tuist del plugin, sin invocar la CLI de Tuist. Las tareas ordinarias de `assemble`, `build` y de tests nunca publican previews.

Después de compartir, abre **Previews** en tu proyecto para copiar el enlace. Repetir la compartición de la misma compilación y track reutiliza su publicación, incluso después de un acierto de caché de compilación. Las subidas fallidas o no confirmadas hacen que la tarea de compartición falle; no se reportan como previews exitosas.

## CI y tracks

Configura <.localized_link href="/guides/integrations/continuous-integration">la autenticación de CI</.localized_link> con las mismas credenciales que usas para las demás funcionalidades autenticadas del plugin, y luego solicita la publicación explícitamente:

```bash
./gradlew :app:tuistShareDebug --track nightly
```

Añade `--track nightly` a una tarea de compartición nativa de la misma manera. Las tareas usan el proyecto de Tuist configurado, la URL del servidor y la configuración del proxy. La publicación de previews siempre requiere autenticación. Los metadatos de revisión de Git, las notas de la versión y los comentarios automáticos de pull-request no son adjuntados por estas tareas.

Las publicaciones de artefactos expiran después de 30 días en Tuist alojado. Las instancias autoalojadas usan `TUIST_APP_PREVIEW_RETENTION_DAYS`; dejarlo sin configurar desactiva la expiración para esta familia. Las publicaciones expiradas no se pueden reactivar repitiendo la misma intención.

## Compartir un APK existente

Para un APK compilado fuera de este flujo de trabajo, o para incluir notas de la versión con el flujo de subida heredado, la CLI sigue disponible:

```bash
tuist share app/build/outputs/apk/debug/app-debug.apk \
  --track nightly --release-notes "Improve checkout"
```

Consulta <.localized_link href="/guides/features/previews#run-a-preview">Ejecutar una preview</.localized_link> para ejecutar compilaciones publicadas, gestionar el acceso, los tracks y las insignias de README.

<!-- @snippet: ./_tuist-share -->
