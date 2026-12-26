---
{
  "title": "Devin",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Ejecuta sesiones de Devin en los sandboxes de macOS y Linux de Tuist para que Devin pueda compilar y probar apps de Apple con Xcode."
}
---
# Devin {#devin}

Ejecuta [Devin](https://devin.ai) sesiones en los <.localized_link href="/guides/features/sandboxes">sandboxes</.localized_link> de Tuist. Devin sigue ejecutando el bucle del agente: la planificación, el contexto y la inferencia permanecen en la nube de Devin. Los comandos de shell, las ediciones de archivos, el acceso al repositorio, las compilaciones y las ejecuciones de tests de cada sesión ocurren en su propio sandbox de Tuist, en macOS o Linux. En macOS, Devin compila y prueba tus apps de Apple con Xcode y el Simulador de iOS.

La integración usa [Devin Outposts](https://docs.devin.ai/cloud/outposts/overview). Conectas Devin a tu cuenta de Tuist una vez y Tuist hace el resto: cuando alguien inicia una sesión en uno de tus outposts, Tuist crea un sandbox para ella y ejecuta el propio worker de Devin dentro, de modo que las herramientas de Devin, incluido su editor, trabajen sobre los archivos del sandbox. Cuando la sesión entra en reposo, el sandbox se pausa con sus archivos; cuando termina, el sandbox se elimina, por lo que cada sesión comienza desde un entorno limpio y nada sigue ejecutándose después. No tienes que alojar nada.

## Requisitos {#requirements}

- Una cuenta de Devin con Outposts: las cuentas Pro, Max y Teams lo incluyen. En un despliegue de Dedicated Tenant, el equipo de tu cuenta de Devin lo activa.
- Una cuenta de Tuist con sandboxes y un administrador de esa cuenta para conectar Devin.

## 1. Crea un usuario de servicio {#service-user}

En Devin, abre **Settings → Devin API → Service users** y crea un usuario de servicio cuyo rol tenga el permiso de **Outposts write** . Copia su token, que empieza por `cog_`. Las claves de API personales no funcionan.

## 2. Conecta Devin a Tuist {#connect}

En Tuist, abre los **Settings → Integrations**, haz clic en **Connect** en la tarjeta de Devin y pega el token.

Tuist verifica el token con Devin antes de guardar nada, por lo que un token incorrecto fallará aquí. Almacena el token cifrado y nunca lo vuelve a mostrar. Luego crea dos outposts en tu cuenta de Devin, o los reutiliza si ya existen:

| Outpost | Ejecuta sesiones en |
| --- | --- |
| `tuist-macos` | macOS con Xcode, 8 vCPU, 8 GiB RAM, 30 GB de espacio de trabajo |
| `tuist-linux` | Linux, 4 GiB RAM, 10 GB de espacio de trabajo |

La tarjeta muestra ambos outposts una vez que Tuist los sirve. Una cuenta de Tuist sirve a una cuenta de Devin, y una cuenta de Devin a una cuenta de Tuist. Cualquier persona que pueda iniciar sesiones en esa cuenta de Devin las ejecutará en la cuenta de Tuist conectada y se le cobrarán a ella. Para detenerlo, haz clic en **Disconnect** en la tarjeta: Tuist elimina los sandboxes de las sesiones en ejecución y en reposo. Para cambiar a otra cuenta de Devin, desconéctala primero.

También puedes conectarte a través de la API. Autentícate con `tuist auth login` como administrador de la cuenta de Tuist y luego envía el token:

```bash
export TUIST_TOKEN=$(tuist auth token)
curl -X PUT "https://tuist.dev/api/accounts/my-org/sandboxes/devin-integration" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "api_token": "<service user token>" }'
```

## 3. Ejecuta una sesión {#run}

En Devin, abre una nueva sesión, haz clic en **Settings**, expande **Virtual environments** y elige **tuist-macos** o **tuist-linux**. Elígelo antes de enviar la tarea: una sesión no puede moverse a otro entorno después. Dale una tarea a Devin, como por ejemplo:

```text
Build the app for the iOS Simulator and run its unit tests.
```

Desde Slack, nombra el outpost con `!outpost`:

```text
@Devin !outpost tuist-macos run the snapshot tests and fix the ones that fail
```

Para ejecutar nuevas sesiones en Tuist por defecto, un administrador de Devin elige el outpost en **Ajustes → Devin → Plataforma predeterminada**.

## Los agentes pueden conectarlo {#agents}

Un agente conectado al <.localized_link href="/guides/features/agentic-coding/mcp#devin">servidor MCP de Tuist</.localized_link> puede conectar Devin por ti con `connect_devin`, comprobar la conexión con `get_devin_integration` y desconectarlo con `disconnect_devin`. Aun así, te pedirá el token del usuario de servicio, porque solo un administrador de Devin puede crear uno.

## Inicio de sesión en Tuist {#tuist-login}

Las sesiones inician sesión en la cuenta de Tuist conectada por sí mismas, por lo que usan la <.localized_link href="/guides/features/cache">caché</.localized_link> de tu cuenta y reportan compilaciones y ejecuciones de tests como lo hace el CI. Cuando el CLI de Tuist o el plugin de Gradle no han iniciado sesión, intercambia la identidad de Devin de la sesión por una sesión de Tuist. La sesión obtiene acceso de CI a los proyectos de la cuenta, pero no puede crear sandboxes ni iniciar compilaciones remotas. Consulta <.localized_link href="/guides/server/authentication#devin-sessions">Sesiones de Devin</.localized_link>.

## Política de red {#network-policy}

Cuando un Devin [perfil de seguridad](https://docs.devin.ai/product-guides/security-profiles) restringe la red de una sesión, Tuist aplica su lista de permitidos en el sandbox de Linux de la sesión. La lista de permitidos reemplaza la <.localized_link href="/guides/features/sandboxes#egress-agents">política de salida</.localized_link> que tu cuenta de Tuist eligió para Devin; si una sesión no tiene una, se le aplica esa política o la predeterminada de la cuenta. El sandbox también siempre puede acceder a `*.devin.ai`, que necesita el worker de Devin, y a Tuist.

- **Se aplica cuando la sesión inicia y cada vez que se reactiva.** Un destino que apruebas mientras la sesión se ejecuta se habilita la próxima vez que se reactive. Una sesión que se reactiva sin restricciones conserva la lista de permitidos que tenía.
- **Los nombres coinciden exactamente o empiezan con `*.`.**  `*.example.com` también permite `example.com`. Las entradas con un `*` en otra posición, como `api-*.example.com`, permanecen bloqueadas y la sesión muestra cuáles son.
- **Las sesiones de macOS aún no están restringidas.** Comienzan con acceso abierto a internet y la sesión lo indica.

## Opciones {#options}

Envía estos junto con el token cuando te conectes a través de la API:

| Campo | Descripción |
| --- | --- |
| `xcode_version` | El <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> de las sesiones `tuist-macos`. |
| `max_sessions` | Sesiones que se ejecutan a la vez, de 1 a 100; 10 por defecto. |

`GET /api/accounts/my-org/sandboxes/devin-integration` muestra la conexión. Muestra `last_error` cuando Tuist no puede alcanzar a Devin o Devin rechaza el token, por ejemplo, después de que se eliminó el usuario de servicio. `DELETE /api/accounts/my-org/sandboxes/devin-integration` desconecta a Devin y elimina los sandboxes de sus sesiones.

## Cómo funciona {#how-it-works}

Devin ejecuta la orquestación: el bucle del agente, la planificación, la gestión de contexto y la inferencia. Tuist ejecuta la ejecución: los comandos de shell, las ediciones de archivos, el acceso a repositorios, las compilaciones y las ejecuciones de tests ocurren en el sandbox. Tuist sigue el [contrato de orquestación](https://docs.devin.ai/cloud/outposts/orchestration):

1. Tuist vigila tus outposts y reclama cada nueva sesión en unos pocos segundos.
2. Para cada reclamación, Tuist crea un sandbox en la plataforma del outpost o le devuelve a una sesión reanudada su propio sandbox, con sus archivos.
3. Tuist descarga el worker de Devin, `devin-remote`, en el sandbox, comprueba su checksum y lo inicia desde `~/devin`, donde Devin clona los repositorios de la sesión. El worker abre una conexión saliente a Devin, por lo que el sandbox no necesita una dirección pública. El sandbox solo recibe un token que sirve a su propia sesión, nunca el token del usuario de servicio.
4. Mientras la sesión trabaja, Tuist mantiene el sandbox activo. Cuando Devin pone la sesión a dormir, Tuist pausa el sandbox; cuando la sesión termina, Tuist la elimina.
5. Si Tuist no puede crear un sandbox, por ejemplo porque no hay ningún Mac libre, devuelve la sesión a la cola de Devin, muestra el motivo como un banner en la sesión y lo intenta de nuevo aproximadamente un minuto después.

Solo los administradores de la cuenta de Tuist pueden acceder al interior de estos sandboxes, porque los sandboxes contienen el token de la sesión.

## Límites {#limits}

- Se ejecutan hasta `max_sessions` sesiones a la vez. Las posteriores esperan en la cola de Devin hasta que termine una.
- Las herramientas de navegador y de uso del ordenador de Devin no están configuradas en el sandbox. Devin trabaja a través de su shell y editor, y puede controlar el Simulador de iOS con `xcrun simctl`.
- El sandbox de cada sesión cuenta para tu cuenta de Tuist como cualquier otro sandbox. Consulta <.localized_link href="/guides/features/sandboxes#pricing">Precios</.localized_link>.
