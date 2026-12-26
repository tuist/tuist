---
{
  "title": "Нестабильные тесты",
  "titleTemplate": ":title · Аналитика тестов · Возможности · Руководства · Tuist",
  "description": "Автоматическое обнаружение и отслеживание нестабильных тестов в конвейерах CI."
}
---
# Нестабильные тесты {#flaky-tests}

Нестабильные тесты — это тесты, которые при многократном запуске с одним и тем же кодом дают разные результаты (проходят или завершаются сбоем). Они подрывают доверие к набору тестов и заставляют разработчиков тратить время на анализ ложных сбоев. Tuist автоматически обнаруживает нестабильные тесты и помогает отслеживать их динамику. О том, как расследовать и изолировать их в команде, см. раздел [нестабильные тесты](https://tuist.dev/solutions/flaky-tests). Независимое от инструментов объяснение распространенных причин и способов измерения нестабильности см. в разделе <.localized_link href="/references/concepts/flaky-test">Что такое нестабильный тест?</.localized_link>.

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
