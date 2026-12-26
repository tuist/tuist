---
{
  "title": "Xcode",
  "titleTemplate": ":title · Snapshots · Funcionalidades · Guías · Tuist",
  "description": "Captura cada previsualización de SwiftUI de un proyecto de Xcode y revisa los cambios en Tuist."
}
---
# Snapshots de Xcode {#xcode-snapshots}

> [!IMPORTANTE]
> **Requisitos**
>
> - Snapshots habilitados para tu cuenta. Actualmente son solo por invitación: [contáctanos](mailto:contact@tuist.dev) o escríbenos en el [comunidad de Discord](https://discord.gg/VDX5Tq8x99) para solicitar acceso.
> - Un proyecto <.localized_link href="/guides/get-started/existing-xcode-project">conectado a Tuist</.localized_link>.
> - iOS 17 o macOS 14 para renderizar previsualizaciones.

La [tuist/snapshots](https://github.com/tuist/snapshots) biblioteca renderiza cada previsualización de SwiftUI en tu app como una imagen, para que no tengas que escribir tests de snapshots a mano. `tuist xcodebuild test` sube las imágenes después de la ejecución, y Tuist las compara con la <.localized_link href="/guides/features/snapshots#how-it-works">línea base</.localized_link>.

## Configuración {#set-up}

1. En Xcode, añade el paquete `https://github.com/tuist/snapshots`, a partir de la versión `0.1.0`.
2. Crea un target de tests unitarios alojado en tu app, por ejemplo `AppSnapshotTests`, y vincula el producto `TuistSnapshotsTesting` del paquete a él.
3. Añade una clase de tests a ese target. Cada previsualización se convierte en su propio test:

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

4. Añade un scheme que ejecute el target, por ejemplo `AppSnapshots`. El scheme nombra el conjunto de snapshots.

## Ejecución {#run}

Ejecuta los tests mediante `tuist xcodebuild test`, siempre en el mismo simulador, porque un dispositivo diferente renderiza imágenes de un tamaño distinto:

```bash
tuist xcodebuild test -scheme AppSnapshots -destination 'platform=iOS Simulator,name=iPhone 17'
```

En CI, las imágenes que renderizaron los tests se suben después de la ejecución, y el comando falla si cambiaron y nadie aprobó los cambios. Las ejecuciones locales no suben nada, porque subirían cambios no confirmados.

<!-- @snippet: ./_previews-library -->
