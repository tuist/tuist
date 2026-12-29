---
{
  "title": "Proyecto Rust",
  "titleTemplate": ":title · Primeros pasos · Guías · Tuist",
  "description": "Conecta tu proyecto de Rust a Tuist para hacer seguimiento de compilaciones y tests, incluidos los doctests, y encontrar tests inestables."
}
---
# Proyecto Rust {#rust-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/rust-project
```

:::

## Requisitos previos

- Un proyecto de Rust compilado con Cargo.
- La CLI de Tuist y una cuenta de Tuist.

Tuist funciona con tu proyecto de Cargo existente. No necesitas añadir una dependencia de Rust ni cambiar la forma en que se compila tu proyecto.

## Conectar el proyecto

Instala la <.localized_link href="/guides/install-tuist">CLI de Tuist</.localized_link> y Rust. Crea o reutiliza el proyecto a través de la <.localized_link href="/guides/get-started#account-and-project">configuración de cuenta y proyecto de MCP</.localized_link> con `build_system: "cargo"`; la opción **Cargo (Rust)** del panel es una alternativa. Añade el identificador del proyecto devuelto al `Cargo.toml` raíz del workspace.:

```toml
[workspace.metadata.tuist]
project = "account/project"
# url = "https://your-tuist-server.example.com"
```

Cargo ignora las tablas `metadata`, por lo que esto no cambia la forma en que se compila tu proyecto. Para un único crate sin una tabla `[workspace]`, usa `[package.metadata.tuist]` en su lugar. La tabla acepta la misma configuración que un archivo `tuist.toml`, que puedes usar en su lugar, por ejemplo, cuando el repositorio tiene proyectos para otros sistemas de compilación también. Cuando existen ambos, `tuist.toml` tiene prioridad.

Proporciona un `TUIST_TOKEN` autorizado o una identidad de carga de trabajo compatible para ejecutarlo sin iniciar sesión en el navegador. La autenticación de MCP no autentica el wrapper de Tuist para Cargo. Para uso interactivo sin credenciales proporcionadas, `tuist auth login` es una alternativa. Usa credenciales de CI con alcance en lugar de un inicio de sesión personal; consulta los <.localized_link href="/guides/server/authentication#account-tokens">tokens de cuenta</.localized_link>. También puedes establecer `TUIST_PROJECT` en lugar de añadir un archivo de configuración, y `TUIST_URL` si usas un servidor autoalojado.

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo test --workspace
```

Usa los mismos argumentos que normalmente pasas a Cargo, incluyendo features, toolchains y filtros de tests. Cargo mantiene su salida y código de salida habituales, incluso si Tuist no puede subir un informe.

## Sigue escribiendo Cargo

Con [los wrappers de comandos de mise](https://mise.jdx.dev/dev-tools/shims.html#command-wrappers) habilitados, añade esto a `mise.toml`:

```toml
[wrappers.cargo]
command = "tuist"
args = ["cargo"]
```

Ejecuta `mise reshim` después de añadir el wrapper. Luego puedes usar `cargo build`, `cargo check` y `cargo test` como siempre. Mise los ejecuta a través de Tuist por ti.

> [!TIP] Agentes de programación
> Esto es útil cuando trabajas con agentes de programación: pueden seguir ejecutando `cargo build` y `cargo test` sin que se les recuerde añadir el prefijo `tuist`.

## Caché de compilación

`tuist cargo build` almacena en caché automáticamente las compilaciones elegibles, las dependencias y las ejecuciones de scripts de compilación, localmente y a través de la caché remota de Kura. No se necesita ninguna herramienta o configuración de caché adicional. La caché es experimental, está calificada en Macs con Apple silicon y aún no cubre todas las compilaciones. Consulta la <.localized_link href="/guides/features/cache/rust">caché de Rust</.localized_link> para ver las compilaciones admitidas, la autenticación y cómo verificar la reutilización.

## Análisis de compilaciones

Abre **Compilaciones** en el panel para ver cuánto tardan tus compilaciones y comparar las compilaciones locales con las de CI. Selecciona una compilación para encontrar los crates que tardaron más en compilarse e inspeccionar sus advertencias y errores.

Los tiempos del compilador son para crates, no para archivos fuente individuales. Consulta <.localized_link href="/guides/features/build-insights/rust">Análisis de compilaciones de Rust</.localized_link> para obtener más información sobre cómo leer un informe de compilación.

## Análisis de tests

Ejecuta tus tests como siempre:

```sh
tuist cargo test --workspace
```

Abre **Tests** en el panel para ver los tests pasados, fallidos e ignorados, incluidos los doctests. Cargo reporta las duraciones de las suites, pero libtest estable no expone los tiempos por test.

Para ejecutar solo doctests:

```sh
tuist cargo test --doc
```

Lee más en <.localized_link href="/guides/features/test-insights/rust">Análisis de tests de Rust</.localized_link> y <.localized_link href="/guides/features/test-insights/flaky-tests/rust">Tests inestables en Rust</.localized_link>.

## Marcas registradas {#trademarks}

Rust y Cargo son marcas registradas de la Rust Foundation. Tuist no está afiliado ni respaldado por el Rust Project ni por la Rust Foundation. El logotipo de Rust en estas guías es © de la Rust Foundation, utilizado bajo [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) y se muestra en un único color que se ajusta al tema de la página.
