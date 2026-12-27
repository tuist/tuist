---
{
  "title": "Caché autoalojada",
  "titleTemplate": ":title | Caché | Guías | Tuist",
  "description": "Despliega nodos de caché autoalojados y conéctalos a Tuist."
}
---

# Caché autoalojada {#self-hosted-cache}

Los nodos de caché autoalojados te permiten mantener los artefactos de compilación y los metadatos de caché cerca de las máquinas que producen y consumen los resultados de compilación. Úsalos cuando la latencia de caché sea importante en entornos de CI, oficinas de desarrolladores, estaciones de trabajo remotas o clústeres de cómputo regionales.

El objetivo es lograr una caché de baja latencia en todas partes, no solo en el entorno donde una caché central está cerca. Cada nodo de caché atiende lecturas y escrituras desde el disco local, mientras que la malla replica artefactos y metadatos entre pares para que otras ubicaciones puedan beneficiarse de la misma caché con el tiempo.

> [!NOTE]
> Los nodos de caché autoalojados de Tuist funcionan con [Kura](https://github.com/tuist/tuist/tree/main/kura), la malla de caché descentralizada de Tuist. Kura es el plano de datos para los nodos de caché: atiende lecturas y escrituras de caché, almacena el estado local en el disco y replica artefactos y metadatos a los nodos pares.

## Cómo encaja la caché autoalojada con Tuist {#how-self-hosted-cache-fits-with-tuist}

La caché gestionada de Tuist usa `https://<account>.cache.tuist.dev`. Con un servidor de Tuist autoalojado, la CLI recupera la URL de la caché del `TUIST_CACHE_ENDPOINTS` ajuste. Configúralo con la URL de tu servidor de caché principal o balanceador de carga. Si contiene varias URL, se utilizará la primera.

Para nodos de caché privados o personalizados conectados al **servidor de Tuist alojado**, , establece un endpoint explícito en las shells de los desarrolladores y en CI:

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

Esta anulación tiene prioridad en ambos tipos de servidor y es opcional para los servidores de Tuist autoalojados. Para el demonio de caché de Xcode, vuelve a ejecutar `tuist setup cache` después de configurarlo para que el LaunchAgent reciba el entorno actualizado.

Un servidor de Tuist autoalojado obtiene los endpoints de la configuración estática. En el servidor alojado por Tuist, los nodos se autentican con una credencial y se registran automáticamente. Decide cómo el nodo [autoriza las solicitudes](#authorize-requests), despliégalo con una de las dos secciones siguientes y luego consulta [Conectar nodos a Tuist](#connect-nodes-to-tuist).

## Autorizar solicitudes {#authorize-requests}

`KURA_AUTH_TUIST_URL` indica a un nodo contra qué servidor de Tuist debe comprobar los tokens. Los ejemplos de despliegue siguientes lo configuran, por lo que las solicitudes de caché en el puerto público necesitan un token válido de Tuist para tu cuenta.

> [!WARNING]
> **Un nodo sin `KURA_AUTH_TUIST_URL` está abierto.** Cualquiera que pueda acceder a su puerto puede leer los artefactos de tus compilaciones y sobrescribirlos, lo que les permite introducir su propio código en las compilaciones de tus desarrolladores y de tu CI. En un servidor autoalojado, el <.localized_link href="/guides/server/self-host/server#network-trusted-access">acceso de confianza de red</.localized_link> también permite que cualquier persona en la red lea y sobrescriba la caché sin iniciar sesión, pero el nodo sigue rechazando tokens no válidos y solicitudes para otras cuentas. Utiliza cualquiera de las dos opciones solo en una red de confianza.

Necesitas tres valores:

- **La URL del servidor de Tuist:** `https://tuist.dev`, o la URL de tu servidor autoalojado.
- **Un ID de cliente y un secreto**, que el nodo utiliza para comprobar los tokens con ese servidor. En el servidor alojado por Tuist, [genera una credencial de nodo](#generate-a-node-credential). En un servidor autoalojado, <.localized_link href="/guides/cache/self-host#control-plane-client">crea tú mismo el par</.localized_link> y configúralo también en el servidor.
- **El [identificador permanente de tenant](#match-the-tenant-identifier).** El nodo rechaza las solicitudes de cualquier otra cuenta, por lo que el valor predeterminado, `default`, no funciona con la autorización activada.

> [!WARNING]
> **Cambiar el nombre de una cuenta puede bloquear el acceso de todos a un nodo con autorización.** Hasta que el nodo aprenda el nuevo nombre, rechazará las solicitudes tanto con el nombre antiguo como con el nuevo. Mantén `KURA_TENANT_ID` en su valor original. Un nodo que [inscribiste](#enroll-the-node-on-boot) aprende el nuevo nombre por sí mismo, pero la inscripción requiere una credencial generada en el panel y una región de caché gestionada por Tuist. Si no cuentas con eso, lo cual incluye a la mayoría de los servidores autoalojados, contáctanos en [contact@tuist.dev](mailto:contact@tuist.dev) antes de cambiar el nombre de la cuenta, o antes de activar la autorización para una cuenta a la que ya se le cambió el nombre.

> [!IMPORTANT]
> `KURA_AUTH_TUIST_URL` protege solo el puerto público. El puerto de pares, 7443 en estos ejemplos, nunca comprueba tokens, y cualquiera que pueda acceder a él puede leer, escribir y eliminar la caché. Permite que solo tus otros nodos accedan a él, o [asegúralo con mTLS](#build-a-cache-mesh).

Para activar la autorización en un nodo que ya se ejecuta con el tenant `default`, también tienes que cambiar su tenant. Los artefactos se almacenan por tenant, por lo que el nodo ya no utiliza los que tiene. En una malla, cambia cada nodo: los nodos copian artefactos entre sí, por lo que los artefactos que alguien escriba en un nodo abierto pueden llegar a los demás.

Si personas en las que no confías podían acceder a la caché mientras estaba abierta, detén todos los nodos, vacía todos sus volúmenes de datos y solo entonces vuelve a iniciarlos. Un nodo que vacías mientras otro sigue en ejecución copia los artefactos antiguos de nuevo. Si inscribiste los nodos, los nodos gestionados por Tuist también pueden contener esos artefactos, así que contáctanos en [contact@tuist.dev](mailto:contact@tuist.dev) primero.

Si tu red ya controla quién puede acceder al nodo, o estás ejecutando una prueba local, puedes mantener el nodo abierto: establece `KURA_AUTH_ENABLED=false` y deja `KURA_AUTH_TUIST_URL` sin configurar. Cualquiera que pueda acceder al nodo podrá entonces leer, sobrescribir y limpiar la caché.

Con el chart de Helm, deja `auth.enabled` en su valor predeterminado y establece la variable en tu archivo de valores. `auth.enabled: false` por sí solo no lo establece:

```yaml
extraEnv:
  - name: KURA_AUTH_ENABLED
    value: "false"
```

> [!IMPORTANT]
> **Establece una de las dos variables en cada nodo.** Un nodo sin ninguna de las dos aún sirve la caché, pero registra una advertencia en cada inicio y rechaza `tuist clean --remote`, porque no puede saber quién lo solicita. Una versión posterior no se iniciará sin una de ellas.

## Desplegar en Kubernetes {#deploy-on-kubernetes}

Kura se distribuye como un Helm chart a través de GitHub Container Registry. Despliega Kura como un `StatefulSet` con volúmenes persistentes, un servicio headless para el descubrimiento de pares y un servicio normal para el tráfico HTTP y gRPC.

Almacena la credencial del nodo en un Secret y luego instala el chart con la autorización activada:

```bash
kubectl create namespace kura
kubectl --namespace kura create secret generic kura-credentials \
  --from-literal=KURA_CONTROL_PLANE_CLIENT_ID=<client ID> \
  --from-literal=KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret>

helm upgrade --install kura oci://ghcr.io/tuist/charts/kura \
  --namespace kura \
  --version <version> \
  --set image.tag=<tag> \
  --set config.region=local \
  --set config.tenantId=<permanent-kura-tenant> \
  --set auth.enabled=true \
  --set auth.tuistUrl=https://tuist.dev \
  --set 'extraEnvFrom[0].secretRef.name=kura-credentials'
```

Establece `auth.enabled` y `auth.tuistUrl` juntos. Solo con la URL, el chart deja la autorización desactivada. Solo con `auth.enabled`, el nodo no se inicia.

Para un servidor de Tuist autoalojado en el mismo clúster, configura su endpoint de caché principal:

```yaml
server:
  cacheEndpointUrl: "http://kura.kura.svc.cluster.local:4000"
```

Esto establece `TUIST_CACHE_ENDPOINTS` en el pod del servidor. Usa una dirección a la que puedan acceder las máquinas de los desarrolladores y CI; el nombre del servicio local del clúster anterior es adecuado para los clientes que se ejecutan dentro del clúster.

> [!IMPORTANT]
> Cada nodo de Kura debe ser propietario de su propio `KURA_DATA_DIR`. Kura toma un lock de escritor a nivel de aplicación en el directorio de datos y espera que exactamente un proceso sea su propietario. En Kubernetes, usa un volumen persistente por pod. Fuera de Kubernetes, no apuntes múltiples procesos al mismo directorio montado.

## Desplegar sin Kubernetes {#deploy-without-kubernetes}

Kura también puede ejecutarse como un contenedor normal en máquinas virtuales o hosts bare-metal. En este modo, eres responsable de la supervisión de procesos, el almacenamiento persistente, el enrutamiento y el descubrimiento de pares.

Como mínimo, cada nodo necesita un directorio de datos persistente, un directorio temporal, un puerto de caché público (un listener atiende tanto la API de caché HTTP como REAPI gRPC), una URL de par interna y ya sea una lista de pares estática o un mecanismo de descubrimiento:

```bash
docker run -d --name kura \
  -p 4000:4000 \
  -p 7443:7443 \
  -v /var/lib/kura:/var/cache/kura \
  -e KURA_PORT=4000 \
  -e KURA_INTERNAL_PORT=7443 \
  -e KURA_TENANT_ID=<permanent-kura-tenant> \
  -e KURA_REGION=local \
  -e KURA_TMP_DIR=/var/cache/kura/tmp \
  -e KURA_DATA_DIR=/var/cache/kura \
  -e KURA_NODE_URL=http://kura-1.internal:7443 \
  -e KURA_PEERS=http://kura-1.internal:7443,http://kura-2.internal:7443 \
  -e KURA_OTEL_SERVICE_NAME=kura-1 \
  -e KURA_OTEL_DEPLOYMENT_ENVIRONMENT=production \
  -e KURA_AUTH_TUIST_URL=https://tuist.dev \
  -e KURA_CONTROL_PLANE_CLIENT_ID=<client ID> \
  -e KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret> \
  ghcr.io/tuist/kura:<tag>
```

En un servidor de Tuist autoalojado, configura la URL de caché principal a la que puedan acceder las máquinas de los desarrolladores y CI:

```bash
TUIST_CACHE_ENDPOINTS=https://cache.example.com
```

## Coloca los nodos detrás de un balanceador de carga {#load-balancers}

Los clientes usan la URL de cada endpoint de caché tanto para HTTP como para gRPC: HTTP para las comprobaciones de estado y la API de caché HTTP, y gRPC para la caché de módulos y la caché remota de Bazel. Cualquier ingress, balanceador de carga o CDN entre los clientes y Kura debe reenviar ambos en el mismo nombre de host y puerto. Esto se aplica a cada endpoint que reciban los clientes, porque la CLI elige el que responda más rápido. Si gRPC no llega a Kura, la CLI advierte que la caché remota de módulos no está disponible y usa solo la caché de módulos local.

Enruta estos prefijos de ruta a Kura como gRPC sobre HTTP/2, y todo lo demás como HTTP:

| Prefijo de ruta | Usado por |
| --- | --- |
| `/build.bazel.remote.execution.v2.` | Caché de módulos, Bazel |
| `/google.bytestream.` | Caché de módulos, Bazel |
| `/build.bazel.remote.asset.v1.` | Bazel |
| `/google.devtools.build.v1.` | Eventos de compilación de Bazel |

Kura acepta HTTP/2 sin cifrar (h2c) en `KURA_PORT`, y HTTP/2 sobre TLS en `KURA_HTTPS_PORT` cuando `KURA_PUBLIC_TLS_CERT_PATH` y `KURA_PUBLIC_TLS_KEY_PATH` están configuradas. Si tu proxy reutiliza conexiones upstream entre peticiones, como hace ingress-nginx, configura `KURA_GATEWAY_GRPC_PORT` y envía el tráfico gRPC a ese puerto en su lugar. Solo sirve gRPC, por lo que las peticiones HTTP/1.1 y gRPC nunca comparten conexión.

Configura las rutas gRPC con:

- Sin límite de tamaño para el cuerpo de la petición. Una subida envía un archivo en una sola petición, hasta 2 GiB.
- Buffering de peticiones y respuestas desactivado.
- Tiempos de espera de lectura, envío e inactividad de al menos 300 segundos.

Kura no sirve el servicio de comprobación de estado gRPC. Comprueba el estado de los nodos por HTTP en `/ready`. Si tu balanceador de carga requiere una comprobación de estado gRPC, llama a `/build.bazel.remote.execution.v2.Capabilities/GetCapabilities` y acepta los códigos de estado gRPC `0` y `16`. Un nodo con la autorización activada responde a una petición sin token con `16` (`UNAUTHENTICATED`).

### ingress-nginx {#load-balancers-ingress-nginx}

Con el chart de Helm, mantén el ingress HTTP en `/` y añade un ingress gRPC para el mismo host. Solo el ingress HTTP declara TLS:

```yaml
service:
  gatewayGrpcPort: 4001

ingress:
  enabled: true
  className: nginx
  annotations:
    nginx.ingress.kubernetes.io/proxy-body-size: "0"
    nginx.ingress.kubernetes.io/proxy-request-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-read-timeout: "3600"
    nginx.ingress.kubernetes.io/proxy-send-timeout: "3600"
  hosts:
    - host: kura.example.com
      paths:
        - path: /
          pathType: Prefix
  tls:
    - hosts:
        - kura.example.com
      secretName: kura-tls

grpcIngress:
  enabled: true
  className: nginx
  annotations:
    nginx.ingress.kubernetes.io/backend-protocol: "GRPC"
    nginx.ingress.kubernetes.io/use-regex: "true"
    nginx.ingress.kubernetes.io/proxy-body-size: "0"
    nginx.ingress.kubernetes.io/proxy-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-request-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-read-timeout: "3600"
    nginx.ingress.kubernetes.io/proxy-send-timeout: "3600"
  hosts:
    - host: kura.example.com
      paths:
        - path: /build\.bazel\.remote\.execution\.v2\.
          pathType: ImplementationSpecific
        - path: /google\.bytestream\.
          pathType: ImplementationSpecific
        - path: /build\.bazel\.remote\.asset\.v1\.
          pathType: ImplementationSpecific
        - path: /google\.devtools\.build\.v1\.
          pathType: ImplementationSpecific
```

### AWS Application Load Balancer {#load-balancers-aws-alb}

Los grupos de destino gRPC necesitan un listener HTTPS. En ese listener:

1. Reenvía la regla por defecto a un grupo de destino con versión de protocolo `HTTP1` en `KURA_PORT`, con comprobación de estado por HTTP en `/ready`.
2. Crea un segundo grupo de destino con versión de protocolo `gRPC`, usando el protocolo `HTTP` en `KURA_GATEWAY_GRPC_PORT` (o `KURA_PORT`), o el protocolo `HTTPS` en `KURA_HTTPS_PORT`. Configura su comprobación de estado como se describe arriba.
3. Añade una regla que reenvíe los patrones de ruta `/build.bazel.remote.execution.v2.*`, `/google.bytestream.*`, `/build.bazel.remote.asset.v1.*`, y `/google.devtools.build.v1.*` al segundo grupo de destino.
4. Aumenta el tiempo de espera de inactividad del balanceador de carga a al menos 300 segundos.

### CDN {#load-balancers-cdns}

Una CDN delante de un nodo debe admitir gRPC y no debe bloquear las rutas gRPC en sus reglas de firewall. Los clientes suben artefactos grandes en fragmentos de como máximo 2 MiB y hacen que el nodo los ensamble, por lo que ninguna petición necesita un cuerpo grande ni una subida larga. La caché de módulos y la caché de compilación de Xcode hacen esto, y Bazel lo hace cuando se compila con `--experimental_remote_cache_chunking` (Bazel 8.7, y 9.1 o posterior). Sin ese parámetro, Bazel sube cada salida en una sola petición, por lo que la CDN también debe permitir cuerpos de petición grandes y subidas que tarden tanto como necesiten tus salidas más grandes en tu enlace más lento. Si tu CDN no puede cumplir estos requisitos, proporciona a los clientes un nombre de host que la omita, por ejemplo, un registro solo de DNS.

#### Cloudflare {#load-balancers-cloudflare}

La caché de módulos funciona a través de un nombre de host de Cloudflare con proxy en cualquier plan. En la zona:

1. En **Red**, activa **gRPC**.
2. En **SSL/TLS**, establece el modo de cifrado en **Completo** o **Completo (estricto)**. Cloudflare se conecta al origen en el puerto 443, por lo que el origen debe servir TLS allí y ofrecer HTTP/2 a través de ALPN.
3. Asegúrate de que ninguna regla personalizada o administrada del WAF bloquee las rutas de gRPC enumeradas anteriormente.

Cloudflare finaliza una solicitud cuando el origen no ha empezado a responder después de unos dos minutos. Una subida de Bazel sin `--experimental_remote_cache_chunking` solo recibe respuesta cuando llega su último byte, por lo que en Cloudflare estas subidas fallan si tardan más de ese tiempo.

## Conectar nodos a Tuist {#connect-nodes-to-tuist}

Configura el enrutamiento del cliente y registra tus nodos en Tuist para que sus direcciones, disponibilidad y uso aparezcan en el panel.

En un **servidor de Tuist autoalojado**, declaras los endpoints estáticamente con `TUIST_CACHE_ENDPOINTS`, como se muestra en las secciones de despliegue anteriores. La CLI usa la primera URL configurada. `TUIST_CACHE_ENDPOINT` anula esa URL para un cliente individual.

En el **servidor alojado por Tuist**, establece `TUIST_CACHE_ENDPOINT` en las shells de los desarrolladores y en el CI para enrutar las solicitudes de caché a tus nodos. Cada nodo se autentica con una credencial que tú generas, luego registra su dirección e informa de su disponibilidad al panel. Esta sección cubre el registro de nodos.

> [!IMPORTANT]
> **Plan Enterprise**
>
> Los nodos de caché autoalojados están disponibles en el plan Enterprise. La **Servidores autoalojados** sección que se describe a continuación solo aparece para las cuentas de ese plan.

### Generar una credencial de nodo {#generate-a-node-credential}

En el panel de Tuist, abre tu cuenta, ve a **Caché**, y busca **Servidores autoalojados**. Elige **Generar credencial** para generar un ID de cliente y un secreto.

La credencial solo autoriza el tráfico de la cuenta que la creó.

El secreto se muestra una sola vez y no se puede recuperar después de cerrar el diálogo, así que cópialo directamente en el almacén de secretos del que leen tus nodos. Revocar una credencial detiene inmediatamente la autenticación de todos los nodos que la estén usando, así que genera un reemplazo antes de revocar una que esté en servicio.

### Registra el nodo en el arranque {#enroll-the-node-on-boot}

El registro es la forma recomendada de iniciar un nodo. Establece `KURA_ENROLL_ON_BOOT` y proporciona al nodo su credencial y su propia URL de par:

```bash
KURA_ENROLL_ON_BOOT=true
KURA_AUTH_TUIST_URL=https://tuist.dev
KURA_CONTROL_PLANE_URL=https://tuist.dev
KURA_CONTROL_PLANE_CLIENT_ID=<client ID>
KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret>
KURA_NODE_URL=https://kura-1.internal:7443
```

Añade estos a los demás ajustes obligatorios del nodo: sus puertos, región, directorios de datos y temporales, y las variables `KURA_OTEL_*`. Deja `KURA_PEERS` sin configurar, porque las URL de pares `http://` impiden que un nodo inscrito se inicie. Deja también `KURA_TENANT_ID` sin configurar, o establécelo en el tenant permanente: la inscripción no reemplaza un valor que hayas establecido.

Para inscribir un nodo, ejecútalo como un contenedor. El chart de Helm no tiene ajustes para la inscripción, y sus URL de pares `http://` predeterminadas impiden que un nodo inscrito se inicie.

El nodo genera su par de claves localmente, por lo que la clave privada nunca sale de él, y recibe un certificado de par firmado, la CA de la cuenta, su identificador de tenant y la lista de pares. Eso es todo lo que de otro modo configurarías a mano: un nodo inscrito no necesita `KURA_TENANT_ID`, ni `KURA_PEERS`, ni configuración TLS de pares. Sí necesita `KURA_AUTH_TUIST_URL`: la inscripción no activa [autorización](#authorize-requests).

Deja `KURA_INTERNAL_TLS_*` sin establecer: el registro escribe el material del certificado en un `tls` directorio bajo `KURA_DATA_DIR`. Establece esas rutas tú mismo solo cuando proporciones los certificados en lugar de registrar, como se describe en [Construye una malla de caché](#build-a-cache-mesh).

Un nodo que se une a la malla de una cuenta por primera vez extrae la caché existente de la cuenta antes de convertirse en un miembro activo del anillo. Dimensiona el volumen de datos para toda la caché y espera que la primera unión tarde un poco a través de un enlace de área amplia. El nodo reporta `joining` hasta que se haya puesto al día, y luego `serving`.

### Anuncia el endpoint {#advertise-the-endpoint}

El registro une a la malla. La inscripción informa a Tuist la dirección del nodo orientada al cliente y su estado de preparación. Establece las variables de registro:

```bash
KURA_REGISTRATION_URL=https://tuist.dev/_internal/kura/mesh/registrations
KURA_ADVERTISED_HTTP_URL=https://kura-1.example.com:4443
```

El nodo envía un latido cada 60 segundos con una concesión de 180 segundos. Tuist considera que su registro no está disponible cuando la concesión expira. Tuist nunca llama al nodo, por lo que solo tiene que ser accesible para tus clientes, no desde internet.

### Verifica que el nodo esté sirviendo {#verify-the-node-is-serving}

De vuelta en **Caché** en el panel, el nodo aparece bajo **Nodos registrados** con su endpoint, región, estado y último latido. Un nodo que nunca aparece no está alcanzando el endpoint de registro o está fallando en la autorización. Un nodo que aparece y luego desaparece ha dejado de enviar latidos o ha dejado de reportarse como listo.

### Usa el identificador de inquilino permanente de la cuenta {#match-the-tenant-identifier}

`KURA_TENANT_ID` es la identidad permanente de la caché de la cuenta. Para una cuenta que nunca ha cambiado de nombre, equivale al identificador de la cuenta en minúsculas. Tras un cambio de nombre, mantén el valor original en cada nodo, incluidos los nodos de reemplazo: cambiarlo selecciona un espacio de nombres de almacenamiento diferente y renombrar la cuenta no migra los artefactos almacenados. Reutiliza el tenant de un nodo que ya autorice peticiones, o el `tenant_id` devuelto por el registro, en lugar de inferirlo de la URL actual de la cuenta. En un servidor autoalojado, también puedes leer el campo `kura_tenant_id` de la base de datos de la cuenta. No copies `default` de un nodo abierto.

El plano de control compara el inquilino del latido con la cuenta resuelta a partir de la credencial y rechaza una discrepancia con `409 tenant_mismatch`, por lo que un nodo con el valor incorrecto se autentica correctamente y aun así nunca se registra.

> [!IMPORTANT]
> El chart de Helm lo establece por defecto en `default`. Reemplázalo con el identificador de tenant de la cuenta antes de registrar el nodo. Un contenedor que se incorpore puede dejarlo sin definir, ya que el proceso de incorporación proporciona el valor.

Un nodo que no se incorpora necesita `KURA_TENANT_ID` y no se iniciará sin él. Si la variable está definida pero vacía, el registro se desactiva: no aparece nada en el panel y no se reporta ningún error. Si un nodo está sano pero falta en **Nodos registrados**, comprueba esta variable primero.

### Elige una URL anunciada a la que tus clientes puedan acceder {#choose-an-advertised-url}

Usa una dirección accesible por el cliente para `KURA_ADVERTISED_HTTP_URL` y para la URL de caché configurada en el servidor o la CLI de Tuist.

Un nombre de host solo interno es adecuado cuando cada cliente configurado para usarlo puede resolver y alcanzar ese nombre. Para clientes en diferentes redes, usa una dirección compartida accesible o configura un nodo de caché accesible para cada entorno.

## Construye una malla de caché {#build-a-cache-mesh}

Una malla de caché te permite colocar capacidad de caché junto a la computación que la necesita. Una empresa podría ejecutar un nodo cerca de sus runners de CI principales, otro cerca de los desarrolladores en Europa y otro cerca de una oficina en EE. UU. o un clúster de compilación regional. Cada ubicación lee y escribe contra el nodo más cercano, mientras Kura replica artefactos y metadatos en segundo plano para que las compilaciones posteriores en otras ubicaciones puedan reutilizar los mismos resultados.

La malla solo funciona si los nodos pueden comunicarse entre sí a través del puerto interno de pares de Kura. Ese plano de pares está separado de los puntos finales públicos de caché que usan los clientes de Tuist. Kura lo utiliza para comprobar la pertenencia, rellenar los nodos recién unidos y replicar artefactos después de aceptar las escrituras locales.

Recomendamos encarecidamente proteger el plano de pares con [mTLS](https://en.wikipedia.org/wiki/Mutual_authentication) cuando los nodos se comunican entre regiones, nubes, VPC, oficinas o cualquier red que no sea completamente privada para el despliegue de la caché. Con mTLS habilitado, Kura solo sirve puntos finales de replicación interna a los pares que presenten un certificado firmado por la CA configurada. Los certificados de los pares deben cubrir los nombres DNS que los nodos usan para llamarse entre sí, y las URL de los pares deben usar `https://` en el puerto interno.

> [!NOTE]
> Los nodos que se registran en un plano de control alojado por Tuist reciben su certificado de par y la CA de la cuenta durante el registro, por lo que los pasos manuales siguientes se aplican a las mallas que no se registran.

Por ejemplo, esto genera una CA privada y un certificado de par que puede ser montado por cada nodo en una malla pequeña. Reemplaza los nombres DNS con los nombres internos que usan tus nodos en `KURA_NODE_URL` y `KURA_PEERS`.

```bash
mkdir -p kura-peer-tls
cd kura-peer-tls

openssl ecparam -genkey -name prime256v1 -noout -out ca.key
openssl req -x509 -new -key ca.key -sha256 -days 3650 \
  -subj "/CN=kura-peer-ca" \
  -out ca.pem

openssl ecparam -genkey -name prime256v1 -noout -out tls.key
openssl req -new -key tls.key \
  -subj "/CN=kura-peer" \
  -out peer.csr

cat > peer.ext <<'EOF'
subjectAltName = DNS:kura-0.kura-headless.kura.svc.cluster.local,DNS:kura-1.kura-headless.kura.svc.cluster.local,DNS:kura-2.kura-headless.kura.svc.cluster.local,DNS:kura-1.internal,DNS:kura-2.internal
extendedKeyUsage = serverAuth,clientAuth
keyUsage = digitalSignature,keyEncipherment
EOF

openssl x509 -req -in peer.csr \
  -CA ca.pem \
  -CAkey ca.key \
  -CAcreateserial \
  -out tls.crt \
  -days 730 \
  -sha256 \
  -extfile peer.ext
```

### Sincronización entre nodos {#catch-up-between-nodes}

Un nodo que se une o reincorpora a una malla **rellena**: recorre las entradas de cada par de la más nueva a la más antigua y extrae lo que le falta, mientras que la replicación en vivo cubre las escrituras realizadas mientras el par está visible. Un pase de relleno retrocede desde la entrada más nueva del par hasta la más antigua entre el horizonte del anillo de segmentos del nodo y su último pase completado, por lo que se garantiza que el nodo contenga los datos recientes, aunque no necesariamente todos. `KURA_BACKFILL_MARGIN_PERCENT` establece cuán atrás se sitúa el horizonte.

Hay dos consecuencias que vale la pena conocer antes de ejecutar una malla:

- Un nodo informa `/ready` una vez que su anillo de segmentos está `KURA_BACKFILL_READY_RING_PERCENT` lleno **o** su primer ciclo de relleno se estabiliza, y la preparación se mantiene durante el resto del tiempo de vida del proceso. Una inestabilidad posterior de un par nunca saca a un nodo que está sirviendo de la rotación.
- Un ciclo también se estabiliza cuando un par no es alcanzable durante el tiempo suficiente. Por lo tanto, un nodo cuyo único par está caído pasa a estar listo mientras tiene pocos o ningún dato. Sirve fallos de caché en lugar de errores. `/status/rollout` informa `backfill_initial_cycle` (`pending`, `complete` o `degraded`) si quieres condicionar un despliegue a la diferencia.

**Actualización de una malla con el cambio de relleno** Las versiones de Kura anteriores al relleno se ponían al día a través de un protocolo de pares diferente, ahora eliminado. Pasa cada nodo a una versión que ejecute el relleno **antes** de adoptar una versión que solo use relleno. Los nodos en los dos protocolos no pueden ponerse al día entre sí: un nodo con datos sigue sirviendo desde su volumen pero deja de cerrar su brecha, y un nodo que comienza con un volumen vacío en esa ventana nunca pasa a estar listo. El chart configura `KURA_BACKFILL_ENABLED=true` por ti, por lo que una actualización primero del chart cubre esto. Un único `helm upgrade` que mueve el chart y la imagen juntos no lo hace.

Usa restricciones a nivel de red además de mTLS. En Kubernetes, ejecuta Kura como un `StatefulSet` con un volumen persistente por pod y un servicio headless para el descubrimiento de pares, luego permite el puerto interno de pares solo entre pods que pertenecen al mismo despliegue de caché, por ejemplo con un `NetworkPolicy`. Fuera de Kubernetes, asigna a cada nodo un nombre DNS o una dirección IP estables, inicializa la malla con las URL internas de los otros nodos y usa reglas de firewall o grupos de seguridad para que solo los nodos de caché puedan llegar al puerto de pares. El tráfico público de la caché debe entrar a través de los puntos finales HTTP o gRPC públicos, no a través del plano interno de pares.

## Configuración {#configuration}

El Helm chart renderiza las configuraciones comunes de tiempo de ejecución desde `values.yaml`. Si ejecutas Kura sin Kubernetes, configura las mismas variables directamente en el proceso. Las variables que el chart no mapea directamente se pueden inyectar a través de `extraEnv` o `extraEnvFrom`.

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Valor de Helm |
| --- | --- | --- | --- | --- |
| `KURA_PORT` | Puerto público de la caché. Un listener atiende la API de caché HTTP, los endpoints de salud y el gRPC de Bazel/Buck2 REAPI (h2c). | Sí | Sin valor predeterminado | `service.httpPort` |
| `KURA_INTERNAL_PORT` | Puerto HTTP interno o mTLS utilizado por los peers de Kura. | Sí | Sin valor predeterminado | `peerTls.internalPort` |
| `KURA_TENANT_ID` | Identificador de tenant predeterminado para el nodo. | Sí | Sin valor predeterminado | `config.tenantId` |
| `KURA_REGION` | Etiqueta de región utilizada en las métricas y el estado de replicación. | Sí | Sin valor predeterminado | `config.region` |
| `KURA_TMP_DIR` | Directorio temporal para los cuerpos de solicitudes preparados y el ensamblaje multipart. | Sí | Sin valor predeterminado | Fijado a `/var/cache/kura/tmp` |
| `KURA_TMP_DIR_MAX_BYTES` | Bytes máximos en espera admitidos en `KURA_TMP_DIR` antes de que las solicitudes reciban contrapresión. | No | `8589934592` | `config.tmpDirMaxBytes` |
| `KURA_DATA_DIR` | Directorio persistente para el estado de los metadatos y los archivos de segmento. | Sí | Sin valor predeterminado | Fijado a `/var/cache/kura` |
| `KURA_NODE_URL` | URL interna canónica que otros peers utilizan para alcanzar este nodo. | Sí | Sin valor predeterminado | Derivado del nombre DNS del pod y `peerTls.internalPort` |
| `KURA_PEERS` | Lista de peers semilla utilizada antes de que converja el descubrimiento. | No | `KURA_NODE_URL` | Derivado de las réplicas del StatefulSet |
| `KURA_DISCOVERY_DNS_NAME` | Nombre DNS utilizado para el descubrimiento automático de peers. | No | Desactivado | Habilitado por `config.discovery.enabled` |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` | Certificado de CA utilizado para verificar el mTLS de los peers. | No | Deshabilitado, o derivado bajo `KURA_DATA_DIR` cuando el nodo se registra | `peerTls.enabled` y `peerTls.caCertFileName` |
| `KURA_INTERNAL_TLS_CERT_PATH` | Certificado utilizado por el listener mTLS interno entre pares. | No | Deshabilitado, o derivado bajo `KURA_DATA_DIR` cuando el nodo se registra | `peerTls.enabled` y `peerTls.certFileName` |
| `KURA_INTERNAL_TLS_KEY_PATH` | Clave privada utilizada por el listener mTLS interno entre pares. | No | Deshabilitado, o derivado bajo `KURA_DATA_DIR` cuando el nodo se registra | `peerTls.enabled` y `peerTls.keyFileName` |
| `KURA_PUBLIC_TLS_CERT_PATH` | Certificado utilizado para finalizar TLS en el listener HTTPS alojado conjuntamente (`KURA_HTTPS_PORT`). | No | Desactivado | `extraEnv` |
| `KURA_PUBLIC_TLS_KEY_PATH` | Clave privada emparejada con `KURA_PUBLIC_TLS_CERT_PATH`. | No | Desactivado | `extraEnv` |
| `KURA_HTTPS_PORT` | Puerto TLS que sirve la misma superficie HTTP + gRPC alojada conjuntamente (negociada por ALPN). Solo se enlaza cuando se configuran las rutas TLS públicas. | No | `4443` | `extraEnv` |
| `KURA_GATEWAY_GRPC_PORT` | Puerto HTTP/2 de texto plano que sirve solo las API de gRPC, para proxies que reutilizan conexiones upstream. Consulta [Coloca los nodos detrás de un balanceador de carga](#load-balancers). | No | Desactivado | `service.gatewayGrpcPort` |
| `KURA_FILE_DESCRIPTOR_POOL_SIZE` | Presupuesto de descriptores de archivo para solicitudes y E/S en segundo plano. | No | Derivado automáticamente | `config.fileDescriptors.poolSize` |
| `KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS` | Cuánto tiempo espera una solicitud antes de que la contrapresión de FD falle la reserva. | No | `5000` | `config.fileDescriptors.acquireTimeoutMs` |
| `KURA_SEGMENT_HANDLE_CACHE_SIZE` | Número máximo de manejadores de lectura de segmentos anclados. | No | Derivado automáticamente | `config.fileDescriptors.segmentHandleCacheSize` |
| `KURA_DRAIN_COMPLETION_TIMEOUT_MS` | Ventana de gracia para el trabajo HTTP y gRPC en curso durante el apagado. | No | `240000` | `config.shutdown.drainCompletionTimeoutMs` |
| `KURA_MEMORY_SOFT_LIMIT_BYTES` | Umbral de memoria suave donde Kura empieza a reducir el uso opcional de memoria. | No | Derivado automáticamente | `config.memory.softLimitBytes` |
| `KURA_MEMORY_HARD_LIMIT_BYTES` | Umbral de memoria duro donde Kura pausa la replicación y recorta las cachés activas. | No | Derivado automáticamente | `config.memory.hardLimitBytes` |
| `KURA_MANIFEST_CACHE_MAX_BYTES` | Tamaño máximo de la caché de manifiestos en memoria. | No | Derivado automáticamente | `config.memory.manifestCacheMaxBytes` |
| `KURA_MAX_KEYVALUE_BYTES` | Tamaño máximo de la carga útil de pares clave-valor por solicitud. | No | `1048576` | `config.memory.maxKeyvalueBytes` |
| `KURA_METADATA_STORE_MAX_OPEN_FILES` | Presupuesto de descriptores de archivos reservado para el almacén de metadatos. | No | Derivado automáticamente | `config.metadataStore.maxOpenFiles` |
| `KURA_METADATA_STORE_MAX_BACKGROUND_JOBS` | Concurrencia de flush y compactación en segundo plano para el almacén de metadatos. | No | Derivado automáticamente | `config.metadataStore.maxBackgroundJobs` |
| `KURA_METADATA_STORE_READ_CACHE_BYTES` | Capacidad de la caché de lectura del almacén de metadatos. | No | Derivado automáticamente | `extraEnv` |
| `KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES` | Presupuesto total de memoria reservado para el búfer de escritura de metadatos. | No | Derivado automáticamente | `extraEnv` |
| `KURA_METADATA_STORE_WRITE_BUFFER_BYTES` | Tamaño de cada búfer de escritura de metadatos antes del flush. | No | Derivado automáticamente | `extraEnv` |
| `KURA_METADATA_STORE_MAX_WRITE_BUFFERS` | Número máximo de búferes de escritura de metadatos que se mantienen en memoria. | No | Derivado automáticamente | `extraEnv` |
| `KURA_MULTIPART_UPLOAD_TTL_MS` | Tiempo máximo que una carga multipart en progreso puede permanecer antes de expirar. | No | `86400000` | `extraEnv` |
| `KURA_MULTIPART_JANITOR_INTERVAL_MS` | Frecuencia con la que Kura busca cargas multipart obsoletas. | No | `600000` | `extraEnv` |
| `KURA_BACKFILL_MARGIN_PERCENT` | Proporción del anillo de segmentos ordenados por antigüedad, contando desde el más nuevo, que limita hasta qué punto hacia atrás llega un pase de backfill. | No | `40` | `config.backfill.marginPercent` |
| `KURA_BACKFILL_READY_RING_PERCENT` | Nivel de llenado del anillo de segmentos en el que un nodo que aún ejecuta su primer ciclo de backfill se reporta como listo. | No | Mitad de `KURA_BACKFILL_MARGIN_PERCENT` | `config.backfill.readyRingPercent` |
| `KURA_BACKFILL_BATCH_BYTES` | Umbral de bytes contra el que se compone un lote de cuerpos de backfill, y el tamaño por encima del cual una entrada se obtiene de forma individual. | No | `33554432` | `config.backfill.batchBytes` |
| `KURA_TOKIO_WORKER_THREADS` | Número de hilos de trabajo de Tokio. | No | Derivado automáticamente | `extraEnv` |
| `KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | Endpoint de trazas OTLP. Déjalo vacío para desactivar el rastreo. | No | Desactivado | `config.telemetry.otlpTracesEndpoint` |
| `KURA_OTEL_SERVICE_NAME` | Nombre del servicio de OpenTelemetry. | Sí | Sin valor predeterminado | Nombre del pod en Helm |
| `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | Entorno de despliegue de OpenTelemetry. | Sí | Sin valor predeterminado | `config.telemetry.deploymentEnvironment` |
| `KURA_SENTRY_DSN` | DSN de Sentry para reportes de pánico y errores. | No | Desactivado | `extraEnv` o `extraEnvFrom` |
| `KURA_NODE_COUNTRY` | País ISO 3166-1 alfa-2 del centro de datos donde se ejecuta el nodo, marcado en las trazas exportadas como `geo.country.iso_code`. | No | Derivado de `KURA_REGION` cuando su prefijo es un código de país | `extraEnv` |
| `KURA_NODE_SUBDIVISION` | Subdivisión ISO 3166-2 de ese centro de datos (p. ej., `US-CA`), marcado como `geo.region.iso_code`. | No | Sin configurar | `extraEnv` |
| `KURA_AUTH_ENABLED` | Requiere que los clientes presenten un token válido de Tuist. Establecer `KURA_AUTH_TUIST_URL` habilita la autorización por sí solo, y establecer esto en `false` no la desactiva: elimina la URL para ejecutar un nodo sin autorización. Con la URL sin definir, `false` mantiene el nodo abierto a propósito, sin la advertencia de inicio, y permite que cualquiera que pueda acceder a él limpie la caché. | No | Desactivado | `auth.enabled`, o `extraEnv` para `false` |
| `KURA_AUTH_TUIST_URL` | Servidor de Tuist contra el que el nodo se autoriza. Habilita la autorización por sí solo. | Requerido cuando la autorización está habilitada | Sin valor predeterminado | `auth.tuistUrl` |
| `KURA_AUTH_TUIST_CONNECT_TIMEOUT_MS` | Tiempo de espera de conexión para las llamadas a ese servidor. | No | `500` | `extraEnv` |
| `KURA_AUTH_TUIST_REQUEST_TIMEOUT_MS` | Tiempo de espera de solicitud para las llamadas a ese servidor. | No | `1500` | `extraEnv` |
| `KURA_AUTH_JWT_SECRET` | Secreto compartido para los tokens que el propio nodo puede leer, omitiendo un viaje de ida y vuelta. Firma y verifica, así que úsalo solo donde el nodo y el servidor estén en el mismo límite de confianza. Los nodos autoalojados normalmente dejan esto sin configurar. | No | Desactivado | `extraEnv` o `extraEnvFrom` |
| `KURA_AUTH_JWT_PUBLIC_KEY` | Mitad pública del par de claves con el que el servidor firma los tokens de caché, como uno o más bloques PEM concatenados. Lee esos tokens sin poder generar ninguno, que es lo que debe tener un nodo accesible desde internet. Mutuamente excluyente con `KURA_AUTH_JWT_SECRET`. | No | Desactivado | `extraEnvFrom` |
| `KURA_AUTH_JWT_ALGORITHM` | Algoritmo para esa clave: `HS256`, `HS384` o `HS512` con un secreto, `ES256` con una clave pública. | No | `HS256` con un secreto, `ES256` con una clave pública | `extraEnv` |
| `KURA_AUTH_JWT_ISSUER` | Emisor que deben incluir los tokens. | No | No marcado | `extraEnv` |
| `KURA_AUTH_JWT_AUDIENCES` | Audiencias separadas por comas que deben incluir los tokens. | No | No marcado | `extraEnv` |
| `KURA_AUTH_CACHE_MAX_ENTRIES` | Número máximo de entradas que se mantienen en cada una de las cachés de autenticación y autorización. | No | `100000` | `extraEnv` |
| `KURA_ENROLL_ON_BOOT` | Registra el nodo en el plano de control en cada inicio, aprovisionando su certificado de par y proporcionando `KURA_TENANT_ID` y `KURA_PEERS`. | No | Desactivado | No compatible con el chart |
| `KURA_CONTROL_PLANE_URL` | Servidor de Tuist contra el que se registra el nodo. | Obligatorio al inscribirse | Sin valor predeterminado | `extraEnv` |
| `KURA_CONTROL_PLANE_CLIENT_ID` | ID de cliente de la credencial del nodo generada en el panel. | Requerido al autorizar, incorporar o registrar | Sin valor predeterminado | `extraEnv` o `extraEnvFrom` |
| `KURA_CONTROL_PLANE_CLIENT_SECRET` | Secreto de cliente emparejado con `KURA_CONTROL_PLANE_CLIENT_ID`. | Requerido al autorizar, incorporar o registrar | Sin valor predeterminado | `extraEnv` o `extraEnvFrom` |
| `KURA_REGISTRATION_URL` | URL absoluta a la que el nodo envía los pulsos de registro, anunciando su endpoint visible para el cliente. | Obligatorio al registrarse | Sin valor predeterminado | `extraEnv` |
| `KURA_ADVERTISED_HTTP_URL` | URL de caché visible para el cliente que el plano de control entrega a los clientes. Debe ser accesible para todos los clientes de la cuenta. | Obligatorio al registrarse | Sin valor predeterminado | `extraEnv` |
| `KURA_REGISTRATION_INTERVAL_MS` | Cadencia de los pulsos de registro. El periodo de concesión abarca varios pulsos perdidos, por lo que un único pulso perdido no da de baja el endpoint. | No | `60000` | `extraEnv` |

Si habilitas mTLS interno entre pares, establece `KURA_INTERNAL_TLS_CA_CERT_PATH`, `KURA_INTERNAL_TLS_CERT_PATH`, y `KURA_INTERNAL_TLS_KEY_PATH` juntos. `KURA_NODE_URL` y cada valor en `KURA_PEERS` debe usar entonces `https://` con el puerto interno de pares.
