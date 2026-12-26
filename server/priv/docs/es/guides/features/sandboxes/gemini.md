---
{
  "title": "Gemini",
  "titleTemplate": ":title · Sandboxes · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta los agentes gestionados de Gemini de Google en los Sandboxes de Tuist, en Linux o macOS con Xcode y los simuladores de iOS."
}
---
# Gemini {#gemini}

Google ejecuta el bucle de razonamiento y el modelo de los agentes gestionados de Gemini, y un [entorno autoalojado](https://aistudio.google.com/docs/agent-environment#self-hosted-environments) decide dónde se ejecutan las herramientas de shell y archivos del agente. Conecta un entorno autoalojado a Tuist, y cada interacción dirigida a él se ejecutará dentro de un <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> persistente de Tuist en Linux o macOS, incluyendo Xcode y los simuladores de iOS.

Tuist ejecuta el sondeo del plano de control y el worker invitado por ti:

- **Pausa automática entre interacciones.** Tuist sondea el endpoint `environments:leaseInteractions` de Google desde su plano de control, reanuda el sandbox del entorno cuando llega una interacción y lo pausa de nuevo cuando termina el turno. No pagas por una VM inactiva solo para mantener un sondeo activo.
- **Sin claves de larga duración dentro del sandbox.** Tuist almacena tu `environment_key` cifrada en el plano de control y entrega al worker invitado solo un `lease_token` de corta duración y limitado a la interacción. Ni tu `GEMINI_API_KEY` ni tu `GEMINI_ENVIRONMENT_KEY` entran nunca en la VM.
- **Linux y macOS.** Ejecuta cargas de trabajo estándar de Linux en microVM de Firecracker, o conecta un sandbox de macOS con Xcode y simuladores de iOS para compilaciones y tests en plataformas de Apple.

## Conectar un entorno {#connect}

Conecta desde la sección **Ajustes → Integraciones → Gemini**:

1. Haz clic en **Conectar** para abrir el diálogo de Gemini.
2. Pega una [clave de API de Gemini](https://aistudio.google.com/apikey), elige una **forma del sandbox** (Linux o macOS) y haz clic en **Conectar**. Tuist usa la clave de API una sola vez para crear un entorno `self_hosted` en la API de Google, almacena solo la `environment_key` devuelta de forma cifrada, comienza a sondear inmediatamente y nunca guarda tu clave de API.
3. Copia el **ID del entorno** que se muestra en la tarjeta de Gemini.

Si prefieres no enviar tu clave de API de Gemini a Tuist, cambia el diálogo a **Entorno existente**, crea el entorno tú mismo con Google (`POST https://generativelanguage.googleapis.com/v1beta/environments` con `{"mode": "self_hosted"}`) y pega su **ID del entorno** y **Clave del entorno**.

### Con la API {#connect-api}

Para conectarte desde la automatización, autentícate como administrador de la cuenta (`export TUIST_TOKEN=$(tuist auth token)`) y llama al endpoint de agent-environments:

```bash
curl -fsSL -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
  -H "Authorization: Bearer $TUIST_TOKEN" \
  -H "Content-Type: application/json" \
  -d "{
    \"kind\": \"gemini_managed_agents\",
    \"gemini_api_key\": \"$GEMINI_API_KEY\",
    \"name\": \"Gemini macOS\",
    \"platform\": \"darwin\",
    \"xcode_version\": \"26.1.1\"
  }"
```

`vcpus`, `memory_mb` y `workspace_gb` configuran la forma del sandbox, y `pause_grace_seconds` controla cuánto tiempo permanece activo el sandbox después de que termine una interacción antes de pausarse. Consulta <.localized_link href="/guides/features/sandboxes#platforms">Linux y macOS</.localized_link> para ver las formas compatibles y las versiones de Xcode.

## Ejecutar interacciones {#run-interactions}

Pasa el ID del entorno como parámetro `environment` en el [SDK de Google GenAI](https://aistudio.google.com/docs/agent-environment) o la CLI de `gemini-api`.

### SDK de Python {#python-sdk}

```python
from google import genai

client = genai.Client(http_options={"api_version": "v1beta"})

# First interaction boots the sandbox and runs tools inside it
interaction = client.interactions.create(
    agent="antigravity-preview-09-2026",
    input="Clone https://github.com/my-org/my-app into the workspace and run the test suite.",
    environment="YOUR_GEMINI_ENVIRONMENT_ID",
)
print(interaction.output_text)

# Follow-up interaction resumes the same sandbox with all files and build caches intact
follow_up = client.interactions.create(
    agent="antigravity-preview-09-2026",
    input="Fix the failing test and re-run it.",
    environment="YOUR_GEMINI_ENVIRONMENT_ID",
    previous_interaction_id=interaction.id,
)
print(follow_up.output_text)
```

### CLI de la API de Gemini {#gemini-cli}

```bash
gemini-api agent run \
  "Create hello.txt and run uname -a in bash." \
  --agent antigravity-preview-09-2026 \
  --body "{\"environment\": \"$GEMINI_ENVIRONMENT_ID\"}"
```

El espacio de trabajo del agente es `/workspace` en Linux y `/Users/runner/work` en macOS. Cada herramienta integrada del entorno de Gemini (`execute_bash`, `view_file`, `write_to_file`, `replace_file_content`, `list_dir`, `grep_search` y `find_by_name`) se ejecuta dentro del sandbox, con las herramientas de archivo confinadas al directorio del espacio de trabajo.

## Estado persistente y ciclo de vida {#lifecycle}

Todas las interacciones dirigidas al mismo ID de entorno comparten un sandbox persistente:

1. **Primera interacción:** Tuist inicia un sandbox con la plataforma del entorno, la versión de Xcode (en macOS) y el perfil de recursos, manteniendo el lease de la interacción activo con latidos en segundo plano mientras arranca la VM.
2. **Turno activo:** El `sbx-worker` dentro del invitado se conecta a Gemini a través de HTTPS/WebSocket saliente utilizando únicamente el `lease_token` de corta duración, ejecuta las llamadas a herramientas y sale cuando finaliza el turno.
3. **Pausa por inactividad:** Después de `pause_grace_seconds` (30 segundos por defecto), Tuist pausa el sandbox para que deje de consumir recursos de cómputo.
4. **Interacciones posteriores:** La siguiente interacción reanuda el sandbox en pausa con su disco, repositorios clonados, paquetes instalados y DerivedData conservados.

## Desconectar un entorno {#disconnect}

Haz clic en **Desconectar** junto al entorno en **Ajustes → Integraciones → Gemini** (o `DELETE /api/accounts/{account_handle}/sandboxes/agent-environments/{id}`) para detener el sondeo y eliminar su clave almacenada.
