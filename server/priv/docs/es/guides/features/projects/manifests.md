---
{
  "title": "Manifiestos",
  "titleTemplate": ":title · Proyectos · Funcionalidades · Guías · Tuist",
  "description": "Archivos de manifiesto que definen tus proyectos, workspaces y configuración de generación de Tuist."
}
---
# Manifiestos {#manifests}

Tuist usa archivos Swift como forma predeterminada para definir proyectos y workspaces, y configurar el proceso de generación. A estos archivos se les conoce como **archivos de manifiesto** en toda la documentación.

La decisión de usar Swift se inspiró en el [Swift Package Manager](https://www.swift.org/documentation/package-manager/), que también usa archivos Swift para definir paquetes. Gracias al uso de Swift, podemos aprovechar el compilador para validar la corrección del contenido y reutilizar código en distintos archivos de manifiesto, y a Xcode para ofrecer una experiencia de edición de primera clase gracias al resaltado de sintaxis, el autocompletado y la validación.

> [!NOTE]
> **Caché**
>
> Como los archivos de manifiesto son archivos Swift que deben compilarse, Tuist guarda en caché los resultados de la compilación para acelerar el proceso de análisis. Por lo tanto, notarás que la primera vez que ejecutes Tuist, la generación del proyecto puede tardar un poco más. Las ejecuciones posteriores serán más rápidas.


## Project.swift {#projectswift}

El [`Project.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/project) manifiesto declara un proyecto de Xcode. El proyecto se genera en el mismo directorio donde se encuentra el archivo de manifiesto, con el nombre indicado en la propiedad `name`.

```swift
// Project.swift
let project = Project(
    name: "App",
    targets: [
        // ....
    ]
)
```


> [!WARNING]
> **Variables raíz**
>
> La única variable que debe estar en la raíz del manifiesto es `let project = Project(...)`. Si necesitas reutilizar código en varias partes del manifiesto, puedes usar funciones de Swift.


## Workspace.swift {#workspaceswift}

Por defecto, Tuist genera un [Workspace de Xcode](https://developer.apple.com/documentation/xcode/projects-and-workspaces) que contiene el proyecto que se está generando y los proyectos de sus dependencias. Si por alguna razón quieres personalizar el workspace para añadir proyectos adicionales o incluir archivos y grupos, puedes hacerlo definiendo un [`Workspace.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/workspace) manifiesto.

```swift
// Workspace.swift
import ProjectDescription

let workspace = Workspace(
    name: "App-Workspace",
    projects: [
        "./App", // Path to directory containing the Project.swift file
    ]
)
```

> [!NOTE]
> Tuist resolverá el grafo de dependencias e incluirá los proyectos de las dependencias en el workspace. No necesitas incluirlos manualmente. Esto es necesario para que el sistema de compilación resuelva las dependencias correctamente.


### Proyecto múltiple o monoproyecto {#multi-or-monoproject}

Una pregunta que surge a menudo es si usar un solo proyecto o múltiples proyectos en un workspace. En un mundo sin Tuist, donde una configuración de monoproyecto provocaría conflictos frecuentes de Git, se recomienda el uso de workspaces. Sin embargo, como no recomendamos incluir los proyectos de Xcode generados por Tuist en el repositorio de Git, los conflictos de Git no son un problema. Por lo tanto, la decisión de usar un solo proyecto o múltiples proyectos en un workspace depende de ti.

En el proyecto Tuist nos decantamos por los monoproyectos porque el tiempo de generación en frío es más rápido (hay menos archivos de manifiesto que compilar) y aprovechamos los <.localized_link href="/guides/features/projects/code-sharing">helpers de descripción de proyectos</.localized_link> como unidad de encapsulación. Sin embargo, es posible que prefieras usar proyectos de Xcode como unidad de encapsulación para representar los distintos dominios de tu aplicación, lo cual se ajusta más a la estructura de proyectos recomendada por Xcode.

## Tuist.swift {#tuistswift}

Tuist ofrece <.localized_link href="/contributors/principles#default-to-conventions">valores predeterminados adecuados</.localized_link> para simplificar la configuración del proyecto. Sin embargo, puedes personalizar la configuración definiendo un [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) en la raíz del proyecto, el cual usa Tuist para determinar la raíz del proyecto.

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(generationOptions: .options(registryEnabled: true))
)
```
