---
{
  "title": "Buildkite",
  "titleTemplate": ":title · Proveedores de CI · Runners · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta tu primer job de Buildkite en Tuist Runners: conecta tu clúster, nombra una cola con el nombre de un perfil de Tuist y dirígela desde un paso."
}
---
# Buildkite {#buildkite}

Tuist supervisa las colas autoalojadas en tu clúster de Buildkite y ejecuta los jobs que encuentra allí en la flota. Tus pipelines siguen ejecutándose en Buildkite; solo cambia el cómputo. Ejecutar un job en la flota requiere tres cambios: conecta tu clúster, nombra una cola con el nombre de un <.localized_link href="/guides/features/runners/profiles">perfil</.localized_link> de Tuist y dirígela desde un paso.

1. **Conecta tu clúster** En Buildkite, abre tu clúster, ve a **Tokens de agente**, y crea un token; empieza por `bkct_`. En tu panel de Tuist, ve a **Ajustes → Integraciones**, elige **Conectar** en la tarjeta de Buildkite e introduce el slug de tu organización y el token. El token se guarda cifrado y no se vuelve a mostrar. Para cambiar la organización o rotar el token más tarde, edita los campos de la tarjeta y elige **Guardar cambios**. Tuist comienza a supervisar el clúster en menos de un minuto.
2. **Nombra una cola con el nombre de un perfil de Tuist** Cada cuenta activada empieza con dos <.localized_link href="/guides/features/runners/profiles">perfiles</.localized_link> listos para usar, `linux` y `macos`, y un job se recoge cuando la clave de su cola coincide con la etiqueta de un perfil. Crea colas autoalojadas en tu clúster con las claves `tuist-linux` y `tuist-macos`, y luego dirige una desde un paso:

   ```yaml
   # .buildkite/pipeline.yml
   steps:
     - label: "Test"
       command: tuist test
       agents:
         queue: tuist-macos # or tuist-linux
   ```

3. **Haz push y observa** El job se encola, lo reclama un runner y se transmite de vuelta a la **Runners** sección de tu panel de Tuist, donde puedes seguir sus logs, pasos y métricas de la máquina. El runner envía el log desde dentro del job con una credencial limitada a ese único job, por lo que no se necesita ningún token de la API de Buildkite.

## Pausar y desconectar {#pausing-and-disconnecting}

Pausar el envío a una cola de Buildkite evita que Tuist tome nuevos jobs de ella. Los jobs que ya se están ejecutando no se ven afectados.

Desconectar el clúster en la tarjeta de Buildkite en **Ajustes → Integraciones** hace que Tuist deje de supervisarlo por completo.

## Volúmenes de caché {#cache-volumes}

Mantén las cachés de Xcode, de módulos y de Gradle, y otros directorios entre jobs con los <.localized_link href="/guides/features/runners/cache-volumes">volúmenes de caché</.localized_link>. Añádelos después del checkout y antes de los comandos que los usen.
