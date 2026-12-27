---
{
  "title": "Depuración",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Aprende a depurar problemas con Tuist usando logs y grabaciones de red."
}
---
# Depuración {#debugging}

Tuist ofrece varias herramientas para ayudarte a diagnosticar problemas cuando los comandos no se comportan como se espera.

> [!WARNING]
> Los datos de sesión pueden contener información confidencial, como rutas de archivos, nombres de proyectos y cuerpos de peticiones y respuestas. Aunque las cabeceras confidenciales (como Authorization) se redactan, ten cuidado al compartir los datos de sesión con otros.


## Datos de sesión {#session-data}

Si la invocación de un comando no produce los resultados esperados, puedes diagnosticar el problema inspeccionando los datos de la sesión. La CLI reenvía los registros a [OSLog](https://developer.apple.com/documentation/os/oslog) y al sistema de archivos.

En cada ejecución, crea un directorio de sesión en `$XDG_STATE_HOME/tuist/sessions/{uuid}/` donde `$XDG_STATE_HOME` toma el valor `~/.local/state` si la variable de entorno no está definida. También puedes usar `$TUIST_XDG_STATE_HOME` para establecer un directorio de estado específico de Tuist, que tiene prioridad sobre `$XDG_STATE_HOME`.

Cada directorio de sesión contiene:
- **`logs.txt`** - Registros de texto de la sesión de la CLI
- **`network.har`** - [HTTP Archive (HAR)](https://w3c.github.io/web-performance/specs/HAR/Overview.html) archivo que contiene todas las peticiones y respuestas de red realizadas durante la sesión

### Visualización de archivos HAR {#visualizing-har-files}

El archivo HAR registra todas las peticiones y respuestas HTTP realizadas durante la sesión, lo cual es útil para depurar problemas de comunicación con el servidor. Puedes abrir archivos HAR con varias herramientas:

- **[Proxyman](https://proxyman.io/)**: Una aplicación nativa de macOS para ver y analizar tráfico HTTP. Importa el archivo HAR desde Archivo > Importar.
- **Herramientas de desarrollo del navegador**: Chrome, Firefox y Safari permiten importar archivos HAR desde su pestaña Red.
- **[HAR Viewer](http://www.softwareishard.com/har/viewer/)**: Un visor de archivos HAR basado en web.

> [!TIP]
> Obtén más información sobre la organización de directorios de Tuist y cómo configurar directorios personalizados en la <.localized_link href="/cli/directories">Documentación de directorios</.localized_link>.


> [!TIP]
> **Salida sin procesar de xcodebuild**
>
> Los comandos que ejecutan `xcodebuild` formatean su salida con xcbeautify. Pasa `--verbose` para ver la salida sin formatear. Consulta <.localized_link href="/guides/integrations/continuous-integration#xcodebuild-output-formatting">Formato de salida de xcodebuild</.localized_link>.

Por defecto, la CLI muestra la ruta de la sesión cuando la ejecución termina de forma inesperada. Si no lo hace, puedes encontrar los datos de la sesión en la ruta mencionada anteriormente (es decir, el directorio de sesión más reciente).

Los directorios de sesión con más de 5 días de antigüedad se limpian automáticamente. Tuist también mantiene como máximo 50 directorios de sesión inactivos por defecto, mientras conserva las sesiones propiedad de los procesos de Tuist en ejecución. En entornos de CI que ejecutan muchos comandos de Tuist con el mismo directorio de estado, puedes aumentar el límite de sesiones inactivas con `TUIST_SESSION_MAX_SESSIONS`, por ejemplo `TUIST_SESSION_MAX_SESSIONS=200`. Los valores no válidos, el cero y los valores negativos se ignoran y Tuist vuelve al valor predeterminado de 50.

### Integración continua {#diagnose-issues-using-logs-ci}

En CI, donde los entornos son desechables, puedes configurar tu pipeline de CI para exportar los datos de sesión de Tuist.
Exportar artefactos es una funcionalidad común en los servicios de CI, y la configuración depende del servicio que utilices.
Por ejemplo, en GitHub Actions, puedes usar la `actions/upload-artifact` acción para subir los datos de la sesión como un artefacto:

```yaml
name: Node CI

on: [push]

env:
  TUIST_XDG_STATE_HOME: /tmp

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4
      # ... other steps
      - run: tuist generate
      # ... do something with the project
      - name: Export Tuist session data
        if: failure()
        uses: actions/upload-artifact@v4
        with:
          name: tuist-sessions
          path: /tmp/tuist/sessions/
```

### Depuración de la caché de Xcode {#cache-daemon-debugging}

Para depurar problemas de caché de Xcode, establece `TUIST_CAS_LOG` como una ruta de archivo tanto al ejecutar `tuist setup cache` como al compilar. Tuist añade estadísticas y errores de caché a ese archivo:

```bash
export TUIST_CAS_LOG=$HOME/.local/state/tuist/cas.log
tuist setup cache
xcodebuild build -scheme YourScheme
```

En CI, Tuist escribe este registro en `~/.local/state/tuist/cas.log` sin ninguna configuración.

La caché de Xcode se conecta a la caché de Tuist mediante un intercambio de claves poscuántico (X25519MLKEM768), lo que hace que el primer mensaje TLS tenga unos 1,5 KB. Si un firewall o proxy en tu red descarta ese mensaje y la caché no puede conectarse, desactívalo y ejecuta `tuist setup cache` de nuevo:

```bash
export TUIST_CAS_CLASSICAL_KEY_EXCHANGE=1
tuist setup cache
```

Desactiva la variable y ejecuta `tuist setup cache` de nuevo para volver a activarla.

## Ajuste de timeouts de red y reintentos {#tuning-network-timeouts}

Todo el [Protocolo de Transferencia de Hipertexto (HTTP)](https://developer.mozilla.org/en-US/docs/Web/HTTP) tráfico, incluidas las llamadas al servidor, el registro, las previsualizaciones y las transferencias de artefactos de caché, pasa por un `URLSession` con valores predeterminados razonables. En rutas de red lentas o congestionadas (por ejemplo, una configuración autoalojada que accede al almacenamiento de objetos a través de un proxy corporativo), una petición individual puede agotarse y alcanzar el tiempo de espera del recurso antes de completarse. En particular, para las descargas de caché, alcanzar el tiempo de espera hace que Tuist recurra a compilar el módulo desde el código fuente, lo cual es mucho más costoso que esperar un poco más por el binario en caché. Puedes ajustar la configuración subyacente mediante variables de entorno, aplicándose los valores predeterminados cuando no están definidas o se establecen con un valor no válido:

```bash
# Maximum time (in seconds) a single resource transfer can take before it's cancelled
# (default: 90, or 600 for whole-file transfers such as test-product shard artifacts)
export TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE=600

# Maximum time (in seconds) to wait for new data on an existing request (default: 120)
export TUIST_HTTP_TIMEOUT_INTERVAL_FOR_REQUEST=300

# Maximum number of simultaneous connections per host (default: 20)
export TUIST_HTTP_MAXIMUM_CONNECTIONS_PER_HOST=40

# Maximum retries after the initial attempt (default: 3, maximum: 10)
export TUIST_HTTP_MAXIMUM_RETRY_COUNT=1

# Initial exponential backoff delay in milliseconds (default: 100, maximum: 30000)
export TUIST_HTTP_RETRY_BASE_DELAY_IN_MILLISECONDS=250
```

El tiempo de espera del recurso es un límite de tiempo real para toda la transferencia, no una protección contra bloqueos, por lo que debe ser lo suficientemente grande para el artefacto más grande que muevas. Las transferencias de archivos completos, como los productos de tests que descarga un fragmento, tienen por defecto 10 minutos en lugar de 90 segundos, y una transferencia bloqueada sigue fallando después de `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_REQUEST` sin datos nuevos. Esas transferencias leen `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE` solo para aumentar su límite, nunca para reducirlo por debajo de 10 minutos, de modo que un valor elegido para que las peticiones de caché fallen rápido no cancele también la descarga de los productos de tests de un fragmento. Aumentar `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE` permite que una descarga lenta pero recuperable termine en lugar de agotar el tiempo de espera. Para las descargas de caché, esto significa obtener un acierto de caché en lugar de recurrir a la compilación desde el código fuente, así que auméntalo deliberadamente: el mismo valor que mantiene viva una descarga lenta de caché también retrasa el recurso a la compilación desde el código fuente. Reducir `TUIST_HTTP_MAXIMUM_RETRY_COUNT` puede evitar que un tiempo de espera más largo multiplique la espera del peor caso en varios intentos. Los retrasos de reintento se duplican tras cada fallo, incluyen hasta un retraso base de jitter aleatorio y nunca superan los 30 segundos.

## Confiar en un certificado CA personalizado {#trusting-a-custom-ca-certificate}

Por defecto, Tuist valida los certificados TLS contra el almacén raíz del sistema operativo. Cuando ejecutas un servidor de Tuist o Kura autoalojado que utiliza una autoridad de certificación privada, Tuist también necesita confiar en esa CA. Instalar la raíz en el llavero del sistema (y marcarla como de confianza para SSL) es el enfoque estándar, pero a menudo no es práctico en hosts de CI sin interfaz gráfica donde no hay una sesión de GUI ni una gestión de dispositivos móviles (MDM) para establecer el bit de confianza.

En esos casos, puedes apuntar Tuist directamente a un paquete de certificados CA. El paquete puede ser PEM (uno o más bloques `-----BEGIN CERTIFICATE-----` concatenados) o un único archivo DER. El almacén raíz del sistema sigue siendo de confianza junto a él, por lo que los certificados públicos se siguen validando con normalidad y la evaluación de certificados nunca se omite.

```bash
# Path to a PEM/DER CA bundle to trust on top of the system root store (default: unset)
export TUIST_CA_CERTIFICATE=/etc/ssl/certs/self-hosted-ca.pem
```

También puedes declararlo en tu <.localized_link href="/references/tuist-toml">Archivo de configuración</.localized_link>:

```toml
[network]
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"
```

La `TUIST_CA_CERTIFICATE` variable de entorno tiene prioridad sobre el archivo de configuración, lo que resulta cómodo para proporcionarla como un secreto de CI sin cambiar el manifiesto confirmado.
