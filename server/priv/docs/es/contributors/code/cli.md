---
{
  "title": "CLI",
  "titleTemplate": ":title · Código · Colaboradores · Tuist",
  "description": "Contribuye al CLI de Tuist."
}
---
# CLI {#cli}

Fuente: [github.com/tuist/tuist/tree/main/Tuist](https://github.com/tuist/tuist/tree/main/Tuist) y [github.com/tuist/tuist/tree/main/cli](https://github.com/tuist/tuist/tree/main/cli)

## Para qué sirve {#what-it-is-for}

El CLI es el núcleo de Tuist. Gestiona la generación de proyectos, los flujos de automatización (test, run, graph e inspect) y proporciona la interfaz con el servidor de Tuist para funcionalidades como la autenticación, la caché, los análisis, Previews, Registry y los tests selectivos.

## Cómo contribuir {#how-to-contribute}

### Requisitos {#requirements}

- macOS 14.0+
- Xcode 26+

### Configuración local {#set-up-locally}

- Clona el repositorio: `git clone git@github.com:tuist/tuist.git`
- Instala Mise usando [su script de instalación oficial](https://mise.jdx.dev/getting-started.html) (no Homebrew) y ejecuta `mise install`
- Instala las dependencias de Tuist: `tuist install`
- Genera el espacio de trabajo: `tuist generate`

El proyecto generado se abre automáticamente. Si necesitas volver a abrirlo más tarde, ejecuta `open Tuist.xcworkspace`.

> [!NOTE]
> **`xed .`**
>
> Si intentas abrir el proyecto usando `xed .`, se abrirá el paquete, no el espacio de trabajo generado por Tuist. Usa `Tuist.xcworkspace`.


### Ejecutar Tuist {#run-tuist}

#### Desde Xcode {#from-xcode}

Edita el `tuist` scheme y establece argumentos como `generate --no-open`. Establece el directorio de trabajo en la raíz del proyecto (o usa `--path`).

> [!WARNING]
> **Compilación de ProjectDescription**
>
> La CLI depende de `ProjectDescription` que se haya compilado. Si falla al ejecutarse, compila el `Tuist-Workspace` scheme primero.


#### Desde la terminal {#from-the-terminal}

Primero genera el workspace:

```bash
tuist generate --no-open
```

Luego compila el `tuist` ejecutable con Xcode y ejecútalo desde DerivedData:

```bash
tuist_build_dir="$(xcodebuild -workspace Tuist.xcworkspace -scheme tuist -configuration Debug -destination 'platform=macOS' -showBuildSettings | awk -F' = ' '/BUILT_PRODUCTS_DIR/{print $2; exit}')"

"$tuist_build_dir/tuist" generate --path /path/to/project --no-open
```

O mediante Swift Package Manager:

```bash
swift build --product ProjectDescription
swift run tuist generate --path /path/to/project --no-open
```
