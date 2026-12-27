---
{
  "title": "Archivos sintetizados",
  "titleTemplate": ":title · Proyectos · Funcionalidades · Guías · Tuist",
  "description": "Aprende sobre los archivos sintetizados en los proyectos de Tuist."
}
---
# Archivos sintetizados {#synthesized-files}

Tuist puede generar archivos y código en el momento de la generación para facilitar la gestión y el trabajo con proyectos de Xcode. En esta página aprenderás sobre esta funcionalidad y cómo puedes usarla en tus proyectos.

## Recursos de los targets {#target-resources}

Los proyectos de Xcode permiten añadir recursos a los targets. Sin embargo, presentan algunos desafíos a los equipos, especialmente cuando se trabaja en un proyecto modular donde los archivos fuente y los recursos se mueven con frecuencia:

- **Acceso en tiempo de ejecución inconsistente**: El lugar donde terminan los recursos en el producto final y cómo se accede a ellos depende del producto del target. Por ejemplo, si tu target representa una aplicación, los recursos se copian en el bundle de la aplicación. Esto hace que el código que accede a los recursos asuma ciertas cosas sobre la estructura del bundle, lo cual no es ideal porque dificulta el razonamiento sobre el código y el movimiento de los recursos.
- **Productos que no admiten recursos**: Hay ciertos productos, como las bibliotecas estáticas, que no son bundles y, por lo tanto, no admiten recursos. Debido a esto, tienes que recurrir a un tipo de producto diferente, por ejemplo frameworks, lo que puede añadir cierta sobrecarga a tu proyecto o aplicación. Por ejemplo, los frameworks estáticos se enlazarán estáticamente al producto final y se requiere una fase de compilación para copiar solo los recursos en el producto final. O los frameworks dinámicos, donde Xcode copiará tanto el binario como los recursos en el producto final, pero aumentará el tiempo de inicio de tu aplicación porque el framework debe cargarse dinámicamente.
- **Propenso a errores en tiempo de ejecución**: Los recursos se identifican por su nombre y extensión (cadenas de texto). Por lo tanto, un error tipográfico en cualquiera de ellos provocará un error en tiempo de ejecución al intentar acceder al recurso. Esto no es ideal porque no se detecta en tiempo de compilación y puede provocar fallos en la versión de release.

Tuist resuelve los problemas anteriores **sintetizando una interfaz unificada para acceder a bundles y recursos** que abstrae los detalles de implementación.

> [!WARNING]
> **Recomendado**
>
> Aunque acceder a los recursos a través de la interfaz sintetizada por Tuist no es obligatorio, te lo recomendamos porque facilita el razonamiento sobre el código y el movimiento de los recursos.


## Recursos {#resources}

Tuist proporciona interfaces para declarar el contenido de archivos como `Info.plist` o entitlements en Swift.
Esto es útil para garantizar la consistencia entre targets y proyectos,
y aprovechar el compilador para detectar problemas en tiempo de compilación.
También puedes crear tus propias abstracciones para modelar el contenido y compartirlo entre targets y proyectos.

Cuando se genera tu proyecto,
Tuist sintetizará el contenido de esos archivos y los escribirá en el directorio `Derived` relativo al directorio que contiene el proyecto que los define.

> [!TIP]
> **Ignora el directorio Derived**
>
> Te recomendamos añadir el directorio `Derived` al archivo `.gitignore` de tu proyecto.


## Accessors del bundle {#bundle-accessors}

Tuist sintetiza una interfaz para acceder al bundle que contiene los recursos del target.

### Swift {#swift}

El target contendrá una extensión del tipo `Bundle` que expone el bundle:

```swift
let bundle = Bundle.module
```

### Objective-C {#objectivec}

En Objective-C, obtendrás una interfaz `{Target}Resources` para acceder al bundle:

```objc
NSBundle *bundle = [MyFeatureResources bundle];
```

> [!WARNING]
> **Limitación con los targets internos**
>
> Actualmente, Tuist no genera accessors de bundle de recursos para targets internos que contienen solo código fuente en Objective-C. Esta es una limitación conocida registrada en el [issue #6456](https://github.com/tuist/tuist/issues/6456).


> [!TIP]
> **Admitir recursos en bibliotecas a través de bundles**
>
> Si el producto de un target, por ejemplo una biblioteca, no admite recursos, Tuist incluirá los recursos en un target de tipo de producto `bundle` para asegurar que terminen en el producto final y que la interfaz apunte al bundle correcto. Estos bundles sintetizados se etiquetan automáticamente con `tuist:synthesized` y heredan todas las etiquetas de su target padre, lo que te permite referenciarlos en <.localized_link href="/guides/features/projects/metadata-tags#system-tags">perfiles de caché</.localized_link>.


## Métodos de acceso a recursos {#resource-accessors}

Los recursos se identifican por su nombre y extensión mediante cadenas. Esto no es lo ideal porque no se detecta en tiempo de compilación y puede provocar fallos en la versión de producción. Para evitarlo, Tuist integra [SwiftGen](https://github.com/SwiftGen/SwiftGen) en el proceso de generación del proyecto para sintetizar una interfaz que permita acceder a los recursos. Gracias a ello, puedes acceder a los recursos con total confianza, aprovechando el compilador para detectar cualquier problema.

Tuist incluye [plantillas](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator/Templates) para sintetizar métodos de acceso a los siguientes tipos de recursos de forma predeterminada:

| Tipo de recurso | Archivo sintetizado |
| --- | ---- |
| Imágenes y colores | `Assets+{Target}.swift` |
| Cadenas | `Strings+{Target}.swift` |
| Plists | `{NameOfPlist}.swift` |
| Fuentes | `Fonts+{Target}.swift` |
| Archivos | `Files+{Target}.swift` |

> Nota: Puedes desactivar la síntesis de métodos de acceso a recursos proyecto por proyecto pasando la opción `disableSynthesizedResourceAccessors` a las opciones del proyecto.

### Plantillas personalizadas {#custom-templates}

Si quieres proporcionar tus propias plantillas para sintetizar métodos de acceso a otros tipos de recursos,
que deben ser compatibles con [SwiftGen](https://github.com/SwiftGen/SwiftGen),
puedes crearlas en `Tuist/ResourceSynthesizers/{name}.stencil`,
donde el nombre es la versión en camelCase del recurso.

| Recurso | Nombre de la plantilla |
| --- | --- |
| strings | `Strings.stencil` |
| assets | `Assets.stencil` |
| plists | `Plists.stencil` |
| fonts | `Fonts.stencil` |
| coreData | `CoreData.stencil` |
| interfaceBuilder | `InterfaceBuilder.stencil` |
| json | `JSON.stencil` |
| yaml | `YAML.stencil` |
| files | `Files.stencil` |

Si quieres configurar la lista de tipos de recursos para los que se sintetizarán métodos de acceso,
puedes usar la propiedad `Project.resourceSynthesizers` pasando la lista de sintetizadores de recursos que quieres utilizar:

```swift
let project = Project(name: "App", resourceSynthesizers: [.strings(), .fonts()])
```

> [!NOTE]
> **Referencia**
>
> Puedes consultar [este ejemplo](https://github.com/tuist/tuist/tree/main/examples/xcode/generated_ios_app_with_templates) para ver un ejemplo de cómo usar plantillas personalizadas para sintetizar métodos de acceso a recursos.

