---
{
  "title": "Tests inestables",
  "titleTemplate": ":title · Análisis de tests · Funcionalidades · Guías · Tuist",
  "description": "Detecta y haz un seguimiento de los tests inestables en tus pipelines de CI de forma automática."
}
---
# Tests inestables {#flaky-tests}

Los tests inestables son aquellos que producen resultados diferentes (pasan o fallan) al ejecutarse varias veces con el mismo código. Erosionan la confianza en tu suite de tests y hacen perder tiempo a los desarrolladores investigando fallos falsos. Tuist detecta automáticamente los tests inestables y te ayuda a hacer un seguimiento de ellos a lo largo del tiempo. Para saber cómo investigarlos y contenerlos en equipo, consulta [Tests inestables](https://tuist.dev/solutions/flaky-tests). Para una explicación independiente de la herramienta sobre las causas habituales y cómo medir la inestabilidad, consulta <.localized_link href="/references/concepts/flaky-test">¿Qué es un test inestable?</.localized_link>.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Detect, manage, and quarantine flaky tests in Xcode projects via tuist xcodebuild test."
    link="/guides/features/test-insights/flaky-tests/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Detect, manage, and quarantine flaky tests in Tuist generated projects via tuist test."
    link="/guides/features/test-insights/flaky-tests/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Detect and manage flaky tests in Gradle projects."
    link="/guides/features/test-insights/flaky-tests/gradle"
/>
  <.home_card
    title="Bazel"
    details="Detect, mute, and skip flaky Bazel test cases through tuist bazel test."
    link="/guides/features/test-insights/flaky-tests/bazel"
/>
  <.home_card
    title="Elixir"
    details="Detect and manage flaky tests in Elixir projects with test retries."
    link="/guides/features/test-insights/flaky-tests/elixir"
/>
  <.home_card
    title="Rust"
    details="Detect and investigate flaky Cargo tests using results across CI runs."
    link="/guides/features/test-insights/flaky-tests/rust"
/>
  <.home_card
    title="Struo"
    details="Investigate inconsistent test results through reported retry attempts and CI history."
    link="/guides/features/test-insights/flaky-tests/struo"
/>
</.home_cards>
