---
{
  "title": "Volúmenes de caché",
  "titleTemplate": ":title · Runners · Funcionalidades · Guías · Tuist",
  "description": "Mantén las cachés de Xcode, de módulos y de Gradle, así como cualquier otro directorio, entre trabajos de runners de Tuist en Linux o macOS con GitHub Actions, Buildkite y GitLab CI."
}
---
# Volúmenes de caché {#cache-volumes}

Los runners de Tuist pueden conservar las cachés entre trabajos, por lo que un runner nuevo empieza con la caché ya preparada.
Cada trabajo obtiene una copia privada y escribible del último contenido guardado.

- **Cachés gestionadas** conservan la caché de compilación de Xcode, la caché de módulos de Tuist y
  las cachés de Gradle con un solo paso cada una. Tuist sabe dónde reside cada caché y
  y la mantiene dentro de su almacenamiento.
- **Volúmenes personalizados** conservan cualquier otro directorio, como la
  caché de descargas de un gestor de paquetes, bajo la clave que elijas.

Añade los pasos después del checkout y antes de los comandos que usan las cachés. En
runners que no son de Tuist no hacen nada, y un problema de caché nunca
falla el trabajo: el paso registra una advertencia y el trabajo continúa con una
caché vacía.

> [!NOTE]
> Los runners en macOS 27 aún no adjuntan volúmenes de caché ni checkouts en caché. Sus
> pasos de caché registran una advertencia y el trabajo continúa con una caché vacía, y
> `actions/checkout` clona el repositorio como de costumbre.

## Cachés gestionadas {#managed-caches}

Los pasos solo deciden dónde residen las cachés. Mantén tu configuración de caché existente:
`tuist setup cache` o los ajustes de compilación que activan la caché de compilación (consulta
la <.localized_link href="/guides/features/cache/xcode-cache">guía de caché de Xcode</.localized_link>),
la autenticación para la caché de módulos y el
<.localized_link href="/guides/features/cache/gradle-cache">plugin de Tuist para Gradle</.localized_link> para la caché de compilación remota de Gradle.
En GitLab CI, combina snippets con `!reference`, porque `extends` reemplaza
`before_script`.

### Caché de Xcode {#xcode-cache}

Conserva el almacén de la caché de compilación de Xcode en runners de macOS.

::: code-group

```yaml [GitHub Actions]
jobs:
  build:
    runs-on: tuist-macos
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/xcode-cache@v1
      - run: xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```

```yaml [Buildkite]
steps:
  - label: Build
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/xcode-cache-gitlab/v1/xcode-cache.yml

build:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-xcode-cache, before_script]
  script:
    - xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```
<!-- -->
:::

#### Compártelo a través de la caché remota {#xcode-remote-cache}

El volumen mantiene los resultados de la compilación en el runner, por lo que solo los trabajos que restauran un
volumen con caché los reutilizan. Para compartirlos entre runners y con las máquinas de los
desarrolladores, activa también la
<.localized_link href="/guides/features/cache/xcode-cache">caché remota de Xcode</.localized_link>:
configura `enableCaching` en `Tuist.swift` y ejecuta `tuist setup cache` antes de
compilar. `tuist generate` añade la configuración de la caché; para un proyecto que Tuist no
genere, añade las que imprime `tuist setup cache`.

::: code-group

```yaml [GitHub Actions]
jobs:
  build:
    runs-on: tuist-macos
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/xcode-cache@v1
      - uses: jdx/mise-action@v4
      - run: tuist auth login
      - run: tuist setup cache
      - run: tuist generate --no-open
      - run: tuist test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: |
      mise install
      tuist auth login
      tuist setup cache
      tuist generate --no-open
      tuist test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/xcode-cache-gitlab/v1/xcode-cache.yml

test:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-xcode-cache, before_script]
  script:
    - mise install
    - tuist auth login
    - tuist setup cache
    - tuist generate --no-open
    - tuist test
```
<!-- -->
:::

El almacén permanece en el volumen: un trabajo que restaura un volumen con caché lo reutiliza
localmente, y uno que comienza con un volumen vacío obtiene los resultados de la
caché remota. Antes de guardar el volumen, el runner espera hasta dos minutos a que
las subidas del trabajo lleguen a la caché remota, por lo que un almacén guardado nunca incluye
resultados que la caché remota no tiene. Si las subidas no terminan a tiempo, los
cambios del trabajo en el volumen se descartan. Para subir solo desde CI, consulta
<.localized_link href="/guides/features/cache/xcode-cache#cache-upload-policy">Política de subida a la caché</.localized_link>.

### Caché de módulos {#module-cache}

Conserva la caché local de Tuist en runners de macOS:
binarios de la <.localized_link href="/guides/features/cache/module-cache">caché de módulos</.localized_link>, manifiestos compilados, plugins y resultados de tests selectivos.

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-macos
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/module-cache@v1
      - uses: jdx/mise-action@v4
      - run: tuist auth login
      - run: tuist install
      - run: tuist generate --no-open
      - run: tuist test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-macos
    plugins:
      - tuist/module-cache#v1: ~
    command: |
      mise install
      tuist auth login
      tuist install
      tuist generate --no-open
      tuist test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/module-cache-gitlab/v1/module-cache.yml

test:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-module-cache, before_script]
  script:
    - mise install
    - tuist auth login
    - tuist install
    - tuist generate --no-open
    - tuist test
```
<!-- -->
:::

### Cachés separadas por app {#separate-caches-per-app}

Los trabajos de un repositorio comparten su caché de Xcode y su caché de módulos. Cuando los trabajos
compilan diferentes apps, dale a cada app su propia caché con `key`, para que un trabajo restaure
la caché que llenó su app. Cada clave es un volumen independiente, `tuist-xcode-<key>` o
`tuist-module-<key>`, con su propia capacidad, guardados y retención. Una clave puede tener hasta
64 letras, dígitos, `.`, `_` o `-`; los trabajos sin una siguen compartiendo la
caché predeterminada.

::: code-group

```yaml [GitHub Actions]
- uses: tuist/xcode-cache@v1
  with:
    key: rider
```

```yaml [Buildkite]
plugins:
  - tuist/xcode-cache#v1:
      key: rider
```

```yaml [GitLab CI]
build-rider:
  variables:
    TUIST_XCODE_CACHE_KEY: rider
```
<!-- -->
:::

La caché de módulos toma la misma entrada (`TUIST_MODULE_CACHE_KEY` en GitLab CI).
Las imágenes de runners sin soporte de claves muestran una advertencia y usan la caché compartida.

### Caché de Gradle {#gradle-cache}

Mantiene los directorios `caches` y `wrapper` del home de usuario de Gradle en Linux y
runners de macOS: dependencias, JAR transformados, scripts de build compilados y
distribuciones de Gradle. Establece `GRADLE_USER_HOME` antes del paso si usas uno, 
y desactiva cualquier otra caché de esos directorios, como `cache: gradle` en
`actions/setup-java`.

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: '21'
      - uses: tuist/gradle-cache@v1
      - run: ./gradlew test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-linux
    plugins:
      - tuist/gradle-cache#v1: ~
    command: ./gradlew test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/gradle-cache-gitlab/v1/gradle-cache.yml

test:
  tags: [tuist-linux]
  before_script:
    - !reference [.tuist-gradle-cache, before_script]
  script:
    - ./gradlew test
```
<!-- -->
:::

La caché de Gradle también acepta una `key` (`TUIST_GRADLE_CACHE_KEY` en GitLab CI), por lo que
los proyectos de un mismo repositorio mantienen cachés separadas (`tuist-gradle-<key>`). Gradle
limpia su directorio home del usuario solo cuando se detiene su demonio, por lo que el paso hace que la
primera compilación del trabajo se limpie en su lugar y deja las compilaciones posteriores intactas.

## Volúmenes personalizados {#custom-volumes}

Elige una `key` y una `path` estables, luego adjunta el volumen antes de instalar
dependencias. La ruta debe estar vacía o no existir. Elimina cualquier caché de archivos o
restauración de artefactos que escriba en el mismo directorio. Para mantener varios directorios
en un solo volumen, consulta
[Varios directorios en un volumen](#several-directories-in-one-volume).

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: npm
          path: ~/.npm
      - run: npm ci
      - run: npm test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-linux
    plugins:
      - tuist/cache-volume#v1:
          volumes:
            - key: npm
              path: ~/.npm
    command: |
      npm ci
      npm test
```

```yaml [GitLab CI]
test:
  tags: [tuist-linux]
  before_script:
    - tuist-cache-volume --key npm --path ~/.npm
  script:
    - npm ci
    - npm test
```
<!-- -->
:::

### Varios directorios en un volumen {#several-directories-in-one-volume}

Un volumen puede contener varios directorios. En GitHub Actions, lista una ruta por
línea; en Buildkite, establece `path` como una lista; en GitLab CI, pasa `--path` una vez por
directorio. Las líneas en blanco y los espacios en blanco circundantes se ignoran.

::: code-group

```yaml [GitHub Actions]
jobs:
  lint:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: python-tools
          path: |
            ~/.cache/pip
            ~/.cache/pre-commit
      - run: pip install pre-commit
      - run: pre-commit run --all-files
```

```yaml [Buildkite]
steps:
  - label: Lint
    agents:
      queue: tuist-linux
    plugins:
      - tuist/cache-volume#v1:
          volumes:
            - key: python-tools
              path:
                - ~/.cache/pip
                - ~/.cache/pre-commit
    command: |
      pip install pre-commit
      pre-commit run --all-files
```

```yaml [GitLab CI]
lint:
  tags: [tuist-linux]
  before_script:
    - tuist-cache-volume --key python-tools --path ~/.cache/pip --path ~/.cache/pre-commit
  script:
    - pip install pre-commit
    - pre-commit run --all-files
```
<!-- -->
:::

- **Capacidad compartida.** Todas las rutas comparten la capacidad del volumen y se restauran
  y se guardan juntas.
- **Agrupa directorios pequeños y relacionados.** Asigna a un directorio grande o de cambios frecuentes
  su propio volumen.
- **Sin anidamiento.** Las rutas en un volumen no deben contenerse entre sí.
- **Cambiar la lista inicia en frío.** Cada ruta se almacena en su propio directorio
  dentro del volumen, identificado por cómo se escribe la ruta. Cambiar entre
  una ruta y varias, o agregar, eliminar o reescribir una ruta, cambia esa
  estructura: el primer job tras el cambio empieza en frío para las rutas afectadas.
  El contenido de las rutas que ya no están listadas permanece en el volumen hasta que
  lo elimines.

### Cómo funcionan las claves {#how-keys-work}

Una clave nombra un volumen que cambia con el tiempo; no es el nombre de una
instantánea fija como una clave de `actions/cache`.

- **Un volumen por clave** Cada clave está asociada al repositorio (en Buildkite,
  al pipeline; en GitLab CI, al proyecto), la plataforma, la arquitectura de CPU y el usuario.
  Cada job que lo adjunta comienza con el último contenido guardado, y los jobs
  elegibles guardan sus cambios en el mismo volumen.
- **Mantén las claves estables** No incluyas versiones ni hashes del lockfile en una clave. Con
  `actions/cache`, una clave como `deps-${{ hashFiles('Package.resolved') }}`
  crea una nueva entrada por cada cambio, y `restore-keys` recurre a una
  anterior. Aquí, una clave nueva es un volumen nuevo y vacío: el primer job tras cada cambio
  empieza en frío, y los volúmenes antiguos permanecen hasta que expiran. Mantén la clave
  y deja que tu herramienta actualice el contenido; los gestores de paquetes reutilizan lo que
  sigue siendo válido.
- **Sin coincidencias parciales** No hay restore keys. Una clave que aún no se ha
  guardado empieza vacía.
- **Las claves que empiezan por `tuist-` están reservadas** para las cachés propias de Tuist y se
  rechazan antes de que se adjunte el volumen.
- **Empieza de cero a propósito** Cambia la clave o elimina el volumen cuando
  quieras que un job empiece vacío.
- **Deja las claves `tuist-` para Tuist** Las cachés gestionadas usan claves que empiezan
  por `tuist-`, así que elige un nombre diferente para tus propios volúmenes.

En Linux, las rutas se montan como directorios normales, por lo que las herramientas pueden usar sus ubicaciones habituales
como `deps`, `_build` y `node_modules`. Mantén tus reglas habituales de `.gitignore`.
En macOS, las rutas son enlaces simbólicos: usa cachés de descarga como `~/.npm`;
`node_modules` y herramientas que sustituyen su directorio de caché
no son compatibles. Ignora los enlaces del workspace sin barra final en `.gitignore`.

## Guardado de cambios {#saving-changes}

Las cachés gestionadas y los volúmenes personalizados guardan los cambios de los jobs exitosos de
tu propio repositorio, en cualquier rama:

| Proveedor | Jobs que guardan cambios |
| --- | --- |
| GitHub Actions | Trabajos de push, schedule, dispatch manual, pull request y merge queue del propio repositorio |
| Buildkite | Builds por webhook y programadas del repositorio del pipeline, incluyendo sus pull requests |
| GitLab CI | Pipelines de push, schedule y web del proyecto, y pipelines de sus propias merge requests cuando la conexión tiene un <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci#merge-request-pipelines">token de acceso a la API</.localized_link> |

Otros jobs pueden usar la caché, pero sus cambios se descartan. Estos incluyen
pull requests de forks, trabajos de merge queue que compilan el pull request de un fork,
trabajos de `pull_request_target`, compilaciones de Buildkite iniciadas desde
la API o el dashboard, merge requests de GitLab desde forks, merge train
pipelines que compilan uno, merge requests de GitLab sin token de acceso a la API y compilaciones de tags de Buildkite y GitLab. En GitHub Actions, los trabajos de un
push de tag se guardan como los jobs de un push de rama. Un job que no cambia un volumen deja la versión guardada
en su lugar. Puedes limitar qué ramas guardan en el perfil del runner; consulta
[Elegir qué ramas guardan](#choose-which-branches-save).

Los jobs concurrentes funcionan de forma independiente; los cambios de distintos jobs no se fusionan.
Nunca almacenes en caché credenciales ni datos irremplazables.

### Elegir qué ramas guardan {#choose-which-branches-save}

Puedes cambiar qué ramas guardan las cachés gestionadas y los volúmenes personalizados. Abre
**Runners → Profiles**, edita el perfil que usan tus jobs, y expande **Guardar en caché
desde**. Los jobs usan el perfil que solicitan: en `runs-on:` en GitHub Actions, como
la cola en Buildkite, o en `tags:` en GitLab CI. Los ajustes se aplican a cada
volumen usado por los jobs en ese perfil, incluidos los volúmenes creados posteriormente.

![El formulario de perfil del runner con la sección Guardar en caché desde expandida, con Rama predeterminada activada y develop y release/* añadidas como ramas adicionales](/images/guides/features/runners/save-cache-from.png)

Por defecto, cada job exitoso del repositorio guarda sus cambios. Para guardar
solo desde algunas ramas, activa **Limitar a ramas específicas**:

- **Rama predeterminada** permite guardar a los jobs de la rama predeterminada de cada repositorio. Desactívalo
  para guardar solo desde las ramas adicionales.
- En **Ramas adicionales**, añade hasta 20 nombres de ramas que también guardarán. Usa
  `*` como comodín: `release/*` coincide con `release/1.0`.

Los jobs listados en [Guardado de cambios](#saving-changes) guardan sus cambios cuando
su rama coincide. En las ejecuciones de push y manual-dispatch de GitHub Actions, un tag
con un nombre coincidente también coincide.

Con **Limitar a ramas específicas** activado, los trabajos de merge queue de GitHub Actions solo guardan
cuando una rama adicional especifica la cola, como hace `gh-readonly-queue/*`; `*`
por sí solo no los incluye. Un trabajo de merge queue no guarda nada cuando cualquier pull
request que compila proviene de un fork, o cuando Tuist no puede confirmar con GitHub
que ninguno lo hace.

Los jobs en otras ramas aún pueden usar la caché, pero sus cambios se
descartan. Los jobs que nunca guardan, como las pull requests de forks, tampoco guardan en una
rama coincidente. Limitar estos ajustes o eliminar el perfil
descarta los cambios pendientes que ya no permiten; un perfil eliminado vuelve a
guardar desde cada rama.

## Capacidad y retención {#capacity-and-retention}

La caché de Xcode comienza en **30 GB**. La caché de módulos, la caché de Gradle y
cada volumen personalizado comienzan en **20 GB**. Establece un tamaño para asignar a una caché o volumen
otra capacidad, un número entero de GB de `1gb` a `100gb`:

::: code-group

```yaml [GitHub Actions]
- uses: tuist/xcode-cache@v1
  with:
    size: 50gb
- uses: tuist/module-cache@v1
  with:
    size: 40gb
```

```yaml [Buildkite]
plugins:
  - tuist/xcode-cache#v1:
      size: 50gb
  - tuist/module-cache#v1:
      size: 40gb
```

```yaml [GitLab CI]
build:
  variables:
    TUIST_XCODE_CACHE_SIZE: 50gb
    TUIST_MODULE_CACHE_SIZE: 40gb
```
<!-- -->
:::

La caché de Gradle y los volúmenes personalizados usan la misma entrada de `size`
(`TUIST_GRADLE_CACHE_SIZE` y `TUIST_VOLUME_SIZE` en GitLab CI, `--size` para
`tuist-cache-volume`).
Un tamaño mayor aumenta el volumen, manteniendo su contenido, a partir de su siguiente trabajo. Un
tamaño menor se aplica después de que el volumen se elimine o caduque la próxima vez. Cuando los trabajos solicitan
tamaños diferentes para una misma caché, se aplica el mayor, así que declara cada tamaño en
un solo lugar.

Todos ellos caducan después de **7 días sin el montaje de un trabajo**, y el siguiente trabajo
comienza con un volumen vacío tras la caducidad. Tuist limpia las cachés de Xcode y de módulos
para que quepan en su capacidad, y el paso de la caché de Gradle hace que Gradle elimine
entradas no utilizadas durante siete días después de la primera compilación de cada trabajo.

Los volúmenes personalizados no limpian las dependencias antiguas: usa la configuración de limpieza de tu herramienta
para mantenerlos pequeños. Las escrituras en un volumen lleno pueden hacer fallar el trabajo. Cuando el
contenido guardado **80%** de la capacidad del volumen y un trabajo se queda sin espacio en
él, el siguiente trabajo comienza con un volumen vacío y sus cambios inician un
nuevo estado guardado.

## Inspeccionar y eliminar volúmenes {#inspecting-and-clearing-volumes}

Abre **Runners → Volumes** para inspeccionar el espacio utilizado, la tasa de aciertos de caché y el historial de trabajos.
Las cachés de Xcode, de módulos y de Gradle también aparecen allí.

Los administradores de la cuenta pueden seleccionar **Eliminar volumen** para eliminar un volumen y su
contenido guardado. Los trabajos en ejecución mantienen sus copias privadas, pero no pueden guardarlas
de nuevo, y el siguiente trabajo que use la misma clave comienza con un volumen vacío.
Los volúmenes eliminados ya no aparecen en la lista.

Para eliminar un volumen desde una terminal o un flujo de trabajo, busca su ID y pásalo a
`tuist runner volume delete`:

```bash
tuist runner volume list --account my-org --name gradle-build-cache --json
tuist runner volume delete <volume-id> --account my-org --yes
```

La misma operación está disponible a través de la
[API](https://tuist.dev/api/docs#tag/runners) como `DELETE /api/accounts/{account_handle}/runners/volumes/{volume_id}`
y a través del [servidor MCP](/guides/features/agentic-coding/mcp) como
`delete_runner_volume`. Todas ellas requieren permisos de administración de la cuenta o un token
con el scope `account:runners:write`.
