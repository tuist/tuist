---
{
  "title": "Migrar un proyecto de Xcode",
  "titleTemplate": ":title · Migrar · Adopción · Proyectos · Funcionalidades · Guías · Tuist",
  "description": "Aprende a migrar un proyecto de Xcode a un proyecto de Tuist."
}
---
# Migrar un proyecto de Xcode {#migrate-an-xcode-project}

A menos que <.localized_link href="/guides/features/projects/adoption/new-project">crees un nuevo proyecto con Tuist</.localized_link>, en cuyo caso todo se configura automáticamente, tendrás que definir tus proyectos de Xcode usando las primitivas de Tuist. Lo tedioso que sea este proceso depende de lo complejos que sean tus proyectos.

Como probablemente sabes, los proyectos de Xcode pueden volverse desordenados y complejos con el tiempo: grupos que no coinciden con la estructura de directorios, archivos compartidos entre targets o referencias a archivos que no existen (por mencionar algunos). Toda esa complejidad acumulada dificulta que podamos ofrecer un comando que migre el proyecto de forma fiable.

Además, la migración manual es un ejercicio excelente para limpiar y simplificar tus proyectos. No solo los desarrolladores de tu proyecto te lo agradecerán, sino también Xcode, que será más rápido al procesarlos e indexarlos. Una vez que hayas adoptado Tuist por completo, se asegurará de que los proyectos se definan de forma consistente y se mantengan simples.

Con el objetivo de facilitar ese trabajo, te damos algunas pautas basadas en los comentarios que hemos recibido de los usuarios.

## Crear la estructura base del proyecto {#create-project-scaffold}

En primer lugar, crea una estructura base para tu proyecto con los siguientes archivos de Tuist:

::: code-group

```js [Tuist.swift]
import ProjectDescription

let tuist = Tuist()
```

```js [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyApp-Tuist",
    targets: [
        /** Targets will go here **/
    ]
)
```

```js [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        // Customize the product types for specific package product
        // Default is .staticFramework
        // productTypes: ["Alamofire": .framework,]
        productTypes: [:]
    )
#endif

let package = Package(
    name: "MyApp",
    dependencies: [
        // Add your own dependencies here:
        // .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
        // You can read more about dependencies here: https://tuist.dev/en/docs/guides/features/projects/dependencies
    ]
)
```
<!-- -->
:::

`Project.swift` es el archivo de manifiesto donde definirás tu proyecto, y `Package.swift` es el archivo de manifiesto donde definirás tus dependencias. El archivo `Tuist.swift` es donde puedes definir las opciones de Tuist a nivel de proyecto.

> [!TIP]
> **Nombre del proyecto con el sufijo -Tuist**
>
> Para evitar conflictos con el proyecto de Xcode existente, te recomendamos añadir el sufijo `-Tuist` al nombre del proyecto. Puedes quitarlo una vez que hayas migrado tu proyecto a Tuist por completo.


## Compilar y probar el proyecto de Tuist en CI {#build-and-test-the-tuist-project-in-ci}

Para asegurar que la migración de cada cambio es válida, te recomendamos extender tu integración continua para compilar y probar el proyecto generado por Tuist a partir de tu archivo de manifiesto:

```bash
tuist install
tuist generate
xcodebuild build {xcodebuild flags} # or tuist test
```

## Extraer las opciones de compilación del proyecto a archivos `.xcconfig` {#extract-the-project-build-settings-into-xcconfig-files}

Extrae las opciones de compilación del proyecto a un archivo `.xcconfig` para hacerlo más ligero y fácil de migrar. Puedes usar el siguiente comando para extraer las opciones de compilación del proyecto a un archivo `.xcconfig`:


```bash
mkdir -p xcconfigs/
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -x xcconfigs/MyApp-Project.xcconfig
```

Luego, actualiza tu archivo `Project.swift` para que apunte al archivo `.xcconfig` que acabas de crear:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    settings: .settings(configurations: [
        .debug(name: "Debug", xcconfig: "./xcconfigs/MyApp-Project.xcconfig"),
        .release(name: "Release", xcconfig: "./xcconfigs/MyApp-Project.xcconfig"),
    ]),
    targets: [
        /** Targets will go here **/
    ]
)
```

Después, extiende tu pipeline de integración continua para ejecutar el siguiente comando y asegurar que los cambios en las opciones de compilación se hagan directamente en los archivos `.xcconfig`:

```bash
tuist migration check-empty-settings -p Project.xcodeproj
```

## Extraer las dependencias de paquetes {#extract-package-dependencies}

Extrae todas las dependencias de tu proyecto en el archivo `Tuist/Package.swift`:

```swift
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        // Customize the product types for specific package product
        // Default is .staticFramework
        // productTypes: ["Alamofire": .framework,]
        productTypes: [:]
    )
#endif

let package = Package(
    name: "MyApp",
    dependencies: [
        // Add your own dependencies here:
        // .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
        // You can read more about dependencies here: https://tuist.dev/en/docs/guides/features/projects/dependencies
        .package(url: "https://github.com/onevcat/Kingfisher", .upToNextMajor(from: "7.12.0"))
    ]
)
```

> [!TIP]
> **Tipos de producto**
>
> Puedes sobrescribir el tipo de producto para un paquete específico añadiéndolo al diccionario `productTypes` en la estructura `PackageSettings`. Por defecto, Tuist asume que todos los paquetes son frameworks estáticos.


## Determinar el orden de migración {#determine-the-migration-order}

Te recomendamos migrar los targets desde el que tiene más dependencias hasta el que tiene menos. Puedes usar el siguiente comando para listar los targets de un proyecto, ordenados por el número de dependencias:

```bash
tuist migration list-targets -p Project.xcodeproj
```

Empieza a migrar los targets desde el principio de la lista, ya que son los que más se usan como dependencia.


## Migrar targets {#migrate-targets}

Migra los targets uno por uno. Te recomendamos crear un pull request para cada target para asegurar que los cambios se revisen y se prueben antes de integrarlos.

### Extraer las opciones de compilación del target a archivos `.xcconfig` {#extract-the-target-build-settings-into-xcconfig-files}

Como hiciste con las opciones de compilación del proyecto, extrae las opciones de compilación del target a un archivo `.xcconfig` para hacerlo más ligero y fácil de migrar. Puedes usar el siguiente comando para extraer las opciones de compilación del target a un archivo `.xcconfig`:

```bash
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -t TargetX -x xcconfigs/TargetX.xcconfig
```

### Definir el target en el archivo `Project.swift` {#define-the-target-in-the-projectswift-file}

Define el target en `Project.targets`:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    settings: .settings(configurations: [
        .debug(name: "Debug", xcconfig: "./xcconfigs/Project.xcconfig"),
        .release(name: "Release", xcconfig: "./xcconfigs/Project.xcconfig"),
    ]),
    targets: [
        .target(
            name: "TargetX",
            destinations: .iOS,
            product: .framework, // or .staticFramework, .staticLibrary...
            bundleId: "dev.tuist.targetX",
            sources: ["Sources/TargetX/**"],
            dependencies: [
                /** Dependencies go here **/
                /** .external(name: "Kingfisher") **/
                /** .target(name: "OtherProjectTarget") **/
            ],
            settings: .settings(configurations: [
                .debug(name: "Debug", xcconfig: "./xcconfigs/TargetX.xcconfig"),
                .release(name: "Release", xcconfig: "./xcconfigs/TargetX.xcconfig"),
            ])
        ),
    ]
)
```

> [!NOTE]
> **Targets de tests**
>
> Si el target tiene un target de tests asociado, también debes definirlo en el archivo `Project.swift` repitiendo los mismos pasos.


### Validar la migración del target {#validate-the-target-migration}

Ejecuta `tuist generate` seguido de `xcodebuild build` para asegurar que el proyecto compila, y `tuist test` para asegurar que los tests pasan. Además, puedes usar [xcdiff](https://github.com/bloomberg/xcdiff) para comparar el proyecto de Xcode generado con el existente y asegurarte de que los cambios sean correctos.

### Repetir {#repeat}

Repite el proceso hasta que todos los targets estén completamente migrados. Cuando termines, te recomendamos actualizar tus pipelines de CI y CD para compilar y probar el proyecto usando `tuist generate`, seguido de `xcodebuild build` y `tuist test`.

## Solución de problemas {#troubleshooting}

### Errores de compilación por archivos faltantes. {#compilation-errors-due-to-missing-files}

Si los archivos asociados a los targets de tu proyecto de Xcode no estaban todos contenidos en un directorio del sistema de archivos que represente al target, es posible que termines con un proyecto que no compila. Asegúrate de que la lista de archivos después de generar el proyecto con Tuist coincida con la lista de archivos del proyecto de Xcode, y aprovecha la oportunidad para alinear la estructura de archivos con la estructura de los targets.
