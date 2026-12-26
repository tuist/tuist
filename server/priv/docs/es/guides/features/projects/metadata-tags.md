---
{
  "title": "Etiquetas de metadatos",
  "titleTemplate": ":title · Proyectos · Funcionalidades · Guías · Tuist",
  "description": "Aprende a usar las etiquetas de metadatos de los targets para organizar y centrarte en partes específicas de tu proyecto"
}
---
# Etiquetas de metadatos {#metadata-tags}

A medida que los proyectos crecen en tamaño y complejidad, trabajar con todo el código base a la vez puede volverse ineficiente. Tuist ofrece **etiquetas de metadatos** como una forma de organizar los targets en grupos lógicos y centrarte en partes específicas de tu proyecto durante el desarrollo.

## ¿Qué son las etiquetas de metadatos? {#what-are-metadata-tags}

Las etiquetas de metadatos son cadenas de texto que puedes asignar a los targets en tu proyecto. Sirven como marcadores que te permiten:

- **Agrupar targets relacionados** - Etiquetar targets que pertenecen a la misma funcionalidad, equipo o capa arquitectónica
- **Centrar tu espacio de trabajo** - Generar proyectos que incluyan solo targets con etiquetas específicas
- **Optimizar tu flujo de trabajo** - Trabajar en funcionalidades específicas sin cargar partes no relacionadas de tu código base
- **Seleccionar targets para mantener como fuentes** - Elegir qué grupo de targets te gustaría mantener como fuentes al usar la caché

Las etiquetas se definen usando la propiedad `metadata` en los targets y se almacenan como un array de cadenas.

## Definir etiquetas de metadatos {#defining-metadata-tags}

Puedes añadir etiquetas a cualquier target en el manifiesto de tu proyecto:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "Authentication",
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.authentication",
            sources: ["Sources/**"],
            metadata: .metadata(tags: ["feature:auth", "team:identity"])
        ),
        .target(
            name: "Payment",
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.payment",
            sources: ["Sources/**"],
            metadata: .metadata(tags: ["feature:payment", "team:commerce"])
        ),
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "com.example.app",
            sources: ["Sources/**"],
            dependencies: [
                .target(name: "Authentication"),
                .target(name: "Payment")
            ]
        )
    ]
)
```

## Centrarte en targets etiquetados {#focusing-on-tagged-targets}

Una vez que hayas etiquetado tus targets, puedes usar el comando `tuist generate` para crear un proyecto centrado que incluya solo targets específicos:

### Centrar por etiqueta

Usa el prefijo `tag:` para generar un proyecto con todos los targets que coincidan con una etiqueta específica:

```bash
# Generate project with all authentication-related targets
tuist generate tag:feature:auth

# Generate project with all targets owned by the identity team
tuist generate tag:team:identity
```

### Centrar por nombre

También puedes centrarte en targets específicos por nombre:

```bash
# Generate project with the Authentication target
tuist generate Authentication
```

### Cómo funciona el enfoque

Cuando te centras en targets:

1. **Targets incluidos** - Los targets que coinciden con tu consulta se incluyen en el proyecto generado
2. **Dependencias** - Todas las dependencias de los targets enfocados se incluyen automáticamente
3. **Targets de tests** - Se incluyen los targets de tests para los targets enfocados
4. **Exclusión** - Todos los demás targets se excluyen del espacio de trabajo

Esto significa que obtienes un espacio de trabajo más pequeño y manejable que contiene solo lo que necesitas para trabajar en tu funcionalidad.

## Convenciones de nombres para etiquetas {#tag-naming-conventions}

Aunque puedes usar cualquier cadena como etiqueta, seguir una convención de nombres coherente ayuda a mantener tus etiquetas organizadas:

```swift
// Organize by feature
metadata: .metadata(tags: ["feature:authentication", "feature:payment"])

// Organize by team ownership
metadata: .metadata(tags: ["team:identity", "team:commerce"])

// Organize by architectural layer
metadata: .metadata(tags: ["layer:ui", "layer:business", "layer:data"])

// Organize by platform
metadata: .metadata(tags: ["platform:ios", "platform:macos"])

// Combine multiple dimensions
metadata: .metadata(tags: ["feature:auth", "team:identity", "layer:ui"])
```

Usar prefijos como `feature:`, `team:` o `layer:` facilita entender el propósito de cada etiqueta y evitar conflictos de nombres.

## Etiquetas del sistema {#system-tags}

Tuist usa el prefijo `tuist:` para los tags gestionados por el sistema. Tuist aplica estos tags automáticamente y se pueden usar en los perfiles de caché para dirigirse a tipos específicos de contenido generado.

### Tags de sistema disponibles

| Tag | Descripción |
| --- | --- |
| `tuist:synthesized` | Se aplica a los targets de bundle sintetizados que Tuist crea para el manejo de recursos en bibliotecas estáticas y frameworks estáticos. Estos bundles existen por razones históricas para proporcionar APIs de acceso a recursos. |

### Uso de tags de sistema con perfiles de caché

Puedes usar tags de sistema en los perfiles de caché para incluir o excluir targets sintetizados:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        cacheOptions: .options(
            profiles: .profiles(
                [
                    "development": .profile(
                        .onlyExternal,
                        and: ["tag:tuist:synthesized"]  // Also cache synthesized bundles
                    )
                ],
                default: .onlyExternal
            )
        )
    )
)
```

> [!TIP]
> **Los bundles sintetizados heredan los tags del padre**
>
> Los targets de bundle sintetizados heredan todos los tags de su target padre, además de recibir el tag `tuist:synthesized`. Esto significa que si etiquetas una biblioteca estática con `feature:auth`, su bundle de recursos sintetizado tendrá tanto el tag `feature:auth` como el `tuist:synthesized`.


## Uso de tags con los helpers de descripción del proyecto {#using-tags-with-helpers}

Puedes aprovechar los <.localized_link href="/guides/features/projects/code-sharing">helpers de descripción del proyecto</.localized_link> para estandarizar cómo se aplican los tags en todo tu proyecto:

```swift
// Tuist/ProjectDescriptionHelpers/Project+Templates.swift
import ProjectDescription

extension Target {
    public static func feature(
        name: String,
        team: String,
        dependencies: [TargetDependency] = []
    ) -> Target {
        .target(
            name: name,
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.\(name.lowercased())",
            sources: ["Sources/**"],
            dependencies: dependencies,
            metadata: .metadata(tags: [
                "feature:\(name.lowercased())",
                "team:\(team.lowercased())"
            ])
        )
    }
}
```

Luego úsalo en tus manifests:

```swift
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(
    name: "Features",
    targets: [
        .feature(name: "Authentication", team: "Identity"),
        .feature(name: "Payment", team: "Commerce"),
    ]
)
```

## Beneficios de usar tags de metadatos {#benefits}

### Mejora de la experiencia de desarrollo

Al centrarte en partes específicas de tu proyecto, puedes:

- **Reducir el tamaño del proyecto de Xcode** - Trabajar con proyectos más pequeños que son más rápidos de abrir y navegar
- **Acelerar las compilaciones** - Compilar solo lo que necesitas para tu trabajo actual
- **Mejorar el enfoque** - Evitar distracciones de código no relacionado
- **Optimizar la indexación** - Xcode indexa menos código, lo que hace que el autocompletado sea más rápido

### Mejor organización del proyecto

Los tags ofrecen una forma flexible de organizar tu base de código:

- **Múltiples dimensiones** - Etiqueta targets por funcionalidad, equipo, capa, plataforma o cualquier otra dimensión
- **Sin cambios estructurales** - Añade estructura organizativa sin cambiar el diseño de directorios
- **Aspectos transversales** - Un único target puede pertenecer a múltiples grupos lógicos

### Integración con la caché

Los tags de metadatos funcionan a la perfección con las <.localized_link href="/guides/features/cache">funcionalidades de caché de Tuist</.localized_link>:

```bash
# Cache all targets
tuist cache

# Focus on targets with a specific tag and use cached dependencies
tuist generate tag:feature:payment
```

## Mejores prácticas {#best-practices}

1. **Empieza por lo simple** - Comienza con una única dimensión de tags (por ejemplo, funcionalidades) y expándela según sea necesario
2. **Mantén la coherencia** - Usa las mismas convenciones de nombres en todos tus manifests
3. **Documenta tus tags** - Mantén una lista de las etiquetas disponibles y sus significados en la documentación de tu proyecto
4. **Usa los helpers** - Aprovecha los helpers de descripción del proyecto para estandarizar la aplicación de etiquetas
5. **Revisa periódicamente** - A medida que tu proyecto evoluciona, revisa y actualiza tu estrategia de etiquetado

## Funcionalidades relacionadas {#related-features}

- <.localized_link href="/guides/features/projects/code-sharing">Compartir código</.localized_link> - Usa los helpers de descripción del proyecto para estandarizar el uso de etiquetas
- <.localized_link href="/guides/features/cache">Caché</.localized_link> - Combina las etiquetas con la caché para optimizar el rendimiento de compilación
- <.localized_link href="/guides/features/selective-testing">Tests selectivos</.localized_link> - Ejecuta tests solo para los targets modificados
