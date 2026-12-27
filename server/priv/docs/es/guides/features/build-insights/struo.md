---
{
  "title": "Análisis de compilaciones de Struo",
  "titleTemplate": ":title · Análisis de compilaciones · Funcionalidades · Guías · Tuist",
  "description": "Sigue las ejecuciones de Struo en vivo e inspecciona acciones, duraciones, fallos y decisiones de caché en el panel de Tuist."
}
---
# Análisis de compilaciones de Struo {#struo-build-insights}

<a id="once-build-insights"></a>

Struo transmite las ejecuciones a Tuist mientras se ejecutan, para que puedas seguir el progreso sin esperar al log final de CI. Abre el enlace del panel que se imprime al inicio de una ejecución para inspeccionar su grafo, el estado de las acciones y las decisiones de caché.

> [!IMPORTANTE]
> **Requisitos**
>
> - Completar <.localized_link href="/guides/get-started/struo-project">Comienza con Struo</.localized_link> y autentica la máquina que ejecuta Struo.

## Reporta tus compilaciones {#report-your-builds}

Sigue usando tus comandos de Struo:

```bash
struo build MyApplication
```

El reporte en vivo es de mejor esfuerzo. Un endpoint de reporte no disponible o una sesión caducada no fallan la compilación. Inicia sesión de nuevo con `struo auth login --provider tuist` si la sesión caduca.

## Lo que muestra el panel {#what-the-dashboard-shows}

Usa **Compilaciones** y **Ejecuciones de compilación** para comparar ejecuciones a lo largo del tiempo, entre ramas y en entornos locales o de CI. Cada ejecución puede incluir:

- El comando solicitado, estado, hora de inicio y duración.
- La versión de Struo y la información del host reportada.
- Acciones y sus dependencias, estado, duración y resultados de caché.
- Errores de acción reportados.
- Rama de Git, commit y contexto de CI cuando el cliente lo reporta.

Busca y filtra las acciones para encontrar tareas fallidas o lentas. Los nombres de las acciones reportadas y los archivos fuente ayudan a conectar las tareas con el código; los clientes más antiguos pueden proporcionar menos detalles. Las acciones en caché o omitidas no representan trabajo ejecutado, y la falta de tiempos no es una ejecución de duración cero.

Actualmente, Tuist no ingiere el flujo de logs de acciones en bruto de Struo. Conserva los logs de CI para obtener la salida completa del proceso; los resúmenes de ejecución y los errores estructurados no reemplazan esos logs.

Las **Caché** vista separa las decisiones de acción de las transferencias de objetos de contenido. Consulta <.localized_link href="/guides/features/cache/struo">Caché de Struo</.localized_link> para interpretar la actividad de la caché.

## Tests {#tests}

Los comandos de test también producen ejecuciones de Struo. Los suites y casos reportados aparecen en **Tests**; Los shards alojados también publican una ejecución de tests combinada. Consulta <.localized_link href="/guides/features/test-insights/struo">Análisis de tests de Struo</.localized_link>.

## Agentes de programación y Grafana {#coding-agents-and-grafana}

Las <.localized_link href="/guides/features/agentic-coding/mcp#struo-runs">herramientas de Model Context Protocol</.localized_link> permiten que un agente liste las ejecuciones de Struo y lea los totales de acciones y caché de una ejecución. Las mismas lecturas están disponibles a través de la API HTTP.

Usa la <.localized_link href="/guides/integrations/grafana">Integración con Grafana</.localized_link> para las métricas definitivas de estado de compilación de Struo. Struo no informa actualmente del tiempo ahorrado en caché, por lo que esta medición sigue sin estar disponible en lugar de mostrarse como cero.
