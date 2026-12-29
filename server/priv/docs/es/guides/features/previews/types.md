---
{
  "title": "Tipos de Previews admitidos",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Requisitos de empaquetado y compatibilidad para apps móviles, apps de macOS y Previews de línea de comandos."
}
---
# Tipos de Previews admitidos

El tipo de Preview determina qué empaquetas y dónde puede ejecutarse, independientemente del sistema de compilación que lo produzca. Cada flujo de trabajo de publicación tiene sus propios requisitos de firma y elegibilidad.

## Apps móviles {#mobile-apps}

- **Android:** un APK de aplicación firmado. Los destinatarios necesitan un dispositivo Android o emulador compatible. Los Android App Bundles (`.aab`) no son paquetes de instalación de Previews.
- **Apple:** un bundle de aplicación para el simulador, o un IPA exportado para dispositivos físicos. Las compilaciones para dispositivos necesitan un perfil de aprovisionamiento que permita la instalación en el dispositivo del destinatario.

Las <.localized_link href="/guides/features/previews/xcode">Xcode</.localized_link>, <.localized_link href="/guides/features/previews/gradle">Gradle</.localized_link> y  <.localized_link href="/guides/features/previews/bazel">Bazel</.localized_link> guías describen qué salidas puede publicar cada flujo de trabajo. Por ejemplo, la publicación con Bazel y Struo admite aplicaciones elegibles para el simulador de Apple y macOS, no compilaciones para dispositivos físicos.

## Apps de escritorio {#desktop-apps}

Comparte un bundle de aplicación de macOS compilado:

```bash
tuist share path/to/MyApp.app
```

Los requisitos de firma y notarización siguen aplicándose. Un bundle de aplicación de escritorio es diferente de la app de Tuist para macOS, que los destinatarios pueden usar para ejecutar Previews.

## Herramientas de línea de comandos {#command-line-tools}

Comparte un ejecutable independiente en macOS o Linux:

```bash
tuist share path/to/my-tool
```

Si la CLI necesita bundles de recursos, bibliotecas dinámicas o ejecutables auxiliares, monta un directorio de distribución y especifica su punto de entrada en relación con ese directorio:

```bash
tuist share path/to/distribution --executable bin/my-tool
```

Se sube el directorio de distribución completo. Incluye las bibliotecas, recursos y auxiliares que necesite tu herramienta, y asegúrate de que pueda ejecutarse fuera de tu directorio de compilación. Los scripts necesitan un shebang y un intérprete instalado en el sistema del destinatario.

Los ejecutables no llevan un icono propio. Pasa un PNG con `--icon` para mostrar uno en la Preview, por ejemplo para una app de escritorio de Linux:

```bash
tuist share path/to/distribution --executable bin/my-app --icon path/to/icon.png
```

## Múltiples targets de CLI {#multiple-cli-targets}

Una Preview agrupa compilaciones de la misma CLI para un commit; cada compilación contiene una distribución para un sistema operativo y una o más arquitecturas de CPU. Por ejemplo, una Preview puede contener distribuciones para macOS arm64, macOS x86_64 y Linux x86_64. Un ejecutable universal de macOS cubre ambas arquitecturas de Mac en una sola compilación.

Compila cada target por separado y, a continuación, publica las distribuciones secuencialmente desde el mismo checkout de Git usando el mismo nombre base de punto de entrada y track:

```bash
tuist share dist/macos-arm64 --executable bin/tuist --track pr
tuist share dist/macos-x86_64 --executable bin/tuist --track pr
tuist share dist/linux-x86_64 --executable bin/tuist --track pr
```

Estas subidas añaden compilaciones al mismo enlace de Preview. Mantén el proyecto, commit, cuenta de publicación, nombre de la CLI y track idénticos en todas las subidas. Tuist selecciona la compilación que coincide con el sistema operativo y la arquitectura de CPU del destinatario.

## Compatibilidad entre cliente y servidor {#client-and-server-compatibility}

Usa una versión actualizada de la CLI de Tuist para ejecutar Previews de escritorio y de línea de comandos. Si alojas Tuist por tu cuenta, actualiza tu servidor antes de publicar estos tipos. Las Previews móviles siguen funcionando con clientes antiguos.

Compila para los sistemas operativos y arquitecturas de CPU de tus destinatarios. Tuist no compila de forma cruzada tu app ni instala sus dependencias; las herramientas de Linux también necesitan bibliotecas de sistema compatibles.

Las Previews se ejecutan con los permisos de tu cuenta de usuario, no en un sandbox. Ejecuta solo compilaciones de autores y pull requests en los que confíes.

Consulta <.localized_link href="/guides/features/previews/run/cli">Ejecutar Previews con la CLI</.localized_link> para conocer el comportamiento de ejecución y el reenvío de argumentos, y la <.localized_link href="/guides/features/previews#visibility">visión general de Previews</.localized_link> para el acceso, los tracks y los badges de README.
