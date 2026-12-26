---
{
  "title": "Análisis de compilaciones",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Haz seguimiento del rendimiento de las compilaciones en proyectos de Xcode, Gradle, Bazel, Elixir, Rust y Struo con el Análisis de compilaciones de Tuist."
}
---
# Análisis de compilaciones {#build-insights}

Utiliza el Análisis de compilaciones para hacer seguimiento del rendimiento de las compilaciones locales y de CI. Actualmente es compatible con Xcode, Gradle, Bazel, Elixir, Rust y Struo. Para investigar paso a paso las compilaciones lentas y el aumento de los costos de CI, consulta [Compilaciones lentas](https://tuist.dev/solutions/slow-builds) y [costos de CI](https://tuist.dev/solutions/ci-costs).

Usa <.localized_link href="/guides/features/automations">Automatizaciones</.localized_link> para notificar a tu equipo cuando una compilación falla o los tiempos de compilación aumentan.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Track Xcode scheme post-action timings, build settings, and build metadata in the Tuist dashboard."
    link="/guides/features/build-insights/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Track build insights in Tuist generated projects with custom schemes."
    link="/guides/features/build-insights/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Track Gradle task timing and cache effectiveness with the Tuist Gradle plugin."
    link="/guides/features/build-insights/gradle"
/>
  <.home_card
    title="Bazel"
    details="Track Bazel command duration, cache totals, and critical-path diagnostics through the Build Event Protocol."
    link="/guides/features/build-insights/bazel"
/>
  <.home_card
    title="Elixir"
    details="Track how long your Elixir project takes to compile, its warnings, and the files that hold a build back."
    link="/guides/features/build-insights/elixir"
/>
  <.home_card
    title="Rust"
    details="Track Cargo command duration, observed rustc invocations, and compiler diagnostics with the Tuist CLI."
    link="/guides/features/build-insights/rust"
/>
  <.home_card
    title="Struo"
    details="Follow runs live and inspect graph actions, durations, failures, and cache decisions."
    link="/guides/features/build-insights/struo"
/>
</.home_cards>

## Registrar una release {#record-a-release}

Una vez que tu servicio de distribución pone una compilación a disposición de los usuarios, registra la release en tu pipeline. Este comando solo registra lo que se entregó. No publica la compilación.

```sh
tuist build release "$BUILD_ID" --project acme/mobile --version 3.2.0 --channel production
```

Usa el ID de compilación de Build Insights, el ID de invocación para `bazel build` o el ID de ejecución para una compilación de Struo. Tuist busca la compilación en el sistema de compilación configurado del proyecto. Espera a que aparezca el informe de compilación antes de registrar una release.

Si usas Tuist autoalojado, actualiza todas las réplicas del servidor antes de añadir este comando al CI. Los clientes antiguos pueden seguir reportando compilaciones. Solo `tuist build release` necesita el nuevo endpoint. Si el servidor no lo tiene, el comando falla sin registrar ninguna release.

El canal por defecto es `production`. Puedes reportar la misma compilación en `beta` y `production` por separado. Tuist registra la hora del primer reporte a menos que pases `--released-at 2026-12-16T10:00:00Z`. Reintentar conserva la hora original. Una versión diferente o una hora explícita para la misma compilación y canal devuelve un conflicto. Tuist compara las marcas de tiempo en UTC a nivel de microsegundo.

Con acceso build-write, también puedes enviar `PUT /api/projects/acme/mobile/builds/{build_id}/release` con un cuerpo JSON como `{"version":"3.2.0","channel":"production"}`. Para leer el historial con acceso build-read, usa `GET /api/projects/acme/mobile/releases?channel=production`. Filtra por `channel`, `version` o `build_id`. Los resultados comienzan con la release más reciente. Incrementa `page` desde 1 mientras `has_more` sea true para obtener las siguientes 50 releases.
