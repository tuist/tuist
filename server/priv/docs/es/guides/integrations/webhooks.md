---
{
  "title": "Webhooks",
  "titleTemplate": ":title | Integraciones | Guías | Tuist",
  "description": "Suscribe endpoints HTTPS a eventos de Tuist, verifica las entregas con un payload firmado e inspecciona cada intento desde el dashboard."
}
---
# Webhooks {#webhooks}

Los webhooks permiten que tus sistemas reaccionen a los cambios dentro de Tuist en el momento en que ocurren. Cada vez que sucede un evento relevante (se detecta un nuevo caso de test, termina de subirse una preview o se remedia un test inestable), Tuist realiza un HTTP POST a cada endpoint que hayas suscrito a ese tipo de evento. El cuerpo de la petición es un envelope JSON, y cada entrega incluye un encabezado de firma que puedes verificar con el secreto de firma del endpoint.

Registras una URL de destino, eliges los eventos que quieres y Tuist se encarga de la firma, los reintentos y el registro de auditoría de entregas.

## Pasos para recibir webhooks {#steps}

Puedes empezar a recibir notificaciones de eventos en tu app con estos pasos:

1. [Identifica los eventos](#event-types) que tu aplicación quiere recibir.
2. [Crea un endpoint de webhook](#create-an-endpoint) como un endpoint HTTP (URL) en tu servidor local.
3. Gestiona las peticiones de Tuist [analizando el payload](#payload) y devolviendo [un estado 2xx](#responding) para que Tuist marque la entrega como exitosa.
4. [Verifica la firma](#verify-signature) en cada petición para demostrar que proviene de Tuist.
5. Usa el [registro de eventos](#inspect-deliveries) en el dashboard de Tuist para depurar mientras compilas.

## Tipos de eventos {#event-types}

Tuist agrupa los eventos por el recurso que describen. El campo `type` en el envelope usa notación con puntos (`{resource}.{action}`), igual que el valor al que te suscribirías en el dashboard.

{{webhook_events_table}}

Seguiremos añadiendo más tipos de eventos. Si necesitas uno que aún no emitimos, avísanos y lo añadiremos al catálogo.

## Crea un endpoint {#create-an-endpoint}

Los endpoints se configuran por cuenta. Abre **Webhooks** en la configuración de tu cuenta, haz clic en **Añadir endpoint**, y proporciona:

- **Nombre** - cómo aparece el endpoint en el listado.
- **URL del endpoint** - debe usar `https://`.
- **Eventos a escuchar** - elige los eventos específicos o usa **Seleccionar todo** a nivel de grupo. Tuist solo hace POST al endpoint cuando se dispara uno de los eventos suscritos.

![El listado de Endpoints con dos endpoints de webhook suscritos a dos eventos cada uno](/images/guides/integrations/webhooks/endpoints.png)

Cuando guardas, Tuist genera un nuevo secreto de firma y lo muestra una sola vez. Cópialo en la configuración de tu aplicación de inmediato, ya que no podrás recuperarlo desde el dashboard. Si lo pierdes, usa **Rotar secreto** en el menú de acciones del endpoint para generar uno nuevo.

<img src="/images/guides/integrations/webhooks/create-endpoint.png" alt="The Webhook endpoint creation modal with name, URL, and grouped event-type checkboxes" style="max-width: 500px;" />

## El payload {#payload}

Cada entrega es un único objeto JSON. El envoltorio incluye una instantánea del recurso específica del evento en metadatos que puedes usar para deduplicar, enrutar y auditar las entregas:

| Campo     | Descripción                                                              |
| --------- | ------------------------------------------------------------------------ |
| `id`      | Un UUID único para esta entrega. Úsalo para deduplicar cuando se ejecuten los reintentos. |
| `type`    | El tipo de evento con puntos, p. ej., `test_case.updated`.                         |
| `created` | Marca de tiempo Unix (segundos) en la que Tuist puso en cola la entrega.           |
| `object`  | La instantánea del recurso. La estructura depende del tipo de evento.              |

El esquema exacto del payload para cada tipo de evento está documentado en la [referencia de la API de Tuist](https://tuist.dev/api/docs#section/Webhook-events) en **Eventos de webhook** , cada evento tiene un esquema `WebhookXxxEvent` correspondiente en `components.schemas` que puedes usar con `$ref` desde un generador de código.

Un payload de `test_case.updated` también incluye un array `events` que lista las transiciones que provocaron la escritura (`marked_flaky`, `muted`, `unskipped`, …). `actor_user_id` identifica a la persona que realizó una edición manual, incluso cuando su ID de cuenta heredado (`actor_id`) es null. Los servidores más antiguos pueden omitir `actor_user_id`. `alert_id` identifica la alerta de automatización que desencadenó un cambio.

Las instantáneas de casos de test incluyen `account_handle`, `project_handle` y una `url` al caso de test en el panel de control.

### Eventos del proyecto {#project-events}

Suscríbete directamente a estos eventos para recibir notificaciones de todos los proyectos de la cuenta, sin necesidad de crear una automatización. Cada `object` incluye `project_id`.

- `build.failed` incluye `build_system`, `build_id` (el ID de invocación para Bazel), `is_ci` y `git_branch`.
- `test_run.failed` incluye `test_run_id`, `is_ci` y `git_branch`.
- `preview.published` incluye `preview_id`. A diferencia de `preview.created`, que se dispara cuando Tuist crea el registro de la vista previa, este evento espera a que finalice la carga. Las cargas privadas desde compilaciones remotas no lo envían.

Los fallos de compilación y de tests reportados sin credenciales a través de la confianza de red no envían webhooks. Una rama desconocida es una cadena vacía.

### Eventos de automatización {#automation-events}

Para recibir eventos de una regla específica, suscríbete a `automation.triggered` o `automation.recovered`. En <.localized_link href="/guides/features/automations">Automatizaciones</.localized_link>, marca los proyectos en **Dónde** y añade **Enviar webhook** en **Qué** o **Recuperación**, respectivamente. Solo aparecen los endpoints de la cuenta suscritos al evento correspondiente. Los eventos únicos como **Vista previa publicada** no tienen acción de recuperación.

El campo `automation` contiene el `id` de la automatización, `name` y `monitor_type`. El `object` contiene la instantánea del caso de test, los campos del evento del proyecto listados arriba o el `project_id` de la métrica monitoreada, `category`, `current`, `previous`, `deviation` y la configuración de las condiciones. <.localized_link href="/guides/integrations/amp">Amp</.localized_link> usa estos eventos para despertar un hilo cuando un test se vuelve inestable.

Para **Gasto**, selecciona `automation.triggered`. La regla cubre la organización y no tiene ningún proyecto ni acción de recuperación. Su `object` incluye `account_name`, `product`, `measure` (`actual` o `projected`), `amount_cents`, `threshold_cents`, `currency` (USD), `period_start` y `period_end`.

### Eventos de snapshots {#snapshot-events}

Se envía `snapshot.changed` cuando un commit en la rama por defecto de un proyecto cambia o elimina <.localized_link href="/guides/features/snapshots">snapshots</.localized_link> en comparación con el commit anterior de la rama por defecto que los incluía, independientemente de si una pull request lo revisó. La creación de nuevos snapshots por sí sola no lo envía, y nunca hace fallar el CI. Un único evento cubre todos los conjuntos, shards y reejecuciones del commit: Tuist lo envía cuando tu CI ejecuta `tuist coverage complete`, o cinco minutos después de los últimos resultados si no se ejecuta. Reejecutar el CI horas más tarde puede enviarlo de nuevo, así que usa `git_commit_sha` para identificar un commit que ya hayas procesado.

El `object` contiene el `account_handle` y el `project_handle`, el `git_commit_sha` y el `previous_commit_sha` con el que se comparó, una `url` al commit en el dashboard y las primeras 100 `images` modificadas. Si el mensaje del commit incluye un trailer `Amp-Thread-ID` y el proyecto está conectado a su repositorio de GitHub, `amp_thread_id` y `amp_thread_url` identifican el hilo de Amp que realizó el cambio, de modo que tu receptor pueda reenviarle el evento.

### Encabezados de la solicitud {#request-headers}

Cada solicitud también incluye estos encabezados HTTP:

| Encabezado              | Descripción                                                                                   |
| ------------------- | --------------------------------------------------------------------------------------------- |
| `Content-Type`      | Siempre `application/json`.                                                                    |
| `User-Agent`        | `Tuist-Webhooks/1.0`.                                                                         |
| `Tuist-Event-Id`    | Mismo UUID que `id` en el cuerpo; útil si registras los encabezados antes de analizar el payload.     |
| `Tuist-Event-Type`  | Misma cadena que `type` en el cuerpo.                                                            |
| `Tuist-Signature`   | La firma HMAC-SHA256, formateada como `t={timestamp},v1={hex_digest}`; consulta más abajo.          |
| `Idempotency-Key`   | Mismo UUID que `id`. Los receptores que ponen en cola las solicitudes pueden usarlo para reconocer un reintento.             |

## Responder a un webhook {#responding}

Para confirmar una entrega, tu endpoint debe devolver cualquier código de estado `2xx`. Cualquier cosa fuera del rango `2xx`, junto con fallos de conexión y tiempos de espera agotados, se trata como un fallo de entrega y se reintenta. Tuist no sigue las respuestas `3xx`, así que responde en la URL canónica directamente en lugar de redirigir.

Mantén tu handler **rápido**: Tuist espera hasta **10 segundos** para la respuesta. Si tienes tareas pesadas que realizar (llamar a otra API, actualizar una base de datos, enviar notificaciones), acepta la petición y procésala de forma asíncrona. Responder de forma temprana también te protege de la lentitud transitoria en tus servicios dependientes.

## Verifica la firma {#verify-signature}

Cualquiera que conozca la URL de tu endpoint puede hacer un POST a ella. El secreto de firma permite que tu servidor rechace cualquier cosa que no provenga de Tuist.

Para cada petición, Tuist calcula:

```
signed_payload = "{timestamp}.{raw_request_body}"
signature      = HMAC-SHA256(signing_secret, signed_payload)
header         = "t={timestamp},v1={hex(signature)}"
```

Para verificar en tu lado:

1. Lee la cabecera `Tuist-Signature` y divídela en las partes `t=` (marca de tiempo) y `v1=` (resumen hexadecimal).
2. Rechaza la petición si la marca de tiempo es superior a **5 minutos** de diferencia con la hora actual de tu servidor. Esto *limita* la ventana de repetición, pero no la cierra - combínalo con la idempotencia más abajo.
3. Recalcula `HMAC-SHA256(signing_secret, "{timestamp}.{raw_body}")` y compáralo con el resumen en **tiempo constante**.
4. Deduplica las entregas usando el `id` de la carga útil (también disponible como la cabecera `Tuist-Event-Id`). Es estable entre reintentos, por lo que persistir los IDs que ya has procesado evita que una petición capturada se repita dentro de la ventana de tolerancia y te protege del doble procesamiento en un reintento.

> [!IMPORTANT] USA EL CUERPO SIN PROCESAR
> La firma se calcula sobre los bytes que envió Tuist. Si tu framework web vuelve a analizar y serializar el JSON antes de que verifiques, el resumen no coincidirá. Captura el cuerpo sin procesar (por ejemplo, `request.body.read` en Rack, el `Buffer` sin procesar en Express) y pásalo a tu verificador.

Un verificador de referencia en Node.js - traduce los mismos cuatro pasos (analizar la cabecera, comprobar la desviación de la marca de tiempo, recalcular el HMAC, comparar en tiempo constante) a cualquier lenguaje en el que esté escrito tu receptor:

```javascript
import crypto from "node:crypto";

function verifyTuistSignature(rawBody, header, secret, toleranceSeconds = 300) {
  const parts = Object.fromEntries(
    header.split(",").map((kv) => kv.split("=", 2))
  );
  const timestamp = Number(parts.t);
  const signature = parts.v1;
  if (!timestamp || !signature) return false;

  const drift = Math.abs(Math.floor(Date.now() / 1000) - timestamp);
  if (drift > toleranceSeconds) return false;

  const expected = crypto
    .createHmac("sha256", secret)
    .update(`${timestamp}.${rawBody}`)
    .digest("hex");

  const a = Buffer.from(expected, "hex");
  const b = Buffer.from(signature, "hex");
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}
```

## Reintentos {#retries}

Tuist reintenta cualquier entrega que devuelva un estado que no sea `2xx`, agote el tiempo de espera o falle al conectarse. El esquema es fijo:

| Intento | Espera antes de enviar |
| ------- | ------------------- |
| 1       | (inmediato)         |
| 2       | 1 minuto            |
| 3       | 5 minutos           |
| 4       | 30 minutos          |
| 5       | 2 horas             |
| 6       | 8 horas             |
| 7       | 24 horas            |

Cuando tu endpoint responde `429 Too Many Requests` con una cabecera `Retry-After` en segundos, Tuist espera ese tiempo (hasta 10 minutos, o 1 minuto sin la cabecera) antes de intentarlo de nuevo, y la espera no cuenta como uno de los siete intentos. Después de 30 esperas de este tipo, las respuestas `429` siguen el esquema anterior.

Después de que falla el séptimo intento, la entrega se marca permanentemente como fallida. Como cada intento se firma con la marca de tiempo en la que se envió, tu ventana de protección contra repeticiones sigue aplicándose en los reintentos - no tienes que ampliarla.

## Inspeccionar entregas {#inspect-deliveries}

Abre un endpoint desde el **Webhooks** página para ver su historial de entregas. La página de detalle muestra:

- Un **tarjeta de resumen** con la URL de destino, el secreto de firma enmascarado, los eventos suscritos y la fecha de creación.
- Un **gráfico de entregas** con totales acumulados y el recuento de fallos, acotado a la ventana de tiempo seleccionada.
- Una **tabla de eventos** que puedes filtrar por estado, tipo de evento o ID de evento.

![Una página de detalle de un endpoint de webhook que muestra la tarjeta de resumen y el gráfico de entregas de eventos](/images/guides/integrations/webhooks/endpoint-detail.png)

Haz clic en un evento para ver la solicitud y respuesta completas de ese intento - la carga útil exacta que envió Tuist, las cabeceras, el código de estado upstream y el cuerpo de la respuesta. Estos son los mismos datos que vio tu servidor, lo que lo convierte en la forma más rápida de depurar un error de verificación de firma o un 5xx upstream.

![Una página de detalle de un evento de webhook que muestra el resumen, las cabeceras y el cuerpo de la solicitud, y la respuesta upstream](/images/guides/integrations/webhooks/event-detail.png)

Los registros de entregas se conservan de forma indefinida para que puedas consultarlos al depurar una integración. Si tu sistema downstream necesita copias duraderas (por ejemplo, para cumplimiento normativo), captura las entregas en tu propia infraestructura a medida que llegan.

## Rotar o eliminar un endpoint {#rotate-or-delete}

Ambas acciones se encuentran en el menú de tres puntos de la fila del endpoint y en la página de detalle del endpoint:

- **Rotar secreto** - genera un nuevo secreto de firma y lo muestra una sola vez. Los consumidores existentes fallarán la verificación hasta que los actualices, así que planifica la rotación junto con un deploy.
- **Eliminar endpoint** - elimina el endpoint y detiene las entregas. Los intentos de entrega ya registrados se conservan hasta que expire la ventana de retención estándar.

## Notas de seguridad {#security}

- Las URL de los endpoints deben ser HTTPS. Tuist se niega a entregar a destinos de texto plano.
- Tuist resuelve el nombre de host de destino antes de cada entrega y rechaza las direcciones loopback, RFC1918, link-local, ULA y de metadatos en la nube (`169.254.169.254`, `fd00::/8`, …). Esto evita que un webhook mal configurado se utilice para escanear o atacar el host que ejecuta tu servidor de Tuist.
- La URL del endpoint y el secreto de firma están cifrados en reposo. Se excluyen de las exportaciones de datos de GDPR/CCPA por ser credenciales de portador.
- El secreto de firma se muestra exactamente una vez. Trátalo como una contraseña: guárdalo en tu gestor de secretos, no en el repositorio.
