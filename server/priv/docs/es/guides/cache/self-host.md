---
{
  "title": "Alojamiento propio",
  "titleTemplate": ":title | Caché | Guías | Tuist",
  "description": "Aprende a alojar tus propios nodos de caché de Tuist y a replicarlos con la malla alojada por Tuist."
}
---

# Aloja tu propia caché {#self-host-cache}

La caché de Tuist funciona como una **malla de nodos** que replican artefactos entre sí. Puedes ejecutar tus propios nodos de caché en tu infraestructura para que la caché esté junto a tus desarrolladores y CI, reduciendo la distancia de red que, de otro modo, consumiría la velocidad que la caché pretende ofrecer.

Un nodo de alojamiento propio es un único contenedor (`ghcr.io/tuist/kura`) que almacena artefactos en el disco local y, al unirse a una malla de pares, se comunica con el resto de la malla a través del puerto interno de pares. Tuist actúa como el **plano de control**: , autentica el tráfico, aprovisiona la capacidad de caché gestionada y mide el uso. Nunca accede al interior de tus nodos.

> [!NOTE]
> Alojar nodos de caché propios requiere un **plan Enterprise**.
>
> Los nodos se conectan al servidor de Tuist alojado (`https://tuist.dev`) o a un servidor de Tuist de alojamiento propio. Alojar el propio servidor de Tuist requiere una licencia de servidor independiente. Consulta la <.localized_link href="/guides/server/self-host/server">guía de alojamiento propio del servidor</.localized_link>.

## Dos topologías {#topologies}

Hay dos formas de ejecutar nodos de alojamiento propio, y la que obtengas depende totalmente de si tu cuenta también ejecuta una **región de caché** gestionada por Tuist.

### Puente: malla alojada por Tuist + tus nodos {#topology-bridged}

Tu cuenta ejecuta al menos una región de caché gestionada por Tuist, y tus nodos de alojamiento propio **se unen a esa malla**. Las escrituras en tus nodos se propagan continuamente a la malla gestionada, y un nodo se calienta con la caché existente de la malla gestionada al unirse. Esto coloca una caché de baja latencia junto a tus runners (que realizan la mayoría de las escrituras), mientras que sus escrituras alimentan la caché compartida. Ten en cuenta que los nuevos artefactos escritos en otra parte de la malla gestionada **después** de que un nodo se haya unido aún no se propagan continuamente de vuelta a él; esta es una mejora planificada.

Esta es la opción adecuada si quieres la velocidad de una caché local sin renunciar a la caché gestionada compartida y siempre activa.

### Independiente: solo tus nodos {#topology-standalone}

Tu cuenta ejecuta **ninguna** región de caché gestionada. Tus nodos forman su propia malla aislada en tu infraestructura. Tuist sigue sabiendo que tus nodos existen (por lo que el uso se mide), pero **no se intercambian datos con ninguna malla gestionada por Tuist**, porque no existe ninguna. La pertenencia a la malla de pares y la replicación ocurren enteramente dentro de tus propios nodos.

```mermaid
graph LR
  subgraph Bridged
    direction LR
    M[Tuist-managed mesh] <-->|replicate| N1[Your node]
  end
  subgraph Standalone
    direction LR
    N2[Your node] <-->|replicate| N3[Your node]
  end
```

La diferencia clave en la configuración es que la topología **puente** utiliza **registro**, , donde el nodo genera su par de claves al arrancar y Tuist emite su certificado de malla, mientras que la **independiente** no tiene certificado de malla emitido por Tuist. Un único nodo independiente puede ejecutarse con TLS de pares deshabilitado; una malla independiente de varios nodos utiliza material TLS de pares que tú proporcionas.

## Configura el endpoint de la CLI {#cli-endpoint}

La caché gestionada de Tuist usa `https://<account>.cache.tuist.dev`. Con un servidor de Tuist autoalojado, la CLI recupera la URL de la caché de la `TUIST_CACHE_ENDPOINTS` configuración. Establécela en la URL de tu servidor de caché principal o balanceador de carga. Si contiene varias URL, se usará la primera.

Al conectar nodos de caché privados o personalizados al **servidor de Tuist alojado**, configura un endpoint explícito en las shells de los desarrolladores y en el CI:

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

Esta anulación tiene prioridad en cualquier tipo de servidor y es opcional para un servidor de Tuist autoalojado. Para el demonio de caché de Xcode, vuelve a ejecutar `tuist setup cache` después de configurarlo para que el LaunchAgent reciba el entorno actualizado. Para varios nodos, usa tu balanceador de carga o el nombre de enrutamiento DNS.

## Requisitos previos {#prerequisites}


- Docker y Docker Compose (o cualquier otro runtime de contenedores)
- Un servidor de Tuist en ejecución (alojado o autoalojado)
- Espacio en disco para la caché. Un nodo puente descarga **toda la** malla de la cuenta al unirse por primera vez, así que dimensiona el volumen de datos en consecuencia.

## Proporciona un cliente del plano de control {#control-plane-client}

Un nodo utiliza las credenciales de un cliente del plano de control para autenticar las solicitudes de caché (introspección de tokens), informar al panel de control y reportar el uso. No **es** la forma en que los clientes se enrutan a tus nodos en un servidor de Tuist autoalojado (consulta [Cómo los clientes acceden a tus nodos](#routing)).

Para un despliegue totalmente autoalojado, genera un **ID de cliente UUID** y un secreto aleatorio, y luego configura el mismo par en el servidor de Tuist y en cada nodo de Kura:

```bash
KURA_CONTROL_PLANE_CLIENT_ID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
KURA_CONTROL_PLANE_CLIENT_SECRET="$(openssl rand -base64 32)"
```

Establece esos valores como `KURA_CONTROL_PLANE_CLIENT_ID` y `KURA_CONTROL_PLANE_CLIENT_SECRET` en el entorno del servidor de Tuist, y luego usa los mismos valores en la configuración de Kura a continuación. Los latidos de registro incluyen `KURA_TENANT_ID`, la identidad de caché permanente de la cuenta, para que el servidor pueda adjuntar el nodo a la cuenta correcta incluso después de cambiar el nombre de la cuenta.

> [!WARNING]
> El ID de cliente debe ser un UUID sin `kura_` prefijo. Los ID que no son UUID hacen que la introspección de tokens falle con HTTP `400`, incluso cuando las credenciales coinciden en ambos servicios.

Si te estás conectando al `tuist.dev` servidor alojado, o si quieres una credencial por cuenta que se pueda rotar desde la interfaz, abre la **Caché** página de la cuenta, elige **Generar credencial**, y copia el `client_id` más el `secret`secreto de un solo uso. En el servidor alojado, generar una credencial para un nodo autoalojado requiere un plan Enterprise.

## Elegir el tenant permanente {#permanent-tenant}

`KURA_TENANT_ID` es una identidad permanente de almacenamiento y entre pares, derivada inicialmente del identificador original de la cuenta. Para una cuenta que nunca ha sido renombrada, coincide con el identificador actual. **Conserva su valor original tras cambiar el nombre de una cuenta**, incluido al añadir nodos de reemplazo u otro nodo a la misma malla. Por ejemplo, cambiar el nombre de `original` a `renamed` deja `KURA_TENANT_ID=original` en cada nodo. Cambiarlo selecciona un espacio de nombres de claves de objeto diferente; cambiar el nombre de la cuenta no migra los artefactos almacenados ni la identidad del par.

Un nodo con autorización también debe conocer el nuevo nombre, o rechazará las solicitudes bajo ambos nombres. Lee <.localized_link href="/guides/features/cache/self-hosting#authorize-requests">Autorizar solicitudes</.localized_link> antes de cambiar el nombre de una cuenta.

Reemplaza `<permanent-kura-tenant>` en los ejemplos siguientes con el tenant permanente, no con el nuevo nombre. Reutiliza el tenant de un nodo existente configurado correctamente, o el `tenant_id` devuelto por el registro. Un operador de un servidor de Tuist autoalojado puede inspeccionar el campo `kura_tenant_id` de la base de datos de la cuenta. No infieras el valor a partir de la URL de una cuenta renombrada.

Con una credencial válida del plano de control a nivel de despliegue, el registro y el descubrimiento de pares devuelven **409 Conflict** con `error: "tenant_mismatch"` y `expected_tenant_id` si el nodo proporciona un identificador actual o retenido que difiere de su tenant permanente. No registran el nodo ni sustituyen silenciosamente una identidad de almacenamiento diferente. Las credenciales no válidas y los tenants desconocidos siguen devolviendo **401 Unauthorized** sin revelar un tenant. Si un nodo ya ha escrito datos con un tenant diferente, revisa su configuración y el historial de almacenamiento antes de cambiarlo; la respuesta de error no realiza una migración de almacenamiento.

## Cómo los clientes acceden a tus nodos {#routing}

Configura la URL de la caché [arriba](#cli-endpoint) para que las máquinas de los desarrolladores y el CI puedan acceder a tus nodos. Para informar de la dirección y el estado de preparación de cada nodo en el panel, establece `KURA_REGISTRATION_URL` y `KURA_ADVERTISED_HTTP_URL` en el nodo.

## Configuración en modo puente {#bridged-setup}

El nodo se registra en el arranque: genera un par de claves localmente (la clave privada nunca sale de tu infraestructura), envía una solicitud de firma de certificado y recibe su certificado firmado, la CA de la cuenta y la dirección de la pasarela de la malla gestionada. **No proporcionas ningún material TLS**. El registro lo escribe en el volumen montado.

```yaml
# docker-compose.yml
services:
  kura:
    image: ghcr.io/tuist/kura:<version>
    restart: unless-stopped
    ports:
      - "4000:4000"   # HTTP cache: your developers and CI point here
      - "7443:7443"   # mesh peer port
    environment:
      # Enroll and join the managed mesh
      KURA_ENROLL_ON_BOOT: "1"
      KURA_CONTROL_PLANE_URL: "https://tuist.dev"
      KURA_CONTROL_PLANE_CLIENT_ID: "<client_id>"
      KURA_CONTROL_PLANE_CLIENT_SECRET: "<secret>"
      KURA_TENANT_ID: "<permanent-kura-tenant>"

      # Report the node’s address and readiness to the dashboard
      KURA_REGISTRATION_URL: "https://tuist.dev/_internal/kura/mesh/registrations"
      KURA_ADVERTISED_HTTP_URL: "https://kura.acme.internal"   # where your CLI/CI reach the cache
      KURA_NODE_URL: "https://kura.acme.internal:7443"         # this node's peer identity on your network
      KURA_REGION: "office"

      # Ports and storage. KURA_PORT serves both the HTTP cache API and REAPI
      # gRPC (h2c) on one listener. Enrollment writes the TLS files into
      # KURA_INTERNAL_TLS_* on first boot.
      KURA_PORT: "4000"
      KURA_INTERNAL_PORT: "7443"
      KURA_INTERNAL_TLS_CA_CERT_PATH: "/tls/ca.pem"
      KURA_INTERNAL_TLS_CERT_PATH: "/tls/tls.crt"
      KURA_INTERNAL_TLS_KEY_PATH: "/tls/tls.key"
      KURA_DATA_DIR: "/var/cache/kura"
      KURA_TMP_DIR: "/var/cache/kura/tmp"
      KURA_OTEL_SERVICE_NAME: "kura-acme"
      KURA_OTEL_DEPLOYMENT_ENVIRONMENT: "onprem"

      # Authenticate the HTTP cache API. The Tuist hook ships in the image at
      # this path; it introspects each token against the control plane using the
      # control-plane client above, so only valid Tuist tokens for this account
      # can read or write. No JWT verifier secret is involved.
      KURA_AUTH_ENABLED: "1"
      KURA_AUTH_TUIST_URL: "https://tuist.dev"
    volumes:
      - kura-tls:/tls            # empty; enrollment populates it
      - kura-data:/var/cache/kura
volumes:
  kura-tls: {}
  kura-data: {}
```

Lo que proporcionas: el cliente del plano de control, las dos direcciones (`KURA_NODE_URL`, `KURA_ADVERTISED_HTTP_URL`) en tu red y dos volúmenes vacíos con permisos de escritura. Todo lo demás (el par de claves, el certificado, la CA de la cuenta y la dirección de la malla gestionada) se aprovisiona automáticamente en el arranque.

## Configuración independiente {#standalone-setup}

Al no haber una región gestionada, no existe una CA de malla emitida por Tuist, por lo que el registro no aplica (el endpoint de registro devuelve `503 ca_unavailable`). El nodo utiliza tu servidor de Tuist para la autenticación por token, los latidos de registro en el panel y los informes de uso.

```yaml
# docker-compose.yml for a single node connected to a self-hosted Tuist server
services:
  kura:
    image: ghcr.io/tuist/kura:<version>
    restart: unless-stopped
    ports:
      - "4000:4000"
      - "7443:7443"
    environment:
      KURA_TENANT_ID: "<permanent-kura-tenant>"
      KURA_NODE_URL: "http://kura-1.acme.internal:7443"
      KURA_PEERS: ""   # single node: disable static peer discovery
      KURA_REGION: "office"

      # Authenticate cache requests against the self-hosted Tuist server.
      # Use the same values configured on the Tuist server, or a per-account
      # credential from the Cache page.
      KURA_CONTROL_PLANE_CLIENT_ID: "<client_id>"
      KURA_CONTROL_PLANE_CLIENT_SECRET: "<secret>"
      KURA_AUTH_ENABLED: "1"
      KURA_AUTH_TUIST_URL: "https://tuist.acme.internal"

      # Register the client-facing cache URL with the Tuist server.
      KURA_REGISTRATION_URL: "https://tuist.acme.internal/_internal/kura/mesh/registrations"
      KURA_ADVERTISED_HTTP_URL: "https://kura.acme.internal"

      KURA_PORT: "4000"
      KURA_INTERNAL_PORT: "7443"
      KURA_DATA_DIR: "/var/cache/kura"
      KURA_TMP_DIR: "/var/cache/kura/tmp"
      KURA_OTEL_SERVICE_NAME: "kura-acme"
      KURA_OTEL_DEPLOYMENT_ENVIRONMENT: "onprem"
    volumes:
      - kura-data:/var/cache/kura
volumes:
  kura-data: {}
```

Para un único nodo, deja el TLS entre pares sin configurar y establece `KURA_PEERS` como una cadena vacía. Cuando `KURA_PEERS` no está configurado, Kura inicializa el descubrimiento estático de pares desde `KURA_NODE_URL` y comprueba periódicamente el `/_internal/status` endpoint. Con el TLS entre pares desactivado, `KURA_NODE_URL` debe usar el `http://` esquema incluso cuando el nodo es accesible a través de un nombre de red privado.

`KURA_CONTROL_PLANE_URL` no es necesario en este ejemplo porque la autorización y el informador de uso utilizan `KURA_AUTH_TUIST_URL` como la URL base de Tuist. `KURA_ADVERTISED_HTTP_URL` identifica la dirección del nodo orientada al cliente en el panel. Configura `TUIST_CACHE_ENDPOINTS=https://kura.acme.internal` en el servidor de Tuist para que la CLI use esa dirección para las solicitudes de caché.

### Kubernetes con Helm {#standalone-helm}

Si tu servidor de Tuist autoalojado se ejecuta en Kubernetes, instala Kura con el chart independiente de Kura y pasa la misma configuración del plano de control a través de `extraEnv`. El chart del servidor de Tuist no instala este chart de Kura como subchart.

Primero, configura el chart del servidor de Tuist con la credencial de Kura a nivel de despliegue:

```yaml
# tuist-values.yaml
server:
  extraEnv:
    - name: KURA_CONTROL_PLANE_CLIENT_ID
      valueFrom:
        secretKeyRef:
          name: kura-control-plane
          key: client-id
    - name: KURA_CONTROL_PLANE_CLIENT_SECRET
      valueFrom:
        secretKeyRef:
          name: kura-control-plane
          key: client-secret
```

Luego, instala Kura en el mismo namespace con el mismo Secret:

```yaml
# kura-values.yaml
replicaCount: 1

config:
  tenantId: "<permanent-kura-tenant>"
  region: "office"

ingress:
  enabled: true
  className: nginx
  hosts:
    - host: kura.acme.internal
      paths:
        - path: /
          pathType: Prefix
  tls:
    - hosts:
        - kura.acme.internal
      secretName: kura-tls

extraEnv:
  - name: KURA_CONTROL_PLANE_CLIENT_ID
    valueFrom:
      secretKeyRef:
        name: kura-control-plane
        key: client-id
  - name: KURA_CONTROL_PLANE_CLIENT_SECRET
    valueFrom:
      secretKeyRef:
        name: kura-control-plane
        key: client-secret
  - name: KURA_AUTH_ENABLED
    value: "1"
  - name: KURA_AUTH_TUIST_URL
    value: "https://tuist.acme.internal"
  - name: KURA_REGISTRATION_URL
    value: "https://tuist.acme.internal/_internal/kura/mesh/registrations"
  - name: KURA_ADVERTISED_HTTP_URL
    value: "https://kura.acme.internal"
```

```bash
kubectl create namespace tuist
kubectl -n tuist create secret generic kura-control-plane \
  --from-literal=client-id="<client_id>" \
  --from-literal=client-secret="<secret>"

helm upgrade --install kura oci://ghcr.io/tuist/charts/kura \
  --namespace tuist \
  -f kura-values.yaml
```

Si Kura se ejecuta en un namespace diferente al del servidor de Tuist, crea o sincroniza el `kura-control-plane` Secret en ambos namespaces.

Deja `extension.enabled` sin configurar cuando uses el hook incluido de Tuist de la imagen; ese valor del chart es para montar un hook personalizado desde un ConfigMap. El chart renderiza `KURA_NODE_URL`, `KURA_PEERS`, el servicio headless, la persistencia y las sondas por ti. Con `replicaCount: 1`, la URL de peer generada es el propio nombre DNS estable del pod, por lo que sigue siendo accesible dentro del clúster y no genera la advertencia de nodo único descrita anteriormente. Para múltiples réplicas, el chart genera la lista de peers desde el DNS del StatefulSet; habilita `peerTls` y proporciona un Secret TLS cuando quieras mTLS en el plano interno de peers.

Para ejecutar más de un nodo independiente, añade tu **propio TLS de peer** montado en `/tls` (una CA más un certificado de hoja y una clave por nodo, compartiendo una CA para que los nodos confíen entre sí), cambia `KURA_NODE_URL` a `https://...:<KURA_INTERNAL_PORT>`, y añade `KURA_PEERS`:

```yaml
environment:
  KURA_NODE_URL: "https://kura-1.acme.internal:7443"
  KURA_PEERS: "https://kura-2.acme.internal:7443,https://kura-3.acme.internal:7443"
  KURA_INTERNAL_TLS_CA_CERT_PATH: "/tls/ca.pem"
  KURA_INTERNAL_TLS_CERT_PATH: "/tls/tls.crt"
  KURA_INTERNAL_TLS_KEY_PATH: "/tls/tls.key"
volumes:
  - ./tls:/tls:ro
```

## Lo que requiere cada topología {#requirements-summary}

| Proporcionas | Bridged | Independiente |
|---|---|---|
| Cliente del plano de control (`client_id` / `secret`) | Sí | Sí |
| `KURA_NODE_URL` | Sí | Sí |
| `KURA_ADVERTISED_HTTP_URL` | Sí | Para el registro en el panel; el enrutamiento es independiente (ver abajo) |
| Enrutamiento a la CLI | Automático (registro) | Automático a partir de los heartbeats de registro |
| Volumen de datos + temporal | Sí | Sí |
| `KURA_ENROLL_ON_BOOT` | Sí | No (devolvería `ca_unavailable`) |
| TLS de peer (`/tls` CA + hoja) | No, el registro lo escribe | Solo para una malla de varios nodos |
| `KURA_PEERS` (lista de pares) | No, el registro inicializa el gateway | Vacío para un nodo; URL de pares para más de un nodo |

## Configuración obligatoria {#required-config}

Estas variables configuran cada nodo, independientemente de la topología (la excepción es TLS de pares, que se detalla más abajo):

| Variable | Descripción |
|---|---|
| `KURA_TENANT_ID` | El tenant permanente de Kura de tu cuenta. Mantén su valor original al cambiar el nombre de la cuenta; consulta [Elegir el tenant permanente](#permanent-tenant). |
| `KURA_NODE_URL` | La URL de par de este nodo en tu red. |
| `KURA_PEERS` | Lista estática de descubrimiento de pares. Déjala como una cadena vacía para un único nodo independiente; establece URL de pares accesibles para una malla de varios nodos. |
| `KURA_REGION` | Una etiqueta de región de forma libre (p. ej., `office`, `ci`). |
| `KURA_PORT` / `KURA_INTERNAL_PORT` | Puerto de caché (API de caché HTTP y REAPI gRPC alojados en el mismo listener) y puerto de par de malla (`4000` / `7443`). |
| `KURA_DATA_DIR` / `KURA_TMP_DIR` | Almacenamiento de artefactos en disco y directorio temporal. |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` / `KURA_INTERNAL_TLS_CERT_PATH` / `KURA_INTERNAL_TLS_KEY_PATH` | Archivos TLS de pares. Escritos por el registro (bridged) o proporcionados por ti (independiente de varios nodos). No son necesarios para un solo nodo; omítelos y usa un `http://` `KURA_NODE_URL`. |
| `KURA_OTEL_SERVICE_NAME` / `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | Nombre del servicio y etiqueta de entorno para la telemetría. |

Los nodos bridged también establecen `KURA_ENROLL_ON_BOOT`, `KURA_CONTROL_PLANE_URL`, y las credenciales del cliente del plano de control. `KURA_REGISTRATION_URL` y `KURA_ADVERTISED_HTTP_URL` para registrar un nodo y que aparezca en la **Caché** página y para que los clientes CLI con Kura habilitado puedan ser dirigidos a él (consulta [Cómo los clientes acceden a tus nodos](#routing)).

## Almacenamiento y expulsión {#storage}

Un nodo almacena artefactos en `KURA_DATA_DIR` hasta un presupuesto de almacenamiento CAS, que puedes configurar con una variable opcional:

| Variable | Descripción |
|---|---|
| `KURA_CAS_CAPACITY_BYTES` | El presupuesto de almacenamiento CAS del nodo en bytes. Debe ser un entero positivo. Si no se define, el presupuesto es el 50 % del tamaño del sistema de archivos que aloja `KURA_DATA_DIR`. |

Lo definas o no, el presupuesto tiene un límite del 80 % del sistema de archivos que aloja `KURA_DATA_DIR`, para que la rotación, que escribe un nuevo segmento antes de expulsar el más antiguo, no pueda llenar el disco. El presupuesto se redondea a segmentos completos de 512 MiB, con un mínimo de 2,5 GiB. El nodo registra el presupuesto resuelto al inicio (`resolved CAS segment ring limits`).

La expulsión es automática. Los artefactos se almacenan en un anillo de segmentos y, una vez alcanzado el presupuesto, se expulsa el segmento más antiguo. Los artefactos leídos de segmentos más antiguos se promueven al segmento actual, por lo que se conservan los artefactos de uso frecuente y la expulsión se comporta de forma similar a menos recientemente usado.

Coloca `KURA_DATA_DIR` en un volumen dedicado. Tanto el presupuesto por defecto como el límite son porcentajes del tamaño total del sistema de archivos, no de su espacio libre, por lo que otros datos en el mismo sistema de archivos pueden dejar menos espacio del que asume el presupuesto.

## Autenticación de las solicitudes de caché {#cache-auth}

Por defecto, un nodo sirve su API de caché HTTP a cualquier cliente que pueda acceder a él en tu red. Para exigir que quien lo invoque presente un token de Tuist válido, de modo que solo los miembros autenticados de tu organización puedan leer y escribir, apunta el nodo a tu servidor de Tuist. La configuración autónoma anterior hace esto. Un nodo sin ninguna de las variables siguientes rechazará `tuist clean --remote`, porque no puede identificar quién lo solicita, y una versión posterior no se iniciará. Si tu red ya controla quién puede acceder al nodo y quieres dejarlo abierto, establece `KURA_AUTH_ENABLED=false` y deja `KURA_AUTH_TUIST_URL` sin configurar. Cualquiera que pueda acceder al nodo también podrá limpiar la caché.

| Variable | Valor |
|---|---|
| `KURA_AUTH_ENABLED` | `1` |
| `KURA_AUTH_TUIST_URL` | URL de tu servidor de Tuist |

La autorización reutiliza el cliente del plano de control que ya configuraste (`KURA_CONTROL_PLANE_CLIENT_ID` / `KURA_CONTROL_PLANE_CLIENT_SECRET`) para introspeccionar tokens, por lo que no se necesitan credenciales adicionales. Un nodo autoalojado ejecuta **solo introspección**: nunca guarda el secreto simétrico del verificador JWT de Guardian, que podría generar tokens para cualquier tenant y nunca se comparte, por lo que cada solicitud se autoriza contra tu servidor. Un nodo que no puede alcanzarlo deniega en lugar de servir, y no hay ninguna configuración que cambie eso. Los nodos gestionados por Tuist ejecutan la misma autorización; la única diferencia es que también guardan la clave de verificación, lo que les permite resolver la mayoría de las solicitudes solo con el token.

## Red {#networking}

Un nodo realiza **salientes** conexiones dependiendo de las integraciones que actives:

- a tu servidor de Tuist para la introspección de tokens (`KURA_AUTH_TUIST_URL`), latidos de registro (`KURA_REGISTRATION_URL`), uso (`KURA_CONTROL_PLANE_URL` o `KURA_AUTH_TUIST_URL`) y la inscripción en la topología puente, y
- en la topología puente, la pasarela peer de la malla gestionada, para la replicación.

Tus desarrolladores y el CI acceden a la `KURA_ADVERTISED_HTTP_URL` (y, para una malla multinodo, los nodos se comunican entre sí en el puerto peer). Estas direcciones solo necesitan ser accesibles **dentro de tu red**. No necesitan estar expuestas a internet público.

## Cómo se comporta {#behavior}

- **Puente.** Al arrancar, el nodo se inscribe, extrae la caché completa de la malla gestionada y pasa a ser un miembro de servicio del anillo. La extracción inicial ocurre una sola vez y puede tardar un tiempo a través de una WAN, en función del tamaño de tu caché. A partir de entonces, las escrituras en el nodo se propagan continuamente a la malla gestionada. Los nuevos artefactos escritos en otros lugares de la malla gestionada después de que el nodo se una aún no se le propagan de forma continua (una mejora planificada), por lo que debes tratar la extracción en el momento de la unión como una instantánea en lugar de un espejo en vivo.
- **Independiente.** Los nodos se ejecutan como una malla aislada en tu infraestructura. La replicación, si existe, ocurre solo entre tus propios nodos. Cuando se configura, el rol de Tuist se limita al plano de control: visibilidad en el dashboard, anuncio de endpoints de caché, medición de uso e introspección de tokens. Nunca aprovisiona, actualiza, se empareja con ni accede a tus nodos.

## Verificar {#verify}

```bash
curl --fail-with-body http://localhost:4000/ready   # 200 once the node has joined and is serving
curl --fail-with-body http://localhost:4000/up      # liveness + mesh membership
```

Un nodo puente reporta `state: joining` mientras extrae la malla y `state: serving` una vez que se ha puesto al día. Tu nodo también aparece bajo **Nodos registrados** de la **Caché** una vez que comienzan los latidos de registro.

Para verificar la caché remota, ejecuta `tuist cache` con targets cacheables no almacenados en caché y confirma las subidas exitosas en los logs de Kura. Un estado de salida cero por sí solo no confirma que los artefactos se hayan almacenado.

## Actualización {#upgrading}

```bash
docker compose pull
docker compose up -d
```

Los nodos están diseñados para ejecutarse lado a lado con una diferencia de versión, por lo que una actualización progresiva en múltiples nodos es segura.
