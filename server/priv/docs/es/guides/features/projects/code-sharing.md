---
{
  "title": "Compartir código",
  "titleTemplate": ":title · Proyectos · Funcionalidades · Guías · Tuist",
  "description": "Aprende a compartir código entre archivos de manifiesto para reducir duplicaciones y garantizar la consistencia"
}
---
# Compartir código {#code-sharing}

Una de las incomodidades de Xcode cuando lo usamos con proyectos grandes es que no permite reutilizar elementos de los proyectos aparte de las configuraciones de compilación mediante archivos `.xcconfig`. Poder reutilizar definiciones de proyectos es útil por las siguientes razones:

- Facilita el **mantenimiento** porque los cambios se pueden aplicar en un solo lugar y todos los proyectos los reciben automáticamente.
- Permite definir **convenciones** a las que se pueden ajustar los nuevos proyectos.
- Los proyectos son más **consistentes** y, por lo tanto, la probabilidad de compilaciones rotas debido a inconsistencias es significativamente menor.
- Añadir nuevos proyectos se convierte en una tarea sencilla porque podemos reutilizar la lógica existente.

Reutilizar código entre archivos de manifiesto es posible en Tuist gracias al concepto de **helpers de descripción de proyectos**.

> [!TIP]
> **Un activo único de Tuist**
>
> Muchas organizaciones eligen Tuist porque ven en los helpers de descripción de proyectos una plataforma para que los equipos de plataforma codifiquen sus propias convenciones y creen su propio lenguaje para describir sus proyectos. Por ejemplo, los generadores de proyectos basados en YAML tienen que crear su propia solución de plantillas propietaria basada en YAML, o obligar a las organizaciones a basar sus herramientas en ellas.


## Helpers de descripción de proyectos {#project-description-helpers}

Los helpers de descripción de proyectos son archivos Swift que se compilan en un módulo, `ProjectDescriptionHelpers`, que los archivos de manifiesto pueden importar. El módulo se compila recopilando todos los archivos del directorio `Tuist/ProjectDescriptionHelpers`.

Puedes importarlos en tu archivo de manifiesto añadiendo una sentencia de importación en la parte superior del archivo:

```swift
// Project.swift
import ProjectDescription
import ProjectDescriptionHelpers
```

`ProjectDescriptionHelpers` está disponible en los siguientes manifiestos:
- `Project.swift`
- `Package.swift` (solo detrás del flag de compilación `#TUIST`)
- `Workspace.swift`

## Ejemplo {#example}

Los siguientes fragmentos contienen un ejemplo de cómo extendemos el modelo `Project` para añadir constructores estáticos y cómo los usamos desde un archivo `Project.swift`:

::: code-group
```swift [Tuist/Project+Templates.swift]
import ProjectDescription

extension Project {
  public static func featureFramework(name: String, dependencies: [TargetDependency] = []) -> Project {
    return Project(
        name: name,
        targets: [
            .target(
                name: name,
                destinations: .iOS,
                product: .framework,
                bundleId: "dev.tuist.\(name)",
                infoPlist: "\(name).plist",
                sources: ["Sources/\(name)/**"],
                resources: ["Resources/\(name)/**",],
                dependencies: dependencies
            ),
            .target(
                name: "\(name)Tests",
                destinations: .iOS,
                product: .unitTests,
                bundleId: "dev.tuist.\(name)Tests",
                infoPlist: "\(name)Tests.plist",
                sources: ["Sources/\(name)Tests/**"],
                resources: ["Resources/\(name)Tests/**",],
                dependencies: [.target(name: name)]
            )
        ]
    )
  }
}
```

```swift {2} [Project.swift]
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project.featureFramework(name: "MyFeature")
```
<!-- -->
:::

> [!TIP]
> **Una herramienta para establecer convenciones**
>
> Observa cómo a través de la función estamos definiendo convenciones sobre el nombre de los targets, el identificador de bundle y la estructura de carpetas.

