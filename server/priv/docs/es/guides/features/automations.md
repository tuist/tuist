---
{
  "title": "Automatizaciones",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Crea reglas en los proyectos de tu organización para notificar a tu equipo sobre fallos, previsualizaciones y regresiones, o pon en cuarentena tests inestables hasta que se recuperen."
}
---
# Automatizaciones {#automations}

Abre **Automatizaciones** en la barra lateral de tu organización para gestionar reglas en todos los proyectos. Una sola regla puede notificar a tu equipo cuando una de las dos apps se vuelve más lenta, sin comparar las compilaciones de una app con las de la otra. Tuist evalúa cada proyecto por separado, con su propia línea base, estado de recuperación e historial.

## Crear una regla {#create-a-rule}

Por ejemplo, para notificar a tu equipo cuando las compilaciones de CI se ralentizan:

1. Selecciona **Añadir automatización** e introduce un nombre como `Slow CI builds`.
2. En **Cuando**, elige **Duración de la compilación**. Configura la métrica en p90, la desviación en un 20%, la ventana móvil en 100 compilaciones y el entorno en **CI**. Tuist compara las últimas 100 compilaciones elegibles con las 100 anteriores.
3. En **Dónde**, elige **Proyectos seleccionados** y selecciona uno o más proyectos. Elige **Todos los proyectos** en su lugar si la regla también debe cubrir todos los proyectos que crees más adelante.
4. En **Qué**, elige **Añadir acción → Enviar notificación de Slack**, luego **Seleccionar canal** y autoriza el canal de <.localized_link href="/guides/integrations/slack">Slack</.localized_link>. También puedes elegir **Enviar webhook** y selecciona un <.localized_link href="/guides/integrations/webhooks#automation-events">endpoint de webhook</.localized_link> de la cuenta suscrito a `automation.triggered`.
5. Para avisar al equipo cuando las compilaciones vuelvan a la normalidad, expande **Recuperación**, actívala y añade una acción de recuperación. Para un webhook, elige un endpoint suscrito a `automation.recovered`.
6. Selecciona **Crear**. Usa **Filtro → Proyecto** para comprobar qué reglas se aplican a cada app.

Para notificar a alguien por correo electrónico, elige **Añadir acción → Enviar correo** y selecciona un miembro por su identificador de Tuist. Añade otra acción por cada destinatario adicional. Tuist envía un correo electrónico separado por cada coincidencia y vuelve a comprobar la membresía antes del envío. También puedes elegir correo electrónico en **Recuperación** cuando la señal lo admite.

## Elige una señal {#choose-a-signal}

La señal que elijas en **Cuando** determina qué condiciones, acciones y opciones de recuperación aparecen.

### Gasto de la organización {#organization-spend}

Elige **Gasto** para hacer un seguimiento de todos los productos o de un único producto en la organización. Selecciona **Gasto real** para el consumo hasta ahora o **Gasto proyectado** para obtener una estimación al final del ciclo de facturación actual. Introduce un umbral en USD y elige correo electrónico, Slack o un webhook en **Qué**. Para contactar con finanzas, elige **Enviar correo → Contacto de facturación**. Tuist utiliza la dirección de facturación actual de la cuenta. Puedes omitir la selección del proyecto porque la organización comparte sus asignaciones de uso.

Tuist comprueba cada hora y envía una notificación por regla y ciclo de facturación. Modificar el umbral después de una notificación no activará otra en ese ciclo. Durante las primeras 24 horas tras la renovación, Tuist también revisa el gasto real del ciclo anterior para los informes de uso tardíos.

Por ejemplo, establece el gasto proyectado del runner en $500 para una alerta temprana. Tuist espera a tener suficientes datos para hacer una proyección. La alerta no detiene el uso. Las estimaciones usan las tarifas publicadas después de las asignaciones incluidas y antes de los créditos prepago, por lo que tu factura puede variar.

### Eventos del proyecto {#project-events}

Elige **Compilación fallida** o **Ejecución de tests fallida** para notificar al equipo sobre cada fallo, o **Preview publicado** para avisar a los testers que un nuevo build está listo. Estos eventos envían correos electrónicos, notificaciones de Slack o webhooks inmediatamente. No tienen umbral ni acción de recuperación: un build exitoso no es una notificación de recuperación para un build fallido.

### Regresiones del proyecto {#project-regressions}

Usa una desviación porcentual para enviar un correo electrónico, una notificación de Slack o un webhook cuando una métrica empeora. Por ejemplo:

- **Duración de la compilación** o **Duración de la ejecución de tests**: observa si aumenta la duración media, p50, p90 o p99. Filtra por scheme o entorno para comparar ejecuciones similares. **Duración de la ejecución de tests** mide la ejecución completa, no un solo test.
- **Tasa de aciertos de caché**: observa si cae en `main` para excluir los fallos de caché esperados en las ramas de funcionalidad. Elige una ventana lo suficientemente pequeña para que la rama tenga dos ventanas completas de compilaciones con las que comparar.
- **Tamaño del paquete**: elige una rama y compara el tamaño de instalación o descarga con el paquete anterior. Especifica un nombre de paquete para rastrear una sola app.

Una nueva regla se activa una vez por regresión. Solo puede volver a activarse después de que Tuist mida una desviación por debajo del umbral. La falta de datos no cuenta como recuperación. Activar **Recuperación** añade una notificación en ese punto; no es obligatorio para detectar la siguiente regresión.

### Tests individuales {#individual-tests}

Elige una comparación, un umbral y una ventana para una métrica de tests. Puedes enviar un correo electrónico, una notificación de Slack o un webhook, o cambiar el estado del test a **Silenciado**, **Omitido** o **Habilitado**. Comprueba la compatibilidad de cuarentena de tu runner antes de confiar en un cambio de estado para desbloquear el CI.

- **Ejecuciones inestables** cuenta las ejecuciones inestables; **Tasa de inestabilidad** mide su porcentaje. Por ejemplo, marca un test como inestable y siléncialo después de dos ejecuciones inestables en siete días. En **Recuperación**, elige **Sin nuevas ejecuciones inestables** durante 14 días, luego desmarca el test y vuelve a habilitarlo. Solo borrar la marca de inestable no reactiva un test silenciado.
- **Fiabilidad de los tests** mide la fiabilidad en la rama principal. Notifica al equipo si cae por debajo del 90 % y luego envía un mensaje de recuperación tras una ventana con **Sin nuevas ejecuciones fallidas**.
- **Duración del test** mide la duración media, p50, p90 o p99 de un test. Notifica al propietario cuando p90 supere los 10 segundos y usa **Condición despejada** para esperar hasta que se mantenga por debajo del límite durante la ventana de recuperación. Esta señal no ofrece etiquetas de inestabilidad.

Por defecto, los tests que ya cumplen la condición no reciben acciones a menos que se recuperen y vuelvan a cumplirla. Para un **proyecto individual**, revisa el contador de coincidencias y selecciona **Aplicar a coincidencias existentes** para ejecutar las acciones una vez también para esos tests, incluidas las notificaciones. La elección se registra en el historial de edición y se restablece la próxima vez que abras el formulario.

Para responder a un cambio en lugar de a una métrica, elige **Test actualizado** y selecciona los eventos a observar. Por ejemplo, envía un webhook cuando alguien marque un test como inestable. Al igual que los eventos de proyecto, estos cambios no tienen ventana de recuperación. Para saber cuándo se elimina la marca, selecciona **Desmarcado como inestable** como evento.

## Buscar y editar reglas existentes {#existing-rules}

Las automatizaciones de proyecto existentes permanecen en su proyecto original hasta que expandas **Dónde**. Los enlaces antiguos a la configuración del proyecto abren la lista filtrada, y los enlaces antiguos de detalles siguen abriendo el historial de ese proyecto. Busca por nombre o filtra por proyecto, señal o acción antes de crear un duplicado.

En la **Proyectos** columna, selecciona el nombre de un proyecto o abre **Todos los proyectos** y elige un proyecto. Revisa su configuración actual y **Historial de edición** para ver quién cambió la regla. Al editar, expande la sección que quieras cambiar y selecciona **Guardar**. Filtrar la lista no limita una edición: cambiar, desactivar o eliminar una regla compartida afecta a todos sus proyectos.

Las alertas de regresión existentes mantienen su período de espera de 24 horas al moverse a **Automatizaciones**. Hasta que una regla se mueva, edítala en **Configuración → Notificaciones**. Los <.localized_link href="/guides/integrations/slack#project-reports">informes de Slack</.localized_link> programados permanecen en la configuración de notificaciones del proyecto.
