---
{
  "title": "Instalar el paquete Hex",
  "titleTemplate": ":title · Guides · Tuist",
  "description": "Aprende a instalar y configurar el paquete Hex de Tuist en tu proyecto de Elixir."
}
---
# Instalar el paquete Hex {#install-the-hex-package}

Tuist ofrece un [Hex](https://hex.pm/packages/tuist_ex) paquete, `tuist_ex`, que se integra con tu proyecto de Elixir para habilitar funcionalidades como <.localized_link href="/guides/features/build-insights/elixir">Análisis de compilaciones</.localized_link> y <.localized_link href="/guides/features/test-insights/elixir">Análisis de tests</.localized_link>. Esta guía te explica cómo instalarlo y configurarlo.

El paquete requiere Elixir 1.18 o posterior. No necesita la interfaz de línea de comandos de Tuist.

## 1. Crear el proyecto {#create-the-project}

Crea o reutiliza el proyecto a través de MCP: `list_accounts` selecciona una cuenta autorizada, `create_organization` crea una cuenta de equipo cuando es necesario, y `create_project` con `account_handle`, `project_handle` y `build_system: "mix"` crea el proyecto. Revisa `list_projects` antes de crearlo y confirma el resultado con `get_project`. Sigue la <.localized_link href="/guides/get-started#account-and-project">configuración de cuenta y proyecto</.localized_link> para la autenticación y los permisos de MCP. No se necesita la CLI de Tuist. El dashboard es una alternativa. El handle, `account/project`, conecta tu proyecto de Mix a él.

## 2. Añadir el paquete {#add-the-package}

Añade `tuist_ex` a las dependencias en tu `mix.exs`:

<!-- @snippet: ./_tuist-ex-dependency -->

A continuación, descárgalo:

```bash
mix deps.get
```

`runtime: false` evita que Tuist se incluya en tu aplicación en ejecución. Continúa con <.localized_link href="/guides/get-started/elixir-project#set-up-tuist">Primeros pasos con Elixir</.localized_link> para configurar la caché, el análisis de compilaciones y el análisis de tests juntos. Las siguientes secciones cubren los detalles de autenticación y configuración.

## 3. Autenticar a tu equipo y la integración continua {#authenticate}

Cada miembro del equipo ejecuta lo siguiente para acceder a las funcionalidades de Tuist en su máquina:

```bash
mix tuist.login
```

Si ya se proporciona un `TUIST_TOKEN` autorizado o una identidad OpenID Connect compatible, no se necesita ningún comando de inicio de sesión: la compilación y los tests se autentican automáticamente. Una conexión MCP de Tuist no proporciona credenciales a las tareas locales de Mix.

Imprime un código de inicio de sesión corto, abre un navegador donde lo introduces y espera a que lo autorices. Para iniciar sesión sin un navegador, pasa tus credenciales:

```bash
mix tuist.login --email person@example.com --password secret
```

Cuando usas un servidor de Tuist autoalojado o local, configura su URL base en `mix.exs`, o pásala con `--url`:

```bash
mix tuist.login --url http://localhost:8080
```

Mantén la ortografía del nombre de host consistente. Por ejemplo, un inicio de sesión guardado para `localhost` es independiente de uno guardado para `127.0.0.1`.

En GitHub Actions y CircleCI, y en Bitrise con una <.localized_link href="/guides/server/authentication#bitrise">política de confianza</.localized_link> y `TUIST_OIDC_ACCOUNT`, la integración continua no requiere un paso de inicio de sesión. La primera vez que una tarea envía un informe, intercambia el token OpenID Connect del proveedor por un token de Tuist. En GitHub Actions y CircleCI, <.localized_link href="/guides/integrations/gitforge/github">conecta tu repositorio de GitHub</.localized_link> a tu proyecto de Tuist, y en GitHub Actions otorga al job el permiso `id-token: write`:

```yaml
jobs:
  test:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix test
```

Con cualquier otro proveedor de identidad OpenID Connect, como Fly.io Machines, configura una política de confianza de identidad de carga de trabajo en la **Identidades de carga de trabajo** sección de **Ajustes → Autenticación** página, que otorga acceso de CI a todos los proyectos actuales y futuros propiedad de esa cuenta. Establece `TUIST_OIDC_ACCOUNT` en la cuenta de Tuist que posee el proyecto y proporciona un token de identidad recién generado con la audiencia de la política a través de `TUIST_OIDC_TOKEN`. La integración lo intercambia automáticamente cuando no hay ningún token de cuenta o inicio de sesión almacenado válido disponible; `mix tuist.login` también lo acepta fuera de CI. Los intercambios automáticos reutilizan una sesión no caducada solo para el mismo servidor, cuenta y token de identidad proporcionado. Cambiar esa identidad desencadena un nuevo intercambio, y una identidad proporcionada en blanco falla en lugar de reutilizar una sesión anterior. Las sesiones de Tuist duran una hora sin tokens de actualización, por lo que para cargas de trabajo de mayor duración, genera un nuevo token de identidad y ejecuta `mix tuist.login` de nuevo antes de que la sesión caduque. Sigue la <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">configuración de identidad de carga de trabajo</.localized_link> y el <.localized_link href="/guides/server/authentication#flyio-machines">ejemplo de Fly.io</.localized_link>.

Las pull requests de forks no obtienen un token de OpenID Connect, por lo que sus ejecuciones no se reportan y siguen pasando o fallando como de costumbre. En otros proveedores, establece la variable de entorno `TUIST_TOKEN` en un token de cuenta. Sigue la <.localized_link href="/guides/server/authentication#continuous-integration">guía de autenticación de integración continua</.localized_link> para crear uno.

## 4. Sigue usando `mix test` y `mix compile` {#aliases}

La <.localized_link href="/guides/get-started/elixir-project#set-up-tuist">configuración compartida</.localized_link> instala los alias de compilación y tests por ti. `mix test test/my_app_test.exs:12 --trace` reporta la ejecución con la misma salida y código de salida, y la integración de compilación cubre los builds disparados por `mix test` o `mix phx.server`. Una compilación que no encuentra nada que hacer no se reporta.

Las tareas también funcionan cuando las llamas por su propio nombre. Mix inicia una tarea escrita de esa manera en el entorno `dev`, por lo que la tarea tiene que empezar de nuevo en un segundo proceso para el entorno de tests. Añade las tareas a los entornos preferidos para omitir eso:

```elixir
def cli do
  [preferred_envs: ["tuist.test": :test, "tuist.test.build": :test]]
end
```

## Predeterminado {#configuration-reference}

Las siguientes opciones están disponibles bajo `tuist` en las opciones del proyecto de `mix.exs`:

| ninguno (obligatorio) | Tipo | La URL base del servidor de Tuist. | Descripción |
| --- | --- | --- | --- |
| `project` | `String` | deshabilitado | El identificador del proyecto en formato `account/project`. |
| `url` | `String` | `"https://tuist.dev"` | La URL base del servidor de Tuist. |
| `cache` | `boolean` o lista de palabras clave | deshabilitado | La configuración habilita la caché de dependencias. Consulta la <.localized_link href="/guides/features/cache/elixir">caché de Elixir</.localized_link> para ver las exclusiones y las entradas adicionales. |
| `test_retries` | `integer` | `0` | Cuántas veces reintentar los tests que fallaron; consulta <.localized_link href="/guides/features/test-insights/flaky-tests/elixir#test-retries">reintentos de tests</.localized_link>. |
| `tags` | lista de `String` | `[]` | Etiquetas para adjuntar a cada compilación; consulta <.localized_link href="/guides/features/build-insights/elixir#custom-metadata">metadatos personalizados</.localized_link>. |
| `values` | mapa | `%{}` | Datos de clave-valor para adjuntar a cada compilación. |

Las variables de entorno tienen prioridad sobre `mix.exs`:

| Variable | Descripción |
| --- | --- |
| `TUIST_PROJECT` | El identificador del proyecto en formato `account/project`. |
| `TUIST_URL` | La URL base del servidor de Tuist. |
| `TUIST_TOKEN` | El token para autenticarse, en lugar del inicio de sesión almacenado. |
| `TUIST_OIDC_TOKEN` | Un token de identidad OpenID Connect recién generado, intercambiado por un token de Tuist. Su audiencia debe ser `tuist` para GitHub Actions, o coincidir con la identidad de carga de trabajo de la cuenta para otros proveedores. Utilizado por `mix tuist.login` o como alternativa cuando no se dispone de ningún token de cuenta o inicio de sesión almacenado válido. |
| `TUIST_OIDC_ACCOUNT` | El identificador de la cuenta de Tuist que posee el proyecto. Es obligatorio al intercambiar un token a través de una identidad de carga de trabajo de la cuenta. Selecciona entre las identidades de carga de trabajo existentes y no otorga acceso por sí solo. |
| `TUIST_TEST_RETRIES` | Cuántas veces reintentar los tests que fallaron. |
| `TUIST_TAGS` | Etiquetas separadas por comas para adjuntar a la compilación. |
| `TUIST_VALUES` | Pares `key=value` separados por comas para adjuntar a la compilación. |
| `TUIST_DEBUG` | Establécelo en `1` para imprimir por qué no se pudo enviar un informe. |

Los informes nunca cambian el código de salida de `mix test` ni de `mix compile`. Si no se puede enviar un informe, la tarea no muestra nada a menos que se establezca `TUIST_DEBUG=1`.

## Siguientes pasos {#next-steps}

Una vez instalado y configurado el paquete, puedes usar:

- <.localized_link href="/guides/features/cache/elixir">Caché de dependencias</.localized_link> para reutilizar dependencias compiladas localmente y en las compilaciones de CI.
- <.localized_link href="/guides/features/build-insights/elixir">Análisis de compilaciones</.localized_link> para hacer seguimiento de los tiempos de compilación, las advertencias y lo que frena tus compilaciones.
- <.localized_link href="/guides/features/test-insights/elixir">Análisis de tests</.localized_link> para hacer seguimiento del rendimiento de los tests, caso por caso.
- <.localized_link href="/guides/features/test-insights/flaky-tests/elixir">Tests inestables</.localized_link> para detectar y hacer seguimiento de los tests que fallan intermitentemente.
- <.localized_link href="/guides/features/test-sharding/elixir">Distribución de tests</.localized_link> para dividir tus tests entre los runners de integración continua.
