---
{
  "title": "Origin",
  "titleTemplate": ":title | Forjas Git | Integraciones | Guías | Tuist",
  "description": "Conecta repositorios nativos de Cursor Origin a los informes de pull requests de Tuist."
}
---
# Integración con Origin {#origin}

Tuist puede publicar informes de compilación, tests, previsualizaciones y paquetes en pull requests de [Cursor Origin](https://cursor.com/docs/api/origin) . Actualiza el Tuist Run Report existente de la aplicación en lugar de publicar un nuevo comentario por cada subida.

Instalar la aplicación no ejecuta compilaciones ni tests. Tus flujos de trabajo existentes continúan subiendo resultados a Tuist, y la integración incorpora esos resultados a tus pull requests.

## Configuración {#setup}

Un administrador de la cuenta de Tuist debe abrir **Configuración → Integraciones**, elegir **Instalar aplicación de Origin** en la tarjeta de Origin y aprobar el acceso en Cursor. Elige la cuenta o el namespace de Origin y los repositorios a los que Tuist debe acceder, y luego vuelve a Tuist. La conexión pertenece a la cuenta de Tuist, no a un proyecto individual.

También puedes instalar la aplicación directamente desde Origin. Después de aprobar el acceso, inicia sesión en Tuist si es necesario y elige la organización que quieres conectar. Solo están disponibles las organizaciones que administras y tu cuenta personal. Tuist siempre pregunta, incluso si tu cuenta personal es la única opción. Si la organización de Tuist de tu equipo no aparece en la lista, elige **Crear una organización**, o pide a uno de sus administradores que te haga administrador. La lista se actualiza mientras la página está abierta, por lo que la organización aparecerá sin tener que empezar de nuevo, siempre que la elijas en un plazo de diez minutos después de volver a Tuist. Si empiezas desde Tuist, la organización ya estará seleccionada y este paso se omitirá.

Elige **Añadir nueva conexión de proyecto** para abrir el modal de selección de repositorios. Selecciona un proyecto de Tuist no conectado y uno de los repositorios descubiertos desde la cuenta de Origin conectada, y luego elige **Crear conexión**. Si hay varias cuentas de Origin conectadas, elige primero la cuenta. Solo los repositorios nativos de Origin están disponibles para conectar. Tuist verifica de nuevo el acceso a los pull requests antes de conectar el proyecto y adopta la rama por defecto del repositorio.

Usa **Gestionar integración** para abrir el flujo de consentimiento de Cursor en una nueva pestaña y ajustar el acceso a los repositorios o conectar otra cuenta de Origin. Los fallos al cargar los repositorios muestran **Reintentar**, separados de una lista de repositorios vacía exitosa.

Usa un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> para autenticar las subidas de resultados.

## Informes y permisos {#reports-and-permissions}

Al aprobar la aplicación, otorgas los permisos necesarios para conectar repositorios y publicar informes:

| Permiso | Uso |
| --- | --- |
| Pull requests: lectura | Encuentra el pull request abierto para el commit reportado. |
| Revisiones de pull requests: lectura y escritura | Lee, publica y actualiza el comentario del Tuist Run Report. |
| Metadatos del repositorio: lectura | Descubre repositorios y sus ramas por defecto. Incluido automáticamente por Origin. |

Tuist no necesita acceso a tu código fuente ni permiso para fusionar pull requests.

Para asociar resultados con un pull request, las subidas deben incluir la URL de clonación de Origin del repositorio, la referencia de Git y el SHA completo del commit. Tuist publica el informe solo cuando estos identifican un único pull request abierto en su commit HEAD actual. Los resultados de commits sustituidos no sobrescriben el informe actual.

La tarjeta de Origin lista las conexiones de proyecto a repositorio. Elige **Gestionar → Eliminar conexión** en una conexión de proyecto para detener sus informes sin desinstalar la app. Desinstala la app en Cursor para revocar su acceso; Tuist elimina la instalación y sus conexiones de proyecto cuando procesa la notificación de instalación.

## Servidores autoalojados {#server-configuration}

Si alojas tu propio servidor de Tuist, registra y configura primero una app de Origin para tu despliegue. Sigue las <.localized_link href="/guides/server/self-host/server#platform-origin">instrucciones de autoalojamiento de Origin</.localized_link> y luego vuelve a los pasos de configuración anteriores para conectar cuentas y proyectos.
