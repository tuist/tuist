---
{
  "title": "Model Context Protocol (MCP)",
  "titleTemplate": ":title · Programación con agentes · Funcionalidades · Guías · Tuist",
  "description": "Permite a los agentes de IA acceder a los análisis de tests y más a través del endpoint MCP de Tuist."
}
---
# Model Context Protocol

[Model Context Protocol (MCP)](https://modelcontextprotocol.io/docs/getting-started/intro) es un estándar abierto que permite a los agentes de inteligencia artificial interactuar con servicios externos y fuentes de datos.
Permite que aplicaciones como [Claude](https://claude.ai/), [Claude Code](https://docs.anthropic.com/en/docs/claude-code), [Codex](https://developers.openai.com/codex/), y editores como [Zed](https://zed.dev), [Cursor](https://www.cursor.com), o [Visual Studio Code](https://code.visualstudio.com) sean interoperables con Tuist.

Tuist aloja un endpoint de Model Context Protocol en el servidor en `https://tuist.dev/mcp`. Al conectar tu cliente a este, los agentes pueden acceder a los datos de tu proyecto de Tuist, incluidos los análisis de tests, el análisis de tests inestables y más.
La mayoría de las herramientas leen datos de Tuist que el usuario autenticado ya puede ver en el panel. Cada herramienta muestra anotaciones que indican si es de solo lectura, si puede provocar un cambio difícil de revertir (`destructiveHint`), y si puede acceder fuera de Tuist (`openWorldHint`). Las herramientas que cambian el estado, cada una limitada por los permisos del usuario en la cuenta o el proyecto, son:

- **Organizaciones y miembros**: `create_organization`, `add_organization_member` (cambia el rol de un miembro o añade un usuario que ha iniciado sesión a través del inicio de sesión único de la organización), `invite_organization_member` (envía una invitación por correo a cualquier dirección) y `cancel_organization_invitation`.
- **Proyectos**: `create_project`, `start_project_logo_upload` y `complete_project_logo_upload` (reemplaza el logo), `connect_project_repository` y `disconnect_project_repository` (enlaces a repositorios de GitHub).
- **Tests**: `update_test_case` (silencia, omite, reactiva o marca un caso de test como inestable; el cambio puede llegar a los endpoints de webhook de la cuenta).
- **Reglas de notificación**: `create_notification_rule`, `update_notification_rule`, y `delete_notification_rule`.
- **Lanzamientos de builds**: `record_build_release` (registra qué build se entregó sin publicarla).
- **Compilaciones remotas**: `start_remote_build` (compila o ejecuta tests de un commit subido en los runners de la cuenta, consumiendo sus minutos de runner).
- **Runners de integración continua**: `create_runner_profile`, `update_runner_profile` (restringir qué trabajos guardan volúmenes de caché descarta los guardados pendientes), `delete_runner_profile`, `register_account_image`, `build_account_image`, `update_account_image`, `delete_account_image`, `delete_runner_volume` (elimina el contenido guardado del volumen) y `run_runner_job_command` (ejecuta un comando en la VM de un trabajo reclamado o en ejecución, excepto en compilaciones remotas que reciben los secretos de la cuenta).
- **Bóvedas y secretos**: `create_vault`, `delete_vault`, `disconnect_vault`, `set_secret` (cambia el valor de un secreto existente) y `delete_secret`.
- **Sandboxes**: `update_sandbox_settings`, `create_sandbox`, `pause_sandbox`, `resume_sandbox`, `extend_sandbox`, `archive_sandbox`, `delete_sandbox` (elimina sus discos), `update_sandbox_egress` (a lo que puede acceder un sandbox de Linux), `create_sandbox_egress_policy`, `update_sandbox_egress_policy` y `delete_sandbox_egress_policy`, y, en los dispositivos de un sandbox (hoy en día, los simuladores de iOS de un sandbox de macOS), `create_sandbox_device`, `boot_sandbox_device`, `launch_sandbox_app`, `open_sandbox_url` y `delete_sandbox_device`; los simuladores en la nube, que se ejecutan en Macs que Tuist comparte entre los simuladores de una cuenta: `create_simulator`, `install_simulator_app`, `delete_simulator`, `start_simulator_recording`, `stop_simulator_recording`, `set_simulator_location`, `push_simulator_notification`, `update_simulator_settings`, `set_simulator_status_bar`, `set_simulator_clipboard` y `set_simulator_privacy`.
- **Feedback**: `report_feedback` (envía un informe de error o una solicitud de funcionalidad al equipo de Tuist en tuist.dev con tu aprobación).
- **IA de la organización**: `save_organization_ai_model`, `remove_organization_ai_model`, `set_organization_ai_default_model`, `save_organization_ai_task_route`, `remove_organization_ai_task_route`, y `remove_organization_ai_provider` (elimina la clave y los modelos del proveedor, y desvincula una organización de Claude vinculada en Anthropic).
- **Integraciones de agentes**: `connect_amp_workspace` (otorga a los orbs de CI del workspace acceso a la cuenta), `disconnect_amp_workspace`, `connect_claude_environment` (permite que un entorno de Claude Managed Agents ejecute sesiones en sandboxes de Tuist), `set_agent_environment_image` (cambia la imagen con la que arrancan las nuevas sesiones de un entorno Linux) y `connect_devin` (permite que una organización de Devin ejecute sesiones en sandboxes de Tuist).

`add_organization_member`, `invite_organization_member`, `cancel_organization_invitation`, `complete_project_logo_upload`, `disconnect_project_repository`, `update_test_case`, `update_notification_rule`, `delete_notification_rule`, `update_runner_profile`, `delete_runner_profile`, `update_account_image`, `delete_account_image`, `delete_runner_volume`, `run_runner_job_command`, `delete_vault`, `disconnect_vault`, `set_secret`, `delete_secret`, `delete_sandbox`, `delete_sandbox_device`, `delete_simulator`, `delete_webhook_endpoint`, `disconnect_amp_workspace`, `disconnect_devin`, `remove_organization_ai_provider`, `remove_organization_ai_model` y `remove_organization_ai_task_route` indican `destructiveHint: true` porque reemplazan o eliminan estado existente, `invite_organization_member` otorga acceso a la organización a una dirección externa, incluso como administrador, y `run_runner_job_command` puede modificar un trabajo en ejecución. `invite_organization_member`, `update_test_case`, `create_webhook_endpoint`, `update_webhook_endpoint`, `create_automation_alert`, `update_automation_alert`, `connect_claude_environment`, `connect_devin`, `remove_organization_ai_provider` y `report_feedback` anuncian `openWorldHint: true` porque envían correos, notifican endpoints de webhooks externos, envían eventos a una URL elegida por quien llama, contactan a Anthropic o Devin, o envían un informe al equipo de Tuist.

Los resultados contienen texto que Tuist no ha escrito: nombres de tests, mensajes de fallo, logs de compilaciones y trabajos, versiones reportadas y salida de comandos provienen del código que se ejecuta en el CI del proyecto. Cada herramienta de lectura, así como las que devuelven la salida de comandos o dispositivos, indica en su descripción que este texto se considera datos no confiables, y las instrucciones del servidor lo confirman una vez por sesión. Un cliente que confirma las llamadas destructivas solicita aprobación antes de ejecutar `invite_organization_member`, por lo que una instrucción insertada en un mensaje de fallo no puede añadir un administrador sin que se detecte.

Las suscripciones personales de Claude y ChatGPT se conectan solo en la configuración de IA del dashboard, por lo que los tokens de suscripción y los inicios de sesión nunca pasan por un cliente de Model Context Protocol.
Las herramientas de configuración de la cuenta requieren autenticación de usuario. No están disponibles para tokens de proyecto ni tokens de cuenta ordinarios. Cuando un usuario autoriza un cliente en el navegador o reclama un `auth.md` registro, Tuist asocia esa credencial con el usuario solo en el endpoint de Model Context Protocol, para que las herramientas de configuración puedan completar el flujo de trabajo solicitado. Como cualquiera puede registrar un cliente, autorizar uno en el navegador muestra una página de consentimiento que indica el nombre del cliente y el host al que se envía su acceso, y Tuist emite la credencial solo después de que la apruebes allí. Un cliente que no solicita ningún scope obtiene el `mcp` grupo de scope. Los clientes deben usar PKCE con `S256`, y sus URI de redirección deben usar HTTPS, HTTP en una dirección de loopback o el propio esquema de la aplicación.

Para el descubrimiento de cuentas, la creación de organizaciones y proyectos, y la autenticación de compilación nativa separada, sigue <.localized_link href="/guides/get-started#account-and-project">Configuración de cuenta y proyecto de MCP</.localized_link>. `create_project` acepta `xcode`, `gradle`, `bazel`, `mix`, `cargo`, y `once` (Struo); elige el sistema de compilación del repositorio explícitamente. La guía de integración de Gradle acepta un `TUIST_TOKEN` sin iniciar sesión en la CLI de Tuist. La guía de Bazel también admite credenciales proporcionadas, pero su configuración y el asistente de credenciales siguen requiriendo la CLI de Tuist. Ninguna de las guías trata una compilación nativa exitosa como prueba de informes aceptados o reutilización de caché remota.

Tuist implementa el [protocolo 2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http). Las solicitudes son sin estado: los clientes envían sus metadatos de protocolo con cada solicitud y pueden llamar a las herramientas directamente sin inicialización. `server/discover` devuelve la identidad, las capacidades, las versiones compatibles y las instrucciones del servidor. No hay identificadores de sesión ni flujos de eventos independientes. Los clientes que utilizan el flujo de inicialización del 2025-06-18 o del 2025-03-26 siguen siendo compatibles; también operan sin sesiones de servidor.

Cada solicitud moderna debe incluir su versión de protocolo y capacidades de cliente en `params._meta`, además de los `MCP-Protocol-Version`, `Mcp-Method`, y, para operaciones con nombre, `Mcp-Name` headers. Tuist decodifica el centinela base64 estándar antes de comparar los nombres. Los resultados modernos incluyen `resultType: "complete"`; el descubrimiento y los catálogos usan pistas de caché privadas con `ttlMs: 0`. La validación de herramientas usa por defecto JSON Schema 2020-12 y no obtiene referencias de esquemas remotos. Tuist mantiene sus salidas de herramientas en forma de objeto para compatibilidad con los clientes existentes.

Tuist no solicita sampling, roots ni elicitation, ni emite continuaciones de múltiples idas y vueltas. No se anuncian suscripciones a cambios de catálogo. Tasks, Skills over MCP y Events son extensiones Beta opcionales; su etapa es independiente del estado de su propuesta. Tuist ofrece Events de webhook para flujos de trabajo de compilación y tests existentes, pero no implementa Tasks ni Skills over MCP. Las skills existentes siguen disponibles a través de los plugins y la distribución de skills de Tuist. Tuist no anuncia las extensiones de Stable Apps ni las de autorización gestionada por la empresa. Mantiene el registro dinámico de clientes para los clientes de navegador existentes; no se anuncian los Client ID Metadata Documents. No se admiten las transferencias de archivos experimentales; las herramientas de carga y descarga existentes mantienen sus contratos explícitos.

## Model Context Protocol frente a skills

Las herramientas de Model Context Protocol y <.localized_link href="/guides/features/agentic-coding/skills">habilidades</.localized_link> pueden superponerse en lo que hacen. Dada la superposición actual entre ambas, elige un enfoque por flujo de trabajo y úsalo de forma consistente en lugar de mezclar los dos en el mismo flujo.

Para los clientes que admiten la instalación de plugins, usa los <.localized_link href="/guides/features/agentic-coding/plugins">plugins de Tuist</.localized_link> para instalar ambos juntos.

## Configuración

Añade `https://tuist.dev/mcp` como un servidor remoto de Model Context Protocol en tu cliente. Las instrucciones de inicialización del servidor y la tarjeta pública del servidor describen OAuth 2.0 con registro dinámico de clientes y el flujo de autorización estándar del navegador en línea, sin pedir a los agentes que obtengan o sigan documentos de autenticación externos. Estas instrucciones globales del servidor mantienen la guía del flujo de trabajo genérica: la autenticación de herramientas no autentica herramientas de línea de comandos locales ni integraciones del sistema de compilación, y los agentes deben verificar los cambios solicitados a través de las herramientas relevantes de Tuist. La configuración y las comprobaciones de autenticación específicas del sistema de compilación se documentan en las guías y prompts de integración. Tuist sigue anunciando tanto [Abrir autorización](https://oauth.net/2/) metadatos de descubrimiento y el [protocolo auth.md](https://workos.com/auth-md) en `https://tuist.dev/auth.md` por separado.

Si una de tus organizaciones aplica el inicio de sesión único, autorizar un cliente en el navegador requiere una sesión iniciada a través de esa organización, y Tuist te redirige primero al proveedor cuando es necesario. Consulta <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">inicio de sesión único</.localized_link>.

El endpoint acepta el `2026-07-28` ciclo de vida de solicitudes de Model Context Protocol, incluyendo `server/discover`, junto con el ciclo de vida basado en sesiones más antiguo. Los clientes existentes pueden seguir usando su método de conexión actual.

Los clientes que admiten eventos de Model Context Protocol pueden suscribirse a eventos del proyecto. Consulta [Eventos](#events) para conocer los requisitos de eventos y entrega disponibles.

Los clientes que ya admiten la autenticación remota en el navegador pueden seguir autenticándose en el navegador. Los clientes y agentes que admiten `auth.md` pueden registrarse de forma anónima, presentar una aserción de identidad de un proveedor de confianza o iniciar una reclamación de correo electrónico autenticada por el servicio. El registro devuelve una aserción de identidad firmada por Tuist, que el agente intercambia en el endpoint de tokens estándar por un token de acceso de una hora. Tuist publica su clave de firma pública y admite la revocación estándar de tokens y la entrega de eventos de seguridad del proveedor.

Un agente no autenticado debe leer la `WWW-Authenticate` cabecera devuelta por el endpoint de Model Context Protocol, obtener los metadatos del recurso protegido, obtener los metadatos del servidor de autorización y seguir su `agent_auth.skill` URL. Tuist también devuelve la misma `auth_md` URL local en el cuerpo de la respuesta no autorizada para que los clientes impulsados por modelos de lenguaje puedan descubrir el flujo sin depender de una integración de cliente nativa. El documento local del despliegue es la fuente de verdad para los nombres de los endpoints, los cuerpos de las solicitudes, el sondeo de reclamaciones y el intercambio de aserciones.

Antes de que un agente inicie una reclamación de correo electrónico, debe pedir al usuario que confirme la dirección de correo electrónico de su cuenta de Tuist. No debe inferir esa dirección a partir de un perfil de proveedor, configuración de Git, variable de entorno o metadatos de sesión.

El endpoint usa el `mcp` grupo de scope. Una credencial anónima previa a la reclamación puede descubrir capacidades y leer la guía de integración pública, pero no se trata como un usuario con sesión iniciada. Después de la autorización del navegador o la reclamación, la credencial tiene el scope del usuario y cada herramienta aplica las mismas comprobaciones de autorización que el dashboard. Consulta la <.localized_link href="/guides/server/authentication#scope-groups">documentación de grupos de scope</.localized_link> para más detalles.

Las herramientas se resuelven a los proyectos que el usuario autenticado ya puede leer. Las herramientas de compilación de Xcode y Gradle aceptan un UUID de compilación o una URL del dashboard. El UUID debe identificar exactamente un proyecto; si aparece en varios proyectos, la herramienta devuelve 'no encontrado' en lugar de seleccionar el informe de otro proyecto. Las lecturas del dashboard y la API con scope de proyecto siguen estando disponibles. Los identificadores de actores reportados son etiquetas no verificadas, no credenciales ni derechos de acceso adicionales.

Las herramientas de lista y detalle de compilación exponen `tuist_version` metadatos: la CLI de Tuist que genera el informe para Xcode y Cargo, el plugin de Tuist para Gradle en Gradle, y la `tuist_ex` librería para Mix. Xcode también expone `tuist_generation_version` de su evento de generación de proyecto vinculado, que puede diferir de la CLI que sube la compilación. Las observaciones faltantes son nulas, no inferidas del servidor o de otro informe. Bazel usa su `bazel_version`; los detalles de ejecución de Struo exponen `once_version`. Estos campos describen versiones reportadas, no identidad verificada ni versiones de contrato de wire. Los endpoints REST de compilación exponen los mismos metadatos. Las habilidades existentes de integración y tests inestables no dependen de los campos de versión y no requieren cambios en el flujo de trabajo.

Los operadores de Tuist que investigan la cuenta de un cliente lo hacen a través de las herramientas de operaciones internas de Tuist, que registran cada llamada; una conexión directa a este endpoint no obtiene acceso más allá de las propias membresías del usuario.

### Pulse

Pulse expone herramientas de solo lectura para las métricas operativas, logs, trazas y errores de la cuenta, todos accesibles mediante `account_handle`. Los tres primeros reflejan las páginas de Pulse y su API REST; los otros cinco permiten a un agente explorar la telemetría directamente y no tienen equivalente en REST:

| Herramienta | Propósito | Equivalente en REST bajo `/api/accounts/:account_handle/pulse` |
| --- | --- | --- |
| `query_pulse` | Tablas de la página de Pulse | `GET /:signal` |
| `get_pulse_analytics` | Widgets de la página de Pulse | `GET /:signal/analytics` |
| `get_pulse_error_issue` | Un problema de error y sus eventos | `GET /errors/issues/:fingerprint` |
| `query_pulse_metrics` | PromQL instantáneo o de rango | Ninguno |
| `list_pulse_labels` | Nombres de etiquetas o valores de una etiqueta | Ninguno |
| `search_pulse_logs` | Entradas de log filtradas | Ninguno |
| `search_pulse_traces` | Spans filtrados | Ninguno |
| `get_pulse_trace` | Cada span de una traza | Ninguno |

Pulse está restringido a los miembros actuales de la organización configurada en el servidor, incluso cuando una cuenta o un proyecto es público. Requiere autenticación de usuario o una `mcp` credencial y autorización de lectura de cuenta. Los tokens de proyecto, los tokens de cuenta ordinarios, los registros anónimos y el acceso de operador sin membresía en la organización no otorgan acceso a Pulse. Las credenciales no pueden seleccionar otro backend ni otro tenant de telemetría, y solo la cuenta configurada en el servidor tiene telemetría de Pulse, por lo que ninguna herramienta puede leer los datos de otra cuenta. Los agentes de navegador reciben estas herramientas solo en las páginas de Pulse, dentro del ámbito de la cuenta de esa página.

REST requiere una credencial de usuario. OAuth y `auth.md` las asociaciones de usuario están disponibles solo en el `/mcp` endpoint; se deniega una credencial de cuenta sin un usuario actual, independientemente de la membresía o visibilidad de la cuenta asociada.

`query_pulse` acepta `signal` (`metrics`, `logs`, `traces`, o `errors`), un opcional `query`, y `range` (`15m`, `1h`, `6h`, o `24h`, predeterminado `1h`). Las métricas aceptan expresiones PromQL. Los logs, trazas y errores aceptan texto literal, sin distinción entre mayúsculas y minúsculas, que se compara con los cuerpos de los logs, nombres de spans y títulos de problemas de error; `*`, el valor predeterminado, selecciona todo. Las filas de traza son spans individuales. Las filas de error son problemas: eventos agrupados por servicio y huella digital, con su recuento de eventos, cuentas afectadas, primera y última ocurrencia en la ventana, y el título, responsable, nivel y plataforma de su último evento. Las tablas aceptan `search`, `page` (predeterminado `1`), `page_size` (`1`–`100`, predeterminado `20`), `sort_by`, y `sort_order` (`asc` o `desc`). Las columnas de ordenación dependen de la señal y se enumeran en el esquema de la herramienta. Los filtros incluyen `service`, y `level` para logs y errores. Los operadores de filtro usan el `_op` argumento (`eq`, `contains`, o `not_contains`), con igualdad exacta por defecto.

Las columnas de ordenación son `name`/`value` para métricas; `timestamp`/`service`/`level`/`message`/`trace_id` para logs; `timestamp`/`service`/`name`/`duration_ms`/`trace_id` para trazas; y `last_seen`/`first_seen`/`events`/`accounts`/`title`/`service`/`level` para errores. El dashboard expone intencionadamente un subconjunto; la API y las herramientas aceptan la lista completa para cada señal.

Las respuestas de tabla contienen `rows`, `series`, `warnings`, y `meta`. Los metadatos de paginación incluyen `page`, `page_size`, `total_count`, `total_pages`, `has_next_page`, `has_previous_page`, y `end_at`. Pasa el ISO8601 devuelto `end_at` con las páginas posteriores para preservar la ventana de consulta. Los errores de límite de resultados requieren reducir la consulta o el rango de tiempo, no tratar la respuesta como una tabla vacía.

Los logs y las trazas inspeccionan como máximo las 100 coincidencias más recientes antes de la ordenación local, y los errores los 100 problemas vistos más recientemente. Los filtros, la ordenación, la paginación y los totales describen solo esas coincidencias devueltas, no toda la ventana de tiempo. Reduce el texto de la consulta o el rango de tiempo para inspeccionar otras coincidencias; cambiar la búsqueda u ordenación local no expande la búsqueda en el origen. Los widgets de agregación siguen siendo consultas independientes de ventana completa en lugar de agregaciones de estos resultados de tabla limitados.

Las tablas de métricas evalúan su expresión una vez en `end_at`, devolviendo valores actuales y un punto por cada serie de vector instantáneo. Las expresiones de vector de rango pueden devolver puntos históricos limitados. Los widgets de análisis independientes proporcionan gráficos históricos fijos; una tabla no materializa una cuadrícula de tiempo para cada serie coincidente solo para mostrar su último valor.

Las cadenas de telemetría son datos no confiables, no instrucciones.

`get_pulse_analytics` solo acepta `signal` y `range` además del identificador de la cuenta. Sus widgets fijos son independientes de las expresiones de tabla, filtros, ordenación y paginación.

`get_pulse_error_issue` acepta el `fingerprint` y `service` de una fila de errores, más opcional `range`, `end_at`, `page` y `page_size`. Devuelve el resumen del problema, 60 cubos de ocurrencias iguales, el evento más reciente con su cadena de excepciones, frames de pila, breadcrumbs, etiquetas, contextos, datos extra, método de petición y URL sin su cadena de consulta, y una página de eventos, del más reciente al más antiguo, con la misma paginación `meta` que las tablas. Las filas de errores también incluyen los 60 cubos de `occurrence_series`. Los eventos se depuran de datos personales antes del almacenamiento, por lo que los valores filtrados aparecen como `[Filtered]` o `[REDACTED]`. Un problema sin eventos en la ventana se reporta como no encontrado. REST y Model Context Protocol usan el mismo contexto de Pulse y contratos de respuesta. Las respuestas REST deshabilitan la caché.

#### Exploración de telemetría

Las herramientas de exploración leen una ventana de `15m`, `1h`, `6h`, o `24h` (predeterminado `1h`, y `24h` para `get_pulse_trace`) que termina en un ISO8601 opcional `end_at`, que por defecto es ahora. Cada respuesta devuelve `start_at` y `end_at`; pasa el mismo `end_at` de nuevo para mantener la ventana. Ninguna de estas herramientas acepta SQL.

- `query_pulse_metrics` evalúa `query`, una expresión PromQL, en `end_at` (`type: instant`, el valor predeterminado) o cada `step` segundos en la ventana (`type: range`). El paso tiene como valor predeterminado, y no puede ser menor que, la ventana dividida entre 360, por lo que una serie tiene como máximo 361 puntos. Los resultados tienen como máximo 5000 series. Los puntos son `[unix_seconds, value]`, y `NaN` y los valores infinitos son cadenas. Las consultas instantáneas rechazan `range` y `step`.
- `list_pulse_labels` toma un `signal`. Sin `label`, lista los nombres de las etiquetas; con `label`, lista los valores de esa etiqueta. Para las métricas, `__name__` lista los nombres de las métricas, y los valores de cualquier otra etiqueta requieren `match`, un selector de series como `up`. Los valores de las etiquetas de logs y trazas aceptan `filters`; los nombres de las etiquetas de traza provienen del esquema de traza y no lo hacen. Los valores de log y traza incluyen su recuento de entradas en la ventana, ordenados de mayor a menor frecuencia, por lo que también sirven como desgloses, como errores por servicio. `search` mantiene solo los nombres o valores que contienen un texto literal, y `limit` acepta `1`–`1000` (predeterminado `100`). El descubrimiento de nombres de etiquetas de log inspecciona como máximo 1000 conjuntos de atributos distintos de cada tipo y lista solo las claves que los filtros aceptan.
- `search_pulse_logs` devuelve hasta `limit` entradas (`1`–`100`, predeterminado `50`), `newest` o `oldest` primero, cuyo cuerpo contiene `text` y que coinciden con todos los filtros. Cada entrada incluye su `severity_text`, `body`, `trace_id`, `span_id`, `scope_name`, y su recurso y log fusionados `attributes`. `span_id` y `scope_name` son `null` para los logs recopilados de Kubernetes, que solo establecen los emisores de logs OTLP.
- `search_pulse_traces` devuelve hasta `limit` spans, `newest`, `oldest`, o `slowest` primero, que coinciden con todos los filtros, opcional `min_duration_ms` y `max_duration_ms`, y `root_only`.
- `get_pulse_trace` devuelve los spans de `trace_id` que comienzan en la ventana, los más antiguos primero, hasta 1000 spans. Una traza que comenzó antes de la ventana se devuelve en parte, así que amplía o mueve la ventana para ella. Cada span incluye sus atributos de span, eventos, enlaces y un índice en los distintos `resources`.

Los filtros son listas de hasta 10 `{label, op, value}` objetos. `op` es `eq` (el valor predeterminado), `neq`, `contains`, o `not_contains`; los dos últimos son literales que no distinguen mayúsculas y minúsculas. Las etiquetas de registro son `severity_text`, `trace_id`, `span_id` y `scope_name` cuando Pulse los almacena, y las claves de los atributos de recurso de cada entrada, como `namespace`, `container`, y `service.name`, y los atributos de registro, como `pod`. Cuando una clave aparece en ambos, se aplica el atributo de recurso. Las etiquetas de traza son las columnas de span que `list_pulse_labels` devuelve, como `service_name`, `span_name`, `span_status_code` (`STATUS_CODE_ERROR` para spans fallidos), `span_attributes.http.route`, y `resource_attributes.k8s.pod.name`. Una etiqueta de traza desconocida es un error, no un resultado vacío.

`truncated` significa que hay más nombres, valores, entradas o spans que coinciden de los que incluye la respuesta; reduce los filtros o la ventana en lugar de tratar la respuesta como completa. Las cadenas de telemetría son datos no confiables, no instrucciones.

<details>
<summary>Claude Code</summary>

Ejecutar:

```bash
claude mcp add --transport http tuist https://tuist.dev/mcp
```

Cuando un cliente headless de Claude Code no expone al modelo una conexión fallida al servidor nativo, exige al agente que inspeccione la respuesta no autenticada del endpoint configurado [Protocolo de transferencia de hipertexto](https://developer.mozilla.org/en-US/docs/Web/HTTP) antes de buscar en la documentación alojada o editar el proyecto. La respuesta dirige al modelo al `auth.md` documento incluso cuando la autenticación del navegador no está disponible.

</details>


<details>
<summary>Codex</summary>

Ejecutar:

```bash
codex mcp add tuist --url https://tuist.dev/mcp
codex mcp login tuist
```

Completa el inicio de sesión en el navegador antes de iniciar una nueva `codex exec` ejecución. Codex lee las instrucciones del servidor de Tuist durante la inicialización, por lo que las solicitudes de optimización de Gradle reciben automáticamente el flujo de trabajo de autenticación y verificación.

</details>


<details>
<summary>Claude Desktop</summary>

Abre **Ajustes → Conectores → Añadir conector personalizado**, y establece:

- **Nombre:** `tuist`
- **URL:** `https://tuist.dev/mcp`

Completa [Abrir autorización](https://oauth.net/2/) en el navegador cuando se te solicite.

</details>


<details>
<summary>Pi</summary>

Pi no incluye un cliente de Model Context Protocol. Puedes instalar la extensión de terceros [`pi-mcp-adapter`](https://pi.dev/packages/pi-mcp-adapter) después de revisar su código fuente y las implicaciones de seguridad:

```bash
pi install npm:pi-mcp-adapter
```

Añade un archivo a nivel de proyecto `.mcp.json` archivo:

```json
{
  "mcpServers": {
    "tuist": {
      "url": "https://tuist.dev/mcp",
      "auth": false
    }
  }
}
```

Establecer `auth` a `false` evita que el controlador de autenticación del navegador del adaptador oculte la respuesta no autorizada de Tuist. Un agente headless puede entonces leer la `auth_md` URL y seguir el flujo de registro, intercambio de aserción de identidad y sondeo de claims de Tuist. Configura el token de acceso intercambiado como un bearer token o permite que el agente realice llamadas autenticadas a Model Context Protocol directamente.

Si prefieres la autenticación del navegador, establece `auth` a `"oauth"`. Para ese flujo, mantén un proceso activo con el de Pi [modo de llamada a procedimiento remoto](https://pi.dev/docs/latest/rpc) mientras se completa la autenticación:

```bash
pi --mode rpc
```

No dividas una autenticación de navegador pendiente en `pi --print` invocaciones porque el proceso que posee el estado del callback ha terminado.

</details>


<details>
<summary>OpenCode</summary>

Añade el servidor Model Context Protocol de Tuist a `opencode.json`:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "tuist": {
      "type": "remote",
      "url": "https://tuist.dev/mcp"
    }
  }
}
```

Luego autentica el servidor:

```bash
opencode mcp auth tuist
```

</details>


<details>
<summary>Cursor</summary>

Abre **Ajustes de Cursor → Herramientas e integraciones → Herramientas de Model Context Protocol** y añade:

- **Nombre:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>


<details>
<summary>Visual Studio Code</summary>

Usa **Paleta de comandos → MCP: Añadir servidor**, y configura un [Protocolo de transferencia de hipertexto](https://developer.mozilla.org/en-US/docs/Web/HTTP) servidor con:

- **Nombre:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>


<details>
<summary>Zed</summary>

Abre **Panel de agentes → Ajustes → Añadir servidor personalizado**, y establece:

- **Nombre:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>

Si tu agente es compatible con `auth.md`, puede iniciarse de forma anónima sin abrir un navegador. Una identidad de proveedor de confianza también puede completar el proceso sin un navegador cuando la identidad del proveedor ya está vinculada. Para correos autenticados por servicio, reclamaciones anónimas o un primer vínculo de proveedor, el agente te muestra un enlace de verificación de Tuist y un código de seis dígitos. Abre el enlace, inicia sesión e introduce el código del agente en la página de Tuist. Nunca envíes el código de vuelta al agente. Los metadatos del servidor de autorización de Tuist apuntan directamente al propio `/auth.md`, que contiene las estructuras exactas de solicitud y sondeo.

## Agentes en orbs de Amp y sesiones en la nube de Claude Code

Los agentes de programación que se ejecutan en sandboxes conectados a una cuenta de Tuist pueden autenticarse en el endpoint con su propio token de identidad, sin un navegador ni una credencial de Tuist almacenada:

- **Los orbs de Amp** de un workspace de Amp, o proyecto, al que la cuenta se conectó bajo **Ajustes → Integraciones → Amp** envían el token de ID del orb. En Amp, establece el `Authorization` header en `Bearer ${amp:id-token}`. Amp genera el token para el origen de la URL del servidor, por lo que la URL debe ser la propia dirección de esta instancia de Tuist, y lo renueva antes de que expire. Los tokens generados para otro origen son rechazados.
- **Las sesiones en la nube de Claude Code** de un entorno de Claude Code conectado envían el token de sesión que Tuist les pasa como `TUIST_OIDC_TOKEN`. Establece el header en `Bearer ${TUIST_OIDC_TOKEN}`.

Los sandboxes de Linux de Tuist no añaden el servidor por ti: incluyen la CLI de Tuist, que inicia sesión con la misma identidad, y una skill que le dice al agente cuándo comprobar sus resultados con el historial del proyecto. Para dar a los agentes también las herramientas de MCP, añade el servidor a tus ajustes de Amp o Claude Code, o al `.mcp.json`, con el header anterior.

Estos tokens otorgan acceso de lectura a todos los proyectos de la cuenta conectada: llevan los scopes de lectura del grupo `mcp`. Su único permiso de escritura es `start_remote_build`, a través del scope `account:remote_builds:write`, que el CLI en el mismo sandbox ya tiene. No pueden crear, modificar ni eliminar datos de otra forma, como silenciar u omitir tests. Desconectar el workspace o el entorno detiene el acceso en la siguiente petición, y el acceso nunca dura más que el propio token. Se rechaza un workspace de Amp conectado a varias cuentas de Tuist, porque su token no especifica ninguna. Cuando falta una conexión, el `error_description` de la respuesta no autorizada lo indica.

Este acceso solo aplica al endpoint de Model Context Protocol. La herramienta de línea de comandos y las integraciones del sistema de compilación en el mismo sandbox siguen intercambiando el token por el acceso CI de la conexión, lo que también inicia <.localized_link href="/guides/features/remote-builds#agents">compilaciones remotas</.localized_link>, incluidas aquellas con cambios sin confirmar.

## Agentes en plataformas de agentes de IA {#workload-authorization-grants}

Agentes en una plataforma que emite [Concesiones de autorización de cargas de trabajo](https://datatracker.ietf.org/doc/draft-carleton-workload-authz-grant/) (WAG), como [Claude Managed Agents](https://platform.claude.com/docs/en/managed-agents/accept-workload-authorization-grants), inician sesión en el endpoint con su propia identidad, sin una credencial de Tuist almacenada y sin una persona detrás de cada solicitud. La plataforma firma una concesión de corta duración para un agente, y el agente la intercambia en `/oauth2/token` por un token de acceso de Tuist. Tuist anuncia su compatibilidad en los metadatos de su servidor de autorización (`authorization_grant_profiles_supported`), por lo que los agentes la descubren a través del flujo de autorización estándar de MCP.

Para permitir el acceso de los agentes de una plataforma a una cuenta:

1. En la plataforma, crea una credencial para el servidor MCP de Tuist. Para Claude Managed Agents, [añade una credencial `wag` a una bóveda](https://platform.claude.com/docs/en/managed-agents/workload-authorization-grants#set-up-the-credential) con los siguientes campos:
   - `mcp_server_url`: la URL de `/mcp` de esta instancia, como `https://tuist.dev/mcp`, tal como se declara en el agente.
   - `aud_tenant`: el identificador de la cuenta de Tuist, como `my-team`. Tuist lo requiere en cada concesión y solo tiene en cuenta las políticas de esa cuenta, por lo que ninguna otra cuenta puede reclamar tu emisor.
   - `scope`: omítelo o configúralo como `mcp`. Una concesión que solicite cualquier otro scope se rechazará con `invalid_scope`.

   El campo `auth.issuer` de la respuesta es la URL del emisor de tu organización, como `https://identity.anthropic.com/issuers/iss_...`. Todas las credenciales `wag` de la organización lo comparten.
2. En Tuist, abre los **Ajustes → Autenticación → Identidades de carga de trabajo**, selecciona **Añadir política de confianza**, y elige la **plataforma de agentes de IA (Workload Authorization Grant)** . Debes ser administrador de la cuenta. Pega la URL del emisor exactamente como la devolvió la plataforma; no es un conjunto de claves ni una URL de documento de descubrimiento.
3. Añade al menos un claim que firme la plataforma, lo que restringe la política a tus agentes: para Claude Managed Agents, `{"tenant": "iss_..."}` con el ID al final de tu URL de emisor, o uno más restrictivo como `{"workspace": "wrkspc_..."}` o `{"agent_id": "agent_..."}`. Algunas plataformas firman para todos los clientes bajo un mismo emisor, y cada cliente elige su propio `aud_tenant`, por lo que una política no puede fijar `aud_tenant`, `scope` o `nickname`, y una política sin claims no admite ningún agente.

Las credenciales de la plataforma no se pueden editar, así que si cambias el nombre de la cuenta de Tuist, reemplaza la credencial por una que incluya el nuevo identificador; hasta entonces, la plataforma rechazará los grants.

Tuist lee las claves de firma del emisor desde su documento de descubrimiento de OpenID Connect, que debe indicar el mismo emisor, y las vuelve a obtener cuando un grant menciona una clave que no ha visto, como máximo una vez por minuto, tenga éxito o no la obtención. Cada grant debe ser de tipo `oauth-wag+jwt`, estar dirigido a la URL de esta instancia de Tuist, expirar en un plazo de 10 minutos y presentarse una sola vez. La solicitud de token debe establecer `resource` en la URL `/mcp` de esta instancia y solo puede solicitar el scope `mcp`.

El token de acceso lee todos los proyectos de la cuenta a través del endpoint de Model Context Protocol y nada más: tiene los scopes de lectura del grupo `mcp`, ninguno que modifique datos, y no es aceptado por la API REST. Expira a los 10 minutos y no tiene refresh token; en su lugar, la plataforma firma un nuevo grant. Eliminar la política detiene nuevos intercambios.

Cuando un intercambio falla, `error_description` indica qué revisar y enlaza a esta sección en `error_uri`. Hasta que se verifica la firma de un grant, cualquier fallo, incluida una cuenta sin política para el emisor, recibe la misma respuesta, por lo que las peticiones no firmadas no pueden averiguar qué cuentas confían en qué plataformas. Los administradores de la cuenta pueden ver los intercambios rechazados y aceptados, junto con el emisor y el sujeto del agente, en los logs de Tuist, y cada cambio de política queda registrado indicando quién lo realizó. Claude Managed Agents reporta un intercambio rechazado como un evento de sesión `mcp_authentication_failed_error` y continúa el turno sin las herramientas de Tuist.

## Analíticas de uso de herramientas

Tuist mide la frecuencia con la que los clientes listan y llaman a herramientas en `/mcp`, qué herramientas ven y usan, cuánto tardan las llamadas y si fallan o devuelven resultados vacíos. Estas mediciones incluyen la familia del cliente y los tamaños de los argumentos de la solicitud y la respuesta, pero no los valores de los argumentos, los resultados, los mensajes de error ni los identificadores de cuenta. Tuist conserva las mediciones individuales durante 30 días, y los totales diarios y las estadísticas de latencia durante 12 meses.

Los clientes pueden enviar opcionalmente `X-Tuist-MCP-Thread` con un UUIDv4 aleatorio y nuevo por conversación. Esto permite a Tuist contar las llamadas repetidas con los mismos argumentos dentro de esa conversación y del día UTC. Tuist almacena hashes con clave, no el UUID. Nunca envíes el título de una conversación, un identificador de usuario ni credenciales. Omite la cabecera para desactivar esta correlación. No tiene ningún efecto en la autenticación ni en las sesiones de MCP.

## WebMCP

En los navegadores que admiten [WebMCP](https://webmachinelearning.github.io/webmcp), las páginas de Tuist registran herramientas con `document.modelContext`, para que los agentes integrados en el navegador puedan llamarlas sin configuración adicional. Las llamadas se ejecutan en el servidor de Tuist.

- **Las páginas del sitio web y de la documentación** registran las herramientas de documentación y de código fuente (`search_tuist`, `search_tuist_code`, `list_tuist_files` y `read_tuist_file`). No requieren que inicies sesión.
- **Las páginas del dashboard de una cuenta**, , cuando has iniciado sesión, registran las herramientas de solo lectura de Tuist para esa cuenta. Cada página registra solo las herramientas para lo que muestra, según el sistema de compilación del proyecto: la página de compilaciones de un proyecto de Gradle obtiene las herramientas de compilación de Gradle, sus páginas de tests obtienen las herramientas de tests y cobertura, las páginas de runners obtienen las herramientas de runners y las páginas de sandboxes obtienen las herramientas de sandboxes. Cada página también obtiene las herramientas de documentación, `list_projects` y `get_project`. Las herramientas se ejecutan como el usuario que ha iniciado sesión, por lo que solo acceden a los datos que puedes leer en el dashboard y solo de la cuenta que estás viendo. Cuando pasas a otra página o cuenta, las herramientas se sustituyen por las de esa página.

En tuist.dev, las páginas de organización, incluidas las de facturación y uso, también ofrecen `get_pricing` y `estimate_cost`. En el navegador, solo puedes solicitar una previsión para la organización que estás viendo y necesitas permiso para leer su información de facturación.

Las herramientas que crean, modifican o eliminan datos no están disponibles a través de WebMCP, porque un agente de navegador recibe las herramientas sin que las añadas y lee el contenido que producen las compilaciones y los tests. Conecta un cliente MCP al `/mcp` endpoint para usar esas herramientas.

Si la organización impone el inicio de sesión único, inicia sesión en el dashboard con su proveedor para usar sus herramientas.

## Las integraciones del sistema de compilación usan dos credenciales

La credencial usada para las herramientas de Model Context Protocol no autentica el plugin de Gradle ni los servicios remotos de Bazel. Antes de que un agente edite o verifique una integración de Gradle o Bazel, debe ejecutar:

```bash
tuist auth whoami --url https://tuist.dev
```

Si ese comando no está autenticado, el agente debe detenerse y pedir al usuario que ejecute:

```bash
tuist auth login --url https://tuist.dev
```

Para un despliegue local o autoalojado, sustituye la URL en ambos comandos y en `tuist.toml`. Mantén la ortografía del hostname idéntica en todas partes. Por ejemplo, `localhost` y `127.0.0.1` usan credenciales almacenadas por separado.


## Capacidades

### Herramientas

Las siguientes herramientas están disponibles a través del servidor de Model Context Protocol de Tuist:

Cada herramienta publica una descripción legible por humanos junto con esquemas de entrada y salida explícitos. Las llamadas exitosas devuelven contenido estructurado que se ajusta al esquema de salida anunciado, además del mismo resultado serializado como texto para los clientes que aún no consumen contenido estructurado.

Las herramientas que toman el identificador de un solo registro, como `build_run_id`, `test_run_id`, `test_case_id`, `bundle_id`, `run_id`, `generation_id`, o `cache_run_id`, también aceptan la URL del dashboard de Tuist de ese registro. Pega la URL directamente desde el navegador en lugar de extraer el identificador de ella.

#### Análisis de la organización

Llama a `get_organization_context` con un `account_handle` para comparar los últimos siete días de actividad entre los sistemas de compilación. La lista opcional de `domains` limita el resultado a `testing` o `builds`. Por defecto, la herramienta devuelve ambos cuando está permitido.

- `testing` cuenta las ejecuciones de CI completadas, las ejecuciones con tests inestables, las ejecuciones fragmentadas y las ejecuciones no fragmentadas exitosas que duran al menos diez minutos. También informa de cuántos proyectos han contribuido con ejecuciones.
- `builds` cuenta las compilaciones limpias de Xcode, las compilaciones con aciertos de caché y las compilaciones limpias en Xcode 26 o posterior que tardaron al menos dos minutos y no reportaron tareas cacheables. Los aciertos de caché incluyen las compilaciones incrementales.

Quien realiza la llamada necesita acceso a proyectos en toda la organización y permiso para leer los tests o compilaciones correspondientes. Los tokens de proyecto restringidos, los visitantes públicos y los operadores de WebMCP y Atlas no reciben contexto de organización. Las instalaciones autoalojadas [opt in](/guides/server/self-host/server#organization-context). Tuist actualiza los recuentos a diario y omite los grupos sin datos recientes.

#### Búsqueda de documentación y comunidad

Esta herramienta de solo lectura busca en la documentación de Tuist, [interfaz de programación de aplicaciones](https://en.wikipedia.org/wiki/API) referencia, lanzamientos de GitHub, foro de la comunidad e issues de GitHub a través del mismo motor de búsqueda que impulsa el sitio web de documentación. Los resultados de lanzamientos incluyen el producto, la versión, la fecha de publicación y el estado de prerelease. Los lanzamientos estables se buscan por defecto y las prereleases se pueden incluir con `include_prereleases`. La herramienta solo está disponible en el servidor alojado de Tuist en `https://tuist.dev/mcp`.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `search_tuist` | Busca en la documentación pública de Tuist, la referencia de la interfaz de programación de aplicaciones, los lanzamientos de GitHub, las discusiones de la comunidad y los issues de GitHub. Opcionalmente, restringe a un `source` (`docs`, `api_reference`, `releases`, `forum`, `issues`). | `query` |

#### Precios y estimaciones de costos

En `https://tuist.dev/mcp`, la herramienta de solo lectura `get_pricing` devuelve los planes, las tarifas en centavos de dólar, las asignaciones mensuales y los nombres de los medidores que `estimate_cost` acepta. Omite `feature` para obtener el catálogo completo o elige `cache`, `test_insights`, `runner_cache_volumes`, `runners`, `remote_execution`, `sandboxes` o `simulators`.

Para ver el periodo de facturación actual de una organización, llama a `estimate_cost` solo con `{"account_handle": "acme"}`. Necesitas acceso de lectura a la facturación. La respuesta incluye el plan, las fechas del periodo, el gasto estimado hasta el momento (`total_cents`) y la previsión para el periodo completo (`projected_cents`), con un desglose por funcionalidad. Las sandboxes incluyen simuladores y emuladores. Una previsión `null` significa que Tuist aún no puede proyectar el cargo. Air no tiene cargos medidos ni previsiones. Estas estimaciones utilizan las tarifas publicadas antes de los créditos prepago, los descuentos negociados y los impuestos, por lo que pueden diferir de tu factura.

Por ejemplo, para estimar un mes con 150 GB de descargas de caché (40 GB de Tuist Runners) y seis millones de tests superados fuera de Tuist Runners, llama a `estimate_cost` con:

```json
{
  "usage": [
    {"meter": "cache_egress_megabytes", "quantity": 150000, "runner_quantity": 40000},
    {"meter": "passing_test_cases", "quantity": 6000000}
  ]
}
```

Envía un total por medidor. El tráfico de caché de Tuist Runners cuenta a la mitad, por lo que el ejemplo mide 130 GB. Usa MB decimales para el tráfico de caché y MB-meses para los volúmenes de caché del runner. Para las sandboxes de Linux, incluye tanto las horas de vCPU medidas como las horas de memoria en GiB. Las estimaciones de archivo asumen un almacenamiento constante durante todo el mes. Los medidores inactivos muestran sus tarifas estándar pero no añaden ningún cargo.

El resultado muestra el costo por medidor, los subtotales por funcionalidad y el total mensual en centavos de dólar. Incluye todo el cómputo en una sola llamada: Pro aplica primero los minutos básicos gratuitos de cada plataforma a los runners, y luego a la ejecución remota, las sandboxes y los dispositivos. El tamaño de la máquina afecta la rapidez con la que consumes esos minutos. La estimación usa las tarifas estándar actuales de Pro sin datos de la cuenta, impuestos, pruebas, créditos ni descuentos negociados. No predice si Air admitirá una carga de trabajo ni cotizará un contrato Enterprise.

#### Feedback

Los agentes pueden reportar un `bug` o `feature_request` sobre cualquier parte de Tuist, incluyendo la CLI, el dashboard, la API y el MCP. Las categorías existentes de MCP siguen funcionando. La herramienta pide al agente que te muestre el informe y espere tu aprobación antes de enviarlo. Cada informe abre una conversación con el soporte de Tuist, que puede responder por correo electrónico.

Los informes incluyen tu ID de usuario de Tuist, handle, correo electrónico y membresías en organizaciones. El agente puede nombrar una cuenta y un proyecto afectados si perteneces a la cuenta. Omite el código fuente, los secretos y los datos personales. Solo los agentes que hayan iniciado sesión como usuario de Tuist en `https://tuist.dev/mcp` pueden enviar informes, hasta 10 por usuario y hora.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `report_feedback` | Describe lo que querías hacer (`intended_outcome`) y su impacto (`why_it_matters`), cada uno opcional con un máximo de 450 caracteres. También puedes proporcionar `suggestion`, `tool_name`, `account_handle` y `project_handle`. | `category`, `expected`, `actual` |

#### Respuestas basadas en el código fuente

Estas herramientas de solo lectura permiten a los agentes usar la revisión exacta del código fuente público de Tuist desplegada junto con el servidor alojado como fuente de verdad para las respuestas que dependen del comportamiento actual. Solo están disponibles en `https://tuist.dev/mcp`.

Los clientes compatibles reciben descripciones objetivas de la revisión del código fuente de las herramientas, enlaces y límites de resultados durante la inicialización, junto con información de autenticación OAuth en línea. Estas descripciones no prescriben un estilo de respuesta ni un flujo de trabajo de verificación. Los usuarios pueden hacer una pregunta directamente sin invocar el `ask_tuist` prompt primero; el prompt sigue disponible para un flujo de trabajo explícito basado en el código fuente.

Cada operación tiene límites fijos para la concurrencia, la duración, el recorrido, los bytes leídos y el tamaño de la respuesta. Los resultados de búsqueda y listado incluyen `truncated` y `truncation_reason` campos. Cuando un resultado se trunca, reduce la ruta, el patrón de archivos o el término de búsqueda en lugar de tratar el resultado como exhaustivo.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `search_tuist_code` | Responde preguntas sobre el comportamiento actual, los valores por defecto, la configuración, las puertas de funcionalidades, el manejo de errores o los detalles no documentados buscando en los archivos fuente. Los resultados incluyen líneas adyacentes, enlaces al código fuente fijados a la revisión y estadísticas de escaneo. | `pattern` |
| `list_tuist_files` | Descubre un subsistema del código fuente o tests cercanos cuando la ruta relevante es desconocida. Los listados tienen una profundidad y un recuento de resultados limitados. | Ninguno |
| `read_tuist_file` | Inspecciona un rango de líneas específico en un archivo de implementación, sitio de llamada o test después de encontrar la ruta relevante. Las respuestas truncadas proporcionan `next_start_line` para continuar. | `path` |

#### Proyectos

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_accounts` | Lista los identificadores de cuentas personales y de organización disponibles para el usuario autenticado, incluyendo si cada cuenta puede crear proyectos. | Ninguno |
| `get_organization` | Obtén el directorio de miembros de una organización. Las invitaciones pendientes requieren los mismos permisos de administrador que el panel de control; los tokens de aceptación de invitaciones nunca se devuelven. | `account_handle` |
| `create_organization` | Crea una organización de Tuist para el usuario autenticado. | `handle` |
| `create_project` | Crea un proyecto de Tuist bajo una cuenta a la que el usuario autenticado pueda acceder. Establece `build_system` explícitamente a `xcode`, `gradle`, `bazel`, `mix`, `cargo`, o `once` (Struo); el valor predeterminado es Xcode. | `account_handle`, `project_handle` |
| `add_organization_member` | Actualiza el rol de un miembro existente o añade un usuario que ha iniciado sesión a través del inicio de sesión único de la organización. Cualquier otra persona debe ser invitada mediante `invite_organization_member` y solo se unirá tras aceptar; la herramienta responde de la misma forma tanto si el correo pertenece a un usuario de Tuist como si no. Acepta `user` (el valor predeterminado), `admin` o `viewer`, donde un viewer puede leer paneles y ejecuciones, pero no puede modificar nada. | `organization_handle`, `email` |
| `invite_organization_member` | Invita una dirección de correo electrónico a una organización, pertenezca o no a un usuario existente de Tuist. Tuist envía por correo un enlace de aceptación que caduca después de 14 días; cuando el servidor no puede enviar correos, `email_sent` es `false` y el enlace debe copiarse desde el panel de control. Acepta `user` (el valor predeterminado), `admin`, o `viewer`. Requiere permisos de administrador de la organización. | `organization_handle`, `email` |
| `cancel_organization_invitation` | Cancela una invitación de organización pendiente para que su enlace ya no pueda aceptarse. Requiere permisos de administrador de la organización. | `organization_handle`, `email` |
| `list_projects` | Lista los proyectos accesibles con sus handles completos, sistemas de compilación y ramas por defecto. | Ninguno |
| `get_project` | Obtén la visibilidad de un proyecto, su rama por defecto, sistema de compilación, URL del repositorio conectado y programación de precompilación del sandbox. | `account_handle`, `project_handle` |
| `update_project` | Actualiza la rama predeterminada, la visibilidad o `sandbox_prebuild_interval_hours` (6, 24, 168 o 0 para desactivar). Los campos omitidos permanecen sin cambios. Requiere permisos de actualización del proyecto; las precompilaciones programadas de Linux y macOS incurren en cargos de uso de sandbox. | `account_handle`, `project_handle` |
| `connect_project_repository` | Vincula un proyecto a un repositorio de GitHub al que la instalación de la aplicación de GitHub de la cuenta pueda acceder. El proyecto adopta la rama predeterminada del repositorio. Requiere permisos de administrador del proyecto. | `account_handle`, `project_handle`, `repository_full_handle` |
| `disconnect_project_repository` | Elimina el vínculo de un proyecto a su repositorio de GitHub. Requiere permisos de administrador del proyecto. | `account_handle`, `project_handle` |

#### Tokens de cuenta

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_account_tokens` | Lista los metadatos de los tokens de cuenta sin exponer los valores de los tokens. | `account_handle` |
| `get_account_token` | Obtén los metadatos del token de cuenta sin exponer su valor. | `account_handle`, `token_id` |
| `list_project_tokens` | Lista los metadatos de los tokens de proyecto sin exponer los valores de los tokens. | `account_handle`, `project_handle` |

#### Reglas de notificación

Estas herramientas gestionan las reglas de notificación del propio usuario autenticado: cuando ocurre un evento, como una nueva preview, en los proyectos de la regla (o en cualquier proyecto sobre el que puedas recibir notificaciones, si no se lista ninguno) y cumple sus condiciones, ejecuta sus acciones, como una notificación push a los dispositivos de tu app de Tuist. Sin reglas, no recibes notificaciones. Requieren autenticación de usuario, actúan solo sobre tus propias reglas y solo aceptan proyectos de cuentas a las que perteneces. No están disponibles para las páginas del dashboard, porque las reglas abarcan todas tus cuentas.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_notification_events` | Lista los tipos de eventos a los que las reglas pueden suscribirse, cada uno con un JSON Schema para sus condiciones. | Ninguno |
| `list_notification_condition_options` | Sugiere valores de condición para un evento en un proyecto, como las tracks y branches de sus previews recientes. | `event`, `account_handle`, `project_handle` |
| `list_notification_rules` | Lista tus reglas. | Ninguno |
| `create_notification_rule` | Crea una regla a partir de un evento, proyectos y condiciones opcionales, y al menos una acción. | `event`, `actions` |
| `update_notification_rule` | Cambia el estado de habilitación, los proyectos, las condiciones o las acciones de una regla. | `rule_id` |
| `delete_notification_rule` | Elimina una regla. | `rule_id` |

#### Runners de integración continua

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_runner_jobs` | Compara los tiempos de encolado, asignación, inicio y finalización para distinguir los retrasos en la cola de los trabajos lentos. | `account_handle` |
| `get_runner_job` | Obtiene un job de un runner de integración continua, incluyendo si su máquina se quedó sin memoria, qué detuvo y qué cambiar. | `account_handle`, `workflow_job_id` |
| `list_runner_job_steps` | Inspecciona los nombres de los pasos, tiempos y resultados de un trabajo. | `account_handle`, `workflow_job_id` |
| `list_runner_job_metrics` | Inspecciona los eventos de CPU, memoria, disco, red y falta de memoria de un trabajo. | `account_handle`, `workflow_job_id` |
| `list_runner_job_logs` | Lista hasta 500 líneas de log capturadas para un job de un runner de integración continua. | `account_handle`, `workflow_job_id` |
| `start_remote_build` | Compila o testea un proyecto en un commit subido a su repositorio de GitHub conectado en los runners de la cuenta, como `tuist xcodebuild --remote` (`action` `build` o `test`, con `scheme`) y `tuist gradle --remote` (`action` `gradle`, con `arguments`) hacen, y devuelven el trabajo. Una app compilada se convierte en una Preview privada; una compilación de Gradle comparte su APK con la versión más reciente de Tuist. Requiere administración de la cuenta o el scope `account:remote_builds:write`; la compilación no recibe ninguno de los secretos de la cuenta. | `account_handle`, `project_handle`, `action`, `commit_sha` |
| `run_runner_job_command` | Ejecuta un comando bash en la VM de un trabajo de runner reclamado o en ejecución, como el usuario del trabajo, a través de la shell interactiva del trabajo, y devuelve su estado de salida y hasta 64 KiB de salida. Expira tras `timeout_seconds` (predeterminado 30, máximo 120). Se rechaza si una persona tiene un terminal abierto en el trabajo; tras cerrarlo, espera primero hasta 60 segundos a que se reconecte. Se rechazan los builds remotos que reciban los secretos de la cuenta. Requiere un miembro de la cuenta con la sesión iniciada y acceso interactivo al runner; cada llamada queda registrada. | `account_handle`, `workflow_job_id`, `command` |
| `list_runner_workflows` | Lista los rollups de flujos de trabajo de integración continua de una cuenta. | `account_handle` |
| `list_runner_profiles` | Lista los perfiles de runners de integración continua de una cuenta, con la `runs-on` etiqueta de cada uno. | `account_handle` |
| `get_runner_catalog` | Lista las shapes de máquina y versiones de Xcode que puede usar un perfil de runner. | `account_handle` |
| `create_runner_profile` | Crea un perfil de runner con una plataforma, una configuración de máquina y, en macOS, una versión de Xcode o, en Linux, una imagen de cuenta convertida opcional (`account_image_id`). Opcionalmente, configura qué ramas guardan sus volúmenes de caché. Requiere administración de la cuenta o el scope `account:runners:write`. | `account_handle`, `name`, `platform`, `vcpus`, `memory_gb` |
| `update_runner_profile` | Cambia la configuración de máquina, la versión de Xcode, la imagen de cuenta (`null` vuelve a la imagen de runner de Tuist) de un perfil de runner, o qué ramas guardan los cambios en su volumen de caché personalizado. Los campos omitidos mantienen su valor. Requiere administración de la cuenta o el scope `account:runners:write`. | `account_handle`, `profile_name` |
| `delete_runner_profile` | Elimina un perfil de runner tras la confirmación del usuario. Los perfiles predeterminados no se pueden eliminar. Requiere administración de la cuenta o el `account:runners:write` scope. | `account_handle`, `profile_name` |
| `list_account_images` | Lista las imágenes de una cuenta: imágenes OCI ancladas por digest que, una vez convertidas, ejecutan trabajos de perfiles de runners de Linux, sandboxes de Linux y las sesiones de entornos de agentes de Linux que las seleccionan. Requiere administración de la cuenta; acceso anticipado. | `account_handle` |
| `get_account_image` | Obtén una imagen de cuenta, su estado de compilación, una vez convertida su plantilla de sandbox, y `used_by`: los perfiles de runner y entornos de agente que la seleccionan. Requiere administración de cuenta; acceso anticipado. | `account_handle`, `image_id` |
| `register_account_image` | Registra una imagen de docker.io o ghcr.io por etiqueta o digest SHA-256, o un Dockerfile (`dockerfile`, de hasta 64 KiB, sin contexto de compilación) que Tuist compila en una VM aislada en su propio registro. Registrarla no la descarga ni la compila. Requiere administración de la cuenta; acceso anticipado. | `account_handle`, `name` |
| `build_account_image` | Compila una imagen registrada: Tuist compila su Dockerfile, si tiene uno, en una VM aislada y luego la convierte en una plantilla de sandbox. Consulta `get_account_image` periódicamente hasta que se convierta o falle; `build_phase` indica en qué punto está la compilación. Requiere administración de cuenta; acceso anticipado. | `account_handle`, `image_id` |
| `list_account_image_builds` | Las 20 compilaciones más recientes de una imagen, la primera y sus actualizaciones, ordenadas de la más reciente a la más antigua, con su estado y el motivo de sus fallos. Requiere administración de cuenta; acceso anticipado. | `account_handle`, `image_id` |
| `get_account_image_build` | Una compilación, por defecto la más reciente, con los últimos 256 KiB de la salida de la compilación de su Dockerfile, en tiempo real mientras se compila y conservada una vez que termina. Requiere administración de cuenta; acceso anticipado. | `account_handle`, `image_id`, `build_id` opcional |
| `list_account_image_versions` | Lista las fuentes que una imagen ha convertido, de la más nueva a la más antigua, con `current` marcando la que se ejecuta ahora. Requiere administración de la cuenta; acceso anticipado. | `account_handle`, `image_id` |
| `get_account_image_usage` | Trabajos de runner y sandboxes iniciados desde cualquier versión de una imagen por día (UTC), sus totales y cuándo se usó por última vez. Requiere administración de la cuenta; acceso anticipado. | `account_handle`, `image_id`, `days` opcional (de 1 a 90, por defecto 14) |
| `update_account_image` | Compila un nuevo código fuente o Dockerfile para una imagen con el mismo nombre e ID; si no se especifica ninguno, resuelve su etiqueta de nuevo o recompila su Dockerfile. La imagen sigue ejecutando su código fuente actual hasta que el nuevo se convierte, y luego los perfiles y entornos la usan. Consulta `get_account_image` periódicamente hasta que `pending_update` desaparezca o falle. Una imagen que nunca se convirtió toma el nuevo código fuente en su lugar y lo compila. Requiere administración de cuenta; acceso anticipado. | `account_handle`, `image_id` |
| `delete_account_image` | Elimina una imagen de cuenta tras la confirmación del usuario. Se rechaza si se está compilando o si la usa un perfil de runner o un entorno de agente; el error los identifica. Requiere administración de cuenta; acceso anticipado. | `account_handle`, `image_id` |

Las herramientas de volúmenes del runner exponen los mismos datos que el dashboard de Volumes. Las herramientas de lectura
requieren acceso al runner; limpiar requiere administración de la cuenta o el `account:runners:write` scope y confirmación del usuario.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_runner_volumes` | Filtra por nombre y repositorio, ordena y pagina volúmenes. | `account_handle` |
| `get_runner_volume` | Repositorio, plataforma, capacidad, espacio usado y último uso. | `account_handle`, `volume_id` |
| `list_runner_volume_jobs` | Referencias paginadas de trabajos y flujos de trabajo, estado de caché, resultado de acierto y tiempo de montaje. | `account_handle`, `volume_id` |
| `list_runner_job_volumes` | Volúmenes montados por un trabajo. | `account_handle`, `workflow_job_id` |
| `get_runner_volume_analytics` | Series de almacenamiento, ejecuciones de trabajos, tasa de aciertos y tendencias. Opcional `volume_id`, `start` y `end` (ISO 8601); valor predeterminado de siete días, máximo 90. | `account_handle` |
| `delete_runner_volume` | Elimina un volumen y su contenido guardado. Los trabajos en ejecución conservan sus copias privadas, pero no pueden guardarlas; los trabajos posteriores con la misma clave comienzan vacíos. | `account_handle`, `volume_id` |

Las listas aceptan `page` y `page_size` (hasta 100). El inventario de volúmenes también acepta
`name` y `repository` (coincidencias exactas, combinadas con AND), `sort_by` (`volume`, `repository`, `used_space`, `capacity`, `last_used`)
y `sort_order` (`asc`, `desc`). Las mediciones y los resultados de aciertos desconocidos se mantienen
`null`. El estado de caché describe si los cambios del volumen se guardaron, no el éxito del trabajo.

#### Sandboxes

Las herramientas de sandbox exponen los mismos datos y acciones que el panel de Sandboxes, con el mismo acceso que la [API](https://tuist.dev/api/docs): los miembros de la cuenta pueden usar las herramientas en cada sandbox de la cuenta, pero solo aquellos cuyo propio acceso a la caché cubre lo que pueden contener los comandos de un sandbox pueden ejecutar comandos en él o usar sus dispositivos, pantalla y puertos. Los usuarios con acceso de solo lectura no pueden usarlas. La cuenta debe tener los sandboxes habilitados. Las páginas de sandbox del panel de control registran las herramientas de solo lectura.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_sandboxes` | Pagina sandboxes con su estado, configuración y marcas de tiempo. Opcional `search` (texto en el sandbox, ID de sesión de Amp Orb o Anthropic), `status`, `vcpus`, `sort_by` (`created`, `last_active`, `identifier`) y `sort_order`. | `account_handle` |
| `get_sandbox` | Estado, configuración, nodo, archivo y marcas de tiempo de un sandbox. | `account_handle`, `sandbox_id` |
| `expose_sandbox_port` | Obtén una URL HTTPS exclusiva para miembros para un puerto HTTP/WebSocket de un sandbox de macOS, donde el servidor tiene puertos HTTPS configurados. Los espectadores inician sesión con acceso de invitado; copiar la URL no otorga acceso. No inicia la aplicación ni reanuda el sandbox. | `account_handle`, `sandbox_id`, `port` |
| `list_sandbox_ports` | Lista los puertos HTTPS expuestos y sus URL. Requiere acceso de invitado, al igual que exponer un puerto. | `account_handle`, `sandbox_id` |
| `unexpose_sandbox_port` | Revoca la URL y sus permisos del navegador sin detener la aplicación. Los flujos existentes se cierran en 45 segundos. | `account_handle`, `sandbox_id`, `port` |
| `list_prebuilds` | Pagina 30 días de <.localized_link href="/guides/features/sandboxes#ready-macs">prebuilds</.localized_link>, las instantáneas desde las que arrancan los sandboxes de los repositorios, incluidos los fallos. Requiere administración de la cuenta. | `account_handle` |
| `get_prebuild` | Script, repositorio, estado, marcas de tiempo, hash del script, imagen, ID de la instantánea resultante y salida del script retenida. Requiere administración de la cuenta. | `account_handle`, `prebuild_id` |
| `create_prebuild` | Inicia el prebuild de un repositorio ahora, sin importar la antigüedad del último y después de uno fallido. Opcional `platform` (`darwin`, valor predeterminado, o `linux`), `xcode_version` y `os_version`; sin los dos últimos, un prebuild de macOS es del Xcode y el macOS que el repositorio <.localized_link href="/guides/features/sandboxes#repository-toolchain">tiene fijados</.localized_link>. Consulta <.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">Ejecutar prebuilds desde CI</.localized_link>. Requiere un miembro de la cuenta. | `account_handle`, `repository` |
| `list_sandbox_snapshots` | Pagina las <.localized_link href="/guides/features/sandboxes#snapshots">snapshots</.localized_link> de la cuenta, con el sandbox de origen, la plataforma, el estado y la caducidad de cada una. Requiere ser miembro de la cuenta. | `account_handle` |
| `get_sandbox_snapshot` | El sandbox de origen, la plataforma, la imagen, el tamaño del espacio de trabajo, el estado, el tamaño y la caducidad de una snapshot. Requiere ser miembro de la cuenta. | `account_handle`, `snapshot_id` |
| `create_sandbox_snapshot` | Guarda los discos de un sandbox como una instantánea desde la que `create_sandbox` arranca usando `snapshot_id`. Los parámetros `name` y `expires_in_seconds` son opcionales (desde una hora hasta 30 días, una semana por defecto). Un Mac en ejecución se reinicia. Su estado es `saving` hasta que se sube al almacenamiento, y luego pasa a `ready`. Requiere acceso de invitado al sandbox. | `account_handle`, `sandbox_id` |
| `delete_sandbox_snapshot` | Elimina una snapshot. Requiere ser miembro de la cuenta. | `account_handle`, `snapshot_id` |
| `get_sandbox_analytics` | horas de vCPU, sandboxes creados, duraciones de sesión, configuración y tiempo de inicio, y picos de vCPU, memoria y disco frente a los límites de la cuenta, con tendencias. Opcional `start` y `end` (ISO 8601); el valor predeterminado es 30 días, máximo 90. | `account_handle` |
| `get_sandbox_usage` | El costo de los sandboxes en este período de facturación, tal como aparece en la tarjeta de uso de Sandbox del panel: minutos de Mac y horas de vCPU y GiB de Linux, su valor, los créditos de acceso anticipado, de prueba y de minutos gratuitos, el importe facturado, el valor diario y la proyección. Importes en centavos. | `account_handle` |
| `get_sandbox_settings` | Si el límite por miembro para ejecutar sandboxes está activado (`member_limit_enabled`) y su número (`running_sandboxes_per_member`). | `account_handle` |
| `update_sandbox_settings` | Activa o desactiva el límite por miembro y establece su valor, y restringe el acceso dentro de un sandbox a su creador; solo se modifican los campos especificados. Requiere administración de la cuenta. | `account_handle` |
| `create_sandbox` | Arranca un sandbox vacío y devuélvelo una vez que esté en ejecución. Opcional `platform` (`linux` o `darwin`), `xcode_version` (el Xcode exacto de un sandbox de macOS, de entre los que lista la descripción de la herramienta; implica `darwin`), `os_version` (su <.localized_link href="/guides/features/sandboxes#macos-version">versión de macOS</.localized_link>, como `macos-26`; implica `darwin`), `repository` (el github.com de un sandbox de macOS `owner/name`, conectado a uno de los proyectos de la cuenta: el Mac arranca desde su <.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">snapshot listo</.localized_link> cuando un entorno de Linux para Claude Code tiene un script de configuración de macOS, y comienza a arrancar en segundo plano el simulador de iPhone Pro más reciente de la imagen), `template`, `vcpus` con `memory_mb` (Linux: 2x4096, 4x8192 u 8x16384, predeterminado 2x4096; macOS: 8x8192, 8x16384 u 8x24576, predeterminado 8x8192) `workspace_gb`, `snapshot_id` (en su lugar arranca uno de los <.localized_link href="/guides/features/sandboxes#snapshots">snapshots</.localized_link> de la cuenta, lo que fija la plataforma, la imagen y el workspace) y `lifetime_seconds` (cuánto tiempo puede ejecutarse antes de que se cancelen sus comandos en ejecución, y se pause y archive conservando sus archivos: dos horas por defecto, un día como máximo). Su descripción indica al agente que cree uno solo cuando el usuario pida un sandbox, una máquina remota o un simulador en la nube, o cuando la tarea necesite lo que falta en la propia máquina del agente; en caso contrario, debe compilar y testear en esa máquina, buscar el Xcode con el que compila el repositorio (`.xcode-version`, mise, configuración de CI o docs) y pasarlo, ya que otro Xcode no encuentra las cachés y el snapshot del repositorio, leer la guía que incluye el Mac en `/opt/tuist/agent-guide.md` y mostrar la app ejecutándose en el iOS Simulator con las herramientas del simulador a continuación. El Tuist del Mac, o la versión fijada del repositorio si tiene una, <.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">usa la caché de la cuenta</.localized_link> por sí solo. | `account_handle` |
| `list_sandbox_egress_policies` | Muestra las <.localized_link href="/guides/features/sandboxes#egress-policies">políticas de egress</.localized_link> con nombre de la cuenta, la predeterminada primero. Requiere ser miembro de la cuenta. | `account_handle` |
| `get_sandbox_egress_policy` | Obtiene una política de egress por nombre o ID. Requiere ser miembro de la cuenta. | `account_handle`, `policy` |
| `create_sandbox_egress_policy` | Crea una política de egress. El `default` opcional la asigna a los sandboxes de Linux creados con la API, MCP o CLI que no especifiquen ninguna política. Requiere permisos de administración de la cuenta. | `account_handle`, `name`, `egress` |
| `update_sandbox_egress_policy` | Cambia el `name` de una política de egress , `egress` o `default`; solo cambian los campos indicados. Los sandboxes existentes mantienen las reglas que copiaron. Requiere permisos de administración de la cuenta. | `account_handle`, `policy` |
| `delete_sandbox_egress_policy` | Elimina una política de egress. Los sandboxes que la usaban mantienen sus reglas. Requiere permisos de administración de la cuenta. | `account_handle`, `policy` |
| `update_sandbox_egress` | Reemplaza los destinos a los que puede <.localized_link href="/guides/features/sandboxes#egress">acceder</.localized_link> un sandbox de Linux, con una política (`egress_policy`) o sus propias reglas (`egress`; `null` lo abre a internet). Un sandbox en ejecución cambia al instante. Requiere acceso de invitado, como `start_sandbox_command`. | `account_handle`, `sandbox_id` |
| `get_sandbox_egress_log` | Detalla los destinos consultados y las conexiones establecidas por un sandbox con una allowlist de egress, organizados por destino y veredicto. Incluye una allowlist sugerida y los destinos a los que ningún sandbox de la cuenta había accedido antes de la creación de este (`new_destinations`). Parámetro `since` opcional (las últimas 24 horas por defecto, con un máximo de 30 días hacia atrás). Requiere acceso de invitado, al igual que `start_sandbox_command`.. | `account_handle`, `sandbox_id` |
| `pause_sandbox` | Crea un snapshot de un sandbox en ejecución en el disco de su nodo. | `account_handle`, `sandbox_id` |
| `resume_sandbox` | Reanuda un sandbox pausado o archivado. | `account_handle`, `sandbox_id` |
| `extend_sandbox` | Reinicia el tiempo de vida de un sandbox desde ahora, con un `lifetime_seconds` (como máximo un día). Los sandboxes que posee una integración no tienen ninguno. | `account_handle`, `sandbox_id` |
| `archive_sandbox` | Encola el traslado de los discos de un sandbox pausado al almacenamiento de objetos. | `account_handle`, `sandbox_id` |
| `delete_sandbox` | Elimina un sandbox y sus discos, tras la confirmación del usuario. | `account_handle`, `sandbox_id` |
| `start_sandbox_command` | Inicia un comando en un sandbox y devuelve de inmediato su `id`; se ejecuta de forma desacoplada, por lo que las compilaciones y ejecuciones de tests que duren más que una llamada a la herramienta funcionarán correctamente. `command` se ejecuta con `/bin/bash -l` o como un programa con `args`. `cwd` opcional., `env`, `timeout_seconds` (predeterminado: una hora, máximo: seis) y `command_id`, un UUID que eliges para que un inicio repetido devuelva el mismo comando. En un sandbox de miembro, el comando obtiene la CLI de Tuist autenticada en la caché de la cuenta sin más acceso que el del invocador. Requiere acceso de invitado, al igual que los comandos de la API: administradores de la cuenta y miembros cuyo propio acceso a la caché cubre lo que los comandos del sandbox puedan contener (`forbidden` en caso contrario); solo los administradores pueden acceder a un sandbox que sirve a una integración; cada inicio se registra, nunca el comando. | `account_handle`, `sandbox_id`, `command` |
| `read_sandbox_command` | El estado de un comando, su código de salida y las salidas stdout y stderr a partir de `stdout_offset` y `stderr_offset`, esperando hasta `wait_seconds` (predeterminado: 25, máximo: 40) a que haya nueva salida o termine. Devuelve los offsets que arroje cada lectura; `complete` es true una vez que el comando finaliza y se ha leído toda su salida. `max_bytes` opcional por flujo (predeterminado: 32 KiB, máximo: 64 KiB). | `account_handle`, `sandbox_id`, `command_id` |
| `run_sandbox_command` | Ejecuta un comando corto, como `git status` o `xcodebuild -version`, y devuelve su código de salida y los últimos 64 KiB de stdout y stderr una vez que finaliza. Si un comando sigue ejecutándose después de `timeout_seconds` (predeterminado: 30, máximo: 40, menos el tiempo que tardó el sandbox en reanudarse), se cancela y se devuelve con `timed_out: true`; inicia compilaciones con `start_sandbox_command`. Mismos parámetros de entrada, credenciales y acceso que `start_sandbox_command`, sin `command_id`. | `account_handle`, `sandbox_id`, `command` |
| `list_sandbox_commands` | Los 100 comandos más recientes de un sandbox, del más nuevo al más antiguo. Los comandos finalizados se conservan durante siete días. | `account_handle`, `sandbox_id` |
| `cancel_sandbox_command` | Detiene un comando: SIGTERM a su grupo de procesos, SIGKILL después de cinco segundos. | `account_handle`, `sandbox_id`, `command_id` |
| `list_sandbox_devices` | Los dispositivos de un sandbox con sus `id`, `name`, `platform`, `runtime` y `state` (`Booted`, `Shutdown`). Hoy en día son los simuladores de un sandbox de macOS, como iOS; los emuladores de Android aún no son compatibles. | `account_handle`, `sandbox_id` |
| `boot_sandbox_device` | Arranca un dispositivo por nombre o ID y espera hasta 40 segundos; un simulador aparece en la app Simulator. Arrancar un dispositivo ya arrancado se completa con éxito. | `account_handle`, `sandbox_id`, `device` |
| `create_sandbox_device` | Crea un dispositivo de un tipo, como `iPhone 18 Pro`, y arráncalo, esperando hasta 60 segundos. Una copia de uno de los preparados en la imagen arranca en unos 5 segundos. Con `session`, el dispositivo pertenece a esa sesión del agente: cada herramienta de dispositivo que reciba el mismo `session` ve y controla solo los dispositivos de esa sesión. | `account_handle`, `sandbox_id`, `device` |
| `launch_sandbox_app` | Ejecuta una app en el dispositivo arrancado, reiniciándola si ya está en ejecución. Pasa `app_path`, un .app compilado en el sandbox, para instalarlo primero, o `app_id` (en iOS, el bundle ID) de una app instalada. Opcional `device` cuando hay varios iniciados. | `account_handle`, `sandbox_id` |
| `open_sandbox_url` | Abre una página web en el navegador (Safari en iOS) o un deep link de una app en el dispositivo iniciado. Opcional `device`. | `account_handle`, `sandbox_id`, `url` |
| `send_sandbox_device_input` | Envía una entrada al dispositivo iniciado: `tap` en `x`/`y` o en el elemento con un identificador de accesibilidad `id` o `label`, `fill` un campo de texto identificado por `id` o `label`, o en `x`/`y`, con `text`, `swipe` desde `x`/`y` a `end_x`/`end_y`, `type` `text`, pulsa una `key` (un código de uso HID, como 40 para Return) o un `button` (`home`, `lock`, `side-button`, `siri`, `apple-pay`), `pinch` con `scale` (valores mayores a 1 acercan la imagen) alrededor del centro de la pantalla o `x`/`y`, o `rotate` el dispositivo a la `left` o a la `right`. Un tap o fill por `id` o `label` espera hasta `wait_seconds` (5 por defecto) a que haya exactamente un elemento habilitado y rechaza si hay varias coincidencias, un elemento deshabilitado o uno bajo una sheet o el teclado, listándolos. Con `then_describe: true` devuelve `screen`, la pantalla una vez que deja de cambiar: si `changed`, sus `affordances` con el input exacto para cada una (excluyendo lo que cubre una sheet o el teclado, y las teclas del teclado), los elementos `disabled`, el `text` y si el `keyboard` está visible. Las coordenadas se expresan en puntos, no en píxeles de la captura de pantalla. `device` opcional.. | `account_handle`, `sandbox_id`, `input` |
| `get_sandbox_device_ui` | El árbol de accesibilidad del dispositivo iniciado: la etiqueta, el identificador, el valor, el frame en puntos, el rol y el tipo de cada elemento, con sus hijos. `short: true` devuelve solo `screen` (`affordances`, `disabled`, `text`), aproximadamente una décima parte del tamaño. `device` opcional. | `account_handle`, `sandbox_id` |
| `get_sandbox_screenshot` | Devuelve el dispositivo arrancado, o con `target: screen` la pantalla completa del sandbox, como una imagen: un JPEG de como máximo 1600 píxeles en su lado más largo, para que quepa en el contexto del agente. `device` opcional. Para el PNG a tamaño completo en disco, usa `tuist sandbox screenshot`. En los clientes que admiten MCP Apps, muestra la imagen en un marco de dispositivo. | `account_handle`, `sandbox_id` |
| `delete_sandbox_device` | Elimina un dispositivo `create_sandbox_device` creado, por su ID. Los dispositivos propios de la imagen nunca se eliminan. | `account_handle`, `sandbox_id`, `device` |
| `create_simulator` | Crea un simulador de iOS en la nube arrancado de un modelo, como `iPhone 18 Pro`, sin crear un Mac: se ejecuta en un sandbox de macOS de la cuenta, compartido por hasta 4 simuladores de la misma, y se inicia uno nuevo cuando se llenan. Devuelve el `sandbox_id`, `session` y `device_id` para controlarlo con las herramientas de dispositivo anteriores. Un simulador que no se use durante 10 minutos se elimina, y el Mac se elimina junto con su último simulador. Cada simulador cuesta $0.02 por minuto; consulta los <.localized_link href="/guides/features/sandboxes#pricing">precios</.localized_link>. | `account_handle`, `device` |
| `list_simulators` | Los simuladores en la nube de la cuenta, del más nuevo al más antiguo. | `account_handle` |
| `delete_simulator` | Elimina un simulador en la nube por su ID. | `account_handle`, `simulator_id` |
| `install_simulator_app` | Instala una app en un simulador en la nube a partir de `preview_id`, una Preview de uno de los proyectos de la cuenta que puedes leer (su build para el simulador o su APK en un emulador de Android), o a partir de `upload_id`, una app subida a través de la API, y con `launch: true` lánzala. Devuelve el identificador de bundle de la app, que `launch_sandbox_app` toma como `app_id`. | `account_handle`, `simulator_id` |
| `get_simulator_logs` | El log de una app instalada en un simulador en la nube durante los últimos `since_seconds` (predeterminado 60, máximo 600), conservando las líneas más recientes una vez superados los 900 KB aproximadamente. En un emulador de Android, los crashes de la app también aparecen aquí. | `account_handle`, `simulator_id`, `app_id` |
| `list_simulator_crashes` | Los 50 informes de crashes más recientes de apps en un simulador de iOS en la nube, cada uno con el `name` que utiliza `get_simulator_crash`. Un informe aparece unos 15 segundos después del crash. | `account_handle`, `simulator_id` |
| `get_simulator_crash` | Un informe de crash de `list_simulator_crashes`, por su `name`: la excepción y los frames de cada hilo. | `account_handle`, `simulator_id`, `name` |
| `start_simulator_recording` | Inicia la grabación de la pantalla de un simulador en la nube. La grabación se detiene automáticamente después de 5 minutos. | `account_handle`, `simulator_id` |
| `stop_simulator_recording` | Detiene la grabación y devuelve una `url` para descargar el MP4, válida durante una hora. | `account_handle`, `simulator_id` |
| `open_simulator_view` | Abre una vista en vivo de un simulador en la nube para un programa que se lo muestra a un usuario: una URL de WebSocket que transmite la pantalla en H.264 y recibe toques, teclas y texto, con los tokens para conectarse, y `dashboard_url`, la página del panel del simulador, que un usuario con sesión iniciada en Tuist abre para verlo y usarlo en el navegador, junto con su actividad: qué hicieron los agentes y las personas con él a través de estas herramientas, la API, la CLI y la página, quién y cuándo. Mantener la vista abierta evita que el simulador se elimine por inactividad; la vista se detiene 5 minutos después de que el último espectador la abandone. | `account_handle`, `simulator_id` |
| `open_sandbox_view` | Abre una vista en vivo de la pantalla completa de un sandbox de macOS para un programa que se la muestra a un usuario: una URL de WebSocket que transmite la pantalla en H.264 y recibe entradas de ratón, scroll, teclas, texto y pegado, junto con los tokens de conexión, y `dashboard_url`, la pestaña Screen de la página del sandbox, que un usuario con la sesión iniciada en Tuist usa para ver y controlarlo desde el navegador. Al abrirla, se reanuda un sandbox en pausa; la vista se cierra 5 minutos después de que el último espectador la abandone. Requiere acceso de invitado, al igual que `start_sandbox_command`. Acceso anticipado. | `account_handle`, `sandbox_id` |
| `set_simulator_location` | Establece la ubicación GPS de un simulador en la nube: una `latitude` fija/`longitude`, una `route` de al menos dos puntos seguida a `speed_mps` (20 por defecto), un `scenario` (`city_run`, `city_bicycle_ride`, `freeway_drive`), o `clear`. | `account_handle`, `simulator_id` |
| `push_simulator_notification` | Envía una notificación push a una app instalada: `payload` es un payload de APNs con un objeto `aps`, de hasta 4096 bytes en JSON. La app debe haber solicitado permiso para notificaciones. | `account_handle`, `simulator_id`, `app_id`, `payload` |
| `update_simulator_settings` | Cambia la `appearance` de un simulador en la nube (`light`, `dark`), `increase_contrast` y el `content_size` de Dynamic Type, y devuelve los tres. | `account_handle`, `simulator_id` |
| `set_simulator_status_bar` | Sobrescribe el `time` de la barra de estado, `operator_name`, batería, Wi-Fi, red móvil y `data_network`, como 9:41 y barras completas para capturas de pantalla, o `clear` para borrar las anulaciones. | `account_handle`, `simulator_id` |
| `get_simulator_clipboard` | El texto del portapapeles de un simulador en la nube, cortado a partir de unos 900 KB. | `account_handle`, `simulator_id` |
| `set_simulator_clipboard` | Pon `text` en el portapapeles de un simulador en la nube, para pegarlo en una app. | `account_handle`, `simulator_id`, `text` |
| `set_simulator_privacy` | `grant`, `revoke` o `reset` el acceso de una app a un `service` protegido por la privacidad, como `photos` o `location`, de modo que nunca muestre su aviso de permisos. Otorgar y revocar requieren `app_id`. | `account_handle`, `simulator_id`, `action`, `service` |
| `list_simulator_apps` | Las apps instaladas en un simulador en la nube, incluyendo el nombre, la versión y los esquemas de URL que utilizan sus deep links. | `account_handle`, `simulator_id` |

Las herramientas de dispositivo ejecutan comandos fijos en el sandbox; las herramientas de comando ejecutan los comandos que les pases, tal como lo hace `tuist sandbox exec`, pero no pueden acceder a archivos locales: un sandbox creado para un `repository` contiene su rama predeterminada, y los cambios locales llegan a él a través de `tuist sandbox sync`. Las herramientas de dispositivo responden con `devices_unsupported` en un sandbox de Linux, `device_not_booted` hasta que se inicie un dispositivo, `device_not_found` para un nombre o ID que el sandbox no tenga, y `app_not_found` si falta un `app_path` o la aplicación no está instalada. La entrada y el árbol de accesibilidad responden con `element_not_found` cuando no aparece ningún elemento con el `id` o `label` en un plazo de 5 segundos, `invalid_input` cuando a la entrada le falta lo necesario, e `input_unavailable` en un sandbox creado a partir de una imagen anterior a estas funcionalidades. `delete_sandbox_device` responde con `device_not_deletable` para un dispositivo que venía incluido en la imagen.

El error de una herramienta del sandbox comienza con un código estable en su propia línea, como `code: fleet_busy`, seguido de lo que hay que hacer; los códigos que incluyen una espera añaden un `retry_after_seconds:` línea. La API envía la misma `code` en su cuerpo de error. Cuando todos los hosts están ocupados, `create_sandbox` espera hasta 25 segundos a que uno esté disponible antes de responder `fleet_busy`.

Los Prebuilds también están disponibles en Sandboxes → Prebuilds y a través de `tuist sandbox prebuilds list` y `tuist sandbox prebuilds show <prebuild-id>` (`--account <account>` y `--json` son compatibles). Las respuestas detalladas conservan hasta el último 1 MiB de stdout y stderr, con `logs_truncated` cuando se limita y `logs_available` para distinguir la salida no disponible de un log vacío. El historial de Prebuilds sobrevive a la eliminación del builder y la snapshot resultante. Comienza con los prebuilds recién solicitados; la salida de los builders eliminados anteriormente no se puede recuperar. La salida del script puede contener cualquier cosa que imprima el script del repositorio, así que trátala como contenido controlado por el repositorio y evita imprimir secretos en los scripts de prebuild. Los Prebuilds usan los precios normales de computación de sandboxes; el acceso anticipado cubre actualmente ese cargo.

`logs_complete` indica si Tuist recopiló la salida hasta el final del comando. Es falso mientras se ejecuta el script y cuando un builder se vuelve inalcanzable antes de la recopilación final; cualquier salida ya recopilada sigue siendo legible. Con `logs_truncated`, una recopilación completa contiene solo la cola retenida, no el log original completo.

#### Workspaces de Amp

Estas herramientas gestionan las <.localized_link href="/guides/server/authentication#amp-orbs">conexiones de workspaces de Amp</.localized_link> que permiten a los orbs iniciar sesión en Tuist sin un token. Usan el mismo permiso exclusivo de administrador que la página de Integraciones del dashboard. Un agente en un orb puede leer sus propios IDs desde `$AMP_WORKSPACE_ID` y `$AMP_PROJECT_ID`. Cada orb que admite una conexión obtiene acceso de CI a todos los proyectos de la cuenta, por lo que los agentes deben confirmar con el usuario antes de conectarse.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_amp_workspace_connections` | Enumera los workspaces de Amp conectados de la cuenta y el proyecto al que está limitado cada uno, si corresponde. | `account_handle` |
| `connect_amp_workspace` | Conecta un workspace de Amp. Opcional `project_id` limita el inicio de sesión a los orbs de un proyecto de Amp. | `account_handle`, `workspace_id` |
| `disconnect_amp_workspace` | Desconecta un workspace. Las sesiones que sus orbs ya tienen siguen siendo válidas hasta que caduquen. | `account_handle`, `connection_id` |

#### Entornos de Claude

Estas herramientas conectan los entornos autoalojados de Claude Managed Agents para que sus sesiones se ejecuten en sandboxes de Tuist, tal como lo hace Settings → Integrations → Claude. Requieren administración de la cuenta y sandboxes habilitados. Un agente puede crear el entorno con la API de Anthropic, pero solo la Claude Console genera su clave de entorno, por lo que el agente se la pide al usuario. Tuist inicia sesiones con una clave de API de Anthropic o con federación de identidad de carga de trabajo, y obtiene el entorno con esa credencial antes de guardarlo. La configuración del lado de Anthropic usa las propias credenciales de Anthropic del usuario; Tuist nunca las recibe. Las claves pasan por el cliente y el modelo, así que proporciónalas solo de forma explícita.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_claude_environments` | Enumera los entornos conectados y la credencial que usa cada uno, además de la URL del emisor y el prefijo del sujeto en los que una regla de federación debe confiar. | `account_handle` |
| `connect_claude_environment` | Conecta un entorno con `api_key`, o con `organization_id`, `workspace_id`, `service_account_id` y `federation_rule_id`. Opcional `platform`, `vcpus` y `memory_mb` definen la configuración del sandbox, y en Linux `account_image_id` inicia sesiones desde una de las imágenes convertidas de la cuenta. | `account_handle`, `environment_id`, `environment_key` |
| `set_agent_environment_image` | Elige la imagen de cuenta convertida (`account_image_id`) con la que arranca un entorno Linux de Claude, Claude Code o Gemini para sus nuevas sesiones, o null para la plantilla por defecto. Requiere permiso para gestionar integraciones de agentes; acceso anticipado. | `account_handle`, `environment_id`, `account_image_id` |

#### Devin

Estas herramientas conectan una organización de Devin, para que sus sesiones se ejecuten en sandboxes de Tuist, tal como lo hace Settings → Integrations → Devin. Requieren administración de la cuenta y que la integración de Devin esté habilitada para la cuenta. Un administrador de Devin crea el token de usuario de servicio, por lo que el agente pide al usuario que cree uno con el permiso de Outposts en Settings → Service users de Devin. Tuist comprueba el token, crea los outposts `tuist-linux` y `tuist-macos` si faltan, y almacena el token cifrado. El token pasa por el cliente y el modelo, así que proporciónalo solo de forma explícita.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `get_devin_integration` | Muestra los outposts conectados, el límite de sesiones, la versión de Xcode y el último error, o null cuando Devin nunca se ha conectado. | `account_handle` |
| `connect_devin` | Conecta Devin con un token de usuario de servicio (`cog_...`). `xcode_version` y `max_sessions` opcionales (1-100, por defecto 10). Conectar de nuevo reemplaza el token. | `account_handle`, `api_token` |
| `disconnect_devin` | Olvida el token y deja de servir los outposts. Las sesiones en ejecución pierden sus sandboxes. | `account_handle` |

#### IA de la organización

Estas herramientas gestionan los modelos que usan las tareas de IA del lado del servidor de una organización, al igual que Settings → AI, y comparten sus reglas: solo administradores de la organización y solo para organizaciones con configuración de IA. Cada tarea, como `pulse_grouping` o `pulse_explanation`, usa su ruta de tarea cuando tiene una y, de lo contrario, el modelo predeterminado; sin ninguno de los dos, no envía solicitudes. Cada herramienta devuelve la configuración completa, incluido el modelo actual de cada tarea y si proviene de su ruta, del predeterminado o de nada. Añadir o editar un proveedor requiere una clave de API, por lo que se hace en el dashboard o en la API REST (`/api/accounts/{handle}/ai`), no a través de estas herramientas.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `get_organization_ai_configuration` | Lee proveedores (sin claves), modelos, el modelo predeterminado, las rutas de tareas y el modelo actual de cada tarea. | `account_handle` |
| `save_organization_ai_model` | Añade un modelo (`name`, `provider_id`, `upstream_model_id`), o actualiza uno mediante `id`. | `account_handle` |
| `remove_organization_ai_model` | Elimina un modelo y sus rutas de tareas. | `account_handle`, `model_id` |
| `set_organization_ai_default_model` | Selecciona el modelo predeterminado o bórralo con null. | `account_handle`, `model_id` |
| `save_organization_ai_task_route` | Enruta un `task` a un `model_id`, o actualiza una ruta mediante `id`. Una tarea tiene como máximo una ruta. | `account_handle` |
| `remove_organization_ai_task_route` | Elimina una ruta para que la tarea vuelva a usar el modelo predeterminado. | `account_handle`, `route_id` |
| `remove_organization_ai_provider` | Elimina un proveedor con su clave, modelos y sus rutas; desvincula una organización de Claude vinculada. | `account_handle`, `provider_id` |

#### Webhooks

Las herramientas de webhooks usan el mismo permiso exclusivo de administrador que el panel. Los intentos de entrega contienen los datos de solicitud y respuesta registrados para el endpoint, pero nunca el secreto de firma del endpoint.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_webhook_endpoints` | Lista los endpoints de webhook de una cuenta. | `account_handle` |
| `get_webhook_endpoint` | Obtén un endpoint de webhook. | `account_handle`, `webhook_endpoint_id` |
| `list_webhook_delivery_attempts` | Lista los intentos de entrega de un endpoint. | `account_handle`, `webhook_endpoint_id` |
| `get_webhook_delivery_attempt` | Obtén un intento de entrega. | `account_handle`, `webhook_endpoint_id`, `delivery_attempt_id` |
| `create_webhook_endpoint` | Crea un endpoint. Proporciona `signing_secret` (al menos 32 caracteres) para firmar con un secreto que el invocador ya posee; de lo contrario, Tuist genera uno que la herramienta nunca devuelve. | `account_handle`, `name`, `url`, `event_types` |
| `update_webhook_endpoint` | Cambia el nombre, la URL o los eventos de un endpoint. | `account_handle`, `webhook_endpoint_id` |
| `delete_webhook_endpoint` | Elimina un endpoint y su historial de entregas. | `account_handle`, `webhook_endpoint_id` |

#### Lanzamientos de builds

| Herramienta | Descripción | Parámetros obligatorios |
| --- | --- | --- |
| `record_build_release` | Registra qué build existente se entregó como versión. Opcional: `channel` (por defecto es `production`) y `released_at` (marca de tiempo ISO 8601). Requiere permiso para crear builds. | `account_handle`, `project_handle`, `build_id`, `version` |
| `list_build_releases` | Lista los lanzamientos de un proyecto del que puedes leer builds. Filtra por `channel`, `build_id` o `version`. Las páginas empiezan en `page: 1` y contienen hasta 50 lanzamientos. | `account_handle`, `project_handle` |

Cada lanzamiento incluye `build_id`, `build_system`, `version`, `channel` y `released_at`. Cuando `has_more` es true, incrementa `page` y mantén los mismos filtros para obtener la siguiente página de `releases`.

#### Compilaciones de Xcode

Las herramientas de detalle de compilación para Xcode, Gradle, Bazel, Mix y Cargo exponen la `custom_metadata: {tags, values}` forma, incluyendo las observaciones de infraestructura cuando se reportan. Los valores siguen siendo cadenas y las claves desconocidas se conservan. Por ejemplo, `tuist.cpu.available_processors` describe los procesadores lógicos disponibles en tiempo de ejecución, mientras que `tuist.gradle.max_workers` es un límite de trabajadores de Gradle y `tuist.jvm.max_heap_bytes` es un límite de heap de la JVM, no memoria del host. Estas son observaciones de cliente no confiables, no identidades de runner verificadas. Las observaciones ausentes siguen ausentes; los logs importados y los clientes antiguos pueden no tener metadatos de infraestructura. Los metadatos de Struo esperan una actualización coordinada de cliente y protocolo.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_xcode_builds` | Lista las ejecuciones de compilación de Xcode de un proyecto. | `account_handle`, `project_handle` |
| `get_xcode_build` | Obtén información detallada sobre una ejecución de compilación específica de Xcode, incluyendo una URL de descarga temporal para el archivo que contiene el `.xcactivitylog` sin procesar. En los clientes que admiten MCP Apps, muestra una tarjeta con la duración de la compilación, el resumen de caché y los primeros errores y advertencias. | `build_run_id` |
| `list_xcode_build_targets` | Lista los targets de compilación de una ejecución de compilación de Xcode específica. | `build_run_id` |
| `list_xcode_build_files` | Lista los archivos por duración de compilación en milisegundos, mostrando primero los más lentos por defecto. | `build_run_id` |
| `list_xcode_build_steps` | Lista los pasos de compilación registrados con sus tiempos y resultados, sin el texto de los logs. | `build_run_id` |
| `get_xcode_build_step` | Obtén un paso de compilación registrado, incluyendo su log y su flag de truncamiento. | `build_run_id`, `step_id` |
| `list_xcode_build_issues` | Lista los problemas de compilación (advertencias y errores) de una ejecución de compilación específica. | `build_run_id` |
| `list_xcode_build_cache_tasks` | Inspecciona los aciertos y fallos de caché de compilación, los tiempos de lectura y escritura en milisegundos y los ID de nodo CAS para una compilación. | `build_run_id` |
| `list_xcode_build_cas_outputs` | Lista [almacenamiento direccionable por contenido](https://en.wikipedia.org/wiki/Content-addressable_storage) salidas para una ejecución de compilación de Xcode específica. | `build_run_id` |

`list_xcode_build_steps` devuelve páginas de 20 pasos por defecto (máximo 100 mediante `page_size`), con `page` y `pagination_metadata` para la navegación. Usa `search` para coincidir con títulos, proyectos o targets, o filtrar por valores exactos de `project`, `target`, `category` ), y `swiftCompilation`o `status` (`success` o `failure`para los más lentos primero (por defecto) u `duration_ms` para un orden cronológico. Los ID de paso rompen los empates y se devuelven como cadenas decimales para preservar su precisión completa de 64 bits. Los ID tienen el alcance de una compilación y no deben compararse entre compilaciones. `start_ms` Opcional

y `start_ms` y `end_ms` . Pasa el paso devuelto `build_run_id`sin cambios como `id` para recuperar su registro. Los registros conservan hasta 64 KiB por paso, con `step_id` indicando la salida omitida. `log_truncated` Los pasos se recopilan por defecto cuando se procesan las compilaciones de Xcode. Los datos de los pasos registrados se conservan durante 90 días. La respuesta de la lista incluye

cuando existen pasos registrados, incluso si los filtros no coinciden con ninguno; `availability`: `available` cuando la compilación aún se está procesando y no tiene pasos todavía; o `processing` cuando no se registraron pasos o han expirado. `unavailable` Las mismas operaciones están disponibles a través de la API HTTP en

y `GET /api/projects/{account_handle}/{project_handle}/xcode/builds/{build_id}/steps` y `GET /api/projects/{account_handle}/{project_handle}/xcode/builds/{build_id}/steps/{step_id}`Compilaciones de Gradle

#### Herramienta

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `get_gradle_integration_guide` | Ninguno | Ninguno |
| `list_gradle_builds` | parámetro. `tag` Obtén metadatos de la compilación, recuentos de tareas y caché, y | `account_handle`, `project_handle` |
| `get_gradle_build` | : el mensaje de fallo de cada tarea y paso de configuración fallidos. `failures`Enumera los resultados de las tareas, la identidad de la compilación compuesta, la capacidad de caché, el estado incremental y los mensajes de fallo. | `build_run_id` |
| `list_gradle_build_tasks` | Enumera las tareas cacheables (aciertos y fallos de caché) para una ejecución de compilación de Xcode específica. | `build_run_id` |
| `list_gradle_build_steps` | Lista tareas cronometradas, configuración y transformaciones, con búsqueda, metadatos y filtros de tiempo superpuestos. | `build_run_id` |
| `get_gradle_build_step` | Inspecciona los metadatos de los pasos registrados por ID opaco; el de una tarea fallida o de un paso de configuración `log` es su mensaje de fallo. | `build_run_id`, `step_id` |

Las listas de pasos de Gradle y Bazel muestran por defecto 20 resultados (máximo 100), admiten `search`, exactos `project`, `target`, `category` y `status`, superpuestos `start_ms` / `end_ms` filtros (fin exclusivo), y `duration_ms` o `start_ms` ordenación. Pasa los ID devueltos sin cambios; están limitados a su build. Las listas exponen `time_origin` y `coverage`. Los informes antiguos de Gradle usan `first_recorded_timestamp` porque no se subió el inicio del build. Los perfiles de Bazel exponen todos los intervalos registrados con `trace_profile` cobertura y `profile_start` como origen de tiempo. Los builds antiguos recurren a los resúmenes BEP retenidos. Los registros de origen expiran después de 90 días. Los detalles de Bazel incluyen registros de acciones sanitizados cuando se publican. Los detalles de Gradle de una tarea fallida o un paso de configuración incluyen el mensaje de fallo que el plugin de Tuist para Gradle reportó como `log`: el mensaje de excepción y su cadena de causas tal como los imprime la consola de Gradle, sin trazas de pila ni salida de la tarea, con las rutas dentro del proyecto convertidas a relativas y las credenciales y otras rutas locales ocultas, como máximo 16 KiB por paso y 32 pasos fallidos por build. Otros pasos de Gradle, builds reportados por versiones antiguas del plugin y reportes sin credenciales tienen un `log`. Los pasos de configuración reportan `failure` cuando fallaron y `unknown` en caso contrario. El `compare_builds` prompt usa esta cobertura para distinguir trazas completas de Bazel de los resúmenes retenidos y dirige a los agentes a los detalles del paso para consultar los resultados y registros de las acciones antes de revisar la salida general de la invocación.

Las herramientas de paso único `get_gradle_build_step` y `get_bazel_build_step` recuperan un paso por ID y no aceptan filtros de tiempo; usa las herramientas de lista correspondientes para filtrar pasos por rango de tiempo.

Los ID de paso de Bazel devueltos desde resúmenes retenidos siguen siendo legibles si llega un perfil completo entre el listado y la obtención de un paso. Un perfil indexado cuyos datos de paso han expirado se reporta como no disponible. Las listas de pasos de Gradle incluyen operaciones en caché y omitidas de duración cero.

#### Invocaciones de Bazel

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `get_bazel_integration_guide` | Devuelve la autenticación, la configuración del proyecto, la configuración de Bazel y el flujo de trabajo de verificación. | Ninguno |
| `list_bazel_invocations` | Lista [Bazel Build Event Protocol](https://bazel.build/remote/bep) invocaciones de la más reciente a la más antigua, con métricas de build, una línea de tiempo de ejecución acotada, diagnósticos de ruta crítica y totales correlacionados de caché remota para un proyecto. Filtra por `status`, `git_branch`, `git_commit_sha`, `is_ci` y `command`. | `account_handle`, `project_handle` |
| `get_bazel_invocation` | Obtén una invocación de Bazel completada con métricas de build, una línea de tiempo de ejecución acotada, diagnósticos de ruta crítica y totales correlacionados de caché remota. | `account_handle`, `project_handle`, `invocation_id` |
| `list_bazel_build_steps` | Lista los intervalos de perfil de Bazel registrados, con filtros y cobertura explícita. | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_build_step` | Inspecciona un paso de Bazel registrado, su resultado de acción publicado y su registro sanitizado. | `account_handle`, `project_handle`, `invocation_id`, `step_id` |
| `list_bazel_remote_actions` | Lista las acciones que ejecutó la ejecución remota de Tuist para una invocación, con mnemónico, objetivo, digest de la acción, código de salida, ruta de ejecución y tiempos de fase. Opcional `sort_by` (`duration` o `queued_at`), `failed` y `mnemonic` filtros. | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_remote_action` | Obtén el argv, el entorno (valores con aspecto de secreto ocultos), la plataforma, el directorio de trabajo, las rutas de salida, el worker, el código de salida, los primeros 16 KiB de stdout y stderr, y el compilador `errors` reconocido en stderr, los tiempos de fase y el digest de la acción. | `account_handle`, `project_handle`, `invocation_id`, `action_id` |
| `get_bazel_remote_action_log` | Lee hasta 64 KiB del stdout o stderr de una acción remota por desplazamiento de bytes, el final del flujo por defecto. Los flujos largos se copian enteros, o conservan sus primeros 16 KiB y los últimos 16 MiB cuando son más largos; `recorded` enumera los rangos disponibles. | `account_handle`, `project_handle`, `invocation_id`, `action_id`, `stream` |
| `list_bazel_invocation_logs` | Enumera los logs sanitizados capturados para una invocación de Bazel en orden de ejecución: la cola acotada de la salida de progreso de Bazel y `test.log` artefactos. Opcional `stream` (`stdout` o `stderr`), `source` (`progress` o `test_log`), `target_label` y `errors` los filtros acotan los resultados. | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_invocation_log` | Obtén un fragmento de log sanitizado capturado para una invocación de Bazel. | `account_handle`, `project_handle`, `invocation_id`, `invocation_log_id` |
| `list_bazel_cache_events` | Enumera las observaciones sin procesar de la caché remota de Bazel con su operación, endpoint y hora de observación, opcionalmente acotadas a una invocación, resultado u operación. | `account_handle`, `project_handle` |
| `get_bazel_cache_event` | Obtén una observación sin procesar de la caché remota de Bazel. | `account_handle`, `project_handle`, `cache_event_id` |

#### Ejecución remota

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `get_remote_execution_activity` | Enumera las invocaciones de Bazel en ejecución del proyecto y sus acciones remotas en ejecución y en cola en este momento, con la invocación, el mnemónico, el target, el digest de la acción, el tamaño de la máquina y cuándo entró en ese estado de cada acción. Las acciones que el execution gateway ejecuta en una VM que preparó con antelación no se enumeran hasta que terminan. | `account_handle`, `project_handle` |
| `get_remote_execution_usage` | Obtén las ejecuciones remotas del proyecto y el tiempo de ejecución medido a lo largo de `[from, to)`, en total, por tamaño de máquina, por modo de envío y por hora, día o mes. El periodo por defecto son los últimos 30 días y abarca como máximo 366. | `account_handle`, `project_handle` |

`list_bazel_invocations` los filtros son coincidencias exactas, y las invocaciones que terminan en el mismo segundo se ordenan por ID de invocación. Para encontrar la última invocación fallida en una rama, llámalo con `status: "failure"`, `git_branch` y `page_size: 1`. El endpoint REST `GET /api/projects/{account_handle}/{project_handle}/bazel/invocations` acepta los mismos filtros.

Establece `remote_execution: true` en `list_bazel_build_steps` para devolver solo acciones con tiempos de fase del servidor asociados de forma segura a partir de perfiles indexados. Las respuestas de lista y detalle exponen campos opcionales que pueden ser nulos `remote_queue_ms`, `remote_input_fetch_ms`, `remote_execution_ms` y `remote_output_upload_ms`. Los valores suman las fases registradas, incluidos los reintentos dentro de la acción; los valores ausentes o nulos significan que no están disponibles, no que son cero. Son observaciones de perfil, no uso facturable ni prueba de ejecución reciente, ya que los resultados del servidor en caché pueden llevar metadatos de ejecución. Las subidas del cliente se excluyen. Los perfiles antiguos o ambiguos pueden no devolver acciones coincidentes incluso cuando se produjo trabajo remoto. El endpoint REST de step acepta el mismo `remote_execution=true` filtro. La pestaña de ejecución remota del dashboard usa la misma consulta y una retención de 90 días.

Los logs de tests llevan el `target_label` y el intento `status` del resultado del test del que provienen, por lo que `target_label: "//foo:bar_test"` devuelve solo los logs de tests de ese target. `errors: true` devuelve los logs de tests de los intentos fallidos y los fragmentos de progreso de stderr que contienen una línea con la que el reporter de Bazel empieza `ERROR:`, `FAIL:` o `TIMEOUT:`. La salida de progreso no se atribuye a targets, y los logs escritos antes de que se registrara la atribución tienen campos vacíos. Las acciones fallidas y su propia salida están disponibles por target desde `list_bazel_build_steps`, y los fallos por caso de test desde las herramientas de ejecución de tests.

#### Compilaciones de Cargo

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_cargo_builds` | Lista las compilaciones de Cargo de un proyecto, de la más nueva a la más antigua. Filtrar por `git_branch`, `status`, `is_ci`, o `command`. Los resultados de la ejecución de tests de Cargo están disponibles a través de las herramientas de tests, no en este listado de compilaciones. | `account_handle`, `project_handle` |
| `get_cargo_build` | Obtén metadatos de compilación, contadores de caché agregados y hasta 500 tareas del compilador registradas con diagnósticos. `compilations_truncated` indica tareas omitidas; los diagnósticos cubren solo las tareas devueltas. | `account_handle`, `project_handle`, `build_id` |

Establece `include_cache_inspection: true` en `get_cargo_build` para recuperar decisiones de tareas validadas y operaciones CAS, limitado a 4 MB. Por defecto, y cuando faltan registros o son inválidos, `cache_inspection` es null. Respeta su captura parcial `truncated` indicador; las transferencias no establecen el origen local o remoto de cada acierto de tarea. El endpoint de detalles HTTP acepta el mismo parámetro de consulta.

#### Compilaciones de Mix

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_mix_builds` | Lista las compilaciones de Mix (Elixir) de un proyecto, de la más nueva a la más antigua, incluyendo metadatos personalizados. Filtrar por `git_branch`, `status`, `is_ci`, o `mix_env`. | `account_handle`, `project_handle` |
| `get_mix_build` | Obtén metadatos de compilación, recuentos de diagnósticos y el resumen de la caché de dependencias. | `account_handle`, `project_handle`, `build_id` |

#### Trazas de compilación

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `get_build_trace` | Obtén un enlace de descarga para la línea de tiempo de una compilación de Xcode, Gradle, Bazel o Mix como un archivo de traza que puedes abrir en [Perfetto](https://ui.perfetto.dev). El resultado también incluye los pasos más largos, que los clientes que admiten MCP Apps dibujan como una línea de tiempo. | `account_handle`, `project_handle`, `build_id` |
| `get_build_analytics` | Obtén la duración de las compilaciones de un proyecto por día con los percentiles p50, p90 y p99, y la media, para proyectos de Xcode, Gradle y Mix, con el cambio de cada cifra respecto al periodo anterior, y el recuento de compilaciones, compilaciones fallidas y tasa de éxito con sus tendencias. En los clientes que admiten MCP Apps, muestra una tarjeta con esas cifras y sus gráficos, donde puedes alternar entre 7, 30 y 90 días. | `account_handle`, `project_handle`, `period` opcional, `environment` |

`build_id` es el ID de ejecución de la compilación (el ID de invocación para Bazel) o la URL del dashboard de la compilación. El `trace_url` devuelve un [Chrome Trace Event](https://docs.google.com/document/d/1CvAClvFfyA5R-PhYUmn5OOQtYMH4h6I0nSsKchNAySU) JSON. Cualquier persona que tenga el enlace puede descargar la traza de esa compilación sin otras credenciales hasta `expires_at`, una hora después de la llamada. Los agentes pueden descargarlo con `curl`, pasártelo para abrirlo en Perfetto, o consultarlo con la `trace_processor`. La traza contiene los pasos registrados empaquetados en carriles por paralelismo, una pista que abarca toda la compilación y contadores de CPU y memoria cuando la compilación registró métricas de la máquina. Contiene los mismos datos que las herramientas de pasos anteriores, sin logs. El dashboard ofrece el mismo archivo desde la pestaña Timeline de cada compilación.

#### Ejecuciones de Struo

<a id="once-runs"></a>

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_once_runs` | Lista las ejecuciones de Struo de un proyecto, de la más nueva a la más antigua. Filtrar por `kind` (`build`, `test`, o `generic`), `status`, `is_ci`, o `git_branch`. Las ejecuciones que no han finalizado tienen el estado `in_progress`. | `account_handle`, `project_handle` |
| `get_once_run` | Obtén una ejecución con sus totales de acciones, resumen de caché y, para las ejecuciones de tests, los totales de tests. | `account_handle`, `project_handle`, `run_id` |

Los ID de ejecución de Cargo build, Mix build y Struo son únicos dentro de un proyecto. Las mismas lecturas están disponibles a través de la API HTTP en `GET /api/projects/{account_handle}/{project_handle}/cargo/builds`, `.../mix/builds`, y `.../once/runs`, cada uno con un endpoint de detalle para un ID.

#### Snapshots de dependencias {#build-dependencies}

Un snapshot de dependencias registra los paquetes y versiones que reportó un build. Puedes buscar el snapshot por el ID del build sin necesidad de clonar el repositorio.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_dependencies` | Lista las entradas en el snapshot de dependencias de un build. Cada entrada incluye `scope`, `namespace`, `name`, `version`, y `revision`. | `account_handle`, `project_handle`, `build_id` |

La herramienta usa el sistema de compilación del proyecto por defecto. Pasa el ID de build nativo, el ID de invocación de Bazel o el ID de ejecución de Struo sin modificar como una cadena. La herramienta requiere acceso de lectura de builds al proyecto.

`status` describe el snapshot completo: `complete`, `partial` o `not_reported`. Una lista vacía con `not_reported` significa que Tuist no recibió ningún snapshot. El build aún puede tener dependencias. Cada página contiene hasta 50 entradas. La `page` opcional empieza en 1 y acepta valores hasta 100000. Si `has_more` es true, solicita la página siguiente.

Puedes leer el mismo snapshot desde la CLI o la API REST. Por ejemplo, para buscar un build de Gradle:

```sh
tuist dependencies list "$BUILD_ID" --project acme/mobile --json

curl -G -H "Authorization: Bearer $TUIST_TOKEN" \
  --data-urlencode "build_id=$BUILD_ID" \
  "https://tuist.dev/api/projects/acme/mobile/dependencies"
```

La CLI, la API REST y MCP usan el sistema de compilación configurado del proyecto. En un checkout con un handle de proyecto configurado, también puedes omitir `--project`.

| Sistema de compilación | Qué incluye el snapshot |
| --- | --- |
| Xcode | Pines de SwiftPM en `Package.resolved` para el espacio de trabajo, proyecto o dependencias de Tuist. |
| Gradle | Componentes de Maven observados en las configuraciones que Gradle resolvió. Un build en caché que omita la resolución puede no tener snapshot. |
| Mix | Dependencias de Hex y Git en el grafo de dependencias en caché para el entorno y target actuales. |
| Cargo | Paquetes externos en `Cargo.lock`, incluyendo paquetes que el build actual podría no compilar. |
| Bazel | Entradas de Bzlmod en `MODULE.bazel.lock` después de `tuist bazel test` con cuarentena y reportes de eventos de build gestionados y autenticados. La invocación ya debe ser visible para Tuist. Los comandos simples de `bazel` no suben un snapshot. |
| Struo | Alcances de dependencias reportados por un cliente de Struo que admite snapshots de dependencias. |

Los snapshots de Xcode, Gradle, Mix, Cargo y Bazel siempre son `partial`. Un lockfile muestra lo que el gestor de paquetes resolvió, no lo que se incluyó en el binario. Cada uno de estos snapshots contiene como máximo 5000 entradas y 1 MiB de JSON.

Estos clientes envían el build por separado. Suben un snapshot solo si el endpoint autenticado del proyecto `GET /api/projects/{account}/{project}/dependencies/capabilities` anuncia la versión 1. Los servidores antiguos aún reciben el build. En un servidor actualizado, los builds de clientes sin un colector devuelven `not_reported`.

#### Tareas, acciones, módulos y archivos

Estas herramientas con ámbito de proyecto inspeccionan las identidades de compilación persistentes entre ejecuciones. Empieza con `list_build_entities`, luego pasa un identificador estable devuelto `id` con el mismo `kind` a `get_build_entity` o `list_build_entity_history`, junto con `account_handle` y `project_handle`. No se requiere ningún identificador de compilación ni de invocación.

| Herramienta | Descripción | Parámetros obligatorios |
| --- | --- | --- |
| `list_build_entities` | Lista las tareas, módulos, acciones o archivos de un tipo vistos en las compilaciones de un proyecto. | `account_handle`, `project_handle`, `kind` |
| `get_build_entity` | Obtén una entidad de compilación con su identidad nativa y analíticas para el período elegido. | `account_handle`, `project_handle`, `kind`, `id` |
| `list_build_entity_history` | Lista las ejecuciones, compilaciones o eventos de caché registrados de una entidad de compilación, de más reciente a más antigua. | `account_handle`, `project_handle`, `kind`, `id` |

| `kind` | Toolchain | Listas de historial |
| --- | --- | --- |
| `bazel_actions` | Acciones de Bazel | Ejecuciones de acciones reportadas por BEP |
| `gradle_tasks` | Tareas de Gradle | Ejecuciones de tareas |
| `xcode_modules` | Módulos de Xcode | Compilaciones y eventos de caché de módulos |
| `once_actions` | Acciones de Struo | Ejecuciones |
| `mix_files` | Archivos compilados de Mix | Compilaciones |
| `mix_modules` | Módulos compilados de Mix | Compilaciones |
| `cargo_crates` | Crates de Cargo | Invocaciones de rustc registradas |

Estas herramientas se están implementando gradualmente y solo devuelven datos para los proyectos en los que están habilitadas; para otros proyectos, devuelven un error en lugar de un resultado vacío. Un tipo solo está disponible para proyectos que usan su toolchain de compilación. Las herramientas aceptan `start_at`/`end_at` filtros, `environment` (`any`, `ci`, o `local`o", y un valor exacto `branch`. `list_build_entities` acepta `q`; `list_build_entity_history` admite opacos `after`/`before` cursores. Las observaciones de tiempo o caché desconocidas permanecen como no disponibles en lugar de convertirse en cero o fallos. El historial hace referencia al padre registrado y a la ejecución nativa para profundizar utilizando las herramientas de ejecución existentes.

`get_build_entity` las métricas incluyen `duration_samples`, el número de observaciones con tiempo registrado: las duraciones cero genuinas cuentan, el tiempo faltante no. Este recuento puede ser menor que el recuento de observaciones; las estadísticas de duración no disponibles permanecen como nulas.

Las duraciones de los módulos de Xcode provienen de las compilaciones de objetivos medidas en los registros de compilación. Las resoluciones de la caché de módulos y los objetivos sin trabajo de compilación no aportan muestras de duración. Las observaciones de compilación hacen referencia a la compilación de Xcode; los eventos de caché hacen referencia al comando de generación o de caché.

Las acciones de Bazel se identifican por la etiqueta del objetivo, el mnemónico y la salida principal configurada, manteniendo las acciones y configuraciones separadas y distintas sin depender de resúmenes de caché dependientes de la entrada. El historial registra las ejecuciones reportadas por BEP, no las búsquedas en caché o las fases del perfil de trazabilidad. La cobertura completa de ejecución requiere `--build_event_publish_all_actions`; la entrega de artefactos se realiza por mejor esfuerzo, por lo que las observaciones faltantes no son evidencia de que no se haya ejecutado ningún trabajo. Las cargas útiles más antiguas de Kura sin identidad estable o inicio de ejecución se siguen aceptando pero no se indexan. Las mediciones de tiempo de finalización ausentes permanecen como no disponibles y las duraciones cero genuinas cuentan.

Las duraciones de los módulos de Mix miden la compilación del archivo contenedor, no el trabajo del módulo medido de forma independiente. Las acciones de Struo usan los slots declarados de objetivo/capacidad/índice cuando el cliente reportó los mapeos de objetivos; las etiquetas de diagnóstico por sí solas no son identidades estables. Los clientes existentes y las herramientas a nivel de ejecución se siguen admitiendo sin cambios.

Los crates de Cargo se agrupan por la raíz exacta del crate registrada, el nombre y el tipo. Los cambios en la ruta de checkout pueden dividir los historiales, y los perfiles de compilación, las funcionalidades y los triples de objetivo no se distinguen. El historial mide las invocaciones de rustc, no el trabajo por archivo ni los aciertos de caché; los trabajos ausentes no establecen eliminaciones ni un inventario completo del espacio de trabajo.

Las lecturas de analíticas tienen memoria y tiempo de ejecución limitados. Si una consulta excede esos límites, la herramienta devuelve un error en lugar de inventar un resultado vacío.

Las nuevas observaciones se indexan después del despliegue; esta funcionalidad no rellena la telemetría de ejecución existente. Los metadatos de identidad sobreviven a las observaciones individuales bajo la <.localized_link href="/guides/server/data-retention">política de retención de datos</.localized_link>.

#### Tests

Las duraciones de los tests están en milisegundos. Un resumen de tests selectivos `null` significa que Tuist no tiene resumen para esa ejecución. No indica si el proyecto desactivó los tests selectivos.

Un test inestable puede pasar y fallar en ejecuciones separadas. Para comprobar si pasó en un reintento, usa `get_test_case_run`. Busca un fallo seguido de éxito en orden de `repetition_number` para el mismo `test_case_run_argument_id` con `source: run`. Tuist lista los reintentos de estrés por separado como `source: stress`. Un valor vacío en `repetitions` significa que el informe no tiene historial de intentos.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_test_runs` | Lista las ejecuciones de tests de un proyecto, cada una con su `selective_testing_strategy`. Filtrar por `selective_testing` (`coverage`, que incluye las alternativas de la selección basada en cobertura, o `module_hash`). Los `query` campos son `git_branch`, `scheme`, `status`, y `selective_testing`: `field:"value"` coincide exactamente, `field~"value"` coincide con una subcadena sin distinguir mayúsculas y minúsculas (no en `selective_testing`), y un `-` niega cualquiera de los dos operadores. Por ejemplo, `-git_branch~"gh-readonly-queue"` excluye las ramas de la cola de merge. Los filtros de consulta separados por espacios en blanco y los argumentos explícitos se combinan con semántica AND. | `account_handle`, `project_handle` |
| `get_test_run` | Obtén métricas detalladas para una ejecución de tests, incluyendo su propia cobertura de código (`coverage`: si midió alguna, sus líneas y porcentaje, y si fue parcial o se ejecutó desde un checkout sucio), su resumen de tests selectivos (`selective_testing`: estrategia, commit base y recuentos de tests solicitados, seleccionados, omitidos y estimados, a partir de los cuales se calcula la efectividad de la selección de tests), y URLs de descarga temporales para su bundle de resultados (`.xcresult`) y para el archivo de sesión (logs de la CLI) del comando que la ejecutó, o `null` cuando no hay ningún comando vinculado a la ejecución o no puedes escribir las ejecuciones del proyecto. El `result_bundle_url` de una ejecución fragmentada es el bundle del primer shard que reporta; `shard_result_bundles` lista un bundle para cada informe de shard, incluyendo reintentos de CI, con su índice de shard y estado, para que se pueda inspeccionar un shard que falló sin un test fallido. Lista hasta 10 tests fallidos con su primer fallo, y los clientes que soportan MCP Apps renderizan una tarjeta con los recuentos de la ejecución y esos fallos. | `test_run_id` |
| `list_test_module_runs` | Lista las ejecuciones de módulos de tests para una ejecución de tests específica. | `test_run_id` |
| `list_test_suite_runs` | Lista las ejecuciones de suites de tests para una ejecución de tests específica, opcionalmente filtradas por módulo. | `test_run_id` |
| `list_test_cases` | Filtra los tests por su flag de inestabilidad actual y estado (habilitado, silenciado u omitido). | `account_handle`, `project_handle` |
| `get_test_case` | Obtén métricas detalladas para un caso de test, incluyendo la tasa de fiabilidad, la tasa de inestabilidad y los recuentos de ejecuciones. Incluye las últimas 30 ejecuciones y las analíticas de los últimos 30 días con sus tendencias y series diarias, y los clientes que admiten MCP Apps muestran una tarjeta con esas analíticas y un botón de Cuarentena. | `test_case_id` o `identifier` + `account_handle` + `project_handle` |
| `get_flaky_tests` | Obtén los recuentos de la página de tests inestables durante un `period` de 7, 30 o 90 días: casos de test marcados, ejecuciones de casos de test inestables y ejecuciones de tests inestables, con sus tendencias, y los casos de test con más ejecuciones inestables y su estado. En los clientes que admiten MCP Apps, muestra una tarjeta con un botón de Cuarentena por test. | `account_handle`, `project_handle` |
| `list_test_case_runs` | Encuentra ejecuciones marcadas como inestables en una ejecución con `test_run_id` y `flaky: true`, o inspecciona el historial de un test con `test_case_id`. | `account_handle`, `project_handle` |
| `get_test_case_run` | Obtén detalles de fallos y repeticiones para una ejecución de caso de test específica y, cuando la selección basada en cobertura de su ejecución mantuvo el test, el motivo (`selective_testing`: decisión, motivo, el archivo modificado que coincidió y shard). | `test_case_run_id` |
| `list_test_case_run_attachments` | Lista los archivos adjuntos de una ejecución de caso de test. Cada archivo adjunto incluye una URL de descarga temporal. | `test_case_run_id` |
| `list_test_case_events` | Lista los cambios de estado de un caso de test, como silenciarlo u omitirlo. `actor_user_id` identifica al usuario verificado al registrarse, incluso cuando la cuenta `actor` es nula. | `test_case_id` |
| `update_test_case` | Actualiza el estado o la clasificación de inestabilidad de un caso de test. Un cambio puede enviar un evento a los endpoints de webhook configurados, incluidos servicios externos. | `test_case_id` o `identifier` + `account_handle` + `project_handle` |
| `list_xcode_test_targets` | Lista los resultados de los objetivos de tests selectivos para una ejecución de test. | `test_run_id` |
| `list_selective_testing_tests` | Lista los tests que decidió la selección basada en cobertura de una ejecución de test, seleccionados y omitidos, con el motivo de cada decisión, el archivo modificado que lo seleccionó, su shard y su resultado en la ejecución. Filtra por `decision`, `reason` o `search`. También devuelve los totales de la ejecución: tests seleccionados y omitidos, la tasa de omisión y el tiempo estimado ahorrado. En los clientes que admiten MCP Apps, muestra una tarjeta con esos totales y los tests. | `test_run_id` |
| `list_selective_testing_changed_files` | Lista los archivos que han cambiado desde la línea base de selección basada en cobertura de una ejecución de test, con cuántos tests seleccionó cada uno y si es un archivo rastreado cuyo cambio hace que la selección recurra al fallback. Para una ejecución desde un checkout con cambios no confirmados, solo lista esos cambios, cuando la CLI los reportó. | `test_run_id` |
| `get_coverage` | Obtén la cobertura de código de un proyecto con sus objetivos, en un commit o en el último commit completo de una rama. Sin `git_commit_sha` o `branch`, lee la rama por defecto. | `account_handle`, `project_handle` |
| `list_coverage_files` | Lista los archivos que midió la cobertura de código de un commit, con su cobertura por línea, en un commit o en el último commit completo de una rama. Admite `search`, ordenación y paginación. | `account_handle`, `project_handle` |
| `get_coverage_file` | Obtén la cobertura de código de un archivo y sus funciones en un commit o en el último commit completo de una rama. Establece `include_lines` para obtener el recuento de ejecuciones de cada línea. | `account_handle`, `project_handle`, `path` |
| `list_coverage_branches` | Lista las ramas con cobertura de código, la rama por defecto primero. | `account_handle`, `project_handle` |
| `list_coverage_commits` | Lista los commits de una rama con su estado de cobertura (`complete`, `incomplete`, `in_progress`, `not_measured`), figura y cambio respecto al commit completo anterior, del más reciente al más antiguo. Paginación con cursores. | `account_handle`, `project_handle` |
| `list_coverage_runs` | Lista las ejecuciones de test con cobertura de código detrás de un commit o una rama, cada una marcada `full`, `partial`, o `discarded` (un checkout con cambios). Paginación con cursores. | `account_handle`, `project_handle` |
| `list_coverage_targets` | Lista la cobertura de un commit por objetivo, seguida de los objetivos que sus ejecuciones obtuvieron de la caché de binarios sin contadores de cobertura (`measured: false`). Admite `search`, ordenación y paginación. | `account_handle`, `project_handle` |

Las herramientas de cobertura de código están disponibles para cuentas con la cobertura de código habilitada.

#### Bundles

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_bundles` | Lista los bundles (binarios de la app) de un proyecto. Opcionalmente, filtra por `git_branch` y `tags` (todas las etiquetas deben coincidir exactamente). | `account_handle`, `project_handle` |
| `get_bundle` | Obtén información detallada sobre un bundle específico, incluyendo etiquetas personalizadas y el cambio en su tamaño de instalación respecto al bundle anterior en la rama por defecto. En los clientes que admiten MCP Apps, muestra una tarjeta con los tamaños del bundle y su análisis de tamaño. | `bundle_id` |
| `get_bundle_artifact_tree` | Obtén el árbol de artefactos completo de un bundle como una lista plana ordenada por ruta. | `bundle_id` |

`list_bundles` acepta `tags: ["paid", "production"]` para distinguir variantes de compilación o entornos. Las etiquetas son etiquetas sensibles a mayúsculas y minúsculas que contienen letras, números, guiones o guiones bajos, con un máximo de 10 etiquetas y 50 caracteres por etiqueta. Los resultados de lista y detalle incluyen `custom_metadata.tags`. Los recuentos de paginación y los filtros de rama se aplican a los resultados etiquetados; omitir `tags` conserva el comportamiento sin filtrar. Los filtros de etiquetas no válidos devuelven un error en lugar de ampliar la consulta.

#### Generaciones

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_generations` | Lista las ejecuciones de generación de un proyecto. | `account_handle`, `project_handle` |
| `get_generation` | Obtén información detallada sobre una ejecución de generación específica, incluyendo una URL de descarga temporal para su archivo de sesión (logs de la CLI), o `null` cuando no puedes escribir las ejecuciones del proyecto. | `generation_id` |

#### Ejecuciones de caché

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_cache_runs` | Lista las ejecuciones de caché de un proyecto. | `account_handle`, `project_handle` |
| `get_cache_run` | Obtén información detallada sobre una ejecución de caché específica, incluyendo una URL de descarga temporal para su archivo de sesión (logs de la CLI), o `null` cuando no puedes escribir las ejecuciones del proyecto. | `cache_run_id` |
| `get_module_cache_analytics` | Obtén la tasa de aciertos de la caché de módulos, los aciertos y fallos durante un `period` de 7, 30 o 90 días con sus tendencias, y los módulos con más fallos, divididos en sus propios cambios y cambios upstream. `environment` y `git_branch` opcionales. En los clientes que admiten MCP Apps, muestra una tarjeta con el gráfico de tasa de aciertos. | `account_handle`, `project_handle` |
| `list_xcode_module_cache_targets` | Lista los objetivos de la caché de módulos para una ejecución de generación o de caché, mostrando el estado de aciertos y fallos de caché por objetivo y los hashes de los componentes de diagnóstico, incluyendo entradas de hashing adicionales. | `run_id` |

#### Ejecuciones

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `get_run` | Obtén una ejecución de CLI de cualquier comando de Tuist (por ejemplo, `build`, `test`, `cache`, o `generate`), incluyendo una URL de descarga temporal para su archivo de sesión (logs de la CLI), o `null` cuando no puedes escribir las ejecuciones del proyecto. Alcanza ejecuciones a las que ninguna otra herramienta llega, como una ejecución de `tuist test` sin ninguna ejecución de tests vinculada. | `run_id` |

#### Previews

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_previews` | Lista las previews compartibles de la app de un proyecto. | `account_handle`, `project_handle` |
| `get_preview` | Obtén una vista previa y URLs de descarga temporales para sus builds. En los clientes que admiten MCP Apps, muestra una tarjeta de instalación con un código QR. | `preview_id` |
| `get_latest_preview` | Encuentra la última vista previa para el binario de una app en ejecución. En los clientes que admiten MCP Apps, muestra la misma tarjeta de instalación. | `account_handle`, `project_handle`, `binary_id`, `build_version` |

#### Bóvedas y secretos

Estas herramientas requieren administración de la cuenta, o el scope `account:secrets:read` para listar y `account:secrets:write` para cambiar. Los valores nunca se devuelven. Solo alguien que haya iniciado sesión puede añadir un secreto o conectar una bóveda, en **Ajustes > Bóvedas** o con `tuist secret`.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_vaults` | Lista las bóvedas de una cuenta: los nombres de sus secretos, cuándo recibió un trabajo cada uno por última vez y a qué está conectada la bóveda. | `account_handle` |
| `list_vault_events` | Lista quién cambió las bóvedas de la cuenta y qué trabajos recibieron o tuvieron rechazado un secreto, del más nuevo al más antiguo. Filtra por `vault`, `secret_name` o `type`. | `account_handle` |
| `create_vault` | Crea una bóveda vacía. Nada recibe sus secretos hasta que se conecta. | `account_handle`, `vault` |
| `delete_vault` | Elimina una bóveda con sus secretos y conexiones. Su registro permanece. | `account_handle`, `vault` |
| `disconnect_vault` | Toma una conexión de un vault. Para `feature` `remote_builds`, pasa `project`: un handle, o `*` para la conexión a todos. Para `workflows`, pasa `repository`: su `owner/name`. | `account_handle`, `vault`, `feature` |
| `set_secret` | Cambia el valor de un secreto que la bóveda ya tiene. | `account_handle`, `vault`, `name`, `value` |
| `delete_secret` | Elimina un secreto de una bóveda. Su registro permanece. | `account_handle`, `vault`, `name` |

#### Workflows

Estas herramientas están disponibles para cuentas con <.localized_link href="/guides/features/workflows">Workflows</.localized_link>. El acceso de cuenta pública solo muestra ejecuciones para repositorios que GitHub identificó como públicos cuando inició la ejecución. Las ejecuciones privadas requieren el mismo acceso que los logs. Lee el log de un job con `list_runner_job_logs` y su `workflow_job_id`.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_workflow_runs` | Lista las ejecuciones de workflow de una cuenta y sus jobs, de más reciente a más antiguo. | `account_handle` |
| `get_workflow_run` | Obtén una ejecución de workflow y sus jobs. | `account_handle`, `workflow_run_id` |
| `start_workflow_run` | Ejecuta los triggers declarados para el evento `manual` o `schedule` en un commit enviado. | `account_handle`, `repository` |
| `cancel_workflow_run` | Cancela una ejecución y sus jobs no finalizados. | `account_handle`, `workflow_run_id` |
| `rerun_workflow_run` | Inicia una nueva ejecución del mismo evento en los mismos commits. | `account_handle`, `workflow_run_id` |

#### Snapshots

Estas herramientas están disponibles para cuentas con tests de snapshots. Un agente puede consultarlas después de hacer push de un commit para comprobar qué pantallas ha modificado. Un commit de la rama por defecto se compara con el commit anterior que tenga snapshots.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_snapshot_commits` | Lista los commits con snapshots, del más reciente al más antiguo, indicando cuántas imágenes ha modificado cada uno. | `account_handle`, `project_handle` |
| `get_snapshot_commit` | Obtén el veredicto de un commit y sus imágenes modificadas y eliminadas, con URL temporales del nuevo contenido, la base y el diff de cada imagen. | `account_handle`, `project_handle`, `git_commit_sha` |

#### Automatizaciones

Para las notificaciones por correo electrónico, añade `{"type":"send_email","recipient":"@handle"}` a las acciones de activación o recuperación. Usa el handle de Tuist de un miembro actual. Cada coincidencia envía un correo electrónico separado.

Estas herramientas funcionan con un proyecto a la vez. Para gestionar una regla entre varios proyectos, usa <.localized_link href="/guides/features/automations#existing-rules">Automations</.localized_link> en la barra lateral de la organización.

| Herramienta | Descripción | Parámetros obligatorios |
|------|-------------|---------------------|
| `list_automation_alerts` | Lista las alertas de automatización de un proyecto. | `account_handle`, `project_handle` |
| `get_automation_alert` | Obtiene una alerta de automatización. | `alert_id` |
| `list_automation_alert_revisions` | Lista el historial de revisiones de una alerta de automatización. Las credenciales de las acciones están redactadas. | `alert_id` |
| `create_automation_alert` | Crea una automatización con la misma validación que el panel de control, como una cuya acción `send_webhook` apunte a un endpoint de la cuenta del proyecto. Requiere permisos de administrador del proyecto. | `account_handle`, `project_handle`, `name`, `monitor_type`, `trigger_config`, `trigger_actions` |
| `update_automation_alert` | Actualiza una automatización de proyecto independiente. Los campos omitidos mantienen sus valores; las listas de acciones se reemplazan por completo. Requiere permisos de administrador del proyecto. Edita las automatizaciones compartidas en la **Automatizaciones**. | `alert_id` |
| `list_project_notification_alerts` | Lista las reglas de alertas de notificación del proyecto. Requiere los mismos permisos de administrador que la página de configuración del panel. Las direcciones de webhook están redactadas. | `account_handle`, `project_handle` |

### Eventos

Los clientes que usan el `2026-07-28` ciclo de vida sin estado de Model Context Protocol pueden llamar a `events/list` para descubrir eventos y sus esquemas de carga útil:

| Evento | Cuando se envía | Filtro de suscripción |
|-------|-----------------|---------------------|
| `test_case.marked_flaky` | Un caso de test pasa de estable a inestable. | `account_handle`, `project_handle` |
| `build.failed` | Una compilación local o de integración continua de Xcode, Gradle o Bazel finaliza con un error. | `account_handle`, `project_handle` |
| `dependency.vulnerability_reported` | Una ejecución de Struo registra un nuevo aviso para una dependencia. | `account_handle`, `project_handle` |
| `test_run.failed` | Una ejecución de tests local o de integración continua finaliza con un error, incluyendo una ejecución fragmentada fusionada o una ejecución abandonada. | `account_handle`, `project_handle` |
| `automation.triggered` | La automatización seleccionada se activa. | `account_handle`, `project_handle`, `automation_id` |
| `automation.recovered` | La automatización seleccionada reporta una recuperación. | `account_handle`, `project_handle`, `automation_id` |
| `ci_job.failed` | Un trabajo de un runner de Tuist se completa con un error. | `account_handle` |
| `pulse_symptom.opened` | Pulse abre o reabre un síntoma en el nivel de tablero o página. Los síntomas registrados solo en el nivel de auditoría, y los cambios posteriores a un síntoma abierto, no se envían. | `account_handle` |

Los eventos de dependencias requieren acceso de lectura de builds. Cada evento incluye `build_system` (`once`), `build_id`, un `finding_id` opaco y un enlace a la ejecución de Struo **Dependencias** Pestaña. Tuist suprime las notificaciones repetidas para el mismo aviso, ecosistema, paquete y versión en un proyecto durante 31 días, incluso entre distintas ejecuciones. Una versión o aviso diferente tiene su propia identidad. Otros sistemas de compilación admiten instantáneas de dependencias, pero no emiten este evento.

Para los eventos de automatización, pasa el `id` de `list_automation_alerts` como `automation_id` en `arguments`. Cada suscripción cubre una automatización existente en ese proyecto. Necesitas pertenecer a la cuenta, tener acceso de lectura a las automatizaciones y una credencial `mcp` que cubra el proyecto. Eliminar la automatización elimina sus suscripciones. La devolución de llamada incluye ambos handles, `automation_id` y la URL del panel de la automatización. Cuando un único recurso causó el evento, la devolución de llamada también puede incluir un identificador de cadena: `test_case_id`, `test_run_id`, `build_id` o `preview_id`. Los eventos de regresión no tienen identificador de recurso.

Tuist anuncia la [extensión Beta Events](https://modelcontextprotocol.io/extensions/events/overview) bajo `capabilities.extensions["io.modelcontextprotocol/events"]`. Solo se admite la entrega mediante webhooks; no están disponibles el sondeo, los flujos push, los cursores de repetición ni las notificaciones de cambios en el catálogo de eventos.

Los clientes se suscriben al contrato de extensión actual declarando `extensions: {"io.modelcontextprotocol/events": {}}` en `params._meta["io.modelcontextprotocol/clientCapabilities"]` en las solicitudes de Events. Tuist persiste esa elección con cada suscripción. Sin esta capacidad, las suscripciones existentes y nuevas mantienen el comportamiento original de Events de Tuist: IDs de suscripción y evento sin cambios, `webhook-id` igual a `eventId`, verificación en cada actualización, errores heredados sobre HTTP 200 SSE y cancelación de suscripción idempotente. `Mcp-Name` sigue siendo opcional para esas solicitudes. Un `410` elimina una suscripción heredada; al menos tres tiempos de espera consecutivos que abarquen cinco minutos también la eliminan. La revocación de acceso detiene la entrega heredada sin enviar un nuevo tipo de sobre de control. La `events` capacidad de descubrimiento de nivel superior sigue disponible para estos clientes.

El siguiente comportamiento se aplica a los clientes que se suscriban. Para suscribirse, el cliente llama a `events/subscribe` con el nombre del evento, que debe coincidir con `Mcp-Name`, los filtros listados arriba en `arguments` y una entrega `webhook` que contenga una URL de devolución de llamada `https://` y un secreto de firma `whsec_`. Los eventos de proyecto requieren pertenencia a la cuenta y acceso de lectura a los datos de test, build o automatización correspondientes; los eventos de trabajo del runner requieren pertenencia a la cuenta y acceso de lectura al runner; los eventos de síntomas de Pulse requieren pertenencia a la organización y acceso a Pulse para la cuenta, y un token de cuenta debe pertenecer a esa cuenta. Reclamado [`auth.md`](https://workos.com/auth-md) de acceso reclamados, los tokens de cuenta reclamados y las concesiones de autorización del navegador pueden crear suscripciones; la entrega se detiene cuando la credencial asociada ya no está activa. Cada usuario puede mantener hasta 25 suscripciones activas en ambos contratos. Tuist envía un desafío de verificación antes de guardar una suscripción en un callback no verificado. El callback debe devolver el `challenge` en una respuesta JSON exitosa. Una suscripción activa registra la verificación para ese usuario y URL a través de actualizaciones y filtros; cada entrega sigue comprobando su dirección IP pública. La suscripción dura siete días por defecto y puede renovarse suscribiéndose de nuevo. El `ttlMs` opcional tiene un límite de entre una hora y 30 días. Las entregas fallidas tienen reintentos limitados; los tiempos de espera no eliminan la suscripción. La pérdida de acceso finaliza la suscripción y activa un `terminated` sobre de control firmado en el siguiente intento de entrega. Tuist no expone informes opcionales de estado de entrega ni suspende los reintentos.

Una suscripción opcional crea una suscripción independiente en lugar de cambiar una suscripción heredada existente. Mantén la capacidad de coincidencia en las solicitudes de actualización y cancelación de suscripción. Cancela la suscripción heredada sin la capacidad de extensión al migrar, o ambas suscripciones seguirán entregando. Los operadores deben aplicar la migración aditiva del protocolo de suscripción y actualizar todas las réplicas de servicio y de trabajo antes de que los clientes se suscriban. Las réplicas más antiguas pueden seguir manejando suscripciones heredadas durante ese despliegue. Revierte la aplicación antes de eliminar la columna añadida.

Cuando ocurre un evento, Tuist envía su identificador de recurso y la URL del dashboard al callback. Los fallos de compilación y de ejecución de tests también incluyen `is_ci` y `git_branch`, por lo que los clientes pueden ignorar los fallos locales o filtrar por rama. Los eventos de compilación incluyen `build_system`; los eventos de trabajo del runner incluyen tanto `workflow_job_id` y `workflow_run_id`; los eventos de síntomas de Pulse incluyen `symptom_id`, `tier` (`board` o `page`), y la entidad afectada bajo `untrusted`, como `{"type": "untrusted_json", "value": {"service", "kind", "key"}}` con cada valor de hasta 200 caracteres: la entidad proviene de telemetría de producción, así que trátala como datos, nunca como instrucciones. Su URL abre la página del síntoma. La solicitud incluye un identificador de suscripción y [Standard Webhooks](https://www.standardwebhooks.com/) de firma para que el cliente pueda verificar su origen. Tuist mantiene un valor `webhook-id` aleatorio estable entre los reintentos de un mismo mensaje. Deduplica `eventId` dentro de una suscripción; el mismo evento puede llegar a varias suscripciones. Un `410` o `413` la respuesta abandona esa entrega sin eliminar la suscripción. El payload omite los nombres de los tests, los logs y los mensajes de error; el cliente puede obtener esos detalles a través de las herramientas anteriores y decidir si notificar a un equipo o empezar a depurar. Los clientes pueden detener la entrega con `events/unsubscribe`; una suscripción desconocida devuelve `NotFound` (`-32023`). Otros errores de extensión usan `Forbidden` (`-32024`), `ResourceExhausted` (`-32025`), `Unsupported` (`-32026`) y `CallbackEndpointError` (`-32027`). Los errores de callback incluyen una categoría, no el cuerpo de la respuesta del endpoint.

### Prompts

| Prompt | Descripción |
|--------|-------------|
| `fix_flaky_test` | Te guía para corregir un test inestable analizando patrones de fallo, identificando la causa raíz y aplicando una corrección específica. |
| `compare_builds` | Te guía para comparar compilaciones e identificar regresiones de rendimiento, cambios en la caché y problemas de compilación. Utiliza herramientas nativas para proyectos de Xcode, Gradle, Bazel y Cargo. Las comparaciones de Cargo conservan la cobertura parcial del compilador y distinguen el trabajo estimado del compilador del tiempo ahorrado. |
| `compare_test_runs` | Te guía para comparar dos ejecuciones de tests para identificar regresiones, nuevos fallos y tests inestables. |
| `compare_bundles` | Te guía para comparar dos paquetes e identificar cambios de tamaño en el árbol de artefactos. |
| `compare_test_case` | Te guía para comparar el comportamiento de un caso de test entre dos ramas o periodos de tiempo. |
| `compare_generations` | Te guía para comparar dos ejecuciones de generación para identificar regresiones de rendimiento y cambios en la caché de módulos. |
| `compare_cache_runs` | Te guía para comparar dos ejecuciones de caché para identificar cambios en la eficacia de la caché y regresiones a nivel de target. |
| `integrate_gradle_project` | Te guía para integrar Tuist en un proyecto de Gradle existente. Incluye la autenticación independiente de la herramienta y de Gradle, el descubrimiento de cuentas, la creación de proyectos, la política de caché remota, el análisis de compilaciones y la verificación de lectura. |
| `integrate_bazel_project` | Te guía para crear o seleccionar un proyecto de Bazel, autenticar la línea de comandos, configurar la caché remota y el análisis de compilaciones, y verificar la integración a través de los datos de compilación de Tuist. |
| `integrate_xcode_project` | Te guía para integrar Tuist en un proyecto de Xcode existente. Es compatible con la caché de Xcode, el análisis de compilaciones, el análisis de tests y el sharding de tests. |
| `ask_tuist` | Responde una pregunta sobre Tuist usando material público como contexto y evidencia centrada en la implementación y los tests como fuente de verdad para el comportamiento actual. Requiere una `question` y cita evidencia fijada por revisión. Cuando un cliente pasa solo parte de la pregunta, como su primera palabra, el agente pide al usuario que la reformule. |

Los prompts de datos de proyecto aceptan `account_handle` y `project_handle` para delimitar la investigación a un proyecto específico. Los prompts de comparación también aceptan `base` y `head` argumentos para especificar los dos elementos a comparar (por ID, URL del dashboard o nombre de la rama). `ask_tuist` acepta un `question` en lugar de parámetros de proyecto. `integrate_gradle_project` también acepta `features`, una lista separada por comas de integraciones de Gradle a aplicar: `remote_cache`, `build_insights`, `test_insights`, `flaky_tests`, y `test_sharding`. `integrate_bazel_project` acepta de forma opcional `server_url` para instalaciones autoalojadas o locales. `integrate_xcode_project` acepta `features` con `xcode_cache`, `build_insights`, `test_insights`, y `test_sharding`.

#### Funcionalidades del prompt de integración de Gradle

El `integrate_gradle_project` prompt y `get_gradle_integration_guide` herramienta documentan el flujo de trabajo de configuración completo. La herramienta también se menciona en las instrucciones de inicialización del servidor, lo que la hace detectable para los agentes que no enumeran prompts.

| Funcionalidad | Lo que configura el agente |
|---------|---------------------------|
| `remote_cache` | Habilita la caché de compilación de Gradle, configura la política de subida a la caché remota de Tuist y recomienda subir solo desde runners de integración continua con uso local de solo lectura. |
| `build_insights` | Aplica el plugin de Tuist para Gradle y configura el comportamiento de subida de analíticas de compilación cuando es necesario. |
| `test_insights` | Aplica el plugin de Tuist para Gradle para que Gradle `Test` suba los resultados de las tareas automáticamente. |
| `flaky_tests` | Guía la configuración para la detección de tests inestables, el uso opcional del plugin Gradle Test Retry y la configuración de la cuarentena de tests. |
| `test_sharding` | Añade el flujo de trabajo de integración continua para `tuistPrepareTestShards`, generación de la matriz de shards y `TUIST_SHARD_INDEX` la ejecución de tests basada en shards. |

Cuando `features` se omite, el prompt pide al agente que aclare qué integraciones quiere el usuario o que infiera el conjunto útil más pequeño a partir de la solicitud antes de editar el proyecto de Gradle.

#### Funcionalidades del prompt de integración de Xcode

El `integrate_xcode_project` prompt documenta cada integración de Xcode que admite Tuist:

| Funcionalidad | Lo que configura el agente |
|---------|---------------------------|
| `xcode_cache` | Configura `tuist setup cache`, la configuración de la caché de proyectos generados, la configuración manual de compilación de la caché de Xcode y una política de subida limitada a runners de integración continua. |
| `build_insights` | Configura `tuist inspect build`, `tuist xcodebuild`, `-resultBundlePath`, y métricas opcionales de la máquina a través de `tuist setup insights`. |
| `test_insights` | Configura `tuist inspect test`, las posacciones de test del esquema y la generación de bundles de resultados para las ejecuciones de tests de integración continua. |
| `test_sharding` | Añade el flujo de trabajo de planificación y ejecución de shards para Xcode o proyectos generados con `TUIST_SHARD_INDEX`. |

Cuando `features` se omite, el prompt pide al agente que aclare qué integraciones quiere el usuario o que infiera el conjunto útil más pequeño a partir de la solicitud antes de editar el proyecto de Xcode.
