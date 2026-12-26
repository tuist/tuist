---
{
  "title": "Аналитика тестов",
  "titleTemplate": ":title · Возможности · Руководства · Tuist",
  "description": "Выявляйте нестабильные и медленные тесты в проектах Xcode, Gradle, Bazel, Elixir, Rust и Struo с помощью аналитики тестов Tuist."
}
---
# Аналитика тестов {#test-insights}

Используйте аналитику тестов для мониторинга состояния набора тестов: выявляйте медленные тесты, отслеживайте нестабильные тесты и быстро разбирайтесь в причинах сбоев запусков в CI. В настоящее время поддерживаются Xcode, Gradle, Bazel, Elixir, Rust и Struo. Доступные результаты и время выполнения зависят от вашего раннера. Чтобы отслеживать, какой код выполняют ваши тесты в поддерживаемых системах сборки, см. <.localized_link href="/guides/features/test-code-coverage">Покрытие кода</.localized_link>. Инструкции по [медленным тестам](https://tuist.dev/solutions/slow-tests) и [нестабильным тестам](https://tuist.dev/solutions/flaky-tests), см. руководства по решениям.

Используйте <.localized_link href="/guides/features/automations">Автоматизации</.localized_link>, чтобы уведомлять команду о неудачных запусках тестов, помечать медленные тесты или изолировать нестабильные.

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
