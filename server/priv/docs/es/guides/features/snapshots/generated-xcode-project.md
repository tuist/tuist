---
{
  "title": "Proyecto de Xcode generado",
  "titleTemplate": ":title · Instantáneas · Funcionalidades · Guías · Tuist",
  "description": "Captura una instantánea de cada preview de SwiftUI en un proyecto generado por Tuist y revisa los cambios en Tuist."
}
---
# Instantáneas del proyecto de Xcode generado {#generated-xcode-project-snapshots}

> [!IMPORTANT]
> **Requisitos**
>
> - Snapshots habilitados para tu cuenta. Actualmente son solo por invitación: [contáctanos](mailto:contact@tuist.dev) o escríbenos en el [Discord de la comunidad](https://discord.gg/VDX5Tq8x99) para solicitar acceso.
> - Un proyecto <.localized_link href="/guides/get-started/generated-xcode-project">conectado a Tuist</.localized_link>.
> - iOS 17 o macOS 14 para renderizar previews.

La [Configuración](https://github.com/tuist/snapshots) biblioteca renderiza cada vista previa de SwiftUI en tu app como una imagen, para que no tengas que escribir tests de snapshots a mano. `tuist test` sube las imágenes después de la ejecución y Tuist las compara con la <.localized_link href="/guides/features/snapshots#how-it-works">línea base</.localized_link>.

## Configuración {#set-up}

Añade el paquete a `Tuist/Package.swift`:

```swift
let package = Package(
    name: "App",
    dependencies: [
        .package(url: "https://github.com/tuist/snapshots", .upToNextMinor(from: "0.1.0")),
    ]
)
```

Luego añade un target de tests unitarios que dependa de tu app y de `TuistSnapshotsTesting`, y un esquema que lo ejecute. El esquema nombra el conjunto de snapshots:

```swift
import ProjectDescription

let project = Project(
    name: "App",
    targets: [
        // Your app target, named "App".
        .target(
            name: "AppSnapshotTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.app-snapshot-tests",
            deploymentTargets: .iOS("17.0"),
            sources: ["Tests/AppSnapshotTests/**"],
            dependencies: [
                .target(name: "App"),
                .external(name: "TuistSnapshotsTesting"),
            ]
        ),
    ],
    schemes: [
        .scheme(
            name: "AppSnapshots",
            buildAction: .buildAction(targets: [.target("App")]),
            testAction: .targets([.testableTarget(target: "AppSnapshotTests")])
        ),
    ]
)
```

Ejecución

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

Ejecuta `tuist install` para obtener el paquete.

## En CI, las imágenes que renderizaron los tests se suben después de la ejecución, y el comando falla si cambiaron y nadie aprobó los cambios. Las ejecuciones locales no suben nada, porque subirían cambios no confirmados. {#run}

Ejecuta el esquema con `tuist test`, siempre en el mismo simulador, porque un dispositivo diferente renderiza imágenes de un tamaño distinto:

```bash
tuist test AppSnapshots --device "iPhone 17"
```

En CI, las imágenes que los tests han renderizado se suben después de la ejecución, y el comando falla si han cambiado y nadie ha aprobado los cambios. Las ejecuciones locales no suben nada, porque subirían cambios no confirmados.

> [!TIP]
> Con los <.localized_link href="/guides/features/selective-testing">tests selectivos</.localized_link>, un target de snapshot tests solo se omite una vez que sus imágenes pasaron o fueron aprobadas, por lo que una reejecución no puede omitir un target cuyos cambios nadie revisó. Cuando una ejecución omite targets, las imágenes que no renderizó cuentan como omitidas, no como eliminadas.

<!-- @snippet: ./_previews-library -->
