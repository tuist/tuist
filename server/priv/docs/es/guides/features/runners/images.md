---
{
  "title": "Imágenes",
  "titleTemplate": ":title · Runners · Funcionalidades · Guías · Tuist",
  "description": "Qué viene preinstalado en Tuist Runners: las imágenes de macOS con Xcode, simuladores y la toolchain de Metal, y las imágenes de Ubuntu con Docker y el SDK de Android."
}
---
# Imágenes {#images}

Cada ejecución de Tuist Runners comienza en una máquina virtual nueva iniciada desde una imagen de runner. Tu <.localized_link href="/guides/features/runners/profiles">perfil</.localized_link> elige la imagen: la plataforma, la versión de Xcode en macOS y la versión de Ubuntu en Linux. La VM se descarta cuando termina la ejecución, por lo que todo lo que se instale durante ella desaparece para la siguiente.

Las imágenes siguen a los runners alojados en GitHub en lo que importa para los flujos de trabajo: las mismas rutas de usuario, home y workspace, `ImageOS`, `sudo` sin contraseña y las herramientas que esperan la mayoría de los flujos de trabajo de iOS, macOS y Linux. Son intencionadamente más pequeñas que las de GitHub, por lo que las diferencias se enumeran para cada plataforma a continuación.

## Elegir una imagen {#choosing-an-image}

- **Xcode, SDKs de Apple o simuladores:** un perfil de macOS fijado a la versión de Xcode con la que compila tu proyecto.
- **Docker, compilaciones de Android y emuladores, u otras herramientas de Linux:** un perfil de Linux en Ubuntu 24.04.
- **Una dependencia que aún no es compatible con Ubuntu 24.04:** un perfil de Linux en Ubuntu 22.04.
- **Tu propia cadena de herramientas de Linux preinstalada:** un perfil de Linux en una <.localized_link href="/guides/features/runners/custom-images">imagen personalizada</.localized_link> (acceso anticipado).

En macOS eliges el Xcode, no la imagen: cada versión de Xcode es su propia imagen, y un perfil fijado a `26.4.1` siempre se ejecuta en la imagen construida con Xcode 26.4.1. Para ejecutar dos versiones de Xcode, crea un perfil para cada una.

## macOS {#macos}

Los runners de macOS son máquinas virtuales con Apple silicon (arm64) que ejecutan **macOS 26 Tahoe** o **macOS 27 Golden Gate**, cualquiera que sea el **nombre del sistema operativo** del perfil. Los perfiles nuevos, incluido el perfil `macos` que obtiene cada cuenta nueva, usan Golden Gate por defecto. Los perfiles creados antes de que existiera esta opción se ejecutan en Tahoe. Cada Xcode se compila por separado para cada versión de macOS, por lo que las versiones de Xcode que puede elegir un perfil dependen de su sistema operativo. El nombre de un runner incluye la versión exacta de macOS, por ejemplo `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-…`, y aparece en el **paso de configuración** de la ejecución.

### Xcode {#xcode}

Cada imagen contiene **exactamente un Xcode**, que se selecciona con `xcode-select`, por lo que `xcodebuild` y `xcrun` lo usan sin necesidad de un paso de configuración. Esta es la principal diferencia con las imágenes alojadas en GitHub, que incluyen varias versiones de Xcode para cambiar entre ellas durante la ejecución. Versiones disponibles:

{{runner_macos_xcode_versions}}

Cada versión de macOS ofrece estas versiones de Xcode. <.localized_link href="/guides/features/sandboxes#xcode">Sandboxes de macOS</.localized_link> ofrecen las mismas imágenes, con los mismos valores predeterminados:

{{runner_macos_releases_table}}

- **Ruta.** Xcode está en `/Applications/Xcode_<version>.app`. Para una versión con un componente de patch, `/Applications/Xcode_<major>.<minor>.app` apunta al mismo bundle, por lo que `Xcode_26.4.app` resuelve a `Xcode_26.4.1.app`. Los flujos de trabajo que codifican una ruta al estilo de GitHub o llaman a `xcode-select -s` con ella siguen funcionando.
- **Simuladores.** Los runtimes de los simuladores de iOS, tvOS, watchOS y visionOS que vienen con ese Xcode se descargan en la imagen, por lo que el primer `xcodebuild test` no tiene que obtenerlos.
- **Toolchain de Metal.** Desde Xcode 26, el compilador de Metal no viene incluido en Xcode y debe descargarse por separado. Cada imagen incluye la toolchain de Metal que coincide con su Xcode, instalada para el usuario con el que se ejecutan los jobs, por lo que `xcrun metal` y los proyectos con fuentes `.metal` se compilan sin ejecutar `xcodebuild -downloadComponent MetalToolchain`.
- **Betas y release candidates.** Los perfiles de pre-release (por ejemplo, `27.3-rc`) siguen la beta o el release candidate más reciente de esa versión. Cuando Apple publica una nueva, la imagen se reconstruye y el perfil se actualiza a esta sin que tengas que hacer ningún cambio. Cada versión ofrece una pre-release a la vez: en cuanto se publica su release candidate, los perfiles de su beta pasan al release candidate.

### Simuladores preiniciados {#pre-booted-simulators}

La mayoría de los simuladores que usan los jobs se iniciaron una vez y se apagaron cuando se construyó la imagen, por lo que iniciar uno en tu ejecución omite la configuración inicial que hace un simulador nuevo en su primer arranque. Comienzan apagados como cualquier otro simulador y no usan CPU ni memoria a menos que tu ejecución los inicie. Un simulador que tu ejecución crea por sí misma, por ejemplo con `xcrun simctl create`, sigue haciendo esa configuración en su primer arranque.

{{runner_macos_prebooted_simulators}}

### Software preinstalado {#macos-software}

- **Herramientas de Apple:** Xcode (uno por imagen), runtimes del simulador, toolchain de Metal, `xcodes`, `xcbeautify`
- **Herramientas de Swift e iOS:** SwiftLint, SwiftFormat, SwiftGen, LicensePlist, Mint, Carthage, CocoaPods, fastlane
- **Dispositivos:** `libimobiledevice`, `ideviceinstaller`, `ios-deploy`
- **Lenguajes y runtimes:** Ruby a través de `rbenv` (2.7 y las dos últimas versiones 3.x, la más reciente como predeterminada) con Bundler, Node.js 24 con npm, Yarn y pnpm, Go, Java 21 (Temurin, establecido como `JAVA_HOME`)
- **Gestores de paquetes y versiones:** Homebrew, mise
- **Control de versiones:** Git, Git LFS, Git Credential Manager, GitHub CLI (`gh`)
- **Utilidades:** `jq`, `yq`, `curl`, `wget`, `zip`/`unzip`, CMake, GCC, AWS CLI
- **Agentes de CI:** GitHub Actions runner, Buildkite agent, Bitrise agent y CLI, GitLab job executor
- **Otros:** Rosetta 2, `safaridriver` habilitado

Las versiones de las herramientas provienen de Homebrew cuando se construye la imagen, y las imágenes se reconstruyen regularmente. Para ver la versión exacta en un runner, imprímela en un paso, por ejemplo `swiftlint version` o `xcodebuild -version`.

### Entorno {#macos-environment}

- **Usuario y rutas.** Los trabajos se ejecutan como `runner`, con el directorio home en `/Users/runner` y el workspace en `/Users/runner/work`, las mismas rutas que los runners alojados en GitHub, por lo que las acciones que las definen directamente funcionan.
- **`sudo`.** Sin contraseña. La VM pertenece exclusivamente a tu trabajo.
- **Homebrew** El prefijo (`/opt/homebrew`) es propiedad de `runner`, por lo que `brew install <formula>` funciona sin `sudo`. `HOMEBREW_NO_AUTO_UPDATE` está configurado.
- **Shell** Los pasos se ejecutan en una shell de login, por lo que Homebrew, `rbenv` y Node.js están en el `PATH`. `LANG` es `en_US.UTF-8`.
- **`ImageOS`** es `macos26`, como en los runners alojados en GitHub, para las acciones de setup que seleccionan binarios precompilados según este valor.
- **Certificados** Los certificados intermedios WWDR (G3) y Developer ID (G2) de Apple están en el almacén de confianza del sistema para firmar y notarizar.
- **Permisos de privacidad** Se conceden de antemano dos aprobaciones de privacidad de macOS, como en las imágenes alojadas en GitHub: el control de Finder mediante Apple Events, que necesitan `create-dmg` y `osascript`, y el acceso del Simulador de iOS al micrófono, que necesitan las apps que graban audio en tests de UI. Los permisos dentro de un simulador, como `simctl privacy`, siguen siendo responsabilidad de tu trabajo.
- **Disco** Cada trabajo comienza con al menos 100 GB de espacio libre en disco.

### No incluido {#macos-not-included}

- **La CLI de Tuist** Instálala en el trabajo, por ejemplo con mise, para que tu proyecto controle la versión.
- **Otras versiones de Xcode** Usa un perfil por cada versión de Xcode en lugar de `xcode-select`.
- **Docker** Los runners de macOS no tienen demonio de Docker. Usa un perfil de Linux; consulta <.localized_link href="/guides/features/runners/docker">Docker</.localized_link>.
- **Toolchains que GitHub incluye en macOS** que los builds de iOS rara vez necesitan, como otras versiones de Java, el SDK de Android, .NET, Rust, versiones de Python o navegadores. Instálalos en un paso con Homebrew, mise o una acción de setup.

## Linux {#linux}

Los runners de Linux son máquinas virtuales x86_64 (amd64) en **Ubuntu 24.04** o **Ubuntu 22.04**, elegida por el perfil. Consulta <.localized_link href="/guides/features/runners/profiles#linux">Perfiles</.localized_link> para saber cómo elegir una versión.

### Software preinstalado {#linux-software}

- **Toolchain de compilación:** `build-essential` (GCC, G++, make), autoconf, automake, libtool, `pkg-config`, CMake, Ninja, m4, bison, flex, gettext
- **Cabeceras de desarrollo:** OpenSSL, libffi, zlib, bzip2, readline, SQLite, ncurses, libxml2, libxslt, libyaml, libcurl, uuid
- **Java:** OpenJDK 21 (headless), con `JAVA_HOME` y `JAVA_HOME_21_X64` definidas, como en la imagen de Ubuntu de GitHub
- **Python:** Python 3 con `pip` y `venv` (la versión de Ubuntu); `pip` instala en el Python del sistema sin `--break-system-packages`, como en la imagen de Ubuntu de GitHub
- **Contenedores:** Docker CLI con Buildx y Compose; el demonio se ejecuta junto al job (consulta <.localized_link href="/guides/features/runners/docker">Docker</.localized_link>)
- **Kubernetes:** `kubectl`, Helm
- **Android:** Android SDK en `/usr/local/lib/android/sdk` con herramientas de línea de comandos, platform-tools y todas las releases de platform y build-tools desde la API 34 en adelante, con licencias aceptadas
- **Control de versiones:** Git, Git LFS, cliente OpenSSH, GitHub CLI (`gh`)
- **Clientes de bases de datos:** PostgreSQL, MariaDB, Redis (`redis-cli`), SQLite
- **Archivado:** `tar`, `zip`/`unzip`, `xz`, `bzip2`, `p7zip`, `zstd`
- **Utilidades:** `curl`, `wget`, `jq`, ripgrep, `fd`, `tree`, `less`, `vim`, HTTPie, `netcat`, `dig`, `ip`, `ping`, `file`
- **Agentes de CI:** GitHub Actions runner, Buildkite agent, Bitrise agent y CLI, GitLab job executor

### Entorno {#linux-environment}

- **Usuario y rutas.** Los jobs se ejecutan como `runner` (UID 1000) con home en `/home/runner`, en el grupo `docker`, con `sudo` sin contraseña.
- **`ImageOS`** es `ubuntu24` o `ubuntu22`, coincidiendo con los runners alojados en GitHub.
- **Android.** `ANDROID_HOME` y `ANDROID_SDK_ROOT` apuntan al SDK. El emulador no está preinstalado; consulta <.localized_link href="/guides/features/runners/android-emulators">Emuladores de Android</.localized_link>.
- **Configuración regional.** `LANG` y `LC_ALL` son `C.UTF-8`, y `DEBIAN_FRONTEND` es `noninteractive`, por lo que `sudo apt-get install` no pide confirmación.

### No incluido {#linux-not-included}

La imagen de Linux cubre lo esencial para compilar en lugar de incluir todas las toolchains de lenguajes que GitHub preinstala. Instala lo que necesites para tu job con las acciones de setup habituales (`actions/setup-java`, `actions/setup-node`, `actions/setup-go`, `ruby/setup-ruby`), con mise o con `apt-get`:

- **Otros entornos de ejecución** como otras versiones de Java, Node.js, Go, Ruby, .NET y Rust.
- **El NDK de Android** Instala la versión que necesites con `"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" "ndk;<version>"`. `ANDROID_NDK_HOME` se deja sin definir para que la compilación falle de forma clara en lugar de apuntar a un NDK que no existe.
- **Navegadores** y CLIs de cloud que no sean `kubectl`, Helm ni `gh`.

Para conservar una toolchain entre jobs en lugar de instalarla cada vez, ponla en un <.localized_link href="/guides/features/runners/cache-volumes">volumen de caché</.localized_link>.

## Actualizaciones de imágenes {#image-updates}

Las imágenes se reconstruyen cuando Apple lanza una nueva versión de Xcode o una beta, cuando se actualizan los agentes de CI y cuando cambiamos las propias imágenes. Un job siempre se ejecuta en una imagen completa y probada: las nuevas imágenes se despliegan en la flota de forma gradual y nunca cambian mientras se ejecuta un job.

Si falta alguna herramienta de la que dependa tu flujo de trabajo, [contáctanos](mailto:contact@tuist.dev) o pregunta en el [Comunidad de Discord](https://discord.gg/VDX5Tq8x99).
