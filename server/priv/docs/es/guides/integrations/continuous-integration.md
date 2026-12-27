---
{
  "title": "Integración continua (CI)",
  "titleTemplate": ":title · Automatización · Guías · Tuist",
  "description": "Aprende a usar Tuist en tus flujos de trabajo de CI."
}
---
# Integración continua (CI) {#continuous-integration-ci}

Para ejecutar comandos de Tuist en tus [integración continua](https://en.wikipedia.org/wiki/Continuous_integration) flujos de trabajo, necesitarás instalarlo en tu entorno de CI. 

La autenticación es opcional, pero necesaria si quieres usar funcionalidades del lado del servidor como <.localized_link href="/guides/features/cache">caché</.localized_link>. Para acortar las ejecuciones de CI y reducir su coste una vez instalado Tuist, consulta [Compilaciones lentas](https://tuist.dev/solutions/slow-builds) y [Costes de CI](https://tuist.dev/solutions/ci-costs).

Las siguientes secciones ofrecen ejemplos de cómo hacerlo en distintas plataformas de CI. Struo se conecta a través de su propio proveedor nativo de Tuist; no necesita la CLI de Tuist. Consulta [Struo](#struo) para ese flujo de trabajo.

## Struo {#struo}

<a id="once"></a>

Haz commit del proveedor y el enlace de caché de <.localized_link href="/guides/get-started/struo-project">Primeros pasos con Struo</.localized_link>. Instala Struo en el job usando [las instrucciones de instalación de Struo](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-ci), luego autentícate antes de ejecutar trabajo cacheable.

GitHub Actions y CircleCI admiten el inicio de sesión OpenID Connect sin interfaz de Struo. Conecta el repositorio a tu proyecto de Tuist como se describe en <.localized_link href="/guides/server/authentication#oidc-tokens">autenticación OIDC</.localized_link>. En GitHub Actions, concede el permiso identity-token:

```yaml
permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v6
      - uses: jdx/mise-action@v2
      # Pin Struo in your repository's mise.toml.
      - run: struo auth login --provider tuist --no-browser
      - run: struo build MyTarget
      - run: struo test
```

Elige un sistema operativo con las toolchains que requieran tus targets. Reemplaza `MyTarget` con tu target y fija la versión de Struo a través de tu flujo de trabajo de instalación de herramientas existente. La sesión resultante se reutiliza para acceder a la caché, generar informes y publicar artefactos durante el job.

En otros proveedores, establece `TUIST_TOKEN` como un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> autorizado para las operaciones que necesites. Guárdalo en el almacén de secretos de CI, nunca en `struo.star` ni en el código fuente del flujo de trabajo. No se requiere ningún paso de inicio de sesión interactivo al usar ese token.

Para suites con múltiples workers, sigue <.localized_link href="/guides/features/test-sharding/struo">fragmentación de tests de Struo</.localized_link>. Para publicar aplicaciones, añade un paso explícito de <.localized_link href="/guides/features/previews/struo">publicación de previsualizaciones de Struo</.localized_link>. Las compilaciones ordinarias no publican previsualizaciones implícitamente.

## Ejemplos {#examples}

> [!WARNING]
> **Macs autoalojados que ejecutan más de un trabajo**
>
> Cuando un trabajo establece `TUIST_TOKEN`, el servicio que inicia `tuist setup cache` retiene el token, lo que permite que otros trabajos del mismo usuario de macOS lo lean. En los runners autoalojados de GitHub Actions, a partir de Tuist 4.222.0, el servicio se detiene cuando termina el trabajo, por lo que debes ejecutar `tuist setup cache` en cada trabajo. En otros proveedores y con versiones anteriores de Tuist, ejecuta `tuist teardown cache` al final de cada uno de esos trabajos, incluso si fallan. Consulta <.localized_link href="/guides/features/cache/xcode-cache#persistent-runners">Runners que mantienen su estado entre trabajos</.localized_link>.

### GitHub Actions {#github-actions}

En [GitHub Actions](https://docs.github.com/en/actions) , puedes usar la <.localized_link href="/guides/server/authentication#oidc-tokens">autenticación OIDC</.localized_link> para una autenticación segura y sin secretos:

::: code-group
```yaml [OIDC (Mise)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist setup cache
```
```yaml [OIDC (Homebrew)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - run: brew install --formula tuist@x.y.z
      - run: tuist setup cache
```
```yaml [Account token (Mise)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

env:
  TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist setup cache
```
```yaml [Account token (Homebrew)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

env:
  TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - run: brew install --formula tuist@x.y.z
      - run: tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **Configuración de OIDC**
>
> Antes de usar la autenticación OIDC, necesitas <.localized_link href="/guides/integrations/gitforge/github">conectar tu repositorio de GitHub</.localized_link> a tu proyecto de Tuist. El permiso `permissions: id-token: write` es necesario para que OIDC funcione. Desde Tuist 4.218.0, la CLI intercambia el token de identidad en su primera petición, por lo que el flujo de trabajo no necesita el paso `tuist auth login`; en versiones anteriores, ejecuta `tuist auth login` antes que otros comandos de Tuist. Como alternativa, puedes usar un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con el secreto `TUIST_TOKEN`.


> [!TIP]
> Te recomendamos usar `mise use --pin` en tus proyectos de Tuist para fijar la versión de Tuist en todos los entornos. Este comando fija la versión de Tuist en tu archivo `mise.toml`.


### Xcode Cloud {#xcode-cloud}

En [Xcode Cloud](https://developer.apple.com/xcode-cloud/), que usa proyectos de Xcode como fuente de verdad, necesitarás añadir un [post-clone](https://developer.apple.com/documentation/xcode/writing-custom-build-scripts#Create-a-custom-build-script) script para instalar Tuist y ejecutar los comandos que necesites, por ejemplo `tuist generate`:

::: code-group

```bash [Mise]
#!/bin/sh

# Mise installation taken from https://mise.jdx.dev/continuous-integration.html#xcode-cloud
curl https://mise.run | sh # Install Mise
export PATH="$HOME/.local/bin:$PATH"

mise install # Installs the version from mise.toml

# Runs the version of Tuist indicated in the mise.toml file
mise exec -- tuist install --path ../ # `--path` needed as this is run from within the `ci_scripts` directory
mise exec -- tuist generate -p ../ --no-open # `-p` needed as this is run from within the `ci_scripts` directory
```
```bash [Homebrew]
#!/bin/sh
brew install --formula tuist@x.y.z

tuist generate
```
<!-- -->
:::

> [!NOTE]
> **Autenticación**
>
> Usa un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> configurando la variable de entorno `TUIST_TOKEN` en la configuración de tu flujo de trabajo de Xcode Cloud.


### CircleCI {#circleci}

En [CircleCI](https://circleci.com) , puedes usar la <.localized_link href="/guides/server/authentication#oidc-tokens">autenticación OIDC</.localized_link> para una autenticación segura y sin secretos:

::: code-group
```yaml [OIDC (Mise)]
version: 2.1
jobs:
  build:
    macos:
      xcode: "15.0.1"
    steps:
      - checkout
      - run:
          name: Install Mise
          command: |
            curl https://mise.jdx.dev/install.sh | sh
            echo 'export PATH="$HOME/.local/bin:$PATH"' >> $BASH_ENV
      - run:
          name: Install Tuist
          command: mise install
      - run:
          name: Build
          command: mise exec -- tuist setup cache
```
```yaml [Account token (Mise)]
version: 2.1
jobs:
  build:
    macos:
      xcode: "15.0.1"
    environment:
      TUIST_TOKEN: $TUIST_TOKEN
    steps:
      - checkout
      - run:
          name: Install Mise
          command: |
            curl https://mise.jdx.dev/install.sh | sh
            echo 'export PATH="$HOME/.local/bin:$PATH"' >> $BASH_ENV
      - run:
          name: Install Tuist
          command: mise install
      - run:
          name: Build
          command: mise exec -- tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **Autenticación**
>
> Antes de usar la autenticación OIDC, necesitas <.localized_link href="/guides/integrations/gitforge/github">conectar tu repositorio de GitHub</.localized_link> a tu proyecto de Tuist. Los tokens OIDC de CircleCI incluyen tu repositorio de GitHub conectado, que Tuist usa para autorizar el acceso a tus proyectos. A partir de Tuist 4.218.0, la CLI intercambia el token de identidad en su primera solicitud, por lo que no se necesita el paso `tuist auth login`; en versiones anteriores, ejecuta `mise exec -- tuist auth login` antes de otros comandos de Tuist. Alternativamente, puedes usar un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con la variable de entorno `TUIST_TOKEN`.


### Bitrise {#bitrise}

En [Bitrise](https://bitrise.io) puedes usar una <.localized_link href="/guides/server/authentication#bitrise">política de confianza de Bitrise</.localized_link> para una autenticación segura y sin secretos:

::: code-group
```yaml [OIDC (Mise)]
app:
  envs:
    - TUIST_OIDC_ACCOUNT: <account-handle>
workflows:
  build:
    steps:
      - git-clone@8: {}
      - script@1:
          title: Install Mise
          inputs:
            - content: |
                curl https://mise.jdx.dev/install.sh | sh
                echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
      - script@1:
          title: Install Tuist
          inputs:
            - content: mise install
      - get-identity-token@0:
          inputs:
          - audience: tuist
      - script@1:
          title: Build
          inputs:
            - content: mise exec -- tuist setup cache
```
```yaml [Account token (Mise)]
workflows:
  build:
    steps:
      - git-clone@8: {}
      - script@1:
          title: Install Mise
          inputs:
            - content: |
                curl https://mise.jdx.dev/install.sh | sh
                echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
      - script@1:
          title: Install Tuist
          inputs:
            - content: mise install
      - script@1:
          title: Build
          inputs:
            - content: mise exec -- tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **Autenticación**
>
> Antes de usar la autenticación OIDC, crea una <.localized_link href="/guides/server/authentication#bitrise">política de confianza</.localized_link> que especifique tu workspace o app de Bitrise, y establece `TUIST_OIDC_ACCOUNT` con el identificador de tu cuenta de Tuist. Tuist no autoriza las compilaciones de Bitrise según el repositorio que referencia su token, ya que la configuración de la app de Bitrise lo determina. A partir de Tuist 4.218.0, la CLI intercambia el token de identidad en su primera solicitud, por lo que no es necesario el paso `tuist auth login`; en versiones anteriores, ejecuta `mise exec -- tuist auth login` antes de otros comandos de Tuist. Alternativamente, puedes usar un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con la variable de entorno `TUIST_TOKEN`.


### Codemagic {#codemagic}

En [Codemagic](https://codemagic.io), puedes añadir un paso adicional a tu flujo de trabajo para instalar Tuist:

::: code-group
```yaml [Mise]
workflows:
  build:
    name: Build
    max_build_duration: 30
    environment:
      xcode: 15.0.1
      vars:
        TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
    scripts:
      - name: Install Mise
        script: |
          curl https://mise.jdx.dev/install.sh | sh
          mise install # Installs the version from mise.toml
      - name: Build
        script: mise exec -- tuist setup cache
```
```yaml [Homebrew]
workflows:
  build:
    name: Build
    max_build_duration: 30
    environment:
      xcode: 15.0.1
      vars:
        TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
    scripts:
      - name: Install Tuist
        script: |
          brew install --formula tuist@x.y.z
      - name: Build
        script: tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **Autenticación**
>
> Crea un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> y añádelo como una variable de entorno secreta llamada `TUIST_TOKEN`.

### Appcircle {#appcircle}

En [Appcircle](https://appcircle.io), puedes usar los pasos integrados [Tuist Install](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-install) y [Tuist Commands](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-commands) , o añadir un paso de **Script personalizado** después del paso **Git Clone** para instalar Tuist tú mismo:

::: code-group
```bash [Mise]
cd $AC_REPOSITORY_DIR
curl https://mise.jdx.dev/install.sh | sh
export PATH="$HOME/.local/bin:$PATH"
mise install
mise exec -- tuist setup cache
```
```bash [Homebrew]
cd $AC_REPOSITORY_DIR
brew install --formula tuist@x.y.z
tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **Pasos del flujo de trabajo**
>
> El paso Tuist Install instala Tuist con Homebrew y ejecuta `tuist generate`. Establece el **Versión de Tuist** input para fijar la versión, luego añade un paso Tuist Commands para ejecutar comandos como `tuist test` o `tuist build`.

> [!NOTE]
> **Autenticación**
>
> Crea un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link>, añádelo como una variable llamada `TUIST_TOKEN` a un [grupo de variables de entorno](https://docs.appcircle.io/build/build-environment-variables), y selecciona ese grupo en tu configuración de compilación. Marca la variable como secreta con el icono de candado.

## Formato de salida de xcodebuild {#xcodebuild-output-formatting}

`tuist build`, `tuist test`, `tuist xcodebuild build` y `tuist xcodebuild test` formatean la salida de `xcodebuild` con el formateador de [xcbeautify](https://github.com/cpisciotta/xcbeautify), por lo que no necesitas canalizar estos comandos a través de xcbeautify tú mismo. En GitHub Actions, detectado a través de la variable de entorno `GITHUB_ACTIONS`, Tuist usa el renderizador de GitHub Actions de xcbeautify, que muestra advertencias del compilador, errores y fallos de tests como anotaciones en el resumen de la ejecución y en la pull request. En cualquier otro entorno usa el renderizador de terminal, con colores a menos que la salida se canalice o se establezca `NO_COLOR`.

Pasa `--verbose` para imprimir la salida sin formato de `xcodebuild`, por ejemplo, cuando una compilación falla sin un error claro.

Si un job llama a `xcodebuild` directamente en lugar de a través de Tuist, canalízalo a través de xcbeautify tú mismo y establece `pipefail` para que una compilación fallida siga fallando el paso:

```bash
set -o pipefail
xcodebuild test -scheme App | xcbeautify --renderer github-actions
```

## Informe de ejecución {#run-report}

Cuando Tuist sube una ejecución, las URLs del dashboard para ella se imprimen en los logs. Para obtenerlas sin analizar los logs - por ejemplo, para publicar el enlace del informe de tests en Slack cuando un job falla, o para pasar una ejecución a tus propias herramientas - pasa `--run-report-path` (o establece `TUIST_RUN_REPORT_PATH`) a `tuist test`, `tuist xcodebuild test` o `tuist xcodebuild build`. Tuist escribe un informe JSON en esa ruta una vez que se ha subido la ejecución:

```json
{
  "runId": "0193f8c1-...",
  "status": "success",
  "runURL": "https://tuist.dev/acme/app/runs/0193f8c1-...",
  "testRunURL": "https://tuist.dev/acme/app/tests/test-runs/...",
  "buildRunURL": "https://tuist.dev/acme/app/builds/build-runs/...",
  "testRuns": [
    {
      "scheme": "App",
      "succeeded": true,
      "totalTests": 42,
      "skippedTests": 0,
      "ranTests": 42,
      "failedTestNames": [],
      "ranTestModules": 3,
      "skippedTestModules": 5
    }
  ],
  "buildRuns": [
    { "scheme": "App", "succeeded": true, "durationInSeconds": 12.3 }
  ]
}
```

| Campo | Tipo | Descripción |
| - | - | - |
| `runId` | string | El identificador único de la ejecución. |
| `status` | string | `"success"` o `"failure"`. |
| `runURL` | string | La URL del dashboard para la ejecución. Siempre presente. |
| `testRunURL` | string? | La URL del dashboard para la ejecución de tests, presente cuando el comando ejecutó tests. |
| `buildRunURL` | string? | La URL del dashboard para la ejecución de compilación, presente cuando el comando compiló. |
| `testRuns` | array | Resultados de tests por scheme: `scheme`, `succeeded`, `totalTests`, `skippedTests`, `ranTests`, `failedTestNames`, `ranTestModules` y `skippedTestModules`. Los recuentos de tests son casos de test, y `skippedTests` cuenta los que el result bundle reporta como omitidos. `skippedTestModules` cuenta los módulos de tests que los <.localized_link href="/guides/features/selective-testing">tests selectivos</.localized_link> omitieron, y se omite cuando los tests selectivos no aplicaron o la ejecución es un shard de tests. |
| `buildRuns` | array | Resultados de compilación por scheme: `scheme`, `succeeded`, `durationInSeconds`. |

`testRunURL` y `buildRunURL` son independientes: un comando que compila y ejecuta tests escribe ambos, algo que los logs no pueden hacer - solo imprimen una URL por ejecución.

> [!NOTE]
> **Cuándo se escribe el informe**
>
> El informe solo se escribe para las ejecuciones que se suben al servidor, lo cual requiere autenticación y ocurre automáticamente en CI. La ruta se borra al inicio de cada ejecución, por lo que una ejecución que no genera informe no deja nada atrás en lugar de un informe obsoleto de una ejecución anterior.

En GitLab CI, un uso común es exponer una URL a jobs posteriores a través de un [Informe de `dotenv`](https://docs.gitlab.com/ci/yaml/artifacts_reports/#artifactsreportsdotenv):

```yaml
test:
  script:
    - tuist test --run-report-path tuist-run.json
    - echo "TUIST_TEST_RUN_URL=$(jq -r '.testRunURL // empty' tuist-run.json)" >> run.env
  artifacts:
    reports:
      dotenv: run.env
```
