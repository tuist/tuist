---
{
  "title": "Claude",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Ejecuta sesiones de Claude Managed Agents y sesiones en la nube de Claude Code (claude.ai, las aplicaciones de escritorio y móviles, y claude --cloud) en los sandboxes de Tuist, en Linux o macOS."
}
---
# Claude {#claude}

Anthropic ejecuta el bucle de agentes de Claude, y un *entorno autoalojado* decide dónde se ejecutan las herramientas de Claude. Conecta uno a Tuist y cada sesión en él obtendrá su propio <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> de Tuist, en Linux o macOS. Tuist ejecuta los workers y runners que necesitan estos entornos, por lo que no tienes que alojar nada.

Hay dos tipos de entornos, uno por cada producto de Claude:

- **[Claude Managed Agents](#managed-agents)**: sesiones que inicias con la API de Claude o la API de agent-sessions de Tuist. Creas el entorno (`env_…`) en la [Claude Console](https://platform.claude.com/environments), y cada sesión puede elegir Linux o macOS.
- **[Claude Code](#claude-code)**: sesiones en la nube que los desarrolladores inician desde claude.ai, las aplicaciones de escritorio y móviles de Claude, y `claude --cloud`. Un propietario de Claude Team o Enterprise crea los entornos (`ccpool_…`) en la configuración de administrador de claude.ai, uno para cada plataforma, y los desarrolladores eligen Linux o macOS al seleccionar el entorno.

Ambos se conectan a través de la API de Tuist por un administrador de la cuenta. Autentícate con `tuist auth login`, y luego:

```bash
export TUIST_TOKEN=$(tuist auth token)
```

## Claude Managed Agents {#managed-agents}

### Conectar un entorno {#managed-agents-connect}

Conectar desde la **Ajustes → Integraciones → Claude**. El formulario solicita un entorno autoalojado y la credencial con la que Tuist inicia sus sesiones:

1. **Crea el entorno.** En la Claude Console, crea un entorno autoalojado en la [Entornos](https://platform.claude.com/environments) , ábrela y haz clic en **Generar clave de entorno**. Anthropic solo genera claves de entorno en la consola.
2. **Elige una credencial** con el selector en la parte superior del formulario (ver abajo).
3. **Pega el ID y la clave del entorno** y elige la plataforma y la configuración de los sandboxes del entorno.

Tuist obtiene el entorno con la credencial antes de guardar nada, por lo que una credencial, ID o workspace incorrecto fallará en el formulario. Almacena las claves cifradas y nunca las vuelve a mostrar. En menos de un minuto, Tuist comienza a servir las sesiones del entorno. Consulta <.localized_link href="/guides/features/sandboxes#platforms">Linux y macOS</.localized_link> para ver las configuraciones.

#### Con una clave de API {#managed-agents-connect-api-key}

Es la opción predeterminada y la forma más rápida de probar los sandboxes. Pega una clave de API con el rol de desarrollador en el workspace del entorno. La integración marca los entornos que usan una clave de API; antes de depender de una, conéctalo con una identidad federada en su lugar, para que Tuist no almacene ninguna clave de larga duración.

#### Con una identidad federada {#managed-agents-connect-federated}

Tuist se autentica con la de Anthropic [Federación de identidades de carga de trabajo](https://platform.claude.com/docs/en/manage-claude/workload-identity-federation), para que nunca le des una clave de API de Anthropic. Necesitas el rol de administrador en tu organización de Anthropic.

1. **Confiar en Tuist.** El formulario muestra la URL del emisor y el prefijo de asunto de tu cuenta. En la Claude Console, abre [Identidad de carga de trabajo](https://platform.claude.com/settings/workload-identity-federation), haz clic en **Conectar carga de trabajo**, elige **OIDC personalizado**, e introdúcelos con el ámbito `workspace:developer`. Añade la cuenta de servicio que crea el asistente al espacio de trabajo del entorno.
2. **Introduce los ID.** El ID de la organización está en **Settings → Organization** y el ID del espacio de trabajo en **Settings → Workspaces**. Conectar carga de trabajo muestra los ID de la cuenta de servicio y de la regla de federación al terminar, y la página de la regla en Identidad de carga de trabajo los muestra de nuevo. Ninguno de ellos es un secreto. Si Anthropic rechaza el token de Tuist, el [historial de autenticación](https://platform.claude.com/settings/workload-identity-federation?tab=history) muestra el motivo.

#### Con la API {#managed-agents-connect-api}

Para conectarte desde la automatización, crea un entorno autoalojado en la [Claude Console](https://platform.claude.com/environments), genera su clave y envía ambos a Tuist:

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "anthropic_environment_id": "env_...",
    "environment_key": "<environment key>"
  }'
```

Para iniciar sesiones a través de la API de Tuist, envía también los cuatro ID de federación (consulta [Conectar sin una API key](#managed-agents-federation)) o un `anthropic_api_key`. El entorno se ejecuta en Linux a menos que pases `"platform": "darwin"`; `vcpus`, Los parámetros `memory_mb` y `workspace_gb` cambian la configuración de sus sandboxes, y `xcode_version` la [Xcode](#xcode) de sus sandboxes de macOS.

### Iniciar una sesión {#managed-agents-sessions}

Cada sesión se ejecuta en la plataforma del entorno a menos que la sesión solicite otra.

**Con la API de Claude**, crea la sesión como siempre con el ID del entorno y establece `tuist_platform` en los metadatos de la sesión a `macos` o `linux`:

```bash
curl https://api.anthropic.com/v1/sessions \
  -H "x-api-key: $ANTHROPIC_API_KEY" \
  -H "anthropic-version: 2023-06-01" \
  -H "anthropic-beta: managed-agents-2026-04-01" \
  -H "content-type: application/json" \
  -d '{
    "agent": "agent_...",
    "environment_id": "env_...",
    "metadata": {
      "tuist_platform": "macos",
      "repository_url": "https://github.com/my-org/my-app"
    }
  }'
```

Los parámetros `repository_url` y, opcionalmente, `repository_ref` (una rama o commit) hacen que Tuist clone un repositorio público en el sandbox antes del primer turno del agente.

**Con la API de agent-sessions de Tuist**, Tuist crea el agente y la sesión por ti, y clona repositorios privados de GitHub que estén conectados a tu cuenta de Tuist:

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-sessions" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "prompt": "Fix the failing snapshot tests",
    "platform": "darwin",
    "repository_url": "https://github.com/my-org/my-app",
    "repository_ref": "main"
  }'
```

Cuando la cuenta tiene más de un entorno, pasa `agent_environment_id`. Puedes seguir la sesión con `GET /agent-sessions/{id}/events`, responder con `POST /agent-sessions/{id}/messages` y terminarla con `POST /agent-sessions/{id}/archive`.

El repositorio se descarga en `/workspace` en Linux y en `/Users/runner/work` en macOS. El sandbox de una sesión se pausa después de que el agente termina un turno y se reanuda con el siguiente mensaje.

### Elegir el Xcode de una sesión {#managed-agents-xcode}

El Mac de una sesión arranca antes de que Claude ejecute cualquier herramienta, por lo que Claude no puede elegir su propio Xcode. Quien crea la sesión lo elige, de la misma forma que elige macOS. Tuist utiliza el primero de estos que esté configurado:

1. El parámetro `xcode_version` en la API de agent-sessions de Tuist, junto a `platform`. Si se indica una versión que Tuist no ofrece, se rechazará al crear la sesión, mostrando la lista de versiones que puedes elegir.
2. `tuist_xcode_version` en los metadatos de la sesión, cuando creas la sesión con la API de Claude:

   ```json
   "metadata": { "tuist_platform": "macos", "tuist_xcode_version": "26.1.1" }
   ```

3. El `xcode_version` del entorno, cuando la sesión se ejecuta en la plataforma del entorno.
4. El Xcode por defecto.

Un Xcode sin plataforma solicita macOS. Algunas cosas que debes saber:

- **La sesión mantiene su Xcode.** Su sandbox se inicia una sola vez, y un mensaje posterior o un cambio en los metadatos no lo reinicia. Usa una sesión nueva para otro Xcode.
- **Tuist comprueba los metadatos cuando llega el primer turno.** Si `tuist_xcode_version` indica una versión de Xcode que Tuist no ofrece, Tuist detiene ese turno sin iniciar una sandbox y registra las versiones que puedes elegir. Usa la API de agent-sessions de Tuist para obtener el error al crear la sesión.
- **En un entorno de macOS, Tuist espera en lugar de adivinar.** Si Tuist no puede leer los metadatos de una nueva sesión, retiene el turno y lo intenta de nuevo en lugar de arrancar el Xcode del entorno.

> [!WARNING]
> Cualquiera que pueda crear sesiones en el workspace de Claude que posee el entorno puede ejecutar sesiones en tu cuenta de Tuist, y puede solicitar macOS y su Xcode mediante los metadatos de la sesión. Limita el acceso a ese workspace en consecuencia.

### Conectar sin una API key {#managed-agents-federation}

El dashboard lo configura por ti. A través de la API, Tuist funciona de la misma manera: cada cuenta tiene su propio emisor de OpenID Connect en Tuist, `https://tuist.dev/oidc/accounts/<account id>`, y firma un token de corta duración para cada llamada a Anthropic, que luego intercambia por un token de acceso de Anthropic que dura unos minutos. Una regla de federación que confíe en tu emisor nunca aceptará tokens que Tuist firme para otras cuentas.

- Cada respuesta del entorno del agente incluye `federation_issuer_url` y `federation_subject` (`account:123:agent-environment:456`). En el asistente de OIDC personalizado de la Console, usa la URL del emisor y ya sea ese subject exacto para admitir solo este entorno, o `account:123:*` para admitir todos los entornos de la cuenta. Las comprobaciones de configuración del dashboard usan el subject `account:123:setup`, que solo el prefijo admite. Usa el scope `workspace:developer`.
- Envía los IDs de la organización, workspace, cuenta de servicio y regla como `anthropic_organization_id`, `anthropic_workspace_id`, `anthropic_service_account_id` y `anthropic_federation_rule_id`, al crear o con `PATCH /agent-environments/{id}`. Cuando un entorno tiene tanto los IDs como una API key, Tuist usa la federación.

> [!NOTE]
> Anthropic obtiene las claves del emisor a través de HTTPS en el puerto 443 desde un hostname público. Si tu servidor de Tuist autoalojado no es accesible desde internet, elige la **inline** fuente JWKS en la Console y pega el conjunto de claves que tu servidor sirve en `<issuer>/jwks.json`. Pégalo de nuevo cada vez que cambie la clave de firma de Tuist, lo cual ocurre cuando cambia `TUIST_SECRET_KEY_TOKENS` del servidor (o, si no está configurada, `TUIST_SECRET_KEY_BASE`).

## Claude Code {#claude-code}

Las sesiones en la nube de Claude Code son las que los desarrolladores inician desde [claude.ai/code](https://claude.ai/code), las apps de escritorio y móviles de Claude, y `claude --cloud`. Eligen dónde se ejecuta una sesión por su entorno, así que conectas un entorno por cada plataforma que quieras ofrecer.

### Conectar entornos {#claude-code-connect}

1. Un Owner de la organización de Claude activa **Permitir entornos autoalojados** en la [Entornos en la nube](https://claude.ai/admin-settings/cloud-environments) página de administración. Esto requiere un plan Team o Enterprise; consulta la guía de Anthropic sobre [entornos autoalojados](https://code.claude.com/docs/en/self-hosted-environments) guía.
2. En la misma página, crea un entorno autoalojado para cada plataforma, con el nombre que verán los desarrolladores, por ejemplo **Tuist Linux** y **Tuist macOS**. Copia el ID `ccpool_…` de cada entorno y su clave de entorno, que se muestra solo una vez.
3. Conecta cada entorno a tu cuenta de Tuist con `kind` establecido en `claude_code` y su plataforma:

   ```bash
   curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
     -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
     -d '{
       "kind": "claude_code",
       "platform": "darwin",
       "name": "Tuist macOS",
       "anthropic_environment_id": "ccpool_...",
       "environment_key": "<environment key>"
     }'
   ```

   Repite con `"platform": "linux"` y el ID y la clave del otro entorno.

En menos de un minuto, los entornos están listos para recibir sesiones. Una sesión inactiva mantiene su sandbox ejecutándose durante 30 minutos y luego la pausa; el siguiente mensaje de la sesión reanuda la misma sandbox. Cambia el tiempo de espera con `max_idle_seconds` (hasta 3600).

### Elige Linux o macOS {#claude-code-choose}

Los desarrolladores eligen el entorno, y con él la plataforma, al iniciar una sesión en la nube:

- **claude.ai, aplicaciones de escritorio y móviles:** elige **Tuist Linux** o **Tuist macOS** en el selector de entornos de una nueva sesión.
- **CLI de Claude Code:** ejecuta `/remote-env` en `claude` y elige el entorno por su nombre. `claude --cloud "<task>"` se ejecutará en él. Para elegir uno para una sola sesión, pasa su ID: `claude --cloud "<task>" --environment ccpool_...`.
- **Un equipo o repositorio completo:** establece el ID del entorno predeterminado en Claude Code [configuración](https://code.claude.com/docs/en/settings), por ejemplo en el `.claude/settings.json` de un repositorio.:

  ```json
  { "remote": { "defaultEnvironmentId": "ccpool_..." } }
  ```

Las sesiones en estos entornos utilizan el consumo de Claude Code de tu organización como de costumbre, y sus sandboxes cuentan para tu cuenta de Tuist.

### Elige una versión de Xcode {#xcode}

Cada entorno de macOS inicia una versión de <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>, que es la predeterminada a menos que la especifiques con `xcode_version`, por ejemplo `"xcode_version": "26.1.1"`. Para ofrecer más de una, conecta un entorno para cada versión y nómbralos en consecuencia, por ejemplo **Tuist macOS · Xcode 26.1.1**. Los desarrolladores eligen así la versión de Xcode al elegir el entorno.

Para cambiar un entorno a otra versión de Xcode, actualízalo:

```bash
curl -X PATCH "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments/<id>" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "xcode_version": "27.0" }'
```

Las nuevas sesiones obtienen la nueva versión de Xcode, y las sesiones que ya tienen una sandbox mantienen la suya. `null` vuelve a la predeterminada. Lo mismo se aplica a los entornos de Managed Agents, cuyas sesiones también pueden [elegir la suya](#managed-agents-xcode).

### Inicios de sesión y compilaciones más rápidos {#claude-code-caching}

- **Caché de Tuist:** las sesiones obtienen `TUIST_URL` y, si tu cuenta tiene una caché en el mismo rack, `TUIST_CACHE_ENDPOINT`. La CLI de Tuist y las tareas Mix de `tuist_ex` en una sesión inician sesión por sí mismas con el token de identidad de la sesión. Consulta <.localized_link href="/guides/server/authentication#claude-code-sessions">Sesiones de Claude Code</.localized_link> en la guía de autenticación.
- **Checkouts en caché:** cuando la app de GitHub de Tuist de tu cuenta puede leer el repositorio de una sesión, una nueva sesión se inicia desde el mismo checkout en caché que usan tus runners de Tuist, por lo que solo obtiene los commits que le faltan en lugar de clonar. Cuando la sesión termina, devuelve los objetos del último commit de la rama predeterminada, lo que mantiene el checkout en caché actualizado incluso para repositorios que no ejecutan CI en Tuist. Solo el commit que GitHub reporta para la rama predeterminada lo actualiza; las ramas propias de una sesión nunca lo hacen. Desactiva las sandboxes o desinstala la app para detener esto.
- **macOS:** el Mac comparte las sesiones de compilación de Claude Code que se ejecutan con cada VM, por lo que una nueva sesión no tiene que descargarlo.

## Usa un sidecar de Mac desde cualquier sesión de Claude Code {#remote-mac}

Las sesiones de Claude Code que se ejecutan en Linux, como las sesiones en la nube en un entorno alojado por Anthropic, pueden seguir compilando y probando código para plataformas de Apple en un sandbox de Tuist para macOS usado como sidecar de Mac, tal como se describe en <.localized_link href="/guides/features/sandboxes#coding-agents">Sidecar de Mac para agentes de programación</.localized_link>. A diferencia de un **Tuist macOS** entorno, la sesión mantiene su propio entorno.

En un **Tuist Linux** entorno no hay nada que configurar: la CLI de Tuist y el servidor MCP de Tuist ya están instalados e inician sesión con la identidad de la sesión.

Para sesiones en la nube en un entorno alojado por Anthropic:

1. Haz que el <.localized_link href="/guides/features/agentic-coding/mcp">servidor MCP</.localized_link> de Tuist esté disponible para las sesiones: añade `https://tuist.dev/mcp` como conector en claude.ai y habilítalo para la sesión, o decláralo en el `.mcp.json` confirmado del repositorio..
2. Instala la CLI de Tuist en el [script de configuración](https://code.claude.com/docs/en/cloud-environments#setup-scripts), por ejemplo, con `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist`.
3. Crea un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con el alcance `account:sandboxes:write` y añádelo a las [variables de entorno](https://code.claude.com/docs/en/cloud-environments#set-environment-variables)  como `TUIST_TOKEN`. Cualquier persona que use el entorno puede leerlo, así que no le des ningún otro alcance a menos que también puedan usar tu caché: los comandos del Mac obtienen <.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">acceso a la caché</.localized_link> solo hasta donde lo permita el token, así que añade `ci` para que las compilaciones en el Mac puedan leer y escribir en tu caché.
4. Permite que el entorno acceda a Tuist. El acceso de red predeterminado de Anthropic **de confianza**  no incluye `tuist.dev`, así que elige **Personalizado**, , mantén los dominios predeterminados y añade `tuist.dev` a **Dominios permitidos**. La CLI sube los archivos de la sesión al Mac a través de `tuist.dev`, por lo que no necesita ningún otro dominio.

El Mac tiene la CLI de Tuist y ejecuta la versión propia del proyecto cuando se fija una a través de mise; Tuist 4.218.0 y posteriores inician sesión en la caché de tu cuenta en cada comando de forma automática.

### Macs listos {#remote-mac-snapshots}

Confirma una configuración `[sandbox.macos]` en el repositorio para los <.localized_link href="/guides/features/sandboxes#ready-macs">Macs listos</.localized_link>, que funcionan para cualquier agente y tienen prioridad. Alternativamente, un **Tuist Linux**  puede preparar estos Macs con antelación. Configura su script de configuración de macOS con la API (`macos_setup_script` en `PATCH /api/accounts/{account}/sandboxes/agent-environments/{id}`), por ejemplo:

```bash
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App -destination 'platform=iOS Simulator,name=iPhone 17'
```

Cuando Claude crea un Mac para un repositorio conectado a uno de tus proyectos de Tuist, `create_sandbox` obtiene el repositorio y el Mac arranca desde la instantánea de ese repositorio para su Xcode: la rama predeterminada se clona en `~/work/<name>`, el script se ha ejecutado allí y los productos de compilación están en su lugar. El primer `tuist sandbox sync` envía solo los archivos que difieren de ese commit, por lo que Xcode solo recompila lo que han cambiado. El primer Mac de un repositorio y su Xcode arrancan en estado inicial y generan su instantánea en un Mac inactivo, durante hasta una hora, para los Macs que le siguen. Si cambias el script, la versión de Xcode o la imagen, se vuelve a compilar. La instantánea conserva los simuladores de la imagen y descarta los que creó el script, y cada uno de estos Macs comienza a arrancar el iPhone Pro más reciente de la imagen (iPhone 18 Pro en Xcode 27.2) en cuanto se ejecuta, para que esté listo cuando termine la primera compilación; compila también para ese simulador en el script, de modo que las compilaciones de la sesión para él reutilicen la instantánea.

Claude elimina el Mac cuando termina la tarea. Un Mac que se deja atrás se pausa cuando está inactivo y se elimina después de 30 días en pausa. Los Mac creados de esta forma cuentan para tu cuenta de Tuist al igual que cualquier otro sandbox.
