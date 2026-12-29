---
{
  "title": "Migrar un Swift Package",
  "titleTemplate": ":title · Migrar · Adopción · Proyectos · Funcionalidades · Guías · Tuist",
  "description": "Migra de la gestión de proyectos con Swift Package Manager a Tuist."
}
---
# Migrar un Swift Package {#migrate-a-swift-package}

Swift Package Manager surgió como un gestor de dependencias para código Swift que, sin querer, terminó resolviendo el problema de gestionar proyectos y soportar otros lenguajes de programación como Objective-C. Como la herramienta se diseñó con otro propósito en mente, puede resultar complicado usarla para gestionar proyectos a gran escala, ya que carece de la flexibilidad, el rendimiento y la potencia que ofrece Tuist. Esto queda bien reflejado en el [Scaling iOS at Bumble](https://medium.com/bumble-tech/scaling-ios-at-bumble-239e0fa009f2) artículo, que incluye la siguiente tabla comparando el rendimiento de Swift Package Manager y los proyectos nativos de Xcode:

<img style="max-width: 400px;" alt="A table that compares the regression in performance when using SPM over native Xcode projects" src="/images/guides/start/migrate/performance-table.webp">

A menudo nos encontramos con desarrolladores y organizaciones que cuestionan la necesidad de Tuist considerando que Swift Package Manager puede asumir un rol similar en la gestión de proyectos. Algunos se aventuran a migrar solo para darse cuenta más tarde de que su experiencia de desarrollador ha empeorado significativamente. Por ejemplo, renombrar un archivo puede tardar hasta 15 segundos en reindexarse. ¡15 segundos!

**No está claro si Apple convertirá Swift Package Manager en un gestor de proyectos diseñado para escalar.** Sin embargo, no vemos ninguna señal de que esto vaya a ocurrir. De hecho, estamos viendo todo lo contrario. Están tomando decisiones inspiradas en Xcode, como lograr comodidad mediante configuraciones implícitas, lo que <.localized_link href="/guides/features/projects/cost-of-convenience">como quizás sepas,</.localized_link> es fuente de complicaciones a gran escala. Creemos que Apple tendría que volver a los principios básicos y replantearse algunas decisiones que tenían sentido como gestor de dependencias, pero no como gestor de proyectos, como por ejemplo el uso de un lenguaje compilado como interfaz para definir proyectos.

> [!TIP]
> **SwiftPM solo como gestor de dependencias**
>
> Tuist trata a Swift Package Manager como un gestor de dependencias, y es uno excelente. Lo usamos para resolver dependencias y compilarlas. No lo usamos para definir proyectos porque no está diseñado para ello. Para una comparación directa, consulta [Swift Package Manager vs Tuist](https://tuist.dev/compare/swift-package-manager).


## Migrar de Swift Package Manager a Tuist {#migrating-from-swift-package-manager-to-tuist}

Las similitudes entre Swift Package Manager y Tuist hacen que el proceso de migración sea sencillo. La principal diferencia es que definirás tus proyectos usando el DSL de Tuist en lugar de `Package.swift`.

Primero, crea un archivo `Project.swift` junto a tu archivo `Package.swift`. El archivo `Project.swift` contendrá la definición de tu proyecto. Aquí tienes un ejemplo de un archivo `Project.swift` que define un proyecto con un solo target:

```swift
import ProjectDescription

let project = Project(
    name: "App",
    targets: [
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.App",
            sources: ["Sources/**/*.swift"]*
        ),
    ]
)
```

Algunas cosas a tener en cuenta:

- **ProjectDescription**: En lugar de usar `PackageDescription`, usarás `ProjectDescription`.
- **Project:** En lugar de exportar una instancia de `package`, exportarás una instancia de `project`.
- **Lenguaje de Xcode:** Las primitivas que usas para definir tu proyecto imitan el lenguaje de Xcode, por lo que encontrarás schemes, targets y fases de compilación, entre otros.

Luego crea un archivo `Tuist.swift` con el siguiente contenido:

```swift
import ProjectDescription

let tuist = Tuist()
```

El archivo `Tuist.swift` contiene la configuración de tu proyecto y su ruta sirve como referencia para determinar su raíz. Puedes consultar el documento de <.localized_link href="/guides/features/projects/directory-structure">estructura de directorios</.localized_link> para saber más sobre la estructura de los proyectos de Tuist.

## Editar el proyecto {#editing-the-project}

Puedes usar <.localized_link href="/guides/features/projects/editing">`tuist edit`</.localized_link> para editar el proyecto en Xcode. El comando generará un proyecto de Xcode que podrás abrir y en el que podrás empezar a trabajar.

```bash
tuist edit
```

Dependiendo del tamaño del proyecto, podrías considerar hacerlo de una vez o de forma incremental. Recomendamos empezar con un proyecto pequeño para familiarizarte con el DSL y el flujo de trabajo. Nuestro consejo es empezar siempre por el target del que más dependen y subir hasta el target de nivel superior.
