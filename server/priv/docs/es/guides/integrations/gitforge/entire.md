---
{
  "title": "Entire",
  "titleTemplate": ":title | Forjas Git | Integraciones | Guías | Tuist",
  "description": "Publica análisis de compilaciones, tests, paquetes y previsualizaciones de Tuist en los Trails de Entire."
}
---
# Integración con Entire {#entire}

Tuist puede publicar análisis de compilaciones, tests, previsualizaciones y paquetes en Trails abiertos y en borrador [Trails](https://docs.entire.com/guides/trails/overview) en [Entire](https://entire.com) repositorios. Cada Trail recibe un control de Tuist con el informe de ejecución, los hallazgos de cambio completo para tests fallidos e inestables, y un comentario de resumen que Tuist actualiza a medida que llegan nuevos análisis, en lugar de publicar uno nuevo por cada carga.

Instalar el plugin no ejecuta compilaciones ni tests. Tus flujos de trabajo existentes continúan subiendo resultados a Tuist, y la integración lleva esos resultados a tus Trails.

## Configuración {#setup}

Un administrador de la cuenta de Tuist instala el plugin y luego conecta los repositorios a los proyectos de Tuist, al igual que con las integraciones de <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link> y <.localized_link href="/guides/integrations/gitforge/origin">Origin</.localized_link>.

1. Abre la **Configuración → Integraciones**.
2. En la tarjeta de Entire, elige **Instalar plugin de Entire**. Elige el proyecto de Entire y los repositorios que quieres compartir con Tuist.

   ![Instala el plugin de Entire desde las integraciones de la cuenta](/images/guides/integrations/gitforge/entire/integrations.png)

3. De vuelta en Tuist, elige **Añadir nueva conexión de proyecto**. En **Elegir repositorio al que conectarse**, selecciona tu proyecto de Tuist y el repositorio de Entire, y luego elige **Crear conexión**. Si solo hay un proyecto de Tuist disponible, se selecciona automáticamente.

   ![Conectar un proyecto de Tuist a un repositorio de Entire](/images/guides/integrations/gitforge/entire/add-project-connection.png)

4. Sigue subiendo resultados desde CI con tus comandos de Tuist existentes y autenticados, por ejemplo, usando un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link>. Tuist empareja los resultados con el commit head actual de cada Trail, por lo que no se necesitan flags específicos de Entire.

Un proyecto de Tuist puede mantener su conexión con GitHub y al mismo tiempo publicar en Entire, lo cual es útil cuando el repositorio de Entire es un espejo de un repositorio de GitHub. La integración no requiere el ejecutor de CI de Tuist ni cambia tu proveedor de CI.

## Informes y permisos {#reports-and-permissions}

Al instalar el plugin, otorgas los permisos que necesita para encontrar Trails y publicar informes:

| Permiso | Utilizado para |
| --- | --- |
| Contenido del repositorio: lectura | Recibir eventos de Trail y encontrar Trails abiertos y en borrador con sus commits head. |
| Checks: escritura | Publicar el control de Tuist en el commit head del Trail. |
| Hallazgos: escritura | Publicar tests fallidos e inestables como hallazgos, y resolver los hallazgos que un informe más reciente reemplaza. |
| Discusiones: escritura | Publicar y actualizar el comentario de resumen. Sin él, Tuist sigue publicando el control y los hallazgos. |

Tuist no necesita acceso de escritura a tu código fuente ni permiso para fusionar Trails.

Tuist publica tres cosas en cada Trail:

- **Gate:** el check de Tuist aparece bajo **Gates** con el informe de ejecución y un enlace al proyecto en Tuist. Se lista bajo el plugin de Tuist, por separado del **Checks** gate. Finaliza con una conclusión `neutral`, que Entire muestra como aprobada, porque los resultados subidos no indican a Tuist si todos los trabajos de CI esperados han finalizado. No bloquea el merge, incluso si hay hallazgos, por lo que debes mantener los checks requeridos de tu proveedor de CI para aplicar la validación de aprobado o rechazado.
- **Hallazgos:** los tests fallidos y los tests inestables aparecen como hallazgos del cambio completo que enlazan a los casos de test en Tuist. Los hallazgos no contribuyen al gate de revisión del agente de Entire.
- **Comentario de resumen:** al igual que el comentario de pull request en GitHub y Origin, cada proyecto mantiene un comentario de Tuist Run Report por Trail. Si lo eliminas, el siguiente informe lo publicará de nuevo.

A medida que llegan nuevos resultados, Tuist publica un informe actualizado para el head commit actual del Trail y resuelve los hallazgos que reemplaza. Los reintentos no crean revisiones, hallazgos o comentarios duplicados, incluso cuando se pierde la respuesta de Entire a una publicación. Al abrir o reabrir un Trail, se retoman los resultados ya subidos para su head commit. Si no existen resultados para el head commit actual, Tuist no publica nada nuevo, por lo que el gate de un commit anterior no puede satisfacer los requisitos para el nuevo head. Los Trails cerrados y fusionados no se actualizan.

La tarjeta de Entire lista las conexiones de proyecto a repositorio. Elige **Gestionar → Eliminar conexión** en una conexión de proyecto para detener sus informes sin desinstalar el plugin. Los informes ya publicados permanecen en Entire, y al reconectar se inician nuevos informes. Para cambiar el acceso al repositorio del plugin o desinstalarlo, usa la configuración de **Plugins** del proyecto en Entire.

## Servidores autoalojados {#server-configuration}

Si alojas tu propio servidor de Tuist, primero registra y configura un plugin de Entire para tu despliegue. Sigue las <.localized_link href="/guides/server/self-host/server#platform-entire">instrucciones de autoalojamiento de Entire</.localized_link> y luego vuelve a los pasos de configuración anteriores para conectar cuentas y proyectos.
