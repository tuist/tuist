---
{
  "title": "Servidor",
  "titleTemplate": ":title | Autoalojamiento | Servidor | Guías | Tuist",
  "description": "Aprende a desplegar el servidor de Tuist en tu propia infraestructura."
}
---
# Servidor {#server}

Ofrecemos una versión autoalojada del servidor de Tuist para organizaciones que requieren más control sobre su infraestructura. Esta versión te permite alojar Tuist en tu propia infraestructura, garantizando que tus datos permanezcan seguros y privados.

> [!WARNING]
> **Licencia requerida**
>
> El autoalojamiento de Tuist requiere una licencia de pago legalmente válida. La versión on-premise de Tuist está disponible solo para organizaciones en el plan Enterprise. Si estás interesado en esta versión, por favor contacta a [contact@tuist.dev](mailto:contact@tuist.dev).

## Frecuencia de publicación {#release-cadence}

El servidor de Tuist y el servidor de caché Kura se publican a través de tres canales de imágenes de GHCR: **canary** (cada commit a `main`), **release candidate** (se genera cada lunes, se prueba durante una semana), y **stable** (se promueve el lunes siguiente). Solo las versiones estables mueven `:latest` y se resuelven por defecto; canary y release candidate son prereleases de GitHub en los que puedes optar fijando su etiqueta. El servidor y Kura avanzan al mismo ritmo semanal, al mismo tiempo que el <.localized_link href="/cli/release/channels">calendario de publicación del CLI de Tuist</.localized_link>.

Seguimos [versionado semántico](https://semver.org/) para garantizar un versionado y una compatibilidad predecibles. El componente mayor se utiliza para marcar cambios incompatibles en el servidor de Tuist que requerirán coordinación con los usuarios autoalojados; no deberías esperar que lo usemos, y en caso de que sea necesario, ten la seguridad de que trabajaremos contigo para que la transición sea fluida.

Consulta la página de <.localized_link href="/guides/server/self-host/release/channels">Canales de publicación</.localized_link> para saber cómo se genera cada canal, cómo fijar uno en tu despliegue y la estrategia recomendada para mantener producción en una línea estable de movimientos lentos mientras un entorno de staging prueba la próxima versión.

## Actualización de sesiones del navegador {#browser-session-upgrade}

Las sesiones del navegador expiran después de siete días sin solicitudes de página autenticadas o interacción con LiveView, y a más tardar 30 días después de la autenticación. 'Recordarme' restaura la misma sesión del lado del servidor y no puede extender ninguno de los dos plazos. La actividad se registra una vez por minuto, por lo que una sesión inactiva puede expirar hasta 59 segundos antes. Los latidos de WebSocket, las reconexiones automáticas y las actualizaciones en segundo plano no renuevan la actividad. Estos plazos no cambian las credenciales de la máquina ni la duración de los tokens de API.

Ejecuta la migración aditiva `users_tokens` antes de iniciar los procesos de la aplicación actualizados. Las filas existentes no se rellenan: su hora de creación limita la inactividad y la expiración absoluta, y deben autenticarse de nuevo antes de acceder a una organización con SSO obligatorio. El proveedor del callback, el emisor o el Workspace verificado, y la conexión SSO personalizada se almacenan del lado del servidor y se comparan con la configuración actual de la organización. Una cuenta vinculada no es una prueba de autenticación de sesión.

Actualiza cada réplica web de servicio antes de considerar la política como aplicada. Los binarios más antiguos aún pueden aceptar sus antiguas sesiones de 60 días y no aplican el nuevo límite de LiveView; las versiones mixtas son compatibles con el esquema pero no equivalentes en política. Espera que los usuarios tengan que iniciar sesión de nuevo. Volver a binarios más antiguos debilita estos controles; si es necesario volver a un esquema anterior, detén todos los binarios que lean los nuevos campos antes de eliminarlos. Nunca extiendas las sesiones antiguas ni infieras la procedencia para evitar la reautenticación.

## MFA con app de autenticación {#authenticator-app-mfa}

El servidor incluye autenticación de dos factores nativa con app de autenticación (TOTP). El panel aún no tiene un enlace a esta funcionalidad; una versión posterior añadirá el punto de entrada en la configuración. No requiere ningún indicador de activación, dependencia de servicio alojado ni credenciales de proveedor de identidad: solo PostgreSQL, la migración que se detalla a continuación, un autenticador TOTP y una clave de cifrado estable compartida por todas las réplicas de servicio (`TUIST_SECRET_KEY_ENCRYPTION`, con `TUIST_SECRET_KEY_BASE` como alternativa). Mantén los relojes del servidor y del autenticador sincronizados. La verificación MFA y su presupuesto compartido de cinco códigos fallidos cada cinco minutos utilizan bloqueos de fila de PostgreSQL, no Redis.

La configuración requiere haber iniciado sesión en los últimos cinco minutos, introducir la clave de configuración en una app de autenticación TOTP y confirmar un código generado por la app. Se muestran diez códigos de recuperación de un solo uso una única vez; guárdalos de forma segura. Desactivar el factor también requiere un inicio de sesión reciente y un autenticador o código de recuperación sin usar. Los cambios en el factor revocan otras sesiones del navegador. El restablecimiento de contraseñas no elimina el MFA, con una excepción: la primera vez que alguien verifica la dirección de una cuenta creada o renombrada por el aprovisionamiento de SCIM, Tuist elimina una app de autenticación registrada previamente, ya que la organización podría haberla registrado. La app se mantiene si el propietario ya había reclamado la cuenta, vuelve a través de un inicio de sesión ya vinculado a ella, tiene una dirección en el dominio de inicio de sesión de confianza de su organización o tiene una en `TUIST_OPERATOR_EMAIL_DOMAIN`. De lo contrario, esta implementación no ofrece una alternativa basada únicamente en el correo electrónico ni una omisión por parte del administrador en caso de pérdida del factor.

Una vez inscrito, cada nuevo inicio de sesión en el navegador, incluido el inicio de sesión federado, requiere el segundo factor nativo antes de recibir una sesión o completar la autorización del CLI/dispositivo basada en navegador. El inicio de sesión directo por contraseña y la API de Apple rechazan a los usuarios inscritos y les indican que usen el inicio de sesión en el navegador. Las nuevas reclamaciones de agentes de correo para usuarios inscritos requieren una sesión de navegador verificada por MFA; las reclamaciones heredadas solo de buzón se rechazan. Los tokens de API existentes, las credenciales de máquina, las identidades de carga de trabajo y sus reglas de renovación no cambian. Este es un soporte opcional por usuario, no un mandato de MFA para toda la organización, ni una verificación de la política de MFA propia de un proveedor de identidad. El SSO de la organización sigue requiriendo el proveedor/emisor configurado correctamente además del factor nativo.

No se requiere correo electrónico para la inscripción, el inicio de sesión, el uso de códigos de recuperación o la desactivación del MFA. Las notificaciones de cambio de factor son de mejor esfuerzo; un fallo en la entrega no deshace un cambio completado.

Ejecuta la migración aditiva independiente `user_mfa`/`users_tokens.mfa_verified_at` antes del nuevo binario. El secreto TOTP utiliza la clave de cifrado de Vault existente; conserva esa clave y sus copias de seguridad. Completa la actualización de **todas las réplicas de servicio de autenticación antes de permitir la inscripción en MFA**. Los binarios más antiguos pueden omitir el MFA nativo, por lo que no son un objetivo de reversión compatible con la política después de la inscripción. Eliminar el esquema de MFA destruye el estado de inscripción y recuperación; detén primero los lectores y conserva una copia de seguridad cifrada. La compatibilidad de esquemas de versiones mixtas no es evidencia de que se apliquen los controles de MFA o de sesión del navegador.

## Límite de actualización y reversión de OAuth {#oauth-upgrade-and-rollback-boundary}

La eliminación de la caché de entidades de OAuth requiere una actualización por fases para las instalaciones existentes. Antes de desplegar una versión que detenga las invalidaciones de la caché de OAuth, despliega primero la versión de compatibilidad de lectura autorizada desde [#14040](https://github.com/tuist/tuist/pull/14040) a **todos los lectores y escritores de OAuth**. Esta fase de compatibilidad aparece por primera vez en la **1.355** línea de lanzamiento: `ghcr.io/tuist/tuist:1.355.0-rc.1` la incluye; los despliegues en producción deben usar una versión estable `1.355.x` una vez promovida. Las instalaciones en la 1.354 o anteriores deben completar esta fase antes de actualizar a una versión posterior que incluya la eliminación. Mantén la línea 1.355 exclusivamente para compatibilidad: no hagas backport de la eliminación de invalidaciones a esta línea.

El commit de compatibilidad original también está disponible como `ghcr.io/tuist/tuist:sha-c8e54471a425`. Otra imagen es adecuada como fase de compatibilidad solo si preserva las lecturas autorizadas **y conserva las invalidaciones heredadas** mientras los consumidores antiguos permanezcan. Ejecuta las migraciones normales de la base de datos de esa fase antes de servir tráfico, incluyendo el índice de búsqueda de tokens de actualización.

Revisa todas las réplicas web, workers en segundo plano, trabajos programados e imágenes de procesador fijadas por separado en cada entorno. Espera a que termine el despliegue de compatibilidad y verifica que no queden binarios que lean la caché antes de eliminar las invalidaciones. No permitas que una etiqueta de imagen flotante omita esta fase durante una actualización automatizada. Las instalaciones nuevas sin consumidores antiguos no necesitan un despliegue intermedio.

> [!WARNING]
> **Mantén un objetivo de reversión con lectura autorizada**
>
> Una vez eliminadas las invalidaciones, una reversión continua ordinaria debe tener como objetivo la #14040 u otra versión con lectura autorizada. Las entradas de la caché de OAuth retenidas pueden estar obsoletas incluso después de que todos los procesos sin invalidación se hayan detenido, y una réplica que lea la caché reiniciada puede importarlas desde sus pares.
>
> Revertir a una versión anterior requiere detener y drenar **todos los** consumidores de OAuth sin invalidación, y luego limpiar o reemplazar **cada** participante retenido de la caché de Boruta antes de iniciar cualquier consumidor que lea la caché. Evita que los participantes retenidos se vuelvan a unir. Drenar solo el ingress o reiniciar solo las réplicas web es insuficiente; coordina esta recuperación con tu contacto de soporte de Tuist en lugar de limpiar las cachés o revertir las migraciones de la base de datos automáticamente.

## Clustering multi-réplica {#multi-replica-clustering}

Los despliegues web multi-réplica compatibles requieren clustering de Erlang para las notificaciones de Phoenix PubSub y Oban PG entre réplicas, no como autoridad para la autenticación. El chart rechaza múltiples réplicas, incluyendo un autoscaler que puede crecer a más de una réplica, cuando `server.cluster.enabled` es false. Los despliegues sin clúster aceptados anteriormente deben planificar esta actualización en lugar de omitir la protección. Completa la <.localized_link href="/guides/server/self-host/server#oauth-upgrade-and-rollback-boundary">secuencia de actualización de OAuth</.localized_link>, incluyendo la eliminación de invalidaciones, antes de cambiar la membresía.

Crea un Secret de cookie privado en el namespace de la release usando tu gestor de secretos, y luego configura su nombre y clave:

```yaml
server:
  replicaCount: 2
  cluster:
    enabled: true
    distributionPort: 9100
    cookieExistingSecret: tuist-server-cluster
    cookieExistingSecretKey: release-cookie
```

La cookie debe tener alta entropía y ser compartida por todas las réplicas web participantes. Nunca uses la cookie integrada en una imagen publicada: la posesión de una cookie de distribución otorga ejecución remota en sus nodos. El inicio de una release distribuida ahora rechaza una `RELEASE_COOKIE` privada faltante o un puerto inválido, incluyendo `RELEASE_DISTRIBUTION=name` o `sname` configurados explícitamente sin descubrimiento por DNS. Los despliegues que no usan el chart también deben configurar `TUIST_CLUSTER_DNS_SERVICE`, `TUIST_CLUSTER_APP_NAME` y la IP del pod o nombre del nodo de forma consistente. El descubrimiento actualmente usa registros A de IPv4.

Con un `helm upgrade` conectado al servidor habitual, dejar `cookieExistingSecret` vacío crea un Secret de cookie y reutiliza su valor actual en actualizaciones posteriores. El `helm template` sin conexión, Argo CD y otros renderizadores de GitOps sin búsqueda de Secrets en vivo no pueden preservar ese valor generado; deben usar `cookieExistingSecret` respaldado por un Secret estable gestionado por separado. No cambies la clave de la cookie para rotar un clúster en vivo implícitamente. La rotación de cookies necesita una migración o reinicio coordinado de cada participante; actualizar solo un Secret no actualiza los procesos existentes.

El primer despliegue desde cookies integradas en la imagen forma islas de membresía antiguas y nuevas separadas hasta que todas las réplicas web usen el Secret privado. Planifica una ventana de migración para las actualizaciones en tiempo real. Los despliegues continuos posteriores forman clústeres de versiones mixtas, así que valida PubSub, las notificaciones de Oban y el reemplazo de pares entre las versiones antiguas y nuevas reales. Estas notificaciones no son garantías de entrega duradera. Mantén una imagen de reversión con lectura autorizada y conserva la misma cookie privada al revertir a una versión compatible.

Permite EPMD (TCP 4369) y el puerto de distribución configurado solo entre pares de servidor de confianza, nunca desde cargas de trabajo de inquilinos o la red pública. Verifica el aislamiento real de ingress/egress en tu entorno; renderizar una NetworkPolicy no prueba la aplicación ni la accesibilidad del backend. Un canario de dos réplicas bajo carga continua debe pasar la unión, el reemplazo continuo y el fallo/recuperación antes de su promoción. El DNS se usa para descubrir pares, no para desconectar nodos sanos ante una respuesta fallida o parcial transitoria; la pérdida real de nodos y la prevención de particiones de OTP siguen aplicándose. libcluster aún puede registrar una operación "desconectada" exitosa para el callback de retención sin cerrar una conexión; establece la membresía real a partir de eventos de nodo arriba/abajo o `Node.list()`, no solo de esa línea de log.

## Despliegue continuo {#continuous-deployment}

Recomendamos mantener producción fijada a una línea menor estable (por ejemplo, `ghcr.io/tuist/tuist:1.351`), de modo que las actualizaciones diarias solo incluyan correcciones retroportadas. Las líneas estables se promueven cada lunes a las 06:00 UTC después de una semana de pruebas en el canal de release-candidate; un entorno de staging en canary o en la etiqueta actual de release-candidate detectará regresiones antes de que lleguen a tus usuarios. Consulta los <.localized_link href="/guides/server/self-host/release/channels">canales de lanzamiento</.localized_link> para ver la estrategia de fijación recomendada.

Si prefieres adoptar nuevas funcionalidades a medida que se vuelven estables sin tocar tus manifiestos, fija `:latest`. La etiqueta se mueve una vez a la semana el lunes por la mañana, así que programa tu ventana de despliegue en consecuencia. Aquí tienes un ejemplo de workflow de GitHub Actions que busca y despliega la última imagen estable en esa cadencia:

```yaml
name: Update Tuist Server
on:
  schedule:
    - cron: '0 8 * * 1' # Mondays 08:00 UTC, after the weekly stable promote
  workflow_dispatch: # Allow manual runs

jobs:
  update:
    runs-on: ubuntu-latest
    steps:
      - name: Check and deploy latest version
        run: |
          # Your deployment commands here
          # Example: docker pull ghcr.io/tuist/tuist:latest
          # Deploy to your infrastructure
```

<span id="network-trusted-report-publishing"></span>
<span id="network-trusted-cache-access"></span>

## Acceso de confianza de red {#network-trusted-access}

Las instalaciones autoalojadas pueden permitir a los desarrolladores en una red de confianza enviar análisis, usar la caché o ambas cosas sin iniciar sesión. El panel de control y la administración siguen requiriendo autenticación.

Habilita solo las funcionalidades que necesitas:

| Variable de entorno del servidor | Permite sin iniciar sesión |
| --- | --- |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` | Enviar análisis de compilaciones y tests |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS=true` | Leer y escribir resultados de compilación en caché |

Ambas configuraciones están **desactivadas por defecto**, independientes y se aplican a toda la instancia en todas las cuentas y proyectos, incluidos los privados. No están disponibles en Tuist alojado y no reemplazan la licencia de autoalojamiento.

El nombre anterior `TUIST_NETWORK_TRUSTED_REPORT_PUBLISHING` sigue siendo una alternativa de compatibilidad cuando `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` no está configurada.

> [!WARNING]
> Habilita estas configuraciones solo detrás de un límite de red de oficina o VPN obligatorio. Cualquiera que pueda acceder a un endpoint habilitado puede enviar informes o, con el acceso a la caché habilitado, leer y sobrescribir los resultados en caché. Esto permite la telemetría falsificada, el envenenamiento de la caché y el agotamiento de la capacidad. Las respuestas de los informes también pueden revelar identificadores de proyectos privados y sistemas de compilación. Tuist no verifica la membresía en la VPN ni confía en los encabezados IP reenviados como prueba de membresía.

### Configurar la instancia {#network-trusted-instance-configuration}

1. Restringe el servidor de Tuist, cada listener HTTP/gRPC de Kura y cualquier ingress de Bazel BES a tu red de confianza mediante un firewall o un ingress privado.
2. Actualiza cada servidor y réplica de Kura antes de actualizar los clientes. Mantén habilitada la autenticación de Kura con `KURA_AUTH_TUIST_URL` y sus credenciales del plano de control; deshabilitarla omite estas restricciones. Configura tu endpoint de caché usando la <.localized_link href="/guides/features/cache/self-hosting">guía de caché autoalojada</.localized_link>.
3. Configura las variables deseadas en cada réplica relevante del servidor de Tuist y luego reinícialas o redespliégalas. Solo el valor exacto `true` habilita una configuración. No hay ningún interruptor en el panel de control ni un flag separado de Kura.

### Configurar los clientes {#network-trusted-client-configuration}

Configura la URL final del servidor autoalojado y el proyecto en cada cliente compatible. Los clientes descubren automáticamente qué funcionalidades están habilitadas cuando no hay credenciales; no se necesita ninguna activación por parte del cliente. El descubrimiento no sigue redirecciones. Las credenciales existentes siguen en uso, y las credenciales no válidas o con error de actualización provocan un error en lugar de volver al modo anónimo. Inicia sesión de nuevo o cierra sesión explícitamente para recuperarte.

Antes de habilitar el acceso a los análisis, actualiza todas las herramientas que comparten credenciales a versiones que preserven las credenciales corruptas o rechazadas, rechacen los directorios de credenciales ilegibles y omitan los orígenes de Git de los informes sin firmar. Las herramientas anteriores pueden eliminar las credenciales y permitir involuntariamente el modo anónimo; una actualización solo del servidor no puede solucionar esto. Si al servidor le falta soporte de descubrimiento o se revierte a una versión anterior, los clientes deben autenticarse. La configuración anterior del cliente `TUIST_NETWORK_TRUSTED_PUBLISHING` ya no se aplica.

- **Análisis:** Envía solo informes completados de Xcode, Gradle, Elixir/Mix y Bazel, sin acceso a archivos, adjuntos, cobertura, planificación de shards o informes existentes. Las afirmaciones de los actores no están verificadas; la telemetría sin firmar no impulsa evidencia de tests de confianza ni automatización. Consulta la guía de <.localized_link href="/guides/features/build-insights/xcode#network-trusted-publishing">Xcode</.localized_link>, <.localized_link href="/guides/features/build-insights/gradle#network-trusted-publishing">Gradle</.localized_link> y <.localized_link href="/guides/features/build-insights/elixir#network-trusted-publishing">Elixir</.localized_link> para la configuración del cliente y detalles de privacidad.
- **Caché:** Compatible con la caché de compilación/módulos de la CLI, la caché de Bazel y la caché de tareas de Gradle. Las purgas de caché y las descargas de Remote Asset siguen requiriendo credenciales. Los clientes sin soporte deben seguir autenticándose.
- **Bazel:** Los informes requieren un `TUIST_BAZEL_BES_BACKEND` explícito y un Kura compatible. Las opciones de caché e informes se habilitan de forma independiente. Vuelve a ejecutar `tuist bazel setup` después de cambiar las credenciales o cualquiera de las configuraciones; vuelve a ejecutar `tuist cache config` para los cambios de configuración de la caché de compilación.

Las solicitudes de informes están limitadas a 8 MB, 60 solicitudes por minuto y 10.000 por día por proyecto. Los informes también están limitados en la cantidad de elementos que contienen, como 20.000 tareas o casos de test, y en su estructura JSON general. Los repositorios grandes pueden aumentar estos límites con `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES`, hasta el límite de solicitud de 50 MB del servidor, y `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER`, que multiplica cada límite de elementos y estructura. Un informe que supere un límite recibe como respuesta un HTTP 413. Aumentarlos permite que cualquier persona en la red de confianza envíe solicitudes proporcionalmente más grandes, así que mantén los límites de cuerpo del ingress en consonancia. Configura un Valkey compartido para cuotas en todo el despliegue con múltiples réplicas; de lo contrario, los límites son por proceso. Si un backend de cuotas compartido configurado no está disponible, se rechazan los informes sin firmar. Añade también límites de conexión, cuerpo y tasa en el ingress.

### Deshabilitar el acceso de red de confianza {#disable-network-trusted-publishing}

Configura la variable relevante a `false` y luego reinicia **cada réplica de servidor relevante**. Las réplicas antiguas pueden seguir aceptando solicitudes sin credenciales hasta que se reemplacen. El acceso a la caché se detiene para las nuevas solicitudes en un plazo de 60 segundos después de que la última réplica cambie; las transferencias en curso no se cancelan. Bloquea el tráfico en el ingress primero si se requiere una revocación inmediata. Los informes existentes conservan su visibilidad y retención habituales, y los clientes autenticados siguen funcionando.

## Requisitos de ejecución {#runtime-requirements}

Esta sección describe los requisitos para alojar el servidor de Tuist en tu infraestructura.

### Matriz de compatibilidad {#compatibility-matrix}

El servidor de Tuist ha sido probado y es compatible con las siguientes versiones mínimas:

| Componente | Versión mínima | Notas |
| --- | --- | --- |
| PostgreSQL | 15 | |
| ClickHouse | {{minimum_supported_clickhouse_version}} | Requerido para análisis |

### Ejecución de imágenes virtualizadas con Docker {#running-dockervirtualized-images}

Distribuimos el servidor como una [Docker](https://www.docker.com/) imagen a través de [Container Registry de GitHub](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry).

Para ejecutarlo, tu infraestructura debe admitir la ejecución de imágenes de Docker. Ten en cuenta que la mayoría de los proveedores de infraestructura lo admiten porque se ha convertido en el contenedor estándar para distribuir y ejecutar software en entornos de producción.

### base de datos de Postgres {#postgres-database}

Además de ejecutar las imágenes de Docker, necesitarás una [base de datos de Postgres](https://www.postgresql.org/) para almacenar datos relacionales. La mayoría de los proveedores de infraestructura incluyen bases de datos de Postgres en su oferta (por ejemplo, [AWS](https://aws.amazon.com/rds/postgresql/) & [Google Cloud](https://cloud.google.com/sql/docs/postgres)).

> [!NOTE]
> **Migraciones**
>
> El punto de entrada de la imagen de Docker ejecuta automáticamente cualquier migración de esquema pendiente antes de iniciar el servicio.


### Base de datos de ClickHouse {#clickhouse-database}

Tuist usa [ClickHouse](https://clickhouse.com/) para almacenar y consultar grandes cantidades de datos de análisis. ClickHouse es **obligatorio** para funcionalidades como el análisis de compilaciones. Puedes elegir entre alojar ClickHouse por tu cuenta o usar su servicio alojado.

> [!NOTE]
> **Migraciones**
>
> El punto de entrada de la imagen de Docker ejecuta automáticamente cualquier migración de esquema de ClickHouse pendiente antes de iniciar el servicio.

Las configuraciones integradas de Docker Compose y Helm para ClickHouse reducen el nivel de registro de texto de ClickHouse del valor predeterminado `trace` de la imagen a `information`, que es de donde proviene la mayor parte del volumen de `system.text_log`. Ambas también pueden limitar las tablas de registro operativo `system.*` propias de ClickHouse, que de otro modo no tienen límite, pero esto está desactivado por defecto; consulta más abajo. Las implementaciones externas de ClickHouse deben configurar estos registros operativos directamente en su servicio de ClickHouse.

#### Topología de replicación de ClickHouse {#clickhouse-replication-topology}

ClickHouse con múltiples réplicas detrás de Tuist solo es compatible con ClickHouse Cloud. ClickHouse autogestionado es de una sola réplica.

Las migraciones de ingesta emiten un motor `MergeTree` simple. En Cloud, esto se convierte de forma transparente en un `SharedMergeTree`, por lo que las escrituras van al almacenamiento de objetos compartido y cualquier cantidad de réplicas funciona. En ClickHouse autogestionado, `MergeTree` escribe en el disco local de una sola réplica; una configuración con múltiples réplicas dividirá la ingesta silenciosamente entre las réplicas o rechazará el CREATE con `UNKNOWN_STORAGE: Only tables with a Replicated engine or tables which do not store data on disk are allowed in a Replicated database.` dependiendo de cómo se configure `database_replicated_allow_only_replicated_engine` para el usuario que se conecta.

Ejecuta un shard con una réplica en ClickHouse autogestionado y realiza copias de seguridad periódicas del directorio de datos de ClickHouse. No hay una segunda réplica a la que recurrir si se pierde el nodo.

#### Limitación de la retención de registros operativos {#capping-operational-log-retention}

La retención se puede aplicar a `system.text_log`, `system.query_log`, `system.query_thread_log`, `system.query_views_log`, `system.trace_log`, `system.metric_log`, `system.asynchronous_metric_log` y `system.part_log`.

Activarla es un paso único e irreversible en una instancia que ya tiene datos, por lo que ninguno de los bundles lo hace por ti. Cualquier ventana de retención hace que las definiciones de esas tablas dejen de coincidir con su configuración, por lo que ClickHouse renombra cada una y crea una tabla nueva, como se describe en [tablas de registro sustituidas](#superseded-log-tables). La generación que queda atrás contiene todo lo acumulado hasta el momento y no tiene su propia retención, por lo que, a menos que la recuperes en el mismo paso, permanecerá en el disco para siempre y la nueva ventana solo limitará las filas escritas a partir de entonces. Activa ambas a la vez:

```yaml
clickhouse:
  embedded:
    systemLogs:
      ttlDays: 14
      supersededTables: delete
```

Ese único `helm upgrade` es autocontenido, porque cambiar `ttlDays` de vacío a un valor añade el montaje directo y reinicia el pod de ClickHouse: se reinicia, sustituye las tablas y el Job posterior a la actualización las elimina. Despliega con `helm upgrade --wait` para que el pod se reinicie antes de que se ejecute el Job; de lo contrario, las generaciones aparecen después de que haya buscado, y el siguiente `helm upgrade` las recuperará en su lugar.

Con Docker Compose, descomenta el volumen `clickhouse-log-ttl.xml` en el servicio `clickhouse` de `docker-compose.yml` y configura ambas variables en `.env`:

```bash
CLICKHOUSE_SYSTEM_LOG_TTL_DAYS=14
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

Una vez recuperado el espacio, puedes eliminar `supersededTables`/`CLICKHOUSE_SUPERSEDED_LOG_TABLES` de nuevo a `ignore`, para que una futura actualización de ClickHouse no descarte el historial por sí sola.

#### Tablas de log sustituidas {#superseded-log-tables}

ClickHouse comprueba al inicio si cada tabla de log del sistema sigue coincidiendo con su configuración. Cuando no es así, renombra la tabla existente a `system.<name>_0`, luego a `_1`, `_2`, y así sucesivamente, y crea una nueva. Esto ocurre cuando cambias la ventana de retención y en cualquier actualización de ClickHouse que modifique el esquema de un log del sistema.

Renombrar una tabla no copia sus datos, por lo que no consume espacio en disco adicional. Lo que ocurre después con la tabla sustituida depende de la tabla de la que proviene, ya que conserva la retención que tuviera la tabla activa en el momento de ser sustituida. La primera vez que habilitas la retención, la tabla que se sustituye no tiene ninguna, por lo que conserva todo el historial acumulado hasta ese momento de forma indefinida. Un cambio posterior en la ventana sustituye una tabla que ya tiene un TTL, por lo que esos datos expiran por sí solos y dejan una tabla vacía. ClickHouse nunca elimina las tablas en sí, por lo que en una instancia de larga duración se acumulan de todos modos.

Las tablas sustituidas se conservan por defecto, para que una actualización nunca descarte el historial operativo por sí sola. Establece la política a `delete` para eliminarlas en su lugar, lo que ocurre en `docker compose up` y en cada `helm upgrade`:

```bash
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

Con el chart de Helm, configura la misma política como un valor:

```yaml
clickhouse:
  embedded:
    systemLogs:
      supersededTables: delete
```

Eliminar una tabla sustituida recupera su espacio en disco. La tabla activa nunca se modifica, ni tampoco las filas escritas desde que fue sustituida.

Para recuperar el espacio una sola vez sin cambiar la política, elimina las tablas manualmente:

```sql
SELECT name FROM system.tables WHERE database = 'system' AND match(name, '_log_[0-9]+$');
DROP TABLE IF EXISTS system.text_log_0 SYNC;
```

La base de datos `system` utiliza el motor `Atomic`, que aplaza un `DROP TABLE` simple durante `database_atomic_delay_before_drop_table_sec` (ocho minutos por defecto). `SYNC` elimina los datos de inmediato, que es lo que necesitas cuando eliminas estas tablas porque el disco está lleno.


### Almacenamiento {#storage}

También necesitarás una solución para almacenar archivos (por ejemplo, binarios de frameworks y librerías). El servidor de Tuist admite almacenamiento compatible con S3 y Azure Blob Storage para los artefactos propiedad del servidor.

> [!TIP]
> **Caché optimizada**
>
> Si tu objetivo principal es reducir la latencia de la caché, puede que no necesites alojar todo el servidor por tu cuenta. Puedes desplegar nodos Kura autoalojados cerca de tu CI o red de desarrolladores y conectarlos al servidor de Tuist alojado o a tu servidor autoalojado.
>
> Consulta la <.localized_link href="/guides/cache/self-host">guía de caché autoalojada</.localized_link>.


### Nodos Kura autoalojados {#self-hosted-cache-nodes}

Para usar nodos Kura autoalojados con un servidor de Tuist autoalojado:

1. Configura `KURA_CONTROL_PLANE_CLIENT_ID` y `KURA_CONTROL_PLANE_CLIENT_SECRET` en el servidor de Tuist. El ID de cliente **debe ser un UUID**. Genera el UUID y un secreto aleatorio usando los comandos de la <.localized_link href="/guides/cache/self-host#control-plane-client">guía de caché autoalojada</.localized_link> y guárdalos en los secretos de tu despliegue.
2. Despliega los nodos Kura siguiendo la <.localized_link href="/guides/cache/self-host">guía de caché autoalojada</.localized_link>, utilizando la misma credencial del plano de control.
3. Configura cada nodo Kura con `KURA_REGISTRATION_URL` y `KURA_ADVERTISED_HTTP_URL`. Los latidos de registro indican al servidor qué endpoints de Kura listos para los clientes puede anunciar a la CLI.

## Configuración {#configuration}

La configuración del servicio se realiza en tiempo de ejecución mediante variables de entorno. Dada la naturaleza sensible de estas variables, te aconsejamos cifrarlas y almacenarlas en soluciones seguras de gestión de contraseñas. Ten por seguro que Tuist maneja estas variables con el máximo cuidado, asegurando que nunca se muestren en los logs.

> [!NOTE]
> **Comprobaciones de inicio**
>
> Las variables necesarias se verifican en el inicio. Si falta alguna, el inicio fallará y el mensaje de error detallará las variables ausentes.


### Analíticas de la organización {#organization-context}

Los servidores autoalojados desactivan las analíticas de la organización de forma predeterminada. Establece `TUIST_ORGANIZATION_CONTEXT_ENABLED=1` y reinicia el servidor y los workers para calcular los recuentos diarios localmente. Los agentes autorizados pueden solicitar los recuentos a través de la [herramienta MCP `get_organization_context`](/guides/features/agentic-coding/mcp).

Cada día a las 04:17 UTC, una tarea en segundo plano lee los últimos siete días de actividad de tests de CI y compilaciones de Xcode desde ClickHouse y reemplaza una instantánea en PostgreSQL. El contexto estará disponible después de la primera actualización. Tuist ignora las instantáneas de más de 48 horas de antigüedad.

### Configuración de la licencia {#license-configuration}

Como usuario on-premise, recibirás una licencia que deberás exponer como variable de entorno. La licencia se utiliza para validar el despliegue y garantizar que el servicio se ejecuta dentro de los términos del acuerdo.

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Ejemplo |
| --- | --- | --- | --- | --- |
| `TUIST_LICENSE` | La licencia proporcionada tras firmar el acuerdo de nivel de servicio. Acepta tanto la clave de licencia estándar como el certificado codificado en base64 utilizado en entornos aislados donde el servidor no puede contactar con servicios externos. | Sí | | `******` |

> [!WARNING]
> **Fecha de expiración**
>
> Las licencias tienen una fecha de expiración. Los usuarios recibirán una advertencia al usar comandos de Tuist que interactúan con el servidor si la licencia expira en menos de 30 días. Si estás interesado en renovar tu licencia, contacta a [contact@tuist.dev](mailto:contact@tuist.dev).


### Configuración base del entorno {#base-environment-configuration}

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Ejemplo |
| --- | --- | --- | --- | --- |
| `TUIST_APP_URL` | La URL base para acceder a la instancia desde Internet | Sí | | <https://tuist.dev> |
| `TUIST_SECRET_KEY_BASE` | La clave que se utilizará para cifrar información (p. ej., sesiones en una cookie) | Sí | | `c5786d9f869239cbddeca645575349a570ffebb332b64400c37256e1c9cb7ec831345d03dc0188edd129d09580d8cbf3ceaf17768e2048c037d9c31da5dcacfa` |
| `TUIST_SECRET_KEY_PASSWORD` | No | No | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS` | Clave secreta para generar tokens aleatorios | No | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS` | El `TUIST_SECRET_KEY_TOKENS` anterior, que sigue verificando los tokens emitidos antes de una rotación. Elimínalo una vez que hayan expirado (30 días) | No | | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS_ACCESS_UNTIL` | Cuando la clave anterior deje de verificar cualquier elemento salvo los tokens de actualización. Si la clave anterior se filtró, establécelo en 24 horas después de que el último servidor con la configuración anterior se detenga. | No | | `2026-12-31T12:00:00Z` |
| `TUIST_SECRET_KEY_ENCRYPTION` | Clave para el cifrado AES-GCM de datos confidenciales. Los valores de más de 32 bytes se truncan a los primeros 32 bytes; es preferible usar `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | No | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | Claves de cifrado `id:base64` separadas por comas, cada una de 32 bytes (`openssl rand -base64 32`). La primera cifra los datos nuevos; las demás y `TUIST_SECRET_KEY_ENCRYPTION` (id `V1`) siguen descifrando los datos existentes. Mueve los datos existentes a la clave actual con `bin/tuist eval 'Tuist.Release.reencrypt_vault("<id>")'` | No | | `k2:3q2+7w...` |
| `TUIST_SECRET_KEY_ENCRYPTION_CURRENT_KEY` | Id de la clave que cifra los datos nuevos, cuando no debe ser la primera de `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | No | | `V1` |
| `TUIST_SSO_CLIENT_ASSERTION_PRIVATE_KEYS` | Una o más claves privadas RSA (2048 bits o más), concatenadas como PEM, que permiten a las organizaciones autenticar Tuist ante su proveedor SSO de OAuth2 con `private_key_jwt` en lugar de un client secret. La primera clave firma; cada clave se publica en `/.well-known/sso-client-jwks.json`, con un certificado para cada una en `/.well-known/sso-client-certificates/<kid>.pem`. Para rotarlas, añade la nueva clave, deja que las organizaciones la registren y luego ponla la primera. Sin ella, las organizaciones solo pueden usar un client secret. | No | | |
| `TUIST_USE_IPV6` | Cuando `1` configura la aplicación para usar direcciones IPv6 | No | `0` | `1`|
| `TUIST_LOG_LEVEL` | La clave privada que se utiliza para que la aplicación de GitHub desbloquee funcionalidades adicionales, como publicar comentarios automáticos en PR. | No | `info` | [La clave privada que se utiliza para que la aplicación de GitHub desbloquee funcionalidades adicionales, como publicar comentarios automáticos en PR.](https://hexdocs.pm/logger/1.12.3/Logger.html#module-levels) |
| `TUIST_GITHUB_APP_NAME` | El slug de tu app de GitHub, obtenido de `https://github.com/apps/<slug>`. Necesario para instalar la app. Consulta <.localized_link href="/guides/server/self-host/server#platform-github">GitHub</.localized_link> | No | | `my-app` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | Te recomendamos usar la versión codificada en base64 para evitar problemas con caracteres especiales | No | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` | |
| `TUIST_GITHUB_APP_PRIVATE_KEY` | Te recomendamos usar la versión codificada en base64 para evitar problemas con caracteres especiales **La clave privada que se utiliza para que la aplicación de GitHub desbloquee funcionalidades adicionales, como publicar comentarios automáticos en PR.** | No | `-----BEGIN RSA...` | |
| `TUIST_OPERATOR_EMAIL_DOMAIN` | Los usuarios cuya dirección de correo termine en `@<this-domain>` y que hayan demostrado que la controlan pueden acceder a las URL de operaciones (`/ops/*`). Si no se establece, nadie podrá acceder a ellas. Consulta [Operaciones](#operations) | No | | `example.com` |
| `TUIST_SERVER_VERSION_IDENTIFIER` | Una etiqueta que se muestra como insignia en la barra de navegación del panel para identificar la instancia del servidor (por ejemplo, un número de versión o el nombre de una rama) | No | Rama de Git en dev | `v1.2.3` |
| `TUIST_WEB` | Habilitar el endpoint del servidor web | No | `1` | `1` o `0` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` | Permitir enviar análisis de compilaciones y tests sin iniciar sesión. Consulta [Acceso de confianza de red](#network-trusted-access) para conocer los requisitos de configuración y seguridad. | No | `false` | `true` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES` | El cuerpo más grande, comprimido o descomprimido, de un informe enviado sin iniciar sesión. El límite de solicitud de 50 MB del servidor sigue aplicándose. Consulta [Acceso de confianza de red](#network-trusted-access). | No | `8000000` | `20000000` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER` | Multiplica los límites de elementos y estructuras de los informes enviados sin iniciar sesión. Consulta [Acceso de confianza de red](#network-trusted-access). | No | `1` | `3` |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS` | Permitir lecturas y escrituras en la caché sin iniciar sesión. Consulta [Acceso de confianza de red](#network-trusted-access) para conocer los requisitos de configuración y seguridad. | No | `false` | `true` |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | El endpoint gRPC de un OpenTelemetry Collector al que enviar las trazas | No | | `http://localhost:4317` |
| `TUIST_LOKI_URL` | La URL base de un endpoint compatible con Loki al que enviar los logs (por ejemplo, Grafana Alloy o Loki) | No | | `http://localhost:3100` |

> [!WARNING]
> **Servir la aplicación a través de HTTPS**
>
> Las cookies de sesión están marcadas como `Secure`, por lo que los navegadores las descartan a través de `http://` plano y los usuarios no pueden iniciar sesión. Termina TLS frente al servidor (un proxy inverso con un certificado de tu CA interna es suficiente) y establece `TUIST_APP_URL` en la URL `https://`, incluso para despliegues internos o solo por VPN.

#### Direcciones de cliente detrás de un proxy inverso {#client-addresses-behind-a-reverse-proxy}

El servidor usa la dirección del cliente como clave para los inicios de sesión y los límites de tasa de la API, y registra las solicitudes. Detrás de un proxy inverso, lee esa dirección de `X-Forwarded-For` y solo cree lo que escribió un proxy en una red privada (RFC 1918, NAT de grado operador, loopback, link-local o direcciones locales únicas de IPv6): toma la dirección pública más a la derecha en la cabecera, por lo que un cliente no puede elegir su propia dirección enviando la cabecera. También se leen las entradas con un puerto, como `203.0.113.7:51234`.

Si el proxy se conecta al servidor desde una dirección pública, el servidor ignora la cabecera y cada solicitud cuenta como proveniente del proxy, por lo que todos los clientes comparten un mismo presupuesto de límite de tasa. Conecta el proxy al servidor a través de una red privada para mantener los límites por cliente. Las versiones anteriores tomaban la entrada más a la izquierda de `X-Forwarded-For` de cualquier conexión.

Si cualquier cosa en la que no confíes puede llegar al servidor a través de esa red privada, como otras cargas de trabajo en un clúster de Kubernetes, puede enviar estas cabeceras por sí misma y elegir su dirección. Establece `TUIST_TRUSTED_PROXIES` con los proxies, como una lista de direcciones, rangos CIDR y nombres DNS separados por comas, y el servidor solo creerá las cabeceras de reenvío que provengan de ellos. Los nombres DNS se resuelven cada cinco segundos, por lo que un Service headless que seleccione los Pods de tu controlador de ingress mantendrá la lista actualizada a medida que se reemplacen los Pods, por ejemplo `TUIST_TRUSTED_PROXIES=ingress-nginx-controller-peers.ingress-nginx.svc.cluster.local`. Una solicitud de cualquier otro par cuenta como proveniente de ese par.

Una vez establecido `TUIST_TRUSTED_PROXIES`, un nombre que no se resuelva a ninguna dirección no confía en ningún proxy. No recurre a confiar en cada par privado, por lo que cada solicitud a través del proxy cuenta como proveniente del proxy y todos los clientes comparten un mismo presupuesto de límite de tasa. El servidor registra un error cada minuto mientras dure esta situación. Si no se puede alcanzar el servidor DNS, el servidor mantiene las últimas direcciones de un nombre durante hasta cinco minutos; si responde que el nombre no existe, el servidor las descarta de inmediato. Al arrancar, el servidor espera hasta tres segundos a que los nombres se resuelvan, luego inicia sin confiar en ellos y sigue reintentándolo. Crea el Service antes de establecer la variable.

### Configuración de la base de datos {#database-configuration}

Las siguientes variables de entorno se utilizan para configurar la conexión a la base de datos:

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Ejemplo |
| --- | --- | --- | --- | --- |
| `DATABASE_URL` | La URL para acceder a la base de datos Postgres. Ten en cuenta que la URL debe contener la información de autenticación | Sí | | `postgres://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_SCHEMA` | Esquema de PostgreSQL utilizado por las tablas de la aplicación de Tuist. Configúralo cuando la política de tu base de datos no permita usar el esquema `public`. El nombre del esquema debe ser un identificador de PostgreSQL sin comillas. | No | `public` | `tuist` |
| `TUIST_MIGRATION_DATABASE_URL` | URL de Postgres opcional utilizada solo por `Tuist.Release.migrate`. Configúrala con la URL de un rol de propietario cuando `DATABASE_URL` apunte a un rol de ejecución más restringido. | No | `DATABASE_URL` | `postgres://owner:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_RUNTIME_ROLE` | Rol de Postgres de ejecución al que las migraciones deben conceder privilegios sobre las tablas de la aplicación al finalizar. Úsalo con `TUIST_MIGRATION_DATABASE_URL` cuando el servidor web no deba conectarse como propietario del esquema. | No | | `tuist_web` |
| `TUIST_CLICKHOUSE_URL` | La URL para acceder a la base de datos ClickHouse. Ten en cuenta que la URL debe contener la información de autenticación | No | | `http://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_USE_SSL_FOR_DATABASE` | Cuando es true, usa [SSL](https://en.wikipedia.org/wiki/Transport_Layer_Security) para conectarse a la base de datos. El certificado del servidor no se verifica a menos que `TUIST_DATABASE_SSL_VERIFY` esté habilitado | No | `1` | `1` |
| `TUIST_DATABASE_SSL_VERIFY` | Cuando es true, el certificado del servidor de base de datos debe encadenar a una CA de confianza y coincidir con el host de `DATABASE_URL`. Requiere `TUIST_USE_SSL_FOR_DATABASE`. Recomendamos habilitarlo | No | `0` | `1` |
| `TUIST_DATABASE_SSL_CA_CERT_FILE` | Ruta a un archivo PEM con los certificados de la CA utilizados para verificar el servidor de la base de datos. Si no se establece, se usa el almacén de confianza del sistema operativo | No | | `/etc/tuist/rds-global-bundle.pem` |
| `TUIST_DATABASE_POOL_SIZE` | El número de conexiones que se mantienen abiertas en el pool de conexiones | No | `10` | `10` |
| `TUIST_DATABASE_QUEUE_TARGET` | El intervalo (en milisegundos) para comprobar si todas las conexiones obtenidas del pool tardaron más que el intervalo de la cola [(Más información)](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | No | `300` | `300` |
| `TUIST_DATABASE_QUEUE_INTERVAL` | El tiempo límite (en milisegundos) en la cola que el pool utiliza para determinar si debe empezar a descartar nuevas conexiones [(Más información)](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | No | `1000` | `1000` |
| `TUIST_CLICKHOUSE_FLUSH_INTERVAL_MS` | Intervalo de tiempo en milisegundos entre los vaciados del búfer de ClickHouse | No | `5000` | `5000` |
| `TUIST_CLICKHOUSE_MAX_BUFFER_SIZE` | Tamaño máximo del búfer de ClickHouse en bytes antes de forzar un vaciado | No | `1000000` | `1000000` |
| `TUIST_CLICKHOUSE_BUFFER_POOL_SIZE` | Número de procesos del búfer de ClickHouse a ejecutar | No | `5` | `5` |

Por defecto, Tuist cifra la conexión a la base de datos pero no verifica el certificado del servidor, por lo que un atacante en la ruta de la red podría hacerse pasar por la base de datos. Establece `TUIST_DATABASE_SSL_VERIFY=1` para verificarlo. Si tu proveedor firma certificados con su propia CA, como hacen Amazon RDS y Google Cloud SQL, descarga su paquete de CA, móntalo en el contenedor e indica la ruta en `TUIST_DATABASE_SSL_CA_CERT_FILE`. El host en `DATABASE_URL` debe coincidir con un nombre o dirección IP del certificado. Con la verificación habilitada, un certificado que no pase estas comprobaciones hará que falle cualquier conexión a la base de datos, así que revisa los logs del servidor en busca de `Bad Certificate` o `Unknown CA` después de habilitarla.

Cuando `TUIST_DATABASE_SCHEMA` no es `public`, las migraciones de release crean el esquema si no existe antes de ejecutar la cadena de migraciones de Ecto. Si el rol de migración no puede crear esquemas, crea el esquema previamente y haz que el rol de migración sea su propietario.

Tuist dirige la conexión al esquema personalizado estableciendo el `search_path` de la sesión. Algunas configuraciones de Postgres con pool o proxy (por ejemplo, PgBouncer o bases de datos gestionadas que restringen los parámetros de inicio) no aplican esto y la sesión vuelve a `public`, lo que se manifiesta durante las migraciones como `permission denied for schema public`. Al conectarte a través de una de estas configuraciones, fija el esquema en el propio rol para que cada sesión comience en él independientemente del proxy:

```sql
CREATE SCHEMA IF NOT EXISTS tuist AUTHORIZATION <migration_role>;
ALTER ROLE <migration_role> IN DATABASE <database> SET search_path = tuist;
-- If the web server connects as a separate runtime role (TUIST_DATABASE_RUNTIME_ROLE):
ALTER ROLE <runtime_role> IN DATABASE <database> SET search_path = tuist;
```

### Configuración del entorno de autenticación {#authentication-environment-configuration}

Facilitamos la autenticación a través de [proveedores de identidad (IdP)](https://en.wikipedia.org/wiki/Identity_provider). Para utilizarlo, asegúrate de que todas las variables de entorno necesarias para el proveedor elegido estén presentes en el entorno del servidor. **Variables faltantes** harán que Tuist omita ese proveedor.

#### Correo electrónico y contraseña {#email-and-password}

El inicio de sesión con correo electrónico y contraseña y el autorregistro están integrados y habilitados por defecto. En una instancia donde quieras requerir un proveedor de identidad (por ejemplo, al aplicar SSO), puedes desactivarlos por completo. Esto elimina el formulario de correo/contraseña, el enlace de registro y el flujo de restablecimiento de contraseña de la experiencia de inicio de sesión, y cierra todos los endpoints del servidor correspondientes, incluido el endpoint de correo/contraseña que utiliza la CLI (`tuist auth`).

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Ejemplo |
| --- | --- | --- | --- | --- |
| `TUIST_EMAIL_AUTH_ENABLED` | Indica si se puede usar el correo electrónico y la contraseña para iniciar sesión y registrarse. Establécelo en `0` para eliminar el formulario de correo/contraseña, el enlace de registro y el flujo de restablecimiento de contraseña de la página de inicio de sesión, y cerrar los endpoints del servidor correspondientes | No | `1` | `0` |

#### Desactivar un proveedor de identidad configurado {#disabling-a-configured-identity-provider}

Por defecto, un proveedor aparece como opción de inicio de sesión siempre que esté configurado. Para mantener un proveedor configurado (sus credenciales permanecen establecidas) mientras lo eliminas de las páginas de inicio de sesión y registro, establece el control correspondiente en `0`. Para GitHub, Google y Apple, esto también cierra la callback de inicio de sesión, por lo que el método queda completamente indisponible.

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Ejemplo |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_AUTH_ENABLED` | Indica si se puede usar GitHub para iniciar sesión (consulta la [GitHub](#github) sección para saber por qué la App comparte sus credenciales con el inicio de sesión) | No | `1` | `0` |
| `TUIST_GOOGLE_AUTH_ENABLED` | Indica si se puede usar Google para iniciar sesión | No | `1` | `0` |
| `TUIST_OKTA_AUTH_ENABLED` | Indica si el proveedor de Okta configurado aparece como opción de inicio de sesión | No | `1` | `0` |
| `TUIST_APPLE_AUTH_ENABLED` | Indica si se puede usar Apple para iniciar sesión | No | `1` | `0` |

#### GitHub {#github}

Recomendamos autenticarse mediante una [GitHub App](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) pero también puedes usar la [OAuth App](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/creating-an-oauth-app). Asegúrate de incluir todas las variables de entorno esenciales especificadas por GitHub en el entorno del servidor. Las variables faltantes harán que Tuist omita la autenticación de GitHub. Para configurar correctamente la app de GitHub:
- En la configuración general de la app de GitHub:
    - Copia el `Client ID` y establécelo como `TUIST_GITHUB_APP_CLIENT_ID`
    - Crea y copia un nuevo `client secret` y establécelo como `TUIST_GITHUB_APP_CLIENT_SECRET`
    - Establece la `Callback URL` como `http://YOUR_APP_URL/users/auth/github/callback`. `YOUR_APP_URL` también puede ser la dirección IP de tu servidor.
- Se requieren los siguientes permisos:
  - Repositorios:
    - Pull requests: Lectura y escritura
  - Cuentas:
    - Direcciones de correo electrónico: Solo lectura

En la sección `Account permissions` de `Permissions and events`, establece el permiso `Email addresses` en `Read-only`.

Luego deberás exponer las siguientes variables de entorno en el entorno donde se ejecuta el servidor de Tuist:

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Ejemplo |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_CLIENT_ID` | El ID de cliente de la aplicación de GitHub | Sí | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | El secreto de cliente de la aplicación | Sí | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_AUTH_ENABLED` | Indica si GitHub se puede usar para iniciar sesión. La aplicación de GitHub que configuras para las integraciones de la plataforma (comentarios en PR, etc.) comparte sus credenciales de cliente con el inicio de sesión, por lo que de otro modo aparecería como una opción de inicio de sesión. Establécelo en `0` para mantener la aplicación y eliminar GitHub de la página de inicio de sesión | No | `1` | `0` |

#### Google {#google}

Puedes configurar la autenticación con Google mediante [OAuth 2](https://developers.google.com/identity/protocols/oauth2). Para ello, deberás crear una nueva credencial de tipo ID de cliente de OAuth. Al crear las credenciales, selecciona "Web Application" como tipo de aplicación, nómbrala `Tuist` y establece el URI de redirección a `{base_url}/users/auth/google/callback`, donde `base_url` es la URL en la que se ejecuta tu servicio alojado. Una vez creada la aplicación, copia el ID de cliente y el secreto y configúralos como variables de entorno `GOOGLE_CLIENT_ID` y `GOOGLE_CLIENT_SECRET` respectivamente.

> [!NOTE]
> **Alcances de la pantalla de consentimiento**
>
> Es posible que necesites crear una pantalla de consentimiento. Al hacerlo, asegúrate de añadir los alcances `userinfo.email` y `openid` y marcar la aplicación como interna.


#### Okta {#okta}

Puedes habilitar la autenticación con Okta a través del [OAuth 2.0](https://oauth.net/2/) protocolo. Tendrás que [crear una aplicación](https://developer.okta.com/docs/en/guides/implement-oauth-for-okta/main/#create-an-oauth-2-0-app-in-okta) en Okta siguiendo <.localized_link href="/guides/integrations/authentication/sso#okta">estas instrucciones</.localized_link>.

Deberás establecer las siguientes variables de entorno una vez que obtengas el ID de cliente y el secreto durante la configuración de la aplicación de Okta:

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Ejemplo |
| --- | --- | --- | --- | --- |
| `TUIST_OKTA_1_CLIENT_ID` | El ID de cliente para autenticarse en Okta. El número debe ser el ID de tu organización | Sí | | |
| `TUIST_OKTA_1_CLIENT_SECRET` | El secreto de cliente para autenticarse en Okta | Sí | | |

El número `1` debe reemplazarse con el ID de tu organización. Por lo general, será 1, pero compruébalo en tu base de datos.

### Configuración del entorno de almacenamiento {#storage-environment-configuration}

 Tuist necesita almacenamiento para guardar los artefactos subidos a través de la API. Es **esencial configurar una de las soluciones de almacenamiento compatibles** para que Tuist funcione de manera efectiva.

Configura `TUIST_OBJECT_STORAGE_PROVIDER` para elegir el backend de artefactos del servidor:

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Ejemplo |
| --- | --- | --- | --- | --- |
| `TUIST_OBJECT_STORAGE_PROVIDER` | Backend de almacenamiento de artefactos del servidor. Usa `s3` para almacenamiento compatible con S3 o `azure_blob` para Azure Blob Storage | No | `s3` | `azure_blob` |

#### Almacenamientos compatibles con S3 {#s3compliant-storages}

Puedes usar cualquier proveedor de almacenamiento compatible con S3 para guardar artefactos. Se requieren las siguientes variables de entorno para autenticar y configurar la integración con el proveedor de almacenamiento:

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Ejemplo |
| --- | --- | --- | --- | --- |
| `TUIST_S3_ACCESS_KEY_ID` o `AWS_ACCESS_KEY_ID` | El ID de clave de acceso para autenticarse con el proveedor de almacenamiento | Sí | | `AKIAIOSFOD` |
| `TUIST_S3_SECRET_ACCESS_KEY` o `AWS_SECRET_ACCESS_KEY` | La clave de acceso secreta para autenticarse con el proveedor de almacenamiento | Sí | | `wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY` |
| `TUIST_S3_REGION` o `AWS_REGION` | La región donde se encuentra el bucket | No | `auto` | `us-west-2` |
| `TUIST_S3_ENDPOINT` o `AWS_ENDPOINT` | El endpoint del proveedor de almacenamiento | Sí | | `https://s3.us-west-2.amazonaws.com` |
| `TUIST_S3_BUCKET_NAME` | El nombre del bucket donde se almacenarán los artefactos | Sí | | `tuist-artifacts` |
| `TUIST_S3_CA_CERT_PEM` | Certificado de CA codificado en PEM para verificar las conexiones HTTPS de S3. Útil para entornos aislados con certificados autofirmados o autoridades de certificación internas. | No | Paquete de CA del sistema | `-----BEGIN CERTIFICATE-----\n...\n-----END CERTIFICATE-----` |
| `TUIST_S3_CONNECT_TIMEOUT` | El tiempo de espera (en milisegundos) para establecer una conexión con el proveedor de almacenamiento | No | `3000` | `3000` |
| `TUIST_S3_RECEIVE_TIMEOUT` | El tiempo de espera (en milisegundos) para recibir datos del proveedor de almacenamiento | No | `5000` | `5000` |
| `TUIST_S3_POOL_TIMEOUT` | El tiempo de espera (en milisegundos) para el pool de conexiones al proveedor de almacenamiento. Usa `infinity` para desactivar el tiempo de espera | No | `5000` | `5000` |
| `TUIST_S3_POOL_MAX_IDLE_TIME` | El tiempo máximo de inactividad (en milisegundos) para las conexiones en el pool. Usa `infinity` para mantener las conexiones activas indefinidamente | No | `infinity` | `60000` |
| `TUIST_S3_POOL_SIZE` | El número máximo de conexiones por pool | No | `500` | `500` |
| `TUIST_S3_POOL_COUNT` | El número de pools de conexiones a utilizar | No | Número de planificadores del sistema | `4` |
| `TUIST_S3_PROTOCOL` | El protocolo a utilizar al conectarse al proveedor de almacenamiento (`http1` o `http2`) | No | `http1` | `http1` |
| `TUIST_S3_VIRTUAL_HOST` | Si la URL debe construirse con el nombre del bucket como subdominio (host virtual) | No | `false` | `1` |

> [!NOTE]
> **Autenticación de identidad web de AWS desde variables de entorno**
>
> Si tu proveedor de almacenamiento es AWS y quieres autenticarte mediante un token de identidad web, puedes establecer la variable de entorno `TUIST_S3_AUTHENTICATION_METHOD` en `aws_web_identity_token_from_env_vars`, y Tuist utilizará ese método con las variables de entorno convencionales de AWS.


#### Google Cloud Storage {#google-cloud-storage}
Para Google Cloud Storage, sigue [esta documentación](https://cloud.google.com/storage/docs/authentication/managing-hmackeys) para obtener el par `AWS_ACCESS_KEY_ID` y `AWS_SECRET_ACCESS_KEY`. El `AWS_ENDPOINT` debe configurarse en `https://storage.googleapis.com`. Las demás variables de entorno son las mismas que para cualquier otro almacenamiento compatible con S3.

#### Azure Blob Storage {#azure-blob-storage}

Para Azure Blob Storage, establece `TUIST_OBJECT_STORAGE_PROVIDER=azure_blob` y configura las credenciales de la cuenta de almacenamiento de Azure:

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Ejemplo |
| --- | --- | --- | --- | --- |
| `TUIST_AZURE_STORAGE_ACCOUNT_NAME` | Nombre de la cuenta de Azure Storage | Sí | | `tuiststorage` |
| `TUIST_AZURE_STORAGE_ACCOUNT_KEY` | Clave de acceso de la cuenta de almacenamiento utilizada para firmar las solicitudes REST de Azure Blob y las URL de SAS | Sí | | `******` |
| `TUIST_AZURE_BLOB_CONTAINER_NAME` | Contenedor donde se almacenan los artefactos del servidor | Sí | | `tuist-artifacts` |
| `TUIST_AZURE_BLOB_ENDPOINT` | Endpoint del servicio Blob. Omítelo para usar `https://<account>.blob.core.windows.net` | No | Derivado del nombre de la cuenta | `https://tuiststorage.blob.core.windows.net` |
| `TUIST_AZURE_BLOB_SERVICE_VERSION` | Versión de la API REST de Azure Blob utilizada para las solicitudes firmadas y las URL de SAS | No | `2020-12-06` | `2020-12-06` |

Al usar el chart de Helm, establece `server.storage.provider=azure_blob` y rellena `server.azureBlob.*`. La configuración de nivel superior `objectStorage` del chart sigue siendo compatible con S3 porque las workloads opcionales de caché y registry-mirror aún esperan almacenamiento compatible con S3. Si esas workloads están desactivadas y el servidor usa Azure Blob, establece `objectStorage.mode=external` y deja el endpoint y las credenciales del almacenamiento de objetos externo vacíos para evitar desplegar el servicio MinIO integrado.

#### Retención de artefactos {#artifact-retention}

La limpieza de artefactos está desactivada por defecto en las instancias autoalojadas. Cada tipo de artefacto compatible tiene su propia variable de entorno. Establece una variable en un número entero positivo de días para activar la limpieza de ese tipo de artefacto. Dejar una variable sin definir o en blanco desactiva la limpieza solo para su tipo de artefacto.

```bash
TUIST_CACHE_ARTIFACT_RETENTION_DAYS=30
TUIST_APP_PREVIEW_RETENTION_DAYS=30
TUIST_BUILD_ARCHIVE_RETENTION_DAYS=60
TUIST_RUN_ARTIFACT_RETENTION_DAYS=30
TUIST_TEST_ATTACHMENT_RETENTION_DAYS=30
TUIST_SHARD_BUNDLE_RETENTION_DAYS=14
```

Con el chart de Helm, configura las mismas ventanas como un mapa:

```yaml
server:
  artifactRetentionDays:
    cacheArtifacts: 30
    appPreviews: 30
    buildArchives: 60
    runArtifacts: 30
    testAttachments: 30
    shardBundles: 14
```

Las seis claves son opcionales. Este ejemplo activa todos los tipos de artefactos compatibles con una ventana de retención independiente. Omite una clave o deja su valor en blanco para mantener la limpieza desactivada para ese tipo de artefacto. Las ventanas de retención autoalojadas no tienen un máximo de 30 días. Los valores configurados que no sean enteros positivos harán que el servidor falle al iniciarse.

Reinicia el servidor después de cambiar una variable de retención. Cada lote de limpieza autoalojada en cola comprueba la configuración actual antes de eliminar archivos, por lo que desactivar o dejar en blanco una variable, o aumentar su ventana, también protege los archivos de los trabajos pendientes después del reinicio.

| Variable de entorno | Archivos de artefactos eliminados del almacenamiento de objetos |
| --- | --- |
| `TUIST_CACHE_ARTIFACT_RETENTION_DAYS` | Archivos de caché de Xcode, caché legacy de almacenamiento con direccionamiento por contenido, caché de módulos y caché de Gradle |
| `TUIST_APP_PREVIEW_RETENTION_DAYS` | Builds de previsualización de la app e iconos |
| `TUIST_BUILD_ARCHIVE_RETENTION_DAYS` | Archivos de compilación actuales y legacy |
| `TUIST_RUN_ARTIFACT_RETENTION_DAYS` | Todos los objetos almacenados bajo el prefijo de artefactos de una ejecución expirada, incluidos los bundles de resultados, registros de invocación y archivos de sesión |
| `TUIST_TEST_ATTACHMENT_RETENTION_DAYS` | Archivos adjuntos de la ejecución de tests |
| `TUIST_SHARD_BUNDLE_RETENTION_DAYS` | Bundles de shards de tests |

La limpieza programada elimina solo los blobs de artefactos. Conserva las filas correspondientes de PostgreSQL y ClickHouse, por lo que los metadatos de compilación, tests, ejecución, previsualización y shard pueden seguir visibles en los dashboards después de que expiren sus descargas. Esta configuración no cambia las reglas de retención de las tablas de ClickHouse.

### Configuración de correo electrónico {#email-configuration}

Tuist requiere funcionalidad de correo electrónico para la autenticación de usuarios y notificaciones transaccionales (por ejemplo, restablecimientos de contraseña, notificaciones de cuenta). Actualmente, **solo Mailgun es compatible** como proveedor de correo electrónico.

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Ejemplo |
| --- | --- | --- | --- | --- |
| `TUIST_MAILGUN_API_KEY` | La clave de API para autenticarse con Mailgun | Sí* | | `key-1234567890abcdef` |
| `TUIST_MAILING_DOMAIN` | El dominio desde el que se enviarán los correos electrónicos | Sí* | | `mg.tuist.io` |
| `TUIST_MAILING_FROM_ADDRESS` | La dirección de correo electrónico que aparecerá en el campo "De" | Sí* | | `noreply@tuist.io` |
| `TUIST_MAILING_REPLY_TO_ADDRESS` | Dirección de respuesta opcional para las respuestas de los usuarios | No | | `support@tuist.dev` |
| `TUIST_SKIP_EMAIL_CONFIRMATION` | Omitir la confirmación por correo electrónico para nuevos registros de usuarios. Cuando está activado, los usuarios se confirman automáticamente y pueden iniciar sesión inmediatamente después del registro | No | `true` si el correo electrónico no está configurado, `false` si el correo electrónico está configurado | `true`, `false`, `1`, `0` |

\* Las variables de configuración de correo electrónico son obligatorias solo si quieres enviar correos electrónicos. Si no están configuradas, la confirmación por correo electrónico se omite automáticamente

> [!NOTE]
> **Compatibilidad con SMTP**
>
> La compatibilidad genérica con SMTP no está disponible actualmente. Si necesitas compatibilidad con SMTP para tu despliegue on-premise, contacta con [contact@tuist.dev](mailto:contact@tuist.dev) para analizar tus requisitos.


> [!NOTE]
> **Despliegues aislados**
>
> En instalaciones on-premise sin acceso a internet ni configuración de proveedor de correo, la confirmación por email se omite automáticamente por defecto. Los usuarios pueden iniciar sesión inmediatamente después de registrarse. Si tienes el correo configurado pero aun así quieres omitir la confirmación, establece `TUIST_SKIP_EMAIL_CONFIRMATION=true`. Para requerir confirmación por correo cuando está configurado, establece `TUIST_SKIP_EMAIL_CONFIRMATION=false`.

> [!NOTE]
> **Cuotas de correo y enlaces de restablecimiento de contraseña**
>
> Cuando el correo está configurado, los emails de invitación (creados, masivos o reenviados) se limitan a uno por destinatario cada cinco minutos, y a ráfagas de 50 que se rellenan a 50 por hora por organización y por invitador. Cancelar una invitación no restaura el presupuesto, y la API de invitaciones responde a un presupuesto agotado con `429` y `Retry-After`. Con múltiples réplicas, configura Valkey compartido para cuotas en todo el despliegue; si está configurado pero no disponible, los correos de invitación se rechazan. Los enlaces de restablecimiento de contraseña caducan después de 15 minutos.


### Configuración de la plataforma Git {#git-platform-configuration}

Tuist puede <.localized_link href="/guides/server/authentication">integrarse con plataformas Git</.localized_link> para ofrecer funcionalidades adicionales, como publicar comentarios automáticamente en tus pull requests.

#### GitHub {#platform-github}

Un servidor de Tuist autoalojado no puede instalar la GitHub App que se ejecuta en `https://tuist.dev`. Las GitHub Apps están vinculadas al servidor que las registró, por lo que tu despliegue necesita su propia App en github.com.

##### Registro de la App {#platform-github-registering-the-app}

[Crea una GitHub App](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) propiedad de tu organización de GitHub. Puedes reutilizar la App que creaste para la autenticación, a menos que hayas creado una OAuth App. Configúrala con lo siguiente, reemplazando `YOUR_APP_URL` con el valor de `TUIST_APP_URL`:

| Ajuste | Valor |
| --- | --- |
| URLs de callback | `YOUR_APP_URL/users/auth/github/callback`, `YOUR_APP_URL/integrations/github/authorize` y `YOUR_APP_URL/integrations/github/connect/callback` |
| URL de configuración | `YOUR_APP_URL/integrations/github/setup` |
| Redirigir al actualizar | Habilitado |
| URL del webhook | `YOUR_APP_URL/webhooks/github` |
| Secreto del webhook | Cualquier cadena aleatoria. La establecerás como `TUIST_GITHUB_APP_WEBHOOK_SECRET` |

Otorga los siguientes permisos de repositorio:

| Permiso | Acceso |
| --- | --- |
| Contenidos | Solo lectura |
| Metadatos | Solo lectura |
| Issues | Lectura y escritura |
| Pull requests | Lectura y escritura |
| Checks | Lectura y escritura |

Otorga el **Miembros: solo lectura** de organización también. Durante la configuración en github.com, Tuist comprueba que la persona que conecta la instalación de la organización sea un propietario activo de la organización de GitHub, no solo alguien con acceso a uno de sus repositorios.

Suscribe la App a los eventos `Check run`,, `Pull request` e `Issue comment`.

Mantén **Solicitar autorización de usuario (OAuth) durante la instalación** deshabilitada para que GitHub envíe los instaladores a la URL de configuración. Tuist inicia un paso de autorización independiente usando el callback adicional `/integrations/github/authorize` para verificar la propiedad de la instalación. Conectar una cuenta de GitHub desde Luft usa el callback `/integrations/github/connect/callback` para saber qué usuario de GitHub es el usuario de Tuist que ha iniciado sesión; Tuist solo guarda el ID y el login del usuario de GitHub, nunca el token. Cuando la instalación comienza en GitHub, el instalador selecciona entonces una organización de Tuist. Las instalaciones en una organización de GitHub siempre muestran esta opción; las instalaciones iniciadas en Tuist conservan su organización.

##### Configuración del servidor {#platform-github-configuring-the-server}

Configura las siguientes variables de entorno y luego reinicia el servidor:

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Ejemplo |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_NAME` | El slug de la App, que es el último componente de la ruta de su URL de página pública `https://github.com/apps/<slug>` | Sí | | `my-company-tuist` |
| `TUIST_GITHUB_APP_ID` | El ID numérico de la App, usado para verificar la propiedad de la instalación | Sí | | `123456` |
| `TUIST_GITHUB_APP_CLIENT_ID` | El ID de cliente de la aplicación de GitHub | Sí | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | El secreto de cliente de la aplicación | Sí | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | La clave privada codificada en base64 de la aplicación de GitHub. Se prefiere sobre `TUIST_GITHUB_APP_PRIVATE_KEY`, que es sensible a cómo tu plataforma maneja los saltos de línea | Sí | | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` |
| `TUIST_GITHUB_APP_WEBHOOK_SECRET` | El secreto del webhook configurado en la aplicación de GitHub | No | | `a4c1e0f2b8d6...` |

> [!IMPORTANTE]
> **Configura todas las credenciales requeridas de la App**
>
> El **Instalar App de GitHub** botón en la página de integraciones de la organización permanece deshabilitado hasta que `TUIST_GITHUB_APP_NAME`, `TUIST_GITHUB_APP_CLIENT_ID`, `TUIST_GITHUB_APP_CLIENT_SECRET` y la clave privada estén configuradas. También se necesita el `TUIST_GITHUB_APP_ID` numérico para verificar la propiedad de la instalación. La URL de instalación incluye el slug de la App, por lo que un `TUIST_GITHUB_APP_NAME` faltante produce en particular un enlace al que GitHub responde con un 404.

Una vez que el servidor se reinicia, los administradores de la organización instalan la App y conectan repositorios a proyectos siguiendo la <.localized_link href="/guides/integrations/gitforge/github">guía de integración de GitHub</.localized_link>.

##### Rotación de las credenciales de la app {#platform-github-rotating-credentials}

El servidor lee las credenciales de la app a partir de estas variables de entorno en cada uso, por lo que una rotación surte efecto una vez que todas las réplicas del servidor y del procesador se han reiniciado con los nuevos valores.

- **Clave privada:** En la configuración de la app en GitHub, genera una nueva clave privada. Las GitHub Apps pueden tener varias claves activas, por lo que la clave antigua sigue funcionando. Actualiza `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` (o `TUIST_GITHUB_APP_PRIVATE_KEY`) y reinicia todas las réplicas. Las réplicas que siguen ejecutándose con la clave antigua continúan funcionando durante un reinicio progresivo, y los tokens de instalación generados con la clave antigua dejan de reutilizarse en cuanto una réplica se ejecuta con la nueva. Cuando todas las réplicas se hayan reiniciado, elimina la clave antigua en GitHub.
- **Secreto del webhook:** GitHub firma las entregas con un solo secreto a la vez. Actualiza el secreto en GitHub y `TUIST_GITHUB_APP_WEBHOOK_SECRET` al mismo tiempo y, a continuación, reinicia. Las entregas rechazadas en ese intervalo aparecen como fallidas en la sección **Avanzada** , donde puedes reenviarlas.
- **Secreto de cliente:** Genera un segundo secreto de cliente en GitHub, actualiza `TUIST_GITHUB_APP_CLIENT_SECRET`, reinicia todas las réplicas y, a continuación, elimina el secreto de cliente antiguo en GitHub. GitHub acepta ambos mientras existan.

Las apps de GitHub Enterprise Server registradas mediante el flujo de manifiesto se rotan desde la página de integraciones; consulta la <.localized_link href="/guides/integrations/gitforge/github#rotating-credentials">guía de integración de GitHub</.localized_link>.

##### La autenticación OIDC depende de esto {#platform-github-oidc}

<.localized_link href="/guides/server/authentication#oidc-tokens">La autenticación OIDC</.localized_link> resuelve el claim del repositorio en el token de CI comparándolo con los repositorios conectados a tus proyectos, y una conexión solo puede crearse a través de una App de GitHub instalada. Completa la configuración anterior antes de que tus flujos de trabajo de CI se autentiquen con OIDC.

Tu servidor de Tuist también necesita acceso de salida al emisor OIDC de tu proveedor de CI para obtener sus claves de firma:

| Proveedor de CI | Host |
| --- | --- |
| GitHub Actions | `token.actions.githubusercontent.com` |
| CircleCI | `oidc.circleci.com` |
| Bitrise ([política de confianza](/guides/server/authentication#bitrise)) | `token.builds.bitrise.io` |

##### GitHub Enterprise Server {#platform-github-enterprise-server}

Las variables de entorno anteriores solo configuran la App de Tuist para github.com. Para integrar Tuist con una instancia de GitHub Enterprise Server (GHES) en su lugar, los administradores de la organización cambian a la **Servidor Enterprise** pestaña en la página de integraciones e introducen la URL base de GHES - Tuist los guía a través del [flujo de manifiesto de la App](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest) para registrar una nueva App de Tuist en su instancia de GHES. Las credenciales de la nueva App se almacenan cifradas por instalación; no se necesitan variables de entorno `TUIST_GITHUB_APP_*` adicionales.

#### Origin {#platform-origin}

Un servidor de Tuist autoalojado necesita su propia app de Origin, configurada con las URL y la clave de firma de tu despliegue. Registra una app independiente para cada entorno de Tuist para que las instalaciones y las credenciales se mantengan independientes.

##### Registro de la App {#platform-origin-registering-the-app}

1. Genera un par de claves de firma Ed25519 usando OpenSSL con soporte para Ed25519:

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out origin-app-private.pem
   openssl pkey -in origin-app-private.pem -pubout -out origin-app-public.pem
   ```

2. Crea una app en [Configuración de la app de Origin](https://cursor.com/codebase/settings/apps). Registra el contenido de `origin-app-public.pem` como su clave de firma pública. Mantén `origin-app-private.pem` en secreto; se la proporcionarás al servidor de Tuist, no la subirás a Cursor.
3. Configura los siguientes ajustes, reemplazando `YOUR_APP_URL` con la URL base HTTPS de tu despliegue de Tuist:

   | Ajuste | Valor |
   | --- | --- |
   | URL de la página principal | `YOUR_APP_URL` |
   | URI de redirección | `YOUR_APP_URL/integrations/origin/setup` |
   | URL del webhook | `YOUR_APP_URL/webhooks/origin` |

4. Copia el ID de la App registrada, que empieza por `app_`.

Tuist solicita los siguientes permisos durante la instalación:

| Ámbito | Se usa para |
| --- | --- |
| `repository:pull_requests:read` | Buscar pull requests y su commit head actual. |
| `repository:pull_requests:reviews:write` | Leer, publicar y actualizar comentarios de informes. Origin incluye el permiso correspondiente de solo lectura de revisiones. |
| `repository:metadata:read` | Descubrir repositorios y leer sus ramas por defecto. Otorgado automáticamente por Origin. |

Deja los eventos de webhook de repositorio opcionales sin seleccionar. Las notificaciones del ciclo de vida de la instalación son suficientes; no se requieren permisos de acceso al código fuente, de merge ni de check-run.

##### Configuración del servidor {#platform-origin-configuring-the-server}

Configura las siguientes variables de entorno y luego reinicia el servidor:

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Ejemplo |
| --- | --- | --- | --- | --- |
| `TUIST_ORIGIN_APP_ID` | El ID de la App copiado de la configuración de la app de Origin. | Sí | | `app_...` |
| `TUIST_ORIGIN_APP_PRIVATE_KEY` | El contenido completo de `origin-app-private.pem`, incluidas las líneas `BEGIN PRIVATE KEY` y `END PRIVATE KEY` y todos los saltos de línea. | Sí | | `-----BEGIN PRIVATE KEY-----...` |

Almacena la clave privada en el gestor de secretos de tu despliegue. Conserva su formato PEM multilínea; este ajuste no acepta un reemplazo codificado en base64. Nunca hagas commit de la clave en el control de versiones ni la expongas en los logs. Ambas variables deben pertenecer a la misma app registrada.

Tu servidor de Tuist necesita acceso HTTPS saliente a `api.cursor.com`. Cursor debe poder entregar peticiones a la URL del webhook, y los administradores deben poder volver a la URI de redirección en su navegador. Ambas URL registradas deben coincidir con la URL base HTTPS de tu despliegue.

##### Instalación de la App {#platform-origin-installing-the-app}

Una vez que el servidor se reinicia, un administrador abre **Ajustes → Integraciones**, elige **Conectar** debajo de Origin y aprueba el acceso de la app a la cuenta y repositorios de Origin correspondientes. La organización de Tuist se mantiene durante todo este flujo. Las instalaciones iniciadas directamente desde Origin, en cambio, piden al administrador que inicie sesión y seleccione la organización de Tuist a la que conectarse. Después, elige **Añadir nueva conexión de proyecto** para vincular un proyecto de Tuist a un repositorio nativo.

Sigue la <.localized_link href="/guides/integrations/gitforge/origin">guía de integración de Origin</.localized_link> para las conexiones de proyectos y los requisitos de subida de resultados. Instalar la app no inicia los flujos de trabajo de compilación ni de tests; esos flujos de trabajo siguen enviando los resultados a tu servidor de Tuist.

#### Entire {#platform-entire}

Un servidor de Tuist autoalojado necesita su propio plugin de Entire, configurado con las URL y la clave de firma de tu despliegue. Los plugins de Entire requieren un registro como partner, así que contacta con Entire antes de empezar. Registra un plugin independiente, o al menos una clave de firma independiente, para cada entorno de Tuist para que las instalaciones y las credenciales se mantengan independientes.

##### Registro del plugin {#platform-entire-registering-the-plugin}

1. Genera un par de claves de firma Ed25519 usando OpenSSL con soporte para Ed25519:

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out entire-plugin-private.pem
   openssl pkey -in entire-plugin-private.pem -pubout -out entire-plugin-public.pem
   ```

2. Registra el plugin siguiendo la [guía de registro de plugins](https://docs.entire.com/guides/api/plugins/register) de Entire. Comparte el contenido de `entire-plugin-public.pem`, o una URL de JWKS que lo publique, como clave de firma del plugin. Mantén `entire-plugin-private.pem` en secreto; debes proporcionarla al servidor de Tuist, no a Entire.
3. Configura las siguientes URL, reemplazando `YOUR_APP_URL` con la URL base HTTPS de tu despliegue de Tuist:

   | Ajuste | Valor |
   | --- | --- |
   | URL postinstalación | `YOUR_APP_URL/integrations/entire/callback` |
   | URL del webhook | `YOUR_APP_URL/webhooks/entire` |

4. Toma nota del slug del plugin que confirma Entire y de la URL de la clave de firma del webhook que proporciona.

Solicita los siguientes permisos:

| Permiso | Se usa para |
| --- | --- |
| `contents:read` | Recibir eventos de Trail y encontrar Trails abiertos y en borrador con sus commits principales. |
| `checks:write` | Publicar la gate de Tuist. |
| `findings:write` | Publicar y resolver los hallazgos de tests fallidos e inestables. |
| `discussions:write` | Publicar y actualizar el comentario de resumen. Las instalaciones que no lo hayan concedido siguen recibiendo la gate y los hallazgos. |

No se requiere acceso de escritura al repositorio. Si añades permisos a un registro existente, pide a Entire que lo actualice y confirma que las instalaciones conceden los nuevos permisos. Consulta los [Checks](https://docs.entire.com/guides/api/plugins/report-checks), [Findings](https://docs.entire.com/guides/api/plugins/trail-findings), y [Trail comments](https://docs.entire.com/guides/api/plugins/trail-comments.md) de Entire.

##### Configuración del servidor {#platform-entire-configuring-the-server}

Configura las siguientes variables de entorno y luego reinicia el servidor:

| Variable de entorno | Descripción | Obligatorio | Predeterminado | Ejemplo |
| --- | --- | --- | --- | --- |
| `TUIST_ENTIRE_PLUGIN_SLUG` | El slug del plugin confirmado por Entire. | Sí | | `tuist` |
| `TUIST_ENTIRE_PLUGIN_PRIVATE_KEY` | El contenido completo de `entire-plugin-private.pem`, incluidas las líneas `BEGIN PRIVATE KEY` y `END PRIVATE KEY` y todos los saltos de línea. | Sí | | `-----BEGIN PRIVATE KEY-----...` |
| `TUIST_ENTIRE_DELIVERY_JWKS_URL` | La URL de la clave de firma del webhook proporcionada por Entire en el registro. | Sí | | |
| `TUIST_ENTIRE_PLUGIN_KEY_ID` | El ID de la clave, cuando registraste la clave de firma a través de un JWKS. | No | | |
| `TUIST_ENTIRE_CORE_URL` | La URL de Entire Core utilizada para las solicitudes de instalación. | No | `https://eu.auth.entire.io` | |

Guarda la clave privada en el gestor de secretos de tu despliegue y conserva su formato PEM multilínea. Nunca hagas commit de la clave en el control de versiones ni la expongas en los logs. Con el chart de Helm de Tuist, en su lugar puedes guardar el PEM en tu bóveda de 1Password como `ENTIRE_PLUGIN/private_key` y habilitar `server.config.entirePluginKey.enabled` junto con `server.config.managedSecrets`; los nombres del elemento y del campo se pueden configurar a través de `server.config.entirePluginKey.item` y `.field`. Este mapeo no establece el slug ni la URL de la clave de firma del webhook.

Tu servidor de Tuist necesita acceso HTTPS saliente a Entire Core y a los hosts regionales de la API de Entire que sirven tus repositorios, todos bajo `entire.io` o `entire.com`. Tuist verifica los recibos de instalación y las firmas de los webhooks, genera tokens de corta duración con alcance de repositorio y nunca incrusta tokens en los enlaces de los informes.

##### Habilitar la integración {#platform-entire-enabling-the-integration}

Aplica las migraciones del servidor antes de desplegar la aplicación y luego habilita el feature flag `entire_trails` globalmente para ofrecer la integración a todas las cuentas o a cuentas seleccionadas. Habilitar el flag no cambia quién puede instalar el plugin en Entire; para ofrecerlo fuera del proyecto de Entire propietario del plugin, pide a tu contacto de Entire que lo permita. La integración es independiente de la configuración de ejecución de CI de Tuist.

Si haces un rollback de la aplicación, conserva la tabla `entire_trail_reports` para que una actualización posterior pueda recuperar las publicaciones que estaban en progreso.

Los administradores instalan el plugin y conectan repositorios a proyectos siguiendo la <.localized_link href="/guides/integrations/gitforge/entire">guía de integración de Entire</.localized_link>. Instalar el plugin no inicia flujos de trabajo de compilación o tests; esos flujos de trabajo continúan reportando resultados a tu servidor de Tuist.

## Pruebas locales {#testing-locally}

Proporcionamos una configuración completa de Docker Compose que incluye todas las dependencias necesarias para probar el servidor de Tuist en tu máquina local antes de desplegarlo en tu infraestructura:

- PostgreSQL 15
- ClickHouse 26.5 para analítica
- ClickHouse Keeper para coordinación
- MinIO para almacenamiento compatible con S3
- Kura para probar la caché autoalojada localmente
- pgweb para administración de bases de datos

> [!PRECAUCIÓN]
> **Licencia requerida**
>
> Legalmente, se requiere una variable de entorno `TUIST_LICENSE` válida para ejecutar el servidor de Tuist, incluidas las instancias de desarrollo local. Si necesitas una licencia, ponte en contacto con [contact@tuist.dev](mailto:contact@tuist.dev).


**Inicio rápido:**

1. Descarga los archivos de configuración:
   ```bash
   curl -O https://tuist.dev/server/self-host/docker-compose.yml
   curl -O https://tuist.dev/server/self-host/clickhouse-config.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-log-level.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-log-ttl.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-keeper-config.xml
   curl -O https://tuist.dev/server/self-host/.env.example
   ```

2. Configura las variables de entorno:
   ```bash
   cp .env.example .env
   # Edit .env and add your TUIST_LICENSE, TUIST_SECRET_KEY_BASE, and authentication credentials
   ```

   El servicio de ClickHouse incluido acepta estos controles opcionales de logs operativos:

   | Variable de entorno | Descripción | Predeterminado | Ejemplo |
   | --- | --- | --- | --- |
   | `CLICKHOUSE_SYSTEM_LOG_TTL_DAYS` | Ventana de retención, en días, para las tablas de logs `system.*` de ClickHouse como `text_log`, `query_log`, `trace_log`, `metric_log` y `part_log` | `14` | `7` |
   | `CLICKHOUSE_TEXT_LOG_LEVEL` | Nivel del logger del servidor de ClickHouse y de `system.text_log` | `information` | `warning` |
   | `CLICKHOUSE_SUPERSEDED_LOG_TABLES` | Qué hacer con las tablas `<name>_N` que ClickHouse deja al sustituir una tabla de registro del sistema. `ignore` las conserva, `delete` las borra | `ignore` | `delete` |

3. Iniciar todos los servicios:
   ```bash
   docker compose up -d
   # or with podman:
   podman compose up -d
   ```

   En Apple Silicon, Docker Desktop descarga automáticamente las variantes `linux/arm64` de las imágenes de Tuist y sus dependencias. Para forzar la emulación amd64 para depuración, ejecuta Compose con `DOCKER_DEFAULT_PLATFORM=linux/amd64`.

   El archivo compose incluido usa volúmenes con nombre de Docker para los datos persistentes. Si los reemplazas con montajes bind del host,
   crea primero los directorios del host y hazlos escribibles por los usuarios del contenedor, especialmente los de ClickHouse y
   los directorios de datos de ClickHouse Keeper.

4. Accede al servidor en <http://localhost:8080>

**Endpoints de los servicios:**
- Tuist Server: <http://localhost:8080>
- Caché de Kura (HTTP + REAPI gRPC en un solo puerto): <http://localhost:4000>
- Consola de MinIO: <http://localhost:9003> (credenciales: `tuist` / `tuist_dev_password`)
- API de MinIO: <http://localhost:9002>
- pgweb (UI de PostgreSQL): <http://localhost:8081>
- Métricas de Prometheus: <http://localhost:9091/metrics>
- HTTP de ClickHouse: <http://localhost:8124>

**Comandos habituales:**

Comprobar estado del servicio:
```bash
docker compose ps
# or: podman compose ps
```

Ver logs:
```bash
docker compose logs -f tuist
```

Detener servicios:
```bash
docker compose down
```

Restablecer todo (borra todos los datos):
```bash
docker compose down -v
```

**Archivos de configuración:**
- [docker-compose.yml](/server/self-host/docker-compose.yml) - Configuración completa de Docker Compose
- [clickhouse-config.xml](/server/self-host/clickhouse-config.xml) - Configuración de ClickHouse
- [clickhouse-keeper-config.xml](/server/self-host/clickhouse-keeper-config.xml) - Configuración de ClickHouse Keeper
- [.env.example](/server/self-host/.env.example) - Archivo de ejemplo de variables de entorno

## Kubernetes con Helm {#kubernetes-with-helm}

Tuist ofrece un Helm chart oficial para desplegar en Kubernetes. El chart empaqueta el servidor de Tuist junto con dependencias de infraestructura integradas que puedes sustituir por proveedores externos según sea necesario. Para la caché, despliega nodos de Kura con su propio chart y apunta el servidor a ellos con `server.cacheEndpointUrl`, tal como describe la <.localized_link href="/guides/features/cache/self-hosting">guía de caché autoalojada</.localized_link>. El chart ya no despliega el servicio de caché heredado; elimina cualquier bloque `cache:` de tus values al actualizar.

### Instalación del chart {#installing-the-chart}

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY"
```

Para fijar una versión específica del chart:

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY" \
  --version 0.1.0
```

### Licencia {#helm-license}

El valor `server.license.key` acepta tanto la clave de licencia estándar como, para instalaciones aisladas, el certificado de licencia codificado en Base64; el servidor detecta automáticamente cuál es.

Pasar la licencia con `--set` funciona para una instalación rápida. Si guardas tus values en el control de versiones, almacena la licencia en un Secret de Kubernetes que gestiones fuera de Helm, por ejemplo con Vault, Sealed Secrets o SOPS, y apunta el chart a él:

```yaml
# values.yaml
server:
  license:
    existingSecret: tuist-license
    existingSecretKeys:
      key: TUIST_LICENSE
      certificateBase64: ""
```

La entrada bajo `existingSecretKeys.key` indica el campo de tu Secret que contiene el valor de la licencia, que puede ser la clave de licencia o, para instalaciones aisladas, el certificado de licencia codificado en Base64. Cada entrada bajo `existingSecretKeys` toma por defecto el nombre de clave del propio chart, así que establece las entradas que tu Secret no contiene como una cadena vacía, como `certificateBase64` arriba. De lo contrario, los pods referenciarán claves que no existen y no podrán iniciarse. Crea el Secret en el namespace de la release antes de instalar o actualizar el chart.

Configura la licencia a través de una única fuente: `server.license.key` o `server.license.existingSecret`. El chart falla al renderizarse si no se establece ninguna o si se combinan fuentes. Una licencia pasada a través de `server.extraEnv` no cuenta como fuente, así que usa `existingSecret` en su lugar.

### Dependencias de infraestructura {#helm-infrastructure-dependencies}

El chart gestiona tres dependencias de infraestructura: `postgresql`, `clickhouse` y `objectStorage`. Cada uno tiene por defecto el modo **incrustado** , lo que significa que el chart los despliega dentro del clúster. Para apuntar a tus propias instancias externas, establece el `mode` de la dependencia en `external` y completa los detalles de conexión en tu `values.yaml`. Por ejemplo, para usar una base de datos PostgreSQL externa:

```yaml
# values.yaml
postgresql:
  mode: external
  external:
    host: your-db-host
    port: 5432
    database: tuist
    username: tuist
    password: your-password
```

Si gestionas las credenciales de PostgreSQL fuera de Helm, apunta el chart a un
Secret de Kubernetes existente:

```yaml
# values.yaml
postgresql:
  mode: external
  external:
    port: 5432
    database: tuist
    existingSecret: tuist-postgresql
    existingSecretKeys:
      host: host
      username: username
      password: password
```

El chart lee el host, el nombre de usuario y la contraseña del Secret y compone
la `DATABASE_URL` mediante la sustitución de variables de entorno de Kubernetes, por lo que la contraseña no se
incluye en el manifiesto de Helm. El valor de la contraseña del Secret debe ser seguro para URL
porque se interpola en una URL de base de datos.

El mismo patrón se aplica a `clickhouse` y `objectStorage`. Consulta el bloque `external` en cada sección del `values.yaml` del chart para ver el conjunto completo de campos configurables.

### Programación y etiquetas compartidas {#helm-shared-scheduling-and-labels}

El chart expone un pequeño conjunto de configuraciones de pods compartidas bajo `global` para que los operadores puedan adaptar el despliegue a su clúster sin repetir los mismos valores para cada carga de trabajo:

```yaml
global:
  podLabels:
    environment: production
  imagePullSecrets:
    - name: ghcr-pull-secret
  nodeSelector:
    nodepool: apps
  tolerations:
    - key: dedicated
      operator: Equal
      value: apps
      effect: NoSchedule
```

Usa estas configuraciones cuando necesites:

- añadir etiquetas específicas del clúster a cada pod
- extraer imágenes replicadas de un registro privado
- apuntar a un pool de nodos dedicado
- permitir pods en nodos con taints reservados para cargas de trabajo de Tuist

### Identidad de carga de trabajo y cuentas de servicio {#helm-workload-identity}

El chart asigna cuentas de servicio por carga de trabajo de la aplicación para que puedas otorgar identidad solo donde sea necesario:

- `server.serviceAccount` se aplica al despliegue del servidor de Tuist y al job de migración

Por ejemplo, cuando el servidor usa un bucket de S3 externo en EKS, puedes habilitar IRSA para la carga de trabajo del servidor sin adjuntar también el mismo rol de IAM a las bases de datos incrustadas:

```yaml
server:
  serviceAccount:
    create: true
    annotations:
      eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/tuist-server
```

### Anulaciones de compatibilidad {#helm-compatibility-overrides}

El chart mantiene los ajustes específicos de almacenamiento y malla como opcionales para que los valores predeterminados sigan siendo portables:

```yaml
clickhouse:
  embedded:
    service:
      nativePort: 9100
    systemLogs:
      ttlDays: 7
      supersededTables: delete
      level: warning
```

Usa estas anulaciones solo cuando tu clúster las requiera:

- `clickhouse.embedded.service.nativePort` tiene por defecto el puerto de servicio nativo estándar `9000` de ClickHouse y se puede cambiar cuando una malla de servicio o la plataforma tienen conflictos con ese puerto.
- `clickhouse.embedded.systemLogs.ttlDays` está vacío por defecto, dejando la retención ilimitada de ClickHouse en las tablas de registros internos incrustadas como `system.text_log`, `system.query_log`, `system.trace_log`, , `system.metric_log` y `system.part_log`. Establecerlo anula esas tablas una vez, así que adóptalo junto con `supersededTables: delete` - consulta <.localized_link href="/guides/server/self-host/server#capping-operational-log-retention">limitar la retención de registros operativos</.localized_link>.
- `clickhouse.embedded.systemLogs.level` tiene por defecto el valor `information` para el logger del servidor ClickHouse incrustado y `system.text_log`. A diferencia de `ttlDays`, no es parte de ninguna definición de tabla, por lo que cambiarlo nunca anula una tabla.
- `clickhouse.embedded.systemLogs.supersededTables` tiene por defecto el valor `ignore` y decide qué ocurre con las tablas `<name>_N` que ClickHouse deja atrás cuando anula una tabla de registros del sistema. Establécelo en `delete` para eliminarlas en cada `helm upgrade`.
- Los cambios en `ttlDays` y `level` llegan al pod de ClickHouse la próxima vez que se reinicie, ya que ambos son montajes `subPath` y el chart no reinicia el StatefulSet cuando cambia su ConfigMap.

### Observabilidad {#helm-observability}

El chart incluye un stack de observabilidad opcional (OpenTelemetry Collector, Prometheus, Grafana, Loki y Tempo). Está **deshabilitado por defecto**. Para habilitarlo en tu `values.yaml`:

```yaml
# values.yaml
observability:
  enabled: true
```

Cuando está habilitado, Grafana está disponible con drilldowns de Logs, Traces y Metrics preconfigurados. Para observabilidad externa, mantén esto deshabilitado y configura los endpoints a través de `server.extraEnv`:

```yaml
# values.yaml
server:
  extraEnv:
    - name: TUIST_OTEL_EXPORTER_OTLP_ENDPOINT
      value: "http://your-otel-collector:4317"
    - name: TUIST_LOKI_URL
      value: "http://your-loki:3100"
```

### Referencia de valores {#helm-values-reference}

Para la lista completa de valores configurables, consulta el [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml).

## Despliegue {#deployment}

La imagen oficial de Docker de Tuist está disponible en:
```
ghcr.io/tuist/tuist
```

La imagen publicada incluye el procesamiento de compilaciones de Linux incrustado para archivos `.xcactivitylog`, por lo que los despliegues autoalojados pueden procesar compilaciones sin ejecutar ningún servicio adicional: el job de Oban `ProcessBuildWorker` se ejecuta en el proceso en cada pod del servidor. Si quieres descargar el procesamiento de compilaciones a un replica set dedicado (por ejemplo, para escalar el rendimiento de análisis independientemente del nivel web), establece `processor.enabled: true` en el chart de Helm: el chart despliega la misma imagen como un consumidor exclusivo de cola (`TUIST_PROCESSOR_MODE=true`). Consulta [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml) para el conjunto completo de opciones de configuración.

> [!NOTE]
> El análisis de `.xcresult` depende de `xcresulttool` de Xcode, por lo que solo puede ejecutarse en macOS. La CLI gestiona esto de forma transparente para los despliegues autoalojados: `tuist test` usa por defecto el modo de **local** procesamiento local frente a cualquier servidor que no sea `tuist.dev`, analizando el xcresult en la máquina del desarrollador (que ya tiene Xcode para la propia compilación) y subiendo los resultados estructurados. Los resultados de los tests se procesan sin necesidad de infraestructura adicional.

### Descargar la imagen de Docker {#pulling-the-docker-image}

Puedes obtener la imagen ejecutando el siguiente comando:

```bash
docker pull ghcr.io/tuist/tuist:latest
```

La imagen se publica tanto para `linux/amd64` como para `linux/arm64`, por lo que Docker selecciona automáticamente la arquitectura nativa de Linux para el host.

O descargar una versión específica:
```bash
docker pull ghcr.io/tuist/tuist:0.1.0
```

### Desplegar la imagen de Docker {#deploying-the-docker-image}

El proceso de despliegue de la imagen de Docker variará según el proveedor de nube que elijas y el enfoque de despliegue continuo de tu organización. Dado que la mayoría de las soluciones y herramientas en la nube, como [Kubernetes](https://kubernetes.io/), utilizan imágenes de Docker como unidades fundamentales, los ejemplos de esta sección deberían adaptarse bien a tu configuración actual.

> [!WARNING]
> Si tu pipeline de despliegue necesita validar que el servidor está activo y funcionando, puedes enviar una petición HTTP `GET` a `/ready` y comprobar que la respuesta incluya un código de estado `200`.


#### Fly {#fly}

Para desplegar la aplicación en [Fly](https://fly.io/), necesitarás un archivo de configuración `fly.toml`. Considera generarlo de forma dinámica en tu pipeline de despliegue continuo (CD). A continuación tienes un ejemplo de referencia:

```toml
app = "tuist"
primary_region = "fra"
kill_signal = "SIGINT"
kill_timeout = "5s"

[experimental]
  auto_rollback = true

[env]
  # Your environment configuration goes here
  # Or exposed through Fly secrets

[processes]
  app = "/usr/local/bin/hivemind /app/Procfile"

[[services]]
  protocol = "tcp"
  internal_port = 8080
  auto_stop_machines = false
  auto_start_machines = false
  processes = ["app"]
  http_options = { h2_backend = true }

  [[services.ports]]
    port = 80
    handlers = ["http"]
    force_https = true

  [[services.ports]]
    port = 443
    handlers = ["tls", "http"]
  [services.concurrency]
    type = "connections"
    hard_limit = 100
    soft_limit = 80

  [[services.http_checks]]
    interval = 10000
    grace_period = "10s"
    method = "get"
    path = "/ready"
    protocol = "http"
    timeout = 2000
    tls_skip_verify = false
    [services.http_checks.headers]

[[statics]]
  guest_path = "/app/public"
  url_prefix = "/"
```

Luego puedes ejecutar `fly launch --local-only --no-deploy` para lanzar la aplicación. En despliegues posteriores, en lugar de ejecutar `fly launch --local-only`, tendrás que ejecutar `fly deploy --local-only`. Fly.io no permite descargar imágenes privadas de Docker, por lo que es necesario usar el flag `--local-only`.


## Métricas de Prometheus {#prometheus-metrics}

Tuist expone métricas de Prometheus en `/metrics` para ayudarte a monitorizar tu instancia autoalojada. Estas métricas incluyen:

### Métricas del cliente HTTP Finch {#finch-metrics}

Tuist usa [Finch](https://github.com/sneako/finch) como cliente HTTP y expone métricas detalladas sobre las peticiones HTTP:

#### Métricas de peticiones
- `tuist_prom_ex_finch_request_count_total` - Número total de peticiones de Finch (contador)
  - Etiquetas: `finch_name`, `method`, `scheme`, `host`, `port`, `status`
- `tuist_prom_ex_finch_request_duration_milliseconds` - Duración de las peticiones HTTP (histograma)
  - Etiquetas: `finch_name`, `method`, `scheme`, `host`, `port`, `status`
  - Cubos: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s, 10s
- `tuist_prom_ex_finch_request_exception_count_total` - Número total de excepciones en peticiones de Finch (contador)
  - Etiquetas: `finch_name`, `method`, `scheme`, `host`, `port`, `kind`, `reason`

#### Métricas de la cola del pool de conexiones
- `tuist_prom_ex_finch_queue_duration_milliseconds` - Tiempo de espera en la cola del pool de conexiones (histograma)
  - Etiquetas: `finch_name`, `scheme`, `host`, `port`, `pool`
  - Buckets: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s
- `tuist_prom_ex_finch_queue_idle_time_milliseconds` - Tiempo que la conexión estuvo inactiva antes de ser utilizada (histograma)
  - Etiquetas: `finch_name`, `scheme`, `host`, `port`, `pool`
  - Buckets: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 5s
- `tuist_prom_ex_finch_queue_exception_count_total` - Número total de excepciones de la cola de Finch (contador)
  - Etiquetas: `finch_name`, `scheme`, `host`, `port`, `kind`, `reason`

#### Métricas de conexión
- `tuist_prom_ex_finch_connect_duration_milliseconds` - Tiempo dedicado a establecer una conexión (histograma)
  - Etiquetas: `finch_name`, `scheme`, `host`, `port`, `error`
  - Buckets: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s
- `tuist_prom_ex_finch_connect_count_total` - Número total de intentos de conexión (contador)
  - Etiquetas: `finch_name`, `scheme`, `host`, `port`

#### Métricas de envío
- `tuist_prom_ex_finch_send_duration_milliseconds` - Tiempo dedicado a enviar la solicitud (histograma)
  - Etiquetas: `finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - Buckets: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s
- `tuist_prom_ex_finch_send_idle_time_milliseconds` - Tiempo que la conexión estuvo inactiva antes de enviar (histograma)
  - Etiquetas: `finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - Buckets: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms

Todas las métricas de histograma proporcionan `_bucket`, `_sum` y variantes de `_count` para un análisis detallado.

### Otras métricas

Además de las métricas de Finch, Tuist expone métricas para:
- Rendimiento de la máquina virtual BEAM
- Métricas de lógica de negocio personalizada (almacenamiento, cuentas, proyectos, etc.)
- Rendimiento de la base de datos (al usar infraestructura alojada por Tuist)

## Operaciones {#operations}

Tuist proporciona un conjunto de utilidades en `/ops/` que puedes usar para gestionar tu instancia.

> [!WARNING]
> **Autorización**
>
> Solo los usuarios cuyo dominio de correo coincida con `TUIST_OPERATOR_EMAIL_DOMAIN` pueden acceder a los endpoints de `/ops/`. Si la variable no está definida, nadie puede acceder a ellos. Configúrala con un dominio cuyos buzones de correo controles.
>
> Un usuario también debe haber demostrado el control de su dirección: siguiendo un correo de confirmación o de restablecimiento de contraseña, iniciando sesión con Google, GitHub o Apple, o introduciendo el código de un solo uso o presentando el correo verificado de un inicio de sesión de agente. Las cuentas que se confirmaron automáticamente, que es el valor predeterminado sin un proveedor de correo, no califican hasta que lo hagan. Después de crear la cuenta, se registra una prueba solo mientras la dirección esté en `TUIST_OPERATOR_EMAIL_DOMAIN`, por lo que después de configurar o cambiar la variable, los operadores que no hayan demostrado su dirección bajo ella deben hacerlo de nuevo. Las cuentas creadas al iniciar sesión con uno de esos proveedores o a través de un inicio de sesión de agente llevan la prueba desde su creación. Sin un proveedor de correo, una cuenta registrada con contraseña no puede vincular uno de esos proveedores, por lo que debes crear cuentas de operador iniciando sesión con Google, GitHub o Apple, o configurar un proveedor de correo.
>
> Las cuentas creadas antes de que existiera esta comprobación aún no han registrado esa prueba, por lo que un operador existente recupera el acceso después de restablecer su contraseña o iniciar sesión con uno de esos proveedores una vez.
>
> La primera vez que una cuenta en el dominio del operador sin esa prueba demuestra su dirección de esa manera, Tuist elimina su contraseña, sus passkeys y los enlaces a los proveedores de inicio de sesión único de la organización, y cierra su sesión en el navegador y en la CLI, porque es posible que quien registró la dirección no sea su propietario. Un restablecimiento de contraseña en una cuenta de este tipo hace lo mismo, aparte de establecer la nueva contraseña. Una aplicación de autenticación configurada en la cuenta se mantiene; si no es la del propietario, elimínala. Las cuentas confirmadas fuera del dominio del operador conservan sus credenciales. El propietario sigue iniciando sesión con el proveedor o establece una nueva contraseña a través de un restablecimiento.
>
> Las cuentas que crea o renombra el aprovisionamiento SCIM no tienen prueba hasta que su propietario la proporcione.


- **Errores (`/ops/errors`):** Puedes ver los errores inesperados que ocurrieron en la aplicación. Esto es útil para depurar y entender qué salió mal, y es posible que te pidamos que compartas esta información con nosotros si tienes problemas.
- **Panel (`/ops/dashboard`):** Puedes ver un panel que proporciona información sobre el rendimiento y la salud de la aplicación (por ejemplo, consumo de memoria, procesos en ejecución, número de solicitudes). Este panel puede ser muy útil para saber si el hardware que estás usando es suficiente para manejar la carga.
