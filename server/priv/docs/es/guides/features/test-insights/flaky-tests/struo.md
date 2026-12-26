---
{
  "title": "Tests inestables de Struo",
  "titleTemplate": ":title · Tests inestables · Análisis de tests · Funcionalidades · Guías · Tuist",
  "description": "Detecta e investiga tests inestables de Struo usando los intentos de reintento reportados y el historial de CI."
}
---
# Tests inestables de Struo {#struo-flaky-tests}

<a id="once-flaky-tests"></a>

> [!IMPORTANT]
> **Requisitos**
>
> - Configura el <.localized_link href="/guides/features/test-insights/struo">análisis de tests de Struo</.localized_link> con resultados de tests individuales estructurados.

<!-- @snippet: ./_intro -->

## Cómo funciona la detección de tests inestables {#how-it-works}

### Reintentos de tests {#test-retries}

Cuando un runner reporta múltiples intentos para el mismo test, Tuist los conserva. Un test que falla y luego pasa se reporta como inestable; uno que sigue fallando se mantiene como fallo. Habilita los reintentos en el runner subyacente donde sea compatible. Conectar Struo a Tuist no añade reintentos automáticamente a cada target de tests.

### Detección entre ejecuciones {#cross-run-detection}

El historial de tests compartido también permite a Tuist comparar resultados exitosos y fallidos para el mismo test y commit en CI. Struo debe reportar el commit y el contexto de CI para esta comparación; las ejecuciones locales siguen siendo visibles sin convertirse en evidencia automática de inestabilidad entre ejecuciones.

Los casos se identifican por el target nativo, la suite y el nombre del caso. Mantén esas identidades estables para conservar su historial y usa informes completos por caso en lugar de inferir la fiabilidad a partir del resultado general de un target.

## Investigar tests inestables {#investigate-flaky-tests}

Abre el historial del caso de test en Tuist para comparar sus intentos, fallos y commits de CI afectados. Las consultas de tests compartidas también están disponibles a través de las <.localized_link href="/guides/features/agentic-coding/mcp">herramientas del Model Context Protocol</.localized_link>, para que un agente de programación pueda investigar los mismos resultados reportados.

## Gestionar tests inestables {#managing-flaky-tests}

Puedes marcar o desmarcar un test como inestable desde su página de detalles mientras investigas un fallo. La automatización de detección de tests inestables por defecto también borra la marca después de su ventana de recuperación, normalmente 14 días sin otro desencadenante.

Abre <.localized_link href="/guides/features/automations#individual-tests">Automatizaciones</.localized_link> en la barra lateral de tu organización y filtra por tu proyecto Struo para editar la detección o enviar notificaciones.

## Cuarentena {#quarantining}

Tuist puede atribuir los casos reportados a su estado de cuarentena almacenado, pero el cliente nativo de Struo actualmente no obtiene ni aplica las políticas de **Silenciado** o **Omitido** . Cambiar ese estado en Tuist no evita que Struo ejecute el test ni hace que su fallo deje de bloquear la CI.

Usa el propio filtrado o política de fallos de tu runner cuando necesites cuarentena en tiempo de ejecución. No dependas solo del estado del panel para cambiar el código de salida del comando.

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
