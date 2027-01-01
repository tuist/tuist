---
{
  "title": "Autenticación",
  "titleTemplate": ":title | Servidor | Guías | Tuist",
  "description": "Aprende a autenticarte con el servidor de Tuist desde la CLI."
}
---
# Autenticación {#authentication}

Para interactuar con el servidor, la CLI necesita autenticar las peticiones mediante [autenticación Bearer](https://swagger.io/docs/specification/authentication/bearer-authentication/). La CLI admite autenticarse como usuario, como cuenta o mediante un token OIDC.

## Como usuario {#as-a-user}

Cuando usas la CLI localmente en tu máquina, te recomendamos autenticarte como usuario. Para autenticarte como usuario, debes ejecutar el siguiente comando:

```bash
tuist auth login
```

El comando te guiará a través de un flujo de autenticación web. Una vez que te autentiques, la CLI almacenará un token de actualización de larga duración y un token de acceso de corta duración en `~/.config/tuist/credentials`. Cada archivo en el directorio representa el dominio frente al que te autenticaste, que por defecto debería ser `tuist.dev.json`. La información almacenada en ese directorio es confidencial, así que **asegúrate de mantenerla segura**.

La CLI buscará automáticamente las credenciales al hacer peticiones al servidor. Si el token de acceso ha caducado, la CLI usará el token de actualización para obtener uno nuevo.

> [!NOTE]
> Si tu organización usa inicio de sesión único, elige la opción de inicio de sesión empresarial en el navegador e introduce tu correo electrónico de trabajo. Tuist puede encontrar el proveedor a partir de tu membresía existente en la organización o de un <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">dominio de correo electrónico de inicio de sesión verificado</.localized_link>.

## Tokens OIDC {#oidc-tokens}

Para entornos de CI que admiten OpenID Connect (OIDC), Tuist puede autenticarse automáticamente sin que necesites gestionar secretos de larga duración. Al ejecutarse en un entorno de CI compatible, la CLI detectará automáticamente el proveedor del token OIDC e intercambiará el token proporcionado por la CI por un token de acceso de Tuist.

### Proveedores compatibles {#supported-ci-providers}

Tuist reconoce estos proveedores de CI y asigna sus tokens a los proyectos a través de la conexión de tu repositorio:

- GitHub Actions
- CircleCI

[Amp](#amp-orbs) los orbs se autentican a través de los workspaces de Amp que conectas a tu cuenta de Tuist, [Sesiones de Claude Code](#claude-code-sessions) a través de los entornos de Claude Code que conectas para ejecutar en Tuist Sandboxes, y [Sesiones de Devin](#devin-sessions) a través de la integración de Devin que las ejecuta en Tuist Sandboxes.

Cualquier otro proveedor de identidad que emita tokens de OpenID Connect puede autenticarse mediante una [política de confianza de identidad de carga de trabajo](#workload-identity-trust-policies) que configuras una vez para todos los proyectos actuales y futuros de tu cuenta, por ejemplo [Bitrise](#bitrise) o [Fly.io Machines](#flyio-machines).

### Configurar la autenticación OIDC {#setting-up-oidc-authentication}

Para GitHub Actions y CircleCI:

1. **Conecta tu repositorio a Tuist**: Sigue la <.localized_link href="/guides/integrations/gitforge/github">guía de integración de GitHub</.localized_link> para conectar tu repositorio de GitHub a tu proyecto de Tuist.

2. **Otorga el token de identidad**: en GitHub Actions, otorga al trabajo los permisos `permissions: id-token: write`; en CircleCI, habilita OIDC para el proyecto. A partir de Tuist 4.218.0, cuando la CLI no ha iniciado sesión y no se ha establecido `TUIST_TOKEN`, detecta el entorno de CI e intercambia el token de identidad en su primera solicitud, por lo que no se necesita un paso de inicio de sesión. Las versiones anteriores necesitan ejecutar `tuist auth login` primero, y aún puedes ejecutarlo para iniciar sesión explícitamente y fallar pronto si se rechaza el intercambio.

Consulta la <.localized_link href="/guides/integrations/continuous-integration">guía de integración continua</.localized_link> para ver ejemplos de configuración específicos del proveedor.

### Orbs de Amp {#amp-orbs}

[Amp](https://ampcode.com) los orbs pueden generar tokens OIDC que identifican su espacio de trabajo de Amp. Conecta un espacio de trabajo a tu cuenta de Tuist una vez, y la CLI de Tuist y las tareas Mix de `tuist_ex` en cualquier orb de ese espacio de trabajo iniciarán sesión por sí mismos, sin un token almacenado ni un paso de inicio de sesión:

1. Encuentra los ID: en un hilo del espacio de trabajo que se ejecuta en un orb, ejecuta `echo $AMP_WORKSPACE_ID $AMP_PROJECT_ID`.
2. En tu cuenta de Tuist, abre **Ajustes → Integraciones**, selecciona **Conectar workspace** en la tarjeta de Amp y pega el ID del workspace. Para admitir solo los orbs de un proyecto de Amp, pega también su ID de proyecto. Debes ser administrador o propietario de la cuenta.
3. Usa Tuist en los orbs del workspace. Cuando no hay sesión iniciada, la CLI o la tarea de Mix detecta el orb, genera un token con `amp orb id-token --audience https://tuist.dev` y lo intercambia por una sesión de Tuist. `tuist auth login` y `mix tuist.login` realizan el mismo intercambio de forma explícita.

Al igual que las configuraciones de confianza en [la guía de OIDC de Amp](https://ampcode.com/manual/orbs/oidc), Tuist verifica la firma de Amp en cada token y solo lo acepta si su audiencia es `https://tuist.dev`, su `token_use` es `exchanged`, su `workspace_id` coincide con un workspace conectado y, para una conexión limitada a un proyecto, su `project_id` coincide con ese proyecto. Su `sub` debe nombrar el mismo workspace y, para una conexión de proyecto, el mismo proyecto, como esos claims: `workspace:<workspace-id>:project:<project-id>:…`, que `amp orb id-token` genera por defecto.

Cada orb que una conexión admite obtiene acceso de CI a todos los proyectos actuales y futuros propiedad de la cuenta, incluidas las subidas a la caché. También obtiene el scope `account:sandboxes:write`, por lo que puede crear <.localized_link href="/guides/features/sandboxes">sandboxes</.localized_link> y ejecutar comandos en ellos como un miembro de la cuenta, por ejemplo, para compilar en un sandbox de macOS desde un orb de Linux. También obtiene el scope `account:remote_builds:write`, por lo que puede iniciar <.localized_link href="/guides/features/remote-builds">compilaciones remotas</.localized_link> de los proyectos de la cuenta con `tuist xcodebuild --remote` o `tuist gradle --remote`, seguirlas y cancelarlas, pero no cambiar los perfiles de runners, secretos o volúmenes. Conecta solo workspaces cuyos miembros confíes con ese acceso. Revisa el ID con cuidado: Tuist no puede confirmar que pertenezcas al workspace que conectas. Si un workspace está conectado a varias cuentas de Tuist, los orbs deben establecer `TUIST_OIDC_ACCOUNT` en la cuenta a la que quieren iniciar sesión; establecerlo en el entorno del proyecto de Amp también mantiene el inicio de sesión fijado a tu cuenta. Los hilos fuera de un workspace no tienen identidad de workspace y no pueden usar una conexión. Desconecta un workspace de la tarjeta de Amp para detener nuevos inicios de sesión; las sesiones que ya se emitieron permanecen válidas hasta que expiran después de una hora. Las sesiones no necesitan un token de actualización: cuando una está a punto de expirar, la CLI en el orb genera un nuevo token de Amp y lo intercambia de nuevo, por lo que los orbs de larga duración permanecen conectados mientras el workspace esté conectado.

Las políticas de confianza para el emisor de Amp que creaste antes de conectar un workspace siguen funcionando cuando configuras `TUIST_OIDC_ACCOUNT`.

### Sesiones de Claude Code {#claude-code-sessions}

Cada sesión en la nube de Claude Code en un entorno autoalojado lleva un token de identidad firmado por Anthropic (`CLAUDE_CODE_SESSION_ACCESS_TOKEN`). En los entornos que <.localized_link href="/guides/features/sandboxes/claude#claude-code">conectas para ejecutar en Tuist Sandboxes</.localized_link>, Tuist se lo pasa a la sesión como `TUIST_OIDC_TOKEN`, para que la CLI de Tuist y las tareas de Mix `tuist_ex` inicien sesión por sí mismas.

Tuist verifica la firma de Anthropic y acepta el token solo cuando es un token de sesión (`ccr:role` es `session_worker`) cuyo entorno, nombrado en su audiencia, está conectado a una cuenta de Tuist y habilitado. Cada sesión de un entorno conectado obtiene acceso de CI a todos los proyectos actuales y futuros propiedad de la cuenta, incluidas las subidas a la caché, y puede crear y usar los sandboxes de la cuenta e iniciar sus compilaciones remotas, como un miembro de la cuenta. Por lo tanto, cualquier persona a la que tu organización de Claude le permita usar el entorno puede publicar en tu caché, iniciar sandboxes, como un Mac para compilar, e iniciar compilaciones remotas. Las sesiones de Tuist de una sesión expiran después de una hora o con su token de identidad, lo que ocurra primero; el token es con el que comenzó la sesión y dura cuatro horas por defecto, por lo que una sesión más larga pierde el acceso a Tuist hasta que su siguiente mensaje lo reanuda en un nuevo runner. Desconecta o deshabilita el entorno para detener nuevos inicios de sesión.

### Sesiones de Devin {#devin-sessions}

Cada sesión de Devin tiene un token de identidad que Devin firma. En las sesiones que Tuist ejecuta en los outposts `tuist-linux` y `tuist-macos` de tu <.localized_link href="/guides/features/sandboxes/devin">integración de Devin</.localized_link>, la CLI de Tuist y el plugin de Gradle encuentran el token de la sesión, lo intercambian con Devin por uno dirigido a Tuist e inician sesión por sí mismos, sin un token almacenado ni un paso de inicio de sesión.

Tuist verifica la firma de Devin y acepta el token solo cuando su audiencia es `tuist`, su organización de Devin es la que está conectada a una cuenta de Tuist y Tuist ejecuta un sandbox para su sesión. La sesión obtiene acceso de CI a todos los proyectos actuales y futuros propiedad de la cuenta, incluidas las subidas a la caché, pero no tiene acceso a sandboxes ni compilaciones remotas, porque cualquier persona a la que tu organización de Devin le permita iniciar sesiones accede a ella. Desconecta Devin para detener nuevos inicios de sesión; las sesiones que ya se emitieron permanecen válidas hasta que expiran después de una hora.

### Políticas de confianza de identidad de carga de trabajo {#workload-identity-trust-policies}

Una política de confianza permite que las cargas de trabajo de otro proveedor de identidad, como una plataforma de despliegue, un clúster de Kubernetes o un sistema de CI autoadministrado, accedan a un proyecto sin un secreto de Tuist de larga duración. El proveedor debe:

- Ser accesible por HTTPS en una dirección pública. Tuist no sigue redirecciones y no se conecta a direcciones de red privadas o internas, incluidas las de los servidores de Tuist autoalojados.
- Emitir JWTs firmados con una clave asimétrica, por ejemplo `RS256` o `ES256`. Los tokens sin firmar y los tokens firmados con un secreto compartido (`HS256` y similares) se rechazan.
- Publicar sus claves de firma como un JSON Web Key Set (JWKS) en una URL HTTPS fija. La respuesta debe tener como máximo 64 KiB y contener como máximo 20 claves.
- Incluir una expiración (`exp`) en cada token.

Los emisores de GitHub Actions y CircleCI están reservados para el flujo basado en repositorios anterior y no se pueden usar en una política de confianza.

> [!NOTE]
> Para un despliegue autoalojado, aplica las migraciones de la base de datos y actualiza cada réplica del servidor de Tuist en ejecución antes de configurar las identidades de carga de trabajo o mover los trabajos a ellas. Luego, actualiza la CLI o la integración de Elixir a una versión que admita `TUIST_OIDC_TOKEN` y `TUIST_OIDC_ACCOUNT`. Los trabajos existentes de GitHub Actions y CircleCI siguen usando la autorización basada en repositorios y no requieren un identificador de cuenta. Antes de cambiar los trabajos de producción, verifica un intercambio de tokens de corta duración y una operación de caché con la carga de trabajo prevista. Para detener los nuevos intercambios, elimina la política; permite hasta una hora para que expiren los tokens de acceso de Tuist ya emitidos. Eliminar una política no revoca inmediatamente esos tokens.

#### Crear una política {#create-a-trust-policy}

En el dashboard de Tuist, abre la **Ajustes** > **Autenticación** y busca la sección de **Identidades de carga de trabajo** . Debes ser administrador de la cuenta (o el propietario de una cuenta personal). Cada cuenta puede tener hasta 20 políticas. Configura una identidad una vez para el acceso de CI a nivel de cuenta; no se requiere seleccionar ningún proyecto.

Usa el interruptor junto a **Identidades de carga de trabajo** para abrir el formulario de políticas. El interruptor empieza activado cuando la cuenta tiene identidades guardadas y se mantiene activado después de guardar. Empieza desactivado para cuentas sin identidades. La sección aparece debajo de **aprovisionamiento de SCIM** para organizaciones. Ocultar el formulario conserva tu borrador y no deshabilita la autenticación de carga de trabajo: las tarjetas de identidad guardada y el enlace a la documentación de configuración siguen visibles. Cada tarjeta muestra el nombre de la identidad, las URL del emisor y del JWKS, la audiencia, los claims exactos de JSON, el scope a nivel de cuenta y la hora de creación. Elimina una identidad usando la acción en su tarjeta.

Elige **Proveedor personalizado** para introducir los campos siguientes, o **Fly.io Machines** para generarlos a partir del slug de tu organización y los ID numéricos de organización y aplicación. La plantilla de Fly mantiene el emisor, la URL de JWKS y las claims generadas como editables en **Configuración avanzada**. Cambiar las plantillas o los valores de ayuda conserva los campos que hayas editado manualmente. Si tu emisor, la URL de JWKS o las claims anulan la plantilla, Tuist expande **Configuración avanzada** y muestra una advertencia para que puedas revisar la política que se guardará. Vuelve a **Proveedor personalizado** para continuar sin las ayudas de Fly. Las plantillas solo rellenan la configuración y no cambian cómo Tuist verifica los tokens.

| Campo | Descripción |
| --- | --- |
| Nombre | Una etiqueta para reconocer la política, única dentro de la cuenta. |
| URL del emisor | La claim `iss` del token. Debe coincidir exactamente, incluyendo cualquier barra final. |
| URL de JWKS | La URL HTTPS de las claves de firma del proveedor. Tuist usa esta URL directamente y no lee el documento de descubrimiento de OpenID Connect del proveedor, así que copia el `jwks_uri` de la documentación del proveedor o de `<issuer>/.well-known/openid-configuration`. |
| Audiencia | La audiencia para la que se debe emitir el token, `tuist` por defecto. El `aud` del token debe ser igual a ella o, cuando `aud` es una lista, contenerla. Usa un valor que solo Tuist acepte para que los tokens emitidos para otros servicios no se puedan reutilizar aquí. |
| Claims | Un objeto JSON con de 1 a 10 claims que el token debe contener, por ejemplo `{"sub": "system:serviceaccount:ci:builder"}`. La entrada JSON está limitada a 8 KiB. Los valores deben ser strings, enteros con signo de 64 bits o booleanos, y deben coincidir exactamente, incluyendo su tipo: `"123"` no coincide con `123`. Los objetos anidados, las listas y las claims de tiempo o de token como `iss`, `aud`, `exp`, `nbf`, `iat` y `jti` no están permitidas. |

Cada política otorga acceso de CI a **todos los proyectos actuales y futuros propiedad de la cuenta**, sin seleccionar proyectos individuales. Puedes configurar una identidad antes de crear el primer proyecto. Esto no otorga administración de la cuenta ni acceso a otra cuenta.

Cada carga de trabajo que pueda obtener un token con claims coincidentes puede acceder a todos esos proyectos, así que elige claims que el proveedor garantice y que nadie pueda reutilizar. Prefiere ID numéricos estables en lugar de nombres que se puedan renombrar o registrar de nuevo tras su eliminación.

> [!WARNING]
> En un proveedor de identidad compartido, vincula la política a tu organización o tenant **y** la aplicación, el proyecto o la cuenta de servicio previstos. El nombre de una rama como `main`, un entorno como `production` o un rol genérico por sí solo no es un límite de identidad: otro tenant puede obtener un token con los mismos valores. Por ejemplo, una política de GitLab.com debe incluir el `project_id` estable del proyecto previsto, no solo `ref`. Un token coincidente otorga acceso de CI a toda la cuenta, incluyendo escrituras en caché, por lo que una política que confíe en cargas de trabajo no relacionadas puede permitir el envenenamiento de caché.

Tuist otorga acceso solo para políticas cuya propia URL de JWKS contenga la clave que firmó el token, tras comprobar el emisor, la audiencia, la expiración, la hora de no-antes (con hasta 60 segundos de desfase de reloj) y cada claim. El token de CI emitido con una hora de duración es para toda la cuenta, no una instantánea de ID de proyecto: incluye los proyectos creados o transferidos a la cuenta después de la emisión. La autorización del proyecto sigue requiriendo la propiedad actual de la cuenta, por lo que transferir un proyecto fuera elimina su acceso bajo el token de esa cuenta.

#### Autenticar una carga de trabajo {#authenticate-a-workload}

1. Solicita un token de identidad a tu proveedor con la audiencia de la política.
2. Establece `TUIST_OIDC_TOKEN` con ese token y `TUIST_OIDC_ACCOUNT` con el handle de la cuenta de Tuist que posee el proyecto. La cuenta es necesaria para cada intercambio de política de confianza. Solo selecciona dónde buscar y no otorga nada por sí sola.
3. Ejecuta Tuist. Cuando no hay `TUIST_TOKEN` ni credenciales almacenadas válidas disponibles, la CLI y la integración de Elixir intercambian el token automáticamente. `tuist auth login` y `mix tuist.login` realizan el mismo intercambio de forma explícita.

El token de acceso de Tuist resultante tiene solo el grupo de scope `ci` y cubre todos los proyectos actuales y futuros propiedad de la cuenta seleccionada. Los intercambios fallan si más de 20 políticas en la cuenta coinciden con el mismo token o si usan más de dos URL de JWKS diferentes.

Tuist no renueva estas sesiones. Los tokens de acceso expiran después de una hora y no tienen token de renovación. Los tokens de identidad del proveedor suelen ser válidos solo por unos minutos, así que mantener un `TUIST_OIDC_TOKEN` antiguo no es una estrategia de renovación: para trabajos que duren más de una hora, solicita un nuevo token de identidad e inicia sesión de nuevo antes de que expire la sesión de Tuist. Eliminar una política detiene los nuevos intercambios, pero los tokens de acceso que ya se emitieron siguen siendo válidos hasta que expiren.

Tuist almacena en caché las claves de firma de un proveedor durante hasta 15 minutos después de una obtención exitosa en una caché dedicada y de tamaño limitado. Las entradas pueden ser expulsadas antes y volver a obtenerse. Las obtenciones fallidas no se almacenan en caché. Si tu proveedor rota las claves, debe publicar la nueva clave en su JWKS al menos 15 minutos antes de firmar tokens con ella, porque los tokens firmados con una clave que no está en el conjunto en caché se rechazan hasta que la caché expira. Los tokens sin un ID de clave (`kid`) se aceptan solo cuando el JWKS contiene una única clave de firma elegible. Cuando hay un ID de clave presente en el JWKS, debe ser un string de como máximo 256 bytes.

> [!NOTE]
> `TUIST_OIDC_TOKEN` es un token de entrada genérico, no una forma de eludir la confianza del servidor. Tiene prioridad sobre la detección del proveedor de CI, y el servidor sigue aceptando solo los proveedores integrados y las identidades con una política de confianza coincidente. No pongas un token de identidad en `TUIST_TOKEN`, que espera una credencial de Tuist.

Si el intercambio falla, comprueba que el emisor, la audiencia y cada claim en la política coincidan exactamente con el token, que la URL de JWKS sirva la clave que firmó el token, que la política no haya sido eliminada y que `TUIST_OIDC_ACCOUNT` nombre la cuenta que posee el proyecto. Para evitar exponer qué identidades son de confianza, Tuist devuelve el mismo error para todos estos casos.

### Plataformas de agentes de IA {#ai-agent-platforms}

La **Plataforma de agentes de IA (Workload Authorization Grant)** La plantilla crea un tipo de política diferente. Se basa en una plataforma de agentes, como Claude Managed Agents, cuyos agentes intercambian Workload Authorization Grants para obtener acceso de solo lectura a la cuenta a través del servidor MCP, no para acceso de CI. Requiere una URL de emisor y al menos un claim que la plataforma firma, como `tenant`: Tuist descubre las claves del emisor y exige que las concesiones dirigidas a esta instancia tengan un `aud_tenant` que identifique la cuenta. Ver [Agentes en plataformas de agentes de IA](/en/docs/guides/features/agentic-coding/mcp#workload-authorization-grants).

### Bitrise {#bitrise}

Las compilaciones de Bitrise se autentican a través de una política de confianza. El repositorio que nombra un token de identidad de Bitrise proviene de la configuración de la aplicación de Bitrise, que cualquier administrador de la aplicación puede establecer en cualquier repositorio, por lo que Tuist no otorga acceso por repositorio para Bitrise. En su lugar, confía en tu propio espacio de trabajo o aplicación de Bitrise:

1. Encuentra el slug de tu espacio de trabajo en Bitrise en **Configuración del espacio de trabajo**, o el slug de tu aplicación en la URL del proyecto.
2. Crea una política de confianza con el emisor `https://token.builds.bitrise.io`, la URL de JWKS `https://token.builds.bitrise.io/.well-known/jwks`, la audiencia `tuist` y claims que nombren tu espacio de trabajo o aplicación, por ejemplo `{"workspace_slug": "<workspace-slug>"}`, `{"app_slug": "<app-slug>"}`, o `{"sub": "app:<app-slug>:workflow:<workflow>"}`. Tuist rechaza las políticas de Bitrise que no incluyan ninguno de estos.
3. En el flujo de trabajo de Bitrise, añade el **Get OIDC Identity Token** con la audiencia `tuist` y establece `TUIST_OIDC_ACCOUNT` en el identificador de tu cuenta de Tuist.

> [!IMPORTANTE]
> Hasta el 10 de enero de 2027, las compilaciones de Bitrise de unas pocas cuentas que hemos contactado seguirán teniendo acceso a los proyectos conectados al repositorio de GitHub correspondiente a los nombres de sus aplicaciones de Bitrise cuando no configuren `TUIST_OIDC_ACCOUNT`. Todas las demás compilaciones de Bitrise necesitan una política de confianza, y a partir del 11 de enero de 2027, las de estas cuentas también.

Al igual que con otras políticas de confianza, una compilación de Bitrise que coincida obtiene acceso de CI a todos los proyectos actuales y futuros de la cuenta, incluidas las escrituras en la caché. No te fíes de `repository_*`, `branch` o `workflow` por sí solos, ya que los usuarios de Bitrise eligen sus valores. Si la aplicación compila pull requests de forks, añade también el claim `from_fork` con el valor exacto que lleva un token de una de tus propias compilaciones, para que las compilaciones del código de otras personas no coincidan. Establecer `TUIST_OIDC_ACCOUNT` requiere Tuist 4.215.0 o posterior, `tuist_ex` o el plugin de Gradle; configúralo para todo el flujo de trabajo, por ejemplo bajo `app: envs:` en `bitrise.yml`.

### Fly.io Machines {#flyio-machines}

[Fly.io admite la identidad de carga de trabajo de OIDC](https://docs.fly.io/reference/openid-connect/). Una Machine puede solicitar un token de identidad firmado y de corta duración desde su socket Unix local `/.fly/api`, sin necesidad de un token de la API de Fly ni de un secreto de Tuist de larga duración. Los tokens de Fly identifican una organización y una aplicación, no un repositorio de código fuente, por lo que debes usar una política de confianza en lugar de conectar un repositorio de GitHub:

1. Obtén el emisor (`iss`), el ID de la organización (`org_id`) y el ID de la aplicación (`app_id`) a partir de un token de identidad emitido dentro de tu Fly Machine. El emisor es `https://oidc.fly.io/<organization-slug>`. Usa los ID numéricos, no los nombres de la organización o de la aplicación.
2. [Crea una política de confianza](#create-a-trust-policy) usando la **Fly.io Machines** plantilla e introduce el slug de la organización y ambos ID numéricos. Rellena los valores a continuación y mantiene los ID como cadenas. También puedes introducirlos manualmente usando **Proveedor personalizado**; mantén las comillas alrededor de los ID en los claims.

   | Campo | Valor |
   | --- | --- |
   | URL del emisor | `https://oidc.fly.io/<organization-slug>` |
   | URL de JWKS | `https://oidc.fly.io/<organization-slug>/.well-known/jwks` |
   | Audiencia | `tuist` |
   | Claims | `{"org_id": "<organization-id>", "app_id": "<application-id>"}` |

3. Dentro de la Machine, establece `TUIST_OIDC_ACCOUNT` con el handle de la cuenta de Tuist que posee el proyecto (no el slug de la organización de Fly), solicita un token con la audiencia `tuist` y pásalo a `tuist auth login` usando `TUIST_OIDC_TOKEN`:

```bash
set -euo pipefail
export TUIST_OIDC_ACCOUNT="my-tuist-account"

TUIST_OIDC_TOKEN="$(curl --fail --silent --show-error \
  --unix-socket /.fly/api \
  -X POST http://localhost/v1/tokens/oidc \
  -H 'Content-Type: application/json' \
  --data '{"aud":"tuist"}')"
export TUIST_OIDC_TOKEN

tuist auth login
unset TUIST_OIDC_TOKEN
```

Para la configuración inicial, puedes inspeccionar solo los campos de identidad localmente, después de exportar el token y antes de desestablecerlo. Esto decodifica los claims para la configuración; Tuist verifica la firma por separado durante la autenticación:

```bash
python3 - <<'PY'
import base64, json, os
payload = os.environ["TUIST_OIDC_TOKEN"].split(".")[1]
claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
print(json.dumps({key: claims[key] for key in ("iss", "org_id", "app_id")}, indent=2))
PY
```

No imprimas ni hagas commit del token en sí. Cada Machine en la aplicación autorizada de Fly puede autenticarse en todos los proyectos actuales y futuros de la cuenta de Tuist. Crea una política separada para cada aplicación adicional. Los tokens de identidad de Fly expiran después de unos diez minutos, por lo que en las Machines de larga duración debes solicitar uno nuevo y ejecutar `tuist auth login` de nuevo antes de que expire la sesión de Tuist de una hora.

### Scopes de tokens de OIDC {#oidc-token-scopes}

A los tokens OIDC se les otorga el grupo de scopes `ci`. Para GitHub Actions y CircleCI, esto proporciona acceso a todos los proyectos conectados al repositorio. Para los workspaces de Amp conectados, los entornos de Claude Code conectados, las sesiones de Devin y las políticas de confianza de identidad de carga de trabajo, incluida la de Bitrise, esto proporciona acceso a todos los proyectos actuales y futuros propiedad de la cuenta seleccionada, sin otorgar creación de proyectos, administración de proyectos, administración de runners o administración de miembros de la cuenta. Consulta [Grupos de scopes](#scope-groups) para obtener más detalles sobre lo que incluye el scope `ci`.

> [!TIP]
> **Ventajas de seguridad**
>
> La autenticación de OIDC es más segura que los tokens de larga duración porque:
> - No hay secretos que rotar o gestionar
> - Los tokens son de corta duración
> - La autenticación está vinculada a la identidad de tu repositorio o a una identidad de carga de trabajo autorizada explícitamente


## Autenticación del plugin de Gradle {#gradle-plugin-authentication}

El plugin de Gradle usa el estado de autenticación de la CLI de Tuist y no define un flujo de inicio de sesión separado. Autentícate una vez con la CLI y el plugin reutilizará esas credenciales. En CI, también puede autenticarse con OIDC sin la CLI, como se describe a continuación.

Para la configuración del proyecto y del servidor, incluyendo `project` y `url`, usa la referencia canónica de <.localized_link href="/references/tuist-toml">tuist.toml</.localized_link>.

Para uso local, ejecuta:

```bash
tuist auth login
```

Para CI, usa cualquiera de:

- <.localized_link href="/guides/server/authentication#setting-up-oidc-authentication">Autenticación de OIDC</.localized_link> (recomendado cuando esté disponible)
- <.localized_link href="/guides/server/authentication#continuous-integration">Autenticación por token de cuenta</.localized_link> mediante `TUIST_TOKEN`

Con OIDC, el plugin no necesita un paso de inicio de sesión ni la CLI de Tuist en el runner. En GitHub Actions (con `permissions: id-token: write`) y CircleCI, con una [política de confianza de Bitrise](#bitrise), en una [sesión de Devin](#devin-sessions), o con un `TUIST_OIDC_TOKEN` y `TUIST_OIDC_ACCOUNT` de una <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">política de confianza de identidad de carga de trabajo</.localized_link>, el plugin intercambia el token de identidad por sí mismo cuando no están presentes ni `TUIST_TOKEN` ni credenciales almacenadas. Mantiene la sesión en memoria para la compilación y nunca la escribe en el archivo de credenciales. `TUIST_TOKEN` tiene prioridad sobre las credenciales almacenadas, y ambas tienen prioridad sobre OIDC.

Para servidores de Tuist autoalojados, define la URL del servidor en `tuist.toml` (por ejemplo, `url = "https://tuist.your-company.com"`) y ejecuta el flujo de inicio de sesión estándar. La URL se resuelve desde el mismo archivo de configuración que usa el plugin.

Una vez configurada la autenticación, ejecuta tus comandos y tareas de caché de Gradle con normalidad.

## Tokens de cuenta {#account-tokens}

Para entornos de CI que no admiten OIDC, o cuando necesitas un control detallado sobre los permisos, puedes usar tokens de cuenta. Los tokens de cuenta te permiten especificar exactamente a qué ámbitos y proyectos puede acceder el token.

### Crear un token de cuenta {#creating-an-account-token}

La forma más sencilla de crear un token de cuenta es desde el panel de control:

1. Abre la organización en el panel de control de Tuist.
2. Ve a **Ajustes** > **Tokens**.
3. Selecciona **Generar token**.
4. Elige un nombre, una caducidad opcional, el acceso a proyectos y los ámbitos que necesita el token.
5. Copia el valor del token generado antes de cerrar el diálogo. Los valores de los tokens solo se muestran una vez.

También puedes crear tokens de cuenta desde la CLI, lo cual es útil para scripts o automatización:

```bash
tuist account tokens create account-handle \
  --scopes account:cache:write project:cache:read project:cache:write \
  --name ci-cache-token \
  --expires 1y
```

> [!IMPORTANTE]
> Reemplaza `account-handle` con el handle de la cuenta que posee los proyectos a los que quieres que el token acceda. Puede ser una cuenta de organización, no necesariamente tu cuenta personal.

El comando acepta las siguientes opciones:

| Opción | Descripción |
| --- | --- |
| `--scopes` | Obligatorio. Lista de ámbitos separados por espacios para otorgar al token. |
| `--name` | Obligatorio. Un identificador único para el token (de 1 a 32 caracteres, solo alfanuméricos, guiones y guiones bajos). |
| `--expires` | Opcional. Cuándo debe expirar el token. Usa un formato como `30d` (días), `6m` (meses) o `1y` (años). Si no se especifica, el token nunca expira. |
| `--projects` | Limita el token a handles de proyectos específicos. Si no se especifica, el token tiene acceso a todos los proyectos. |

### Ámbitos disponibles {#available-scopes}

| Ámbito | Descripción |
| --- | --- |
| `account:audit_log:read` | Lee el <.localized_link href="/guides/server/accounts-and-projects#audit-log">registro de auditoría</.localized_link> de la cuenta. El token necesita acceso a todos los proyectos |
| `account:cache:read` | Descargar binarios en caché con ámbito de cuenta |
| `account:cache:write` | Subir binarios en caché con ámbito de cuenta |
| `account:members:read` | Leer miembros de la cuenta |
| `account:members:write` | Gestionar miembros de la cuenta |
| `account:pulse:write` | Enviar errores al Pulse de la cuenta desde un SDK de Sentry, usando el token como clave DSN |
| `account:registry:read` | Leer del registro de paquetes de Swift |
| `account:registry:write` | Publicar en el registro de paquetes de Swift |
| `account:remote_builds:write` | Inicia, sigue y cancela <.localized_link href="/guides/features/remote-builds">compilaciones remotas</.localized_link> de los proyectos de la cuenta, sin administrar perfiles de runners, secretos o volúmenes |
| `account:runners:read` | Leer trabajos, flujos de trabajo, perfiles y volúmenes del runner |
| `account:runners:write` | Gestionar perfiles del runner y eliminar volúmenes del runner |
| `account:sandboxes:write` | Crear sandboxes y ejecutar comandos en ellos, como un miembro de la cuenta |
| `account:secrets:read` | Lista los <.localized_link href="/guides/features/remote-builds#secrets">vaults</.localized_link> de la cuenta, sus secretos, qué los recibe y su log. Nunca los valores |
| `account:secrets:write` | Crea y elimina los vaults de la cuenta, cambia los valores de sus secretos, elimina secretos y desconecta vaults. Solo alguien que ha iniciado sesión puede añadir un secreto o conectar un vault |
| `project:previews:read` | Descargar previsualizaciones |
| `project:previews:write` | Subir previsualizaciones |
| `project:admin:read` | Leer proyectos y sus ajustes |
| `project:admin:write` | Crear, actualizar y eliminar proyectos. Crear un proyecto requiere un token con acceso a todos los proyectos |
| `project:cache:read` | Descargar binarios en caché |
| `project:cache:write` | Sube binarios en caché y limpia la caché remota |
| `project:bundles:read` | Ver paquetes |
| `project:bundles:write` | Subir paquetes |
| `project:tests:read` | Leer resultados de tests |
| `project:tests:write` | Subir resultados de tests |
| `project:builds:read` | Leer análisis de compilaciones |
| `project:builds:write` | Subir análisis de compilaciones |
| `project:runs:read` | Leer ejecuciones de comandos, sin sus archivos de sesión |
| `project:runs:write` | Crear y actualizar ejecuciones de comandos, y descargar sus archivos de sesión |

### Grupos de scopes {#scope-groups}

Los grupos de scopes ofrecen una forma cómoda de conceder múltiples scopes relacionados con un solo identificador. Cuando usas un grupo de scopes, este se expande automáticamente para incluir todos los scopes individuales que contiene.

El grupo `ci` y la autenticación OIDC de CI pueden leer y escribir en la caché remota. A partir del 4 de enero de 2027 no podrán limpiarla, así que elimina `tuist clean --remote` de los pipelines de CI: `tuist cache` sube solo lo que falta. Para limpiarla intencionadamente, usa un token de proyecto o un token de cuenta creado con el propio scope `project:cache:write`.

| Grupo de scopes | Scopes incluidos |
| --- | --- |
| `ci` | `account:cache:write`, `project:cache:write`, `project:previews:write`, `project:bundles:write`, `project:tests:write`, `project:builds:write`, `project:runs:write` |
| `mcp` | `project:cache:read`, `project:previews:read`, `project:bundles:read`, `project:tests:read`, `project:builds:read`, `project:runs:read` |

### Integración continua {#continuous-integration}

Para entornos de CI que no admiten OIDC, crea un token de cuenta con el grupo de scopes `ci` para autenticar tus flujos de trabajo de CI. En el panel, selecciona el **CI** preajuste al generar el token.

También puedes crear el mismo token desde la CLI:

```bash
tuist account tokens create account-handle --scopes ci --name ci
```

Esto crea un token con todos los scopes necesarios para las operaciones típicas de CI (caché, Previews, paquetes, tests, compilaciones y ejecuciones). Guarda el token generado como un secreto en tu entorno de CI y configúralo como la variable de entorno `TUIST_TOKEN`.

### Gestionar tokens de cuenta {#managing-account-tokens}

Abre **Ajustes** > **Tokens** en el panel de la cuenta para ver los tokens de cuenta, inspeccionar los scopes y el acceso a proyectos de un token, y revocar tokens durante la rotación.

Para listar todos los tokens de una cuenta:

```bash
tuist account tokens list account-handle
```

Para revocar un token por su nombre:

```bash
tuist account tokens revoke account-handle ci-cache-token
```

### Usar tokens de cuenta {#using-account-tokens}

Se espera que los tokens de cuenta se definan como la variable de entorno `TUIST_TOKEN`:

```bash
export TUIST_TOKEN=your-account-token
```

> [!TIP]
> **Cuándo usar tokens de cuenta**
>
> Usa tokens de cuenta cuando necesites:
> - Autenticación en entornos de CI que no admiten OIDC
> - Control detallado sobre las operaciones que puede realizar el token
> - Un token que puede acceder a múltiples proyectos dentro de una cuenta
> - Tokens con límite de tiempo que expiran automáticamente
