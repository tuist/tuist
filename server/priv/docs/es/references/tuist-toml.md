---
{
  "title": "tuist.toml",
  "titleTemplate": ":title · Referencias · Tuist",
  "description": "Referencia del formato del archivo de configuración tuist.toml."
}
---

# tuist.toml {#tuist-toml}

`tuist.toml` es un archivo de configuración agnóstico al sistema de compilación y una evolución de `Tuist.swift`. A diferencia de `Tuist.swift`, no requiere Swift, lo que permite su uso en cualquier plataforma y sistema de compilación. Es ideal para entornos donde Swift no está disponible, como los runners de CI basados en Linux, o cuando solo necesitas configurar ajustes relacionados con el servidor sin un manifiesto completo de `Tuist.swift`.

Tuist busca `tuist.toml` recorriendo la jerarquía de directorios hacia arriba desde el directorio de trabajo actual, deteniéndose en la primera coincidencia. Esto significa que puedes colocarlo en la raíz de tu proyecto y ejecutar comandos de Tuist desde cualquier subdirectorio.

## Claves admitidas {#supported-keys}

| Clave | Tipo | Obligatorio | Valor por defecto | Descripción |
| --- | --- | --- | --- | --- |
| `project` | `String` | Sí | — | El handle completo de tu proyecto (p. ej., `"tuist/tuist"`). |
| `url` | `String` | No | `https://tuist.dev` | La URL del servidor de Tuist. |

### Red {#network}

La tabla `[network]` configura cómo Tuist realiza las conexiones HTTP salientes.

| Clave | Tipo | Obligatorio | Valor por defecto | Descripción |
| --- | --- | --- | --- | --- |
| `proxy` | `Boolean` | No | `true` | Cuando es `true`, Tuist utiliza el proxy definido por `HTTPS_PROXY`/`HTTP_PROXY` si está presente. Consulta la <.localized_link href="/guides/integrations/http-proxy">guía de proxy HTTP</.localized_link>. |
| `ca_certificate` | `String` | No | — | Ruta a un paquete de certificados CA en formato PEM o DER en el que se confiará además del almacén raíz del sistema, por ejemplo, para un servidor autoalojado que utiliza una CA privada. La variable de entorno `TUIST_CA_CERTIFICATE` tiene prioridad. Consulta <.localized_link href="/cli/debugging#trusting-a-custom-ca-certificate">confiar en un certificado CA personalizado</.localized_link>. |

### Sandbox {#sandbox}

La tabla `[sandbox.macos]` prepara los <.localized_link href="/guides/features/sandboxes#ready-macs">Macs listos</.localized_link> que los agentes crean para el repositorio. Tuist la lee del `tuist.toml` en la raíz de la rama por defecto del repositorio en GitHub o GitLab, por lo que surte efecto una vez fusionada.

| Clave | Tipo | Obligatorio | Valor por defecto | Descripción |
| --- | --- | --- | --- | --- |
| `prebuild` | `String` | No | — | Ejecutable, relativo a la raíz del repositorio, que un Mac de compilación ejecuta en el clon de la rama por defecto antes de guardar la instantánea desde la que arrancan los Macs del repositorio. |
| `boot` | `String` | No | — | Ejecutable, relativo a la raíz del repositorio, que cada uno de los Macs del repositorio ejecuta como su usuario antes de su primer comando tras un arranque en frío. |
| `xcode` | `String` | No | — | Versión exacta de <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>, como `"27.2"`, que utilizan los Macs y las precompilaciones del repositorio cuando no especifican ninguna. Sin ella, utilizan la versión de Xcode por defecto. |
| `os` | `String` | No | — | <.localized_link href="/guides/features/sandboxes#macos-version">versión de macOS</.localized_link>, como `"macos-26"`, que ejecutan los Mac y los prebuilds del repositorio cuando no se especifica ninguna. Sin ella, ejecutan la versión de macOS en la que se encuentra la imagen de Xcode. |

Un par de `xcode` y `os` que Tuist no ofrece es <.localized_link href="/guides/features/sandboxes#repository-toolchain">rechazado</.localized_link> cuando se crea un Mac o un prebuild para el repositorio. La frecuencia con la que Tuist ejecuta un nuevo prebuild no se configura aquí: cada prebuild se factura, por lo que la cuenta elige una <.localized_link href="/guides/features/sandboxes#prebuild-schedule">programación en la configuración del proyecto</.localized_link>.

## Ejemplo {#example}

```toml
project = "tuist/tuist"
url = "https://tuist.dev"

[network]
proxy = true
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"

[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
boot = "scripts/sandbox-boot"
xcode = "27.2"
os = "macos-26"
```

## Precedencia de configuración {#configuration-precedence}

Cuando el mismo ajuste se define en varios lugares, Tuist lo resuelve utilizando el siguiente orden de precedencia (de mayor a menor):

1. **Flags de la CLI**
2. **Variables de entorno**
3. **Tuist.swift**
4. **tuist.toml**
5. **Valores predeterminados**

