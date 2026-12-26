---
{
  "title": "Análisis de compilaciones de Rust",
  "titleTemplate": ":title · Análisis de compilaciones · Funcionalidades · Guías · Tuist",
  "description": "Encuentra crates lentos, compara el rendimiento de las compilaciones e inspecciona las advertencias y errores del compilador de Rust en Tuist."
}
---
# Análisis de compilaciones de Rust {#rust-build-insights}

El análisis de compilaciones te ayuda a encontrar qué ralentiza tus compilaciones de Cargo y a detectar regresiones antes de que afecten a todo el equipo. Puedes comparar las compilaciones locales con las de CI, ver cómo cambian los tiempos de compilación e inspeccionar los crates compilados en cada compilación.

> [!IMPORTANT]
> **Requisitos**
>
> - Sigue la <.localized_link href="/guides/get-started/rust-project">configuración del proyecto de Rust</.localized_link> para conectar tu proyecto y autenticarte.

## Reporta tus compilaciones {#report-your-builds}

Ejecuta tus comandos habituales de Cargo a través de Tuist:

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo +nightly build --features tracing
```

Si usas mise, <.localized_link href="/guides/get-started/rust-project#keep-typing-cargo">configura un wrapper de Cargo</.localized_link> para seguir usando `cargo` comandos habituales. Tus argumentos, la selección del toolchain, la salida y el código de salida se mantienen sin cambios.

## Encuentra qué ralentiza una compilación {#explore-your-builds}

Abre una compilación desde **Compilaciones → Ejecuciones de compilación** en el panel. Usa los filtros de fecha, entorno y versión de Rust para comparar compilaciones similares. Las compilaciones y sus contadores de caché también están disponibles a través de `tuist build cargo list` y `tuist build cargo show`, `GET /api/projects/{account_handle}/{project_handle}/cargo/builds`, `list_cargo_builds` y `get_cargo_build` <.localized_link href="/guides/features/agentic-coding/mcp">herramientas de MCP</.localized_link>.

En **Vista general**, usa **Tareas del compilador** para encontrar crates lentos. Ordena por **Duración** o **Iniciado después** (tiempo desde que se inició el comando de Cargo), o busca por nombre de crate o archivo fuente raíz.

Cada fila es una `rustc` invocación para un crate, que puede contener muchos archivos fuente. **Raíz del crate** identifica su archivo fuente raíz; la duración es para todo el trabajo del compilador, no solo para ese archivo. Un crate puede aparecer más de una vez para diferentes targets o configuraciones. Los mensajes del compilador se agrupan en **Advertencias** y **Errores**.

### Rastrea crates entre compilaciones {#crate-history}

Cuando esté disponible para tu proyecto, **Compilaciones → Crates** muestra los crates observados y su historial de compilación. Abre un crate para comparar sus duraciones y resultados registrados entre compilaciones, y luego sigue una compilación hasta su build de Cargo. El mismo inventario está disponible a través de `/cargo/crates` en la API del proyecto y las herramientas compartidas de entidades de build de MCP con `kind: cargo_crates`.

Los crates se agrupan por su ruta raíz registrada exacta, nombre y tipo. Cambiar las rutas de checkout puede dividir los historiales; no se distinguen los perfiles, las funcionalidades ni los triples de destino. Este es un inventario de trabajos del compilador observados, no de todos los crates en tu workspace. Los crates en caché o actualizados no generan muestras de compilación.

### Atribuir informes de compilación {#report-attribution}

Los informes autenticados identifican a la persona detrás de las credenciales personales. Las credenciales compartidas no necesitan identificar a una persona. Opcionalmente, establece `TUIST_ACTOR_ID` a un identificador opaco y estable en la máquina que genera el informe; está desactivado por defecto y se muestra como una declaración no verificada, y nunca se usa para la autorización. Los servidores más antiguos pueden ignorar esta declaración. No incluyas secretos en él.

## Consultar los tiempos {#timing-boundaries}

La duración de la compilación es el tiempo que tardó todo el comando de Cargo. Los trabajos del compilador pueden ejecutarse en paralelo, por lo que sus duraciones no sumarán la duración total de la compilación.

Cargo solo compila los crates que necesitan recompilarse. Los crates que ya están actualizados no aparecerán en la lista del compilador. Con la caché de compilación de Tuist, los trabajos restaurados aparecen en las mediciones de caché, no como ejecuciones del compilador.

Tuist no mide los scripts de build por separado ni muestra una línea de tiempo de la compilación. En una compilación grande se muestran los primeros 500 trabajos del compilador, con un aviso si se registraron más.

## Consultar las mediciones de caché {#cache-measurements}

`tuist cargo` incluye una caché de compilación experimental implementada en la CLI de Tuist. Sigue la <.localized_link href="/guides/features/cache/rust">guía de caché de Rust</.localized_link> para la configuración, las lecturas y escrituras remotas a través de Kura, las compilaciones compatibles y la resolución de problemas.

Abre **Cargo Cache** en la barra lateral del proyecto para rastrear las tasas de aciertos de caché y las mediciones registradas de transferencia, latencia y rendimiento entre compilaciones. Filtra por fecha o entorno, alterna entre tendencias diarias y tasas de aciertos por compilación individual, o abre una compilación reciente para inspeccionar su actividad de caché. Las compilaciones sin mediciones de caché siguen apareciendo como no disponibles en lugar de contar como cero.

Abre la **Caché** para ver los aciertos de tareas, los fallos de tareas, la tasa de aciertos y los bytes descargados y subidos. La pestaña aparece cuando la compilación reporta datos de caché.

- **Tareas cacheables** muestra qué tareas del compilador y de scripts de build reutilizaron salidas en caché. Busca o filtra las tareas, inspecciona la latencia de lectura y escritura de la caché, y expande una fila para ver sus salidas.
- **Salidas de CAS** muestra las descargas y subidas de artefactos, con sus tamaños, duraciones y rendimiento. El gráfico cuenta las transferencias completadas; los artefactos ya presentes y los intentos fallidos permanecen en la tabla.

**Acierto** significa que se reutilizaron las salidas en caché. **Fallo** significa que la tarea se compiló en su lugar. Los aciertos no se dividen en locales y remotos; las Salidas de CAS muestran las operaciones de artefactos registradas.

Si faltan registros detallados o están incompletos, la página muestra un aviso. El resumen sigue cubriendo toda la compilación. El trabajo estimado del compilador evitado es **no el tiempo de compilación transcurrido ahorrado**.

<!-- @snippet: ../cache/_rust-experimental -->

Las compilaciones incrementales se ejecutan con normalidad.

### Compilaciones que ejecutan tests {#builds-that-run-tests}

`tuist cargo test` reporta la duración de todo el comando, incluyendo sus tests. También reporta los resultados de tests individuales, incluyendo los doctests, a través de <.localized_link href="/guides/features/test-insights/rust">Análisis de tests de Rust</.localized_link>. Los resultados de tests individuales aparecen en **Tests**; , la duración del comando aparece en el análisis de compilaciones.

## Otras herramientas del compilador {#other-compiler-tools}

Tuist conserva los wrappers del compilador existentes configurados a través de `RUSTC_WRAPPER`, `CARGO_BUILD_RUSTC_WRAPPER`, o la configuración de Cargo, y deja `RUSTC_WORKSPACE_WRAPPER` intacto. Un wrapper global preexistente desactiva la caché y el observador del compilador de Tuist: Tuist no puede determinar si ese wrapper ejecutó realmente rustc. Los wrappers personalizados del workspace también pueden dejar menos tareas del compilador en el informe.

Tuist encuentra Cargo a través de rustup. Si usas una instalación personalizada, establece `TUIST_CARGO_EXECUTABLE` a su ruta ejecutable. Llamar a Cargo mediante una ruta directa al toolchain evita el wrapper de mise. Un alias de Cargo no puede reemplazar un comando integrado como `build`.

Si usas el nightly de Cargo `-C` , en su lugar, entra primero en el workspace: Tuist reenvía `-C` comandos, pero no recopila sus tiempos de compilación.

## Solución de problemas {#troubleshooting}

Si una compilación no aparece en el dashboard, activa la salida de depuración para ver por qué no se envió su informe:

```sh
TUIST_DEBUG=1 tuist cargo build --workspace
```

Los informes no cambian el resultado de tu compilación.
