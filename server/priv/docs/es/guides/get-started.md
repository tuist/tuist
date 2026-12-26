---
{
  "title": "Primeros pasos",
  "titleTemplate": ":title · Guías · Tuist",
  "description": "Elige la ruta de Tuist que se ajuste a cómo se construye tu app hoy: Xcode, proyectos de Xcode generados, Gradle, Elixir, Rust, Bazel o Struo."
}
---
# Primeros pasos {#get-started}

Elige la ruta que se ajuste a cómo se construye tu app hoy. Cada una explica qué instalar, cómo habilitar la caché, los análisis y las funcionalidades de tests, y cómo verificar la configuración de extremo a extremo. Puedes adoptarlas de forma independiente o combinarlas si publicas en más de una plataforma.

La mayoría de las rutas usan la <.localized_link href="/guides/install-tuist">interfaz de línea de comandos de Tuist</.localized_link>. Elixir usa el paquete de Hex y Struo se conecta a través de su proveedor nativo de Tuist; ninguno de los dos requiere la CLI de Tuist para su integración.

## Crea la cuenta y el proyecto con MCP {#account-and-project}

Los agentes pueden aprovisionar Tuist a través del <.localized_link href="/guides/features/agentic-coding/mcp#configuration">endpoint de MCP</.localized_link> en `https://tuist.dev/mcp`, sin instalar la CLI de Tuist ni navegar por el panel:

1. Autentica la conexión de MCP como usuario. Una identidad de solo lectura de un workspace conectado, un registro anónimo o un token de build/CI no pueden crear cuentas ni proyectos. La guía de autenticación de MCP cubre la autorización en el navegador y las claims headless compatibles con `auth.md`; el consentimiento del usuario y el SSO de la organización siguen aplicándose.
2. Llama a `list_accounts` y elige la cuenta personal o de organización deseada con `can_create_projects: true`. Cuando se necesita una nueva cuenta de equipo, `create_organization` con el `handle` acordado la crea para el usuario conectado; no sustituye al registro de usuario. Reutiliza una cuenta existente en lugar de crear un duplicado.
3. Llama a `list_projects` para comprobar si existe el proyecto deseado. Si no está, llama a `create_project` con `account_handle`, `project_handle` y un `build_system` explícito, luego léelo con `get_project`. Los valores son `xcode`, `gradle`, `bazel`, `mix`, `cargo` y `once` (Struo). Elegir el sistema de build explícitamente evita crear un proyecto de Xcode por defecto.
4. Configura la integración nativa correspondiente a continuación editando el repositorio y ejecutando sus herramientas de compilación. MCP gestiona los recursos alojados; no edita un checkout ni ejecuta una compilación local. Gradle y Bazel también exponen `get_gradle_integration_guide` y `get_bazel_integration_guide` a través de MCP.
5. Proporciona una <.localized_link href="/guides/server/authentication#continuous-integration">autenticación de build</.localized_link> independiente y confirma los informes reales de build/test a través de MCP. Una credencial de MCP no inicia sesión en las herramientas de compilación locales. Una identidad de carga de trabajo compatible o un `TUIST_TOKEN` con ámbito evita el inicio de sesión en el navegador; la integración nativa determina si se necesita una CLI.

Un administrador de la cuenta puede usar `connect_amp_workspace` para autorizar un workspace de Amp, opcionalmente limitado a un proyecto de Amp, para la autenticación de build. Esto otorga acceso a la CI, incluidas las subidas a la caché, a **todos los proyectos actuales y futuros de Tuist en la cuenta**, , por lo que el administrador debe aprobar esa conexión de confianza. No otorga administración de la cuenta o el proyecto del orb. Consulta la <.localized_link href="/guides/server/authentication#oidc-tokens">autenticación de OpenID Connect</.localized_link> para ver los entornos compatibles y la renovación.

## Proyecto de Xcode {#existing-xcode-project}

Mantén tu proyecto o workspace de Xcode existente y añade las funcionalidades de Tuist una a una. No es necesario generar el proyecto.

<.localized_link href="/guides/get-started/existing-xcode-project">Empezar con un proyecto de Xcode →</.localized_link>

## Proyecto de Xcode generado {#generated-xcode-project}

Deja que Tuist defina y genere tu proyecto de Xcode a partir de manifiestos de Swift. Los proyectos generados comprimen la complejidad de los proyectos modulares de Xcode en una descripción concisa y declarativa del grafo, y son un requisito estricto para la <.localized_link href="/guides/features/cache/module-cache">caché de módulos</.localized_link> y los <.localized_link href="/guides/features/selective-testing/generated-xcode-project">tests selectivos</.localized_link>.

<.localized_link href="/guides/get-started/generated-xcode-project">Empezar con un proyecto generado →</.localized_link>

## Proyecto de Gradle {#gradle-project}

Conecta un proyecto de Gradle a la caché remota, los análisis de compilaciones y los análisis de tests de Tuist a través del plugin de Gradle `dev.tuist`.

<.localized_link href="/guides/get-started/gradle-project">Empezar con un proyecto de Gradle →</.localized_link>

## Proyecto de Elixir {#elixir-project}

Conecta un proyecto de Elixir a los análisis de compilaciones, análisis de tests, detección de tests inestables y sharding de tests de Tuist a través del paquete de Hex `tuist_ex`.

<.localized_link href="/guides/get-started/elixir-project">Empezar con un proyecto de Elixir →</.localized_link>

## Proyecto de Rust {#rust-project}

Ejecuta Cargo a través de la CLI de Tuist para reportar compilaciones y resultados de tests individuales, incluidos los doctests, e investigar tests inestables.

<.localized_link href="/guides/get-started/rust-project">Empezar con un proyecto de Rust →</.localized_link>

## Proyecto de Bazel {#bazel-project}

Apunta un workspace de Bazel a la caché de la API de ejecución remota y al servicio de eventos de build de Tuist para compartir aciertos de caché y análisis entre tu equipo y la CI.

<.localized_link href="/guides/get-started/bazel-project">Empezar con un proyecto de Bazel →</.localized_link>

## Proyecto de Struo {#struo-project}

<a id="once-project"></a>

Conecta los scripts cacheables y los grafos de compilación de Struo a Tuist para compartir caché, obtener análisis en vivo de compilaciones y tests, sharding de tests alojado y previsualizaciones de la aplicación.

<.localized_link href="/guides/get-started/struo-project">Empezar con un proyecto de Struo →</.localized_link>
