---
{
  "title": "Perfiles",
  "titleTemplate": ":title · Runners · Funcionalidades · Guías · Tuist",
  "description": "Los perfiles de runners son configuraciones de máquina con nombre que referencias desde runs-on para elegir una plataforma, tamaño, versión de Ubuntu o versión de Xcode para los Runners de Tuist."
}
---
# Perfiles {#profiles}

Un **perfil** es una configuración de máquina con nombre y alcance de cuenta. La referencias desde el `runs-on` de un workflow y Tuist enruta el trabajo a un runner que coincida. Los perfiles mantienen las elecciones de infraestructura (plataforma, tamaño, versión de Ubuntu o versión de Xcode) en un solo lugar en vez de dispersas en cada archivo de workflow, y te dan una etiqueta estable para apuntar en el CI.

```yaml
jobs:
  build:
    runs-on: tuist-macos
```

La etiqueta es el nombre del perfil con el prefijo `tuist-`. Un perfil llamado `macos` es `runs-on: tuist-macos`; un perfil llamado `linux-large` es `runs-on: tuist-linux-large`. La coincidencia no distingue entre mayúsculas y minúsculas.

## Perfiles predeterminados {#default-profiles}

Cada cuenta habilitada para Runners comienza con dos perfiles para que puedas usar la flota sin configurar nada:

{{runner_default_profiles_table}}

Ambos apuntan a la <.localized_link href="/guides/features/runners/profiles#machine-shapes">configuración</.localized_link> predeterminada para su plataforma. Están **protegidos**, por lo que no se pueden eliminar y las etiquetas de las que dependen tus workflows siempre se resuelven. Aun así, puedes cambiar su configuración o versión de Xcode, y puedes crear perfiles adicionales para otros tamaños o versiones de Xcode.

## Configuraciones de máquina {#machine-shapes}

Los runners están disponibles en macOS (Apple silicon, virtualizados en la flota de Mac) y Linux. Cada perfil fija una configuración de máquina, un par `(vCPUs, memory)`, del catálogo a continuación.

### Linux {#linux}

{{runner_linux_shapes_table}}

Los perfiles de Linux también eligen una **versión de Ubuntu**, de la misma forma que los perfiles de macOS eligen una versión de Xcode:

- **Ubuntu 24.04** (`ubuntu-24.04`), la predeterminada para los nuevos perfiles.
- **Ubuntu 22.04** (`ubuntu-22.04`), para los workflows que aún la necesitan. GitHub desaprobó su imagen alojada 22.04 y la eliminará el 17 de abril de 2027; planea migrar de ella para entonces.

Un perfil se mantiene en la versión que elegiste hasta que la cambias, por lo que una versión predeterminada más nueva nunca mueve tus trabajos a otro sistema operativo por sí sola. Los binarios compilados en 24.04 necesitan su glibc más nueva (2.39) y es posible que no se ejecuten en sistemas más antiguos, y el Python del sistema rechaza `pip install` fuera de un entorno virtual (PEP 668). El runner establece `ImageOS` (`ubuntu24` o `ubuntu22`) como lo hacen los runners alojados en GitHub, para que las acciones de configuración elijan compilaciones para la versión correcta.

Cada perfil de Linux admite <.localized_link href="/guides/features/runners/android-emulators">emuladores de Android acelerados por hardware</.localized_link> a través de `/dev/kvm`. No se requiere un perfil de KVM independiente.

### macOS {#macos}

{{runner_macos_shapes_table}}

La configuración de macOS de 8 vCPU / 24 GB se ejecuta en una máquina virtual de 9 vCPU / 24 GB, la mitad de un M5 Pro de 18 núcleos. Los perfiles, los nombres de los runners, los límites de concurrencia y la facturación siguen refiriéndose a ella como 8 vCPU / 24 GB, y cuesta lo mismo.

Las configuraciones de macOS más grandes se ejecutan en menos máquinas de la flota, por lo que un trabajo que solicite una puede tardar más en iniciarse que el mismo trabajo en una configuración más pequeña. Opta por una configuración más grande cuando un trabajo esté limitado por la CPU, y mantén la configuración predeterminada para todo lo demás. Si no estás seguro, ejecuta el trabajo en ambas y compara las duraciones en el panel.

Los perfiles de macOS también fijan una **versión de Xcode**. La versión selecciona una imagen de runner con esa versión de Xcode preinstalada, por lo que los trabajos comienzan con el toolchain ya configurado. Consulta <.localized_link href="/guides/features/runners/images">Imágenes</.localized_link> para ver todo lo demás que contiene cada imagen. Versiones compatibles hoy:

{{runner_macos_xcode_versions}}

> [!NOTE]
> El catálogo evoluciona a medida que añadimos hardware y versiones de Xcode. El **Nuevo perfil** formulario en el panel y `tuist runner profile catalog` siempre muestran las configuraciones, versiones de Xcode y versiones de Ubuntu disponibles actualmente para tu cuenta, así que trátalos como la fuente de verdad.

El nombre de un runner de macOS muestra la versión de macOS que ejecuta, la versión de Xcode del perfil y su configuración, por ejemplo `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-1a2b3c4d5e6f`. El nombre aparece en el **Configurar trabajo** paso en GitHub y en los detalles del trabajo en el panel de Tuist.

## Crear un perfil {#creating-a-profile}

1. Abre la **Runners → Perfiles** sección de tu panel de la cuenta.
2. Elige **Nuevo perfil**.
3. Dale un nombre, elige una plataforma y selecciona una configuración. Para Linux, elige también una versión de Ubuntu; para macOS, una versión de Xcode.
4. Guarda y, a continuación, haz referencia a él desde un workflow con `runs-on: tuist-<name>`.

También puedes gestionar los perfiles desde la línea de comandos. Crear, modificar y eliminar perfiles requiere permisos de administración de la cuenta, como en el panel, o un token de cuenta con el scope `account:runners:write`:

```bash
tuist runner profile catalog
tuist runner profile create linux-large --platform linux --vcpus 8 --memory-gb 32
tuist runner profile update linux-large --vcpus 16 --memory-gb 32
tuist runner profile delete linux-large --yes
```

Los agentes pueden hacer lo mismo a través del <.localized_link href="/guides/features/agentic-coding/mcp">servidor MCP</.localized_link>.

Por ejemplo, un perfil llamado `linux-large` en la configuración de 8 vCPU / 32 GB:

```yaml
jobs:
  integration-tests:
    runs-on: tuist-linux-large
```

O un perfil de macOS llamado `xcode-26-4` fijado a Xcode `26.4.1`, para que un job pueda ejecutarse en un toolchain anterior mientras tu perfil `macos` por defecto sigue la última versión:

```yaml
jobs:
  build-legacy:
    runs-on: tuist-xcode-26-4
```
