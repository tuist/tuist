---
{
  "title": "GitHub",
  "titleTemplate": ":title | Forjas Git | Integraciones | Guías | Tuist",
  "description": "Aprende a integrar Tuist con GitHub para mejorar tus flujos de trabajo."
}
---
# Integración con GitHub {#github}

Los repositorios de Git son el centro de la gran mayoría de los proyectos de software. Nos integramos con GitHub para ofrecerte los análisis de Tuist directamente en tus pull requests y ahorrarte configuración, como la sincronización de tu rama por defecto.

## Configuración {#setup}

Deberás instalar la aplicación de Tuist para GitHub en la pestaña `Integrations` de tu organización:
![Una imagen que muestra la pestaña de integraciones](/images/guides/integrations/gitforge/github/integrations.png)

También puedes instalar la app directamente desde GitHub. Inicia sesión en Tuist si es necesario, autoriza la GitHub App para que Tuist pueda verificar tu acceso a la instalación y elige la organización de Tuist a la que conectarte. Debes ser el propietario de la organización de GitHub (o de la cuenta personal de GitHub) donde se instala la app. Solo están disponibles las organizaciones de Tuist que administras y tu cuenta personal de Tuist. Tuist omite el selector solo cuando la app se instala en tu cuenta personal de GitHub y tu cuenta personal de Tuist es la única opción. Para una organización de GitHub, Tuist siempre pregunta, incluso si tu cuenta personal es la única opción. Si la organización de Tuist de tu equipo no aparece en la lista, elige **Crear una organización**, o pide a uno de sus administradores que te haga administrador. La lista se actualiza mientras la página está abierta, por lo que la organización aparecerá sin tener que empezar de nuevo, siempre que la elijas en los diez minutos siguientes a volver a Tuist. Cuando empiezas desde Tuist, la organización ya está seleccionada y este paso se omite.

Después de eso, puedes añadir una conexión de proyecto entre tu repositorio de GitHub y tu proyecto de Tuist:

![Una imagen que muestra cómo añadir la conexión del proyecto](/images/guides/integrations/gitforge/github/add-project-connection.png)

Una vez instalada la app, también puedes vincular un proyecto sin usar el panel de control:

- **CLI:** `tuist project repository connect owner/name`, y `tuist project repository disconnect` para eliminar el enlace.
- **API REST:** `PUT` y `DELETE` en `/api/projects/{account_handle}/{project_handle}/vcs-connection`.
- **Model Context Protocol:** las herramientas `connect_project_repository` y `disconnect_project_repository`.

El repositorio debe ser uno al que la instalación de la GitHub App pueda acceder, y el proyecto adopta la rama por defecto del repositorio. Los tokens de la cuenta necesitan el ámbito `project:admin:write`.

> [!TIP]
> **Allowlisting de IP**
>
> Si tu organización de GitHub usa [listas de permitidos de IP](https://docs.github.com/en/organizations/keeping-your-organization-secure/managing-security-settings-for-your-organization/managing-allowed-ip-addresses-for-your-organization) o tu instancia de GitHub está detrás de un firewall, asegúrate de añadir a la lista de permitidos las <.localized_link href="/guides/server/network#outbound-ip-addresses">direcciones IP de salida</.localized_link> de Tuist para que la integración pueda comunicarse con tu repositorio.

### GitHub Enterprise Server {#github-enterprise-server}

Tuist también se integra con instancias autoalojadas de GitHub Enterprise Server (GHES). En la tarjeta de integración de GitHub, cambia a la **Servidor Enterprise** pestaña, introduce la URL base de tu GHES (por ejemplo, `https://github.example.com`) y haz clic en instalar.

Dado que las GitHub Apps están limitadas a una única instancia de GitHub, Tuist no puede reutilizar su app de github.com en tu GHES; en su lugar, el botón de instalación te guía a través del [flujo de manifiesto de la app](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest): GHES guía a tu administrador en el registro de una nueva app de Tuist en la instancia y luego devuelve las credenciales de la nueva app a Tuist. Tuist almacena esas credenciales cifradas por instalación y las utiliza para cada llamada a la API, firma de webhook y enlace a tus repositorios a partir de entonces.

No se necesita configuración adicional en el servidor de Tuist; el flujo de manifiesto genera y aprovisiona todo automáticamente.

#### Permisos de la app y eventos de webhook {#github-app-permissions}

Tuist requiere los siguientes **permisos de repositorio** para comentarios de PR, comprobaciones de tamaño del bundle y comprobaciones de cobertura:

| Permiso | Acceso | Se usa para |
|---|---|---|
| Metadatos (`metadata`) | Solo lectura | Metadatos básicos del repositorio; requeridos por GitHub para cada App |
| Pull requests (`pull_requests`) | Lectura y escritura | Lectura de pull requests, incluyendo el SHA de su commit head, y listado, publicación y actualización de comentarios de PR |
| Checks (`checks`) | Lectura y escritura | Creación y actualización de ejecuciones de comprobación, incluidas las comprobaciones de tamaño del bundle y de cobertura |
| Contenido (`contents`) | Solo lectura | Lectura y comparación de commits, para comprobaciones de cobertura y cobertura de parches en repositorios privados |

Tuist utiliza el evento de webhook `check_run` para gestionar las acciones de las comprobaciones de tamaño del bundle y de cobertura. El flujo del manifiesto configura esta suscripción automáticamente.

Si tu App se registró sin **Contenido**, los repositorios privados no obtienen ninguna comprobación de cobertura ni cobertura de parches, y **Ajustes del proyecto → Cobertura de código** lo indica mientras la puerta de cobertura está activada. Añade el permiso en los ajustes de la App en tu instancia de GitHub Enterprise Server y, a continuación, acéptalo donde esté instalada la App.

Las apps registradas antes de noviembre de 2026 también solicitaron **Incidencias** (lectura y escritura), y los eventos `Pull request` e `Issue comment`. Tuist no los utiliza para informes ni comprobaciones. Puedes eliminarlos en los ajustes de la App; la eliminación de permisos surte efecto sin necesidad de reinstalar la App.

#### Permisos de la app para Workflows {#github-app-workflows}

<.localized_link href="/guides/features/workflows">Workflows</.localized_link> requiere más permisos que los solicitados en el flujo del manifiesto. Añádelos en la configuración de la app en tu instancia y, a continuación, acepta los nuevos permisos donde está instalada la app:

- **Contenido** (`contents`), de solo lectura, si tu App aún no lo tiene, para recibir pushes y clonar repositorios privados.
- Los eventos `Push` y `Pull request`, que inician las ejecuciones.

#### Rotación de credenciales {#rotating-credentials}

Tuist almacena la clave privada de la app y el secreto del webhook para tu instancia. Un administrador de la organización puede reemplazar ambos desde la tarjeta de GitHub en la página de integraciones de la organización sin necesidad de reinstalar la app:

- **Clave privada:** En la configuración de la app en tu instancia de GitHub, genera una nueva clave privada. Haz clic en **Reemplazar clave privada…**, pega el archivo PEM descargado en el diálogo y confirma. Tuist comprueba que GitHub acepta la clave para la app antes de almacenarla. Luego, elimina la clave antigua en la configuración de la app. Las apps de GitHub pueden tener varias claves activas, por lo que nada dejará de funcionar entre los dos pasos.
- **Secreto del webhook:** Haz clic en **Rotar secreto del webhook…** y confirma en el diálogo. Tuist genera un nuevo secreto y lo establece en la app a través de tu API de GitHub. Por defecto, Tuist acepta las entregas firmadas con el secreto anterior durante una hora más. Si GitHub no puede confirmar la actualización, la página muestra **No se ha podido confirmar la actualización del secreto**. Haz clic en **Reintentar actualización** después de comprobar la conexión con la API. Tuist reenvía el reemplazo guardado, incluso después de recargar la página; no restaura la configuración anterior si la respuesta es incierta.
- **Sospecha de compromiso del secreto del webhook:** Selecciona **Revocar el secreto antiguo inmediatamente** en el diálogo de rotación antes de confirmar. Tuist deja de aceptar el secreto antiguo sin superposición, incluso si GitHub no puede confirmar el reemplazo. Esto puede interrumpir las entregas hasta que lo reintentes. Para finalizar una superposición existente sin generar otro secreto, haz clic en **Revocar…** en la **Secreto anterior** fila y confirma. GitHub no reenvía automáticamente los webhooks fallidos; reenvía las entregas afectadas desde la configuración avanzada de la app tras la recuperación.

Tuist no almacena el secreto del cliente OAuth de la app. Puedes eliminar los secretos de cliente en la configuración de la app.

Para la configuración manual de la App en github.com con un servidor de Tuist autoalojado, consulta <.localized_link href="/guides/server/self-host/server#platform-github-registering-the-app">la guía de autoalojamiento</.localized_link>.

#### URL de navegador y API separadas {#separate-browser-and-api-urls}

Si los ingenieros acceden a GitHub Enterprise a través de un hostname interno mientras los servicios de terceros usan un proxy externo, configura ambas direcciones antes de hacer clic en instalar:

| Campo | Ejemplo | Usado por |
|---|---|---|
| **URL del servidor** | `https://github.internal.company.com` | Tu navegador, para el registro y la instalación de la App, y los enlaces a GitHub desde Tuist |
| **URL de la API** | `https://github-proxy.company.com/api/v3` | Los servidores de Tuist, para el intercambio de manifiesto y código, tokens de acceso, acceso al repositorio, comentarios de PR y checks |

La URL de la API es la URL base completa de la API REST, incluyendo `/api/v3` o la ruta equivalente expuesta por tu proxy. Tuist no añade `/api/v3` a una URL de API explícita. Déjala vacía si un único hostname funciona tanto para tu navegador como para Tuist; las conexiones existentes seguirán usando `<Server URL>/api/v3`.

Ambas direcciones deben enrutar a la **misma instancia de GitHub Enterprise**. Tu navegador solo necesita alcanzar la URL del servidor, no el proxy de la API. Los servidores de Tuist solo necesitan alcanzar la URL de la API, no el hostname interno del navegador.

Para el proxy externo:

- Usa HTTPS con un certificado de confianza para los servidores de Tuist y DNS público que resuelva a direcciones IP públicas. Las anulaciones de la URL de la API no eluden las protecciones de IP privada/SSRF de Tuist. La anulación debe apuntar a tu instancia de Enterprise, no a `github.com` ni a un endpoint `*.github.com`.
- Incluye en la lista de permitidas cada <.localized_link href="/guides/server/network#outbound-ip-addresses">dirección IP de salida</.localized_link> de Tuist.
- Reenvía los endpoints de la API REST que usa Tuist, incluyendo `POST /api/v3/app-manifests/{code}/conversions`, `POST /api/v3/app/installations/{installation_id}/access_tokens`, y los endpoints de la API del repositorio para comentarios y checks. Estas son las rutas upstream de GitHub; tradúcelas si tu proxy expone un prefijo diferente.
- Reenvía las solicitudes a GitHub sin redirecciones HTTP ni una página de inicio de sesión interactiva. Tuist no sigue automáticamente las redirecciones de la API de Enterprise, por lo que no pueden eludir las comprobaciones de IP pública. El endpoint de conversión de manifiestos debe ser accesible durante la configuración, antes de que Tuist tenga las credenciales de la App. Las descargas de logs de GitHub Actions son una excepción: Tuist sigue las redirecciones de archivos firmados solo a través de HTTPS, comprueba y ancla cada destino a una IP pública, y no reenvía el token de instalación.

GitHub puede devolver enlaces de paginación usando su hostname interno. Tuist reasigna los enlaces desde la instancia de GitHub configurada a la URL de la API, preservando el prefijo de ruta de tu proxy; los enlaces a orígenes no relacionados se rechazan.

Por separado, GitHub debe poder entregar webhooks a `https://tuist.dev/webhooks/github` (o `/webhooks/github` en tu servidor de Tuist autoalojado). Los ingenieros deben poder volver a Tuist para completar las callbacks del navegador. La URL de la API no cambia ninguno de los dos destinos.

Los administradores de la organización también pueden cambiar o borrar la URL de la API en una integración de Enterprise existente usando **Guardar URL de la API** en la tarjeta de integración. No es necesario reinstalar la App ni reconectar el proyecto. Borrarla restaura `<Server URL>/api/v3`. Guardar valida el formato de la URL, no la conectividad del proxy. El procesamiento de webhooks puede tardar hasta un minuto en usar la dirección cambiada porque las búsquedas de instalación se almacenan en caché; las solicitudes que ya estén en curso pueden seguir usando la dirección anterior.

> [!NOTE]
> **Plan Enterprise solo en el servidor alojado de Tuist**
>
> En el servidor alojado de Tuist (`https://tuist.dev`), la integración con GitHub Enterprise Server está disponible exclusivamente para organizaciones en el **Enterprise** plan. Las implementaciones autoalojadas de Tuist pueden usarla en cualquier plan.

## Comentarios de pull/merge requests {#pull-merge-request-comments}

La app de GitHub publica un informe de ejecución de Tuist, que incluye un resumen del PR, con enlaces a las últimas <.localized_link href="/guides/features/previews/xcode#pullmerge-request-comments">previews</.localized_link> o <.localized_link href="/guides/features/selective-testing/generated-xcode-project#pullmerge-request-comments">tests</.localized_link>:

Tuist actualiza un único comentario a medida que llegan los resultados. Las compilaciones de Gradle aparecen por separado para cada proyecto raíz y conjunto de tareas solicitadas; volver a ejecutar las mismas tareas reemplaza el resultado anterior de esa invocación. El historial completo de compilaciones sigue disponible en Tuist.

Los comentarios están habilitados por defecto, lo que conserva los informes de las integraciones existentes. Para desactivarlos o volver a activarlos en un proyecto, abre **Ajustes del proyecto → Integraciones** y activa el interruptor de **GitHub → Comentarios del informe de ejecución**. Cada proyecto tiene su propia configuración; las conexiones de repositorios se siguen gestionando en los ajustes de la organización.

Desactivar los comentarios no desactiva la subida de compilaciones o tests, los resúmenes de trabajos de GitHub Actions, las conexiones de repositorios ni otras funcionalidades de integración de GitHub. Los comentarios existentes no se eliminan.

![Una imagen que muestra el comentario del pull request](/images/guides/integrations/gitforge/github/pull-request-comment.png)

> [!NOTE]
> **Requisitos**
>
> El comentario solo se publica cuando tus ejecuciones de CI están <.localized_link href="/guides/server/authentication#continuous-integration">autenticadas</.localized_link>.

> [!NOTE]
> **`GITHUB_REF`**
>
> Si tienes un flujo de trabajo personalizado que no se activa con un commit de PR, sino por ejemplo con un comentario de GitHub, es posible que debas asegurarte de que la variable `GITHUB_REF` esté configurada como `refs/pull/<PR_NUMBER>/merge` o `refs/pull/<PR_NUMBER>/head`.
>
> Puedes ejecutar el comando correspondiente, como `tuist share`, con la variable de entorno `GITHUB_REF` como prefijo: <code v-pre>GITHUB_REF="refs/pull/${{ github.event.issue.number }}/head" tuist share</code>

## Artefactos de pull request {#pull-request-artifacts}

En GitHub.com, Tuist también publica el informe de ejecución como un [artefacto de pull request](https://docs.github.com/en/pull-requests/reference/pull-request-artifacts). Se abre en la pestaña **Artefactos** y comienza con lo que necesita tu atención:

- **Fallos en los tests**, con el error y la frecuencia con la que cada test pasó en otras ejecuciones de CI de los últimos 30 días.
- **Tests inestables** que fallaron y pasaron en el mismo commit, y cuándo fue la última vez que mostraron inestabilidad.
- **Líneas modificadas sin un test**, que se muestran en el código.

A continuación se muestran las previsualizaciones, ejecuciones de tests, compilaciones y cobertura por módulo y archivo.

![El informe de ejecución de Tuist como artefacto de pull request, con un resumen de tests, cobertura y compilaciones, y un test inestable](/images/guides/integrations/gitforge/github/pull-request-artifact.png)

Los artefactos de pull request están en vista previa pública, por lo que cada persona que quiera ver el informe debe activarlos en su propia cuenta de GitHub:

1. En GitHub, haz clic en tu foto de perfil y luego en **Vista previa de funciones**.
2. Selecciona **Artefactos de pull request**, y luego haz clic en **Habilitar**.

El comentario del pull request sigue disponible para todos los demás y para GitHub Enterprise Server. Desactivar **Comentarios del informe de ejecución** en **Ajustes del proyecto → Integraciones** desactiva ambos.

## Resumen del trabajo de GitHub Actions {#github-actions-job-summary}

El CLI de Tuist y el plugin de Gradle escriben los resultados de los tests y las compilaciones en el [resumen del trabajo](https://github.blog/news-insights/product-news/supercharging-github-actions-with-job-summaries/) en GitHub Actions. El resumen enlaza al informe completo en Tuist, donde hay disponibles análisis más detallados, como tests inestables y diferencias en el tamaño del paquete.

Para Gradle, cada informe de compilación o test subido correctamente añade su propio resumen, conservando otro contenido escrito por herramientas como `gradle/actions/setup-gradle`. Esto requiere una versión del plugin que incluya soporte para resúmenes de trabajos; las versiones anteriores del plugin de Gradle solo informan a través del comentario de PR de la app de GitHub. No es necesario conectar la app de GitHub para los resúmenes de trabajos, y desactivar los **Comentarios del informe de ejecución** no les afecta.

Cuando hay un destino de resumen de GitHub Actions disponible, Gradle espera a que se completen las subidas y los resúmenes antes de salir, incluso si `uploadInBackground` está habilitado. GitHub captura el resumen cuando finaliza el paso del flujo de trabajo.

![Una imagen que muestra el informe de ejecución de Tuist en el resumen del trabajo de GitHub Actions](/images/guides/integrations/gitforge/github/github-actions-job-summary.png)

Esto es especialmente útil con las [colas de merge](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue). Una ejecución en la cola de merge no está asociada a un pull request, por lo que no se publica ningún comentario, pero el resumen del trabajo sigue mostrando los resultados.

> [!NOTE]
> **Requisitos**
>
> Los resúmenes de trabajos requieren una subida de informe exitosa. En el servidor alojado de Tuist, tus ejecuciones de CI deben estar <.localized_link href="/guides/server/authentication#continuous-integration">autenticadas</.localized_link>. Las instancias autoalojadas también pueden aceptar informes sin credenciales cuando la publicación de informes con confianza de red está habilitada.
