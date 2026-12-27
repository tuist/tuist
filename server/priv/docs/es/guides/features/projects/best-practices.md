---
{
  "title": "Prácticas recomendadas",
  "titleTemplate": ":title · Proyectos · Funcionalidades · Guías · Tuist",
  "description": "Conoce las prácticas recomendadas para trabajar con proyectos generados por Tuist."
}
---
# Prácticas recomendadas {#best-practices}

A lo largo de los años trabajando con distintos equipos y proyectos, hemos identificado un conjunto de prácticas recomendadas que sugerimos seguir al trabajar con proyectos de Tuist y Xcode. Estas prácticas no son obligatorias, pero pueden ayudarte a estructurar tus proyectos de forma que sean más fáciles de mantener y escalar.

## Xcode {#xcode}

### Patrones desaconsejados {#discouraged-patterns}

#### Configuraciones para modelar entornos remotos {#configurations-to-model-remote-environments}

Muchas organizaciones utilizan configuraciones de compilación para modelar distintos entornos remotos (por ejemplo, `Debug-Production` o `Release-Canary`), pero este enfoque tiene algunas desventajas:

- **Inconsistencias:** Si hay inconsistencias de configuración en todo el grafo, el sistema de compilación podría terminar usando la configuración incorrecta para algunos targets.
- **Complejidad:** Los proyectos pueden terminar con una larga lista de configuraciones locales y entornos remotos que son difíciles de entender y mantener.

Las configuraciones de compilación se diseñaron para agrupar distintos ajustes de compilación, y los proyectos rara vez necesitan más que `Debug` y `Release`. La necesidad de modelar diferentes entornos se puede lograr de otra manera:

- **En compilaciones de Debug:** Puedes incluir en la app todas las configuraciones que deberían ser accesibles en desarrollo (por ejemplo, endpoints) y cambiarlas en tiempo de ejecución. El cambio puede realizarse usando variables de entorno de lanzamiento del scheme o con una interfaz dentro de la app.
- **En compilaciones de Release:** En el caso de una release, puedes incluir únicamente la configuración a la que está vinculada la compilación de release, y no incluir la lógica de tiempo de ejecución para cambiar de configuración mediante directivas del compilador.

> [!NOTE]
> **Configuraciones no estándar**
>
> Aunque Tuist admite configuraciones no estándar y facilita su gestión en comparación con los proyectos nativos de Xcode, recibirás advertencias si las configuraciones no son consistentes en todo el grafo de dependencias. Esto ayuda a garantizar la fiabilidad de la compilación y previene problemas relacionados con la configuración.


## Proyectos generados

### Las carpetas compilables

Tuist 4.62.0 añadió soporte para **carpetas compilables** (los grupos sincronizados de Xcode), una funcionalidad introducida en Xcode 16 para reducir los conflictos de fusión.

Aunque los patrones de comodines de Tuist (por ejemplo, `Sources/**/*.swift`) ya eliminan los conflictos de fusión en los proyectos generados, las carpetas compilables ofrecen ventajas adicionales:

- **Sincronización automática**: La estructura de tu proyecto se mantiene sincronizada con el sistema de archivos, por lo que no es necesario regenerarlo al añadir o eliminar archivos
- **Flujos de trabajo compatibles con IA**: Los asistentes de código y los agentes pueden modificar tu base de código sin desencadenar la regeneración del proyecto
- **Configuración más sencilla**: Define rutas de carpetas en lugar de gestionar listas explícitas de archivos

Recomendamos adoptar carpetas compilables en lugar de los atributos tradicionales `Target.sources` y `Target.resources` para una experiencia de desarrollo más ágil.

::: code-group

```swift [With buildable folders]
let target: Target = .target(
  name: "App",
  destinations: .iOS,
  product: .app,
  bundleId: "dev.tuist.App",
  buildableFolders: ["App/Sources", "App/Resources"]
)
```

```swift [Without buildable folders]
let target: Target = .target(
  name: "App",
  destinations: .iOS,
  product: .app,
  bundleId: "dev.tuist.App",
  sources: ["App/Sources/**"],
  resources: ["App/Resources/**"]
)
```
<!-- -->
:::

### Dependencias

#### Forzar versiones resueltas en CI

Al instalar dependencias de Swift Package Manager en CI, recomendamos usar el flag `--force-resolved-versions` para garantizar compilaciones deterministas:

```bash
tuist install --force-resolved-versions
```

Este flag garantiza que las dependencias se resuelvan usando las versiones exactas fijadas en `Package.resolved`, eliminando los problemas causados por la falta de determinismo en la resolución de dependencias. Esto es especialmente importante en CI, donde las compilaciones reproducibles son críticas.

#### Instalación de dependencias en caché en GitHub Actions {#dependency-cache-volumes}

Para proyectos generados, usa [tuist/install](https://github.com/tuist/install) para instalar las dependencias fijadas en `Package.resolved` y guardarlas en caché entre ejecuciones. Usa automáticamente <.localized_link href="/guides/features/runners/cache-volumes">volúmenes de caché</.localized_link> en los runners de Tuist y la caché de GitHub en otros runners.

```yaml
name: Generate project
on:
  push:
    branches: [main]
  pull_request:

permissions:
  contents: read

jobs:
  generate:
    runs-on: tuist-macos
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v4
      - uses: tuist/install@v1
      - run: tuist generate --no-open
```

Para un proyecto en un subdirectorio, pasa su ruta relativa al checkout:

```yaml
- uses: tuist/install@v1
  with:
    path: apps/ios
```

Consulta la [referencia de la acción](https://github.com/tuist/install#usage) para ver opciones adicionales.

### Programación con agentes y worktrees {#agentic-coding-and-worktrees}

Los agentes de programación y los colaboradores humanos trabajan cada vez más en paralelo: un desarrollador mantiene un worktree abierto para la funcionalidad que está revisando, mientras uno o más agentes iteran en sus propias ramas en worktrees hermanos. Algunas decisiones en el proyecto hacen que esto sea mucho más fluido.

#### Usa carpetas compilables para las ediciones de los agentes {#worktrees-buildable-folders}

Cuando un agente añade o elimina archivos, cualquier cosa que dependa de una lista de archivos en `Project.swift` requiere ejecutar `tuist generate` antes de que el proyecto se pueda compilar de nuevo. [Las carpetas compilables](#buildable-folders) delegan esa responsabilidad en los grupos sincronizados de Xcode, por lo que las ediciones en el árbol de archivos ya no desencadenan una regeneración.

Combina esto con la <.localized_link href="/guides/features/agentic-coding/skills">habilidad</.localized_link> `generated-projects`, que enseña a los agentes el flujo de trabajo diario de un proyecto de Tuist.

#### No aísles la caché por worktree {#worktrees-shared-cache}

Tuist sigue la <.localized_link href="/cli/directories">especificación de directorios base XDG</.localized_link>, por lo que, por defecto, cada worktree en la misma máquina comparte `~/.cache/tuist` y `~/.local/state/tuist`. Esto es justo lo que necesitas: los helpers compilados en un worktree, los plugins descargados en otro y los binarios de la caché de módulos extraídos por un tercero son todos reutilizables.

Las invocaciones concurrentes de `tuist` en distintos worktrees se pueden ejecutar en paralelo de forma segura. Evita apuntar `TUIST_XDG_CACHE_HOME` a una ruta local del worktree a menos que necesites específicamente aislamiento; hacerlo obliga a cada worktree a volver a preparar los helpers, plugins y binarios.

#### Mantén el directorio scratch de SwiftPM por worktree {#worktrees-swiftpm-scratch}

Swift Package Manager tiene sus propios controles de rutas. `--scratch-path` es un estado de trabajo mutable y su valor por defecto es `.build`, mientras que `--cache-path` es el directorio de caché compartido. Estas dos rutas no deben tratarse igual cuando hay varios worktrees activos.

El comportamiento por defecto de `tuist install` en Tuist ya mantiene el directorio scratch de SwiftPM bajo el directorio del paquete, por lo que cada worktree obtiene su propio `.build`. Mantén ese aislamiento. Un único directorio scratch compartido de SwiftPM puede mezclar checkouts, archivos intermedios de compilación, plugins, macros y archivos de bloqueo de ramas no relacionadas.

Si pasas argumentos de SwiftPM a través de `tuist install -- ...` o mediante `installOptions` en `Tuist.swift`, comparte `--cache-path` cuando quieras descargas de dependencias más rápidas, pero deja `--scratch-path` sin configurar o apúntalo a un directorio local del worktree:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        installOptions: .options(
            passthroughSwiftPackageManagerArguments: [
                "--cache-path",
                "/Users/Shared/swiftpm/cache/xcode-16-macos",
            ]
        )
    )
)
```

Usa un wrapper o una variable de entorno de CI para la ruta de la caché si necesita variar según Xcode, el toolchain de Swift o la plataforma. Evita hacer commit de un `--scratch-path` compartido en el repositorio.

Si el estado de las dependencias parece corrupto en un solo worktree, elimina el directorio `.build` de ese worktree y ejecuta `tuist install` de nuevo. Si la caché compartida de SwiftPM en sí parece sospechosa en varios worktrees, usa `swift package purge-cache` antes de volver a instalar las dependencias.

#### Apóyate en la caché de módulos {#worktrees-module-cache}

La <.localized_link href="/guides/features/cache/module-cache">caché de módulos</.localized_link> es lo que hace que los worktrees paralelos sean viables. Como Tuist calcula un <.localized_link href="/guides/features/projects/hashing">hash</.localized_link> determinista para cada target, dos worktrees que apunten a ramas que comparten la mayor parte de su historial reutilizarán los mismos binarios. Ejecuta `tuist cache` en cada commit a `main` desde el CI; localmente, `tuist generate` en cada worktree extrae de la caché todo lo que puede y solo compila lo que tu rama ha cambiado realmente.

Si un worktree recurre a compilaciones desde el código fuente cuando esperabas un acierto de caché, sigue los <.localized_link href="/guides/features/projects/hashing#debugging">pasos de depuración del hashing</.localized_link>; los hashes no deterministas (normalmente causados por rutas absolutas en el proyecto) son la causa más común y se hacen muy evidentes al comparar dos worktrees.

#### Acelera la resolución de Swift Packages con el Registry {#worktrees-registry}

Cada worktree resuelve los Swift packages de forma independiente. En un proyecto con un grafo de dependencias grande, esto se acumula rápidamente. Cambiar al <.localized_link href="/guides/features/package-registries/swift">Tuist Registry</.localized_link> evita volver a clonar los historiales de Git y reduce la resolución de minutos a segundos.

#### Da a los agentes acceso a los análisis del proyecto {#worktrees-mcp}

Una vez que las compilaciones y los tests se están ejecutando en múltiples worktrees, lo más útil que puede hacer un agente es razonar sobre *qué* de esas ejecuciones ha sufrido una regresión, qué tests son inestables o cómo ha cambiado el tamaño del paquete. Tuist expone esos datos a través del <.localized_link href="/guides/features/agentic-coding/mcp">servidor MCP</.localized_link> y el <.localized_link href="/guides/features/agentic-coding/skills">Skills</.localized_link> . Elige uno por flujo de trabajo y úsalo de forma consistente; mezclar ambos para la misma tarea suele provocar un comportamiento inconsistente en el agente.

## Relacionado {#related}

Lee [cómo Monzo mantiene la coherencia en un proyecto modular en crecimiento con Tuist](https://tuist.dev/customers/monzo) para conocer la experiencia de un equipo aplicando proyectos generados a gran escala.
