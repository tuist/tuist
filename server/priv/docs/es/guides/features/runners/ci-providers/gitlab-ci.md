---
{
  "title": "GitLab CI",
  "titleTemplate": ":title · Proveedores de CI · Runners · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta jobs de GitLab CI en los Runners de Tuist con selección de máquina mediante etiquetas de pipeline."
}
---
# GitLab CI {#gitlab-ci}

Tus pipelines se quedan en GitLab. Tuist proporciona una máquina aislada con Linux o macOS para cada job y reporta sus logs y resultados a GitLab y al dashboard de Tuist. Se requiere GitLab 19.3 o superior. Se admiten GitLab.com y las instancias autoadministradas accesibles a través de HTTPS público.

1. **Crea un runner de GitLab** En **Ajustes → CI/CD → Runners**, crea un runner de proyecto. También puedes usar un runner de grupo. Añade todas las etiquetas de perfil de Tuist que quieras usar como etiquetas del runner, por ejemplo `tuist-linux` y `tuist-macos`, y desactiva **Ejecutar jobs sin etiquetar**. Guarda el token de autenticación que muestra GitLab, que empieza por `glrt-`. No necesitas instalar un runner en tu propia máquina.
2. **Conecta una vez en Tuist** En **Ajustes → Integraciones**, elige **Conectar** en la tarjeta de GitLab CI. Introduce la URL de tu GitLab y el token de autenticación del runner. La conexión puede atender jobs que usen diferentes perfiles. Los tokens se almacenan cifrados y no se vuelven a mostrar. Opcionalmente, añade un token de acceso a la API para que los pipelines de merge request puedan guardar volúmenes de caché; consulta [Pipelines de merge request](#merge-request-pipelines).
3. **Elige la máquina en cada job** Establece exactamente una <.localized_link href="/guides/features/runners/profiles">etiqueta de perfil de Tuist</.localized_link> en las `tags` del job. Se permiten otras etiquetas, siempre que el runner de GitLab registrado también las tenga:

   ```yaml
   # .gitlab-ci.yml
   linux-check:
     tags: [tuist-linux]
     script:
       - uname -a

   test:
     tags: [tuist-macos]
     script:
       - tuist test
     retry:
       max: 2
       when: runner_system_failure
   ```

4. **Haz push y supervisa** Tuist empieza a hacer polling en menos de un minuto. Los jobs aparecen en **Runners**, con un enlace al job de GitLab, los logs y las métricas de la máquina. GitLab recibe los logs mientras se ejecuta el job; Tuist recibe el log enmascarado cuando termina.

Tuist lee `CI_JOB_TAGS` de cada asignación y resuelve el perfil dentro de la cuenta de Tuist conectada. No infiere la máquina a partir de `CI_RUNNER_TAGS` ni usa un perfil por defecto. Si faltan etiquetas de perfil de Tuist, son desconocidas o hay varias, el job adquirido falla y se muestra una explicación en su log de GitLab. No sobrescribas `CI_JOB_TAGS` en las variables de tu pipeline.

## Entorno de ejecución {#execution-environment}

Los jobs usan el **shell executor** dentro de una máquina aislada. El checkout, las variables de CI, `before_script`, `script`, `after_script`, los artefactos y la cancelación los gestiona GitLab Runner. Los ajustes `image:` y `services:` del pipeline no configuran este entorno shell; usa las herramientas instaladas en la <.localized_link href="/guides/features/runners/profiles">imagen del runner</.localized_link> o instálalas en tu script.

El token de autenticación reutilizable del runner se queda en el servidor de Tuist. Las máquinas solo reciben credenciales para el job asignado. Actualmente, los permisos de firma de caché se retienen para los jobs de GitLab. Los volúmenes de caché personalizados de Linux verifican la identidad del job y el permiso de guardado a través de la API de GitLab; las variables de CI sobrescribibles no establecen confianza.

GitLab marca un job como en ejecución y empieza su timeout en cuanto Tuist lo adquiere. Mientras los jobs que Tuist ya ha adquirido consumen el límite de concurrencia de tu cuenta, los demás jobs siguen pendientes en GitLab. Un job adquirido espera una máquina hasta su timeout de job, con un máximo de 12 horas. Si ninguna máquina está disponible para entonces, Tuist falla la asignación con `runner_system_failure`, y la política de reintentos anterior permite que GitLab lo reintente. La misma política cubre la pérdida de una máquina runner.

## Rotación de tokens y desconexión {#rotating-tokens-and-disconnecting}

Actualiza los tokens de la conexión y elige **Guardar cambios** para rotarlos. Dejar un token en blanco conserva la credencial existente.

**Desconectar** detiene la adquisición y falla las asignaciones en espera. Los jobs en ejecución continúan con sus propias credenciales. Si no se puede alcanzar GitLab, Tuist conserva la conexión deshabilitada mientras reintenta la cancelación de las asignaciones en espera. La conexión se elimina una vez que esas asignaciones se han resuelto.

## Volúmenes de caché {#cache-volumes}

Conserva las cachés de Xcode, de módulos y de Gradle, y otros directorios entre trabajos mediante <.localized_link href="/guides/features/runners/cache-volumes">volúmenes de caché</.localized_link>. Añádelos después del checkout y antes de los comandos que los utilizan. El volumen de caché de Xcode guarda los resultados de la compilación en el runner; para compartirlos entre runners y con las máquinas de los desarrolladores, activa también <.localized_link href="/guides/features/runners/cache-volumes#xcode-remote-cache">la caché remota de Xcode</.localized_link>..

### Pipelines de merge request {#merge-request-pipelines}

Los pipelines de push, schedule y web del proyecto guardan sus cambios en los volúmenes de caché. Los pipelines de merge request usan la caché y guardan sus cambios solo cuando la conexión tiene un token de acceso a la API:

1. En GitLab, crea un token de acceso de proyecto o grupo con el **Reporter** rol y el scope `read_api`. Un token de grupo cubre todos los proyectos del grupo que se ejecutan en runners de Tuist.
2. En **Ajustes → Integraciones**, pégalo en **Token de acceso a la API** de la tarjeta de GitLab CI y elige **Guardar cambios**.

Tuist luego lee el merge request de cada pipeline de merge request. Los pipelines de los merge requests abiertos desde una rama del propio proyecto guardan sus cambios bajo la rama de origen del merge request, por lo que la <.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">configuración de ramas</.localized_link> del perfil del runner se aplica a esa rama. Los merge requests de forks nunca guardan cambios.

Un pipeline de merge train también compila los merge requests que le preceden, por lo que solo guarda cambios cuando todos provienen del proyecto. No guarda nada si compila más de 10 merge requests, o en un tren fast-forward cuando un merge request anterior o el suyo propio añade varios commits sin hacer squash.

Si Tuist no puede leer un merge request, el trabajo se ejecuta igualmente y usa la caché, pero sus cambios se descartan.

## Prebuilds de sandbox {#sandbox-prebuilds}

El mismo token de acceso a la API permite a Tuist preparar <.localized_link href="/guides/features/sandboxes#ready-macs">Macs listos</.localized_link> para tus proyectos de GitLab: lee el `tuist.toml` de la rama predeterminada de un proyecto y lo clona en los Mac que ejecutan sus prebuilds. Para ello, añade el scope `read_repository` al token. Consulta <.localized_link href="/guides/features/sandboxes#gitlab-repositories">Repositorios de GitLab</.localized_link>.
