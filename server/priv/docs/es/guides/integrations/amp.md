---
{
  "title": "Amp",
  "titleTemplate": ":title | Integraciones | Guías | Tuist",
  "description": "Envía eventos de automatización de Tuist, como un test que se vuelve inestable, a un thread de Amp de larga duración que los investiga y actúa sobre ellos."
}
---
# Amp {#amp}

[Amp](https://ampcode.com) los threads pueden recibir webhooks. Apunta una automatización de Tuist a uno y un thread de larga duración se activa cada vez que se ejecuta la automatización, por ejemplo, cuando un test se vuelve inestable, con el test, el proyecto y el enlace al dashboard a mano. Le indicas al thread qué hacer con cada evento: investigar el historial del test, abrir un fix en un nuevo thread, publicar en el [Space](https://ampcode.com/docs/spaces) o Slack, o simplemente mantener un registro actualizado.

Utiliza los mismos <.localized_link href="/guides/integrations/webhooks">webhooks</.localized_link> firmados que cualquier otro receptor, más un pequeño plugin de Amp que verifica la firma y convierte cada evento en un mensaje en el thread.

## Configuración {#setup}

Necesitas un workspace de Amp con [orbs](https://ampcode.com/docs/orbs) y permiso para gestionar webhooks y <.localized_link href="/guides/features/automations">Automatizaciones</.localized_link> en tu cuenta de Tuist.

1. **Instala el plugin** Es un solo archivo, [`tuist-webhooks.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-webhooks.ts). Pídele a Amp en un thread:

   > Añade <https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-webhooks.ts> a los plugins de nuestro workspace.

   Pide "my personal plugins" en su lugar para instalarlo solo para ti, o guarda el archivo como `.amp/plugins/tuist-webhooks.ts` en un repositorio para usarlo solo allí. El plugin no hace nada hasta que un thread le pide que escuche.

2. **Conecta el servidor MCP de Tuist al hilo.** Añade el [servidor MCP de Tuist](/guides/features/agentic-coding/mcp) a Amp e inicia sesión como alguien que administre tu cuenta de Tuist y el proyecto. El hilo lo usa para configurar Tuist por ti y, más tarde, para investigar cada test.

3. **Pídele al hilo que escuche.** Inicia un hilo de orb, en tu Space si usas uno, y dile qué cuenta y proyecto debe observar y qué hacer con cada evento, por ejemplo:

   > Escucha los tests inestables en acme/app. Por cada test que se vuelva inestable, revisa sus ejecuciones recientes con el servidor MCP de Tuist y, si la causa está en nuestro código, inicia un hilo para solucionarlo. Publica un resumen de una línea en el Space en cualquier caso.

   El hilo llama a la herramienta `tuist_webhooks_listen` del plugin con tu cuenta. El plugin registra una URL de webhook para ese hilo, genera un secreto de firma y crea un endpoint de webhook de Tuist con ambos a través del servidor MCP de Tuist, suscrito a **automation.triggered** y **automation.recovered**. Ni la URL ni el secreto aparecen en el hilo. El hilo crea entonces una automatización con una **Enviar webhook** acción para ese endpoint (`create_automation_alert`), o añade la acción a una existente, después de confirmarlo contigo. Pregunta antes de añadir acciones que silencien u omitan tests.

Para configurar Tuist manualmente, pídele al hilo que escuche sin nombrar una cuenta. Muestra un **Copiar URL del webhook de Tuist** botón encima del cuadro de mensaje; trata la URL como una contraseña. En tu cuenta, abre **Webhooks**, haz clic en **Añadir endpoint**, , pega la URL y suscríbete a **automation.triggered** y **automation.recovered**. Guarda el secreto de firma que Tuist muestra una sola vez como un secreto de Amp llamado `TUIST_WEBHOOK_SECRET`, en el del proyecto o en tu personal [configuración personal](https://ampcode.com/docs/orbs/handling-secrets) nunca en el hilo. Luego, en la cuenta de Tuist, abre **Automatizaciones**, revisa los proyectos en **Dónde**, haz clic en **Añadir acción → Enviar webhook** en una automatización y elige el endpoint; añádelo bajo **Recuperación** también para saber cuándo un test se recupera. El plugin descarta todas las peticiones cuya firma no se verifique.

A partir de entonces, cada vez que la automatización se active o se recupere para un test, el thread recibirá un mensaje como este:

```text
Tuist automation "Flaky test detection" triggered for AppTests/LoginTests/testRetry in acme/app.
```

seguido de los detalles del evento en formato JSON: su tipo e `id`, la automatización, el ID del caso de test y la `url` del dashboard del caso de test.

Para reaccionar a cualquier test marcado como inestable en la cuenta, independientemente de qué lo haya marcado, suscribe el endpoint a **test_case.updated**. El plugin solo reenvía las actualizaciones que marcan un test como inestable. Suscríbete a una o a la otra: con ambas, un test marcado por una automatización con una acción Send webhook llegará dos veces.

## Información útil {#good-to-know}

- **Mantén el thread** Archivar el thread que escucha pausa la entrega y hace que su URL deje de aceptar eventos hasta que lo restaures. Los threads en un Space no se pueden posponer, por lo que el thread sigue visible allí.
- **Cada thread tiene su propia URL** Pedirle a otro thread que escuche le asigna una nueva URL; actualiza el endpoint de Tuist para mover los eventos allí. Elimina el webhook de un thread antiguo desde su configuración de triggers en Amp.
- **Volumen** Un webhook de Amp acepta una ráfaga de 10 eventos y luego 10 por minuto. Cuando está ocupado, responde con `429` y `Retry-After`, y Tuist espera ese tiempo antes de reintentar, sin consumir los reintentos de la entrega. Al habilitar **Aplicar a coincidencias existentes** en un proyecto con mucha actividad se pueden encolar muchos eventos a la vez; llegarán en los minutos siguientes.
- **Entrega de al menos una vez** Tuist reutiliza el `id` del evento al reintentar, y el plugin omite los IDs que ya ha procesado.
- **Detalles del evento** El thread recibe identificadores y un enlace, no logs de tests. Conecta el <.localized_link href="/guides/features/agentic-coding/mcp">servidor MCP de Tuist</.localized_link> al thread para que pueda leer las ejecuciones, los fallos y el historial.
