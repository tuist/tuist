---
{
  "title": "Proyecto Elixir",
  "titleTemplate": ":title · Primeros pasos · Guías · Tuist",
  "description": "Configura Tuist una sola vez para la caché de dependencias de Elixir, análisis de compilaciones y tests, detección de tests inestables y sharding opcional de tests."
}
---
# Proyecto Elixir {#elixir-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/elixir-project
```

:::

Configura Tuist una sola vez y sigue usando `mix compile` y `mix test`. El paquete Hex `tuist_ex` almacena en caché las dependencias compatibles y envía las compilaciones y ejecuciones de tests a tu panel.

## Requisitos previos

- Un proyecto Elixir construido con Mix, en Elixir 1.18 o posterior.
- Una cuenta de Tuist.

## Configurar Tuist {#set-up-tuist}

Conéctate al <.localized_link href="/guides/features/agentic-coding/mcp#configuration">endpoint MCP de Tuist</.localized_link> en `https://tuist.dev/mcp` como usuario. Llama a `list_accounts` y elige la cuenta deseada con `can_create_projects: true`; si necesitas una nueva cuenta de equipo, llama a `create_organization` con su `handle` acordado. Llama a `list_projects` para reutilizar un proyecto existente, o a `create_project` con `account_handle`, `project_handle` y `build_system: "mix"`, luego confírmalo con `get_project`. Ni la creación de cuenta/proyecto ni la integración con Mix requieren la CLI de Tuist. El panel sigue siendo una alternativa.

La configuración de MCP requiere autenticación de usuario y permisos para crear proyectos; una identidad de espacio de trabajo de solo lectura o un token de compilación/CI no es suficiente. Los <.localized_link href="/guides/get-started#account-and-project">pasos de configuración de la cuenta</.localized_link> explican el consentimiento del usuario, la autenticación sin interfaz y la confianza del espacio de trabajo. El inicio de sesión en MCP no autentica Mix: proporciona una identidad de carga de trabajo autorizada o un `TUIST_TOKEN` con alcance por separado, como se describe a continuación.

Añade el paquete a las dependencias en tu `mix.exs`:

<!-- @snippet: ../_tuist-ex-dependency -->

Obténlo y configura tu proyecto:

```bash
mix deps.get
mix tuist.setup --project account/project
```

La configuración actualiza `mix.exs` con el handle de tu proyecto, habilita la caché de dependencias e instala los alias de compilación y tests. Conserva otros ajustes y la preparación estándar de tests, como la configuración de la base de datos de Phoenix. Si no puede integrar de forma segura un alias personalizado, se detiene sin modificar el archivo.

Haz commit del `mix.exs` actualizado para que tu equipo y la CI usen la misma configuración. No hay scripts ni código de evaluación que copiar. Si se proporciona un `TUIST_TOKEN` autorizado o una identidad OpenID Connect compatible, omite el inicio de sesión; la compilación y los tests se autentican automáticamente. Para uso interactivo sin credenciales proporcionadas, ejecuta `mix tuist.login`, que abre un navegador por defecto. Consulta la <.localized_link href="/guides/install-hex-package#authenticate">autenticación</.localized_link> para el inicio de sesión con email/contraseña y credenciales de CI.

Ahora ejecuta tus comandos habituales:

```bash
mix compile
mix test
```

Las compilaciones aparecen en **Compilaciones**, las ejecuciones de tests en **Tests**, y la actividad de la caché de dependencias en **Caché de Mix**. Esta es la configuración compartida para los tres. La detección de tests inestables utiliza las ejecuciones reportadas; los reintentos y el sharding de CI son opcionales.

### Verificar a través de MCP {#verify}

Llama a `list_mix_builds` con `account_handle` y `project_handle`, luego a `get_mix_build` con el `build_id` devuelto. Llama a `list_test_runs` para la misma cuenta/proyecto y a `get_test_run` para el `test_run_id` devuelto. Compara los nuevos IDs, marcas de tiempo, commit y entorno de Mix con esta ejecución. Los reportes pueden tardar en estar disponibles; reintenta las lecturas dentro de una espera acotada en lugar de reenviar compilaciones. Una compilación sin cambios (no-op) puede no generar ningún reporte.

El reporte es fail-open: un `mix test` exitoso demuestra que los tests pasaron, no que Tuist aceptó su reporte. Si faltan reportes, usa `TUIST_DEBUG=1` y comprueba el proyecto seleccionado y las credenciales de compilación sin imprimir secretos. Confirma que un test desechable que falla a propósito se reporta como fallido, luego restáuralo y verifica una ejecución exitosa más reciente. Una credencial caducada o denegada necesita renovación o el permiso adecuado, no recurrir a la automatización del navegador.

El detalle de la compilación separa `local_hits`, `remote_hits` y `misses`. Las salidas ya actualizadas o las instantáneas locales no prueban la transferencia remota; sigue los <.localized_link href="/guides/features/cache/elixir#see-your-cache-hits">pasos de verificación de caché</.localized_link> sin borrar la caché compartida del equipo. MCP es suficiente para estas lecturas de reportes; la [API HTTP](https://tuist.dev/api/docs) es una alternativa.

## Caché de dependencias

Tuist selecciona automáticamente las dependencias Hex y Git compatibles, sin necesidad de una lista de dependencias. Un fallo de caché compila normalmente y guarda el resultado; un acierto lo restaura. La compilación nativa/personalizada y las dependencias locales siguen siendo gestionadas por Mix.

La compilación debe ser reproducible: declara entradas extra en tiempo de compilación y excluye dependencias con entradas no modeladas o efectos secundarios requeridos. Consulta la <.localized_link href="/guides/features/cache/elixir">caché de Elixir</.localized_link> para ver las entradas compatibles, la verificación de caché y la personalización.

## Análisis de compilaciones

Los tiempos de compilación, el grafo de dependencias entre tus archivos y cómo evolucionan ambos con el tiempo te dan lo que necesitas para optimizar tu grafo de compilación y aprovechar al máximo todos los núcleos disponibles en el entorno donde se realiza la compilación.

Con el alias `compile` configurado, Tuist reporta cada compilación: cuánto tardó, sus advertencias y errores, cuánto tardó en compilar cada archivo y los archivos de los que depende. Abre **Compilaciones** en el panel después de tu próximo `mix compile` para verlo.

## Análisis de tests

Tuist registra el resultado y la duración de cada test en cada ejecución de `mix test`, para que puedas ver cómo evoluciona tu suite de tests con el tiempo, encontrar los tests que son lentos o se han vuelto más lentos, y entender por qué falló una ejecución en la CI. Los encontrarás en **Tests** en el panel, hasta el módulo, el bloque `describe` y el test.

## Tests inestables

Un test inestable pasa y falla con el mismo código. Tuist marca un test como inestable cuando falla y pasa en el mismo commit en CI. También puedes hacer que el paquete reintente los tests que fallaron, lo que los detecta en una sola ejecución:

```elixir
tuist: [project: "account/project", cache: true, test_retries: 2]
```

Un test que pasa en un reintento se reporta como inestable y la ejecución tiene éxito. La **Tests inestables** página los lista.

## Sharding de tests

El sharding de tests distribuye tu suite de tests entre los runners de CI. Tuist equilibra los shards basándose en cuánto tardó cada archivo de test en ejecuciones anteriores, compila el proyecto una sola vez y comparte ese build con cada runner. Un solo comando planifica los shards:

```bash
mix tuist.test.build --shard-max 4
```

Luego, cada runner ejecuta su parte con `TUIST_SHARD_INDEX` configurado, y los resultados llegan al panel como una sola ejecución de tests:

```bash
TUIST_SHARD_INDEX=0 mix test
```

## Involucra a todo el equipo

Los análisis se multiplican con el número de personas conectadas al proyecto. Invita a tus compañeros a la organización desde la configuración de la cuenta en el panel, y configura <.localized_link href="/guides/integrations/authentication/sso">Inicio de sesión único</.localized_link> (Google, Okta, Microsoft) para que el onboarding sea un clic en lugar de un `mix tuist.login` por persona..

Para CI, no uses credenciales personales. GitHub Actions y CircleCI pueden autenticarse mediante OpenID Connect, y Bitrise a través de una <.localized_link href="/guides/server/authentication#bitrise">política de confianza</.localized_link>; en otros proveedores, configura un `TUIST_TOKEN` con el alcance adecuado. Sigue los <.localized_link href="/guides/install-hex-package#authenticate">pasos de autenticación para CI</.localized_link>.
