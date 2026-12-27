---
{
  "title": "Previews de Xcode",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Comparte previews de aplicaciones de proyectos de Xcode existentes y proyectos generados por Tuist."
}
---
# Previews de Xcode

Compila tu aplicación, luego usa `tuist share` para publicarla en tu proyecto de Tuist. Conecta tu proyecto primero usando la guía de <.localized_link href="/guides/get-started/existing-xcode-project">proyecto de Xcode existente</.localized_link> o <.localized_link href="/guides/get-started/generated-xcode-project">proyecto generado</.localized_link>.

## Compila y comparte

Para un proyecto generado por Tuist:

```bash
tuist generate App
tuist xcodebuild build -scheme App -workspace App.xcworkspace \
  -configuration Debug -sdk iphonesimulator
tuist share App
```

Para un proyecto de Xcode existente:

```bash
tuist xcodebuild build -scheme App -project App.xcodeproj \
  -configuration Debug -sdk iphonesimulator
tuist share App --configuration Debug --platforms iOS
```

Reemplaza los nombres de scheme, proyecto y workspace con los tuyos. Para compartir un build de Release, usa `-configuration Release` al compilar y `--configuration Release` al compartir.

## Dispositivos físicos

Eres responsable de firmar los builds para dispositivos con un perfil de aprovisionamiento que permita la instalación en el dispositivo del destinatario. Compila con un destino de dispositivo en lugar del SDK del simulador:

```bash
tuist xcodebuild build -scheme App -project App.xcodeproj \
  -configuration Debug -destination 'generic/platform=iOS'
tuist share App --configuration Debug --platforms iOS
```

También puedes compartir un IPA ya exportado:

```bash
tuist share App.ipa
```

Los destinatarios pueden abrir un enlace de preview de IPA en su dispositivo móvil para instalar la aplicación. La autenticación y la visibilidad de los previews del proyecto siguen aplicándose.

## CI y números de build

Usa tu <.localized_link href="/guides/integrations/continuous-integration">autenticación de CI</.localized_link> existente y haz que `CFBundleVersion` sea único para cada nueva compilación. Por ejemplo, usa los de GitHub Actions' <code v-pre>${{ github.run_number }}</code>. Subir el mismo binario y número de build de nuevo a través de `tuist share` fallará en lugar de crear un duplicado.

```bash
tuist share App --track beta --release-notes "Fix sign-in"
```

Consulta <.localized_link href="/guides/features/previews#run-a-preview">Ejecutar un preview</.localized_link> para ejecutar builds publicados, gestionar el acceso, los tracks y las insignias de README.

<!-- @snippet: ./_tuist-share -->

Los destinatarios pueden usar la <.localized_link href="/guides/features/previews/run/macos">aplicación de Tuist para macOS</.localized_link> o la <.localized_link href="/guides/features/previews/run/ios">aplicación para iPhone</.localized_link> de forma independiente de la integración con el sistema de compilación. La guía para iPhone también cubre las <.localized_link href="/guides/features/previews/run/ios#in-app-update-notifications">notificaciones de actualización en la app</.localized_link> con el SDK de Tuist.
