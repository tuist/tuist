---
{
  "title": "Previews",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Comparte apps móviles, apps de escritorio y herramientas de línea de comandos con Tuist Previews para que tu equipo pueda probar un build sin tener que compilarlo localmente."
}
---
# Previews {#previews}

Tuist Previews permite que tu equipo pruebe apps móviles, apps de escritorio y herramientas de línea de comandos sin tener que compilarlas localmente. Publica un build en tu proyecto de Tuist y luego comparte su enlace de vista previa.

## Qué puedes previsualizar {#what-you-can-preview}

- **Apps móviles:** APKs de Android y bundles de aplicaciones de Apple o IPAs. Los dispositivos, simuladores y requisitos de firma compatibles dependen del flujo de trabajo de publicación.
- **Apps de escritorio:** Bundles de aplicaciones de macOS.
- **Herramientas de línea de comandos:** Ejecutables de macOS o Linux, por sí solos o empaquetados con sus dependencias.

Consulta <.localized_link href="/guides/features/previews/types">Tipos compatibles</.localized_link> para conocer los requisitos de empaquetado y compatibilidad. El tipo de artefacto determina dónde puede ejecutarse una vista previa; no dicta qué sistema de compilación lo produce.

## Publicar una vista previa {#publish-a-preview}

Elige tu sistema de compilación para los comandos de configuración y publicación:

<.home_cards>
  <.home_card
    title="Xcode"
    details="Share applications from existing Xcode projects or Tuist-generated projects."
    link="/guides/features/previews/xcode"
  />
  <.home_card
    title="Gradle"
    details="Share Android apps and native command-line tools from Gradle projects."
    link="/guides/features/previews/gradle"
  />
  <.home_card
    title="Bazel"
    details="Share Android apps, Apple apps, and command-line tools with companion Bazel rules."
    link="/guides/features/previews/bazel"
  />
  <.home_card
    title="Struo"
    details="Publish eligible Android, Apple simulator, and macOS applications with Struo's native artifact provider."
    link="/guides/features/previews/struo"
  />
</.home_cards>

Si ya tienes un build compatible, usa <.localized_link href="/cli/share">`tuist share`</.localized_link> para publicarlo sin una integración con el sistema de compilación. Los requisitos de empaquetado y firma siguen aplicándose.

## Ejecutar una vista previa {#run-a-preview}

Los destinatarios no necesitan el sistema de compilación que produjo la vista previa. Elige cómo acceder a un build compatible:

<.home_cards>
  <.home_card
    title="CLI"
    details="Run mobile apps, macOS apps, and command-line previews with tuist run."
    link="/guides/features/previews/run/cli"
  />
  <.home_card
    title="macOS app"
    details="Run compatible Apple previews through the Tuist menu bar app."
    link="/guides/features/previews/run/macos"
  />
  <.home_card
    title="iPhone app"
    details="Find and access your Apple previews on iPhone."
    link="/guides/features/previews/run/ios"
  />
</.home_cards>

## Visibilidad {#visibility}

Los Previews utilizan la visibilidad predeterminada del proyecto. Los previews privados requieren autenticación y acceso al proyecto. Los Previews generados por <.localized_link href="/guides/features/remote-builds">builds remotos</.localized_link> siempre son privados, incluso en un proyecto público. Haz públicos los previews en la configuración del proyecto solo cuando el build pueda compartirse con cualquier persona. La visibilidad pública no omite los requisitos de firma de la plataforma ni de instalación en el dispositivo.

## Tracks {#tracks}

Los tracks organizan las vistas previas en grupos con nombre, como `beta` para testers internos o `nightly` para compilaciones automatizadas. Especifica un track con el comando de publicación de tu flujo de trabajo; los tracks se crean de forma diferida cuando se usan por primera vez. Úsalos para agrupar vistas previas por propósito y filtrar vistas previas en el dashboard de Tuist.

## Badge para el README {#readme-badge}

Añade un badge al `README` de tu repositorio que apunte a la vista previa más reciente:

[![Tuist Preview](https://tuist.dev/Dimillian/IcySky/previews/latest/badge.svg)](https://tuist.dev/Dimillian/IcySky/previews/latest)

Reemplaza los identificadores de cuenta y proyecto con los tuyos:

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest)
```

Si el proyecto contiene varias apps con diferentes identificadores de bundle, añade un parámetro de consulta `bundle-id` para elegir la app:

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest?bundle-id=com.example.app)
```
