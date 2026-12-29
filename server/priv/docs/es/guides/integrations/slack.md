---
{
  "title": "Slack",
  "titleTemplate": ":title | Integraciones | Guías | Tuist",
  "description": "Aprende a usar la integración de Tuist para Slack."
}
---
# Integración de Tuist para Slack {#slack}

La integración de Tuist para Slack muestra el análisis de compilaciones, tests y paquetes directamente en tus canales. Convierte el monitoreo de algo que tu equipo tiene que recordar hacer en algo que ocurre de forma automática. Por ejemplo, tu equipo puede recibir resúmenes diarios del rendimiento de las compilaciones, tasas de aciertos de caché o tendencias del tamaño de los paquetes, y alertas instantáneas en el momento en que una métrica clave empeora o un test se vuelve inestable.

Esta página describe qué hace la integración, cómo instalarla para cada canal y cómo Tuist gestiona tus datos. Para más detalles sobre cómo Tuist recopila, gestiona y almacena datos de terceros, consulta nuestra [política de privacidad](https://tuist.dev/privacy).

## Cómo funciona la integración {#how-it-works}

Tuist envía notificaciones a Slack a través de los [Incoming Webhooks](https://docs.slack.dev/messaging/sending-messages-using-incoming-webhooks). La integración solo solicita el scope `incoming-webhook`. Cada destino de notificación (informe de proyecto, regla de alerta, alerta de test inestable, acción de automatización) corresponde a un único canal de Slack que eliges en el momento de la instalación. Slack crea una URL de webhook por canal y Tuist la almacena para entregar los mensajes.

Tuist nunca lee mensajes, listas de miembros ni ningún otro dato de tu workspace. La integración solo escribe notificaciones en los canales que has autorizado explícitamente.

## Configuración {#setup}

### Informes de proyecto {#project-reports}

Los informes de proyecto entregan un resumen diario de las métricas de compilación, tests y caché de tu proyecto en un canal de Slack de tu elección.

1. Abre la configuración de notificaciones de tu proyecto en el dashboard de Tuist.
2. Haz clic en **Seleccionar canal de Slack** y elige el workspace y el canal en el que quieres que Tuist publique. Slack te pedirá que autorices el scope `incoming-webhook` y elijas un único canal.
3. Elige los días de la semana y la hora a la que quieres que llegue el informe diario.

![Una imagen que muestra la configuración de notificaciones con el informe de Slack configurado](/images/guides/integrations/slack/notifications-settings.png)

Una vez configurado, Tuist envía informes diarios automatizados al canal seleccionado:

<img src="/images/guides/integrations/slack/report.png" alt="An image that shows a Slack report message" style="max-width: 500px;" />

> [!NOTE] CANALES PRIVADOS
> <!-- -->
> Para publicar en un canal privado, abre primero el canal dentro de Slack y añádelo a la lista de canales visibles para la integración durante el paso de autorización.
> <!-- -->

### Reglas de alerta {#alert-rules}

Usa <.localized_link href="/guides/features/automations#create-a-rule">Automations</.localized_link> para enviar alertas de Slack cuando las compilaciones o ejecuciones de tests sean más lentas, bajen los aciertos de caché o aumenten los tamaños de los paquetes. En **Qué**, añade **Enviar notificación de Slack** y autoriza el canal de destino. Añade una acción de Slack independiente en **Recuperación** si quieres recibir un mensaje cuando la métrica vuelva a la normalidad.

Limitar una alerta de tasa de aciertos de caché a tu rama por defecto es útil cuando solo esa rama puebla la caché. Las ramas de pull request que modifican un módulo de bajo nivel tienen un fallo de caché de forma legítima, e incluirlas haría que la alerta se disparara ante regresiones esperadas.

Una alerta de tasa de aciertos de caché solo compara ventanas que puede comparar de forma justa. Ambas ventanas deben contener tantas ejecuciones como el tamaño de la ventana móvil, y una fuente de datos de caché que solo aparece en una de las dos ventanas se excluye de ambas. Por lo tanto, una rama que aún no ha acumulado el doble del tamaño de la ventana móvil en ejecuciones, o un nombre de rama que no coincide con nada, nunca activa la regla. Si limitas una regla a una rama con poco tráfico, mantén la ventana móvil lo suficientemente pequeña para que la rama la llene.

Cuando se activa una alerta, recibirás un mensaje como este en tu canal de Slack:

<img src="/images/guides/integrations/slack/alert.png" alt="An image that shows a Slack alert message" style="max-width: 500px;" />

> [!NOTE] PERIODO DE ESPERA
> <!-- -->
> Las nuevas automatizaciones de regresión se activan una vez y solo vuelven a activarse cuando la métrica se recupera. Activa **Recuperación** para enviar un mensaje independiente cuando eso ocurra. Las reglas de alerta existentes mantienen su periodo de enfriamiento de 24 horas al migrar a Automations. Todavía puedes editar las reglas en **Ajustes → Notificaciones** hasta que migren.
> <!-- -->

### Alertas de tests inestables {#flaky-test-alerts}

Las alertas de tests inestables se activan en el momento en que Tuist detecta un nuevo test inestable, ayudándote a detectar la inestabilidad en los tests antes de que afecte a tu equipo.

En **Automations**, haz clic en **Añadir automatización**. En **Cuando**, elige **Ejecuciones inestables** y establece un umbral y una ventana. Selecciona los proyectos en **Dónde**. En **Qué**, añade **Enviar notificación de Slack** y elige un canal. Añade **Marcar como inestable** si también quieres marcar el test.

Cuando un test se vuelve inestable y alcanza tu umbral, recibirás una notificación con un enlace directo para investigar el caso de test:

<img src="/images/guides/integrations/slack/flaky-test-alert.png" alt="An image that shows a Slack flaky test alert message" style="max-width: 500px;" />

### Alertas de tests lentos {#slow-test-alerts}

Las alertas de tests lentos te notifican cuando un caso de test individual se vuelve más lento que la duración que establezcas, para que no tengas que revisar la tabla de casos de test en busca de tests lentos.

Para crear una, ve a **Automations**, haz clic en **Añadir automatización**, y en **Cuando** selecciona **Duración del test**. Puedes configurar:

- **Estadística**: Media, p50, p90 o p99 de las duraciones de ejecución del caso de test.
- **Comparación** y **Segundos**: Por ejemplo, mayor o igual a 10 segundos.
- **Ventana**: La ventana de calendario sobre la que se calcula la estadística, como `30d`.
- **Acciones**: Una **Enviar notificación de Slack** se añade de forma predeterminada. También puedes silenciar u omitir el test.

Las duraciones se calculan de la misma manera que en la tabla de casos de test, considerando las ejecuciones de CI y locales en todas las ramas. Un caso de test necesita al menos cinco ejecuciones en la ventana antes de ser medido. Cada caso de test se activa una vez cuando cruza el umbral; con **Recuperación** habilitada, la automatización se rearma (y ejecuta sus acciones de recuperación) una vez que el test vuelve a estar por debajo del umbral durante la ventana de recuperación.

### Mensajes agrupados {#grouped-messages}

Para casos de test individuales, **Enviar notificación de Slack** publica un mensaje por test en cuanto coincide de forma predeterminada. Cuando coinciden muchos tests a la vez, por ejemplo varios tests inestables de la misma ejecución de tests, configura el **Entrega** a **Agrupada** en su lugar. Los eventos de proyecto y las regresiones siempre envían notificaciones inmediatas.

Tuist espera entonces 5 minutos después de la primera coincidencia de la automatización y envía un único mensaje al canal con todos los casos de test que la automatización haya detectado en ese tiempo. El mensaje indica el nombre de la automatización y del proyecto, y luego lista los casos de test por módulo, cada uno con un enlace y lo que le ocurrió, como por ejemplo detectado como inestable, silenciado o más lento que el umbral. Los casos de test que se recuperaron se listan en su módulo junto con los demás. Para recibir en su lugar un único mensaje al día, configura **Entrega** a **Diario**. Tuist envía entonces el mismo mensaje a las 09:00 en la zona horaria del [informe de Slack](#project-reports) , o en UTC si el proyecto no tiene ninguna, con todos los casos de test que la automatización haya detectado desde el anterior. Las acciones agrupadas y diarias mantienen su propia temporización: una automatización que agrupa sus disparadores y envía las recuperaciones a diario al mismo canal publica los tests disparados en un plazo de 5 minutos y los recuperados a las 09:00. Cuando cambias la entrega de una acción, los casos de test que aún reten se envían con la nueva entrega en lugar de descartarse. En lugar de la plantilla del mensaje, una acción agrupada o diaria tiene un **Plantilla de línea de test** para cada línea de test. Recibe las mismas variables más `{{event}}`, lo que ocurrió con el test, y por defecto es `*<{{test_case.url}}|{{test_case.name}}>*  has been {{event}}`, el nombre del caso de test como un enlace en negrita seguido de lo que ocurrió.

## Desconectar la integración {#disconnect}

Para detener una notificación, elimina el canal de Slack configurado del informe, la regla de alerta o la acción de automatización en tu panel de Tuist. Para revocar el acceso de Tuist por completo, elimina la integración del webhook desde Slack a través de **Configuración y administración → Administrar aplicaciones**.
