---
{
  "title": "Estructura de directorios",
  "titleTemplate": ":title · Proyectos · Funcionalidades · Guías · Tuist",
  "description": "Conoce la estructura de los proyectos de Tuist y cómo organizarlos."
}
---
# Estructura de directorios {#directory-structure}

Aunque los proyectos de Tuist se usan habitualmente para sustituir a los proyectos de Xcode, no se limitan a este caso de uso. Los proyectos de Tuist también se utilizan para generar otros tipos de proyectos, como paquetes SPM, plantillas, plugins y tareas. Este documento describe la estructura de los proyectos de Tuist y cómo organizarlos. En las siguientes secciones, veremos cómo definir plantillas, plugins y tareas.

## Proyectos estándar de Tuist {#standard-tuist-projects}

Los proyectos de Tuist son **el tipo de proyecto más común generado por Tuist.** Se utilizan para compilar apps, frameworks y librerías, entre otros. A diferencia de los proyectos de Xcode, los proyectos de Tuist se definen en Swift, lo que los hace más flexibles y fáciles de mantener. Los proyectos de Tuist también son más declarativos, lo que facilita su comprensión y razonamiento. La siguiente estructura muestra un proyecto típico de Tuist que genera un proyecto de Xcode:

```bash
Tuist.swift
Tuist/
  Package.swift
  ProjectDescriptionHelpers/
Projects/
  App/
    Project.swift
  Feature/
    Project.swift
Workspace.swift
```

- **Directorio Tuist:** Este directorio tiene dos propósitos. Primero, indica **dónde se encuentra la raíz del proyecto**. Esto permite construir rutas relativas a la raíz del proyecto y también ejecutar comandos de Tuist desde cualquier directorio dentro del proyecto. Segundo, es el contenedor de los siguientes archivos:
  - **ProjectDescriptionHelpers:** Este directorio contiene código Swift que se comparte en todos los archivos de manifiesto. Los archivos de manifiesto pueden `import ProjectDescriptionHelpers` para usar el código definido en este directorio. Compartir código es útil para evitar duplicaciones y garantizar la consistencia en los proyectos.
  - **Package.swift:** Este archivo contiene dependencias de Swift Package para que Tuist las integre usando proyectos y targets de Xcode (como [CocoaPods](https://cocoapods.org)) que son configurables y optimizables. Más información <.localized_link href="/guides/features/projects/dependencies">aquí</.localized_link>.

- **Directorio raíz**: El directorio raíz de tu proyecto que también contiene el directorio `Tuist`.
  - <.localized_link href="/guides/features/projects/manifests#tuistswift"><strong>Tuist.swift:</strong></.localized_link> Este archivo contiene la configuración de Tuist que se comparte en todos los proyectos, workspaces y entornos. Por ejemplo, se puede usar para desactivar la generación automática de schemes o para definir el deployment target de los proyectos.
  - <.localized_link href="/guides/features/projects/manifests#workspaceswift"><strong>Workspace.swift:</strong></.localized_link> Este manifiesto representa un workspace de Xcode. Se usa para agrupar otros proyectos y también puede añadir archivos y schemes adicionales.
  - <.localized_link href="/guides/features/projects/manifests#projectswift"><strong>Project.swift:</strong></.localized_link> Este manifiesto representa un proyecto de Xcode. Se usa para definir los targets que forman parte del proyecto y sus dependencias.

Al interactuar con el proyecto anterior, los comandos esperan encontrar un archivo `Workspace.swift` o `Project.swift` en el directorio de trabajo o en el directorio indicado mediante el flag `--path`. El manifiesto debe estar en un directorio o subdirectorio de un directorio que contenga un directorio `Tuist`, el cual representa la raíz del proyecto.

> [CONSEJO]
> Los workspaces de Xcode permitían dividir proyectos en múltiples proyectos de Xcode para reducir la probabilidad de conflictos de merge. Si para eso usabas los workspaces, no los necesitas en Tuist. Tuist autogenera un workspace que contiene un proyecto y los proyectos de sus dependencias.


## Swift Package <Badge type="warning" text="beta" /> {#swift-package-badge-typewarning-textbeta-}

Tuist también es compatible con proyectos de paquetes SPM. Si estás trabajando en un paquete SPM, no deberías necesitar actualizar nada. Tuist detecta automáticamente tu `Package.swift` raíz y todas las funcionalidades de Tuist funcionan como si fuera un manifiesto `Project.swift`.

Para empezar, ejecuta `tuist install` y `tuist generate` en tu paquete de SPM. Tu proyecto ahora debería tener los mismos esquemas y archivos que verías en la integración nativa de SPM en Xcode. Sin embargo, ahora también puedes ejecutar <.localized_link href="/guides/features/cache">`tuist cache`</.localized_link> y precompilar la mayoría de tus dependencias y módulos de SPM, lo que hace que las compilaciones posteriores sean extremadamente rápidas.
