---
{
  "title": "De v3 a v4",
  "titleTemplate": ":title · Migraciones · Referencias · Tuist",
  "description": "Esta página documenta cómo migrar la CLI de Tuist de la versión 3 a la versión 4."
}
---
# De Tuist v3 a v4 {#from-tuist-v3-to-v4}

Con el lanzamiento de [Tuist 4](https://github.com/tuist/tuist/releases/tag/4.0.0), aprovechamos la oportunidad para introducir algunos cambios disruptivos en el proyecto, que consideramos que facilitarían su uso y mantenimiento a largo plazo. Este documento describe los cambios que deberás realizar en tu proyecto para actualizar de Tuist 3 a Tuist 4.

## Eliminación de la gestión de versiones mediante `tuistenv` {#dropped-version-management-through-tuistenv}

Antes de Tuist 4, el script de instalación instalaba una herramienta, `tuistenv`, que se renombraba a `tuist` en el momento de la instalación. Esta herramienta se encargaba de instalar y activar versiones de Tuist, garantizando el determinismo entre entornos. Con el objetivo de reducir la superficie de funcionalidades de Tuist, decidimos eliminar `tuistenv` en favor de [Mise](https://mise.jdx.dev/), una herramienta que realiza el mismo trabajo, pero es más flexible y se puede utilizar con diferentes herramientas. Si estabas usando `tuistenv`, tendrás que desinstalar la versión actual de Tuist ejecutando `curl -Ls https://uninstall.tuist.io | bash` y luego instalarla mediante el método de instalación de tu elección. Recomendamos encarecidamente el uso de Mise, ya que es capaz de instalar y activar versiones de forma determinista en distintos entornos.

::: code-group

```bash [Uninstall tuistenv]
curl -Ls https://uninstall.tuist.io | bash
```
<!-- -->
:::

> [!WARNING]
> **Mise en entornos de CI y proyectos de Xcode**
>
> Si decides adoptar el determinismo que Mise aporta en todos los ámbitos, te recomendamos consultar la documentación sobre cómo usar Mise en [entornos de CI](https://mise.jdx.dev/continuous-integration.html) y [proyectos de Xcode](https://mise.jdx.dev/ide-integration.html#xcode).


> [!NOTE]
> **Homebrew es compatible**
>
> Ten en cuenta que aún puedes instalar Tuist mediante Homebrew, que es un gestor de paquetes popular para macOS. Puedes encontrar las instrucciones sobre cómo instalar Tuist mediante Homebrew en la <.localized_link href="/guides/install-tuist#recommended-homebrew">guía de instalación</.localized_link>.


## Eliminación de los constructores `init` de los modelos de `ProjectDescription` {#dropped-init-constructors-from-projectdescription-models}

Con el objetivo de mejorar la legibilidad y expresividad de las APIs, decidimos eliminar los constructores `init` de todos los modelos de `ProjectDescription`. Ahora cada modelo proporciona un constructor estático que puedes usar para crear instancias de los modelos. Si estabas usando los constructores `init`, tendrás que actualizar tu proyecto para usar los constructores estáticos en su lugar.

> [!TIP]
> **Convención de nomenclatura**
>
> La convención de nomenclatura que seguimos es usar el nombre del modelo como nombre del constructor estático. Por ejemplo, el constructor estático para el modelo `Target` es `Target.target`.


## Renombrado de `--no-cache` a `--no-binary-cache` {#renamed-nocache-to-nobinarycache}

Como el flag `--no-cache` era ambiguo, decidimos renombrarlo a `--no-binary-cache` para dejar claro que se refiere a la caché binaria. Si estabas usando el flag `--no-cache`, tendrás que actualizar tu proyecto para usar el flag `--no-binary-cache` en su lugar.

## Renombrado de `tuist fetch` a `tuist install` {#renamed-tuist-fetch-to-tuist-install}

Hemos renombrado el comando `tuist fetch` a `tuist install` para alinearnos con la convención de la industria. Si estabas usando el comando `tuist fetch`, tendrás que actualizar tu proyecto para usar el comando `tuist install` en su lugar.

## [Adopción de `Package.swift` como DSL para las dependencias](https://github.com/tuist/tuist/pull/5862) {#adopt-packageswift-as-the-dsl-for-dependencieshttpsgithubcomtuisttuistpull5862}

Antes de Tuist 4, podías definir dependencias en un archivo `Dependencies.swift`. Este formato propietario rompía la compatibilidad con herramientas como [Dependabot](https://github.com/dependabot) o [Renovatebot](https://github.com/renovatebot/renovate) para actualizar dependencias automáticamente. Además, introducía indirecciones innecesarias para los usuarios. Por lo tanto, decidimos adoptar `Package.swift` como la única forma de definir dependencias en Tuist. Si estabas usando el archivo `Dependencies.swift`, tendrás que mover el contenido de tu `Tuist/Dependencies.swift` a un `Package.swift` en la raíz, y usar la directiva `#if TUIST` para configurar la integración. Puedes leer más sobre cómo integrar dependencias de Swift Package <.localized_link href="/guides/features/projects/dependencies#swift-packages">aquí</.localized_link>

## Renombrado de `tuist cache warm` a `tuist cache` {#renamed-tuist-cache-warm-to-tuist-cache}

Por brevedad, decidimos renombrar el comando `tuist cache warm` a `tuist cache`. Si estabas usando el comando `tuist cache warm`, tendrás que actualizar tu proyecto para usar el comando `tuist cache` en su lugar.


## Renombrado de `tuist cache print-hashes` a `tuist cache --print-hashes` {#renamed-tuist-cache-printhashes-to-tuist-cache-printhashes}

Decidimos renombrar el comando `tuist cache print-hashes` a `tuist cache --print-hashes` para dejar claro que es un flag del comando `tuist cache`. Si estabas usando el comando `tuist cache print-hashes`, tendrás que actualizar tu proyecto para usar el flag `tuist cache --print-hashes` en su lugar.

## Eliminación de los perfiles de caché {#removed-caching-profiles}

Antes de Tuist 4, podías definir perfiles de caché en `Tuist/Config.swift`, que contenía una configuración para la caché. Decidimos eliminar esta funcionalidad porque podía generar confusión al usarla en el proceso de generación con un perfil distinto al que se usó para generar el proyecto. Además, podía llevar a los usuarios a usar un perfil de depuración para compilar una versión de release de la app, lo que podría dar lugar a resultados inesperados. En su lugar, introducimos la opción `--configuration`, que puedes usar para especificar la configuración que deseas utilizar al generar el proyecto. Si estabas usando perfiles de caché, tendrás que actualizar tu proyecto para usar la opción `--configuration` en su lugar.

## Se eliminó `--skip-cache` en favor de los argumentos {#removed-skipcache-in-favor-of-arguments}

Eliminamos el flag `--skip-cache` del comando `generate` en favor de controlar para qué targets se debe omitir la caché binaria mediante el uso de los argumentos. Si estabas usando el flag `--skip-cache`, tendrás que actualizar tu proyecto para usar los argumentos en su lugar.

::: code-group

```bash [Before]
tuist generate --skip-cache Foo
```

```bash [After]
tuist generate Foo
```
<!-- -->
:::

## [Se eliminaron las capacidades de firma](https://github.com/tuist/tuist/pull/5716) {#dropped-signing-capabilitieshttpsgithubcomtuisttuistpull5716}

La firma ya está resuelta por herramientas de la comunidad como [Fastlane](https://fastlane.tools/) y el propio Xcode, que hacen un trabajo mucho mejor en eso. Sentimos que la firma era un objetivo ambicioso para Tuist, y que era mejor centrarse en las funcionalidades principales del proyecto. Si estabas usando las capacidades de firma de Tuist, que consistían en cifrar los certificados y perfiles en el repositorio e instalarlos en los lugares correctos en el momento de la generación, es posible que quieras replicar esa lógica en tus propios scripts que se ejecutan antes de la generación del proyecto. En particular:
  - Un script que descifra los certificados y perfiles usando una clave almacenada en el sistema de archivos o en una variable de entorno, e instala los certificados en el llavero y los perfiles de aprovisionamiento en el directorio `~/Library/MobileDevice/Provisioning\ Profiles`.
  - Un script que puede tomar perfiles y certificados existentes y cifrarlos.

> [!TIP]
> **Requisitos de firma**
>
> La firma requiere que los certificados correctos estén presentes en el llavero y que los perfiles de aprovisionamiento estén presentes en el directorio `~/Library/MobileDevice/Provisioning\ Profiles`. Puedes usar la herramienta de línea de comandos `security` para instalar certificados en el llavero y el comando `cp` para copiar los perfiles de aprovisionamiento al directorio correcto.


## Se eliminó la integración de Carthage a través de `Dependencies.swift` {#dropped-carthage-integration-via-dependenciesswift}

Antes de Tuist 4, las dependencias de Carthage se podían definir en un archivo `Dependencies.swift`, que los usuarios podían obtener ejecutando `tuist fetch`. También consideramos que este era un objetivo ambicioso para Tuist, especialmente pensando en un futuro donde Swift Package Manager sería la forma preferida de gestionar dependencias. Si estabas usando dependencias de Carthage, tendrás que usar `Carthage` directamente para descargar los frameworks y XCFrameworks precompilados al directorio estándar de Carthage, y luego referenciar esos binarios desde tus targets usando los casos `TargetDependency.xcframework` y `TargetDependency.framework`.

> [!NOTE]
> **Carthage sigue siendo compatible**
>
> Algunos usuarios entendieron que eliminamos el soporte para Carthage. No es así. El contrato entre Tuist y la salida de Carthage son los frameworks y XCFrameworks almacenados en el sistema. Lo único que cambió es quién es responsable de obtener las dependencias. Antes era Tuist a través de Carthage, ahora es Carthage.


## Se eliminó la API `TargetDependency.packagePlugin` {#dropped-the-targetdependencypackageplugin-api}

Antes de Tuist 4, podías definir una dependencia de plugin de paquete usando el caso `TargetDependency.packagePlugin`. Después de ver que Swift Package Manager introducía nuevos tipos de paquetes, decidimos iterar sobre la API hacia algo que fuera más flexible y preparado para el futuro. Si estabas usando `TargetDependency.packagePlugin`, tendrás que usar `TargetDependency.package` en su lugar, y pasar el tipo de paquete que quieres usar como argumento.

## [Se eliminaron las APIs obsoletas](https://github.com/tuist/tuist/pull/5560) {#dropped-deprecated-apishttpsgithubcomtuisttuistpull5560}

Eliminamos las APIs que estaban marcadas como obsoletas en Tuist 3. Si estabas usando alguna de las APIs obsoletas, tendrás que actualizar tu proyecto para usar las nuevas APIs.
