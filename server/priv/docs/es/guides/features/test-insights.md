---
{
  "title": "Análisis de tests",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Identifica tests inestables y lentos en proyectos de Xcode, Gradle, Bazel, Elixir, Rust y Struo con el Análisis de tests de Tuist."
}
---
# Análisis de tests {#test-insights}

Usa el Análisis de tests para supervisar la salud de tu suite de tests identificando tests lentos, rastreando tests inestables y entendiendo rápidamente las ejecuciones de CI fallidas. Actualmente es compatible con Xcode, Gradle, Bazel, Elixir, Rust y Struo. Los resultados y tiempos disponibles dependen de tu runner. Para saber qué código ejecutan tus tests en los sistemas de compilación compatibles, consulta la <.localized_link href="/guides/features/test-code-coverage">Cobertura de código</.localized_link>. Para obtener información sobre [tests lentos](https://tuist.dev/solutions/slow-tests) y [tests inestables](https://tuist.dev/solutions/flaky-tests), consulta las guías de soluciones.

Usa <.localized_link href="/guides/features/automations">Automatizaciones</.localized_link> para notificar a tu equipo sobre ejecuciones de tests fallidas, marcar tests lentos o poner en cuarentena los inestables.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Track Xcode test analytics using scheme post-actions and the Tuist CLI."
    link="/guides/features/test-insights/xcode"
/>
  <.home_card
    title="Gradle"
    details="Track Gradle test analytics with the Tuist Gradle plugin."
    link="/guides/features/test-insights/gradle"
/>
  <.home_card
    title="Bazel"
    details="Track Bazel test analytics by running tests through tuist bazel test."
    link="/guides/features/test-insights/bazel"
/>
  <.home_card
    title="Elixir"
    details="Track the tests of your Elixir project with the Tuist Hex package."
    link="/guides/features/test-insights/elixir"
/>
  <.home_card
    title="Rust"
    details="Track Cargo test outcomes, suite durations, and doctests with your usual test command."
    link="/guides/features/test-insights/rust"
/>
  <.home_card
    title="Struo"
    details="Track reported test targets, suites, cases, failures, and retry attempts through Struo's native integration."
    link="/guides/features/test-insights/struo"
/>
</.home_cards>
