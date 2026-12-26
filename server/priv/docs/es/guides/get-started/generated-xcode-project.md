---
{
  "title": "Proyecto de Xcode generado",
  "titleTemplate": ":title · Primeros pasos · Guías · Tuist",
  "description": "Comprime un proyecto modular de Xcode en Swift declarativo y desbloquea la caché de módulos, los tests selectivos, un registro de paquetes y análisis de compilaciones y tests basados en el grafo."
}
---
# Proyecto de Xcode generado {#generated-xcode-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/generated-xcode-project
```

:::

Sigue esta ruta cuando quieras que Tuist describa y genere tu proyecto de Xcode a partir de manifiestos de Swift. Un proyecto generado comprime la complejidad de un proyecto modular de Xcode en una descripción concisa y declarativa del grafo. También es un requisito estricto para la caché de módulos y los tests selectivos.

Cada sección a continuación comienza explicando lo que falta hoy en día y luego te guía a través de la funcionalidad que cubre esa carencia.

## Requisitos previos

- macOS con Xcode instalado.
- La <.localized_link href="/guides/install-tuist">interfaz de línea de comandos de Tuist</.localized_link>.

## Crear el proyecto

Para una configuración dirigida por agentes, sigue la <.localized_link href="/guides/get-started#account-and-project">creación de cuenta y proyecto MCP</.localized_link> con `build_system: "xcode"`; `generated-xcode` es una opción de estructura inicial de la CLI, no un valor del sistema de compilación de MCP. En un Mac, crea la estructura inicial del proyecto local por separado en un directorio vacío:

```bash
tuist init --build-system generated-xcode --name MyApp --platform ios --no-server
```

Establece el `account/project` devuelto como `fullHandle` en el `Tuist.swift` generado, conservando `project: .tuist()` y las demás opciones. Configura allí `url` para un servidor de Tuist diferente. Proporciona un `TUIST_TOKEN` autorizado o una identidad de carga de trabajo compatible para la autenticación nativa de compilación; la autenticación MCP no inicia sesión en la CLI. Continúa con `tuist generate --no-open` y los comandos de compilación y tests del repositorio. macOS y la CLI de Tuist siguen siendo necesarios, pero no es necesario iniciar sesión en el navegador cuando hay credenciales de compilación disponibles.

Para una configuración interactiva:

La forma más rápida de verlo en funcionamiento es con un proyecto nuevo. En un directorio vacío, ejecuta `tuist init` y elige **Crear un proyecto generado**, elige la plataforma, confirma el nombre, luego autentícate y elige la cuenta que debe ser propietaria del proyecto.

```bash
mkdir MyApp && cd MyApp
tuist init
```

Si eliges el aprovisionamiento mediante la CLI en lugar de MCP, autentica la CLI primero y luego usa el modo no interactivo:

```bash
tuist init --build-system generated-xcode --name MyApp --platform ios --account <account>
```

Cuando init termine, ejecuta `tuist generate`. Tuist escribe un `.xcworkspace` junto a tus manifiestos y lo abre en Xcode. Compila y ejecuta el target. Deberías ver cómo se lanza la app de ejemplo en el simulador.

Ese es el estado de "conectado + generando". Todo lo que sigue es opcional e independiente.

Si estás migrando una app existente, conéctala primero con la [guía de migración de proyectos de Xcode](https://tuist.dev/en/docs/guides/features/projects/adoption/migrate/xcode-project), luego vuelve y continúa con las secciones que se ajusten a tu caso.

## Generación de proyectos

Un `.xcodeproj` agrupa la estructura de tu app en XML: las referencias a archivos, las fases de compilación, las dependencias de targets, los esquemas y las configuraciones de compilación viven en el mismo árbol, sin ninguna primitiva para razonar sobre el grafo como un grafo. A medida que el proyecto crece, esa estructura es más difícil de mantener en la cabeza, y Xcode no tiene un identificador estable para que las herramientas calculen su hash y omitan trabajo cuando nada ha cambiado.

Los proyectos generados comprimen el grafo en Swift declarativo. `Project.swift` describe targets, dependencias y recursos directamente, y Tuist mantiene un modelo estable del grafo detrás de él. Ese modelo es lo que desbloquea las secciones siguientes: la caché de módulos calcula su hash para reutilizar binarios, y los tests selectivos calculan su hash para omitir tests cuyas entradas no han cambiado.

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "MyApp",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.MyApp",
            sources: ["MyApp/Sources/**"],
            dependencies: []
        )
    ]
)
```

Cada `tuist generate` produce un workspace determinista a partir de los manifiestos. Añade `.xcodeproj` y `.xcworkspace` a `.gitignore`.

## Caché de módulos

Compilar un proyecto modular de Xcode desde cero es un coste por máquina. Cada compañero de equipo y cada runner de CI produce su propia copia de los mismos archivos objeto. La caché de compilación de Xcode acorta el ciclo interno, pero no elimina la compilación por máquina de cada target, y no puede reemplazar un framework completo con un binario precompilado.

La caché de módulos sí lo hace. Compila cada dependencia cacheable de tu grafo una sola vez (frameworks, librerías, bundles), almacena los binarios resultantes contra un hash de las entradas del target, y sustituye el target por su binario en las siguientes generaciones. Los módulos que no han cambiado dejan de compilarse:

```bash
tuist cache
```

La primera ejecución lo compila todo y sube los binarios a tu cuenta. En el siguiente `tuist generate`, las dependencias que no han cambiado se sustituyen por sus binarios en caché y Xcode enlaza contra `.xcframework`s en lugar de compilar desde el código fuente.

## Tests selectivos

`xcodebuild test` no sabe a qué tests afecta un cambio, por lo que la CI ejecuta toda la suite en cada push. A medida que la suite crece, la diferencia entre lo que realmente necesita ejecutarse y lo que se ejecuta pasa de minutos a decenas de minutos.

Los tests selectivos ejecutan solo los tests afectados por los cambios desde la última ejecución de tests exitosa, utilizando el grafo del proyecto y el mismo algoritmo de hash en el que se basa la caché de módulos:

```bash
tuist test
```

El primer `tuist test` lo ejecuta todo y persiste los hashes por target. Las ejecuciones posteriores omiten los targets cuyas entradas no han cambiado. Mueve `tuist test` a la CI en lugar de `xcodebuild test` y el feedback llega en segundos en lugar de minutos.

## Registro de paquetes

Swift Package Manager resuelve dependencias clonando en profundidad el historial de git de cada paquete, porque los paquetes se direccionan por URL en lugar de por un registro. En un proyecto con docenas de paquetes transitivos, la resolución tarda minutos en un checkout limpio y se repite en cada trabajo de CI.

El Tuist Package Registry sirve los mismos paquetes que rastrea el Swift Package Index, pero como un registro real, por lo que SwiftPM solo descarga el commit que realmente necesitas. Habilítalo una sola vez configurando `registryEnabled: true` en tu `Tuist.swift`:

```swift
let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            registryEnabled: true
        )
    )
)
```

Regenera. La resolución de paquetes pasa de minutos a segundos.

## Análisis de compilaciones

Xcode registra las duraciones de compilación por target en el log y en el informe de compilación. Ninguno de los dos se agrega entre ejecuciones ni entre máquinas, por lo que una regresión en el tiempo de compilación suele manifestarse solo como una CI más lenta en general.

Análisis de compilaciones registra automáticamente la duración y los tiempos de cada fase de cada compilación para los esquemas generados. No tienes que configurar nada más. Abre la pestaña **Compilaciones**  después de tu próximo ciclo de `tuist generate` + compilación.

## Análisis de tests

Xcode reporta los resultados por test una ejecución a la vez. No agrega la señal entre ejecuciones que realmente necesitas: tasa de inestabilidad, duración semana a semana y qué variantes de simulador fallan.

Análisis de tests registra automáticamente el resultado y la duración de cada test para los esquemas generados y correlaciona los resultados entre ejecuciones. Los tests inestables, los tests lentos y los fallos aparecen en la pestaña **Tests** . Cuando se acumulen, ponlos en cuarentena desde el panel para que dejen de bloquear los merges.

## Involucra a tu equipo

La caché de módulos y los tests selectivos rinden más cuando todos trabajan sobre la misma base compartida. Invita a tus compañeros a la organización desde la configuración de la cuenta en el panel y configura el <.localized_link href="/guides/integrations/authentication/sso">Single Sign-On</.localized_link> (Google, Okta, Microsoft) para que la incorporación sea solo un clic en lugar de requerir un `tuist auth login` por persona..
