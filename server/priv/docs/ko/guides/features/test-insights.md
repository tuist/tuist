---
{
  "title": "테스트 인사이트",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "Tuist Test Insights로 Xcode, Gradle, Bazel, Elixir, Rust, Struo 프로젝트의 불안정한 테스트와 느린 테스트를 식별하세요."
}
---
# 테스트 인사이트 {#test-insights}

테스트 인사이트를 사용하면 느린 테스트 식별, 불안정한 테스트 추적, 실패한 CI 실행의 빠른 원인 파악을 통해 테스트 스위트의 상태를 모니터링할 수 있습니다. 현재 Xcode, Gradle, Bazel, Elixir, Rust, Struo를 지원합니다. 사용 가능한 결과와 소요 시간은 러너에 따라 다릅니다. 지원되는 빌드 시스템에서 테스트가 실행하는 코드를 추적하려면 <.localized_link href="/guides/features/test-code-coverage">코드 커버리지</.localized_link>를 참조하세요. 자세한 내용은 [느린 테스트](https://tuist.dev/solutions/slow-tests) 및 [불안정한 테스트](https://tuist.dev/solutions/flaky-tests), 솔루션 가이드를 참조하세요.

<.localized_link href="/guides/features/automations">자동화</.localized_link>를 활용해 실패한 테스트 실행을 팀에 알리고, 느린 테스트를 표시하거나 불안정한 테스트를 격리하세요.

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
